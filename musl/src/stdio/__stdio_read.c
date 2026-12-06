/* Modified by erXos: a stream whose buffer is larger than BUFSIZ, as
   __fdopen sizes one from st_blksize, fills its buffer alone, one read of its
   size, for a read of no more than it holds, and copies the caller's part
   out of it, as FreeBSD's __srefill fills its buffer (lib/libc/stdio/
   refill.c), so each read is one of liberx's requests of the buffer's size.
   Every other read is musl's: all of it into the caller's memory for an
   unbuffered stream, and all but its last byte, which comes through the
   buffer with what else the read brings, for a buffered one. */
#include "stdio_impl.h"
#include <string.h>
#include <sys/uio.h>

/* The bytes of a read of len that go straight into the caller's memory. */
static size_t direct_part(const FILE *f, size_t len)
{
	if (f->buf_size > BUFSIZ && len <= f->buf_size) return 0;
	return len - !!f->buf_size;
}

size_t __stdio_read(FILE *f, unsigned char *buf, size_t len)
{
	size_t direct = direct_part(f, len);
	size_t part;
	struct iovec iov[2] = {
		{ .iov_base = buf, .iov_len = direct },
		{ .iov_base = f->buf, .iov_len = f->buf_size }
	};
	ssize_t cnt;

	cnt = iov[0].iov_len ? syscall(SYS_readv, f->fd, iov, 2)
		: syscall(SYS_read, f->fd, iov[1].iov_base, iov[1].iov_len);
	if (cnt <= 0) {
		f->flags |= cnt ? F_ERR : F_EOF;
		return 0;
	}
	if (cnt <= iov[0].iov_len) return cnt;
	cnt -= iov[0].iov_len;
	f->rpos = f->buf;
	f->rend = f->buf + cnt;
	/* The rest of the caller's bytes, or all the read brought if fewer. */
	part = len - direct;
	if (part > (size_t)cnt) part = cnt;
	memcpy(buf + direct, f->rpos, part);
	f->rpos += part;
	return direct + part;
}
