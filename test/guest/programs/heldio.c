/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The programs suite's program whose one file call is a record carried to its
 * port's owner (tools/lib/erx/programs.rb, the receiver_ended case): fstat of
 * descriptor 3, an open the case's spec names, is a getattr record sent
 * through the image's file gate (docs/design-file-requests.md, "The file gate
 * and the file thread"), so the owner holds it in its mailbox before the
 * program makes any other request. It ends with 0 when the fstat fails with
 * EIO, the answer a receiver's end gives, and with 1 otherwise.
 */

#include <errno.h>
#include <sys/stat.h>

int	main(void);

int
main(void)
{
	struct stat st;

	return (fstat(3, &st) == -1 && errno == EIO ? 0 : 1);
}
