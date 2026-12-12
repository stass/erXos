%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_core_file).
-moduledoc """
prim_file's `core` provider kind (docs/design-tmp.md, "Erlang on /tmp"): the
session's /tmp is the tree of the runtime's file core, which its programs
reach through the file gate, and the runtime's own Erlang reaches it here,
through the NIFs of otp/erts/emulator/nifs/erxos/erx_core_file_nif.c, as one
image of that core. Programs and Erlang see one /tmp.

prim_file resolves a path through erx_path, walking /tmp with walk/1 and
reading its links with link_text/1, and hands the operation the names it
reached from /tmp's root with the rights of the entry it resolved through:
`{target, Names, Rights}`, or `{parent, Dir, Name, Rights}` for one that
creates, deletes or renames. The core holds every open, make, unlink and
rename to those rights, so a read-only view of /tmp writes nothing. The NIFs
check every name and right again, since any process can call them with any
term.

An open file is OTP's `#file_descriptor{}` with this module as its module,
so `file` dispatches the open file's operations here. Its data holds the
core's open, a NIF resource that closes once: at close/1, at its opener's
exit, or when it is collected; the opening process, which alone may use it,
as stock's raw files are used; an atomics array of its offset; and stock's
read buffer, by erx_file_remote's one rule of it (read_buffered/3). Each read
or write is one step of the core of at most what the NIF moves in one, which
answers how many bytes it moved, and a write where it wrote them, so an
append is one step; a longer one is a run of them. A call on an open after
its close answers einval, as stock's does. A whole
file's read reads the size its fstat answers, as stock's read_file does, so
a file another writer grows meanwhile cannot grow the reader's heap.

It calls only BIFs and preloaded modules, since it runs in whatever process
reads a path, the code server included.
""".

-export([walk/1, link_text/1, read_file_info/1, read_link/1, list_dir/1, make_dir/1, make_dir/2, delete/1,
         del_dir/1, rename/2, make_symlink/2, make_link/2, set_attr/2, write_file_info/2, set_cwd/1,
         identity/1, read_file/1, statfs/0]).
-export([open/2, open_flags/3, opened_type/1, dirents/1, set_open/2]).
-export([close/1, read/2, read_line/1, pread/2, pread/3, write/2, pwrite/2, pwrite/3, position/2,
         truncate/1, sync/1, datasync/1, advise/4, allocate/3, read_handle_info/2, copy/3, sendfile/8,
         ipread_s32bu_p32bu/3]).
-export([on_load/0]).

-include("file.hrl").
-include("generated/erx_abi.hrl").

-define(OFFSET, 1).
-define(CLOSED, 2).
-define(LINE_READ, 256).
-define(LISTING_MAX, 1048576).

-type names() :: [binary()].
-type rights() :: ro | rw | rx.
-type where() :: {target, names(), rights()} | {parent, names(), binary(), rights()}.
-type posix() :: atom().

on_load() ->
    ok = erlang:load_nif(atom_to_list(?MODULE), 0).

%% The NIFs (erx_core_file_nif.c) --------------------------------------------

walk_nif(_Names) -> erlang:nif_error(undef).
info_nif(_Names) -> erlang:nif_error(undef).
open_nif(_Names, _Access, _Options, _Mode, _Rights) -> erlang:nif_error(undef).
close_nif(_Open) -> erlang:nif_error(undef).
fstat_nif(_Open) -> erlang:nif_error(undef).
setattr_nif(_Open, _Change) -> erlang:nif_error(undef).
pread_nif(_Open, _Offset, _Size) -> erlang:nif_error(undef).
pwrite_nif(_Open, _Offset, _Bytes) -> erlang:nif_error(undef).
readdir_nif(_Open, _Cookie) -> erlang:nif_error(undef).
make_dir_nif(_Names, _Mode, _Rights) -> erlang:nif_error(undef).
delete_nif(_Names, _What, _Rights) -> erlang:nif_error(undef).
rename_nif(_From, _To, _Rights) -> erlang:nif_error(undef).
read_link_nif(_Names) -> erlang:nif_error(undef).
set_attr_nif(_Names, _Change, _Rights) -> erlang:nif_error(undef).
make_symlink_nif(_Names, _Text, _Rights) -> erlang:nif_error(undef).
make_link_nif(_Existing, _New, _Rights) -> erlang:nif_error(undef).
statfs_nif() -> erlang:nif_error(undef).

%% By names ------------------------------------------------------------------

