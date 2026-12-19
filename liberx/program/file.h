/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef LIBERX_PROGRAM_FILE_H
#define LIBERX_PROGRAM_FILE_H

/*
 * liberx's file client (docs/design-files.md, "Native clients: liberx's
 * file client"; docs/design-programs.md, "Descriptors and files"): a file
 * object of the descriptor table (fd.h) names an open of the program's
 * handler, the number the handler gave at its open, which names an
 * open-file description in the session.  The handler keeps the program's
 * namespace, working directory, descriptions and their offsets; liberx
 * keeps no path, fid or offset, so several descriptors share one object
 * and dup costs no request.  Every call here is a request on the program's
 * channel (channel.h) whose reply its thread waits for, and the bytes of a
 * read or a write move through a slot of the data area (data.h), never
 * across the channel.  Only workers make these calls; the event executor
 * never holds a file.
 *
 * A request the channel cannot carry, and a reply that breaks the
 * protocol's rules (a count past the one asked for, or a write that took
 * nothing), fail with -EIO.  An
 * error the handler answers is returned as its negative errno, whose number
 * the ABI's errno table gives as musl's errno.h does.
 */

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>
#include <sys/uio.h>

#include "liberx/program/fd.h"

/*
 * Linux's *at flags that musl defines and a host build's own headers may lack:
 * there, values no host flag takes, so the host tests reach the same paths.
 */
#ifndef AT_EMPTY_PATH
#define AT_EMPTY_PATH	0x10000
#endif
#ifndef AT_NO_AUTOMOUNT
#define AT_NO_AUTOMOUNT	0x20000
#endif

/*
 * A file: the table's object head, first, and its open, named by its way
 * (docs/design-file-requests.md, "The handler's places"), which the side
 * that answered the open fixes: an open of the core, the 64-bit number of
 * the image's open table, its index in the low half and its generation,
 * never 0, in the high, which only the gate carries; or an open of the
 * handler, the 16-bit number the handler gave, which the channel carries,
 * and fstat's getattr record through the gate, where a number of
 * generation 0, which no open of the core has, goes on to the handler.
 */
typedef enum erx_prog_file_way {
	ERX_PROG_FILE_HANDLER,
	ERX_PROG_FILE_CORE
} erx_prog_file_way_t;

typedef struct erx_prog_file {
	erx_prog_obj_t	 obj;
	erx_prog_file_way_t way;
	uint64_t	 open;
	int		 access;	/* O_RDONLY, O_WRONLY or O_RDWR, which F_GETFL reads */
} erx_prog_file_t;

_Static_assert(offsetof(erx_prog_file_t, obj) == 0, "a file's table head is its first member");

/* The file obj heads; obj is of kind ERX_PROG_OBJ_FILE. */
static inline erx_prog_file_t *
erx_prog_file_of(erx_prog_obj_t *obj)
{
	return ((erx_prog_file_t *)obj);
}

/*
 * openat(dirfd, path, flags, mode): a request to open path, or with O_CREAT
 * to create it with mode less the program's umask, then a file object in
 * the lowest empty slot.  The slot's number, or a negative errno:
 *
 * - -EFAULT for a NULL path, -ENOENT for an empty one and -ENAMETOOLONG for
 *   one of more than ERX_PROG_PATH_MAX bytes before its NUL;
 * - for a relative path, -EBADF when dirfd is neither AT_FDCWD nor a
 *   descriptor the table holds, -ENOTDIR when it holds no open of the
 *   handler's, and otherwise the handler's answer for an open that is no
 *   directory; an absolute path ignores dirfd;
 * - -EINVAL for the access mode O_WRONLY | O_RDWR and for any flag the
 *   handler's request cannot carry, O_PATH among them;
 * - the handler's errno for a refused open;
 * - -ENOMEM when no memory holds the object, and -EMFILE when the table has
 *   no empty slot, both before any request, so the open is never made.
 *
 * O_CLOEXEC and O_NOCTTY change nothing a file's open sends (O_CLOEXEC is
 * the table's), and O_LARGEFILE is every open's on a 64-bit target.
 */
