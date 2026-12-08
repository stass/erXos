# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Writes the hostapd differential test's fixtures (docs/design-wifi.md,
# "Verification", "Differential against independent implementations"): one
# test/wifi/oracle/RUN.txt for each run of a recording of wpa_supplicant and
# hostapd over mac80211_hwsim, cut from the station's `-dd -K` logs
# (raw/RUN/wpa_supplicant-N.log, one per join). The station's log holds every
# fact the test needs in the order it happened: both sides' EAPOL PDUs as the
# supplicant's state machine saw and sent them, encrypted on the air or not,
# both sides' SAE frames, its nonce, its derived keys and its key installs.
# The fixtures are committed, since the recording lives outside the tree, and
# are never edited by hand. Run as
#   ruby test/wifi/oracle/generate.rb RECORDING_DIR test/wifi/oracle
require 'fileutils'

module WifiOracle
  class Error < StandardError; end

  # One logged line: its text after the timestamp, and the hex of its hexdump
  # or hexdump_ascii, continuation lines included; nil when it carries none.
  Line = Data.define(:text, :hex)

  # The algorithm number of SAE, which wpa_supplicant's auth_data and its
  # authentication response IEs both leave out.
  SAE = '0300'

  PENDING_SAE_COMMIT = 'pending sae_commit rand and mask not logged'

  module_function

  # The log as Lines, a hexdump_ascii's continuation lines folded into it.
  def lines(path)
    File.readlines(path, chomp: true).each_with_object([]) do |raw, acc|
      case raw
      when /\A\d+\.\d+: (.*)\z/
        text = Regexp.last_match(1)
        acc << Line.new(text: text, hex: text[/hexdump\(len=\d+\): ((?:\h\h ?)*)\z/, 1]&.delete(' '))
      when /\A {5}((?:\h\h )+)/
        last = acc.pop or raise Error, "#{path}: a continuation line before any line"
        acc << last.with(hex: "#{last.hex}#{Regexp.last_match(1).delete(' ')}")
      end
    end
  end

  def little16(value) = [value].pack('v').unpack1('H*')

  # The facts of one join, in order, and its install and indication counts.
  def join_facts(lines)
    facts = []
    counts = Hash.new(0)
    lines.each_cons(2) do |line, following|
      case line.text
      when /\AWPA: Renewed SNonce/ then facts << "inject snonce #{line.hex}"
      when /\AWPA: RX EAPOL-Key - hexdump/ then facts << [:frame, 'ap>sta eapol', line.hex]
      when /\AWPA: TX EAPOL-Key - hexdump/ then facts << [:frame, 'sta>ap eapol', line.hex]
      when /\A  \* auth_data - hexdump/ then facts << [:frame, 'sta>ap auth', SAE + line.hex]
      when /SME: Authentication response: .* auth_type=3 auth_transaction=(\d+) status_code=(\d+)/
        body = little16(Regexp.last_match(1).to_i) + little16(Regexp.last_match(2).to_i) + following.hex.to_s
        facts << [:frame, 'ap>sta auth', SAE + body]
      when /\AWPA: PMK - hexdump/ then facts << "expect pmk #{line.hex}"
      when /\AWPA: (KCK|KEK|TK) - hexdump/ then facts << "expect ptk.#{Regexp.last_match(1).downcase} #{line.hex}"
      when /\ASAE: pwd-value \((u[12]) P[12]\) - hexdump/ then facts << "expect #{Regexp.last_match(1)} #{line.hex}"
      when /\ASAE: (PT|PWE)\.x - hexdump/
        facts << "expect #{Regexp.last_match(1).downcase} #{line.hex}#{following.hex}"
      when /\ASAE: (k|keyseed|KCK|PMKID) - hexdump/ then facts << "expect #{Regexp.last_match(1).downcase} #{line.hex}"
      when /\ARSN: received GTK in (?:pairwise|group key) handshake - hexdump/
        facts << "expect gtk #{line.hex[0, 2].to_i(16)} #{line.hex[4..]}"
      when /WPA: IGTK keyid (\d+) pn/ then facts << "expect igtk #{Regexp.last_match(1)} #{following.hex}"
      end
      count(line.text, counts)
    end
    # A derived value logged twice (the PMK at each PTK derivation, a GTK on a
    # repeated message 3) is one fact; frames and nonces are each their own.
    [facts.each_with_object([]) { |f, acc| acc << f unless f.is_a?(String) && f.start_with?("expect ") && acc.include?(f) },
     counts]
  end

  # The installs wpa_supplicant made and the indications it reported. "Installing
  # next TK" is 2.12's receive-only step before the TK itself, not an install.
  def count(text, counts)
    case text
    when /: WPA: Installing TK to the driver/ then counts['install ptk'] += 1
    when /: WPA: Installing GTK to the driver \(keyidx=(\d+)/ then counts["install gtk #{Regexp.last_match(1)}"] += 1
    when /WPA: IGTK keyid (\d+) pn/ then counts["install igtk #{Regexp.last_match(1)}"] += 1
    when /: TRANSITION-DISABLE (\h+)/ then counts["indication transition_disable #{Regexp.last_match(1)}"] += 1
    end
  end

  # The run's parameters, from its first join's log: the station's own RSN element
  # and RSNXE (the association request's, which message 2 repeats) and the access
  # point's (the scan's, which message 3 must repeat), `none` for an absent RSNXE.
  def params(lines)
    hex = ->(pattern) { (lines.find { |l| l.text.match?(pattern) } or raise Error, "no line #{pattern.source}").hex }
    text = ->(pattern) { (lines.find { |l| l.text.match?(pattern) } or raise Error, "no line #{pattern.source}").text }
    sta, ap = text.call(/\AWPA: PTK derivation - A1=/).scan(/A[12]=(\h\h(?::\h\h){5})/).flatten.map { _1.delete(':') }
    own_rsn = hex.call(/\AWPA: set own WPA\/RSN IE/)
    optional = ->(pattern) { lines.find { |l| l.text.match?(pattern) }&.hex || "none" }
    akm = text.call(/: (?:RSN|WPA): using KEY_MGMT /)[/KEY_MGMT (\S+)/, 1] == 'SAE' ? 'sae' : 'psk'
    base = ["param ssid #{hex.call(/\Assid - hexdump_ascii/)}",
            "param passphrase #{hex.call(/\APSK \(ASCII passphrase\) - hexdump_ascii/)}",
            "param ap #{ap}", "param sta #{sta}", "param akm #{akm}", "param pmf #{pmf(own_rsn)}",
            "param rsn #{own_rsn}", "param rsnxe #{optional.call(/\ARSN: set own RSNXE/)}",
            "param ap_rsn #{hex.call(/\AWPA: set AP RSN IE/)}", "param ap_rsnxe #{optional.call(/\AWPA: set AP RSNXE/)}"]
    return base unless akm == 'sae'

    commit = hex.call(/\A  \* auth_data - hexdump/)
    status = commit[4, 4].scan(/../).reverse.join.to_i(16)
    base + ["param sae_pwe #{status.zero? ? 'hnp' : 'h2e'}", "param group #{commit[8, 4].scan(/../).reverse.join.to_i(16)}"]
  end

  # 0, 1 or 2 as ieee80211w: from the RSN capabilities' MFPR (bit 6) and MFPC
  # (bit 7) of the station's own RSN element.
  def pmf(rsn)
    bytes = [rsn].pack('H*').bytes
    count = ->(at) { bytes[at, 2].pack('C*').unpack1('v') }
    at = 4 + 4
    at += 2 + 4 * count.call(at)
    at += 2 + 4 * count.call(at)
    caps = count.call(at)
    if caps.anybits?(0x40) then 2
    elsif caps.anybits?(0x80) then 1
    else 0
    end
  end

  # The fixture of one run: its parameters, then each join's facts with its frames
  # numbered in order, then the counts over the run.
  def fixture(recording, run)
    logs = Dir.glob(File.join(recording, 'raw', run, 'wpa_supplicant-*.log')).sort_by { _1[/-(\d+)\.log\z/, 1].to_i }
    raise Error, "#{run}: no station log" if logs.empty?

    parsed = logs.map { lines(_1) }
    head = params(parsed.first)
    counts = Hash.new(0)
    joins = parsed.each_with_index.flat_map do |log, index|
      facts, join_counts = join_facts(log)
      counts.merge!(join_counts) { |_key, a, b| a + b }
      frames = 0
      numbered = facts.map { |fact| fact.is_a?(Array) ? "frame #{frames += 1} #{fact[1]} #{fact[2]}" : fact }
      ["join #{index + 1}", *(PENDING_SAE_COMMIT if head.include?('param akm sae')), *numbered]
    end
    ["# generated by test/wifi/oracle/generate.rb from #{File.basename(recording)}, run #{run}; do not edit",
     "run #{run}", *head, *joins, *counts.sort.map { |what, n| "expect #{what} #{n}" }].join("\n") + "\n"
  end

  def runs(recording) = Dir.children(File.join(recording, 'raw')).select { File.directory?(File.join(recording, 'raw', _1)) }.sort
end

recording, out = ARGV
abort 'usage: generate.rb RECORDING_DIR OUT_DIR' unless recording && out
FileUtils.mkdir_p(out)
WifiOracle.runs(recording).each do |run|
  File.write(File.join(out, "#{run}.txt"), WifiOracle.fixture(recording, run))
end
