#include <errno.h>
#include <fcntl.h>
#include <mtd/ubi-user.h>
#include <netinet/in.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

static int transfer(int input, int volume, int64_t remaining) {
    char buffer[16384];
    while (remaining > 0) {
        const size_t size = remaining > (int64_t)sizeof buffer ? sizeof buffer : (size_t)remaining;
        ssize_t count = read(input, buffer, size);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return -1;
        ssize_t offset = 0;
        while (offset < count) {
            ssize_t written = write(volume, buffer + offset, (size_t)(count - offset));
            if (written < 0 && errno == EINTR) continue;
            if (written <= 0) return -1;
            offset += written;
        }
        remaining -= count;
    }
    ssize_t extra;
    do {
        extra = read(input, buffer, 1);
    } while (extra < 0 && errno == EINTR);
    return extra == 0 ? 0 : -1;
}

static int accept_adb_stream(void) {
    const struct sockaddr_in address = {
        .sin_family = AF_INET,
        .sin_port = htons(48711),
        .sin_addr.s_addr = htonl(INADDR_LOOPBACK),
    };
    int listener = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (listener < 0) return -1;
    int enabled = 1;
    int input = -1;
    if (setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &enabled, sizeof enabled) == 0 &&
        bind(listener, (const struct sockaddr *)&address, sizeof address) == 0 &&
        listen(listener, 1) == 0) {
        input = accept(listener, NULL, NULL);
    }
    int error = errno;
    close(listener);
    errno = error;
    return input;
}

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    char *end = NULL;
    errno = 0;
    const int64_t bytes = strtoll(argv[2], &end, 10);
    if (errno || !end || *end || bytes <= 0 || bytes > 44695552) return 2;
    alarm(180);
    const int input = accept_adb_stream();
    if (input < 0) {
        perror("ADB loopback stream");
        return 1;
    }
    int volume = open(argv[1], O_RDWR | O_CLOEXEC);
    if (volume < 0 || ioctl(volume, UBI_IOCVOLUP, &bytes) < 0) {
        perror("UBI_IOCVOLUP");
        if (volume >= 0) close(volume);
        close(input);
        return 1;
    }
    if (send(input, "U", 1, MSG_NOSIGNAL) != 1) {
        close(input);
        close(volume);
        return 1;
    }
    const int failed = transfer(input, volume, bytes);
    close(input);
    if (close(volume) || failed) {
        fputs("UBI update stream length or write error\n", stderr);
        return 1;
    }
    return 0;
}
