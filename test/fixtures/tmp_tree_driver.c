/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The C half of /tmp's tree's differential test (test/host/erx_tmp_tree_test.rb).
 *
 * With no argument it reads test/erlang/erx_tmp_tree_diff.erl's cases on
 * standard input, steps each request through liberx/erx_tmp_tree.c and
 * prints the replies and each case's final tree in the form that module
 * prints erx_ramfs_core's.  The driver owns the reserve
 * (include/erx/file_reserve.h) every step takes its pages from; for the cases it
 * starts empty and keeps no page, not ERX_TMP_KEEP, so every page a step
 * takes must be one its demand asked for, and steps run short often: a
 * short answer is met by handing over the pages it lacks and stepping
 * again, and must have left the tree as it was.  erx_tmp_tree_check runs
 * after every step.
 *
 * With "counts" it runs the counting rows of docs/design-file-requests.md,
 * "Counting tests", that concern the tree, and the memory per cap, and
 * prints what each counted.  With "handles" it runs the row "A handle is
 * answered once" and prints what the second open saw.
 *
 * Through the tree's private header, liberx/erx_tmp_tree_impl.h, it reads
 * the tree's records for the dump; nothing else here reaches past
 * include/erx/tmp_tree.h and include/erx/file_reserve.h.
 */

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "erx/file_reserve.h"
#include "erx/tmp_tree.h"
#include "erx_tmp_tree_impl.h"

#define WORDS_MAX	16
#define LINE_MAX_	20000

static uint8_t read_out[ERX_TMP_READ_MAX];
static erx_tmp_dirent_t dir_out[64];
static uint8_t data[ERX_TMP_READ_MAX];

/* The reserve every step takes from, and the pages the driver gave it and took out. */
static erx_file_reserve_t reserve;
static uint64_t given, taken;

static const struct { int error; const char *name; } errors[] = {
	{ ENOENT, "ENOENT" }, { ENOTDIR, "ENOTDIR" }, { EACCES, "EACCES" },
	{ EINVAL, "EINVAL" }, { ENAMETOOLONG, "ENAMETOOLONG" }, { EEXIST, "EEXIST" },
	{ ELOOP, "ELOOP" }, { EISDIR, "EISDIR" }, { ENOSPC, "ENOSPC" }, { EIO, "EIO" },
	{ EPERM, "EPERM" }, { EBADF, "EBADF" }, { EFBIG, "EFBIG" },
	{ ENOTEMPTY, "ENOTEMPTY" },
};

static void
die(const char *why)
{
	fprintf(stderr, "tmp_tree_driver: %s\n", why);
	exit(2);
}

static void *
page_new(void)
{
	void *page = aligned_alloc(ERX_TMP_PAGE, ERX_TMP_PAGE);

	if (page == NULL)
		die("out of memory");
	return page;
}

static void
give(uint32_t n)
{
	for (; n > 0; n--, given++)
		erx_file_reserve_give(&reserve, page_new());
}

/* Every page of a spare list, which must come out wholly zero. */
static void
take_all(erx_file_spare_t spare)
{
	static const uint8_t zero[ERX_FILE_RESERVE_PAGE];
	void *page;

	for (; (page = erx_file_reserve_next(&spare)) != NULL; taken++) {
		if (memcmp(page, zero, sizeof(zero)) != 0)
			die("a spare page is not zeroed");
		free(page);
	}
}

/* Ends t, hands every page back and frees the tree's own page. */
static void
end_tree(erx_tmp_tree_t *t, void *page)
{
	erx_tmp_tree_end(t, &reserve);
	take_all(erx_file_reserve_end(&reserve));
	if (reserve.count != 0)
		die("the reserve kept a page past the end");
	free(page);
}

static uint64_t
fnv(const uint8_t *p, size_t len)
{
	uint64_t h = 0xcbf29ce484222325u;

	while (len-- > 0)
		h = (h ^ *p++) * 0x100000001b3u;
	return h;
}

static void
hex(FILE *out, const uint8_t *p, size_t len)
{
	if (len == 0)
		fputc('-', out);
	while (len-- > 0)
		fprintf(out, "%02x", *p++);
}

/* The bytes erx_tmp_tree_diff:fill/2 makes. */
static void
fill(uint64_t seed, size_t len)
{
	size_t i;

	for (i = 0; i < len; i++)
		data[i] = (uint8_t)(seed * 7 + i * 131 + (i >> 8));
}

