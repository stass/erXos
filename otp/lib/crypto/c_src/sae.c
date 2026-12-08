/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * SAE's arithmetic on P-256 (sae.h), over the field and point routines of
 * OpenSSL's P-256 method (ecp_nistz256.c:85-130, 250-256), written in
 * assembly for each architecture that has the method: Montgomery
 * multiplication, squaring, addition, subtraction and negation modulo p, and
 * Jacobian point addition and doubling. Each takes the same instructions and
 * touches the same memory whatever the values. OpenSSL exports no wrapper over
 * them, so this file declares them and builds the rest from them: the
 * exponentiations that invert, test a square and take a square root, the
 * simplified SWU map, the scalar multiplication and the scalar sum.
 *
 * Constant time by construction:
 *  - every exponent, loop bound and table index is a public constant;
 *  - no code here branches on a value or indexes memory by one: a choice
 *    between two values is a masked select (sae_select) under a mask made
 *    from the values by arithmetic (sae_mask);
 *  - each step decides its answer (badarg, retry or infinity) from masks
 *    over every value the answer depends on, and branches once on that
 *    decision, which the answer makes public anyway;
 *  - nothing else is called: no BIGNUM or EC_POINT routine, whose time and
 *    branches depend on the values, and no allocator.
 * The point addition branches once below this file: it doubles when its
 * inputs are the same finite point (ecp_nistz256-armv8.pl, .Ladd_double).
 * The ladder's two points always differ by the base, so it never meets that
 * case; PT's sum meets it only when the two images are equal, and K's sum
 * only for a peer element equal to the peer's scalar times PWE: a peer that
 * sends that for a guessed password can tell from the time whether the
 * guess was right, as the confirm the other side sends tells it anyway (a
 * residual of docs/design-wifi.md, "Security").
 *
 * Every value a step derives lives on the stack, in the frames of the step,
 * its helpers and OpenSSL's routines, since nothing here allocates, and in
 * registers. Each public function calls its step, never inlined, so the
 * step's frame is gone when it returns and the public function's own holds
 * nothing of it; the step clears its working struct, the public function
 * the stack below it (sae_wipe_stack), and the compiler the registers
 * (SAE_LEAVES_NO_REGISTER). The outputs are written only once the step
 * succeeded.
 */

#include "sae.h"

#include <string.h>

#include <openssl/bn.h>
#include <openssl/crypto.h>

#define SAE_LIMBS	(SAE_SCALAR_BYTES / BN_BYTES)
#define SAE_BITS	(8 * SAE_SCALAR_BYTES)

/* A number below 2^256, in limbs from the least significant: a scalar, an exponent or a coordinate. */
typedef struct {
	BN_ULONG	v[SAE_LIMBS];
} sae_num_t;

/* An element of the field, below p, in Montgomery form (times 2^256 mod p). */
typedef struct {
	BN_ULONG	v[SAE_LIMBS];
} sae_fe_t;

/* A point in Jacobian coordinates, the point at infinity when z is 0: OpenSSL's P256_POINT. */
typedef struct {
	sae_fe_t	x, y, z;
} sae_point_t;

_Static_assert(sizeof(sae_point_t) == 3 * SAE_SCALAR_BYTES, "sae_point_t must have P256_POINT's layout");

/*
 * OpenSSL's P-256 routines, which no header declares: copied from
 * ecp_nistz256.c:85-130 and 250-256, where a change of theirs must be
 * followed here. The field's take and give values below p.
 */
void	ecp_nistz256_to_mont(BN_ULONG res[SAE_LIMBS], const BN_ULONG in[SAE_LIMBS]);
void	ecp_nistz256_from_mont(BN_ULONG res[SAE_LIMBS], const BN_ULONG in[SAE_LIMBS]);
void	ecp_nistz256_mul_mont(BN_ULONG res[SAE_LIMBS], const BN_ULONG a[SAE_LIMBS], const BN_ULONG b[SAE_LIMBS]);
void	ecp_nistz256_sqr_mont(BN_ULONG res[SAE_LIMBS], const BN_ULONG a[SAE_LIMBS]);
void	ecp_nistz256_add(BN_ULONG res[SAE_LIMBS], const BN_ULONG a[SAE_LIMBS], const BN_ULONG b[SAE_LIMBS]);
void	ecp_nistz256_sub(BN_ULONG res[SAE_LIMBS], const BN_ULONG a[SAE_LIMBS], const BN_ULONG b[SAE_LIMBS]);
void	ecp_nistz256_neg(BN_ULONG res[SAE_LIMBS], const BN_ULONG a[SAE_LIMBS]);
void	ecp_nistz256_point_add(sae_point_t *r, const sae_point_t *a, const sae_point_t *b);
void	ecp_nistz256_point_double(sae_point_t *r, const sae_point_t *a);

