#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <lean/lean.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

#include "resource_profile.h"

/* The registered artifacts target wasm64; Aeneas takes usize from Lean's host. */
_Static_assert(sizeof(void *) == 8 && sizeof(size_t) == 8,
               "The wasm64 external Rust binding requires 64-bit Lean");

#ifndef AENEAS_WASM_RUNNER
#error "Define AENEAS_WASM_RUNNER as the absolute path of the trusted runner"
#endif

static _Noreturn void fail(const char *message) {
    fprintf(stderr, "external_rust_via_aeneas: %s\n", message);
    fflush(stderr);
    _Exit(EXIT_FAILURE);
}

LEAN_EXPORT lean_object *lean_external_rust_via_aeneas(
    b_lean_obj_arg wasm, b_lean_obj_arg digest, b_lean_obj_arg input, uint8_t bytes_mode
) {
    const char *path = lean_string_cstr(wasm);
    const char *hash = lean_string_cstr(digest);
    if (path[0] != '/' || strlen(path) + 1 != lean_string_size(wasm))
        fail("expected an absolute Wasm path without NUL bytes");
    if (lean_string_size(digest) != 65 || strspn(hash, "0123456789abcdef") != 64)
        fail("expected a lowercase SHA-256 digest (64 hex digits)");

    size_t input_size = lean_sarray_size(input);
    if (input_size > WASM_MAX_INPUT)
        fail("input exceeds the runner profile limit");

    // A seekable input avoids the deadlock and SIGPIPE cases of two pipes.
    int input_fd = memfd_create("external_rust_via_aeneas", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    if (input_fd < 0)
        fail("could not create input file");
    for (size_t offset = 0; offset < input_size;) {
        ssize_t n = write(input_fd, lean_sarray_cptr(input) + offset, input_size - offset);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            fail("could not write input file");
        offset += (size_t)n;
    }
    if (fcntl(input_fd, F_ADD_SEALS,
              F_SEAL_WRITE | F_SEAL_GROW | F_SEAL_SHRINK | F_SEAL_SEAL) < 0)
        fail("could not seal input file");
    if (lseek(input_fd, 0, SEEK_SET) < 0)
        fail("could not rewind input file");

    int output[2];
    posix_spawn_file_actions_t actions;
    const char *runner = AENEAS_WASM_RUNNER;
    if (runner[0] != '/')
        fail("runner path must be absolute");
    if (pipe2(output, O_CLOEXEC) < 0 ||
        posix_spawn_file_actions_init(&actions) ||
        posix_spawn_file_actions_adddup2(&actions, input_fd, STDIN_FILENO) ||
        posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO) ||
        posix_spawn_file_actions_addclosefrom_np(&actions, STDERR_FILENO + 1))
        fail("could not set up runner process");

    char *argv[] = {(char *)runner, (char *)path, (char *)hash,
                    bytes_mode ? "bytes" : NULL, NULL};
    char *env[] = {NULL};
    pid_t pid;
    if (posix_spawn(&pid, runner, &actions, NULL, argv, env))
        fail("could not start the pinned runner");
    posix_spawn_file_actions_destroy(&actions);
    close(input_fd);
    close(output[1]);

    size_t limit = bytes_mode ? WASM_MAX_OUTPUT : 1;
    size_t used = 0;
    size_t capacity = 0;
    uint8_t *result = NULL;
    const char *error = NULL;
    uint8_t chunk[8192];
    for (;;) {
        ssize_t n = read(output[0], chunk, sizeof chunk);
        if (n < 0 && errno == EINTR)
            continue;
        if (n == 0)
            break;
        if (n < 0 || (size_t)n > limit - used) {
            error = "invalid runner output";
            break;
        }
        size_t next = used + (size_t)n;
        if (next > capacity) {
            size_t grown = capacity * 2;
            capacity = grown < next ? next : grown;
            if (capacity > limit)
                capacity = limit;
            uint8_t *buffer = realloc(result, capacity);
            if (!buffer) {
                error = "could not allocate runner output";
                break;
            }
            result = buffer;
        }
        memcpy(result + used, chunk, (size_t)n);
        used = next;
    }
    close(output[0]);
    if (error)
        kill(pid, SIGKILL);
    int status;
    pid_t waited;
    do {
        waited = waitpid(pid, &status, 0);
    } while (waited < 0 && errno == EINTR);
    if (error)
        fail(error);
    if (waited != pid || !WIFEXITED(status) || WEXITSTATUS(status) != 0)
        fail("runner did not exit successfully");
    if (!bytes_mode && (used != 1 || result[0] > 1))
        fail("expected one Boolean byte from the runner");

    lean_object *value = lean_alloc_sarray(1, used, used);
    if (used != 0)
        memcpy(lean_sarray_cptr(value), result, used);
    free(result);
    return value;
}
