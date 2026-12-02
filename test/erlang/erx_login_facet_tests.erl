%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The login facet in front of the login service (docs/design-login.md,
%% "Verification"): a real erx_facet of erx_login_facet, started as the domain
%% service mints one, with the row's line as the manifest gives it, its text, in
%% front of a real erx_login. This module stands in for the export table, whose
%% owner/1 names a local process the grantee's and a remote one by its creation, and,
%% as erx_login_tests does, for the domain service and the console.
-module(erx_login_facet_tests).
-include_lib("eunit/include/eunit.hrl").

-export([export/3, owner/1]).
-export([line_request/4, login_session/0]).

-define(GRANTEE, 7).
-define(OTHER, 9).
-define(SENTINEL, <<"sentinel-request-5c21">>).

%% The export table: the facet exports itself toward its grantee, and a name is the
%% grantee's when it is local, another domain's, by its creation, when it is remote.
export(_Pid, [send], ?GRANTEE) -> ok.

owner(Name) when node(Name) =:= node() ->
    ?GRANTEE;
owner(Pid) when is_pid(Pid) ->
    <<131, 88, 119, Length, _Node:Length/binary, _Number:32, _Serial:32, Creation:32>> = term_to_binary(Pid),
    Creation;
owner(Ref) when is_reference(Ref) ->
    <<131, 90, _Count:16, 119, Length, _Node:Length/binary, Creation:32, _Ids/binary>> = term_to_binary(Ref),
    Creation.

%% A process and a reply alias of domain ?OTHER's.
other_pid() ->
    binary_to_term(<<131, 88, 119, 9, "x@erxos11", 1:32, 0:32, ?OTHER:32>>).

other_ref() ->
    binary_to_term(<<131, 90, 3:16, 119, 9, "x@erxos11", ?OTHER:32, 1:32, 2:32, 3:32>>).

%% The domain service and the console: the console holds root session 5, and each mint
%% goes to the stub server, which records it and answers with a line.
line_request(Line, Session, Grantee, Facet) -> gen_server:send_request(stub, {mint, Line, Session, Grantee, Facet}).
login_session() -> {ok, 5}.

stub(Seen) ->
    receive
        {'$gen_call', From, Request} ->
            gen:reply(From, {ok, self()}),
            stub([Request | Seen]);
        {seen, Pid} ->
            Pid ! {seen, lists:reverse(Seen)},
            stub(Seen)
    end.

seen() ->
    stub ! {seen, self()},
    receive {seen, Seen} -> Seen end.

