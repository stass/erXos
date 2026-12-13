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
words a chunk. Only this module knows the representation.
""".

-export([from_list/1, segments/1, get/2, put/3, fold/3, to_list/1]).
-export_type([sit/0]).

%% Entries a chunk holds: about the square root of a large card's segment
%% count, so the chunk and the tuple of chunks an update copies are of a
%% size (128 and 240 words at 30 k segments).
-define(CHUNK, 128).

-doc "The SIT: its chunks of entries, in segment order.".
-opaque sit() :: tuple().

-doc "The SIT of Entries, the main segments' entries in segment order.".
-spec from_list([erx_f2fs_codec:sit_entry()]) -> sit().
from_list(Entries) -> list_to_tuple(chunks(Entries)).

chunks([]) -> [];
chunks(Entries) ->
    {Chunk, Rest} = take(?CHUNK, Entries, []),
    [list_to_tuple(Chunk) | chunks(Rest)].

take(N, [Entry | Rest], Taken) when N > 0 -> take(N - 1, Rest, [Entry | Taken]);
take(_N, Rest, Taken) -> {lists:reverse(Taken), Rest}.

-doc "The number of main segments the SIT describes.".
-spec segments(sit()) -> non_neg_integer().
segments({}) -> 0;
segments(Sit) -> (tuple_size(Sit) - 1) * ?CHUNK + tuple_size(element(tuple_size(Sit), Sit)).

-doc "Segment Segno's entry; Segno must be below segments/1.".
-spec get(non_neg_integer(), sit()) -> erx_f2fs_codec:sit_entry().
get(Segno, Sit) -> element(Segno rem ?CHUNK + 1, element(Segno div ?CHUNK + 1, Sit)).

-doc "The SIT with Entry for segment Segno, which must be below segments/1.".
-spec put(non_neg_integer(), erx_f2fs_codec:sit_entry(), sit()) -> sit().
put(Segno, Entry, Sit) ->
    Chunk = Segno div ?CHUNK + 1,
    setelement(Chunk, Sit, setelement(Segno rem ?CHUNK + 1, element(Chunk, Sit), Entry)).

-doc "Fun(Segno, Entry, Acc) folded over every segment in segment order.".
-spec fold(fun((non_neg_integer(), erx_f2fs_codec:sit_entry(), Acc) -> Acc), Acc, sit()) -> Acc.
fold(Fun, Acc, Sit) -> fold_chunks(Fun, Acc, Sit, 1).

fold_chunks(_Fun, Acc, Sit, I) when I > tuple_size(Sit) -> Acc;
fold_chunks(Fun, Acc, Sit, I) ->
    fold_chunks(Fun, fold_chunk(Fun, Acc, element(I, Sit), (I - 1) * ?CHUNK, 1), Sit, I + 1).

fold_chunk(_Fun, Acc, Chunk, _Base, K) when K > tuple_size(Chunk) -> Acc;
fold_chunk(Fun, Acc, Chunk, Base, K) ->
    fold_chunk(Fun, Fun(Base + K - 1, element(K, Chunk), Acc), Chunk, Base, K + 1).

-doc "Every segment's entry, in segment order.".
-spec to_list(sit()) -> [erx_f2fs_codec:sit_entry()].
to_list(Sit) -> lists:append([tuple_to_list(Chunk) || Chunk <- tuple_to_list(Sit)]).
