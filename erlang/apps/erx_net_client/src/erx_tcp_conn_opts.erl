%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_tcp_conn_opts).
-moduledoc """
The options a TCP socket process forwards to its connection in the network domain, and
the values that cross between them (docs/design-network-stack.md, "Options"): `nodelay`,
a boolean; `recbuf` and `sndbuf`, a buffer's size as a signed 32-bit integer, as stock's
inet driver hands it to setsockopt, which the connection takes from 1 byte up to its own
bound; and `tos`, a byte. The socket process forwards
only these (erx_gen_tcp_core), the network domain admits a `setopts` or `getopts` of a
connection only in these shapes (erx_net_admit), the socket process admits only them in
a `getopts` answer (erx_sock_admit), and the connection takes them at its start and in
a `setopts` (erx_tcp_conn): one list, so the four cannot disagree.
""".

-export([names/0, is_names/1, is_options/1]).

-define(NAMES, [nodelay, recbuf, sndbuf, tos]).

-doc "The names of the connection's own options.".
-spec names() -> [atom()].
names() -> ?NAMES.

-doc "Whether `Names` is a list of the connection's option names, each at most once.".
-spec is_names(term()) -> boolean().
is_names(Names) ->
    unique(Names, fun(Name) -> lists:member(Name, ?NAMES) end, fun(Name) -> Name end).

-doc """
Whether `Opts` is a list of the connection's options, each named at most once and each
with a value that crosses: a `setopts` request or a `getopts` answer.
""".
-spec is_options(term()) -> boolean().
is_options(Opts) ->
    unique(Opts, fun option/1, fun({Name, _}) -> Name end).

option({nodelay, B}) -> is_boolean(B);
option({Name, N}) when Name =:= recbuf; Name =:= sndbuf ->
    is_integer(N) andalso N >= -16#80000000 andalso N =< 16#7fffffff;
option({tos, T}) -> is_integer(T) andalso T >= 0 andalso T =< 255;
option(_) -> false.

%% A proper list of at most one element per name, each satisfying Valid; an improper list
%% or a repeated name is refused, never raised.
unique(List, Valid, Key) ->
    unique(List, Valid, Key, []).

unique([], _Valid, _Key, _Seen) ->
    true;
unique([Elem | Rest], Valid, Key, Seen) ->
    Valid(Elem) andalso not lists:member(Key(Elem), Seen)
        andalso unique(Rest, Valid, Key, [Key(Elem) | Seen]);
unique(_, _Valid, _Key, _Seen) ->
    false.
