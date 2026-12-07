%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(prim_tty_wrap_tests).
-moduledoc """
EUnit cases of the tree's prim_tty:handle_request/2 for an edit line that ends exactly at
the terminal's last column. A key that fills the last column leaves the cursor at the start
of the next row (the xn fix writes a space and a backspace), so the Enter that follows in a
request of its own must not write a line feed as well. Stock writes `"\r\n"` there, one row
too far, and group's redraw of the evaluated line then climbs one row short and leaves the
line shown twice, an upstream bug (edit 85 of docs/design-runtime.md). Whatever the
requests' boundaries, the screen must be the same. The cases run against the tree's
prim_tty (test/host/prim_tty_test.rb loads it over the kernel's); against stock's the
line typed key by key, and the line with its Enter sent apart, fail.
""".

-include_lib("eunit/include/eunit.hrl").

-define(COLUMNS, 80).
-define(PROMPT, "1> ").

%% A line of Rows whole rows with the prompt, typed three ways, then evaluated: the screen
%% shows the line once, the result below it and the next prompt below that.
a_line_filling_its_last_column_shows_once_test_() ->
    [{lists:flatten(io_lib:format("~B row(s), ~s", [Rows, Delivery])),
      fun() ->
              Line = line(Rows),
              ?assertEqual(rows(?PROMPT ++ Line) ++ ["66", "2>"],
                           screen(requests(Line, Delivery)))
      end}
     || Rows <- [1, 2], Delivery <- [whole, keys, enter_apart]].

%% Output that starts with a newline, written while such a line is being edited, keeps its
%% blank row: the rule applies to an Enter, not to a newline prim_tty writes for putc.
output_above_a_full_row_keeps_its_blank_row_test() ->
    Line = line(1),
    Typed = [new_prompt, {insert, <<?PROMPT>>} | [{insert, <<C>>} || C <- Line]],
    ?assertEqual(["", "hello", ?PROMPT ++ Line, ""],
                 screen(Typed ++ [{putc, <<"\nhello\n">>}])).