static void
dump(FILE *out, const erx_tmp_tree_t *t)
{
	const erx_avl_t *a, *b;
	const struct node *n;
	const struct entry *e;
	const struct chunk *c;
	const struct open *o;

	fprintf(out, "tree %llu %llu %llu %llu\n", (unsigned long long)t->held,
	    (unsigned long long)t->cap, (unsigned long long)t->root.ino,
	    (unsigned long long)t->node_count);
	for (a = erx_avl_first(t->nodes); a != NULL; a = erx_avl_next(a)) {
		n = ERX_CONTAINER(a, struct node, by_ino);
		fprintf(out, "node %llu %u %u %u %llu %lld %lld %lld %lld %llu %d\n",
		    (unsigned long long)n->ino, n->kind, n->mode, n->links,
		    (unsigned long long)n->opens,
		    (long long)n->size, (long long)n->atime, (long long)n->mtime,
		    (long long)n->ctime, (unsigned long long)n->version, n->walked);
		switch (n->kind) {
		case ERX_TMP_FILE:
			for (b = erx_avl_first(n->u.file.chunks); b != NULL; b = erx_avl_next(b)) {
				c = ERX_CONTAINER(b, struct chunk, link);
				fprintf(out, "chunk %llu %llu\n", (unsigned long long)c->index,
				    (unsigned long long)fnv(c->page, ERX_TMP_PAGE));
			}
			break;
		case ERX_TMP_DIRECTORY:
			fprintf(out, "directory %llu %llu\n", n->u.dir.parent == NULL ? 0ull :
			    (unsigned long long)n->u.dir.parent->ino,
			    (unsigned long long)n->u.dir.next_seq);
			for (b = erx_avl_first(n->u.dir.order); b != NULL; b = erx_avl_next(b)) {
				e = ERX_CONTAINER(b, struct entry, by_seq);
				fprintf(out, "entry %llu %llu ", (unsigned long long)e->seq,
				    (unsigned long long)e->node->ino);
				hex(out, e->name, e->len);
				fputc('\n', out);
			}
			break;
		default:
			fputs("link ", out);
			hex(out, n->u.link.text, (size_t)n->size);
			fputc('\n', out);
			break;
		}
	}
	for (a = erx_avl_first(t->handles); a != NULL; a = erx_avl_next(a)) {
		o = ERX_CONTAINER(a, struct open, link);
		fprintf(out, "open %llu %llu %u %d\n", (unsigned long long)o->handle,
		    (unsigned long long)o->node->ino, o->access, o->append);
	}
}

/* ------------------------------------------------------------------------
 * The differential cases
 * --------------------------------------------------------------------- */

struct line {
	char	*word[WORDS_MAX];
	int	 count;
	uint8_t	 bytes[3][4200];	/* hex words decoded, in order */
	int	 nbytes;
};

static int64_t
num(const struct line *l, int i)
{
	if (i >= l->count)
		die("a line has too few words");
	return strtoll(l->word[i], NULL, 10);
}

static erx_tmp_bytes_t
bytes(struct line *l, int i)
{
	const char *w;
	uint8_t *out;
	size_t len, k;
	unsigned int byte;

	if (i >= l->count || l->nbytes == 3)
		die("a line has too few words");
	w = l->word[i];
	out = l->bytes[l->nbytes++];
	if (strcmp(w, "-") == 0)
		return (erx_tmp_bytes_t){ out, 0 };
	len = strlen(w) / 2;
	if (len > sizeof(l->bytes[0]))
		die("a hex word is too long");
	for (k = 0; k < len; k++) {
		if (sscanf(w + 2 * k, "%2x", &byte) != 1)
			die("a hex word is not hex");
		out[k] = (uint8_t)byte;
	}
	return (erx_tmp_bytes_t){ out, len };
}

static erx_tmp_handle_t
handle(const struct line *l, int i)
{
	return (erx_tmp_handle_t){ .stamp = (uint64_t)num(l, i) };
}

static erx_tmp_changes_t
changes(const struct line *l, int i)
{
	return (erx_tmp_changes_t){ .set = (unsigned int)num(l, i),
	    .mode = (uint32_t)num(l, i + 1), .uid = num(l, i + 2), .gid = num(l, i + 3),
	    .size = num(l, i + 4), .atime = num(l, i + 5), .mtime = num(l, i + 6) };
}

