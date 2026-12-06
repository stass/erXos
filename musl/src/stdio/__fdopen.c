/* Modified by erXos: fdopen "a" fails with EINVAL, changing nothing, when the
   descriptor refuses O_APPEND, rather than give a stream that writes at the
   current offset (liberx/program/fd.c fixes a file's O_APPEND at its open).
   Its buffer is st_blksize bytes when fstat gives a positive one, else
   BUFSIZ, as FreeBSD's __swhatbuf sizes it (lib/libc/stdio/makebuf.c); liberx
   gives a regular file's as the bytes one request moves. */
#include "stdio_impl.h"
#include <stdlib.h>
#include <sys/ioctl.h>
#include <fcntl.h>
#include <errno.h>
#include <string.h>
#include <sys/stat.h>
#include "libc.h"

FILE *__fdopen(int fd, const char *mode)
{
	FILE *f;
	struct winsize wsz;
	struct stat st;
	size_t size;

	/* Check for valid initial mode character */
	if (!strchr("rwa", *mode)) {
		errno = EINVAL;
		return 0;
	}

	/* Allocate FILE+buffer or fail */
	size = !__fstat(fd, &st) && st.st_blksize > 0 ? st.st_blksize : BUFSIZ;
	if (!(f=malloc(sizeof *f + UNGET + size))) return 0;

	/* Zero-fill only the struct, not the buffer */
	memset(f, 0, sizeof *f);

	/* Impose mode restrictions */
	if (!strchr(mode, '+')) f->flags = (*mode == 'r') ? F_NOWR : F_NORD;

	/* Set append mode on fd if opened for append. erXos: a descriptor that
	 * refuses O_APPEND fails the call with EINVAL, changing nothing, rather
	 * than giving a stream that writes at the current offset. */
	if (*mode == 'a') {
		int flags = __syscall(SYS_fcntl, fd, F_GETFL);
		if (!(flags & O_APPEND) &&
		    __syscall(SYS_fcntl, fd, F_SETFL, flags | O_APPEND) < 0) {
			free(f);
			errno = EINVAL;
			return 0;
		}
		f->flags |= F_APP;
	}

	/* Apply close-on-exec flag */
	if (strchr(mode, 'e')) __syscall(SYS_fcntl, fd, F_SETFD, FD_CLOEXEC);

	f->fd = fd;
	f->buf = (unsigned char *)f + sizeof *f + UNGET;
	f->buf_size = size;

	/* Activate line buffered mode for terminals */
	f->lbf = EOF;
	if (!(f->flags & F_NOWR) && !__syscall(SYS_ioctl, fd, TIOCGWINSZ, &wsz))
		f->lbf = '\n';

	/* Initialize op ptrs. No problem if some are unneeded. */
	f->read = __stdio_read;
	f->write = __stdio_write;
	f->seek = __stdio_seek;
	f->close = __stdio_close;

	if (!libc.threaded) f->lock = -1;

	/* Add new FILE to open file list */
	return __ofl_add(f);
}

weak_alias(__fdopen, fdopen);
