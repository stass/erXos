/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The second unit of test/host/type_layout_test.rb's image: Shared as
 * type_layout_a.cpp defines it, so its two definitions fold into one, and
 * Clash otherwise, so a lookup of Clash is refused naming both units;
 * layout_probe is a function a pointer names.
 */

struct Shared {
	unsigned long id;
};

struct Clash {
	int a;
	int b;
};

Clash clash_b;
Shared shared_b;

extern "C" long
layout_probe(long a)
{
	return a * 3 + 1;
}
