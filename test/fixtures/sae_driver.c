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
 * or, for any of them, the status's name: badarg, retry, infinity or
 * failed. A malformed request stops the driver.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sae.h"

#define LINE_MAX_BYTES	1024
#define ARGS_MAX	4

static const char *const status_names[] = {
	[SAE_OK] = "ok", [SAE_BADARG] = "badarg", [SAE_RETRY] = "retry",
	[SAE_INFINITY] = "infinity", [SAE_FAILED] = "failed",
};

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
answer(const char *line)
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
	if (strcmp(words[0], "pt") == 0 && count == 3)
		status = sae_pt(args[0], args[1], point1);
	else if (strcmp(words[0], "commit") == 0 && count == 5)
		status = sae_commit(args[0], args[1], args[2], args[3], point1, scalar, point2);
	else if (strcmp(words[0], "key") == 0 && count == 5)
		status = sae_key(args[0], args[1], args[2], args[3], scalar);
	else
		stop("unknown request");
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
	putchar('\n');
	for (int i = 1; i < count; i++)
		free((void *)args[i - 1].data);
}

int
main(int argc, char **argv)
{
	char line[LINE_MAX_BYTES];
	FILE *in;

	if (argc != 2 || (in = fopen(argv[1], "r")) == NULL)
		stop("usage: sae_driver REQUESTS");
	while (fgets(line, sizeof(line), in) != NULL) {
		line[strcspn(line, "\n")] = '\0';
		answer(line);
	}
	fclose(in);
	return (0);
}
