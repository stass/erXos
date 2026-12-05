/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * SAE's arithmetic on P-256 (sae.h). Each step opens one curve context,
 * decodes and range-checks every argument before computing anything, and
 * leaves through one exit that clears and frees every value it made: the
 * BN_CTX's numbers are cleared when the context is freed (BN_POOL_finish,
 * openssl/crypto/bn/bn_ctx.c:300-313), each point is cleared as it is
 * freed, and the outputs are written only once the step has succeeded.
 * OpenSSL's multiplication frees its own copies of the scalar and the
 * point's multiples unwiped (ecp_nistz256.c:769-770), a residual of
 * docs/todo-network.md.
 *
 * The multiplications are EC_POINT_mul with one point and a scalar below
 * the order, constant-time under the P-256 method. The additions, the
 * negation, the scalar sum and the map's field arithmetic are not: that is
 * a recorded residual (docs/todo-network.md, "SAE not constant-time
 * throughout"), whose fix stays inside this file.
 */

#include "sae.h"

#include <string.h>

#include <openssl/bn.h>
#include <openssl/crypto.h>
#include <openssl/ec.h>
#include <openssl/obj_mac.h>

#define SAE_POINTS_MAX	4	/* the most points one step makes */

/* One step's curve, its numbers and the points it made, freed together. */
typedef struct {
	EC_GROUP	*group;
	BN_CTX		*bn;
	BIGNUM		*p, *a, *b;	/* the field's prime and the curve's coefficients */
	const BIGNUM	*r;		/* the group's order */
	EC_POINT	*points[SAE_POINTS_MAX];
	int		 npoints;
} sae_curve_t;

/* Opens P-256 with its constants; the caller closes it whatever this returns. */
static int
sae_curve_open(sae_curve_t *c)
{
	c->npoints = 0;
	c->group = EC_GROUP_new_by_curve_name(NID_X9_62_prime256v1);
	c->bn = BN_CTX_new();
	if (c->bn != NULL)
		BN_CTX_start(c->bn);
	if (c->group == NULL || c->bn == NULL)
		return (0);
	c->p = BN_CTX_get(c->bn);
	c->a = BN_CTX_get(c->bn);
	c->b = BN_CTX_get(c->bn);
	c->r = EC_GROUP_get0_order(c->group);
	return (c->b != NULL && EC_GROUP_get_curve(c->group, c->p, c->a, c->b, c->bn) == 1);
}

static void
sae_curve_close(sae_curve_t *c)
{
	for (int i = 0; i < c->npoints; i++)
		EC_POINT_clear_free(c->points[i]);
	if (c->bn != NULL) {
		BN_CTX_end(c->bn);
		BN_CTX_free(c->bn);
	}
	EC_GROUP_free(c->group);
}

/*
 * A number from the step's context, or NULL when OpenSSL cannot allocate.
 * Once one fails every later one fails too (bn_ctx.c:223-232), so a run of
 * them is checked by its last, with no BN operation between them.
 */
static BIGNUM *
sae_number(sae_curve_t *c)
{
	return (BN_CTX_get(c->bn));
}

/* A point the step owns until sae_curve_close, or NULL, past SAE_POINTS_MAX too. */
static EC_POINT *
sae_point(sae_curve_t *c)
{
	EC_POINT *point = c->npoints < SAE_POINTS_MAX ? EC_POINT_new(c->group) : NULL;

	if (point != NULL)
		c->points[c->npoints++] = point;
	return (point);
}

/* A point of the curve other than infinity, from its uncompressed form. */
static sae_status_t
sae_read_point(sae_curve_t *c, sae_bytes_t in, EC_POINT *out)
{
	if (in.size != SAE_POINT_BYTES || in.data[0] != POINT_CONVERSION_UNCOMPRESSED)
		return (SAE_BADARG);
	if (EC_POINT_oct2point(c->group, out, in.data, in.size, c->bn) != 1)
		return (SAE_BADARG);
	return (EC_POINT_is_at_infinity(c->group, out) ? SAE_BADARG : SAE_OK);
}

/* A 32-byte big-endian number, whatever its value. */
static sae_status_t
sae_read_number(sae_bytes_t in, BIGNUM *out)
{
	if (in.size != SAE_SCALAR_BYTES)
		return (SAE_BADARG);
	return (BN_bin2bn(in.data, (int)in.size, out) == NULL ? SAE_FAILED : SAE_OK);
}

/* Whether low <= x < r, for a low of 1 or 2. */
static int
sae_in_range(const sae_curve_t *c, const BIGNUM *x, int low)
{
	return (BN_cmp(x, c->r) < 0 && !BN_is_zero(x) && (low == 1 || !BN_is_one(x)));
}

/* A scalar from low to r - 1. */
static sae_status_t
sae_read_scalar(const sae_curve_t *c, sae_bytes_t in, int low, BIGNUM *out)
{
	sae_status_t status = sae_read_number(in, out);

	if (status == SAE_OK && !sae_in_range(c, out, low))
		status = SAE_BADARG;
	return (status);
}

static sae_status_t
sae_write_point(sae_curve_t *c, const EC_POINT *point, unsigned char out[SAE_POINT_BYTES])
{
	size_t written = EC_POINT_point2oct(c->group, point, POINT_CONVERSION_UNCOMPRESSED, out,
	    SAE_POINT_BYTES, c->bn);

	return (written == SAE_POINT_BYTES ? SAE_OK : SAE_FAILED);
}

/* g(x) = x^3 + a x + b, the curve's right-hand side. */
static int
sae_curve_rhs(sae_curve_t *c, BIGNUM *out, const BIGNUM *x)
{
	return (BN_mod_sqr(out, x, c->p, c->bn) && BN_mod_add(out, out, c->a, c->p, c->bn) &&
	    BN_mod_mul(out, out, x, c->p, c->bn) && BN_mod_add(out, out, c->b, c->p, c->bn));
}

/*
 * The simplified SWU map of u, already below p, onto a point (RFC 9380
 * 6.6.2, with Z = -10 from its 8.2 and the sign of y taken from u's):
 * x1 = -b/a (1 + 1/(Z^2 u^4 + Z u^2)), or b/(Z a) where that denominator is
 * 0; x = x1 when g(x1) is a square, else Z u^2 x1; y = sqrt(g(x)), negated
 * when its parity differs from u's. p = 3 mod 4, so the square root is
 * g(x)^((p + 1) / 4) and the square test is Euler's criterion. On 0 the
 * caller fails the step.
 */
static int
sae_sswu(sae_curve_t *c, const BIGNUM *u, EC_POINT *out)
{
	BIGNUM *z = sae_number(c), *t1 = sae_number(c), *m = sae_number(c), *x = sae_number(c);
	BIGNUM *gx = sae_number(c), *y = sae_number(c), *inv_a = sae_number(c), *exp = sae_number(c);

	if (exp == NULL)
		return (0);
	/* z = p - 10; t1 = z u^2; m = t1^2 + t1. */
	if (BN_copy(z, c->p) == NULL || !BN_sub_word(z, 10) ||
	    !BN_mod_sqr(t1, u, c->p, c->bn) || !BN_mod_mul(t1, t1, z, c->p, c->bn) ||
	    !BN_mod_sqr(m, t1, c->p, c->bn) || !BN_mod_add(m, m, t1, c->p, c->bn))
		return (0);
	if (BN_is_zero(m)) {
		/* x1 = b / (z a) */
		if (!BN_mod_mul(x, z, c->a, c->p, c->bn) ||
		    BN_mod_inverse(x, x, c->p, c->bn) == NULL ||
		    !BN_mod_mul(x, x, c->b, c->p, c->bn))
			return (0);
	} else {
		/* x1 = (-b / a) (1 + 1/m), m becoming 1 + 1/m */
		if (BN_mod_inverse(m, m, c->p, c->bn) == NULL || !BN_add_word(m, 1) ||
		    BN_mod_inverse(inv_a, c->a, c->p, c->bn) == NULL ||
		    !BN_mod_mul(x, c->b, inv_a, c->p, c->bn) ||
		    !BN_mod_sub(x, c->p, x, c->p, c->bn) ||
		    !BN_mod_mul(x, x, m, c->p, c->bn))
			return (0);
	}
	/* Euler's criterion on g(x1): g(x1)^((p - 1) / 2) is 0 or 1 for a square. */
	if (!sae_curve_rhs(c, gx, x) || !BN_rshift1(exp, c->p) ||
	    !BN_mod_exp(y, gx, exp, c->p, c->bn))
		return (0);
	if (!BN_is_zero(y) && !BN_is_one(y)) {
		/* x = x2 = t1 x1 */
		if (!BN_mod_mul(x, t1, x, c->p, c->bn) || !sae_curve_rhs(c, gx, x))
			return (0);
	}
	/* y = g(x)^((p + 1) / 4), with u's parity. */
	if (!BN_add(exp, c->p, BN_value_one()) || !BN_rshift(exp, exp, 2) ||
	    !BN_mod_exp(y, gx, exp, c->p, c->bn))
		return (0);
	if (BN_is_odd(y) != BN_is_odd(u) && !BN_mod_sub(y, c->p, y, c->p, c->bn))
		return (0);
	return (EC_POINT_set_affine_coordinates(c->group, out, x, y, c->bn) == 1);
}

sae_status_t
sae_pt(sae_bytes_t u1, sae_bytes_t u2, unsigned char pt[SAE_POINT_BYTES])
{
	sae_curve_t c;
	sae_status_t status = SAE_FAILED;
	BIGNUM *n1, *n2;
	EC_POINT *q1, *q2;

	if (!sae_curve_open(&c))
		goto out;
	n1 = sae_number(&c);
	n2 = sae_number(&c);
	q1 = sae_point(&c);
	q2 = sae_point(&c);
	if (n2 == NULL || q1 == NULL || q2 == NULL)
		goto out;
	if (u1.size != SAE_HASHED_BYTES || u2.size != SAE_HASHED_BYTES) {
		status = SAE_BADARG;
		goto out;
	}
	if (BN_bin2bn(u1.data, (int)u1.size, n1) == NULL || BN_bin2bn(u2.data, (int)u2.size, n2) == NULL ||
	    !BN_nnmod(n1, n1, c.p, c.bn) || !BN_nnmod(n2, n2, c.p, c.bn) ||
	    !sae_sswu(&c, n1, q1) || !sae_sswu(&c, n2, q2) || !EC_POINT_add(c.group, q1, q1, q2, c.bn))
		goto out;
	/* Two images that cancel give no PT; the hashed values are refused. */
	status = EC_POINT_is_at_infinity(c.group, q1) ? SAE_BADARG : sae_write_point(&c, q1, pt);
out:
	sae_curve_close(&c);
	return (status);
}

sae_status_t
sae_commit(sae_bytes_t pt, sae_bytes_t val, sae_bytes_t rand, sae_bytes_t mask,
    unsigned char pwe[SAE_POINT_BYTES], unsigned char scalar[SAE_SCALAR_BYTES],
    unsigned char element[SAE_POINT_BYTES])
{
	sae_curve_t c;
	sae_status_t status = SAE_FAILED;
	BIGNUM *v, *ra, *ma, *s;
	EC_POINT *base, *pw, *el;
	unsigned char s_out[SAE_SCALAR_BYTES], pw_out[SAE_POINT_BYTES], el_out[SAE_POINT_BYTES];

	if (!sae_curve_open(&c))
		goto out;
	v = sae_number(&c);
	ra = sae_number(&c);
	ma = sae_number(&c);
	s = sae_number(&c);
	base = sae_point(&c);
	pw = sae_point(&c);
	el = sae_point(&c);
	if (s == NULL || base == NULL || pw == NULL || el == NULL)
		goto out;
	if ((status = sae_read_point(&c, pt, base)) != SAE_OK ||
	    (status = sae_read_scalar(&c, val, 1, v)) != SAE_OK ||
	    (status = sae_read_number(rand, ra)) != SAE_OK ||
	    (status = sae_read_number(mask, ma)) != SAE_OK)
		goto out;
	status = SAE_FAILED;
	if (!BN_mod_add(s, ra, ma, c.r, c.bn))
		goto out;
	if (!sae_in_range(&c, ra, 2) || !sae_in_range(&c, ma, 2) || !sae_in_range(&c, s, 2)) {
		status = SAE_RETRY;
		goto out;
	}
	if (!EC_POINT_mul(c.group, pw, NULL, base, v, c.bn) ||
	    !EC_POINT_mul(c.group, el, NULL, pw, ma, c.bn) || !EC_POINT_invert(c.group, el, c.bn))
		goto out;
	if (BN_bn2binpad(s, s_out, SAE_SCALAR_BYTES) != SAE_SCALAR_BYTES ||
	    (status = sae_write_point(&c, pw, pw_out)) != SAE_OK ||
	    (status = sae_write_point(&c, el, el_out)) != SAE_OK)
		goto out;
	memcpy(scalar, s_out, sizeof(s_out));
	memcpy(pwe, pw_out, sizeof(pw_out));
	memcpy(element, el_out, sizeof(el_out));
out:
	OPENSSL_cleanse(s_out, sizeof(s_out));
	OPENSSL_cleanse(pw_out, sizeof(pw_out));
	OPENSSL_cleanse(el_out, sizeof(el_out));
	sae_curve_close(&c);
	return (status);
}

sae_status_t
sae_key(sae_bytes_t pwe, sae_bytes_t rand, sae_bytes_t peer_scalar, sae_bytes_t peer_element,
    unsigned char k[SAE_SCALAR_BYTES])
{
	sae_curve_t c;
	sae_status_t status = SAE_FAILED;
	BIGNUM *ra, *ps, *x;
	EC_POINT *pw, *pe, *sum, *kp;

	if (!sae_curve_open(&c))
		goto out;
	ra = sae_number(&c);
	ps = sae_number(&c);
	x = sae_number(&c);
	pw = sae_point(&c);
	pe = sae_point(&c);
	sum = sae_point(&c);
	kp = sae_point(&c);
	if (x == NULL || pw == NULL || pe == NULL || sum == NULL || kp == NULL)
		goto out;
	if ((status = sae_read_point(&c, pwe, pw)) != SAE_OK ||
	    (status = sae_read_scalar(&c, rand, 2, ra)) != SAE_OK ||
	    (status = sae_read_scalar(&c, peer_scalar, 2, ps)) != SAE_OK ||
	    (status = sae_read_point(&c, peer_element, pe)) != SAE_OK)
		goto out;
	status = SAE_FAILED;
	/* K = rand x (peer_scalar x PWE + peer_element) */
	if (!EC_POINT_mul(c.group, sum, NULL, pw, ps, c.bn) || !EC_POINT_add(c.group, sum, sum, pe, c.bn) ||
	    !EC_POINT_mul(c.group, kp, NULL, sum, ra, c.bn))
		goto out;
	if (EC_POINT_is_at_infinity(c.group, kp)) {
		status = SAE_INFINITY;
		goto out;
	}
	if (EC_POINT_get_affine_coordinates(c.group, kp, x, NULL, c.bn) == 1 &&
	    BN_bn2binpad(x, k, SAE_SCALAR_BYTES) == SAE_SCALAR_BYTES)
		status = SAE_OK;
out:
	sae_curve_close(&c);
	return (status);
}
