# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'fileutils'
require 'tmpdir'
require_relative '../../tools/lib/erx/fuzz_drivers'
require_relative '../../tools/lib/erx/fuzz_warm'

# Every Erlang fuzz driver compiles through Erx::FuzzWarm.compile, which adds the
# warm-up module and runs erlc under a deadline.
class FuzzWarmTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def with_erlc
    original = ENV.fetch('ERX_ERLC', nil)
    erlc = original || File.join(ROOT, 'build/oracle/jit/install/bin/erlc')
    skip 'no stock erlc (ERX_ERLC or the oracle build)' unless File.executable?(erlc)
    begin
      ENV['ERX_ERLC'] = erlc
      Dir.mktmpdir('erx-fuzz-warm-') { |work| yield work }
    ensure
      ENV['ERX_ERLC'] = original
    end
  end

  def test_compile_adds_the_warm_up_module_and_the_include_path
    with_erlc do |work|
      include_dir = File.join(work, 'inc')
      Dir.mkdir(include_dir)
      File.write(File.join(include_dir, 'k.hrl'), "-define(K, 7).\n")
      source = File.join(work, 'target_mod.erl')
      File.write(source, "-module(target_mod).\n-include(\"k.hrl\").\n-export([k/0]).\nk() -> ?K.\n")
      Erx::FuzzWarm.compile(work: work, sources: [source], include: include_dir)
      assert File.file?(File.join(work, 'target_mod.beam'))
      assert File.file?(File.join(work, 'erx_fuzz_warm.beam'))
    end
  end

  def test_compile_failure_raises_with_erlcs_output
    with_erlc do |work|
      source = File.join(work, 'broken_mod.erl')
      File.write(source, "-module(broken_mod).\nf( -> .\n")
      error = assert_raises(Erx::Error) { Erx::FuzzWarm.compile(work: work, sources: [source]) }
      assert_match(/broken_mod\.erl/, error.message)
    end
  end

  # A target that calls erx_fuzz_warm: is compiled by a driver that names it and that
  # reaches erlc only through compile, its own or a closure's: a driver that runs erlc
  # itself can forget the warm-up module, which shows only at check-fuzz. A target no
  # driver names fails here.
  def test_warming_targets_compile_through_the_helper
    drivers = Erx::FuzzDrivers::DIRECTORIES.flat_map { |directory| Dir[File.join(ROOT, directory, '*.rb')] }
    warming_targets.each do |target|
      named_by = drivers.select { |driver| File.read(driver).include?(File.basename(target, '.erl')) }
      refute_empty named_by, "no fuzz driver names #{target}"
      named_by.each do |driver|
        code = File.readlines(driver).grep_v(/\A\s*#/).join
        assert_match(/Erx::FuzzWarm\.(?:compile|closure)/, code, "#{driver} must compile through Erx::FuzzWarm")
        refute_match(/ERX_ERLC/, code, "#{driver} must not run erlc itself")
      end
    end
  end

  # The fuzz targets (relative paths) that call the warm-up module.
  def warming_targets
    Dir[File.join(ROOT, 'test/erlang/*.erl')]
      .select { |path| File.read(path).include?('erx_fuzz_warm:') && File.basename(path) != 'erx_fuzz_warm.erl' }
      .map { |path| path.delete_prefix("#{ROOT}/") }
  end

  # A tree in work: a fuzz module that calls a, which calls b and OTP's lists, and
  # takes e only as a literal fun and m only as one in a literal map; c is called by
  # nobody; d is a NIF module with a host stand-in.
  def write_tree(root)
    {
      'test/erlang/t_fuzz.erl' => "-module(t_fuzz).\n-export([run/0]).\n" \
                                  "run() -> a_mod:f(), d_mod:g(), [fun e_mod:f/0, \#{k => fun m_mod:f/0}].\n",
      'erlang/apps/b/src/e_mod.erl' => "-module(e_mod).\n-export([f/0]).\nf() -> 5.\n",
      'erlang/apps/b/src/m_mod.erl' => "-module(m_mod).\n-export([f/0]).\nf() -> 6.\n",
      'erlang/apps/a/src/a_mod.erl' => "-module(a_mod).\n-include(\"a.hrl\").\n-export([f/0]).\n" \
                                       "f() -> b_mod:f() + ?A.\n",
      'erlang/apps/a/include/a.hrl' => "-define(A, 1).\n",
      'erlang/apps/b/src/deep/b_mod.erl' => "-module(b_mod).\n-export([f/0]).\n" \
                                            "f() -> length(lists:reverse([1])).\n",
      'erlang/apps/b/src/c_mod.erl' => "-module(c_mod).\n-export([f/0]).\nf() -> 3.\n",
      'erlang/apps/b/src/d_mod.erl' => "-module(d_mod).\n-export([g/0]).\ng() -> erlang:nif_error(x).\n",
      'test/erlang/host_d/d_mod.erl' => "-module(d_mod).\n-export([g/0]).\ng() -> 4.\n"
    }.each do |relative, text|
      FileUtils.mkdir_p(File.dirname(File.join(root, relative)))
      File.write(File.join(root, relative), text)
    end
  end

  def with_erl
    erl = ENV.fetch('ERX_ERL', File.join(ROOT, 'build/oracle/jit/install/bin/erl'))
    skip 'no stock erl (ERX_ERL or the oracle build)' unless File.executable?(erl)
    original = ENV.fetch('ERX_ERL', nil)
    begin
      ENV['ERX_ERL'] = erl
      yield
    ensure
      ENV['ERX_ERL'] = original
    end
  end

  # The closure is what the code calls: the module a calls, found under a nested
  # directory, is in it; one nobody calls is not; OTP's are not; a stand-in replaces
  # the tree's module; and a's include directory is on the path.
  def test_closure_follows_the_calls_of_the_compiled_modules
    with_erlc do |work|
      with_erl do
        write_tree(work)
        closure = Erx::FuzzWarm.closure(target: 't_fuzz', root: work, stand_ins: ['test/erlang/host_d/d_mod.erl'])
        relative = closure.sources.map { |path| path.delete_prefix("#{work}/") }.sort
        assert_equal %w[erlang/apps/a/src/a_mod.erl erlang/apps/b/src/deep/b_mod.erl erlang/apps/b/src/e_mod.erl
                        erlang/apps/b/src/m_mod.erl test/erlang/host_d/d_mod.erl test/erlang/t_fuzz.erl], relative
        assert_includes closure.includes, File.join(work, 'erlang/apps/a/include')
      end
    end
  end

  # A planted copy compiles from work/planted and still finds the header beside its
  # original; the compiled module is the planted one, and a planted path outside the
  # closure is refused.
  def test_closure_compiles_a_planted_copy
    with_erlc do |work|
      with_erl do
        write_tree(work)
        File.write(File.join(work, 'erlang/apps/a/src/a_local.hrl'), "-define(L, 2).\n")
        a = File.join(work, 'erlang/apps/a/src/a_mod.erl')
        closure = Erx::FuzzWarm.closure(target: 't_fuzz', root: work, stand_ins: ['test/erlang/host_d/d_mod.erl'])
        out = File.join(work, 'out')
        Dir.mkdir(out)
        planted = "-module(a_mod).\n-include(\"a_local.hrl\").\n-export([f/0]).\nf() -> planted_mark + ?L.\n"
        closure.compile(work: out, planted: { a => planted })
        assert_includes File.binread(File.join(out, 'a_mod.beam')), 'planted_mark'
        assert_equal planted, File.read(File.join(out, 'planted/a_mod.erl'))
        stray = File.join(work, 'erlang/apps/b/src/c_mod.erl')
        assert_raises(Erx::Error) { closure.compile(work: out, planted: { stray => planted }) }
      end
    end
  end

  # erXos's own preloaded modules are in the closure and compile with OTP's kernel
  # include directory, as the preloaded Makefile compiles them; OTP's own preloaded
  # modules are the emulator's. A module reached only by a dynamic call is named in
  # extra, and an extra module the tree does not have is refused.
  def test_closure_takes_preloaded_modules_and_extra_ones
    with_erlc do |work|
      with_erl do
        write_tree(work)
        {
          'test/erlang/p_fuzz.erl' => "-module(p_fuzz).\n-export([run/1]).\n" \
                                      "run(M) -> erx_p:f(), prim_q:f(), M:f().\n",
          'otp/erts/preloaded/src/erx_p.erl' => "-module(erx_p).\n-include(\"file.hrl\").\n-export([f/0]).\n" \
                                                "f() -> ?K.\n",
          'otp/erts/preloaded/src/prim_q.erl' => "-module(prim_q).\n-export([f/0]).\nf() -> 8.\n",
          'otp/lib/kernel/include/file.hrl' => "-define(K, 7).\n"
        }.each do |relative, text|
          FileUtils.mkdir_p(File.dirname(File.join(work, relative)))
          File.write(File.join(work, relative), text)
        end
        closure = Erx::FuzzWarm.closure(target: 'p_fuzz', root: work, extra: ['c_mod'])
        relative = closure.sources.map { |path| path.delete_prefix("#{work}/") }.sort
        assert_equal %w[erlang/apps/b/src/c_mod.erl otp/erts/preloaded/src/erx_p.erl test/erlang/p_fuzz.erl], relative
        assert_raises(Erx::Error) { Erx::FuzzWarm.closure(target: 'p_fuzz', root: work, extra: ['no_mod']) }
      end
    end
  end

  # Two sources of one module name leave the closure unable to tell which a call means.
  def test_closure_refuses_a_module_defined_twice
    with_erlc do |work|
      with_erl do
        write_tree(work)
        FileUtils.mkdir_p(File.join(work, 'erlang/apps/e/src'))
        File.write(File.join(work, 'erlang/apps/e/src/b_mod.erl'), "-module(b_mod).\n")
        error = assert_raises(Erx::Error) { Erx::FuzzWarm.closure(target: 't_fuzz', root: work) }
        assert_match(/defined twice/, error.message)
      end
    end
  end
end
