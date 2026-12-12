/* SPDX-License-Identifier: GPL-2.0-or-later */
/* ptolemy-lan (src/lan_switch.c) against PTNET2 clients as the engine speaks it (net_macos.m, net_stream.h):
 * distinct unicast MACs, broadcast to every other machine, learned unicast to its owner only, a second switch for the
 * same directory leaves at once, a malformed length drops only its sender.
 *   tests/lan-switch BUILD/ptolemy-lan */
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
static int failures;
#define CHECK(c, what)                                                                                                 \
    do {                                                                                                               \
        if (!(c)) {                                                                                                    \
            fprintf(stderr, "FAIL: %s\n", what);                                                                       \
            failures++;                                                                                                \
        }                                                                                                              \
    } while (0)

static int all(int fd, void *b, size_t n, int sending) {
    while (n) {
        struct pollfd p = {fd, sending ? POLLOUT : POLLIN, 0};
        if (poll(&p, 1, 2000) <= 0)
            return -1;
        ssize_t k = sending ? send(fd, b, n, 0) : recv(fd, b, n, 0);
        if (k <= 0)
            return -1;
        b = (uint8_t *)b + k;
        n -= (size_t)k;
    }
    return 0;
}
static int join(const char *path, uint8_t mac[6]) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    strcpy(a.sun_path, path);
    if (connect(fd, (struct sockaddr *)&a, sizeof a))
        return -1;
    uint8_t hello[12] = {'P', 'T', 'N', 'E', 'T', '2'}, reply[16];
    if (all(fd, hello, sizeof hello, 1) || all(fd, reply, sizeof reply, 0) || memcmp(reply, "PTNET2", 6))
        return -1;
    unsigned mtu = reply[12] | reply[13] << 8;
    if ((reply[6] & 1) || mtu < 576 || mtu > 2048 - 18)
        return -1;
    memcpy(mac, reply + 6, 6);
    return fd;
}
static void frame(int fd, const uint8_t dst[6], const uint8_t src[6], uint8_t tag) {
    uint8_t b[2 + 60] = {0, 60};
    memcpy(b + 2, dst, 6);
    memcpy(b + 8, src, 6);
    b[14] = 0x08;
    b[16] = tag;
    all(fd, b, sizeof b, 1);
}
/* The tag of the next frame within ms, or -1. */
static int next(int fd, int ms) {
    struct pollfd p = {fd, POLLIN, 0};
    if (poll(&p, 1, ms) <= 0)
        return -1;
    uint8_t len[2], b[2048];
    if (all(fd, len, 2, 0))
        return -1;
    unsigned n = (unsigned)len[0] << 8 | len[1];
    if (n < 17 || n > sizeof b || all(fd, b, n, 0))
        return -1;
    return b[14]; /* frame() puts the tag after the EtherType */
}
/* The next frame of EtherType type within ms into out; its length, or -1. */
static int next_of(int fd, unsigned type, uint8_t *out, int ms) {
    for (int tries = 0; tries < 16; tries++) {
        struct pollfd p = {fd, POLLIN, 0};
        if (poll(&p, 1, ms) <= 0)
            return -1;
        uint8_t len[2];
        if (all(fd, len, 2, 0))
            return -1;
        unsigned n = (unsigned)len[0] << 8 | len[1];
        if (n < 14 || n > 2048 || all(fd, out, n, 0))
            return -1;
        if ((unsigned)(out[12] << 8 | out[13]) == type)
            return (int)n;
    }
    return -1;
}
static void send_raw(int fd, const uint8_t *f, unsigned n) {
    uint8_t len[2] = {(uint8_t)(n >> 8), (uint8_t)n};
    all(fd, len, 2, 1);
    all(fd, (void *)f, n, 1);
}
static unsigned arp(uint8_t *f, const uint8_t mac[6], uint32_t from, uint32_t to) {
    memset(f, 0, 60);
    memset(f, 255, 6);
    memcpy(f + 6, mac, 6);
    f[12] = 8, f[13] = 6, f[15] = 1, f[16] = 8, f[18] = 6, f[19] = 4, f[21] = 1;
    memcpy(f + 22, mac, 6);
    for (int i = 0; i < 4; i++)
        f[28 + i] = (uint8_t)(from >> (24 - 8 * i)), f[38 + i] = (uint8_t)(to >> (24 - 8 * i));
    return 60;
}
/* An IPv4/UDP frame (no UDP checksum) from mac/from:sport to dst-mac/to:dport. */
static unsigned udp4(uint8_t *f, const uint8_t dst[6], const uint8_t mac[6], uint32_t from, uint32_t to, unsigned sport,
                     unsigned dport, const uint8_t *data, unsigned n) {
    memset(f, 0, 42 + n);
    memcpy(f, dst, 6);
    memcpy(f + 6, mac, 6);
    f[12] = 8;
    uint8_t *ip = f + 14;
    ip[0] = 0x45, ip[8] = 64, ip[9] = 17;
    ip[2] = (uint8_t)((28 + n) >> 8), ip[3] = (uint8_t)(28 + n);
    for (int i = 0; i < 4; i++)
        ip[12 + i] = (uint8_t)(from >> (24 - 8 * i)), ip[16 + i] = (uint8_t)(to >> (24 - 8 * i));
    uint32_t v = 0;
    for (int i = 0; i < 20; i += 2)
        v += (unsigned)ip[i] << 8 | ip[i + 1];
    while (v >> 16)
        v = (v & 65535) + (v >> 16);
    ip[10] = (uint8_t)(~v >> 8), ip[11] = (uint8_t)~v;
    uint8_t *u = ip + 20;
    u[0] = (uint8_t)(sport >> 8), u[1] = (uint8_t)sport, u[2] = (uint8_t)(dport >> 8), u[3] = (uint8_t)dport;
    u[4] = (uint8_t)((8 + n) >> 8), u[5] = (uint8_t)(8 + n);
    memcpy(u + 8, data, n);
    return 42 + n;
}
static pid_t run(const char *exe, const char *dir) {
    pid_t pid;
    char *argv[] = {(char *)exe, (char *)dir, NULL};
    return posix_spawn(&pid, exe, NULL, NULL, argv, environ) ? -1 : pid;
}

