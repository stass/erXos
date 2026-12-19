/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The programs suite's program of user and group lookups
 * (tools/lib/erx/programs.rb): musl's getpwnam_r, getpwuid_r, getgrnam_r,
 * getgrgid_r and getgrouplist read /etc/passwd and /etc/group, which the
 * session's export serves, and nothing else (docs/design-programs.md,
 * "Users and files").  Steps 1 to 4 find nobody, user and group 65534,
 * which both files always list, by name and by number.  Steps 5 to 8 look
 * up a name and a number neither file lists: each call answers 0 with a
 * NULL result, "no entry", never an error.  Steps 9 to 11 check
 * getgrouplist of each user /etc/passwd lists: asked with no room it fails
 * and gives the count, and asked again with that room it answers the
 * user's own group first and then every group of /etc/group that lists the
 * user, read here through fgetgrent; the session's /etc/group lists no
 * members, so each user's list is its own group alone.  Step 12 checks
 * that no lookup made a socket: the program defines socket itself,
 * failing as liberx's does with ENOSYS and counting each call, so a libc
 * that asks nscd shows here.  Step 13 checks that getuid and its relatives
 * answer the session principal's number, never 0, the user /etc/passwd lists
 * with that number and its group.  It ends with 0, or with the number of the
 * first step that does not agree.
 */

#define _GNU_SOURCE

#include <errno.h>
#include <grp.h>
#include <pwd.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

int socket(int, int, int);
static int is_member(const struct group *, const char *);
static int groups_steps(const char *, gid_t);
int main(void);

/* The user and group both files always list, and its number. */
static const char nobody[] = "nobody";
static const unsigned nobody_id = 65534;

/* A name and a number neither /etc/passwd nor /etc/group lists. */
static const char absent_name[] = "erx-absent";
static const unsigned absent_id = 3999999;

/* Each socket call any lookup made. */
static int socket_calls;

/* The buffers every lookup fills. */
static char text[4096];
static gid_t listed[64];

/* What liberx answers socket, counted. */
int
socket(int domain, int type, int protocol)
{
	(void)domain;
	(void)type;
	(void)protocol;
	socket_calls++;
	errno = ENOSYS;
	return -1;
}

/* Whether group lists user among its members. */
static int
is_member(const struct group *group, const char *user)
{
	for (char *const *member = group->gr_mem; *member != NULL; member++)
		if (strcmp(*member, user) == 0)
			return 1;
	return 0;
}

/*
 * Steps 9 to 11: getgrouplist of user, whose group is gid, against the
 * groups /etc/group lists user in, in the file's order.
 */
static int
groups_steps(const char *user, gid_t gid)
{
	int count = 0;
	if (getgrouplist(user, gid, listed, &count) != -1 || count < 1)
		return 9;
	int room = count;
	if ((size_t)room > sizeof(listed) / sizeof(listed[0]) ||
	    getgrouplist(user, gid, listed, &room) != count || room != count ||
	    listed[0] != gid)
		return 10;

	FILE *file = fopen("/etc/group", "re");
	if (file == NULL)
		return 11;
	int at = 1;
	struct group *group;
	while ((group = fgetgrent(file)) != NULL) {
		if (!is_member(group, user))
			continue;
		if (at >= count || listed[at] != group->gr_gid)
			break;
		at++;
	}
	fclose(file);
	return group == NULL && at == count ? 0 : 11;
}

int
main(void)
{
	struct passwd pw, *pwr;
	struct group gr, *grr;

	if (getpwnam_r(nobody, &pw, text, sizeof(text), &pwr) != 0 || pwr != &pw ||
	    pw.pw_uid != nobody_id)
		return 1;
	if (getpwuid_r(nobody_id, &pw, text, sizeof(text), &pwr) != 0 || pwr != &pw ||
	    strcmp(pw.pw_name, nobody) != 0)
		return 2;
	if (getgrnam_r(nobody, &gr, text, sizeof(text), &grr) != 0 || grr != &gr ||
	    gr.gr_gid != nobody_id)
		return 3;
	if (getgrgid_r(nobody_id, &gr, text, sizeof(text), &grr) != 0 || grr != &gr ||
	    strcmp(gr.gr_name, nobody) != 0)
		return 4;

	pwr = &pw;
	if (getpwnam_r(absent_name, &pw, text, sizeof(text), &pwr) != 0 || pwr != NULL)
		return 5;
	pwr = &pw;
	if (getpwuid_r(absent_id, &pw, text, sizeof(text), &pwr) != 0 || pwr != NULL)
		return 6;
	grr = &gr;
	if (getgrnam_r(absent_name, &gr, text, sizeof(text), &grr) != 0 || grr != NULL)
		return 7;
	grr = &gr;
	if (getgrgid_r(absent_id, &gr, text, sizeof(text), &grr) != 0 || grr != NULL)
		return 8;

	FILE *users = fopen("/etc/passwd", "re");
	if (users == NULL)
		return 9;
	int step = 0;
	struct passwd *user;
	while (step == 0 && (user = fgetpwent(users)) != NULL)
		step = groups_steps(user->pw_name, user->pw_gid);
	fclose(users);
	if (step != 0)
		return step;
	if (socket_calls != 0)
		return 12;

	if (getuid() == 0 || geteuid() != getuid() ||
	    getpwuid_r(getuid(), &pw, text, sizeof(text), &pwr) != 0 || pwr != &pw ||
	    getgid() != pw.pw_gid || getegid() != getgid())
		return 13;
	return 0;
}
