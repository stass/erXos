/* Modified by erXos: a user is looked up in /etc/passwd alone; there is no nscd to ask (docs/design-programs.md, "Users and files"). */
#include <pthread.h>
#include <string.h>
#include "pwf.h"

int __getpw_a(const char *name, uid_t uid, struct passwd *pw, char **buf, size_t *size, struct passwd **res)
{
	FILE *f;
	int cs;
	int rv = 0;

	*res = 0;

	pthread_setcancelstate(PTHREAD_CANCEL_DISABLE, &cs);

	f = fopen("/etc/passwd", "rbe");
	if (!f) {
		rv = errno;
		goto done;
	}

	while (!(rv = __getpwent_a(f, pw, buf, size, res)) && *res) {
		if (name && !strcmp(name, (*res)->pw_name)
		|| !name && (*res)->pw_uid == uid)
			break;
	}
	fclose(f);

	/* Upstream musl hands a scan that ends in ENOENT or ENOTDIR, with no
	 * entry found, on to nscd, which with no daemon running answers "no
	 * entry"; the answer is kept without the query.  A missing file
	 * still fails with ENOENT above, as upstream's does. */
	if (!*res && (rv == ENOENT || rv == ENOTDIR))
		rv = 0;

done:
	pthread_setcancelstate(cs, 0);
	if (rv) errno = rv;
	return rv;
}
