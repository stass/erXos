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
create mode as the program gave them (prim_file:erx_open_at/5). Every
answer goes to the handler as a message naming the request's reply slot:
`{erx_file_opened, Slot, {ok, Description} | {error, Errno}}` for the
open, and `{erx_file_done, Slot, Answer}`, to the handler that asked, for a read (`{ok, Bytes}`,
`eof` or `{error, Errno}`), a write (`ok` or `{error, Errno}`), each
also at an offset of its own (pread and pwrite), which moves none, a
seek (`{ok, Offset}` or `{error, Errno}`), a getattr (`{ok, #file_info{}}`
with posix times, or `{error, Errno}`), an fsync, an ftruncate or an fchmod
(`ok` or `{error, Errno}`, prim_file:erx_open_call/2) and the clunk (`ok` or
`{error, Errno}`), after the last of which the description ends.

A path call (mkdir, unlinkat, renameat, stat, access, chmod or truncate)
holds no file: a process of the same kind runs it once over the program's namespace from its
working directory (prim_file:erx_call_at/3), answers
`{erx_file_done, Slot, Answer}` (`ok`, a stat's `{ok, #file_info{}}` with
posix times, or `{error, Errno}`) and ends, so the handler goes on serving
the program's other slots while the server answers.

The opening handler starts it linked, and a share links it with the
handler it counts, so a crash of the description, a fault of the session's
own code, ends each such handler and with it its program. The
description traps exits, so a handler's end, however it comes, ends
every open it held, and the last open's end closes the file.
""".

-export([table/0, open/6, share/2, read/3, write/3, pread/4, pwrite/4, seek/4, getattr/2, open_call/3, clunk/2,
         path_call/4]).
-export_type([path_call/0, open_call/0]).

-type path_call() :: {mkdir, binary(), 0..8#7777} | {unlinkat, binary(), non_neg_integer()}
                   | {renameat, binary(), binary()} | {stat, binary(), follow | nofollow}
                   | {access, binary(), 0..7, follow | nofollow}
                   | {chmod, binary(), 0..8#7777, follow | nofollow}
                   | {truncate, binary(), non_neg_integer()}.
-type open_call() :: fsync | {ftruncate, non_neg_integer()} | {fchmod, 0..8#7777}.

-include_lib("kernel/include/file.hrl").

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

-doc "The file's attributes, its times in whole POSIX seconds, for reply slot `Slot`.".
-spec getattr(pid(), non_neg_integer()) -> ok.
getattr(Description, Slot) ->
    Description ! {request, self(), Slot, getattr},
    ok.

-doc "An fsync, ftruncate or fchmod of the file (prim_file:erx_open_call/2), for reply slot `Slot`.".
-spec open_call(pid(), non_neg_integer(), open_call()) -> ok.
open_call(Description, Slot, Op) ->
    Description ! {request, self(), Slot, {open_call, Op}},
    ok.

-doc "Closes the file once the requests sent before are answered, for reply slot `Slot`.".
-spec clunk(pid(), non_neg_integer()) -> ok.
clunk(Description, Slot) ->
    Description ! {request, self(), Slot, clunk},
    ok.

-doc """
Runs `Call` for the calling handler over `Table` from `Cwd`, for reply slot
`Slot`; its answer follows as a message and the process ends.
""".
-spec path_call(non_neg_integer(), path_call(), erx_path:table(), erx_path:place()) -> pid().
path_call(Slot, Call, Table, Cwd) ->
    Handler = self(),
    spawn_link(fun() -> Handler ! {erx_file_done, Slot, prim_file:erx_call_at(Call, Table, Cwd)} end).

init(Handler, Slot, Path, Flags, Mode, Table, Cwd) ->
    process_flag(trap_exit, true),
    case prim_file:erx_open_at(Path, Flags, Mode, Table, Cwd) of
        {ok, File} ->
            Handler ! {erx_file_opened, Slot, {ok, self()}},
            serve(File, #{Handler => 1});
        {error, Errno} ->
            Handler ! {erx_file_opened, Slot, {error, Errno}}
    end.

%% Opens counts each holder's opens, every count at least 1.
serve(File, Opens) ->
    receive
        {request, From, Slot, clunk} ->
            clunked(File, Opens, From, Slot);
        {request, From, Slot, Request} ->
            From ! {erx_file_done, Slot, answer(File, Request)},
            serve(File, Opens);
        {share, Handler} ->
            link(Handler),
            serve(File, maps:update_with(Handler, fun(N) -> N + 1 end, 1, Opens));
        {'EXIT', Handler, _} ->
            left(File, maps:remove(Handler, Opens))
    end.

answer(File, {read, Count}) -> file:read(File, Count);
answer(File, {write, Bytes}) -> file:write(File, Bytes);
answer(File, {pread, Offset, Count}) -> file:pread(File, Offset, Count);
answer(File, {pwrite, Offset, Bytes}) -> file:pwrite(File, Offset, Bytes);
answer(File, {seek, Offset, Whence}) -> file:position(File, {Whence, Offset});
answer(File, getattr) -> file:read_file_info(File, [{time, posix}]);
answer(File, {open_call, Op}) -> prim_file:erx_open_call(File, Op).

%% One open of From ends, and with From's last its link, so a later fault of
%% the description ends no handler that holds nothing; the last open's clunk
%% closes the file and answers the close. A clunk from a handler that holds
%% no open is ebadf and changes nothing.
clunked(File, Opens, From, Slot) ->
    case Opens of
        #{From := 1} ->
            unlink(From),
            closed(File, maps:remove(From, Opens), From, Slot);
        #{From := N} ->
            closed(File, Opens#{From := N - 1}, From, Slot);
        #{} ->
            From ! {erx_file_done, Slot, {error, ebadf}},
            serve(File, Opens)
    end.

closed(File, Left, From, Slot) when map_size(Left) =:= 0 ->
    From ! {erx_file_done, Slot, file:close(File)};
closed(File, Left, From, Slot) ->
    From ! {erx_file_done, Slot, ok},
    serve(File, Left).

%% A holder ended, and every open it held with it; the file closes with the last.
left(File, Opens) when map_size(Opens) =:= 0 ->
    _ = file:close(File);
left(File, Opens) ->
    serve(File, Opens).
