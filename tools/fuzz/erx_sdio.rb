# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'

# The fuzz targets of the SDIO host's pure parts (test/erlang/erx_sdio_fuzz.erl): the R4 and
# R5 parsers of what the card answers, the bring-up machine, erx_blk_write's SDIO table and
# the `sdio` request check (erx_sdio:check/2), which takes the WiFi domain's lists,
# compiled from source and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so they need no hosted build. They run the modules as they are, then a copy of
# erx_sdio_card whose R4 reads the function count from two bits, FreeBSD's mask, which the
# R4 target must catch against its three-bit reference, and a copy of erx_sdio that lets a
# client write CCCR 12h, Enable Master Power Control, which the request target must catch.
module ErxSdioFuzz
  ROOT = File.expand_path('../..', __dir__)
  CARD = File.join(ROOT, 'erlang/apps/erx_blk/src/erx_sdio_card.erl')
  SD_CARD = File.join(ROOT, 'erlang/apps/erx_blk/src/erx_blk_sd_card.erl')
  WRITE = File.join(ROOT, 'erlang/apps/erx_blk/src/erx_blk_write.erl')
  HOST = File.join(ROOT, 'erlang/apps/erx_blk/src/erx_blk_sd_host.erl')
  REQUEST = File.join(ROOT, 'erlang/apps/erx_blk/src/erx_blk_request.erl')
  SDIO = File.join(ROOT, 'erlang/apps/erx_blk/src/erx_sdio.erl')
  OWNED = 'client_owned(16#04) -> ok;'
  EMPC_OWNED = 'client_owned(Addr) when Addr =:= 16#04; Addr =:= 16#12 -> ok;'
  FUZZ = File.join(ROOT, 'test/erlang/erx_sdio_fuzz.erl')
  Erx::Generated.ensure(root: ROOT)
  INCLUDE = Erx::Generated.path('erlang/apps/erx/include', root: ROOT)
  # erx_blk_write encodes CMD52 and CMD53 arguments through the generated layout codec.
  LAYOUT = Erx::Generated.path('erlang/apps/erx/src/generated/erx_abi_layout.erl', root: ROOT)
  THREE_BITS = 'functions => (W bsr ?R4_FUNCTIONS_SHIFT) band 7,'
  TWO_BITS = 'functions => (W bsr ?R4_FUNCTIONS_SHIFT) band 3,'
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    card = File.binread(CARD)
    sdio = File.binread(SDIO)
    raise "no three-bit function count in #{CARD}" unless card.include?(THREE_BITS)
    raise "no client-owned 04h in #{SDIO}" unless sdio.include?(OWNED)

    output, status = fuzz(card, sdio, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ targets$/)
    puts output
    output, status = fuzz(card.sub(THREE_BITS, TWO_BITS), sdio, seed: seed)
    abort("a two-bit function count passed:\n#{output}") if status.success? || !output.include?('{r4,')
    output, status = fuzz(card, sdio.sub(OWNED, EMPC_OWNED), seed: seed)
    abort("a writable CCCR 12h passed:\n#{output}") if status.success? || !output.include?('{request,')
    puts 'erx_sdio parsers agree with their references; a two-bit function count and a writable CCCR 12h do not'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(card_text, sdio_text, seed:)
    Dir.mktmpdir('erx-sdio-fuzz') do |work|
      card_path = File.join(work, 'erx_sdio_card.erl')
      File.binwrite(card_path, card_text)
      sdio_path = File.join(work, 'erx_sdio.erl')
      File.binwrite(sdio_path, sdio_text)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', INCLUDE, '-o', work, card_path, sdio_path, SD_CARD,
                                       WRITE, HOST, REQUEST, LAYOUT, FUZZ, stdin_data: '')
      raise output unless status.success?

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_sdio_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxSdioFuzz.run(seed: options.fetch(:seed))
end
