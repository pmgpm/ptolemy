/* SPDX-License-Identifier: GPL-2.0-or-later */
/* ptolemy-lan: the private network between machines (a machine's Network: Private LAN). An unprivileged Ethernet
 * switch on a Unix socket that engines join with --network-socket (net_macos.m, pt_net_host_socket): the PTNET2
 * handshake, then frames with a big-endian 16-bit length both ways. Nothing on it answers DHCP or DNS and nothing
 * leads out of it: one machine (Mac OS X Server, say) serves the others, as on a real office network.
 *
 *   ptolemy-lan DIRECTORY
 *
 * DIRECTORY must be the user's own, mode 0700 (the engine refuses any other); the switch listens on DIRECTORY/lan.sock
 * and holds DIRECTORY/lan.lock, so a second switch started for the same directory exits at once with status 0. It
 * exits by itself once no machine has been connected for IDLE seconds.
 *
 * Each machine's MAC address is stable: a hash of the --disk path on the engine's command line (read from the
 * connected process), so a DHCP server sees the same client after every restart. Locally administered, unicast.
 *
 * The Internet port: Ptolemy's rootless NAT (net_user.c) is on the switch too, in its uplink mode - no DHCP, and it
 * serves only the machine that uses its guest address. A server takes 10.77.0.15/24 (router 10.77.0.2, DNS the Mac's)
 * as a second address and NATs its clients to it: the server gives them the Internet, as with a second card. */
#include "net_user.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

enum {
    CLIENTS = 16,
    FRAME = 2048,   /* PT_NET_FRAME */
    MTU = 1500,
    OUT = 256 * 1024, /* per machine; a frame that does not fit is dropped, as a switch drops it */
    TABLE = 64,
    IDLE = 30
};
typedef struct {
    int fd, ready; /* ready: handshake done */
    uint8_t mac[6];
    uint8_t in[FRAME + 2];
    unsigned in_at;
    uint8_t *out;
    unsigned out_at, out_n;
    uint64_t rx, tx, dropped;
} Client;
typedef struct {
    uint8_t mac[6];
    int client;
    uint64_t seen;
} Learned;
enum { UPLINK = CLIENTS }; /* the Internet port's number in the table */
static Client clients[CLIENTS];
static PtUserNet *uplink;
static PtNetIo uplink_io;
static PtEvent uplink_event;
static int uplink_pipe[2] = {-1, -1};
static uint64_t uplink_rx, uplink_tx, uplink_dropped;
static Learned table[TABLE];
static volatile sig_atomic_t stopping;
static int verbose;

static void stop(int s) {
    (void)s;
    stopping = 1;
}
static uint64_t now_s(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1000000000ull; }

/* FNV-1a, 64 bits. */
static uint64_t hash(const void *data, size_t n, uint64_t h) {
    const uint8_t *p = data;
    for (size_t i = 0; i < n; i++)
        h = (h ^ p[i]) * 0x100000001b3ull;
    return h;
}
/* The engine's --disk argument (its machine), from the process's arguments; 0 when not found. */
static int engine_disk(pid_t pid, char *out, size_t size) {
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    size_t n = 0;
    if (sysctl(mib, 3, NULL, &n, NULL, 0) || n < sizeof(int) || n > 1 << 20)
        return 0;
    char *buf = malloc(n);
    if (!buf)
        return 0;
    int found = 0;
    if (!sysctl(mib, 3, buf, &n, NULL, 0)) {
        int argc;
        memcpy(&argc, buf, sizeof argc);
        char *p = buf + sizeof argc, *end = buf + n;
        p += strnlen(p, (size_t)(end - p)); /* the executable's path, then NULs */
        while (p < end && !*p)
            p++;
        const char *previous = NULL;
        for (int i = 0; i < argc && p < end; i++) {
            size_t len = strnlen(p, (size_t)(end - p));
            if (previous && !strcmp(previous, "--disk") && len < size) {
                memcpy(out, p, len + 1);
                found = 1;
                break;
            }
            previous = p;
            p += len + 1;
        }
    }
    free(buf);
    return found;
}
/* A MAC address no other connected machine has: 02:50:54 (locally administered, as net_user.c's router), then three
 * bytes from the machine's disk path, or the process when there is none. */
