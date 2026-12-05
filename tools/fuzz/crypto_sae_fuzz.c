/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <openssl/bn.h>
#include <openssl/ec.h>
#include <openssl/obj_mac.h>

#include "sae.h"

/*
 * crypto's SAE steps (otp/lib/crypto/c_src/sae.c) over the bytes a caller of
 * crypto:sae_pt/3, sae_commit/5 and sae_key/5 hands its NIF, which passes each
 * binary's bytes through unchecked. The input is a step, then each argument
 * as a length byte and that many bytes, each copied to the end of an
 * allocation one byte longer, so the sanitizer sees any read in sae.c past it
 * (the host's libcrypto is not instrumented).
 */

#define FUZZ_ARGUMENTS	4
#define FUZZ_SENTINEL	0xa5

enum { FUZZ_PT, FUZZ_COMMIT, FUZZ_KEY, FUZZ_STEPS };

typedef struct {
	EC_GROUP	*group;
	BIGNUM		*order;
} fuzz_curve_t;

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

static const fuzz_curve_t *fuzz_curve(void);
static bool fuzz_untouched(const unsigned char *, size_t);
static bool fuzz_is_point(const unsigned char *);
static bool fuzz_is_scalar(const unsigned char *, int);
static bool fuzz_is_sum(const unsigned char *, const unsigned char *, const unsigned char *);
static bool fuzz_is_own_key(const unsigned char *, const unsigned char *, const unsigned char *);
static void fuzz_check(bool);

/* P-256 and its order, made once, for this file's own reading of an answer. */
static const fuzz_curve_t *
fuzz_curve(void)
{
	static fuzz_curve_t curve;

	if (curve.group == NULL) {
		if ((curve.group = EC_GROUP_new_by_curve_name(NID_X9_62_prime256v1)) == NULL ||
		    (curve.order = BN_dup(EC_GROUP_get0_order(curve.group))) == NULL)
			abort();
	}
	return (&curve);
}

static void
fuzz_check(bool holds)
{
	if (!holds)
		abort();
}

/* An output a refused step must leave as the harness filled it. */
static bool
fuzz_untouched(const unsigned char *out, size_t size)
{
	for (size_t i = 0; i < size; i++) {
		if (out[i] != FUZZ_SENTINEL)
			return (false);
	}
	return (true);
}

/* An uncompressed point of P-256, not the point at infinity. */
static bool
fuzz_is_point(const unsigned char *bytes)
{
	const fuzz_curve_t *curve = fuzz_curve();
	EC_POINT *point;
	bool is;

	if (bytes[0] != POINT_CONVERSION_UNCOMPRESSED || (point = EC_POINT_new(curve->group)) == NULL)
		return (false);
	is = EC_POINT_oct2point(curve->group, point, bytes, SAE_POINT_BYTES, NULL) == 1 &&
	    !EC_POINT_is_at_infinity(curve->group, point);
	EC_POINT_free(point);
	return (is);
}

/* A scalar from low to r - 1. */
static bool
fuzz_is_scalar(const unsigned char *bytes, int low)
{
	BIGNUM *n;
	bool is;

	if ((n = BN_bin2bn(bytes, SAE_SCALAR_BYTES, NULL)) == NULL)
		abort();
	is = BN_cmp(n, fuzz_curve()->order) < 0 && !BN_is_zero(n) && (low == 1 || !BN_is_one(n));
	BN_free(n);
	return (is);
}

/* Whether scalar is (a + b) mod r. */
static bool
fuzz_is_sum(const unsigned char *scalar, const unsigned char *a, const unsigned char *b)
{
	BIGNUM *x, *y, *s;
	BN_CTX *bn;
	bool is;

	if ((bn = BN_CTX_new()) == NULL || (x = BN_bin2bn(a, SAE_SCALAR_BYTES, NULL)) == NULL ||
	    (y = BN_bin2bn(b, SAE_SCALAR_BYTES, NULL)) == NULL || (s = BN_bin2bn(scalar, SAE_SCALAR_BYTES, NULL)) == NULL ||
	    !BN_mod_add(x, x, y, fuzz_curve()->order, bn))
		abort();
	is = BN_cmp(x, s) == 0;
	BN_free(x);
	BN_free(y);
	BN_free(s);
	BN_CTX_free(bn);
	return (is);
}

/*
 * Whether k is the x-coordinate of rand x (rand x PWE), the key of a party's
 * own commit: its scalar times PWE plus its element, -(mask x PWE).
 */
static bool
fuzz_is_own_key(const unsigned char *k, const unsigned char *pwe, const unsigned char *rand)
{
	const fuzz_curve_t *curve = fuzz_curve();
	unsigned char expected[SAE_POINT_BYTES];
	EC_POINT *point;
	BIGNUM *r;
	bool is;

	if ((point = EC_POINT_new(curve->group)) == NULL || (r = BN_bin2bn(rand, SAE_SCALAR_BYTES, NULL)) == NULL ||
	    EC_POINT_oct2point(curve->group, point, pwe, SAE_POINT_BYTES, NULL) != 1 ||
	    !EC_POINT_mul(curve->group, point, NULL, point, r, NULL) ||
	    !EC_POINT_mul(curve->group, point, NULL, point, r, NULL) ||
	    EC_POINT_point2oct(curve->group, point, POINT_CONVERSION_UNCOMPRESSED, expected, sizeof(expected), NULL) !=
	    sizeof(expected))
		abort();
	is = memcmp(k, expected + 1, SAE_SCALAR_BYTES) == 0;
	EC_POINT_free(point);
	BN_free(r);
	return (is);
}

