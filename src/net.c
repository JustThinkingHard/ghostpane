#include "net.h"
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

enum { TIMEOUT_MS = 5000 };

static int connectOne(const struct addrinfo *a) {
    int fd = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
    if (fd < 0) return -1;
    int flags = fcntl(fd, F_GETFL), error = 0;
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    if (connect(fd, a->ai_addr, a->ai_addrlen) != 0) {
        error = errno;
        if (error == EINPROGRESS) {
            struct pollfd p = {.fd = fd, .events = POLLOUT};
            socklen_t len = sizeof error;
            if (poll(&p, 1, TIMEOUT_MS) != 1)
                error = ETIMEDOUT;
            else if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &len) != 0)
                error = errno;
        }
    }
    if (error) {
        close(fd);
        errno = error;
        return -1;
    }
    fcntl(fd, F_SETFL, flags);
    return fd;
}

static bool readHello(int fd, Monitor *m) {
    char line[128];
    size_t n = 0;
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    time_t deadline = now.tv_sec + TIMEOUT_MS / 1000;
    while (n < sizeof line - 1) {
        struct pollfd p = {.fd = fd, .events = POLLIN};
        clock_gettime(CLOCK_MONOTONIC, &now);
        if (now.tv_sec > deadline || poll(&p, 1, 1000) < 0) return false;
        if (!p.revents) continue;
        if (recv(fd, line + n, 1, 0) != 1) return false;
        if (line[n] == '\n') break;
        n++;
    }
    line[n] = '\0';
    return sscanf(line, "GHOSTPANE 1 %5u %5u %lf", &m->width, &m->height, &m->hz) == 3;
}

int netConnect(const char *host, const char *port, Monitor *monitor, char *err, size_t errSize) {
    struct addrinfo hints = {.ai_socktype = SOCK_STREAM}, *list = NULL;
    int rc = getaddrinfo(host, port, &hints, &list);
    if (rc != 0) {
        snprintf(err, errSize, "cannot resolve '%s': %s", host, gai_strerror(rc));
        return -1;
    }
    int fd = -1;
    for (struct addrinfo *a = list; a && fd < 0; a = a->ai_next) fd = connectOne(a);
    int error = errno;
    freeaddrinfo(list);
    if (fd < 0) {
        const char *hint = "";
        if (error == ECONNREFUSED || error == ETIMEDOUT)
            hint = "\n  Is receiver.ps1 running, and allowed through the Windows firewall?";
        else if (error == EHOSTUNREACH)
            hint = "\n  Same network? Is your terminal allowed in System Settings > Privacy & Security > Local Network?";
        snprintf(err, errSize, "cannot connect to %s:%s: %s%s", host, port, strerror(error), hint);
        return -1;
    }

    if (!readHello(fd, monitor)) {
        snprintf(err, errSize, "%s:%s did not describe its monitor; is it running receiver.ps1?", host, port);
        close(fd);
        return -1;
    }

    int on = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof on);
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    // Small on purpose: a deep buffer would hide congestion and add latency.
    int size = 128 * 1024;
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, sizeof size);
    struct timeval timeout = {.tv_sec = 5};
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout);
    return fd;
}

int netSend(int fd, const void *data, size_t size) {
    const char *p = data;
    while (size) {
        ssize_t n = send(fd, p, size, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) return errno == EAGAIN ? ETIMEDOUT : errno;
        p += n;
        size -= (size_t)n;
    }
    return 0;
}
