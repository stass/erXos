%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The control tree's `pair` and `ctl` files through a real erx_fs grant of erx_bt_fs_tree
%% over the file service erx_bt_fs (docs/design-bluetooth.md, "The pairing window", "Bonds
%% and the store"; docs/design-files.md, "Waiting requests"), reached by file records as a
%% caller of the owner's own domain sends them (docs/design-file-requests.md, "The file
%% record"), and by one from the system domain's sender. The `pair` cases stand in for
%% the links, sending `{erx_bt_link, Link, Message}` from processes they spawn, and for the
%% store, sending `{outcome, Link, Tag, Outcome}`; the cases with the store run the real
%% store over a development file and the service under erx_bt_sup's own child
%% specifications. Each wait the cases assert on has a deadline of 1 s.
-module(erx_bt_fs_tests).
-behaviour(supervisor).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([init/1]).

-define(PHONE, {random, <<16#C0, 1, 2, 3, 4, 5>>}).
-define(IDENTITY, {public, <<0, 16#1B, 16#DC, 10, 11, 12>>}).
-define(ID1, <<"00000000000000000000000000000001">>).
-define(ID2, <<"00000000000000000000000000000002">>).
-define(BOND(Level), #{id => ?ID1, address => <<0, 16#1B, 16#DC, 10, 11, 12>>, type => public, level => Level}).

%% Fixtures --------------------------------------------------------------------

%% The service over a stand-in store in State, and a grant of its tree.
service(State) ->
    ended_before(),
    Store = stand_in_store(State),
    {ok, Fs} = erx_bt_fs:start_link(),
    unlink(Fs),
    (grant(Fs))#{store => Store}.

%% A case that failed before its stop leaves its service and store running.
ended_before() ->
    [kill(Old) || Name <- [erx_bt_fs, erx_bt_store], Old <- [whereis(Name)], is_pid(Old)],
    ok.

%% A stand-in of the store, registered as erx_bt_store, answering known/0 with State.
stand_in_store(State) ->
    Store = spawn(fun() -> store_loop(State) end),
    true = register(erx_bt_store, Store),
    Store.

store_loop(State) ->
    receive {'$gen_call', From, known} -> gen_server:reply(From, State) end,
    store_loop(State).

%% A grant of the tree of the service Fs, whose owner is a process of its own.
grant(Fs) ->
    Grant = started(erx_fs:start_link(erx_bt_fs_tree, Fs, rw)),
    unlink(pid(Grant)),
    #{fs => Fs, grant => Grant}.

stop(Service) ->
    [kill(maps:get(Key, Service)) || Key <- [grant, fs, store], is_map_key(Key, Service)],
    ok.

%% A grant as its owner's start answered it, {Owner, GrantNo}.
started({ok, Owner, Handle}) ->
    {Owner, erx_fs:handle_number(Handle)}.

pid({Owner, _No}) -> Owner.

%% A grant ends with its owner, a process of its own here.
kill({Owner, _No}) ->
    kill(Owner);
kill(Pid) ->
    Monitor = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Monitor, _, _, _} -> ok end.

%% Opens pair for reading and writing: `{ok, Open}` or the open's refusal.
open(Grant) ->
    open(Grant, <<"pair">>, rdwr, []).

%% Opens Name, a file of the tree's root, with Access and Flags: `{ok, Open}`, its qids
%% dropped, or the open's refusal.
open({_Owner, No} = Grant, Name, Access, Flags) ->
    case call(Grant, {open, {grant, No, [Name], follow}, Access, Flags, 8#200}) of
        {ok, Open, _Qids} -> {ok, Open};
        Refused -> Refused
    end.

%% A window in Mode, its first line read: its open.
window(Grant, Mode) ->
    {ok, Open} = open(Grant),
    {ok, _, _} = call(Grant, {write, Open, 0, Mode}),
    {ok, <<"waiting\n">>} = call(Grant, {read, Open, 0, 4096}),
    Open.

%% Request, a file record without its tag, sent to Grant's owner and answered within
%% 1 s.
call(Grant, Request) ->
    case reply_within(send(Grant, Request), 1000) of
        none -> erlang:error({no_reply, Request});
        Reply -> Reply
    end.

%% Request sent as a caller of the owner's own domain sends it, bare and tagged with a
%% reference of its own: the tag.
send({Owner, _No}, Request) ->
    Tag = make_ref(),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), erlang:insert_element(2, Request, Tag)),
    Tag.

reply_within(Tag, Timeout) ->
    receive ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply after Timeout -> none end.

%% A stand-in link: it sends what the test tells it as the link and passes on what the
%% window sends it.
link() ->
    Test = self(),
    spawn(fun() -> link_loop(Test) end).

link_loop(Test) ->
    receive
        {as_link, Message} -> {erx_bt_fs, node()} ! {erx_bt_link, self(), Message};
        {say, Message} -> {erx_bt_fs, node()} ! {erx_bt_link, self(), Message}, Test ! {said, self()};
        {window, Message} -> Test ! {told, self(), Message}
    end,
    link_loop(Test).

%% Link sends Message to the window, and the window's answer, if any, within 1 s.
tell(Link, Message) ->
    Link ! {as_link, Message},
    told(Link).

told(Link) ->
    receive {told, Link, Message} -> Message after 1000 -> none end.

%% Cases -----------------------------------------------------------------------

%% A display window: the passkey and the outcome are lines, the file then ends, and a
%% new window opens once the pairing has its outcome.
a_pairing_reaches_the_opener_as_lines_test() ->
    #{grant := Grant} = S = service(read),
    Pair = window(Grant, <<"display\n">>),
    Link = link(),
    ?assertMatch({admission, 1, {open, display, #{passkey := _}}}, tell(Link, {admit, 1, ?PHONE})),
    Read = send(Grant, {read, Pair, 0, 4096}),
    ?assertEqual(none, reply_within(Read, 100)),
    say(Link, {passkey, 1, 42}),
    ?assertEqual({ok, <<"passkey 000042 C0:01:02:03:04:05\n">>}, reply_within(Read, 1000)),
    say(Link, {keeping, 1}),
    erx_bt_fs ! {outcome, Link, 1, {bonded, ?BOND(authenticated)}},
    ?assertEqual({ok, <<"bonded 00000000000000000000000000000001 00:1B:DC:0A:0B:0C public authenticated\n">>}, call(Grant, {read, Pair, 0, 4096})),
    ?assertEqual({ok, <<>>}, call(Grant, {read, Pair, 0, 4096})),
    ?assertMatch({ok, _}, open(Grant)),
    stop(S).

%% A second open while a window is open answers ebusy; a write other than a mode einval.
pair_refuses_a_second_window_and_a_bad_mode_test() ->
    #{grant := Grant} = S = service(read),
    {ok, Pair} = open(Grant),
    ?assertEqual({error, ebusy}, open(Grant)),
    ?assertEqual({error, einval}, call(Grant, {write, Pair, 0, <<"displayx">>})),
    ?assertEqual(ok, call(Grant, {close, Pair})),
    ?assertMatch({ok, _}, open(Grant)),
    stop(S).

pair_answers_eio_while_the_store_is_unknown_test() ->
    #{grant := Grant} = S = service({unknown, start}),
    ?assertEqual({error, eio}, open(Grant)),
    stop(S).

%% The store and the window under erx_bt_sup's own child specifications and strategy,
%% the store's development files in Volume, the root its bt_state grant reaches, over the
%% file backend injected in place of the mounted grant's (erx_bt_state_file:backend/1):
%% Prepare(Volume) runs before the store's start reads, then Case(Sup, Volume). The
%% supervisor and the directory go
%% whatever the case's outcome, so a failure leaves no store or service registered for the
%% cases after it; a case kills the grants it made.
under_sup(Prepare, Case) ->
    with_volume(Prepare,
                fun(Volume) ->
                        {ok, Sup} = supervisor:start_link(?MODULE, stack(Volume)),
                        unlink(Sup),
                        try
                            Case(Sup, Volume)
                        after
                            Down = monitor(process, Sup),
                            exit(Sup, shutdown),
                            receive {'DOWN', Down, _, _, _} -> ok end
                        end
                end).

%% Case(Volume) with the store's development file at Volume/bt, after Prepare(Volume);
%% the directory goes whatever the case's outcome.
with_volume(Prepare, Case) ->
    ended_before(),
    Volume = filename:absname("bt-volume"),
    _ = file:del_dir_r(Volume),
    try
        Prepare(Volume),
        Case(Volume)
    after
        _ = file:del_dir_r(Volume)
    end.

%% erx_bt_sup's flags and its child specifications of the store and the window, the
%% store's file backend over Volume injected in place of the mounted grant's.
stack(Volume) ->
    ok = application:set_env(erx_bt, services, []),
    {ok, {Flags, Children}} = erx_bt_sup:init([]),
    ok = application:unset_env(erx_bt, services),
    Window = [Spec || #{id := Id} = Spec <- Children, Id =:= erx_bt_store orelse Id =:= erx_bt_fs],
    ?assertMatch([#{id := erx_bt_store}, #{id := erx_bt_fs}], Window),
    ?assertMatch(#{strategy := rest_for_one}, Flags),
    Backend = #{backend => erx_bt_state_file:backend(Volume), facet => bt_state},
    {Flags, [case Spec of
                 #{id := erx_bt_store, start := {erx_bt_store, start_link, []}} ->
                     Spec#{start := {erx_bt_store, start_link, [Backend]}};
                 #{} ->
                     Spec
             end || Spec <- Window]}.

-doc false.
init(Spec) ->
    {ok, Spec}.

no_volume(_Volume) -> ok.

%% A volume whose state holds two bonds, kept in the order of ?ID2's then ?ID1's, ids
%% that differ in their last digit alone: ?IDENTITY's, authenticated, and a random
%% identity's, unauthenticated, each with keys of their own octet repeated.
two_bonds(Volume) ->
    ok = file:make_dir(Volume),
    Bond = fun(Id, Identity, Level, Key) ->
                   #{id => Id, identity => Identity, irk => binary:copy(<<Key>>, 16),
                     ltk => binary:copy(<<(Key + 1)>>, 16), level => Level, hash => <<>>, subscriptions => #{}}
           end,
    Bonds = [Bond(?ID2, {random, <<16#C0, 0, 0, 0, 0, 2>>}, unauthenticated, 16#A5),
             Bond(?ID1, ?IDENTITY, authenticated, 16#3C)],
    {ok, Blob} = erx_bt_state:encode(#{address => <<2#11:2, 7:46>>, bonds => Bonds}),
    {ok, 1} = erx_bt_state_file:put(Volume, 0, Blob).

-define(KEYS, [<<16#A5>>, <<16#A6>>, <<16#3C>>, <<16#3D>>]).

%% The whole of a file of the tree, opened with Access and read from offset 0 in reads
%% of 7 octets, then closed: `{ok, Text}` or the open's refusal.
whole(Grant, Name, Access) ->
    case open(Grant, Name, Access, []) of
        {ok, Open} ->
            Text = read_from(Grant, Open, 0, <<>>),
            ok = call(Grant, {close, Open}),
            {ok, Text};
        {error, _} = Refused ->
            Refused
    end.

read_from(Grant, Open, Offset, Text) ->
    case call(Grant, {read, Open, Offset, 7}) of
        {ok, <<>>} -> Text;
        {ok, Bytes} -> read_from(Grant, Open, Offset + byte_size(Bytes), <<Text/binary, Bytes/binary>>)
    end.

%% Writes Bytes to ctl, opened for writing and closed after: `ok` or the write's
%% refusal.
ctl(Grant, Bytes) ->
    {ok, Open} = open(Grant, <<"ctl">>, write, []),
    Answer = call(Grant, {write, Open, 0, Bytes}),
    ok = call(Grant, {close, Open}),
    case Answer of
        {ok, _, _} -> ok;
        {error, _} = Refused -> Refused
    end.

%% The window starts with the store's state, so a store whose start found no volume for
%% its directory makes pair answer eio; the store's end ends the window and the stack,
%% whose restart is the domain's (docs/design-bluetooth.md, "Concurrency").
the_window_starts_with_the_store_and_ends_with_it_test() ->
    under_sup(fun no_volume/1,
              fun(Sup, _Volume) ->
                      Unread = grant(whereis(erx_bt_fs)),
                      ?assertEqual({error, eio}, open(maps:get(grant, Unread))),
                      Monitor = monitor(process, maps:get(fs, Unread)),
                      Stack = monitor(process, Sup),
                      exit(whereis(erx_bt_store), kill),
                      receive {'DOWN', Monitor, _, _, _} -> ok after 1000 -> erlang:error(window_not_ended) end,
                      receive {'DOWN', Stack, _, _, _} -> ok after 1000 -> erlang:error(stack_not_ended) end,
                      exit(pid(maps:get(grant, Unread)), kill)
              end).

%% The window's end ends the stack, and so the domain, rather than restart it
%% (docs/design-bluetooth.md, "The control tree"): no window process is ever started a
%% second time under the same mint.
the_windows_end_ends_the_stack_test() ->
    under_sup(fun no_volume/1,
              fun(Sup, _Volume) ->
                      Stack = monitor(process, Sup),
                      exit(whereis(erx_bt_fs), kill),
                      ?assertEqual(ended, receive {'DOWN', Stack, _, _, _} -> ended after 1000 -> running end)
              end).

%% A store unknown since its start refuses ctl's `forget BOND`, and `forget all` while
%% it cannot read; once its volume has come, `forget all` puts an empty state, and pair
%% opens from then on without a restart, the window told by the confirmed answer.
forget_all_ends_the_refusal_of_a_store_unknown_since_its_start_test() ->
    under_sup(fun no_volume/1,
              fun(_Sup, Volume) ->
                      #{grant := Grant} = grant(whereis(erx_bt_fs)),
                      ?assertEqual({error, eio}, open(Grant)),
                      ?assertEqual({error, eio}, ctl(Grant, <<"forget 00000000000000000000000000000001\n">>)),
                      ?assertEqual({error, eio}, ctl(Grant, <<"forget all\n">>)),
                      ?assertEqual({error, eio}, open(Grant)),
                      ok = file:make_dir(Volume),
                      ?assertEqual(ok, ctl(Grant, <<"forget all\n">>)),
                      ?assertMatch({ok, _}, open(Grant)),
                      exit(pid(Grant), kill)
              end).

%% The store, not the grant, tells the window of a confirmed forget
%% (docs/design-bluetooth.md, "The pairing window"): the process that asked for `forget
%% all` ends while its call waits in the store's queue, so it never sees the answer, and
%% pair still opens from then on. The caller is the grant or a process of its own, so the
%% case ends both.
a_forget_whose_caller_ended_before_the_answer_still_reaches_the_window_test() ->
    under_sup(fun no_volume/1,
              fun(_Sup, Volume) ->
                      #{grant := Grant} = grant(whereis(erx_bt_fs)),
                      ?assertEqual({error, eio}, open(Grant)),
                      ok = file:make_dir(Volume),
                      Store = whereis(erx_bt_store),
                      ok = sys:suspend(Store),
                      {ok, Ctl} = open(Grant, <<"ctl">>, write, []),
                      _ = send(Grant, {write, Ctl, 0, <<"forget all\n">>}),
                      kill(caller_of({forget, all}, Store, 1000)),
                      kill(Grant),
                      ok = sys:resume(Store),
                      ?assertEqual({ok, []}, erx_bt_store:bonds()),
                      #{grant := Other} = grant(whereis(erx_bt_fs)),
                      ?assertMatch({ok, _}, open(Other)),
                      kill(Other)
              end).

%% The process whose gen_server call of Request waits in Server's queue, within Wait ms.
caller_of(Request, Server, Wait) ->
    {messages, Queue} = process_info(Server, messages),
    case [Caller || {'$gen_call', {Caller, _}, Asked} <- Queue, Asked =:= Request] of
        [Caller] -> Caller;
        [] when Wait > 0 -> timer:sleep(10), caller_of(Request, Server, Wait - 10);
        [] -> erlang:error({not_queued, Request})
    end.

%% Both mints start with erx_bt_top, before its start returns, which is before init's
%% ready report (docs/design-bluetooth.md, "The control tree", "Concurrency"): a mint
%% request for bluetooth sent before the stack starts is answered at once with a grant
%% whose root is pending (docs/design-startup.md, "The pending root"); a record sent to
%% it then is answered once erx_bt_fs has started and sent the mint its outcome, and the
%% window's end ends erx_bt_top and with it the grant.
%% The stack is the store and the window under erx_bt_sup's flags, started below the top
%% as start_stack/0 starts erx_bt_sup; the test plays the domain pid the mint answers.
both_mints_start_before_the_top_returns_and_the_window_ends_it_test() ->
    with_volume(fun no_volume/1,
                fun(Volume) ->
                        Trap = process_flag(trap_exit, true),
                        persistent_term:put({erx, domain_pid}, self()),
                        {ok, Top} = erx_bt_top:start_link(),
                        Down = monitor(process, Top),
                        try
                            Mint = whereis(erx_bt_tree_mint),
                            ?assertMatch(#{ble := _, bluetooth := Mint}, persistent_term:get({erx, provides})),
                            Mint ! {erx_origin, ?ERX_SYSTEM_DOMAIN_ID,
                                    {erx_facet_mint, 9, bluetooth, ?ERX_SYSTEM_DOMAIN_ID, <<"system">>, #{}}},
                            {ok, Grant, <<"bt">>} = minted(9, 1000),
                            GrantDown = monitor(process, pid(Grant)),
                            Getattr = system_send(Grant, {getattr, {grant, element(2, Grant), [], follow}}),
                            ?assertEqual(none, system_answer(Getattr, 200)),
                            {ok, _} = supervisor:start_child(Top, #{id => erx_bt_sup, type => supervisor,
                                                                    start => {supervisor, start_link, [?MODULE, stack(Volume)]}}),
                            ?assertMatch({ok, #{}}, system_answer(Getattr, 1000)),
                            exit(whereis(erx_bt_fs), kill),
                            ?assertEqual(ended, receive {'DOWN', Down, _, _, _} -> ended after 1000 -> running end),
                            ?assertEqual(ended, receive {'DOWN', GrantDown, _, _, _} -> ended after 1000 -> running end)
                        after
                            %% The top's end ends the mints and the stack, its linked children.
                            exit(Top, kill),
                            receive {'EXIT', Top, _} -> ok end,
                            persistent_term:erase({erx, provides}),
                            persistent_term:erase({erx, domain_pid}),
                            process_flag(trap_exit, Trap)
                        end
                end).

%% Sends Request, a file record without its tag, to Grant's owner in the system domain's
%% envelope, as the system domain's sender sends it from work entry 0, the test standing
%% in for the sender: the record's tag.
system_send({Owner, _No}, Request) ->
    Tag = {work, 0, 0},
    persistent_term:put({erx_dist, self()}, ?ERX_SYSTEM_DOMAIN_ID),
    Owner ! {erx_origin, ?ERX_SYSTEM_DOMAIN_ID, ?ERX_FILE_MSG_RECORD(self(), erlang:insert_element(2, Request, Tag))},
    Tag.

%% The owner's reply to the record tagged Tag, within Wait ms, or none.
system_answer(Tag, Wait) ->
    reply_within(Tag, Wait).

%% The mint's answer to the request tagged Tag, within Wait ms, or none.
minted(Tag, Wait) ->
    receive {erx_facet_minted, Tag, Reply} -> Reply after Wait -> none end.

%% ctl forgets a kept bond by its id, that bond alone, though the other's id differs only
%% in its last digit, and then answers enoent for it, as for an id no bond has; any write
%% but `forget BOND` or `forget all` is einval, 31 digits, an upper-case digit and an
%% address among them; an open for reading is eacces, and a create, which a shell's
%% redirection sends, opens ctl.
ctl_forgets_a_bond_by_its_id_and_refuses_the_rest_test() ->
    under_sup(fun two_bonds/1,
              fun(_Sup, _Volume) ->
                      #{grant := Grant} = grant(whereis(erx_bt_fs)),
                      ?assertEqual({error, enoent}, ctl(Grant, <<"forget 00000000000000000000000000000003">>)),
                      ?assertEqual(ok, ctl(Grant, <<"forget ", ?ID1/binary, "\n">>)),
                      ?assertEqual({error, enoent}, ctl(Grant, <<"forget ", ?ID1/binary>>)),
                      ?assertEqual({ok, <<?ID2/binary, " C0:00:00:00:00:02 random unauthenticated\n">>},
                                   whole(Grant, <<"bonds">>, read)),
                      [?assertEqual({error, einval}, ctl(Grant, Bytes))
                       || Bytes <- [<<>>, <<"\n">>, <<"forget">>, <<"forget ">>, <<"forget all\n\n">>,
                                    <<"forget ALL">>, <<"forget  all">>, <<"forget all ">>, <<"reset">>,
                                    <<"forget 0000000000000000000000000000000">>,
                                    <<"forget 0000000000000000000000000000000\n">>,
                                    <<"forget 000000000000000000000000000000002">>,
                                    <<"forget 0000000000000000000000000000000A">>,
                                    <<"forget 0000000000000000000000000000000g">>,
                                    <<"forget 00000000000000000000000000000002 ">>,
                                    <<"forget  00000000000000000000000000000002">>,
                                    <<"forget 00000000000000000000000000000002\r\n">>,
                                    <<"forget 00000000000000000000000000000002\n\n">>,
                                    <<"forget C0:00:00:00:00:02 random">>, <<"forget C0:00:00:00:00:02 random\n">>]],
                      ?assertEqual(ok, ctl(Grant, <<"forget ", ?ID2/binary>>)),
                      [?assertEqual({error, eacces}, open(Grant, <<"ctl">>, Access, [])) || Access <- [read, rdwr]],
                      {ok, Created} = open(Grant, <<"ctl">>, write, [create, trunc]),
                      ?assertMatch({ok, _, _}, call(Grant, {write, Created, 0, <<"forget all">>})),
                      exit(pid(Grant), kill)
              end).

%% bonds lists every kept bond, one record a line in the order of their ids, the same
%% through every open and at every offset; no line holds an octet of any key, as octets
%% or as hexadecimal digits of either case; an open for writing is eacces.
bonds_lists_every_kept_bond_test() ->
    under_sup(fun two_bonds/1,
              fun(_Sup, _Volume) ->
                      #{grant := Grant} = grant(whereis(erx_bt_fs)),
                      Expected = <<?ID1/binary, " 00:1B:DC:0A:0B:0C public authenticated\n",
                                   ?ID2/binary, " C0:00:00:00:00:02 random unauthenticated\n">>,
                      {ok, Text} = whole(Grant, <<"bonds">>, read),
                      ?assertEqual(Expected, Text),
                      ?assertEqual([{ok, #{id => ?ID1, address => <<0, 16#1B, 16#DC, 10, 11, 12>>, type => public,
                                           level => authenticated}},
                                    {ok, #{id => ?ID2, address => <<16#C0, 0, 0, 0, 0, 2>>, type => random,
                                           level => unauthenticated}}],
                                   [{ok, erx_bt_pair:parse_bond(Line)} || Line <- binary:split(Text, <<"\n">>, [global, trim])]),
                      [?assertEqual(nomatch, binary:match(Text, Run))
                       || Key <- ?KEYS, Run <- [binary:copy(Key, 4), binary:encode_hex(binary:copy(Key, 2)),
                                                 binary:encode_hex(binary:copy(Key, 2), lowercase)]],
                      [?assertEqual({error, eacces}, whole(Grant, <<"bonds">>, Access))
                       || Access <- [write, rdwr]],
                      exit(pid(Grant), kill)
              end).

%% bonds answers eio while the store is unknown since its start, rather than an empty
%% list, and lists the bonds once a `forget all` has been confirmed: none.
bonds_answers_eio_while_the_store_is_unknown_since_its_start_test() ->
    under_sup(fun no_volume/1,
              fun(_Sup, Volume) ->
                      #{grant := Grant} = grant(whereis(erx_bt_fs)),
                      ?assertEqual({error, eio}, whole(Grant, <<"bonds">>, read)),
                      ok = file:make_dir(Volume),
                      ?assertEqual(ok, ctl(Grant, <<"forget all">>)),
                      ?assertEqual({ok, <<>>}, whole(Grant, <<"bonds">>, read)),
                      exit(pid(Grant), kill)
              end).

%% An open of pair for reading alone, or writing alone, is eacces and opens no window, so
%% a read-write open after it is answered.
pair_refuses_an_open_not_for_reading_and_writing_test() ->
    #{grant := Grant} = S = service(read),
    [?assertEqual({error, eacces}, open(Grant, <<"pair">>, Access, [])) || Access <- [read, write]],
    ?assertMatch({ok, _}, open(Grant)),
    stop(S).

%% Closing the window withdraws the pairing it took; the window answers ebusy until the
%% link reports the withdrawal, and the wait it then starts holds the next window.
closing_the_window_withdraws_its_pairing_test() ->
    #{grant := Grant} = S = service(read),
    Pair = window(Grant, <<"display">>),
    Link = link(),
    {admission, 4, {open, display, _}} = tell(Link, {admit, 4, ?PHONE}),
    ?assertEqual(ok, call(Grant, {close, Pair})),
    ?assertEqual({withdraw, 4}, told(Link)),
    ?assertEqual({error, ebusy}, open(Grant)),
    say(Link, {withdrawn, 4}),
    {ok, Next} = open(Grant),
    {ok, _, _} = call(Grant, {write, Next, 0, <<"nodisplay">>}),
    ?assertEqual({ok, <<"wait 2\n">>}, call(Grant, {read, Next, 0, 4096})),
    ?assertEqual({admission, 5, waiting}, tell(Link, {admit, 5, ?PHONE})),
    stop(S).

%% The regression of "A link's end": a link killed after its `open` verdict writes
%% `failed ADDR disconnected` and starts the wait.
a_killed_link_fails_the_pairing_disconnected_test() ->
    #{grant := Grant} = S = service(read),
    Pair = window(Grant, <<"display">>),
    Link = link(),
    {admission, 1, {open, display, _}} = tell(Link, {admit, 1, ?PHONE}),
    Read = send(Grant, {read, Pair, 0, 4096}),
    exit(Link, kill),
    ?assertEqual({ok, <<"failed C0:01:02:03:04:05 disconnected\n">>}, reply_within(Read, 1000)),
    Other = link(),
    ?assertMatch({wait, Ms} when Ms > 0, tell(Other, wait)),
    stop(S).

%% A link killed after its `keeping` leaves the store's outcome as the pairing's.
a_link_killed_after_keeping_leaves_the_store_to_decide_test() ->
    #{grant := Grant} = S = service(read),
    Pair = window(Grant, <<"display">>),
    Link = link(),
    {admission, 1, {open, display, _}} = tell(Link, {admit, 1, ?PHONE}),
    say(Link, {keeping, 1}),
    exit(Link, kill),
    ?assertEqual({error, ebusy}, open(Grant)),
    erx_bt_fs ! {outcome, Link, 1, {bonded, ?BOND(unauthenticated)}},
    ?assertEqual({ok, <<"bonded 00000000000000000000000000000001 00:1B:DC:0A:0B:0C public unauthenticated\n">>}, call(Grant, {read, Pair, 0, 4096})),
    ?assertEqual({wait, 0}, tell(link(), wait)),
    stop(S).

%% The owner's end closes its window, as its close would.
the_openers_end_closes_the_window_test() ->
    #{fs := Fs, grant := Grant} = S = service(read),
    _ = window(Grant, <<"display">>),
    exit(pid(Grant), kill),
    Other = started(erx_fs:start_link(erx_bt_fs_tree, Fs, rw)),
    unlink(pid(Other)),
    ?assertMatch({ok, _}, open(Other)),
    stop(S#{grant := Other}).

%% A waiting read whose caller ends is flushed, and the next line goes to the next read.
%% The owner watches a caller of its own domain while the caller has opens it made, so
%% the reader holds ctl open.
a_flushed_read_takes_no_line_test() ->
    #{grant := Grant} = S = service(read),
    Pair = window(Grant, <<"display">>),
    Test = self(),
    Reader = spawn(fun() ->
                           {ok, _} = open(Grant, <<"ctl">>, write, []),
                           _ = send(Grant, {read, Pair, 0, 4096}),
                           Test ! {reading, self()},
                           receive after infinity -> ok end
                   end),
    receive {reading, Reader} -> ok after 1000 -> erlang:error(not_reading) end,
    kill(Reader),
    Link = link(),
    {admission, 1, _} = tell(Link, {admit, 1, ?PHONE}),
    say(Link, {passkey, 1, 7}),
    ?assertEqual({ok, <<"passkey 000007 C0:01:02:03:04:05\n">>}, call(Grant, {read, Pair, 0, 4096})),
    stop(S).

%% A crash report shows the core's facts, never a passkey line.
status_hides_the_lines_test() ->
    #{fs := Fs, grant := Grant} = S = service(read),
    _ = window(Grant, <<"display">>),
    Link = link(),
    {admission, 1, _} = tell(Link, {admit, 1, ?PHONE}),
    say(Link, {passkey, 1, 424242}),
    Shown = lists:flatten(io_lib:format("~p", [sys:get_status(Fs)])),
    ?assertEqual(nomatch, string:find(Shown, "424242")),
    stop(S).

%% Link sends Message to the window, which has taken it once this returns: the test's
%% next message to the window comes after it.
say(Link, Message) ->
    Link ! {say, Message},
    receive {said, Link} -> _ = sys:get_state(erx_bt_fs), ok after 1000 -> erlang:error(not_said) end.