int main(int argc, char **argv) {
    if (argc != 2)
        return 2;
    char dir[] = "/tmp/ptolemy-lan-test.XXXXXX", sock[128];
    if (!mkdtemp(dir))
        return 1;
    chmod(dir, 0700);
    snprintf(sock, sizeof sock, "%s/lan.sock", dir);
    pid_t sw = run(argv[1], dir);
    struct stat st;
    for (int i = 0; i < 100 && lstat(sock, &st); i++)
        usleep(20000);
    CHECK(!lstat(sock, &st) && S_ISSOCK(st.st_mode) && !(st.st_mode & 077), "the socket exists, mode 0600");
    int status = -1;
    pid_t second = run(argv[1], dir);
    CHECK(second > 0 && waitpid(second, &status, 0) == second && WIFEXITED(status) && !WEXITSTATUS(status),
          "a second switch for the same directory exits with 0");
    uint8_t ma[6], mb[6], mc[6], bcast[6] = {255, 255, 255, 255, 255, 255};
    int a = join(sock, ma), b = join(sock, mb), c = join(sock, mc);
    CHECK(a >= 0 && b >= 0 && c >= 0, "three machines join");
    CHECK(memcmp(ma, mb, 6) && memcmp(mb, mc, 6) && memcmp(ma, mc, 6), "distinct MACs");
    CHECK(ma[0] == 2 && !(ma[0] & 1), "locally administered unicast MAC");
    frame(a, bcast, ma, 1); /* a DHCP DISCOVER, say */
    CHECK(next(b, 1000) == 1 && next(c, 1000) == 1, "broadcast reaches every other machine");
    CHECK(next(a, 200) == -1, "broadcast not echoed to its sender");
    frame(b, ma, mb, 2); /* the server's OFFER, unicast back */
    CHECK(next(a, 1000) == 2, "unicast reaches its owner");
    CHECK(next(c, 200) == -1, "learned unicast reaches no one else");
    uint8_t unknown[6] = {2, 9, 9, 9, 9, 9};
    frame(c, unknown, mc, 3);
    CHECK(next(a, 1000) == 3 && next(b, 1000) == 3, "unknown unicast is flooded");
    uint8_t bad[2] = {0xff, 0xff};
    all(c, bad, 2, 1);
    CHECK(next(c, 1000) == -1, "a malformed length drops its sender");
    frame(a, mb, ma, 4);
    CHECK(next(b, 1000) == 4, "the others carry on");
    /* The Internet port: the machine at 10.77.0.15 (the server) gets the router; another address and DHCP get nothing. */
    const uint32_t guest = 0x0a4d000f, gateway = 0x0a4d0002;
    uint8_t f[2048], router[6];
    while (next(a, 100) != -1 || next(b, 100) != -1) {
    }
    send_raw(b, f, arp(f, mb, 0x0a4d0021, gateway));
    CHECK(next_of(b, 0x806, f, 500) == -1, "the Internet port ignores a machine at another address");
    uint8_t discover[244] = {1, 1, 6};
    memcpy(discover + 28, mb, 6);
    discover[236] = 0x63, discover[237] = 0x82, discover[238] = 0x53, discover[239] = 0x63;
    discover[240] = 53, discover[241] = 1, discover[242] = 1, discover[243] = 255;
    uint8_t everyone[6] = {255, 255, 255, 255, 255, 255};
    send_raw(b, f, udp4(f, everyone, mb, 0, 0xffffffff, 68, 67, discover, sizeof discover));
    CHECK(next_of(a, 0x800, f, 300) > 0, "a DHCP DISCOVER reaches the other machines (the server)");
    CHECK(next_of(b, 0x800, f, 500) == -1, "the Internet port gives no DHCP");
    send_raw(a, f, arp(f, ma, guest, gateway));
    int got = next_of(a, 0x806, f, 1000);
    CHECK(got >= 42 && f[21] == 2 && !memcmp(f, ma, 6) && f[28] == 10 && f[29] == 77 && f[31] == 2,
          "the server at 10.77.0.15 gets the router's ARP reply");
    memcpy(router, f + 22, 6);
    int reply = 0; /* b sees the server's broadcast request, never the router's reply */
    while ((got = next_of(b, 0x806, f, 300)) > 0)
        reply |= f[21] == 2;
    CHECK(!reply, "the router's reply goes to the server only");
    /* A DNS query for example.com through the router, when this Mac has the Internet. */
    const uint8_t query[] = {0x12, 0x34, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 7, 'e', 'x', 'a', 'm', 'p', 'l', 'e', 3, 'c', 'o', 'm', 0, 0, 1, 0, 1};
    send_raw(a, f, udp4(f, router, ma, guest, 0x01010101, 40000, 53, query, sizeof query));
    got = next_of(a, 0x800, f, 3000);
    if (got > 0)
        CHECK(f[14 + 9] == 17 && f[30] == 10 && f[33] == 15 && f[42] == 0x12 && f[43] == 0x34,
              "a DNS reply comes back to the server through the Internet port");
    else
        printf("note: no DNS reply from 1.1.1.1 (is this Mac offline?); the Internet path was not checked\n");
    close(a);
    close(b);
    close(c);
    kill(sw, SIGTERM);
    waitpid(sw, &status, 0);
    CHECK(WIFEXITED(status) && !WEXITSTATUS(status) && lstat(sock, &st), "the switch stops and removes its socket");
    char lock[128];
    snprintf(lock, sizeof lock, "%s/lan.lock", dir);
    unlink(lock);
    rmdir(dir);
    if (!failures)
        printf("PASS: ptolemy-lan: MACs, broadcast, learned unicast, flooding, one switch per directory, the Internet port\n");
    return failures ? 1 : 0;
}
