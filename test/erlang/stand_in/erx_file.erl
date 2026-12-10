%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_file).
-moduledoc """
A stand-in for the file core's NIF module in erx_prog_handler's tests: reply/2
goes to erx_prog_handler_fakes, which reports it to the test.
""".

-export([reply/2]).

reply(Tag, Answer) -> erx_prog_handler_fakes:reply(Tag, Answer).