/* P-256's prime, coefficient b and order (SEC 2; openssl/crypto/ec/ec_curve.c:357-379); a is -3. */
static const unsigned char sae_p[SAE_SCALAR_BYTES] = {
	0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
};
static const unsigned char sae_b[SAE_SCALAR_BYTES] = {
	0x5a, 0xc6, 0x35, 0xd8, 0xaa, 0x3a, 0x93, 0xe7, 0xb3, 0xeb, 0xbd, 0x55, 0x76, 0x98, 0x86, 0xbc,
	0x65, 0x1d, 0x06, 0xb0, 0xcc, 0x53, 0xb0, 0xf6, 0x3b, 0xce, 0x3c, 0x3e, 0x27, 0xd2, 0x60, 0x4b,
};
static const unsigned char sae_n[SAE_SCALAR_BYTES] = {
	0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xbc, 0xe6, 0xfa, 0xad, 0xa7, 0x17, 0x9e, 0x84, 0xf3, 0xb9, 0xca, 0xc2, 0xfc, 0x63, 0x25, 0x51,
};

/* The constants each step uses, derived from the three above. */
typedef struct {
	sae_num_t	p, n;
	sae_num_t	inverse;	/* p - 2: x^(p-2) is 1/x, and 0 for 0 */
	sae_num_t	euler;		/* (p - 1) / 2: x^((p-1)/2) is 0 or 1 for a square */
	sae_num_t	root;		/* (p + 1) / 4: a square root, as p = 3 mod 4 */
	sae_fe_t	one, a, b;
	sae_fe_t	z;		/* RFC 9380 8.2's Z for P-256, -10 */
} sae_curve_t;

/*
 * All ones when bit is 1 and 0 when it is 0. The volatile read keeps the
 * compiler from learning that the mask takes one of two values, which could
 * let it turn a masked select back into a branch.
 */
static BN_ULONG
sae_mask(BN_ULONG bit)
{
	volatile BN_ULONG copy = bit;

	return ((BN_ULONG)0 - copy);
}

/* All ones when every limb is 0. */
static BN_ULONG
sae_zero_mask(const BN_ULONG v[SAE_LIMBS])
{
	BN_ULONG any = 0;

	for (int i = 0; i < SAE_LIMBS; i++)
		any |= v[i];
	return (sae_mask(1 ^ ((any | ((BN_ULONG)0 - any)) >> (BN_BITS2 - 1))));
}

/* out = mask ? a : b, limb by limb over size bytes; out may be a or b. */
static void
sae_select(BN_ULONG mask, void *out, const void *a, const void *b, size_t size)
{
	BN_ULONG *o = out;
	const BN_ULONG *x = a, *y = b;

	for (size_t i = 0; i < size / sizeof(BN_ULONG); i++)
		o[i] = (x[i] & mask) | (y[i] & ~mask);
}

/* a + b modulo 2^256, and the carry out of the top limb. */
static BN_ULONG
sae_add(sae_num_t *out, const sae_num_t *a, const sae_num_t *b)
{
	BN_ULONG carry = 0;

	for (int i = 0; i < SAE_LIMBS; i++) {
		BN_ULONG s = a->v[i] + b->v[i], r = s + carry;

		carry = (BN_ULONG)(s < a->v[i]) | (BN_ULONG)(r < s);
		out->v[i] = r;
	}
	return (carry);
}

/* a - b modulo 2^256, and the borrow out of the top limb: 1 when a < b. */
static BN_ULONG
sae_sub(sae_num_t *out, const sae_num_t *a, const sae_num_t *b)
{
	BN_ULONG borrow = 0;

	for (int i = 0; i < SAE_LIMBS; i++) {
		BN_ULONG d = a->v[i] - b->v[i], r = d - borrow;

		borrow = (BN_ULONG)(a->v[i] < b->v[i]) | (BN_ULONG)(d < borrow);
		out->v[i] = r;
	}
	return (borrow);
}