static void choose_mac(int self, pid_t pid, uint8_t mac[6]) {
    char disk[PATH_MAX];
    uint64_t h = engine_disk(pid, disk, sizeof disk) ? hash(disk, strlen(disk), 0xcbf29ce484222325ull)
                                                       : hash(&pid, sizeof pid, 0x84222325cbf29ce4ull);
    for (;;) {
        uint8_t m[6] = {0x02, 0x50, 0x54, (uint8_t)(h >> 16), (uint8_t)(h >> 8), (uint8_t)h};
        if (m[3] == 0 && m[4] == 0 && m[5] <= 2) /* net_user.c's router and gateway use 02:50:54:00:00:0x */
            m[5] = 3;
        int taken = 0;
        for (int i = 0; i < CLIENTS; i++)
            taken |= i != self && clients[i].fd >= 0 && clients[i].ready && !memcmp(clients[i].mac, m, 6);
        if (!taken) {
            memcpy(mac, m, 6);
            return;
        }
        h = hash(&h, sizeof h, 0xcbf29ce484222325ull);
    }
}
static void drop_client(int i) {
    Client *c = &clients[i];
    if (verbose && c->ready)
        fprintf(stderr, "ptolemy-lan: %02x:%02x:%02x:%02x:%02x:%02x left (rx %llu, tx %llu, dropped %llu)\n", c->mac[0],
                c->mac[1], c->mac[2], c->mac[3], c->mac[4], c->mac[5], (unsigned long long)c->rx,
                (unsigned long long)c->tx, (unsigned long long)c->dropped);
    close(c->fd);
    free(c->out);
    memset(c, 0, sizeof *c);
    c->fd = -1;
    for (int t = 0; t < TABLE; t++)
        if (table[t].client == i && table[t].seen)
            memset(&table[t], 0, sizeof table[t]);
}
/* Queues bytes for a machine; 0 when they do not fit (the whole frame is dropped). */
static int queue(Client *c, const uint8_t *b, unsigned n) {
    if (c->out_at && c->out_n + n > OUT) { /* compact */
        memmove(c->out, c->out + c->out_at, c->out_n - c->out_at);
        c->out_n -= c->out_at;
        c->out_at = 0;
    }
    if (c->out_n + n > OUT)
        return 0;
    memcpy(c->out + c->out_n, b, n);
    c->out_n += n;
    return 1;
}
static void deliver(int to, const uint8_t *frame, unsigned n) {
    if (to == UPLINK) {
        if (uplink_io.send(uplink_io.opaque, frame, n))
            uplink_dropped++;
        else
            uplink_tx++;
        return;
    }
    Client *c = &clients[to];
    uint8_t len[2] = {(uint8_t)(n >> 8), (uint8_t)n};
    if (c->out_n - c->out_at + n + 2 > OUT) {
        c->dropped++;
        return;
    }
    queue(c, len, 2);
    queue(c, frame, n);
    c->tx++;
}
static void learn(const uint8_t mac[6], int client) {
    if (mac[0] & 1)
        return;
    int slot = -1;
    uint64_t oldest = UINT64_MAX;
    for (int t = 0; t < TABLE; t++) {
        if (table[t].seen && !memcmp(table[t].mac, mac, 6)) {
            slot = t;
            break;
        }
        if (table[t].seen < oldest) {
            oldest = table[t].seen;
            slot = t;
        }
    }
    memcpy(table[slot].mac, mac, 6);
    table[slot].client = client;
    table[slot].seen = now_s() + 1;
}
/* A frame from machine `from`: to the machine that owns its destination, else to every other machine. */
static void forward(int from, const uint8_t *frame, unsigned n) {
    learn(frame + 6, from);
    if (!(frame[0] & 1))
        for (int t = 0; t < TABLE; t++)
            if (table[t].seen && !memcmp(table[t].mac, frame, 6)) {
                int to = table[t].client;
                if (to != from && (to == UPLINK ? uplink != NULL : clients[to].ready))
                    deliver(to, frame, n);
                return;
            }
    for (int i = 0; i < CLIENTS; i++)
        if (i != from && clients[i].fd >= 0 && clients[i].ready)
            deliver(i, frame, n);
    if (uplink && from != UPLINK)
        deliver(UPLINK, frame, n);
}
/* The NAT's thread signals its event; this one turns that into a byte the poll loop sees. */
static void *uplink_waker(void *unused) {
    (void)unused;
    uint64_t seen = pt_event_generation(&uplink_event);
    while (!stopping) {
        pt_event_wait(&uplink_event, seen, 200000000ull);
        uint64_t now = pt_event_generation(&uplink_event);
        if (now != seen) {
            seen = now;
            uint8_t b = 1;
            (void)!write(uplink_pipe[1], &b, 1);
        }
    }
    return NULL;
}
static void open_uplink(void) {
    int error = 0;
    uint8_t mac[6];
    pt_event_init(&uplink_event);
    if (pipe(uplink_pipe) || fcntl(uplink_pipe[0], F_SETFL, O_NONBLOCK) || fcntl(uplink_pipe[1], F_SETFL, O_NONBLOCK))
        return;
    uplink = pt_user_net_open(&uplink_event, NULL, mac, &error);
    if (!uplink) {
        fprintf(stderr, "ptolemy-lan: no Internet port (%d)\n", error);
        return;
    }
    pt_user_net_uplink(uplink);
    uplink_io = pt_user_net_io(uplink);
    pthread_t t;
    pthread_create(&t, NULL, uplink_waker, NULL);
    pthread_detach(t);
    if (verbose)
        fprintf(stderr, "ptolemy-lan: Internet port: router 10.77.0.2 for the machine at 10.77.0.15\n");
}
/* Reads what a machine sent: its hello first, then frames. 0 when it should be dropped. */
static int readable(int i) {
    Client *c = &clients[i];
    for (int rounds = 0; rounds < 64; rounds++) {
        unsigned want = !c->ready ? 12 : c->in_at < 2 ? 2 : 2 + ((unsigned)c->in[0] << 8 | c->in[1]);
        if (c->ready && c->in_at >= 2 && (want < 2 + 14 || want > 2 + FRAME))
            return 0;
        ssize_t k = recv(c->fd, c->in + c->in_at, want - c->in_at, MSG_DONTWAIT);
        if (k == 0)
            return 0;
        if (k < 0)
            return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR;
        c->in_at += (unsigned)k;
        if (c->in_at < want || (c->ready && want == 2))
            continue; /* the frame itself follows its length */
        if (!c->ready) {
            if (memcmp(c->in, "PTNET2", 6))
                return 0;
            pid_t pid = 0;
            socklen_t len = sizeof pid;
            if (getsockopt(c->fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len))
                pid = (pid_t)(c->in[8] | c->in[9] << 8 | c->in[10] << 16 | (uint32_t)c->in[11] << 24);
            choose_mac(i, pid, c->mac);
            uint8_t reply[16] = {'P', 'T', 'N', 'E', 'T', '2'};
            memcpy(reply + 6, c->mac, 6);
            reply[12] = MTU & 0xff;
            reply[13] = MTU >> 8;
            if (!queue(c, reply, sizeof reply))
                return 0;
            c->ready = 1;
            if (verbose)
                fprintf(stderr, "ptolemy-lan: machine %d (pid %d) joined as %02x:%02x:%02x:%02x:%02x:%02x\n", i, (int)pid,
                        c->mac[0], c->mac[1], c->mac[2], c->mac[3], c->mac[4], c->mac[5]);
        } else {
            c->rx++;
            forward(i, c->in + 2, want - 2);
        }
        c->in_at = 0;
    }
    return 1;
}
static int writable(Client *c) {
    while (c->out_at < c->out_n) {
        ssize_t k = send(c->fd, c->out + c->out_at, c->out_n - c->out_at, MSG_DONTWAIT);
        if (k > 0)
            c->out_at += (unsigned)k;
        else
            return k < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR);
    }
    c->out_at = c->out_n = 0;
    return 1;
}

