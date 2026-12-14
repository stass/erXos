# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest/md5'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/bench_g5'
require_relative '../../tools/lib/erx/medium_boot'
require_relative '../../tools/lib/erx/system_domain'

# What the harness adds to a boot from a release medium (tools/lib/erx/medium_boot.rb):
# the firmware's /chosen properties, merged into a tree by dtc, and the kernel's boot
# value line among the production checkpoints. Nothing boots here.
class MediumBootTest < Minitest::Test
  Boot = Erx::MediumBoot
  Choice = Erx::BootRecord::Choice
  DOMAIN = Erx::MediumBoot::Domain.new(runtime: 41, jit: 42, release: 7, release_files: 30)
  ROOT = File.expand_path('../..', __dir__)
  # The create grant of the website's medium manifest.
  GRANT = Erx::MediumBoot.created_grant(Erx::MediumBoot.manifest(Erx::Platform.development(ROOT).site_manifest_source(ROOT)))

  def dtc(*arguments, input: nil)
    output, status = Open3.capture2e('dtc', '-q', *arguments, stdin_data: input.to_s)
    assert status.success?, output
    output
  end

  # The domain a medium boot creates is read from the archive's artifacts map, the one
  # the pack resolved: the two runtime images and DOMAIN_BOOT's run of the domain release.
  def test_the_domain_comes_from_the_archives_artifacts_map
    release = Erx::ReleaseFiles::DOMAIN_PREFIX
    script = "#{release}bin/#{Boot::DOMAIN_BOOT.name}.boot"
    paths = [Erx::ProductionImage::DOMAIN_RUNTIME_PATH, Erx::ProductionImage::JIT_RUNTIME_PATH, script,
             "#{release}lib/kernel.beam", 'system/a', Erx::ProductionImage::ROOT_ENTRY_PATH].sort
    artifacts = Erx::ProductionImage.artifacts(paths, images: {}, boots: [Boot::DOMAIN_BOOT])
    assert_equal Erx::MediumBoot::Domain.new(runtime: paths.index(Erx::ProductionImage::DOMAIN_RUNTIME_PATH),
                                             jit: paths.index(Erx::ProductionImage::JIT_RUNTIME_PATH),
                                             release: paths.index(script), release_files: 2),
                 Boot.domain_in(artifacts)
    assert_raises(Erx::Error) { Boot.domain_in(artifacts.except(Erx::ProductionImage::JIT_RUNTIME_ARTIFACT)) }
  end

  def test_the_properties_merge_into_the_trees_own_chosen_as_one_cell_each
    tree = "/dts-v1/;\n/ {\n\t#address-cells = <2>;\n\tchosen {\n\t\tstdout-path = \"/pl011@9000000\";\n\t};\n};\n"
    { a: 2, b: 3 }.each do |slot, partition|
      Dir.mktmpdir('erx-medium-boot-') do |directory|
        blob = File.join(directory, 'tree.dtb')
        dtc('-I', 'dts', '-O', 'dtb', '-o', blob, input: tree + Boot.chosen_source(Choice.new(slot: slot, offset: 0, length: 64)))
        listing = dtc('-I', 'dtb', '-O', 'dts', blob)
        # The device tree compiler's listing, either dtc's (Homebrew's, or FreeBSD's own): they
        # differ only in blank lines and in how many digits a cell is printed with.
        assert_match(%r{chosen \{\s*stdout-path = "/pl011@9000000";\s*bootloader \{\s*partition = <0x0?#{partition}>;\s*tryboot = <0x0{1,2}>;\n},
                     listing)
        assert_equal 1, listing.scan('chosen {').size
      end
    end
  end

  def test_the_boot_value_line_follows_the_image_line_and_must_name_the_slot
    points = [{ name: 'banner' }, { name: 'image-identity' }, { name: 'root-identity' }, Erx::ProductionImage::Run.first_shell(root_session: false).last]
    merged = Boot.checkpoints(points, Choice.new(slot: :b, offset: 0, length: 64), release: release, domain: DOMAIN, grant: GRANT)
    assert_equal %w[banner image-identity boot-value root-identity release-shell erlang-shell image-md5 data-list crc32c domain-lib-1 domain-lib] +
                 Boot::COMMAND_SHELL.map { |point| point.fetch(:name) }, merged.map { |point| point.fetch(:name) }
    typed = merged.to_h { |point| [point.fetch(:name), point[:type]] }
    assert_equal "erl\r", typed.fetch('release-shell')
    assert_match(/\AImWait=fun /, typed.fetch('erlang-shell'))
    helpers, run = Boot.domain_lib_lines(DOMAIN, grant: GRANT)
    assert_equal "#{helpers},domain_lib_1.\r", typed.fetch('crc32c')
    assert_equal "#{run}\r", typed.fetch('domain-lib-1')
    assert_match merged.find { |point| point.fetch(:name) == 'domain-lib-1' }.fetch(:pattern), "domain_lib_1\r\n"
    assert_equal "erx_shell:start().\r", typed.fetch('domain-lib')
    assert_match(/\ADlNs=gen_server:wait_response\(erx_domain:system_namespace\(\),infinity\),.*list_dir,\["\/data"\].*\.\r\z/,
                 typed.fetch('image-md5'))
    listing = merged.find { |point| point.fetch(:name) == 'data-list' }
    refute_match listing.fetch(:pattern), "#{typed.fetch('image-md5').chomp("\r")}\r\n"
    listing.fetch(:verify).call("(erxos@erxos)3> {data_list,{reply,ok},true,87}\r\n")
    # A listing not held across the format, one that does not name the volume, and an error.
    ["{data_list,{reply,ok},true,0}\r\n", "{data_list,{reply,ok},false,87}\r\n", "{data_list,{reply,ok},{error,eio},87}\r\n"].each do |line|
      assert_raises(Erx::Error, line) { listing.fetch(:verify).call(line) }
    end
    assert_match merged.find { |point| point.fetch(:name) == 'erlang-shell' }.fetch(:pattern),
                 "Eshell V16.0 (type help(). for help)\r\n"
    verify = merged.fetch(2).fetch(:verify)
    assert_match Boot::BOOT_VALUE, "erx: boot value normal slot b\r\n"
    verify.call("erx: boot value normal slot b\r\n")
    ["erx: boot value normal slot a\n", "erx: boot value unknown slot none\n", "erx: boot value trial slot b\n"].each do |line|
      assert_raises(Erx::Error, line) { verify.call(line) }
    end
    assert_raises(Erx::Error) { Boot.checkpoints([{ name: 'banner' }], Choice.new(slot: :a, offset: 0, length: 64), release: release, domain: DOMAIN, grant: GRANT) }
    assert_raises(Erx::Error) { Boot.checkpoints(points[0..2], Choice.new(slot: :a, offset: 0, length: 64), release: release, domain: DOMAIN, grant: GRANT) }
  end

  # The command shell's first lines as the console shows them: the line editor reads one
  # key at a time (docs/design-shell.md, "The console reads on demand"), so at each `)` it
  # pairs with a `(` the echo moves back to the `(` and on again, and once the line ends
  # the editor redraws it. The assignment's and the loop's lines are a real transcript's;
  # each is matched in its redraw, and the open brace's plain echo as it is.
  def test_the_command_shell_lines_are_matched_in_the_line_editors_redraw
    # back: the editor's move from after the `)` to its `(`, one column a character.
    typed = lambda do |line, back:|
      paren = line.index(')') + 1
      "% #{line[0, paren]}#{"\b" * back}#{"\e[C" * back}#{line[paren..]}\r\n\e[A\e[J% #{line}\r\n"
    end
    serial = "rc: the command shell; exit ends it\r\n#{typed.call('x=(a b c)', back: 7)}" \
             "#{typed.call('for(i in $x) echo $i', back: 9)}a\r\nb\r\nc\r\n% {\r\n"
    points = Boot::COMMAND_SHELL.first(7)
    Dir.mktmpdir('erx-command-shell-') do |directory|
      path = File.join(directory, 'serial.log')
      File.binwrite(path, serial)
      transcript = Erx::Transcript.new(checkpoints: points)
      assert transcript.consume(path, elapsed: 0.1), transcript.observed.map { |point| point.fetch('name') }.inspect
    end
  end

  # The shell reads stdlib's lists module from the system partition's image at the storage
  # node, opened on the system window with the layout of the node's system_image record, and
  # only its packed MD5 passes; a release without the module has nothing to read.
  def test_the_shell_reads_a_release_file_from_the_image_and_must_print_its_md5
    shell, answer = Boot.image_checkpoints({ name: 'erlang-shell', pattern: /\AEshell V/n }, release)
    assert_match %r{erpc:call\('storage@erxos',fun\(\)->}, shell.fetch(:type)
    assert_includes shell.fetch(:type), '{ok,ImLayout}=erx_device_record:system_image()'
    assert_includes shell.fetch(:type), '{ok,ImPid}=erx_blk_service:window(system)'
    assert_includes shell.fetch(:type), '{ok,ImImage}=erx_verity:open(ImPid,ImLayout)'
    refute_includes shell.fetch(:type), 'erx_blk_image'
    assert_includes shell.fetch(:type),
                    'erx_erofs:read_file(ImFs,[<<"system">>,<<"lib">>,<<"stdlib-7.0">>,<<"ebin">>,<<"lists.beam">>])'
    refute_includes shell.fetch(:type), 'erx_ns:mount'
    assert shell.fetch(:type).end_with?(".\r")
    verify = answer.fetch(:verify)
    hex = Digest::MD5.file(@lists).hexdigest.upcase
    assert_match answer.fetch(:pattern), "2> {image_md5,<<\"#{hex}\">>}\r\n"
    verify.call("2> {image_md5,<<\"#{hex}\">>}\r\n")
    verify.call("{image_md5,<<\"#{hex}\">>}\n")
    ["{image_md5,<<\"#{hex.downcase}\">>}\n", "{image_md5,{error,enoent}}\n", "{image_md5,<<\"00\">>}\n",
     "{image_md5,{error,{erpc,noconnection}}}\n"].each do |line|
      assert_raises(Erx::Error, line) { verify.call(line) }
    end
    assert_raises(Erx::Error) { Boot.image_checkpoints({ name: 'erlang-shell' }, release.take(1)) }
  end

  # After the listing of /data the shell runs the CRC-32C primitive, and only the answer
  # the bitwise model gives passes: RFC 3720's check value, the chunked value, and the
  # refusal of one call over 65536 bytes.
  def test_the_shell_runs_the_crc32c_primitive_and_must_print_the_models_values
    merged = Boot.checkpoints([{ name: 'image-identity' }, Erx::ProductionImage::Run::RELEASE_SHELL],
                              Choice.new(slot: :a, offset: 0, length: 64), release: release, domain: DOMAIN, grant: GRANT)
    listing, crc = %w[data-list crc32c].map { |name| merged.find { |point| point.fetch(:name) == name } }
    assert_equal "#{Boot::CRC32C_EXPRESSION}\r", listing.fetch(:type)
    assert_equal '{crc32c,"%X","%X",badarg}' % [crc32c('123456789'), crc32c('erXos' * 20_000)], Boot::CRC32C_ANSWER
    assert_equal 0xE3069283, crc32c('123456789')
    refute_match crc.fetch(:pattern), "3> #{Boot::CRC32C_EXPRESSION}\r\n"
    assert_match crc.fetch(:pattern), "3> #{Boot::CRC32C_ANSWER}\r\n"
    crc.fetch(:verify).call("3> #{Boot::CRC32C_ANSWER}\r\n")
    crc.fetch(:verify).call("#{Boot::CRC32C_ANSWER}\n")
    ['{crc32c,"E3069283","2D78517E",badarg}', '{crc32c,"E3069283","2D78517F",3}',
     "{crc32c,{'EXIT',{undef,[]}}}"].each do |line|
      assert_raises(Erx::Error, line) { crc.fetch(:verify).call("#{line}\n") }
    end
  end

  # The medium manifest gives the system principal room for two more domains, one in its
  # domains quota, which is the cell's own room, and the configured one, which takes a
  # place of max_domains but none of the quota, each within its ceiling copy (CEILING) at
  # the cell's domain wall; drops its session template; grows root_memory by what that
  # adds to what it holds, so the room root_memory leaves beside it stays the site's
  # (Manifest::Edit.rooted); and leaves every other record of the site manifest as it was.
  def test_the_medium_manifest_has_room_for_two_domains_and_changes_nothing_else
    site = site_manifest
    grown = Boot.manifest(site)
    sessionless = Erx::ProductionImage.without_sessions(site)
    root = ->(text) { Erx::Manifest::Edit.value(text, record: 'machine', field: 'root_memory') }
    left = ->(text) { root.call(text) - Erx::Manifest::Edit.send(:root_memory, text).held }
    assert_equal left.call(sessionless), left.call(grown)
    assert_operator root.call(grown), :>, root.call(sessionless)
    assert_equal 1, Erx::Manifest::Edit.value(grown, record: 'principal system', field: 'domains')
    assert_equal Erx::Manifest::Edit.value(site, record: 'machine', field: 'max_domains') + 2,
                 Erx::Manifest::Edit.value(grown, record: 'machine', field: 'max_domains')
    assert_equal Boot::DOMAIN_MEMORY, Erx::Manifest::Edit.value(grown, record: "limits #{Boot::CEILING}", field: 'memory')
    read = lambda do |text|
      parsed = Erx::Manifest::Frontend.read(text)
      [parsed.machine, *parsed.records.values.flatten].to_h { |record| [record.header, record.to_h.except(:line)] }
    end
    before, after = read.call(sessionless), read.call(grown)
    assert_equal ['machine', 'principal system'], before.keys.reject { |header| before[header] == after[header] }
    added = read.call(sessionless + Boot::DOMAIN_ROW).keys - before.keys
    assert_equal [*added, "limits #{Boot::CEILING}"].sort, (after.keys - before.keys).sort
    refute_match(/^session /, sessionless)
    refute_match(/^  grantee @session\./, sessionless)
    # Exactly the session template's row and the facet rows granted to it go.
    session_rows = site.split(/^(?=\S)/).select do |row|
      row.start_with?('session ') || row.match?(/^  grantee @session\./)
    end
    refute_empty session_rows
    assert_equal session_rows.sum { |row| row.lines.size }, site.lines.size - sessionless.lines.size
    assert grown.end_with?(Boot::DOMAIN_ROW)
    assert_raises(Erx::Error) { Boot.manifest(site.sub(/^  max_domains [0-9]+\n/, '')) }
  end

  # The footprint cell's manifest has room for its three domains and sets the system domain's
  # /tmp cap; its expression creates one domain per step, booting the step's script, the
  # last with a tmp cap, and says what it measures.
  def test_the_footprint_cell_has_room_for_its_domains_and_one_step_each
    site = site_manifest
    cell = Boot::Footprint
    system_tmp = /^runtime_limits system\n(?:  .*\n)*?  tmp ([0-9]+)$/
    grown = cell.manifest(site, system_tmp: 8_388_608)
    assert_equal 8_388_608, grown[system_tmp, 1].to_i
    figure = ->(text, pattern) { text[pattern, 1].to_i }
    # The figures grow from the site manifest's.
    assert_equal figure.(site, /^  max_domains ([0-9]+)$/) + 3, figure.(grown, /^  max_domains ([0-9]+)$/)
    left = ->(text) { figure.(text, /^  root_memory ([0-9]+)$/) - Erx::Manifest::Edit.send(:root_memory, text).held }
    assert_equal left.call(Erx::ProductionImage.without_sessions(site)), left.call(grown)
    assert_equal cell::MEMORY, Erx::Manifest::Edit.value(grown, record: "limits #{Boot::CEILING}", field: 'memory')
    assert_equal %w[storage network bare blk net], grown.scan(/^domain ([a-z]+)$/).flatten
    without_tmp = site.sub(/^(runtime_limits system\n(?:  .*\n)*?)  tmp [0-9]+\n/, '\1')
    assert_raises(Erx::Error) { cell.manifest(without_tmp, system_tmp: 0) }
    runs = cell::RELEASES.keys.to_h { |name| [name, { 'entry' => name.size, 'files' => 7 }] }
    expression = cell.expression(runs: runs, runtime: 41, grant: GRANT)
    assert_equal cell::STEPS.size, expression.scan(/\{<<"[a-z0-9-]+">>,<<"[a-z]+">>,[0-9]+,7,[0-9]+\}/).size
    assert_match(/<<"bare-tmp4">>,<<"bare">>,4,7,4194304\}/, expression)
    assert_match(/\.\z/, expression)
  end

  # The create map names the archive's indexes, and the answer is the one the configured
  # domain's halt and the cell's halt, stop, kill, BeamAsm halt and faceted halt give; a line with another
  # end, a restarted configured domain or a refused create does not pass.
  def test_the_domain_cell_names_the_archives_indexes_and_must_see_every_end
    helpers, expression = Boot.domain_lib_lines(DOMAIN, grant: GRANT)
    assert_match(/\ADlSpec=\#\{id=>17,name=><<"cell">>,principal=>1,runtime=>41,release=>7,release_files=>30,memory=>167772160,outer=>1048576,/, helpers)
    # The shell's own calls of the library are refused.
    assert_includes expression, 'DlNotCreate=Lib:create(Spec)'
    assert_includes expression, 'DlNotService=Lib:configured(17,0,self())'
    assert_includes expression, 'DlNotStop=Lib:stop(5,0)'
    assert_includes helpers, ',DlDeath=fun(Id)->'
    assert expression.start_with?('io:format("~0kp~n",[(fun(Lib,Spec,JitFields,FacetFields,UpFields)->DlCrash=')
    # The BeamAsm domain names the BeamAsm image and halts 0 only as BeamAsm.
    assert_match(/,DlSpec,\#\{runtime=>42,args=><<"--",0,.*"-eval",0,"erlang:halt\(case erlang:system_info\(emu_flavor\) of jit->0;_->2 end\)",0>>\},/,
                 expression)
    # The stopped and the killed domain stay up as nodes: no -eval, so no halt of their own.
    up = expression[/\},(\#\{args=><<[^>]*>>\})\)\]\)\.\z/, 1]
    assert_includes up, '"-proto_dist",0,"erx",0>>'
    refute_includes up, '-eval'
    assert_match(/args=><<"--",0,"-root",0,.*"-eval",0,"erlang:halt\(length\(.*init:get_argument\(sname\){6}\+100-lists:sum\(\[100\|\|\{S,_\}<-\[init:script_id\(\)\],S=:=atom_to_list\(erts\)\]\)\)",0>>,env=><<>>/,
                 helpers)
    refute_match(/[^\x20-\x7e]/, "#{helpers}#{expression}")
    merged = Boot.checkpoints([{ name: 'image-identity' }, Erx::ProductionImage::Run::RELEASE_SHELL],
                              Choice.new(slot: :a, offset: 0, length: 64), release: release, domain: DOMAIN, grant: GRANT)
    point = merged.find { |each| each.fetch(:name) == 'domain-lib' }
    refute_match point.fetch(:pattern), "4> #{expression}\r\n"
    refute_match point.fetch(:pattern), "4> #{helpers}\r\n"
    point.fetch(:verify).call("4> #{Boot::DOMAIN_LIB_ANSWER}\r\n")
    [Boot::DOMAIN_LIB_ANSWER.sub('{halt,0}', '{halt,1}'), Boot::DOMAIN_LIB_ANSWER.sub('{error,einval}', '{error,enotsup}'),
     Boot::DOMAIN_LIB_ANSWER.sub('[{5,{halt,0}}]', '[{8,{halt,0}},{5,{halt,0}}]'),
     Boot::DOMAIN_LIB_ANSWER.sub("{#{Boot::DOMAIN_IDS[2]},ok,killed}", '{error,quota}'),
     Boot::DOMAIN_LIB_ANSWER.sub("{domain_down,#{Boot::DOMAIN_IDS[3]},{halt,0}}", "{domain_down,#{Boot::DOMAIN_IDS[3]},crash}"),
     Boot::DOMAIN_LIB_ANSWER.sub(/true\}\z/, 'false}')].each do |line|
      assert_raises(Erx::Error, line) { point.fetch(:verify).call("#{line}\n") }
    end
  end

  # erx_domain:create charges every domain a harness creates to the system principal, so
  # the grant each create map asks must fit that principal's share as the domain
  # library's rule has it (liberx/system/dom_core.c, dom_grant_fits): its CPUs among the
  # share's, its period and slice the share's, which the manifest check bounds as the
  # library does, and its rate, quota over period in thousandths of a CPU rounded up, no more
  # than the share's. The rate is restated here: the library has no host binding that
  # judges a create map against a manifest.
  def test_every_created_grant_fits_the_system_principals_share
    manifest = Boot.manifest(site_manifest)
    records = Erx::Manifest::Frontend.read(manifest).records
    reference = records.fetch('principal').find { |record| record.name == 'system' }.reference('grant')
    share = records.fetch('share').find { |record| "@share.#{record.name}" == reference }
    share_rate = rate(share.decimal('quota_ns'), share.decimal('period_ns'), share.decimal('cpuset'))
    runs = Boot::Footprint::RELEASES.keys.to_h { |name| [name, { 'entry' => 1, 'files' => 7 }] }
    plan = Erx::BenchG5::Plan.new(accel: 'tcg', length: 10, samples: 3, rounds: 1, wait_seconds: 1)
    grant = Boot.created_grant(manifest)
    expressions = { 'domain cell' => Boot.domain_lib_lines(DOMAIN, grant: grant).first,
                    'footprint' => Boot::Footprint.expression(runs: runs, runtime: 41, grant: grant),
                    'later peer' => Erx::SystemDomain.later_spec(DOMAIN, grant: grant),
                    'bench g5' => Erx::BenchG5.shell_line(plan, DOMAIN, grant: grant) }
    expressions.each do |name, expression|
      asked = grant_in(expression)
      assert_equal 0, asked.fetch('cpuset') & ~share.decimal('cpuset'), "#{name}: CPUs outside the share"
      assert_equal share.decimal('period_ns'), asked['period_ns'], "#{name}: a period other than the share's"
      assert_equal share.decimal('slice_us'), asked['slice_us'], "#{name}: a slice other than the share's"
      assert_operator rate(asked.fetch('quota_ns'), asked.fetch('period_ns'), asked.fetch('cpuset')), :<=, share_rate,
                      "#{name}: #{asked} asks more than the share's #{share_rate} mcpu"
    end
  end

  private

  # The grant map an expression's create asks, its keys to their integers.
  def grant_in(expression)
    pairs = expression[/grant=>\#\{([^}]*)\}/, 1].split(',').map { |pair| pair.split('=>') }
    pairs.to_h { |key, value| [key, Integer(value)] }
  end

  # A capped grant's rate in thousandths of a CPU, as dom_grant_rate states it.
  def rate(quota, period, cpuset)
    assert_operator period, :>, 0, 'a capped grant without a period'
    assert_operator quota, :<=, period * cpuset.digits(2).sum, 'a quota past what its CPUs could spend'
    (quota * 1000 + period - 1) / period
  end

  # CRC-32C bit by bit, seeded with all ones and inverted at the end (RFC 3720).
  def crc32c(bytes)
    bytes.each_byte.reduce(0xFFFFFFFF) do |crc, byte|
      8.times.reduce(crc ^ byte) { |bits, _| bits.odd? ? (bits >> 1) ^ 0x82F63B78 : bits >> 1 }
    end ^ 0xFFFFFFFF
  end

  # The website's manifest, which the medium boots start from.
  def site_manifest
    root = File.expand_path('../..', __dir__)
    Erx::Platform.development(root).site_manifest_source(root)
  end

  # Two release entries, the second the module the shell reads, whose bytes are this file's.
  def release
    @lists = __FILE__
    [{ 'path' => 'system/lib/stdlib-7.0/ebin/lists.app', 'artifact' => __FILE__ },
     { 'path' => 'system/lib/stdlib-7.0/ebin/lists.beam', 'artifact' => @lists }]
  end
end