/* All ones when a < b. */
static BN_ULONG
sae_less_mask(const sae_num_t *a, const sae_num_t *b)
{
	sae_num_t difference;

	return (sae_mask(sae_sub(&difference, a, b)));
}

/* A number from size big-endian bytes, at most 32. */
static sae_num_t
sae_num(const unsigned char *in, size_t size)
{
	sae_num_t out = { { 0 } };

	for (size_t i = 0; i < size; i++) {
		size_t bit = 8 * (size - 1 - i);

		out.v[bit / BN_BITS2] |= (BN_ULONG)in[i] << (bit % BN_BITS2);
	}
	return (out);
}

static void
sae_num_bytes(const sae_num_t *in, unsigned char out[SAE_SCALAR_BYTES])
{
	for (size_t i = 0; i < SAE_SCALAR_BYTES; i++) {
		size_t bit = 8 * (SAE_SCALAR_BYTES - 1 - i);

		out[i] = (unsigned char)(in->v[bit / BN_BITS2] >> (bit % BN_BITS2));
	}
}

/* A small number, for the constants. */
static sae_num_t
sae_small(BN_ULONG value)
{
	sae_num_t out = { { value } };

	return (out);
}

/* x / 2^shift, for 0 < shift < BN_BITS2. */
static void
sae_shift(sae_num_t *x, int shift)
{
	for (int i = 0; i < SAE_LIMBS; i++)
		x->v[i] = x->v[i] >> shift | (i + 1 < SAE_LIMBS ? x->v[i + 1] << (BN_BITS2 - shift) : 0);
}

/* The field element of a number below p. */
static sae_fe_t
sae_fe(const sae_num_t *x)
{
	sae_fe_t out;

	ecp_nistz256_to_mont(out.v, x->v);
	return (out);
}

static sae_curve_t
sae_curve(void)
{
	sae_curve_t c;
	sae_num_t b = sae_num(sae_b, sizeof(sae_b)), one = sae_small(1), two = sae_small(2);
	sae_num_t three = sae_small(3), ten = sae_small(10);

	c.p = sae_num(sae_p, sizeof(sae_p));
	c.n = sae_num(sae_n, sizeof(sae_n));
	(void)sae_sub(&c.inverse, &c.p, &two);
	(void)sae_sub(&c.euler, &c.p, &one);
	sae_shift(&c.euler, 1);
	(void)sae_add(&c.root, &c.p, &one);
	sae_shift(&c.root, 2);
	c.one = sae_fe(&one);
	c.b = sae_fe(&b);
	c.a = sae_fe(&three);
	ecp_nistz256_neg(c.a.v, c.a.v);
	c.z = sae_fe(&ten);
	ecp_nistz256_neg(c.z.v, c.z.v);
	return (c);
}

static sae_fe_t
sae_mul(const sae_fe_t *a, const sae_fe_t *b)
{
	sae_fe_t out;

	ecp_nistz256_mul_mont(out.v, a->v, b->v);
	return (out);
}

static sae_fe_t
sae_sum(const sae_fe_t *a, const sae_fe_t *b)
{
	sae_fe_t out;

	ecp_nistz256_add(out.v, a->v, b->v);
	return (out);
}

/* x^e for a public exponent e, by squaring and multiplying from its top bit. */
static sae_fe_t
sae_pow(const sae_fe_t *x, const sae_num_t *e, const sae_curve_t *c)
{
	sae_fe_t acc = c->one;

	for (int bit = SAE_BITS - 1; bit >= 0; bit--) {
		ecp_nistz256_sqr_mont(acc.v, acc.v);
		if ((e->v[bit / BN_BITS2] >> (bit % BN_BITS2)) & 1)
			ecp_nistz256_mul_mont(acc.v, acc.v, x->v);
	}
	return (acc);
}

/* g(x) = x^3 + a x + b, the curve's right-hand side. */
static sae_fe_t
sae_rhs(const sae_fe_t *x, const sae_curve_t *c)
{
	sae_fe_t g;

	ecp_nistz256_sqr_mont(g.v, x->v);
	ecp_nistz256_add(g.v, g.v, c->a.v);
	ecp_nistz256_mul_mont(g.v, g.v, x->v);
	ecp_nistz256_add(g.v, g.v, c->b.v);
	return (g);
}

