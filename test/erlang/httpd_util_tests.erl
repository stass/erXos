%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(httpd_util_tests).
-moduledoc """
inets' `httpd_util:rfc1123_date/0` formats the date once a second in each process and
reuses it (otp/lib/inets/src/http_server/httpd_util.erl). Its text is stock's for the
same second: the expected strings are what stock OTP 29.1.2's `httpd_util:rfc1123_date/1`
prints for those seconds under `TZ=UTC`. `rfc1123_date_at/1`, exported under `TEST`, is
`rfc1123_date/0` at a given second.
""".

-include_lib("eunit/include/eunit.hrl").

%% {Second, stock's text for it}.
-define(STOCK, [{0, "Thu, 01 Jan 1970 00:00:00 GMT"},
                {951782399, "Mon, 28 Feb 2000 23:59:59 GMT"},
                {951782400, "Tue, 29 Feb 2000 00:00:00 GMT"},
                {1784116799, "Wed, 15 Jul 2026 11:59:59 GMT"},
                {1784116800, "Wed, 15 Jul 2026 12:00:00 GMT"},
                {253402300799, "Fri, 31 Dec 9999 23:59:59 GMT"}]).

each_second_is_stocks_text_test() ->
    [?assertEqual(Text, httpd_util:rfc1123_date_at(Second))
     || {Second, Text} <- ?STOCK].

the_text_changes_at_the_second_boundary_test() ->
    ?assertEqual("Wed, 15 Jul 2026 11:59:59 GMT", httpd_util:rfc1123_date_at(1784116799)),
    ?assertEqual("Wed, 15 Jul 2026 11:59:59 GMT", httpd_util:rfc1123_date_at(1784116799)),
    ?assertEqual("Wed, 15 Jul 2026 12:00:00 GMT", httpd_util:rfc1123_date_at(1784116800)),
    ?assertEqual("Wed, 15 Jul 2026 11:59:59 GMT", httpd_util:rfc1123_date_at(1784116799)).

%% rfc1123_date/0 reads the clock stock's reads: its text is stock's formula on
%% calendar:universal_time/0, read in the same second on either side of it. A try
%% that straddles a second boundary is retried; a clock that differs keeps failing.
now_is_stocks_text_test() ->
    ?assertEqual(ok, same_second_as_stock(10)).

same_second_as_stock(Tries) ->
    Before = stock_now(),
    Date = httpd_util:rfc1123_date(),
    After = stock_now(),
    if
        Date =:= Before, Before =:= After -> ok;
        Tries =:= 1 -> {differs, Before, Date, After};
        true -> same_second_as_stock(Tries - 1)
    end.

%% Stock OTP 29.1.2's rfc1123_date/0.
stock_now() ->
    {{YYYY, MM, DD}, {Hour, Min, Sec}} = calendar:universal_time(),
    DayNumber = calendar:day_of_the_week({YYYY, MM, DD}),
    lists:flatten(io_lib:format("~s, ~2.2.0w ~3.s ~4.4.0w ~2.2.0w:~2.2.0w:~2.2.0w GMT",
                                [httpd_util:day(DayNumber), DD, httpd_util:month(MM), YYYY,
                                 Hour, Min, Sec])).

