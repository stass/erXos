%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The `sdio` interface's request check, its commands and its facet's admission
%% (docs/design-wifi.md, "The `sdio` interface"): what a list from the WiFi
%% domain may ask of the card, each refusal by name with the index of the step
%% that fails, and the shapes the facet passes to the host.

-module(erx_sdio_tests).

-include_lib("eunit/include/eunit.hrl").

-define(S, erx_sdio).
%% A card of one function, function 1 at 64-byte blocks, behind the legacy controller.
-define(CARD, #{functions => 1, sizes => #{1 => 64}, largest => 1024}).

admitted_list_test() ->
    ?assertEqual(ok, ?S:check([], ?CARD)),
    ?assertEqual(ok, ?S:check([{read, 0, 16#07}, {write, 0, 16#02, 2}, {read, 1, 16#1000},
                               {write, 1, 16#1000, 255}, {read, 1, 0, 128, incr},
                               {write, 1, 0, <<1:(64 * 8)>>, fixed}, {block_size, 1, 512},
                               {read, 1, 0, 1024, incr}, {block_size, 0, 32}, rearm], ?CARD)),
    %% The function enables, interrupt enables and the vendor area are the client's.
    ?assertEqual(ok, ?S:check([{write, 0, R, 1} || R <- [16#02, 16#04, 16#F0, 16#FF]], ?CARD)).

refusals_test() ->
    Refused = fun(Steps) -> ?S:check(Steps, ?CARD) end,
    ?assertEqual({error, {0, function}}, Refused([{read, 2, 0}])),
    ?assertEqual({error, {0, malformed}}, Refused([{read, 8, 0}])),
    ?assertEqual({error, {0, malformed}}, Refused([{read, 1, 16#20000}])),
    ?assertEqual({error, {0, malformed}}, Refused([{write, 1, 0, 256}])),
    ?assertEqual({error, {0, malformed}}, Refused([{read, 1, 0, 4, both}])),
    ?assertEqual({error, {0, malformed}}, Refused([{erase, 1}])),
    ?assertEqual({error, {1, malformed}}, Refused([rearm | improper])),
    ?assertEqual({error, {0, malformed}}, Refused(not_a_list)),
    %% The three CMD53 limits: the wire's, the function's, the controller's.
    ?assertEqual({error, {0, length}}, Refused([{read, 1, 0, 0, incr}])),
    ?assertEqual({error, {0, length}}, Refused([{read, 1, 0, 100, incr}])),
    ?assertEqual({error, {0, length}}, Refused([{read, 1, 0, 64 * 512, incr}])),
    ?assertEqual({error, {0, length}}, Refused([{write, 1, 0, <<>>, incr}])),
    ?assertEqual({error, {0, block_size}}, Refused([{block_size, 1, 1025}])),
    ?assertEqual({error, {0, block_size}}, Refused([{block_size, 1, 0}])),
    ?assertEqual({error, {0, block_size}}, Refused([{block_size, 1, -1}])),
    ?assertEqual({error, {0, malformed}}, Refused([{write, 1, 0, -1}])),
    ?assertEqual({error, {0, block_size}}, Refused([{block_size, 1, 65536}])),
    ?assertEqual({error, {0, function}}, Refused([{block_size, 2, 64}])),
    %% A block size set in the list holds for the steps after it, and only for them.
    ?assertEqual({error, {0, length}}, Refused([{read, 1, 0, 600, incr}, {block_size, 1, 200}])),
    ?assertEqual(ok, Refused([{block_size, 1, 200}, {read, 1, 0, 600, incr}])).

limits_test() ->
    ?assertEqual(ok, ?S:check(lists:duplicate(64, rearm), ?CARD)),
    ?assertEqual({error, {64, steps}}, ?S:check(lists:duplicate(65, rearm), ?CARD)),
    Block = {read, 1, 0, 64 * 256, incr},
    ?assertEqual(ok, ?S:check(lists:duplicate(4, Block), ?CARD)),
    ?assertEqual({error, {4, bytes}}, ?S:check(lists:duplicate(4, Block) ++ [{read, 1, 0, 1, incr}], ?CARD)).

%% Function 0 is written by CMD52 alone, at exactly the CCCR registers the client owns,
%% 02h, 04h and F0h to FFh, over the whole 17-bit address: EMPC at 12h, every FBR byte and
%% the CIS are refused. No CMD53 writes function 0, even the vendor area. Reads are free,
%% and other functions' registers are their own.
function_zero_writes_test() ->
    Owned = [16#02, 16#04 | lists:seq(16#F0, 16#FF)],
    Written = [Addr || Addr <- lists:seq(0, 16#1FFFF), ?S:check([{write, 0, Addr, 1}], ?CARD) =:= ok],
    ?assertEqual(Owned, Written),
    ?assertEqual({error, {0, register}}, ?S:check([{write, 0, 16#12, 1}], ?CARD)),
    [?assertEqual({Addr, Incr, {error, {0, register}}}, {Addr, Incr, ?S:check([{write, 0, Addr, <<1>>, Incr}], ?CARD)})
     || Addr <- [16#02, 16#F0, 16#110, 16#1000], Incr <- [incr, fixed]],
    [?assertEqual({Addr, ok}, {Addr, ?S:check([{read, 0, Addr}], ?CARD)}) || Addr <- [16#03, 16#12, 16#110, 16#1000]],
    ?assertEqual(ok, ?S:check([{read, 0, 16#1000, 64, incr}], ?CARD)),
    ?assertEqual(ok, ?S:check([{write, 1, 16#110, 0}], ?CARD)).

%% A step's commands: a CMD53 in the mode the block size decides, a block size as the two
%% CMD52 writes of its register.
commands_test() ->
    ?assertEqual({ok, [{extended, read, 1, 4, incr, {bytes, 64}}]}, ?S:commands({read, 1, 4, 64, incr}, #{1 => 64})),
    ?assertEqual({ok, [{extended, read, 1, 4, incr, {blocks, 64, 3}}]},
                 ?S:commands({read, 1, 4, 192, incr}, #{1 => 64})),
    ?assertEqual({ok, [{extended, write, 2, 0, fixed, {blocks, 64, <<0:(128 * 8)>>}}]},
                 ?S:commands({write, 2, 0, <<0:(128 * 8)>>, fixed}, #{2 => 64})),
    ?assertEqual({ok, [{direct, write, 0, 16#210, 0}, {direct, write, 0, 16#211, 2}]},
                 ?S:commands({block_size, 2, 512}, #{})),
    ?assertEqual({error, length}, ?S:commands({read, 1, 4, 600, incr}, #{})),
    ?assertEqual({error, malformed}, ?S:commands(rearm, #{})).

%% The facet passes an attach as the caller's to a new proxy of the host it finds by name,
%% which waits for that forward and ends with the host; while no host is registered it
%% answers failed; any other request is badarg, a run included, which goes to the
%% attachment's proxy and never to the facet.
admit_test() ->
    Caller = self(),
    Ref = make_ref(),
    S = #{limits => #{grantee => 7, exports => ?MODULE, max_request => 131072, in_flight => 2,
                      max_heap_size => 65536}},
    ?assertEqual({refuse, failed, S}, ?S:admit(attach, Caller, S)),
    Host = spawn(fun() -> receive stop -> ok end end),
    true = register(erx_sdio_host, Host),
    try
        {forward, Proxy, {attach, Caller}, S} = ?S:admit(attach, Caller, S),
        ?assert(is_pid(Proxy) andalso Proxy =/= Host),
        ?assertEqual({refuse, badarg, S}, ?S:admit({run, Ref, [rearm]}, Caller, S)),
        ?assertEqual({refuse, badarg, S}, ?S:admit({attach, Caller}, Caller, S)),
        ProxyRef = monitor(process, Proxy),
        Host ! stop,
        ?assertEqual(detached, receive {'DOWN', ProxyRef, process, Proxy, Reason} -> Reason after 5000 -> none end)
    after
        Host ! stop
    end.

interrupt_test() ->
    Ref = make_ref(),
    ?assert(?S:interrupt({erx_origin, 3, {erx_sdio, Ref, interrupt}}, Ref)),
    ?assertNot(?S:interrupt({erx_origin, 3, {erx_sdio, make_ref(), interrupt}}, Ref)),
    ?assertNot(?S:interrupt({erx_sdio, Ref, interrupt}, Ref)).

%% The facet's answer to an attach comes from the storage domain and is checked whole:
%% the reference, the attachment, the card's fields and nothing else, or a refusal;
%% anything else is `malformed`, never a map with a key missing.
attach_answer_is_checked_whole_test() ->
    Valid = #{ref => make_ref(), attachment => self(), functions => 2, ocr => 16#300000},
    {ok, Attached} = attach_answering({ok, Valid}),
    ?assertEqual(Valid, maps:without([monitor], Attached)),
    demonitor(maps:get(monitor, Attached)),
    ?assertEqual({error, no_card}, attach_answering({error, no_card})),
    ?assertEqual({error, {device, timeout}}, attach_answering({error, {device, timeout}})),
    ?assertEqual({error, {device, {status, 5}}}, attach_answering({error, {device, {status, 5}}})),
    [?assertEqual({error, malformed}, attach_answering(Answer))
     || Answer <- [{ok, #{attachment => self()}}, {ok, maps:remove(ref, Valid)}, {ok, Valid#{ref := 1}},
                   {ok, Valid#{functions := 0}}, {ok, Valid#{functions := 8}}, {ok, Valid#{ocr := -1}},
                   {ok, Valid#{ocr := 16#1000000}}, {ok, Valid#{extra => 1}}, {ok, Valid#{attachment := ref}},
                   ok, {ok, []}, {error, a, b}, {error, other}, {error, {device, "text"}},
                   {error, {device, {status, [x]}}}]].

%% erx_sdio:attach/1 over a facet that answers Answer.
attach_answering(Answer) ->
    Facet = spawn(fun() -> receive {'$gen_call', From, attach} -> gen_server:reply(From, Answer) end end),
    erx_sdio:attach(Facet).
