# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/native_irq'

# The doorbell flood's threshold is the harness's to judge, since only it knows the
# accelerator (tools/lib/erx/native_irq.rb, NativeIrq.flood_verdict): past it under HVF
# fails, under TCG the ratio is reported as measured and left unjudged, which makes the
# cell partial, and a serial with no flood line, as on one CPU, has no verdict.
class NativeIrqFloodTest < Minitest::Test
  BOUND = Erx::NativeIrq::FLOOD_BOUND

  def flood(alone, flooded, ratio)
    "erx: irq: holder\nerx: irq: doorbell flood: alone #{alone} ns, flooded #{flooded} ns, ratio #{ratio}, " \
      "deliveries 54046, wakes unsupported\nerx: irq: done\n"
  end

  def test_a_ratio_within_the_threshold_is_judged_under_hvf
    verdict = Erx::NativeIrq.judge(flood(194_674_875, 708_201_458, '3.63'), accel: 'hvf')
    assert verdict.judged
    assert_equal "doorbell flood ratio 3.63 under hvf, within #{BOUND} times", verdict.to_s
  end

  def test_exactly_the_threshold_passes_under_hvf
    assert Erx::NativeIrq.judge(flood(100, BOUND * 100, "#{BOUND}.00"), accel: 'hvf').judged
  end

  def test_past_the_threshold_fails_under_hvf
    error = assert_raises(Erx::Error) { Erx::NativeIrq.judge(flood(100, (BOUND * 100) + 1, "#{BOUND}.00"), accel: 'hvf') }
    assert_match(/more than #{BOUND} times its unloaded time \(ratio #{BOUND}.00 under hvf\)/, error.message)
  end

  def test_a_ratio_under_tcg_is_measured_not_judged
    verdict = Erx::NativeIrq.judge(flood(295_293_008, 5_750_518_000, '19.47'), accel: 'tcg')
    refute verdict.judged
    assert_equal "doorbell flood ratio 19.47 under tcg, measured; its #{BOUND} times threshold unsupported there", verdict.to_s
  end

  def test_no_flood_line_has_no_verdict
    assert_nil Erx::NativeIrq.judge("erx: irq: doorbell flood: unsupported on other than four CPUs\n", accel: 'hvf')
  end

  def test_a_failure_the_guest_named_still_raises_under_tcg
    serial = "erx: irq: doorbell flood: the work did not finish before the case's deadline FAILED\n"
    assert_raises(Erx::Error) { Erx::NativeIrq.judge(serial, accel: 'tcg') }
  end
end
