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

#endif