/* The request a case's line names. */
static erx_tmp_request_t
request(struct line *l)
{
	const char *op = l->word[0];
	erx_tmp_request_t q = { 0 };

	if (strcmp(op, "walk") == 0) {
		q.op = ERX_TMP_WALK;
		q.u.walk.dir = (uint64_t)num(l, 1);
		q.u.walk.name = bytes(l, 2);
	} else if (strcmp(op, "forget") == 0 || strcmp(op, "getattr") == 0 ||
	    strcmp(op, "hold") == 0 || strcmp(op, "readlink") == 0) {
		q.op = op[0] == 'f' ? ERX_TMP_FORGET : op[0] == 'g' ? ERX_TMP_GETATTR :
		    op[0] == 'h' ? ERX_TMP_HOLD : ERX_TMP_READLINK;
		q.u.node.ino = (uint64_t)num(l, 1);
	} else if (strcmp(op, "open") == 0) {
		q.op = ERX_TMP_OPEN;
		q.u.open.ino = (uint64_t)num(l, 1);
		q.u.open.access = (enum erx_tmp_access)num(l, 2);
		q.u.open.options = (unsigned int)num(l, 3);
	} else if (strcmp(op, "mkfile") == 0 || strcmp(op, "mkdir") == 0 ||
	    strcmp(op, "symlink") == 0 || strcmp(op, "link") == 0 || strcmp(op, "mknod") == 0) {
		q.op = ERX_TMP_MAKE;
		q.u.make.dir = (uint64_t)num(l, 1);
		q.u.make.name = bytes(l, 2);
		if (strcmp(op, "mkfile") == 0) {
			q.u.make.what = ERX_TMP_MAKE_FILE;
			q.u.make.mode = (uint32_t)num(l, 3);
			q.u.make.access = (enum erx_tmp_access)num(l, 4);
			q.u.make.options = (unsigned int)num(l, 5);
		} else if (strcmp(op, "mkdir") == 0) {
			q.u.make.what = ERX_TMP_MAKE_DIRECTORY;
			q.u.make.mode = (uint32_t)num(l, 3);
		} else if (strcmp(op, "symlink") == 0) {
			q.u.make.what = ERX_TMP_MAKE_SYMLINK;
			q.u.make.text = bytes(l, 3);
		} else if (strcmp(op, "link") == 0) {
			q.u.make.what = ERX_TMP_MAKE_LINK;
			q.u.make.target = (uint64_t)num(l, 3);
		} else {
			q.u.make.what = ERX_TMP_MAKE_DEVICE;
		}
	} else if (strcmp(op, "read") == 0) {
		q.op = ERX_TMP_READ_OP;
		q.u.read.handle = handle(l, 1);
		q.u.read.offset = num(l, 2);
		q.u.read.count = num(l, 3);
		q.u.read.out = read_out;
	} else if (strcmp(op, "write") == 0) {
		q.op = ERX_TMP_WRITE_OP;
		q.u.write.handle = handle(l, 1);
		q.u.write.offset = num(l, 2);
		if ((uint64_t)num(l, 4) > sizeof(data))
			die("a write is too long");
		fill((uint64_t)num(l, 3), (size_t)num(l, 4));
		q.u.write.data = (erx_tmp_bytes_t){ data, (size_t)num(l, 4) };
	} else if (strcmp(op, "readdir") == 0) {
		q.op = ERX_TMP_READDIR;
		q.u.readdir.handle = handle(l, 1);
		q.u.readdir.offset = num(l, 2);
		q.u.readdir.max = num(l, 3);
		if (q.u.readdir.max > (int64_t)(sizeof(dir_out) / sizeof(dir_out[0])))
			die("a listing is too long");
		q.u.readdir.out = dir_out;
	} else if (strcmp(op, "setattr_h") == 0) {
		q.op = ERX_TMP_SETATTR;
		q.u.setattr.via_handle = true;
		q.u.setattr.handle = handle(l, 1);
		q.u.setattr.changes = changes(l, 2);
	} else if (strcmp(op, "setattr_n") == 0) {
		q.op = ERX_TMP_SETATTR;
		q.u.setattr.ino = (uint64_t)num(l, 1);
		q.u.setattr.changes = changes(l, 2);
	} else if (strcmp(op, "unlink") == 0) {
		q.op = ERX_TMP_UNLINK;
		q.u.unlink.dir = (uint64_t)num(l, 1);
		q.u.unlink.name = bytes(l, 2);
		q.u.unlink.kind = (enum erx_tmp_unlink)num(l, 3);
		q.u.unlink.ino = (uint64_t)num(l, 4);
	} else if (strcmp(op, "rename") == 0) {
		q.op = ERX_TMP_RENAME;
		q.u.rename.dir = (uint64_t)num(l, 1);
		q.u.rename.name = bytes(l, 2);
		q.u.rename.new_dir = (uint64_t)num(l, 3);
		q.u.rename.new_name = bytes(l, 4);
	} else if (strcmp(op, "fsync") == 0 || strcmp(op, "clunk") == 0) {
		q.op = op[0] == 'f' ? ERX_TMP_FSYNC : ERX_TMP_CLUNK;
		q.u.clunk.handle = handle(l, 1);
	} else if (strcmp(op, "statfs") == 0) {
		q.op = ERX_TMP_STATFS;
	} else {
		die("an unknown request");
	}
	return q;
}

