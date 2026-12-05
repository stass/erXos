%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_console_boot).
-moduledoc """
The pure core of a console line from boot (docs/design-root-session.md, "The
console line from boot"): whether a shell runs on the console's own groups, and
what becomes of the bytes typed while none does. erx_console owns the line and
carries out each answer.

A console that logs its line's principal in at boot, as the system console logs
root in at the UART of a development build, starts no shell on its first group:
its groups hold the line (`held`) until the login's session takes it, the line
says `starting root's session`, and each byte typed meanwhile is dropped, the
first drop saying so once (`quiet`, then `told`). The system domain's command
shell starts only when the Ctrl-G menu's `s` asks for it or as the rescue shell
when the login's session cannot start, and from then on the groups read the line
(`open`). A console that logs no one in starts its first shell at once, or with
none reads into `user`, and is `open` from its start.

So no route but the menu or the rescue starts a shell in the system domain before
root's session has the line, and nothing typed before then reaches one.
""".

-export([start/2, typed/1, system_shell/1, taken/1, rescue/2, waiting_line/0, dropped_line/0]).
-export_type([state/0]).

%% `open`: the groups read the line's input. `{held, Told}`: no shell runs on them
%% and the input is dropped, Told saying whether the line has said so.
-type state() :: open | {held, quiet | told}.

-doc """
What a console whose first shell is Shell starts on its first group, and its line's
state: Shell, or none when Login says it logs its line's principal in, whose session
is to take the line first. A console with no shell has nothing to hold.
""".
-spec start(Shell, Login :: boolean()) -> {Shell | none, state()} when Shell :: erx_console:shell() | none.
start(none, _Login) -> {none, open};
start(Shell, false) -> {Shell, open};
start(_Shell, true) -> {none, {held, quiet}}.

-doc """
What becomes of bytes typed while the console's groups have the line: read by the
groups, dropped, or dropped with the one line that says so.
""".
-spec typed(state()) -> {read | drop | drop_and_tell, state()}.
typed(open) -> {read, open};
typed({held, quiet}) -> {drop_and_tell, {held, told}};
typed({held, told}) -> {drop, {held, told}}.

-doc """
The menu's `s` or the rescue asks for the system domain's command shell: it starts
unless it runs already, and the groups read the line from then on.
""".
-spec system_shell(state()) -> {start | none, state()}.
system_shell(open) -> {none, open};
system_shell({held, _Told}) -> {start, open}.

-doc """
A session has taken the line: a line held again, once the session ends and the login
starts the next, says again what it drops.
""".
-spec taken(state()) -> state().
taken(open) -> open;
taken({held, _Told}) -> {held, quiet}.

-doc """
Whether a login whose session cannot start gets the rescue shell
(docs/design-root-session.md, "When root's session cannot start", RS4): only
a login that holds the system-shell facet does, a login by one of the system
manifest's system-shell principals, ShellPrincipals, at the one line that logs
in, the system console's UART. Any other login, and one whose principal the
console never learned, keeps the line held, as the menu's `s` alone opens it.
""".
-spec rescue(Principal :: pos_integer() | unknown, ShellPrincipals :: [pos_integer()]) -> shell | none.
rescue(Principal, ShellPrincipals) ->
    case lists:member(Principal, ShellPrincipals) of
        true -> shell;
        false -> none
    end.

-doc "The line a held console shows after its banner.".
-spec waiting_line() -> binary().
waiting_line() -> <<"starting root's session">>.

-doc "The line a held console shows at the first byte it drops.".
-spec dropped_line() -> binary().
dropped_line() -> <<"input before root's session is dropped">>.