/*
 * A step's answer is one of its own: an argument of the wrong size is
 * SAE_BADARG, retry belongs to sae_commit and infinity to sae_key, and a
 * step that does not answer SAE_OK writes nothing. Every point a step took is
 * on the curve and every scalar in its range, as is every point and scalar it
 * answers; the commit's scalar is rand plus mask; and a party's own commit
 * keys to rand x (rand x PWE).
 */
int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	static const size_t sizes[FUZZ_STEPS][FUZZ_ARGUMENTS] = {
		[FUZZ_PT] = { SAE_HASHED_BYTES, SAE_HASHED_BYTES },
		[FUZZ_COMMIT] = { SAE_POINT_BYTES, SAE_SCALAR_BYTES, SAE_SCALAR_BYTES, SAE_SCALAR_BYTES },
		[FUZZ_KEY] = { SAE_POINT_BYTES, SAE_SCALAR_BYTES, SAE_SCALAR_BYTES, SAE_POINT_BYTES },
	};
	static const size_t counts[FUZZ_STEPS] = { [FUZZ_PT] = 2, [FUZZ_COMMIT] = 4, [FUZZ_KEY] = 4 };
	unsigned char *copies[FUZZ_ARGUMENTS] = { NULL };
	sae_bytes_t args[FUZZ_ARGUMENTS];
	unsigned char point[SAE_POINT_BYTES], scalar[SAE_SCALAR_BYTES], element[SAE_POINT_BYTES];
	unsigned char k[SAE_SCALAR_BYTES];
	sae_status_t status;
	size_t at, step, n;
	bool sized = true;

	if (size < 1)
		return (0);
	step = data[0] % FUZZ_STEPS;
	at = 1;
	for (n = 0; n < counts[step]; n++) {
		size_t length = at < size ? data[at++] : 0;

		if (length > size - at)
			length = size - at;
		if ((copies[n] = malloc(length + 1)) == NULL)
			abort();
		memcpy(copies[n] + 1, data + at, length);
		at += length;
		args[n] = (sae_bytes_t){ .data = copies[n] + 1, .size = length };
		sized = sized && length == sizes[step][n];
	}
	memset(point, FUZZ_SENTINEL, sizeof(point));
	memset(scalar, FUZZ_SENTINEL, sizeof(scalar));
	memset(element, FUZZ_SENTINEL, sizeof(element));
	memset(k, FUZZ_SENTINEL, sizeof(k));

	switch (step) {
	case FUZZ_PT:
		status = sae_pt(args[0], args[1], point);
		fuzz_check(status == SAE_OK || status == SAE_BADARG || status == SAE_FAILED);
		fuzz_check(sized || status == SAE_BADARG);
		fuzz_check(status == SAE_OK ? fuzz_is_point(point) : fuzz_untouched(point, sizeof(point)));
		break;
	case FUZZ_COMMIT:
		status = sae_commit(args[0], args[1], args[2], args[3], point, scalar, element);
		fuzz_check(status != SAE_INFINITY);
		fuzz_check(sized || status == SAE_BADARG);
		if (status == SAE_OK || status == SAE_RETRY)
			fuzz_check(fuzz_is_point(args[0].data) && fuzz_is_scalar(args[1].data, 1));
		if (status != SAE_OK) {
			fuzz_check(fuzz_untouched(point, sizeof(point)) && fuzz_untouched(scalar, sizeof(scalar)) &&
			    fuzz_untouched(element, sizeof(element)));
			break;
		}
		fuzz_check(fuzz_is_scalar(args[2].data, 2) && fuzz_is_scalar(args[3].data, 2));
		fuzz_check(fuzz_is_point(point) && fuzz_is_scalar(scalar, 2) && fuzz_is_point(element) &&
		    fuzz_is_sum(scalar, args[2].data, args[3].data));
		status = sae_key((sae_bytes_t){ point, sizeof(point) }, args[2], (sae_bytes_t){ scalar, sizeof(scalar) },
		    (sae_bytes_t){ element, sizeof(element) }, k);
		/* The group's order is prime, so rand x (rand x PWE) is never infinity. */
		fuzz_check(status == SAE_FAILED || (status == SAE_OK && fuzz_is_own_key(k, point, args[2].data)));
		break;
	case FUZZ_KEY:
		status = sae_key(args[0], args[1], args[2], args[3], k);
		fuzz_check(status != SAE_RETRY);
		fuzz_check(sized || status == SAE_BADARG);
		fuzz_check(status == SAE_OK || fuzz_untouched(k, sizeof(k)));
		if (status == SAE_OK || status == SAE_INFINITY)
			fuzz_check(fuzz_is_point(args[0].data) && fuzz_is_scalar(args[1].data, 2) &&
			    fuzz_is_scalar(args[2].data, 2) && fuzz_is_point(args[3].data));
		break;
	}
	for (n = 0; n < FUZZ_ARGUMENTS; n++)
		free(copies[n]);
	return (0);
}
