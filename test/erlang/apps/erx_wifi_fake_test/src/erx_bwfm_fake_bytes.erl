%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_fake_bytes).
-moduledoc """
Test only: the chip's structures as the fake chip (erx_bwfm_fake), its air
(erx_wifi_air) and the driver's tests build them, byte by byte from OpenBSD's
bwfmreg.h, never through the generated codecs the driver uses, so a layout the
codecs got wrong fails the tests instead of agreeing with them:

* the enumeration ROM's descriptors (bwfmreg.h:120-163), a component's two words
  and an address descriptor;
* a BSS record of an escan result (bwfmreg.h:347-376), version 109.

They live here, in the test application the `virt` test image boots, so the fake
chip and the air hold no call into an EUnit module.
""".

-export([component/4, address/2, bss/1]).

-doc """
A component's two descriptors: the id in bits 19:8 of the first, the masters, the
slaves (the wrappers) and the revision in the second.
""".
-spec component(non_neg_integer(), non_neg_integer(), non_neg_integer(), non_neg_integer()) -> binary().
component(Id, Masters, Slaves, Revision) ->
    <<(16#4BF00001 bor (Id bsl 8)):32/little,
      (1 bor (Masters bsl 14) bor (Slaves bsl 19) bor (Revision bsl 24)):32/little>>.

-doc "An address descriptor of a kind (0 slave, 2 slave wrapper, 3 master wrapper), 4 KiB.".
-spec address(non_neg_integer(), 0..3) -> binary().
address(Base, Kind) -> <<(Base bor (Kind bsl 6) bor 5):32/little>>.

-doc """
A BSS record of Fields: `bssid`, `capability`, `ssid`, `chanspec`, `rssi` and
`elements` given, `version` (109), `beacon` (100), `rates`, `noise` (-92) and
`tail` (none) at a well-formed value unless given. The length, the SSID's length,
the rate count and the elements' range follow from the bytes unless Fields states
them (`length`, `ssid_len`, `nrates`, `ie_offset`, `ie_length`).
""".
-spec bss(map()) -> binary().
bss(Given) ->
    Fields = maps:merge(#{version => 109, beacon => 100, rates => <<16#82, 16#84, 16#8b, 16#96>>,
                          noise => -92, tail => <<>>}, Given),
    #{version := Version, bssid := Bssid, beacon := Beacon, capability := Capability, ssid := Ssid,
      rates := Rates, chanspec := Chanspec, rssi := Rssi, noise := Noise, elements := Elements,
      tail := Tail} = Fields,
    Length = maps:get(length, Fields, 128 + byte_size(Elements) + byte_size(Tail)),
    SsidLen = maps:get(ssid_len, Fields, byte_size(Ssid)),
    Nrates = maps:get(nrates, Fields, byte_size(Rates)),
    IeOffset = maps:get(ie_offset, Fields, 128),
    IeLength = maps:get(ie_length, Fields, byte_size(Elements)),
    <<Version:32/little, Length:32/little, Bssid/binary, Beacon:16/little, Capability:16/little,
      SsidLen, (pad(Ssid, 32))/binary, 0, Nrates:32/little, (pad(Rates, 16))/binary,
      Chanspec:16/little, 0:16, 3, 0, Rssi:16/little-signed, Noise:8/signed, 0, 0:16, 0:32,
      0, 0:24, 0:32, 0, 0:24, 0:128, IeOffset:16/little, 0:16, IeLength:32/little, 0:16, 0:16,
      Elements/binary, Tail/binary>>.

pad(Bytes, Size) -> <<Bytes/binary, 0:((Size - byte_size(Bytes)) * 8)>>.
