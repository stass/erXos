%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_mlme).
-moduledoc """
The records of the seam between the station and the chip process (docs/design-wifi.md,
"The seam to the station"): the station's requests and the chip process's
indications, in 802.11's terms, so nothing above the seam names the firmware (WF15).
This module holds the types of the radio's start, the scan and the credit, and the
names of a BSS; erx_bwfm_mlme translates them to and from the firmware's calls. The
join's records are erx_wifi_join's event type until they move here.

The radio starts with `{start, Country}`, answered by `started` or
`{start_refused, Status}`; a scan with `{scan, Ref, Spec}`, answered by
`{scan_result, Ref, Bss}` for each BSS the firmware reports, possibly none, and one
`{scan_end, Ref, End}`. `{credit, N}` returns N units of the credit the station
grants for the indications the air can repeat, `scan_result` among them
(`wifi_ind_credit`, "Credit").

A BSS is the scan's record, parsed by the chip process: its fields come each from
one source, the SSID from the record's fixed part and the channel from its chanspec,
and of its elements only the RSN element and the RSNXE are read, by
erx_wifi_elements; the rest stay the bytes the access point sent, which reach a sink
only through that sink's escaping function. erx_wifi_choose decides from the
security fields; `/proc` and ifconfig show the rest.
""".

-export([repeatable/1]).
-export_type([request/0, indication/0, country/0, spec/0, scan_end/0, bss/0, bssid/0, ssid/0]).

-doc "A BSS's address.".
-type bssid() :: <<_:48>>.
-doc "An SSID: at most 32 bytes, any bytes.".
-type ssid() :: binary().
-doc "An ISO 3166 code, two letters A to Z, which erx_wifi_fs checks.".
-type country() :: <<_:16>>.
-doc "What a scan probes for: with no SSIDs it is passive, else it probes for those.".
-type spec() :: #{ssids := [ssid()]}.
-doc """
How a scan ended: the firmware's end, the firmware's abort or an escan it refused,
or the chip process's own deadline, `wifi_scan_ms`.
""".
-type scan_end() :: ok | aborted | timeout.
-doc """
A scanned BSS. `security` is `open` without the capability's privacy bit, `legacy`
with it and no RSN element, else its RSN element; `h2e` is the RSNXE's
hash-to-element bit. `signal` and `noise` are in dBm, `channel` is the control
channel, `beacon` the beacon interval in time units, `capability` the capability
field, `rates` the supported rates, at most 16 bytes, and `elements` the information
elements as the access point sent them, at most one record's worth.
""".
-type bss() :: #{bssid := bssid(), ssid := ssid(), signal := integer(), noise := integer(),
                 channel := 1..255, beacon := 0..16#ffff, capability := 0..16#ffff,
                 rates := binary(), elements := binary(),
                 security := open | legacy | {rsn, erx_wifi_elements:rsn()}, h2e := boolean()}.
-doc "A request of the station's to the chip process.".
-type request() :: {start, country()} | {scan, reference(), spec()} | {credit, pos_integer()}.
-doc """
An indication of the chip process's to the station. A refused start carries the
firmware's status, which the station only reports.
""".
-type indication() :: started | {start_refused, integer()} | {scan_result, reference(), bss()}
                    | {scan_end, reference(), scan_end()}.

-doc """
Whether an indication is one of the three the air or the firmware may repeat, a
`scan_result`, an `eapol` or a received `auth_frame`: the chip process spends a unit
of the station's credit on each and the station returns it ("Credit").
""".
-spec repeatable(term()) -> boolean().
repeatable({scan_result, _, _}) -> true;
repeatable({eapol, _, _}) -> true;
repeatable({auth_frame, _, _}) -> true;
repeatable(_Indication) -> false.
