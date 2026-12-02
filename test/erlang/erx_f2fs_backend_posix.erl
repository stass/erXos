%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs_backend_posix).
-moduledoc """
OTP's file module over a mounted directory as an erx_f2fs_interp backend
(docs/design-f2fs.md, "Testing on the host"): the backend that runs the
file-semantics corpus over Linux's F2FS and tmpfs in the F2FS oracle guest.
guest/1 is the guest's entry: it runs every workload the host sent, each on
a fresh file system, and writes their traces for the host to judge.

A fresh file system is mkfs.f2fs's format of a scratch image of the
geometry's size, mounted read-write, or a tmpfs of that size; its root has
the model's mode, 0755. The image the run starts on is that format's
SHA-256, and a tmpfs's is the SHA-256 of no bytes, since it has no medium.

Each request is the POSIX call a client makes, through a raw file, and its
reply is the call's: OTP's error atoms are the erx_fs ones. erx_fs never
follows a symlink at a request's last name, which POSIX path calls do, and
OTP's file module cannot ask for O_NOFOLLOW, so the client looks the last
name up first (lstat) and answers eloop for an open or truncate of a
symlink, the answer open(2) gives under O_NOFOLLOW. Linux changes no
symlink's mode (fchmodat(2) under AT_SYMLINK_NOFOLLOW answers EOPNOTSUPP),
so a chmod of one answers enotsup: a documented difference from the model,
which changes it. A handle opened for write is O_RDWR, since OTP opens
O_WRONLY only with O_TRUNC; the generator reads only through handles the
model holds readable. A directory opened for reading is a directory file,
whose reads Linux answers eisdir.

sync is syncfs(2) through sync -f. remount closes every handle and, on
F2FS, unmounts and mounts the image again; tmpfs keeps nothing across an
unmount, so its remount only closes the handles. The committed version
never moves and durable/1 answers none: nothing reads the medium apart
from the mount, so a trace of this backend holds no durable listing.
""".
-behaviour(erx_f2fs_interp).

-export([start/1, request/2, committed/1, current/1, durable/1, stop/1]).
-export([guest/1]).

-include_lib("kernel/include/file.hrl").

