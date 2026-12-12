%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_file_description).
-moduledoc """
An open-file description of a native program's file
(docs/design-programs.md, "Descriptors and files"): a session process
that opens one file for a program's handler and owns it, the file's
offset and status flags with it, and serves the reads, writes, seeks,
getattrs, fsyncs, ftruncates, fchmods and clunks of the handlers whose
programs hold an open of it one at a time, in the order sent, so a seek's
reading of the offset and its move are one step, as FreeBSD's
foffset_lock makes them, and every open on it shares the offset.

It counts the opens that name it, by the handler that holds each: the
opening handler's first, and one more for each share/2, which a spawn
makes for the child's handler when it hands an open on. A clunk ends one
open of the handler that sent it; the last open's clunk closes the file
and answers the close's result, any other answers `ok`.

The open resolves the program's path over the program's narrowed
namespace from its working directory, with 9P2000.L's open flags and
create mode as the program gave them (prim_file:erx_open_at/6). Every
answer goes to the handler as a message naming the request's reply slot:
`{erx_file_opened, Slot, {ok, Description, Kind} | {error, Errno}}` for the
open, Kind what it reached, `file` or `{dir, Place}`; or, for an open that
lands on a `core` entry and is no directory's, `{handed, Point, Below, Flags,
Mode}`, which opened nothing and which the handler hands to the core as the
program's own open through the program's port (erx_program:open_core/5), and
the description ends; and `{erx_file_done, Slot, Answer}`, to the handler that asked, for a read (`{ok, Bytes}`,
`eof` or `{error, Errno}`), a write (`ok` or `{error, Errno}`), each
also at an offset of its own (pread and pwrite), which moves none, a
seek (`{ok, Offset}` or `{error, Errno}`), a getattr (`{ok, #file_info{}}`
with posix times, or `{error, Errno}`), an fsync, an ftruncate, an fchmod or a futimens
(`ok` or `{error, Errno}`, prim_file:erx_open_call/2), a readdir (`{ok,
Bytes}` of packed entries, `eof` at the directory's end, or `{error,
Errno}`) and the clunk (`ok` or `{error, Errno}`), after the last of which
the description ends. A directory of the empty root, which has no
provider, is served here: its position is the description's, and its
listing is only the mount points below it.

A path call (mkdir, unlinkat, renameat, stat, access, chmod, truncate, utimens or readlink)
holds no file: a path call's process (path_caller/0) runs each path call
the handler gives it (path_call/5) over the program's namespace from its
working directory (prim_file:erx_call_at/3), one at a time, and answers
`{erx_path_done, Caller, Slot, Answer}` (`ok`, a stat's `{ok, #file_info{}}`
with posix times, or `{error, Errno}`), so the handler goes on serving the
program's other slots while the server answers. It holds nothing between
calls, each call ending the fids it walked, and serves path calls until
path_caller_end/1 or the handler's end.
A path call that lands wholly on the core, which waits on no server, the
handler runs itself instead (core_path_call/3).

The opening handler starts it linked, and a share links it with the
handler it counts, so a crash of the description, a fault of the session's
own code, ends each such handler and with it its program. The
description traps exits, so a handler's end, however it comes, ends
every open it held, and the last open's end closes the file.
""".

-export([table/0, open/6, share/2, read/3, write/3, pread/4, pwrite/4, seek/4, getattr/2, open_call/3,
         readdir/3, clunk/2,
         core_path_call/3, path_caller/0, path_call/5, path_caller_end/1]).
-export_type([path_call/0, open_call/0]).

