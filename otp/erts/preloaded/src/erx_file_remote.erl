%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% prim_file's operations on a path below a tree's grant, as file records to the tree's
%% one owner (docs/design-file-requests.md, The file record and Crossings). erx_path
%% resolves the path in prim_file, and this module is its executor on a grant: it runs
%% an operation at the resolver's last action, which names the names to walk from the
%% grant's root, the entry's root names first: a target, {target, Names}, or a
%% directory and its last name, {parent, Names, Name}. The grant is {Owner, No, Rights}:
%% the owner's pid, the number it gave the grant, and the rights of the path's entry,
%% so a read-only bind of a writable grant arrives read-only, and an operation that
%% writes through it walks first and answers erofs, sending nothing that writes. This
%% module never reads a path's text.
%%
%% Each operation is one record on a place, the grant's root and at most file_names_max
%% names walked from it; a path of more names is reached a chunk at a time through opens
%% with no access, closed once the operation has its answer. The owner walks the names
%% and runs the operation in one step; when the walk meets a link short of its last
%% name, or a last link the operation follows, nothing runs and the reply says how many
%% names were walked, {walked, Field, Count, link, Qids}. The operation then answers {resume,
%% Which, Reply}, Which naming the operation's path the field walks (1 for place, 2 for
%% to) and Reply that path's walk as erx_path reads one, Count directories and the link;
%% prim_file calls that path's resumption with it, and the resolver reads the link and
%% goes on (docs/design-file-requests.md, One resolver). An open file is an open the
%% owner numbered; nothing else a record makes outlives its operation.
%%
%% A record to an owner of the caller's own domain goes to the owner bare, tagged with a
%% reference the caller makes, and its reply comes back bare; a record to an owner of
%% another domain goes through the domain's sender, erx_file_sender, which tags it with
%% an entry of its pools and answers ?ERX_FILE_MSG_ANSWER (Crossings). Each reply is held
%% to its record by the generated grammar, erx_file_grammar:decode_reply/2, on this
%% side: here for the own domain's, which its owner checked too, and by the sender for
%% another's. A reply of any other shape answers
%% eio and raises nothing in the caller, which may be the code server. An owner's end,
%% or the sender's, answers eio.
%%
%% The answers are stock prim_file's on a UNIX host whose path resolution is FreeBSD's,
%% by design-files.md's error steps, and the results have the shapes prim_file's NIF
%% returns for a local path (a #file_info{} with POSIX times, raw names), so prim_file
%% converts both alike.
%%
%% An open file is OTP's #file_descriptor{} with this module as its module, so file
%% dispatches its operations here. Its data holds the grant, the open's number, the
%% opening process, which alone may use it, and an atomics array holding the offset and
%% whether the file is closed. Each read or write is one record of at most 64 KiB, a
%% read's below the file's size sent in windows that wait once (reads/5), and a write's
%% reply sets the offset by the rule of design-files.md's Open files and offsets
%% (offset_after/4).
%%
%% The EROFS file mount's fids (open_fid/2, which erx_ns keeps and erx_verity reads
%% through exchange/2) still speak 9P2000.L's terms to the grant's process; that part is
%% at the end of this module.
%%
%% This module and the grammars are preloaded and call only BIFs and preloaded modules
%% (T6 of design-tmp.md), which test/host/erx_file_remote_test.rb checks with xref.
%%
%% A listing's entries for the mount points below a directory are its caller's to add
%% (erx_path:listing/3, erx_prog_listing).

-module(erx_file_remote).

%% erx_path's callbacks on a grant, and how prim_file reads a walk's reply.
-export([walk/2, link_text/2, passed/2]).
%% How a reply is read, for the fuzz target (test/erlang/erx_file_remote_fuzz.erl):
%% held to its record, and a stopped walk as the resolver's resumption.
-export([checked/2, resumed/2]).
%% Whether a file's mode has an execute bit: the file's half of the X_OK rule.
-export([executable/1, runs/2]).
-export([read_file_info/3, read_link/2, list_dir/2, write_file_info/3, set_attr/4, make_dir/2, make_dir/3,
         del_dir/2, delete/2, rename/3, make_link/3, make_symlink/3]).
-export([open/3, open_flags/4, read_file/2, set_cwd/2, identity/2, statfs/2, readdir/3]).
%% An open file's operations, which file dispatches to by its descriptor's module.
-export([close/1, read/2, read_line/1, pread/2, pread/3, write/2, pwrite/2, pwrite/3,
         position/2, truncate/1, set_open/2, sync/1, datasync/1, advise/4, allocate/3,
         read_handle_info/2, copy/3, sendfile/8, ipread_s32bu_p32bu/3]).
%% FreeBSD's seek rule, which every open file of erXos's own backends follows.
-export([seek_to/2]).
%% The EROFS file mount's 9P2000.L fids, and the exchange erx_ns and erx_verity send
%% them by; sent/2 for the fuzz target and the tests.
-export([open_fid/2, exchange/2, sent/2, refused/2, walk_reply/2]).
%% The EROFS file mount's image, an open erx_ns keeps and erx_verity reads.
-export([open_image/2, image/3, close_image/2]).
%% Records to a grant's owner and their answers: records/2 for a round; for a record
%% whose answer arrives among a process's other messages, put_record/2 to send it,
%% answered/2 to tell its answer from the rest and cancel/1 to cancel it, as erx_win's
%% reads of kbd and mouse and the host link's bridge's records are.
-export([records/2, put_record/2, answered/2, cancel/1]).

-include("file.hrl").
-include("generated/erx_abi.hrl").

-type grant() :: {Owner :: pid(), No :: pos_integer(), Rights :: erx_abi_enums:files_rights()}.
-export_type([grant/0, p9_grant/0, pending/0]).
%% A record sent and not yet answered: to an owner of the caller's own domain under the
%% record's tag, which the record as sent carries for its reply's check, or to the
%% domain's sender under the reference the sender answers by; each with a monitor of
%% the process it went to.
-opaque pending() :: {own, Owner :: pid(), Tag :: reference(), Monitor :: reference(), Record :: tuple()}
                   | {sender, Sender :: pid(), Ref :: reference(), Monitor :: reference()}.
%% The 9P2000.L grant of the EROFS file mount: where it is, its tree's owner and its
%% number among the owner's rows, with its tree and its rights.
-type p9_grant() :: {{pid(), pos_integer()}, Tree :: binary(), Rights :: erx_abi_enums:files_rights()}.
%% Where the resolver's last action lies on the grant, as names from the tree's root.
-type where() :: {target, [binary()]} | {parent, [binary()], Name :: binary()}.
%% erx_path's reply of a walk: the kind of each name passed, and how it ended.
-type reply() :: {[directory | link | other], ok | {error, posix()}}.
%% The walk of one of an operation's paths stopped at a link.
-type resume() :: {resume, 1 | 2, reply()}.
%% A path as prim_file encodes it for its NIF, NUL-terminated: a symbolic link's target.
-type path() :: binary().
-type posix() :: atom().
%% How a walk's last name must be for the operation to stand: anything (nofollow), not a
%% link, which the operation follows (follow), or a directory, a parent's (directory).
-type mode() :: follow | nofollow | directory.
-record(request_id, {alias :: reference(), request :: tuple(), monitor :: reference()}).

%% A record's tag as this module builds it: the sender sets its own, and a record to an
%% owner of the own domain takes a reference in its place (put_record/2).
-define(TAG, {work, 0, 0}).
%% A 9P reply at a request's alias: bare from a server of this domain, or in one
%% envelope from a server of another, whatever its domain.
-define(DOWN(Monitor), {'DOWN', Monitor, process, _, _}).
-define(BARE(Alias, Reply), {erx_9p, Alias, Reply}).
%% erx-seed: file-remote-envelope-alias
-define(ENVELOPED(Alias, Reply), {erx_origin, _, {erx_9p, Alias, Reply}}).