int	erx_prog_file_openat(int dirfd, const char *path, int flags, mode_t mode);

/*
 * An open of path, absolute and at most ERX_PROG_PATH_MAX bytes, with flags
 * and mode under umask, as openat makes it, that no descriptor holds: 0
 * with the open's way and number in *way and *open, a handler's open or
 * the core open the handler made for one on /tmp, or a negative errno.  A
 * spawn's starter makes its child's addopens so (spawn_request.h) and lets
 * go of each with erx_prog_file_let_go.
 */
int	erx_prog_file_open_bare(const char *path, int flags, mode_t mode, uint16_t umask,
	    erx_prog_file_way_t *way, uint64_t *open);
/* Lets go of an open erx_prog_file_open_bare made, by its way: 0, or a negative errno. */
int	erx_prog_file_let_go(erx_prog_file_way_t way, uint64_t open);

/*
 * readv and writev of len bytes, 1 to SSIZE_MAX, the sum of the count
 * entries' lengths, at the description's offset: one data slot for the call
 * and a request for each part of at most ERX_PROG_DATA_SLOT_BYTES, each part
 * gathered from or scattered across as many entries as it spans, until a
 * part moves fewer bytes than it asked for.  So a read or write is one entry,
 * and a vector costs the requests of one buffer of its length.  The bytes
 * moved, or the first part's negative errno when none moved.
 */
ssize_t	erx_prog_file_readv(erx_prog_file_t *file, const struct iovec *iov, int count, size_t len);
ssize_t	erx_prog_file_writev(erx_prog_file_t *file, const struct iovec *iov, int count, size_t len);
/*
 * pread and pwrite: as read and write, at offset, 0 to OFF_MAX, and each
 * part after the bytes the parts before it moved, leaving the description's
 * offset where it was.  A part that would start past OFF_MAX is not made.
 */
ssize_t	erx_prog_file_pread(erx_prog_file_t *file, void *buf, size_t len, off_t offset);
ssize_t	erx_prog_file_pwrite(erx_prog_file_t *file, const void *buf, size_t len, off_t offset);
/*
 * mmap of a file (docs/design-programs.md, "Shared libraries and mappings of
 * files"): with MAP_PRIVATE, fresh memory of len bytes rounded up to pages,
 * filled by reading the file
 * from offset with pread at the call and then given prot, its address in
 * *addr.  A part of the mapping past the file's end reads as zeros.  0, or:
 *
 * - -ENODEV for MAP_SHARED or MAP_SHARED_VALIDATE, whatever else is asked,
 *   since a copy is not the file a shared mapping promises;
 * - -EINVAL for any other mapping type, a len of 0 and an offset that is
 *   negative or off a page;
 * - -EACCES for an open without read;
 * - -ENOTSUP for MAP_FIXED or any flag but MAP_NORESERVE, POSIX's answer for
 *   a MAP_FIXED the implementation does not support;
 * - -EOVERFLOW when offset plus len passes OFF_MAX;
 * - -ENOMEM when no memory holds the copy;
 * - the read's errno, -ENODEV for a directory's -EISDIR.
 *
 * PROT_EXEC never reaches it: erx_prog_fd_map_check refuses it first.
 */
int	erx_prog_file_map_copy(erx_prog_file_t *file, size_t len, int prot, int flags, off_t offset, void **addr);
/*
 * getdents64: {file, readdir, Open, Count, Slot} at the description's
 * position, which the handler moves past the entries it answers and lseek
 * sets, its packed entries converted into len bytes at buf
 * (liberx/program/dirent.h): the bytes written, 0 at the directory's end,
 * -EINVAL for a buffer below what one entry of a 255-byte name needs, or a
 * negative errno.
 */
ssize_t	erx_prog_file_getdents(erx_prog_file_t *file, void *buf, size_t len);
/*
 * lseek: {local, seek, Open, Offset, Whence}, which moves the description's
 * offset as FreeBSD's vn_seek moves a regular file's.  The offset reached,
 * or a negative errno: -EINVAL for a whence other than SEEK_SET, SEEK_CUR
 * and SEEK_END, sending nothing, and the handler's -EINVAL for a negative
 * result and -EOVERFLOW for one past OFF_MAX.
 */
