# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'
require_relative '../../tools/lib/erx/host_p256'
require_relative '../../tools/lib/erx/runner'

# crypto's SAE functions through the Erlang API (docs/design-wifi.md, "OTP's crypto:
# SAE's arithmetic"): the tree's crypto NIF and crypto.erl, built for stock's emulator
# with the compiler, flags and OpenSSL stock's own crypto was configured with (its
# configured c_src Makefile, given the tree's object list), then
# test/erlang/crypto_sae_tests.erl's vectors, retry, infinity and badarg cases. The
# arithmetic's own seeded faults are test/host/crypto_sae_test.rb's; the seed here is
# the NIF's: a retry answered as badarg must fail the retry case.
class CryptoSaeNifTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  CRYPTO = File.join(ROOT, 'otp/lib/crypto')
  EC = 'c_src/ec.c'
  TESTS = %w[test/erlang/crypto_sae_tests.erl test/erlang/erx_sae_peer.erl].freeze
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
      ebin = build_crypto(File.join(work, 'lib', 'crypto'), replaced)
      tests = File.join(work, 'tests')
      FileUtils.mkdir_p(tests)
      ErlangBuild.compile(tests, applications: %w[erx erx_wifi], tests: TESTS)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', ebin,
                                '-pa', tests, '-eval', ErlangBuild.eunit_eval('[crypto_sae_tests]'),
                                chdir: work, stdin_data: '')
    end
  end

  # crypto's application directory at app: priv/lib holding the NIF, ebin crypto.beam.
  # Stock's other crypto modules stay stock's, which the tree's equal.
  def build_crypto(app, replaced)
    FileUtils.mkdir_p(app)
    FileUtils.cp_r([File.join(CRYPTO, 'c_src'), File.join(CRYPTO, 'vsn.mk')], app)
    replaced.each { |path, text| File.write(File.join(app, path), text) }
    execute('gmake', '-f', configured_makefile, 'opt', "ERL_TOP=#{stock_source}", "CRYPTO_OBJS=#{[objects(app), *p256_objects(app)].join(' ')}",
        chdir: File.join(app, 'c_src'))
    ebin = File.join(app, 'ebin')
    FileUtils.mkdir_p(ebin)
    execute(ENV.fetch('ERX_ERLC'), '-o', ebin, File.join(CRYPTO, 'src', 'crypto.erl'), chdir: File.join(CRYPTO, 'src'))
    ebin
  end

  # OpenSSL's P-256 routines sae.c calls, from the tree's perlasm (Erx::HostP256): the
  # host's shared libcrypto, which the configured makefile links, need not export them.
  def p256_objects(app)
    directory = File.join(app, 'p256')
    FileUtils.mkdir_p(directory)
    runner = Erx::Runner.new(owner_root: directory, log_dir: File.join(directory, 'logs'))
    Erx::HostP256.objects(root: ROOT, directory: directory, compiler: ENV.fetch('ERX_CLANG', 'clang'), runner: runner)
  end

  # The object list of the tree's Makefile.in, which stock's configured makefile lacks sae.o in.
  def objects(app)
    text = File.read(File.join(app, 'c_src', 'Makefile.in'))
    list = text[/^CRYPTO_OBJS = ((?:[^\n]*\\\n)*[^\n]*)$/, 1] or raise 'no CRYPTO_OBJS in crypto Makefile.in'
    list.delete('\\').split.join(' ')
  end

  # Stock's source tree, beside its install: ERX_ERL is install/bin/erl.
  def stock_source = File.expand_path('../../source', File.dirname(ENV.fetch('ERX_ERL')))

  def configured_makefile
    found = Dir.glob(File.join(stock_source, 'lib/crypto/c_src/*/Makefile'))
    raise "no configured crypto makefile under #{stock_source}: run make oracle-bootstrap" unless found.size == 1

    found.first
  end

  def execute(*command, chdir:)
    output, status = Open3.capture2e('gtimeout', '-k', '10', '600', *command, chdir: chdir, stdin_data: '')
    raise "#{command.first} failed:\n#{output}" unless status.success?
  end
end