/*
 * The point an encoding names, and a mask of whether it names a point of the
 * curve: SEC1's uncompressed form, both coordinates below p, y^2 = g(x).
 * The caller has checked the size.
 */
static BN_ULONG
sae_read_point(const unsigned char in[SAE_POINT_BYTES], sae_point_t *out, const sae_curve_t *c)
{
	struct {
		sae_num_t	x, y;
		sae_fe_t	y2, g;
	} w;
	sae_num_t zero = sae_small(0);
	BN_ULONG ok;

	w.x = sae_num(in + 1, SAE_SCALAR_BYTES);
	w.y = sae_num(in + 1 + SAE_SCALAR_BYTES, SAE_SCALAR_BYTES);
	ok = sae_mask(in[0] == 0x04) & sae_less_mask(&w.x, &c->p) & sae_less_mask(&w.y, &c->p);
	/* Out of range, the coordinates are replaced by 0 so that the routines get values below p. */
	sae_select(ok, &w.x, &w.x, &zero, sizeof(w.x));
	sae_select(ok, &w.y, &w.y, &zero, sizeof(w.y));
	out->x = sae_fe(&w.x);
	out->y = sae_fe(&w.y);
	out->z = c->one;
	ecp_nistz256_sqr_mont(w.y2.v, out->y.v);
	w.g = sae_rhs(&out->x, c);
	ecp_nistz256_sub(w.g.v, w.g.v, w.y2.v);
	ok &= sae_zero_mask(w.g.v);
	return (ok);
}

/* The scalar 32 bytes name, and a mask of whether it is from low to n - 1. The caller has checked the size. */
static BN_ULONG
sae_read_scalar(const unsigned char in[SAE_SCALAR_BYTES], BN_ULONG low, sae_num_t *out, const sae_curve_t *c)
{
	sae_num_t floor = sae_small(low);

	*out = sae_num(in, SAE_SCALAR_BYTES);
	return (sae_less_mask(out, &c->n) & ~sae_less_mask(out, &floor));
}

/* A point other than infinity in SEC1's uncompressed form. */
static void
sae_write_point(const sae_point_t *point, unsigned char out[SAE_POINT_BYTES], const sae_curve_t *c)
{
	struct {
		sae_fe_t	zinv, zinv2, x, y;
		sae_num_t	plain;
	} w;

	w.zinv = sae_pow(&point->z, &c->inverse, c);
	w.zinv2 = sae_mul(&w.zinv, &w.zinv);
	w.x = sae_mul(&point->x, &w.zinv2);
	w.y = sae_mul(&point->y, &w.zinv2);
	w.y = sae_mul(&w.y, &w.zinv);
	out[0] = 0x04;
	ecp_nistz256_from_mont(w.plain.v, w.x.v);
	sae_num_bytes(&w.plain, out + 1);
	ecp_nistz256_from_mont(w.plain.v, w.y.v);
	sae_num_bytes(&w.plain, out + 1 + SAE_SCALAR_BYTES);
}

/* Exchanges a and b, of size bytes, when mask is all ones. */
static void
sae_cswap(BN_ULONG mask, void *a, void *b, size_t size)
{
	BN_ULONG *x = a, *y = b;

	for (size_t i = 0; i < size / sizeof(BN_ULONG); i++) {
		BN_ULONG d = (x[i] ^ y[i]) & mask;

		x[i] ^= d;
		y[i] ^= d;
	}
}

/*
 * k x point by a Montgomery ladder over all 256 bits of k. R0 starts at
 * infinity (z = 0) and R1 at the point, and R1 - R0 is the point
 * throughout: a bit of 0 makes R1 = R0 + R1 and R0 = 2 R0, a bit of 1
 * R0 = R0 + R1 and R1 = 2 R1. So that both take the same path, r0 holds
 * R1 and r1 holds R0 while swapped is 1: each bit exchanges the two when
 * it differs from the last, and the step always adds into r1 and doubles r0.
 */
static sae_point_t
sae_scale(const sae_num_t *k, const sae_point_t *point)
{
	sae_point_t r0 = { 0 }, r1 = *point, next;
	BN_ULONG swapped = 0;

	for (int bit = SAE_BITS - 1; bit >= 0; bit--) {
		BN_ULONG b = (k->v[bit / BN_BITS2] >> (bit % BN_BITS2)) & 1;

		sae_cswap(sae_mask(b ^ swapped), &r0, &r1, sizeof(r0));
		swapped = b;
		ecp_nistz256_point_add(&next, &r0, &r1);
		r1 = next;
		ecp_nistz256_point_double(&next, &r0);
		r0 = next;
	}
	sae_cswap(sae_mask(swapped), &r0, &r1, sizeof(r0));
	return (r0);
}

