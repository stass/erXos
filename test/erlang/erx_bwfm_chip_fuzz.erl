%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% fuzz_bwfm_chip (docs/design-wifi.md, "Untrusted input"): random enumeration ROMs and CR4
%% words through erx_bwfm_chip. A ROM is built from a random list of components, each with
%% master ports, addresses of every kind and size, wide ones and size descriptors among
%% them, with stray descriptors between components, and its end-of-table descriptor; the
%% expected cores are computed from that list, by the rules of bwfm.c:1128-1242, not from
%% the bytes. Some ROMs are cut before their end, which must be refused, and some have
%% words overwritten, whose answer must still be a value of the closed set. ROM pointers
%% and the CR4's capability and bank words are random 32-bit words. Every input answers a
%% value; none raises. The seed comes from make check-fuzz.

-module(erx_bwfm_chip_fuzz).
-export([run/1]).

-define(C, erx_bwfm_chip).
-define(ROUNDS, 20000).
-define(NAMES, #{16#800 => common, 16#812 => ieee80211, 16#827 => pmu, 16#829 => sdio, 16#83E => arm_cr4}).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), rom_round() =:= accepted]),
    Accepted >= ?ROUNDS div 20 orelse error({too_few_accepted, Accepted}),
    [cr4_round() || _ <- lists:seq(1, ?ROUNDS)],
    [pointer_round() || _ <- lists:seq(1, ?ROUNDS)],
    io:format("fuzz chip: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]),
    io:format("fuzz: ~p rounds ok, 1 targets~n", [?ROUNDS]).

rom_round() ->
    %% The three cores every chip needs, each good, among random ones, so some are accepted.
    Needed = [#{id => Id, revision => 1, masters => 0, slaves => 1, master_port => false,
                ports => [#{kind => Kind, size => 0, wide => false, size_wide => false, base => Base}
                          || {Kind, Base} <- [{0, 16#18000000 + N * 16#1000}, {2, 16#18100000 + N * 16#1000}]]}
              || {N, Id} <- [{0, 16#800}, {2, 16#829}, {3, 16#83E}]],
    Components = shuffle(Needed ++ [component() || _ <- lists:seq(1, rand:uniform(6) - 1)]),
    Whole = iolist_to_binary([[encode(C), stray()] || C <- Components] ++ [<<16#F:32/little>>]),
    case rand:uniform(10) of
        1 ->
            Rom = binary_part(Whole, 0, rand:uniform(byte_size(Whole)) - 1),
            {error, {chip, _}} = Answer = ?C:cores(Rom),
            check(Answer);
        2 ->
            check(?C:cores(overwrite(Whole)));
        _ ->
            Answer = ?C:cores(Whole),
            Answer =:= expected(Components) orelse error({rom, Whole, Answer, expected(Components)}),
            check(Answer)
    end.

component() ->
    Id = pick([16#800, 16#812, 16#827, 16#829, 16#83E, 16#800, 16#829, 16#83E, rand:uniform(4096) - 1]),
    Masters = pick([0, 0, 1, rand:uniform(32) - 1]),
    Slaves = pick([0, 1, 1, rand:uniform(32) - 1]),
    Ports = [address() || _ <- lists:seq(1, rand:uniform(5) - 1)],
    #{id => Id, revision => rand:uniform(256) - 1, masters => Masters, slaves => Slaves,
      master_port => rand:uniform(3) =:= 1, ports => Ports}.

address() ->
    #{kind => rand:uniform(4) - 1, size => pick([0, 0, 1, 2, 3]), wide => rand:uniform(8) =:= 1,
      size_wide => rand:uniform(2) =:= 1, base => (rand:uniform(1 bsl 20) - 1) bsl 12}.

encode(#{id := Id, revision := Revision, masters := Masters, slaves := Slaves, master_port := Port,
         ports := Ports}) ->
    [<<((rand:uniform(4096) - 1) bsl 20 bor (Id bsl 8) bor ((rand:uniform(16) - 1) bsl 4) bor 1):32/little,
       (1 bor ((rand:uniform(32) - 1) bsl 4) bor ((rand:uniform(32) - 1) bsl 9) bor (Masters bsl 14)
        bor (Slaves bsl 19) bor (Revision bsl 24)):32/little>>,
     [<<(((rand:uniform(256) - 1) bsl 8) bor ((rand:uniform(16) - 1) bsl 4) bor 3):32/little>> || Port],
     [encode_address(A) || A <- Ports]].

encode_address(#{kind := Kind, size := Size, wide := Wide, size_wide := SizeWide, base := Base}) ->
    Type = 5 bor wide(Wide),
    [<<(Base bor ((rand:uniform(16) - 1) bsl 8) bor (Kind bsl 6) bor (Size bsl 4) bor Type):32/little>>,
     [rand:bytes(4) || Wide],
     [[<<(((rand:uniform(1 bsl 28) - 1) bsl 4) bor 16#3 bor wide(SizeWide)):32/little>>, [rand:bytes(4) || SizeWide]]
      || Size =:= 3]].

wide(true) -> 8;
wide(false) -> 0.

%% Descriptors of no type the walk reads: empty, 2, 4, 6, 7.
stray() -> [<<((rand:uniform(1 bsl 28) - 1) bsl 4 bor pick([0, 2, 4, 6, 7])):32/little>>
            || _ <- lists:seq(1, pick([0, 0, 0, 1, 2]))].

overwrite(Rom) ->
    Words = byte_size(Rom) div 4,
    At = rand:uniform(Words) - 1,
    <<Before:(At * 4)/binary, _:4/binary, After/binary>> = Rom,
    <<Before/binary, (rand:bytes(4))/binary, After/binary>>.

%% The rules, read from the list: a component with wrappers, or the PMU, is a core; its
%% base the first 32-bit 4 or 8 KiB slave port, its wrapper the first such wrapper of the
%% kind its first port says; the five named cores kept, each once, with their addresses.
expected(Components) ->
    Cores = [{maps:get(Id, ?NAMES), core(C)} || #{id := Id, masters := M, slaves := S} = C <- Components,
                                                is_map_key(Id, ?NAMES), M + S > 0 orelse Id =:= 16#827],
    try
        Map = lists:foldl(fun({Name, Core}, Acc) ->
                                  is_map_key(Name, Acc) andalso throw({duplicate, Name}),
                                  maps:get(base, Core) =:= none andalso throw(address),
                                  Name =/= pmu andalso maps:get(wrapper, Core) =:= none andalso throw(address),
                                  Acc#{Name => Core}
                          end, #{}, Cores),
        [is_map_key(Name, Map) orelse throw({missing, Name}) || Name <- [common, sdio, arm_cr4]],
        {ok, Map}
    catch
        throw:Reason -> {error, {chip, Reason}}
    end.

core(#{revision := Revision, master_port := Port, ports := Ports}) ->
    Usable = [{K, B} || #{kind := K, size := S, wide := false, base := B} <- Ports, S =:= 0 orelse S =:= 1],
    Wrapper = case Port of true -> 3; false -> 2 end,
    #{revision => Revision, base => first(0, Usable), wrapper => first(Wrapper, Usable)}.

first(Kind, Usable) ->
    case [B || {K, B} <- Usable, K =:= Kind] of
        [B | _] -> B;
        [] -> none
    end.

check({ok, Cores}) ->
    maps:foreach(fun(Name, #{revision := R, base := B, wrapper := W}) ->
                         true = lists:member(Name, maps:values(?NAMES)),
                         true = is_integer(R) andalso R >= 0 andalso R =< 255,
                         true = B band 16#FFF =:= 0 andalso B < 1 bsl 32,
                         true = W =:= none andalso Name =:= pmu orelse W band 16#FFF =:= 0
                 end, Cores),
    accepted;
check({error, {chip, Reason}}) ->
    true = lists:member(Reason, [no_end, component, address])
        orelse element(1, Reason) =:= duplicate orelse element(1, Reason) =:= missing,
    refused.

cr4_round() ->
    Count = ?C:banks(rand:uniform(1 bsl 32) - 1),
    true = Count =< 30,
    Size = ?C:ram_size([rand:uniform(1 bsl 32) - 1 || _ <- lists:seq(1, Count)]),
    true = Size =< 30 * 1024 * 1024 andalso 16#198000 + Size < 1 bsl 32.

pointer_round() ->
    Pointer = rand:uniform(1 bsl 32) - 1,
    case ?C:rom_reads(Pointer) of
        {ok, Reads} ->
            true = Pointer band 3 =:= 0 andalso Pointer + 4096 =< 1 bsl 32,
            4096 = lists:sum([L || {_, L} <- Reads]),
            [true = A bsr 15 =:= (A + L - 1) bsr 15 || {A, L} <- Reads];
        {error, {chip, rom_pointer}} ->
            true = Pointer band 3 =/= 0 orelse Pointer + 4096 > 1 bsl 32
    end.

pick(List) -> lists:nth(rand:uniform(length(List)), List).

shuffle(List) -> [X || {_, X} <- lists:sort([{rand:uniform(), X} || X <- List])].
