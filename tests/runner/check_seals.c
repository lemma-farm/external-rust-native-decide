#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

// Inspect the actual FFI descriptor, then hand it unchanged to the production runner.
int main(int argc, char **argv) {
    const int required = F_SEAL_WRITE | F_SEAL_GROW | F_SEAL_SHRINK | F_SEAL_SEAL;
    int seals = fcntl(STDIN_FILENO, F_GET_SEALS);
    if (argc != 3 || seals < 0 || (seals & required) != required ||
        pwrite(STDIN_FILENO, "x", 1, 0) != -1 || errno != EPERM) {
        fputs("Expected a sealed and immutable input\n", stderr);
        return 1;
    }
    execv(RUNNER, argv);
    perror("execv");
    return 1;
}
