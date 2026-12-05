%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_prog_listing).
-moduledoc """
The pages of a native program's directory listing (docs/design-programs.md,
"Listing a directory"), as pure decisions the open-file description
(erx_file_description) carries out: where a page comes from, what of a
provider's page the program sees, and the page's bytes, packed as 9P2000.L
packs a readdir's entries, each its qid, its offset, its type and its name.

A listing is the provider's entries, less each whose name is a mount point
of the program's table directly below the directory, which hides it, then
an entry of kind directory for each such mount point, mount point i of k at
the offset 2^62 + i, which no provider gives (docs/design-files.md,
"Listings across mounts"). A provider's entry at an offset of 2^62 or more
is `eoverflow`, and one whose name is empty, longer than `NAME_MAX`, or holds a
NUL or a "/" is `eio`, before the position moves. A position from 2^62 up is answered from the mount points
after it and asks no provider, and so is every position of a directory of
the empty root, which has no provider.

A page whose every entry was hidden is no end: the provider is asked again
from its last entry's offset, at most once more for each mount point, since
each such page hides at least one; a provider that hides more is `eio`.
Only the provider's empty page ends its part, so a `Count` below one entry
of the largest shape, `entry_max/0`, is refused before any page is asked.

The release and an EROFS image have no server: the description reads such a
directory whole once for each open, since neither changes, keeps it as a
tuple, and takes its pages as a server answers them (`local_page/3`), entry i
at the offset i, so their listings take the same steps and a page costs only
its own entries.

A mount entry's qid is the one a stat of its mount point answers, whose path
is the inode the program's `stat` gives as `st_ino`, so `d_ino` and `st_ino`
agree; the description asks those stats only for the mount points a page
takes (`{mounts, First, Names}`), and gives a path of 0 where a stat answers
no inode, as at a name of the empty root, or none by its deadline.
""".

-include("generated/erx_abi.hrl").

-export([entry_max/0, start/3, provider_page/4, local_page/3, mount_page/3]).
-export_type([entry/0, step/0]).

-define(MOUNT_BASE, (1 bsl 62)).

%% A 9P2000.L readdir entry as erx_file_remote decodes it: its qid, the offset
%% after it, its type and its name.
-type entry() :: {qid(), non_neg_integer(), byte(), binary()}.
-type qid() :: {byte(), non_neg_integer(), non_neg_integer()}.
%% What the description does next: ask the provider for a page from Offset, or
%% find the qids of Names, the mount points from the First on that the page
%% takes, and take their page (mount_page/3), or answer the page's bytes and
%% move the position, or answer the end, 0 bytes with the position where it
%% was, or answer an error.
-type step() :: {ask, non_neg_integer()} | {mounts, pos_integer(), [binary(), ...]}
              | {page, binary(), non_neg_integer()} | eof | {error, eoverflow | eio}.

-doc "The bytes of one packed entry of the largest shape, a 255-byte name: the least `Count` a readdir takes.".
-spec entry_max() -> pos_integer().
entry_max() -> ?ERX_P9_DIRENT_FIXED + ?ERX_NAME_MAX.

-doc """
A page's first step at `Position` for `Count` bytes, with `Below` the mount
points directly below the directory, in the table's order, and `Provider`
whether the directory has one (a directory of the empty root has none).
""".
-spec start(non_neg_integer(), pos_integer(), {boolean(), [binary()]}) -> step().
start(Position, _Count, {true, _Below}) when Position < ?MOUNT_BASE ->
    {ask, Position};
start(Position, Count, {_, Below}) ->
    mounts(Position, Count, Below).

-doc """
The step after the provider answered `Entries` to the `Asked`th request of
this page (1 for the first), for `Count` bytes, with `Below` the mount points
directly below the directory.
""".
-spec provider_page([entry()], pos_integer(), pos_integer(), [binary()]) -> step().
provider_page([], _Asked, Count, Below) ->
    mounts(0, Count, Below);
provider_page(Entries, Asked, Count, Below) ->
    case {lists:any(fun({_, Offset, _, _}) -> Offset >= ?MOUNT_BASE end, Entries),
          lists:all(fun({_, _, _, Name}) -> named(Name) end, Entries)} of
        {true, _} -> {error, eoverflow};
        {false, false} -> {error, eio};
        {false, true} -> shown([E || {_, _, _, Name} = E <- Entries, not lists:member(Name, Below)],
                                Entries, Asked, Count, Below)
    end.

