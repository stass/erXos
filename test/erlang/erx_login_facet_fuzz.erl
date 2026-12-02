%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of the login facet's request decoding (docs/design-login.md,
%% "Security" and "Verification"): erx_login_facet:admit/3 over decode/1, the reader
%% of what a front end sends the login service. A round builds a request: a third are
%% requests the interface takes (root_line, cookie, key_ok, login_key), their binaries
%% at and near each bound; the rest are those requests with one argument moved past its
%% bound, given a byte outside the name alphabet or another type, an argument dropped,
%% and random terms. Whatever arrives, admit/3 returns and never raises, makes no atom,
%% forwards exactly what in_bounds/1 below takes, as forwarded/1 below decodes it, and
%% refuses the rest badarg; operation/1 names the operation of what it forwards and
%% error for anything else. The bounds come from the generated ABI header; the seed
%% from make check-fuzz.

-module(erx_login_facet_fuzz).
-export([run/1]).

-include("generated/erx_abi.hrl").

-define(ROUNDS, 30000).
-define(MIN_ACCEPTED, ?ROUNDS div 10).
%% One byte past a system identifier's bound (docs/design-system.md, "Identifiers"), so
%% names reach the bound and cross it; erx_ident:new/1 is the oracle that judges them.
-define(IDENT_EDGE, (?ERX_IDENTIFIER_MAX + 1)).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    %% Loading a module makes atoms; a round must not, so every module the rounds reach is loaded first.
    ok = erx_fuzz_warm:closure(?MODULE),
    {ok, root_line} = erx_login_facet:operation(root_line),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), round_of(request()) =:= accepted]),
    case Accepted >= ?MIN_ACCEPTED of
        true -> io:format("fuzz: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]);
        false -> error({too_few_accepted, Accepted})
    end.

state() -> #{service => self(), grant => #{}}.

round_of(Request) ->
    Atoms = erlang:system_info(atom_count),
    Said = try erx_login_facet:admit(Request, self(), state())
           catch Class:Reason -> error({admit_raised, Class, Reason})
           end,
    Operation = try erx_login_facet:operation(Request)
                catch OpClass:OpReason -> error({operation_raised, OpClass, OpReason})
                end,
    erlang:system_info(atom_count) =:= Atoms orelse error({atoms_made, Request}),
    case {Said, Operation, in_bounds(Request)} of
        {{forward, _, {login, Forwarded, _, _}, _}, {ok, Op}, true} ->
            Forwarded =:= forwarded(Request) orelse error({forwarded_differs, Request, Forwarded}),
            Op =:= operation_of(Request) orelse error({operation_disagrees, Request, Op}),
            accepted;
        {{refuse, badarg, _}, error, false} -> refused;
        {{forward, _, _, _}, _, false} -> error({accepted_out_of_bounds, Request});
        {_, _, true} -> error({refused_in_bounds, Request, Said, Operation});
        _Disagreeing -> error({operation_disagrees, Request, Said, Operation})
    end.

operation_of(Request) when is_atom(Request) -> Request;
operation_of(Request) -> element(1, Request).

%% The interface, restated from abi/services/login.txt and docs/design-login.md,
%% "Operations". SSH's blobs and exchange inputs are judged by erx_ssh_wire, whose own
%% fuzz target checks it against an independent encoder.
in_bounds(root_line) -> true;
in_bounds(cookie) -> true;
in_bounds({key_ok, User, Blob}) -> user(User) andalso ok(erx_ssh_wire:key_blob(Blob));
in_bounds({login_key, User, Exchange, Alg, Blob, Sig, Peer}) ->
    user(User) andalso Alg =:= ?ERX_SSH_ED25519_NAME_BYTES andalso ok(erx_ssh_wire:exchange(Exchange))
        andalso ok(erx_ssh_wire:key_blob(Blob)) andalso ok(erx_ssh_wire:signature(Sig))
        andalso is_binary(Peer) andalso byte_size(Peer) =< ?ERX_LOGIN_PEER_MAX;
in_bounds(_Request) -> false.

ok(Read) -> element(1, Read) =:= ok.

user(User) -> erx_ident:new(User) =/= {error, bad_identifier}.

%% What admit/3 forwards of a request it takes: a key login as its user and its three
%% parts read as one login, and its peer.
forwarded({login_key, User, Exchange, _Alg, Blob, Sig, Peer}) ->
    {ok, KeyLogin} = erx_ssh_wire:key_login(Exchange, Blob, Sig),
    {login_key, User, KeyLogin, Peer};
forwarded(Request) -> Request.

%% A request: a third within the interface, the rest mutated or random.
request() ->
    Good = case rand:uniform(4) of
               1 -> root_line;
               2 -> cookie;
               3 -> {key_ok, name(), blob(?ERX_SSH_ED25519_KEY_SIZE)};
               4 -> {login_key, name(), exchange(), ?ERX_SSH_ED25519_NAME_BYTES, blob(?ERX_SSH_ED25519_KEY_SIZE),
                     blob(?ERX_SSH_ED25519_SIGNATURE_SIZE), bin(0, ?ERX_LOGIN_PEER_MAX)}
           end,
    case rand:uniform(9) of
        N when N =< 3 -> Good;
        4 -> mutate(Good, fun(_) -> bin(?ERX_SSH_EXCHANGE_INPUT_MAX + 1, ?ERX_SSH_EXCHANGE_INPUT_MAX + 1) end);
        5 -> mutate(Good, fun(B) when is_binary(B) -> <<B/binary, (edge_byte())>>; (T) -> T end);
        6 -> mutate(Good, fun(_) -> other_type() end);
        7 -> mutate(Good, fun(_) -> <<>> end);
        8 when is_tuple(Good) -> list_to_tuple(lists:droplast(tuple_to_list(Good)));
        8 -> {Good};
        9 -> other_type()
    end.

%% A key or signature blob of the one algorithm, and an exchange input whose five
%% strings fit and whose server payload holds a cookie, written here from the RFCs.
blob(Size) -> iolist_to_binary([string(?ERX_SSH_ED25519_NAME_BYTES), string(bin(Size, Size))]).
exchange() ->
    iolist_to_binary([string(bin(0, 64)), string(bin(0, 64)), string(bin(0, 256)),
                      string(<<?ERX_SSH_MSG_KEXINIT, (bin(16, 300))/binary>>), string(blob(32)), bin(0, 512)]).
string(B) -> [<<(byte_size(B)):32>>, B].

%% Good with one argument after the operation replaced by Change of it; an atom given
%% an argument.
mutate(Good, _Change) when is_atom(Good) -> {Good, <<>>};
mutate(Good, Change) ->
    At = 1 + rand:uniform(tuple_size(Good) - 1),
    setelement(At, Good, Change(element(At, Good))).

%% A name at and near its bounds, now and then with a byte outside the alphabet.
name() ->
    Size = case rand:uniform(3) of
               1 -> 1;
               2 -> ?IDENT_EDGE;
               3 -> rand:uniform(?IDENT_EDGE)
           end,
    Alphabet = <<"abcdefghijklmnopqrstuvwxyz0123456789_-">>,
    Rest = << <<(binary:at(Alphabet, rand:uniform(byte_size(Alphabet)) - 1))>> || _ <- lists:seq(2, Size) >>,
    <<($a + rand:uniform(26) - 1), Rest/binary>>.

bin(Min, Max) ->
    Size = case rand:uniform(3) of
               1 -> Min;
               2 -> Max;
               3 -> Min + rand:uniform(Max - Min + 1) - 1
           end,
    rand:bytes(Size).

edge_byte() -> lists:nth(rand:uniform(6), [$A, $-, $., 0, 255, $Z]).

other_type() ->
    lists:nth(rand:uniform(6), [42, an_atom, "list", {tuple}, [<<"x">>], make_ref()]).
