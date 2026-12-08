%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_id_tests).
-moduledoc """
EUnit cases of the command shell's `id` and `whoami` (erx_cmd_id,
erx_cmd_whoami, docs/design-authority-ux.md, "Identity"), and of the
session's start record they read (erx_identity): the principal's number
and name and the session's name, `USER` and `LOGNAME` set to another name
changing none of them; `id -u` of a root session, which is not 0; each
form `id` takes and the usage error for every other; and the catalog, in
which `id` and `whoami` are Erlang commands and the names of UNIX's user
switching and ownership answer `not found`.

The emulator that runs them has no `principal` variable, as a domain that
is not a session has none, so a line run through the shell meets that
case end to end; the cases of a session run the command's core over a
start record.
""".

-include_lib("eunit/include/eunit.hrl").

%% The identity of a session of alice, principal 1001.
alice() ->
    {ok, Alice} = erx_identity:of_start("1001", 'alice_1@erxos'),
    Alice.

%%% The start record

a_session_takes_its_number_and_its_node_names_prefix_test() ->
    ?assertEqual({ok, #{number => 1001, name => <<"alice">>, session => <<"alice_1">>}},
                 erx_identity:of_start("1001", 'alice_1@erxos')),
    ?assertEqual({ok, #{number => 1002, name => <<"a_b">>, session => <<"a_b_12">>}},
                 erx_identity:of_start("1002", 'a_b_12@erxos')).

a_domain_with_no_principal_variable_has_none_test() ->
    ?assertEqual(none, erx_identity:of_start(false, 'alice_1@erxos')).

user_and_logname_change_nothing_test_() ->
    {setup,
     fun() -> Old = {os:getenv("USER"), os:getenv("LOGNAME")},
              true = os:putenv("USER", "mallory"),
              true = os:putenv("LOGNAME", "mallory"),
              Old
     end,
     fun({User, Logname}) -> restore("USER", User), restore("LOGNAME", Logname) end,
     [?_assertEqual(<<"alice\n">>, out([<<"-un">>], alice())),
      ?_assertEqual(<<"uid=1001(alice) session=alice_1\n">>, out([], alice()))]}.

restore(Name, false) -> true = os:unsetenv(Name);
restore(Name, Value) -> true = os:putenv(Name, Value).

%%% id's forms

the_default_line_names_the_principal_and_the_session_test() ->
    ?assertEqual(<<"uid=1001(alice) session=alice_1\n">>, out([], alice())).

a_root_session_is_not_uid_0_test() ->
    {ok, Root} = erx_identity:of_start("1", 'root_1@erxos'),
    ?assertEqual(<<"1\n">>, out([<<"-u">>], Root)),
    ?assertEqual(<<"uid=1(root) session=root_1\n">>, out([], Root)).

every_form_prints_the_principal_test() ->
    Number = <<"1001\n">>,
    Name = <<"alice\n">>,
    [?assertEqual(Want, out(Args, alice()), Args)
     || {Args, Want} <- [{[<<"-u">>], Number}, {[<<"-g">>], Number}, {[<<"-G">>], Number},
                         {[<<"-un">>], Name}, {[<<"-gn">>], Name}, {[<<"-Gn">>], Name},
                         {[<<"-n">>, <<"-u">>], Name}, {[<<"-nG">>], Name}]].

every_other_form_is_a_usage_error_test() ->
    [?assertEqual({error, usage}, erx_cmd_id:line(Args, alice()), Args)
     || Args <- [[<<"-n">>], [<<"-u">>, <<"-g">>], [<<"-uG">>], [<<"-r">>], [<<"-p">>], [<<"-a">>],
                 [<<"alice">>], [<<"-u">>, <<"bob">>], [<<"-P">>]]].

out(Args, Identity) ->
    {ok, Line} = erx_cmd_id:line(Args, Identity),
    iolist_to_binary(Line).

%%% Through the shell

a_domain_that_is_not_a_session_is_refused_test() ->
    {Status, Out, Err} = run_line(<<"id">>),
    ?assertNotEqual(<<"0">>, Status),
    ?assertEqual(<<>>, Out),
    ?assertMatch({match, _}, re:run(Err, <<"^id: ">>)),
    {WhoamiStatus, <<>>, <<"whoami: ", _/binary>>} = run_line(<<"whoami">>),
    ?assertNotEqual(<<"0">>, WhoamiStatus).

usage_errors_print_the_forms_test() ->
    {Status, <<>>, Err} = run_line(<<"id -r">>),
    ?assertNotEqual(<<"0">>, Status),
    ?assertMatch({match, _}, re:run(Err, <<"id \\[-G \\| -g \\| -u\\] \\[-n\\]">>)),
    {WhoamiStatus, <<>>, Whoami} = run_line(<<"whoami alice">>),
    ?assertNotEqual(<<"0">>, WhoamiStatus),
    ?assertMatch({match, _}, re:run(Whoami, <<"usage: whoami">>)).

%%% The catalog

id_and_whoami_are_erlang_commands_test() ->
    Table = catalog(),
    [?assertMatch({_, _}, erx_shell_namespace:whatis(Name, Table), Name)
     || Name <- [<<"id">>, <<"whoami">>]].

user_switching_and_ownership_are_not_commands_test() ->
    Table = catalog(),
    ?assertNotEqual([], erx_shell_namespace:commands(Table)),
    [?assertEqual(not_found, erx_shell_namespace:lookup(Name, Table), Name)
     || Name <- [<<"su">>, <<"sudo">>, <<"login">>, <<"groups">>, <<"newgrp">>, <<"chown">>, <<"chgrp">>]].

%% The command shell's own commands, as a session lists them in /bin.
catalog() ->
    {Table, []} = erx_shell_namespace:from_applications([erx_shell]),
    Table.

%%% Running a line

%% Runs a line of the shell in an emulator with no `principal` variable, as a
%% domain that is not a session has none.
run_line(Source) ->
    true = os:unsetenv("principal"),
    State = erx_shell_runner:state(#{cwd => <<"/">>, fds => #{0 => null, 1 => sink(out), 2 => sink(err)},
                                     table => catalog(), facets => fun() -> #{} end}),
    Shell = erx_shell_eval:new(#{}, erx_shell_runner:runner(), State),
    {ok, Done} = erx_shell_eval:run_source(Source, Shell),
    {erx_shell_eval:status(Done), shown(out), shown(err)}.

sink(Stream) ->
    Me = self(),
    {tty, fun(Bytes) -> Me ! {Stream, iolist_to_binary(Bytes)}, ok end}.

shown(Stream) -> shown(Stream, []).

shown(Stream, Acc) ->
    receive {Stream, Bytes} -> shown(Stream, [Acc, Bytes])
    after 0 -> iolist_to_binary(Acc)
    end.