%% An insert that carries more after the Enter, here a second Enter and a key, puts it where
%% the first one left the cursor, one blank row and then the key, and leaves prim_tty's
%% buffers as the same text inserted whole does, so a redraw of them shows what it shows
%% for that text (stock's redraw keeps no blank row of an edit, whatever the boundaries).
a_second_enter_after_a_full_row_makes_one_blank_row_test() ->
    Line = line(1),
    Keys = [new_prompt, {insert, <<?PROMPT>>} | [{insert, <<C>>} || C <- Line]] ++
        [{insert, <<"\n\nx">>}],
    Whole = [new_prompt, {insert, list_to_binary(?PROMPT ++ Line ++ "\n\nx")}],
    ?assertEqual([?PROMPT ++ Line, "", "x"], screen(Keys)),
    ?assertEqual(screen(Whole ++ [redraw_prompt]), screen(Keys ++ [redraw_prompt])).

%% An Enter on a line of no columns, at a row's start but not at the end of a full row, still
%% moves to the next row.
an_enter_on_an_empty_line_moves_to_the_next_row_test() ->
    ?assertEqual(["", "x", ""],
                 screen([new_prompt, {insert, <<"\n">>}, new_prompt, {putc, <<"x\n">>}])).

%% The expression typed, ending at the last column of its Rows-th row with its full stop.
line(Rows) ->
    Width = Rows * ?COLUMNS - length(?PROMPT),
    Line = "length(\"" ++ lists:duplicate(Width - 11, $a) ++ "\").",
    Width = length(Line),
    Line.

%% The requests group sends for Line, delivered whole, key by key, or with its Enter apart;
%% then for the evaluated line and a result, "66" standing in for what it evaluates to.
requests(Line, Delivery) ->
    Typing = case Delivery of
                 whole -> [{insert, list_to_binary(Line ++ "\n")}];
                 keys -> [{insert, <<C>>} || C <- Line ++ "\n"];
                 enter_apart -> [{insert, list_to_binary(Line)}, {insert, <<"\n">>}]
             end,
    [new_prompt, {insert, <<?PROMPT>>}] ++ Typing ++
        [{redraw_prompt, ?PROMPT, "   ", {[], {lists:reverse(Line ++ "\n"), []}, []}},
         new_prompt, {putc, <<"66\n">>}, {insert, <<"2> ">>}].

%% Text in rows of ?COLUMNS, as a terminal wraps it.
rows(Text) when length(Text) =< ?COLUMNS -> [Text];
rows(Text) ->
    {Row, Rest} = lists:split(?COLUMNS, Text),
    [Row | rows(Rest)].

%% The rows a terminal of ?COLUMNS shows, right-trimmed, once a terminal-less prim_tty's
%% output for Requests is written to it.
screen(Requests) ->
    State0 = prim_tty:init_ssh(#{}, {?COLUMNS, 24}, unicode),
    {Output, _} = lists:foldl(fun(Request, {Acc, State}) ->
                                      {Bytes, Next} = prim_tty:handle_request(State, Request),
                                      {[Acc, Bytes], Next}
                              end, {[], State0}, Requests),
    show(term(binary_to_list(iolist_to_binary(Output)), #{}, {0, 0, false})).

%% A VT100 with the xn quirk, enough of one for what prim_tty writes: a character written
%% in the last column leaves the cursor there with a wrap pending, which the next character
%% takes. Cells maps {Row, Column} to a character; the cursor is {Row, Column, Pending}.
term([], Cells, Cursor) -> {Cells, Cursor};
term([$\e, $[ | Rest], Cells, Cursor) ->
    {Digits, [Final | Rest1]} = lists:splitwith(fun(C) -> C >= $0 andalso C =< $9 end, Rest),
    N = case Digits of [] -> 1; _ -> list_to_integer(Digits) end,
    {Cells1, Cursor1} = control(Final, N, Cells, Cursor),
    term(Rest1, Cells1, Cursor1);
term([$\r | Rest], Cells, {Row, _, _}) -> term(Rest, Cells, {Row, 0, false});
term([$\n | Rest], Cells, {Row, Column, _}) -> term(Rest, Cells, {Row + 1, Column, false});
term([$\b | Rest], Cells, {Row, Column, _}) -> term(Rest, Cells, {Row, max(Column - 1, 0), false});
term([Char | Rest], Cells, {Row, _, true}) -> term([Char | Rest], Cells, {Row + 1, 0, false});
term([Char | Rest], Cells, {Row, Column, false}) ->
    Cursor = case Column + 1 of
                 ?COLUMNS -> {Row, Column, true};
                 Next -> {Row, Next, false}
             end,
    term(Rest, Cells#{{Row, Column} => Char}, Cursor).

control($A, N, Cells, {Row, Column, _}) -> {Cells, {max(Row - N, 0), Column, false}};
control($B, N, Cells, {Row, Column, _}) -> {Cells, {Row + N, Column, false}};
control($C, N, Cells, {Row, Column, _}) -> {Cells, {Row, min(Column + N, ?COLUMNS - 1), false}};
control($D, N, Cells, {Row, Column, _}) -> {Cells, {Row, max(Column - N, 0), false}};
control($J, _, Cells, {Row, Column, _} = Cursor) ->
    {maps:filter(fun({R, C}, _) -> R < Row orelse (R =:= Row andalso C < Column) end, Cells),
     Cursor};
control($K, _, Cells, {Row, Column, _} = Cursor) ->
    {maps:filter(fun({R, C}, _) -> R =/= Row orelse C < Column end, Cells), Cursor};
control(_, _, Cells, Cursor) -> {Cells, Cursor}.

%% Each row from the first to the cursor's, right-trimmed.
show({Cells, {CursorRow, _, _}}) ->
    [string:trim([maps:get({Row, Column}, Cells, $\s) || Column <- lists:seq(0, ?COLUMNS - 1)],
                 trailing)
     || Row <- lists:seq(0, CursorRow)].
