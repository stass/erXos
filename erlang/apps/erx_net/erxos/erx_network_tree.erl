%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_network_tree).
-moduledoc """
The network domain's `network` tree (docs/design-network-stack.md, "Routes root adds",
"The control path"): the `erx_fs` callback module that serves `/svc/network/ctl` to root's
sessions, whose grant, the facet `network_root`, is the authority to change the routing
table, and the parser of a `ctl` line, parse/2.

The tree holds one file, `ctl`, which opens for writing only; an open for reading is
refused with `eacces`. It holds no state: the routes are the interfaces' (erx_net_if_core),
and the table is read through the `net` grant (erx_net:interfaces/0, erx_net:route/1).
A write is one command. A line parse/2 refuses fails the write with `einval` and reaches
no interface; a command is handed to the portable API, erx_net:add_route/3 or
erx_net:delete_route/2,3, which chooses the interface on the configuration snapshot and
asks it once, and the write answers with that interface's answer, once its step has
published or refused having changed nothing. The call is the tree's one effect and runs in
the tree's owner, as erx_machine_fs's call to its coordinator does: the interface's step
is bounded work that never calls the tree, and an interface that ends answers
`enetunreach` (erx_net), so a write never waits on an event. A write at any offset but 0
is refused, as
every service tree's `ctl` refuses it (erx_svc). Opens by create, which a client's
`[write]` open sends with `O_TRUNC`, open `ctl` and ignore `O_TRUNC`; the tree makes
nothing.

The mint (start_mint/0) is a child of the runtime (erx_net_erxos:children/1), so it is
named before the domain's ready report; its tree has nothing to prepare, and every grant
serves from the outcome `{ok, none}`.
""".
-behaviour(erx_fs).

-include("generated/erx_abi.hrl").

-export([parse/2, start_mint/0]).
-export([init/1, root/1, walk/3, getattr/2, open/3, read/4, write/4, make/4, readdir/4,
         statfs/1, hold/2, clunk/2]).

-type node_() :: root | ctl.
-type command() :: {add, inet:ip4_address(), 0..32, inet:ip4_address()}
                 | {delete, inet:ip4_address(), 0..32, inet:ip4_address() | any}.
-export_type([command/0]).

-define(TREE, <<"network">>).

-doc """
Starts the mint of the `network` tree, the service `network`, linked to the caller, the
stack's supervisor: it names itself the service's mint and takes mint requests at once,
and its one-step preparer answers the outcome at once, since the tree holds no state.
""".
-spec start_mint() -> {ok, pid()}.
start_mint() ->
    erx_fs_mint:start_link(network, ?TREE, ?MODULE, fun() -> {ok, none} end).

-doc """
The command of a ctl write of Bytes at Offset (docs/design-network-stack.md, "The control
path"): the line erx_svc:ctl_line/2 takes, its words separated by spaces and tabs, one of
`add A.B.C.D/LEN GATEWAY`, `delete A.B.C.D/LEN` and `delete A.B.C.D/LEN GATEWAY`. An
address is four dot-separated decimal numbers 0 to 255, each written without a leading
zero, so no line reads as FreeBSD's `inet_aton` would read an octal part; `LEN` is 0 to 32,
written the same way, and the prefix has no bit set past it. A delete without a gateway
is `{delete, Prefix, Len, any}`. Anything else is `{error, einval}`.
""".
-spec parse(non_neg_integer(), binary()) -> {ok, command()} | {error, einval}.
parse(Offset, Bytes) ->
    maybe
        {ok, Line} ?= erx_svc:ctl_line(Offset, Bytes),
        command(binary:split(Line, [<<" ">>, <<"\t">>], [global, trim_all]))
    end.

command([<<"add">>, Prefix, Gateway]) ->
    maybe
        {ok, Dst, Len} ?= prefix(Prefix),
        {ok, Via} ?= address(Gateway),
        {ok, {add, Dst, Len, Via}}
    end;
command([<<"delete">>, Prefix]) ->
    maybe
        {ok, Dst, Len} ?= prefix(Prefix),
        {ok, {delete, Dst, Len, any}}
    end;
command([<<"delete">>, Prefix, Gateway]) ->
    maybe
        {ok, Dst, Len} ?= prefix(Prefix),
        {ok, Via} ?= address(Gateway),
        {ok, {delete, Dst, Len, Via}}
    end;
command(_Words) ->
    {error, einval}.

%% A.B.C.D/LEN whose address has no bit set past LEN.
prefix(Word) ->
    maybe
        [Text, LenText] ?= binary:split(Word, <<"/">>),
        {ok, Len} ?= number(LenText, 32),
        {ok, {A, B, C, D} = Dst} ?= address(Text),
        <<Bits:32>> = <<A, B, C, D>>,
        %% erx-seed: route-ctl-host-bits
        0 ?= Bits band ((1 bsl (32 - Len)) - 1),
        {ok, Dst, Len}
    else
        _ -> {error, einval}
    end.

