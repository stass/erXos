%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_fs).
-moduledoc """
The WiFi domain's file service (docs/design-wifi.md, "Control and inspection"): the
process, registered as `erx_wifi_fs`, that keeps the waiting `ctl` writes of the `wifi`
tree, which `erx_fs` grants of `erx_wifi_fs_tree` serve, and the parser of a `ctl` line,
parse/1.

**A write waits for the station.** The tree's callback parses the line and hands it here
as a waiting request (docs/design-files.md, "Waiting requests"), since the station
answers `scan` only at the scan's end and `country` only when the chip process has
answered the start. This process holds it in an `erx_fs_waits` set, marks it begun at
once, since the command is handed to the station, and runs `erx_wifi_station:ctl/1` in a
process linked to it, which sends back the station's answer, so a scan in flight blocks
no other request. The answer settles the write: `ok` writes the line, an error fails it.
A flush of the write waits for that answer, which the station gives within the scan's
deadline or the chip's answer to the start; a grant that ends drops its writes
unanswered, and the station's answer for one reaches no one. The station's end ends
the linked process, this one with it, and so the domain (erx_wifi_top).

**The tree's grants are the mint's.** The mint of `wifi`, `erx_wifi_tree_mint`
(start_mint/0), starts with `erx_wifi_top` from the boot script, before init's ready
report, and answers each mint request at once with a grant whose root is pending
(docs/design-startup.md, "The pending root"); this process starts with the stack after
the station and is the tree's preparer: its start sends the mint `{ok, self()}`, and
every grant of the tree serves from that pid.
""".
-behaviour(gen_server).

-include("erx_fs_waits.hrl").
-include("generated/erx_abi.hrl").

-export([parse/1, start_link/0, start_mint/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-doc """
What one `ctl` write Bytes asks (docs/design-wifi.md, "Control and inspection"): the line
is at most `svc_ctl_max` bytes, holds no control byte but a tab and one trailing
newline, and its words are separated by spaces and tabs. `scan` is `scan`; `country CC`
is `{country, CC}` for two letters `A` to `Z`. The table's other commands, `ssid`,
`leave`, `names` and `reconfigure`, are not served and answer `{error, enotsup}` by their
first word; anything else is `{error, einval}`.
""".
-spec parse(binary()) -> {ok, scan | {country, erx_wifi_mlme:country()}} | {error, einval | enotsup}.
parse(Bytes) when byte_size(Bytes) > ?ERX_SVC_CTL_MAX ->
    {error, einval};
parse(Bytes) ->
    Line = case Bytes of
               <<Body:(byte_size(Bytes) - 1)/binary, $\n>> -> Body;
               _ -> Bytes
           end,
    case binary:match(Line, controls()) of
        nomatch -> command(binary:split(Line, [<<" ">>, <<"\t">>], [global, trim_all]));
        _ -> {error, einval}
    end.

command([<<"scan">>]) -> {ok, scan};
command([<<"country">>, <<A, B>> = Country]) when A >= $A, A =< $Z, B >= $A, B =< $Z -> {ok, {country, Country}};
command([Word | _]) when Word =:= <<"ssid">>; Word =:= <<"leave">>; Word =:= <<"names">>; Word =:= <<"reconfigure">> ->
    {error, enotsup};
command(_Words) -> {error, einval}.

%% Every C0 control but the tab, and DEL.
controls() ->
    [<<C>> || C <- lists:seq(0, 31) ++ [127], C =/= $\t].

-doc """
Starts the service under `erx_wifi_top`, after the station, registered as `erx_wifi_fs`,
and tells the tree's mint its pid.
""".
-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-doc """
Starts the mint of the `wifi` tree, the service `wifi`, below `erx_wifi_top` from the boot
script, registered as `erx_wifi_tree_mint`, the name this process tells its pid to. The
mint names itself the service's mint, returns and takes mint requests at once.
""".
-spec start_mint() -> {ok, pid()}.
start_mint() ->
    {ok, Mint} = erx_fs_mint:start_link(wifi, erx_wifi_fs_tree:tree_name(), erx_wifi_fs_tree),
    true = register(erx_wifi_tree_mint, Mint),
    {ok, Mint}.

%% A host test that runs the service alone has no mint, and the outcome sent to its name
%% reaches no one.
-doc false.
init([]) ->
    ok = erx_fs_mint:outcome(erx_wifi_tree_mint, {ok, self()}),
    {ok, erx_fs_waits:new()}.

-doc false.
handle_call(_Request, _From, Waits) ->
    {reply, {error, einval}, Waits}.

-doc false.
handle_cast(_Request, Waits) ->
    {noreply, Waits}.

-doc false.
handle_info(?ERX_FS_WAIT(Wait, {ctl, Command, Size, Offset} = Write), Waits) ->
    Fs = self(),
    _ = spawn_link(fun() -> Fs ! {answered, Wait, written(erx_wifi_station:ctl(Command), Size, Offset)} end),
    {noreply, erx_fs_waits:began(Wait, erx_fs_waits:hold(?ERX_FS_WAIT(Wait, Write), Waits))};
handle_info({answered, Wait, Result}, Waits) ->
    {noreply, erx_fs_waits:answer(Wait, Result, Waits)};
handle_info(Message, Waits) ->
    case erx_fs_waits:info(Message, Waits) of
        {flushed, Settled} -> {noreply, Settled};
        %% A begun write's flush is settled by the station's answer.
        {begun, _Wait, _Write, Flushing} -> {noreply, Flushing};
        {dropped, Dropped} -> {noreply, Dropped};
        unknown -> {noreply, Waits}
    end.

%% The write's answer: the whole line written for the station's `ok`, its refusal
%% otherwise.
written(ok, Size, Offset) -> {ok, Size, Offset};
written({error, _} = Refused, _Size, _Offset) -> Refused.
