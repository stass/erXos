%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_prim_file_stand_in).
-moduledoc """
A stand-in for erXos's prim_file beneath erx_file_description in
erx_prog_handler's tests, whose stock emulator has no erXos prim_file:
test/host/erx_prog_handler_test.rb compiles the real erx_file_description
with this module's name in place of prim_file's. The namespace is the table
the test puts under the persistent term {erx_file_description, table}, or
the release slice alone. An open made while persistent_term names a host
file under {erx_prim_file_stand_in, file} opens that file; any other open or
a path call answers enoent, and is told
first to the process persistent_term names under erx_win, if any, as
`{erx_win, {open, Path, Table}}` or `{erx_win, {path_call, Call, Table}}`.
A path call made while persistent_term names a process under
{erx_prim_file_stand_in, hold} is withheld instead, as a server that has not
answered yet: that process is sent `{held, Call, Caller}` and the call
answers what a `{release, Answer}` to the caller brings.
An open of a host file answers the place and mount points below it that
persistent_term holds under {erx_prim_file_stand_in, below}, none by default,
and the file read whole as a directory of the release, erx_dirents/1,
answers the entries persistent_term holds under {erx_prim_file_stand_in,
dirents} with the test's pid, `{Test, Entries}`, and tells the test
`erx_dirents_read` each time.
A path call lands on the core, and erx_core_call_at/3 answers it in the
calling process, only while persistent_term holds its answer under
{erx_prim_file_stand_in, core}; otherwise it answers `elsewhere`.
""".

-export([erx_mounts/0, erx_open_at/5, erx_open_at/6, erx_dirents/1, erx_call_at/3, erx_core_call_at/3]).

erx_mounts() ->
    persistent_term:get({erx_file_description, table},
                        [#{point => [], provider => release, root => [], rights => ro}]).

%% No entry of the stand-in's is the core's, so no open is handed.
erx_open_at(Path, Flags, Mode, Table, Cwd, _Core) ->
    erx_open_at(Path, Flags, Mode, Table, Cwd).

erx_open_at(Path, _Flags, _Mode, Table, _Cwd) ->
    case persistent_term:get({?MODULE, file}, undefined) of
        Host when is_list(Host) ->
            %% As prim_file answers an open: the file and the mount points below it.
            {ok, File} = file:open(Host, [read, write, binary, raw]),
            {ok, File, file, persistent_term:get({?MODULE, below}, {[], []})};
        undefined ->
            tell({open, Path, Table}),
            {error, enoent}
    end.

erx_dirents(_File) ->
    {Test, Entries} = persistent_term:get({?MODULE, dirents}),
    Test ! erx_dirents_read,
    {ok, Entries}.

erx_call_at(Call, Table, _Cwd) ->
    case persistent_term:get({?MODULE, hold}, undefined) of
        Test when is_pid(Test) ->
            Test ! {held, Call, self()},
            receive {release, Answer} -> Answer end;
        undefined ->
            tell({path_call, Call, Table}),
            {error, enoent}
    end.

erx_core_call_at(Call, _Table, _Cwd) ->
    case persistent_term:get({?MODULE, core}, elsewhere) of
        elsewhere -> elsewhere;
        Answer -> tell({core_path_call, Call, self()}), Answer
    end.

tell(What) ->
    case persistent_term:get(erx_win, undefined) of
        Test when is_pid(Test) -> Test ! {erx_win, What};
        undefined -> ok
    end.
