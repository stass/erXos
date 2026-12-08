%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_id).
-moduledoc """
`id [-G | -g | -u] [-n]`: writes whose session this is
(docs/design-authority-ux.md, "Identity"), from the session's start
record (erx_identity), never from `USER` or `LOGNAME`.

With no option it writes the principal's number and name and the
session's name:

    uid=1001(alice) session=alice_1

FreeBSD's default line goes on with `gid=` and `groups=`
(usr.bin/id/id.c); this one leaves them out, since a session's one group
is its principal, which `uid=` already names, and names the session in
their place. `-u` writes the principal's number, which getuid returns and
which is never 0, and `-g` and `-G` write it too, since getgid and
getgroups return it and `/etc/group` holds that one group for it
(docs/design-programs.md, "Users and files"). `-n` with any of the three
writes the principal's name instead of its number, as FreeBSD's does.
Any other option, `-n` alone, two of `-G`, `-g` and `-u`, and any
operand, another user's name among them, are usage errors whose line
gives the forms above. A domain that is not a session has no principal,
which is an error.

The principal's and the session's names come from the system manifest,
whose reader checks them, so they are written as they are.

The argument list's form and the text it writes are a pure core, line/2,
which the tests drive over an identity (erx_identity:of_start/2); run/2
adds only the identity of this runtime.
""".

-behaviour(erx_cmd).
-erx_command(id).
-erx_usage("id [-G | -g | -u] [-n]").

-export([run/2]).
-export([line/2]).

%% What id writes: its default line, or the principal's number or name.
-type form() :: default | number | name.

%% A usage error is reported in any domain, so the form is checked before the
%% identity is read.
run(Args, Ctx) ->
    maybe
        {ok, _Form} ?= form(Args),
        {ok, Identity} ?= identity(),
        {ok, Text} ?= line(Args, Identity),
        erx_cmd:write(Ctx, Text)
    end.

identity() ->
    case erx_identity:session() of
        {ok, _} = Found -> Found;
        none -> {error, <<"this domain is not a session">>}
    end.

-doc "What `id` writes for Args in a session of Identity, or a usage error.".
-spec line([binary()], erx_identity:identity()) -> {ok, iodata()} | {error, usage}.
line(Args, Identity) ->
    maybe
        {ok, Form} ?= form(Args),
        {ok, text(Form, Identity)}
    end.

-spec form([binary()]) -> {ok, form()} | {error, usage}.
form(Args) ->
    case erx_cmd:getopt(Args, "Ggnu") of
        %% usort leaves one $n of any repeated, which -- removes.
        {ok, Flags, []} -> chosen(lists:usort(Flags) -- [$n], lists:member($n, Flags));
        _ -> {error, usage}
    end.

%% The form the letters other than -n choose, and whether -n was given: at most one
%% of -G, -g and -u, which all name the principal, and -n only with one.
chosen([], false) -> {ok, default};
chosen([_Which], false) -> {ok, number};
chosen([_Which], true) -> {ok, name};
chosen(_, _) -> {error, usage}.

text(default, #{number := Number, name := Name, session := Session}) ->
    [<<"uid=">>, integer_to_binary(Number), $(, Name, <<") session=">>, Session, $\n];
text(number, #{number := Number}) ->
    [integer_to_binary(Number), $\n];
text(name, #{name := Name}) ->
    [Name, $\n].