-type path_call() :: {mkdir, binary(), 0..8#7777} | {unlinkat, binary(), non_neg_integer()}
                   | {renameat, binary(), erx_path:place(), binary()} | {readlink, binary()}
                   | {stat, binary(), follow | nofollow}
                   | {access, binary(), 0..7, follow | nofollow}
                   | {chmod, binary(), 0..8#7777, follow | nofollow}
                   | {truncate, binary(), non_neg_integer()} | {chdir, binary()}
                   | {utimens, binary(), erx_file_remote:time_set(), erx_file_remote:time_set(),
                      follow | nofollow}.
-type open_call() :: fsync | {ftruncate, non_neg_integer()} | {fchmod, 0..8#7777}
                   | {futimens, erx_file_remote:time_set(), erx_file_remote:time_set()}.

-include("generated/erx_abi.hrl").
-include_lib("kernel/include/file.hrl").

%% How long a page waits for the stats of the mount points it lists
%% (docs/design-programs.md, "Listing a directory").
-define(MOUNT_STAT_MS, 1000).
%% The most entries a release or image directory's listing keeps, the most a
%% tuple holds (MAX_ARITYVAL); a larger one, which only an image can hold, lists
%% as eio rather than ending the description.
-define(LISTING_MAX, 16#ffffff).

-doc """
The namespace a starter hands its program, before any narrowing: the
runtime's mounts as they stand now (prim_file:erx_mounts/0). A facet's
mount names the facet, never a pid, so each open reaches the grant the
facet registry holds then, less every display's facet
(erx_facets:program_table/1), joined with the session's export
(erx_prog_handler_core:joined/3).
""".
-spec table() -> erx_path:table().
table() ->
    prim_file:erx_mounts().

-doc """
Starts a description that opens `Path` for the calling handler, with the
open's reply slot `Slot`, the program's `Flags` and `Mode` (`none` for an
`lopen`), over `Table` from `Cwd`; its answer follows as a message.
`Table` is the program's table as the handler resolved it for this open,
each facet's grant in place and no display's facet
(erx_facets:program_table/1), joined with the session's export
(erx_prog_handler_core:joined/3).
""".
-spec open(non_neg_integer(), binary(), non_neg_integer(), none | non_neg_integer(),
           erx_path:table(), erx_path:place()) -> pid().
open(Slot, Path, Flags, Mode, Table, Cwd) ->
    Handler = self(),
    spawn_link(fun() -> init(Handler, Slot, Path, Flags, Mode, Table, Cwd) end).

-doc """
Counts one more open of the description, held by `Handler`, and links
it with `Handler`. A holder sends it before any clunk of its own open, so
the description counts the new open before that open can be its last; the
handler it names sends its first request after the share, which on one
node, where a send is in the receiver's queue when it returns, the
description takes after the share.
""".
-spec share(pid(), pid()) -> ok.
share(Description, Handler) ->
    Description ! {share, Handler},
    ok.

-doc "Reads at most `Count` bytes at the description's offset, for reply slot `Slot`.".
-spec read(pid(), non_neg_integer(), pos_integer()) -> ok.
read(Description, Slot, Count) ->
    Description ! {request, self(), Slot, {read, Count}},
    ok.

-doc "Writes `Bytes` at the description's offset, for reply slot `Slot`.".
-spec write(pid(), non_neg_integer(), binary()) -> ok.
write(Description, Slot, Bytes) ->
    Description ! {request, self(), Slot, {write, Bytes}},
    ok.

-doc "Reads at most `Count` bytes at `Offset`, leaving the description's offset, for reply slot `Slot`.".
-spec pread(pid(), non_neg_integer(), non_neg_integer(), pos_integer()) -> ok.
pread(Description, Slot, Offset, Count) ->
    Description ! {request, self(), Slot, {pread, Offset, Count}},
    ok.

-doc "Writes `Bytes` at `Offset`, leaving the description's offset, for reply slot `Slot`.".
-spec pwrite(pid(), non_neg_integer(), non_neg_integer(), binary()) -> ok.
pwrite(Description, Slot, Offset, Bytes) ->
    Description ! {request, self(), Slot, {pwrite, Offset, Bytes}},
    ok.

-doc """
Moves the description's offset by `Offset` from the file's start, the
offset or the file's end (`Whence` `bof`, `cur` or `eof`), as FreeBSD's
lseek moves a regular file's (file:position/2, whose backends follow
erx_file_remote:seek_to/2), for
reply slot `Slot`; a refused move leaves the offset where it was.
""".
-spec seek(pid(), non_neg_integer(), integer(), bof | cur | eof) -> ok.
seek(Description, Slot, Offset, Whence) ->
    Description ! {request, self(), Slot, {seek, Offset, Whence}},
    ok.

-doc "The file's attributes, its times in whole POSIX seconds, answered as `Slot`: a reply slot, or
`{record, Tag}` for a record a program's file gate carried.".
-spec getattr(pid(), non_neg_integer() | {record, {non_neg_integer(), non_neg_integer()}}) -> ok.
getattr(Description, Slot) ->
    Description ! {request, self(), Slot, getattr},
    ok.

-doc "An fsync, ftruncate, fchmod or futimens of the file (prim_file:erx_open_call/2), for reply slot `Slot`.".
-spec open_call(pid(), non_neg_integer(), open_call()) -> ok.
open_call(Description, Slot, Op) ->
    Description ! {request, self(), Slot, {open_call, Op}},
    ok.

-doc """
A page of the directory's listing at the description's position, at most
`Count` bytes of 9P2000.L's packed entries, the provider's and then the
mount points below the directory, for reply slot `Slot` (erx_prog_listing).
""".
-spec readdir(pid(), non_neg_integer(), pos_integer()) -> ok.
readdir(Description, Slot, Count) ->
    Description ! {request, self(), Slot, {readdir, Count}},
    ok.

-doc "Closes the file once the requests sent before are answered, for reply slot `Slot`.".
-spec clunk(pid(), non_neg_integer()) -> ok.
clunk(Description, Slot) ->
    Description ! {request, self(), Slot, clunk},
    ok.

-doc """
Runs `Call` in the calling process over `Table` from `Cwd` if it lands wholly
on the core, or answers `elsewhere`, having changed nothing
(prim_file:erx_core_call_at/3).
""".
-spec core_path_call(path_call(), erx_path:table(), erx_path:place()) ->
          ok | {ok, term()} | {cwd, binary()} | {error, atom()} | elsewhere.
core_path_call(Call, Table, Cwd) ->
    prim_file:erx_core_call_at(Call, Table, Cwd).

-doc """
Starts a path call's process for the calling handler, linked to it, which
runs the path calls path_call/5 gives it, one at a time, until
path_caller_end/1 ends it.
""".
-spec path_caller() -> pid().
path_caller() ->
    Handler = self(),
    spawn_link(fun() -> path_calls(Handler) end).

-doc """
Runs `Call` in `Caller`, a path call's process of the calling handler, over
`Table` from `Cwd`, for reply slot `Slot`; its answer follows as
`{erx_path_done, Caller, Slot, Answer}`.
""".
-spec path_call(pid(), non_neg_integer(), path_call(), erx_path:table(), erx_path:place()) -> ok.
path_call(Caller, Slot, Call, Table, Cwd) ->
    Caller ! {path_call, Slot, Call, Table, Cwd},
    ok.

-doc "Ends `Caller`, a path call's process of the calling handler that waits on no call.".
-spec path_caller_end(pid()) -> ok.
path_caller_end(Caller) ->
    unlink(Caller),
    exit(Caller, shutdown),
    ok.

%% Between calls anything but the next call is dropped: a server handed this
%% process as a fid's owner may send it anything, which must not pile up for
%% the program's life.
path_calls(Handler) ->
    receive
        {path_call, Slot, Call, Table, Cwd} ->
            Handler ! {erx_path_done, self(), Slot, prim_file:erx_call_at(Call, Table, Cwd)},
            path_calls(Handler);
        _Other ->
            path_calls(Handler)
    end.

init(Handler, Slot, Path, Flags, Mode, Table, Cwd) ->
    process_flag(trap_exit, true),
    case prim_file:erx_open_at(Path, Flags, Mode, Table, Cwd, handed) of
        {handed, Point, Below} ->
            Handler ! {erx_file_opened, Slot, {handed, Point, Below, Flags, Mode}};
        {ok, empty_root, Kind, Below} ->
            Handler ! {erx_file_opened, Slot, {ok, self(), Kind}},
            serve({empty_root, 0}, {Table, Below, unread}, #{Handler => 1});
        {ok, File, Kind, Below} ->
            Handler ! {erx_file_opened, Slot, {ok, self(), Kind}},
            serve(File, {Table, Below, unread}, #{Handler => 1});
        {error, Errno} ->
            Handler ! {erx_file_opened, Slot, {error, Errno}}
    end.

%% Opens counts each holder's opens, every count at least 1. Dir is the
%% program's table, the opened directory's place with the mount points below
%% it, which a listing gives after its provider's entries, and a release or
%% image directory's entries as a tuple once a listing has read them, `unread`
%% before: neither changes, so one read serves every page of the open, and
%% the open holds the entries until its last close.
serve(File, Dir, Opens) ->
    receive
        {request, From, Slot, clunk} ->
            clunked(File, Dir, Opens, From, Slot);
        {request, From, Slot, Request} ->
            {Answer, Moved, Listed} = answer(Request, File, Dir),
            From ! {erx_file_done, Slot, Answer},
            serve(Moved, Listed, Opens);
        {share, Handler} ->
            link(Handler),
            serve(File, Dir, maps:update_with(Handler, fun(N) -> N + 1 end, 1, Opens));
        {'EXIT', Handler, _} ->
            left(File, Dir, maps:remove(Handler, Opens))
    end.

%% Answers Request from the listing, the empty root's own answers or the
%% file's, and returns the file, its position moved by a readdir or by a
%% seek of the empty root's, and Dir, with the entries a listing read.
answer({readdir, Count}, File, Dir) ->
    listing(File, Dir, Count);
answer(Request, {empty_root, _} = File, Dir) ->
    {Answer, Moved} = empty_root(Request, File),
    {Answer, Moved, Dir};
answer(Request, File, Dir) ->
    {served(Request, File), File, Dir}.

served({read, Count}, File) -> file:read(File, Count);
served({write, Bytes}, File) -> file:write(File, Bytes);
served({pread, Offset, Count}, File) -> file:pread(File, Offset, Count);
served({pwrite, Offset, Bytes}, File) -> file:pwrite(File, Offset, Bytes);
served({seek, Offset, Whence}, File) -> file:position(File, {Whence, Offset});
served(getattr, File) -> file:read_file_info(File, [{time, posix}]);
served({open_call, Op}, File) -> prim_file:erx_open_call(File, Op).

%% One open of From ends, and with From's last its link, so a later fault of
%% the description ends no handler that holds nothing; the last open's clunk
%% closes the file and answers the close. A clunk from a handler that holds
%% no open is ebadf and changes nothing.
clunked(File, Dir, Opens, From, Slot) ->
    case Opens of
        #{From := 1} ->
            unlink(From),
            closed(File, Dir, maps:remove(From, Opens), From, Slot);
        #{From := N} ->
            closed(File, Dir, Opens#{From := N - 1}, From, Slot);
        #{} ->
            From ! {erx_file_done, Slot, {error, ebadf}},
            serve(File, Dir, Opens)
    end.

closed(File, _Dir, Left, From, Slot) when map_size(Left) =:= 0 ->
    From ! {erx_file_done, Slot, close(File)};
closed(File, Dir, Left, From, Slot) ->
    From ! {erx_file_done, Slot, ok},
    serve(File, Dir, Left).

%% A holder ended, and every open it held with it; the file closes with the last.
left(File, _Dir, Opens) when map_size(Opens) =:= 0 ->
    _ = close(File);
left(File, Dir, Opens) ->
    serve(File, Dir, Opens).

close({empty_root, _}) -> ok;
close(File) -> file:close(File).

%% A directory of the empty root, a read-only directory with no provider
%% (docs/design-files.md, "Resolving a path"): its position is the
%% description's own, a read is eisdir, a write ebadf, since it is opened only
%% to read, an fsync is ok, an ftruncate einval and an fchmod or a futimens erofs, as on a
%% read-only mount. Its attributes are a directory's, read-only, and no other.
empty_root({seek, Offset, Whence}, {empty_root, Position} = File) ->
    Base = case Whence of
               bof -> 0;
               cur -> Position;
               eof -> 0
           end,
    if
        Base + Offset < 0 -> {{error, einval}, File};
        Base + Offset > ?ERX_OFF_MAX -> {{error, eoverflow}, File};
        true -> {{ok, Base + Offset}, {empty_root, Base + Offset}}
    end;
empty_root(getattr, File) -> {{ok, #file_info{type = directory, access = read, mode = 8#40555}}, File};
empty_root({read, _}, File) -> {{error, eisdir}, File};
empty_root({pread, _, _}, File) -> {{error, eisdir}, File};
empty_root({write, _}, File) -> {{error, ebadf}, File};
empty_root({pwrite, _, _}, File) -> {{error, ebadf}, File};
empty_root({open_call, fsync}, File) -> {ok, File};
empty_root({open_call, {ftruncate, _}}, File) -> {{error, einval}, File};
empty_root({open_call, {fchmod, _}}, File) -> {{error, erofs}, File};
empty_root({open_call, {futimens, _, _}}, File) -> {{error, erofs}, File}.

%% A page of the directory's listing at the description's position, of at most
%% Count bytes, the file with its position moved to the page's last entry
%% (erx_prog_listing), and Dir with the entries the page read.
listing({empty_root, Position} = File, {_, {_, Below}, _} = Dir, Count) ->
    listed(erx_prog_listing:start(Position, Count, {false, Below}), File, Dir, Count, 1);
listing(File, {_, {_, Below}, _} = Dir, Count) ->
    {ok, Position} = file:position(File, cur),
    listed(erx_prog_listing:start(Position, Count, {true, Below}), File, Dir, Count, 1).

listed({ask, Offset}, File, {_, {_, Below}, _} = Dir, Count, Asked) ->
    case provider_page(File, Offset, Count, Dir) of
        {{ok, Entries}, Listed} ->
            listed(erx_prog_listing:provider_page(Entries, Asked, Count, Below), File, Listed, Count, Asked + 1);
        {{error, _} = Error, Listed} ->
            {Error, File, Listed}
    end;
listed({mounts, First, Names}, File, Dir, Count, Asked) ->
    listed(erx_prog_listing:mount_page(First, Count, mount_qids(Names, Dir)), File, Dir, Count, Asked);
listed({page, Bytes, Last}, {empty_root, _}, Dir, _Count, _Asked) ->
    {{ok, Bytes}, {empty_root, Last}, Dir};
listed({page, Bytes, Last}, File, Dir, _Count, _Asked) ->
    {ok, Last} = file:position(File, {bof, Last}),
    {{ok, Bytes}, File, Dir};
listed(eof, File, Dir, _Count, _Asked) ->
    {eof, File, Dir};
listed({error, _} = Error, File, Dir, _Count, _Asked) ->
    {Error, File, Dir}.

%% A provider's page from Offset, and Dir: a grant's server answers a readdir,
%% and the release's or an image's directory, read whole at the open's first
%% page and kept in Dir, is paged as a server would.
provider_page(#file_descriptor{module = erx_file_remote} = File, Offset, Count, Dir) ->
    {erx_file_remote:readdir(File, Offset, Count), Dir};
provider_page(File, Offset, Count, {Table, Below, unread} = Dir) ->
    case prim_file:erx_dirents(File) of
        {ok, Entries} when length(Entries) > ?LISTING_MAX -> {{error, eio}, Dir};
        {ok, Entries} -> provider_page(File, Offset, Count, {Table, Below, list_to_tuple(Entries)});
        {error, _} = Error -> {Error, Dir}
    end;
provider_page(_File, Offset, Count, {_, _, Entries} = Dir) ->
    {{ok, erx_prog_listing:local_page(Entries, Offset, Count)}, Dir}.

%% Each of Names, mount points below the directory, with the qid a stat of it
%% over the program's table answers: its inode as the path, the st_ino a
%% program's stat gives, or 0 where the stat answers none, fails, or has not
%% answered MOUNT_STAT_MS after the page asked. The stats run at once, each in a
%% process of its own, so a server that never answers delays the page by the
%% deadline alone, and a stat still running then is ended.
mount_qids(Names, {Table, {Place, _}, _}) ->
    Deadline = erlang:monotonic_time(millisecond) + ?MOUNT_STAT_MS,
    Stats = [{Name, stat_runner(path(Place ++ [Name]), Table)} || Name <- Names],
    [{Name, {?ERX_P9_QTDIR, 0, stat_inode(Stat, Deadline)}} || {Name, Stat} <- Stats].

%% A monitored process that ends with the stat of Path over Table as its reason.
stat_runner(Path, Table) ->
    spawn_monitor(fun() -> exit({stat, prim_file:erx_call_at({stat, Path, follow}, Table, [])}) end).

stat_inode({Pid, Monitor}, Deadline) ->
    receive
        {'DOWN', Monitor, process, Pid, {stat, {ok, #file_info{inode = Inode}}}} when is_integer(Inode) -> Inode;
        {'DOWN', Monitor, process, Pid, _} -> 0
    after max(Deadline - erlang:monotonic_time(millisecond), 0) ->
        exit(Pid, kill),
        erlang:demonitor(Monitor, [flush]),
        0
    end.

path(Names) -> iolist_to_binary([[<<"/">>, Name] || Name <- Names]).
