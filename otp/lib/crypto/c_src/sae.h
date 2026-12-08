/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * SAE's secret-dependent arithmetic on P-256 for hash-to-element (IEEE
 * 802.11-2020 12.4; the standard is not among the sources this file was
 * written from, so no sub-clause is cited), three whole steps over bytes
 * (docs/design-wifi.md, "OTP's crypto: SAE's arithmetic"). Nothing here
 * knows Erlang: crypto's NIF and any other binding pass byte strings in and
 * take byte strings out.
 *
 * A point is SEC1's uncompressed form, 0x04 then X and Y of 32 bytes each;
 * a scalar is 32 bytes big-endian. A point whose coordinates are not below
 * p or do not satisfy the curve's equation is refused. Each step takes the
 * same time and the same path whatever the values of its arguments, given
 * their sizes and its answer, and clears every value it makes before it
 * returns; it writes its outputs only when it answers SAE_OK.
 */

#ifndef SAE_H
#define SAE_H

#include <stddef.h>

#define SAE_HASHED_BYTES	48	/* a hashed value, before reduction modulo p */
#define SAE_SCALAR_BYTES	32
#define SAE_POINT_BYTES		65

typedef enum {
	SAE_OK,
	SAE_BADARG,	/* a malformed or out-of-range argument */
	SAE_RETRY,	/* sae_commit: rand, mask or their sum outside 2 to r - 1 */
	SAE_INFINITY	/* sae_key: the shared point is the point at infinity */
} sae_status_t;

/* An argument: size bytes at data, checked against the size it must have. */
typedef struct {
	const unsigned char	*data;
	size_t			 size;
} sae_bytes_t;

/*
 * PT, the sum of the simplified SWU images of u1 and u2, each a hashed value
 * reduced modulo p (RFC 9380 6.6.2, with Z = -10 as its 8.2 gives P-256).
 */
sae_status_t	sae_pt(sae_bytes_t u1, sae_bytes_t u2, unsigned char pt[SAE_POINT_BYTES]);

/*
 * PWE = val x PT, scalar = (rand + mask) mod r and element = -(mask x PWE).
 * val is from 1 to r - 1, as its derivation from the two addresses gives;
 * rand and mask are any 32 bytes, and the answer is SAE_RETRY, with nothing
 * computed past the check, when either is outside 2 to r - 1 or the scalar
 * is below 2.
 */
sae_status_t	sae_commit(sae_bytes_t pt, sae_bytes_t val, sae_bytes_t rand, sae_bytes_t mask,
		    unsigned char pwe[SAE_POINT_BYTES], unsigned char scalar[SAE_SCALAR_BYTES],
		    unsigned char element[SAE_POINT_BYTES]);

/*
 * The x-coordinate of K = rand x (peer_scalar x PWE + peer_element), or
 * SAE_INFINITY. rand and peer_scalar are from 2 to r - 1.
 */
sae_status_t	sae_key(sae_bytes_t pwe, sae_bytes_t rand, sae_bytes_t peer_scalar,
		    sae_bytes_t peer_element, unsigned char k[SAE_SCALAR_BYTES]);

#endif /* SAE_H */
