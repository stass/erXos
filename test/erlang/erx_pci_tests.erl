%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Host tests of erx_pci, the holder's side of the `pci` facet (docs/design-virtio-pci.md,
%% "The drivers"), over the facet registry: a spec without a place asks nothing; a spec
%% with one sends `{open, Place}` or `{master, Place}` to the facet, waiting for the
%% domain's grant (erx_pci_grant) when the registry holds none yet; and every way the
%% facet fails, a refusal, an ended facet, a missed deadline or no facet by the wait's
%% deadline, is one `{error, {pci, Reason}}`. The runner shortens the wait to
%% SHORT_PCI_GRANT_WAIT_MS.

-module(erx_pci_tests).

-include_lib("eunit/include/eunit.hrl").

-define(PLACE, {0, 0, 3, 0}).

%% A function's spec carries its place; a device-tree device's carries a path and no place.
a_spec_without_a_place_asks_nothing_test() ->
    erx_pci_grant:clear(),
    Spec = #{peripheral => virtio_mmio, path => <<"/virtio_mmio@a000000">>},
    ?assertEqual(ok, erx_pci:open(Spec)),
    ?assertEqual(ok, erx_pci:master(Spec)).

each_request_names_the_place_test() ->
    with_facet(fun(_Request) -> ok end,
               fun(Facet) ->
                       ?assertEqual(ok, erx_pci:open(#{place => ?PLACE})),
                       ?assertEqual(ok, erx_pci:master(#{place => ?PLACE})),
                       ?assertEqual([{open, ?PLACE}, {master, ?PLACE}], asked(Facet))
               end).

a_refusal_is_the_facet_s_reason_test() ->
    with_facet(fun(_Request) -> {error, unavailable} end,
               fun(_Facet) ->
                       ?assertEqual({error, {pci, unavailable}}, erx_pci:open(#{place => ?PLACE})),
                       ?assertEqual({error, {pci, unavailable}}, erx_pci:master(#{place => ?PLACE}))
               end).

an_ended_facet_is_its_exit_reason_test() ->
    {Facet, Ref} = spawn_monitor(fun() -> ok end),
    receive {'DOWN', Ref, process, Facet, _} -> ok end,
    erx_pci_grant:grant(Facet),
    try
        ?assertEqual({error, {pci, noproc}}, erx_pci:open(#{place => ?PLACE}))
    after
        erx_pci_grant:clear()
    end.

no_facet_is_refused_test() ->
    erx_pci_grant:clear(),
    ?assertEqual({error, {pci, no_facet}}, erx_pci:master(#{place => ?PLACE})).

%% A grant installed while open/1 waits for it is the facet asked: the domain's grants
%% arrive after its ready answer (docs/design-system.md, "Waiting for a grant").
a_grant_installed_during_the_wait_is_asked_test_() ->
    {timeout, 10,
     fun() ->
             erx_pci_grant:clear(),
             _ = erx_pci_grant:agent(),
             Facet = spawn(fun() -> facet(fun(_Request) -> ok end, []) end),
             try
                 _ = spawn(fun() -> timer:sleep(100), erx_pci_grant:grant(Facet) end),
                 ?assertEqual(ok, erx_pci:open(#{place => ?PLACE})),
                 ?assertEqual([{open, ?PLACE}], asked(Facet))
             after
                 erx_pci_grant:clear(),
                 exit(Facet, kill)
             end
     end}.

%% With an agent and no grant, open/1 answers no_facet once its wait's deadline has
%% passed, and not before.
no_grant_by_the_deadline_is_no_facet_test_() ->
    {timeout, 10,
     fun() ->
             erx_pci_grant:clear(),
             _ = erx_pci_grant:agent(),
             try
                 Began = erlang:monotonic_time(millisecond),
                 ?assertEqual({error, {pci, no_facet}}, erx_pci:open(#{place => ?PLACE})),
                 ?assert(erlang:monotonic_time(millisecond) - Began >= ?SHORT_PCI_GRANT_WAIT_MS)
             after
                 erx_pci_grant:clear()
             end
     end}.

%% A facet that never answers fails the call at its deadline, 5 s.
a_silent_facet_is_a_timeout_test_() ->
    {timeout, 15,
     fun() ->
             with_facet(fun(_Request) -> timer:sleep(infinity) end,
                        fun(_Facet) -> ?assertEqual({error, {pci, timeout}}, erx_pci:open(#{place => ?PLACE})) end)
     end}.

%% A facet answering each gen_server call with Answer(Request), run in the facet, which keeps
%% the requests it was asked for asked/1.
with_facet(Answer, Body) ->
    Facet = spawn(fun() -> facet(Answer, []) end),
    erx_pci_grant:grant(Facet),
    try
        Body(Facet)
    after
        erx_pci_grant:clear(),
        exit(Facet, kill)
    end.

facet(Answer, Asked) ->
    receive
        {asked, From} ->
            From ! {asked, lists:reverse(Asked)},
            facet(Answer, Asked);
        {'$gen_call', From, Request} ->
            Reply = Answer(Request),
            gen_server:reply(From, Reply),
            facet(Answer, [Request | Asked])
    end.

asked(Facet) ->
    Facet ! {asked, self()},
    receive {asked, Asked} when is_list(Asked) -> Asked after 2000 -> error(no_answer) end.

%% An answer that is neither ok nor a refusal is refused, naming it, not a crash.
an_answer_of_another_shape_is_refused_test() ->
    with_facet(fun(_Request) -> yes end,
               fun(_Facet) -> ?assertEqual({error, {pci, {answer, yes}}}, erx_pci:open(#{place => ?PLACE})) end).
