/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The kiosk suite's JIT probe (tools/lib/erx/app_cells.rb, the runtime cell;
 * docs/design-programs.md, P10): a program each fixture app's session starts,
 * which asks the kernel for one page of plain memory and then one page of
 * JIT memory on its own budget.  No program's space is a JIT space, so the
 * second create is refused ERX_ERIGHTS, even under a session whose own space
 * is one; the first, which the same budget must allow, ties that refusal to
 * the JIT flag alone.  It ends with JITMEM_REFUSED for that refusal,
 * JITMEM_MADE when the JIT object was made, JITMEM_OTHER for any other answer
 * to the JIT create and JITMEM_PLAIN when the plain page was not made; it
 * destroys what it made first.
 *
 * First it reads its session's package name from /app, which its table
 * inherits from the session's EROFS mount and the core hands to the handler
 * (docs/design-file-requests.md, "One resolver"), and ends JITMEM_APP when
 * it cannot: a start whose table holds such an entry must start and read it.
 */

#include <fcntl.h>
#include <stdint.h>
#include <unistd.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/program/program.h"

#define JITMEM_REFUSED	0
#define JITMEM_MADE	1
#define JITMEM_OTHER	2
#define JITMEM_PLAIN	3
#define JITMEM_APP	4

int	main(void);

int
main(void)
{
	const uint64_t budget = erx_prog_self()->regs[ERX_PROGRAM_ARG_BUDGET];
	uint64_t mem;
	char name[64];
	int fd, status;

	if ((fd = open("/app/share/package", O_RDONLY)) < 0)
		return (JITMEM_APP);
	if (read(fd, name, sizeof(name)) <= 0) {
		(void)close(fd);
		return (JITMEM_APP);
	}
	(void)close(fd);
	if (erx_mem_create(budget, ERX_PAGE_SIZE, 0, &mem) != ERX_OK)
		return (JITMEM_PLAIN);
	(void)erx_object_destroy(mem);
	status = erx_mem_create(budget, ERX_PAGE_SIZE, ERX_MEM_JIT, &mem);
	if (status == ERX_ERIGHTS)
		return (JITMEM_REFUSED);
	if (status != ERX_OK)
		return (JITMEM_OTHER);
	(void)erx_object_destroy(mem);
	return (JITMEM_MADE);
}
