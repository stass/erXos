/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Types whose layouts test/host/type_layout_test.rb and
 * test/host/debug_print_test.rb pin exactly, compiled with ERX_CLANG for
 * AArch64 and read back through llvm-dwarfdump as the debug bundle's
 * kernel image is (docs/design-debugger.md, "Walkers"). Node has two
 * bases that share a base, so Shared is a part of it twice; Clash is
 * defined otherwise in type_layout_b.cpp, Shared alike.
 */

namespace fx {
struct Link {
	Link *next;
	Link *prev;
};
}

struct Shared {
	unsigned long id;
};

struct Left : Shared {
	int left;
};

struct Right : Shared {
	short right;
};

enum Colour : unsigned char { red = 1, green = 2, blue = 0xff, crimson = 1 };

enum Sign : int { minus = -1, plus = 1 };

union Word {
	unsigned int whole;
	unsigned char bytes[4];
};

struct Node : Left, Right {
	static int count;
	fx::Link link;
	unsigned flag : 1;
	signed level : 3;
	bool on : 1;
	Colour colour : 4;
	char name[6];
	unsigned short grid[2][3];
	char rows[2][3];
	Word word;
	bool ready;
	signed char small;
	Node *self;
	float ratio;
	int Node::*member;
	void (Node::*method)();
	struct {
		unsigned inner;
	};
};

int Node::count;

/* A list whose link is a base part, as Fiasco's D_list_item is. */
struct Item {
	Item *next;
};

struct Head {
	unsigned long tag;
};

struct Entry : Head, Item {
	unsigned value;
};

/* A list whose link points at the node itself; its own next hides Base's. */
struct Base {
	Base *next;
};

struct Plain : Base {
	Sign sign : 2;
	unsigned value;
	Plain *next;
	Node *owner;
};

typedef Plain Plain_alias;

struct Clash {
	long a;
};

Node node;
Entry entry;
Plain_alias plain;
Clash clash_a;
Shared shared_a;
