/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Runs crypto's SAE arithmetic (otp/lib/crypto/c_src/sae.c) over the
 * requests in a text file, one per line, and prints one answer line per
 * request, so test/host/crypto_sae_test.rb can judge them. Byte strings are
 * hexadecimal, "-" for an empty one; each is allocated at its exact size,
 * so a sanitizer sees any access past it.
 *
 *   pt U1 U2                          -> ok PT
 *   commit PT VAL RAND MASK           -> ok PWE SCALAR ELEMENT
 *   key PWE RAND PEER_SCALAR PEER_ELEMENT -> ok K
 *
 * or, for any of them, the status's name: badarg, retry or infinity. A
 * malformed request stops the driver.
 *
 * With -t, each answer ends in "trace EDGES HASH": how many edges of sae.c's
 * control flow the request took and a hash of their sequence, counted by the
 * coverage hooks below when sae.c is built with
 * -fsanitize-coverage=trace-pc-guard, so a test can see whether two requests
 * took the same path.
 *
 * Each step is called through sae_probe (sae_probe.S), which records what the
 * step left in the registers a callee may change and on the stack below its
 * caller the moment it returns, before any other code runs. With -d DUMP,
 * that record, PROBE_REGISTER_WORDS words of registers and PROBE_STACK_BYTES
 * of stack (sae_probe.h), is appended to the file DUMP after each answer, so
 * a test can look there for what the step left behind.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sae.h"
#include "sae_probe.h"

#define LINE_MAX_BYTES	1024
#define ARGS_MAX	4

static const char *const status_names[] = {
	[SAE_OK] = "ok", [SAE_BADARG] = "badarg", [SAE_RETRY] = "retry",
	[SAE_INFINITY] = "infinity",
};

typedef sae_status_t pt_fn(sae_bytes_t, sae_bytes_t, unsigned char *);
typedef sae_status_t commit_fn(sae_bytes_t, sae_bytes_t, sae_bytes_t, sae_bytes_t, unsigned char *,
    unsigned char *, unsigned char *);
typedef sae_status_t key_fn(sae_bytes_t, sae_bytes_t, sae_bytes_t, sae_bytes_t, unsigned char *);

/* Calls sae_probe_area[PROBE_TARGET] with its own arguments, through any of the types above. */
void	sae_probe(void);
uint64_t sae_probe_area[PROBE_WORDS];

/* The edges sae.c took since the last answer, and an FNV-1a hash of their numbers. */
static uint64_t trace_edges, trace_hash;

/* Numbers each of sae.c's edges, once. */
void
__sanitizer_cov_trace_pc_guard_init(uint32_t *start, uint32_t *stop)
{
	static uint32_t next;

	for (uint32_t *guard = start; guard < stop; guard++)
		if (*guard == 0)
			*guard = ++next;
}

/* Called on each edge sae.c takes. */
void
__sanitizer_cov_trace_pc_guard(uint32_t *guard)
{
	trace_edges++;
	trace_hash = (trace_hash ^ *guard) * UINT64_C(0x100000001b3);
}

_Noreturn static void
stop(const char *why)
{
	fprintf(stderr, "sae_driver: %s\n", why);
	exit(2);
}

static int
nibble(char c)
{
	if (c >= '0' && c <= '9')
		return (c - '0');
	if (c >= 'a' && c <= 'f')
		return (c - 'a' + 10);
	stop("not hexadecimal");
}

/* The bytes a hexadecimal word names, in a buffer of exactly their size; none for "-". */
static sae_bytes_t
decode(const char *word)
{
	size_t length = strcmp(word, "-") == 0 ? 0 : strlen(word);
	unsigned char *data;

	if (length % 2 != 0)
		stop("odd hexadecimal length");
	if (length == 0)
		return ((sae_bytes_t){ .data = NULL, .size = 0 });
	if ((data = malloc(length / 2)) == NULL)
		stop("out of memory");
	for (size_t i = 0; i < length / 2; i++)
		data[i] = (unsigned char)(nibble(word[2 * i]) << 4 | nibble(word[2 * i + 1]));
	return ((sae_bytes_t){ .data = data, .size = length / 2 });
}