/* The SWU map's two candidates for x1 that depend on the curve alone. */
typedef struct {
	sae_fe_t	neg_b_over_a;	/* -b / a */
	sae_fe_t	b_over_za;	/* b / (Z a) */
} sae_map_t;

static sae_map_t
sae_map(const sae_curve_t *c)
{
	sae_map_t map;
	sae_fe_t inv;

	inv = sae_pow(&c->a, &c->inverse, c);
	map.neg_b_over_a = sae_mul(&c->b, &inv);
	ecp_nistz256_neg(map.neg_b_over_a.v, map.neg_b_over_a.v);
	inv = sae_mul(&c->z, &c->a);
	inv = sae_pow(&inv, &c->inverse, c);
	map.b_over_za = sae_mul(&c->b, &inv);
	return (map);
}

/*
 * The simplified SWU map of u, below p, onto a point (RFC 9380 6.6.2, with
 * Z = -10 from its 8.2 and the sign of y taken from u's parity):
 * tv = Z^2 u^4 + Z u^2; x1 = -b/a (1 + 1/tv), or b/(Z a) where tv is 0;
 * x = x1 when g(x1) is a square, else x2 = Z u^2 x1; y = sqrt(g(x)),
 * negated when its parity differs from u's. p = 3 mod 4, so the square
 * root is g(x)^((p + 1) / 4) and the square test is Euler's criterion:
 * g^((p - 1) / 2) is 0 or 1 for a square.
 */
static sae_point_t
sae_sswu(const sae_num_t *u, const sae_map_t *map, const sae_curve_t *c)
{
	struct {
		sae_fe_t	u, zu2, tv, inv_tv, x1_general, x1, gx1, euler, euler_less_one, x2, gx, y, neg_y;
		sae_num_t	y_plain;
		sae_point_t	out;
	} w;
	BN_ULONG tv_zero, square, flip;

	w.u = sae_fe(u);
	ecp_nistz256_sqr_mont(w.zu2.v, w.u.v);
	w.zu2 = sae_mul(&w.zu2, &c->z);
	ecp_nistz256_sqr_mont(w.tv.v, w.zu2.v);
	w.tv = sae_sum(&w.tv, &w.zu2);
	tv_zero = sae_zero_mask(w.tv.v);
	w.inv_tv = sae_pow(&w.tv, &c->inverse, c);
	w.inv_tv = sae_sum(&w.inv_tv, &c->one);
	w.x1_general = sae_mul(&map->neg_b_over_a, &w.inv_tv);
	sae_select(tv_zero, &w.x1, &map->b_over_za, &w.x1_general, sizeof(w.x1));
	w.gx1 = sae_rhs(&w.x1, c);
	w.euler = sae_pow(&w.gx1, &c->euler, c);
	ecp_nistz256_sub(w.euler_less_one.v, w.euler.v, c->one.v);
	square = sae_zero_mask(w.euler.v) | sae_zero_mask(w.euler_less_one.v);
	w.x2 = sae_mul(&w.zu2, &w.x1);
	sae_select(square, &w.out.x, &w.x1, &w.x2, sizeof(w.out.x));
	w.gx = sae_rhs(&w.out.x, c);
	w.y = sae_pow(&w.gx, &c->root, c);
	ecp_nistz256_from_mont(w.y_plain.v, w.y.v);
	flip = sae_mask((w.y_plain.v[0] ^ u->v[0]) & 1);
	ecp_nistz256_neg(w.neg_y.v, w.y.v);
	sae_select(flip, &w.out.y, &w.neg_y, &w.y, sizeof(w.out.y));
	w.out.z = c->one;
	return (w.out);
}

