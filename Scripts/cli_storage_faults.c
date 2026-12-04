// Private fixtures for cli_storage.py. Each fault is scoped to an exact test destination.
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define INTERPOSE(replacement, original) \
    __attribute__((used, section("__DATA,__interpose"))) \
    static const struct { const void *replacement_fn; const void *original_fn; } hook_##original = \
        { (const void *)&replacement, (const void *)&original }

static int action(const char *name) {
    const char *value = getenv("LUTTY_STORAGE_FAULT");
    return value && !strcmp(value, name);
}

static int target(const char *path) {
    const char *destination = getenv("LUTTY_STORAGE_TARGET");
    return path && destination && !strcmp(path, destination);
}

static int target_fd(int fd) {
    char path[PATH_MAX];
    return fcntl(fd, F_GETPATH, path) == 0 && target(path);
}

static int fixture_mkdir(const char *path, mode_t mode) {
    const char *destination = getenv("LUTTY_STORAGE_TARGET");
    const char *separator = destination ? strrchr(destination, '/') : NULL;
    if (separator && (action("space") || action("quota"))) {
        size_t parent = (size_t)(separator - destination + 1);
        if (!strncmp(path, destination, parent) && !strncmp(path + parent, ".lutty-job-", 11)) {
            errno = action("quota") ? EDQUOT : ENOSPC;
            return -1;
        }
    }
    return mkdir(path, mode);
}
INTERPOSE(fixture_mkdir, mkdir);

static int fixture_rename(const char *from, const char *to, unsigned int flags) {
    if (!target(to) || flags != RENAME_EXCL) return renamex_np(from, to, flags);
    if (action("rename-crash")) {
        if (renamex_np(from, to, flags) == 0) _exit(87);
        return -1;
    }
    if (action("unrelated-crash") || action("collision")) {
        const int occupied = open(to, O_WRONLY | O_CREAT | O_EXCL, 0600);
        if (occupied < 0) _exit(88);
        if (action("unrelated-crash")) {
            struct stat info;
            if (stat(from, &info) != 0 || ftruncate(occupied, info.st_size) != 0) _exit(88);
            close(occupied);
            _exit(87);
        }
        if (write(occupied, "keep", 4) != 4) _exit(88);
        close(occupied);
    }
    errno = ENOTSUP;
    return -1;
}
INTERPOSE(fixture_rename, renamex_np);

static ssize_t fixture_write(int fd, const void *bytes, size_t count) {
    if ((action("short-crash") || action("partial")) && target_fd(fd)) {
        if (count < 2 || lseek(fd, 0, SEEK_CUR) != 0) {
            errno = ENOSPC;
            return -1;
        }
        ssize_t written = write(fd, bytes, count / 2);
        if (action("short-crash")) {
            close(fd);
            _exit(written > 0 ? 87 : 88);
        }
        return written;
    }
    return write(fd, bytes, count);
}
INTERPOSE(fixture_write, write);

static int fixture_close(int fd) {
    if (action("copy-crash") && target_fd(fd)) {
        // The real copy has already written every byte and flushed its descriptor.
        _exit(close(fd) == 0 ? 87 : 88);
    }
    return close(fd);
}
INTERPOSE(fixture_close, close);

static int fixture_fstat(int fd, struct stat *info) {
    int result = fstat(fd, info);
    if (result == 0 && action("observe") && target_fd(fd)) {
        const char *marker = getenv("LUTTY_STORAGE_MARKER");
        if (marker) {
            const int seen = open(marker, O_WRONLY | O_CREAT | O_EXCL, 0600);
            if (seen >= 0) close(seen);
        }
    }
    return result;
}
INTERPOSE(fixture_fstat, fstat);
