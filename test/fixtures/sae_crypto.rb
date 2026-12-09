# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'open3'
require_relative '../../tools/lib/erx/host_p256'
require_relative '../../tools/lib/erx/runner'

# The tree's crypto, its NIF and crypto.erl, built for stock's emulator (ERX_ERL and
# ERX_ERLC) with the compiler, flags and OpenSSL stock's own crypto was configured with,
# so EUnit cases on the host can call crypto's SAE functions (docs/design-wifi.md,
# "OTP's crypto: SAE's arithmetic"), which stock's crypto lacks.
module SaeCrypto
  ROOT = File.expand_path('../..', __dir__)
  CRYPTO = File.join(ROOT, 'otp/lib/crypto')

  module_function

  # crypto's application directory at app: priv/lib holding the NIF, ebin crypto.beam.
  # Stock's other crypto modules stay stock's, which the tree's equal.
  def build(app, replaced = {})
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
