%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of erx_wpa_holder (tools/fuzz/erx_wpa_holder.rb; docs/design-wifi.md,
%% "Untrusted input", fuzz_wpa_holder), over its two inputs:
%%
%% - requests: sequences of both facets' operations, well formed and not, over SSIDs
%%   from a pool larger than the holder's 16 entries, each publication written or
%%   refused at random. No step raises; a misshapen request is refused `badarg` and
%%   changes nothing; the holder never holds more than 16 entries; a written file reads
%%   back as the state it was written from; and no answer but a `ptk`'s carries a byte
%%   string of a held PMK or PT (WF5).
%% - the `keys` file: files of random entries, PSK and SAE, then mutated (bytes
%%   flipped, lengths and the count set to random values, the file cut, extended or an
%%   entry repeated). loaded/1 answers {ok, _} or {error, Rule} and never raises, and an
%%   accepted file holds at most 16 entries, each within its lengths, and is the file
%%   its state writes.
-module(erx_wpa_holder_fuzz).
-export([run/1]).

-include("generated/erx_abi.hrl").

-define(ROUNDS, 3000).
-define(STEPS, 40).
-define(SSIDS, 20).

run([Seed]) ->
    rand:seed(exsss, {11, 4, list_to_integer(Seed)}),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), file_round() =:= accepted]),
    [request_round() || _ <- lists:seq(1, ?ROUNDS)],
    case Accepted >= ?ROUNDS div 20 of
        true -> io:format("fuzz: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]);
        false -> error({too_few_accepted, Accepted})
    end.

%%% Requests

request_round() ->
    {ok, State} = erx_wpa_holder:loaded(file(rand:uniform(?ERX_WIFI_NETWORKS_MAX + 1) - 1)),
    lists:foldl(fun(_, Held) -> step(Held) end, State, lists:seq(1, ?STEPS)).

step(State) ->
    Request = request(),
    {Answer, Next} = case guarded(fun() -> erx_wpa_holder:request(Request, State) end) of
                         {reply, A, S} ->
                             {A, S};
                         {publish, Bytes, Pending} ->
                             Write = oneof([ok, ok, {error, eio}]),
                             {reply, A, S} = erx_wpa_holder:published(Write, Pending),
                             Write =:= ok andalso check(reads_back(Bytes, S), written_file_reads_back, Request),
                             {A, S}
                     end,
    check(Answer =/= {error, badarg} orelse Next =:= State, refusal_changes_nothing, Request),
    check(length(names(Next)) =< ?ERX_WIFI_NETWORKS_MAX, at_most_16_entries, Request),
    check(is_ptk(Request) orelse no_secret_in(Answer, secrets(State) ++ secrets(Next)), no_key_in_an_answer,
          Request),
    check(is_forget(Request) orelse marks_only_tighten(names(State), names(Next)), marks_only_tighten, Request),
    Next.

reads_back(Bytes, State) ->
    {ok, Read} = erx_wpa_holder:loaded(Bytes),
    names(Read) =:= names(State).

names(State) ->
    case erx_wpa_holder:request({wpa_key, names}, State) of
        {reply, {ok, Names}, State} -> Names;
        {reply, {error, unavailable}, State} -> []
    end.

is_ptk({wpa_key, {ptk, _}}) -> true;
is_ptk(_) -> false.

is_forget({wpa_admin, {forget, _}}) -> true;
is_forget(_) -> false.

%% Short of a `forget`, every marked entry stays, its mark as tight or tighter.
marks_only_tighten(Before, After) ->
    Marks = maps:from_list([{Ssid, Mark} || #{ssid := Ssid, mark := Mark} <- After]),
    lists:all(fun(#{mark := none}) -> true;
                 (#{ssid := Ssid, mark := Mark}) -> rank(maps:get(Ssid, Marks, none)) >= rank(Mark)
              end, Before).

rank(none) -> 0;
rank(pending) -> 1;
rank(kept) -> 2.

%% Every PMK and PT the state's file holds.
secrets(State) ->
    Bytes = erx_wpa_holder:encode(State),
    <<_:?ERX_WPA_KEYS_HEADER_SIZE/binary, Body/binary>> = Bytes,
    lists:append([[Pmk || HasPmk =:= 1] ++ [Pt || HasPt =:= 1]
                  || <<Record:?ERX_WPA_KEYS_ENTRY_SIZE/binary>> <= Body,
                     #{pmk := Pmk, pt := Pt, has_pmk := HasPmk, has_pt := HasPt} <-
                         [erx_abi_packed:decode(wpa_keys_entry, Record)]]).

no_secret_in(Answer, Secrets) ->
    Printed = term_to_binary(Answer),
    lists:all(fun(Secret) -> binary:match(Printed, Secret) =:= nomatch end, Secrets).

request() ->
    Ssid = ssid(),
    case rand:uniform(10) of
        1 -> {wpa_key, names};
        2 -> {wpa_key, {mark, Ssid}};
        N when N =< 4 -> {wpa_key, {ptk, #{ssid => Ssid, akm => oneof([psk, psk_sha256, sae]), aa => bytes(6),
                                            spa => bytes(6), anonce => bytes(32), snonce => bytes(32)}}};
        N when N =< 7 -> {wpa_admin, {set, #{ssid => Ssid, pmk => bytes(32), sae => none}}};
        8 -> {wpa_admin, {forget, Ssid}};
        _ -> misshapen(Ssid)
    end.

misshapen(Ssid) ->
    oneof([{wpa_admin, {set, #{ssid => Ssid, pmk => bytes(oneof([0, 31, 33, 64])), sae => none}}},
           {wpa_admin, {set, #{ssid => oneof([<<>>, bytes(33)]), pmk => bytes(32), sae => none}}},
           {wpa_key, {set, #{ssid => Ssid, pmk => bytes(32), sae => none}}},
           {wpa_key, {forget, Ssid}},
           {wpa_admin, names},
           {wpa_admin, {mark, Ssid}},
           {wpa_key, {ptk, #{ssid => Ssid, akm => oneof([psk, ft, 2]), aa => bytes(oneof([5, 6, 7])),
                              spa => bytes(6), anonce => bytes(oneof([31, 32])), snonce => bytes(32)}}},
           {wpa_key, {mark, oneof([<<>>, bytes(33), 7])}},
           {wpa_admin, {forget, [Ssid]}},
           bytes(rand:uniform(40)),
           {wpa_key, {sae_commit, Ssid}},
           %% A bitstring of a field's byte size, and a map with a key too many.
           {wpa_admin, {set, #{ssid => Ssid, pmk => <<(bytes(31))/binary, 0:7>>, sae => none}}},
           {wpa_key, {ptk, #{ssid => Ssid, akm => psk, aa => <<(bytes(5))/binary, 0:7>>, spa => bytes(6),
                              anonce => bytes(32), snonce => <<(bytes(31))/binary, 0:1>>}}},
           {wpa_admin, {set, #{ssid => Ssid, pmk => bytes(32), sae => none, id => none}}}]).

ssid() -> <<"n", (integer_to_binary(rand:uniform(?SSIDS)))/binary>>.

%%% The file

file_round() ->
    Clean = file(rand:uniform(?ERX_WIFI_NETWORKS_MAX + 1) - 1),
    Bytes = case rand:uniform(8) of
                1 -> Clean;
                _ -> mutate(Clean, rand:uniform(3))
            end,
    case guarded(fun() -> erx_wpa_holder:loaded(Bytes) end) of
        {ok, State} ->
            Names = names(State),
            check(length(Names) =< ?ERX_WIFI_NETWORKS_MAX, at_most_16_entries, Bytes),
            check(lists:all(fun within_lengths/1, Names), within_lengths, Bytes),
            check(erx_wpa_holder:encode(State) =:= Bytes, accepted_file_is_its_encoding, Bytes),
            accepted;
        {error, Rule} when is_atom(Rule) ->
            refused
    end.

within_lengths(#{ssid := Ssid, identifier := Id}) ->
    byte_size(Ssid) >= 1 andalso byte_size(Ssid) =< ?ERX_IEEE80211_SSID_MAX andalso
        (Id =:= none orelse (byte_size(Id) >= 1 andalso byte_size(Id) =< ?ERX_SAE_PASSWORD_IDENTIFIER_MAX)).

%% A well-formed file of Count entries, in SSID order.
file(Count) ->
    Ssids = lists:usort([ssid() || _ <- lists:seq(1, Count)]),
    Header = erx_abi_packed:encode(wpa_keys_header, #{magic => ?ERX_WPA_KEYS_MAGIC, count => length(Ssids)}),
    iolist_to_binary([Header | [entry(Ssid) || Ssid <- Ssids]]).

entry(Ssid) ->
    {HasPmk, HasPt} = oneof([{1, 0}, {0, 1}, {1, 1}]),
    Id = case HasPt of
             1 -> bytes(oneof([0, 1, 64]));
             0 -> <<>>
         end,
    erx_abi_packed:encode(wpa_keys_entry,
                          #{ssid_length => byte_size(Ssid), ssid => pad(Ssid, 32), marked => rand:uniform(2) - 1,
                            has_pmk => HasPmk, has_pt => HasPt, pmk => pad(secret(HasPmk, 32), 32),
                            pt => pad(secret(HasPt, 65), 65), identifier_length => byte_size(Id),
                            identifier => pad(Id, 64)}).

secret(1, Size) -> bytes(Size);
secret(0, _Size) -> <<>>.

mutate(Bytes, 0) ->
    Bytes;
mutate(Bytes, N) ->
    Size = byte_size(Bytes),
    Mutated = case rand:uniform(6) of
                  1 when Size > 0 -> put_byte(Bytes, rand:uniform(Size) - 1, rand:uniform(256) - 1);
                  2 when Size > ?ERX_WPA_KEYS_HEADER_SIZE -> entry_length(Bytes);
                  3 when Size > ?ERX_WPA_KEYS_HEADER_OFF_COUNT -> put_byte(Bytes, ?ERX_WPA_KEYS_HEADER_OFF_COUNT, oneof([0, 1, 16, 17, 255]));
                  4 when Size > 0 -> binary:part(Bytes, 0, rand:uniform(Size) - 1);
                  5 -> <<Bytes/binary, (bytes(oneof([1, ?ERX_WPA_KEYS_ENTRY_SIZE])))/binary>>;
                  _ when Size >= ?ERX_WPA_KEYS_HEADER_SIZE + ?ERX_WPA_KEYS_ENTRY_SIZE ->
                      <<Bytes/binary, (binary:part(Bytes, ?ERX_WPA_KEYS_HEADER_SIZE, ?ERX_WPA_KEYS_ENTRY_SIZE))/binary>>;
                  _ -> Bytes
              end,
    mutate(Mutated, N - 1).

%% An entry's SSID or identifier length set to a value near or past its bound.
entry_length(Bytes) ->
    Entries = (byte_size(Bytes) - ?ERX_WPA_KEYS_HEADER_SIZE) div ?ERX_WPA_KEYS_ENTRY_SIZE,
    Base = ?ERX_WPA_KEYS_HEADER_SIZE + ?ERX_WPA_KEYS_ENTRY_SIZE * (rand:uniform(max(Entries, 1)) - 1),
    Field = oneof([?ERX_WPA_KEYS_ENTRY_OFF_SSID_LENGTH, ?ERX_WPA_KEYS_ENTRY_OFF_IDENTIFIER_LENGTH]),
    case Base + Field < byte_size(Bytes) of
        true -> put_byte(Bytes, Base + Field, oneof([0, 31, 32, 33, 63, 64, 65, 200, 255]));
        false -> Bytes
    end.

put_byte(Bytes, Offset, Byte) ->
    <<Before:Offset/binary, _, After/binary>> = Bytes,
    <<Before/binary, Byte, After/binary>>.

%%% Helpers

pad(Bytes, Size) -> <<Bytes/binary, 0:((Size - byte_size(Bytes)) * 8)>>.
bytes(N) -> crypto:strong_rand_bytes(N).
oneof(List) -> lists:nth(rand:uniform(length(List)), List).

guarded(Fun) ->
    try
        Fun()
    catch
        Class:Reason:Stack -> error({crash, Class, Reason, Stack})
    end.

check(true, _Property, _Input) -> ok;
check(false, Property, Input) -> error({Property, Input}).
