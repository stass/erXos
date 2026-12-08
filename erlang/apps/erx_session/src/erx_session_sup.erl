%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_session_sup).
-moduledoc """
The session's supervisor. Its children are the session's pipe server
(erx_pipe_srv), which a crash restarts for later pipes; the session's command
server (erx_command_srv), which assigns process ids and spawns every program's
handler, and which nothing restarts, since a new one could give an id again: a
significant child, its end ends the supervisor and with it the session
(docs/design-programs.md, "The command server"); the session's line
(line/1): its console tty (erx_session_tty:start_link/0) when it holds a
console facet, which ends normally only when its line has hung up, with every
shell on it, and then nothing restarts it, and otherwise erx_log_user, the
`user` of a session with no terminal, whose output becomes log records under
the session's name (docs/design-apps.md, "Starting a session"); a tty for each
master of the session that opens one (erx_session_tty:open/1), which nothing
restarts; and the two grants of the session's export (erx_session_export),
which serve its fixed tree to the session's own domain: an `rx` grant, through
which a program's handler reaches `/bin`, and an `rw` grant, through which it
reaches `/dev` and `/etc` (docs/design-files.md, "Narrowing for a program"),
whose handle erx_session_export:start_shared/2 leaves for every handler to read
at each resolution. The grants start before the command server, so every program
meets them. A crash restarts a grant, which then serves new files.
""".
-behaviour(supervisor).

-export([start_link/0, init/1]).
-export([export_args/3, home/0, line/1]).

-spec start_link() -> supervisor:startlink_ret().
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    Pipes = #{id => erx_pipe_srv,
              start => {erx_pipe_srv, start_link, []},
              restart => permanent,
              type => worker,
              modules => [erx_pipe_srv, erx_pipe]},
    Commands = #{id => erx_command_srv,
                 start => {erx_command_srv, start_link, []},
                 restart => temporary,
                 significant => true,
                 type => worker,
                 modules => [erx_command_srv, erx_command_core]},
    {Table, _Problems} = erx_shell_namespace:from_applications([erx_shell]),
    {ok, Identity} = erx_identity:session(),
    Args = export_args(Identity, erx_shell_namespace:commands(Table), erx_shell_namespace:release_programs("/bin")),
    Exports = [#{id => {erx_session_export, Rights},
                 start => {erx_session_export, start_shared, [Args, Rights]},
                 restart => permanent,
                 type => worker,
                 modules => [erx_fs, erx_session_export]} || Rights <- [rx, rw]],
    {ok, {#{strategy => one_for_one, intensity => 5, period => 10, auto_shutdown => any_significant},
          [Pipes] ++ Exports ++ [Commands, line(erx_session_tty:master())]}}.

-doc """
The child that holds the session's line, from Console, its console facet as
erx_session_tty:master/0 finds it: the session's console tty, whose console holds `user`, for a
session that holds one, and for a session with none, which has no terminal,
erx_log_user, which holds `user` and sends what is written to it to the log.
""".
-spec line(pid() | undefined) -> supervisor:child_spec().
line(undefined) ->
    #{id => erx_log_user,
      start => {erx_log_user, start_link, []},
      restart => permanent,
      type => worker,
      modules => [erx_log_user]};
line(Console) when is_pid(Console) ->
    #{id => erx_session_tty,
      start => {erx_session_tty, start_link, []},
      restart => transient,
      type => worker,
      modules => [erx_session_tty, erx_console, erx_session_relay]}.

-doc """
What the session's export starts from (erx_session_export:args/0): its
principal's number and login name, from the session's identity, Identity
(erx_identity:session/0); and the names `/bin` lists, its Erlang commands,
Commands, and the release's programs, Programs.
""".
-spec export_args(erx_identity:identity(), [binary()], [binary()]) -> erx_session_export:args().
export_args(#{name := Name, number := Number}, Commands, Programs) ->
    #{principal => #{name => Name, number => Number}, commands => Commands, programs => Programs}.

-doc """
The session's home (docs/design-files.md, "A user's home"): where its user's home
is mounted, from the user's login name (erx_identity:login/1), with the mount's
options, when the manifest grants the session `home` (erx:granted/0); `none` when
it does not, as for an app's session.
""".
-spec home() -> {ok, {binary(), [erx_ns:option()]}} | none.
home() ->
    case lists:member(home, erx:granted()) of
        true -> {ok, _} = erx_ns:home_place(erx_identity:login(node()));
        false -> none
    end.
