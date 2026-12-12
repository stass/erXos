/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The programs suite's program of the file core's pool (tools/lib/erx/programs.rb;
 * docs/design-file-requests.md, "Descriptions"): it opens files of /tmp/pool,
 * its working directory, alternately by a relative path, which the program's
 * handler resolves, and by an absolute one, which the file gate answers, until
 * an open fails.  Then it makes the directory /tmp/pool/NAME.filled, a path
 * call that takes no open, waits until /tmp/pool/go exists, closes every open
 * it holds and writes the count of its opens and, after a comma, the errno of the one that
 * failed to /tmp/pool/NAME.report.  argv[1] is NAME.  Every open of either
 * route is the program's own open of the core, so the programs together hold
 * at most the table less the Erlang's reserve, ENFILE past it; a program's
 * EMFILE at prog_fds_max comes from liberx's descriptor table first.  It ends with 0, 2 for
 * a wrong argument, 3 when go never comes and 4 when the report is not
 * written.
 */

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define	OPENS_MAX	2048
#define	WAIT_TICKS	6000	/* of 10 ms: a minute */

static int opens[OPENS_MAX];

int
main(int argc, char **argv)
{
	const struct timespec tick = { 0, 10 * 1000 * 1000 };
	char path[128];
	struct stat st;
	int count = 0, failed = 0, n;
	FILE *report;

	if (argc != 2 || strlen(argv[1]) > 32)
		return (2);
	while (count < OPENS_MAX) {
		if (count % 2 == 0)
			n = snprintf(path, sizeof(path), "%s.%d", argv[1], count);
		else
			n = snprintf(path, sizeof(path), "/tmp/pool/%s.%d", argv[1], count);
		if (n < 0 || (size_t)n >= sizeof(path))
			return (2);
		if ((opens[count] = open(path, O_RDWR | O_CREAT, 0644)) < 0) {
			failed = errno;
			break;
		}
		count++;
	}
	(void)snprintf(path, sizeof(path), "/tmp/pool/%s.filled", argv[1]);
	if (mkdir(path, 0755) != 0)
		return (4);
	for (n = 0; stat("/tmp/pool/go", &st) != 0; n++) {
		if (n == WAIT_TICKS)
			return (3);
		nanosleep(&tick, NULL);
	}
	for (n = 0; n < count; n++)
		(void)close(opens[n]);
	(void)snprintf(path, sizeof(path), "/tmp/pool/%s.report", argv[1]);
	if ((report = fopen(path, "w")) == NULL)
		return (4);
	fprintf(report, "%d,%d", count, failed);
	return (fclose(report) == 0 ? 0 : 4);
}