int main(int argc, char **argv) {
    int internet = 1;
    if (argc >= 3 && !strcmp(argv[1], "--no-internet")) {
        internet = 0;
        argv++;
        argc--;
    }
    if (argc == 3 && !strcmp(argv[1], "-v")) {
        verbose = 1;
        argv++;
        argc--;
    }
    if (argc != 2 || argv[1][0] != '/') {
        fprintf(stderr, "Usage: %s [--no-internet] [-v] /ABSOLUTE/DIRECTORY\n", argv[0]);
        return 2;
    }
    const char *dir = argv[1];
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    char lockpath[PATH_MAX];
    if ((size_t)snprintf(addr.sun_path, sizeof addr.sun_path, "%s/lan.sock", dir) >= sizeof addr.sun_path ||
        (size_t)snprintf(lockpath, sizeof lockpath, "%s/lan.lock", dir) >= sizeof lockpath) {
        fprintf(stderr, "ptolemy-lan: directory path too long\n");
        return 2;
    }
    mkdir(dir, 0700);
    struct stat st;
    if (lstat(dir, &st) || !S_ISDIR(st.st_mode) || st.st_uid != getuid() || (st.st_mode & 077)) {
        fprintf(stderr, "ptolemy-lan: %s must be a directory of yours with mode 0700\n", dir);
        return 2;
    }
    int lock = open(lockpath, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (lock < 0)
        return perror("ptolemy-lan: lock"), 1;
    if (flock(lock, LOCK_EX | LOCK_NB))
        return errno == EWOULDBLOCK ? 0 : (perror("ptolemy-lan: lock"), 1); /* another switch serves this directory */
    unlink(addr.sun_path); /* a stale socket: the lock says no switch owns it */
    int listener = socket(AF_UNIX, SOCK_STREAM, 0);
    mode_t mask = umask(077);
    if (listener < 0 || bind(listener, (struct sockaddr *)&addr, sizeof addr) || listen(listener, 8))
        return perror("ptolemy-lan: listen"), 1;
    umask(mask);
    chmod(addr.sun_path, 0600);
    fcntl(listener, F_SETFL, O_NONBLOCK);
    fcntl(listener, F_SETFD, FD_CLOEXEC);
    struct sigaction sa = {0};
    sa.sa_handler = stop;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);
    for (int i = 0; i < CLIENTS; i++)
        clients[i].fd = -1;
    if (internet)
        open_uplink();
    if (verbose)
        fprintf(stderr, "ptolemy-lan: listening on %s\n", addr.sun_path);
    uint64_t idle_since = now_s();
    while (!stopping) {
        struct pollfd p[CLIENTS + 2];
        int map[CLIENTS + 2], n = 0, connected = 0;
        p[n] = (struct pollfd){listener, POLLIN, 0};
        map[n++] = -1;
        if (uplink) {
            p[n] = (struct pollfd){uplink_pipe[0], POLLIN, 0};
            map[n++] = UPLINK;
        }
        for (int i = 0; i < CLIENTS; i++)
            if (clients[i].fd >= 0) {
                connected++;
                p[n] = (struct pollfd){clients[i].fd, (short)(POLLIN | (clients[i].out_n > clients[i].out_at ? POLLOUT : 0)), 0};
                map[n++] = i;
            }
        if (connected)
            idle_since = now_s();
        else if (now_s() - idle_since >= IDLE)
            break;
        if (poll(p, (nfds_t)n, 1000) < 0) {
            if (errno == EINTR)
                continue;
            return perror("ptolemy-lan: poll"), 1;
        }
        if (p[0].revents & POLLIN)
            for (;;) {
                int fd = accept(listener, NULL, NULL);
                if (fd < 0)
                    break;
                uid_t uid;
                gid_t gid;
                int slot = -1;
                for (int i = 0; i < CLIENTS && slot < 0; i++)
                    if (clients[i].fd < 0)
                        slot = i;
                uint8_t *out = slot >= 0 ? malloc(OUT) : NULL;
                if (slot < 0 || !out || getpeereid(fd, &uid, &gid) || uid != getuid()) {
                    free(out);
                    close(fd);
                    continue;
                }
                int one = 1;
                fcntl(fd, F_SETFL, O_NONBLOCK);
                fcntl(fd, F_SETFD, FD_CLOEXEC);
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
                memset(&clients[slot], 0, sizeof clients[slot]);
                clients[slot].fd = fd;
                clients[slot].out = out;
            }
        if (uplink) { /* what the Internet sent back, whether or not the pipe said so */
            uint8_t b[64];
            while (read(uplink_pipe[0], b, sizeof b) > 0) {
            }
            uint8_t frame[FRAME];
            for (int k; (k = uplink_io.receive(uplink_io.opaque, frame, sizeof frame)) > 0;) {
                uplink_rx++;
                forward(UPLINK, frame, (unsigned)k);
            }
        }
        for (int k = 1; k < n; k++) {
            int i = map[k];
            if (i == UPLINK || clients[i].fd < 0)
                continue;
            if (p[k].revents & (POLLERR | POLLNVAL) || ((p[k].revents & POLLIN || p[k].revents & POLLHUP) && !readable(i))) {
                drop_client(i);
                continue;
            }
        }
        for (int i = 0; i < CLIENTS; i++) /* replies and forwarded frames, at once where the socket takes them */
            if (clients[i].fd >= 0 && clients[i].out_n > clients[i].out_at && !writable(&clients[i]))
                drop_client(i);
    }
    for (int i = 0; i < CLIENTS; i++)
        if (clients[i].fd >= 0)
            drop_client(i);
    unlink(addr.sun_path);
    if (uplink) {
        if (verbose)
            fprintf(stderr, "ptolemy-lan: Internet port: rx %llu, tx %llu, dropped %llu\n", (unsigned long long)uplink_rx,
                    (unsigned long long)uplink_tx, (unsigned long long)uplink_dropped);
        pt_user_net_close(uplink);
    }
    return 0;
}
