#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <node_api.h>
#include <signal.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

#include "resource_profile.h"

#if defined(__x86_64__)
#define HOST_ARCH AUDIT_ARCH_X86_64
#elif defined(__aarch64__)
#define HOST_ARCH AUDIT_ARCH_AARCH64
#else
#error "Unsupported Linux seccomp architecture"
#endif

#define LOAD(field) BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, field))
#define EQ(value, yes, no) BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, value, yes, no)
#define RET(value) BPF_STMT(BPF_RET | BPF_K, value)
#define ALLOW RET(SECCOMP_RET_ALLOW)
#define DENY RET(SECCOMP_RET_ERRNO | EPERM)
#define CALL(name) EQ(SYS_##name, 0, 1), ALLOW

static napi_value limit(napi_env env, napi_callback_info info) {
    (void)info;
    struct rlimit address_space = {WASM_MAX_ADDRESS_SPACE, WASM_MAX_ADDRESS_SPACE};
    struct rlimit cpu = {WASM_CPU_SECONDS, WASM_CPU_SECONDS};
    struct rlimit no_core = {0, 0};
    struct sigevent kill_signal = { .sigev_notify = SIGEV_SIGNAL, .sigev_signo = SIGKILL };
    struct itimerspec deadline = { .it_value = { .tv_sec = WASM_WALL_SECONDS } };
    timer_t timer;
    if (setrlimit(RLIMIT_AS, &address_space) ||
        setrlimit(RLIMIT_CPU, &cpu) ||
        setrlimit(RLIMIT_CORE, &no_core) ||
        prctl(PR_SET_DUMPABLE, 0, 0, 0, 0) ||
        timer_create(CLOCK_MONOTONIC, &kill_signal, &timer) ||
        timer_settime(timer, 0, &deadline, NULL)) {
        napi_throw_error(env, NULL, "Could not set sandbox resource limits");
    }
    return NULL;
}

