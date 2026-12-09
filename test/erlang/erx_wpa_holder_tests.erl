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

set(N) -> {wpa_admin, {set, #{ssid => ssid(N), pmk => pmk(N), sae => none}}}.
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
    ?assertMatch({publish, _, _}, erx_wpa_holder:request({wpa_admin, {set, #{ssid => ssid(1), pmk => pmk(9), sae => none}}},
                                                         State)).

each_misshapen_request_is_refused_test() ->
    State = with([1]),
    Ptk = fun(Field, Value) ->
                  {wpa_key, {ptk, maps:put(Field, Value, #{ssid => ssid(1), akm => psk, aa => ?AA, spa => ?SPA,
                                                            anonce => ?ANONCE, snonce => ?SNONCE})}}
          end,
    Refused = [{wpa_admin, {set, #{ssid => <<>>, pmk => pmk(1), sae => none}}},
               {wpa_admin, {set, #{ssid => binary:copy(<<"a">>, 33), pmk => pmk(1), sae => none}}},
               {wpa_admin, {set, #{ssid => ssid(1), pmk => <<0:248>>, sae => none}}},
               {wpa_admin, {set, #{ssid => ssid(1), pmk => <<0:264>>, sae => none}}},
               {wpa_admin, {set, #{ssid => ssid(1)}}},
               {wpa_admin, {forget, <<>>}},
               {wpa_key, {mark, binary:copy(<<"a">>, 33)}},
               Ptk(aa, <<1:40>>), Ptk(spa, <<1:56>>), Ptk(anonce, <<1:248>>), Ptk(snonce, <<1:264>>),
               Ptk(akm, ft_psk), Ptk(ssid, <<>>),
               %% A bitstring of the right byte size, and a map with a key too many.
               {wpa_admin, {set, #{ssid => ssid(1), pmk => <<0:255>>, sae => none}}},
               Ptk(aa, <<0:47>>), Ptk(snonce, <<0:255>>), Ptk(extra, 1),
               {wpa_admin, {set, #{ssid => ssid(1), pmk => pmk(1), sae => none, extra => 1}}},
               %% Each facet takes only its own operations.
               {wpa_key, {set, #{ssid => ssid(2), pmk => pmk(2), sae => none}}},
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
    Replaced = state({wpa_admin, {set, #{ssid => ssid(1), pmk => pmk(5), sae => none}}}, Marked),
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
    {reply, {error, eio}, Replaced} = step({wpa_admin, {set, #{ssid => ssid(2), pmk => pmk(9), sae => none}}}, Forgot, Unsynced),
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
     ?_assertEqual({error, badarg}, call({wpa_key, {set, #{ssid => ssid(2), pmk => pmk(2), sae => none}}}))].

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
call({wpa_admin, _Operation} = Request) -> gen_server:call(erx_wifi_keys_dev, Request).

%% A `set` replaces both of an entry's secrets and keeps its mark: a PMK alone leaves it
%% no SAE secret, in memory and in the file.
a_set_replaces_both_secrets_and_keeps_the_mark_test() ->
    {ok, Read} = erx_wpa_holder:loaded(<<(header(1))/binary, (sae_entry(<<"a">>, <<"id">>))/binary>>),
    Set = state({wpa_admin, {set, #{ssid => <<"a">>, pmk => pmk(1), sae => none}}}, Read),
    Expected = [#{ssid => <<"a">>, psk => true, sae => false, identifier => none, mark => kept}],
    ?assertEqual(Expected, names(Set)),
    {ok, Reread} = erx_wpa_holder:loaded(erx_wpa_holder:encode(Set)),
    ?assertEqual(Expected, names(Reread)).

%%% SAE's secret half, over the tree's crypto (test/fixtures/sae_crypto.rb), against the
%%% tests' model, erx_sae_peer, as the access point.

-define(PASSWORD, <<"mekmitasdigoat">>).
%% r, the order of P-256's group.
-define(R, binary:decode_unsigned(element(4, crypto:ec_curve(secp256r1)))).

%% The SAE secret of `set`: the hashed values of SSID N's password, with an identifier.
sae(N, Id) ->
    {ok, {U1, U2}} = erx_wpa_secret:sae(?PASSWORD, ssid(N), Id),
    #{u1 => U1, u2 => U2, identifier => Id}.
sae_set(N, Pmk) -> {wpa_admin, {set, #{ssid => ssid(N), pmk => Pmk, sae => sae(N, none)}}}.
model_pt(N) -> {ok, {U1, U2}} = erx_wpa_secret:sae(?PASSWORD, ssid(N), none), erx_sae_peer:pt(U1, U2).

commit(N) -> {wpa_key, {sae_commit, #{ssid => ssid(N), spa => ?SPA, aa => ?AA}}}.
key(N, Scalar, Element, Rejected) ->
    {wpa_key, {sae_key, #{ssid => ssid(N), scalar => Scalar, element => Element, rejected => Rejected}}}.

%% An entropy seam that answers the given draws in turn, then nothing.
draws(Draws) ->
    Self = self(),
    Ref = make_ref(),
    [Self ! {Ref, Draw} || Draw <- Draws],
    fun(64) -> receive {Ref, Draw} -> Draw after 0 -> <<>> end end.
draw(Rand, Mask) -> <<Rand:256, Mask:256>>.

with_draws(Request, Draws, State) ->
    case erx_wpa_holder:request(Request, draws(Draws), State) of
        {publish, _Bytes, Pending} -> erx_wpa_holder:published(ok, Pending);
        Reply -> Reply
    end.

%% The access point's commit, from its own pair, and its KCK and PMK over the station's.
ap(N, StaScalar, StaElement, Rejected) ->
    {Pwe, Scalar, Element} = erx_sae_peer:commit(model_pt(N), ?AA, ?SPA, <<5:256>>, <<7:256>>),
    {Kck, Pmk} = erx_sae_peer:key(Pwe, <<5:256>>, Scalar, binary:decode_unsigned(StaScalar),
                                  erx_sae_peer:point(StaElement), Rejected),
    #{scalar => <<Scalar:256>>, element => erx_sae_peer:encode(Element), kck => Kck, pmk => Pmk}.

%% A full exchange with the model's access point, with and without a Rejected Groups
%% list: the commit is the model's for the same draw, both sides agree on the KCK and
%% the PMK, and SAE's PTK is from that PMK.
an_sae_exchange_agrees_with_the_access_point_test_() ->
    [fun() -> exchange(Rejected) end || Rejected <- [<<>>, <<20:16/little, 21:16/little>>]].

exchange(Rejected) ->
    Set = state(sae_set(1, none), empty()),
    ?assertEqual([#{ssid => ssid(1), psk => false, sae => true, identifier => none, mark => none}], names(Set)),
    {reply, {ok, Scalar, Element}, Committed} = with_draws(commit(1), [draw(11, 13)], Set),
    {_Pwe, ModelScalar, ModelElement} = erx_sae_peer:commit(model_pt(1), ?SPA, ?AA, <<11:256>>, <<13:256>>),
    ?assertEqual({<<ModelScalar:256>>, erx_sae_peer:encode(ModelElement)}, {Scalar, Element}),
    ?assertEqual({error, no_pmk}, answer(ptk(1, sae), Committed)),
    #{scalar := ApScalar, element := ApElement, kck := Kck, pmk := Pmk} = ap(1, Scalar, Element, Rejected),
    {reply, {ok, Kck}, Keyed} = step(key(1, ApScalar, ApElement, Rejected), Committed),
    ?assertEqual({ok, erx_wpa_kdf:ptk(?ERX_IEEE80211_AKM_SAE, Pmk, ?AA, ?SPA, ?ANONCE, ?SNONCE)},
                 answer(ptk(1, sae), Keyed)),
    ?assertEqual({error, no_commit}, answer(key(1, ApScalar, ApElement, Rejected), Keyed)),
    ?assertEqual({error, no_pmk}, answer(ptk(2, sae), state(sae_set(2, none), Keyed))),
    %% A set of the SSID's secrets ends its exchange, whatever it carries.
    ?assertEqual({error, no_pmk}, answer(ptk(1, sae), state(sae_set(1, pmk(1)), Keyed))),
    %% A new commit replaces the exchange, and the forgotten network keeps none.
    ?assertEqual({error, no_pmk}, answer(ptk(1, sae), element(3, with_draws(commit(1), [draw(3, 4)], Keyed)))),
    ?assertEqual({error, no_pmk}, answer(ptk(1, sae), state({wpa_admin, {forget, ssid(1)}}, Keyed))).

%% A draw whose scalar is 1, or whose `rand` or `mask` is out of range, is drawn again;
%% at the hundredth the holder answers `unavailable` and changes nothing.
a_bad_draw_is_drawn_again_up_to_the_hundredth_test() ->
    Set = state(sae_set(1, none), empty()),
    {_Pwe, ModelScalar, _} = erx_sae_peer:commit(model_pt(1), ?SPA, ?AA, <<11:256>>, <<13:256>>),
    ?assertMatch({reply, {ok, <<ModelScalar:256>>, _}, _},
                 with_draws(commit(1), [draw(2, ?R - 1), draw(1, 5), draw(5, ?R), draw(11, 13)], Set)),
    ?assertEqual({reply, {error, unavailable}, Set}, with_draws(commit(1), lists:duplicate(100, draw(0, 0)), Set)),
    ?assertEqual({reply, {error, unavailable}, Set}, with_draws(commit(1), [], Set)).

%% The peer's element off the curve, or one that puts K at infinity, is `bad_element`
%% and changes nothing: the exchange goes on to the peer's genuine commit.
a_bad_element_changes_nothing_test() ->
    Set = state(sae_set(1, none), empty()),
    {reply, {ok, Scalar, Element}, Committed} = with_draws(commit(1), [draw(11, 13)], Set),
    #{scalar := ApScalar, element := ApElement, kck := Kck} = ap(1, Scalar, Element, <<>>),
    <<X:256, Y:256>> = ApElement,
    OffCurve = <<X:256, (Y bxor 1):256>>,
    %% K is rand times (s x PWE + E): an element of -(s x PWE) puts it at infinity.
    Pwe = erx_sae_peer:pwe(model_pt(1), ?SPA, ?AA),
    Cancel = erx_sae_peer:encode(erx_sae_peer:neg(erx_sae_peer:mul(binary:decode_unsigned(ApScalar), Pwe))),
    [?assertEqual({reply, {error, bad_element}, Committed}, step(key(1, ApScalar, Bad, <<>>), Committed))
     || Bad <- [OffCurve, Cancel, <<0:512>>]],
    [?assertEqual({reply, {error, bad_element}, Committed}, step(key(1, <<S:256>>, ApElement, <<>>), Committed))
     || S <- [0, 1, ?R, ?R + 1]],
    ?assertMatch({reply, {ok, Kck}, _}, step(key(1, ApScalar, ApElement, <<>>), Committed)).

%% A commit needs the SSID's SAE secret; a key needs that SSID's commit.
sae_needs_its_secret_and_its_commit_test() ->
    State = state(sae_set(2, none), with([1])),
    ?assertEqual({error, no_secret}, element(2, with_draws(commit(1), [draw(11, 13)], State))),
    ?assertEqual({error, no_secret}, element(2, with_draws(commit(3), [draw(11, 13)], State))),
    ?assertEqual({error, no_commit}, answer(key(2, <<9:256>>, <<0:512>>, <<>>), State)),
    {reply, {ok, _, _}, Committed} = with_draws(commit(2), [draw(11, 13)], State),
    ?assertEqual({error, no_commit}, answer(key(1, <<9:256>>, <<0:512>>, <<>>), Committed)),
    ?assertEqual({error, no_pmk}, answer(ptk(2, sae), Committed)).

%% `set` with an SAE secret keeps PT and the identifier, in memory and in the file, and
%% a PMK beside it; a set of the wrong shape is refused.
a_set_keeps_pt_and_its_identifier_test() ->
    Set = state({wpa_admin, {set, #{ssid => ssid(1), pmk => pmk(1), sae => sae(1, <<"id">>)}}}, empty()),
    Expected = [#{ssid => ssid(1), psk => true, sae => true, identifier => <<"id">>, mark => none}],
    ?assertEqual(Expected, names(Set)),
    {ok, Reread} = erx_wpa_holder:loaded(erx_wpa_holder:encode(Set)),
    ?assertEqual(Expected, names(Reread)),
    ?assertMatch({reply, {ok, _, _}, _}, with_draws(commit(1), [draw(11, 13)], Reread)),
    #{u1 := U1, u2 := U2} = sae(1, none),
    Refused = [{set, #{ssid => ssid(1), pmk => none, sae => none}},
               {set, #{ssid => ssid(1), pmk => none, sae => #{u1 => U1, u2 => binary:part(U2, 0, 47), identifier => none}}},
               {set, #{ssid => ssid(1), pmk => none, sae => #{u1 => U1, u2 => U2, identifier => <<>>}}},
               {set, #{ssid => ssid(1), pmk => none, sae => #{u1 => U1, u2 => U2,
                                                             identifier => binary:copy(<<"i">>, 65)}}},
               {set, #{ssid => ssid(1), pmk => none, sae => #{u1 => U1, u2 => U2}}}],
    [?assertEqual({reply, {error, badarg}, Set}, erx_wpa_holder:request({wpa_admin, R}, Set)) || R <- Refused].

%% The SAE operations' fixed shapes: an address, a scalar or an element of another
%% length, an odd or overlong Rejected Groups list, or another facet's request.
each_misshapen_sae_request_is_refused_test() ->
    {reply, {ok, _, _}, State} = with_draws(commit(1), [draw(11, 13)], state(sae_set(1, none), empty())),
    Key = fun(Field, Value) ->
                  {wpa_key, {sae_key, maps:put(Field, Value, #{ssid => ssid(1), scalar => <<9:256>>,
                                                                element => <<0:512>>, rejected => <<>>})}}
          end,
    Refused = [{wpa_key, {sae_commit, #{ssid => ssid(1), spa => <<1:40>>, aa => ?AA}}},
               {wpa_key, {sae_commit, #{ssid => ssid(1), spa => ?SPA, aa => ?AA, extra => 1}}},
               {wpa_key, {sae_commit, #{ssid => <<>>, spa => ?SPA, aa => ?AA}}},
               {wpa_admin, {sae_commit, #{ssid => ssid(1), spa => ?SPA, aa => ?AA}}},
               Key(scalar, <<9:248>>), Key(element, <<0:504>>), Key(rejected, <<19:8>>),
               Key(rejected, binary:copy(<<19, 0>>, 128)), Key(extra, 1)],
    [?assertEqual({reply, {error, badarg}, State}, erx_wpa_holder:request(Request, State)) || Request <- Refused].
