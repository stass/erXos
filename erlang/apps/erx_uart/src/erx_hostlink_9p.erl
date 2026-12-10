%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_hostlink_9p).
-moduledoc """
The pure core of the host link's 9P bridge (docs/design-live.md, "Files
between the host and the machine"; docs/design-file-requests.md, "The
bridge"). `erx_hostlink_files` is the process that performs what `step/2`
returns.

The host link's files stream carries one 9P2000.L message in each frame's
body: the bridge decodes each with `erx_9p`, the codec at the machine's
edge, and inside the machine sends file records (abi/protocols/file.txt)
to the owners of the trees the host attached, as any caller of its runtime
does. Every byte from the host is untrusted: the codec bounds what it
decodes, and an owner's grammar checks each record.

**What the bridge keeps.** For the edge's one 9P session:

* the negotiated `msize`, `none` until a `version` names 9P2000.L;
* a fid table from each fid the host chose to the owner's open it names,
  `{Owner, Open}`, at most the pool's entries, 256. Each fid names an open
  of its own: a walk makes an open with no access, which holds its node, so
  a walked fid goes on naming its file across a rename or an unlink and
  never what its path names later;
* one **slot table**, the only record of what is in flight: each tag the
  host has in use names a `#request{}`, held or sent as a record, or a
  `#flush{}` of a request. Every count and bound is a function of this
  table (`tally/1`).

**One record for each message.** `attach` opens the grant's root with no
access; `walk` opens with no access from the fid's open and its names,
whose qids answer `Rwalk`, and makes its new fid only when every name was
walked; `lopen` and `lcreate` open from the fid's open with an access mode,
and the fid then names the new open while its old one is closed; `rename`
and `remove` are `rename_open` and `remove` of the fid's open, which act on
the name it was walked to only while that name still names its node;
`clunk` closes. A message whose fids lie at two owners answers `exdev`. The
extended attributes and `mknod` have no record an owner serves and answer
`enotsup`.

**Order.** A request waits, held, while an earlier one that makes, replaces
or ends a fid it names is unanswered, and a `clunk` or a `remove` also
waits for every earlier request naming its fid, so a host may pipeline a
request on a fid its walk is still making, and an open is closed only after
the calls on it ended.

**Flush.** A flush cancels its request once: a held request is answered
`eintr` at once, and a record in flight gets a `cancel`, which its owner
answers through the record's own reply. `Rflush` goes only once that
request has been answered, after its reply, and the flushes of one request,
a flush of a flush among them, are answered in the order they came.

**Bounds.** At most 64 requests are in flight; a `clunk`, a `remove` and a
flush are admitted beyond them, within 128 tags in all. A request past 64
fails with `emfile`; a message that would take a tag past 128, one whose
tag is in use, one that is not a request, and one that fails the codec
before a session is open are discarded and counted, never answered. One
that fails the codec on a free tag of an open session is answered `einval`.
A read's or readdir's `Count` is cut to what an `Rread` of the negotiated
`msize` holds, and `lopen`'s and `lcreate`'s `Iounit` is `msize` less 24,
Linux's and QEMU's `P9_IOHDRSZ`. A reply is held to its record with the
record grammar's reply check; one that fails it reaches the host as `eio`.

**Version and ends.** A `version` whose `msize` is below 4,096 is refused.
Any other drops every held request and flush unanswered, cancels every
record in flight and waits for their replies, which reach no host, then
closes every fid's open and answers `Rversion`: the session it opens is
9P2000.L's, or none for another protocol's name. Meanwhile the host's
messages are discarded and counted. An owner that ends fails every record
of it in flight with `eio` and forgets the fids at it; the bridge's own end
closes every open it made, through its owners' monitors of it and its
domain's sender.

`step/2` takes one event and returns the next state and the effects, in
order:

* `{host, Bytes}`: send one 9P2000.L message to the host;
* `{record, Owner, Ref, Record}`: send `Record` to `Owner` under `Ref`;
* `{cancel, Owner, Ref}`: cancel the record sent to `Owner` under `Ref`;
* `{monitor, Owner}`: watch `Owner` and report its end as `owner_down`.

The core draws each record's reference from its `ref` source, and the time
a `setattr` sets as now from its `clock`; it makes no other effect itself.
""".

-export([new/1, step/2, info/1]).

-export_type([bridge/0, event/0, effect/0, trees/0]).

-include("generated/erx_abi.hrl").

