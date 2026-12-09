%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The differential test against hostapd and wpa_supplicant 2.12.1
%% (docs/design-wifi.md, "Verification", "Differential against independent
%% implementations"). Each fixture of test/wifi/oracle, which
%% test/wifi/oracle/generate.rb cuts from a recording, is played through the join
%% machine, erx_wifi_join, with the access point's frames fed in and the recorded
%% SNonce injected through the step's random bytes; every frame the machine sends must
%% equal the station's recorded one byte for byte, and every key it derives or installs
%% the recorded one. The key holder's answers are computed here by the code `wlankey`
%% and the holder run: a PSK's PMK and SAE's hashed values by erx_wpa_secret, every PTK
%% by erx_wpa_kdf, and SAE's KCK and PMK from the recorded K by erx_wpa_arith.
%%
%% Each comparison prints one line, `oracle RUN STATUS NAME`, where STATUS is
%%   pass     erXos's code gives the recorded value;
%%   model    test/erlang/erx_sae_peer.erl, the tests' SAE model, gives it, because
%%            erXos's code for it runs only over crypto's SAE NIF, which the host's
%%            OTP lacks: PT, PWE and keyseed;
%%   pending  the fixture's own `pending` line: the recording cannot support it;
%%   known    a documented difference, with where it is recorded (known/0);
%%   fail     anything else.
%% A known count that no longer differs fails too, so known/0 shrinks as that gap
%% closes. SAE's own commit frame is compared only in its header, since its scalar and
%% element come from the recording (the fixture's `pending sae_commit`). SAE's PT and
%% PWE through crypto's NIF are test/host/crypto_sae_test.rb's, since the host's OTP
%% has no SAE NIF.
-module(erx_wifi_oracle_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

%% The documented differences: what erXos does not do that the recording does, and
%% where that is recorded.
known() ->
    #{{indication, transition_disable, <<"01">>} =>
          "erx_wifi_join reports no Transition Disable (docs/track/network-stack.dl, \"The 4-way handshake\")",
      rsn_element_difference =>
          "the station sends erx_ieee80211_rsn_station, wpa_supplicant a PMKID count and BIP-CMAC-128 too (docs/design-wifi.md, \"The RSN element difference\")",
      hunting_and_pecking =>
          "the station offers hash-to-element only (docs/design-wifi.md, W5; erx_sae.erl)"}.

oracle_test_() ->
    Dir = os:getenv("ERX_WIFI_ORACLE"),
    Runs = lists:sort(filelib:wildcard("*.txt", Dir)),
    ?assertNotEqual([], Runs),
    {timeout, 300, [{Run, fun() -> run(filename:join(Dir, Run)) end} || Run <- Runs]}.

%% ---- The fixture ----

read(Path) ->
    {ok, Text} = file:read_file(Path),
    [fact(binary:split(Line, <<" ">>, [global]))
     || <<First, _/binary>> = Line <- binary:split(Text, <<"\n">>, [global, trim_all]), First =/= $#].

fact([<<"run">>, Name]) -> {run, Name};
fact([<<"param">>, Name, Value]) -> {param, binary_to_atom(Name), Value};
fact([<<"join">>, N]) -> {join, binary_to_integer(N)};
fact([<<"inject">>, <<"snonce">>, Hex]) -> {snonce, binary:decode_hex(Hex)};
fact([<<"frame">>, N, Dir, Kind, Hex]) -> {frame, binary_to_integer(N), Dir, Kind, binary:decode_hex(Hex)};
fact([<<"expect">>, <<"install">>, <<"ptk">>, Count]) -> {count, pairwise, binary_to_integer(Count)};
fact([<<"expect">>, <<"install">>, Kind, Id, Count]) ->
    {count, {binary_to_atom(Kind), binary_to_integer(Id)}, binary_to_integer(Count)};
fact([<<"expect">>, <<"indication">>, Name, Value, Count]) ->
    {count, {indication, binary_to_atom(Name), Value}, binary_to_integer(Count)};
fact([<<"expect">>, Kind, Id, Hex]) -> {expect, {binary_to_atom(Kind), binary_to_integer(Id)}, binary:decode_hex(Hex)};
fact([<<"expect">>, Name, Hex]) -> {expect, binary_to_atom(Name), binary:decode_hex(Hex)};
fact([<<"pending">>, Name | Reason]) -> {pending, Name, lists:join(" ", Reason)}.

%% The facts of each join, in order: those after each `join` line up to the next.
joins(Facts) ->
    lists:reverse(lists:foldl(fun({join, _}, Acc) -> [[] | Acc];
                                 (Fact, [Current | Acc]) -> [Current ++ [Fact] | Acc];
                                 (_Fact, []) -> []
                              end, [], Facts)).

%% ---- One run ----

run(Path) ->
    Facts = read(Path),
    [Run] = [Name || {run, Name} <- Facts],
    Params = params(maps:from_list([{Name, Value} || {param, Name, Value} <- Facts])),
    {Checks, Tally} = lists:foldl(fun(Join, {Acc, Counted}) ->
                                          {More, Next} = join(Join, Params, Counted),
                                          {Acc ++ More, Next}
                                  end, {[], #{}}, joins(Facts)),
    %% A hunting-and-pecking join is not played, so it installs nothing to count.
    %% Every count either side has, so an install or indication the recording lacks
    %% fails too.
    Wanted = maps:from_list([{What, Want} || {count, What, Want} <- Facts]),
    Counts = [compare(What, maps:get(What, Wanted, 0), maps:get(What, Tally, 0))
              || What <- lists:usort(maps:keys(Wanted) ++ maps:keys(Tally)), not maps:get(hnp, Params)],
    report(Run, Checks ++ Counts).

params(#{akm := Akm, pmf := Pmf, ssid := Ssid, passphrase := Passphrase, ap := Ap, sta := Sta} = Raw) ->
    Element = fun(<<"none">>) -> none; (Hex) -> binary:decode_hex(Hex) end,
    #{akm => binary_to_atom(Akm), pmf => element(binary_to_integer(Pmf) + 1, {none, capable, required}),
      ssid => binary:decode_hex(Ssid), passphrase => binary:decode_hex(Passphrase),
      ap => binary:decode_hex(Ap), sta => binary:decode_hex(Sta),
      recorded => #{rsn => Element(maps:get(rsn, Raw)), rsnxe => Element(maps:get(rsnxe, Raw))},
      scan => #{rsn => Element(maps:get(ap_rsn, Raw)), rsnxe => Element(maps:get(ap_rsnxe, Raw))},
      hnp => maps:get(sae_pwe, Raw, none) =:= <<"hnp">>}.

compare(Name, Want, Want) -> {pass, Name};
compare(Name, Want, Got) -> {fail, Name, {expected, Want, got, Got}}.

%% Prints each check's line and fails on any `fail`, or on a known difference that
%% no longer differs.
report(Run, Checks) ->
    Known = known(),
    Lines = [case Check of
                 {pass, Name} when is_map_key(Name, Known) -> {fail, Name, "a known difference no longer differs"};
                 {fail, Name, _} when is_map_key(Name, Known) -> {known, Name, maps:get(Name, Known)};
                 _ -> Check
             end || Check <- lists:usort(Checks)],
    [io:format(user, "oracle ~s ~s ~0p~s~n", [Run, element(1, Line), element(2, Line), detail(Line)])
     || Line <- Lines],
    ?assertEqual([], [Line || Line <- Lines, element(1, Line) =:= fail]).

detail({_Status, _Name}) -> "";
detail({_Status, _Name, Detail}) when is_list(Detail) -> [": ", Detail];
detail({_Status, _Name, Detail}) -> io_lib:format(": ~0p", [Detail]).

%% ---- One join ----

%% The join played through the machine: the access point's frames fed in order, each
%% of the station's compared with what the machine sent, in order.
join(Facts, #{hnp := true}, Tally) ->
    %% erXos's station never sends hunting-and-pecking's commit and drops the access
    %% point's, so only the keys from the recorded K can be compared.
    {{OwnScalar, _}, Peer} = commits(Facts),
    {_Kck, _Pmk, Checks} = sae_keys(Facts, OwnScalar, Peer, <<>>),
    {[{fail, hunting_and_pecking, run} | Checks ++ pendings(Facts)], Tally};
join(Facts, #{akm := Akm, ap := Ap, sta := Sta, scan := Scan, pmf := Pmf} = Params, Tally) ->
    Ref = make_ref(),
    %% The station's own elements, as erx_wifi_sta asks for them, and the firmware sends
    %% them unchanged.
    Own = #{rsn => erx_wifi_elements:station_rsn(Akm, Pmf), rsnxe => erx_wifi_elements:station_rsnxe()},
    Bss = #{bssid => Ap, ssid => maps:get(ssid, Params), signal => -40, security => open, h2e => true},
    Request = #{candidate => #{bss => Bss, akm => Akm, pmf => Pmf}, address => Sta, own => Own, scan => Scan},
    World0 = #{machine => erx_wifi_join:new(), ref => Ref, params => Params, facts => Facts, sent => none,
               out => [], snonces => [S || {snonce, S} <- Facts], tally => Tally, checks => pendings(Facts),
               pmk => none, installs => #{}},
    #{sent := Sent} = Joined = feed({join, Ref, Request}, World0),
    First = case Akm of sae -> {auth_request, Ref}; _ -> {connect_confirm, Ref, {ok, Sent}} end,
    World = play(Facts, feed(First, Joined)),
    Extra = [{fail, {frame, extra}, binary:encode_hex(Frame, lowercase)} || Frame <- maps:get(out, World)],
    Open = case maps:get(opened, World, false) of true -> {pass, port_open}; false -> {fail, port_open, never} end,
    {maps:get(checks, World) ++ Extra ++ [Open], maps:get(tally, World)}.

pendings(Facts) -> [{pending, binary_to_atom(Name), Reason} || {pending, Name, Reason} <- Facts].

play([], World) ->
    World;
play([{frame, _N, <<"ap>sta">>, Kind, Frame} | Rest], #{ref := Ref} = World) ->
    Event = case Kind of <<"eapol">> -> {eapol, Ref, Frame}; <<"auth">> -> {auth_frame, Ref, Frame} end,
    play(Rest, feed(Event, World));
play([{frame, N, <<"sta>ap">>, <<"auth">>, <<3, 0, 1, 0, Header:4/binary, _/binary>> = Want} | Rest],
     #{out := [Got | More]} = World) ->
    %% The own commit: its scalar and element are the recording's, so only its header,
    %% algorithm, transaction, status and group, and its length are erXos's.
    Check = case Got of
                <<3, 0, 1, 0, Header:4/binary, _/binary>> when byte_size(Got) =:= byte_size(Want) ->
                    {pass, {commit_header, N}};
                _ ->
                    {fail, {frame, N}, {expected, hex(Want), got, hex(Got)}}
            end,
    play(Rest, check(Check, World#{out := More}));
play([{frame, N, <<"sta>ap">>, Kind, Want} | Rest], #{out := Out} = World) ->
    {Check, Left} = case Out of
                        [Want | More] -> {{pass, {frame, N}}, More};
                        [Got | More] -> {differs(N, Kind, Got, Want, World), More};
                        [] -> {{fail, {frame, N}, "erXos sent nothing"}, []}
                    end,
    play(Rest, check(Check, World#{out := Left}));
play([_Fact | Rest], World) ->
    play(Rest, World).

%% A frame of the station that differs from the recording. erXos's RSN element is not
%% wpa_supplicant's (docs/design-wifi.md, "The RSN element difference"), so where the
%% two differ a message 2 differs in its key data's RSN element and so in its MIC and
%% length; such a frame is that known difference when the two elements differ only as
%% that paragraph allows and the frames, MIC aside, differ only in the element.
differs(N, <<"eapol">>, Got, Want, #{sent := #{rsn := Own}, params := #{recorded := #{rsn := Recorded}}}) ->
    case rsn_difference(Own, Recorded) andalso unsigned(Got, Own, Own) =:= unsigned(Want, Recorded, Own) of
        true -> {fail, rsn_element_difference, {frame, N}};
        false -> {fail, {frame, N}, {expected, hex(Want), got, hex(Got)}}
    end;
differs(N, _Kind, Got, Want, _World) ->
    {fail, {frame, N}, {expected, hex(Want), got, hex(Got)}}.

%% wpa_supplicant's element is the station's with the capabilities' PTKSA replay
%% counter bits (2 and 3) free, then a PMKID count of 0 and BIP-CMAC-128 as the group
%% management cipher suite.
rsn_difference(<<48, _, Suites:18/binary, Ours:16/little>>,
               <<48, _, Suites:18/binary, Theirs:16/little, 0:16, 16#00, 16#0f, 16#ac, 6>>) ->
    (Ours bxor Theirs) band bnot 16#000c =:= 0;
rsn_difference(_Own, _Recorded) ->
    false.

%% An EAPOL-Key frame with its MIC zeroed and From in its key data replaced by To, the
%% two lengths following.
unsigned(Frame, From, To) ->
    Fixed = ?ERX_EAPOL_KEY_OFF_MIC - 4,
    <<Version, Type, _:16, Head:Fixed/binary, _Mic:?ERX_WPA_MIC_SIZE/binary, Size:16, Data:Size/binary>> = Frame,
    Swapped = binary:replace(Data, From, To),
    Body = <<Head/binary, 0:(8 * ?ERX_WPA_MIC_SIZE), (byte_size(Swapped)):16, Swapped/binary>>,
    <<Version, Type, (byte_size(Body)):16, Body/binary>>.

%% One event, with the next recorded SNonce as the step's random bytes, which the
%% machine uses only for a message 2; then its actions, in order.
feed(Event, #{machine := Machine, snonces := SNonces} = World) ->
    Random = case SNonces of [Next | _] -> Next; [] -> <<0:256>> end,
    {Stepped, Actions} = erx_wifi_join:step(Machine, Event, #{now => 0, random => Random}),
    lists:foldl(fun act/2, World#{machine := Stepped}, Actions).

act({keys, Ref, Operation}, World) ->
    {Answer, Answered} = holder(Operation, World),
    feed({key, Ref, Answer}, Answered);
act({chip, {set_keys, Ref, Id, Keys}}, World) ->
    feed({set_keys_confirm, Ref, Id, ok}, lists:foldl(fun installed/2, World, Keys));
act({chip, {eapol, _Ref, Frame}}, #{out := Out} = World) ->
    World#{out := Out ++ [Frame]};
act({chip, {auth_frame, Ref, Frame}}, #{out := Out} = World) ->
    feed({auth_tx, Ref, ok}, World#{out := Out ++ [Frame]});
act({chip, {auth_result, Ref, ok}}, #{sent := Sent} = World) ->
    feed({connect_confirm, Ref, {ok, Sent}}, World);
act({chip, {connect, _Ref, _Bss, _Akm, _Pmf, Elements}}, World) -> World#{sent := Elements};
act({chip, {port, _Ref, open}}, World) -> World#{opened => true};
act({transition_disable, _Ssid}, World) ->
    tally({indication, transition_disable, <<"01">>}, World);
act(Other, World) ->
    check({fail, unexpected_action, Other}, World).

%% ---- The key holder ----

holder({ptk, #{akm := Akm, aa := Aa, spa := Spa, anonce := ANonce, snonce := SNonce}},
       #{facts := Facts, snonces := SNonces} = World) ->
    {Pmk, Checked} = pmk(World),
    Ptk = case Akm of
          sae -> erx_wpa_kdf:ptk(erx_abi_enums:value(ieee80211_akm, Akm), Pmk, Aa, Spa, ANonce, SNonce);
          _ -> erx_wpa_arith:ptk(Akm, Pmk, Aa, Spa, ANonce, SNonce)
      end,
    %% SAE's PMK is the model's, checked as such when the exchange agreed it.
    Derived = case Akm of sae -> ptk_list(Ptk); _ -> [{pmk, Pmk} | ptk_list(Ptk)] end,
    Keys = [check_value(Name, Value, Facts) || {Name, Value} <- Derived],
    Rest = case SNonces of [SNonce | More] -> More; _ -> SNonces end,
    {{ok, Ptk}, lists:foldl(fun check/2, Checked#{snonces := Rest, ptk => Ptk}, Keys)};
holder({sae_commit, #{ssid := Ssid, spa := Sta, aa := Ap}},
       #{facts := Facts, params := #{ssid := Ssid, passphrase := Password, sta := Sta, ap := Ap}} = World) ->
    {{OwnScalar, OwnElement}, _} = commits(Facts),
    {ok, {U1, U2}} = erx_wpa_secret:sae(Password, Ssid, none),
    Pt = erx_sae_peer:pt(U1, U2),
    Model = [{pt, erx_sae_peer:encode(Pt)}, {pwe, erx_sae_peer:encode(erx_sae_peer:pwe(Pt, Sta, Ap))}],
    Checks = [check_value(u1, U1, Facts), check_value(u2, U2, Facts) | [model(Name, Value, Facts) || {Name, Value} <- Model]],
    {{ok, OwnScalar, OwnElement}, lists:foldl(fun check/2, World, Checks)};
holder({sae_key, #{scalar := PeerScalar, element := PeerElement, rejected := Rejected}}, #{facts := Facts} = World) ->
    {{OwnScalar, _}, _} = commits(Facts),
    {Kck, Pmk, Checks} = sae_keys(Facts, OwnScalar, {PeerScalar, PeerElement}, Rejected),
    {{ok, Kck}, lists:foldl(fun check/2, World#{pmk := Pmk}, Checks)}.

%% A PSK's PMK from the passphrase, or the PMK SAE's exchange agreed.
pmk(#{params := #{akm := sae}, pmk := Pmk} = World) -> {Pmk, World};
pmk(#{params := #{passphrase := Passphrase, ssid := Ssid}} = World) ->
    {ok, Pmk} = erx_wpa_secret:pmk(Passphrase, Ssid),
    {Pmk, World}.

ptk_list(#{kck := Kck, kek := Kek, tk := Tk}) -> [{'ptk.kck', Kck}, {'ptk.kek', Kek}, {'ptk.tk', Tk}].

%% KCK and PMK from the recorded K, which needs the station's own rand to recompute,
%% and the two commits' scalars, by the holder's KDF; keyseed, which no answer carries,
%% by the model. The PMKID has no consumer in erXos, which keeps no PMK cache.
sae_keys(Facts, OwnScalar, {PeerScalar, _PeerElement}, Rejected) ->
    {expect, k, K} = lists:keyfind(k, 2, Facts),
    {ok, Kck, Pmk} = erx_wpa_arith:kck_pmk(K, OwnScalar, PeerScalar, Rejected),
    Checks = [model(keyseed, erx_sae_peer:keyseed(K, Rejected), Facts),
              check_value(kck, Kck, Facts), check_value(pmk, Pmk, Facts)],
    {Kck, Pmk, Checks}.

%% The own and the peer's commit, each its scalar and element, from the first SAE
%% commit frame of each side.
commits(Facts) ->
    Commit = fun(Dir) ->
                     hd([{Scalar, Element}
                         || {frame, _, D, <<"auth">>, <<3, 0, 1, 0, _Status:16, 19:16/little, Scalar:32/binary,
                                                         Element:64/binary, _/binary>>} <- Facts, D =:= Dir])
             end,
    {Commit(<<"sta>ap">>), Commit(<<"ap>sta">>)}.

check_value(Name, Value, Facts) ->
    case lists:keyfind(Name, 2, Facts) of
        {expect, Name, Value} -> {pass, Name};
        {expect, Name, Want} -> {fail, Name, {expected, hex(Want), got, hex(Value)}};
        false -> {fail, Name, "no expect line"}
    end.

model(Name, Value, Facts) ->
    case check_value(Name, Value, Facts) of
        {pass, Name} -> {model, Name};
        Failed -> Failed
    end.

%% ---- What the chip is asked ----

%% An install, counted per slot over the run, and compared with the recorded key:
%% the join's Nth install of a slot with its Nth recorded key, since a rekey may fill
%% a slot again with a new key.
installed(#{slot := Slot, key := Key}, #{facts := Facts, installs := Installs} = World) ->
    Name = case Slot of pairwise -> 'ptk.tk'; _ -> Slot end,
    Nth = maps:get(Slot, Installs, 0) + 1,
    Check = case [Value || {expect, Expected, Value} <- Facts, Expected =:= Name] of
                Wanted when Nth > length(Wanted) -> {fail, {install, Slot}, "more installs than recorded keys"};
                Wanted ->
                    case lists:nth(Nth, Wanted) of
                        Key -> {pass, {install, Slot}};
                        Want -> {fail, {install, Slot}, {expected, hex(Want), got, hex(Key)}}
                    end
            end,
    check(Check, tally(Slot, World#{installs := Installs#{Slot => Nth}})).

tally(What, #{tally := Tally} = World) -> World#{tally := maps:update_with(What, fun(N) -> N + 1 end, 1, Tally)}.

check(Check, #{checks := Checks} = World) -> World#{checks := Checks ++ [Check]}.

hex(Bin) -> binary:encode_hex(Bin, lowercase).
