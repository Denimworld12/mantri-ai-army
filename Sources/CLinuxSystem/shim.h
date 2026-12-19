// What MantriCore needs on Linux that Swift's own Glibc module does not
// give it. Built only on Linux; see Package.swift.
#ifndef MANTRI_CLINUXSYSTEM_H
#define MANTRI_CLINUXSYSTEM_H

// The system's SQLite, which the Mac's SDK has as the SQLite3 module.
// Ubuntu: libsqlite3-dev.
#include <sqlite3.h>

#include <linux/fs.h>
#include <sys/ioctl.h>

// Makes `target` share `source`'s data on the disk, as the Mac's
// clonefile does for one file. Returns 0, or -1 with errno set. Fails
// with EOPNOTSUPP, EXDEV or EINVAL where the disk cannot share data
// (ext4, which WSL2 uses, cannot). `ioctl` takes a variable number of
// arguments, which Swift cannot call, hence this.
static inline int mantri_clone_file(int target, int source) {
    return ioctl(target, FICLONE, source);
}

#include <sys/socket.h>

// Glibc declares accept4 only for _GNU_SOURCE, which Swift's Glibc module
// is not built with; this is its declaration there.
int accept4(int listener, struct sockaddr *address, socklen_t *length, int flags);

// Takes a waiting connection on `listener`, already marked to be closed in
// any program started from this process: in one step, so no thread can
// start a program between the two. Returns the connection, or -1 with
// errno set.
static inline int mantri_accept_closed_on_exec(int listener) {
    return accept4(listener, 0, 0, SOCK_CLOEXEC);
}

#endif