off_t	erx_prog_file_seek(erx_prog_file_t *file, off_t offset, int whence);

/*
 * fstat: {file, getattr, Open}.  *st holds each attribute the file's server
 * gave: st_mode, st_nlink, st_uid, st_gid, st_size, st_ino, st_dev, st_rdev
 * and the access,
 * modification and status change times, and 0 for each it did not give,
 * since struct stat marks no field unknown.  A time's tv_nsec is the
 * nanoseconds the server gave, and 0 when it gave whole seconds alone, as a
 * description's record holds them.  st_ino is the qid's path, st_dev the
 * number the namespace gives the file's tree, and st_rdev a device's number.
 * st_blksize is a regular file's preferred I/O size, the bytes one request
 * moves (ERX_PROG_DATA_SLOT_BYTES), and 0 for any other file; st_blocks is
 * 0, since the protocol does not carry it.  0, or a negative
 * errno: the handler's, -EOVERFLOW for an attribute past its field among
 * them.
 */
int	erx_prog_file_getattr(erx_prog_file_t *file, struct stat *st);

/*
 * The path calls, each one request naming its paths as an open names its path
 * (erx_prog_file_openat): mkdir with the mode less the umask; unlinkat, of a
 * directory with AT_REMOVEDIR, any other flag EINVAL; renameat, whose flags,
 * renameat2's, must be 0, else EINVAL; and fstatat, a stat of the path's file,
 * its last link not followed under AT_SYMLINK_NOFOLLOW, its fields as
 * erx_prog_file_getattr fills them, and with AT_EMPTY_PATH and an empty path
 * the descriptor's fstat, or the working directory's stat for AT_FDCWD.  0,
 * or a negative errno: the handler's, or one of the checks the path takes
 * before anything is sent.
 */
int	erx_prog_file_mkdirat(int dirfd, const char *path, mode_t mode);
int	erx_prog_file_unlinkat(int dirfd, const char *path, int flags);
int	erx_prog_file_renameat(int fromfd, const char *from, int tofd, const char *to, unsigned int flags);
int	erx_prog_file_fstatat(int dirfd, const char *path, struct stat *st, int flags);

/*
 * faccessat, fchmodat and truncate, each one path call as the calls above:
 * {file, access, Path, Amode, Link}, {file, chmod, Path, Mode, Link} and
 * {file, truncate, Path, Length}.  faccessat takes AT_EACCESS, which changes
 * nothing for a program's one identity, and AT_SYMLINK_NOFOLLOW, and EINVAL
 * for another flag or a mode beyond R_OK | W_OK | X_OK, as kern_accessat
 * answers; fchmodat takes AT_SYMLINK_NOFOLLOW and sends the mode masked to
 * ALLPERMS, as setfmode masks it; truncate follows its last link and answers
 * EINVAL for a negative length before its path, as kern_truncate does.  0,
 * or a negative errno.
 */
int	erx_prog_file_faccessat(int dirfd, const char *path, int amode, int flags);
int	erx_prog_file_fchmodat(int dirfd, const char *path, mode_t mode, int flags);
int	erx_prog_file_truncate(const char *path, off_t length);

/*
 * utimensat, {file, utimens, Path, Atime, Mtime, Link}: times[0] and times[1]
 * the access and modification times, each a time, UTIME_NOW or UTIME_OMIT, and
 * NULL for both now, the handler's clock giving now.  It takes
 * AT_SYMLINK_NOFOLLOW and AT_EMPTY_PATH, EINVAL for another flag, as
 * kern_utimensat does; AT_EMPTY_PATH with an empty path is a futimens of dirfd.
 * erx_prog_file_times_asked answers the number of times that times sets, 0 to
 * 2, or -EINVAL for a nanosecond out of range that is neither UTIME_NOW nor
 * UTIME_OMIT, as FreeBSD's getutimens checks it before anything else; with
 * both omitted utimensat sets nothing and only looks the path up, as fstatat
 * does, since kern_utimensat runs namei before it returns.  0, or a negative
 * errno.
 */
