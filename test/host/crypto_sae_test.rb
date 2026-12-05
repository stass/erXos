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
# and 8.2. Seeded faults: the oct2point check skipped, the element not
# negated, and the scalar's check against 2 removed must each fail.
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

  # Each seeded fault, planted in a copy of sae.c, changes an answer above.
  def test_seeded_faults_fail
    pt = M.encode(M.sswu(7))
    x, y = M.decode(pt)
    off_curve = format('04%064x%064x', x, (y + 1) % M::P)
    seeds = {
      "\tif (EC_POINT_oct2point(c->group, out, in.data, in.size, c->bn) != 1)\n\t\treturn (SAE_BADARG);\n" =>
        "\t(void)EC_POINT_oct2point(c->group, out, in.data, in.size, c->bn);\n",
      ' || !EC_POINT_invert(c.group, el, c.bn))' => ')',
      ' || !sae_in_range(&c, s, 2)) {' => ') {'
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

  def hashed(value) = format('%096x', value)
  def scalar32(value) = format('%064x', value)

  def ask(request) = ask_all([request]).first

  def ask_all(requests, program: @program)
    input = File.join(@directory, 'requests.txt')
    File.write(input, requests.map { "#{_1}\n" }.join)
    record = @runner.run([program, input], name: 'sae-driver', deadline: 120)
    lines = File.readlines(record.fetch('log'), chomp: true)
    assert_equal requests.size, lines.size
    lines
  end

  def build(sae, name:)
    # The host's libcrypto, OpenSSL 3 or later; the tree's 3.5.9 is built only for the target.
    version = IO.popen(%w[pkg-config --modversion libcrypto], &:read).strip
    raise "the host test needs OpenSSL 3 or later through pkg-config, not '#{version}'" unless version.to_i >= 3

    flags = IO.popen(%w[pkg-config --cflags --libs libcrypto], &:read).split
    sanitizers = ENV.fetch('ERX_SANITIZERS', '').split(',').reject(&:empty?)
    sanitize = sanitizers.empty? ? [] : ["-fsanitize=#{sanitizers.join(',')}", '-fno-omit-frame-pointer']
    program = File.join(@directory, name)
    @runner.run([ENV.fetch('ERX_CLANG', 'clang'), '-std=c17', '-D_DEFAULT_SOURCE', '-Wall', '-Wextra', '-Werror',
                 '-pedantic', '-O1', '-g', '-DOPENSSL_API_COMPAT=30000', '-DOPENSSL_NO_DEPRECATED', *sanitize,
                 '-I', File.join(ROOT, 'otp/lib/crypto/c_src'), sae, File.join(ROOT, DRIVER), *flags, '-o', program],
                name: "build-#{name}", deadline: 120)
    program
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
