#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/landlock.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

/* libseccomp's stable public C ABI, for distributions without its headers. */
struct comparison { unsigned arg, op; uint64_t mask, value; };
extern void *seccomp_init(uint32_t);
extern int seccomp_rule_add_array(void *, uint32_t, int, unsigned, const struct comparison *);
extern int seccomp_syscall_resolve_name(const char *);
extern int seccomp_load(void *);
extern void seccomp_release(void *);

static void check(int result, const char *what) {
    if (result < 0) { perror(what); _exit(125); }
}

static void limit(int resource, rlim_t maximum) {
    check(setrlimit(resource, &(struct rlimit){maximum, maximum}), "setrlimit");
}

static void allow(int rules, const char *path, uint64_t access) {
    int fd = open(path, O_PATH | O_CLOEXEC);
    check(fd, path);
    struct stat status;
    check(fstat(fd, &status), "fstat");
    if (!S_ISDIR(status.st_mode)) access &= 7;
    struct landlock_path_beneath_attr rule = { .allowed_access = access, .parent_fd = fd };
    check(syscall(SYS_landlock_add_rule, rules, LANDLOCK_RULE_PATH_BENEATH, &rule, 0), path);
    close(fd);
}

static void deny_num(void *policy, int number, int err, const struct comparison *cmp) {
    if (number >= 0)
        check(seccomp_rule_add_array(policy, 0x00050000 | err, number, cmp != NULL, cmp),
              "seccomp_rule_add_array");
}

static void deny(void *policy, const char *name, const struct comparison *cmp) {
    deny_num(policy, seccomp_syscall_resolve_name(name), EPERM, cmp);
}

static void restrict_process(int abi) {
    void *policy = seccomp_init(0x7fff0000);
    if (!policy) _exit(125);
    const char *blocked[] = {
        "chmod", "fchmod", "fchmodat", "fchmodat2", "chown", "lchown", "fchown", "fchownat",
        "utime", "utimes", "utimensat", "futimesat", "setxattr", "lsetxattr", "fsetxattr",
        "removexattr", "lremovexattr", "fremovexattr", "mknod", "mknodat",
        "getxattr", "lgetxattr", "fgetxattr", "listxattr", "llistxattr", "flistxattr",
        "socket", "bind", "connect", "listen", "accept", "accept4",
        "ptrace", "process_vm_readv", "process_vm_writev", "process_madvise", "process_mrelease",
        "pidfd_open", "pidfd_getfd", "pidfd_send_signal", "kill", "tkill", "tgkill",
        "rt_sigqueueinfo", "rt_tgsigqueueinfo", "setsid", "setpgid", "mount", "umount2",
        "pivot_root", "chroot", "move_mount", "fsopen", "fsconfig", "fsmount", "fspick", "open_tree",
        "mount_setattr", "unshare", "setns", "io_uring_setup", "io_uring_enter", "io_uring_register",
        "open_by_handle_at", "bpf", "perf_event_open", "add_key", "request_key", "keyctl",
        "mq_open", "mq_unlink", "execveat", "memfd_create", "shmget", "shmat", "shmctl",
        "msgget", "msgsnd", "msgrcv", "msgctl", "semget", "semop", "semtimedop", "semctl", "setpriority"
    };
    for (size_t i = 0; i < sizeof blocked / sizeof *blocked; ++i) deny(policy, blocked[i], NULL);
    const int metadata[] = {452, 463, 464, 465, 466, 469};
    for (size_t i = 0; i < sizeof metadata / sizeof *metadata; ++i)
        deny_num(policy, metadata[i], EPERM, NULL);
    deny(policy, "socketpair", &(struct comparison){0, 1, AF_UNIX, 0});
    deny(policy, "ioctl", &(struct comparison){1, 1, FIONBIO, 0});
    deny(policy, "ioctl", &(struct comparison){0, 3, 2, 0});
    deny_num(policy, seccomp_syscall_resolve_name("clone3"), ENOSYS, NULL);
    const uint64_t clone_flags[] = {0x80, 0x20000, 0x02000000, 0x04000000,
                                    0x08000000, 0x10000000, 0x20000000, 0x40000000};
    for (size_t i = 0; i < sizeof clone_flags / sizeof *clone_flags; ++i)
        deny(policy, "clone", &(struct comparison){0, 7, clone_flags[i], clone_flags[i]});
    const char *sched[] = {"prlimit64", "sched_setaffinity", "sched_setscheduler",
                           "sched_setparam", "sched_setattr"};
    for (size_t i = 0; i < sizeof sched / sizeof *sched; ++i)
        deny(policy, sched[i], &(struct comparison){0, 1, 0, 0});
    deny(policy, "ioprio_set", &(struct comparison){1, 1, 0, 0});
    if (abi < 3) {
        deny(policy, "truncate", NULL);
        deny(policy, "openat2", NULL);
        deny(policy, "open", &(struct comparison){1, 7, O_ACCMODE | O_TRUNC, O_TRUNC});
        deny(policy, "openat", &(struct comparison){2, 7, O_ACCMODE | O_TRUNC, O_TRUNC});
    }
    check(seccomp_load(policy), "seccomp_load");
    seccomp_release(policy);
}

