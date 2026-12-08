# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'open3'
require_relative 'error'

module Erx
  # OpenSSL's P-256 field and point routines (ecp_nistz256_to_mont, _mul_mont,
  # _point_add and the rest), assembled for the host from the tree's own OpenSSL
  # perlasm, for the host builds of crypto's SAE steps (otp/lib/crypto/c_src/sae.c),
  # which call them. They are libcrypto's internal symbols: the target links the
  # tree's libcrypto.a, where they are global, but a host's shared libcrypto need not
  # export them (FreeBSD's exports only OpenSSL's public API; Homebrew's exports
  # everything), so every host build of sae.c links this object instead, and runs the
  # same source the target's archive is made from.
  module HostP256
    # The perlasm script and its output flavour for each compiler target, by CPU and
    # object format.
    SCRIPTS = {
      'aarch64' => 'ecp_nistz256-armv8.pl',
      'arm64' => 'ecp_nistz256-armv8.pl',
      'x86_64' => 'ecp_nistz256-x86_64.pl',
      'amd64' => 'ecp_nistz256-x86_64.pl'
    }.freeze
    FLAVOURS = {
      ['ecp_nistz256-armv8.pl', :macho] => 'ios64',
      ['ecp_nistz256-armv8.pl', :elf] => 'linux64',
      ['ecp_nistz256-x86_64.pl', :macho] => 'macosx',
      ['ecp_nistz256-x86_64.pl', :elf] => 'elf'
    }.freeze
    # The x86-64 routines read OpenSSL's CPU capability word to choose their BMI2 and
    # ADX paths. The host object defines it zero and hidden, so they take their
    # baseline paths and a shared object linking them needs nothing of libcrypto's.
    IA32CAP = "__attribute__((visibility(\"hidden\"))) unsigned int OPENSSL_ia32cap_P[4];\n"
    private_constant :SCRIPTS, :FLAVOURS, :IA32CAP

    module_function

    # Assembles the routines for compiler's target into directory and returns the
    # objects to link, in order; raises Erx::Error naming the step that failed.
    def objects(root:, directory:, compiler:)
      script, format = target(compiler)
      source = File.join(directory, 'ecp_nistz256.S')
      # x86_64-xlate.pl asks CC's assembler which instructions it takes.
      run({ 'CC' => compiler }, 'perl', File.join(root, 'openssl/crypto/ec/asm', script),
          FLAVOURS.fetch([script, format]), source)
      object = File.join(directory, 'ecp_nistz256.o')
      run({}, compiler, '-c', '-fPIC', '-I', File.join(root, 'openssl/crypto'), '-I', File.join(root, 'openssl/include'),
          source, '-o', object)
      script.include?('x86_64') ? [object, capability_object(directory, compiler)] : [object]
    end

    # The perlasm script and object format for the compiler's default target, from
    # its triple: CPU first, then vendor and system.
    def target(compiler)
      triple, status = Open3.capture2(compiler, '-dumpmachine', stdin_data: '')
      raise Error, "#{compiler} -dumpmachine failed" unless status.success?

      cpu = triple.strip.split('-').first
      script = SCRIPTS[cpu] or raise Error, "OpenSSL's P-256 routines: no perlasm for host CPU #{cpu}"
      [script, triple.include?('apple') ? :macho : :elf]
    end

    def capability_object(directory, compiler)
      source = File.join(directory, 'ia32cap.c')
      File.write(source, IA32CAP)
      File.join(directory, 'ia32cap.o').tap { |object| run({}, compiler, '-c', '-fPIC', source, '-o', object) }
    end

    def run(environment, *argv)
      output, status = Open3.capture2e(environment, *argv, stdin_data: '')
      raise Error, "OpenSSL's P-256 routines: #{File.basename(argv.first)} failed:\n#{output}" unless status.success?
    end
    private_class_method :target, :capability_object, :run
  end
end