int	erx_prog_file_times_asked(const struct timespec times[2]);
int	erx_prog_file_utimensat(int dirfd, const char *path, const struct timespec times[2], int flags);

/*
 * fchownat: no file has an owner to change (docs/design-programs.md, "Users
 * and files"), so it changes nothing.  It answers 0 when uid and gid are each
 * -1 or what the file's stat reports, as FreeBSD's ufs_chown lets a caller
 * set what is already set, and EPERM otherwise; it takes AT_SYMLINK_NOFOLLOW
 * and AT_EMPTY_PATH, EINVAL for another flag, as kern_fchownat does, and
 * sends fstatat's request alone; erx_prog_file_fchown answers the same from
 * the open's getattr.  0, or a negative errno.
 */
int	erx_prog_file_fchownat(int dirfd, const char *path, uid_t uid, gid_t gid, int flags);
int	erx_prog_file_fchown(erx_prog_file_t *file, uid_t uid, gid_t gid);

/*
 * readlinkat: {file, readlink, Base, Path}, a link's text, its last link not
 * followed, of which at most size bytes are copied into buf with no NUL, as
 * FreeBSD's kern_readlinkat copies it.  The bytes copied, or a negative errno:
 * -EINVAL for a file that is not a link, or the error of a check the path takes before
 * anything is sent.
 */
ssize_t	erx_prog_file_readlinkat(int dirfd, const char *path, char *buf, size_t size);
int	erx_prog_file_symlinkat(const char *target, int dirfd, const char *path);
int	erx_prog_file_linkat(int fromfd, const char *from, int tofd, const char *to, int flags);

/*
 * The working directory (docs/design-files.md, "Native clients: `liberx`'s file client").  chdir
 * sends {local, chdir, Path}, which the handler resolves as set_cwd does,
 * following a last link, and answers with the place it reached; that place
 * becomes the copy liberx keeps, which getcwd answers and a spawn plans a
 * child's directory from (spawn.c).  The handler's place alone is where
 * paths resolve from.  chdir answers 0 or a negative errno; getcwd copies
 * the place into buf and answers its length with the NUL, as Linux's
 * getcwd system call does for musl, or -ERANGE when size cannot hold it.
 * erx_prog_file_cwd_set replaces the copy with len bytes of text, a place
 * the startup message or a chdir's reply gave, which the protocol bounds
 * by prog_path_max.
 */
int	erx_prog_file_chdir(const char *path);
/* fchdir: chdir to "." from the directory fd holds open, as chdir answers. */
int	erx_prog_file_fchdir(int fd);
long	erx_prog_file_getcwd(char *buf, size_t size);
void	erx_prog_file_cwd_set(const char *text, size_t len);

/*
 * fsync, ftruncate and fchmod of a file: {file, fsync, Open}, {file,
 * ftruncate, Open, Length} and {file, fchmod, Open, Mode}.  ftruncate of an
 * open that does not write is EINVAL, sending nothing, as kern_ftruncate
 * answers; its length is never negative (erx_prog_fd_ftruncate).  0, or a
 * negative errno.
 */
int	erx_prog_file_fsync(erx_prog_file_t *file);
int	erx_prog_file_ftruncate(erx_prog_file_t *file, off_t length);
int	erx_prog_file_fchmod(erx_prog_file_t *file, mode_t mode);
/* futimens of the open, {file, futimens, Open, Atime, Mtime}, its times as utimensat's. */
int	erx_prog_file_futimens(erx_prog_file_t *file, const struct timespec times[2]);

/*
 * Lets go of a file whose last reference went: {file, clunk, Open}, whose
 * error, if any, no caller is left to take, then the object's memory.
 */
void	erx_prog_file_release(erx_prog_file_t *file);

#endif /* !LIBERX_PROGRAM_FILE_H */