int main(int argc, char **argv) {
#if !defined(__x86_64__) && !defined(__aarch64__)
#error Supported Linux architectures are x86_64 and aarch64
#endif
    // timeout, source, sysroot, toolchain, charon, driver, aeneas, then command.
    if (argc < 9) return 125;
    const unsigned timeout = strtoul(argv[1], NULL, 10);
    if (timeout < 1 || timeout > 3600) return 125;
    check(setsid(), "setsid");
    sigset_t signals, previous;
    sigemptyset(&signals);
    sigaddset(&signals, SIGALRM);
    sigaddset(&signals, SIGCHLD);
    check(sigprocmask(SIG_BLOCK, &signals, &previous), "sigprocmask");
    pid_t pid = fork();
    check(pid, "fork");
    if (pid != 0) {
        if (setpgid(pid, pid) < 0 && errno != EACCES)
            check(-1, "setpgid");
        alarm(timeout);
        siginfo_t status = {0};
        while (status.si_pid == 0) {
            int signal = sigwaitinfo(&signals, NULL);
            if (signal < 0 && errno == EINTR) continue;
            check(signal, "sigwaitinfo");
            if (signal == SIGALRM) {
                fputs("Compiler sandbox timed out\n", stderr);
                break;
            }
            check(waitid(P_PID, pid, &status, WEXITED | WNOWAIT | WNOHANG), "waitid");
        }
        // Keep the child unreaped until its helpers have been stopped.
        kill(-pid, SIGKILL);
        check(waitpid(pid, NULL, 0), "waitpid");
        return status.si_code == CLD_EXITED ? status.si_status : 125;
    }
    check(setpgid(0, 0), "setpgid");
    check(sigprocmask(SIG_SETMASK, &previous, NULL), "sigprocmask");
    limit(RLIMIT_CORE, 0);
    limit(RLIMIT_FSIZE, 512UL << 20);
    limit(RLIMIT_CPU, timeout);
    int abi = syscall(SYS_landlock_create_ruleset, NULL, 0, LANDLOCK_CREATE_RULESET_VERSION);
    check(abi, "Landlock ABI");
    uint64_t mask = (1ULL << (abi >= 3 ? 15 : abi >= 2 ? 14 : 13)) - 1;
    struct landlock_ruleset_attr attr = {.handled_access_fs = mask};
    int rules = syscall(SYS_landlock_create_ruleset, &attr, sizeof attr, 0);
    check(rules, "landlock_create_ruleset");
    allow(rules, argv[2], 12);
    allow(rules, argv[3], 12);
    for (int i = 4; i <= 7; ++i) allow(rules, argv[i], 13);
    if (access("/usr/lib", F_OK) == 0) allow(rules, "/usr/lib", 13);
    if (access("/usr/lib64", F_OK) == 0) allow(rules, "/usr/lib64", 13);
    allow(rules, "/dev/urandom", 4);
    allow(rules, "/dev/null", 6);
    allow(rules, ".", 446 | (mask & ((1 << 13) | (1 << 14))));
    check(prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0), "prctl");
    check(syscall(SYS_landlock_restrict_self, rules, 0), "landlock_restrict_self");
    close(rules);
    restrict_process(abi);
    execv(argv[8], argv + 8);
    check(-1, argv[8]);
}
