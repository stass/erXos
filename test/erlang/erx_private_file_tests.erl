%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_private_file_tests).
-moduledoc """
The cases of erx_private_file, the one way a private file reaches a medium: the file is
0600 and its directory 0700 before any byte is written, the temporary file is created and
never opened, the bytes are synced before the rename and the directory after it, a
failed install leaves no temporary file of its own, and stale temporaries are removed
by their one name pattern and no other.
""".

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

%% The logger handler of logged/1.
-export([log/2]).

%% The file is whole at its path, nothing is left beside it, and the modes are owner-only
%% on a file system that keeps them.
install_keeps_the_bytes_owner_only_test() ->
    in_dir(fun(Dir) ->
                   Path = filename:join(Dir, "key"),
                   ?assertEqual(ok, erx_private_file:install(Path, ".tmp", [<<"a">>, "bc"])),
                   ?assertEqual({ok, <<"abc">>}, file:read_file(Path)),
                   ?assertEqual({8#700, 8#600}, {mode(Dir), mode(Path)}),
                   ?assertEqual({ok, ["key"]}, file:list_dir(Dir))
           end).

%% A path given as a binary, as erx_ns:place/1 answers a grant's place, installs as a
%% string one does, its temporary file named in the same directory.
install_takes_a_binary_path_test() ->
    in_dir(fun(Dir) ->
                   Path = unicode:characters_to_binary(filename:join(Dir, "key")),
                   ?assertEqual(ok, erx_private_file:install(Path, ".tmp", <<"k">>)),
                   ?assertEqual({ok, <<"k">>}, file:read_file(Path)),
                   ?assertEqual({8#700, 8#600}, {mode(Dir), mode(Path)}),
                   ?assertEqual({ok, ["key"]}, file:list_dir(Dir)),
                   %% A name planted at the binary path's temporary name is refused and left.
                   Planted = filename:join(Dir, "key.tmp"),
                   ok = file:write_file(Planted, <<"planted">>),
                   ?assertEqual({error, eexist}, erx_private_file:install(Path, ".tmp", <<"j">>)),
                   ?assertEqual({{ok, <<"planted">>}, {ok, <<"k">>}}, {file:read_file(Planted), file:read_file(Path)})
           end).

%% A file already at the path is replaced whole.
install_replaces_a_file_test() ->
    in_dir(fun(Dir) ->
                   Path = filename:join(Dir, "key"),
                   ok = file:write_file(Path, <<"old, and longer">>),
                   ?assertEqual(ok, erx_private_file:install(Path, ".tmp", <<"new">>)),
                   ?assertEqual({ok, <<"new">>}, file:read_file(Path))
           end).

%% A directory that is wider is narrowed, and made_dir/1 makes a missing one and leaves
%% one that is there.
a_wider_directory_is_narrowed_test() ->
    in_dir(fun(Dir) ->
                   Made = filename:join(Dir, "made"),
                   ?assertEqual({ok, ok}, {erx_private_file:made_dir(Made), erx_private_file:made_dir(Made)}),
                   ok = file:change_mode(Made, 8#755),
                   Path = filename:join(Made, "key"),
                   ?assertEqual(ok, erx_private_file:install(Path, ".tmp", <<"k">>)),
                   ?assertEqual(8#700, mode(Made)),
                   ?assertEqual({error, enoent}, erx_private_file:install(filename:join([Dir, "missing", "b"]), ".tmp", <<"k">>))
           end).

%% The order of the calls of file, read off a trace of the install's own: the temporary
%% file is created and made 0600 before a byte is written, the bytes are synced and the
%% file closed before the rename, and the directory is opened and synced after it.
install_calls_are_in_order_test() ->
    in_dir(fun(Dir) ->
                   Path = filename:join(Dir, "key"),
                   Temporary = Path ++ ".tmp",
                   Calls = traced(fun() -> ok = erx_private_file:install(Path, ".tmp", <<"k">>) end),
                   ?assertEqual([{change_mode, Dir, 8#700},
                                 {open, Temporary, [write, exclusive, binary]},
                                 {change_mode, Temporary, 8#600},
                                 write, sync, close,
                                 {rename, Temporary, Path},
                                 {open, Dir, [read, directory]}, sync, close],
                                Calls)
           end).

%% A name that is there already is never opened, whatever it is: a planted link to
%% another file leaves that file and the link as they were, nothing is installed, and
%% the planted name is not removed.
a_planted_name_is_refused_test() ->
    in_dir(fun(Dir) ->
                   Target = filename:join(Dir, "target"),
                   Path = filename:join(Dir, "key"),
                   Planted = Path ++ ".tmp",
                   ok = file:write_file(Target, <<"target">>),
                   ok = file:make_symlink(Target, Planted),
                   ?assertEqual({error, eexist}, erx_private_file:install(Path, ".tmp", <<"secret">>)),
                   ?assertEqual({ok, <<"target">>}, file:read_file(Target)),
                   ?assertMatch({ok, #file_info{type = symlink}}, file:read_link_info(Planted)),
                   ?assertEqual({error, enoent}, file:read_file_info(Path))
           end).

%% An install that fails after its file is made deletes the file and leaves the path as
%% it was: here the path is a directory that holds a file, which no rename replaces.
a_failed_install_leaves_no_temporary_test() ->
    in_dir(fun(Dir) ->
                   Path = filename:join(Dir, "key"),
                   ok = file:make_dir(Path),
                   ok = file:write_file(filename:join(Path, "inside"), <<"x">>),
                   ?assertMatch({error, _}, erx_private_file:install(Path, ".tmp", <<"k">>)),
                   ?assertEqual({ok, ["inside"]}, file:list_dir(Path)),
                   ?assertEqual({ok, ["key"]}, file:list_dir(Dir))
           end).

%% The names of one pattern: the file's name, ".new." and only digits. Another file's
%% name, the bare prefix and a number with another character stay, and so does a name
%% in another directory; a temporary name the module made is of the pattern.
stale_removed_touches_only_its_pattern_test() ->
    in_dir(fun(Dir) ->
                   Other = filename:join(Dir, "other"),
                   ok = file:make_dir(Other),
                   Kept = ["key", "other.new.3", "key.new.", "key.new.7x", "key.new.1.2", "key.new", "xkey.new.5",
                           "other"],
                   Made = "key" ++ erx_private_file:suffix(),
                   Stale = ["key.new.17", "key.new.4096", Made],
                   ok = lists:foreach(fun(Name) -> file_in(Dir, Name) end, (Kept -- ["other"]) ++ Stale),
                   ok = file_in(Other, "key.new.9"),
                   ?assertEqual(ok, erx_private_file:stale_removed(Dir, "key")),
                   {ok, Names} = file:list_dir(Dir),
                   ?assertEqual(lists:sort(Kept), lists:sort(Names)),
                   ?assertEqual({ok, ["key.new.9"]}, file:list_dir(Other))
           end).

%% A directory that cannot be listed is left as it is.
stale_removed_of_a_missing_directory_is_ok_test() ->
    in_dir(fun(Dir) -> ?assertEqual(ok, erx_private_file:stale_removed(filename:join(Dir, "none"), "key")) end).

%% Each suffix is ".new." and a number of its own.
suffixes_differ_test() ->
    [First, Second] = [erx_private_file:suffix() || _ <- [1, 2]],
    ?assertNotEqual(First, Second),
    ?assertMatch({match, _}, re:run(First, "^\.new\.[0-9]+$")).

%% The directory sync alone: a directory that is there syncs, one that is not does not.
synced_dir_answers_the_open_test() ->
    in_dir(fun(Dir) ->
                   ?assertEqual(ok, erx_private_file:synced_dir(Dir)),
                   ?assertEqual({error, enoent}, erx_private_file:synced_dir(filename:join(Dir, "none")))
           end).

%% A failed install names the call that answered and the path it named, in the log: the
%% answer, eexist here, says nothing of which of the install's steps gave it.
a_failed_call_is_named_in_the_log_test() ->
    in_dir(fun(Dir) ->
                   Path = filename:join(Dir, "key"),
                   ok = file:write_file(Path ++ ".tmp", <<>>),
                   {Answer, Logged} = logged(fun() -> erx_private_file:install(Path, ".tmp", <<"secret">>) end),
                   ?assertEqual({error, eexist}, Answer),
                   ?assertEqual(["erx_private_file: open of " ++ Path ++ ".tmp answered eexist"], Logged)
           end).

in_dir(Case) ->
    Dir = string:trim(os:cmd("mktemp -d")),
    try Case(Dir) after os:cmd("rm -rf " ++ Dir) end.

mode(Path) ->
    {ok, #file_info{mode = Mode}} = file:read_file_info(Path),
    Mode band 8#777.

file_in(Dir, Name) ->
    ok = file:write_file(filename:join(Dir, Name), <<"k">>).

%% The calls of file Case makes, in order: change_mode, open and rename with their
%% arguments, write, sync and close by name. The traced process is not its own tracer, so
%% a process of its own collects them once trace_delivered says every one has arrived.
traced(Case) ->
    Tracer = spawn_link(fun() -> collect([]) end),
    erlang:trace_pattern({file, '_', '_'}, true, [local]),
    1 = erlang:trace(self(), true, [call, {tracer, Tracer}]),
    try Case()
    after
        erlang:trace(self(), false, [call]),
        erlang:trace_pattern({file, '_', '_'}, false, [local])
    end,
    Delivered = erlang:trace_delivered(self()),
    receive {trace_delivered, _, Delivered} -> ok end,
    Tracer ! {calls, self()},
    receive {calls, Tracer, Calls} -> Calls end.

collect(Calls) ->
    receive
        {trace, _, call, {file, change_mode, [Name, Mode]}} -> collect([{change_mode, Name, Mode} | Calls]);
        {trace, _, call, {file, open, [Name, Modes]}} -> collect([{open, Name, Modes} | Calls]);
        {trace, _, call, {file, rename, [From, To]}} -> collect([{rename, From, To} | Calls]);
        {trace, _, call, {file, Name, _}} when Name =:= write; Name =:= sync; Name =:= close ->
            collect([Name | Calls]);
        {trace, _, call, _} -> collect(Calls);
        {calls, Test} -> Test ! {calls, self(), lists:reverse(Calls)}
    end.

%% What Case answers, and the messages logged by this process while it ran, formatted,
%% through a logger handler of this module's (log/2).
logged(Case) ->
    ok = logger:add_handler(?MODULE, ?MODULE, #{config => self()}),
    try Case() of
        Answer -> {Answer, lists:reverse(messages([]))}
    after
        ok = logger:remove_handler(?MODULE)
    end.

messages(Messages) ->
    receive {logged, Message} -> messages([Message | Messages])
    after 0 -> Messages
    end.

log(#{msg := {Format, Args}, meta := #{pid := Pid}}, #{config := Pid}) ->
    Pid ! {logged, lists:flatten(io_lib:format(Format, Args))};
log(_Event, _Config) ->
    ok.
