# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ChokepointRules
    # Only the chip process and its cores name a chip register, command or event
    # number: every name of abi/formats/bwfm.txt is under its prefix bwfm, which
    # the ABI generator holds, so its macros are ?ERX_BWFM_* (an enum's guard
    # ?ERX_IS_BWFM_*) and its layouts' and enums' atoms bwfm_*, and nothing above the
    # seam to the station can come to depend on the one chip (docs/design-wifi.md, "The seam to the station"). Strings are kept,
    # since a string can become a layout's atom.
    declare_group(
      rules: [
        Chokepoints::ErlangForbidden.new(
          name: 'bwfm-names-in-the-chip',
          rule: 'only erx_bwfm and its cores name a register, command or event of abi/formats/bwfm.txt',
          design: 'docs/design-wifi.md#the-seam-to-the-station',
          # The generated header and layout codecs that carry the names.
          sites: %w[erlang/apps/erx_wifi/src/erx_bwfm.erl erlang/apps/erx_wifi/src/erx_bwfm_*.erl
                    erlang/apps/erx/include/generated/erx_abi.hrl erlang/apps/erx/src/generated/erx_abi_layout.erl
                    erlang/apps/erx/src/generated/erx_abi_packed.erl
                    erlang/apps/erx/src/generated/erx_abi_enums.erl],
          pattern: /\?'?ERX_(?:IS_)?BWFM_\w+|\bbwfm_\w+/,
          seed: { 'erlang/apps/erx_wifi/src/erx_wifi_sup.erl' => "-define(LOW, ?ERX_BWFM_F1_WINDOW_LOW).\n",
                  'erlang/apps/erx_wifi/src/erx_wifi_mlme.erl' => "-type record() :: erx_abi_layout:bwfm_bss_info().\n",
                  'erlang/apps/erx_net/src/seeded.erl' => "f(B) -> erx_abi_layout:decode(bwfm_sdpcm_sw, B).\n",
                  'erlang/apps/erx/src/seeded.erl' => "f() -> ?'ERX_BWFM_CHIP_BASE'.\n",
                  'erlang/apps/erx_wifi/src/erx_wifi_sta.erl' => "f(S) when ?ERX_IS_BWFM_EVENT_STATUS(S) -> S.\n" }
        )
      ]
    )
  end
end
