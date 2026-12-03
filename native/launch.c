#define _GNU_SOURCE
#include <limits.h>
#include <stdio.h>
#include <sys/syscall.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 2)
        return 2;
    // Node's private event descriptors must never come from the caller.
    if (syscall(SYS_close_range, 3U, UINT_MAX, 0) != 0) {
        perror("close_range");
        return 1;
    }
    char *env[] = {NULL};
    execve(argv[1], argv + 1, env);
    perror("execve");
    return 1;
}