-define(CONFIG, {?MODULE, config}).
-define(SECTOR, 512).
-define(ROOT_MODE, 8#755).

%%% The guest's entry

-doc """
The guest's run, from its plain arguments: the kind of file system (f2fs or
tmpfs), the mount point, a scratch directory for the image, the directory
of f2fs-tools' programs, the host's input and the output file. The input is
the external term format of a list of {Cell, Sectors, Workload}, each cell
with its geometry's sectors; the output that of the list of their traces,
compressed. Any failure of the run's own ends the node with a status other
than 0.
""".
-spec guest([string()]) -> no_return().
guest([Kind, Mount, Scratch, Sbin, Input, Output]) ->
    {ok, Bytes} = file:read_file(Input),
    %% The host's own input, from the batch disk it wrote: its atoms (the
    %% profiles' and geometries' names) need not exist in this node yet.
    Runs = binary_to_term(Bytes),
    persistent_term:put(?CONFIG, #{kind => list_to_existing_atom(Kind), mount => Mount,
                                   image => filename:join(Scratch, "image"), sbin => Sbin,
                                   sectors => maps:from_list([{maps:get(geometry, Cell), Sectors}
                                                              || {Cell, Sectors, _} <- Runs])}),
    Traces = [erx_f2fs_interp:run(Cell#{backend => ?MODULE}, Workload) || {Cell, _Sectors, Workload} <- Runs],
    ok = file:write_file(Output, term_to_binary(Traces, [compressed])),
    halt(0).

%%% The backend

start(Geometry) ->
    #{kind := Kind, mount := Mount, image := Image, sbin := Sbin} = persistent_term:get(?CONFIG),
    Bytes = sectors(Geometry) * ?SECTOR,
    Sha256 = case Kind of
                 f2fs ->
                     {ok, File} = file:open(Image, [write, raw]),
                     {ok, _} = file:position(File, Bytes),
                     ok = file:truncate(File),
                     ok = file:close(File),
                     run(filename:join(Sbin, "mkfs.f2fs"), ["-f", Image]),
                     {ok, Formatted} = file:read_file(Image),
                     run("/usr/bin/mount", ["-t", "f2fs", Image, Mount]),
                     crypto:hash(sha256, Formatted);
                 tmpfs ->
                     run("/usr/bin/mount", ["-t", "tmpfs", "-o", "size=" ++ integer_to_list(Bytes), "tmpfs", Mount]),
                     crypto:hash(sha256, <<>>)
             end,
    ok = file:change_mode(Mount, ?ROOT_MODE),
    {#{kind => Kind, mount => Mount, image => Image, handles => #{}}, Sha256}.

%% The geometry's sectors, as the host sent them with the run's cells.
sectors(Geometry) ->
    maps:get(Geometry, maps:get(sectors, persistent_term:get(?CONFIG))).

request({create, Handle, Path, Mode}, State) ->
    opened(Handle, file:open(name(State, Path), [read, write, exclusive, raw, binary]), State,
           fun() -> file:change_mode(name(State, Path), Mode) end);
request({open, Handle, Path, Access}, State) ->
    Name = name(State, Path),
    case {file:read_link_info(Name, [raw]), Access} of
        {{error, _} = Error, _} -> {Error, State};
        {{ok, #file_info{type = symlink}}, _} -> {{error, eloop}, State};
        {{ok, #file_info{type = directory}}, read} ->
            opened(Handle, file:open(Name, [read, directory, raw, binary]), State, fun() -> ok end);
        {{ok, _}, _} -> opened(Handle, file:open(Name, modes(Access)), State, fun() -> ok end)
    end;
request({close, Handle}, State) ->
    on_handle(Handle, State, fun(File) -> {file:close(File), forget(Handle, State)} end);
request({read, Handle, Offset, Count}, State) ->
    on_handle(Handle, State, fun(File) ->
                                     case file:pread(File, Offset, Count) of
                                         eof -> {{ok, <<>>}, State};
                                         Reply -> {Reply, State}
                                     end
                             end);
request({write, Handle, Offset, Bytes}, State) ->
    on_handle(Handle, State, fun(File) ->
                                     case file:pwrite(File, Offset, Bytes) of
                                         ok -> {{ok, byte_size(Bytes)}, State};
                                         {error, _} = Error -> {Error, State}
                                     end
                             end);
request({fsync, Handle}, State) ->
    on_handle(Handle, State, fun(File) -> {file:sync(File), State} end);
request({truncate, Path, Size}, State) ->
    Name = name(State, Path),
    case file:read_link_info(Name, [raw]) of
        {error, _} = Error -> {Error, State};
        {ok, #file_info{type = symlink}} -> {{error, eloop}, State};
        {ok, _} ->
            case file:open(Name, [read, write, raw]) of
                {ok, File} ->
                    {ok, _} = file:position(File, Size),
                    Reply = file:truncate(File),
                    ok = file:close(File),
                    {Reply, State};
                {error, _} = Error -> {Error, State}
            end
    end;
request({chmod, Path, Mode}, State) ->
    Name = name(State, Path),
    case file:read_link_info(Name, [raw]) of
        {error, _} = Error -> {Error, State};
        {ok, #file_info{type = symlink}} -> {{error, enotsup}, State};
        {ok, _} -> {file:change_mode(Name, Mode), State}
    end;
request({mkdir, Path, Mode}, State) ->
    case file:make_dir(name(State, Path)) of
        ok -> {file:change_mode(name(State, Path), Mode), State};
        {error, _} = Error -> {Error, State}
    end;
request({rmdir, Path}, State) -> {file:del_dir(name(State, Path)), State};
request({unlink, Path}, State) -> {file:delete(name(State, Path), [raw]), State};
request({rename, From, To}, State) -> {file:rename(name(State, From), name(State, To)), State};
request({link, Existing, New}, State) -> {file:make_link(name(State, Existing), name(State, New)), State};
request({symlink, Target, Path}, State) -> {file:make_symlink(Target, name(State, Path)), State};
request(sync, #{mount := Mount} = State) ->
    run("/usr/bin/sync", ["-f", Mount]),
    {ok, State};
request(remount, #{kind := Kind, mount := Mount, image := Image} = State) ->
    Closed = closed(State),
    case Kind of
        f2fs ->
            run("/usr/bin/umount", [Mount]),
            run("/usr/bin/mount", ["-t", "f2fs", Image, Mount]);
        tmpfs ->
            ok
    end,
    {ok, Closed}.

committed(_State) -> 0.

current(#{mount := Mount}) ->
    erx_f2fs_model:comparable(erx_f2fs_listing:of_tree(erx_f2fs_listing:file_reader(Mount))).

durable(_State) -> none.

stop(#{mount := Mount} = State) ->
    _ = closed(State),
    run("/usr/bin/umount", [Mount]).

%%% Handles

%% A handle's raw modes by its access: write is O_RDWR (see the module's
%% documentation), append O_WRONLY | O_APPEND.
modes(read) -> [read, raw, binary];
modes(write) -> [read, write, raw, binary];
modes(read_write) -> [read, write, raw, binary];
modes(append) -> [append, raw, binary].

opened(Handle, {ok, File}, #{handles := Handles} = State, Then) ->
    {Then(), State#{handles := Handles#{Handle => File}}};
opened(_Handle, {error, _} = Error, State, _Then) ->
    {Error, State}.

%% A handle the client never opened answers ebadf, as the volume's does.
on_handle(Handle, #{handles := Handles} = State, Fun) ->
    case maps:find(Handle, Handles) of
        {ok, File} -> Fun(File);
        error -> {{error, ebadf}, State}
    end.

forget(Handle, #{handles := Handles} = State) -> State#{handles := maps:remove(Handle, Handles)}.

closed(#{handles := Handles} = State) ->
    _ = [file:close(File) || File <- maps:values(Handles)],
    State#{handles := #{}}.

name(#{mount := Mount}, Path) -> filename:join([Mount | Path]).

%%% Programs

%% Program run with Arguments, its output discarded: any status but 0
%% fails the run.
run(Program, Arguments) ->
    Port = open_port({spawn_executable, Program}, [{args, Arguments}, exit_status, stderr_to_stdout, binary]),
    status(Port, Program).

status(Port, Program) ->
    receive
        {Port, {data, _}} -> status(Port, Program);
        {Port, {exit_status, 0}} -> ok;
        {Port, {exit_status, Status}} -> error({Program, exited, Status})
    end.