%% Whether a provider's name is one a directory may hold.
named(Name) ->
    byte_size(Name) >= 1 andalso byte_size(Name) =< ?ERX_NAME_MAX andalso
        binary:match(Name, [<<0>>, <<"/">>]) =:= nomatch.

shown([], _Entries, Asked, _Count, Below) when Asked > length(Below) ->
    {error, eio};
shown([], Entries, _Asked, _Count, _Below) ->
    {_, Last, _, _} = lists:last(Entries),
    {ask, Last};
shown(Kept, _Entries, _Asked, Count, _Below) ->
    packed(Kept, Count).

%% The mount entries after Position, from mount point First on, as many as a page
%% of Count bytes takes, or the end.
mounts(Position, Count, Below) ->
    First = max(Position - ?MOUNT_BASE, 0) + 1,
    Points = list_to_tuple(Below),
    case taken(First, Count, fun(I) -> ?ERX_P9_DIRENT_FIXED + byte_size(element(I, Points)) end, tuple_size(Points)) of
        [] -> eof;
        Taken -> {mounts, First, [element(I, Points) || I <- Taken]}
    end.

-doc """
The page of the mount entries from mount point `First` on, for `Count` bytes,
with `Named` each such mount point's name and qid, in the order of `Below`:
mount point i a directory at 2^62 + i, as many as fit.
""".
-spec mount_page(pos_integer(), pos_integer(), [{binary(), qid()}]) -> step().
mount_page(First, Count, Named) ->
    packed([{Qid, ?MOUNT_BASE + I, ?ERX_P9_DT_DIR, Name} || {I, {Name, Qid}} <- lists:enumerate(First, Named)], Count).

-doc """
The entries a server would answer a readdir from `Offset` for `Count` bytes,
of a directory read whole as the tuple `Entries`, each its qid, its dirent
type and its name: entry i (from 1) at the offset i, those after `Offset` that
fit, and none past the last, reached by index, so a page costs its own entries.
""".
-spec local_page(tuple(), non_neg_integer(), pos_integer()) -> [entry()].
local_page(Entries, Offset, Count) ->
    Size = fun(I) -> ?ERX_P9_DIRENT_FIXED + byte_size(element(3, element(I, Entries))) end,
    [{Qid, I, Type, Name} || I <- taken(Offset + 1, Count, Size, tuple_size(Entries)),
                             {Qid, Type, Name} <- [element(I, Entries)]].

%% The indices from First to at most Last of the items a page of Count bytes
%% takes, Size(I) the packed bytes of item I. The first is taken even when it
%% does not fit, so the page it makes is eio (packed/2), never an empty page
%% that reads as the end.
taken(First, _Count, _Size, Last) when First > Last ->
    [];
taken(First, Count, Size, Last) ->
    [First | fitting(First + 1, Count - Size(First), Size, Last)].

fitting(I, Left, Size, Last) when I =< Last ->
    case Size(I) of
        Bytes when Bytes =< Left -> [I | fitting(I + 1, Left - Bytes, Size, Last)];
        _ -> []
    end;
fitting(_I, _Left, _Size, _Last) ->
    [].

%% The entries that fit Count, in order, and the last one's offset; a first
%% entry that does not fit is a provider's page larger than it was asked for.
packed(Entries, Count) ->
    case pack(Entries, Count, <<>>, none) of
        {<<>>, none} -> {error, eio};
        {Bytes, Last} -> {page, Bytes, Last}
    end.

pack([{{QType, QVersion, QPath}, Offset, Type, Name} | Rest], Count, Acc, Last) ->
    Entry = <<QType:8, QVersion:32/little, QPath:64/little, Offset:64/little, Type:8,
              (byte_size(Name)):16/little, Name/binary>>,
    case byte_size(Acc) + byte_size(Entry) =< Count of
        true -> pack(Rest, Count, <<Acc/binary, Entry/binary>>, Offset);
        false -> {Acc, Last}
    end;
pack([], _Count, Acc, Last) ->
    {Acc, Last}.