/* A hashed value of 48 bytes reduced modulo p: (hi 2^256 + lo) mod p. */
static sae_num_t
sae_reduce(const unsigned char in[SAE_HASHED_BYTES], const sae_curve_t *c)
{
	struct {
		sae_num_t	hi, lo, less, out;
	} w;
	BN_ULONG borrow;
	sae_num_t out;

	w.hi = sae_num(in, SAE_HASHED_BYTES - SAE_SCALAR_BYTES);
	w.lo = sae_num(in + SAE_HASHED_BYTES - SAE_SCALAR_BYTES, SAE_SCALAR_BYTES);
	/* hi < 2^128 < p, and its Montgomery form, as a number, is hi 2^256 mod p. */
	ecp_nistz256_to_mont(w.hi.v, w.hi.v);
	/* lo < 2^256 < 2p, so one subtraction of p reduces it. */
	borrow = sae_sub(&w.less, &w.lo, &c->p);
	sae_select(sae_mask(borrow), &w.lo, &w.lo, &w.less, sizeof(w.lo));
	ecp_nistz256_add(w.out.v, w.hi.v, w.lo.v);
	out = w.out;
	return (out);
}

static __attribute__((noinline)) sae_status_t
sae_pt_step(sae_bytes_t u1, sae_bytes_t u2, unsigned char pt[SAE_POINT_BYTES])
{
	sae_curve_t c = sae_curve();
	struct {
		sae_num_t	u1, u2;
		sae_point_t	q1, q2, sum;
	} w;
	sae_map_t map;
	sae_status_t status;

	if (u1.size != SAE_HASHED_BYTES || u2.size != SAE_HASHED_BYTES)
		return (SAE_BADARG);
	w.u1 = sae_reduce(u1.data, &c);
	w.u2 = sae_reduce(u2.data, &c);
	map = sae_map(&c);
	w.q1 = sae_sswu(&w.u1, &map, &c);
	w.q2 = sae_sswu(&w.u2, &map, &c);
	ecp_nistz256_point_add(&w.sum, &w.q1, &w.q2);
	/* Two images that cancel give no PT; the hashed values are refused. */
	status = sae_zero_mask(w.sum.z.v) ? SAE_BADARG : SAE_OK;
	if (status == SAE_OK)
		sae_write_point(&w.sum, pt, &c);
	OPENSSL_cleanse(&w, sizeof(w));
	return (status);
}

static __attribute__((noinline)) sae_status_t
sae_commit_step(sae_bytes_t pt, sae_bytes_t val, sae_bytes_t rand, sae_bytes_t mask,
    unsigned char pwe[SAE_POINT_BYTES], unsigned char scalar[SAE_SCALAR_BYTES],
    unsigned char element[SAE_POINT_BYTES])
{
	sae_curve_t c = sae_curve();
	struct {
		sae_num_t	val, rand, mask, sum, less;
		sae_point_t	pt, pwe, element;
	} w;
	sae_num_t two = sae_small(2);
	BN_ULONG ok, in_range, carry, borrow;
	sae_status_t status = SAE_OK;

	if (pt.size != SAE_POINT_BYTES || val.size != SAE_SCALAR_BYTES || rand.size != SAE_SCALAR_BYTES ||
	    mask.size != SAE_SCALAR_BYTES)
		return (SAE_BADARG);
	ok = sae_read_point(pt.data, &w.pt, &c) & sae_read_scalar(val.data, 1, &w.val, &c);
	in_range = sae_read_scalar(rand.data, 2, &w.rand, &c) & sae_read_scalar(mask.data, 2, &w.mask, &c);
	/* The scalar (rand + mask) mod n: the sum is below 2n when rand and mask are in range. */
	carry = sae_add(&w.sum, &w.rand, &w.mask);
	borrow = sae_sub(&w.less, &w.sum, &c.n);
	sae_select(sae_mask(carry | (borrow ^ 1)), &w.sum, &w.less, &w.sum, sizeof(w.sum));
	in_range &= ~sae_less_mask(&w.sum, &two);
	if (!ok)
		status = SAE_BADARG;
	else if (!in_range)
		status = SAE_RETRY;
	if (status == SAE_OK) {
		w.pwe = sae_scale(&w.val, &w.pt);
		w.element = sae_scale(&w.mask, &w.pwe);
		ecp_nistz256_neg(w.element.y.v, w.element.y.v);
		sae_write_point(&w.pwe, pwe, &c);
		sae_num_bytes(&w.sum, scalar);
		sae_write_point(&w.element, element, &c);
	}
	OPENSSL_cleanse(&w, sizeof(w));
	return (status);
}