%% The service, with this module as its domain and console edges, and the stub.
setup() ->
    true = register(stub, spawn(fun() -> stub([]) end)),
    {ok, Login} = erx_login:start_link(#{domain => ?MODULE, console => ?MODULE}),
    unlink(Login),
    Login.

cleanup(Login) ->
    exit(Login, kill),
    exit(whereis(stub), kill),
    [wait_unregistered(Name) || Name <- [stub, erx_login]].

wait_unregistered(Name) ->
    case whereis(Name) of
        undefined -> ok;
        _Pid -> timer:sleep(5), wait_unregistered(Name)
    end.

with(Case) ->
    {setup, fun setup/0, fun cleanup/1, fun(Login) -> fun() -> Case(Login) end end}.

%% A facet of the login service for ?GRANTEE, as the domain service mints it
%% (erx_domain_srv:system_facet/4): Row's parameters as the manifest gives them, and
%% every operation.
facet(Login, Row) ->
    Grant = maps:merge(#{grantee => ?GRANTEE, ends_with => [domain_pid(), Login], behind => Login,
                         line => <<"tty_line">>, logins => 16, operations => [root_line]}, Row),
    {ok, Facet} = erx_facet:start(erx_login_facet, Grant, #{exports => ?MODULE}),
    Facet.

%% Holds until killed: the domain pid a facet ends with.
domain_pid() ->
    spawn(fun() -> receive after infinity -> ok end end).

%% A call of Request to Facet from domain D, from Caller with Alias as its reply tag:
%% the reply, or none if none came in 500 ms.
call(Facet, D, {Caller, Alias}, Request) ->
    Facet ! {erx_origin, D, {'$gen_call', {Caller, [alias | Alias]}, Request}},
    receive {[alias | Alias], Reply} -> Reply after 500 -> none end.

call(Facet, Request) ->
    call(Facet, ?GRANTEE, {self(), alias()}, Request).

%% A front end's connection process, which lives until it is killed.
connection() -> spawn(fun() -> receive after infinity -> ok end end).

%% The row's line reaches the service as the name of ?ERX_LINES its text is, which
%% root_line mints, and a text that names no line starts no facet.
the_grant_s_line_is_the_row_s_test_() ->
    with(fun(Login) ->
        Facet = facet(Login, #{line => <<"web_line">>}),
        ?assertMatch({ok, _Line}, call(Facet, ?GRANTEE, {connection(), alias()}, root_line)),
        ?assertMatch([{mint, web_line, 5, ?GRANTEE, Facet}], seen()),
        ?assertEqual({error, unknown_line},
                     erx_facet:start(erx_login_facet,
                                     #{grantee => ?GRANTEE, ends_with => [domain_pid(), Login], behind => Login,
                                       line => <<"ssh_line">>, logins => 16, operations => [root_line]},
                                     #{exports => ?MODULE}))
    end).

%% Forged caller: a call whose caller or reply alias names a process of another domain
%% is dropped by the facet and reaches no mint; one naming another process of the
%% grantee's acts on that process's row, which the service monitors, and on no row of
%% the sender's.
a_forged_caller_reaches_no_row_test_() ->
    with(fun(Login) ->
        Facet = facet(Login, #{}),
        ?assertEqual(none, call(Facet, ?GRANTEE, {other_pid(), alias()}, root_line)),
        ?assertEqual(none, call(Facet, ?GRANTEE, {self(), other_ref()}, root_line)),
        ?assertEqual([], seen()),
        Owner = connection(),
        {ok, _Line} = call(Facet, ?GRANTEE, {Owner, alias()}, root_line),
        {monitors, Monitors} = process_info(Login, monitors),
        ?assertEqual([Owner], [Pid || {process, Pid} <- Monitors]),
        ?assertMatch({ok, _}, call(Facet, root_line))
    end).

%% The facet's process is sensitive from its init on: a request held in its queue is not
%% readable from outside.
the_facet_s_queue_is_hidden_test_() ->
    with(fun(Login) ->
        Facet = facet(Login, #{}),
        true = erlang:suspend_process(Facet),
        Facet ! {erx_origin, ?GRANTEE, {'$gen_call', {self(), [alias | alias()]}, {root_line, ?SENTINEL}}},
        {messages, Held} = process_info(Facet, messages),
        true = erlang:resume_process(Facet),
        ?assertEqual(nomatch, binary:match(term_to_binary(Held), ?SENTINEL))
    end).

%% The login service ends with the sentinel in its reason, and the 'DOWN' a monitor of a
%% front end's facet in front of it receives is an atom, with no byte of the reason.
a_front_end_sees_only_the_service_s_reason_name_test_() ->
    with(fun(Login) ->
        Facet = facet(Login, #{}),
        Monitor = monitor(process, Facet),
        exit(Login, {leaked, ?SENTINEL}),
        Reason = receive {'DOWN', Monitor, process, Facet, R} -> R after 1000 -> timeout end,
        ?assertEqual(leaked, Reason)
    end).

%% root_line takes no argument: the bare atom is its request, and anything else is badarg.
root_line_is_an_operation_of_no_argument_test() ->
    ?assertEqual({ok, root_line}, erx_login_facet:decode(root_line)),
    ?assertEqual({ok, root_line}, erx_login_facet:operation(root_line)),
    ?assertEqual({error, badarg}, erx_login_facet:decode({root_line, <<"root">>})),
    ?assertEqual(error, erx_login_facet:operation({root_line})).

%% SSH's key login (docs/design-login.md, "Operations"; docs/design-ssh.md, "Logging
%% in", S3), written here from the RFCs: a key blob and a signature blob of the one
%% algorithm, and an exchange input of five strings whose server payload holds a cookie.
ssh_string(Bytes) -> <<(byte_size(Bytes)):32, Bytes/binary>>.
ssh_blob(Bytes) -> <<(ssh_string(<<"ssh-ed25519">>))/binary, (ssh_string(Bytes))/binary>>.
key_blob() -> ssh_blob(binary:copy(<<16#a5>>, 32)).
signature_blob() -> ssh_blob(binary:copy(<<16#5a>>, 64)).
exchange_input() ->
    iolist_to_binary([ssh_string(S) || S <- [<<"SSH-2.0-OpenSSH_9.9">>, <<"SSH-2.0-erXos">>, <<20, 0:128>>,
                                             <<20, (binary:copy(<<16#c5>>, 16))/binary, "lists">>, key_blob()]]).

key_login(User, Peer) ->
    {login_key, User, exchange_input(), <<"ssh-ed25519">>, key_blob(), signature_blob(), Peer}.

%% cookie takes no argument; key_ok a user name and a key blob.
cookie_and_key_ok_decode_to_themselves_test() ->
    ?assertEqual({ok, cookie}, erx_login_facet:decode(cookie)),
    ?assertEqual({ok, cookie}, erx_login_facet:operation(cookie)),
    KeyOk = {key_ok, <<"root">>, key_blob()},
    ?assertEqual({ok, KeyOk}, erx_login_facet:decode(KeyOk)),
    ?assertEqual({ok, key_ok}, erx_login_facet:operation(KeyOk)),
    [?assertEqual({error, badarg}, erx_login_facet:decode(Refused), Refused)
     || Refused <- [{cookie}, {cookie, <<>>}, {key_ok, <<"root">>}, {key_ok, <<"Root">>, key_blob()},
                    {key_ok, <<>>, key_blob()}, {key_ok, "root", key_blob()},
                    {key_ok, <<"root">>, signature_blob()}, {key_ok, <<"root">>, <<(key_blob())/binary, 0>>},
                    {key_ok, <<"root">>, key_blob(), <<>>}]].

%% A key login decodes to the user and its three parts read as one login by
%% erx_ssh_wire:key_login/3, and its peer, held to its bound, for the log.
a_key_login_decodes_its_parts_as_one_login_test() ->
    {ok, KeyLogin} = erx_ssh_wire:key_login(exchange_input(), key_blob(), signature_blob()),
    [begin
         ?assertEqual({ok, {login_key, <<"root">>, KeyLogin, Peer}}, erx_login_facet:decode(key_login(<<"root">>, Peer))),
         ?assertEqual({ok, login_key}, erx_login_facet:operation(key_login(<<"root">>, Peer)))
     end || Peer <- [<<>>, <<"192.0.2.1:50022">>, binary:copy(<<"p">>, 64)]].

a_key_login_with_any_part_out_of_bounds_is_refused_test() ->
    Good = key_login(<<"root">>, <<"192.0.2.1">>),
    Refused = [setelement(2, Good, <<"Root">>), setelement(2, Good, root),
               setelement(3, Good, <<>>), setelement(3, Good, <<(exchange_input())/binary, 0:(65536 * 8)>>),
               setelement(4, Good, <<"ssh-rsa">>), setelement(4, Good, "ssh-ed25519"),
               setelement(5, Good, signature_blob()), setelement(6, Good, key_blob()),
               setelement(7, Good, binary:copy(<<"p">>, 65)), setelement(7, Good, "peer"),
               list_to_tuple(lists:droplast(tuple_to_list(Good))), erlang:append_element(Good, <<>>)],
    [begin
         ?assertEqual({error, badarg}, erx_login_facet:decode(Request), Request),
         ?assertEqual(error, erx_login_facet:operation(Request), Request)
     end || Request <- Refused].
