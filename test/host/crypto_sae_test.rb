# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'openssl'
require 'tmpdir'
require_relative '../../tools/lib/erx/runner'

# Judges crypto's SAE arithmetic, otp/lib/crypto/c_src/sae.c, built for the
# host over its libcrypto with test/fixtures/sae_driver.c (docs/design-wifi.md,
# "OTP's crypto: SAE's arithmetic", and Verification's crypto bullet). The
# map is held to RFC 9380's P-256 vectors (J.1.1: u[0], u[1] and P = Q0 + Q1)
# and the steps to the hash-to-element and key vectors test/erlang/erx_sae_tests.erl
# carries (IEEE 802.11-2020 Annex J.10, through wpa_supplicant's tests), then
# compared with a model of P-256 on Ruby integers written from RFC 9380 6.6.2
# and 8.2. Its constant-time structure is held three ways: sae.o calls only the
# allowed routines (nm); sae.c built with the compiler's edge-coverage hooks
# takes the same edges for requests that differ only in secrets, a check at the
# compiler's intermediate level that does not see a select the back end turns
# into a branch, nor OpenSSL's assembly; and no secret is left on the stack
# below the caller. Seeded faults: the curve check skipped, the element not
# negated, the scalar's check against 2 removed, and y's sign taken by a
# branch must each fail.
class CryptoSaeTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  SAE = 'otp/lib/crypto/c_src/sae.c'
  DRIVER = 'test/fixtures/sae_driver.c'

  # P-256 on Ruby integers, points as [x, y] and nil for infinity.
  module Model
    P = 2**256 - 2**224 + 2**192 + 2**96 - 1
    A = P - 3
    B = 0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b
    R = OpenSSL::PKey::EC::Group.new('prime256v1').order.to_i
    Z = P - 10

    module_function

    def inv(x, m = P) = x.pow(m - 2, m)

    def add(p1, p2)
      return p2 if p1.nil?
      return p1 if p2.nil?

      (x1, y1), (x2, y2) = p1, p2
      return nil if x1 == x2 && (y1 + y2) % P == 0

      l = x1 == x2 ? (3 * x1 * x1 + A) * inv(2 * y1) % P : (y2 - y1) * inv(x2 - x1) % P
      x = (l * l - x1 - x2) % P
      [x, (l * (x1 - x) - y1) % P]
    end

    # Double and add, from the lowest bit.
    def mul(k, point)
      k.digits(2).reduce([nil, point]) do |(acc, base), bit|
        [bit == 1 ? add(acc, base) : acc, add(base, base)]
      end.first
    end

    def neg((x, y)) = [x, (P - y) % P]

    def rhs(x) = (x * x * x + A * x + B) % P

    # RFC 9380 6.6.2 with Z = -10 (its 8.2), y's sign from u's parity.
    def sswu(u)
      t1 = Z * u * u % P
      m = (t1 * t1 + t1) % P
      x1 = m.zero? ? B * inv(Z * A % P) % P : (P - B) * inv(A) * (1 + inv(m)) % P
      x = rhs(x1).pow((P - 1) / 2, P) <= 1 ? x1 : t1 * x1 % P
      y = rhs(x).pow((P + 1) / 4, P)
      [x, (y & 1) == (u & 1) ? y : (P - y) % P]
    end

    def encode((x, y)) = format('04%064x%064x', x, y)
    def decode(hex) = [hex[2, 64].to_i(16), hex[66, 64].to_i(16)]
  end

  M = Model

  # RFC 9380 J.1.1, messages "" and "abc": u[0], u[1] and P.
  RFC_VECTORS = [
    %w[ad5342c66a6dd0ff080df1da0ea1c04b96e0330dd89406465eeba11582515009
       8c0f1d43204bd6f6ea70ae8013070a1518b43873bcd850aafa0a9e220e2eea5a
       2c15230b26dbc6fc9a37051158c95b79656e17a1a920b11394ca91c44247d3e4
       8a7a74985cc5c776cdfe4b1f19884970453912e9d31528c060be9ab5c43e8415],
    %w[afe47f2ea2b10465cc26ac403194dfb68b7f5ee865cda61e9f3e07a537220af1
       379a27833b0bfe6f7bdca08e1e83c760bf9a338ab335542704edcd69ce9e46e0
       0bb8b87485551aa43ed54f009230450b492fead5f1cc91658775dac4a3388a0f
       5c41b3d0731a27a7b14bc0bf0ccded2d8751f83493404c84a88e71ffd424212e]
  ].freeze
  # The commit and key vector of erx_sae_tests.erl: rand, mask, both commits'
  # scalar and element, and the KCK and PMK.
  LOCAL_RAND = '992465fd3daa3c60aa6565b7f62a2a7f2e12dd12f198faf4fbed89d7ff1ace94'
  LOCAL_MASK = '9507a90f777a044d6a0830b91ea3d5dd70bece44e1acffb86983b5e1bf9fb322'
  LOCAL_SCALAR = '2e2c0f0db52440ad146d967114ce005ce1eab0aa2c2e5c2871b774f6c2575c65'
  LOCAL_ELEMENT = 'd5ad9e00829707aa36ba8b859738fc961d08243505f47c035376d7ac4bc8d7b9' \
                  '5083bf43827d0fc31ed778dd3671fd21a46d1091d64b6f9a1e1272621325dbe1'
  PEER_SCALAR = '591b96f3397fb945100848e7b550543b6720d88337ee93fc49fd6df7e08b5223'
  PEER_ELEMENT = 'e71b9bb048d3873f20556953a96c91536fd8ee6ca9b4a68a148b056a909be03e' \
                 '83ae208f60f8ef5537858074db06687032399862999b511e0a1552a5fea317c2'
  KCK = '1e733f6d9bd53256287304338831b09a39406d121017073a5c30db36f36cb81a'
  PMK = '4e4dfab1a2dd8ac1a91790f953faaa452ae5c6873ab75b63605ba663f8a7fe59'
  # Its hash-to-element vector: SSID, password, identifier, two addresses, PWE.
  H2E = { ssid: 'byteme', password: 'mekmitasdigoat', identifier: 'psk4internet',
          addresses: %w[00095b66ec1e 000b6bd90246],
          pwe: '04c93049b9e64000f848201649e999f2b5c22dea69b5632c9df4d633b8aa1f6c1e' \
               '73634e94b53d82e7383a8d258199d9dc1a5ee8269d060382ccbf33e614ff59a0' }.freeze

  def setup
    @directory = Dir.mktmpdir('erx-crypto-sae-')
    @runner = Erx::Runner.new(owner_root: @directory, log_dir: File.join(@directory, 'logs'))
    @program = build(File.join(ROOT, SAE), name: 'sae')
  end

  def teardown
    FileUtils.rm_rf(@directory) if passed?
  end

  def test_pt_is_the_sum_of_rfc_9380s_images
    RFC_VECTORS.each do |u0, u1, px, py|
      point = "04#{px}#{py}"
      assert_equal "ok #{point}", ask("pt #{hashed(u0.to_i(16))} #{hashed(u1.to_i(16))}")
      assert_equal point, M.encode(M.add(M.sswu(u0.to_i(16)), M.sswu(u1.to_i(16))))
      # A hashed value is reduced modulo p first: u + p maps as u.
      assert_equal "ok #{point}", ask("pt #{hashed(u0.to_i(16) + M::P)} #{hashed(u1.to_i(16))}")
    end
  end

  def test_pt_agrees_with_the_model
    random = Random.new(19)
    # 0 and p reduce to 0, where Z^2 u^4 + Z u^2 is 0 and x1 is b / (Z a).
    values = [[0, 1], [M::P, 2**384 - 1]] + Array.new(24) { [random.rand(2**384), random.rand(2**384)] }
    answers = ask_all(values.map { |u1, u2| "pt #{hashed(u1)} #{hashed(u2)}" })
    values.zip(answers).each do |(u1, u2), answer|
      assert_equal "ok #{M.encode(M.add(M.sswu(u1 % M::P), M.sswu(u2 % M::P)))}", answer
    end
  end

  def test_pt_and_commit_give_the_hash_to_element_vectors_pwe
    u1, u2 = hashed_values(**H2E.slice(:ssid, :password, :identifier))
    pt = ask("pt #{u1} #{u2}")[/\Aok (\h+)\z/, 1]
    _, pwe, scalar, = ask("commit #{pt} #{val(*H2E[:addresses])} #{LOCAL_RAND} #{LOCAL_MASK}").split
    assert_equal H2E[:pwe], pwe
    assert_equal scalar32((LOCAL_RAND.to_i(16) + LOCAL_MASK.to_i(16)) % M::R), scalar
  end

  # The vector's PWE is recovered from its element and mask; with it as PT and
  # val 1 the commit is the vector's, and the key against the peer's commit
  # gives its KCK and PMK.
  def test_commit_and_key_give_the_vectors_commit_kck_and_pmk
    mask = LOCAL_MASK.to_i(16)
    pwe = M.encode(M.mul(M.inv(mask, M::R), M.neg(M.decode("04#{LOCAL_ELEMENT}"))))
    assert_equal "ok #{pwe} #{LOCAL_SCALAR} 04#{LOCAL_ELEMENT}",
                 ask("commit #{pwe} #{scalar32(1)} #{LOCAL_RAND} #{LOCAL_MASK}")
    k = ask("key #{pwe} #{LOCAL_RAND} #{PEER_SCALAR} 04#{PEER_ELEMENT}")[/\Aok (\h{64})\z/, 1]
    assert_equal [KCK, PMK], kck_and_pmk(k, (LOCAL_SCALAR.to_i(16) + PEER_SCALAR.to_i(16)) % M::R)
  end

  def test_two_parties_agree_on_k_and_the_model_does_too
    random = Random.new(20)
    pt = M.mul(random.rand(1...M::R), M.sswu(12_345))
    v = random.rand(1...M::R)
    5.times do
      own, peer = Array.new(2) { Array.new(2) { random.rand(2...M::R) } }
      _, pwe, s1, e1 = ask("commit #{M.encode(pt)} #{scalar32(v)} #{own.map { scalar32(_1) }.join(' ')}").split
      _, pwe2, s2, e2 = ask("commit #{M.encode(pt)} #{scalar32(v)} #{peer.map { scalar32(_1) }.join(' ')}").split
      assert_equal [M.encode(M.mul(v, pt))] * 2, [pwe, pwe2]
      assert_equal M.encode(M.neg(M.mul(own[1], M.mul(v, pt)))), e1
      k1 = ask("key #{pwe} #{scalar32(own[0])} #{s2} #{e2}")
      k2 = ask("key #{pwe} #{scalar32(peer[0])} #{s1} #{e1}")
      assert_equal k1, k2
      assert_equal format('ok %064x', M.mul(own[0] * peer[0] % M::R, M.mul(v, pt)).first), k1
    end
  end

  def test_retry_for_rand_or_mask_out_of_range_and_a_scalar_below_2
    r = M::R
    pt = M.encode(M.sswu(7))
    retries = [[0, 2], [1, 2], [r, 2], [2**256 - 1, 2], [2, 1], [2, r], [2, r - 2], [2, r - 1], [3, r - 2]]
    answers = ask_all(retries.map { |rand, mask| "commit #{pt} #{scalar32(1)} #{scalar32(rand)} #{scalar32(mask)}" })
    assert_equal ['retry'] * retries.size, answers
    assert_match(/\Aok \h{130} #{scalar32(4)} \h{130}\z/o, ask("commit #{pt} #{scalar32(1)} #{scalar32(2)} #{scalar32(2)}"))
  end

  def test_badarg_for_every_malformed_or_out_of_range_argument
    r = M::R
    good = M.encode(M.sswu(7))
    x, y = M.decode(good)
    bad_points = [format('04%064x%064x', x, (y + 1) % M::P), # off the curve
                  format('04%064x%064x', M::P, y), # a coordinate not below p
                  format('02%064x', x), "#{good}00", good[0, 128], '00', '-']
    ok = scalar32(2)
    requests = bad_points.flat_map do |point|
      ["commit #{point} #{scalar32(1)} #{ok} #{ok}", "key #{point} #{ok} #{ok} #{good}", "key #{good} #{ok} #{ok} #{point}"]
    end
    requests += [0, r, 2**256 - 1].map { |v| "commit #{good} #{scalar32(v)} #{ok} #{ok}" }
    requests += [0, 1, r].flat_map { |s| ["key #{good} #{scalar32(s)} #{ok} #{good}", "key #{good} #{ok} #{scalar32(s)} #{good}"] }
    requests += ["commit #{good} #{scalar32(1)} #{ok[2..]} #{ok}", "commit #{good} #{scalar32(1)} #{ok} #{ok}00",
                 "commit #{good} 00#{scalar32(1)} #{ok} #{ok}"]
    requests += ["pt #{hashed(1)[2..]} #{hashed(1)}", "pt #{hashed(1)} #{hashed(1)}00", 'pt - -']
    # u and p - u map to a point and its negation, whose sum is no PT.
    requests << "pt #{hashed(5)} #{hashed(M::P - 5)}"
    assert_equal ['badarg'] * requests.size, ask_all(requests)
  end

  def test_infinity_when_the_peers_element_cancels_its_scalar_times_pwe
    pwe = M.sswu(9)
    element = M.encode(M.neg(M.mul(5, pwe)))
    assert_equal 'infinity', ask("key #{M.encode(pwe)} #{scalar32(3)} #{scalar32(5)} #{element}")
  end

  # What sae.c may call: the P-256 method's field and point routines, which take the
  # same time and the same path for every value (docs/design-wifi.md, "OTP's crypto:
  # SAE's arithmetic"), OPENSSL_cleanse and the compiler's own helpers. No BIGNUM or
  # EC_POINT routine, whose time depends on the values, and no allocator, whose blocks
  # would keep a copy of a secret once freed.
  ALLOWED_CALLS = %w[ecp_nistz256_to_mont ecp_nistz256_from_mont ecp_nistz256_mul_mont
                     ecp_nistz256_sqr_mont ecp_nistz256_add ecp_nistz256_sub ecp_nistz256_neg
                     ecp_nistz256_point_add ecp_nistz256_point_double
                     OPENSSL_cleanse memcpy memset __stack_chk_fail __stack_chk_guard].freeze

  def test_sae_c_calls_only_constant_time_routines_and_allocates_nothing
    object = File.join(@directory, 'sae.o')
    @runner.run([clang, *COMPILE_FLAGS, *libcrypto_flags(:cflags), '-c', File.join(ROOT, SAE), '-o', object],
                name: 'compile-sae', deadline: 120)
    record = @runner.run(['nm', '-u', object], name: 'nm-sae', deadline: 60)
    called = File.readlines(record.fetch('log'), chomp: true).map { _1.split.last.delete_prefix(SYMBOL_PREFIX) }
    assert_empty called - ALLOWED_CALLS
  end

  # sae.c's own control flow is the same for every secret: requests that differ in
  # their secret values and answer alike take the same edges of sae.c in the same
  # order, as the driver's coverage hooks count them.
  def test_no_edge_of_sae_c_depends_on_a_secret
    traced = build(File.join(ROOT, SAE), name: 'sae-traced', trace: true)
    secret_groups.each do |step, requests|
      answers = ask_all(requests, program: traced, trace: true)
      assert_equal 1, answers.map { _1.split.first }.uniq.size, "#{step}: the requests must answer alike"
      assert_equal 1, answers.map { _1[/trace .*/] }.uniq.size, "#{step}: the edges depend on a secret"
    end
  end

  # The trace's seeded fault: y's sign taken by a branch, as a direct
  # transcription of the map would, must show in the map's edges.
  def test_a_branch_on_a_secret_changes_the_trace
    branch = "\tif (flip)\n\t\tecp_nistz256_neg(w.y.v, w.y.v);\n\tw.out.y = w.y;\n"
    mutant = mutate("\tecp_nistz256_neg(w.neg_y.v, w.y.v);\n\tsae_select(flip, &w.out.y, &w.neg_y, &w.y, sizeof(w.out.y));\n",
                    branch, 'branch')
    answers = ask_all(secret_groups.fetch(:pt), program: build(mutant, name: 'mutant-branch', trace: true), trace: true)
    assert_equal ask_all(secret_groups.fetch(:pt)), answers.map { _1.sub(/ trace .*/, '') }
    refute_equal 1, answers.map { _1[/trace .*/] }.uniq.size
  end

  # No secret a step derived is left on the stack below its caller once it
  # returns: neither rand nor mask as limbs, nor PT's, PWE's or K's coordinates,
  # plain or in Montgomery form. Under a sanitizer the frames move, so it runs
  # only on a plain build.
  def test_no_secret_is_left_on_the_stack
    skip 'the frames move under a sanitizer' unless ENV.fetch('ERX_SANITIZERS', '').empty?

    pt = M.sswu(7)
    pwe = M.mul(1000, pt)
    rand = 0x1234567 * 2**200 + 99
    mask = 0x7654321 * 2**190 + 77
    peer = M.mul(5, pwe)
    k = M.mul(rand, M.add(M.mul(9, pwe), peer))
    requests = ["pt #{hashed(3)} #{hashed(4)}",
                "commit #{M.encode(pt)} #{scalar32(1000)} #{scalar32(rand)} #{scalar32(mask)}",
                "key #{M.encode(pwe)} #{scalar32(rand)} #{scalar32(9)} #{M.encode(peer)}"]
    secrets = [[*M.sswu(3), *M.add(M.sswu(3), M.sswu(4))], [rand, mask, *pwe], [rand, *k]]
    dump = File.join(@directory, 'stack.bin')
    ask_all(requests, dump: dump)
    File.binread(dump).bytes.each_slice(16_384).zip(secrets).each_with_index do |(area, values), index|
      text = area.pack('C*')
      left = values.flat_map { [_1, _1 * 2**256 % M::P] }.select { text.include?(little_endian(_1)) }
      assert_empty left, "request #{index} left a secret on the stack"
    end
  end

  # Each seeded fault, planted in a copy of sae.c, changes an answer above.
  def test_seeded_faults_fail
    pt = M.encode(M.sswu(7))
    x, y = M.decode(pt)
    off_curve = format('04%064x%064x', x, (y + 1) % M::P)
    seeds = {
      "\tok &= sae_zero_mask(w.g.v);\n" => '',
      "\t\tecp_nistz256_neg(w.element.y.v, w.element.y.v);\n" => '',
      "\tin_range &= ~sae_less_mask(&w.sum, &two);\n" => "\t(void)two;\n"
    }
    requests = ["key #{pt} #{scalar32(2)} #{scalar32(2)} #{off_curve}",
                "commit #{pt} #{scalar32(1)} #{scalar32(2)} #{scalar32(3)}",
                "commit #{pt} #{scalar32(1)} #{scalar32(2)} #{scalar32(M::R - 2)}"]
    expected = ask_all(requests)
    assert_equal ['badarg', "ok #{pt} #{scalar32(5)} #{M.encode(M.neg(M.mul(3, M.sswu(7))))}", 'retry'], expected
    seeds.each_with_index do |(original, replacement), index|
      mutant = build(mutate(original, replacement, index), name: "mutant-#{index}")
      refute_equal expected[index], ask_all([requests[index]], program: mutant).first, "seed #{index} survived"
    end
  end

  private

  # Requests of each step that differ in their secrets and answer alike; each
  # group mixes the cases a path that depends on a value would tell apart.
  def secret_groups
    us = [0, 1, 2, 3, 5, 7, 11, 13, M::P - 1, M::P + 3, 2**383 + 9]
    assert_equal 4, us.map { |u| sswu_branches(u % M::P) }.uniq.size, 'the map values miss a branch'
    pt = M.encode(M.sswu(7))
    other = M.encode(M.sswu(11))
    {
      pt: us.each_cons(2).map { |u1, u2| "pt #{hashed(u1)} #{hashed(u2)}" },
      commit: [[pt, 1, 2, 3], [other, M::R - 1, M::R - 2, M::R - 3], [pt, 5, M::R - 4, 7], [other, 2**255, 2**200, 3]]
        .map { |p, v, r, m| "commit #{p} #{scalar32(v)} #{scalar32(r)} #{scalar32(m)}" },
      retry: [[0, 5], [1, 5], [M::R, 5], [2**256 - 1, 5], [5, 0], [5, M::R], [M::R - 2, 2], [M::R - 2, 3]]
        .map { |r, m| "commit #{pt} #{scalar32(1)} #{scalar32(r)} #{scalar32(m)}" },
      key: [[pt, 2, 2, other], [other, M::R - 1, 3, pt], [pt, 2**255, M::R - 1, other],
            [M.encode(M.neg(M.decode(pt))), 9, 9, other]].map { |w, r, s, e| "key #{w} #{scalar32(r)} #{scalar32(s)} #{e}" }
    }
  end

  def hashed(value) = format('%096x', value)
  def little_endian(value) = [format('%064x', value)].pack('H*').reverse
  def scalar32(value) = format('%064x', value)

  def ask(request) = ask_all([request]).first

  def ask_all(requests, program: @program, trace: false, dump: nil)
    input = File.join(@directory, 'requests.txt')
    File.write(input, requests.map { "#{_1}\n" }.join)
    record = @runner.run([program, *('-t' if trace), *(['-d', dump] if dump), input], name: 'sae-driver', deadline: 120)
    lines = File.readlines(record.fetch('log'), chomp: true)
    assert_equal requests.size, lines.size
    lines
  end

  COMPILE_FLAGS = %w[-std=c17 -D_DEFAULT_SOURCE -Wall -Wextra -Werror -pedantic -O1 -g
                     -DOPENSSL_API_COMPAT=30000 -DOPENSSL_NO_DEPRECATED].freeze
  # The prefix the host's object files give a C name.
  SYMBOL_PREFIX = RUBY_PLATFORM.include?('darwin') ? '_' : ''

  # The driver over sae (sae.c or a mutant of it); with trace, sae alone is built with
  # the coverage hooks the driver's -t reads.
  def build(sae, name:, trace: false)
    sanitizers = ENV.fetch('ERX_SANITIZERS', '').split(',').reject(&:empty?)
    sanitize = sanitizers.empty? ? [] : ["-fsanitize=#{sanitizers.join(',')}", '-fno-omit-frame-pointer']
    flags = [*COMPILE_FLAGS, *sanitize, '-I', File.join(ROOT, 'otp/lib/crypto/c_src'), *libcrypto_flags(:cflags)]
    object = File.join(@directory, "#{name}.o")
    program = File.join(@directory, name)
    @runner.run([clang, *flags, *('-fsanitize-coverage=trace-pc-guard' if trace), '-c', sae, '-o', object],
                name: "compile-#{name}", deadline: 120)
    @runner.run([clang, *flags, object, File.join(ROOT, DRIVER), *libcrypto_flags(:libs), '-o', program],
                name: "build-#{name}", deadline: 120)
    program
  end

  def clang = ENV.fetch('ERX_CLANG', 'clang')

  # The host's libcrypto, OpenSSL 3 or later; the tree's 3.5.9 is built only for the target.
  def libcrypto_flags(kind)
    version = IO.popen(%w[pkg-config --modversion libcrypto], &:read).strip
    raise "the host test needs OpenSSL 3 or later through pkg-config, not '#{version}'" unless version.to_i >= 3

    IO.popen(['pkg-config', "--#{kind}", 'libcrypto'], &:read).split
  end

  # Which branches the map takes for u below p: whether g(x1) is a square, and
  # whether y is negated to take u's parity.
  def sswu_branches(u)
    t1 = M::Z * u * u % M::P
    m = (t1 * t1 + t1) % M::P
    x1 = m.zero? ? M::B * M.inv(M::Z * M::A % M::P) % M::P : (M::P - M::B) * M.inv(M::A) * (1 + M.inv(m)) % M::P
    square = M.rhs(x1).pow((M::P - 1) / 2, M::P) <= 1
    y = M.rhs(square ? x1 : t1 * x1 % M::P).pow((M::P + 1) / 4, M::P)
    [square, (y & 1) != (u & 1)]
  end

  def mutate(original, replacement, index)
    text = File.read(File.join(ROOT, SAE))
    raise "seed #{index} must edit exactly one place" unless text.scan(original).size == 1

    File.join(@directory, "mutant-#{index}.c").tap { File.write(_1, text.sub(original) { replacement }) }
  end

  def hmac(key, data) = OpenSSL::HMAC.digest('SHA256', key, data)

  # wlankey's two hashed values: HKDF-Extract with the SSID as salt, then
  # HKDF-Expand to 48 bytes under each label.
  def hashed_values(ssid:, password:, identifier:)
    seed = hmac(ssid, password + identifier)
    ['SAE Hash to Element u1 P1', 'SAE Hash to Element u2 P2'].map do |info|
      t1 = hmac(seed, "#{info}\x01".b)
      (t1 + hmac(seed, t1 + "#{info}\x02".b))[0, 48].unpack1('H*')
    end
  end

  # val from both addresses, the larger first, reduced to 1 to r - 1.
  def val(*addresses)
    data = addresses.sort.reverse.map { [_1].pack('H*') }.join
    scalar32(hmac("\0" * 32, data).unpack1('H*').to_i(16) % (M::R - 1) + 1)
  end

  # The keyseed under the zero salt, then the 802.11 KDF to 512 bits.
  def kck_and_pmk(k, context)
    keyseed = hmac("\0" * 32, [k].pack('H*'))
    blocks = [1, 2].map { |i| hmac(keyseed, [i].pack('v') + 'SAE KCK and PMK' + [scalar32(context)].pack('H*') + [512].pack('v')) }
    [blocks[0].unpack1('H*'), blocks[1].unpack1('H*')]
  end
end