static void
print_qid(erx_tmp_qid_t q)
{
	printf(" %u %llu %llu", q.kind, (unsigned long long)q.version,
	    (unsigned long long)q.ino);
}

static void
print_reply(const erx_tmp_request_t *q, const erx_tmp_reply_t *r)
{
	const erx_tmp_attr_t *a = &r->attr;
	const erx_tmp_statfs_t *s = &r->statfs;
	size_t i;

	for (i = 0; r->error != 0 && i < sizeof(errors) / sizeof(errors[0]); i++)
		if (errors[i].error == r->error) {
			printf("error %s\n", errors[i].name);
			return;
		}
	if (r->error != 0)
		die("an errno the oracle never answers");
	switch (q->op) {
	case ERX_TMP_WALK:
	case ERX_TMP_MAKE:
		printf("made %llu", (unsigned long long)r->ino);
		print_qid(r->qid);
		if (q->op == ERX_TMP_MAKE && q->u.make.what == ERX_TMP_MAKE_FILE)
			printf(" handle %llu", (unsigned long long)r->handle.stamp);
		break;
	case ERX_TMP_OPEN:
	case ERX_TMP_HOLD:
		printf("handle %llu", (unsigned long long)r->handle.stamp);
		break;
	case ERX_TMP_GETATTR:
		printf("attr %u %u %u %lld %llu %lld %lld %lld %llu %llu", a->kind, a->mode,
		    a->nlink, (long long)a->size, (unsigned long long)a->blocks,
		    (long long)a->atime, (long long)a->mtime, (long long)a->ctime,
		    (unsigned long long)a->ino, (unsigned long long)a->data_version);
		break;
	case ERX_TMP_STATFS:
		printf("statfs %llu %llu %llu %llu %llu %llu %llu",
		    (unsigned long long)s->bsize, (unsigned long long)s->blocks,
		    (unsigned long long)s->bfree, (unsigned long long)s->bavail,
		    (unsigned long long)s->files, (unsigned long long)s->ffree,
		    (unsigned long long)s->namelen);
		break;
	case ERX_TMP_READ_OP:
		printf("data %llu %llu", (unsigned long long)r->count,
		    (unsigned long long)fnv(read_out, r->count));
		break;
	case ERX_TMP_READLINK:
		fputs("text ", stdout);
		hex(stdout, r->text.p, r->text.len);
		break;
	case ERX_TMP_WRITE_OP:
		printf("wrote %llu %llu", (unsigned long long)r->count,
		    (unsigned long long)r->at);
		break;
	case ERX_TMP_READDIR:
		printf("dir %llu", (unsigned long long)r->count);
		for (i = 0; i < r->count; i++) {
			print_qid(dir_out[i].qid);
			printf(" %llu ", (unsigned long long)dir_out[i].seq);
			hex(stdout, dir_out[i].name.p, dir_out[i].name.len);
		}
		break;
	default:
		fputs("ok", stdout);
		break;
	}
	putchar('\n');
}

