%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of erx_wpa_conf (tools/fuzz/erx_wpa_conf.rb; docs/design-wifi.md,
%% "Untrusted input", fuzz_wpa_conf): wpa_supplicant.conf files built from a model
%% and then mutated (lines inserted from a pool of wrong and borderline ones, lines
%% dropped or repeated, bytes flipped, the file cut or extended), through parse/1. It
%% returns {ok, _} or {error, _} and never raises; a file left unmutated reads as its
%% model; an accepted file's reading stays within the design's limits; a refusal names
%% a line of the file and a key of the closed set; and no atom is made.
-module(erx_wpa_conf_fuzz).
-export([run/1]).

-define(ROUNDS, 20000).
-define(MIN_ACCEPTED, ?ROUNDS div 10).

run([Seed]) ->
    rand:seed(exsss, {80, 211, list_to_integer(Seed)}),
    _ = [round_of() || _ <- lists:seq(1, 100)],
    Atoms = erlang:system_info(atom_count),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), round_of() =:= accepted]),
    check(erlang:system_info(atom_count) =:= Atoms, no_atom_made, Atoms),
    case Accepted >= ?MIN_ACCEPTED of
        true -> io:format("fuzz: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]);
        false -> error({too_few_accepted, Accepted})
    end.

round_of() ->
    {Model, Lines} = conf(),
    Mutated = mutate(Lines),
    Bytes = iolist_to_binary([[Line, $\n] || Line <- Mutated]),
    Result = guarded(fun() -> erx_wpa_conf:parse(Bytes) end),
    Mutated =:= Lines andalso check(Result =:= {ok, Model}, unmutated_reads_as_its_model, Bytes),
    case Result of
        {ok, Conf} ->
            check(within_limits(Conf), within_limits, Bytes),
            accepted;
        {error, {config, Line, Key}} ->
            FileLines = binary:split(Bytes, <<"\n">>, [global]),
            check(is_integer(Line) andalso Line >= 1 andalso Line =< length(FileLines), refusal_line, Bytes),
            check(is_key(Key), refusal_key, Bytes),
            check(names_its_line(Key, lists:nth(Line, FileLines)), refusal_names_its_line, Bytes),
            refused
    end.

guarded(Fun) ->
    try
        Fun()
    catch
        Class:Reason:Stack -> error({crash, Class, Reason, Stack})
    end.

check(true, _Property, _Input) -> ok;
check(false, Property, Input) -> error({Property, Input}).

within_limits(#{country := Country, blocks := Blocks} = Conf) when map_size(Conf) =:= 2, is_map(Blocks) ->
    (Country =:= none orelse is_country(Country)) andalso
        lists:all(fun({Ssid, Block}) -> is_binary(Ssid) andalso byte_size(Ssid) >= 1 andalso byte_size(Ssid) =< 32
                                            andalso is_block(Block) end,
                  maps:to_list(Blocks));
within_limits(_Conf) ->
    false.

is_country(<<A, B>>) -> A >= $A andalso A =< $Z andalso B >= $A andalso B =< $Z;
is_country(_) -> false.

is_block(#{key_mgmt := KeyMgmt, ieee80211w := W, priority := Priority, scan_ssid := ScanSsid} = Block) ->
    map_size(Block) =:= 4 andalso is_key_mgmt(KeyMgmt) andalso lists:member(W, [0, 1, 2])
        andalso not (W =:= 0 andalso lists:member(sae, KeyMgmt))
        andalso is_integer(Priority) andalso Priority >= -16#80000000 andalso Priority =< 16#7fffffff
        andalso is_boolean(ScanSsid);
is_block(_) ->
    false.

is_key_mgmt([none]) -> true;
is_key_mgmt([_ | _] = Akms) -> Akms =:= lists:usort(Akms) andalso Akms -- [psk, psk_sha256, sae] =:= [];
is_key_mgmt(_) -> false.

is_key(Key) when Key =:= syntax; Key =:= too_large; Key =:= secret_in_file -> true;
is_key(Key) when is_binary(Key), Key =/= <<>> ->
    lists:all(fun(C) -> (C >= $a andalso C =< $z) orelse (C >= $0 andalso C =< $9) orelse C =:= $_ end,
              binary_to_list(Key));
is_key(_) -> false.

%% A key refused is the key of its line, but for `ssid` and `network`, which may name a
%% block at its `network={` line.
names_its_line(Key, Line) when is_binary(Key) ->
    Trimmed = re:replace(Line, <<"^[ \t\r]+|[ \t\r]+$">>, <<>>, [global, {return, binary}]),
    binary:match(Trimmed, <<Key/binary, "=">>) =:= {0, byte_size(Key) + 1}
        orelse (lists:member(Key, [<<"ssid">>, <<"network">>]) andalso Trimmed =:= <<"network={">>);
names_its_line(_Key, _Line) ->
    true.

%% A model, the reading parse/1 owes it, and its lines: a country or none, the ignored
%% globals, and up to four blocks of distinct SSIDs, each stating some of its keys,
%% with comments and blanks between.
conf() ->
    Country = pick([none, <<"DE">>, <<"US">>]),
    Ssids = lists:usort([ssid() || _ <- lists:seq(1, rand:uniform(5) - 1)]),
    Blocks = [block(Ssid) || Ssid <- Ssids],
    Model = #{country => Country,
              blocks => maps:from_list([{Ssid, maps:merge(defaults(Stated), Stated)}
                                        || {Ssid, Stated, _} <- Blocks])},
    Globals = [["country=", Country] || Country =/= none] ++
              [Line || Line <- ["ctrl_interface=/var/run/wpa_supplicant", "ctrl_interface_group=wheel",
                                "update_config=1"], rand:uniform(2) =:= 1],
    Lines = shuffle(Globals ++ [blank() || rand:uniform(3) =:= 1]) ++
            lists:append([["network={" | shuffle(Body)] ++ ["}" | [blank() || rand:uniform(3) =:= 1]]
                          || {_, _, Body} <- Blocks]),
    {Model, [iolist_to_binary(Line) || Line <- Lines]}.

defaults(#{key_mgmt := [none]}) -> (erx_wifi_choose:default_block())#{ieee80211w := 0};
defaults(#{}) -> erx_wifi_choose:default_block().

%% Printable half the time, so the quoted form is drawn as often as the hexadecimal.
ssid() ->
    case rand:uniform(2) of
        1 -> << <<(16#20 + rand:uniform(16#5f) - 1)>> || _ <- lists:seq(1, rand:uniform(32)) >>;
        2 -> rand:bytes(rand:uniform(32))
    end.

%% The SSID's line in either form where it can be quoted, and some keys stated: an
%% open block with `ieee80211w` 0 or left out, or AKMs that leave out SAE where it is 0.
block(Ssid) ->
    KeyMgmt = pick([left_out, [none], [psk], [sae], [psk, psk_sha256], [psk, psk_sha256, sae]]),
    W = case KeyMgmt of
            left_out -> pick([left_out, 1, 2]);
            [none] -> pick([left_out, 0]);
            _ -> case lists:member(sae, KeyMgmt) of
                     true -> pick([left_out, 1, 2]);
                     false -> pick([left_out, 0, 1, 2])
                 end
        end,
    Stated = maps:filter(fun(_, Value) -> Value =/= left_out end,
                         #{key_mgmt => KeyMgmt, ieee80211w => W,
                           priority => pick([left_out, 0, 7, -3, 16#7fffffff, -16#80000000]),
                           scan_ssid => pick([left_out, false, true])}),
    {Ssid, Stated, [ssid_line(Ssid) | [key_line(Key, Value) || Key := Value <- Stated]]}.

ssid_line(Ssid) ->
    case lists:all(fun(C) -> C >= 16#20 andalso C =< 16#7e andalso C =/= $" andalso C =/= $\\ end,
                   binary_to_list(Ssid)) andalso rand:uniform(2) =:= 1 of
        true -> ["ssid=\"", Ssid, "\""];
        false -> ["ssid=", binary:encode_hex(Ssid, pick([uppercase, lowercase]))]
    end.

key_line(key_mgmt, KeyMgmt) ->
    Names = #{none => "NONE", psk => "WPA-PSK", psk_sha256 => "WPA-PSK-SHA256", sae => "SAE"},
    ["key_mgmt=", lists:join(" ", [maps:get(Akm, Names) || Akm <- shuffle(KeyMgmt)])];
key_line(ieee80211w, W) -> ["ieee80211w=", integer_to_list(W)];
key_line(priority, Priority) -> ["priority=", integer_to_list(Priority)];
key_line(scan_ssid, true) -> "scan_ssid=1";
key_line(scan_ssid, false) -> "scan_ssid=0".

blank() -> pick(["", "# a comment", "  ", "\t# indented"]).

%% None, one or several of: a line from the pool inserted or put in place of another, a
%% line dropped or repeated,
%% a byte of a line changed, the file cut short, or the file padded past its limit.
mutate(Lines) ->
    lists:foldl(fun(_, Acc) -> mutation(pick([insert, replace, drop, repeat, flip, cut, pad]), Acc) end,
                Lines, lists:seq(1, rand:uniform(4) - 1)).

mutation(_, []) -> [];
mutation(insert, Lines) -> {Head, Tail} = lists:split(rand:uniform(length(Lines) + 1) - 1, Lines),
                           Head ++ [iolist_to_binary(pick(pool()))] ++ Tail;
mutation(replace, Lines) -> {Head, [_ | Tail]} = lists:split(rand:uniform(length(Lines)) - 1, Lines),
                            Head ++ [iolist_to_binary(pick(pool())) | Tail];
mutation(drop, Lines) -> {Head, [_ | Tail]} = lists:split(rand:uniform(length(Lines)) - 1, Lines), Head ++ Tail;
mutation(repeat, Lines) -> {Head, [Line | Tail]} = lists:split(rand:uniform(length(Lines)) - 1, Lines),
                           Head ++ [Line, Line | Tail];
mutation(flip, Lines) -> {Head, [Line | Tail]} = lists:split(rand:uniform(length(Lines)) - 1, Lines),
                         Head ++ [flip(Line) | Tail];
mutation(cut, Lines) -> lists:sublist(Lines, rand:uniform(length(Lines)) - 1);
mutation(pad, Lines) when length(Lines) < 2 -> Lines;
mutation(pad, Lines) -> Lines ++ [binary:copy(<<"#">>, 65536 - rand:uniform(64))].

flip(<<>>) -> rand:bytes(1);
flip(Line) ->
    At = rand:uniform(byte_size(Line)) - 1,
    <<Head:At/binary, _, Tail/binary>> = Line,
    <<Head/binary, (pick([rand:uniform(256) - 1, $=, $", $\\, $\s, $#, ${, $}, $0]))/integer, Tail/binary>>.

%% Lines a block or the file must refuse, or that sit on a bound.
pool() ->
    ["psk=\"secret\"", "sae_password=\"pw\"", "sae_password_id=x", "bssid=02:00:00:00:00:01", "ap_scan=1",
     "ieee80211w=0", "ieee80211w=2", "ieee80211w=3", "key_mgmt=NONE", "key_mgmt=NONE WPA-PSK", "key_mgmt=SAE", "key_mgmt=WPA-EAP",
     ["ssid=\"", binary:copy(<<"x">>, 32), "\""], ["ssid=\"", binary:copy(<<"x">>, 33), "\""],
     ["ssid=", binary:copy(<<"ab">>, 33)], "ssid=\"\"", "ssid=\"a\\\"b\"", "priority=2147483648",
     "priority=-2147483648", "priority=99999999999", "scan_ssid=2", "country=de", "country=FR", "network={",
     "}", "network = {", "=", "\r", <<0, 255, $=, 1>>, "ctrl_interface=/x"].

shuffle(List) -> [X || {_, X} <- lists:sort([{rand:uniform(), X} || X <- List])].

pick(List) -> lists:nth(rand:uniform(length(List)), List).
