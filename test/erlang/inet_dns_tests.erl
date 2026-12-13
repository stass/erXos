%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(inet_dns_tests).
-moduledoc """
EUnit cases of the tree's inet_dns:decode/1 on record data that stock OTP cannot
decode: the types named without a format of their own (UINFO, UID, GID and UNSPEC,
100 to 103; IXFR, AXFR, MAILB, MAILA and ANY, 251 to 255) and A, AAAA and WKS of a
class other than IN. A reply carrying one must decode, with the record's data kept
raw, and never raise: stock raises function_clause and takes down the resolver's
caller. Each reply is built by hand, since inet_dns:encode/1 cannot make these
records. The cases run against the tree's inet_dns (test/host/inet_dns_test.rb
loads it over stock's); against stock's they fail with function_clause.
""".

-include_lib("eunit/include/eunit.hrl").

-define(CLASS_IN, 1).
-define(CLASS_CH, 3).

raw_types_test_() ->
    [{lists:flatten(io_lib:format("type ~B, class IN, keeps its data raw", [Type])),
      fun() -> kept_raw(Type, ?CLASS_IN, <<1, 2, 3, 4, 5>>) end}
     || Type <- [100, 101, 102, 103, 251, 252, 253, 254, 255]].

other_class_test_() ->
    [{lists:flatten(io_lib:format("~s of class CH keeps its data raw", [Name])),
      fun() -> kept_raw(Type, ?CLASS_CH, Data) end}
     || {Name, Type, Data} <- [{"A", 1, <<10, 0, 0, 1>>},
                               {"AAAA", 28, <<0:128>>},
                               {"WKS", 11, <<10, 0, 0, 1, 6, 0, 1>>}]].

%% One answer record of Type and Class with Data, in a reply of no question.
reply(Type, Class, Data) ->
    <<1:16, 1:1, 0:15, 0:16, 1:16, 0:16, 0:16,
      0, Type:16, Class:16, 60:32, (byte_size(Data)):16, Data/binary>>.

kept_raw(Type, Class, Data) ->
    {ok, Msg} = inet_dns:decode(reply(Type, Class, Data)),
    [RR] = inet_dns:msg(Msg, anlist),
    ?assertEqual(Data, inet_dns:rr(RR, data)).

%% --- Names the encoder cannot put in a query --------------------------------------

%% A name with an empty label, a label over 63 bytes or more than 255 bytes in all
%% cannot be encoded. inet_res answers formerr for it without sending a query, as for
%% a name with a character it cannot send, and inet:gethostbyname/2 einval, where
%% stock raises function_clause or badarg in the caller.
%% The name servers are a closed port: no case may reach one.
unencodable_name_test_() ->
    {setup,
     fun() ->
             Saved = [{Opt, inet_db:res_option(Opt)} || Opt <- [nameservers, search, timeout, retry]],
             ok = inet_db:res_option(nameservers, [{{127, 0, 0, 1}, 1}]),
             ok = inet_db:res_option(search, []),
             ok = inet_db:res_option(timeout, 100),
             ok = inet_db:res_option(retry, 1),
             Lookup = inet_db:res_option(lookup),
             ok = inet_db:set_lookup([dns]),
             {Lookup, Saved}
     end,
     fun({Lookup, Saved}) ->
             ok = inet_db:set_lookup(Lookup),
             [ok = inet_db:res_option(Opt, Value) || {Opt, Value} <- Saved]
     end,
     [{Why, fun() -> refused(Name, Fault) end} || {Why, Name, Fault} <- unencodable_names()]}.

unencodable_names() ->
    [{"an empty label inside", "a..b", empty_label},
     {"an empty first label", ".a", empty_label},
     {"a label of 64 bytes", lists:duplicate(64, $a) ++ ".test", label_overflow},
     {"256 bytes in all", lists:join($., lists:duplicate(64, "abc")), name_overflow}].

refused(Name, Fault) ->
    Flat = lists:flatten(Name),
    ?assertEqual(Fault, inet_dns:name_fault(Flat)),
    ?assertEqual(ok, inet_dns:name_fault("a.b")),
    ?assertError(badarg, inet_dns:encode(query(Flat))),
    ?assertEqual({error, formerr}, inet_res:resolve(Flat, in, a, [{nameservers, [{{127, 0, 0, 1}, 1}]}])),
    ?assertEqual({error, formerr}, inet_res:getbyname(Flat, a)),
    ?assertEqual([], inet_res:lookup(Flat, in, a)),
    ?assertEqual({error, einval}, inet:gethostbyname(Flat, inet)).

query(Name) ->
    inet_dns:make_msg([{header, inet_dns:make_header([{id, 1}, {qr, false}, {opcode, 'query'}])},
                       {qdlist, [inet_dns:make_dns_query([{domain, Name}, {type, a}, {class, in}])]}]).
