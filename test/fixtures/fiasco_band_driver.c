/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Fiasco backend's bands on the host (test/host/fiasco_band_test.rb): each
 * band's base and ceiling, the bands a new task takes and the decoder's word count
 * of domain_space_create. Each check prints one line, which the test compares whole.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/band.h"
#include "liberx/backend/fiasco/service_wire.h"

/* The domain record of an interactive domain's row, task 7, whose sub-spaces run in the app band. */
static const erx_fiasco_domain_band_t session_domain = { .space_band = ERX_BAND_APP, .slice_us = 1000,
    .run = { .cpuset = 0x3, .first = 0, .length = 2 } };

/* A row's bands and the domain record beside it, zero for a row that holds none. */
static void
print_bands(const char *name, int status, const erx_fiasco_task_band_t *bands, const erx_fiasco_domain_band_t *domain)
{
	printf("%s %d domain=%u band=%u space_band=%u slice_us=%u run=%#llx/%u/%u\n", name, status, bands->domain,
	    bands->band, domain->space_band, domain->slice_us, (unsigned long long)domain->run.cpuset, domain->run.first,
	    domain->run.length);
}

/*
 * The domain row a domain create asks for, on CPUs 2 and 3 from position 5 at 1.5 CPUs, a run of
 * both from CPU 3; a refused one leaves the row zeroed.
 */
static void
domain_create(const char *name, uint32_t band, uint32_t space_band, uint32_t slice_us, uint64_t cpuset)
{
	const erx_fiasco_domain_space_create_request_t request = { .band = band, .space_band = space_band,
	    .cpuset = cpuset, .slice_us = slice_us, .capacity_first = 5, .rate_mcpu = 1500 };
	erx_fiasco_domain_band_t domain = { 0 };
	erx_fiasco_task_band_t bands = { 0 };

	print_bands(name, erx_fiasco_band_domain(&request, &bands, &domain), &bands, &domain);
}

static bool
live(uint32_t task)
{
	return (task == 1);
}

static void
wire(const char *name, uint32_t words)
{
	const uint64_t mr[ERX_FIASCO_WIRE_WORDS_MAX + 1] = { 0 };
	const erx_fiasco_wire_input_t input = { .label = UINT64_C(1) << ERX_FIASCO_WIRE_LABEL_SHIFT,
	    .tag_label = ERX_FIASCO_CALL_DOMAIN_SPACE_CREATE, .words = words, .task_live = live, .mr = mr };
	const erx_fiasco_wire_decoded_t decoded = erx_fiasco_wire_decode(&input);

	printf("wire %s kind=%d status=%d\n", name, (int)decoded.kind, (int)decoded.status);
}

int
main(void)
{
	const erx_band_t bands[] = { ERX_FIASCO_BAND_WATCHDOG, ERX_FIASCO_BAND_ROOT, ERX_BAND_DRIVER,
	    ERX_BAND_INTERACTIVE, ERX_BAND_APP, ERX_FIASCO_BAND_NONE, ERX_FIASCO_BAND_WATCHDOG + 1 };
	const erx_fiasco_task_band_t inherited = erx_fiasco_band_inherit(&session_domain, 7);

	/* Each band's levels, base..ceiling. */
	printf("levels");
	for (size_t at = 0; at < sizeof(bands) / sizeof(bands[0]); at++)
		printf(" %u..%u", erx_fiasco_band_levels(bands[at]).base, erx_fiasco_band_levels(bands[at]).ceiling);
	printf("\n");

	domain_create("domain driver", ERX_BAND_DRIVER, ERX_BAND_DRIVER, 1000, 0xc);
	domain_create("domain session", ERX_BAND_INTERACTIVE, ERX_BAND_APP, ERX_SLICE_MIN_US, 0xc);
	domain_create("domain app", ERX_BAND_APP, ERX_BAND_APP, ERX_SLICE_MAX_US, 0xc);
	domain_create("domain band_zero", 0, ERX_BAND_APP, 1000, 0xc);
	domain_create("domain band_past", ERX_BAND_APP + 1, ERX_BAND_APP, 1000, 0xc);
	domain_create("domain space_band_zero", ERX_BAND_DRIVER, 0, 1000, 0xc);
	domain_create("domain space_band_past", ERX_BAND_DRIVER, UINT32_MAX, 1000, 0xc);
	domain_create("domain slice_short", ERX_BAND_DRIVER, ERX_BAND_DRIVER, ERX_SLICE_MIN_US - 1, 0xc);
	domain_create("domain slice_long", ERX_BAND_DRIVER, ERX_BAND_DRIVER, ERX_SLICE_MAX_US + 1, 0xc);
	domain_create("domain cpuset_empty", ERX_BAND_DRIVER, ERX_BAND_DRIVER, 1000, 0);

	/* A program of the session, which a task of the session's domain makes: its row holds no domain record. */
	print_bands("space of_session", 0, &inherited, &(const erx_fiasco_domain_band_t){ 0 });

	wire("exact", sizeof(erx_fiasco_domain_space_create_request_t) / sizeof(uint64_t));
	wire("short", sizeof(erx_fiasco_space_create_request_t) / sizeof(uint64_t));
	wire("long", ERX_FIASCO_WIRE_WORDS_MAX + 1);
	return (0);
}