static char *
dumped(const erx_tmp_tree_t *t, size_t *len)
{
	char *text = NULL;
	FILE *out = open_memstream(&text, len);

	if (out == NULL)
		die("open_memstream");
	dump(out, t);
	fclose(out);
	return text;
}

/* One request through the tree, meeting short answers with pages. */
static void
step(erx_tmp_tree_t *t, const erx_tmp_request_t *q, uint64_t stamp)
{
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	size_t before_len, after_len;
	char *before = dumped(t, &before_len), *after;
	const char *problem;

	while (erx_tmp_step(t, &reserve, q, stamp, 1000 * (int64_t)stamp, &r, &lack) == ERX_TMP_SHORT) {
		after = dumped(t, &after_len);
		if (lack == 0 || after_len != before_len || memcmp(before, after, before_len) != 0)
			die("a short answer changed the tree or lacked nothing");
		free(after);
		give(lack);
	}
	free(before);
	if ((problem = erx_tmp_tree_check(t)) != NULL)
		printf("check: %s\n", problem);
	print_reply(q, &r);
	take_all(erx_file_reserve_spare(&reserve));
}

static void
cases(void)
{
	static char text[LINE_MAX_];
	struct line l;
	unsigned long long id, cap, steps, k;
	erx_tmp_tree_t *t;
	erx_tmp_request_t q;
	void *page;
	char *save;

	while (fgets(text, sizeof(text), stdin) != NULL) {
		if (sscanf(text, "case %llu %llu %llu", &id, &cap, &steps) != 3)
			die("a case does not start with its header");
		printf("case %llu\n", id);
		page = page_new();
		t = erx_tmp_tree_new(page, cap, 1, 1000);
		erx_file_reserve_init(&reserve, 0);
		for (k = 1; k <= steps; k++) {
			if (fgets(text, sizeof(text), stdin) == NULL)
				die("a case ends early");
			text[strcspn(text, "\n")] = '\0';
			l.count = 0;
			l.nbytes = 0;
			for (char *w = strtok_r(text, " ", &save); w != NULL && l.count < WORDS_MAX;
			    w = strtok_r(NULL, " ", &save))
				l.word[l.count++] = w;
			q = request(&l);
			step(t, &q, k + 1);
		}
		dump(stdout, t);
		end_tree(t, page);
	}
}

/* ------------------------------------------------------------------------
 * The counting rows
 * --------------------------------------------------------------------- */

/* What the tree counted, and the pages the driver gave the reserve and took out. */
struct tally {
	erx_tmp_counts_t	tree;
	uint64_t		given, taken;
};

static struct tally
tally(const erx_tmp_tree_t *t)
{
	return (struct tally){ .tree = erx_tmp_tree_counts(t), .given = given, .taken = taken };
}

static struct tally
since(const erx_tmp_tree_t *t, struct tally before)
{
	struct tally now = tally(t);

	return (struct tally){ .tree = { .steps = now.tree.steps - before.tree.steps,
	    .shorts = now.tree.shorts - before.tree.shorts,
	    .bytes_copied = now.tree.bytes_copied - before.tree.bytes_copied },
	    .given = now.given - before.given, .taken = now.taken - before.taken };
}

/* A step that must be answered without a short answer. */
static erx_tmp_reply_t
answered(erx_tmp_tree_t *t, erx_tmp_request_t q, uint64_t *stamp)
{
	erx_tmp_reply_t r;
	uint32_t lack;

	(*stamp)++;
	if (erx_tmp_step(t, &reserve, &q, *stamp, (int64_t)*stamp, &r, &lack) != ERX_TMP_REPLY ||
	    r.error != 0)
		die("a counting step was not answered");
	return r;
}

static void
row(const char *what, struct tally c, uint64_t len)
{
	printf("%s: steps %llu shorts %llu copies %llu fetched %llu returned %llu\n", what,
	    (unsigned long long)c.tree.steps, (unsigned long long)c.tree.shorts,
	    (unsigned long long)(len == 0 ? (c.tree.bytes_copied != 0) :
	    c.tree.bytes_copied / len),
	    (unsigned long long)c.given, (unsigned long long)c.taken);
}

