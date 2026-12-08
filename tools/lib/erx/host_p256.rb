# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'

module Erx
  # OpenSSL's P-256 field and point routines (ecp_nistz256_to_mont, _mul_mont,
  # _point_add and the rest), assembled for the host from the tree's own OpenSSL
  # perlasm, for the host builds of crypto's SAE steps (otp/lib/crypto/c_src/sae.c),
  # which call them. They are libcrypto's internal symbols: the target links the
  # tree's libcrypto.a, where they are global, but a host's shared libcrypto need not
  # export them (FreeBSD's exports only OpenSSL's public API; Homebrew's exports
  # everything), so every host build of sae.c links these objects instead, and runs
  # the same source the target's archive is made from.
  module HostP256
    # One CPU family's perlasm script, its output flavour for each object format, and
    # whether its routines read OpenSSL's CPU capability word.
    Family = Data.define(:script, :flavours, :capability)
    ARMV8 = Family.new(script: 'ecp_nistz256-armv8.pl', flavours: { macho: 'ios64', elf: 'linux64' },
                       capability: false)
    X86_64 = Family.new(script: 'ecp_nistz256-x86_64.pl', flavours: { macho: 'macosx', elf: 'elf' },
                        capability: true)
    # The family of each CPU name a compiler's target triple starts with.
    FAMILIES = { 'aarch64' => ARMV8, 'arm64' => ARMV8, 'x86_64' => X86_64 }.freeze
    # The x86-64 routines read the capability word to choose their BMI2 and ADX
    # paths, at offset 8 only (OpenSSL's own declaration has more words). The host
    # object defines it zero and hidden, so they take their baseline paths and a
    # shared object linking them needs nothing of libcrypto's.
    CAPABILITY = "__attribute__((visibility(\"hidden\"))) unsigned int OPENSSL_ia32cap_P[4];\n"
    # Each step's deadline, in seconds.
    DEADLINE = 120
    private_constant :Family, :ARMV8, :X86_64, :FAMILIES, :CAPABILITY, :DEADLINE

    module_function

    # Assembles the routines for compiler's target into directory and returns the
    # objects to link, in order. Every step runs through runner (an Erx::Runner), so
    # it has the caller's deadlines and logs; a failing step raises its CommandError.
    def objects(root:, directory:, compiler:, runner:)
      family, format = target(compiler, directory: directory, runner: runner)
      source = File.join(directory, 'ecp_nistz256.S')
      # x86_64-xlate.pl asks CC's assembler which instructions it takes.
      runner.run(['perl', File.join(root, 'openssl/crypto/ec/asm', family.script), family.flavours.fetch(format), source],
                 name: 'p256-perlasm', deadline: DEADLINE, env: { 'CC' => compiler })
      object = File.join(directory, 'ecp_nistz256.o')
      # perlasm writes no stack note; an ELF linker other than lld would then make
      # the stack executable (OpenSSL's own build passes the same flag).
      runner.run([compiler, '-c', '-fPIC', *('-Wa,--noexecstack' if format == :elf),
                  '-I', File.join(root, 'openssl/crypto'), '-I', File.join(root, 'openssl/include'), source, '-o', object],
                 name: 'p256-assemble', deadline: DEADLINE)
      family.capability ? [object, capability_object(directory, compiler, runner)] : [object]
    end

    # The family and object format of the compiler's default target, from its
    # triple: CPU first, then vendor and system.
    def target(compiler, directory:, runner:)
      answer = File.join(directory, 'target-triple')
      runner.run([compiler, '-dumpmachine'], name: 'p256-target', deadline: DEADLINE, stdout: answer)
      triple = File.read(answer).strip
      cpu = triple.split('-').first
      family = FAMILIES[cpu] or raise Error, "OpenSSL's P-256 routines: no perlasm for host CPU #{cpu}"
      [family, triple.include?('-apple-') ? :macho : :elf]
    end

    def capability_object(directory, compiler, runner)
      source = File.join(directory, 'ia32cap.c')
      File.write(source, CAPABILITY)
      File.join(directory, 'ia32cap.o').tap do |object|
        runner.run([compiler, '-c', '-fPIC', source, '-o', object], name: 'p256-ia32cap', deadline: DEADLINE)
      end
    end
    private_class_method :target, :capability_object
  end
end