static __attribute__((noinline)) sae_status_t
sae_key_step(sae_bytes_t pwe, sae_bytes_t rand, sae_bytes_t peer_scalar, sae_bytes_t peer_element,
    unsigned char k[SAE_SCALAR_BYTES])
{
	sae_curve_t c = sae_curve();
	struct {
		sae_num_t	rand, scalar;
		sae_point_t	pwe, element, scaled, sum, k;
		unsigned char	point[SAE_POINT_BYTES];
	} w;
	BN_ULONG ok;
	sae_status_t status;

	if (pwe.size != SAE_POINT_BYTES || rand.size != SAE_SCALAR_BYTES ||
	    peer_scalar.size != SAE_SCALAR_BYTES || peer_element.size != SAE_POINT_BYTES)
		return (SAE_BADARG);
	ok = sae_read_point(pwe.data, &w.pwe, &c) & sae_read_scalar(rand.data, 2, &w.rand, &c) &
	    sae_read_scalar(peer_scalar.data, 2, &w.scalar, &c) & sae_read_point(peer_element.data, &w.element, &c);
	status = ok ? SAE_OK : SAE_BADARG;
	if (status == SAE_OK) {
		/* K = rand x (peer_scalar x PWE + peer_element) */
		w.scaled = sae_scale(&w.scalar, &w.pwe);
		ecp_nistz256_point_add(&w.sum, &w.scaled, &w.element);
		w.k = sae_scale(&w.rand, &w.sum);
		status = sae_zero_mask(w.k.z.v) ? SAE_INFINITY : SAE_OK;
	}
	if (status == SAE_OK) {
		sae_write_point(&w.k, w.point, &c);
		memcpy(k, w.point + 1, SAE_SCALAR_BYTES);
	}
	OPENSSL_cleanse(&w, sizeof(w));
	return (status);
}

/*
 * Clears SAE_STACK_WIPE bytes of the stack below its caller, where a step's
 * frame, its helpers' and OpenSSL's routines' lay: every value a step derives
 * lives there and nowhere else, as the step allocates nothing. The size is
 * well above the deepest chain, under 2 KiB in the target's -O2 build
 * (sae_key_step's, through sae_scale and OpenSSL's point addition); the
 * host test looks for a step's secrets below the caller after it returns.
 */
#define SAE_STACK_WIPE	8192

static __attribute__((noinline)) void
sae_wipe_stack(void)
{
	unsigned char area[SAE_STACK_WIPE];

	OPENSSL_cleanse(area, sizeof(area));
}

/*
 * A public function leaves no value of its step in a register: on return the
 * compiler clears every register a callee may leave changed, but the one its
 * result returns in (clang's and GCC's zero_call_used_regs). The step's
 * values pass through those registers, K's copy out through two vector
 * registers, and neither the step nor OPENSSL_cleanse clears them. A
 * register the convention has the callee preserve holds its caller's value
 * again once the step returned; of AArch64's v8-v15, whose lower halves are
 * the preserved part, a callee that used one restores it with a load of the
 * lower half, which clears the upper.
 */
#define SAE_LEAVES_NO_REGISTER	__attribute__((zero_call_used_regs("all")))

SAE_LEAVES_NO_REGISTER sae_status_t
sae_pt(sae_bytes_t u1, sae_bytes_t u2, unsigned char pt[SAE_POINT_BYTES])
{
	sae_status_t status = sae_pt_step(u1, u2, pt);

	sae_wipe_stack();
	return (status);
}

SAE_LEAVES_NO_REGISTER sae_status_t
sae_commit(sae_bytes_t pt, sae_bytes_t val, sae_bytes_t rand, sae_bytes_t mask,
    unsigned char pwe[SAE_POINT_BYTES], unsigned char scalar[SAE_SCALAR_BYTES],
    unsigned char element[SAE_POINT_BYTES])
{
	sae_status_t status = sae_commit_step(pt, val, rand, mask, pwe, scalar, element);

	sae_wipe_stack();
	return (status);
}

SAE_LEAVES_NO_REGISTER sae_status_t
sae_key(sae_bytes_t pwe, sae_bytes_t rand, sae_bytes_t peer_scalar, sae_bytes_t peer_element,
    unsigned char k[SAE_SCALAR_BYTES])
{
	sae_status_t status = sae_key_step(pwe, rand, peer_scalar, peer_element, k);

	sae_wipe_stack();
	return (status);
}