address(Text) ->
    maybe
        [_, _, _, _] = Parts ?= binary:split(Text, <<".">>, [global]),
        [{ok, A}, {ok, B}, {ok, C}, {ok, D}] ?= [number(Part, 255) || Part <- Parts],
        {ok, {A, B, C, D}}
    else
        _ -> {error, einval}
    end.

%% A decimal number of at most Max, one to three digits and no leading zero.
number(<<"0">>, _Max) -> {ok, 0};
%% erx-seed: route-ctl-number
number(<<First, _/binary>> = Text, Max) when byte_size(Text) =< 3, First >= $1, First =< $9 ->
    case lists:all(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Text)) of
        true -> within(binary_to_integer(Text), Max);
        false -> {error, einval}
    end;
number(_Text, _Max) ->
    {error, einval}.

within(N, Max) when N =< Max -> {ok, N};
within(_N, _Max) -> {error, einval}.

%% The portable API's answer to a command.
run({add, Dst, Len, Via}) -> erx_net:add_route(Dst, Len, Via);
run({delete, Dst, Len, any}) -> erx_net:delete_route(Dst, Len);
run({delete, Dst, Len, Via}) -> erx_net:delete_route(Dst, Len, Via).

-doc false.
init(none) ->
    {ok, none}.

-doc false.
root(_Fs) ->
    {ok, ?TREE, root, qid(root)}.

-doc false.
walk(root, <<"ctl">>, _Fs) -> {ok, ctl, qid(ctl)};
walk(root, _Name, _Fs) -> {error, enoent};
walk(ctl, _Name, _Fs) -> {error, enotdir}.

-doc false.
getattr(root, _Fs) -> erx_fs_node:attr(qid(root), dir, 8#555);
getattr(ctl, _Fs) -> erx_fs_node:attr(qid(ctl), file, 8#200).

-doc false.
open(root, Flags, _Fs) ->
    case Flags band ?ERX_P9_O_ACCMODE of
        0 -> {ok, erx_fs_node:listing([{qid(ctl), ?ERX_P9_DT_REG, <<"ctl">>}])};
        _ -> {error, eisdir}
    end;
open(ctl, Flags, _Fs) ->
    case Flags band ?ERX_P9_O_ACCMODE of
        ?ERX_P9_O_WRONLY -> {ok, ctl};
        _ -> {error, eacces}
    end.

-doc false.
read(ctl, _Offset, _Count, _Fs) -> {error, eacces};
read({entries, _}, _Offset, _Count, _Fs) -> {error, eisdir}.

-doc false.
write(ctl, Offset, Bytes, _Fs) ->
    case parse(Offset, Bytes) of
        {ok, Command} -> erx_svc:result(answer(run(Command)), byte_size(Bytes), Offset);
        {error, _} = Refused -> Refused
    end;
write(_Handle, _Offset, _Bytes, _Fs) ->
    {error, ebadf}.

%% The errnos the design's refusals name pass unchanged, each one of the file protocol's
%% error table; any other answer, such as `enotconn` while the stack's tables are not
%% running, which only the network domain's restart that ends this tree too can give, is
%% `eio`, an effect the tree does not know.
answer(ok) -> ok;
answer({error, Errno}) when Errno =:= eexist; Errno =:= esrch; Errno =:= enetunreach; Errno =:= einval;
                           Errno =:= ebusy; Errno =:= enospc -> {error, Errno};
answer(_Other) -> {error, eio}.

%% A create of ctl opens it (erx_fs_node:open_by_create/4).
-doc false.
make(root, <<"ctl">>, {file, _Mode, Flags}, Fs) ->
    erx_fs_node:open_by_create(ctl, qid(ctl), Flags, fun(F) -> open(ctl, F, Fs) end);
make(_Dir, _Name, _What, _Fs) ->
    {error, eacces}.

-doc false.
readdir(Handle, Offset, Max, _Fs) ->
    erx_fs_node:readdir(Handle, Offset, Max).

-doc false.
statfs(_Fs) ->
    erx_fs_node:statfs(?ERX_P9_MAGIC_RAMFS).

%% A node of this tree is a value that stays valid with no hold, so an open with no
%% access holds nothing (erx_fs's hold/2).
-doc false.
hold(_Node, _Fs) -> {ok, none}.

-doc false.
clunk(_Handle, _Fs) ->
    ok.

%% A node's qid is fixed, the same in every grant; the root's path is 0, ctl's 1.
-spec qid(node_()) -> erx_fs:qid().
qid(root) -> {?ERX_P9_QTDIR, 0, 0};
qid(ctl) -> {0, 0, 1}.
