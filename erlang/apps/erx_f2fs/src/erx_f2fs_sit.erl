%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs_sit).
-moduledoc """
The SIT in memory (docs/design-f2fs.md, "The SIT in memory"): each main
segment's entry by its segment number, from 0. It is a tuple of chunks of
128 entries, the last chunk holding the rest, so changing one entry
copies one chunk and the tuple of chunks, about 370 words on a volume of
60 GiB (30 k segments), where one flat tuple would copy every entry; a
read is two element/2 calls, and a fold in segment order allocates a few
words a chunk. Beside the chunks the table keeps how many of its entries
have no valid block: put/3 changes the count by what the entry it
replaces and the one it puts say, so the count is a fact of the table,
which empty/1 answers without a walk. It also keeps the segments put/3
changed since the table was built or last written, the entries the next
checkpoint writes: put/3 records its segment itself, so no entry changes
unrecorded, and changed/1 answers them. Only this module knows the
representation.
""".

-export([from_list/1, segments/1, empty/1, changed/1, written/1, get/2, put/3, fold/3, to_list/1]).

-export_type([sit/0]).

%% Entries a chunk holds: about the square root of a large card's segment
%% count, so the chunk and the tuple of chunks an update copies are of a
%% size (128 and 240 words at 30 k segments).
-define(CHUNK, 128).

-doc """
The SIT: how many of its entries have no valid block, the segments put/3
changed since it was built or last written, and its chunks of entries in
segment order.
""".
-opaque sit() :: {non_neg_integer(), ordsets:ordset(non_neg_integer()), tuple()}.

-doc "The SIT of Entries, the main segments' entries in segment order, with no segment changed.".
-spec from_list([erx_f2fs_codec:sit_entry()]) -> sit().
from_list(Entries) ->
    {lists:sum([no_valid_block(maps:get(valid_blocks, Entry)) || Entry <- Entries]), [],
     list_to_tuple(chunks(Entries))}.

chunks([]) -> [];
chunks(Entries) ->
    {Chunk, Rest} = take(?CHUNK, Entries, []),
    [list_to_tuple(Chunk) | chunks(Rest)].

take(N, [Entry | Rest], Taken) when N > 0 -> take(N - 1, Rest, [Entry | Taken]);
take(_N, Rest, Taken) -> {lists:reverse(Taken), Rest}.

-doc "The number of main segments the SIT describes.".
-spec segments(sit()) -> non_neg_integer().
segments({_Empty, _Changed, {}}) -> 0;
segments({_Empty, _Changed, Chunks}) -> (tuple_size(Chunks) - 1) * ?CHUNK + tuple_size(element(tuple_size(Chunks), Chunks)).

-doc "How many segments have no valid block.".
-spec empty(sit()) -> non_neg_integer().
empty({Empty, _Changed, _Chunks}) -> Empty.

-doc "The segments put/3 changed since the SIT was built or last written, in order.".
-spec changed(sit()) -> ordsets:ordset(non_neg_integer()).
changed({_Empty, Changed, _Chunks}) -> Changed.

-doc "The SIT once a checkpoint has written its changed entries: none changed.".
-spec written(sit()) -> sit().
written({Empty, _Changed, Chunks}) -> {Empty, [], Chunks}.

-doc "Segment Segno's entry; Segno must be below segments/1.".
-spec get(non_neg_integer(), sit()) -> erx_f2fs_codec:sit_entry().
get(Segno, {_Empty, _Changed, Chunks}) -> element(Segno rem ?CHUNK + 1, element(Segno div ?CHUNK + 1, Chunks)).

-doc "The SIT with Entry for segment Segno, which must be below segments/1, and Segno changed.".
-spec put(non_neg_integer(), erx_f2fs_codec:sit_entry(), sit()) -> sit().
put(Segno, #{valid_blocks := Valid} = Entry, {Empty, Changed, Chunks} = Sit) ->
    #{valid_blocks := Was} = get(Segno, Sit),
    Chunk = Segno div ?CHUNK + 1,
    {Empty + no_valid_block(Valid) - no_valid_block(Was),
     ordsets:add_element(Segno, Changed),
     setelement(Chunk, Chunks, setelement(Segno rem ?CHUNK + 1, element(Chunk, Chunks), Entry))}.

%% 1 for an entry of Valid valid blocks when it has none, else 0.
no_valid_block(0) -> 1;
no_valid_block(_Valid) -> 0.

-doc "Fun(Segno, Entry, Acc) folded over every segment in segment order.".
-spec fold(fun((non_neg_integer(), erx_f2fs_codec:sit_entry(), Acc) -> Acc), Acc, sit()) -> Acc.
fold(Fun, Acc, {_Empty, _Changed, Chunks}) -> fold_chunks(Fun, Acc, Chunks, 1).

fold_chunks(_Fun, Acc, Chunks, I) when I > tuple_size(Chunks) -> Acc;
fold_chunks(Fun, Acc, Chunks, I) ->
    fold_chunks(Fun, fold_chunk(Fun, Acc, element(I, Chunks), (I - 1) * ?CHUNK, 1), Chunks, I + 1).

fold_chunk(_Fun, Acc, Chunk, _Base, K) when K > tuple_size(Chunk) -> Acc;
fold_chunk(Fun, Acc, Chunk, Base, K) ->
    fold_chunk(Fun, Fun(Base + K - 1, element(K, Chunk), Acc), Chunk, Base, K + 1).

-doc "Every segment's entry, in segment order.".
-spec to_list(sit()) -> [erx_f2fs_codec:sit_entry()].
to_list({_Empty, _Changed, Chunks}) -> lists:append([tuple_to_list(Chunk) || Chunk <- tuple_to_list(Chunks)]).