%% The domain's umask, which a host's kernel would take off stock's modes.
-define(UMASK, 8#022).
%% The mode bits a record's mode carries to an owner, FreeBSD's ALLPERMS: the set-id and
%% sticky bits and the three triplets, the range a program's chmod has.
-define(ALLPERMS, 8#7777).
%% The most entries a listing takes before it answers eio, so an owner that never ends a
%% listing cannot fill the caller's heap.
-define(LISTING_MAX, 1048576).
%% An open file's cells: its offset, and 1 once it is closed.
-define(OFFSET, 1).
-define(CLOSED, 2).
-define(CELLS, 2).
-define(U64_MAX, 16#ffffffffffffffff).
%% Stock prim_file's read-ahead for a bare read_ahead option.
-define(READ_AHEAD, 65536).
%% The most bytes one read answers, 4 KiB short of 2 GiB: a larger count reads short, as a
%% read may, and the caller reads on.
-define(READ_MAX, 16#7ffff000).
%% The most reads of one call in flight at once: a quarter of the file_records work
%% entries a domain holds at an owner, so a call leaves the rest to the domain's other
%% callers (design-files.md, Open files and offsets).
-define(READ_WINDOW, 4).
%% The most bytes one read, write or readdir record moves: the data slot's.
-define(UNIT, ?ERX_PROG_DATA_SLOT_BYTES).
%% What read_file asks for at a time of a file whose size is 0, as stock's NIF does.
-define(END_PIECE, 16384).
%% A directory entry's d_type for a directory and a link (FreeBSD's sys/dirent.h).
-define(DT_DIR, 4).
-define(DT_LNK, 10).

%% Reading -----------------------------------------------------------------

%% read_file_info (Follow true) and read_link_info: the #file_info{} of a getattr, its
%% times POSIX seconds, for prim_file to convert. A getattr answers for a last link
%% itself, so under Follow a link there is the resolver's to follow. A link's own record
%% carries no access, which prim_file takes from the file the link leads to, as stock's
%% access(2) follows links.
-spec read_file_info(grant(), where(), boolean()) -> #file_info{} | {error, posix()} | resume().
read_file_info(Grant, {target, Names}, Follow) ->
    case attr(Grant, Names, last_mode(not Follow)) of
        {ok, Attr} -> file_info(Grant, Attr);
        Other -> Other
    end.

%% The statfs of the tree a path reaches, its last link followed: the record's fields as
%% a map, `type` to `namelen`, of which `mount` prints the type (design-files.md,
%% Building, binding and mounting). It writes nothing, so a grant of any rights may ask it.
-spec statfs(grant(), where()) -> {ok, #{atom() => non_neg_integer()}} | {error, posix()} | resume().
statfs(Grant, {target, Names}) ->
    at(Grant, [Names], fun([Place]) -> one(Grant, {statfs, ?TAG, Place}) end).

%% A link's text. A path written with a trailing "/" reaches a directory, which is not a
%% link, and the owner answers einval, as readlink answers for any file not a link.
-spec read_link(grant(), where()) -> {ok, binary()} | {error, posix()} | resume().
read_link(Grant, {target, Names}) ->
    at(Grant, [Names], fun([Place]) -> one(Grant, {readlink, ?TAG, Place}) end).

%% The names of a directory's entries, "." and ".." left out, as raw names: the
%% directory opened to read, a page at a time, and closed.
-spec list_dir(grant(), where()) -> {ok, [binary()]} | {error, posix()} | resume().
list_dir(Grant, {target, Names}) ->
    at(Grant, [Names],
       fun([Place]) ->
               case one(Grant, {open, ?TAG, Place, read, [directory], 0}) of
                   {ok, N, _} ->
                       Listing = listing(Grant, N, 0, 0, []),
                       _ = one(Grant, {close, ?TAG, N}),
                       Listing;
                   Other ->
                       Other
               end
       end).

%% A native program's page of an open directory (design-programs.md, Listing a directory):
%% one readdir of its open from Offset, of at most Count bytes, the entries as the owner
%% gave them, each {Qid, Offset, Type, Name} with a qid made of its type and inode, which
%% its caller reads as untrusted. The open's own offset is its caller's to move.
-spec readdir(#file_descriptor{}, non_neg_integer(), pos_integer()) ->
          {ok, [{{byte(), non_neg_integer(), non_neg_integer()}, non_neg_integer(), byte(), binary()}]}
          | {error, posix()}.
readdir(Fd, Offset, Count) ->
    on_open(Fd, fun(#{grant := Grant, open := N}) ->
                        case one(Grant, {readdir, ?TAG, N, Offset, min(Count, ?UNIT)}) of
                            {ok, Entries} -> {ok, [{{qid_type(Type), 0, Ino}, Next, Type, Name}
                                                   || {Ino, Next, Type, Name} <- Entries]};
                            Error -> Error
                        end
                end).

qid_type(?DT_DIR) -> ?ERX_P9_QTDIR;
qid_type(?DT_LNK) -> ?ERX_P9_QTSYMLINK;
qid_type(_) -> 0.

%% A page at a time, each of a unit and from the offset the last entry of the one before
%% gave, until an empty page (design-files.md, Open files and offsets).
listing(_, _, _, Taken, _) when Taken > ?LISTING_MAX ->
    {error, eio};
listing(Grant, N, Offset, Taken, Pages) ->
    case one(Grant, {readdir, ?TAG, N, Offset, ?UNIT}) of
        {ok, []} ->
            {ok, [Name || Page <- lists:reverse(Pages, []), Name <- Page]};
        {ok, Entries} ->
            {_, Next, _, _} = last(Entries),
            Page = [Name || {_, _, _, Name} <- Entries, Name =/= <<".">>, Name =/= <<"..">>],
            listing(Grant, N, Next, Taken + length(Entries), [Page | Pages]);
        Error ->
            Error
    end.

%% Changing ----------------------------------------------------------------

%% Stock's write_file_info_1 in its order: the owner if either id is given, then the mode,
%% then the times, which prim_file has worked out as POSIX seconds. A failed step stops the
%% rest, except enotsup, which stock passes over. On a read-only entry the path is walked
%% first, so a link leads the resolver to the entry it reaches, and only a path that ends
%% on this entry answers erofs.
-spec write_file_info(grant(), where(), #file_info{}) -> ok | {error, posix()} | resume().
write_file_info(Grant, {target, Names}, Info) ->
    case {writable(Grant), set_attrs(Info)} of
        {_, {error, _} = Error} ->
            Error;
        {false, _} ->
            on_ok(ok_of(attr(Grant, Names, follow)), {error, erofs});
        {true, {ok, Steps}} ->
            case attr(Grant, Names, follow) of
                {ok, _} -> at(Grant, [Names], fun([Place]) -> set_each(Grant, Place, Steps) end);
                Other -> Other
            end
    end.

%% A native program's chmod or truncate of a path: Change, {mode, Mode} or {size, Size},
%% set on the file the walk reaches, its last link followed as Link says. The file is
%% looked at first, so a missing name is enoent, a size on a directory eisdir, as
%% FreeBSD's kern_truncate answers before it asks for write access, and only then is a
%% grant that takes no write erofs.
-spec set_attr(grant(), where(), follow | nofollow, change()) -> ok | {error, posix()} | resume().
set_attr(Grant, {target, Names}, Link, Change) ->
    case {attr(Grant, Names, Link), Change, writable(Grant)} of
        {{ok, #{mode := Mode}}, {size, _}, _} when Mode band ?ERX_P9_S_IFMT =:= ?ERX_P9_S_IFDIR ->
            {error, eisdir};
        {{ok, _}, _, false} -> {error, erofs};
        {{ok, _}, _, true} -> at(Grant, [Names], fun([Place]) -> set_on(Grant, Place, Change) end);
        {Other, _, _} -> Other
    end.

-type change() :: {mode, 0..8#7777} | {size, 0..?ERX_OFF_MAX}.

set_on(Grant, Place, {mode, Mode}) -> one(Grant, {setattr, ?TAG, Place, #{mode => Mode}});
set_on(Grant, Place, {size, Size}) -> one(Grant, {setattr, ?TAG, Place, #{size => Size}}).

set_each(_, _, []) ->
    ok;
set_each(Grant, Place, [Set | Steps]) ->
    case one(Grant, {setattr, ?TAG, Place, Set}) of
        ok -> set_each(Grant, Place, Steps);
        {error, enotsup} -> set_each(Grant, Place, Steps);
        Other -> Other
    end.

%% The setattr fields of each step a record asks for, or why it cannot be sent: a field
%% of the wrong type is badarg, as stock's NIF refuses it, and an id or time out of the
%% record's range einval.
set_attrs(#file_info{uid = Uid, gid = Gid, mode = Mode, atime = ATime, mtime = MTime}) ->
    Steps = [owner_attr(Uid, Gid), mode_attr(Mode), times_attr(ATime, MTime)],
    case [Why || {error, Why} <- Steps] of
        [] -> {ok, [Set || {set, Set} <- Steps]};
        [Why | _] -> {error, Why}
    end;
set_attrs(_) ->
    {error, badarg}.

%% An id of -1 or undefined is left as it is, as chown's -1 leaves it.
owner_attr(Uid, Gid) ->
    case {owner_id(uid, Uid), owner_id(gid, Gid)} of
        {{error, _} = Error, _} -> Error;
        {_, {error, _} = Error} -> Error;
        {#{} = U, #{} = G} when map_size(U) + map_size(G) =:= 0 -> none;
        {#{} = U, #{} = G} -> {set, maps:merge(U, G)}
    end.

owner_id(_, Id) when Id =:= undefined; Id =:= -1 -> #{};
owner_id(Field, Id) when is_integer(Id), Id >= 0, Id =< 16#fffffffe -> #{Field => Id};
owner_id(_, Id) when is_integer(Id) -> {error, einval};
owner_id(_, _) -> {error, badarg}.

%% Masked to ALLPERMS, as a program's chmod is: a record read back carries its type bits,
%% which are not a mode, and the sticky bit goes with the rest, as FreeBSD's chmod(2) takes it.
%% Dialyzer takes #file_info.mode's declared type as the only values the caller can pass,
%% but a caller's record holds any term there, which stock answers badarg as the last
%% clause does.
-dialyzer({no_match, mode_attr/1}).
mode_attr(undefined) ->
    none;
mode_attr(Mode) when is_integer(Mode) ->
    {set, #{mode => Mode band ?ALLPERMS}};
mode_attr(_) ->
    {error, badarg}.

times_attr(ATime, MTime) when is_integer(ATime), is_integer(MTime) ->
    case is_u64(ATime) andalso is_u64(MTime) of
        true -> {set, #{atime => {ATime, 0}, mtime => {MTime, 0}}};
        false -> {error, einval}
    end;
times_attr(_, _) ->
    {error, badarg}.

-spec make_dir(grant(), where()) -> ok | {error, posix()} | resume().
make_dir(Grant, Where) ->
    make_dir(Grant, Where, 8#777 band bnot ?UMASK).

%% A directory made with Mode, which a native program's mkdir gives less its umask.
-spec make_dir(grant(), where(), 0..8#7777) -> ok | {error, posix()} | resume().
make_dir(Grant, Where, Mode) ->
    made(Grant, Where, fun(Place, Name) -> {mkdir, ?TAG, Place, Name, Mode} end).

-spec make_symlink(grant(), where(), Target :: path()) -> ok | {error, posix()} | resume().
make_symlink(Grant, Where, EncodedTarget) ->
    case text(EncodedTarget) of
        Target when byte_size(Target) > ?ERX_P9_SYMLINK_MAX ->
            {error, enametoolong};
        Target ->
            made(Grant, Where, fun(Place, Name) -> {symlink, ?TAG, Place, Name, Target} end)
    end.

%% Makes the last name in its directory. On an entry that is not rw nothing that writes is
%% sent: the name is looked up, as FreeBSD's namei looks up CREATE's last name on a
%% read-only mount, so a name that exists answers eexist and a missing one erofs.
made(Grant, {parent, Dir, Name}, Make) ->
    case writable(Grant) of
        %% The made node's qid is the bridge's; a caller here needs only ok.
        true -> ok_of(at(Grant, [Dir], fun([Place]) -> one(Grant, Make(Place, Name)) end));
        false -> exists(looked_up(Grant, Dir, Name, nofollow))
    end.

%% A last name on an entry that is not rw: its attributes, or erofs when its directory,
%% which is one, holds no such name.
looked_up(Grant, Dir, Name, Mode) ->
    case attr(Grant, Dir ++ [Name], Mode) of
        {error, enoent} -> on_ok(ok_of(attr(Grant, Dir, directory)), {error, erofs});
        Other -> Other
    end.

exists({ok, _}) -> {error, eexist};
exists(Other) -> Other.

%% unlink and rmdir of the last name: the owner answers for a name of the wrong type,
%% and prim_file turns the answers by the error steps.
-spec delete(grant(), where()) -> ok | {error, posix()} | resume().
delete(Grant, {parent, Dir, Name}) ->
    if_writable(Grant, [Dir], fun([Place]) -> {unlink, ?TAG, Place, Name, false} end).

-spec del_dir(grant(), where()) -> ok | {error, posix()} | resume().
del_dir(Grant, {parent, Dir, Name}) ->
    if_writable(Grant, [Dir], fun([Place]) -> {unlink, ?TAG, Place, Name, true} end).

%% A rename between two parents on this grant.
-spec rename(grant(), where(), where()) -> ok | {error, posix()} | resume().
rename(Grant, {parent, FromDir, FromName}, {parent, ToDir, ToName}) ->
    if_writable(Grant, [FromDir, ToDir],
                fun([From, To]) -> {rename, ?TAG, From, FromName, To, ToName} end).

%% A hard link to the file the existing path reaches, its last link followed: a link
%% record acts on a last link itself, so the path is looked at first and a link there
%% is the resolver's to follow. On an entry that is not rw the new name is looked up as
%% made/3 looks it up.
-spec make_link(grant(), where(), where()) -> ok | {error, posix()} | resume().
make_link(Grant, {target, Names}, {parent, Dir, Name}) ->
    case {attr(Grant, Names, follow), writable(Grant)} of
        {{ok, _}, true} ->
            at(Grant, [Names, Dir], fun([Place, To]) -> one(Grant, {link, ?TAG, Place, To, Name}) end);
        {{ok, _}, false} ->
            case exists(looked_up(Grant, Dir, Name, nofollow)) of
                {resume, 1, Reply} -> {resume, 2, Reply};
                Answer -> Answer
            end;
        {Other, _} ->
            Other
    end.

%% Sends the record Act makes on the places the paths reach, on an entry that allows
%% writes. On any other each path is walked as a directory first, sending nothing that
%% writes, so a link among them leads the resolver to the entry it reaches and a missing
%% directory answers before erofs, as FreeBSD's lookup refuses the last name of DELETE
%% and RENAME on a read-only mount.
if_writable({_, _, rw} = Grant, Paths, Act) ->
    at(Grant, Paths, fun(Places) -> one(Grant, Act(Places)) end);
if_writable(Grant, Paths, _) ->
    on_ok(walked_dirs(Grant, Paths, 1), {error, erofs}).

walked_dirs(_, [], _) ->
    ok;
walked_dirs(Grant, [Dir | Dirs], Which) ->
    case attr(Grant, Dir, directory) of
        {ok, _} -> walked_dirs(Grant, Dirs, Which + 1);
        {resume, 1, Reply} -> {resume, Which, Reply};
        Other -> Other
    end.

writable({_, _, rw}) -> true;
writable({_, _, _}) -> false.

on_ok(ok, Then) -> Then;
on_ok(Other, _) -> Other.

ok_of({ok, _}) -> ok;
ok_of(Answer) -> Answer.

%% The attributes of the file at Names, its last name as Mode asks: as it is (nofollow),
%% not a link, which is the resolver's to follow (follow), or a directory (directory),
%% enotdir otherwise.
attr(Grant, Names, Mode) ->
    case at(Grant, [Names], fun([Place]) -> one(Grant, {getattr, ?TAG, Place}) end) of
        {ok, #{mode := Type}} when Mode =/= nofollow, Type band ?ERX_P9_S_IFMT =:= ?ERX_P9_S_IFLNK,
                                   Names =/= [] ->
            {resume, 1, {directories(length(Names) - 1) ++ [link], ok}};
        {ok, #{mode := Type}} when Mode =:= directory, Type band ?ERX_P9_S_IFMT =/= ?ERX_P9_S_IFDIR ->
            {error, enotdir};
        Answer ->
            Answer
    end.

%% Open files ----------------------------------------------------------------

%% Opens the file as stock's NIF opens one, with the flags for the modes, as one open
%% record. An open that writes may create the file;
%% a link at its last name is the resolver's to follow, unless the open is exclusive,
%% which answers eexist, as O_EXCL does. On an entry that is not rw the name is looked up
%% as FreeBSD's vn_open looks before it refuses: eexist for an exclusive open of any name
%% there, eisdir for a directory, and erofs for a file or a missing name. The descriptor
%% names this module, so file dispatches the open file's operations here.
-spec open(grant(), where(), list()) -> {ok, #file_descriptor{}} | {error, posix()} | resume().
open(Grant, {target, Names}, Modes) ->
    opened(Grant, Names, open_mode(Modes));
open(Grant, {parent, Dir, Name}, Modes) ->
    case open_mode(Modes) of
        #{directory := true} ->
            %% A directory is never opened to write: einval, before anything is walked.
            {error, einval};
        Open ->
            created(Grant, Dir, Name, Open)
    end.

%% A native program's open (design-programs.md, Descriptors and files), with 9P2000.L's
%% open Flags as the program gave them and, for a creating open, its file Mode, its umask
%% already applied. Mode none opens the target; a mode opens the parent as open/3 does
%% one that writes. An open that writes, with an access mode that writes or O_TRUNC, on
%% an entry that is not rw is erofs. Neither checks the file's type: a directory opened
%% to read opens, as open(2) opens one, and the owner refuses what its file cannot do;
%% but O_DIRECTORY opens nothing else (enotdir). Under O_NOFOLLOW a link at the last
%% name answers emlink, as FreeBSD's vn_open_vnode refuses one.
-spec open_flags(grant(), where(), non_neg_integer(), none | non_neg_integer()) ->
          {ok, #file_descriptor{}} | {error, posix()} | resume().
open_flags(Grant, {target, Names}, Flags, none) ->
    opened(Grant, Names, flags_mode(Flags, none));
open_flags(Grant, {parent, Dir, Name}, Flags, Mode)
  when is_integer(Mode), Flags band ?ERX_P9_O_DIRECTORY =:= 0 ->
    created(Grant, Dir, Name, flags_mode(Flags, Mode)).

%% How an open walks its last name: as it is (nofollow) when it must not follow a link
%% there, else through a link (follow).
last_mode(true) -> nofollow;
last_mode(false) -> follow.

%% What a program's flags ask, in open_mode/1's terms.
flags_mode(Flags, Mode) ->
    Access = case Flags band ?ERX_P9_O_ACCMODE of
                 0 -> read;
                 ?ERX_P9_O_WRONLY -> write;
                 ?ERX_P9_O_RDWR -> read_write
             end,
    #{access => Access, flags => Flags, append => Flags band ?ERX_P9_O_APPEND =/= 0,
      directory => Flags band ?ERX_P9_O_DIRECTORY =/= 0, type_check => false, ahead => 0, mode => Mode}.

%% What the modes ask, as stock's efile_translate_modelist and get_flags read them:
%% append and exclusive write, an open that neither reads nor writes reads, and only a
%% write without read or append truncates.
open_mode(Modes) ->
    Append = has(append, Modes),
    Writes = has(write, Modes) orelse Append orelse has(exclusive, Modes),
    Access = case {has(read, Modes) orelse not Writes, Writes} of
                 {true, false} -> read;
                 {false, true} -> write;
                 {true, true} -> read_write
             end,
    Flags = access_flag(Access)
        bor flag(Access =:= write andalso not Append, ?ERX_P9_O_TRUNC)
        bor flag(Append, ?ERX_P9_O_APPEND)
        bor flag(has(exclusive, Modes), ?ERX_P9_O_EXCL)
        bor flag(has(sync, Modes), ?ERX_P9_O_SYNC)
        bor flag(has(directory, Modes), ?ERX_P9_O_DIRECTORY),
    #{access => Access, flags => Flags, append => Append, directory => has(directory, Modes),
      type_check => not has(skip_type_check, Modes), ahead => ahead(Modes), mode => 8#666 band bnot ?UMASK}.

%% How far a read reads ahead, as stock's build_fd_data reads the modes: the last
%% read_ahead option, 64 KiB for a bare one, none without one. A size that is not a
%% count reads none ahead.
ahead(Modes) -> ahead(Modes, 0).

ahead([read_ahead | Modes], _) -> ahead(Modes, ?READ_AHEAD);
ahead([{read_ahead, Size} | Modes], _) when is_integer(Size), Size >= 0 -> ahead(Modes, Size);
ahead([{read_ahead, _} | Modes], _) -> ahead(Modes, 0);
ahead([_ | Modes], Size) -> ahead(Modes, Size);
ahead(_, Size) -> Size.

access_flag(read) -> 0;
access_flag(write) -> ?ERX_P9_O_WRONLY;
access_flag(read_write) -> ?ERX_P9_O_RDWR.

flag(true, Flag) -> Flag;
flag(false, _) -> 0.

%% Whether the mode list holds Mode, reading only its proper part, as the NIF reads it.
has(Mode, [Mode | _]) -> true;
has(Mode, [_ | Modes]) -> has(Mode, Modes);
has(_, _) -> false.

%% The record's access and open flags for 9P2000.L's open Flags.
record_access(read) -> read;
record_access(write) -> write;
record_access(read_write) -> rdwr.

record_flags(Flags) ->
    [Flag || {Flag, Bit} <- [{excl, ?ERX_P9_O_EXCL}, {trunc, ?ERX_P9_O_TRUNC}, {append, ?ERX_P9_O_APPEND},
                             {directory, ?ERX_P9_O_DIRECTORY}, {nofollow, ?ERX_P9_O_NOFOLLOW},
                             {sync, ?ERX_P9_O_SYNC}],
             Flags band Bit =/= 0].

%% An open that may create Name in Dir. A link at Name is followed unless the open is
%% exclusive or under O_NOFOLLOW, as FreeBSD's vn_open_cred walks it; otherwise it answers
%% eexist when exclusive and emlink under O_NOFOLLOW, as vn_open_cred and vn_open_vnode
%% refuse it. On a grant that is not rw nothing is created: an existing file answers as
%% FreeBSD's vn_open looks before it refuses (open/3).
created({_, _, rw} = Grant, Dir, Name, Open) ->
    opened(Grant, Dir ++ [Name], Open#{create => true});
created(Grant, Dir, Name, #{flags := Flags}) ->
    case {looked_up(Grant, Dir, Name, last_mode(unfollowing(Flags) =/= follow)), unfollowing(Flags)} of
        {{ok, _}, eexist} -> {error, eexist};
        {{ok, #{mode := Type}}, emlink} when Type band ?ERX_P9_S_IFMT =:= ?ERX_P9_S_IFLNK -> {error, emlink};
        {{ok, #{mode := Type}}, _} when Type band ?ERX_P9_S_IFMT =:= ?ERX_P9_S_IFDIR -> {error, eisdir};
        {{ok, _}, _} -> {error, erofs};
        {Other, _} -> Other
    end.

%% What an open that may create answers at a last link: follow it, or refuse it with
%% eexist when exclusive, which comes first, or emlink under O_NOFOLLOW.
unfollowing(Flags) when Flags band ?ERX_P9_O_EXCL =/= 0 -> eexist;
unfollowing(Flags) when Flags band ?ERX_P9_O_NOFOLLOW =/= 0 -> emlink;
unfollowing(_Flags) -> follow.

%% The open record at Names, alone: the type the eisdir check needs is the last qid of
%% its reply (described/3). A link the open stops at is the resolver's; one under
%% O_NOFOLLOW answers emlink, and one at the last name of an exclusive create eexist.
%% On an entry that is not rw an open that writes or truncates is erofs, before
%% anything is sent: the owner serves the grant's own rights, and a read-only view of
%% a writable grant is the entry's alone.
opened({_, _, Rights}, _Names, #{access := Access, flags := Flags})
  when Rights =/= rw, Access =/= read orelse Flags band ?ERX_P9_O_TRUNC =/= 0 ->
    {error, erofs};
opened(Grant, Names, #{access := Access, flags := Flags, mode := Mode} = Open) ->
    Create = case Open of
                 #{create := true} -> [create];
                 #{} -> []
             end,
    Answer = at(Grant, [Names],
                fun([Place]) ->
                        described(one(Grant, {open, ?TAG, Place, record_access(Access),
                                              Create ++ record_flags(Flags), file_mode(Mode)}),
                                  Grant, Open)
                end),
    case {Answer, unfollowing(Flags), Create} of
        {{resume, 1, {Kinds, ok}}, Refused, _} when length(Kinds) =:= length(Names), Refused =/= follow ->
            {error, Refused};
        {{error, eloop}, emlink, _} ->
            {error, emlink};
        _ ->
            Answer
    end.

file_mode(none) -> 0;
file_mode(Mode) -> Mode.

%% The descriptor of a file opened, else the open's answer. Opening a directory without
%% [directory] answers eisdir (error step 6), as stock's open answers, and the open is
%% closed; O_DIRECTORY on anything else the owner refuses enotdir. The file opened is the
%% last of the reply's qids, one for each name walked or the place's start for none, as
%% the grammar holds them.
described({ok, N, Qids}, Grant, #{directory := false, type_check := true} = Open) ->
    unless_directory(Grant, N, Qids, fun() -> descriptor(N, Grant, Open) end);
described({ok, N, _}, Grant, Open) ->
    descriptor(N, Grant, Open);
described(Other, _, _) ->
    Other.

%% Open N, whose reply listed Qids, closed and eisdir when the file it opened, the
%% last qid, is a directory; else what Opened answers. described/3 and image_opened/2
%% both refuse a directory so.
unless_directory(Grant, N, Qids, Opened) ->
    case qid_kind(last(Qids)) of
        directory ->
            _ = one(Grant, {close, ?TAG, N}),
            {error, eisdir};
        _ ->
            Opened()
    end.

descriptor(N, Grant, #{access := Access, append := Append, ahead := Ahead}) ->
    Cells = atomics:new(?CELLS, [{signed, false}]),
    {ok, #file_descriptor{module = ?MODULE,
                          data = #{grant => Grant, open => N, owner => self(), cells => Cells,
                                   access => Access, append => Append, unit => ?UNIT,
                                   ahead => Ahead, buffer => prim_buffer:new()}}}.

%% The open file's state, for its controlling process alone: any other process's call
%% raises, as stock's get_fd_data/1 raises. A closed file answers einval, as stock's does.
on_open(#file_descriptor{module = ?MODULE, data = #{owner := Owner, cells := Cells} = File}, Act) ->
    case {self(), atomics:get(Cells, ?CLOSED)} of
        {Owner, 0} -> Act(File);
        {Owner, _} -> {error, einval};
        _ -> error(not_on_controlling_process)
    end.

%% The open is closed once: a second close answers einval.
-spec close(#file_descriptor{}) -> ok | {error, posix()}.
close(Fd) ->
    on_open(Fd, fun(#{grant := Grant, open := OpenNo, cells := Cells}) ->
                        atomics:put(Cells, ?CLOSED, 1),
                        Reply = one(Grant, {close, ?TAG, OpenNo}),
                        Reply
                end).

%% Reading --------------------------------------------------------------------

%% The read buffer. The offset in the cells is the caller's: the next byte read/2 or
%% read_line/1 answers. The buffer holds the bytes from that offset on as an earlier read
%% fetched them, the bytes read ahead, so a read answers them however the file has
%% changed since, as stock's read-ahead does, and only the owning process, which alone
%% passes on_open, touches it. position/2, write/2, pwrite/2,3 and truncate/1 empty it,
%% as stock's do, and leave the offset where the caller's reads moved it, so no byte is
%% lost or answered twice.

%% Reads from the offset and moves it past what was read: what the buffer holds first,
%% then a read of the rest plus the read-ahead size, the excess kept,
%% as stock's read_1 reads.
-spec read(#file_descriptor{}, non_neg_integer()) -> {ok, binary()} | eof | {error, posix()}.
read(Fd, Size) when is_integer(Size), Size >= 0 ->
    on_open(Fd, fun(#{cells := Cells} = File) ->
                        Offset = atomics:get(Cells, ?OFFSET),
                        case buffered(File, Offset, Size) of
                            {ok, Data} = Read ->
                                on_ok(moved_past(Cells, Offset + byte_size(Data)), Read);
                            Other ->
                                Other
                        end
                end);
read(_, _) ->
    {error, badarg}.

%% A write-only file answers ebadf before the buffer is looked at, a read of no bytes
%% included, which read_at would not reach.
buffered(#{access := write}, _, _) ->
    {error, ebadf};
buffered(#{buffer := Buffer} = File, Offset, Size) ->
    case prim_buffer:size(Buffer) of
        Held when Held >= Size ->
            {ok, prim_buffer:read(Buffer, Size)};
        Held ->
            fetched(File, Offset + Held, Size - Held, prim_buffer:read(Buffer, Held))
    end.

%% Need bytes at Offset after the Head the buffer held. eof or an error after a Head
%% answers the Head, which the caller's offset then moves past.
fetched(#{buffer := Buffer, ahead := Ahead} = File, Offset, Need, Head) ->
    case read_at(File, Offset, Need + Ahead) of
        {ok, Data} when byte_size(Data) > Need ->
            {First, Rest} = split_binary(Data, Need),
            prim_buffer:write(Buffer, [Rest]),
            {ok, <<Head/binary, First/binary>>};
        {ok, Data} ->
            {ok, <<Head/binary, Data/binary>>};
        _ when Head =/= <<>> ->
            {ok, Head};
        Other ->
            Other
    end.

%% Act on an open file once its buffer is empty, which leaves the offset at the next byte
%% the caller has not read: for the calls that move the offset or change the file.
emptied(Fd, Act) ->
    on_open(Fd, fun(#{buffer := Buffer} = File) ->
                        prim_buffer:wipe(Buffer),
                        Act(File)
                end).

%% Up to Size bytes at Offset, in requests of at most a unit each (design-files.md, Open
%% files and offsets), until Size is read or a reply is shorter than its request, as at
%% the end of the file: so a read of a regular file answers every byte up to its end, as
%% stock's read(2) of one does, whatever the unit. eof when the file has none there. An
%% error after some bytes answers those bytes, as read(2) answers a short count, and the
%% next read meets it again. One call reads at most ?READ_MAX bytes. Through a file not opened for reading, ebadf, as stock
%% answers, sending nothing.
read_at(#{access := write}, _, _) ->
    {error, ebadf};
read_at(_, Offset, _) when Offset < 0; Offset > ?ERX_OFF_MAX ->
    {error, einval};
read_at(File, Offset, Size) ->
    read_below(File, Offset, Size, unknown).

%% read_at/3 where the bytes below End are known to lie in the file, as read_file knows
%% them from its getattr, or End is unknown.
read_below(File, Offset, Size, End) ->
    case reads(File, Offset, min(Size, ?READ_MAX), End, []) of
        {ok, <<>>} when Size > 0 -> eof;
        Read -> Read
    end.

%% The read's requests go in windows (design-files.md, Open files and offsets), each
%% window's reads sent together and their replies taken in order, as if each had waited
%% for the one before. A read of one unit or less is one request. A longer one whose End
%% is unknown sends a getattr with its first unit, and End is the file's size from then
%% on, so a file of size 0, as a stream file and a /proc file are, reads a unit at a
%% time. Parts holds the replies so far, newest first. A request whose offset would pass
%% 2^63 - 1 is not sent, and what was read is answered.
reads(_, Offset, Size, _, Parts) when Size =:= 0; Offset > ?ERX_OFF_MAX ->
    {ok, joined(Parts, [])};
reads(#{unit := Unit} = File, Offset, Size, unknown, Parts) when Size > Unit ->
    #{grant := Grant, open := OpenNo} = File,
    [Attr, Reply] = records(Grant, [{getattr, ?TAG, {open, OpenNo, []}}, {read, ?TAG, OpenNo, Offset, Unit}]),
    End = case Attr of
              {ok, #{size := FileSize}} when is_integer(FileSize) -> FileSize;
              _ -> 0
          end,
    answered([Unit], [Reply], 2, File, Offset, Size, End, Parts);
reads(#{grant := Grant, open := OpenNo, unit := Unit} = File, Offset, Size, End, Parts) ->
    Counts = window(Offset, Size, Unit, End),
    Replies = records(Grant, [{read, ?TAG, OpenNo, At, Count} || {At, Count} <- placed(Offset, Counts)]),
    answered(Counts, Replies, length(Counts), File, Offset, Size, End, Parts).

%% The counts of a window from Offset: one read of a unit or less when End is unknown;
%% else whole units while Size lasts, for the units that start below End and below
%% 2^63 - 1, at most ?READ_WINDOW of them, and at least one.
window(_, Size, _, unknown) ->
    [Size];
window(Offset, Size, Unit, End) ->
    Below = ceiling(min(End, ?ERX_OFF_MAX + 1) - Offset, Unit),
    counts(max(1, min(?READ_WINDOW, min(ceiling(Size, Unit), Below))), Size, Unit).

ceiling(Bytes, _) when Bytes =< 0 -> 0;
ceiling(Bytes, Unit) -> (Bytes + Unit - 1) div Unit.

counts(1, Size, Unit) -> [min(Size, Unit)];
counts(Units, Size, Unit) -> [Unit | counts(Units - 1, Size - Unit, Unit)].

placed(_, []) -> [];
placed(Offset, [Count | Counts]) -> [{Offset, Count} | placed(Offset + Count, Counts)].

%% The replies of an exchange of Sent requests, in order: a whole one reads on, a short
%% one ends the read with its bytes, and a reply longer than its request, which no server
%% of erXos sends, answers eio. An emfile among several requests is the grant's bound on
%% requests in flight, shared with the domain's other callers, refusing the read before
%% it ran: the read goes on from there a unit at a time, as it would have been sent alone.
%% Any other error ends the read with the bytes before it, or answers itself if there are
%% none.
answered([], [], _, File, Offset, Size, End, Parts) ->
    reads(File, Offset, Size, End, Parts);
answered([Count | Counts], [{ok, Data} | Replies], Sent, File, Offset, Size, End, Parts)
  when byte_size(Data) =:= Count ->
    answered(Counts, Replies, Sent, File, Offset + Count, Size - Count, End, [Data | Parts]);
answered([Count | _], [{ok, Data} | _], _, _, _, _, _, Parts) when byte_size(Data) < Count ->
    {ok, joined(Parts, [Data])};
answered(_, [{ok, _} | _], _, _, _, _, _, _) ->
    {error, eio};
answered(_, [{error, emfile} | _], Sent, File, Offset, Size, _, Parts) when Sent > 1 ->
    reads(File, Offset, Size, 0, Parts);
answered(_, [{error, _} = Error | _], _, _, _, _, _, []) ->
    Error;
answered(_, [{error, _} | _], _, _, _, _, _, Parts) ->
    {ok, joined(Parts, [])}.

joined(Parts, Last) ->
    iolist_to_binary(lists:reverse(Parts, Last)).

%% The offset after a read; a server that sent bytes past 2^63 - 1 answers eio.
moved_past(Cells, Offset) ->
    case checked_offset(Offset) of
        {ok, _} -> atomics:put(Cells, ?OFFSET, Offset);
        Error -> Error
    end.

%% A positioned read answers eof for no bytes, a request of none included, and einval
%% for a negative size, as stock's pread_nif answers.
-spec pread(#file_descriptor{}, integer(), integer()) -> {ok, binary()} | eof | {error, posix()}.
pread(Fd, Offset, Size) when is_integer(Offset), is_integer(Size) ->
    on_open(Fd, fun(File) -> read_placed(File, Offset, Size) end);
pread(_, _, _) ->
    {error, badarg}.

read_placed(_, _, Size) when Size < 0 ->
    {error, einval};
read_placed(File, Offset, Size) ->
    case read_at(File, Offset, Size) of
        {ok, <<>>} -> eof;
        Read -> Read
    end.

%% file:ipread_s32bu_p32bu/3, as stock's ipread_s32bu_p32bu_nif reads it: the 8-byte
%% block at Offset, <<Size:32, At:32>> big-endian, then Size bytes at At. A block cut
%% short by the end of the file, or a Size over MaxSize, answers eof; no bytes at At,
%% {ok, {Size, At, eof}}. Any atom stands for infinity, 2^31 - 1, as in prim_file; an
%% Offset that is negative or past 2^63 - 1, or a MaxSize from 2^31 or below -2^63,
%% answers einval before anything is read.
-spec ipread_s32bu_p32bu(#file_descriptor{}, term(), term()) ->
          {ok, {non_neg_integer(), non_neg_integer(), binary() | eof}} | eof |
          {error, posix() | badarg}.
ipread_s32bu_p32bu(Fd, Offset, Infinity) when is_atom(Infinity) ->
    ipread_s32bu_p32bu(Fd, Offset, (1 bsl 31) - 1);
ipread_s32bu_p32bu(Fd, Offset, MaxSize) when is_integer(Offset), is_integer(MaxSize) ->
    on_open(Fd, fun(File) -> read_pointer_block(File, Offset, MaxSize) end);
ipread_s32bu_p32bu(_, _, _) ->
    {error, badarg}.

read_pointer_block(_, Offset, MaxSize)
  when Offset < 0; Offset > ?ERX_OFF_MAX; MaxSize >= 1 bsl 31; MaxSize < -?ERX_OFF_MAX - 1 ->
    {error, einval};
read_pointer_block(File, Offset, MaxSize) ->
    case read_at(File, Offset, 8) of
        {ok, <<Size:32, At:32>>} when Size =< MaxSize -> pointed_data(read_at(File, At, Size), Size, At);
        {ok, _} -> eof;
        eof -> eof;
        {error, _} = Error -> Error
    end.

%% A Size of 0 reads nothing and answers eof in place of the data, as stock's does.
pointed_data({ok, <<>>}, Size, At) -> {ok, {Size, At, eof}};
pointed_data({ok, Data}, Size, At) -> {ok, {Size, At, Data}};
pointed_data(eof, Size, At) -> {ok, {Size, At, eof}};
pointed_data({error, _} = Error, _, _) -> Error.

-spec pread(#file_descriptor{}, [{integer(), non_neg_integer()}]) ->
          {ok, [binary() | eof]} | {error, posix()}.
pread(Fd, Positions) ->
    on_open(Fd, fun(File) -> read_each(File, Positions, []) end).

read_each(_, [], Results) ->
    {ok, lists:reverse(Results, [])};
read_each(File, [{Offset, Size} | Positions], Results)
  when is_integer(Offset), is_integer(Size) ->
    case read_placed(File, Offset, Size) of
        {ok, Data} -> read_each(File, Positions, [Data | Results]);
        eof -> read_each(File, Positions, [eof | Results]);
        Error -> Error
    end;
read_each(_, _, _) ->
    {error, badarg}.

%% The bytes up to and including the next "\n", a "\r\n" given as "\n" as stock gives
%% it, or the rest of the file before its end; eof at the end. The offset moves past the
%% line as the file holds it. As stock's read_line_1, it looks in the buffer first and
%% appends reads until the buffer holds a "\n" or the file ends, and the bytes after the
%% line stay buffered. Each read asks for a transfer unit, or the read-ahead if more,
%% where stock's asks for 256 bytes, a call of its host's kernel: here a read is a round
%% trip, so a line of up to a unit is one. Only the bytes each read appends are searched,
%% since the buffer held no "\n" before them.
-spec read_line(#file_descriptor{}) -> {ok, binary()} | eof | {error, posix()}.
read_line(Fd) ->
    on_open(Fd, fun(#{cells := Cells, buffer := Buffer} = File) ->
                        line(File, atomics:get(Cells, ?OFFSET),
                             prim_buffer:find_byte_index(Buffer, $\n))
                end).

%% The third argument is prim_buffer:find_byte_index's answer for a "\n" in the buffer.
line(#{buffer := Buffer, ahead := Ahead, unit := Unit} = File, Offset, not_found) ->
    Held = prim_buffer:size(Buffer),
    case read_at(File, Offset + Held, max(Unit, Ahead)) of
        {ok, Data} ->
            prim_buffer:write(Buffer, [Data]),
            line(File, Offset, newline_in(Data, Held));
        eof when Held =:= 0 ->
            eof;
        eof ->
            taken(File, Offset, prim_buffer:read(Buffer, Held));
        Error ->
            Error
    end;
line(#{buffer := Buffer} = File, Offset, {ok, At}) ->
    taken(File, Offset, prim_buffer:read(Buffer, At + 1)).

%% Where the first "\n" of Data lies in the buffer, after the Held bytes before it.
newline_in(Data, Held) ->
    case binary:match(Data, <<"\n">>) of
        {At, 1} -> {ok, Held + At};
        nomatch -> not_found
    end.

%% A line taken from the buffer: the offset moves past it as the file holds it.
taken(#{cells := Cells}, Offset, Line) ->
    on_ok(moved_past(Cells, Offset + byte_size(Line)), {ok, without_cr(Line)}).

without_cr(Line) when byte_size(Line) >= 2 ->
    case binary_part(Line, byte_size(Line) - 2, 2) of
        <<"\r\n">> -> <<(binary_part(Line, 0, byte_size(Line) - 2))/binary, "\n">>;
        _ -> Line
    end;
without_cr(Line) ->
    Line.

%% The whole file, as stock's read_file reads it: up to the size getattr answers once the
%% file is open, or to its end if that comes first; a file whose size is 0, as a /proc
%% file's is, is read to its end.
-spec read_file(grant(), where()) -> {ok, binary()} | {error, posix()} | resume().
read_file(Grant, Where) ->
    case open(Grant, Where, [read]) of
        {ok, Fd} ->
            Contents = on_open(Fd, fun(File) -> contents(File) end),
            _ = close(Fd),
            Contents;
        Other ->
            Other
    end.

contents(File) ->
    case size_of(File) of
        {ok, 0} -> to_end(File, 0, []);
        {ok, Size} -> contents(File, 0, Size, []);
        Error -> Error
    end.

%% Stock's read_file reads a file of size 0 in 16 KiB pieces until a read comes up short.
to_end(File, Offset, Parts) ->
    case read_at(File, Offset, ?END_PIECE) of
        {ok, Data} when byte_size(Data) =:= ?END_PIECE -> to_end(File, Offset + ?END_PIECE, [Data | Parts]);
        {ok, Data} -> {ok, iolist_to_binary(lists:reverse(Parts, [Data]))};
        eof -> {ok, iolist_to_binary(lists:reverse(Parts, []))};
        Error -> Error
    end.

contents(_, Offset, Size, Parts) when Offset >= Size ->
    {ok, iolist_to_binary(lists:reverse(Parts, []))};
contents(File, Offset, Size, Parts) ->
    case read_below(File, Offset, Size - Offset, Size) of
        {ok, Data} -> contents(File, Offset + byte_size(Data), Size, [Data | Parts]);
        eof -> contents(File, Size, Size, Parts);
        Error -> Error
    end.

%% Writing --------------------------------------------------------------------

%% Writes at the offset, which moves past each request's bytes as it is answered.
-spec write(#file_descriptor{}, iodata()) -> ok | {error, posix()}.
write(Fd, Bytes) ->
    emptied(Fd, fun(#{cells := Cells} = File) ->
                        written(File, atomics:get(Cells, ?OFFSET), Bytes,
                                fun(Offset) -> atomics:put(Cells, ?OFFSET, Offset) end)
                end).

%% A positioned write leaves the offset where it was, whatever the reply.
-spec pwrite(#file_descriptor{}, integer(), iodata()) -> ok | {error, posix()}.
pwrite(Fd, Offset, Bytes) when is_integer(Offset) ->
    emptied(Fd, fun(File) -> written(File, Offset, Bytes, fun(_) -> ok end) end);
pwrite(_, _, _) ->
    {error, badarg}.

%% As stock's: the writes in order, and the count of those that succeeded with the error.
-spec pwrite(#file_descriptor{}, [{integer(), iodata()}]) ->
          ok | {error, {non_neg_integer(), posix()}}.
pwrite(Fd, Positions) ->
    emptied(Fd, fun(File) -> write_each(File, Positions, 0) end).

write_each(_, [], _) ->
    ok;
write_each(File, [{Offset, Bytes} | Positions], Done) when is_integer(Offset) ->
    case written(File, Offset, Bytes, fun(_) -> ok end) of
        ok -> write_each(File, Positions, Done + 1);
        {error, Why} -> {error, {Done, Why}}
    end;
write_each(_, _, _) ->
    {error, badarg}.

%% Bytes written from Offset in requests of at most a unit each, each atomic against
%% every other: a request refused part way leaves the ones before it written, and Moved
%% has been given the offset past them. Through a file not opened for writing, ebadf,
%% as stock answers, sending nothing.
written(#{access := read}, _, _, _) ->
    {error, ebadf};
written(_, Offset, _, _) when Offset < 0; Offset > ?ERX_OFF_MAX ->
    {error, einval};
written(File, Offset, Bytes, Moved) ->
    try iolist_to_binary(Bytes) of
        Data -> requests(File, Offset, Data, Moved)
    catch
        error:badarg -> {error, badarg}
    end.

requests(_, _, <<>>, _) ->
    ok;
requests(#{grant := Grant, open := OpenNo, unit := Unit} = File, Offset, Data, Moved) ->
    Chunk = binary_part(Data, 0, min(Unit, byte_size(Data))),
    case [one(Grant, {write, ?TAG, OpenNo, Offset, Chunk})] of
        [{ok, 0, _}] ->
            {error, eio};
        [{ok, Count, At}] ->
            case offset_after(File, Offset, Count, At) of
                {ok, Next} ->
                    Moved(Next),
                    requests(File, Next, binary_part(Data, Count, byte_size(Data) - Count), Moved);
                Error ->
                    Error
            end;
        [{error, _} = Error] ->
            Error
    end.

%% The offset after Count bytes written by a record sent at Sent, by the rule of
%% design-files.md's Open files and offsets: the offset sent plus the count, or, through
%% an append open, where the owner placed the bytes, At, plus the count, so the offset
%% goes after the caller's own bytes whatever another append did since
%% (design-file-requests.md, Descriptions). An offset past 2^63 - 1, which no
%% file reaches, answers eio.
offset_after(#{append := false}, Sent, Count, _At) -> checked_offset(Sent + Count);
offset_after(#{append := true}, _Sent, Count, At) -> checked_offset(At + Count).

checked_offset(Offset) when Offset =< ?ERX_OFF_MAX -> {ok, Offset};
checked_offset(_) -> {error, eio}.

size_of(#{grant := Grant, open := OpenNo}) ->
    case [one(Grant, {getattr, ?TAG, {open, OpenNo, []}})] of
        [{ok, #{size := Size}}] -> checked_offset(Size);
        [{error, _} = Error] -> Error
    end.

%% Moves the offset from the start, the offset or the file's end as seek_to/2 does; an
%% offset that is no off_t is badarg, as stock answers it.
-spec position(#file_descriptor{}, term()) -> {ok, non_neg_integer()} | {error, posix() | badarg}.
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
        {ok, To} ?= seek_to(Base, Offset),
        atomics:put(Cells, ?OFFSET, To),
        {ok, To}
    end;
moved(_, _) ->
    {error, badarg}.

base(_, bof) -> {ok, 0};
base(#{cells := Cells}, cur) -> {ok, atomics:get(Cells, ?OFFSET)};
base(File, eof) -> size_of(File);
base(_, _) -> {error, badarg}.

%% The offset a seek reaches from `Base`, the start, the offset or the file's
%% size, by `Offset`, as FreeBSD's vn_seek moves a regular file's
%% (sys/kern/vfs_vnops.c at release/15.1.0) and stock OTP answers on the
%% development host: a sum past off_t is `eoverflow`, and a negative one
%% `einval`, which lseek's return could not tell from an error.
-spec seek_to(0..?ERX_OFF_MAX, integer()) -> {ok, 0..?ERX_OFF_MAX} | {error, eoverflow | einval}.
seek_to(Base, Offset) when Base + Offset > ?ERX_OFF_MAX -> {error, eoverflow};
seek_to(Base, Offset) when Base + Offset < 0 -> {error, einval};
seek_to(Base, Offset) -> {ok, Base + Offset}.

%% Sets the size to the offset. Through a file not opened for writing, einval, as FreeBSD's
%% kern_ftruncate answers, sending nothing.
-spec truncate(#file_descriptor{}) -> ok | {error, posix()}.
truncate(Fd) ->
    emptied(Fd, fun(#{access := read}) ->
                        {error, einval};
                   (#{grant := Grant, open := OpenNo, cells := Cells}) ->
                        set_on(Grant, {open, OpenNo, []}, {size, atomics:get(Cells, ?OFFSET)})
                end).

%% A native program's ftruncate or fchmod of its open: a size needs the open to write,
%% einval otherwise, as kern_ftruncate answers, sending nothing, and moves no offset; a
%% mode is set whatever the open's access, and on a grant that takes no write is erofs.
-spec set_open(#file_descriptor{}, change()) -> ok | {error, posix()}.
set_open(Fd, {size, _} = Change) ->
    emptied(Fd, fun(#{access := read}) -> {error, einval};
                   (#{grant := Grant, open := OpenNo}) -> set_on(Grant, {open, OpenNo, []}, Change)
                end);
set_open(Fd, {mode, _} = Change) ->
    on_open(Fd, fun(#{grant := Grant, open := OpenNo}) ->
                        case writable(Grant) of
                            true -> set_on(Grant, {open, OpenNo, []}, Change);
                            false -> {error, erofs}
                        end
                end).

-spec sync(#file_descriptor{}) -> ok | {error, posix()}.
sync(Fd) -> synced(Fd, false).

-spec datasync(#file_descriptor{}) -> ok | {error, posix()}.
datasync(Fd) -> synced(Fd, true).

synced(Fd, DataOnly) ->
    on_open(Fd, fun(#{grant := Grant, open := OpenNo}) ->
                        Reply = one(Grant, {fsync, ?TAG, OpenNo, DataOnly}),
                        Reply
                end).

%% 9P2000.L has no operation for advice, which is only a recommendation: ok, as stock's
%% efile_advise answers without posix_fadvise, once the arguments pass stock's
%% advise_nif: an offset or length that is not a number is badarg, and one that is not
%% an integer from 0 to 2^63 - 1, or advice POSIX does not name, einval.
-spec advise(#file_descriptor{}, term(), term(), term()) -> ok | {error, posix() | badarg}.
advise(Fd, Offset, Length, Advice) ->
    on_open(Fd, fun(_) -> advised(Offset, Length, Advice) end).

advised(Offset, Length, _) when not is_number(Offset); not is_number(Length) ->
    {error, badarg};
advised(Offset, Length, Advice)
  when is_integer(Offset), Offset >= 0, Offset =< ?ERX_OFF_MAX,
       is_integer(Length), Length >= 0, Length =< ?ERX_OFF_MAX ->
    case known_advice(Advice) of
        true -> ok;
        false -> {error, einval}
    end;
advised(_, _, _) ->
    {error, einval}.

known_advice(Advice) ->
    Advice =:= normal orelse Advice =:= random orelse Advice =:= sequential
        orelse Advice =:= will_need orelse Advice =:= dont_need orelse Advice =:= no_reuse.

%% Nor for preallocation: enotsup, as stock answers without it.
-spec allocate(#file_descriptor{}, integer(), integer()) -> {error, posix()}.
allocate(Fd, _Offset, _Length) ->
    on_open(Fd, fun(_) -> {error, enotsup} end).

%% A remote file has no descriptor to hand to the host's sendfile: enotsup, on which
%% file:sendfile/5 takes its fallback of reads and sends.
-spec sendfile(#file_descriptor{}, term(), integer(), integer(), integer(), list(), list(),
               list()) -> {error, enotsup}.
sendfile(_Fd, _Socket, _Offset, _Bytes, _ChunkSize, _Headers, _Trailers, _Flags) ->
    {error, enotsup}.

%% file:read_file_info/2 on an open file: getattr of its open, the record as
%% read_file_info/4 builds it, its times in the type asked for.
-spec read_handle_info(#file_descriptor{}, list()) -> {ok, #file_info{}} | {error, posix()}.
read_handle_info(Fd, Options) ->
    try
        on_open(Fd, fun(#{grant := Grant, open := OpenNo}) ->
                            case time_type(Options) of
                                badarg -> {error, badarg};
                                Type -> handle_info(Grant, OpenNo, Type)
                            end
                    end)
    catch
        %% As stock's read_handle_info_1: a time a server sends past what the conversion
        %% takes, or a call from another process, answers badarg and raises nothing.
        error:_ -> {error, badarg}
    end.

handle_info(Grant, OpenNo, Type) ->
    case [one(Grant, {getattr, ?TAG, {open, OpenNo, []}})] of
        [{ok, Attr}] -> {ok, times(file_info(Grant, Attr), Type)};
        [Error] -> Error
    end.

time_type([{time, Type} | _]) when Type =:= posix; Type =:= universal; Type =:= local -> Type;
time_type([{time, _} | _]) -> badarg;
time_type([_ | Options]) -> time_type(Options);
time_type(_) -> local.

%% As stock's adjust_times/2 converts them.
times(Info, posix) ->
    Info;
times(#file_info{atime = ATime, mtime = MTime, ctime = CTime} = Info, Type) ->
    Info#file_info{atime = datetime(ATime, Type), mtime = datetime(MTime, Type),
                   ctime = datetime(CTime, Type)}.

datetime(Seconds, universal) -> erlang:posixtime_to_universaltime(Seconds);
datetime(Seconds, local) -> erlang:universaltime_to_localtime(erlang:posixtime_to_universaltime(Seconds)).

%% file:copy/3 between two open files of servers: reads and writes of a unit at a time.
-spec copy(#file_descriptor{}, #file_descriptor{}, non_neg_integer() | infinity) ->
          {ok, non_neg_integer()} | {error, posix()}.
copy(Source, Destination, Length) ->
    copied(Source, Destination, Length, 0).

copied(_, _, 0, Done) ->
    {ok, Done};
copied(Source, Destination, Left, Done) ->
    Chunk = case is_integer(Left) of
                true -> min(Left, ?ERX_P9_IO_MAX);
                false -> ?ERX_P9_IO_MAX
            end,
    case read(Source, Chunk) of
        {ok, Data} ->
            case write(Destination, Data) of
                ok when not is_integer(Left) -> copied(Source, Destination, Left, Done + byte_size(Data));
                ok -> copied(Source, Destination, Left - byte_size(Data), Done + byte_size(Data));
                Error -> Error
            end;
        eof ->
            {ok, Done};
        Error ->
            Error
    end.

%% The working directory (design-files.md, Erlang clients): chdir's checks on what the
%% path reaches, its last link followed: a directory, which the domain's user may search,
%% as the owner whose permission bits a server checks (design-tmp.md, Permissions); else
%% enotdir or eacces. prim_file stores the place the resolution reached.
-spec set_cwd(grant(), where()) -> ok | {error, posix()} | resume().
set_cwd(Grant, {target, Names}) ->
    case attr(Grant, Names, follow) of
        {ok, #{mode := Mode}} when Mode band ?ERX_P9_S_IFMT =/= ?ERX_P9_S_IFDIR -> {error, enotdir};
        {ok, #{mode := Mode}} when Mode band 8#100 =:= 0 -> {error, eacces};
        {ok, _} -> ok;
        Other -> Other
    end.

%% Error step 5's identity of the directory a path reaches, its last link followed: the
%% owner of its tree, the grant and the inode a getattr answers.
-spec identity(grant(), where()) -> {pid(), pos_integer(), non_neg_integer()} | {error, posix()} | resume().
identity({Owner, No, _} = Grant, {target, Names}) ->
    case attr(Grant, Names, follow) of
        {ok, #{qid := {_, _, Ino}}} -> {Owner, No, Ino};
        Other -> Other
    end.

%% erx_path's callbacks ------------------------------------------------------

%% A walk the resolver asks for, as one getattr of the place: the kind of each name it
%% passed, every name before the last a directory, and the last as the getattr found it,
%% a link included. A walk that stops at a link short of its last name answers as far as
%% the link.
%%
%% One the owner refuses says where it stopped, as erx_path reads a walk (its landing):
%% the directories passed, then the error at the next name. The owner says how many
%% names it walked before an errno past the first ({walked, place, Count, Errno, Qids}), and
%% the resolver tells only one position apart, a name missing after directories, which a
%% create through a trailing "/" makes (erx_path's missing); every other refusal stops
%% before the first name, with no kinds, which erx_path answers with the error as it
%% would at any other name.
-spec walk(grant(), [binary()]) -> reply().
walk(_Grant, []) ->
    {[], ok};
walk(Grant, Names) ->
    case at(Grant, [Names], fun([Place]) -> {walk_reply, one(Grant, {getattr, ?TAG, Place})} end) of
        {ok, #{mode := Mode}} -> {directories(length(Names) - 1) ++ [kind(Mode)], ok};
        {resume, 1, Reply} -> Reply;
        {missing, Passed} -> {directories(Passed), {error, enoent}};
        {error, _} = Error -> {[], Error}
    end.

%% A link's text, read by a readlink of its place. A walk that stops before it answers
%% eio, since the resolver asks only for a link a walk has passed to.
-spec link_text(grant(), [binary()]) -> {ok, binary()} | {error, posix()}.
link_text(Grant, Names) ->
    case read_link(Grant, {target, Names}) of
        {resume, _, _} -> {error, eio};
        Answer -> Answer
    end.

kind(Mode) ->
    case Mode band ?ERX_P9_S_IFMT of
        ?ERX_P9_S_IFDIR -> directory;
        ?ERX_P9_S_IFLNK -> link;
        _ -> other
    end.

directories(0) -> [];
directories(Count) -> [directory | directories(Count - 1)].

%% Whether a file's mode, as its owner gives it, has an execute bit, any of the three:
%% the file's half of the X_OK rule, runs/2. A mode the owner does not give,
%% undefined, has none, so an owner that keeps no modes runs nothing. What lists or
%% shows a file as a program asks it alone, an app through its SDK face,
%% erx_prog_handler:executable/1.
-spec executable(non_neg_integer() | undefined) -> boolean().
executable(Mode) ->
    is_integer(Mode) andalso Mode band 8#111 =/= 0.

%% The X_OK rule (design-app-model.md, The execute bit): a file found through an
%% entry with Rights runs only if the entry allows execution, rx, and its mode has an
%% execute bit (executable/1). access(2) and a start's image check both ask it, so
%% test -x predicts a start.
-spec runs(rw | ro | rx, non_neg_integer() | undefined) -> boolean().
runs(Rights, Mode) ->
    Rights =:= rx andalso executable(Mode).

%% Whether a walk's kinds, of every name it walked, stand for an operation whose last
%% name must be as Mode asks: not a link it follows, or a directory for a parent. Every
%% name before the last must be a directory, as the resolver reads a reply.
-spec passed([directory | link | other], mode()) -> boolean().
passed([], _) -> true;
passed([Last], Mode) -> last_passed(Last, Mode);
passed([directory | Kinds], Mode) -> passed(Kinds, Mode);
passed(_, _) -> false.

last_passed(_, nofollow) -> true;
last_passed(Kind, follow) -> Kind =/= link;
last_passed(Kind, directory) -> Kind =:= directory.

%% Places ---------------------------------------------------------------------

%% Runs Act on the places each path reaches from the grant's root, then answers what Act
%% answered, a stopped walk as its path's resumption (resumed/2). A place holds at most
%% file_names_max names; a path of more is reached a chunk at a time through opens with
%% no access, which are closed once Act has answered. A chunk's open that stops answers
%% for its path at once, after the opens made so far are closed.
at(Grant, Paths, Act) ->
    case reached(Grant, Paths, 1, []) of
        {ok, Reached} ->
            Answer = Act([Place || {Place, _, _} <- Reached]),
            closed(Grant, [N || {_, _, Opens} <- Reached, N <- Opens]),
            resumed(Answer, [Skipped || {_, Skipped, _} <- Reached]);
        {stopped, Answer, Opens} ->
            closed(Grant, Opens),
            Answer
    end.

reached(_, [], _, Reached) ->
    {ok, lists:reverse(Reached, [])};
reached({_, No, _} = Grant, [Names | Paths], Which, Reached) ->
    case reach(Grant, {grant, No}, Names, 0, []) of
        {ok, Place, Skipped, Opens} ->
            reached(Grant, Paths, Which + 1, [{Place, Skipped, Opens} | Reached]);
        {stopped, Answer, Opens} ->
            {stopped, which(Answer, Which), Opens ++ [N || {_, _, Made} <- Reached, N <- Made]}
    end.

reach(_, {Kind, Id}, Names, Skipped, Opens) when length(Names) =< ?ERX_FILE_NAMES_MAX ->
    {ok, {Kind, Id, Names}, Skipped, Opens};
reach(Grant, {Kind, Id}, Names, Skipped, Opens) ->
    {Chunk, Rest} = split_at(?ERX_FILE_NAMES_MAX, Names),
    case one(Grant, {open, ?TAG, {Kind, Id, Chunk}, none, [], 0}) of
        {ok, N, Qids} ->
            case qid_kind(last(Qids)) of
                %% An open with no access opens a last link itself; the path goes on
                %% through it, so the resolver reads it, as a walk stopped there.
                link ->
                    closed(Grant, [N]),
                    Stopped = {walked, place, ?ERX_FILE_NAMES_MAX - 1, link, Qids},
                    {stopped, resumed(Stopped, [Skipped]), Opens};
                _ ->
                    reach(Grant, {open, N}, Rest, Skipped + ?ERX_FILE_NAMES_MAX, [N | Opens])
            end;
        Answer -> {stopped, resumed(Answer, [Skipped]), Opens}
    end.

%% A chunk's stopped walk is its own path's, the Which'th.
which({resume, 1, Reply}, Which) -> {resume, Which, Reply};
which(Answer, _) -> Answer.

closed(_, []) -> ok;
closed(Grant, Opens) -> _ = records(Grant, [{close, ?TAG, N} || N <- Opens]), ok.

%% The EROFS file mount's image ------------------------------------------------

%% Opens the file at Names below the grant's tree for reading, its last name walked as
%% it is, as an open of the calling process's domain that no OTP descriptor holds: the
%% EROFS file mount's, which erx_ns's process keeps and erx_verity reads with image/3.
%% A walk that stops answers its error (enoent, enotdir, or eio once the grant has
%% ended), a link on the way or at the last name eloop, a directory eisdir.
-spec open_image(grant(), [binary()]) -> {ok, non_neg_integer()} | {error, posix()}.
open_image(Grant, Names) ->
    Answer = at(Grant, [Names],
                fun([Place]) ->
                        image_opened(Grant, one(Grant, {open, ?TAG, Place, read, [], 0}))
                end),
    case Answer of
        {resume, _, _} -> {error, eloop};
        _ -> Answer
    end.

image_opened(Grant, {ok, N, Qids}) ->
    unless_directory(Grant, N, Qids, fun() -> {ok, N} end);
image_opened(_Grant, Answer) ->
    Answer.

%% The image's records on its open N, all sent before any reply is taken: size, its
%% attributes' size, and {read, Offset, Count}; their answers in order.
-spec image(grant(), non_neg_integer(), [size | {read, non_neg_integer(), 1..65536}]) -> [term()].
image(Grant, N, Asks) ->
    answers(Asks, records(Grant, [image_record(N, Ask) || Ask <- Asks])).

answers([], []) -> [];
answers([Ask | Asks], [Answer | Answers]) -> [image_answer(Ask, Answer) | answers(Asks, Answers)].

image_record(N, size) -> {getattr, ?TAG, {open, N, []}};
image_record(N, {read, Offset, Count}) -> {read, ?TAG, N, Offset, Count}.

image_answer(size, {ok, #{size := Size}}) -> {ok, Size};
image_answer(size, {ok, _}) -> {error, eio};
image_answer(_Ask, Answer) -> Answer.

%% Closes the image's open N, which no entry holds any more.
-spec close_image(grant(), non_neg_integer()) -> ok.
close_image(Grant, N) ->
    _ = one(Grant, {close, ?TAG, N}),
    ok.

%% A reply that stopped at a link, {walked, Field, Count, link, Qids}, as erx_path reads the
%% walk of the field's path: the names of its earlier chunks and Count more directories,
%% then the link. Any other answer is itself. Skipped holds, for each path in order, how
%% many of its names its earlier chunks walked.
-spec resumed(term(), [non_neg_integer()]) -> term().
resumed({walked, place, Count, link, _}, [Skipped | _]) ->
    %% erx-seed: file-remote-resume-skipped
    {resume, 1, {directories(Skipped + Count) ++ [link], ok}};
resumed({walked, to, Count, link, _}, [_, Skipped | _]) ->
    {resume, 2, {directories(Skipped + Count) ++ [link], ok}};
resumed({walked, _, _, Errno, _}, _) when Errno =/= link ->
    {error, Errno};
%% walk/2's getattr: a name missing past the first, after the directories passed.
resumed({walk_reply, {walked, place, Count, enoent, _}}, [Skipped | _]) ->
    {missing, Skipped + Count};
resumed({walk_reply, Answer}, Skipped) ->
    resumed(Answer, Skipped);
resumed(Answer, _) ->
    Answer.

%% Records ---------------------------------------------------------------------

one(Grant, Record) ->
    [Answer] = records(Grant, [Record]),
    Answer.

%% Records to the grant's owner, every one sent before any reply is taken, and their
%% answers in order.
-spec records(grant(), [tuple()]) -> [term()].
records(Grant, Records) ->
    {Owner, _, _} = Grant,
    Sent = [put_record(Owner, Record) || Record <- Records],
    [taken(Pending) || Pending <- Sent].

%% A record to Owner, a grant's owner: to an owner of the caller's own domain it goes bare, its tag a reference made
%% here, under a monitor of the owner; to an owner of another domain it goes to the
%% domain's sender, under a monitor of the sender, which answers it under a reference.
%% eio when the domain runs no sender.
-spec put_record(pid(), tuple()) -> {ok, pending()} | {error, eio}.
put_record(Owner, Record) ->
    case erx_dist:owner(Owner) =:= erx_dist:owner(self()) of
        true ->
            Tag = make_ref(),
            Monitor = erlang:monitor(process, Owner),
            Tagged = setelement(2, Record, Tag),
            Owner ! ?ERX_FILE_MSG_RECORD(self(), Tagged),
            {ok, {own, Owner, Tag, Monitor, Tagged}};
        false ->
            case whereis(erx_file_sender) of
                undefined ->
                    {error, eio};
                Sender ->
                    Ref = make_ref(),
                    Monitor = erlang:monitor(process, Sender),
                    %% erx_file_sender:send/2's message, which a preloaded module sends itself.
                    Sender ! ?ERX_FILE_MSG_SEND(self(), Ref, Owner, Record),
                    {ok, {sender, Sender, Ref, Monitor}}
            end
    end.

%% Waits for what answers a record put_record/2 sent: its reply, or eio at its owner's
%% or its sender's end.
-spec taken({ok, pending()} | {error, eio}) -> term().
taken({ok, {own, _, Tag, Monitor, _} = Pending}) ->
    receive
        ?ERX_FILE_MSG_REPLY(Tag, _) = Message -> answer(Message, Pending);
        ?DOWN(Monitor) = Message -> answer(Message, Pending)
    end;
taken({ok, {sender, _, Ref, Monitor} = Pending}) ->
    receive
        ?ERX_FILE_MSG_ANSWER(Ref, _) = Message -> answer(Message, Pending);
        ?DOWN(Monitor) = Message -> answer(Message, Pending)
    end;
taken({error, eio}) ->
    {error, eio}.

answer(Message, Pending) ->
    {answer, Answer} = answered(Message, Pending),
    Answer.

%% What a message the caller received is to Pending: {answer, Answer} for its reply or
%% its owner's or sender's end, else none. An owner of the own domain's reply is held to
%% its record here (checked/2); the sender has held a reply from another domain to its
%% record already. A record answered is spent.
-spec answered(term(), pending()) -> {answer, term()} | none.
answered(Message, {own, _, Tag, Monitor, Record}) ->
    case Message of
        ?ERX_FILE_MSG_REPLY(Tag, Reply) ->
            erlang:demonitor(Monitor, [flush]),
            {answer, checked(Record, Reply)};
        ?DOWN(Monitor) ->
            {answer, {error, eio}};
        _ ->
            none
    end;
answered(Message, {sender, _, Ref, Monitor}) ->
    case Message of
        ?ERX_FILE_MSG_ANSWER(Ref, Answer) ->
            erlang:demonitor(Monitor, [flush]),
            {answer, Answer};
        ?DOWN(Monitor) ->
            {answer, {error, eio}};
        _ ->
            none
    end.

%% Cancels the record Pending names (docs/design-file-requests.md, "Admission"): its
%% owner, or the sender, answers it, and the cancel has no answer of its own.
-spec cancel(pending()) -> ok.
cancel({own, Owner, Tag, _, _}) ->
    Owner ! ?ERX_FILE_MSG_RECORD(self(), {cancel, Tag}),
    ok;
cancel({sender, Sender, Ref, _}) ->
    Sender ! ?ERX_FILE_MSG_CANCEL(self(), Ref),
    ok.

%% An owner's reply, held to its record by the grammar: a count, a page or a name past
%% what the record asked, or any shape not the record's, is eio.
-spec checked(tuple(), term()) -> term().
checked(Record, Reply) ->
    %% erx-seed: file-remote-reply-held
    case erx_file_grammar:decode_reply(Record, Reply) of
        {ok, Valid} -> Valid;
        {error, eio} -> {error, eio}
    end.

%% An encoded path's text: prim_file's encoding ends in the NUL its NIF hands to C.
text(Encoded) when byte_size(Encoded) > 0, binary_part(Encoded, byte_size(Encoded) - 1, 1) =:= <<0>> ->
    binary_part(Encoded, 0, byte_size(Encoded) - 1);
text(Path) ->
    Path.


%% File information -----------------------------------------------------------

%% The record stock's build_file_info builds from a stat. The device number stands for
%% st_dev: the same for every path into one grant's tree.
file_info({Owner, No, _}, #{qid := {_, _, Inode}, mode := Mode, uid := Uid, gid := Gid, nlink := Links,
                            rdev := Rdev, size := Size, atime := {ATime, _}, mtime := {MTime, _},
                            ctime := {CTime, _}}) ->
    Type = file_type(Mode),
    #file_info{size = Size, type = Type, access = access(Type, Mode),
               atime = ATime, mtime = MTime, ctime = CTime, mode = Mode, links = Links,
               major_device = erlang:phash2({Owner, No}),
               minor_device = case Type of
                                  device -> Rdev;
                                  _ -> 0
                              end,
               inode = Inode, uid = Uid, gid = Gid}.

file_type(Mode) ->
    case Mode band ?ERX_P9_S_IFMT of
        ?ERX_P9_S_IFREG -> regular;
        ?ERX_P9_S_IFDIR -> directory;
        ?ERX_P9_S_IFLNK -> symlink;
        ?ERX_P9_S_IFCHR -> device;
        ?ERX_P9_S_IFBLK -> device;
        _ -> other
    end.

%% The owner's read and write bits, as stock's check_access reads them. A link's own
%% record takes the access of the file it leads to, from with_access/2.
access(symlink, _) -> undefined;
access(_, Mode) ->
    case {Mode band 8#400, Mode band 8#200} of
        {0, 0} -> none;
        {0, _} -> write;
        {_, 0} -> read;
        {_, _} -> read_write
    end.

%% The EROFS file mount's 9P2000.L fids -------------------------------------

%% Opens the regular file at Names below the grant's tree, its last name walked as it
%% is, for reading as a fid the calling process owns and no OTP descriptor holds: the
%% EROFS file mount's, which erx_ns's process keeps and erx_verity reads. A walk that
%% stops answers its error (enoent, enotdir, or eio once the grant has ended), a
%% directory eisdir, a link eloop.
-spec open_fid(p9_grant(), [binary()]) -> {ok, non_neg_integer()} | {error, posix()}.
open_fid(Grant, Names) ->
    case kept(Grant, {Names, nofollow}, fun(Fid) -> {lopen, Fid, 0} end) of
        {ok, Fid, {Type, _, _}, _} when Type band ?ERX_P9_QTDIR =:= 0 ->
            {ok, Fid};
        {ok, Fid, _, _} ->
            _ = exchange(Grant, [{clunk, Fid}]),
            {error, eisdir};
        {error, _} = Error ->
            Error;
        {resume, 1, {_, Error}} ->
            Error
    end.

%% Reaches a path into a new fid and sends Open on that fid with the walks. The fid is
%% kept for the caller when the walk passed and Open succeeded, as {ok, Fid, Qid,
%% Iounit}; otherwise it is clunked with the walk's other fids, and the answer is the
%% walk's resumption or Open's failure.
kept(Grant, Path, Open) ->
    {[{_, Fid, _}] = Reaches, Walks} = reaches([Path]),
    Others = [New || {walk, _, New, _} <- Walks, New =/= Fid],
    Replies = exchange(Grant, Walks ++ [Open(Fid) | [{clunk, Other} || Other <- Others]]),
    {Walked, [Reply | _]} = split_at(length(Walks), Replies),
    case on_ok(reached(Reaches, Walked), Reply) of
        {ok, Qid, Iounit} ->
            {ok, Fid, Qid, Iounit};
        Failed ->
            _ = exchange(Grant, [{clunk, Fid}]),
            Failed
    end.

%% Each path's walks from NOFID, the grant's root (design-files.md, Version and attach),
%% at most ?ERX_P9_MAXWELEM names each, each into a new fid. A path of no names still
%% walks, into a fid on the root, so every request acts on a fid its own walk made.
reaches(Paths) ->
    Reaches = [reach(?ERX_P9_NOFID, Names, Mode) || {Names, Mode} <- Paths],
    {Reaches, [Walk || {Walks, _, _} <- Reaches, Walk <- Walks]}.

reach(From, Names, Mode) ->
    {Walks, Last} = walks(From, Names),
    {Walks, Last, Mode}.

walks(From, NameList) when length(NameList) =< ?ERX_P9_MAXWELEM ->
    New = fid(),
    {[{walk, From, New, NameList}], New};
walks(From, NameList) ->
    {First, Rest} = split_at(?ERX_P9_MAXWELEM, NameList),
    New = fid(),
    {More, Last} = walks(New, Rest),
    {[{walk, From, New, First} | More], Last}.

fid() ->
    prim_file:erx_fid().

%% ok when every path's walks passed as its mode asks; else {resume, Which, Reply} for
%% the first path that did not, by its place in Paths.
reached(Reaches, Walked) ->
    reached(Reaches, Walked, 1).

reached([], _, _) ->
    ok;
reached([{Walks, _, Mode} | Reaches], Walked, Which) ->
    {Mine, Others} = split_at(length(Walks), Walked),
    case walk_reply(Walks, Mine) of
        {Kinds, ok} = Reply ->
            case passed(Kinds, Mode) of
                true -> reached(Reaches, Others, Which + 1);
                false -> {resume, Which, Reply}
            end;
        Reply ->
            {resume, Which, Reply}
    end.

%% A chain of walks' reply as the resolver reads it, from the grammar's checked reply to
%% each walk, in order (any replies after them are another request's). The server's
%% replies are untrusted, and the grammar has already held each to its request's names
%% (decode_reply/2). A walk that lists fewer qids than names stopped: at a missing name
%% when its last qid is a directory (enoent), else on a file that is not one (enotdir). A
%% chunk that ends on a file that is not a directory ends the walk there, since the next
%% would start from it. A qid after one that is not a directory names a walk past a file,
%% which no server makes: that reply answers eio, with the kinds of the chunks before it.
-spec walk_reply([tuple()], [term()]) -> reply().
walk_reply(Walks, Replies) ->
    walk_reply(Walks, Replies, []).

walk_reply([], _, Kinds) ->
    {lists:reverse(Kinds, []), ok};
walk_reply([{walk, _, _, Names} | Walks], [{ok, Qids} | Replies], Kinds) ->
    case kinds(Qids, Kinds) of
        past_a_file -> {lists:reverse(Kinds, []), {error, eio}};
        {walked, Passed} when length(Qids) =:= length(Names) ->
            chunk_end(whole, Passed, Walks, Replies);
        {walked, Passed} -> chunk_end(short, Passed, Walks, Replies)
    end;
walk_reply([_ | _], [{error, _} = Error | _], Kinds) ->
    {lists:reverse(Kinds, []), Error}.

%% How a chunk that listed a qid for every name (whole) or fewer (short) leaves the
%% reading, Passed the kinds so far, last first: the last chunk whole ends ok, a whole
%% chunk that ends on a directory goes on to the next, and otherwise the walk ends at the
%% chunk's last qid, enotdir on a file that is not a directory and enoent, the next name
%% missing, on a directory.
chunk_end(whole, Passed, [], _) -> {lists:reverse(Passed, []), ok};
%% erx-seed: file-remote-chunk-memory
chunk_end(whole, [directory | _] = Passed, Walks, Replies) -> walk_reply(Walks, Replies, Passed);
chunk_end(_, [Kind | _] = Passed, _, _) when Kind =/= directory -> {lists:reverse(Passed, []), {error, enotdir}};
chunk_end(_, Passed, _, _) -> {lists:reverse(Passed, []), {error, enoent}}.

%% Each qid's kind onto Kinds, last first, as {walked, Kinds}; past_a_file when a qid
%% follows one that is not a directory.
kinds([], Kinds) ->
    {walked, Kinds};
kinds([Qid | Qids], Kinds) ->
    case {qid_kind(Qid), Qids} of
        {directory, _} -> kinds(Qids, [directory | Kinds]);
        {Kind, []} -> {walked, [Kind | Kinds]};
        %% erx-seed: file-remote-past-file
        {_, [_ | _]} -> past_a_file
    end.

qid_kind({Type, _, _}) when Type band ?ERX_P9_QTDIR =/= 0 -> directory;
qid_kind({Type, _, _}) when Type band ?ERX_P9_QTSYMLINK =/= 0 -> link;
qid_kind(_) -> other.

%% Every request the client sends passes here or send/2, so what holds here holds for
%% every operation: a walk that names ".", ".." or an empty name sends nothing and
%% answers einval, since only the resolver acts on those (design-files.md, Resolving a
%% path); and a request that writes, through rights other than rw, sends nothing and
%% answers erofs, as the grant's own funnel would. Nothing else of the protocol is
%% checked here: the grant's funnel decodes every request against the grammar and
%% refuses a malformed one einval (design-files.md, Erlang clients). One limit of the
%% transport, not of the grammar, is: a request whose message passes the frame bound
%% answers einval (posted/2). If one is refused, nothing is sent; else each request
%% goes to an alias of its own, all at once, and the replies are answered in order.
-spec exchange(p9_grant(), [tuple()]) -> [term()].
exchange({At, _, Rights}, Requests) ->
    case refused(Requests, Rights) of
        none -> sent(At, Requests);
        Why -> [{error, Why} || _ <- Requests]
    end.

-spec refused([tuple()], erx_abi_enums:files_rights()) -> none | einval | erofs.
refused([], _) ->
    none;
refused([Request | Requests], Rights) ->
    case {dot_walk(Request), Rights =/= rw andalso erx_9p_grammar:writes(Request)} of
        {true, _} -> einval;
        {false, true} -> erofs;
        {false, false} -> refused(Requests, Rights)
    end.

%% Whether Request is a walk, or names an operand by names, naming ".", ".." or an empty
%% name. It never raises, as writes/1 and operands/1 never do, whatever term a caller
%% hands the exchange.
dot_walk({walk, _, _, Names}) -> dot_names(Names);
dot_walk(Request) -> dot_operands(erx_9p_grammar:operands(Request)).

dot_operands([{_, Names} | Operands]) -> dot_names(Names) orelse dot_operands(Operands);
dot_operands([_ | Operands]) -> dot_operands(Operands);
dot_operands([]) -> false.

%% erx-seed: file-remote-dotdot
dot_names([Name | _]) when Name =:= <<>>; Name =:= <<".">>; Name =:= <<"..">> -> true;
dot_names([_ | Names]) -> dot_names(Names);
dot_names(_) -> false.

%% Each reply is held to its request by the grammar; any other term is eio. Once the
%% grant's process has ended, a request whose reply has not arrived answers eio. The
%% requests share one monitor of the grant, so a remote grant is monitored once for them.
sent({Owner, _No} = At, Requests) ->
    Monitor = erlang:monitor(process, Owner),
    Answers = case posted(At, [addressed(Monitor, Request) || Request <- Requests]) of
                  {ok, Ids} -> collect(Ids, live);
                  {error, einval} -> [{error, einval} || _ <- Requests]
              end,
    erlang:demonitor(Monitor, [flush]),
    Answers.

%% Request at an alias of its own: its id, and the message the grant receives.
addressed(Monitor, Request) ->
    Alias = erlang:alias(),
    {#request_id{alias = Alias, request = Request, monitor = Monitor},
     {erx_9p, Alias, self(), Request}}.

%% Sends each addressed message, or none when one passes the frame bound, a limit of
%% the transport rather than a check of the grammar. A grant of another domain is
%% reached through frames whose payload is the message in external term format, and
%% the receiving domain drops a payload past its max_frame without a reply
%% (design-domains.md, Payload size); every domain that serves or holds a files grant
%% takes at least files_max_frame_min (property 16 of design-system.md), so a message
%% within it, as the owner receives it, {GrantNo, Message}, and as external_size/1
%% measures its encoding, passes any grant's max_frame;
%% the receiver's other limits (max_message_heap, funnel_depth, the facet's
%% max_request) are not checked here. A grant of
%% this domain, reached without a frame, has the same bound, so the answer does not
%% depend on where the grant is served. files_max_frame_min holds a write of the 64 KiB
%% transfer unit with its encoding (abi/services/files.txt), so a request past it is
%% one the grant's funnel refuses einval for passing the grammar's bounds; it answers
%% einval here, before anything is sent, instead of leaving its caller waiting for a
%% reply that never comes.
posted({Owner, No}, Addressed) ->
    case oversized(No, Addressed) of
        false ->
            {ok, [begin erlang:send(Owner, {No, Message}), Id end || {Id, Message} <- Addressed]};
        true ->
            [erlang:unalias(Alias) || {#request_id{alias = Alias}, _} <- Addressed],
            {error, einval}
    end.

oversized(_No, []) -> false;
oversized(No, [{_, Message} | Addressed]) ->
    erlang:external_size({No, Message}) > ?ERX_FILES_MAX_FRAME_MIN orelse oversized(No, Addressed).

%% Liveness is live until the grant's monitor fires, and gone after, when each request
%% left answers with what arrived before the end.
collect([], _) ->
    [];
collect([Id | Ids], live) ->
    case arrived(Id) of
        {reply, Reply} -> [settled(Id, Reply) | collect(Ids, live)];
        down -> [ended(Id) | collect(Ids, gone)]
    end;
collect([Id | Ids], gone) ->
    [ended(Id) | collect(Ids, gone)].

%% Waits for what answers Id: {reply, Reply} at its alias, or down at its grant's end.
%% Each alias stays active until its reply's shape arrives, so a message of another
%% shape sent to it cannot end it before the reply; the alias ends when the reply is
%% taken or the grant is gone. A message of another shape at a live alias is not taken
%% here and stays in the caller's mailbox (a security residual in TODO.md).
arrived(#request_id{alias = Alias, monitor = Monitor}) ->
    receive
        ?BARE(Alias, Reply) -> {reply, Reply};
        ?ENVELOPED(Alias, Reply) -> {reply, Reply};
        ?DOWN(Monitor) -> down
    end.

%% Id's reply, held to its request; the alias takes nothing more.
settled(#request_id{alias = Alias, request = Request}, Reply) ->
    erlang:unalias(Alias),
    decoded(Request, Reply).

%% Once Id's grant has ended, the reply that arrived before its end, else eio.
ended(#request_id{alias = Alias, request = Request}) ->
    erlang:unalias(Alias),
    receive
        ?BARE(Alias, Reply) -> decoded(Request, Reply);
        ?ENVELOPED(Alias, Reply) -> decoded(Request, Reply)
    after 0 -> {error, eio}
    end.

decoded(Request, Reply) ->
    case erx_9p_grammar:decode_reply(Request, Reply) of
        {ok, Valid} -> Valid;
        {error, eio} -> {error, eio}
    end.

is_u64(Value) -> is_integer(Value) andalso Value >= 0 andalso Value =< ?U64_MAX.

%% Lists ----------------------------------------------------------------------

%% lists:split/2 and lists:last/1, which are not BIFs, and lists is not preloaded. Every
%% caller splits a list it built at no more than its length.
split_at(Count, List) ->
    split_at(Count, List, []).

split_at(0, List, Front) -> {lists:reverse(Front, []), List};
split_at(Count, [Head | Tail], Front) -> split_at(Count - 1, Tail, [Head | Front]).

last([Only]) -> Only;
last([_ | Tail]) -> last(Tail).