static erx_tmp_request_t
make(uint64_t dir, const char *name, enum erx_tmp_make what)
{
	return (erx_tmp_request_t){ .op = ERX_TMP_MAKE, .u.make = { .dir = dir,
	    .name = { (const uint8_t *)name, strlen(name) }, .what = what, .mode = 0755,
	    .access = ERX_TMP_READ_WRITE } };
}

/*
 * The memory per cap (docs/design-file-requests.md, "Tests", the row "The tree's memory per
 * cap"): under a 4 MiB cap, hard links with names of 48 and then of 11
 * bytes, symbolic links with texts of 257, 65 and 1 byte, each made until
 * the cap refuses and then removed, and last one file written until the
 * cap refuses.  Prints the most pages the tree held in use at once, past
 * its own page and its reserve, and the opens it held then.
 */
#define MEMORY_CAP	(4u << 20)

struct memory {
	erx_tmp_tree_t	*t;
	uint64_t	 stamp, peak;
};

/* One step of the memory row, met with pages; the most in use so far. */
static erx_tmp_reply_t
memory_step(struct memory *m, erx_tmp_request_t q)
{
	erx_tmp_reply_t r;
	uint32_t lack;
	uint64_t used;

	m->stamp++;
	while (erx_tmp_step(m->t, &reserve, &q, m->stamp, 1, &r, &lack) == ERX_TMP_SHORT)
		give(lack);
	take_all(erx_file_reserve_spare(&reserve));
	used = given - taken - reserve.count;
	if (used > m->peak)
		m->peak = used;
	return r;
}

/* Names of name_len bytes in the root, each a hard link to target or a
 * symbolic link of text_len bytes, made until the cap refuses, then removed. */
static void
memory_fill(struct memory *m, int name_len, uint64_t target, size_t text_len)
{
	static uint8_t text[ERX_TMP_LINK_MAX];
	char name[ERX_TMP_NAME_MAX + 1];
	erx_tmp_request_t q;
	erx_tmp_reply_t r;
	int i, made;

	memset(text, 'l', sizeof(text));
	for (made = 0; ; made++) {
		snprintf(name, sizeof(name), "%0*d", name_len, made);
		q = make(1, name, target != 0 ? ERX_TMP_MAKE_LINK : ERX_TMP_MAKE_SYMLINK);
		q.u.make.target = target;
		q.u.make.text = (erx_tmp_bytes_t){ text, text_len };
		r = memory_step(m, q);
		if (r.error == ENOSPC)
			break;
		if (r.error != 0)
			die("a make for the memory row was refused");
	}
	for (i = 0; i < made; i++) {
		snprintf(name, sizeof(name), "%0*d", name_len, i);
		r = memory_step(m, (erx_tmp_request_t){ .op = ERX_TMP_UNLINK, .u.unlink = {
		    .dir = 1, .name = { (const uint8_t *)name, (size_t)name_len } } });
		if (r.error != 0)
			die("an unlink for the memory row was refused");
	}
}

static void
memory_per_cap(void)
{
	void *page = page_new();
	struct memory m = { .t = erx_tmp_tree_new(page, MEMORY_CAP, 1, 1), .stamp = 1 };
	erx_tmp_reply_t r;
	uint64_t target;
	int64_t at;

	erx_file_reserve_init(&reserve, ERX_TMP_KEEP);

	r = memory_step(&m, make(1, "target", ERX_TMP_MAKE_FILE));
	target = r.ino;
	memory_step(&m, (erx_tmp_request_t){ .op = ERX_TMP_CLUNK, .u.clunk.handle = r.handle });
	memory_fill(&m, 48, target, 0);
	memory_fill(&m, 11, target, 0);
	memory_fill(&m, 11, 0, 257);
	memory_fill(&m, 11, 0, 65);
	memory_fill(&m, 11, 0, 1);
	r = memory_step(&m, make(1, "data", ERX_TMP_MAKE_FILE));
	fill(1, 4096);
	for (at = 0; ; at += 4096)
		if (memory_step(&m, (erx_tmp_request_t){ .op = ERX_TMP_WRITE_OP, .u.write = {
		    .handle = r.handle, .offset = at, .data = { data, 4096 } } }).error != 0)
			break;
	/* A seeded fault may break the tree's invariants too; the row still
	 * prints its count, which is what it judges. */
	if (erx_tmp_tree_check(m.t) != NULL)
		printf("check: %s\n", erx_tmp_tree_check(m.t));
	printf("memory per cap: cap %u pages %llu opens 1\n", MEMORY_CAP,
	    (unsigned long long)m.peak);
	end_tree(m.t, page);
}

