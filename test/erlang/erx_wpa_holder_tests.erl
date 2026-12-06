%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The key holder's core and its development process (docs/design-wifi.md,
%% "Credentials", "Where the holder runs" and Verification's erx_wpa_holder bullet), its
%% PSK half: each operation's answers, the fixed shapes, the 16 entries, the SAE-only
%% mark through a refused and a taken write, the `keys` file's round trip and each
%% rule of its decoder, and the process over a file in a directory of its own.
-module(erx_wpa_holder_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([log/2]).

-define(AA, <<2, 0, 0, 0, 0, 1>>).
-define(SPA, <<2, 0, 0, 0, 0, 2>>).
-define(ANONCE, <<1:256>>).
-define(SNONCE, <<2:256>>).

pmk(N) -> crypto:hash(sha256, <<"pmk", N:32>>).
ssid(N) -> <<"net", (integer_to_binary(N))/binary>>.

%% A request's step taken to its answer and next state: a publication's write
%% answered Write.
step(Request, State) -> step(Request, State, ok).
step(Request, State, Write) ->
    case erx_wpa_holder:request(Request, State) of
        {publish, _Bytes, Pending} -> erx_wpa_holder:published(Write, Pending);
        Reply -> Reply
    end.

answer(Request, State) -> element(2, step(Request, State)).
state(Request, State) -> element(3, step(Request, State)).

empty() ->
    {ok, State} = erx_wpa_holder:loaded(absent),
    State.

set(N) -> {wpa_admin, {set, #{ssid => ssid(N), pmk => pmk(N)}}}.
ptk(N, Akm) -> {wpa_key, {ptk, #{ssid => ssid(N), akm => Akm, aa => ?AA, spa => ?SPA, anonce => ?ANONCE,
                                  snonce => ?SNONCE}}}.
names(State) -> {ok, Names} = answer({wpa_key, names}, State), Names.
with(Ns) -> lists:foldl(fun(N, State) -> state(set(N), State) end, empty(), Ns).

set_then_ptk_derives_from_the_pmk_test() ->
    State = with([1]),
    ?assertEqual([#{ssid => ssid(1), psk => true, sae => false, identifier => none, mark => none}], names(State)),
    ?assertEqual({ok, erx_wpa_kdf:ptk(?ERX_IEEE80211_AKM_PSK, pmk(1), ?AA, ?SPA, ?ANONCE, ?SNONCE)}, answer(ptk(1, psk), State)),
    ?assertEqual({ok, erx_wpa_kdf:ptk(?ERX_IEEE80211_AKM_PSK_SHA256, pmk(1), ?AA, ?SPA, ?ANONCE, ?SNONCE)},
                 answer(ptk(1, psk_sha256), State)),
    ?assertEqual({error, no_secret}, answer(ptk(2, psk), State)),
    ?assertEqual({error, no_pmk}, answer(ptk(1, sae), State)).

full_at_16_test() ->
    State = with(lists:seq(1, ?ERX_WIFI_NETWORKS_MAX)),
    ?assertEqual(?ERX_WIFI_NETWORKS_MAX, length(names(State))),
    ?assertEqual({reply, {error, full}, State}, erx_wpa_holder:request(set(17), State)),
    %% A set of an SSID it holds replaces the entry, full or not.
    ?assertMatch({publish, _, _}, erx_wpa_holder:request({wpa_admin, {set, #{ssid => ssid(1), pmk => pmk(9)}}},
                                                         State)).

each_misshapen_request_is_refused_test() ->
    State = with([1]),
    Ptk = fun(Field, Value) ->
                  {wpa_key, {ptk, maps:put(Field, Value, #{ssid => ssid(1), akm => psk, aa => ?AA, spa => ?SPA,
                                                            anonce => ?ANONCE, snonce => ?SNONCE})}}
          end,
    Refused = [{wpa_admin, {set, #{ssid => <<>>, pmk => pmk(1)}}},
               {wpa_admin, {set, #{ssid => binary:copy(<<"a">>, 33), pmk => pmk(1)}}},
               {wpa_admin, {set, #{ssid => ssid(1), pmk => <<0:248>>}}},
               {wpa_admin, {set, #{ssid => ssid(1), pmk => <<0:264>>}}},
               {wpa_admin, {set, #{ssid => ssid(1)}}},
               {wpa_admin, {forget, <<>>}},
               {wpa_key, {mark, binary:copy(<<"a">>, 33)}},
               Ptk(aa, <<1:40>>), Ptk(spa, <<1:56>>), Ptk(anonce, <<1:248>>), Ptk(snonce, <<1:264>>),
               Ptk(akm, ft_psk), Ptk(ssid, <<>>),
               %% A bitstring of the right byte size, and a map with a key too many.
               {wpa_admin, {set, #{ssid => ssid(1), pmk => <<0:255>>}}},
               Ptk(aa, <<0:47>>), Ptk(snonce, <<0:255>>), Ptk(extra, 1),
               {wpa_admin, {set, #{ssid => ssid(1), pmk => pmk(1), extra => 1}}},
               %% Each facet takes only its own operations.
               {wpa_key, {set, #{ssid => ssid(2), pmk => pmk(2)}}},
               {wpa_key, {forget, ssid(1)}},
               {wpa_admin, names}, {wpa_admin, {mark, ssid(1)}}, {wpa_admin, element(2, ptk(1, psk))},
               names, {names}, {wpa_key, names, extra}, garbage],
    [?assertEqual({reply, {error, badarg}, State}, erx_wpa_holder:request(Request, State)) || Request <- Refused].

the_mark_is_kept_once_written_and_pending_until_then_test() ->
    State = with([1, 2]),
    ?assertEqual({error, no_entry}, answer({wpa_key, {mark, ssid(3)}}, State)),
    {reply, {ok, Refused}, Pending} = step({wpa_key, {mark, ssid(1)}}, State, {error, eio}),
    ?assertMatch([#{ssid := <<"net1">>, mark := pending}, #{mark := none}], Refused),
    %% The mark holds in memory although unwritten: PSK is refused at once.
    ?assertEqual({error, sae_only}, answer(ptk(1, psk), Pending)),
    ?assertMatch([#{mark := pending} | _], names(Pending)),
    %% A later write carries it: a mark of an entry already marked, or a set.
    {reply, {ok, Again}, Kept} = step({wpa_key, {mark, ssid(1)}}, Pending),
    ?assertMatch([#{mark := kept}, #{mark := none}], Again),
    ?assertMatch([#{mark := kept} | _], names(state(set(2), Pending))),
    %% A kept mark asks for no write.
    ?assertMatch({reply, {ok, _}, Kept}, erx_wpa_holder:request({wpa_key, {mark, ssid(1)}}, Kept)),
    ?assertEqual({error, sae_only}, answer(ptk(1, psk), Kept)).

set_keeps_the_mark_and_forget_drops_it_test() ->
    Marked = state({wpa_key, {mark, ssid(1)}}, with([1])),
    Replaced = state({wpa_admin, {set, #{ssid => ssid(1), pmk => pmk(5)}}}, Marked),
    ?assertMatch([#{mark := kept}], names(Replaced)),
    ?assertEqual({error, sae_only}, answer(ptk(1, psk), Replaced)),
    Forgotten = state({wpa_admin, {forget, ssid(1)}}, Replaced),
    ?assertEqual([], names(Forgotten)),
    ?assertMatch([#{mark := none}], names(state(set(1), Forgotten))),
    %% Forgetting what is not held writes nothing.
    ?assertEqual({reply, ok, Forgotten}, erx_wpa_holder:request({wpa_admin, {forget, ssid(1)}}, Forgotten)).

an_unwritten_change_changes_nothing_test() ->
    State = with([1]),
    ?assertEqual({reply, {error, unavailable}, State}, step(set(2), State, {error, enospc})),
    ?assertEqual({reply, {error, unavailable}, State}, step({wpa_admin, {forget, ssid(1)}}, State, {error, eio})).

%% A write whose rename went through but whose directory sync failed left the new file in
%% place, its durability unknown: the change is taken, as the file has it, and answered
%% `eio`, so no later change writes back what it replaced; a mark stays `pending`, to be
%% written again.
a_change_renamed_but_not_synced_is_taken_and_answered_eio_test() ->
    Unsynced = {error, {unsynced, eio}},
    {reply, {error, eio}, Forgot} = step({wpa_admin, {forget, ssid(1)}}, with([1, 2]), Unsynced),
    ?assertEqual([ssid(2)], [Ssid || #{ssid := Ssid} <- names(Forgot)]),
    {publish, Bytes, _} = erx_wpa_holder:request(set(3), Forgot),
    {ok, Read} = erx_wpa_holder:loaded(Bytes),
    ?assertEqual([ssid(2), ssid(3)], [Ssid || #{ssid := Ssid} <- names(Read)]),
    {reply, {error, eio}, Replaced} = step({wpa_admin, {set, #{ssid => ssid(2), pmk => pmk(9)}}}, Forgot, Unsynced),
    ?assertEqual({ok, erx_wpa_arith:ptk(psk, pmk(9), ?AA, ?SPA, ?ANONCE, ?SNONCE)}, answer(ptk(2, psk), Replaced)),
    ?assertMatch({reply, {ok, [#{mark := pending}]}, _}, step({wpa_key, {mark, ssid(2)}}, Replaced, Unsynced)).

an_unavailable_holder_answers_unavailable_test() ->
    State = erx_wpa_holder:unavailable(),
    [?assertEqual({reply, {error, unavailable}, State}, erx_wpa_holder:request(Request, State))
     || Request <- [{wpa_key, names}, {wpa_key, {mark, ssid(1)}}, ptk(1, psk), set(1),
                    {wpa_admin, {forget, ssid(1)}}, garbage]].

%%% The file

%% An SAE entry's bytes, as only the holder's SAE half makes one.
sae_entry(Ssid, Id) ->
    erx_abi_packed:encode(wpa_keys_entry,
                          #{ssid_length => byte_size(Ssid), ssid => pad(Ssid, 32), marked => 1, has_pmk => 0,
                            has_pt => 1, pmk => <<0:256>>, pt => <<4, 7:512>>,
                            identifier_length => byte_size(Id), identifier => pad(Id, 64)}).
pad(Bytes, Size) -> <<Bytes/binary, 0:((Size - byte_size(Bytes)) * 8)>>.
header(Count) -> erx_abi_packed:encode(wpa_keys_header, #{magic => ?ERX_WPA_KEYS_MAGIC, count => Count}).

a_file_of_16_entries_round_trips_test() ->
    State = state({wpa_key, {mark, ssid(3)}}, with(lists:seq(1, ?ERX_WIFI_NETWORKS_MAX))),
    Bytes = erx_wpa_holder:encode(State),
    ?assertEqual(?ERX_WPA_KEYS_HEADER_SIZE + 16 * ?ERX_WPA_KEYS_ENTRY_SIZE, byte_size(Bytes)),
    {ok, Read} = erx_wpa_holder:loaded(Bytes),
    ?assertEqual(names(State), names(Read)),
    ?assertEqual(answer(ptk(7, psk), State), answer(ptk(7, psk), Read)),
    ?assertEqual(Bytes, erx_wpa_holder:encode(Read)).

a_file_keeps_sae_secrets_and_their_marks_test() ->
    Bytes = <<(header(2))/binary, (sae_entry(<<"a">>, <<>>))/binary, (sae_entry(<<"b">>, <<"id">>))/binary>>,
    {ok, Read} = erx_wpa_holder:loaded(Bytes),
    ?assertEqual(Bytes, erx_wpa_holder:encode(Read)),
    ?assertEqual([#{ssid => <<"a">>, psk => false, sae => true, identifier => none, mark => kept},
                  #{ssid => <<"b">>, psk => false, sae => true, identifier => <<"id">>, mark => kept}],
                 names(Read)),
    ?assertEqual({error, sae_only}, answer({wpa_key, {ptk, #{ssid => <<"a">>, akm => psk, aa => ?AA, spa => ?SPA,
                                                             anonce => ?ANONCE, snonce => ?SNONCE}}}, Read)).

each_malformed_file_fails_with_its_rule_test() ->
    Good = erx_wpa_holder:encode(with([1, 2])),
    Entry = sae_entry(<<"a">>, <<"id">>),
    Set = fun(Offset, Byte) -> <<(binary:part(Entry, 0, Offset))/binary, Byte,
                                 (binary:part(Entry, Offset + 1, byte_size(Entry) - Offset - 1))/binary>> end,
    One = fun(Record) -> <<(header(1))/binary, Record/binary>> end,
    Cases = [{short, <<1, 2, 3>>},
             {magic, <<0:32, (binary:part(Good, 4, byte_size(Good) - 4))/binary>>},
             {too_many, <<(header(17))/binary, (binary:copy(Entry, 17))/binary>>},
             {length, binary:part(Good, 0, byte_size(Good) - 1)},
             {length, <<Good/binary, 0>>},
             {length, <<(header(3))/binary, (binary:part(Good, 8, byte_size(Good) - 8))/binary>>},
             {ssid, One(Set(?ERX_WPA_KEYS_ENTRY_OFF_SSID_LENGTH, 0))},
             {ssid, One(Set(?ERX_WPA_KEYS_ENTRY_OFF_SSID_LENGTH, 40))},
             {identifier, One(Set(?ERX_WPA_KEYS_ENTRY_OFF_IDENTIFIER_LENGTH, 65))},
             {no_secret, One(Set(?ERX_WPA_KEYS_ENTRY_OFF_HAS_PT, 0))},
             {duplicate, <<(header(2))/binary, Entry/binary, Entry/binary>>},
             {form, One(Set(?ERX_WPA_KEYS_ENTRY_OFF_SSID + 5, $x))},
             {form, One(Set(?ERX_WPA_KEYS_ENTRY_OFF_MARKED, 2))},
             {form, One(Set(?ERX_WPA_KEYS_ENTRY_OFF_PMK, 1))},
             {form, One(Set(?ERX_WPA_KEYS_ENTRY_OFF_IDENTIFIER + 3, 1))},
             {form, <<(header(2))/binary, (sae_entry(<<"b">>, <<>>))/binary, Entry/binary>>}],
    [?assertEqual({Rule, {error, Rule}}, {Rule, erx_wpa_holder:loaded(Bytes)}) || {Rule, Bytes} <- Cases].

%%% The process

process_test_() ->
    {foreach, fun setup/0, fun cleanup/1,
     [fun a_change_survives_a_restart/1, fun a_file_that_does_not_decode_makes_it_unavailable/1,
      fun a_holder_started_before_its_tree_never_writes_it/1, fun the_holder_is_sensitive/1]}.

setup() ->
    Dir = filename:join(filename:basedir(user_cache, "erx_wpa_holder_tests"),
                        integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_path(Dir),
    {ok, Handler} = capture(),
    #{dir => Dir, path => filename:join(Dir, "keys"), handler => Handler}.

cleanup(#{dir := Dir, handler := Handler}) ->
    stop(),
    ok = file:del_dir_r(Dir),
    logger:remove_handler(Handler).

start(Path) ->
    {ok, Pid} = erx_wifi_keys_dev:start_link(Path),
    unlink(Pid),
    Pid.

stop() ->
    case whereis(erx_wifi_keys_dev) of
        undefined -> ok;
        Pid -> gen_server:stop(Pid)
    end.

%% The holder is sensitive from its init on (docs/design-wifi.md, "What diagnostics carry"):
%% process_info/2 reads none of its dictionary, which proc_lib fills for any other process.
the_holder_is_sensitive(#{path := Path}) ->
    ?_assertEqual({dictionary, []}, process_info(start(Path), dictionary)).

a_change_survives_a_restart(#{path := Path}) ->
    start(Path),
    ok = call(set(1)),
    {ok, _} = call({wpa_key, {mark, ssid(1)}}),
    stop(),
    start(Path),
    Names = call({wpa_key, names}),
    {ok, Mode} = file:read_file_info(Path),
    [?_assertMatch({ok, [#{ssid := <<"net1">>, psk := true, mark := kept}]}, Names),
     ?_assertEqual(8#600, element(8, Mode) band 8#777),
     ?_assertEqual({error, badarg}, call({wpa_key, {set, #{ssid => ssid(2), pmk => pmk(2)}}}))].

a_file_that_does_not_decode_makes_it_unavailable(#{path := Path, handler := Handler}) ->
    Bytes = <<(erx_wpa_holder:encode(with([1])))/binary, 0>>,
    ok = file:write_file(Path, Bytes),
    start(Path),
    Answers = [call(Request) || Request <- [{wpa_key, names}, ptk(1, psk), set(2)]],
    Events = events(Handler),
    [?_assertEqual(lists:duplicate(3, {error, unavailable}), Answers),
     ?_assertMatch([_], [Event || Event <- Events, nomatch =/= string:find(Event, "not taken (length)")]),
     ?_assertEqual(nomatch, binary:match(term_to_binary(Events), [pmk(1), pmk(2)]))].

%% The data-loss rule (docs/design-wifi.md, "Where the holder runs"): a holder started
%% before the wifi/ tree is mounted finds no directory, which is not an empty file, so
%% it answers unavailable, never an empty list, and a later set cannot replace the keys
%% file the mount then shows with one of its own.
a_holder_started_before_its_tree_never_writes_it(#{dir := Dir, handler := Handler}) ->
    Tree = filename:join(Dir, "wifi"),
    start(filename:join(Tree, "keys")),
    Before = call({wpa_key, names}),
    Kept = erx_wpa_holder:encode(with([1])),
    ok = file:make_dir(Tree),
    ok = file:write_file(filename:join(Tree, "keys"), Kept),
    Answer = call(set(2)),
    Events = events(Handler),
    [?_assertEqual({error, unavailable}, Before),
     ?_assertEqual({error, unavailable}, Answer),
     ?_assertEqual({ok, Kept}, file:read_file(filename:join(Tree, "keys"))),
     ?_assertMatch([_], [Event || Event <- Events, nomatch =/= string:find(Event, "not taken (no_tree)")]),
     ?_assertEqual(nomatch, binary:match(term_to_binary(Events), [pmk(1), pmk(2)]))].

%% A logger handler that sends this process each event as formatted text.
capture() ->
    Id = list_to_atom("erx_wpa_holder_capture_" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = logger:add_handler(Id, erx_wpa_holder_tests, #{config => #{to => self()}}),
    {ok, Id}.

events(_Handler) ->
    receive
        {logged, Text} -> [Text | events(_Handler)]
    after 200 -> []
    end.

%% The handler's callback.
log(#{msg := Msg, meta := Meta} = Event, #{config := #{to := To}}) ->
    Text = case Msg of
               {Format, Args} when is_list(Format) -> io_lib:format(Format, Args);
               {string, String} -> String;
               {report, Report} -> io_lib:format("~p", [Report])
           end,
    To ! {logged, lists:flatten(io_lib:format("~ts ~p", [Text, maps:without([time, gl, pid], Meta)]))},
    _ = Event,
    ok.

%% A core request through the process's entry for its facet.
call({wpa_key, Operation}) -> erx_wifi_keys_dev:request(Operation);
call({wpa_admin, Operation}) -> erx_wifi_keys_dev:admin(Operation).

%% A `set`, which carries a PMK alone, keeps the entry's SAE secret and its identifier,
%% in memory and in the file, so giving a network's PSK never loses its SAE secret.
a_set_keeps_the_entrys_sae_secret_test() ->
    {ok, Read} = erx_wpa_holder:loaded(<<(header(1))/binary, (sae_entry(<<"a">>, <<"id">>))/binary>>),
    Set = state({wpa_admin, {set, #{ssid => <<"a">>, pmk => pmk(1)}}}, Read),
    Expected = [#{ssid => <<"a">>, psk => true, sae => true, identifier => <<"id">>, mark => kept}],
    ?assertEqual(Expected, names(Set)),
    {ok, Reread} = erx_wpa_holder:loaded(erx_wpa_holder:encode(Set)),
    ?assertEqual(Expected, names(Reread)).
