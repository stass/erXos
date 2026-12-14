# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'
require_relative '../fixtures/sae_crypto'

# crypto's SAE functions through the Erlang API (docs/design-wifi.md, "OTP's crypto:
# SAE's arithmetic"): the tree's crypto NIF and crypto.erl, built for stock's emulator
# with the compiler, flags and OpenSSL stock's own crypto was configured with (its
# configured c_src Makefile, given the tree's object list), then
# test/erlang/crypto_sae_tests.erl's vectors, retry, infinity and badarg cases. The
# arithmetic's own seeded faults are test/host/crypto_sae_test.rb's; the seed here is
# the NIF's: a retry answered as badarg must fail the retry case.
class CryptoSaeNifTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CRYPTO = SaeCrypto::CRYPTO
  EC = 'c_src/ec.c'
  TESTS = %w[test/erlang/crypto_sae_tests.erl test/erlang/apps/erx_wifi_fake_test/src/erx_sae_peer.erl].freeze
  RETRY = "case SAE_RETRY:\n        return enif_make_atom(env, \"retry\");"

  def test_eunit_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  def test_a_retry_answered_as_badarg_fails_the_retry_case
    pristine = File.read(File.join(CRYPTO, EC))
    assert_equal 1, pristine.scan(RETRY).size, 'the seed no longer applies'
    output, status = eunit({ EC => pristine.sub(RETRY, "case SAE_RETRY:\n        return enif_make_badarg(env);") })
    refute status.success?, output
    assert_match(/retry_test[^\n]*\*failed\*/, output)
  end

  private

  # The EUnit cases against a crypto built from the tree with the given files of
  # otp/lib/crypto replaced; the output and status.
  def eunit(replaced)
    Dir.mktmpdir('erx-crypto-sae-nif') do |work|
      ebin = SaeCrypto.build(File.join(work, 'lib', 'crypto'), replaced)
      tests = File.join(work, 'tests')
      FileUtils.mkdir_p(tests)
      ErlangBuild.compile(tests, applications: %w[erx erx_wifi], tests: TESTS)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', ebin,
                                '-pa', tests, '-eval', ErlangBuild.eunit_eval('[crypto_sae_tests]'),
                                chdir: work, stdin_data: '')
    end
  end
end