static void
counts(void)
{
	void *page = page_new();
	erx_tmp_tree_t *t = erx_tmp_tree_new(page, 32u << 20, 1, 1);
	struct tally before;
	erx_tmp_reply_t r;
	erx_tmp_request_t q;
	erx_tmp_handle_t h;
	uint64_t stamp = 1, file, dir;
	uint32_t lack;
	size_t i;

	erx_file_reserve_init(&reserve, ERX_TMP_KEEP);
	give(64);
	r = answered(t, make(1, "f", ERX_TMP_MAKE_FILE), &stamp);
	h = r.handle;
	file = r.ino;
	fill(1, 4096);
	answered(t, (erx_tmp_request_t){ .op = ERX_TMP_WRITE_OP,
	    .u.write = { .handle = h, .offset = 0, .data = { data, 4096 } } }, &stamp);

	before = tally(t);
	answered(t, (erx_tmp_request_t){ .op = ERX_TMP_READ_OP,
	    .u.read = { .handle = h, .offset = 0, .count = 4096, .out = read_out } }, &stamp);
	row("a 4 KiB read", since(t, before), 4096);

	before = tally(t);
	answered(t, (erx_tmp_request_t){ .op = ERX_TMP_GETATTR, .u.node.ino = file }, &stamp);
	row("getattr", since(t, before), 0);
	before = tally(t);
	r = answered(t, (erx_tmp_request_t){ .op = ERX_TMP_OPEN,
	    .u.open = { .ino = file, .access = ERX_TMP_READ } }, &stamp);
	row("open", since(t, before), 0);
	before = tally(t);
	r = answered(t, make(1, "d", ERX_TMP_MAKE_DIRECTORY), &stamp);
	dir = r.ino;
	row("mkdir", since(t, before), 0);
	before = tally(t);
	answered(t, (erx_tmp_request_t){ .op = ERX_TMP_RENAME, .u.rename = { .dir = 1,
	    .name = { (const uint8_t *)"f", 1 }, .new_dir = dir,
	    .new_name = { (const uint8_t *)"g", 1 } } }, &stamp);
	row("rename", since(t, before), 0);
	r = answered(t, make(1, "e", ERX_TMP_MAKE_FILE), &stamp);
	answered(t, (erx_tmp_request_t){ .op = ERX_TMP_CLUNK, .u.clunk.handle = r.handle }, &stamp);
	before = tally(t);
	answered(t, (erx_tmp_request_t){ .op = ERX_TMP_UNLINK, .u.unlink = { .dir = 1,
	    .name = { (const uint8_t *)"e", 1 } } }, &stamp);
	row("unlink of an empty file", since(t, before), 0);

	/* A 4 KiB write into a new page with the reserve empty: with nothing
	 * kept, the reserve hands back every page it holds. */
	reserve.keep = 0;
	take_all(erx_file_reserve_spare(&reserve));
	reserve.keep = ERX_TMP_KEEP;
	before = tally(t);
	q = (erx_tmp_request_t){ .op = ERX_TMP_WRITE_OP,
	    .u.write = { .handle = h, .offset = 4096, .data = { data, 4096 } } };
	stamp++;
	while (erx_tmp_step(t, &reserve, &q, stamp, (int64_t)stamp, &r, &lack) == ERX_TMP_SHORT)
		give(lack);
	if (r.error != 0)
		die("the write into a new page was refused");
	row("a 4 KiB write into a new page, the reserve empty", since(t, before), 4096);

	/* The unlink of the last name of a closed 64 KiB file, the reserve full. */
	give(2 * ERX_TMP_KEEP);
	r = answered(t, make(1, "big", ERX_TMP_MAKE_FILE), &stamp);
	for (i = 0; i < 16; i++) {
		fill(i, 4096);
		answered(t, (erx_tmp_request_t){ .op = ERX_TMP_WRITE_OP, .u.write = {
		    .handle = r.handle, .offset = (int64_t)(i * 4096), .data = { data, 4096 } } },
		    &stamp);
	}
	answered(t, (erx_tmp_request_t){ .op = ERX_TMP_CLUNK, .u.clunk.handle = r.handle }, &stamp);
	take_all(erx_file_reserve_spare(&reserve));
	before = tally(t);
	answered(t, (erx_tmp_request_t){ .op = ERX_TMP_UNLINK, .u.unlink = { .dir = 1,
	    .name = { (const uint8_t *)"big", 3 } } }, &stamp);
	take_all(erx_file_reserve_spare(&reserve));
	row("an unlink of a closed 64 KiB file, the reserve full", since(t, before), 0);

	if (erx_tmp_tree_check(t) != NULL)
		die(erx_tmp_tree_check(t));
	end_tree(t, page);
	memory_per_cap();
}

