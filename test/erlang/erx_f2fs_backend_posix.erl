%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs_backend_posix).
-moduledoc """
OTP's file module over a mounted directory as an erx_f2fs_interp backend
(docs/design-f2fs.md, "Testing on the host"): the backend that runs the
file-semantics corpus over Linux's F2FS and tmpfs in the F2FS oracle guest.
guest/1 is the guest's entry: it runs every workload the host sent, each on
a fresh file system, and writes their traces; traces/2 is the host's reader
of them.

A fresh file system is mkfs.f2fs's format of a scratch image of the
geometry's size, mounted read-write, or a tmpfs of that size; its root has
the model's mode, 0755. The image the run starts on is that format's
SHA-256, and a tmpfs's is the SHA-256 of no bytes, since it has no medium.

Every reply is Linux's own reply to the POSIX call that carries the
request, made through a raw file: OTP's error atoms are the erx_fs ones.
The client never answers for Linux. Where OTP's file module has no call
that means what the request means, the run fails, naming the request
(inexpressible/2), and the workload cannot run over this backend:

* erx_fs never follows a symlink, and POSIX path calls follow one before
  the last name always, and at the last name for open, truncate and chmod;
  OTP cannot ask for O_NOFOLLOW;
* OTP opens for writing only with O_CREAT, and O_WRONLY without O_APPEND
  only with O_TRUNC, so a handle opened for write is O_RDWR, and a read through it, which
  O_WRONLY refuses, has no call.

So that an open or truncate never creates what the request did not, the
client opens the file read-only first, which creates nothing and whose
failure is Linux's reply, and opens it for writing only once that open has
found it; the guest runs as root, so a mode never refuses the read-only
open. Every open skips OTP's own directory check, so a directory's open
and reads answer as Linux's.

Three requests take more than one call, each reply still Linux's to
the call that failed: a create is an exclusive open and a chmod, a mkdir
a mkdir and a chmod, and a truncate the read-only open, an open for
writing and ftruncate(2); a size lseek(2) refuses fails the run. Two
replies are the client's own: ebadf for a handle it never opened, as
the volume answers, and a write OTP carries on after a short count until
an error, whose reply is then that error.

sync is syncfs(2) through sync -f. remount closes every handle and, on
F2FS, unmounts and mounts the image again; tmpfs keeps nothing across an
unmount, so its remount only closes the handles. The committed version
never moves and durable/1 answers none: nothing reads the medium apart
from the mount, so a trace of this backend holds no durable listing.
""".
-behaviour(erx_f2fs_interp).

-export([start/1, request/2, committed/1, current/1, durable/1, stop/1]).
-export([guest/1, traces/2]).

-include_lib("kernel/include/file.hrl").

