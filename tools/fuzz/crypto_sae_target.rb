# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# crypto's SAE steps, otp/lib/crypto/c_src/sae.c, over the bytes crypto's NIF passes
# them: a step, then each argument as a length byte and its bytes. The seeds are RFC
# 9380 J.1.1's hashed values, Annex J.10's hash-to-element PWE, rand, mask and peer
# commit (test/erlang/crypto_sae_tests.erl), and the same with an argument empty, zero, cut short,
# compressed or moved off the curve. Built over the host's libcrypto and the tree's
# P-256 routines (Erx::HostP256).
sae_input = ->(step, *arguments) { [step, *arguments.flat_map { |hex| [hex.size / 2, *[hex].pack('H*').bytes] }].pack('C*') }
u0 = ('00' * 16) + 'ad5342c66a6dd0ff080df1da0ea1c04b96e0330dd89406465eeba11582515009'
u1 = ('00' * 16) + '8c0f1d43204bd6f6ea70ae8013070a1518b43873bcd850aafa0a9e220e2eea5a'
pwe = '04c93049b9e64000f848201649e999f2b5c22dea69b5632c9df4d633b8aa1f6c1e' \
      '73634e94b53d82e7383a8d258199d9dc1a5ee8269d060382ccbf33e614ff59a0'
rand = '992465fd3daa3c60aa6565b7f62a2a7f2e12dd12f198faf4fbed89d7ff1ace94'
mask = '9507a90f777a044d6a0830b91ea3d5dd70bece44e1acffb86983b5e1bf9fb322'
peer_scalar = '591b96f3397fb945100848e7b550543b6720d88337ee93fc49fd6df7e08b5223'
peer_element = '04e71b9bb048d3873f20556953a96c91536fd8ee6ca9b4a68a148b056a909be03e' \
               '83ae208f60f8ef5537858074db06687032399862999b511e0a1552a5fea317c2'
val = format('%064x', 1000)
Erx::PackFuzz.declare_target(
  sources: ['otp/lib/crypto/c_src/sae.c'],
  includes: ['otp/lib/crypto/c_src'],
  defines: %w[OPENSSL_API_COMPAT=30000 OPENSSL_NO_DEPRECATED],
  libraries: %w[libcrypto],
  seeds: {
    'pt' => sae_input.call(0, u0, u1),
    'pt-short' => sae_input.call(0, u0[2..], u1),
    'commit' => sae_input.call(1, pwe, val, rand, mask),
    'commit-retry' => sae_input.call(1, pwe, val, '00' * 32, mask),
    'commit-empty-point' => sae_input.call(1, '', val, rand, mask),
    'commit-compressed' => sae_input.call(1, "02#{pwe[2, 64]}", val, rand, mask),
    'commit-off-curve' => sae_input.call(1, pwe.sub(/.\z/, '1'), val, rand, mask),
    'key' => sae_input.call(2, pwe, rand, peer_scalar, peer_element),
    'key-scalar-zero' => sae_input.call(2, pwe, rand, '00' * 32, peer_element),
    'key-short' => sae_input.call(2, pwe, rand, peer_scalar, peer_element[0, 128])
  }
)