static napi_value isolate(napi_env env, napi_callback_info info) {
    (void)info;
    const struct sock_filter architecture[] = {
        LOAD(arch),
        EQ(HOST_ARCH, 1, 0),
        RET(SECCOMP_RET_KILL_PROCESS),
    };
    const struct sock_filter runtime[] = {
        LOAD(nr),
        EQ(SYS_write, 0, 4),
        LOAD(args[0]),
        EQ(STDOUT_FILENO, 1, 0),
        DENY,
        ALLOW,
        EQ(SYS_mmap, 0, 4),
        LOAD(args[3]),
        BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, MAP_ANONYMOUS, 1, 0),
        DENY,
        ALLOW,
        EQ(SYS_madvise, 0, 5),
        LOAD(args[2]),
        EQ(MADV_DONTNEED, 2, 0),
        EQ(MADV_DONTFORK, 1, 0),
        DENY,
        ALLOW,
        CALL(munmap),
        CALL(mprotect),
        CALL(brk),
        CALL(futex),
        EQ(SYS_clock_gettime, 0, 4),
        LOAD(args[0]),
        BPF_JUMP(BPF_JMP | BPF_JGT | BPF_K, CLOCK_BOOTTIME, 0, 1),
        DENY,
        ALLOW,
        CALL(getpid),
        CALL(gettid),
        CALL(rt_sigaction),
        CALL(rt_sigprocmask),
        CALL(rt_sigreturn),
        CALL(sigaltstack),
        CALL(exit),
        CALL(exit_group),
        DENY,
    };
    enum { max_event_fds = 64, event_rule_len = 10 };
    struct sock_filter rules[sizeof(architecture) / sizeof(*architecture) +
                             max_event_fds * event_rule_len + sizeof(runtime) / sizeof(*runtime)];
    memcpy(rules, architecture, sizeof(architecture));
    size_t length = sizeof(architecture) / sizeof(*architecture);
    DIR *descriptors = opendir("/proc/self/fd");
    if (!descriptors) {
        napi_throw_error(env, NULL, "Could not enumerate private runtime descriptors");
        return NULL;
    }

    // The launcher closes inherited descriptors above stderr. Node uses private
    // wakeup and poll descriptors, which seccomp prevents replacing or extending.
    unsigned event_fds = 0;
    const char event_name[] = "anon_inode:[eventfd]";
    const char poll_name[] = "anon_inode:[eventpoll]";
    struct dirent *entry;
    while ((entry = readdir(descriptors)) != NULL) {
        char target[sizeof(poll_name)];
        ssize_t size = readlinkat(dirfd(descriptors), entry->d_name, target, sizeof(target));
        int is_event = size == (ssize_t)(sizeof(event_name) - 1) &&
                       memcmp(target, event_name, sizeof(event_name) - 1) == 0;
        int is_poll = size == (ssize_t)(sizeof(poll_name) - 1) &&
                      memcmp(target, poll_name, sizeof(poll_name) - 1) == 0;
        if (!is_event && !is_poll)
            continue;
        unsigned long fd = strtoul(entry->d_name, NULL, 10);
        if (fd <= STDERR_FILENO)
            continue;
        if (++event_fds > max_event_fds) {
            closedir(descriptors);
            napi_throw_error(env, NULL, "Too many private runtime descriptors");
            return NULL;
        }
        if (is_event) {
            const struct sock_filter event_policy[event_rule_len] = {
                LOAD(nr),
                EQ(SYS_read, 5, 0),
                EQ(SYS_write, 0, 7),
                LOAD(args[2]),
                EQ(8, 0, 5),
                BPF_STMT(BPF_LD | BPF_W | BPF_ABS,
                         offsetof(struct seccomp_data, args[2]) + sizeof(__u32)),
                EQ(0, 0, 3),
                LOAD(args[0]),
                EQ(fd, 0, 1),
                ALLOW,
            };
            memcpy(rules + length, event_policy, sizeof(event_policy));
            length += event_rule_len;
        } else {
            const struct sock_filter poll_policy[] = {
                LOAD(nr),
                EQ(SYS_epoll_pwait, 0, 3),
                LOAD(args[0]),
                EQ(fd, 0, 1),
                ALLOW,
            };
            memcpy(rules + length, poll_policy, sizeof(poll_policy));
            length += sizeof(poll_policy) / sizeof(*poll_policy);
        }
    }
    closedir(descriptors);
    memcpy(rules + length, runtime, sizeof(runtime));
    length += sizeof(runtime) / sizeof(*runtime);
    struct sock_fprog filter = {
        .len = length,
        .filter = rules,
    };
    // A positive TSYNC return identifies a thread the kernel did not isolate.
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) ||
        syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER, SECCOMP_FILTER_FLAG_TSYNC, &filter) != 0) {
        napi_throw_error(env, NULL, "Could not apply seccomp to every runtime thread");
    }
    return NULL;
}

static napi_value finish(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value buffer;
    void *data;
    size_t length;
    if (napi_get_cb_info(env, info, &argc, &buffer, NULL, NULL) != napi_ok ||
        argc != 1 || napi_get_buffer_info(env, buffer, &data, &length) != napi_ok)
        _exit(1);

    const unsigned char *next = data;
    while (length) {
        ssize_t wrote = write(STDOUT_FILENO, next, length);
        if (wrote < 0 && errno == EINTR)
            continue;
        if (wrote <= 0)
            _exit(1);
        next += wrote;
        length -= (size_t)wrote;
    }
    _exit(0);
}

static napi_value fail(napi_env env, napi_callback_info info) {
    (void)env;
    (void)info;
    _exit(1);
}

NAPI_MODULE_INIT() {
    napi_value input_limit;
    napi_property_descriptor exports_list[] = {
        { .utf8name = "limit", .method = limit },
        { .utf8name = "isolate", .method = isolate },
        { .utf8name = "finish", .method = finish },
        { .utf8name = "fail", .method = fail },
    };
    if (napi_define_properties(env, exports, sizeof(exports_list) / sizeof(exports_list[0]),
                               exports_list) != napi_ok ||
        napi_create_uint32(env, WASM_MAX_INPUT, &input_limit) != napi_ok ||
        napi_set_named_property(env, exports, "inputLimit", input_limit) != napi_ok)
        return NULL;
    return exports;
}
