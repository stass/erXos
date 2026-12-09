%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_mlme).
-moduledoc """
The records of the seam between the station and the chip process (docs/design-wifi.md,
"The seam to the station"): the station's requests and the chip process's
indications, in 802.11's terms, so nothing above the seam names the firmware (WF15).
This module holds the types of the radio's start, the scan, the join and the credit,
and the names of a BSS; erx_bwfm_mlme translates them to and from the firmware's calls.

The radio starts with `{start, Country}`, answered by `started` or
`{start_refused, Status}`; a scan with `{scan, Ref, Spec}`, answered by
`{scan_result, Ref, Bss}` for each BSS the firmware reports, possibly none, and one
`{scan_end, Ref, End}`. A join is `{connect, Ref, Bss, AKM, PMF, Elements}`, answered by
one `{connect_confirm, Ref, Result}`; SAE's and the handshakes' frames, the keys, the
port and the station's own leaving, `{disconnect, Ref, Reason}`, follow under the same
reference, and the chip process reports the link's end as
`{disconnected, Ref, By, Reason}`. `{credit, N}` returns N units of the credit the station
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
-export_type([request/0, indication/0, country/0, spec/0, scan_end/0, bss/0, bssid/0, ssid/0, akm/0, pmf/0,
              elements/0, sent/0, slot/0, install/0, reason/0, temporary/0, join_indication/0]).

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
-doc "A join's AKM, `none` for an open network.".
-type akm() :: erx_wifi_elements:akm() | none.
-doc "A join's protected management frames.".
-type pmf() :: erx_wifi_choose:pmf().
-doc "The station's RSN element and RSNXE, each its bytes or absent.".
-type elements() :: #{rsn := binary() | none, rsnxe := binary() | none}.
-doc """
The elements the firmware put in its association request, or `not_requested` for an
open network's join, which reads none, so "not asked" is told from "asked, nothing sent".
""".
-type sent() :: elements() | not_requested.
-doc "A key slot of the chip: the pairwise key, a GTK by its key id, an IGTK by its key id.".
-type slot() :: pairwise | {gtk, 0..3} | {igtk, 4..5}.
-doc "One key to install: its slot, the key and its receive counter.".
-type install() :: #{slot := slot(), key := <<_:128>>, rsc := non_neg_integer()}.
-doc """
The reason the station leaves a BSS with: a name of abi/formats/ieee80211.txt's
`ieee80211_reason`, which the chip process sends as its number.
""".
-type reason() :: unspecified | auth_leave | ie_invalid | handshake_timeout | ie_in_4way_differs.
-doc """
Why a join failed in a way the access point may clear by itself soon: it did not
answer the authentication or association (`no_answer`), or it refused the association
for now (`refused_temporarily`, 802.11's status 30), as one that still holds a
protected association with the station does. The station tries such a BSS again
sooner than after any other failure (docs/design-wifi.md, "Failure memory").
""".
-type temporary() :: no_answer | refused_temporarily.
-doc "A request of the station's to the chip process.".
-type request() :: {start, country()} | {scan, reference(), spec()} | {credit, pos_integer()}
                 | {connect, reference(), bss(), akm(), pmf(), elements()}
                 | {auth_frame, reference(), binary()} | {auth_result, reference(), ok | failed}
                 | {eapol, reference(), binary()} | {set_keys, reference(), pos_integer(), [install()]}
                 | {delete_keys, reference()} | {disconnect, reference(), reason()}
                 | {port, reference(), open | closed}.
-doc """
An indication of the chip process's to the station. A refused start carries the
firmware's status; a failed connect its transient cause when it has one, else the
firmware's status, or `malformed` when the firmware's account of the association
request failed the chip process's checks; and
`disconnected` who ended the link, `ap` or `firmware`, and the 802.11 reason its
event carried, which the station only reports.
""".
-type indication() :: started | {start_refused, integer()} | {scan_result, reference(), bss()}
                    | {scan_end, reference(), scan_end()} | join_indication().
-doc "The indications that concern a join, each under the join's reference.".
-type join_indication() :: {connect_confirm, reference(), {ok, sent()} | {failed, temporary() | integer() | malformed}}
                         | {auth_request, reference()} | {auth_frame, reference(), binary()}
                         | {auth_tx, reference(), ok | failed} | {eapol, reference(), binary()}
                         | {set_keys_confirm, reference(), pos_integer(), ok | refused}
                         | {disconnected, reference(), ap | firmware, non_neg_integer()}.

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
