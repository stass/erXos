# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ChokepointRules
    # Only the key holder derives a key from a network's secret (docs/design-wifi.md,
    # Invariants, WF5): the PTK's derivation and crypto's SAE functions are called only
    # by erx_wpa_arith, the holder's arithmetic, and erx_wpa_arith only by
    # erx_wpa_holder, its core. So no station code can derive a PTK itself or hold the
    # PMK it would need. Doc strings may name either module, so strings are blanked.
    WPA_HOLDER_SCOPE = ['erlang/**/*.erl'].freeze
    declare_group(
      rules: [
        Chokepoints::ErlangForbidden.new(
          name: 'wpa-keys-from-the-arithmetic',
          rule: "only erx_wpa_arith derives a PTK (erx_wpa_kdf's ptk/6 and pairwise_key_bits/7) or calls " \
                "crypto's SAE functions",
          design: 'docs/design-wifi.md#invariants',
          scope: WPA_HOLDER_SCOPE, strings: :blanked,
          sites: %w[erlang/apps/erx_wifi/src/erx_wpa_arith.erl],
          # A call or a fun, not a type such as erx_wpa_kdf:ptk().
          pattern: %r{\b(?:erx_wpa_kdf:(?:ptk|pairwise_key_bits)|crypto:sae_(?:pt|commit|key))\s*(?:\((?!\s*\))|/\d)},
          seed: { 'erlang/apps/erx_wifi/src/erx_wifi_join.erl' => "f(P) -> erx_wpa_kdf:ptk(2, P, A, S, N, M).\n",
                  'erlang/apps/erx_wifi/src/erx_wifi_station.erl' => "f(T) -> crypto:sae_pt(secp256r1, T, T).\n" }
        ),
        Chokepoints::ErlangForbidden.new(
          name: 'wpa-arithmetic-in-the-holder',
          rule: 'only erx_wpa_holder calls erx_wpa_arith',
          design: 'docs/design-wifi.md#where-the-holder-runs',
          scope: WPA_HOLDER_SCOPE, strings: :blanked,
          sites: %w[erlang/apps/erx_wifi/src/erx_wpa_holder.erl],
          pattern: /\berx_wpa_arith:/,
          seed: { 'erlang/apps/erx_wifi/src/erx_wifi_keys_dev.erl' => "f(K) -> erx_wpa_arith:ptk(psk, K, A, S, N, M).\n" }
        ),
        # A passphrase becomes a PMK only in the administrator's session, by `wlankey`'s
        # derivation, so no code elsewhere, the WiFi domain's included, computes one and
        # none needs a passphrase to.
        Chokepoints::ErlangForbidden.new(
          name: 'wpa-passphrase-in-the-secret',
          rule: 'only erx_wpa_secret calls crypto:pbkdf2_hmac/5',
          design: 'docs/design-wifi.md#invariants',
          scope: WPA_HOLDER_SCOPE, strings: :blanked,
          sites: %w[erlang/apps/erx_wifi_client/src/erx_wpa_secret.erl],
          pattern: /\bcrypto:pbkdf2_hmac\b/,
          seed: { 'erlang/apps/erx_wifi/src/erx_wpa_kdf.erl' => "f(P, S) -> crypto:pbkdf2_hmac(sha, P, S, 4096, 32).\n" }
        ),
        # The development holder's requests name their facets, so the facet is the
        # sender's module's, not the caller's word: the station reaches `wpa_key` only
        # through erx_wifi_keys, which has no `set`, and `wpa_admin` only through the facet
        # served to root's session, erx_wpa_admin_facet, which forwards each request as
        # `{wpa_admin, Request}`; the holder's own modules name the tag to take it.
        Chokepoints::ErlangForbidden.new(
          name: 'wpa-holder-through-its-facets',
          rule: "only erx_wifi_keys calls erx_wifi_keys_dev's request/1, and only the wpa_admin facet " \
                'names its administrator operation, {wpa_admin, Request}',
          design: 'docs/design-wifi.md#where-the-holder-runs',
          scope: WPA_HOLDER_SCOPE, strings: :blanked,
          sites: %w[erlang/apps/erx_wifi/src/erx_wifi_keys.erl erlang/apps/erx_wifi/src/erx_wpa_admin_facet.erl
                    erlang/apps/erx_wifi/src/erx_wifi_keys_dev.erl erlang/apps/erx_wifi/src/erx_wpa_holder.erl],
          pattern: /\berx_wifi_keys_dev:request\b|\{\s*wpa_admin\s*,/,
          seed: {                   'erlang/apps/erx_wifi/src/erx_wifi_join.erl' => "f() -> erx_wifi_keys_dev:request(names).\n",
                  'erlang/apps/erx_wifi/src/erx_wifi_fs.erl' =>
                    "f(S) -> gen_server:call(erx_wifi_keys_dev, {wpa_admin, {forget, S}}).\n" }
        )
      ]
    )
  end
end
