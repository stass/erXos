%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_media_drive).
-moduledoc """
A drive process (docs/design-drives.md, "One path from medium to files" and
"Concurrency"): the media domain's one process for the drive its registry holds as
`{drive, N}`, under erx_media_sup. It reads no sector.

At each ask for the medium it answers the medium it holds, or asks the drive's facet,
which Find reads from the registry at that ask, for `window`. The facet's
`{ok, Proxy}` is the medium: a window proxy of the serving domain, which takes the
medium's `{read, Sector, Count}`, `{write, Sector, Bytes}`, `flush` and `info` under the
grant's limits (erx_blk_drive_proxy), and which the drive process monitors. Any other
answer, the facet's `{error, busy}` and `{error, failed}` among them, a facet the
registry does not hold, or no answer within the grant's own 60 s, is no medium at that
ask. The proxy's end is the medium's end, whether the window ended or the proxy did,
and the next ask asks again, which the grant answers by ending the medium's block
service first, so a restarted drive process starts with no earlier request outstanding.

At an ask that gets a proxy, the drive process starts the medium's supervisor,
erx_media_medium, linked to it, and waits for its reader to read the table and start
the volume processes ("Reading a medium"), so the answer that follows names every
volume. A table refused leaves the medium idle: held, with no volume, until its proxy
ends. The proxy's end ends the supervisor, and every volume of the medium with it. The
media tree's walk of `diskN` makes the ask, medium/1.

A medium's writers, each volume's process and the raw process, are monitored ("Time
and memory", "A writer's end other than by its finish is its medium's end"). A
writer's monitor is dropped only at its own answer to its finish, or at the raw
process's hand-back; any other end of a writer, and a reading that ends without its
table, discards the window: the medium's supervisor ends, with every volume and the
raw process, the proxy is forgotten, so nothing sends on it again, and the medium
shows `idle failed` with what ended and why. The next walk asks the facet again, so
the grant orders every request the ended writer left on its way before the new
window's first. That ask is paced by the window rule (erx_ladder:admit/4): admitted
while fewer than `media_restarts` asks after discards fall in the last
`media_restart_window_s` seconds, a walk it refuses answering `eio` and asking
nothing. The asks' times are the drive process's for its life, kept outside the
medium; an ask that follows no discard is neither paced nor counted.

Two requests finish a medium's volumes ("Finishing a volume"), each sending every
volume its finish at once and waiting for each answer, while asks of the drive wait
behind it:

* eject/1, a write of `eject` to the drive's `ctl`, then ends the medium's supervisor
  and holds the medium idle as ejected, its table `ejected`, until its proxy ends, so
  an ejected medium mounts again only once it has ended. It answers `ok` when every
  finish answered `ok`, `eio` when one did not or its volume had already ended, the
  medium ended either way, and `enxio` when the drive holds no mounted medium. A
  writer that ended before it answered discards the window instead.
* freeze/1, the media service's part of the ordered end, finishes every volume of
  every drive it names and keeps each medium as it is; it answers `ok` once all have,
  or the first failure. An eject after it finds every volume already finished, and so
  answers `eio`; the ordered end that freezes ejects nothing.
""".

-behaviour(gen_server).

-include("generated/erx_abi.hrl").

