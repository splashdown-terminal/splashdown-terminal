#ifndef SPLASHDOWN_PTY_H
#define SPLASHDOWN_PTY_H
#include <sys/types.h>

/// Forks a child attached to a new pseudo terminal and execs `path`.
/// Returns the child pid (>0) and stores the master fd in `master_out`,
/// or returns -1 with errno set. `cwd` may be NULL.
pid_t splashdown_spawn_pty(const char *path,
                        char *const argv[],
                        char *const envp[],
                        const char *cwd,
                        unsigned short cols,
                        unsigned short rows,
                        int *master_out);

/// Sets the window size of the pty behind `master`. Returns 0 on success.
int splashdown_pty_resize(int master, unsigned short cols, unsigned short rows);

/// Pid of the foreground process group of the pty, or -1.
pid_t splashdown_pty_foreground_pgrp(int master);

/// Decodes a wait status: exit code for normal exit, 128+signal when signalled.
int splashdown_decode_wait_status(int status);
#endif