%% erx_path's walk callback: the kind of each name passed, and how the walk ended.
-spec walk(names()) -> {[directory | link | other], ok | {error, posix()}}.
walk(Names) -> walk_nif(Names).

link_text(Names) -> read_link_nif(Names).

%% The node's #file_info{}, bare, as every provider's info call answers it.
-spec read_file_info(where()) -> #file_info{} | {error, posix()}.
read_file_info({target, Names, _Rights}) ->
    case info(info_nif(Names)) of
        {ok, Info} -> Info;
        Error -> Error
    end.

read_link({target, Names, _Rights}) -> read_link_nif(Names).

list_dir({target, Names, Rights}) ->
    with_open(Names, Rights, read, [directory], fun(Open) -> pages(Open, fun({Name, _, _, _}) -> Name end) end).

%% A directory, made with stock's mode less the umask, or with a native program's Mode.
make_dir(Where) -> make_dir(Where, 8#755).

make_dir({parent, Dir, Name, Rights}, Mode) -> make_dir_nif(Dir ++ [Name], Mode band 8#7777, Rights).

delete({parent, Dir, Name, Rights}) -> delete_nif(Dir ++ [Name], file, Rights).

del_dir({parent, Dir, Name, Rights}) -> delete_nif(Dir ++ [Name], directory, Rights).

%% A rename writes both directories, so it is rw only when both entries are.
rename({parent, FromDir, FromName, FromRights}, {parent, ToDir, ToName, ToRights}) ->
    rename_nif(FromDir ++ [FromName], ToDir ++ [ToName], both_rights(FromRights, ToRights)).

both_rights(rw, rw) -> rw;
both_rights(_, _) -> ro.

%% A symbolic link holding Target, the encoded path prim_file hands less the NUL its
%% encoding ends in, which the core would refuse as a NUL in the text.
make_symlink({parent, Dir, Name, Rights}, Target) ->
    Text = case Target of
               <<Bytes:(byte_size(Target) - 1)/binary, 0>> -> Bytes;
               _ -> Target
           end,
    make_symlink_nif(Dir ++ [Name], Text, Rights).

%% A hard link writes the existing node's link count and the new name's directory, so it
%% is rw only when both entries are.
make_link({target, Names, Rights}, {parent, Dir, Name, NewRights}) ->
    make_link_nif(Names, Dir ++ [Name], both_rights(Rights, NewRights)).

%% A chmod's, a truncate's or a utimens's Change, {mode, Mode}, {size, Size} or {times,
%% Atime, Mtime} (erx_file_remote:time_set()), on the node by its names with no open, so the
%% owner may change any mode, as chmod(2) lets the owner. The core answers eisdir for a
%% directory's size, as kern_truncate does, and eacces for a size without the owner's write bit.
set_attr({target, Names, Rights}, Change) ->
    maybe
        {ok, Set} ?= change_ns(Change),
        set_attr_nif(Names, Set, Rights)
    end.

%% Stock's write_file_info_1 in its order, the mode then the times, which prim_file has
%% worked out as POSIX seconds. /tmp keeps one owner, so an owner other than 0 is eperm.
write_file_info({target, _, _} = Where, #file_info{uid = Uid, gid = Gid, mode = Mode, atime = Atime, mtime = Mtime}) ->
    Steps = [{owner, Id} || Id <- [Uid, Gid], is_integer(Id)]
        ++ [{mode, Mode band 8#7777} || is_integer(Mode)]
        ++ [{times, seconds(Atime), seconds(Mtime)} || is_integer(Atime) orelse is_integer(Mtime)],
    steps(Where, Steps).

steps(_Where, []) -> ok;
steps(Where, [{owner, 0} | Steps]) -> steps(Where, Steps);
steps(_Where, [{owner, _} | _]) -> {error, eperm};
steps(Where, [Change | Steps]) ->
    case set_attr(Where, Change) of
        ok -> steps(Where, Steps);
        Error -> Error
    end.

seconds(Seconds) when is_integer(Seconds) -> {set, Seconds, 0};
seconds(_) -> omit.

%% The node Names lead to, for error step 5's comparison of a directory with the
%% working directory (prim_file:erx_identity/1): /tmp's tree and its inode number.
identity({target, Names, _Rights}) ->
    case info_nif(Names) of
        {ok, {_, _, _, _, _, _, _, Ino}} -> {core, tmp, Ino};
        Error -> Error
    end.

%% As chdir: a directory without its search bit is eacces. /tmp keeps one owner, so the
%% bit is the owner's, as the tree's own lookup reads it (erx_tmp_tree.c, searchable).
set_cwd({target, Names, _Rights}) ->
    case info_nif(Names) of
        {ok, {directory, Mode, _, _, _, _, _, _}} when Mode band 8#100 =/= 0 -> ok;
        {ok, {directory, _, _, _, _, _, _, _}} -> {error, eacces};
        {ok, _} -> {error, enotdir};
        Error -> Error
    end.

%% The size its fstat answers, no more, so a writer growing the file meanwhile cannot grow
%% the reader's heap past what /tmp's cap held at the open.
read_file({target, Names, Rights}) ->
    with_open(Names, Rights, read, [],
              fun(Open) ->
                      case fstat_nif(Open) of
                          {ok, {directory, _, _, _, _, _, _, _}} -> {error, eisdir};
                          {ok, {_, _, _, Size, _, _, _, _}} -> read_run(Open, 0, Size, []);
                          Error -> Error
                      end
              end).

%% /tmp's statfs, its cap and what it holds, as erx_file_remote:statfs/2 answers a grant's
%% less its `type`.
-spec statfs() -> {ok, #{atom() => non_neg_integer()}} | {error, posix()}.
statfs() -> statfs_nif().

%% Runs Act on an open of Names, which closes after it whatever Act answered.
with_open(Names, Rights, Access, Options, Act) ->
    case open_nif(Names, Access, Options, 0, Rights) of
        {ok, Open} ->
            try Act(Open) after close_nif(Open) end;
        Error ->
            Error
    end.

%% A directory's rows, "." and ".." left out, each as Entry makes it: a page at a time from
%% the cookie the last row gave, until an empty page, at most ?LISTING_MAX rows.
pages(Open, Entry) -> pages(Open, Entry, 0, 0, []).

pages(_Open, _Entry, _Cookie, Taken, _Pages) when Taken > ?LISTING_MAX ->
    {error, eio};
pages(Open, Entry, Cookie, Taken, Pages) ->
    case readdir_nif(Open, Cookie) of
        {ok, []} ->
            {ok, [Row || Page <- lists:reverse(Pages, []), Row <- Page]};
        {ok, Rows} ->
            {_, _, _, Next} = last(Rows),
            Page = [Entry(Row) || {Name, _, _, _} = Row <- Rows, Name =/= <<".">>, Name =/= <<"..">>],
            pages(Open, Entry, Next, Taken + length(Rows), [Page | Pages]);
        Error ->
            Error
    end.

%% Opening -------------------------------------------------------------------

%% prim_file:open/2's open, its Modes read as stock's are (erx_file_remote:open_mode/1): a
%% directory answers eisdir unless the modes name directory or skip_type_check, as stock's
%% efile_open answers.
-spec open(where(), list()) -> {ok, #file_descriptor{}} | {error, posix()}.
open(Where, Modes) ->
    Mode = erx_file_remote:open_mode(Modes),
    case opened(Where, Mode) of
        {ok, #file_descriptor{data = #{type := directory}} = Fd}
          when map_get(directory, Mode) =:= false, map_get(type_check, Mode) =:= true ->
            _ = close(Fd),
            {error, eisdir};
        Answer ->
            Answer
    end.

%% A native program's open, its flags read as erx_file_remote:flags_mode/2 reads them; a
%% directory opens, as open(2) opens one to read.
open_flags({target, _, _} = Where, Flags, none) ->
    opened(Where, erx_file_remote:flags_mode(Flags, none));
open_flags({parent, _, _, _} = Where, Flags, Mode) when is_integer(Mode) ->
    opened(Where, erx_file_remote:flags_mode(Flags, Mode)).

opened(Where, #{access := Access, flags := Flags, append := Append, mode := Mode} = Modes) ->
    {Names, Create, Rights} = case Where of
                                  {target, Target, R} -> {Target, [], R};
                                  {parent, Dir, Name, R} -> {Dir ++ [Name], [create || is_integer(Mode)], R}
                              end,
    Options = Create
        ++ [exclusive || Flags band ?ERX_P9_O_EXCL =/= 0]
        ++ [truncate || Flags band ?ERX_P9_O_TRUNC =/= 0]
        ++ [append || Append]
        ++ [directory || Flags band ?ERX_P9_O_DIRECTORY =/= 0],
    case open_nif(Names, Access, Options, made_mode(Mode), Rights) of
        {ok, Open} -> described(Open, Modes, type_of(fstat_nif(Open)));
        Error -> Error
    end.

%% The open's data: `reads` and `ahead` as erx_file_remote:open_mode/1 reads the modes, and
%% `unit`, the least a read for a line asks, for erx_file_remote's read buffer.
described(Open, #{append := Append, reads := Reads, ahead := Ahead}, {ok, Type}) ->
    {ok, #file_descriptor{module = ?MODULE,
                          data = #{open => Open, owner => self(), cells => atomics:new(2, []),
                                   append => Append, reads => Reads, type => Type,
                                   buffer => prim_buffer:new(), ahead => Ahead, unit => ?LINE_READ}}};
described(Open, _Modes, Error) ->
    _ = close_nif(Open),
    Error.

made_mode(Mode) when is_integer(Mode) -> Mode band 8#7777;
made_mode(_) -> 0.

type_of({ok, {directory, _, _, _, _, _, _, _}}) -> {ok, directory};
type_of({ok, _}) -> {ok, regular};
type_of(Error) -> Error.

opened_type(Fd) -> on_open(Fd, fun(#{type := Type}) -> Type end).

%% The entries of the directory Fd holds open, for a native program's listing
%% (prim_file:erx_dirents/1), as erx_erofs:dirents/2 answers them.
dirents(Fd) ->
    on_open(Fd, fun(#{open := Open}) ->
                        pages(Open, fun({Name, Kind, Ino, _}) ->
                                            {{erx_erofs:qid_type(Kind), 0, Ino}, erx_erofs:dirent_type(Kind), Name}
                                    end)
                end).

%% A native program's fsync, ftruncate, fchmod or futimens on its open
%% (prim_file:erx_open_call/2): /tmp keeps nothing to write back.
set_open(Fd, Change) -> emptied(Fd, fun(#{open := Open}) -> setattr(Open, Change) end).

setattr(Open, Change) ->
    maybe
        {ok, Set} ?= change_ns(Change),
        setattr_nif(Open, Set)
    end.

%% A Change as the NIFs take it, its times in nanoseconds.
change_ns({times, Atime, Mtime}) ->
    case {time_ns(Atime), time_ns(Mtime)} of
        {{error, _} = Error, _} -> Error;
        {_, {error, _} = Error} -> Error;
        {A, M} -> {ok, {times, A, M}}
    end;
change_ns(Change) ->
    {ok, Change}.

time_ns(omit) -> omit;
time_ns(now) -> now;
time_ns({set, Seconds, _}) when Seconds < 0 -> {error, einval};
time_ns({set, Seconds, Nanoseconds}) -> Seconds * 1000000000 + Nanoseconds.

%% An open file ---------------------------------------------------------------

%% The open's owner alone acts on it, and after close/1 every call answers einval, as
%% stock's file_handle_wrapper answers for a closed file, before it reaches the core.
on_open(#file_descriptor{module = ?MODULE, data = #{owner := Owner, cells := Cells} = File}, Act)
  when Owner =:= self() ->
    case atomics:get(Cells, ?CLOSED) of
        0 -> Act(File);
        _ -> {error, einval}
    end;
on_open(#file_descriptor{module = ?MODULE}, _Act) ->
    error(not_on_controlling_process).

%% A second close answers einval, as stock's does.
close(Fd) ->
    on_open(Fd, fun(#{open := Open, cells := Cells}) ->
                        case close_nif(Open) of
                            ok -> atomics:put(Cells, ?CLOSED, 1);
                            Error -> Error
                        end
                end).

%% From the read buffer first, as stock's read-ahead reads (erx_file_remote:read_buffered/3).
read(Fd, Size) when is_integer(Size), Size >= 0 ->
    on_open(Fd, fun(File) -> erx_file_remote:read_buffered(File, Size, reader(File)) end);
read(_, _) ->
    {error, badarg}.

reader(File) -> fun(Offset, Size) -> read_at(File, Offset, Size) end.

%% Size bytes from Offset, a step of the core at a time, short only at the end; eof there.
%% A pread of no bytes steps the core once, as stock's pread(2) does: ebadf on an open not
%% for reading, eisdir on a directory, else eof.
read_at(#{open := Open}, Offset, 0) ->
    case pread_nif(Open, Offset, 0) of
        {ok, <<>>} -> eof;
        Error -> Error
    end;
read_at(#{open := Open}, Offset, Size) ->
    case read_run(Open, Offset, Size, []) of
        {ok, <<>>} when Size > 0 -> eof;
        Answer -> Answer
    end.

read_run(_Open, _Offset, 0, Read) ->
    {ok, iolist_to_binary(lists:reverse(Read, []))};
read_run(Open, Offset, Size, Read) ->
    case pread_nif(Open, Offset, Size) of
        {ok, <<>>} -> {ok, iolist_to_binary(lists:reverse(Read, []))};
        {ok, Data} -> read_run(Open, Offset + byte_size(Data), Size - byte_size(Data), [Data | Read]);
        Error -> Error
    end.

pread(Fd, Offset, Size) when is_integer(Offset), is_integer(Size) ->
    on_open(Fd, fun(_) when Offset < 0; Size < 0 -> {error, einval};
                   (File) -> read_at(File, Offset, Size)
                end);
pread(_, _, _) ->
    {error, badarg}.

pread(Fd, Positions) ->
    on_open(Fd, fun(File) -> read_each(File, Positions, []) end).

read_each(_File, [], Results) ->
    {ok, lists:reverse(Results, [])};
read_each(File, [{Offset, Size} | Positions], Results)
  when is_integer(Offset), Offset >= 0, is_integer(Size), Size >= 0 ->
    case read_at(File, Offset, Size) of
        {ok, Data} -> read_each(File, Positions, [Data | Results]);
        eof -> read_each(File, Positions, [eof | Results]);
        Error -> Error
    end;
read_each(_, _, _) ->
    {error, badarg}.

read_line(Fd) ->
    on_open(Fd, fun(File) -> erx_file_remote:line_buffered(File, reader(File)) end).

%% Writes at the offset, or at the end when the open appends, and moves the offset past
%% where the core put the last byte: one step for a write the NIF moves whole, so an
%% append's place is the tree's and no other appender's write comes between.
write(Fd, IOData) ->
    emptied(Fd, fun(#{cells := Cells} = File) ->
                        maybe
                            {ok, Bytes} ?= bytes(IOData),
                            {ok, End} ?= write_run(File, atomics:get(Cells, ?OFFSET), Bytes),
                            atomics:put(Cells, ?OFFSET, End)
                        end
                end).

%% Bytes written from At a step at a time: {ok, End}, past the last byte as the core
%% placed it, At for no bytes.
write_run(_File, At, <<>>) ->
    {ok, At};
write_run(#{open := Open} = File, At, Bytes) ->
    case pwrite_nif(Open, At, Bytes) of
        {ok, {Written, Placed}} when Written > 0, Written =:= byte_size(Bytes) ->
            {ok, Placed + Written};
        {ok, {Written, Placed}} when Written > 0 ->
            write_run(File, Placed + Written, binary:part(Bytes, Written, byte_size(Bytes) - Written));
        {ok, _} -> {error, eio};
        Error -> Error
    end.

bytes(IOData) ->
    try {ok, iolist_to_binary(IOData)} catch error:badarg -> {error, badarg} end.

pwrite(Fd, Offset, IOData) when is_integer(Offset), Offset >= 0 ->
    emptied(Fd, fun(File) ->
                        maybe
                            {ok, Bytes} ?= bytes(IOData),
                            {ok, _} ?= write_run(File, Offset, Bytes),
                            ok
                        end
                end);
pwrite(_, _, _) ->
    {error, einval}.

%% Act on an open file once its read buffer is empty, as stock's position, write and
%% truncate empty theirs; the offset stays at the next byte the caller has not read.
emptied(Fd, Act) ->
    on_open(Fd, fun(#{buffer := Buffer} = File) ->
                        prim_buffer:wipe(Buffer),
                        Act(File)
                end).

pwrite(Fd, LocBytes) ->
    pwrite_each(Fd, LocBytes, 0).

pwrite_each(_Fd, [], _Done) ->
    ok;
pwrite_each(Fd, [{Offset, IOData} | LocBytes], Done) ->
    case pwrite(Fd, Offset, IOData) of
        ok -> pwrite_each(Fd, LocBytes, Done + 1);
        {error, Reason} -> {error, {Done, Reason}}
    end;
pwrite_each(_, _, _) ->
    {error, badarg}.

position(Fd, At) ->
    emptied(Fd, fun(File) -> moved(File, At) end).

moved(File, Mark) when Mark =:= bof; Mark =:= cur; Mark =:= eof ->
    moved(File, {Mark, 0});
moved(File, Offset) when is_integer(Offset) ->
    moved(File, {bof, Offset});
moved(#{cells := Cells} = File, {Mark, Offset})
  when is_integer(Offset), Offset >= -?ERX_OFF_MAX - 1, Offset =< ?ERX_OFF_MAX ->
    maybe
        {ok, Base} ?= base(File, Mark),
        {ok, To} ?= erx_file_remote:seek_to(Base, Offset),
        atomics:put(Cells, ?OFFSET, To),
        {ok, To}
    end;
moved(_, _) ->
    {error, badarg}.

base(_, bof) -> {ok, 0};
base(#{cells := Cells}, cur) -> {ok, atomics:get(Cells, ?OFFSET)};
base(#{open := Open}, eof) ->
    case fstat_nif(Open) of
        {ok, {_, _, _, Size, _, _, _, _}} -> {ok, Size};
        Error -> Error
    end;
base(_, _) -> {error, badarg}.

truncate(Fd) ->
    emptied(Fd, fun(#{open := Open, cells := Cells}) -> setattr_nif(Open, {size, atomics:get(Cells, ?OFFSET)}) end).

sync(Fd) -> on_open(Fd, fun(_) -> ok end).

datasync(Fd) -> sync(Fd).

%% As stock's: einval on a closed open, then erx_file_remote's rule of the arguments.
advise(Fd, Offset, Length, Advice) -> on_open(Fd, fun(_) -> erx_file_remote:advised(Offset, Length, Advice) end).

allocate(Fd, _Offset, _Length) -> on_open(Fd, fun(_) -> {error, enotsup} end).

%% file:copy/3 between two of this module's opens lands here, as between two of
%% prim_file's it lands in prim_file:copy/3, and copies as that does: through
%% the opens, a read and a write per chunk, in the caller's process.
copy(#file_descriptor{module = ?MODULE} = Source, #file_descriptor{module = ?MODULE} = Dest, Length)
  when is_integer(Length), Length >= 0; is_atom(Length) ->
    file:copy_opened(Source, Dest, Length).

sendfile(_Fd, _Socket, _Offset, _Bytes, _ChunkSize, _Headers, _Trailers, _Flags) ->
    {error, enotsup}.

%% As stock's, by the one decoder of a pointer block (erx_file_remote:pointer_block/3).
ipread_s32bu_p32bu(Fd, Offset, MaxSize) ->
    erx_file_remote:pointer_block(fun(At, Count) -> pread(Fd, At, Count) end, Offset, MaxSize).

read_handle_info(Fd, Options) ->
    try
        on_open(Fd, fun(#{open := Open}) ->
                            case {time_type(Options), info(fstat_nif(Open))} of
                                {badarg, _} -> {error, badarg};
                                {_, {error, _} = Error} -> Error;
                                {Type, {ok, Info}} -> {ok, times(Info, Type)}
                            end
                    end)
    catch
        error:_ -> {error, badarg}
    end.

time_type([{time, Type} | _]) when Type =:= posix; Type =:= universal; Type =:= local -> Type;
time_type([{time, _} | _]) -> badarg;
time_type([_ | Options]) -> time_type(Options);
time_type(_) -> local.

times(Info, posix) ->
    Info;
times(#file_info{atime = ATime, mtime = MTime, ctime = CTime} = Info, Type) ->
    Info#file_info{atime = datetime(ATime, Type), mtime = datetime(MTime, Type), ctime = datetime(CTime, Type)}.

datetime(Seconds, universal) -> erlang:posixtime_to_universaltime(Seconds);
datetime(Seconds, local) -> erlang:universaltime_to_localtime(erlang:posixtime_to_universaltime(Seconds)).

%% A node's attributes as a #file_info{}, its times in POSIX seconds: /tmp's one owner, 0,
%% the domain's one user, whose access is the owner's bits, as stock's check_access reads
%% them for a file the user owns and as the tree checks them; a link's own record's is
%% undefined, which prim_file fills from the file it leads to.
info({ok, {Kind, Mode, Links, Size, Atime, Mtime, Ctime, Ino}}) ->
    {ok, #file_info{size = Size, type = Kind, access = erx_file_remote:access(Kind, Mode),
                    atime = Atime div 1000000000, mtime = Mtime div 1000000000, ctime = Ctime div 1000000000,
                    mode = (Mode band 8#7777) bor type_bits(Kind), links = Links, major_device = 0, minor_device = 0,
                    inode = Ino, uid = 0, gid = 0}};
info({error, _} = Error) ->
    Error.

type_bits(directory) -> ?ERX_P9_S_IFDIR;
type_bits(symlink) -> ?ERX_P9_S_IFLNK;
type_bits(regular) -> ?ERX_P9_S_IFREG.

last([Row]) -> Row;
last([_ | Rows]) -> last(Rows).
