/* Modified by erXos: a group is looked up in /etc/group alone; there is no nscd to ask (docs/design-programs.md, "Users and files"). */
#include <pthread.h>
#include <string.h>
#include "pwf.h"

int __getgr_a(const char *name, gid_t gid, struct group *gr, char **buf, size_t *size, char ***mem, size_t *nmem, struct group **res)
{
	FILE *f;
	int rv = 0;
	int cs;

	*res = 0;

	pthread_setcancelstate(PTHREAD_CANCEL_DISABLE, &cs);
	f = fopen("/etc/group", "rbe");
	if (!f) {
		rv = errno;
		goto done;
	}

	while (!(rv = __getgrent_a(f, gr, buf, size, mem, nmem, res)) && *res) {
		if (name && !strcmp(name, (*res)->gr_name)
		|| !name && (*res)->gr_gid == gid) {
			break;
		}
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