%% The files stream's msize: one frame's body (docs/design-live.md).
-define(MSIZE_MAX, ?ERX_HOSTLINK_BODY_MAX).
%% The smallest msize 9P2000.L's peers accept, as Linux and QEMU refuse less.
-define(MSIZE_MIN, 4096).
-define(VERSION, <<"9P2000.L">>).
-define(UNKNOWN, <<"unknown">>).
%% An Rread's fixed part, size[4] type[1] tag[2] count[4]; an Rreaddir's too.
-define(READ_FIXED, 11).
%% P9_IOHDRSZ, the fixed part Linux and QEMU reserve below msize for any I/O.
-define(IOHDRSZ, 24).
%% A grant's bounds (docs/design-files.md, "Bounds"): the requests in flight,
%% and a session's program's fids on a grant.
-define(REQUESTS_MAX, 64).
-define(DEFAULT_POOL, 256).
%% A request that ends its fid, admitted beyond the requests' bound.
-define(ENDS_FID(Request), (element(1, Request) =:= clunk orelse element(1, Request) =:= remove)).
%% A record's tag before it is sent: its route sets the real one, the sender's
%% entry or, to an owner of the bridge's own domain, the record's reference.
%% A reply is held to the record with this tag, which only its shape checks
%% read, as erx_file_remote does; a work entry's `held` is the sender's own
%% to take, never an owner's of the bridge's domain.
-define(TAG, {work, 0, 0}).
%% The mode bits a record carries, FreeBSD's ALLPERMS.
-define(ALLPERMS, 8#7777).
%% 9P2000.L's lock statuses, its blocking flag, and the lock types of its wire.
-define(LOCK_SUCCESS, 0).
-define(LOCK_BLOCKED, 1).
-define(LOCK_FLAGS_BLOCK, 1).
-define(LOCK_TYPES, [{0, rdlck}, {1, wrlck}, {2, unlck}]).

-type tag() :: 0..16#ffff.
-type fid() :: non_neg_integer().

%% A host request at its tag, at `seq` in the order the bridge took messages:
%% held, or sent as Record to Owner under Ref. A cancelled one had its cancel
%% sent; an abandoned one, in flight at a version, answers no host.
-record(request, {seq :: non_neg_integer(),
                  edge :: tuple(),
                  at = held :: held | {sent, reference(), pid(), tuple()},
                  cancelled = false :: boolean(),
                  abandoned = false :: boolean()}).
%% A flush of the request at tag `target`, at `seq` in the bridge's order.
-record(flush, {target :: tag(), seq :: non_neg_integer()}).
-type slot() :: #request{} | #flush{}.

-record(bridge, {trees :: trees(),
                 ref :: fun(() -> reference()),
                 clock :: fun(() -> {non_neg_integer(), 0..999999999}),
                 pool :: pos_integer(),
                 requests_max :: pos_integer(),
                 tags_max :: pos_integer(),
                 msize = none :: none | ?MSIZE_MIN..?MSIZE_MAX,
                 %% Each fid's owner and open, pending while the record making it is in flight.
                 fids = #{} :: #{fid() => {pid(), non_neg_integer() | pending}},
                 slots = #{} :: #{tag() => slot()},
                 %% The next message's place in the bridge's order: a clock, not a count.
                 seq = 0 :: non_neg_integer(),
                 owners = #{} :: #{pid() => true},
                 %% The closes in flight, whose replies nobody awaits.
                 closing = #{} :: #{reference() => pid()},
                 %% A version waiting for the records in flight to end.
                 version = none :: none | {tag(), ?MSIZE_MIN..?MSIZE_MAX, binary()},
                 counts = #{} :: #{atom() => pos_integer()}}).

-opaque bridge() :: #bridge{}.
%% The grant an attach's Aname names among the names the host may reach, as its
%% owner and its number, and the tree it answers; error for any other name.
-type trees() :: fun((binary()) -> {ok, {pid(), pos_integer()}, Tree :: binary()} | error).
%% A message of the host; an owner's reply to a record; an owner's end.
-type event() :: {host, binary()}
               | {reply, reference(), term()}
               | {owner_down, pid()}.
-type effect() :: {host, binary()}
                | {record, pid(), reference(), tuple()}
                | {cancel, pid(), reference()}
                | {monitor, pid()}.

-doc """
A bridge with no session: `trees` finds a tree's grant, `ref` returns a
fresh reference at each call and `clock` the time now as `{Sec, Nsec}`;
`pool` bounds the fid table, and `requests` and `tags` set the bounds, 64
and twice the requests', for the tests.
""".
-spec new(#{trees := trees(), ref := fun(() -> reference()), clock := fun(() -> {non_neg_integer(), 0..999999999}),
            pool => pos_integer(), requests => pos_integer(), tags => pos_integer()}) -> bridge().
new(#{trees := Trees, ref := Ref, clock := Clock} = Options)
  when is_function(Trees, 1), is_function(Ref, 0), is_function(Clock, 0) ->
    Requests = maps:get(requests, Options, ?REQUESTS_MAX),
    #bridge{trees = Trees, ref = Ref, clock = Clock, pool = maps:get(pool, Options, ?DEFAULT_POOL),
            requests_max = Requests, tags_max = maps:get(tags, Options, 2 * Requests)}.

-doc "Takes one event; returns the next bridge and the effects to perform, in order.".
-spec step(event(), bridge()) -> {bridge(), [effect()]}.
step({host, _Bytes}, #bridge{version = {_, _, _}} = B) ->
    {count(versioning, B), []};
step({host, Bytes}, B) when is_binary(Bytes) ->
    settled(case erx_9p:decode(Bytes, msize(B)) of
                {ok, _Tag, Message} when element(1, Message) =:= reply ->
                    {count(not_request, B), []};
                {ok, Tag, Request} ->
                    admit(Tag, Request, B);
                {error, {malformed, Tag}} ->
                    refused(Tag, B);
                {error, _Reason} ->
                    {count(malformed, B), []}
            end);
step({reply, Ref, Reply}, B) ->
    settled(replied(Ref, Reply, B));
step({owner_down, Owner}, B) ->
    settled(owner_down(Owner, B)).

-doc """
Counts and sizes, for the inspector and the tests, never a name or a byte of
data. Every count of what is in flight is derived from the slot table.
""".
-spec info(bridge()) -> map().
info(#bridge{msize = Msize, fids = Fids, closing = Closing, counts = Counts} = B) ->
    (tally(B))#{msize => Msize, fids => map_size(Fids), closing => map_size(Closing), counts => Counts}.

%%% A message of the host

%% A message the codec refuses whose tag it could read, a walk naming ".." among
%% them: once a session is open and the tag is free, it is answered einval.
refused(Tag, #bridge{msize = Msize, slots = Slots} = B) when Msize =/= none, not is_map_key(Tag, Slots) ->
    B1 = count(malformed, B),
    {B1, [host(Tag, error, {error, einval}, B1)]};
refused(_Tag, B) ->
    {count(malformed, B), []}.

admit(Tag, _Request, #bridge{slots = Slots} = B) when is_map_key(Tag, Slots) ->
    {count(tag_in_use, B), []};
admit(Tag, {version, Msize, Version}, B) ->
    version(Tag, Msize, Version, B);
admit(Tag, Request, #bridge{msize = none} = B) ->
    %% 9P2000.L opens a session with version; nothing else is served before it.
    {B, [host(Tag, Request, {error, einval}, B)]};
admit(Tag, {auth, _, _, _, _} = Request, B) ->
    %% The host link's peer is trusted by its transport: auth is not served.
    {B, [host(Tag, Request, {error, enotsup}, B)]};
admit(Tag, {flush, Old}, #bridge{slots = Slots} = B) ->
    case Slots of
        #{Old := #request{}} -> flush(Tag, Old, B);
        #{Old := #flush{target = Target}} -> flush(Tag, Target, B);
        #{} -> {B, [host(Tag, flush, ok, B)]}
    end;
admit(Tag, Request, #bridge{slots = Slots, seq = Seq, tags_max = TagsMax, requests_max = RequestsMax} = B) ->
    #{tags := Tags, requests := Requests} = tally(B),
    if
        Tags >= TagsMax -> {count(tags_full, B), []};
        Requests >= RequestsMax, not ?ENDS_FID(Request) -> {B, [host(Tag, Request, {error, emfile}, B)]};
        true -> {B#bridge{slots = Slots#{Tag => #request{seq = Seq, edge = Request}}, seq = Seq + 1}, []}
    end.

%% A flush joins the chain of the request at Target and cancels it, once.
flush(Tag, Target, #bridge{slots = Slots, seq = Seq, tags_max = TagsMax} = B) when map_size(Slots) < TagsMax ->
    %% erx-seed: hostlink-9p-chain-order
    B1 = B#bridge{slots = Slots#{Tag => #flush{target = Target, seq = Seq}}, seq = Seq + 1},
    case map_get(Target, Slots) of
        #request{at = held, edge = Edge} when not ?ENDS_FID(Edge) ->
            %% Nothing of it has begun: it ends here, before its flush.
            {B1#bridge{slots = maps:remove(Target, B1#bridge.slots)}, [host(Target, Edge, {error, eintr}, B1)]};
        #request{at = {sent, Ref, Owner, _}, cancelled = false} = Request ->
            {B1#bridge{slots = (B1#bridge.slots)#{Target := Request#request{cancelled = true}}}, [{cancel, Owner, Ref}]};
        #request{} ->
            {B1, []}
    end;
flush(_Tag, _Target, B) ->
    {count(tags_full, B), []}.

%% A version below what 9P2000.L's peers accept is refused, the session as it
%% was; any other ends what is in flight and, once its records have ended,
%% every open, then opens a session (versioned/1).
version(Tag, Msize, _Version, B) when Msize < ?MSIZE_MIN ->
    {B, [host(Tag, version, {error, einval}, B)]};
version(Tag, Msize, Version, #bridge{slots = Slots} = B) ->
    Answer = case Version of
                 ?VERSION -> ?VERSION;
                 _ -> ?UNKNOWN
             end,
    Sent = maps:filter(fun(_, Slot) -> is_record(Slot, request) andalso Slot#request.at =/= held end, Slots),
    Cancels = [{cancel, Owner, Ref} || _ := #request{at = {sent, Ref, Owner, _}, cancelled = false} <- Sent],
    Abandoned = maps:map(fun(_, R) -> R#request{cancelled = true, abandoned = true} end, Sent),
    {B#bridge{slots = Abandoned, version = {Tag, min(Msize, ?MSIZE_MAX), Answer}}, Cancels}.

%%% Sending a request as its record

%% Each held request, in the order they came, goes once no earlier request
%% holds it; one the bridge refuses is answered here.
release(#bridge{slots = Slots} = B) ->
    Held = lists:sort([{Seq, Tag} || Tag := #request{at = held, seq = Seq} <- Slots]),
    lists:foldl(fun({_, Tag}, {Acc, Effects}) ->
                        case blocked(Tag, Acc) of
                            true ->
                                {Acc, Effects};
                            false ->
                                {Acc1, More} = released(Tag, Acc),
                                {Acc1, Effects ++ More}
                        end
                end, {B, []}, Held).

%% Whether an earlier unanswered request makes, replaces or ends a fid this
%% one names, or, for a clunk or a remove, names its fid at all.
blocked(Tag, #bridge{slots = Slots}) ->
    #request{seq = Seq, edge = Edge} = map_get(Tag, Slots),
    Named = fids(Edge),
    lists:any(fun(#request{seq = Earlier, edge = Before}) when Earlier < Seq ->
                      Waits = case ?ENDS_FID(Edge) of
                                  true -> fids(Before);
                                  false -> changes(Before)
                              end,
                      lists:any(fun(Fid) -> lists:member(Fid, Named) end, Waits);
                 (_) ->
                      false
              end, maps:values(Slots)).

fids(Edge) -> [Fid || {_, Fid} <- erx_9p:fids(Edge)].

changes({attach, Fid, _, _, _, _}) -> [Fid];
changes({walk, _, New, _}) -> [New];
changes({lopen, Fid, _}) -> [Fid];
changes({lcreate, Fid, _, _, _, _}) -> [Fid];
changes({clunk, Fid}) -> [Fid];
changes({remove, Fid}) -> [Fid];
changes(_) -> [].

released(Tag, #bridge{slots = Slots, owners = Owners, ref = Fresh} = B) ->
    #request{edge = Edge} = Request = map_get(Tag, Slots),
    case planned(Edge, B) of
        {send, Owner, Record, Fids} ->
            Ref = Fresh(),
            Watch = [{monitor, Owner} || not is_map_key(Owner, Owners)],
            {B#bridge{fids = Fids, owners = Owners#{Owner => true},
                      slots = Slots#{Tag := Request#request{at = {sent, Ref, Owner, Record}}}},
             Watch ++ [{record, Owner, Ref, Record}]};
        {error, _} = Refused ->
            {B#bridge{slots = maps:remove(Tag, Slots)}, [host(Tag, Edge, Refused, B)]}
    end.

%% The record a request sends, its owner and the fid table once it is sent,
%% or the error the bridge answers itself.
planned(Edge, B) ->
    try plan(Edge, B)
    catch
        throw:{refused, Posix} -> {error, Posix}
    end.

plan({attach, Fid, ?ERX_P9_NOFID, _Uname, Aname, _NUname}, #bridge{trees = Trees} = B) ->
    new_fid(Fid, B),
    case Trees(Aname) of
        {ok, {Owner, No}, _Tree} when is_pid(Owner), is_integer(No) ->
            {send, Owner, {open, ?TAG, {grant, No, [], nofollow}, none, [], 0}, made(Fid, Owner, B)};
        _ ->
            refuse(enoent)
    end;
plan({attach, _, _, _, _, _}, _B) ->
    %% auth is not served, so no afid names anything.
    refuse(einval);
plan({walk, Fid, New, Names}, #bridge{fids = Fids} = B) ->
    {Owner, N} = open_of(Fid, B),
    Made = case New of
               Fid -> Fids;
               _ -> new_fid(New, B), made(New, Owner, B)
           end,
    {send, Owner, {open, ?TAG, {open, N, Names, nofollow}, none, [], 0}, Made};
plan({lopen, Fid, Flags}, B) ->
    on([Fid], fun([N]) -> {open, ?TAG, {open, N, [], nofollow}, access(Flags), open_flags(Flags), 0} end, B);
plan({lcreate, Fid, Name, Flags, Mode, _Gid}, B) ->
    Create = [create | [excl || Flags band ?ERX_P9_O_EXCL =/= 0]],
    on([Fid], fun([N]) -> {open, ?TAG, {open, N, [Name], nofollow}, access(Flags), Create ++ open_flags(Flags),
                           Mode band ?ALLPERMS} end, B);
plan({clunk, Fid}, B) ->
    ended(Fid, on([Fid], fun([N]) -> {close, ?TAG, N} end, B));
plan({remove, Fid}, B) ->
    ended(Fid, on([Fid], fun([N]) -> {remove, ?TAG, N} end, B));
plan({rename, Fid, Dir, Name}, B) ->
    on([Fid, Dir], fun([N, D]) -> {rename_open, ?TAG, N, {open, D, [], nofollow}, Name} end, B);
plan({read, Fid, Offset, Count}, B) ->
    on([Fid], fun([N]) -> {read, ?TAG, N, Offset, min(Count, msize(B) - ?READ_FIXED)} end, B);
plan({write, Fid, Offset, Data}, B) ->
    on([Fid], fun([N]) -> {write, ?TAG, N, Offset, Data} end, B);
plan({readdir, Fid, Offset, Count}, B) ->
    on([Fid], fun([N]) -> {readdir, ?TAG, N, Offset, min(Count, msize(B) - ?READ_FIXED)} end, B);
plan({fsync, Fid, Datasync}, B) ->
    on([Fid], fun([N]) -> {fsync, ?TAG, N, Datasync =/= 0} end, B);
plan({getattr, Fid, _Mask}, B) ->
    on([Fid], fun([N]) -> {getattr, ?TAG, {open, N, [], nofollow}} end, B);
plan({setattr, Fid, Attr}, B) ->
    on([Fid], fun([N]) -> {setattr, ?TAG, {open, N, [], nofollow}, set_attr(Attr, B)} end, B);
plan({readlink, Fid}, B) ->
    on([Fid], fun([N]) -> {readlink, ?TAG, {open, N, [], nofollow}} end, B);
plan({statfs, Fid}, B) ->
    on([Fid], fun([N]) -> {statfs, ?TAG, {open, N, [], nofollow}} end, B);
plan({mkdir, Dir, Name, Mode, _Gid}, B) ->
    on([Dir], fun([D]) -> {mkdir, ?TAG, {open, D, [], nofollow}, Name, Mode band ?ALLPERMS, false} end, B);
plan({symlink, Dir, Name, Target, _Gid}, B) ->
    on([Dir], fun([D]) -> {symlink, ?TAG, {open, D, [], nofollow}, Name, Target} end, B);
plan({link, Dir, Fid, Name}, B) ->
    on([Fid, Dir], fun([N, D]) -> {link, ?TAG, {open, N, [], nofollow}, {open, D, [], nofollow}, Name} end, B);
plan({renameat, Dir, Name, ToDir, ToName}, B) ->
    on([Dir, ToDir], fun([D, T]) -> {rename, ?TAG, {open, D, [], nofollow}, Name, {open, T, [], nofollow}, ToName} end, B);
plan({unlinkat, Dir, Name, Flags}, B) ->
    on([Dir], fun([D]) -> {unlink, ?TAG, {open, D, [], nofollow}, Name, Flags =/= 0} end, B);
plan({lock, Fid, Type, Flags, Start, Length, ProcId, _ClientId}, B) ->
    Wait = Flags band ?LOCK_FLAGS_BLOCK =/= 0,
    on([Fid], fun([N]) -> {lock, ?TAG, N, lock_type(Type), Start, Length, ProcId, Wait} end, B);
plan({getlock, Fid, Type, Start, Length, ProcId, _ClientId}, B) ->
    on([Fid], fun([N]) -> {getlock, ?TAG, N, lock_type(Type), Start, Length, ProcId} end, B);
plan(_Request, _B) ->
    %% mknod and the extended attributes have no record an owner serves.
    refuse(enotsup).

%% A record on the opens of Fids, which must lie at one owner.
on(Fids, Build, #bridge{fids = Table} = B) ->
    Opens = [open_of(Fid, B) || Fid <- Fids],
    case lists:usort([Owner || {Owner, _} <- Opens]) of
        [Owner] -> {send, Owner, Build([N || {_, N} <- Opens]), Table};
        _ -> refuse(exdev)
    end.

%% A clunk or a remove ends its fid once sent, whatever its outcome.
ended(Fid, {send, Owner, Record, Fids}) -> {send, Owner, Record, maps:remove(Fid, Fids)}.

open_of(Fid, #bridge{fids = Fids}) ->
    case Fids of
        #{Fid := {Owner, N}} when is_integer(N) -> {Owner, N};
        #{} -> refuse(ebadf)
    end.

new_fid(Fid, #bridge{fids = Fids, pool = Pool}) ->
    if
        is_map_key(Fid, Fids) -> refuse(einval);
        %% erx-seed: hostlink-9p-pool
        map_size(Fids) >= Pool -> refuse(emfile);
        true -> ok
    end.

made(Fid, Owner, #bridge{fids = Fids}) -> Fids#{Fid => {Owner, pending}}.

refuse(Posix) -> throw({refused, Posix}).

access(Flags) ->
    case Flags band ?ERX_P9_O_ACCMODE of
        0 -> read;
        ?ERX_P9_O_WRONLY -> write;
        ?ERX_P9_O_RDWR -> rdwr;
        _ -> refuse(einval)
    end.

%% The open flags a record carries, from 9P2000.L's; O_NOFOLLOW is every place's, which
%% follows no link as a 9P2000.L walk never does, and others, Linux's own such as
%% O_LARGEFILE, change nothing an owner serves.
open_flags(Flags) ->
    [Flag || {Flag, Bits} <- [{trunc, ?ERX_P9_O_TRUNC}, {append, ?ERX_P9_O_APPEND}, {directory, ?ERX_P9_O_DIRECTORY},
                              {sync, ?ERX_P9_O_SYNC}],
             Flags band Bits =:= Bits].

lock_type(Type) ->
    case lists:keyfind(Type, 1, ?LOCK_TYPES) of
        {_, Atom} -> Atom;
        false -> refuse(einval)
    end.

%% The changes 9P2000.L's setattr names by its valid bits: a time is the one
%% given with its _SET bit, and now without it.
set_attr(#{valid := Valid, mode := Mode, uid := Uid, gid := Gid, size := Size, atime_sec := As, atime_nsec := An,
           mtime_sec := Ms, mtime_nsec := Mn}, #bridge{clock = Clock}) ->
    Time = fun(Set, _Sec, _Nsec) when Valid band Set =:= 0 -> Clock();
              (_Set, Sec, Nsec) -> {Sec, Nsec}
           end,
    Fields = [{?ERX_P9_SETATTR_VALID_MODE, mode, fun() -> Mode band ?ALLPERMS end},
              {?ERX_P9_SETATTR_VALID_UID, uid, fun() -> Uid end},
              {?ERX_P9_SETATTR_VALID_GID, gid, fun() -> Gid end},
              {?ERX_P9_SETATTR_VALID_SIZE, size, fun() -> Size end},
              {?ERX_P9_SETATTR_VALID_ATIME, atime, fun() -> Time(?ERX_P9_SETATTR_VALID_ATIME_SET, As, An) end},
              {?ERX_P9_SETATTR_VALID_MTIME, mtime, fun() -> Time(?ERX_P9_SETATTR_VALID_MTIME_SET, Ms, Mn) end}],
    maps:from_list([{Key, Value()} || {Bit, Key, Value} <- Fields, Valid band Bit =/= 0]).

%%% Replies of the owners

replied(Ref, Reply, #bridge{closing = Closing, slots = Slots} = B) ->
    case Closing of
        #{Ref := _} ->
            {B#bridge{closing = maps:remove(Ref, Closing)}, []};
        #{} ->
            case [Tag || Tag := #request{at = {sent, Sent, _, _}} <- Slots, Sent =:= Ref] of
                [Tag] -> answered(Tag, Reply, B);
                [] -> {count(stray_reply, B), []}
            end
    end.

%% A request's reply, held to its record; what it made or ended is entered,
%% and the host gets its answer unless the request was abandoned.
answered(Tag, Reply, #bridge{slots = Slots} = B) ->
    #request{edge = Edge, at = {sent, _, Owner, Record}, abandoned = Abandoned} = map_get(Tag, Slots),
    Checked = case erx_file_grammar:decode_reply(owner, Record, Reply) of
                  {ok, Held} -> Held;
                  {error, eio} -> {error, eio}
              end,
    {B1, Effects, Answer} = outcome(Edge, Owner, Record, Checked, B#bridge{slots = maps:remove(Tag, Slots)}),
    case Abandoned of
        true -> {B1, Effects};
        false -> {B1, Effects ++ [host(Tag, Edge, Answer, B1)]}
    end.

%% outcome(Edge, Owner, Record, Reply, B) -> {B, Effects, Answer}: an open made
%% enters the table under its fid, and one no fid names is closed.
outcome({attach, Fid, _, _, _, _}, Owner, _, {ok, N, [_ | _] = Qids}, B) ->
    {B1, Effects} = named(Fid, Owner, N, B),
    {B1, Effects, {ok, lists:last(Qids)}};
outcome({walk, _, New, Names}, Owner, _, {ok, N, Qids}, B) when length(Qids) =:= max(1, length(Names)) ->
    %% A clone's reply holds its start's qid, which Rwalk does not carry.
    {B1, Effects} = named(New, Owner, N, B),
    {B1, Effects, {ok, [Qid || Names =/= [], Qid <- Qids]}};
outcome({walk, _, _, _} = Edge, _, _, {walked, place, _, _, [_ | _] = Qids}, B) ->
    {unmade(Edge, B), [], {ok, Qids}};
outcome({lopen, Fid, _}, Owner, _, {ok, N, [_ | _] = Qids}, B) ->
    {B1, Effects} = named(Fid, Owner, N, B),
    {B1, Effects, {ok, lists:last(Qids), msize(B) - ?IOHDRSZ}};
outcome({lcreate, Fid, _, _, _, _}, Owner, _, {ok, N, [_ | _] = Qids}, B) ->
    {B1, Effects} = named(Fid, Owner, N, B),
    {B1, Effects, {ok, lists:last(Qids), msize(B) - ?IOHDRSZ}};
outcome(Edge, Owner, {open, _, _, _, _, _}, {ok, N, _}, B) ->
    %% An open whose qids its message cannot answer: closed, and eio.
    {B1, Effects} = closed(Owner, N, unmade(Edge, B)),
    {B1, Effects, {error, eio}};
outcome(Edge, _, {open, _, _, _, _, _}, Reply, B) ->
    {unmade(Edge, B), [], failed(Reply)};
outcome({remove, _}, Owner, {remove, _, N}, Reply, B) when Reply =/= ok ->
    %% A remove that failed leaves its open, which its fid's end closes.
    {B1, Effects} = closed(Owner, N, B),
    {B1, Effects, failed(Reply)};
outcome({getattr, _, _}, _, _, {ok, Attr}, B) ->
    {B, [], {ok, p9_attr(Attr)}};
outcome({readdir, _, _, _}, _, _, {ok, Entries}, B) ->
    {B, [], {ok, Entries}};
outcome({lock, _, _, _, _, _, _, _}, _, _, Reply, B) ->
    {B, [], case Reply of
                ok -> {ok, ?LOCK_SUCCESS};
                {error, eagain} -> {ok, ?LOCK_BLOCKED};
                _ -> failed(Reply)
            end};
outcome({getlock, _, _, _, _, _, ClientId}, _, _, {ok, Type, Start, Length, ProcId}, B) ->
    {Byte, _} = lists:keyfind(Type, 2, ?LOCK_TYPES),
    {B, [], {ok, Byte, Start, Length, ProcId band 16#ffffffff, ClientId}};
outcome(_Edge, _Owner, _Record, Reply, B) ->
    {B, [], Reply}.

%% A reply that is an error, or eio for a shape no 9P2000.L reply carries.
failed({error, _} = Error) -> Error;
failed(_) -> {error, eio}.

%% Fid names the open N at Owner; the open it named before, if any, is closed.
named(Fid, Owner, N, #bridge{fids = Fids} = B) ->
    B1 = B#bridge{fids = Fids#{Fid => {Owner, N}}},
    case Fids of
        #{Fid := {Was, Old}} when is_integer(Old) -> closed(Was, Old, B1);
        #{} -> {B1, []}
    end.

%% The new fid an attach or a walk to another fid did not make leaves the
%% table; a walk in place leaves its fid as it was.
unmade({attach, Fid, _, _, _, _}, B) -> unpend(Fid, B);
unmade({walk, Fid, Fid, _}, B) -> B;
unmade({walk, _, New, _}, B) -> unpend(New, B);
unmade(_Edge, B) -> B.

unpend(Fid, #bridge{fids = Fids} = B) ->
    case Fids of
        #{Fid := {_, pending}} -> B#bridge{fids = maps:remove(Fid, Fids)};
        #{} -> B
    end.

%% A close of an open no fid names, whose reply nobody awaits.
closed(Owner, N, #bridge{ref = Fresh, closing = Closing} = B) ->
    Ref = Fresh(),
    {B#bridge{closing = Closing#{Ref => Owner}}, [{record, Owner, Ref, {close, ?TAG, N}}]}.

%% A record's attributes as 9P2000.L's getattr carries them.
p9_attr(#{valid := Valid, atime := {As, An}, mtime := {Ms, Mn}, ctime := {Cs, Cn}, btime := {Bs, Bn}} = Attr) ->
    (maps:without([atime, mtime, ctime, btime], Attr))#{atime_sec => As, atime_nsec => An, mtime_sec => Ms,
                                                       mtime_nsec => Mn, ctime_sec => Cs, ctime_nsec => Cn,
                                                       btime_sec => Bs, btime_nsec => Bn,
                                                       valid => erx_file_grammar:flag_mask(p9_getattr_mask, Valid)}.


%% An owner that ended: each record of it in flight fails with eio, as its
%% reply would, and the fids and closes at it are forgotten.
owner_down(Owner, #bridge{slots = Slots, owners = Owners} = B) ->
    Mine = lists:sort([{Seq, Tag} || Tag := #request{at = {sent, _, O, _}, seq = Seq} <- Slots, O =:= Owner]),
    {B1, Effects} = lists:foldl(fun({_, Tag}, {Acc, Es}) ->
                                        {Acc1, More} = answered(Tag, {error, eio}, Acc),
                                        {Acc1, Es ++ More}
                                end, {B, []}, Mine),
    Fids = maps:filter(fun(_, {O, _}) -> O =/= Owner end, B1#bridge.fids),
    Closing = maps:filter(fun(_, O) -> O =/= Owner end, B1#bridge.closing),
    {B1#bridge{fids = Fids, owners = maps:remove(Owner, Owners), closing = Closing},
     [Effect || Effect <- Effects, element(2, Effect) =/= Owner]}.

%%% Settling

%% Every step ends here: held requests go once nothing earlier holds them, a
%% flush is answered once its request has been, and a version once nothing
%% is in flight.
settled({B, Effects}) ->
    {B1, Released} = release(B),
    {B2, Flushed} = flushes_answered(B1),
    {B3, Versioned} = versioned(B2),
    {B3, Effects ++ Released ++ Flushed ++ Versioned}.

%% The flushes whose request has been answered, in the order they came: each
%% after its request's own reply, which an earlier step or this one sent.
flushes_answered(#bridge{slots = Slots} = B) ->
    Done = lists:sort([{Seq, Tag} || Tag := #flush{target = Target, seq = Seq} <- Slots,
                                     %% erx-seed: hostlink-9p-flush-after-reply
                                     not pending(Target, Seq, Slots)]),
    B1 = B#bridge{slots = maps:without([Tag || {_, Tag} <- Done], Slots)},
    {B1, [host(Tag, flush, ok, B1) || {_, Tag} <- Done]}.

%% Whether the request a flush at Seq names is still unanswered: a tag reused
%% by a later request is not the one flushed.
pending(Target, Seq, Slots) ->
    case Slots of
        #{Target := #request{seq = Earlier}} -> Earlier < Seq;
        #{} -> false
    end.

versioned(#bridge{version = {Tag, Agreed, Answer}, slots = Slots, fids = Fids} = B) when map_size(Slots) =:= 0 ->
    {B1, Closes} = maps:fold(fun(_, {Owner, N}, {Acc, Es}) when is_integer(N) ->
                                     {Acc1, More} = closed(Owner, N, Acc),
                                     {Acc1, Es ++ More};
                                (_, _, Acc) ->
                                     Acc
                             end, {B#bridge{fids = #{}}, []}, Fids),
    Session = case Answer of
                  ?VERSION -> Agreed;
                  _ -> none
              end,
    B2 = B1#bridge{version = none, msize = Session},
    {B2, Closes ++ [host(Tag, version, {ok, Agreed, Answer}, B2)]};
versioned(B) ->
    {B, []}.

%%% Counts, all derived from the slot table

tally(#bridge{slots = Slots}) ->
    maps:fold(fun(_Tag, Slot, Acc) -> tallied(Slot, Acc) end,
              #{tags => map_size(Slots), requests => 0, flushes => 0, awaited => 0}, Slots).

tallied(#flush{}, Acc) ->
    bump(flushes, Acc);
tallied(#request{edge = Edge, at = At}, Acc) ->
    Counted = case ?ENDS_FID(Edge) of
                  true -> Acc;
                  false -> bump(requests, Acc)
              end,
    case At of
        held -> Counted;
        {sent, _, _, _} -> bump(awaited, Counted)
    end.

bump(Count, Counts) ->
    maps:update_with(Count, fun(N) -> N + 1 end, Counts).

%%% Helpers

msize(#bridge{msize = none}) -> ?MSIZE_MAX;
msize(#bridge{msize = Msize}) -> Msize.

%% Request's reply, or Operation's, in 9P2000.L's bytes within the session's
%% msize, or eio when it has no such bytes: a reply of the wrong shape or too
%% large.
host(Tag, Request, Reply, B) when is_tuple(Request) ->
    host(Tag, element(1, Request), Reply, B);
host(Tag, Operation, Reply, B) ->
    {host, try erx_9p:encode(Tag, {reply, Operation, Reply}, msize(B)) of
               {ok, Bytes} -> Bytes;
               {error, msize} -> erx_9p:encode(Tag, {reply, Operation, {error, eio}})
           catch
               error:badarg -> erx_9p:encode(Tag, {reply, Operation, {error, eio}})
           end}.

count(Why, #bridge{counts = Counts} = B) ->
    B#bridge{counts = maps:update_with(Why, fun(N) -> N + 1 end, 1, Counts)}.
