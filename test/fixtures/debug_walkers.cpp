/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The image test/host/debug_walkers_test.rb resolves walkers over, shaped as
 * Fiasco's threads are: every object is on Debug's list through the Item
 * inside its Debug part, whose head is the Item inside List; the rows are
 * the objects of the classes derived from Thread. Pair holds two Items, so a
 * walk that starts from it has no one head. With -DSTRAY a third class
 * derives from Thread. Loose's link is an untyped pointer in a member of
 * unnamed type, which no walk may take for a link.
 */

struct Item {
	Item *next;
	Item *prev;
};

struct List {
	Item head;
};

struct Pair {
	Item first;
	Item second;
};

struct Debug : Item {
	virtual ~Debug();
	unsigned long id;
	static List objects;
	static Pair pairs;
};

enum State : unsigned long { st_ready = 1, st_wait = 2, st_both = 3, st_dead = 8, st_gone = 8 };

/* Two classes declare an enumerator of the same name, as Fiasco's do. */
struct Stack {
	enum { Size = 0x10000 };
};

struct Context {
	enum { Size = 0x4000 };
	unsigned long *kernel_sp;
	unsigned long state;
};

struct Thread : Context, Debug {
	State last;
};

struct Worker : Thread {};
struct Idle : Worker {};
#ifdef STRAY
struct Stray : Thread {};
Stray stray;
#endif

Debug::~Debug() {}
void operator delete(void *) noexcept {}
void operator delete(void *, unsigned long) noexcept {}
List Debug::objects;
Pair Debug::pairs;
Worker worker;
Idle idle;
struct Loose {
	struct {
		unsigned long x;
		void *next;
	} anon;
} loose;

extern "C" unsigned long walker_probe(void) { return Context::Size + Stack::Size; }
