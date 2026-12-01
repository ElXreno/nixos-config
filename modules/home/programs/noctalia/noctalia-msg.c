#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

static int write_all(int fd, const char *buf, size_t len) {
    while (len > 0) {
        ssize_t n = write(fd, buf, len);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            return -1;
        }
        buf += n;
        len -= (size_t)n;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2)
        return 1;

    const char *runtime = getenv("XDG_RUNTIME_DIR");
    if (!runtime || !runtime[0])
        runtime = "/tmp";
    const char *display = getenv("WAYLAND_DISPLAY");
    if (!display || !display[0])
        display = "wayland-0";

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    int path_len = snprintf(addr.sun_path, sizeof(addr.sun_path),
                            "%s/noctalia-%s.sock", runtime, display);
    if (path_len < 0 || (size_t)path_len >= sizeof(addr.sun_path))
        return 1;

    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0)
        return 1;

    struct timeval tv = { .tv_sec = 2, .tv_usec = 0 };
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return 1;
    }

    char cwd[PATH_MAX];
    if (getcwd(cwd, sizeof(cwd)) && cwd[0] == '/') {
        if (write_all(fd, cwd, strlen(cwd)) < 0 || write_all(fd, "\x1e", 1) < 0) {
            close(fd);
            return 1;
        }
    }

    for (int i = 1; i < argc; i++) {
        if (i > 1 && write_all(fd, " ", 1) < 0) {
            close(fd);
            return 1;
        }
        if (write_all(fd, argv[i], strlen(argv[i])) < 0) {
            close(fd);
            return 1;
        }
    }

    if (shutdown(fd, SHUT_WR) < 0) {
        close(fd);
        return 1;
    }

    char buf[4096];
    char prefix[6];
    size_t prefix_len = 0;
    for (;;) {
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n < 0) {
            if (errno == EINTR)
                continue;
            close(fd);
            return 1;
        }
        if (n == 0)
            break;
        if (prefix_len < sizeof(prefix)) {
            size_t take = sizeof(prefix) - prefix_len;
            if ((size_t)n < take)
                take = (size_t)n;
            memcpy(prefix + prefix_len, buf, take);
            prefix_len += take;
        }
        if (write_all(STDOUT_FILENO, buf, (size_t)n) < 0) {
            close(fd);
            return 1;
        }
    }

    close(fd);
    return (prefix_len == sizeof(prefix) && memcmp(prefix, "error:", 6) == 0) ? 1 : 0;
}