/* A step that must be answered, met with pages; its reply. */
static erx_tmp_reply_t
handed(erx_tmp_tree_t *t, erx_tmp_request_t q, uint64_t *stamp)
{
	erx_tmp_reply_t r;
	uint32_t lack;

	(*stamp)++;
	while (erx_tmp_step(t, &reserve, &q, *stamp, (int64_t)*stamp, &r, &lack) == ERX_TMP_SHORT)
		give(lack);
	return r;
}

/*
 * docs/design-file-requests.md, "Tests", the row "A handle is answered once": two opens of
 * one file, its name removed, the first clunked twice; the second still
 * reads, and the node goes only at the second's clunk.
 */
static void
handles(void)
{
	void *page = page_new();
	erx_tmp_tree_t *t = erx_tmp_tree_new(page, 1u << 20, 1, 1);
	erx_tmp_reply_t r;
	erx_tmp_handle_t first, second;
	uint64_t stamp = 1, file;

	erx_file_reserve_init(&reserve, ERX_TMP_KEEP);
	r = handed(t, make(1, "f", ERX_TMP_MAKE_FILE), &stamp);
	file = r.ino;
	fill(1, 4);
	handed(t, (erx_tmp_request_t){ .op = ERX_TMP_WRITE_OP,
	    .u.write = { .handle = r.handle, .data = { data, 4 } } }, &stamp);
	handed(t, (erx_tmp_request_t){ .op = ERX_TMP_CLUNK, .u.clunk.handle = r.handle }, &stamp);
	first = handed(t, (erx_tmp_request_t){ .op = ERX_TMP_OPEN,
	    .u.open = { .ino = file, .access = ERX_TMP_READ } }, &stamp).handle;
	second = handed(t, (erx_tmp_request_t){ .op = ERX_TMP_OPEN,
	    .u.open = { .ino = file, .access = ERX_TMP_READ } }, &stamp).handle;
	handed(t, (erx_tmp_request_t){ .op = ERX_TMP_UNLINK, .u.unlink = { .dir = 1,
	    .name = { (const uint8_t *)"f", 1 } } }, &stamp);
	handed(t, (erx_tmp_request_t){ .op = ERX_TMP_CLUNK, .u.clunk.handle = first }, &stamp);
	handed(t, (erx_tmp_request_t){ .op = ERX_TMP_CLUNK, .u.clunk.handle = first }, &stamp);
	r = handed(t, (erx_tmp_request_t){ .op = ERX_TMP_READ_OP,
	    .u.read = { .handle = second, .count = 10, .out = read_out } }, &stamp);
	printf("the second open reads: error %d count %llu\n", r.error, (unsigned long long)r.count);
	r = handed(t, (erx_tmp_request_t){ .op = ERX_TMP_GETATTR, .u.node.ino = file }, &stamp);
	printf("before its clunk the node: error %d\n", r.error);
	handed(t, (erx_tmp_request_t){ .op = ERX_TMP_CLUNK, .u.clunk.handle = second }, &stamp);
	r = handed(t, (erx_tmp_request_t){ .op = ERX_TMP_GETATTR, .u.node.ino = file }, &stamp);
	printf("after its clunk the node: error %d held %llu\n", r.error,
	    (unsigned long long)t->held);
	if (erx_tmp_tree_check(t) != NULL)
		printf("check: %s\n", erx_tmp_tree_check(t));
	end_tree(t, page);
}

int
main(int argc, char **argv)
{
	if (argc == 2 && strcmp(argv[1], "counts") == 0)
		counts();
	else if (argc == 2 && strcmp(argv[1], "handles") == 0)
		handles();
	else
		cases();
	return 0;
}