static void
print_hex(const unsigned char *data, size_t size)
{
	putchar(' ');
	for (size_t i = 0; i < size; i++)
		printf("%02x", data[i]);
}

static void
answer(const char *line, int trace, FILE *dump)
{
	char copy[LINE_MAX_BYTES], *words[1 + ARGS_MAX], *rest = copy;
	sae_bytes_t args[ARGS_MAX];
	unsigned char point1[SAE_POINT_BYTES], point2[SAE_POINT_BYTES], scalar[SAE_SCALAR_BYTES];
	sae_status_t status;
	int count = 0;

	if (strlen(line) >= sizeof(copy))
		stop("line too long");
	strcpy(copy, line);
	for (char *word; count < 1 + ARGS_MAX && (word = strsep(&rest, " ")) != NULL;)
		words[count++] = word;
	if (rest != NULL)
		stop("too many words");
	for (int i = 1; i < count; i++)
		args[i - 1] = decode(words[i]);
	trace_edges = 0;
	trace_hash = UINT64_C(0xcbf29ce484222325);
	if (strcmp(words[0], "pt") == 0 && count == 3) {
		sae_probe_area[PROBE_TARGET] = (uintptr_t)sae_pt;
		status = ((pt_fn *)sae_probe)(args[0], args[1], point1);
	} else if (strcmp(words[0], "commit") == 0 && count == 5) {
		sae_probe_area[PROBE_TARGET] = (uintptr_t)sae_commit;
		status = ((commit_fn *)sae_probe)(args[0], args[1], args[2], args[3], point1, scalar, point2);
	} else if (strcmp(words[0], "key") == 0 && count == 5) {
		sae_probe_area[PROBE_TARGET] = (uintptr_t)sae_key;
		status = ((key_fn *)sae_probe)(args[0], args[1], args[2], args[3], scalar);
	} else {
		stop("unknown request");
	}
	printf("%s", status_names[status]);
	if (status == SAE_OK && words[0][0] == 'p') {
		print_hex(point1, sizeof(point1));
	} else if (status == SAE_OK && words[0][0] == 'c') {
		print_hex(point1, sizeof(point1));
		print_hex(scalar, sizeof(scalar));
		print_hex(point2, sizeof(point2));
	} else if (status == SAE_OK) {
		print_hex(scalar, sizeof(scalar));
	}
	if (trace)
		printf(" trace %llu %016llx", (unsigned long long)trace_edges,
		    (unsigned long long)trace_hash);
	putchar('\n');
	if (dump != NULL && fwrite(&sae_probe_area[PROBE_REGISTERS], sizeof(uint64_t),
	    PROBE_WORDS - PROBE_REGISTERS, dump) != PROBE_WORDS - PROBE_REGISTERS)
		stop("cannot write the dump");
	for (int i = 1; i < count; i++)
		free((void *)args[i - 1].data);
}

int
main(int argc, char **argv)
{
	char line[LINE_MAX_BYTES];
	FILE *in;
	int trace = argc == 3 && strcmp(argv[1], "-t") == 0;
	FILE *dump = NULL;

	if (argc == 4 && strcmp(argv[1], "-d") == 0 && (dump = fopen(argv[2], "wb")) == NULL)
		stop("cannot open the dump");
	if (argc != 2 + trace + 2 * (dump != NULL) || (in = fopen(argv[argc - 1], "r")) == NULL)
		stop("usage: sae_driver [-t | -d DUMP] REQUESTS");
	while (fgets(line, sizeof(line), in) != NULL) {
		line[strcspn(line, "\n")] = '\0';
		answer(line, trace, dump);
	}
	fclose(in);
	if (dump != NULL)
		fclose(dump);
	return (0);
}
