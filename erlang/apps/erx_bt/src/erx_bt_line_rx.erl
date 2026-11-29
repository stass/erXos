%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bt_line_rx).
-moduledoc """
The controller's reader (docs/design-bluetooth.md, "The controller process's effects"): it
opens the line's `data` at its start and reads only after an acknowledgement,
`{read, From}`, sending what it read to `From` as `{erx_bt_line_rx, Bytes}`. The controller
process gives the first acknowledgement once the line's reset has answered, so no read meets
the reset, and each next one once it has stepped the bytes, so one read is outstanding at
most and what the stack has not consumed waits in the line service. Each read asks for
line_rx_max bytes (abi/services/line.txt), the line's whole receive buffer. A read that fails ends
the reader, and its group with it, once the reader has lived its hold, as the writer does
(`erx_driver_hold`). It does not trap exits, so the group's shutdown ends it at once,
while it waits in a read or out its hold.
""".
-behaviour(gen_server).

-export([start_link/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-include("generated/erx_abi.hrl").

-doc "Starts the reader, registered as `erx_bt_line_rx`; `Open` is `file:open/2` or a test's model.".
-spec start_link(erx_bt_host_sup:open()) -> gen_server:start_ret().
start_link(Open) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Open, []).

init(Open) ->
    case Open(<<"/line/data">>, [read, binary]) of
        {ok, Data} -> {ok, #{data => Data, started => erx_driver_hold:started()}};
        {error, Reason} -> {stop, {line_open, data, Reason}}
    end.

handle_info({read, From}, #{data := Data} = Reader) ->
    case file:read(Data, ?ERX_LINE_RX_MAX) of
        {ok, Bytes} ->
            From ! {?MODULE, Bytes},
            {noreply, Reader};
        Failed ->
            {stop, {line_read, Failed}, Reader}
    end;
handle_info(_Message, Reader) ->
    {noreply, Reader}.

handle_call(_Request, _From, Reader) ->
    {reply, {error, unsupported}, Reader}.

handle_cast(_Message, Reader) ->
    {noreply, Reader}.

terminate(_Reason, #{started := Started}) ->
    erx_driver_hold:wait(Started, ?ERX_BT_CONTROLLER_HOLD_MS).
