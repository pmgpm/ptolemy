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
        printf("PASS: ptolemy-lan: MACs, broadcast, learned unicast, flooding, one switch per directory\n");
    return failures ? 1 : 0;
}
