%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The cases of the Bluetooth store (docs/design-bluetooth.md, "Bonds and the store" and
%% "Host tests of the cores"): erx_bt_state's layout, erx_bt_state_file over a directory
%% of its own, and erx_bt_store against a scripted backend, a process that holds the
%% medium's newest blob and its generation and answers each get and put as the case scripts it (read or write,
%% unavailable, a blob that does not decode, a put that reaches the medium and answers
%% unavailable, no answer at all). Processes registered as the window (erx_bt_fs) and
%% spawned as links forward what the store sends them. The store's table is explored
%% over every start state, request, put answer and read answer, and run over the
%% development file with a put the storage completes after the store's deadline and with
%% its rename failing; the file's modes and its order of rename, directory sync and
%% deletions are checked over a directory of its own.

-module(erx_bt_store_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").
-include_lib("kernel/include/file.hrl").

-export([log/2]).
-define(GAP, #{name => <<"erxos">>, appearance => 0}).

-define(ADDRESS, <<2#11:2, 7:46>>).

%% ---------------------------------------------------------------- erx_bt_state

bond(N) ->
    #{id => id(N), identity => {public, <<0, 0, 0, 0, 0, N>>}, irk => <<(16#1000 + N):128>>, ltk => <<(16#2000 + N):128>>,
      level => authenticated, hash => <<>>, subscriptions => #{}}.

%% The id of bond N, as a counter would make it.
id(N) -> binary:encode_hex(<<N:128>>, lowercase).

state(Bonds) -> #{address => ?ADDRESS, bonds => Bonds}.

blob(Bonds) ->
    {ok, Blob} = erx_bt_state:encode(state(Bonds)),
    Blob.

%% A blob of the bonds each encoded alone, as no encoder writes a state that breaks a rule
%% over two bonds.
joined(Bonds) ->
    iolist_to_binary([2, ?ADDRESS, length(Bonds) | [binary:part(B, 8, byte_size(B) - 8) || B <- [blob([Bd]) || Bd <- Bonds]]]).

state_round_trips_test() ->
    Full = (bond(1))#{identity := {random, <<2#11:2, 5:46>>}, level := unauthenticated, hash := <<9:256>>,
                      subscriptions := #{{<<"nus">>, <<"tx">>} => notify, {<<"hid">>, <<"report_1">>} => indicate}},
    State = state([Full, bond(2)]),
    {ok, Blob} = erx_bt_state:encode(State),
    ?assertEqual({ok, State}, erx_bt_state:decode(Blob)),
    ?assertEqual({ok, state([])}, erx_bt_state:decode(blob([]))).

state_refuses_another_version_test() ->
    <<_, Rest/binary>> = blob([bond(1)]),
    ?assertEqual({error, {version, 1}}, erx_bt_state:decode(<<1, Rest/binary>>)),
    ?assertEqual({error, {version, 3}}, erx_bt_state:decode(<<3, Rest/binary>>)),
    ?assertEqual({error, empty}, erx_bt_state:decode(<<>>)).

state_refuses_every_truncation_and_trailing_octet_test() ->
    Blob = blob([(bond(1))#{hash := <<1:256>>, subscriptions := #{{<<"nus">>, <<"tx">>} => notify}}, bond(2)]),
    [?assertMatch({error, _}, erx_bt_state:decode(binary:part(Blob, 0, N))) || N <- lists:seq(0, byte_size(Blob) - 1)],
    ?assertEqual({error, trailing}, erx_bt_state:decode(<<Blob/binary, 0>>)).

state_refuses_oversized_count_test() ->
    Nine = [bond(N) || N <- lists:seq(1, 9)],
    Blob = iolist_to_binary([2, ?ADDRESS, 9, [binary:part(B, 8, byte_size(B) - 8) || B <- [blob([Bd]) || Bd <- Nine]]]),
    ?assertEqual({error, {too_many_bonds, 9}}, erx_bt_state:decode(Blob)),
    ?assertEqual({error, too_large}, erx_bt_state:encode(state(Nine))).

state_refuses_malformed_fields_test() ->
    One = blob([bond(1)]),
    Field = fun(Offset, Octet) -> <<Head:Offset/binary, _, Tail/binary>> = One, <<Head/binary, Octet, Tail/binary>> end,
    ?assertEqual({error, identity}, erx_bt_state:decode(Field(8 + 16, 2))),
    ?assertEqual({error, {level, 2}}, erx_bt_state:decode(Field(8 + 16 + 39, 2))),
    ?assertEqual({error, {hash_length, 31}}, erx_bt_state:decode(Field(8 + 16 + 40, 31))),
    ?assertEqual({error, header}, erx_bt_state:decode(<<2, 2#11:2, 7:46>>)),
    ?assertEqual({error, address}, erx_bt_state:decode(<<2, 0:48, 0>>)),
    ?assertEqual({error, address}, erx_bt_state:decode(<<2, 2#11:2, (1 bsl 46 - 1):46, 0>>)),
    Private = (bond(1))#{identity := {random, <<2#01:2, 5:46>>}},
    ?assertEqual({error, identity}, erx_bt_state:decode(blob([Private]))),
    AllOnes = (bond(1))#{identity := {random, <<2#11:2, (1 bsl 46 - 1):46>>}},
    ?assertEqual({error, identity}, erx_bt_state:decode(blob([AllOnes]))),
    Again = (bond(1))#{id := id(9)},
    ?assertEqual({error, duplicate_identity}, erx_bt_state:encode(state([bond(1), Again]))),
    ?assertEqual({error, duplicate_identity}, erx_bt_state:decode(joined([bond(1), Again]))),
    Two = blob([(bond(1))#{subscriptions := #{{<<"a">>, <<"x">>} => notify, {<<"b">>, <<"y">>} => notify}}]),
    Swapped = binary:replace(Two, <<1, 1, $a, 1, $x, 1, 1, $b, 1, $y>>, <<1, 1, $b, 1, $y, 1, 1, $a, 1, $x>>),
    ?assertEqual({error, subscription_order}, erx_bt_state:decode(Swapped)),
    Bad = (bond(1))#{subscriptions := #{{<<"Nus">>, <<"tx">>} => notify}},
    ?assertEqual({error, name}, erx_bt_state:decode(blob([Bad]))),
    ?assertEqual({error, too_large}, erx_bt_state:decode(<<One/binary, 0:(8 * ?ERX_BT_STATE_MAX)>>)).

%% No two bonds share an id: the encoder refuses such a state, and the decoder refuses a
%% blob that holds one; a public and a random identity of the same octets are two bonds.
state_refuses_a_shared_id_test() ->
    Twin = (bond(2))#{id := id(1)},
    ?assertEqual({error, duplicate_id}, erx_bt_state:encode(state([bond(1), Twin]))),
    ?assertEqual({error, duplicate_id}, erx_bt_state:decode(joined([bond(1), Twin]))),
    Octets = <<16#C0, 0, 0, 0, 0, 1>>,
    Both = state([(bond(1))#{identity := {public, Octets}}, (bond(2))#{identity := {random, Octets}}]),
    ?assertEqual({ok, Both}, erx_bt_state:decode(blob(maps:get(bonds, Both)))).

%% The largest state the served table lets the store write fits `bt_state_max`: a bond's
%% subscriptions are its link's, so they name only characteristics of the table, each
%% with a configuration attribute, and the largest table is every service abi/gatt
%% declares, the most erx_bt_sup can serve, with GAP's and GATT's own. So `bt_bonds_max` bonds, each with a
%% table hash and subscribed to every such characteristic, are the largest state, and a
%% declaration that would make a put `too_large` fails here.
state_largest_fits_test() ->
    Table = erx_gatt_db:build(?GAP, [erx_gatt_decl:service(Name) || Name <- erx_gatt_decl:names()]),
    Subs = #{{atom_to_binary(Service), atom_to_binary(Char)} => indicate
             || #{source := {configuration, {Service, Char}}} <- erx_gatt_db:range(1, 16#ffff, Table)},
    %% Every table holds GATT's Service Changed, so a pattern that stopped matching fails.
    ?assert(is_map_key({<<"gatt">>, <<"service_changed">>}, Subs)),
    Bonds = [(bond(N))#{hash := <<N:256>>, subscriptions := Subs} || N <- lists:seq(1, ?ERX_BT_BONDS_MAX)],
    {ok, Blob} = erx_bt_state:encode(state(Bonds)),
    ?assert(byte_size(Blob) =< ?ERX_BT_STATE_MAX).

%% ---------------------------------------------------------------- erx_bt_state_file

state_file_test() ->
    Root = string:trim(os:cmd("mktemp -d")),
    Dir = Root,
    ?assertEqual({error, unavailable}, erx_bt_state_file:get(filename:join([Root, "absent", "bt"]))),
    %% The root is the mounted grant's, which the storage domain made: a root that cannot
    %% be listed is unavailable, though the directory above it exists, and a put neither
    %% makes it nor writes, so a grant not mounted is never read as a store without bonds.
    Unmounted = filename:join(Root, "bt"),
    ?assertEqual({error, unavailable}, erx_bt_state_file:get(Unmounted)),
    ?assertEqual({error, unavailable}, erx_bt_state_file:put(Unmounted, 0, <<"one">>)),
    ?assertNot(filelib:is_file(Unmounted)),
    %% An empty listing is a store without bonds.
    ?assertEqual({ok, 0, none}, erx_bt_state_file:get(Dir)),
    %% A put names the generation it was built from and answers the one above it.
    ?assertEqual({ok, 1}, erx_bt_state_file:put(Dir, 0, <<"one">>)),
    ?assertEqual({ok, 1, <<"one">>}, erx_bt_state_file:get(Dir)),
    %% A put of a lower generation that lands after a higher one is never read.
    ?assertEqual({ok, 3}, erx_bt_state_file:put(Dir, 2, <<"three">>)),
    ?assertEqual({ok, 2}, erx_bt_state_file:put(Dir, 1, <<"two">>)),
    ?assertEqual({ok, 3, <<"three">>}, erx_bt_state_file:get(Dir)),
    %% A put's .new name counts in the generation get answers; no other name is read.
    ok = file:write_file(filename:join(Dir, "bonds.7.new"), <<"half">>),
    [ok = file:write_file(filename:join(Dir, Name), <<"x">>) || Name <- ["bonds.09", "bonds.9.old", "bonds.", "notes"]],
    ?assertEqual({ok, 7, <<"three">>}, erx_bt_state_file:get(Dir)),
    %% Once its own file is in place a put deletes every lower name, and no other.
    ?assertEqual({ok, 8}, erx_bt_state_file:put(Dir, 7, <<"eight">>)),
    {ok, Left} = file:list_dir(Dir),
    ?assertEqual(["bonds.", "bonds.09", "bonds.8", "bonds.9.old", "notes"], lists:sort(Left)),
    %% A put whose .new name another put holds answers stale, and leaves that name and the
    %% newest.
    ok = file:write_file(filename:join(Dir, "bonds.9.new"), <<"other">>),
    ?assertEqual({error, stale}, erx_bt_state_file:put(Dir, 8, <<"nine">>)),
    ?assertEqual({ok, <<"other">>}, file:read_file(filename:join(Dir, "bonds.9.new"))),
    ?assertEqual({ok, 9, <<"eight">>}, erx_bt_state_file:get(Dir)),
    %% A newest file that cannot be read is unavailable, as an I/O error says nothing of
    %% its bytes, with the generation the listing names, which `forget all` writes above;
    %% an empty one is a blob that does not decode.
    ok = file:make_dir(filename:join(Dir, "bonds.11")),
    ?assertEqual({error, unavailable, 11}, erx_bt_state_file:get(Dir)),
    ok = file:del_dir(filename:join(Dir, "bonds.11")),
    ok = file:write_file(filename:join(Dir, "bonds.11"), <<>>),
    ?assertEqual({ok, 11, <<>>}, erx_bt_state_file:get(Dir)),
    ok = file:delete(filename:join(Dir, "bonds.11")),
    ok = file:write_file(filename:join(Dir, "bonds.10"), binary:copy(<<0>>, 2 * ?ERX_BT_STATE_MAX)),
    {ok, 10, Big} = erx_bt_state_file:get(Dir),
    ?assertEqual(?ERX_BT_STATE_MAX + 1, byte_size(Big)),
    ?assertEqual({error, unavailable}, erx_bt_state_file:put(filename:join([Root, "absent", "bt"]), 0, <<"x">>)),
    os:cmd("rm -rf " ++ Root).

%% A put syncs the directory once its rename is in place and before it deletes a lower
%% name, so the rename reaches the medium before the put answers ok and before any
%% deletion does. The put's calls of `file` are traced: after the rename the directory
%% is opened with `directory` and synced, and only then is `bonds.1` deleted.
state_file_syncs_directory_after_rename_test() ->
    Root = string:trim(os:cmd("mktemp -d")),
    Dir = Root,
    {ok, 1} = erx_bt_state_file:put(Dir, 0, <<"one">>),
    Tracer = spawn_link(fun() -> traced_calls([]) end),
    erlang:trace_pattern({file, '_', '_'}, true, [local]),
    erlang:trace(self(), true, [call, {tracer, Tracer}]),
    Put = try erx_bt_state_file:put(Dir, 1, <<"two">>)
          after
              erlang:trace(self(), false, [call]),
              erlang:trace_pattern({file, '_', '_'}, false, [local])
          end,
    Delivered = erlang:trace_delivered(self()),
    receive {trace_delivered, _, Delivered} -> ok end,
    Tracer ! {calls, self()},
    Calls = receive {calls, Traced} -> Traced end,
    os:cmd("rm -rf " ++ Root),
    ?assertEqual({ok, 2}, Put),
    Lower = filename:join(Dir, "bonds.1"),
    {BeforeOpen, Opened} = lists:splitwith(fun(Call) -> Call =/= {open, [Dir, [read, directory]]} end, Calls),
    {BeforeSync, Synced} = lists:splitwith(fun({Function, _}) -> Function =/= sync end, Opened),
    ?assertNotEqual([], Synced),
    ?assert(lists:keymember(rename, 1, BeforeOpen)),
    ?assertNot(lists:member({delete, [Lower]}, BeforeOpen ++ BeforeSync)),
    ?assert(lists:member({delete, [Lower]}, Synced)).

%% The traced process is not its own tracer, so a process of its own collects the calls.
traced_calls(Calls) ->
    receive
        {trace, _, call, {file, Function, Args}} -> traced_calls([{Function, Args} | Calls]);
        {calls, Asker} -> Asker ! {calls, lists:reverse(Calls)}
    end.

state_file_names_test() ->
    ?assertEqual({state, 12}, erx_bt_state_file:generation("bonds.12")),
    ?assertEqual({new, 1}, erx_bt_state_file:generation("bonds.1.new")),
    [?assertEqual(other, erx_bt_state_file:generation(Name))
     || Name <- ["bonds.0", "bonds.012", "bonds.1000000000000000000", "bonds.", "bonds.1.old", "bonds.1.new.new", "bonds.-1", "bonds.1x",
                 "bonds." ++ [16#661], "state", <<"bonds.1">>, [$b | improper]]].

%% A planted name of the highest generation a name carries leaves no generation above it:
%% a put past it is refused before it writes or deletes anything, so no put answers ok
%% with a file the next listing does not read.
state_file_refuses_a_generation_past_its_names_test() ->
    Root = string:trim(os:cmd("mktemp -d")),
    Dir = Root,
    {ok, 1} = erx_bt_state_file:put(Dir, 0, <<"one">>),
    ok = file:write_file(filename:join(Dir, "bonds.999999999999999999.new"), <<"planted">>),
    {ok, Highest, <<"one">>} = erx_bt_state_file:get(Dir),
    {ok, Before} = file:list_dir(Dir),
    ?assertEqual({error, unavailable}, erx_bt_state_file:put(Dir, Highest, <<"two">>)),
    {ok, After} = file:list_dir(Dir),
    ?assertEqual(lists:sort(Before), lists:sort(After)),
    ?assertEqual({ok, Highest, <<"one">>}, erx_bt_state_file:get(Dir)),
    os:cmd("rm -rf " ++ Root).

%% Two puts of one generation: the second's create, made while the first's `.new` name
%% stands, is refused `stale`, and only the first lands; the second writes, renames and
%% deletes nothing, so it never replaces the first's file.
state_file_second_put_of_a_generation_is_stale_test() ->
    Root = string:trim(os:cmd("mktemp -d")),
    Dir = Root,
    {ok, 1} = erx_bt_state_file:put(Dir, 0, <<"one">>),
    First = filename:join(Dir, "bonds.2.new"),
    ok = file:write_file(First, <<"first">>),
    ?assertEqual({error, stale}, erx_bt_state_file:put(Dir, 1, <<"second">>)),
    ?assertEqual({ok, <<"first">>}, file:read_file(First)),
    ?assertEqual({ok, 2, <<"one">>}, erx_bt_state_file:get(Dir)),
    ok = file:rename(First, filename:join(Dir, "bonds.2")),
    ?assertEqual({ok, 2, <<"first">>}, erx_bt_state_file:get(Dir)),
    os:cmd("rm -rf " ++ Root).

%% The directory as the store is given it, a binary (erx_ns:place(bt_state) answers
%% `<<"/data/bt">>`): a put is kept and read back as over a string directory.
state_file_over_a_binary_dir_test() ->
    Root = string:trim(os:cmd("mktemp -d")),
    Dir = unicode:characters_to_binary(Root),
    ?assertEqual({ok, 1}, erx_bt_state_file:put(Dir, 0, <<"one">>)),
    ?assertEqual({ok, 1, <<"one">>}, erx_bt_state_file:get(Dir)),
    ?assertEqual({ok, ["bonds.1"]}, file:list_dir(Root)),
    os:cmd("rm -rf " ++ Root).

%% ---------------------------------------------------------------- the store

%% The scripted backend, a fake of the vault's state slot (docs/design-system.md, "State
%% slots"): Gets and Puts are the answers in order, then `read` and `ok`; a `newest_unread`
%% get answers unavailable with the generation, as the development file's does for a
%% newest file it cannot read. It publishes a
%% put only while it still has the generation the put names, raising it by one, and
%% answers any other `stale`; a scripted blob is generation 1. A `landed` put publishes
%% as an `ok` one would and answers `unavailable`, a `stale` one answers so whatever it
%% names, and `{publish, Blob}` publishes as a put the store never saw confirmed would.
script(Medium, Gets, Puts) ->
    Generation = case Medium of none -> 0; _ -> 1 end,
    spawn(fun() -> script_loop({Generation, Medium}, Gets, Puts) end).

script_loop({Generation, Medium} = Kept, Gets, Puts) ->
    receive
        {get, From} ->
            {Step, Rest} = next(Gets, read),
            case Step of
                read -> From ! {script, {ok, Generation, Medium}};
                unavailable -> From ! {script, {error, unavailable}};
                garbage -> From ! {script, {ok, Generation, <<"not a state">>}};
                newest_unread -> From ! {script, {error, unavailable, Generation}};
                hang -> ok
            end,
            script_loop(Kept, Rest, Puts);
        {put, Put, Blob, From} ->
            {Step, Rest} = next(Puts, ok),
            Named = Put =:= Generation,
            Landed = {Generation + 1, Blob},
            {Answer, Next} = case Step of
                                 hang -> {hang, Kept};
                                 _ when not Named -> {{error, stale}, Kept};
                                 ok -> {{ok, Generation + 1}, Landed};
                                 lost -> {{error, unavailable}, Kept};
                                 landed -> {{error, unavailable}, Landed};
                                 stale -> {{error, stale}, Kept};
                                 too_large -> {{error, too_large}, Kept}
                             end,
            Answer =:= hang orelse (From ! {script, Answer}),
            script_loop(Next, Gets, Rest);
        {publish, Blob, From} ->
            From ! {script, Generation + 1},
            script_loop({Generation + 1, Blob}, Gets, Puts);
        {medium, From} ->
            From ! {script, Medium},
            script_loop(Kept, Gets, Puts)
    end.

next([Step | Rest], _Default) -> {Step, Rest};
next([], Default) -> {Default, []}.

ask(Script, Message) ->
    Script ! Message,
    receive {script, Answer} -> Answer end.

medium(Script) ->
    case ask(Script, {medium, self()}) of
        none -> none;
        Blob -> {ok, State} = erx_bt_state:decode(Blob), State
    end.

start(Medium, Gets, Puts) -> start(Medium, Gets, Puts, 500).

start(Medium, Gets, Puts, Timeout) -> start(Medium, Gets, Puts, Timeout, #{}).

start(Medium, Gets, Puts, Timeout, Options) ->
    Script = script(Medium, Gets, Puts),
    Backend = #{get => fun() -> ask(Script, {get, self()}) end,
                put => fun(Generation, Blob) -> ask(Script, {put, Generation, Blob, self()}) end},
    {start_backend(Backend, Timeout, Options), Script}.

start_backend(Backend, Timeout) -> start_backend(Backend, Timeout, #{}).

%% A start begins with the test's mailbox empty, so what it counts is its own.
start_backend(Backend, Timeout, Options) ->
    flush(),
    Test = self(),
    [begin exit(whereis(Name), kill), wait_unregistered(Name) end || Name <- [erx_bt_fs, erx_bt_store], is_pid(whereis(Name))],
    register(erx_bt_fs, spawn(fun() -> forward(Test, window) end)),
    %% A recovery waits a minute unless the case paces it, so no case ends by a pause it
    %% does not test, however slow the host.
    Paced = maps:merge(#{pace => {60000, 60000}}, Options),
    {ok, Store} = erx_bt_store:start_link(Paced#{backend => Backend, timeout => Timeout, facet => bt_state}),
    unlink(Store),
    Store.

stop(Store) ->
    Monitor = monitor(process, Store),
    exit(Store, kill),
    receive {'DOWN', Monitor, _, _, _} -> ok end,
    flush().

flush() -> receive _ -> flush() after 0 -> ok end.

forward(Test, Tag) ->
    receive Message -> Test ! {Tag, self(), Message}, forward(Test, Tag) end.

%% A link stand-in that forwards what the store sends it.
fake_link() ->
    Test = self(),
    spawn(fun() -> forward(Test, link) end).

paired(N) -> maps:with([identity, irk, ltk, level], bond(N)).

keep(Link, N) ->
    erx_bt_store ! {erx_bt_link, Link, {keep, 7, paired(N), #{{nus, tx} => notify, {nus, rx} => none}}}.

%% The store's answer to a `keep`, or, if the store ends first, why it ended, so a failure
%% in the store names its own function.
kept(Link) ->
    Monitor = monitor(process, erx_bt_store),
    receive
        {link, Link, {store, {kept, Answer}}} -> demonitor(Monitor, [flush]), Answer;
        {'DOWN', Monitor, process, _, Why} -> {store_down, Why}
    after 7000 -> demonitor(Monitor, [flush]), no_answer
    end.

outcome(Link) ->
    receive {window, _, {outcome, Link, 7, Outcome}} -> Outcome after 1000 -> no_outcome end.

identities(none) -> [];
identities(#{bonds := Bonds}) -> [Identity || #{identity := Identity} <- Bonds].

start_reading_none_makes_the_address_test() ->
    {Store, Script} = start(none, [], []),
    #{store := read, reason := none, bonds := [], address := <<2#11:2, _:46>> = Address} = erx_bt_store:facts(),
    ?assertEqual(read, erx_bt_store:known()),
    ?assertEqual(Address, erx_bt_store:address()),
    Link = fake_link(),
    keep(Link, 1),
    {ok, Id} = kept(Link),
    ?assertEqual(#{address => Address, bonds => [(bond(1))#{id := Id, subscriptions := #{{<<"nus">>, <<"tx">>} => notify}}]},
                 medium(Script)),
    stop(Store).

start_reading_a_state_takes_its_address_and_bonds_test() ->
    {Store, _} = start(blob([bond(1)]), [], []),
    ?assertMatch(#{store := read, address := ?ADDRESS, bonds := [{{public, <<0, 0, 0, 0, 0, 1>>}, authenticated}]},
                 erx_bt_store:facts()),
    stop(Store).

%% A start that cannot read runs without bonds and refuses every change but `forget all`,
%% which replaces the blob under the address in use.
start_unreadable_refuses_changes_until_forget_all_test_() ->
    [fun() -> start_unread(Get, Reason) end || {Get, Reason} <- [{unavailable, store_unavailable},
                                                                {garbage, store_unreadable}]].

start_unread(Get, Reason) ->
    {Store, Script} = start(blob([bond(1)]), [Get], []),
    #{store := unknown, reason := Reason, bonds := [], address := Address} = erx_bt_store:facts(),
    ?assertNotEqual(?ADDRESS, Address),
    ?assertEqual({unknown, start}, erx_bt_store:known()),
    ?assertEqual(none, erx_bt_store:resolve({public, <<0, 0, 0, 0, 0, 1>>})),
    Link = fake_link(),
    keep(Link, 2),
    ?assertEqual({error, unavailable}, kept(Link)),
    ?assertEqual({failed, unavailable}, outcome(Link)),
    ?assertEqual({error, eio}, erx_bt_store:forget(id(1))),
    ?assertEqual([{public, <<0, 0, 0, 0, 0, 1>>}], identities(medium(Script))),
    ?assertEqual(ok, erx_bt_store:forget(all)),
    ?assertEqual(#{address => Address, bonds => []}, medium(Script)),
    ?assertMatch(#{store := read, reason := none}, erx_bt_store:facts()),
    ?assertEqual(read, erx_bt_store:known()),
    stop(Store).

%% A put that reached the medium and answered unavailable fails its pairing; the next
%% pairing reads first and keeps both bonds.
unconfirmed_put_reads_before_the_next_change_test() ->
    {Store, Script} = start(blob([]), [], [landed]),
    First = fake_link(),
    keep(First, 1),
    ?assertEqual({error, unavailable}, kept(First)),
    ?assertEqual({failed, unavailable}, outcome(First)),
    ?assertMatch(#{store := unknown, reason := store_unavailable, bonds := []}, erx_bt_store:facts()),
    ?assertEqual({unknown, put}, erx_bt_store:known()),
    Second = fake_link(),
    keep(Second, 2),
    ?assertMatch({ok, <<_:256>>}, kept(Second)),
    ?assertEqual([identity(1), identity(2)], identities(medium(Script))),
    ?assertEqual(identities(medium(Script)), [I || {I, _} <- maps:get(bonds, erx_bt_store:facts())]),
    ?assertEqual(read, erx_bt_store:known()),
    stop(Store).

identity(N) -> maps:get(identity, bond(N)).

%% Bond N's record, as the control tree names it, under Id.
record(Id, N) -> #{id => Id, address => <<0, 0, 0, 0, 0, N>>, type => public, level => authenticated}.

keep_of_a_dead_link_still_reaches_the_window_test() ->
    {Store, Script} = start(none, [], []),
    Link = spawn(fun() -> ok end),
    Monitor = monitor(process, Link),
    receive {'DOWN', Monitor, _, _, _} -> ok end,
    keep(Link, 1),
    ?assertMatch({bonded, #{id := <<_:256>>, address := <<0, 0, 0, 0, 0, 1>>, type := public, level := authenticated}}, outcome(Link)),
    ?assertEqual([identity(1)], identities(medium(Script))),
    ?assertMatch(#{links := 0}, erx_bt_store:facts()),
    stop(Store).

keep_refuses_a_kept_identity_and_a_ninth_bond_test() ->
    {Store, Script} = start(blob([bond(N) || N <- lists:seq(1, 8)]), [], []),
    Link = fake_link(),
    keep(Link, 3),
    ?assertEqual({error, already_bonded}, kept(Link)),
    ?assertEqual({failed, already_bonded}, outcome(Link)),
    keep(Link, 9),
    ?assertEqual({error, bonds_full}, kept(Link)),
    ?assertEqual({failed, bonds_full}, outcome(Link)),
    ?assertEqual(8, length(identities(medium(Script)))),
    stop(Store).

%% A resolvable private address with the top bits 01, prand above and ah(IRK, prand) below.
private_address(Irk, Prand) ->
    {random, <<Prand/binary, (erx_smp_crypto:ah(Irk, Prand))/binary>>}.

resolve_answers_one_bond_without_any_irk_test() ->
    Zero = (bond(3))#{irk := <<0:128>>},
    Subscribed = (bond(2))#{hash := <<5:256>>, subscriptions := #{{<<"nus">>, <<"tx">>} => indicate,
                                                                  {<<"no_such_service_zz">>, <<"tx">>} => notify}},
    {Store, _} = start(blob([bond(1), Subscribed, Zero]), [], []),
    #{irk := Irk2} = Subscribed,
    Prand = <<2#01:2, 12345:22>>,
    Answer = erx_bt_store:resolve(private_address(Irk2, Prand)),
    ?assertEqual(#{id => id(2), ltk => maps:get(ltk, Subscribed), level => authenticated, identity => identity(2),
                   hash => <<5:256>>, subscriptions => #{{nus, tx} => indicate}}, Answer),
    ?assertEqual(Answer, erx_bt_store:resolve(identity(2))),
    ?assertEqual(none, erx_bt_store:resolve(private_address(<<0:128>>, Prand))),
    ?assertEqual(none, erx_bt_store:resolve({random, <<Prand/binary, 0:24>>})),
    ?assertEqual(none, erx_bt_store:resolve({random, <<0, 0, 0, 0, 0, 2>>})),
    Wire = term_to_binary(Answer),
    [?assertEqual(nomatch, binary:match(Wire, Irk)) || #{irk := Irk} <- [bond(1), Subscribed, Zero], Irk =/= <<0:128>>],
    stop(Store).

%% Forgetting a bond ends the link whose address resolved to it at its start.
forget_ends_the_links_of_that_bond_test() ->
    {Store, Script} = start(blob([bond(1), bond(2)]), [], []),
    Test = self(),
    Resolver = fun(N) -> spawn(fun() -> _ = erx_bt_store:resolve(identity(N)), forward(Test, link) end) end,
    One = Resolver(1),
    Two = Resolver(2),
    wait_links(2),
    ?assertEqual({error, enoent}, erx_bt_store:forget(id(9))),
    ?assertEqual(ok, erx_bt_store:forget(id(1))),
    receive {link, One, {store, forgotten}} -> ok after 2000 -> error(not_forgotten) end,
    receive {link, Two, {store, forgotten}} -> error(other_forgotten) after 100 -> ok end,
    ?assertEqual([identity(2)], identities(medium(Script))),
    ?assertMatch(#{links := 1}, erx_bt_store:facts()),
    exit(Two, kill),
    wait_links(0),
    stop(Store).

%% `bonds/0` gives each kept bond's record, no key, in the order of their ids whatever
%% the state's order or their addresses' (bond 1's address is below bond 2's, its id
%% above); after an unconfirmed put, the bonds the store holds; and `eio` while the
%% store is unknown since its start.
bonds_are_records_in_the_order_of_their_ids_test() ->
    {Store, _} = start(blob([(bond(1))#{id := id(9)}, bond(2)]), [], [lost]),
    ?assertEqual({ok, [record(id(2), 2), record(id(9), 1)]}, erx_bt_store:bonds()),
    Link = fake_link(),
    keep(Link, 3),
    ?assertEqual({error, unavailable}, kept(Link)),
    ?assertEqual({unknown, put}, erx_bt_store:known()),
    ?assertEqual({ok, [record(id(2), 2), record(id(9), 1)]}, erx_bt_store:bonds()),
    stop(Store),
    {Unread, _} = start(blob([bond(1)]), [unavailable], []),
    ?assertEqual({error, eio}, erx_bt_store:bonds()),
    stop(Unread).

%% A kept bond's id (docs/design-bluetooth.md, "A bond's name is made with its key"): 32
%% lower-case hexadecimal digits, given alike by the link's `kept`,
%% the window's outcome and `resolve/1`; drawn afresh for the same phone after a forget;
%% forgotten by it, `enoent` once gone.
bond_id_is_drawn_at_keep_test() ->
    {Store, Script} = start(none, [], []),
    Pair = fun() ->
                   Link = fake_link(),
                   keep(Link, 1),
                   {ok, Id} = kept(Link),
                   ?assertEqual({bonded, record(Id, 1)}, outcome(Link)),
                   Id
           end,
    First = Pair(),
    ?assertMatch({match, _}, re:run(First, "^[0-9a-f]{32}$")),
    ?assertMatch(#{id := First}, erx_bt_store:resolve(identity(1))),
    ?assertMatch(#{bonds := [#{id := First}]}, medium(Script)),
    ?assertEqual({error, enoent}, erx_bt_store:forget(id(0))),
    ?assertEqual(ok, erx_bt_store:forget(First)),
    ?assertEqual(none, erx_bt_store:resolve(identity(1))),
    ?assertEqual({error, enoent}, erx_bt_store:forget(First)),
    Second = Pair(),
    ?assertNotEqual(First, Second),
    ?assertMatch(#{id := Second}, erx_bt_store:resolve(identity(1))),
    stop(Store).

%% The state lost to a blob that does not decode held bond 1 under id 1; after `forget
%% all` the next bond's id is none it held, whatever the store now counts.
bond_id_owes_nothing_to_a_lost_state_test() ->
    {Store, _} = start(blob([bond(1)]), [garbage], []),
    ?assertEqual(ok, erx_bt_store:forget(all)),
    Link = fake_link(),
    keep(Link, 2),
    {ok, Id} = kept(Link),
    ?assertNotEqual(maps:get(id, bond(1)), Id),
    stop(Store).

%% A random source that repeats a kept bond's id once: the store draws again, and the
%% new bond is kept under a fresh id.
bond_id_drawn_again_on_a_clash_test() ->
    Source = fun() ->
                     case get(drawn) of
                         undefined -> put(drawn, once), <<1:128>>;
                         once -> crypto:strong_rand_bytes(16)
                     end
             end,
    {Store, Script} = start(blob([bond(1)]), [], [], 500, #{id_source => Source}),
    Link = fake_link(),
    keep(Link, 2),
    {ok, Id} = kept(Link),
    ?assertNotEqual(maps:get(id, bond(1)), Id),
    ?assertEqual([id(1), Id], [Kept || #{id := Kept} <- maps:get(bonds, medium(Script))]),
    stop(Store).

%% The two identities of one address (row 4127): a public and a random bond of the same
%% octets are two bonds with two ids.
two_identities_of_one_address_test() ->
    Octets = <<16#C0, 0, 0, 0, 0, 1>>,
    {Store, Script} = start(none, [], []),
    Pair = fun(Type) ->
                   Link = fake_link(),
                   erx_bt_store ! {erx_bt_link, Link, {keep, 7, (paired(1))#{identity := {Type, Octets}}, #{}}},
                   {ok, Id} = kept(Link),
                   Id
           end,
    Public = Pair(public),
    Random = Pair(random),
    ?assertNotEqual(Public, Random),
    ?assertEqual(ok, erx_bt_store:forget(Public)),
    ?assertEqual([{random, Octets}], identities(medium(Script))),
    ?assertEqual({error, enoent}, erx_bt_store:forget(Public)),
    ?assertMatch(#{id := Random}, erx_bt_store:resolve({random, Octets})),
    stop(Store).

wait_links(N) ->
    case erx_bt_store:facts() of
        #{links := N} -> ok;
        _ -> timer:sleep(10), wait_links(N)
    end.

subscriptions_and_served_change_the_links_bond_test() ->
    {Store, Script} = start(blob([bond(1)]), [], [ok, ok, lost]),
    Test = self(),
    Link = spawn(fun() -> _ = erx_bt_store:resolve(identity(1)), forward(Test, link) end),
    wait_links(1),
    erx_bt_store ! {erx_bt_link, Link, {subscriptions, #{{nus, tx} => indicate}}},
    ?assertEqual({ok, id(1)}, kept(Link)),
    erx_bt_store ! {erx_bt_link, Link, {served, <<3:256>>}},
    #{bonds := [Bond]} = (fun W() -> case medium(Script) of #{bonds := [#{hash := <<3:256>>}]} = M -> M;
                                                            _ -> timer:sleep(10), W() end end)(),
    ?assertEqual(#{{<<"nus">>, <<"tx">>} => indicate}, maps:get(subscriptions, Bond)),
    erx_bt_store ! {erx_bt_link, Link, {subscriptions, #{}}},
    ?assertEqual({error, unavailable}, kept(Link)),
    Stranger = fake_link(),
    erx_bt_store ! {erx_bt_link, Stranger, {subscriptions, #{}}},
    ?assertEqual({error, unavailable}, kept(Stranger)),
    stop(Store).

%% Every backend call ends at bt_store_timeout_ms itself: a get at the start, a put of a
%% pairing, whose window still hears the outcome.
backend_that_never_answers_test_() ->
    {timeout, 30, fun() ->
        T0 = erlang:monotonic_time(millisecond),
        {Hung, _} = start(blob([bond(1)]), [hang], [], ?ERX_BT_STORE_TIMEOUT_MS),
        ?assert(erlang:monotonic_time(millisecond) - T0 >= ?ERX_BT_STORE_TIMEOUT_MS),
        ?assertMatch(#{store := unknown, reason := store_unavailable}, erx_bt_store:facts()),
        stop(Hung),
        {Store, _} = start(blob([]), [], [hang], ?ERX_BT_STORE_TIMEOUT_MS),
        Link = fake_link(),
        keep(Link, 1),
        ?assertEqual({error, unavailable}, kept(Link)),
        ?assertEqual({failed, unavailable}, outcome(Link)),
        ?assertMatch(#{store := unknown, reason := store_unavailable}, erx_bt_store:facts()),
        stop(Store),
        %% A bonded link's configuration write: the store answers unavailable at its
        %% deadline, keeps the bond's subscriptions as they were and reads first next time.
        {Bonded, _} = start(blob([bond(1)]), [], [hang], 300),
        Test = self(),
        Writer = spawn(fun() -> _ = erx_bt_store:resolve(identity(1)), forward(Test, link) end),
        wait_links(1),
        erx_bt_store ! {erx_bt_link, Writer, {subscriptions, #{{nus, tx} => notify}}},
        ?assertEqual({error, unavailable}, kept(Writer)),
        ?assertMatch(#{store := unknown, reason := store_unavailable}, erx_bt_store:facts()),
        ?assertMatch(#{subscriptions := Kept} when map_size(Kept) =:= 0, erx_bt_store:resolve(identity(1))),
        stop(Bonded)
    end}.

%% Neither the status nor a raise's reason shows a key.
no_key_in_status_or_crash_test() ->
    {Store, _} = start(blob([bond(1), bond(2)]), [], []),
    Status = term_to_binary(sys:get_status(erx_bt_store)),
    Keys = lists:append([[Irk, Ltk] || #{irk := Irk, ltk := Ltk} <- [bond(1), bond(2)]]),
    [?assertEqual(nomatch, binary:match(Status, Key)) || Key <- Keys],
    Monitor = monitor(process, Store),
    erx_bt_store ! {erx_bt_link, self(), {keep, 1, paired(1), not_a_map}},
    Reason = receive {'DOWN', Monitor, _, _, R} -> R after 2000 -> no_exit end,
    ?assertMatch({shutdown, {raised, error, #{store := read}}}, Reason),
    [?assertEqual(nomatch, binary:match(term_to_binary(Reason), Key)) || Key <- Keys],
    flush().

%% ---------------------------------------------------------------- recovery

%% Runs Case over a registry of facets as erx_facets keeps it before any install and,
%% with `agent`, a stand-in for the connection agent, which answers a changed/1 request
%% once an installation has followed the generation it names; the registry, the agent
%% and the store are undone whatever the case does.
registry(Agent, Case) ->
    persistent_term:put({erx, facets}, erx_facets:value(0, #{})),
    Agent =:= agent andalso register(erx_connections, spawn(fun connection_agent/0)),
    try
        Case()
    after
        [begin exit(whereis(Name), kill), wait_unregistered(Name) end
         || Name <- [erx_connections, erx_bt_store], is_pid(whereis(Name))],
        persistent_term:erase({erx, facets}),
        flush()
    end.

connection_agent() ->
    receive
        {'$gen_call', From, {changed, Generation}} ->
            spawn(fun() -> changed_after(From, Generation) end),
            connection_agent()
    end.

changed_after(From, Generation) ->
    case erx_facets:generation() > Generation of
        true -> gen:reply(From, ok);
        false -> timer:sleep(5), changed_after(From, Generation)
    end.

%% The storage domain's bt_state grant installed, as the system domain's connection
%% agent installs it, a first grant or a storage restart's re-grant.
grant() ->
    erx_facets:install(#{bt_state => {?ERX_SERVICE_FILES, erx_facets:files(self(), <<>>, rw)}}).

%% The scripted backend behind the grant: until the registry holds bt_state its files
%% answer nothing, as a facet entry with no installed grant answers eio; and each get is
%% told to the test with the time it was made.
granted(Script) ->
    Test = self(),
    #{get => fun() ->
                     Test ! {get, erlang:monotonic_time(millisecond)},
                     case erx_facets:find(bt_state) of
                         undefined -> {error, unavailable};
                         _ -> ask(Script, {get, self()})
                     end
             end,
      put => fun(Generation, Blob) -> ask(Script, {put, Generation, Blob, self()}) end}.

gets() -> receive {get, At} -> [At | gets()] after 0 -> [] end.

ended(Store, Within) ->
    Monitor = monitor(process, Store),
    receive {'DOWN', Monitor, process, Store, Why} -> Why after Within -> demonitor(Monitor, [flush]), running end.

%% The start waits for the bt_state grant within bt_store_timeout_ms, one deadline over
%% the wait and the read, and reads once it is installed: a grant installed after the
%% domain's start has begun is no store unavailable.
start_waits_for_the_grant_test() ->
    registry(agent, fun() ->
        Script = script(blob([bond(1)]), [], []),
        spawn(fun() -> timer:sleep(200), grant() end),
        T0 = erlang:monotonic_time(millisecond),
        _Store = start_backend(granted(Script), 1000),
        ?assertMatch(#{store := read, reason := none, address := ?ADDRESS}, erx_bt_store:facts()),
        ?assert(erlang:monotonic_time(millisecond) - T0 < 1000)
    end).

%% A start whose wait passes with no grant is unknown since its start, and the grant's
%% installation makes it read again, not its next pause, a minute away: the read answers, so
%% the store ends, and the domain's restart reads the state and makes its address in one
%% bring-up.
unavailable_start_reads_at_an_installation_test() ->
    registry(agent, fun() ->
        Script = script(blob([bond(1)]), [], []),
        Store = start_backend(granted(Script), 200),
        ?assertMatch(#{store := unknown, reason := store_unavailable}, erx_bt_store:facts()),
        grant(),
        ?assertEqual({shutdown, store_recovered}, ended(Store, 5000))
    end).

%% The planned end reads as what it is: one notice, logged before the store ends, that
%% storage answered and the domain restarts to read it, whatever storage held.
planned_end_logs_one_notice_test() ->
    registry(agent, fun() ->
        ok = logger:add_handler(?MODULE, ?MODULE, #{config => #{test => self()}}),
        try
            Script = script(blob([bond(1)]), [], []),
            Store = start_backend(granted(Script), 200),
            grant(),
            ?assertEqual({shutdown, store_recovered}, ended(Store, 5000)),
            ?assertEqual([{notice, "erx_bt_store: storage answered; the domain restarts to read it"}],
                         [logged_line(Event) || Event <- logged([]), logged_by(Event, Store), level(Event) =:= notice])
        after
            logger:remove_handler(?MODULE)
        end
    end).

-doc false.
log(Event, #{config := #{test := Test}}) ->
    Test ! {logged, Event}.

logged(Events) ->
    receive {logged, Event} -> logged([Event | Events])
    after 0 -> lists:reverse(Events)
    end.

logged_by(#{meta := #{pid := Pid}}, Store) -> Pid =:= Store.

level(#{level := Level}) -> Level.

logged_line(#{level := Level, msg := {report, Report}}) -> {Level, Report};
logged_line(#{level := Level, msg := {string, Text}}) -> {Level, lists:flatten(Text)};
logged_line(#{level := Level, msg := {Format, Args}}) -> {Level, lists:flatten(io_lib:format(Format, Args))}.

%% With the grant installed and its reads unavailable, the store reads again, paced: the
%% pause doubles from the first to the cap and stays there, each read under the per-read
%% deadline, one at a time, and the store answers between them. The first read the
%% backend answers ends the store.
installed_but_stalled_reads_retry_paced_test_() ->
    {timeout, 30, fun() ->
        registry(no_agent, fun() ->
            Script = script(blob([bond(1)]), [unavailable, unavailable, unavailable, hang, unavailable], []),
            grant(),
            Store = start_backend(granted(Script), 150, #{pace => {100, 400}}),
            ?assertMatch(#{store := unknown, reason := store_unavailable}, erx_bt_store:facts()),
            ?assertEqual({shutdown, store_recovered}, ended(Store, 10000)),
            [Start, R1, R2, R3, R4, R5] = gets(),
            Pauses = [R1 - Start, R2 - R1, R3 - R2, R4 - R3, R5 - R4],
            [?assert(Pause >= Least) || {Pause, Least} <- lists:zip(Pauses, [100, 200, 400, 150 + 400, 400])],
            ?assert(R5 - R4 < 800)
        end)
    end}.

%% A read that answers unavailable with a generation is no answer: the recovery reads
%% on, paced, and only the first read that gives a blob ends the store, so a newest file
%% that never reads does not restart the domain at every pause.
newest_unread_recovery_reads_on_test_() ->
    {timeout, 30, fun() -> registry(no_agent, fun() ->
        Script = script(blob([bond(1)]), [newest_unread, newest_unread, newest_unread], []),
        grant(),
        Store = start_backend(granted(Script), 150, #{pace => {50, 50}}),
        ?assertEqual({shutdown, store_recovered}, ended(Store, 3000)),
        ?assertEqual(4, length(gets()))
    end) end}.

%% An installation starts the pause again from its first wait: two pauses have doubled
%% it to 400 when the grant's installation reads, and storage still leaves that read
%% unanswered, so the next read follows the first pause, 100, not 800.
an_installation_starts_the_pause_again_test_() ->
    {timeout, 30, fun() ->
        registry(agent, fun() ->
            Script = script(blob([bond(1)]), [unavailable, unavailable, unavailable, unavailable], []),
            grant(),
            Store = start_backend(granted(Script), 150, #{pace => {100, 1600}}),
            timer:sleep(450),
            grant(),
            ?assertEqual({shutdown, store_recovered}, ended(Store, 10000)),
            [_Start, _R1, _R2, R3, R4] = gets(),
            ?assert(R4 - R3 >= 100),
            ?assert(R4 - R3 < 600)
        end)
    end}.

%% A grant that has ended, as a data tree's grant ends when its volume has nothing to
%% serve on this boot, answers no read until its successor is installed: the start's read
%% logs `bt_state_unavailable` once, and the store reads nothing more, neither on its pace
%% nor at an installation that leaves the ended grant in place; its successor's
%% installation reads at once, and that read ends the store.
ended_grant_reads_only_at_its_successor_test() ->
    registry(agent, fun() ->
        ok = logger:add_handler(?MODULE, ?MODULE, #{config => #{test => self()}}),
        try
            Script = script(blob([bond(1)]), [], []),
            Ended = ended_process(),
            erx_facets:install(#{bt_state => {?ERX_SERVICE_FILES, erx_facets:files(Ended, <<>>, rw)}}),
            Store = start_backend(ended_grant(Ended, Script), 150, #{pace => {20, 20}}),
            ?assertMatch(#{store := unknown, reason := store_unavailable}, erx_bt_store:facts()),
            ?assertEqual(running, ended(Store, 300)),
            erx_facets:install(#{other => {?ERX_SERVICE_FILES, erx_facets:files(self(), <<>>, rw)}}),
            ?assertEqual(running, ended(Store, 200)),
            ?assertEqual(1, length(gets())),
            ?assertEqual([{warning, #{what => bt_state_unavailable}}],
                         [logged_line(Event) || Event <- logged([]), logged_by(Event, Store), level(Event) =:= warning]),
            grant(),
            ?assertEqual({shutdown, store_recovered}, ended(Store, 5000))
        after
            logger:remove_handler(?MODULE)
        end
    end).

%% A re-grant installed while the grant it replaces still lives: the read through the
%% successor follows it in place of the earlier grant, whose end later is no fault of the
%% store's, which keeps waiting.
a_replaced_grant_ending_is_no_fault_test() ->
    registry(agent, fun() ->
        Script = script(blob([bond(1)]), [unavailable, unavailable], []),
        [Earlier, Successor] = [spawn(fun() -> receive stop -> ok end end) || _ <- [1, 2]],
        try
            erx_facets:install(#{bt_state => {?ERX_SERVICE_FILES, erx_facets:files(Earlier, <<>>, rw)}}),
            Store = start_backend(granted(Script), 150, #{pace => {5000, 5000}}),
            erx_facets:install(#{bt_state => {?ERX_SERVICE_FILES, erx_facets:files(Successor, <<>>, rw)}}),
            receive {get, _} -> ok end,
            receive {get, _} -> ok after 2000 -> error(no_read_at_the_re_grant) end,
            ?assertMatch(#{store := unknown, reason := store_unavailable}, erx_bt_store:facts()),
            exit(Earlier, kill),
            ?assertEqual(running, ended(Store, 300))
        after
            [exit(Pid, kill) || Pid <- [Earlier, Successor]]
        end
    end).

%% A process that has ended, as the pid of a grant whose server ended.
ended_process() ->
    {Pid, Monitor} = spawn_monitor(fun() -> ok end),
    receive {'DOWN', Monitor, process, Pid, _} -> Pid end.

%% The backend behind a grant that ended: while the registry holds that grant its reads
%% answer unavailable, as a request to an ended grant answers eio; a successor's reads
%% reach Script. Each get is told to the test.
ended_grant(Ended, Script) ->
    Test = self(),
    #{get => fun() ->
                     Test ! {get, erlang:monotonic_time(millisecond)},
                     case erx_facets:find(bt_state) of
                         Ended -> {error, unavailable};
                         _Successor -> ask(Script, {get, self()})
                     end
             end,
      put => fun(Generation, Blob) -> ask(Script, {put, Generation, Blob, self()}) end}.

%% A start whose blob does not decode waits for `forget all` and never reads again on its
%% own, so no recovery reads past corruption or ends the store for it.
corrupt_start_never_reads_again_test() ->
    registry(agent, fun() ->
        Script = script(blob([bond(1)]), [garbage], []),
        grant(),
        Store = start_backend(granted(Script), 150, #{pace => {50, 50}}),
        grant(),
        ?assertEqual(running, ended(Store, 400)),
        ?assertEqual(1, length(gets())),
        ?assertMatch(#{store := unknown, reason := store_unreadable}, erx_bt_store:facts())
    end).

%% `forget all` during the recovery makes the store read, and neither a pause nor an
%% installation after it reads again or ends the store, so nothing brings back the state
%% it forgot.
forget_all_during_recovery_test() ->
    registry(agent, fun() ->
        Script = script(blob([bond(1)]), [unavailable], []),
        grant(),
        Store = start_backend(granted(Script), 150, #{pace => {300, 300}}),
        ?assertMatch(#{store := unknown, reason := store_unavailable}, erx_bt_store:facts()),
        ?assertEqual(ok, erx_bt_store:forget(all)),
        grant(),
        ?assertEqual(running, ended(Store, 800)),
        ?assertEqual(2, length(gets())),
        ?assertMatch(#{store := read, bonds := []}, erx_bt_store:facts()),
        ?assertMatch(#{bonds := []}, medium(Script))
    end).

%% The store's table, explored: every start state, request, put answer and read answer.
%% After each request the answer is the model's, and a read store's bonds are the
%% medium's.
explored_store_table_test_() ->
    {timeout, 120, fun() ->
        [explore(Known, Request, Put, Reread)
         || Known <- [read, unknown_start, unknown_put],
            Request <- [keep_new, keep_kept, forget_one, forget_missing, forget_all],
            Put <- [ok, lost, landed, stale],
            Reread <- [read, unavailable, newest_unread, garbage]]
    end}.

explore(Known, Request, Put, Reread) ->
    {Gets, Puts} = case Known of
                       read -> {[], [Put]};
                       unknown_start -> {[unavailable], [Put]};
                       unknown_put -> {[read, Reread], [lost, Put]}
                   end,
    {Store, Script} = start(blob([bond(1)]), Gets, Puts),
    Known =:= unknown_put andalso begin L = fake_link(), keep(L, 9), {error, unavailable} = kept(L) end,
    Answer = request(Request),
    Expected = model(Known, Request, Put, Reread),
    Case = {Known, Request, Put, Reread},
    ?assertEqual({Case, Expected}, {Case, Answer}),
    #{store := Store1, bonds := Bonds} = erx_bt_store:facts(),
    Store1 =:= read andalso ?assertEqual({Case, identities(medium(Script))}, {Case, [I || {I, _} <- Bonds]}),
    stop(Store).

request(keep_new) -> L = fake_link(), keep(L, 2), unnamed(kept(L), outcome(L));
request(keep_kept) -> L = fake_link(), keep(L, 1), unnamed(kept(L), outcome(L));
request(forget_one) -> erx_bt_store:forget(id(1));
request(forget_missing) -> erx_bt_store:forget(id(5));
request(forget_all) -> erx_bt_store:forget(all).

%% A keep's answers with the bond's drawn id taken out, once the link's and the window's
%% are seen to give the same one.
unnamed({ok, <<_:256>> = Id}, {bonded, #{id := Id} = Bond}) -> {ok, {bonded, maps:remove(id, Bond)}};
unnamed(Kept, Outcome) -> {Kept, Outcome}.

%% The model of "Bonds and the store": whether the change may start, its edit, then its put.
%% `forget all` starts whenever the get it makes for the generation names one, the
%% request's first read after an unconfirmed put, a newest blob it could not read included.
model(Known, Request, Put, Reread) ->
    Starts = case Known of
                 _ when Request =:= forget_all -> Known =/= unknown_put orelse Reread =/= unavailable;
                 read -> true;
                 unknown_start -> false;
                 unknown_put -> Reread =:= read
             end,
    Edit = case Request of
               keep_kept -> {error, already_bonded};
               forget_missing -> {error, enoent};
               _ -> ok
           end,
    Result = if not Starts -> {error, unavailable};
                Edit =/= ok -> Edit;
                Put =:= ok -> ok;
                true -> {error, unavailable}
             end,
    case Request of
        keep_new -> {Result, outcome(Result, 2)};
        keep_kept -> {Result, outcome(Result, 1)};
        _ -> forget_answer(Result)
    end.

outcome(ok, N) -> {bonded, maps:remove(id, record(none, N))};
outcome({error, Reason}, _) -> {failed, Reason}.

forget_answer({error, unavailable}) -> {error, eio};
forget_answer(Result) -> Result.

wait_unregistered(Name) ->
    case whereis(Name) of
        undefined -> ok;
        _ -> timer:sleep(1), wait_unregistered(Name)
    end.

%% A forget all that fails after an unread start leaves the store as the start left it:
%% the next pairing is refused rather than read the old bonds under this start's address.
failed_forget_all_after_an_unread_start_changes_nothing_test() ->
    {Store, Script} = start(blob([bond(1)]), [unavailable], [lost]),
    ?assertEqual({error, eio}, erx_bt_store:forget(all)),
    Link = fake_link(),
    keep(Link, 2),
    ?assertEqual({error, unavailable}, kept(Link)),
    ?assertEqual(#{address => ?ADDRESS, bonds => [bond(1)]}, medium(Script)),
    ?assertMatch(#{store := unknown}, erx_bt_store:facts()),
    stop(Store).

%% A newest blob that never reads: every get answers unavailable with the generation
%% the listing names, so the start is `store_unavailable`, and `forget all` puts an empty
%% state above that generation, which ends the recovery. Over the scripted slot and over
%% the development file, whose newest name is a directory no read opens.
forget_all_over_an_unreadable_newest_test_() ->
    [fun forget_all_over_an_unreadable_slot/0, fun forget_all_over_an_unreadable_file/0].

forget_all_over_an_unreadable_slot() ->
    {Store, Script} = start(blob([bond(1)]), [newest_unread, newest_unread], []),
    #{store := unknown, reason := store_unavailable, address := Address} = erx_bt_store:facts(),
    ?assertEqual(ok, erx_bt_store:forget(all)),
    ?assertEqual(#{address => Address, bonds => []}, medium(Script)),
    ?assertMatch(#{store := read, reason := none, bonds := []}, erx_bt_store:facts()),
    stop(Store).

forget_all_over_an_unreadable_file() ->
    Root = string:trim(os:cmd("mktemp -d")),
    Dir = Root,
    {ok, 1} = erx_bt_state_file:put(Dir, 0, blob([bond(1)])),
    ok = file:make_dir(filename:join(Dir, "bonds.2")),
    Store = start_backend(erx_bt_state_file:backend(Dir), ?ERX_BT_STORE_TIMEOUT_MS),
    #{store := unknown, reason := store_unavailable, address := Address} = erx_bt_store:facts(),
    ?assertEqual(ok, erx_bt_store:forget(all)),
    {ok, 3, Kept} = erx_bt_state_file:get(Dir),
    ?assertEqual({ok, #{address => Address, bonds => []}}, erx_bt_state:decode(Kept)),
    ?assertNot(filelib:is_regular(filename:join(Dir, "bonds.1"))),
    stop(Store),
    os:cmd("rm -rf " ++ Root).

%% Kept bonds still resolve after a put the store could not confirm, as on a trial boot.
kept_bonds_resolve_after_an_unconfirmed_put_test() ->
    {Store, _} = start(blob([bond(1)]), [], [lost]),
    Link = fake_link(),
    keep(Link, 2),
    ?assertEqual({error, unavailable}, kept(Link)),
    ?assertMatch(#{store := unknown}, erx_bt_store:facts()),
    ?assertMatch(#{identity := {public, <<0, 0, 0, 0, 0, 1>>}}, erx_bt_store:resolve(identity(1))),
    stop(Store).

%% A pairing's put, holding bond 1, computed before a confirmed forget of bond 1 and
%% delivered to the slot after it, from a call the store killed at its deadline or from a
%% store that has started again since: the slot refuses it `stale`, since it names the
%% generation the forget replaced, and the bond stays forgotten at the next start.
late_put_never_brings_back_a_forgotten_bond_test_() ->
    {timeout, 30, [fun() -> late_put_to_the_slot(Restarted) end || Restarted <- [false, true]]}.

late_put_to_the_slot(Restarted) ->
    Slot = script(blob([bond(1)]), [], []),
    Front = slow_storage(fun(Generation, Blob) -> ask(Slot, {put, Generation, Blob, self()}) end, [held]),
    Backend = #{get => fun() -> ask(Slot, {get, self()}) end, put => held_put(Front)},
    Store = start_backend(Backend, 300),
    Link = fake_link(),
    keep(Link, 2),
    ?assertEqual({error, unavailable}, kept(Link)),
    Forgetting = case Restarted of
                     true -> stop(Store), start_backend(Backend, 300);
                     false -> Store
                 end,
    ?assertEqual(ok, erx_bt_store:forget(id(1))),
    Front ! release,
    Late = receive {landed, Answer} -> Answer after 5000 -> not_landed end,
    stop(Forgetting),
    Again = start_backend(Backend, 300),
    ?assertMatch(#{store := read, bonds := []}, erx_bt_store:facts()),
    stop(Again),
    ?assertEqual({error, stale}, Late),
    exit(Front, kill),
    exit(Slot, kill).

%% The same over the development file: the pairing's put is cut off after its exclusive
%% create, so its `.new` name stands when the forget reads, and the forget's put names the
%% generation above it; the late put's rename then finds its name deleted below the
%% forget's file, and the bond does not come back.
late_put_to_the_development_file_test() ->
    Root = string:trim(os:cmd("mktemp -d")),
    Dir = Root,
    {ok, 1} = erx_bt_state_file:put(Dir, 0, blob([bond(1)])),
    Storage = slow_storage(fun(Generation, Blob) -> erx_bt_state_file:put(Dir, Generation, Blob) end,
                           [{created, Dir}]),
    Backend = #{get => fun() -> erx_bt_state_file:get(Dir) end, put => held_put(Storage)},
    Store = start_backend(Backend, 300),
    Link = fake_link(),
    keep(Link, 2),
    ?assertEqual({error, unavailable}, kept(Link)),
    ?assertEqual(ok, erx_bt_store:forget(id(1))),
    Storage ! release,
    ?assertMatch({error, _}, receive {landed, Late} -> Late after 5000 -> not_landed end),
    stop(Store),
    Again = start_backend(Backend, 300),
    ?assertMatch(#{store := read, bonds := []}, erx_bt_store:facts()),
    stop(Again),
    exit(Storage, kill),
    os:cmd("rm -rf " ++ Root).

%% A backend put that asks Storage and waits for its answer, as a call of the storage
%% domain or the vault does.
held_put(Storage) ->
    fun(Generation, Blob) ->
            Storage ! {put, Generation, Blob, self()},
            receive {stored, Answer} -> Answer end
    end.

%% A put refused `stale`: the slot holds a newer blob than the change was built from, as
%% one an earlier put the store never saw confirmed would publish. The change fails, the
%% store shows `store_stale` and reads before the next change, which keeps its bond beside
%% the newer blob's.
stale_put_fails_the_change_and_reads_before_the_next_test() ->
    {Store, Script} = start(blob([bond(1)]), [], []),
    2 = ask(Script, {publish, blob([bond(1), bond(3)]), self()}),
    First = fake_link(),
    keep(First, 2),
    ?assertEqual({error, unavailable}, kept(First)),
    ?assertEqual({failed, unavailable}, outcome(First)),
    ?assertMatch(#{store := unknown, reason := store_stale, bonds := [_]}, erx_bt_store:facts()),
    ?assertEqual({unknown, put}, erx_bt_store:known()),
    Second = fake_link(),
    keep(Second, 2),
    ?assertMatch({ok, <<_:256>>}, kept(Second)),
    ?assertEqual([identity(1), identity(3), identity(2)], identities(medium(Script))),
    ?assertMatch(#{store := read, reason := none, bonds := [_, _, _]}, erx_bt_store:facts()),
    stop(Store).

%% The development file under the store with a step of its put failing: a rename onto a
%% directory that holds a name fails, so the pairing fails `unavailable`, its `.new` file
%% goes, the medium keeps the state before it and the store reads before its next change,
%% which succeeds once the rename can.
state_file_step_failing_under_the_store_test() ->
    Root = string:trim(os:cmd("mktemp -d")),
    Dir = Root,
    {ok, 1} = erx_bt_state_file:put(Dir, 0, blob([bond(1)])),
    Backend = erx_bt_state_file:backend(Dir),
    Store = start_backend(Backend, ?ERX_BT_STORE_TIMEOUT_MS),
    Obstacle = filename:join([Dir, "bonds.2", "held"]),
    ok = filelib:ensure_dir(Obstacle),
    ok = file:write_file(Obstacle, <<>>),
    First = fake_link(),
    keep(First, 2),
    ?assertEqual({error, unavailable}, kept(First)),
    ?assertEqual({failed, unavailable}, outcome(First)),
    ?assertMatch(#{store := unknown}, erx_bt_store:facts()),
    {ok, Left} = file:list_dir(Dir),
    ?assertEqual(["bonds.1", "bonds.2"], lists:sort(Left)),
    ?assertEqual({ok, blob([bond(1)])}, file:read_file(filename:join(Dir, "bonds.1"))),
    ok = file:delete(Obstacle),
    ok = file:del_dir(filename:dirname(Obstacle)),
    Second = fake_link(),
    keep(Second, 2),
    ?assertMatch({ok, <<_:256>>}, kept(Second)),
    {ok, _, Kept} = erx_bt_state_file:get(Dir),
    ?assertMatch({ok, #{bonds := [_, _]}}, erx_bt_state:decode(Kept)),
    stop(Store),
    os:cmd("rm -rf " ++ Root).

%% A put narrows the directory to 0700 and its file to 0600 whatever the directory had
%% and whatever the umask lets a new file have (the seeded fault that drops the file's
%% narrowing needs a umask that leaves a new file more than 0600, as 022 does).
state_file_modes_test() ->
    Root = string:trim(os:cmd("mktemp -d")),
    Dir = filename:join(Root, "bt"),
    ok = file:make_dir(Dir),
    ok = file:change_mode(Dir, 8#755),
    {ok, 1} = erx_bt_state_file:put(Dir, 0, <<"one">>),
    Mode = fun(Path) -> {ok, #file_info{mode = Bits}} = file:read_file_info(Path), Bits band 8#777 end,
    ?assertEqual(8#700, Mode(Dir)),
    ?assertEqual(8#600, Mode(filename:join(Dir, "bonds.1"))),
    os:cmd("rm -rf " ++ Root).

%% A storage domain, or the vault's front, that completes each put of Put in a process of
%% its own, whether or not its caller still waits. A `held` put is delivered whole only
%% once the test sends `release`; a `{created, Dir}` one makes the development file's
%% exclusive create and write of its `.new` name now and its rename only at `release`, as
%% a put cut off between them would; each tells the test, at `release`, what it answered.
%% Any other put is delivered at once.
slow_storage(Put, Steps) ->
    Test = self(),
    spawn(fun() -> slow_storage(Put, Test, Steps, []) end).

slow_storage(Put, Test, Steps, Held) ->
    receive
        {put, Generation, Blob, From} ->
            Answered = fun(Answer) -> From ! {stored, Answer}, Answer end,
            case next(Steps, at_once) of
                {held, Rest} ->
                    slow_storage(Put, Test, Rest, [fun() -> Answered(Put(Generation, Blob)) end | Held]);
                {{created, Dir}, Rest} ->
                    slow_storage(Put, Test, Rest, [created(Dir, Generation + 1, Blob, Answered) | Held]);
                {at_once, Rest} ->
                    spawn(fun() -> Answered(Put(Generation, Blob)) end),
                    slow_storage(Put, Test, Rest, Held)
            end;
        release ->
            [spawn(fun() -> Test ! {landed, Late()} end) || Late <- Held],
            slow_storage(Put, Test, Steps, [])
    end.

%% The development file's put of generation New cut off after its create and write: its
%% `.new` name made now, and the rest, its rename, as the put it returns.
created(Dir, New, Blob, Answered) ->
    Name = filename:join(Dir, "bonds." ++ integer_to_list(New)),
    ok = file:write_file(Name ++ ".new", Blob, [exclusive]),
    fun() ->
            Answered(case file:rename(Name ++ ".new", Name) of
                         ok -> {ok, New};
                         {error, _} -> {error, unavailable}
                     end)
    end.
