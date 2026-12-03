%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_sdio_proxy).
-moduledoc """
An attachment's proxy (docs/design-wifi.md, "The host's end"): a process of the
storage domain, started by the `sdio` facet (erx_sdio) for one `attach`, that
stands for one attachment to the SDIO host and acts for the facet's grantee
alone, as every process a facet starts does (docs/design-domains.md, "Facets",
"Processes a facet starts"), and as a drive's window proxy does
(erx_blk_drive_proxy).

It takes the facet's forward of the attach, and only the facet's, and asks the
host, erx_sdio_host, the process holding the attachment, so the host binds the
attachment to it and ends the attachment when it ends. On the host's
`{ok, Attached}` it monitors the client the attach names, exports itself toward
the grantee with `send` alone and answers `Attached` with `attachment`, its own
pid; any other answer it passes on and ends.

From then it takes the attachment's runs, `{run, Ref, Steps}`, through the
facet's admission path (erx_facet:admitted/2): a call of the grantee's within
`max_request`, whose reply goes to a name of the grantee's, or it is dropped
unanswered. A call of no run's shape is answered `{error, badarg}`, and one past
`in_flight` runs forwarded and unanswered `{error, busy}`. Each admitted run goes
to the host it attached to, and the host's answer goes back to its caller
unchanged. Anything else it drops, so a stray message of the grantee's never
reaches the host and never grows the host's mailbox: this is the one process of
the storage domain the grantee may send to for the attachment.

It ends when the host ends, a restart included, even while it waits for the
forward or the host's answer; when the client ends; when the facet ends; when the
host tells it that client's next attach replaced it; or when it passes the
grant's `max_heap_size`, as `killed`. Every other end is the one reason
`detached`, after each run still in flight is answered `{error, failed}`, so the
'DOWN' the client sees carries no term of the host's, such as its state, nor any
client's steps.
""".

-export([start/2]).

%% The facet's grant's limits and the facet.
-type limits() :: #{grantee := pos_integer(), max_request := pos_integer(), in_flight := pos_integer(),
                    max_heap_size := pos_integer(), exports := module(), facet := pid()}.

-doc """
Starts a proxy of Host's attachment for the facet and grantee Limits name, which
waits for the facet's forward of `{attach, Client}`, under the grant's
`max_heap_size` in words. Unlinked: the proxy monitors the facet and the host.
""".
-spec start(pid(), limits()) -> pid().
start(Host, #{facet := Facet, max_heap_size := Words} = Limits)
  when is_pid(Host), is_pid(Facet), is_integer(Words), Words > 0 ->
    Heap = #{size => Words, kill => true, error_logger => false, include_shared_binaries => true},
    spawn_opt(fun() -> init(Host, Limits) end, [{max_heap_size, Heap}]).

init(Host, #{facet := Facet} = Limits) ->
    forwarded(Limits#{host => Host, host_monitor => monitor(process, Host),
                      facet_monitor => monitor(process, Facet)}).

%% The facet's forward, the one message the proxy takes before it is exported.
forwarded(#{facet := Facet} = Waiting) ->
    receive
        {'$gen_call', {Facet, _Tag} = From, {attach, Client}} when is_pid(Client) ->
            attach(From, Client, Waiting);
        Message ->
            ended_by(Message, Waiting),
            forwarded(Waiting)
    end.

%% The host's answer to the facet's ask passed on, and on an attachment the proxy serves it.
attach(From, Client, #{grantee := Grantee, exports := Exports} = Waiting) ->
    case host_answer({attach, Client}, Waiting) of
        {ok, #{ref := _} = Attached} ->
            ClientMonitor = monitor(process, Client),
            ok = Exports:export(self(), [send], Grantee),
            gen:reply(From, {ok, Attached#{attachment => self()}}),
            loop(Waiting#{client_monitor => ClientMonitor, requests => gen_server:reqids_new()});
        Answer ->
            gen:reply(From, Answer)
    end.

%% The host's answer to the attach, waited on together with the host's and the facet's ends,
%% either of which ends the proxy; the facet answers its forward's end `{error, failed}`.
%% The call is spelled in gen's call protocol, as erx_blk_drive_proxy:grant_answer/2's.
-dialyzer({no_improper_lists, [host_answer/2, answer/2]}).
host_answer(Request, #{host := Host} = Waiting) ->
    Alias = alias([reply]),
    Host ! {'$gen_call', {self(), [alias | Alias]}, Request},
    answer(Alias, Waiting).

answer(Alias, Waiting) ->
    receive
        {[alias | Alias], Answer} ->
            Answer;
        Message ->
            ended_by(Message, Waiting),
            answer(Alias, Waiting)
    end.

%% Each forwarded run is one of the collection Requests, labelled with its caller's From:
%% the host's answer goes back to that caller, or {error, failed} when the run's own monitor
%% sees the host end before the proxy's does. The host is of this domain, so its answers
%% never arrive enveloped: a message in an `erx_origin` envelope goes to admission whole,
%% and no other domain can answer a forwarded run, whatever reference it names.
loop(#{host := Host, requests := Requests} = State) ->
    receive
        {erx_origin, _Domain, _Payload} = Message ->
            loop(request(erx_facet:admitted(Message, State), State));
        Message ->
            ended_by(Message, State),
            case gen_server:check_response(Message, Requests, true) of
                {{reply, Reply}, From, Rest} ->
                    loop(replied(From, Reply, Rest, State));
                {{error, {_Reason, Host}}, From, Rest} ->
                    loop(replied(From, {error, failed}, Rest, State));
                _NoAnswer ->
                    loop(State)
            end
    end.

%% The 'DOWN' of the host, the facet or the client, or the host's notice that the client's
%% next attach replaced this one, ends the proxy; any other message returns. The notice
%% comes unenveloped, from the host itself, so no grantee can send it.
ended_by({'DOWN', HostMonitor, process, _Host, _Reason}, #{host_monitor := HostMonitor} = State) ->
    ended(State);
ended_by({'DOWN', FacetMonitor, process, _Facet, _Reason}, #{facet_monitor := FacetMonitor} = State) ->
    ended(State);
ended_by({'DOWN', ClientMonitor, process, _Client, _Reason}, #{client_monitor := ClientMonitor} = State) ->
    ended(State);
ended_by({erx_sdio_replaced, Host}, #{host := Host} = State) ->
    ended(State);
ended_by(_Message, _State) ->
    ok.

%% The proxy's one end: every run in flight answered failed, and the one reason.
ended(State) ->
    Requests = maps:get(requests, State, gen_server:reqids_new()),
    _ = [gen:reply(From, {error, failed}) || {_Request, From} <- gen_server:reqids_to_list(Requests)],
    exit(detached).

request({call, From, {run, Ref, Steps} = Run},
        #{host := Host, in_flight := InFlight, requests := Requests} = State)
  when is_reference(Ref), is_list(Steps) ->
    case gen_server:reqids_size(Requests) >= InFlight of
        true ->
            gen:reply(From, {error, busy}),
            State;
        false ->
            State#{requests := gen_server:send_request(Host, Run, From, Requests)}
    end;
request({call, From, _NoRun}, State) ->
    gen:reply(From, {error, badarg}),
    State;
%% A message in no call's shape, or one the admission path drops: no answer.
request(_Dropped, State) ->
    State.

replied(From, Reply, Rest, State) ->
    gen:reply(From, Reply),
    State#{requests := Rest}.
