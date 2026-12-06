/* Modified by erXos: a fully buffered descriptor stream whose buffer is
   larger than BUFSIZ, as __fdopen sizes one from st_blksize, fills its buffer, flushes it whole and
   buffers the rest when a write fits the buffer but not the space left, as
   FreeBSD's __sfvwrite does (lib/libc/stdio/fvwrite.c), so each flush is
   one of liberx's requests of the buffer's size.  Every other stream, a
   terminal's, a pipe's at BUFSIZ, vfprintf's temporary buffer and the
   memory streams among them, writes the buffer and the caller's bytes
   together, as musl does. */
#include "stdio_impl.h"
#include <string.h>

/* Whether f fills and flushes its buffer for a write of l bytes. */
static int fills(const FILE *f, size_t l)
{
	return f->write == __stdio_write && f->lbf < 0 &&
		f->buf_size > BUFSIZ && l <= f->buf_size;
}

size_t __fwritex(const unsigned char *restrict s, size_t l, FILE *restrict f)
{
	size_t i=0, filled=0;

	if (!f->wend && __towrite(f)) return 0;

	if (l > f->wend - f->wpos) {
		if (!fills(f, l)) return f->write(f, s, l);
		filled = f->wend - f->wpos;
		memcpy(f->wpos, s, filled);
		f->wpos += filled;
		/* __stdio_write leaves wend 0 when the flush fails. */
		__stdio_write(f, 0, 0);
		if (!f->wend) return 0;
		s += filled;
		l -= filled;
	}

	if (f->lbf >= 0) {
		/* Match /^(.*\n|)/ */
		for (i=l; i && s[i-1] != '\n'; i--);
		if (i) {
			size_t n = f->write(f, s, i);
			if (n < i) return n;
			s += i;
			l -= i;
		}
	}

	memcpy(f->wpos, s, l);
	f->wpos += l;
	return l+i+filled;
}

size_t fwrite(const void *restrict src, size_t size, size_t nmemb, FILE *restrict f)
{
	size_t k, l = size*nmemb;
	if (!size) nmemb = 0;
	FLOCK(f);
	k = __fwritex(src, l, f);
	FUNLOCK(f);
	return k==l ? nmemb : k/size;
}

weak_alias(fwrite, fwrite_unlocked);