-define(CONFIG, {?MODULE, config}).
-define(SECTOR, 512).
-define(ROOT_MODE, 8#755).
%% Every open: raw, binaries, and no directory check of OTP's own.
-define(RAW, [raw, binary, skip_type_check]).
%% The guest's traces the host decodes, at most, compressed or not: the
%% corpus's traces encode to about 8 MiB.
-define(TRACES_BYTES, (32 bsl 20)).

%%% The guest's entry

-doc """
The guest's run, from its plain arguments: the kind of file system (f2fs or
tmpfs), the mount point, a scratch directory for the image, the directory
of f2fs-tools' programs, the host's input and the output file. The input is
the external term format of a list of {Cell, Sectors, Workload}, each cell
with its geometry's sectors; the output that of the list of their traces,
compressed. Any failure of the run's own, an inexpressible request among
them, ends the node with a status other than 0.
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

%%% The host's reader

-doc """
The traces guest/1 wrote, read on the host from the guest's Bytes and
checked against Workloads, the host's own in the order it sent them:
{ok, Traces}, each trace's requests exactly its workload's, or
{error, Why}. The guest is untrusted, so Bytes whose encoding, once
decompressed, is longer than TRACES_BYTES, that hold an atom this node
never named, or that hold a count of traces, a trace's or an event's
shape, an event's request or a reply that is not what this backend
records for the host's workload are refused before anything steps the
model over them. A decoded term takes at most about sixteen times its
encoding on the heap (a list of [] costs a byte a cell encoded and two
words decoded).
""".
-spec traces(binary(), [[erx_f2fs_model:op()]]) -> {ok, [erx_f2fs_interp:trace()]} | {error, term()}.
traces(Bytes, Workloads) ->
    try
        %% erx-seed: f2fs-traces-size-bound
        decoded_size(Bytes) =< ?TRACES_BYTES orelse throw(too_large),
        %% A trace's atoms are those the interpreter, the model, the listing
        %% and the workload name, and Linux's errors, which erl_posix_msg
        %% names; safe refuses any other, so the guest's bytes make no atom.
        _ = [{module, _} = code:ensure_loaded(Module)
             || Module <- [erx_f2fs_interp, erx_f2fs_model, erx_f2fs_listing, erx_f2fs_workload, erl_posix_msg]],
        {ok, checked(decoded(Bytes), Workloads)}
    catch
        throw:Why -> {error, Why}
    end.

%% The size of the term Bytes encode, decompressed: the external term
%% format's compressed form states it ahead of its zlib stream, and
%% binary_to_term/2 refuses a stream that inflates to any other size.
decoded_size(<<131, 80, Size:32, _/binary>>) -> Size;
decoded_size(<<131, _/binary>> = Bytes) -> byte_size(Bytes);
decoded_size(_Bytes) -> throw(undecodable).

decoded(Bytes) ->
    try binary_to_term(Bytes, [safe])
    catch error:badarg -> throw(undecodable)
    end.

checked([Trace | Traces], [Workload | Workloads]) -> [trace(Trace, Workload) | checked(Traces, Workloads)];
checked([], []) -> [];
checked(_Traces, _Workloads) -> throw(count).

%% A trace as this backend records one: its committed version never moves
%% from 0.
trace(#{cell := #{}, image := Image, started := 0, events := Events, final := Final} = Trace, Workload)
  when map_size(Trace) =:= 5, is_binary(Image), is_list(Final) ->
    events(Events, Workload, 1),
    Trace;
trace(_Trace, _Workload) ->
    throw(trace_shape).

%% Each event in order: its request the workload's next one, its reply one
%% the request's call can give, and a current listing exactly after a sync
%% or a remount (erx_f2fs_interp's listings), since this backend takes no
%% durable one.
%% erx-seed: f2fs-traces-workload
events([#{op := Op} = Event | Events], [Op | Ops], Index) ->
    Keys = case Op =:= sync orelse Op =:= remount of
               true -> [committed, current, index, op, reply];
               false -> [committed, index, op, reply]
           end,
    case Event of
        %% erx-seed: f2fs-traces-event-shape
        #{index := Index, committed := 0, reply := Reply} when map_size(Event) =:= length(Keys) ->
            lists:all(fun(Key) -> is_map_key(Key, Event) end, Keys) andalso is_list(maps:get(current, Event, []))
                orelse throw({event_shape, Index}),
            reply(Op, Reply) orelse throw({reply_shape, Index});
        _ ->
            throw({event_shape, Index})
    end,
    events(Events, Ops, Index + 1);
events([], [], _Index) ->
    ok;
events(_Events, _Ops, Index) ->
    throw({not_the_workload, Index}).

%% Whether Reply is one the call carrying Op can give: a read's bytes at
%% most its count, a write's count at most its bytes, an errno.
reply({read, _Handle, _Offset, Count}, {ok, Bytes}) -> is_binary(Bytes) andalso byte_size(Bytes) =< Count;
reply({write, _Handle, _Offset, Bytes}, {ok, Count}) -> is_integer(Count) andalso Count >= 0 andalso Count =< byte_size(Bytes);
reply(_Op, ok) -> true;
reply(_Op, {error, Errno}) -> is_atom(Errno);
reply(_Op, _Reply) -> false.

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

request(Op, State) ->
    ok = expressible(Op, State),
    call(Op, State).

call({create, Handle, Path, Mode}, State) ->
    Name = name(State, Path),
    opened(Handle, read_write, file:open(Name, [read, write, exclusive | ?RAW]), State,
           fun() -> file:change_mode(Name, Mode) end);
call({open, Handle, Path, Access}, State) ->
    opened(Handle, Access, existing(name(State, Path), Access), State, fun() -> ok end);
call({close, Handle}, State) ->
    on_handle(Handle, State, fun(File) -> {file:close(File), forget(Handle, State)} end);
call({read, Handle, Offset, Count}, State) ->
    on_handle(Handle, State, fun(File) ->
                                     case file:pread(File, Offset, Count) of
                                         eof -> {{ok, <<>>}, State};
                                         Reply -> {Reply, State}
                                     end
                             end);
call({write, Handle, Offset, Bytes}, State) ->
    on_handle(Handle, State, fun(File) ->
                                     case file:pwrite(File, Offset, Bytes) of
                                         ok -> {{ok, byte_size(Bytes)}, State};
                                         {error, _} = Error -> {Error, State}
                                     end
                             end);
call({fsync, Handle}, State) ->
    on_handle(Handle, State, fun(File) -> {file:sync(File), State} end);
call({truncate, Path, Size}, State) ->
    case existing(name(State, Path), read_write) of
        {ok, File} ->
            {ok, _} = file:position(File, Size),
            Reply = file:truncate(File),
            ok = file:close(File),
            {Reply, State};
        {error, _} = Error ->
            {Error, State}
    end;
call({chmod, Path, Mode}, State) -> {file:change_mode(name(State, Path), Mode), State};
call({mkdir, Path, Mode}, State) ->
    case file:make_dir(name(State, Path)) of
        ok -> {file:change_mode(name(State, Path), Mode), State};
        {error, _} = Error -> {Error, State}
    end;
call({rmdir, Path}, State) -> {file:del_dir(name(State, Path)), State};
call({unlink, Path}, State) -> {file:delete(name(State, Path), [raw]), State};
call({rename, From, To}, State) -> {file:rename(name(State, From), name(State, To)), State};
call({link, Existing, New}, State) -> {file:make_link(name(State, Existing), name(State, New)), State};
call({symlink, Target, Path}, State) -> {file:make_symlink(Target, name(State, Path)), State};
call(sync, #{mount := Mount} = State) ->
    run("/usr/bin/sync", ["-f", Mount]),
    {ok, State};
call(remount, #{kind := Kind, mount := Mount, image := Image} = State) ->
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

%%% What OTP's file module can express

%% ok, or the run fails naming Op and why no call of OTP's file module
%% means what Op means (see the module's documentation). The lstat calls
%% here decide only that; no reply comes from them.
expressible(Op, State) ->
    {Paths, Followed} = resolved(Op),
    Walks = lists:any(fun(Path) -> lists:any(fun(Prefix) -> symlink(State, Prefix) end, prefixes(Path)) end, Paths),
    Follows = lists:any(fun(Path) -> symlink(State, Path) end, Followed),
    WriteOnly = case Op of
                    {read, Handle, _, _} -> access(State, Handle) =:= write;
                    _ -> false
                end,
    Walks andalso inexpressible(Op, symlink_before_the_last_name),
    Follows andalso inexpressible(Op, symlink_at_the_last_name),
    WriteOnly andalso inexpressible(Op, read_through_a_write_only_handle),
    ok.

-spec inexpressible(erx_f2fs_model:op(), atom()) -> no_return().
inexpressible(Op, Why) -> error({inexpressible, Op, Why}).

%% Every request's paths, each resolved by the call that carries it, and
%% those of them whose last name that call follows: open(2), which O_EXCL
%% alone stops, truncate's open and chmod(2). No clause catches the rest,
%% so a request this table does not name fails the run until it is added.
resolved({create, _Handle, Path, _Mode}) -> {[Path], []};
resolved({open, _Handle, Path, _Access}) -> {[Path], [Path]};
resolved({truncate, Path, _Size}) -> {[Path], [Path]};
resolved({chmod, Path, _Mode}) -> {[Path], [Path]};
resolved({mkdir, Path, _Mode}) -> {[Path], []};
resolved({rmdir, Path}) -> {[Path], []};
resolved({unlink, Path}) -> {[Path], []};
resolved({rename, From, To}) -> {[From, To], []};
resolved({link, Existing, New}) -> {[Existing, New], []};
resolved({symlink, _Target, Path}) -> {[Path], []};
resolved({close, _Handle}) -> {[], []};
resolved({read, _Handle, _Offset, _Count}) -> {[], []};
resolved({write, _Handle, _Offset, _Bytes}) -> {[], []};
resolved({fsync, _Handle}) -> {[], []};
resolved(sync) -> {[], []};
resolved(remount) -> {[], []}.

%% Every directory a path passes through, the root's left out.
prefixes(Path) -> [lists:sublist(Path, Length) || Length <- lists:seq(1, max(length(Path) - 1, 0))].

symlink(State, Path) ->
    case file:read_link_info(name(State, Path), [raw]) of
        {ok, #file_info{type = symlink}} -> true;
        _ -> false
    end.

%%% Handles

%% The file at Name opened for Access without creating it: a read-only
%% open, which creates nothing, answers first, and only a file it found is
%% opened again for writing, where O_CREAT then makes nothing.
existing(Name, read) ->
    file:open(Name, modes(read));
existing(Name, Access) ->
    case file:open(Name, modes(read)) of
        {ok, Found} ->
            ok = file:close(Found),
            file:open(Name, modes(Access));
        {error, _} = Error ->
            Error
    end.

%% A handle's modes by its access: write is O_RDWR, read through only
%% where O_WRONLY would allow it (expressible/2), append O_WRONLY | O_APPEND.
modes(read) -> [read | ?RAW];
modes(write) -> [read, write | ?RAW];
modes(read_write) -> [read, write | ?RAW];
modes(append) -> [append | ?RAW].

opened(Handle, Access, {ok, File}, #{handles := Handles} = State, Then) ->
    {Then(), State#{handles := Handles#{Handle => {File, Access}}}};
opened(_Handle, _Access, {error, _} = Error, State, _Then) ->
    {Error, State}.

%% A handle the client never opened answers ebadf, as the volume's does.
on_handle(Handle, #{handles := Handles} = State, Fun) ->
    case maps:find(Handle, Handles) of
        {ok, {File, _Access}} -> Fun(File);
        error -> {{error, ebadf}, State}
    end.

access(#{handles := Handles}, Handle) ->
    case maps:find(Handle, Handles) of
        {ok, {_File, Access}} -> Access;
        error -> none
    end.

forget(Handle, #{handles := Handles} = State) -> State#{handles := maps:remove(Handle, Handles)}.

closed(#{handles := Handles} = State) ->
    _ = [file:close(File) || {File, _Access} <- maps:values(Handles)],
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
