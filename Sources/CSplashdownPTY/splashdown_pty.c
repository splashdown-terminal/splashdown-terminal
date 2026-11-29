#include "splashdown_pty.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>
#include <util.h>

pid_t splashdown_spawn_pty(const char *path,
                        char *const argv[],
                        char *const envp[],
                        const char *cwd,
                        unsigned short cols,
                        unsigned short rows,
                        int *master_out) {
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = cols;
    ws.ws_row = rows;

    // Highest descriptor number to close in the child, worked out before fork
    // (sysconf is not async-signal-safe). Bounded so a huge limit stays quick.
    long open_max = sysconf(_SC_OPEN_MAX);
    // -1 means no limit. Never fewer than 4096, in case the limit was lowered after descriptors were opened.
    if (open_max < 0 || open_max > 65536) { open_max = 65536; }
    if (open_max < 4096) { open_max = 4096; }
    int fd_limit = (int)open_max;

    int master = -1;
    pid_t pid = forkpty(&master, NULL, NULL, &ws);
    if (pid < 0) {
        return -1;
    }
    if (pid == 0) {
        // Child: only async-signal-safe calls from here until exec.
        struct termios tio;
        if (tcgetattr(STDIN_FILENO, &tio) == 0) {
            tio.c_iflag |= IUTF8;
            tcsetattr(STDIN_FILENO, TCSANOW, &tio);
        }
        if (cwd != NULL && chdir(cwd) != 0) {
            const char *home = NULL;
            for (char *const *e = envp; e != NULL && *e != NULL; e++) {
                if (strncmp(*e, "HOME=", 5) == 0) { home = *e + 5; break; }
            }
            if (home != NULL) { (void)chdir(home); }
        }
        // Restore default signal dispositions and an empty mask for the child.
        sigset_t empty;
        sigemptyset(&empty);
        sigprocmask(SIG_SETMASK, &empty, NULL);
        for (int sig = 1; sig < NSIG; sig++) {
            signal(sig, SIG_DFL);
        }
        // Do not leak the daemon's descriptors into the shell.
        for (int fd = 3; fd < fd_limit; fd++) {
            close(fd);
        }
        execve(path, argv, envp);
        _exit(127);
    }
    int flags = fcntl(master, F_GETFD);
    if (flags >= 0) {
        fcntl(master, F_SETFD, flags | FD_CLOEXEC);
    }
    *master_out = master;
    return pid;
}

int splashdown_pty_resize(int master, unsigned short cols, unsigned short rows) {
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = cols;
    ws.ws_row = rows;
    return ioctl(master, TIOCSWINSZ, &ws);
}

pid_t splashdown_pty_foreground_pgrp(int master) {
    return tcgetpgrp(master);
}

int splashdown_decode_wait_status(int status) {
    if (WIFEXITED(status)) {
        return WEXITSTATUS(status);
    }
    if (WIFSIGNALED(status)) {
        return 128 + WTERMSIG(status);
    }
    return -1;
}
