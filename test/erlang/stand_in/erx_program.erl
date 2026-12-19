%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_program).
-moduledoc """
A stand-in for the program driver's module in erx_prog_handler's tests:
each call goes to erx_prog_handler_fakes, which reports it to the test
and answers what the test set.
""".

-export([start/1, send/2, install/2, stop/3, slots/1, data_read/3, data_write/3, replace_table/2,
         file_label/1, place/1, set_cwd/2]).

start(Spec) -> erx_prog_handler_fakes:start(Spec).
send(Port, Frame) -> erx_prog_handler_fakes:send(Port, Frame).
install(Port, Hand) -> erx_prog_handler_fakes:install(Port, Hand).
stop(Port, Anchor, Status) -> erx_prog_handler_fakes:stop(Port, Anchor, Status).
replace_table(Port, Table) -> erx_prog_handler_fakes:replace_table(Port, Table).
slots(Spec) -> maps:get(slots, Spec, 4).
data_read(_Port, _Slot, _Count) -> {error, enosys}.
data_write(_Port, _Slot, _Bytes) -> ok.
%% Every stand-in program's image has the one label 9 in the session's file core.
file_label(_Port) -> {ok, 9}.
%% Every stand-in program works in /, which a chdir leaves as the core would keep it.
place(_Port) -> {ok, []}.
set_cwd(_Port, _Place) -> ok.
