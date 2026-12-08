%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_whoami).
-moduledoc """
`whoami`: writes the name of the session's principal. It is `id -un`
(erx_cmd_id), as FreeBSD's is (usr.bin/id/whoami.1), and takes no
operand (docs/design-authority-ux.md, "Identity").
""".

-behaviour(erx_cmd).
-erx_command(whoami).
-erx_usage("whoami").

-export([run/2]).

run([], Ctx) -> erx_cmd_id:run([<<"-un">>], Ctx);
run(_Args, _Ctx) -> {error, usage}.
