%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_ladder).
-moduledoc """
How every stack counts and paces its recovery (docs/design-recovery.md, "One
implementation of climbing"), as three pure values a core holds in its state and
acts on itself; nothing here keeps a timer or reads the clock.

* **The ladder** decides which rung a failure takes. Its position is one count of
  consecutive failures: each failure adds one, and the count selects the rung, each step
  the ladder lists absorbing as many failures as it gives that step, in ladder order;
  past the last, `driver_restart`. Only a client's operation that completed clears it (`succeeded/1`);
  a rung's own commands never do.
* **The window rule** (`admit/4`) decides when a rung or a restart may run: while fewer
  than Max fell in the last Window, over a history that no success clears.
* **The pause** paces a wait on a peer or a grant that is absent: it doubles from its
  first wait to its cap and stays there, and starts again from the first at `reset_pause/1`.

The ladder's count, the window's history and the pause are separate values, and
nothing that resets one touches another.
""".

-export([new/1, failed/1, succeeded/1, rung/1]).
-export([admit/4]).
-export([pause/2, take_pause/1, reset_pause/1]).

-export_type([ladder/0, step/0, rung/0, pause/0]).

-doc "A rung a ladder lists: one the driver process runs in its own core. ?ORDER lists them in ladder order.".
-type step() :: cancel | protocol_reset | device_reset | controller_reset.

-doc "What a failure leads to: a step of the ladder, or past its last, the driver's restart.".
-type rung() :: step() | driver_restart.

-record(ladder, {
    steps :: [{step(), pos_integer()}],   % each step with the consecutive failures it absorbs
    count = 0 :: non_neg_integer()        % consecutive failures since the last success
}).

-doc "A ladder and its position.".
-opaque ladder() :: #ladder{}.

-record(pause, {
    first :: pos_integer(),   % the first wait, ms
    cap :: pos_integer(),     % the longest wait, ms
    next :: pos_integer()     % the wait take_pause/1 answers next, ms
}).

-doc "A wait on an absent peer, doubling from its first to its cap.".
-opaque pause() :: #pause{}.

-define(ORDER, [cancel, protocol_reset, device_reset, controller_reset]).

%% --- The ladder --------------------------------------------------------------------

-doc """
A ladder of Steps, each a step with the number of consecutive failures it absorbs, in
ladder order and none twice, such as an SD card's
`[{cancel, 1}, {device_reset, 2}, {controller_reset, 1}]`. Any other list is `badarg`.
""".
-spec new([{step(), pos_integer()}]) -> ladder().
new(Steps) ->
    case is_list(Steps) andalso lists:all(fun known/1, Steps) andalso in_order(Steps) of
        true -> #ladder{steps = Steps};
        false -> error({badarg, Steps})
    end.

%% A step a ladder may list, with the positive count of failures it absorbs.
known({Step, Absorbs}) -> lists:member(Step, ?ORDER) andalso is_integer(Absorbs) andalso Absorbs > 0;
known(_) -> false.

%% Each step at most once, in ladder order.
in_order(Steps) ->
    [Step || {Step, _} <- Steps] =:= [Step || Step <- ?ORDER, lists:keymember(Step, 1, Steps)].

-doc "A failure: the rung it takes, and the ladder one failure higher.".
-spec failed(ladder()) -> {rung(), ladder()}.
failed(#ladder{steps = Steps, count = Count} = Ladder) ->
    {select(Steps, Count + 1), Ladder#ladder{count = Count + 1}}.

-doc "A client's operation completed on the device: the count returns to zero.".
-spec succeeded(ladder()) -> ladder().
succeeded(#ladder{} = Ladder) -> Ladder#ladder{count = 0}.

-doc "The rung the last failure took, or `none` since the last success.".
-spec rung(ladder()) -> rung() | none.
rung(#ladder{count = 0}) -> none;
rung(#ladder{steps = Steps, count = Count}) -> select(Steps, Count).

%% The rung the Count-th consecutive failure takes.
select([{Step, Absorbs} | _], Count) when Count =< Absorbs -> Step;
select([{_, Absorbs} | Rest], Count) -> select(Rest, Count - Absorbs);
select([], _Count) -> driver_restart.

%% --- The window rule ---------------------------------------------------------------

-doc """
An event at Now, admitted when fewer than Max of Times, the earlier events' times oldest
first, fell in the last Window ms: `{admitted, Kept}`, Kept those of Times and Now, so it
never holds more than Max however often the event recurs. Otherwise `{refused, At}`, At
the time the oldest of them leaves the window, when the event is admitted.
""".
-spec admit([integer()], integer(), pos_integer(), pos_integer()) -> {admitted, [integer()]} | {refused, integer()}.
admit(Times, Now, Max, Window) ->
    Recent = [T || T <- Times, Now - T < Window],
    case length(Recent) < Max of
        true -> {admitted, Recent ++ [Now]};
        false -> {refused, hd(Recent) + Window}
    end.

%% --- The pause ---------------------------------------------------------------------

-doc "A pause whose first wait is First ms and whose longest is Cap ms; First above Cap is `badarg`.".
-spec pause(pos_integer(), pos_integer()) -> pause().
pause(First, Cap) when is_integer(First), is_integer(Cap), 0 < First, First =< Cap ->
    #pause{first = First, cap = Cap, next = First};
pause(First, Cap) ->
    error({badarg, {First, Cap}}).

-doc "The wait to take now, in ms, and the pause after it, its wait doubled up to the cap.".
-spec take_pause(pause()) -> {pos_integer(), pause()}.
take_pause(#pause{cap = Cap, next = Next} = Pause) ->
    {Next, Pause#pause{next = min(2 * Next, Cap)}}.

-doc "The pause started again from its first wait: the peer answered or a grant came.".
-spec reset_pause(pause()) -> pause().
reset_pause(#pause{first = First} = Pause) -> Pause#pause{next = First}.