-export([medium/1, shown/1, raw/1, eject/1, freeze/1, start_link/2]).
-export_type([medium/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

%% How long an ask waits on the facet: the grant's own wait for a medium's end,
%% erx_blk_drive's CALL_TIMEOUT.
-define(ASK_TIMEOUT, 60000).

%% The table as a walk sees it: raw while the raw process holds the whole medium, and raw
%% in place of a volume's process while the raw process holds that volume; and the raw
%% files a walk of /media/raw finds. A discarded medium has no proxy.
-type medium() :: #{proxy := pid() | none, table := erx_media_medium:table() | ejected | raw,
                    raw := [erx_media_raw:file()]}.

-doc """
The medium of the drive the registry holds as `{drive, N}`: `{ok, Medium}`, its window
proxy and the table its reader answered, every served volume started; or
`{error, no_medium}`; `{error, eio}` for an ask after a discard that the window rule
refuses; `{error, no_drive}` while the registry holds no such drive, for which no drive
process starts.
""".
-spec medium(non_neg_integer()) -> {ok, medium()} | {error, no_medium | eio | no_drive}.
medium(N) when is_integer(N), N >= 0 ->
    case erx:cap({drive, N}) of
        undefined -> {error, no_drive};
        _Facet -> gen_server:call(erx_media_sup:drive(N), medium, infinity)
    end.

-doc """
Ejects the medium of the drive the registry holds as `{drive, N}`: `ok`, `{error, eio}`
or `{error, enxio}` as the module's description gives, `enxio` too while the registry
holds no such drive.
""".
-spec eject(non_neg_integer()) -> ok | {error, eio | enxio}.
eject(N) when is_integer(N), N >= 0 ->
    case erx:cap({drive, N}) of
        undefined -> {error, enxio};
        _Facet -> gen_server:call(erx_media_sup:drive(N), eject, infinity)
    end.

-doc """
Freezes the media service: first closes the domain's mount counter
(erx_media_volume:freeze_mounts/0), so no volume mounts afterwards under any drive
process, those Drives names or any started later; then finishes every mounted volume
of the drive processes Drives() answers once the counter is closed, all at once, so a drive
process started before the close is among them: `ok` once every finish answered `ok`, else the
first failure, `eio` for a drive process or a volume that has ended.
""".
-spec freeze(fun(() -> [pid()])) -> ok | {error, atom()}.
freeze(Drives) when is_function(Drives, 0) ->
    ok = erx_media_volume:freeze_mounts(),
    Answers = answers([{Drive, gen_server:send_request(Drive, freeze)} || Drive <- Drives()]),
    first_failure([case Answer of {answered, A} -> A; {ended, _Why} -> {error, eio} end || {_Drive, Answer} <- Answers]).

-doc """
Starts the drive process of drive N, linked to the caller, erx_media_sup. Find answers
the drive's facet as the registry holds it at the call, or `undefined`.
""".
-spec start_link(non_neg_integer(), fun(() -> pid() | undefined)) -> {ok, pid()}.
start_link(N, Find) when is_integer(N), N >= 0, is_function(Find, 0) ->
    gen_server:start_link(?MODULE, Find, []).

-doc """
The raw process of drive N's medium (erx_media_raw), started under the medium's
supervisor at the first ask: `{ok, Raw}`, or `{error, enoent}` while the drive holds no
medium whose sectors are served (none, ejected, or ended `idle failed`), and
`{error, erofs}` for a first ask after the media service's freeze, so no raw write is
taken that the machine's end would lose (erx_media_volume:frozen/0).
""".
-spec raw(non_neg_integer()) -> {ok, pid()} | {error, enoent | eio | erofs}.
raw(N) when is_integer(N), N >= 0 ->
    case erx:cap({drive, N}) of
        undefined -> {error, enoent};
        _Facet -> gen_server:call(erx_media_sup:drive(N), raw, infinity)
    end.

-doc """
The medium drive N holds now, as medium/1 answers it, asking nothing: what a drive's
`status` shows, so a discarded medium shows `idle failed` until a walk asks again.
`{error, no_medium}` while it holds none, `{error, no_drive}` as for medium/1.
""".
-spec shown(non_neg_integer()) -> {ok, medium()} | {error, no_medium | no_drive}.
shown(N) when is_integer(N), N >= 0 ->
    case erx:cap({drive, N}) of
        undefined -> {error, no_drive};
        _Facet -> gen_server:call(erx_media_sup:drive(N), shown, infinity)
    end.

-doc false.
init(Find) ->
    {ok, #{find => Find, medium => none, asks => []}}.

%% A writer that ended before it answered its finish, thrown by finished/3 and
%% finished_raw/3, discards the window at this one failure path, and the eject or
%% freeze that sent the finish answers `eio`.
-doc false.
handle_call(Request, _From, State) ->
    try called(Request, State)
    catch throw:{?MODULE, writer_ended, Why} -> {reply, {error, eio}, discarded(Why, State)}
    end.

%% The medium is none, a discarded one, {discarded, Why}, or one held (held/1).
called(medium, #{medium := none} = State) ->
    asked(State);
called(medium, #{medium := {discarded, _Why}, asks := Asks} = State) ->
    Window = ?ERX_MEDIA_RESTART_WINDOW_S * 1000,
    case erx_ladder:admit(Asks, erlang:monotonic_time(millisecond), ?ERX_MEDIA_RESTARTS, Window) of
        {admitted, Kept} -> asked(State#{asks := Kept});
        {refused, _Until} -> {reply, {error, eio}, State}
    end;
called(medium, #{medium := Held} = State) ->
    {reply, {ok, answer(Held)}, State};
called(shown, #{medium := none} = State) ->
    {reply, {error, no_medium}, State};
called(shown, #{medium := Medium} = State) ->
    {reply, {ok, answer(Medium)}, State};
called(raw, #{medium := #{sup := Sup} = Held} = State) when is_pid(Sup) ->
    case started_raw(Held) of
        {ok, Raw, Held1} -> {reply, {ok, Raw}, State#{medium := Held1}};
        {error, _} = Refused -> {reply, Refused, State}
    end;
called(raw, State) ->
    {reply, {error, enoent}, State};
called(eject, #{medium := #{sup := Sup} = Held} = State) when is_pid(Sup) ->
    {Answer, Finished} = finish(Held, eio),
    {reply, Answer, State#{medium := ended(Finished, ejected)}};
called(eject, State) ->
    {reply, {error, enxio}, State};
called(freeze, #{medium := #{sup := Sup} = Held} = State) when is_pid(Sup) ->
    {Answer, Finished} = finish(Held, erofs),
    {reply, Answer, State#{medium := Finished}};
called(freeze, State) ->
    {reply, ok, State};
called(_Other, State) ->
    {reply, {error, badarg}, State}.

-doc false.
handle_cast(_Other, State) ->
    {noreply, State}.

%% The raw process's take and hand-back, taken in the order it sent them. A take answers
%% what it took out of service, which the raw process holds whatever the answer; a
%% volume that ended before it answered its finish discards the window, as at
%% handle_call/3, and the raw process ends with it.
-doc false.
handle_info({raw_take, Raw, Open, Cover}, #{medium := #{raw := {Raw, _}} = Held} = State) ->
    try taken(Cover, Held) of
        {Took, Answer, Medium} -> Raw ! {raw_took, Open, Took, Answer}, {noreply, State#{medium := Medium}}
    catch throw:{?MODULE, writer_ended, Why} -> {noreply, discarded(Why, State)}
    end;
handle_info({raw_take, Raw, Open, _Cover}, State) ->
    Raw ! {raw_took, Open, [], {error, eio}},
    {noreply, State};
handle_info({raw_hand_back, Raw, Covers}, #{medium := #{raw := {Raw, _}} = Held} = State) ->
    {noreply, State#{medium := handed_back(Covers, Held)}};
%% A writer's end other than by its finish: the raw process's or a volume's.
handle_info({'DOWN', Monitor, process, _Raw, Why}, #{medium := #{raw := {_, Monitor}} = Held} = State) ->
    {noreply, State#{medium := discard(Held, {raw, cause(Why)})}};
handle_info({'DOWN', Monitor, process, Volume, Why}, #{medium := #{writers := Writers} = Held} = State)
  when map_get(Volume, Writers) =:= Monitor ->
    {noreply, State#{medium := discard(Held, {volume, number(Volume, Held), cause(Why)})}};
%% The proxy's end is the medium's, and its supervisor's.
handle_info({'DOWN', Monitor, process, _Proxy, _Reason}, #{medium := #{monitor := Monitor} = Held} = State) ->
    _ = ended(Held, ejected),
    {noreply, State#{medium := none}};
handle_info(_Other, State) ->
    {noreply, State}.

%% The facet asked for a window: the medium it answers, held, or none.
asked(#{find := Find} = State) ->
    case ask(Find()) of
        {ok, Proxy} ->
            Medium = held(Proxy),
            {reply, {ok, answer(Medium)}, State#{medium := Medium}};
        no_medium ->
            {reply, {error, no_medium}, State#{medium := none}}
    end.

%% The medium behind Proxy as the drive process holds it: the proxy monitored, its
%% table read, every volume the reader started monitored as a writer, and the
%% supervisor of its volumes, kept for a table refused, whose raw sectors are still
%% served. A reading that failed discards the window, since a volume the reader started
%% may already have written at its mount. No raw process runs yet and nothing is taken.
held(Proxy) ->
    Monitor = monitor(process, Proxy),
    {ok, Sup} = erx_media_medium:start_link(),
    Table = erx_media_medium:read(Sup, Proxy),
    Held = #{proxy => Proxy, table => Table, monitor => Monitor, sup => Sup, raw => none, taken => [], writers => #{}},
    case Table of
        {failed, Why} -> discard(Held, cause(Why));
        _Read -> Held#{writers := maps:from_list([{Pid, monitor(process, Pid)} || {_N, _V, Pid} <- volumes(Held)])}
    end.

%% A failure's cause as a drive's status shows it: a window's errno with what it answered
%% (its capacity, a sector or the raw process's flush), or else the reason's leading atom,
%% so no byte of the medium or of a client's write reaches a listing.
cause({info, {error, Errno}}) when is_atom(Errno) -> {info, {error, Errno}};
cause({read, Lba, {error, Errno}}) when is_integer(Lba), is_atom(Errno) -> {read, Lba, {error, Errno}};
cause({flush, Errno}) when is_atom(Errno) -> {flush, Errno};
cause({shutdown, {failed, Why}}) -> {failed, erx_report:reason_name(Why)};
cause({window_timeout, Kind}) when is_atom(Kind) -> {window_timeout, Kind};
cause(Why) -> erx_report:reason_name(Why).

%% The medium as a walk sees it: the whole medium taken shows as the table raw, with no
%% volume; a volume taken shows raw in its process's place; and the raw files a walk of
%% /media/raw finds. A discarded medium is `idle failed` with no proxy and no raw file.
answer({discarded, Why}) ->
    #{proxy => none, table => {failed, Why}, raw => []};
answer(#{taken := Taken} = Held) ->
    #{proxy := Proxy, table := Table} = Held,
    #{proxy => Proxy, table => shown(Table, Taken), raw => raw_files(Held)}.

%% The raw files of the held medium: none once its sectors are no longer served
%% (ejected), `data` alone while the raw process holds the whole medium, and otherwise
%% `data` and each of raw_volumes/1, a table refused included.
raw_files(#{sup := Sup}) when not is_pid(Sup) ->
    [];
raw_files(#{taken := Taken} = Held) ->
    case lists:member(medium, Taken) of
        true -> [data];
        false -> [data | [N || #{number := N} <- raw_volumes(Held)]]
    end.

%% The volumes the raw process serves: every entry the table lists but an extended one,
%% served or not; none for a table refused.
raw_volumes(#{table := {_Scheme, Listed, _Unserved}}) ->
    [V || {V, P} <- Listed, P =/= extended];
raw_volumes(#{}) ->
    [].

shown(_Table, [medium | _]) ->
    raw;
shown({Scheme, Volumes, Unserved}, Taken) ->
    {Scheme, [{V, case lists:member({volume, N}, Taken) of true -> raw; false -> P end}
              || {#{number := N} = V, P} <- Volumes], Unserved};
shown(Table, _Taken) ->
    Table.

%% The served volumes of the held medium by number, each with its process.
volumes(#{table := {_Scheme, Volumes, _Unserved}}) ->
    [{N, Volume, Pid} || {#{number := N} = Volume, Pid} <- Volumes, is_pid(Pid)];
volumes(#{}) ->
    [].

%% The raw process, started now if none runs and the media service has not frozen,
%% serving raw_volumes/1. One that ran at the freeze was finished with erofs by it, since
%% this process takes the freeze only after the ask that started it.
started_raw(#{raw := {Raw, _}} = Held) ->
    {ok, Raw, Held};
started_raw(#{} = Held) ->
    case erx_media_volume:frozen() of
        true -> {error, erofs};
        false -> new_raw(Held)
    end.

new_raw(#{sup := Sup, proxy := Proxy} = Held) ->
    Spec = #{id => raw, start => {erx_media_raw, start_link, [self(), Proxy, raw_volumes(Held)]}, restart => temporary},
    case supervisor:start_child(Sup, Spec) of
        {ok, Raw} -> {ok, Raw, Held#{raw := {Raw, monitor(process, Raw)}}};
        {error, _Why} -> {error, eio}
    end.

%% What a take of Cover finishes: volume N, or every volume, less what the raw process
%% already holds. Each volume finished is taken, a failed finish included; one that ended
%% before it answered is thrown (finished/3).
taken(Cover, #{taken := Taken} = Held) ->
    Finished = [{N, Pid} || {N, _Volume, Pid} <- volumes(Held), not lists:member({volume, N}, Taken),
                            Cover =:= medium orelse Cover =:= {volume, N}],
    {Answer, Held1} = finished([Pid || {_N, Pid} <- Finished], finish, Held),
    Took = [{volume, N} || {N, _Pid} <- Finished] ++ [medium || Cover =:= medium],
    [logger:notice("erx_media: ~s taken out of service for raw access", [taken_name(Cover)]) || Took =/= []],
    {Took, Answer, Held1#{taken := lists:usort(Taken ++ Took)}}.

taken_name(medium) -> "the medium";
taken_name({volume, N}) -> io_lib:format("volume s~b", [N]).

%% Covers handed back, the raw process's own answer for what it held: the whole medium
%% mounts afresh over the same proxy, its table read again, every writer having
%% answered; a volume starts a new process under the medium's supervisor, monitored.
handed_back(Covers, #{proxy := Proxy, monitor := Monitor, raw := {_Raw, RawMonitor}} = Held) ->
    case lists:member(medium, Covers) of
        true ->
            demonitor(RawMonitor, [flush]),
            _ = ended(Held#{raw := none}, ejected),
            demonitor(Monitor, [flush]),
            held(Proxy);
        false ->
            lists:foldl(fun volume_returned/2, Held, Covers)
    end.

volume_returned({volume, N}, #{sup := Sup, proxy := Proxy, table := {Scheme, Volumes, Unserved}, taken := Taken,
                               writers := Writers} = Held) ->
    [Volume] = [V || {#{number := Number} = V, _P} <- Volumes, Number =:= N],
    {ok, Pid} = erx_media_medium:restart_volume(Sup, Proxy, Volume),
    Returned = [case Number of N -> {V, Pid}; _ -> {V, P} end || {#{number := Number} = V, P} <- Volumes],
    Held#{table := {Scheme, Returned, Unserved}, taken := lists:delete({volume, N}, Taken),
          writers := Writers#{Pid => monitor(process, Pid)}}.

%% Every volume not taken sent its finish at once, then the raw process, if it runs, its
%% own, naming the errno its later requests answer: the first failure of
%% their answers, or ok, and the medium with each answering writer's monitor dropped.
%% A writer that ended before it answered is thrown (finished/3, finished_raw/3).
finish(#{raw := Raw, taken := Taken} = Held, Errno) ->
    Volumes = [Pid || {N, _V, Pid} <- volumes(Held), not lists:member({volume, N}, Taken)],
    {VolumesAnswer, Held1} = finished(Volumes, finish, Held),
    case Raw of
        {RawPid, RawMonitor} ->
            RawAnswer = finished_raw(RawPid, RawMonitor, {finish, Errno}),
            {first_failure([VolumesAnswer, RawAnswer]), Held1#{raw := none}};
        none -> {VolumesAnswer, Held1}
    end.

%% Pids, volumes of Held, each sent Request at once: the first failure of their answers,
%% or ok, and Held with each answering volume's monitor dropped. The first that ended
%% before it answered is thrown, `{?MODULE, writer_ended, Why}`, for the one failure
%% path of handle_call/3 and of a take.
finished(Pids, Request, Held) ->
    Answers = answers([{Pid, gen_server:send_request(Pid, Request)} || Pid <- Pids]),
    case [{Pid, Why} || {Pid, {ended, Why}} <- Answers] of
        [] -> {first_failure([Answer || {_Pid, {answered, Answer}} <- Answers]), dropped(Pids, Held)};
        [{Pid, Why} | _] -> throw({?MODULE, writer_ended, {volume, number(Pid, Held), cause(Why)}})
    end.

%% The raw process's answer to Request, its monitor dropped; its end before it answered
%% is thrown as for a volume.
finished_raw(Raw, Monitor, Request) ->
    case answers([{Raw, gen_server:send_request(Raw, Request)}]) of
        [{Raw, {answered, Answer}}] -> demonitor(Monitor, [flush]), Answer;
        [{Raw, {ended, Why}}] -> throw({?MODULE, writer_ended, {raw, cause(Why)}})
    end.

%% Each request's answer: {answered, Answer}, or {ended, Why} for a process that ended
%% before it answered, which is no answer of its own.
answers(Requests) ->
    [{Pid, case gen_server:receive_response(Request, infinity) of
               {reply, Answer} -> {answered, Answer};
               {error, {Why, _Server}} -> {ended, Why}
           end} || {Pid, Request} <- Requests].

first_failure(Answers) ->
    case [Failed || {error, _} = Failed <- Answers] of
        [] -> ok;
        [First | _] -> First
    end.

%% Held with the monitors of the volumes Pids dropped, each flushed: each answered.
dropped(Pids, #{writers := Writers} = Held) ->
    [demonitor(Monitor, [flush]) || Monitor <- maps:values(maps:with(Pids, Writers))],
    Held#{writers := maps:without(Pids, Writers)}.

%% The number of the volume whose process is Pid.
number(Pid, Held) ->
    hd([N || {N, _V, P} <- volumes(Held), P =:= Pid]).

%% The medium's supervisor stopped in order, each volume not yet finished finishing at
%% its `shutdown`, and the medium held idle with Table until its proxy ends. Called
%% once every writer has answered (an eject, a hand-back of the medium) or at the
%% window's own end, when nothing is left to keep.
ended(#{sup := Sup} = Held, Table) ->
    unwatched(Held),
    stop(Sup),
    Held#{table := Table, sup := none, raw := none, taken := [], writers := #{}}.

%% Discards the window: the medium's supervisor killed, so its volumes, raw process and
%% reader end with their unflushed changes lost; a volume traps exits, so a message
%% queued before its end may still write through the old proxy, which the grant orders
%% before the next window's first request or refuses; every monitor
%% dropped, the proxy's included, and the proxy forgotten, so nothing sends on it
%% again. Why is what ended and why, as status shows it.
discard(#{sup := Sup, monitor := Monitor} = Held, Why) ->
    unwatched(Held),
    demonitor(Monitor, [flush]),
    killed(Sup),
    logger:warning("erx_media: medium discarded: ~0p", [Why]),
    {discarded, Why}.

%% State with its held medium discarded for Why.
discarded(Why, #{medium := Held} = State) ->
    State#{medium := discard(Held, Why)}.

%% Every writer's monitor dropped, flushed, so that the ends that follow are not taken
%% as failures.
unwatched(#{raw := Raw, writers := Writers}) ->
    [demonitor(Monitor, [flush]) || {_Pid, Monitor} <- [Raw || Raw =/= none]],
    [demonitor(Monitor, [flush]) || Monitor <- maps:values(Writers)],
    ok.

%% Stops the medium's supervisor Sup, which ends its volumes, unlinked first so that its
%% end is not the drive process's; an idle medium has none.
stop(none) ->
    ok;
stop(Sup) ->
    unlink(Sup),
    ok = proc_lib:stop(Sup, shutdown, infinity).

%% Kills the medium's supervisor Sup, unlinked first. Its children are linked to it and
%% see its end as `killed`, never as the `shutdown` at which a volume finishes.
killed(Sup) ->
    unlink(Sup),
    exit(Sup, kill),
    ok.

%% The facet's answer to `window`: a proxy, or no medium. A late answer after the
%% timeout goes to an alias that has ended, which delivers nothing.
ask(Facet) when is_pid(Facet) ->
    try gen_server:call(Facet, window, ?ASK_TIMEOUT) of
        {ok, Proxy} when is_pid(Proxy) -> {ok, Proxy};
        _Other -> no_medium
    catch
        exit:_Reason -> no_medium
    end;
ask(undefined) ->
    no_medium.
