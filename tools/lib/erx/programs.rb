# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi'
require_relative 'bench_corpus'
require_relative 'bench_parts'
require_relative 'compiler_rt'
require_relative 'error'
require_relative 'fiasco'
require_relative 'generated_abi'
require_relative 'lvgl'
require_relative 'medium_boot'
require_relative 'native_root'
require_relative 'production_image'
require_relative 'qemu'
require_relative 'qemu_cells'
require_relative 'release_files'
require_relative 'runner'
require_relative 'session_domain'

module Erx
  # Native programs of root's session (docs/design-runtime.md, "Programs as ports";
  # docs/design-programs.md): erx_program:start/1 maps a program from the session's
  # release, runs it in a sub-space the session made, and gives its owner the program's
  # end. The suite's test image is the production image with the static programs
  # of test/guest/programs/ in the domain release's bin/ (PROGRAMS), each a musl program
  # whose entry, program_task.c, stops its space with main's return, and the posix
  # benchmark's toybox and a small corpus at /bench (BenchParts.build). It keeps the
  # development manifest's session template, so the console logs root in at boot and
  # root's session, root_1, takes the line; it boots without a disk, since nothing here
  # reads /data.
  #
  # At root_1's Erlang shell each case (cases) is one expression, whose answer names it:
  # * exit42 ends by itself and its owner gets {exit_status, 42};
  # * fault loads from the null page, and the fault ends it with ERX_EXIT_SIGNAL plus
  #   SIGSEGV, which erx_prog:status/1 reads as {signaled, sigsegv};
  # * args, started with no descriptors, finds what its startup message gave it, every
  #   descriptor call EBADF, munmap's own checks EINVAL and PROT_EXEC in mmap and mprotect
  #   ENOTSUP (test/guest/programs/args.c),
  #   and a start naming a window buffer's lease the session does not hold answers
  #   {error, einval}: the take's refusal (docs/design-display.md, "A buffer in a
  #   program");
  # * spin runs until port_close/1, which stops its space and reports nothing, since the
  #   port is gone (erx_program_core.c, ERX_PROGRAM_CLOSE): the close answers true, the
  #   port goes down, and no message of it follows;
  # * spin_band runs several spin programs, each spinning its one thread, in
  #   the app band, while root_1's echo, in the interactive band, waits no more than one
  #   quantum (band_expression);
  # * many runs MANY_RUNS rounds, one after another, each an exit42 that reports 42 and a
  #   spin that port_close/1 ends, each port down before the next program starts. Every
  #   program holds two of the gate worker's registrations (ERX_GATE_SINKS, two for each
  #   of programs_quota) while it lives, and its port one of the driver's open ports
  #   until it closes, so a registration or a count either end fails to give back makes
  #   a start past the quota fail. What else a start makes (budget, group, IRQ object, capability slots)
  #   must be given back too, though 2 * MANY_RUNS programs need not exhaust it;
  # * lvgl starts erx-lvgl, LVGL's renderer cross-built from the submodule
  #   (Lvgl::Program) and shipped as bin/erx-lvgl, with no descriptors: liberx takes its
  #   startup message, main runs LVGL's setup, and the map of descriptor 3, the window's
  #   buffer, which the start did not give, ends it with status 1 (display/lvgl/erx_lvgl.c).
  # * pipe_hand and install give a program a pipe write end as the pipe NIF's hand-off
  #   (docs/design-pipes.md, "Hand-offs"), the shell's process standing in for the program's
  #   handler: it makes the program's holder entry, a lane and an unbound doorbell, and the
  #   hand-off of their copies. pipe_hand names it in start/1's fds, and exit42 runs and ends
  #   with 42 only when the driver took it for that program. install hands one to a running
  #   spin with install/2: another process is refused, the owner gets the descriptor with
  #   the copies' values, a second take of the number is refused, and once the port is closed
  #   and the shell drops its own hold the entry is gone, so a new one can be made, which
  #   only the port's release of its hold allows. hand_twice names one hand-off in two fds,
  #   whose second take is refused, and the start fails with einval; hold_kept fails a
  #   second start under a running program's pid, after which an install into the running
  #   program still succeeds, since only the port that took the hold lets it go.
  #   install_refused makes an install fail at the bind, with a doorbell already bound to
  #   another program's group: the program keeps running, and none of the refused
  #   install's copies took a place in its table.
# * poll, sigign, sigdfl and dup run pipeio (test/guest/programs/pipeio.c) with a hand-off
#   of a write end of a pipe that has no read end at descriptor 3: poll answers
#   POLLOUT|POLLHUP for it, POLLNVAL, EINVAL past the table's size and 0 at a timeout; with
#   SIGPIPE ignored the write fails with EPIPE, and under its default action the write ends
#   the program with ERX_EXIT_SIGNAL plus SIGPIPE, 269; dup, dup2, dup3, fcntl and the
#   generic ioctls answer on the end and its dups as FreeBSD does.
# * pipe runs pipeio under a handler, whose pipe and pipe2 make pipes on the program's
#   requests (test/guest/programs/pipeio.c). ENFILE at the session's quota is tested on
#   the host: the quota by test/erlang/erx_pipe_tests.erl, the handler's reply by
#   erx_prog_handler_core_tests.erl and its errno by test/host/prog_fd_test.rb.
# * fileio runs test/guest/programs/fileio.c under a handler over the session's /tmp: its
#   open, write, read, dup and close reach the handler as file requests, the bytes cross
#   the data area; it then reads the file back with fstat, lseek, read and pread, checking
#   its size and bytes and that its st_blksize is a data slot's bytes, and it ends with 0.
# * mapfile runs test/guest/programs/mapfile.c over the session's /tmp: musl reads a time
#   zone file the program wrote through __map_file, a private map, so tzset gives its zone;
#   a private map holds the file as of the map, MAP_SHARED of the file is ENODEV and PROT_EXEC
#   ENOTSUP (docs/design-programs.md, "Shared libraries and mappings of files"), and it
#   ends with 0.
# * namecalls runs pathcalls' steps 39 to 43 twice, below /tmp/namecalls by absolute paths
#   and below namecalls by paths relative to the working directory /tmp, and counts every
#   file request the handler takes: mkdir, symlink, readlink, link, rename, access,
#   chmod, truncate, utimes, unlink and rmdir that land on /tmp go through the gate, and
#   the core answers each in its step, so the count is 0 both ways
#   (docs/design-file-requests.md, "Counting tests" and "The handler's places").
# * receiver_ended runs test/guest/programs/heldio.c, whose fstat of a descriptor its spec
#   names is a record carried to its port's owner, under a stand-in owner that takes it
#   and exits without an answer; the comment at the case says what it proves.
# * stdio runs fileio with two paths twice: each time it copies 768 KiB of a file the shell
#   wrote to another through musl's stdio in parts of 4 KiB, the copy reads back the same,
#   and the shell counts the file requests the handler takes, by a call trace of
#   erx_prog_handler_core:from_program/2 read after erlang:trace_delivered/1. The first
#   copy names absolute paths in /tmp, which the file core answers through the gate, so
#   the opens, the reads, the writes, the fstats and the closes reach the session's Erlang
#   0 times (docs/design-file-requests.md, "Counting tests"). The second names the same
#   files relative to its working directory, /tmp, which the core keeps, so those opens
#   too go through the gate and the copy reaches the handler with no file request
#   (docs/design-file-requests.md, "The working directory has one keeper, the core").
# * untar runs the posix benchmark's toybox tar (BenchParts, in the release's bin/) on
#   an archive in the release's /bench of UNTAR_DIRS directories of UNTAR_FILES files,
#   made as the benchmark's corpus is (BenchCorpus), into /tmp/untar from the working
#   directory /, as the benchmark's untar row does; every file comes out the same, and
#   the shell counts every request the handler takes of the program, whatever its kind
#   (a file call, a seek, a chdir), by stdio's call trace, one for each channel request
#   (liberx's erx_prog_channel_request), and fails above UNTAR_REQUESTS
#   (docs/design-file-requests.md, "Counting tests").
# * release_tree runs the release's toybox find over /bench/tree, which opens, lists and
#   stats each of the release's directories there, and toybox grep -rq over it, which
#   opens and reads each of its files, a file's first open checked as the session's file
#   thread steps it; find ends with 0 and grep, matching nothing, with 1, and the shell
#   counts 0 requests the handler takes of each, by untar's call trace
#   (docs/design-file-requests.md, "Fixed trees" and "Counting tests").
# * untar_size writes an archive whose member's size is UNTAR_SIZE to /tmp and runs the
#   same tar on it, which exits with status 1, a bad header, rather than faulting.
# * untar_sparse and untar_oldsparse run the same tar on an archive whose sparse map
#   overflows, a GNU sparse member's pair of offset and length and an old GNU sparse
#   map's count (see untar_sparse_archive and untar_oldsparse_iodata); tar exits with
#   status 1 rather than faulting, the first member keeps only the byte before the
#   overflowing pair, and the second archive's members are not extracted.
# * tmppool runs tmppool three times over /tmp/pool: see the case.
# * pathcalls runs test/guest/programs/pathcalls.c over the session's /tmp, started with
#   umask 077: umask answers 077 and then the mask it set, its permission bits alone, so
#   its mkdir and open create under 022; its mkdir, stat, lstat, rename, unlink, rmdir,
#   remove, access, chmod and truncate are path
#   requests the handler resolves over the program's namespace, and its fsync, fdatasync,
#   ftruncate and fchmod requests on an open, each answered as FreeBSD answers it, and it
#   ends with 0.
# * idlookup runs test/guest/programs/idlookup.c: musl finds nobody, user and group 65534,
#   by name and by number, answers 0 with a NULL result for a name or number neither
#   /etc/passwd nor /etc/group lists, and gives getgrouplist the user's group and those
#   /etc/group lists the user in, all from the two files alone with no socket call;
#   getuid and its relatives answer the session principal's number, never 0, which
#   /etc/passwd lists with its group; and it ends with 0 (docs/design-programs.md, "Users
#   and files").
# * tmpcore runs no program: the shell's own Erlang stats, chmods, links, opens and
#   closes in /tmp through prim_file's core kind and through a read-only bind of it, and
#   answers the checks whose answer is not stock's or FreeBSD's.
# * dirio runs test/guest/programs/dirio.c within /tmp and /tmp/dirio/m: it lists
#   /tmp/dirio, whose m the mount point hides and lists after the server's entries, seeks
#   back with telldir and seekdir, lists again after rewinddir, lists the empty root /,
#   which holds tmp, and lists /bin, the release's, which holds dirio, each entry with an
#   inode of its own that a stat of it gives; m lists with the inode a stat of it gives,
#   not 0; a path from /tmp/dirio's open, the core's like every directory's, opens a
#   and stats sub; and it ends with 0.
# * dirio_tmp runs dirio on /tmp/diriot alone, which holds a, b and sub and no mount
#   point: it lists, seeks and rewinds it, opens a and stats sub from its open, fchdirs
#   to it and stats b, and ends with 0; the session's file core answers every call but a
#   stat of "../../bin" from its open, the release's /bin, which reaches the handler with
#   the open as its base ("../..", the release's root, is the core's), so the shell counts
#   1 request the handler takes, by the call trace untar's count uses
#   (docs/design-file-requests.md, "Descriptions" and "Counting tests").
# * spawn runs test/guest/programs/spawnio.c with the right to start commands: it starts
#   itself by its absolute path, /bin/spawnio, with a file action that dup2s a pipe end, as
#   a two-program pipeline, and as a child it kills, and waits for each; by posix_spawnp of
#   its bare name, found in /bin, with its output on a file an addopen creates and
#   truncates and an addclose of a descriptor it holds; and it is refused /bin/ls, an
#   Erlang command, with ENOEXEC and a file that may not run with EACCES; it starts itself
#   with a 100 KiB argument, a request liberx streams past its ring; it starts itself busy,
#   making 1,000 requests with a byte to a pipe after each, and finds fewer than half the
#   bytes in the pipe when posix_spawn returns, so the reply did not wait for the child's
#   work; it starts echo with its output on its own open of a /tmp file, a core open the
#   child shares, and finds echo's line between its own writes, at one offset; and it ends
#   with 0 (docs/design-programs.md, "Starting a program").
  # The shell then answers node() again.
  #
  # The programs are file entries, so the backend copies their segments into the space
  # (erx_fiasco_task_image_map_body); a program of image kind, whose code its slice
  # shares, is not run here.
  module Programs
    # Each program by its name in the session's release, domains/erxos/bin/<name>
    # (ProductionImage.program_entry), and the source it is built from. erx-lvgl joins
    # them there as the toolkit's program, which every release that holds erx_ui carries
    # (ProductionImage.toolkit_parts); the image carries the client script, TOOLKIT_BOOT,
    # for it, which no domain of the suite boots.
    PROGRAMS = %w[exit42 fault spin args bigargs note pipeio fileio mapfile heldio pathcalls dirio rcio spawnio tmppool idlookup].to_h { |name| [name, "test/guest/programs/#{name}.c"] }.freeze
    TOOLKIT_BOOT = ProductionImage.domain_boot('client')
    # The untar case's archive, BenchCorpus's shape made small: UNTAR_DIRS directories of
    # UNTAR_FILES files, so UNTAR_DIRS * (UNTAR_FILES + 1) members. UNTAR_REQUESTS is the
    # most requests of any kind the extraction may take of the handler, whatever the
    # member count: one stat each of /etc/passwd and /etc/group, which toybox makes at
    # most once a second (toybox/lib/lib.c, bufstale), and the calls made once a run,
    # opening and reading those two files among them.
    UNTAR_DIRS = 3
    UNTAR_FILES = 4
    UNTAR_REQUESTS = 13
    # The untar_size case's size field: base-256 (the first byte's high bit set), 2^64 - 512,
    # past LLONG_MAX, so -512 where tar keeps a size. A tar that took it would skip back
    # 512 bytes from the archive's first header, before its block buffer, and fault on the
    # next header's read; tar refuses it as a bad header.
    UNTAR_SIZE = "\x80\0\0\0\xff\xff\xff\xff\xff\xff\xfe\0".b.freeze
    # Where a GNU sparse member's map starts in its header's prefix field: byte 386 of the
    # header, the field's byte 41.
    UNTAR_SPARSE_MAP_AT = 386 - 345
    # How much archive the untar_sparse case's member is followed by: more than tar's
    # 64 KiB block buffer, so a tar that skipped back over it would leave the buffer.
    UNTAR_SPARSE_TAIL = 1 << 20
    # How many bytes of data the untar_oldsparse case's member has, all of them its map.
    UNTAR_MAP_BYTES = 1 << 20
    # How many rounds many runs: more than the 32 programs the gate worker's 64
    # registrations hold at once, for each way a program ends.
    MANY_RUNS = 50
    # How many programs receiver_ended starts, each leaving a record unanswered: one more
    # than the images a session's core holds at once, so the last start is refused unless
    # a receiver's end frees its image. Each start is allowed a second of the case's time.
    HELD_RUNS = ABI::Generated::CODEC.constant('session_file_images') + 1
    # How long an expression waits for a program's message, its port's end or its
    # credit's admission of a reply, in milliseconds.
    WAIT_MS = 10_000
    NODE = "node().\r"
    ROOT_NODE = 'root_1@erxos'
    # The startup message's uid of a program a case starts through erx_program:start/1,
    # which no handler fills: the number of root, root_1's principal, as its handler gives it.
    UID = 1

    # A case: what is typed at root_1's Erlang shell, the answer it must print, and how
    # long the answer may take, in seconds.
    Case = Data.define(:name, :expression, :answer, :seconds)

    module_function

    # Typed at the shell as one line: an expression written over several lines here, so
    # it reads as Erlang, then joined with single spaces.
    def line(erlang) = "#{erlang.split.join(' ')}\r"

    # erx_program:start/1's spec for the program bin/<name> as pid, its own process group,
    # with the rest of what its startup message carries; each keyword is an Erlang term.
    def spec(name, pid, **rest) = start_spec(name, "pid => #{pid}, ppid => 1, pgid => #{pid}, uid => #{UID}, ", **rest)

    # erx_prog_handler:start/1's spec for the program bin/<name>, which names no process
    # id, parent or group: the session's command server gives them.
    def handler_spec(name, **rest) = start_spec(name, '', **rest)

    # The untar_size case's archive: one member of a type tar skips, 'Z', of size
    # UNTAR_SIZE, and the archive's two zero blocks.
    def untar_size_archive
      BenchCorpus.header('member', size_field: UNTAR_SIZE, mode: 0o644, type: 'Z') + ("\0" * (2 * BenchCorpus::BLOCK))
    end

    # The untar_sparse case's archive: a GNU sparse member ('S') of one byte whose map has
    # two pairs of offset and length, (0, 1) and (0, LLONG_MAX), the last base-256, then
    # UNTAR_SPARSE_TAIL bytes of archive. Each pair ends within LLONG_MAX, but the second
    # length and the byte the first used add up past it: a tar that added them took the
    # sum as negative, so in range, copied the rest of the archive into the member and
    # skipped back by what it copied past the member's size, before its block buffer. tar
    # refuses the second pair, so the member keeps its one byte.
    def untar_sparse_archive
      map = [0, 1, 0].map { |value| tar_octal(value) }.join + "\x80\0\0\0".b + [(2**63) - 1].pack('Q>')
      BenchCorpus.header('sparse', size_field: tar_octal(1), mode: 0o644, type: 'S',
                                   prefix: ("\0" * UNTAR_SPARSE_MAP_AT) + map) +
        'x'.ljust(BenchCorpus::BLOCK, "\0") + ("\0" * UNTAR_SPARSE_TAIL)
    end

    # The untar_oldsparse case's archive as the Erlang iodata that writes it: a pax header
    # ('x') whose GNU.sparse.realsize marks the next member as an old GNU sparse file, and
    # that member ('0'), whose UNTAR_MAP_BYTES of data are its map in decimal: a count of
    # pairs, 2^32 - 1, and then newlines, each ending an empty entry. A tar that kept the
    # count in an int took it as -1, allocated room for no entries and stored each
    # newline's entry past the allocation and went on to the member after it, 'after';
    # tar refuses the count, which no int of entries holds, and extracts neither member.
    def untar_oldsparse_iodata
      body = " GNU.sparse.realsize=1\n"
      record = "#{body.bytesize + 2}#{body}"
      count = ((1 << 32) - 1).to_s
      after = BenchCorpus.header('after', size_field: tar_octal(1), mode: 0o644, type: '0') +
              'y'.ljust(BenchCorpus::BLOCK, "\0")
      head = BenchCorpus.header('PaxHeader', size_field: tar_octal(record.bytesize), mode: 0o644, type: 'x') +
             record.ljust(BenchCorpus::BLOCK, "\0") +
             BenchCorpus.header('oldsparse', size_field: tar_octal(UNTAR_MAP_BYTES), mode: 0o644, type: '0') + count
      "[#{erlang_binary(head)}, binary:copy(<<\"\\n\">>, #{UNTAR_MAP_BYTES - count.bytesize}), " \
        "#{erlang_binary(after + ("\0" * (2 * BenchCorpus::BLOCK)))}]"
    end

    # value as a 12-byte tar number field: octal, NUL-ended.
    def tar_octal(value) = format("%011o\0", value)

    # bytes as an Erlang binary expression, short enough to type: each run of zeros a
    # 0:N/unit:8 segment, every other byte an integer.
    def erlang_binary(bytes)
      runs = bytes.b.scan(/\0+|[^\0]+/n).map { |run| run.start_with?("\0") ? "0:#{run.bytesize}/unit:8" : run.bytes.join(',') }
      "<<#{runs.join(',')}>>"
    end

    def start_spec(name, ids, argv: "[<<\"#{name}\">>]", env: '[]', cwd: '<<"/">>', umask: '8#022', sigmask: '[]',
                   fds: '[]', spawn: 'false')
      "\#{#{ids}image => <<\"bin/#{name}\">>, argv => #{argv}, env => #{env}, " \
        "cwd => #{cwd}, spawn => #{spawn}, sigmask => #{sigmask}, sigignore => [], umask => #{umask}, fds => #{fds}}"
    end

    # Each case's expression is a fun applied at once, so no case binds a shell variable
    # another sees. A start the driver refused, or an answer other than the one awaited,
    # shows in the case's answer instead of a timeout alone. fault_answer is fault's
    # (Run#fault_answer).
    # A hand-off of a write end of pipe 9 for program pid, made by the calling process as its
    # handler, which first makes the program's holder entry unless holder is false: its
    # descriptor, with the copies written {hand, I}, bound to D, and its number to H, each
    # variable's name ending in suffix. rights gives a ring's and a reader page's handle rights.
    # Each case drops the holder entry it made once its program has ended: the command
    # server gives later handler starts the same pids, and a start whose pid still has a
    # holder is refused einval (erx_prog_handler_core's holder_errno).
    def hand_off(pid, rights, suffix: '', holder: true)
      "#{holder ? "ok = erx_pipe_nif:program_holder(#{pid}), " : ''}" \
        "{ok, Ring#{suffix}, RPage#{suffix}} = erx_pipe_nif:make_lane(65536), " \
        "{ok, Bell#{suffix}} = erx_pipe_nif:make_bell({program, #{pid}}, 9, 1), " \
        "{ok, [H#{suffix}]} = erx_pipe_nif:hand_make(#{pid}, [{[{Ring#{suffix}, #{rights.fetch(:ring)}}, " \
        "{RPage#{suffix}, #{rights.fetch(:rpage)}}], {Bell#{suffix}, (9 bsl 32) bor 1}}]), " \
        "D#{suffix} = {pipe, write, {9, 1}, \#{wend => 1, ring => {hand, 1}, rpage => {hand, 2}, size => 65536, readers => []}},"
    end

    def cases(fault_answer:, rights:)
      # The release's own files, as the session's runtime reads them: a program entry
      # 0555 with its own size, a boot script of the same bin/ 0444, and the programs
      # /bin lists (erx_shell_namespace:release_programs/1) are by that mode alone.
      # file_info's size is its second element, its mode its eighth.
      [Case.new(name: 'release_modes', seconds: 60, answer: '{release_modes,365,true,292,true,false}',
                expression: line(<<~ERLANG)),
         (fun() ->
            {ok, Names} = file:list_dir("/bin"),
            [Boot | _] = [N || N <- Names, lists:suffix(".boot", N)],
            {ok, P} = file:read_file_info("/bin/exit42"),
            {ok, B} = file:read_file_info("/bin/" ++ Boot),
            {ok, Bytes} = file:read_file("/bin/exit42"),
            Listed = erx_shell_namespace:release_programs("/bin"),
            {release_modes, element(8, P) band 8#777, element(2, P) =:= byte_size(Bytes),
             element(8, B) band 8#777, lists:member(<<"exit42">>, Listed),
             lists:member(list_to_binary(Boot), Listed)}
          end)().
       ERLANG
       Case.new(name: 'e2big', seconds: 60, answer: '{e2big,{error,e2big}}', expression: line(<<~ERLANG)),
         (fun() -> {e2big, erx_program:start(#{spec('args', 6, argv: '[binary:copy(<<"a">>, 131072)]')})} end)().
       ERLANG
       Case.new(name: 'pipe_hand', seconds: 60, answer: '{pipe_hand,42}', expression: line(<<~ERLANG)),
         (fun() ->
            #{hand_off(21, rights)}
            P = erx_program:start((#{spec('exit42', 21)})\#{fds => [{3, {pipe_hand, H, D}}]}),
            Result = receive {P, {exit_status, S}} -> {pipe_hand, S} after #{WAIT_MS} -> {pipe_hand, P} end,
            erx_pipe_nif:holder_drop(21),
            Result
          end)().
       ERLANG
       # A start naming the same hand-off twice takes it once and is refused at the second
       # take, so it fails whole with einval and lets go what it took.
       Case.new(name: 'hand_twice', seconds: 60, answer: '{hand_twice,{error,einval}}', expression: line(<<~ERLANG)),
         (fun() ->
            #{hand_off(23, rights)}
            Failed = erx_program:start((#{spec('exit42', 23)})\#{fds => [{3, {pipe_hand, H, D}}, {4, {pipe_hand, H, D}}]}),
            erx_pipe_nif:holder_drop(23),
            {hand_twice, Failed}
          end)().
       ERLANG
       # A failed start of another port naming a running program's pid lets go nothing of
       # that program's hold, which only the port that took it releases: an install into the
       # running program still succeeds.
       Case.new(name: 'hold_kept', seconds: 60, answer: '{hold_kept,{error,einval},ok}', expression: line(<<~ERLANG)),
         (fun() ->
            #{hand_off(24, rights)}
            P = erx_program:start((#{spec('spin', 24)})\#{fds => [{3, {pipe_hand, H, D}}]}),
            Failed = erx_program:start(#{spec('nosuch', 24)}),
            #{hand_off(24, rights, suffix: '2', holder: false)}
            Installed = case erx_program:install(P, {pipe_hand, H2, D2}) of
                          {ok, _} -> ok;
                          Refused -> Refused
                        end,
            R = erlang:monitor(port, P),
            true = port_close(P),
            receive {'DOWN', R, port, P, _} -> ok after #{WAIT_MS} -> timeout end,
            erx_pipe_nif:holder_drop(24),
            {hold_kept, Failed, Installed}
          end)().
       ERLANG
       # The handler path (erx_prog_handler): the shell's process, as a session process
       # starter, makes a pipe and starts exit42 with the pipe's write end as descriptor 3.
       # The handler asks the pipe server for the program's end and starts the program,
       # and its end is the 'DOWN' of the monitor start/1 answered (a handler that ends
       # without a status reads as {lost, Reason}); once the shell has closed its own
       # write end, its read end reads the end of the stream only after the program's end
       # is gone, which the pipe NIF reports once the handler and the port have both let
       # the program go.
       Case.new(name: 'handler', seconds: 60, answer: '{handler,{exited,42},eof}', expression: line(<<~ERLANG)),
         (fun() ->
            {ok, R, W} = erx_pipe_srv:pipe(),
            {ok, H, Monitor, []} = erx_prog_handler:start((#{handler_spec('exit42')})\#{fds => [{3, {pipe, W}}]}),
            ok = erx_pipe_srv:close(W),
            Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
            {handler, Status, erx_pipe_srv:read(R, 16, #{WAIT_MS})}
          end)().
       ERLANG
       Case.new(name: 'install', seconds: 60, answer: '{install,{error,einval},ok,{error,einval},ok}',
                expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec('spin', 22)}),
            #{hand_off(22, rights)}
            Self = self(),
            spawn(fun() -> Self ! {other, erx_program:install(P, {pipe_hand, H, D})} end),
            Other = receive {other, O} -> O after #{WAIT_MS} -> timeout end,
            Owner = case erx_program:install(P, {pipe_hand, H, D}) of
                      {ok, {pipe, write, {9, 1}, \#{ring := V1, rpage := V2}}} when is_integer(V1), is_integer(V2),
                                                                                    V1 =/= V2 -> ok;
                      Installed -> Installed
                    end,
            Again = erx_program:install(P, {pipe_hand, H, D}),
            R = erlang:monitor(port, P),
            true = port_close(P),
            receive {'DOWN', R, port, P, _} -> ok after #{WAIT_MS} -> timeout end,
            ok = erx_pipe_nif:holder_drop(22),
            Gone = erx_pipe_nif:program_holder(22),
            erx_pipe_nif:holder_drop(22),
            {install, Other, Owner, Again, Gone}
          end)().
       ERLANG
       # An install whose bind is refused fails before any copy reaches the program, which
       # keeps running: the end's doorbell, bound to spin 25's group by its install, cannot
       # move to spin 26's. The proof that no copy went is where the next install's copies
       # land: the table gives each copy its lowest free place, so a good install after the
       # refused one starts just past the good install before it (Gap 1), and a refused
       # install that left its two copies in the table pushes it two further (Gap 3).
       Case.new(name: 'install_refused', seconds: 60, answer: '{install_refused,error,1,running}',
                expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec('spin', 25)}),
            #{hand_off(25, rights)}
            {ok, _} = erx_program:install(P, {pipe_hand, H, D}),
            #{hand_off(26, rights, suffix: 'a')}
            P2 = erx_program:start(#{spec('spin', 26)}),
            receive after 200 -> ok end,
            {ok, {pipe, write, _, \#{rpage := Before}}} = erx_program:install(P2, {pipe_hand, Ha, Da}),
            {ok, [H2]} = erx_pipe_nif:hand_make(26, [{[{Ring, #{rights.fetch(:ring)}}, {RPage, #{rights.fetch(:rpage)}}],
                                                      {Bell, (9 bsl 32) bor 1}}]),
            Failed = case erx_program:install(P2, {pipe_hand, H2, D}) of
                       {error, _} -> error;
                       Installed -> Installed
                     end,
            #{hand_off(26, rights, suffix: 'b', holder: false)}
            Gap = case erx_program:install(P2, {pipe_hand, Hb, Db}) of
                    {ok, {pipe, write, _, \#{ring := After}}} -> After - Before;
                    Refused -> Refused
                  end,
            Running = receive {P2, {exit_status, S}} -> S after 0 -> running end,
            Close = fun(Port) ->
                      R = erlang:monitor(port, Port),
                      catch port_close(Port),
                      receive {'DOWN', R, port, Port, _} -> ok after #{WAIT_MS} -> timeout end
                    end,
            Close(P), Close(P2),
            erx_pipe_nif:holder_drop(25), erx_pipe_nif:holder_drop(26),
            {install_refused, Failed, Gap, Running}
          end)().
       ERLANG
       # The raw path: start/1's steps by hand, with a relative working directory that
       # start/1's builder refuses and liberx must refuse before main. A reply on a slot
       # that holds no request is a send the driver refuses whole, with einval.
       Case.new(name: 'startup', seconds: 60, answer: '{startup,{error,einval},ok,<<"ok">>,127}', expression: line(<<~ERLANG)),
         (fun() ->
            P = open_port({spawn_driver, "erx_program 7 0 4096 4 0 0 0 0 0 0 0 " ++ " 0 bin/args"}, [binary]),
            <<"ok", D:64, G:64>> = port_control(P, 1, []),
            F = {erx_start, 1, \#{pid => 7, ppid => 1, pgid => 7, argv => [<<"args">>], env => [],
                                 cwd => <<"home/u">>, spawn => false, sigmask => [], sigignore => [],
                                 umask => 8#022, uid => #{UID}, data_area => {D, 4}, file_gate => G, fds => []}},
            {startup, erx_program:send(P, {erx_prog, 1, 3, ok}), erx_program:send(P, F), port_control(P, 3, []),
             receive {P, {exit_status, S}} -> S after #{WAIT_MS} -> timeout end}
          end)().
       ERLANG
       # A core share the file core refuses fails the start with the core's own errno: an
       # image label no image has holds no open, so the share answers ebadf, as a share past
       # the programs' pool answers enfile, never einval.
       Case.new(name: 'share_refused', seconds: 60, answer: '{share_refused,{error,ebadf}}', expression: line(<<~ERLANG)),
         (fun() -> {share_refused, erx_program:start(#{spec('args', 13, fds: '[{0, {core_share, 1 bsl 63, 1 bsl 32}}]')})} end)().
       ERLANG
       Case.new(name: 'args', seconds: 60, answer: '{args,0}', expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec('args', 5, argv: '[<<"args">>, <<"one">>, <<"two words">>]',
                                         env: '[<<"HOME=/home/u">>, <<"TERM=vt100">>]', cwd: '<<"/home/u">>',
                                         umask: '8#027', sigmask: '[sigterm]')}),
            receive {P, {exit_status, S}} -> {args, S} after #{WAIT_MS} -> {args, timeout, P} end
          end)().
       ERLANG
       # bigargs runs under a handler, which answers the probes of itself that make the
       # session ring its doorbell (test/guest/programs/bigargs.c).
       Case.new(name: 'bigargs', seconds: 60, answer: '{bigargs,{exited,0}}', expression: line(<<~ERLANG)),
         (fun() ->
            {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec('bigargs', argv: '[<<"bigargs">>, binary:copy(<<"x">>, 130000)]')}),
            Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
            {bigargs, Status}
          end)().
       ERLANG
       # Lease 5 names no window buffer this session holds, so the start's take refuses it.
       Case.new(name: 'no_lease', seconds: 60, answer: '{no_lease,{error,einval}}', expression: line(<<~ERLANG)),
         (fun() -> {no_lease, erx_program:start(#{spec('args', 18, fds: '[{3, {mem, 5, 1}}]')})} end)().
       ERLANG
       # The note program writes one record of its own (test/guest/programs/note.c), and the
       # driver ends it with 256 + SIGSYS: a notice holding an atom no image has, which the
       # safe decode refuses without making it, so the atom count is unchanged; a record cut
       # short; and a notice the driver never made due.
       Case.new(name: 'note_atom', seconds: 60, answer: '{note_atom,268,0}', expression: line(<<~ERLANG)),
         (fun() ->
            N = erlang:system_info(atom_count),
            P = erx_program:start(#{spec('note', 9, argv: '[<<"note">>, <<"atom">>]')}),
            receive {P, {exit_status, S}} -> {note_atom, S, erlang:system_info(atom_count) - N}
            after #{WAIT_MS} -> {note_atom, timeout, P} end
          end)().
       ERLANG
       Case.new(name: 'note_bad', seconds: 60, answer: '{note_bad,268}', expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec('note', 10, argv: '[<<"note">>, <<"bad">>]')}),
            receive {P, {exit_status, S}} -> {note_bad, S} after #{WAIT_MS} -> {note_bad, timeout, P} end
          end)().
       ERLANG
       Case.new(name: 'note_undue', seconds: 60, answer: '{note_undue,268}', expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec('note', 11, argv: '[<<"note">>, <<"undue">>]')}),
            receive {P, {exit_status, S}} -> {note_undue, S} after #{WAIT_MS} -> {note_undue, timeout, P} end
          end)().
       ERLANG
       # A request on a free slot reaches the port's owner as {erx_channel, Port, Frame}, and
       # the owner's stop then ends the waiting program with the status it gives.
       Case.new(name: 'note_request', seconds: 60, answer: '{note_request,{erx_prog,1,0,getpid},ok,268}',
                expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec('note', 15, argv: '[<<"note">>, <<"request">>]')}),
            F = receive {erx_channel, P, Frame} -> Frame after #{WAIT_MS} -> timeout end,
            {note_request, F, erx_program:stop(P, anchor, 268),
             receive {P, {exit_status, S}} -> S after #{WAIT_MS} -> timeout end}
          end)().
       ERLANG
       # Every frame the program wrote before its end is judged before the end is: the program
       # writes a request on each of the 16 slots and a 17th on slot 0, which is busy, rings
       # nothing and faults, so the driver first reads them with the fault's record in hand,
       # past its allowance of 16 records a run. It delivers 16 and refuses the 17th before it
       # takes the fault, so the end reports 256 + SIGSYS; a driver that took the fault at its
       # allowance, with the 17th unread, would report SIGSEGV's status.
       Case.new(name: 'note_burst', seconds: 60, answer: '{note_burst,16,268}', expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec('note', 16, argv: '[<<"note">>, <<"burst">>]')}),
            S = receive {P, {exit_status, X}} -> X after #{WAIT_MS} -> timeout end,
            Count = fun C(N) -> receive {erx_channel, P, {erx_prog, 1, _, getpid}} -> C(N + 1) after 0 -> N end end,
            {note_burst, Count(0), S}
          end)().
       ERLANG
       # Frames and an end after the owner is gone: a process starts the program, unlinks from
       # its port and exits, so the port outlives its owner, and no other process can become
       # the owner, since the driver refuses port_connect/2. The program writes a request on
       # each of the 16 slots, a 17th the credit refuses, and faults (note's burst); the driver
       # reads each, drops every frame it delivers once the owner is gone, ends the program at
       # the 17th, drops its end and closes the port. The starter exits right after the start,
       # usually before the program's first thread runs; which frames, or whether the end,
       # reach it before it exits does not change the answer: the port closes by itself.
       Case.new(name: 'owner_gone', seconds: 60, answer: '{owner_gone,closed}', expression: line(<<~ERLANG)),
         (fun() ->
            Self = self(),
            {B, M} = spawn_monitor(fun() ->
                                       P0 = erx_program:start(#{spec('note', 14, argv: '[<<"note">>, <<"burst">>]')}),
                                       unlink(P0),
                                       Self ! {started, P0}
                                   end),
            P = receive {started, Q} -> Q after #{WAIT_MS} -> timeout end,
            receive {'DOWN', M, process, B, _} -> ok after #{WAIT_MS} -> ok end,
            Closed = fun W(T) when T > 0 ->
                             case erlang:port_info(P) of
                                 undefined -> closed;
                                 _ -> receive after 10 -> W(T - 10) end
                             end;
                         W(_) -> timeout
                     end,
            Gone = Closed(#{WAIT_MS}),
            {owner_gone, Gone}
          end)().
       ERLANG
       # Flow control: a startup message of about 40 KiB, larger than the 16 KiB ring, is
       # sent before the first thread runs, so the driver still holds most of it and a second
       # frame is busy. Once the thread runs and reads, the driver tells the owner the room
       # returned, and the second frame is taken. It is a report the profile refuses, pipe 0,
       # so spin's liberx ends it with 127 at that later frame, which shows it arrived.
       Case.new(name: 'busy', seconds: 60, answer: '{busy,ok,busy,room,ok,127}', expression: line(<<~ERLANG)),
         (fun() ->
            P = open_port({spawn_driver, "erx_program 12 0 4096 4 0 0 0 0 0 0 0 " ++ " 0 bin/spin"}, [binary]),
            <<"ok", D:64, G:64>> = port_control(P, 1, []),
            {ok, F} = erx_prog_grammar:build_start(\#{pid => 12, ppid => 1, pgid => 12,
                                                     argv => [<<"spin">>, binary:copy(<<"x">>, 40000)], env => [],
                                                     cwd => <<"/">>, spawn => false, sigmask => [], sigignore => [],
                                                     umask => 8#022, uid => #{UID}, data_area => {D, 4}, file_gate => G, fds => []}),
            R = {erx_prog, 1, {pipe_lost, 0, 1}},
            A = erx_program:send(P, F),
            B = erx_program:send(P, R),
            <<"ok">> = port_control(P, 3, []),
            C = receive {erx_channel_room, P} -> room after #{WAIT_MS} -> timeout end,
            {busy, A, B, C, erx_program:send(P, R),
             receive {P, {exit_status, S}} -> S after #{WAIT_MS} -> timeout end}
          end)().
       ERLANG
       # Only the process that opened the port commands it: a second process gets einval from
       # every command, its port_connect/2 is refused with badarg, so the opener stays the
       # port's owner, and it still gets einval after; the program's end reaches the opener
       # (docs/design-runtime.md, "Programs as ports").
       Case.new(name: 'opener', seconds: 60,
                answer: '{opener,[<<"einval">>],refused,[<<"einval">>],true,ok,268}',
                expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec('spin', 44)}),
            Self = self(),
            Try = fun() -> lists:usort([port_control(P, C, <<>>) || C <- lists:seq(1, 7)]) end,
            O = spawn(fun() ->
                        B0 = Try(),
                        C0 = try port_connect(P, self()) catch error:badarg -> refused end,
                        Self ! {other, B0, C0, Try()},
                        receive done -> ok end
                      end),
            {Before, Connect, After} = receive {other, B1, C1, A1} -> {B1, C1, A1}
                                       after #{WAIT_MS} -> {timeout, timeout, timeout} end,
            {connected, Owner} = erlang:port_info(P, connected),
            Stop = erx_program:stop(P, anchor, 268),
            S = receive {P, {exit_status, X}} -> X after #{WAIT_MS} -> timeout end,
            O ! done,
            {opener, Before, Connect, After, Owner =:= Self, Stop, S}
          end)().
       ERLANG
       # A receiver's end answers what it holds (docs/design-file-requests.md, "Waiting"):
       # HELD_RUNS times a stand-in for a handler starts heldio, so it owns the port and receives
       # the image's records, takes heldio's one record, its fstat of descriptor 3, and
       # exits without an answer while heldio waits on it. The port closes with its owner and the program
       # ends; the core's port, which monitors each receiver, ends the stand-in as an owner
       # of the core, which answers the record EIO, so the ended image's index comes free.
       # Were it never answered, a start would find every one of the session's indexes
       # held and be refused before the last.
       Case.new(name: 'receiver_ended', seconds: HELD_RUNS, answer: "{receiver_ended,#{HELD_RUNS}}", expression: line(<<~ERLANG)),
         (fun() ->
            Hold = fun(N) ->
                       {_, M} = spawn_monitor(
                                  fun() ->
                                      case erx_program:start(#{spec('heldio', 'N', fds: '[{3, {file, 1, read}}]')}) of
                                          P when is_port(P) ->
                                              receive {erx_file_record, P, _, _, _} -> exit(held)
                                              after #{WAIT_MS} -> exit(missed) end;
                                          Refused -> exit(Refused)
                                      end
                                  end),
                       receive {'DOWN', M, process, _, Why} -> Why after #{2 * WAIT_MS} -> timeout end
                   end,
            Count = fun C(N) when N < #{HELD_RUNS} -> case Hold(1000 + N) of held -> C(N + 1); Other -> {N, Other} end;
                        C(N) -> N
                    end,
            {receiver_ended, Count(0)}
          end)().
       ERLANG
       # The handler's stop of a program its grammar refuses: the end reports the status given.
       Case.new(name: 'stop', seconds: 60, answer: '{stop,ok,268}', expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec('spin', 13)}),
            {stop, erx_program:stop(P, anchor, 268),
             receive {P, {exit_status, S}} -> S after #{WAIT_MS} -> timeout end}
          end)().
       ERLANG
       # A start that refused the image or its startup message would answer an error or
       # 127, and a fault in LVGL's setup a signal's status, instead of main's 1.
       Case.new(name: 'lvgl', seconds: 60, answer: '{lvgl,1}', expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec(Lvgl::Program::NAME, 19)}),
            receive {P, {exit_status, S}} -> {lvgl, S} after #{WAIT_MS} -> {lvgl, timeout, P} end
          end)().
       ERLANG
*[['poll', 27, 42], ['sigign', 28, 42], ['sigdfl', 29, 269], ['dup', 30, 42]].map do |mode, pid, status|
  Case.new(name: mode, seconds: 60, answer: "{#{mode},#{status}}", expression: line(<<~ERLANG))
    (fun() ->
       #{hand_off(pid, rights)}
       P = erx_program:start((#{spec('pipeio', pid, argv: "[<<\"pipeio\">>, <<\"#{mode}\">>]")})\#{fds => [{3, {pipe_hand, H, D}}]}),
       Result = receive {P, {exit_status, S}} -> {#{mode}, S} after #{WAIT_MS} -> {#{mode}, P} end,
       erx_pipe_nif:holder_drop(#{pid}),
       Result
     end)().
  ERLANG
end,
Case.new(name: 'pipe', seconds: 120, answer: '{pipe,{exited,42}}', expression: line(<<~ERLANG)),
  (fun() ->
     {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec('pipeio', argv: '[<<"pipeio">>, <<"pipe">>]')}),
     Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
     {pipe, Status}
   end)().
ERLANG
Case.new(name: 'fileio', seconds: 120, answer: '{fileio,{exited,0}}', expression: line(<<~ERLANG)),
  (fun() ->
     {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec('fileio', argv: '[<<"fileio">>, <<"/tmp/fileio">>]')}),
     Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
     {fileio, Status}
   end)().
ERLANG
Case.new(name: 'mapfile', seconds: 120, answer: '{mapfile,{exited,0}}', expression: line(<<~ERLANG)),
  (fun() ->
     {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec('mapfile', argv: '[<<"mapfile">>, <<"/tmp">>]')}),
     Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
     {mapfile, Status}
   end)().
ERLANG
Case.new(name: 'stdio', seconds: 120, answer: '{stdio,{exited,0},same,0,{exited,0},same,0}', expression: line(<<~ERLANG)),
  (fun() ->
     Bytes = binary:copy(<<"0123456789abcdef">>, 49152),
     {module, _} = code:ensure_loaded(erx_prog_handler_core),
     Kinds = fun Kinds(Acc) ->
                 receive
                   {trace, _, call, {_, _, [_, {erx_prog, _, _, Request}]}} when element(1, Request) =:= file -> Kinds([element(2, Request) | Acc]);
                   {trace, _, call, _} -> Kinds(Acc)
                 after 0 -> Acc
                 end
             end,
     Copy = fun(Argv, Cwd) ->
              ok = file:write_file("/tmp/stdio.from", Bytes),
              1 = erlang:trace_pattern({erx_prog_handler_core, from_program, 2}, true, [local]),
              _ = erlang:trace(all, true, [call]),
              Status = try
                         {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec('fileio', argv: 'Argv', cwd: 'Cwd')}),
                         receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end
                       after
                         _ = erlang:trace(all, false, [call]),
                         _ = erlang:trace_pattern({erx_prog_handler_core, from_program, 2}, false, [local])
                       end,
              Delivered = erlang:trace_delivered(all),
              receive {trace_delivered, all, Delivered} -> ok after #{WAIT_MS} -> ok end,
              Same = case file:read_file("/tmp/stdio.to") of {ok, Bytes} -> same; Other -> {differs, Other} end,
              _ = file:delete("/tmp/stdio.from"),
              _ = file:delete("/tmp/stdio.to"),
              {Status, Same, Kinds([])}
            end,
     {AbsStatus, AbsSame, Absolute} = Copy([<<"fileio">>, <<"/tmp/stdio.from">>, <<"/tmp/stdio.to">>], <<"/">>),
     {RelStatus, RelSame, Relative} = Copy([<<"fileio">>, <<"stdio.from">>, <<"stdio.to">>], <<"/tmp">>),
     {stdio, AbsStatus, AbsSame, length(Absolute), RelStatus, RelSame, length(Relative)}
   end)().
ERLANG
Case.new(name: 'untar', seconds: 120, answer: "{untar,{exited,0},#{UNTAR_DIRS * UNTAR_FILES},true,within}",
         expression: line(<<~ERLANG)),
  (fun() ->
     {module, _} = code:ensure_loaded(erx_prog_handler_core),
     Count = fun Count(N) ->
                 receive
                   {trace, _, call, {_, _, [_, {erx_prog, _, _, _}]}} -> Count(N + 1);
                   {trace, _, call, _} -> Count(N)
                 after 0 -> N
                 end
             end,
     ok = file:make_dir("/tmp/untar"),
     1 = erlang:trace_pattern({erx_prog_handler_core, from_program, 2}, true, [local]),
     _ = erlang:trace(all, true, [call]),
     Status = try
                {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec(BenchParts::TOYBOX, argv: '[<<"toybox">>, <<"tar">>, <<"xf">>, <<"/bench/tree.tar">>, <<"-C">>, <<"/tmp/untar">>]')}),
                receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end
              after
                _ = erlang:trace(all, false, [call]),
                _ = erlang:trace_pattern({erx_prog_handler_core, from_program, 2}, false, [local])
              end,
     Delivered = erlang:trace_delivered(all),
     receive {trace_delivered, all, Delivered} -> ok after #{WAIT_MS} -> ok end,
     Requests = Count(0),
     Files = filelib:wildcard("*/*", "/tmp/untar"),
     Same = lists:all(fun(F) -> {ok, B} = file:read_file("/tmp/untar/" ++ F), {ok, B} =:= file:read_file("/bench/tree/" ++ F) end, Files),
     ok = file:del_dir_r("/tmp/untar"),
     {untar, Status, length(Files), Same, case Requests =< #{UNTAR_REQUESTS} of true -> within; false -> {over, Requests} end}
   end)().
ERLANG
Case.new(name: 'release_tree', seconds: 120, answer: '{release_tree,{exited,0},0,{exited,1},0}',
         expression: line(<<~ERLANG)),
  (fun() ->
     {module, _} = code:ensure_loaded(erx_prog_handler_core),
     Count = fun Count(N) ->
                 receive
                   {trace, _, call, {_, _, [_, {erx_prog, _, _, _}]}} -> Count(N + 1);
                   {trace, _, call, _} -> Count(N)
                 after 0 -> N
                 end
             end,
     Run = fun(Argv) ->
               1 = erlang:trace_pattern({erx_prog_handler_core, from_program, 2}, true, [local]),
               _ = erlang:trace(all, true, [call]),
               Status = try
                          {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec(BenchParts::TOYBOX, argv: 'Argv')}),
                          receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end
                        after
                          _ = erlang:trace(all, false, [call]),
                          _ = erlang:trace_pattern({erx_prog_handler_core, from_program, 2}, false, [local])
                        end,
               Delivered = erlang:trace_delivered(all),
               receive {trace_delivered, all, Delivered} -> ok after #{WAIT_MS} -> ok end,
               {Status, Count(0)}
           end,
     {FindStatus, FindRequests} = Run([<<"toybox">>, <<"find">>, <<"/bench/tree">>, <<"-name">>, <<"none">>]),
     {GrepStatus, GrepRequests} = Run([<<"toybox">>, <<"grep">>, <<"-rq">>, <<"none of the corpus">>, <<"/bench/tree">>]),
     {release_tree, FindStatus, FindRequests, GrepStatus, GrepRequests}
   end)().
ERLANG
Case.new(name: 'untar_size', seconds: 60, answer: '{untar_size,{exited,1}}',
         expression: line(<<~ERLANG)),
  (fun() ->
     ok = file:write_file("/tmp/untar_size.tar", #{erlang_binary(untar_size_archive)}),
     {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec(BenchParts::TOYBOX, argv: '[<<"toybox">>, <<"tar">>, <<"xf">>, <<"/tmp/untar_size.tar">>, <<"-C">>, <<"/tmp">>]')}),
     Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
     ok = file:delete("/tmp/untar_size.tar"),
     {untar_size, Status}
   end)().
ERLANG
Case.new(name: 'untar_sparse', seconds: 60, answer: '{untar_sparse,{exited,1},1}',
         expression: line(<<~ERLANG)),
  (fun() ->
     ok = file:write_file("/tmp/untar_sparse.tar", #{erlang_binary(untar_sparse_archive)}),
     {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec(BenchParts::TOYBOX, argv: '[<<"toybox">>, <<"tar">>, <<"xf">>, <<"/tmp/untar_sparse.tar">>, <<"-C">>, <<"/tmp">>]')}),
     Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
     Size = filelib:file_size("/tmp/sparse"),
     ok = file:delete("/tmp/untar_sparse.tar"),
     _ = file:delete("/tmp/sparse"),
     {untar_sparse, Status, Size}
   end)().
ERLANG
Case.new(name: 'untar_oldsparse', seconds: 60, answer: '{untar_oldsparse,{exited,1},[]}',
         expression: line(<<~ERLANG)),
  (fun() ->
     ok = file:write_file("/tmp/untar_oldsparse.tar", #{untar_oldsparse_iodata}),
     {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec(BenchParts::TOYBOX, argv: '[<<"toybox">>, <<"tar">>, <<"xf">>, <<"/tmp/untar_oldsparse.tar">>, <<"-C">>, <<"/tmp">>]')}),
     Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
     ok = file:delete("/tmp/untar_oldsparse.tar"),
     Made = [F || F <- ["/tmp/oldsparse", "/tmp/after"], filelib:is_regular(F)],
     _ = [file:delete(F) || F <- Made],
     {untar_oldsparse, Status, Made}
   end)().
ERLANG
# The file core's pool (docs/design-file-requests.md, "Descriptions"): tmppool a and b each
# open /tmp/pool files, alternately relative, which the handler resolves, and absolute,
# which the gate answers, until EMFILE at prog_fds_max; together they hold the programs'
# pool, so c's first open answers ENFILE, and the session's Erlang still opens /tmp from
# the reserve it keeps. c holds no opens, so let go together it would reach its report
# open while a and b still hold the pool; the case makes each NAME.go only after the
# program before it has exited. A handler that opened its /tmp files as the Erlang's own
# would let a and b take only half the pool, c the reserve, and the Erlang's open answer
# enfile.
Case.new(name: 'tmppool', seconds: 240, answer: '{tmppool,ok}', expression: line(<<~ERLANG)),
  (fun() ->
     D = "/tmp/pool",
     Clean = fun() -> case file:list_dir(D) of {ok, Ns} -> [begin P = filename:join(D, N), _ = file:del_dir(P), _ = file:delete(P) end || N <- Ns], file:del_dir(D); _ -> ok end end,
     _ = Clean(),
     ok = file:make_dir(D),
     Until = fun Until(Path, 0) -> {never, Path};
                 Until(Path, N) -> case file:read_file_info(Path) of {ok, _} -> ok; _ -> timer:sleep(10), Until(Path, N - 1) end
             end,
     Start = fun(Name) ->
               {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec('tmppool', argv: '[<<"tmppool">>, Name]', cwd: '<<"/tmp/pool">>')}),
               ok = Until(D ++ "/" ++ binary_to_list(Name) ++ ".filled", 6000),
               {H, Monitor}
             end,
     Programs = [{N, Start(N)} || N <- [<<"a">>, <<"b">>, <<"c">>]],
     Erlang = case file:open(D ++ "/erlang", [write]) of {ok, F} -> file:close(F); Refused -> Refused end,
     Statuses = [begin
                   ok = file:make_dir(D ++ "/" ++ binary_to_list(N) ++ ".go"),
                   receive {'DOWN', M, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end
                 end || {N, {H, M}} <- Programs],
     Reports = [case file:read_file(D ++ "/" ++ N ++ ".report") of {ok, B} -> B; E -> E end || N <- ["a", "b", "c"]],
     _ = Clean(),
     Want = {[{exited, 0}, {exited, 0}, {exited, 0}], [<<"1024,24">>, <<"1024,24">>, <<"0,23">>], ok},
     {tmppool, case {Statuses, Reports, Erlang} of Want -> ok; Got -> Got end}
   end)().
ERLANG
Case.new(name: 'spawn', seconds: 120, answer: '{spawn,{exited,0}}', expression: line(<<~ERLANG)),
  (fun() ->
     {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec('spawnio', argv: '[<<"spawnio">>, <<"/bin/spawnio">>]', spawn: 'true')}),
     Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
     {spawn, Status}
   end)().
ERLANG
Case.new(name: 'pathcalls', seconds: 120, answer: '{pathcalls,{exited,0}}', expression: line(<<~ERLANG)),
  (fun() ->
     {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec('pathcalls', argv: '[<<"pathcalls">>, <<"/tmp/pathcalls">>]', cwd: '<<"/tmp">>', umask: '8#077')}),
     Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
     {pathcalls, Status}
   end)().
ERLANG
Case.new(name: 'namecalls', seconds: 120, answer: '{namecalls,{exited,0},0,{exited,0},0}', expression: line(<<~ERLANG)),
  (fun() ->
     {module, _} = code:ensure_loaded(erx_prog_handler_core),
     Kinds = fun Kinds(Acc) ->
                 receive
                   {trace, _, call, {_, _, [_, {erx_prog, _, _, Request}]}} when element(1, Request) =:= file -> Kinds([element(2, Request) | Acc]);
                   {trace, _, call, _} -> Kinds(Acc)
                 after 0 -> Acc
                 end
             end,
     Run = fun(Argv, Cwd) ->
             1 = erlang:trace_pattern({erx_prog_handler_core, from_program, 2}, true, [local]),
             _ = erlang:trace(all, true, [call]),
             Status = try
                        {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec('pathcalls', argv: 'Argv', cwd: 'Cwd')}),
                        receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end
                      after
                        _ = erlang:trace(all, false, [call]),
                        _ = erlang:trace_pattern({erx_prog_handler_core, from_program, 2}, false, [local])
                      end,
             Delivered = erlang:trace_delivered(all),
             receive {trace_delivered, all, Delivered} -> ok after #{WAIT_MS} -> ok end,
             {Status, Kinds([])}
           end,
     {AbsStatus, Absolute} = Run([<<"pathcalls">>, <<"/tmp/namecalls">>, <<"names">>], <<"/">>),
     {RelStatus, Relative} = Run([<<"pathcalls">>, <<"namecalls">>, <<"names">>], <<"/tmp">>),
     {namecalls, AbsStatus, length(Absolute), RelStatus, length(Relative)}
   end)().
ERLANG
Case.new(name: 'idlookup', seconds: 60, answer: '{idlookup,{exited,0}}', expression: line(<<~ERLANG)),
  (fun() ->
     {ok, H, Monitor, []} = erx_prog_handler:start(#{handler_spec('idlookup')}),
     Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
     {idlookup, Status}
   end)().
ERLANG
# The runtime's own Erlang on /tmp through prim_file's core kind, no program: each check's
# answer is stock's or FreeBSD's, and the case answers the checks that differ, with what
# each got. A wrong errno, a second close that succeeds and a path past ERX_PATH_MAX that
# reaches the core each make one differ. The long path is a relative path of 1,204 bytes
# from a working directory of 3,024, so only the two joined are past ERX_PATH_MAX; names is
# a path of 300 names, short in bytes, past ERX_NS_NAMES_MAX.
Case.new(name: 'tmpcore', seconds: 60, answer: '{tmpcore,[]}', expression: line(<<~ERLANG)),
  (fun() ->
     D = <<"/tmp/tmpcore">>, F = <<"/tmp/tmpcore/f">>, R = <<"/tmp/tmpcore/ro">>,
     ok = file:make_dir(D), ok = file:make_dir(R), ok = file:write_file(F, <<"abc">>),
     Abc = fun(P) -> file:read_file(P) =:= {ok, <<"abc">>} end,
     C1 = [{info, case file:read_file_info(F) of {ok, I} when element(1, I) =:= file_info -> element(2, I); O -> O end, 3},
           {mode, {file:change_mode(F, 0), file:change_mode(F, 8#644), Abc(F)}, {ok, ok, true}},
           {bind, erx_ns:bind(D, R, [ro]), ok}],
     C2 = [{ro, {file:write_file(<<"/tmp/tmpcore/ro/g">>, <<"x">>), file:change_mode(<<"/tmp/tmpcore/ro/f">>, 0),
                 Abc(<<"/tmp/tmpcore/ro/f">>)}, {{error, erofs}, {error, erofs}, true}},
           {unbind, erx_ns:unmount(R), ok},
           {dir, file:open(D, [read, raw, binary]), {error, eisdir}},
           {links, {file:make_symlink(<<"f">>, <<"/tmp/tmpcore/s">>),
                    case file:read_link(<<"/tmp/tmpcore/s">>) of {ok, T} -> iolist_to_binary(T); E -> E end,
                    Abc(<<"/tmp/tmpcore/s">>), file:make_link(F, <<"/tmp/tmpcore/h">>),
                    element(9, element(2, file:read_file_info(F)))}, {ok, <<"f">>, true, ok, 2}}],
     {ok, Fd} = file:open(F, [read, raw, binary]),
     Deep = tl(lists:reverse(lists:foldl(fun(_, [P | _] = Ps) -> [<<P/binary, $/, (binary:copy(<<$d>>, 250))/binary>> | Ps] end, [D], lists:seq(1, 12)))),
     C3 = [{close, {file:close(Fd), file:close(Fd)}, {ok, {error, einval}}},
           {long, {[file:make_dir(P) || P <- Deep], file:set_cwd(lists:last(Deep)),
                   file:read_file(iolist_to_binary(lists:join($/, lists:duplicate(5, lists:duplicate(240, $b))))),
                   file:set_cwd(<<"/">>), [file:del_dir(P) || P <- lists:reverse(Deep)]},
                  {lists:duplicate(12, ok), ok, {error, enametoolong}, ok, lists:duplicate(12, ok)}},
           {names, file:read_file(iolist_to_binary([<<"/tmp">> | lists:duplicate(300, <<"/a">>)])), {error, enametoolong}},
           {zero, [case file:open(F, M ++ [raw, binary]) of {ok, W} -> WR = {file:read(W, 0), file:pread(W, 0, 0)}, _ = file:close(W), WR; WE -> WE end || M <- [[append], [write, append], [read]]], [{{ok, <<>>}, {error, ebadf}}, {{error, ebadf}, {error, ebadf}}, {{ok, <<>>}, eof}]},
           {cwd, {file:set_cwd(D), file:del_dir(D), file:set_cwd(<<"/">>)}, {ok, {error, einval}, ok}}],
     _ = [file:delete(<<"/tmp/tmpcore/", N/binary>>) || N <- [<<"f">>, <<"s">>, <<"h">>]],
     _ = [file:del_dir(X) || X <- [R, D]],
     Checks = C1 ++ C2 ++ C3 ++ [{gone, file:read_file_info(D), {error, enoent}}],
     {tmpcore, [{Name, Got} || {Name, Got, Want} <- Checks, Got =/= Want]}
   end)().
ERLANG
Case.new(name: 'dirio_tmp', seconds: 120, answer: '{dirio_tmp,{exited,0},1}', expression: line(<<~ERLANG)),
  (fun() ->
     {module, _} = code:ensure_loaded(erx_prog_handler_core),
     Count = fun Count(N) ->
                 receive
                   {trace, _, call, {_, _, [_, {erx_prog, _, _, _}]}} -> Count(N + 1);
                   {trace, _, call, _} -> Count(N)
                 after 0 -> N
                 end
             end,
     _ = [file:make_dir(D) || D <- ["/tmp/diriot", "/tmp/diriot/sub"]],
     ok = file:write_file("/tmp/diriot/a", <<"a">>), ok = file:write_file("/tmp/diriot/b", <<"b">>),
     1 = erlang:trace_pattern({erx_prog_handler_core, from_program, 2}, true, [local]),
     _ = erlang:trace(all, true, [call]),
     Status = try
                {ok, H, Monitor, []} = erx_prog_handler:start((#{handler_spec('dirio', argv: '[<<"dirio">>, <<"/tmp/diriot">>]')})\#{within => [{<<"/tmp">>, rw}, {<<"/bin">>, ro}]}),
                receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end
              after
                _ = erlang:trace(all, false, [call]),
                _ = erlang:trace_pattern({erx_prog_handler_core, from_program, 2}, false, [local])
              end,
     Delivered = erlang:trace_delivered(all),
     receive {trace_delivered, all, Delivered} -> ok after #{WAIT_MS} -> ok end,
     _ = file:del_dir_r("/tmp/diriot"),
     {dirio_tmp, Status, Count(0)}
   end)().
ERLANG
Case.new(name: 'dirio', seconds: 120, answer: '{dirio,{exited,0}}', expression: line(<<~ERLANG)),
  (fun() ->
     _ = [file:make_dir(D) || D <- ["/tmp/dirio", "/tmp/dirio/sub", "/tmp/dirio/m"]],
     ok = file:write_file("/tmp/dirio/a", <<"a">>), ok = file:write_file("/tmp/dirio/b", <<"b">>),
     Within = [{<<"/tmp">>, rw}, {<<"/tmp/dirio/m">>, ro}, {<<"/bin">>, ro}],
     {ok, H, Monitor, []} = erx_prog_handler:start((#{handler_spec('dirio', argv: '[<<"dirio">>, <<"/tmp/dirio">>, <<"/">>, <<"tmp">>, <<"/bin">>, <<"dirio">>]')})\#{within => Within}),
     Status = receive {'DOWN', Monitor, process, H, Why} -> case Why of {shutdown, {program_exit, S}} -> S; _ -> {lost, Why} end after #{WAIT_MS} -> timeout end,
     {dirio, Status}
   end)().
ERLANG
       Case.new(name: 'exit42', seconds: 60, answer: '{exit42,42}', expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec('exit42', 2)}),
            receive {P, {exit_status, S}} -> {exit42, S} after #{WAIT_MS} -> {exit42, timeout, P} end
          end)().
       ERLANG
       Case.new(name: 'fault', seconds: 60, answer: fault_answer, expression: line(<<~ERLANG)),
         (fun() ->
            P = erx_program:start(#{spec('fault', 3)}),
            receive {P, {exit_status, S}} -> {fault, S, erx_prog:status(S)} after #{WAIT_MS} -> {fault, timeout, P} end
          end)().
       ERLANG
       # The program runs for half a second first, so the close stops a running program.
       Case.new(name: 'spin', seconds: 60, answer: '{spin,true,down,none}', expression: line(<<~ERLANG)),
         (fun() ->
            case erx_program:start(#{spec('spin', 4)}) of
              P when is_port(P) ->
                timer:sleep(500),
                R = erlang:monitor(port, P),
                {spin, port_close(P),
                 receive {'DOWN', R, port, P, _} -> down after #{WAIT_MS} -> open end,
                 receive {P, M} -> M after 1000 -> none end};
              Refused -> {spin, Refused}
            end
          end)().
       ERLANG
       Case.new(name: 'spin_band', seconds: 60, answer: '{spin_band,true,true,true,[down],[]}', expression: line(band_expression)),
       # Run(Image, Pid, End) starts a program, lets End see its port, and waits for the
       # port's end: ok, or what went wrong instead.
       Case.new(name: 'many', seconds: 300, answer: "{many,#{MANY_RUNS}}", expression: line(<<~ERLANG))
         (fun() ->
            Run = fun(Image, Pid, End) ->
                case erx_program:start(\#{image => Image, pid => Pid, ppid => 1, pgid => Pid, argv => [Image], env => [],
                                     cwd => <<"/">>, spawn => false, sigmask => [], sigignore => [], umask => 8#022,
                                     uid => #{UID}}) of
                  P when is_port(P) ->
                    R = erlang:monitor(port, P),
                    case End(P) of
                      ok -> receive {'DOWN', R, port, P, _} -> ok after #{WAIT_MS} -> {open, Image} end;
                      Other -> Other
                    end;
                  Refused -> {Image, Refused}
                end
              end,
            Exit = fun(P) -> receive {P, {exit_status, 42}} -> ok; {P, Status} -> Status after #{WAIT_MS} -> timeout end end,
            Close = fun(P) -> true = port_close(P), ok end,
            Many = fun Loop(Done) when Done =:= #{MANY_RUNS} -> {many, Done};
                       Loop(Done) ->
                         case {Run(<<"bin/exit42">>, 10, Exit), Run(<<"bin/spin">>, 11, Close)} of
                           {ok, ok} -> Loop(Done + 1);
                           Failed -> {many, Done, Failed}
                         end
                   end,
            Many(0)
          end)().
       ERLANG
      ].freeze
    end

    # The spin_band case (docs/design-fiasco.md, "Verification", sub-space band): root_1 runs
    # in the interactive band, at the base level, and its programs in the app band below
    # it, so BAND_SPINNERS spin programs, each spinning its one thread, delay root_1's echo
    # by no more than one quantum. A program's thread takes the first seat of the session's
    # CPU set, the CPU of scheduler 1, which runs the echo: a message to a process and its
    # answer back, both bound to scheduler 1, so its thread never waits in the kernel, where
    # a wake would give it its CPU back at once, and once its quantum ends it waits behind
    # every ready thread of its level on that CPU. The delay is the time from one answer to
    # the next, so a stall between two echoes counts too. Over each of BAND_WINDOWS windows
    # of BAND_WINDOW_MS the longest is kept, and the shortest of those, which the shell
    # prints, must be at most BAND_ECHO_US, so a moment of another domain's work does not
    # fail the case. Were the programs in root_1's own band, they would take a quantum each
    # in turn before the echo's thread ran again. When a start is refused, the answer is
    # how many started and each distinct refusal, short enough for the shell's one line, so
    # a failure names its reason.
    BAND_SPINNERS = 4
    BAND_WINDOWS = 3
    BAND_WINDOW_MS = 100
    # One quantum: the session's slice of 1000 us (config/manifest/development.txt) is one
    # to two of Fiasco's 1 ms ticks, as the native_task suite's quantum case finds for the
    # root's slice of the same length (test/guest/native_task/guest.c).
    BAND_ECHO_US = 2000

    def band_expression
      starts = (1..BAND_SPINNERS).map { |each| "erx_program:start(#{spec('spin', 46 + each)})" }.join(', ')
      <<~ERLANG
        (fun() ->
           Starts = [#{starts}],
           case [P || P <- Starts, is_port(P)] of
             Ports when length(Ports) =:= #{BAND_SPINNERS} ->
               timer:sleep(500),
               Shell = self(),
               Echo = spawn(fun() ->
                              process_flag(scheduler, 1), erlang:yield(),
                              (fun Loop() -> receive {From, ping} -> From ! pong, Loop() end end)()
                            end),
               spawn(fun() ->
                       process_flag(scheduler, 1), erlang:yield(),
                       Window = fun Win(End, Last, Most) ->
                                    Echo ! {self(), ping},
                                    receive pong -> ok end,
                                    Now = erlang:monotonic_time(microsecond),
                                    Longest = max(Most, Now - Last),
                                    case Now >= End of true -> Longest; false -> Win(End, Now, Longest) end
                                  end,
                       Shell ! {echo, lists:min([begin
                                                   Start = erlang:monotonic_time(microsecond),
                                                   Window(Start + #{BAND_WINDOW_MS * 1000}, Start, 0)
                                                 end || _ <- lists:seq(1, #{BAND_WINDOWS})])}
                     end),
               Best = receive {echo, Us} -> Us after #{WAIT_MS} -> timeout end,
               exit(Echo, kill),
               io:format("spin_band echo ~p us~n", [Best]),
               Refs = [{P, erlang:monitor(port, P)} || P <- Ports],
               Closed = lists:all(fun(P) -> port_close(P) end, Ports),
               Down = [receive {'DOWN', R, port, P, _} -> down after #{WAIT_MS} -> open end || {P, R} <- Refs],
               {spin_band, is_integer(Best), is_integer(Best) andalso Best =< #{BAND_ECHO_US}, Closed,
                lists:usort(Down), [M || P <- Ports, M <- [receive {P, M} -> M after 0 -> none end], M =/= none]};
             Started -> {spin_band, length(Started), lists:usort([R || R <- Starts, not is_port(R)])}
           end
         end)().
      ERLANG
    end

    # The production checkpoints of a test image's boot to the system's command shell,
    # then root_1's command shell and Erlang shell, and each case: typed once the shell
    # has answered node(), its answer, then node() typed again. An answer line of the
    # case's own, or an exception, ends the cell at once, quoting the line, unless it is
    # the answer.
    def checkpoints(points, fault_answer:, rights:)
      raise Error, 'the production checkpoints do not end at the shell' unless points.last.fetch(:name) == 'release-shell'

      node = ->(name) { { name: name, pattern: SessionDomain.answer(ROOT_NODE), seconds: 60 } }
      typed = cases(fault_answer: fault_answer, rights: rights).flat_map do |each|
        [node.call("#{each.name}-ready").merge(type: each.expression).freeze, answer_point(each)]
      end
      [*SessionDomain.root_shell(points, RC_FIRST), *rc_points,
       ProductionImage::Run::ERLANG_SHELL.merge(name: 'root_1-erlang-shell', type: NODE).freeze,
       *typed, node.call('last-node').freeze].freeze
    end

    # The command shell's cases, typed at root_1's command shell before erl
    # (docs/design-shell.md, "Starting programs"): rcio (test/guest/programs/rcio.c)
    # writes to standard output, which reaches the terminal, and exits 3; reads standard
    # input through a pipe from echo, an Erlang command; with its output redirected to a
    # /tmp file, reads it back by "rcio cat", which exits 4; and loops until Ctrl-C, after
    # which the line's status is not empty. The redirect is the shell's: an output pump of
    # the starter writes what upcase writes to its pipe into the file through the session
    # Erlang's own open, and cat's open of the absolute /tmp path is the program's own, which
    # the file core is meant to answer through the gate (docs/design-file-requests.md), so the
    # bytes the Erlang wrote are read back through a core open; the stdio case, not these
    # points, counts that no request reaches the handler. Each pattern is a line the program or echo
    # writes, which the typed line's echo after the prompt cannot match, and each point
    # types the next case.
    RC_FIRST = "rcio hello one two; echo hello-status $status\r"

    def rc_points
      [{ name: 'rc-hello', pattern: /\Arcio: one two/n },
       { name: 'rc-hello-status', pattern: /\Ahello-status 3/n,
         type: "echo piped text | rcio upcase; echo upcase-done\r" },
       { name: 'rc-upcase', pattern: /\APIPED TEXT/n },
       { name: 'rc-upcase-done', pattern: /\Aupcase-done/n,
         type: "echo redirected text | rcio upcase > /tmp/rcio.f; rcio cat /tmp/rcio.f; echo cat-status $status; rm /tmp/rcio.f\r" },
       { name: 'rc-cat', pattern: /\AREDIRECTED TEXT/n },
       { name: 'rc-cat-status', pattern: /\Acat-status 4/n, type: "rcio loop\r" },
       { name: 'rc-loop', pattern: /\Arcio: looping/n, type: "\x03" },
       { name: 'rc-interrupted', pattern: /\^C/n, type: "echo loop-status $status\r" },
       { name: 'rc-loop-status', pattern: /\Aloop-status \S/n, type: ProductionImage::Run::ERL_LINE }]
        .map { |point| { seconds: 60 }.merge(point).freeze }
    end

    def answer_point(each)
      expected = SessionDomain.answer(each.answer)
      { name: each.name, pattern: /\A#{SessionDomain::PROMPT}(?:\{#{each.name},|\*\* exception)/n, seconds: each.seconds,
        type: NODE,
        verify: ->(text) { raise Error, "the #{each.name} case answers #{text.inspect}" unless expected.match?(text) } }.freeze
    end

    # The production image with programs (name => its C source) added to the domain
    # release, each linked over NativeRoot::PROGRAM and musl's libc.a, the one the
    # runtime images link, with flags beyond the tree's, as a release file of the
    # session's: no system mark, since only the system release's files carry it. Built
    # under build, on machine, from manifest_source, with domains' boot scripts in the
    # release. The suite's own image, which it lends to the posix benchmark (PosixBench)
    # and, with no programs, to the erl boot's benchmarks (ErlBench).
    # Answers the image (ProductionImage's built image) and each program as
    # NativeRoot#build_task_receipted gives it, by name.
    def test_image(root:, runner:, compiler:, linker:, machine:, fiasco:, build:, programs:, manifest_source:,
                   domains: [], flags: [], added: nil)
      runtime = NativeRuntime.new(root: root, runner: runner, compiler: compiler, linker: linker, fiasco: fiasco,
                                  platform: machine.platform)
      directory = ProductionImage.clear_directory(root: root, path: File.join(build, 'image'))
      # The image's build builds the runtime again; make finds nothing left to do.
      libc = runtime.build.libc
      linked = Runtime.reading(root: root) do
        native = NativeRoot.new(root: root, runner: runner, compiler: compiler, linker: linker, platform: machine.platform,
                                fiasco: fiasco)
        archives = [libc, CompilerRt.archive(root: root, runner: runner, compiler: compiler)]
        programs.to_h do |name, source|
          [name, native.build_task_receipted(name: name, sources: [*NativeRoot::PROGRAM, source],
                                             directory: File.join(build, name), archives: archives, flags: flags)]
        end
      end
      codec = ABI::Codec.new(ABI::Generator.plan(root: root).schema)
      added = ProductionImage::Added.new(
        entries: [*linked.map { |name, program| ProductionImage.program_entry(name, program, codec: codec) },
                  *added&.entries].freeze,
        inputs: [*linked.values.flat_map { |program| program.fetch(:inputs) }, *added&.inputs].uniq.freeze,
        imports: {}.freeze, archives: [*added&.archives].freeze, writers: [*added&.writers].freeze
      )
      built = ProductionImage.new(root: root, runner: runner, compiler: compiler, linker: linker, machine: machine,
                                  fiasco: fiasco, runtime: runtime)
                             .build_test_image(directory: directory, added: added, domains: domains,
                                               manifest_source: manifest_source)
      [built, linked.freeze]
    end

    # Builds the programs and the test image once, then boots it under HVF at each CPU
    # count, where placement puts each cell. Returns { "<accel>-<n>cpu" => 'passed' }; any
    # disagreement raises.
    class Run
      def self.cells(cpus) = cpus.map { |count| QemuCells::Cell.new(accel: QemuCells::LOCAL_ACCELERATOR, cpus: count).name }

      def initialize(root:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), qemu: 'qemu-system-aarch64',
                     platform: Platform.development(root))
        @root = File.expand_path(root)
        @runner = runner
        @compiler = compiler
        @linker = linker
        @qemu = qemu
        @machine = ProductionImage::Machine.development(platform)
        @manifest = platform.manifest_source(@root)
        @build = File.join(@root, 'build/programs')
        @schema = ABI::Generator.plan(root: @root).schema
        @codec = ABI::Codec.new(@schema)
      end

      def call(cpus:, jobs: 4, build: true, placement: QemuCells::HERE)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        built = image(fiasco)
        placement.each(accels: [QemuCells::LOCAL_ACCELERATOR], cpus: cpus) do |accel, count, remote|
          ["#{accel}-#{count}cpu", boot(accel, count, remote, built)]
        end
      end

      private

      # The suite's test image (Programs.test_image): PROGRAMS under the development
      # manifest, session template and all, the untar case's toybox and corpus, and the client
      # script (TOOLKIT_BOOT), whose erx_ui brings erx-lvgl into the release's bin/.
      def image(fiasco)
        untar = BenchParts.build(root: @root, runner: @runner, compiler: @compiler, linker: @linker,
                                  platform: @machine.platform, fiasco: fiasco, directory: File.join(@build, 'bench'),
                                  tree: BenchCorpus.tree(dirs: UNTAR_DIRS, files: UNTAR_FILES))
        built, _programs = Programs.test_image(root: @root, runner: @runner, compiler: @compiler, linker: @linker,
                                               machine: @machine, fiasco: fiasco, build: @build, programs: PROGRAMS,
                                               manifest_source: @manifest, domains: [TOOLKIT_BOOT],
                                               added: untar.fetch(:added))
        built
      end

      def boot(accel, count, remote, built)
        points = ProductionImage::Run.checkpoints(built, root: @root, watchdog: MediumBoot::Run::WATCHDOG, cpus: count,
                                                         manifest_source: @manifest, memory_mib: @machine.memory_mib, test_image: true)
        Qemu.new(root: @root, runner: @runner, program: @qemu)
            .run(platform: @machine.platform, accel: accel, cpus: count, remote: remote, image: built.single,
                 memory_mib: @machine.memory_mib,
                 checkpoints: Programs.checkpoints(points, fault_answer: fault_answer, rights: hand_rights))
        'passed'
      end

      # The handle rights of a write end's copies (docs/design-pipes.md, "The rights of a
      # copy"), from the rights abi/kernel.txt numbers: its ring's READ, WRITE and MAP, its
      # reader page's READ and MAP.
      def hand_rights
        bits = File.foreach(File.join(@root, 'abi/kernel.txt')).filter_map do |line|
          line.match(/\Aright (\w+) (\d+) /)&.captures
        end.to_h { |name, bit| [name, 1 << Integer(bit, 10)] }
        { ring: bits.fetch_values('read', 'write', 'map').sum, rpage: bits.fetch_values('read', 'map').sum }
      end

      # fault's answer as the shell prints it: the status, ERX_EXIT_SIGNAL plus the signal the
      # ABI file's fault table gives a memory fault (a load from the null page), and that
      # signal's reading by erx_prog:status/1.
      def fault_answer
        row = @schema.faults.find { |each| each.kind == 'memory' }
        raise Error, 'the fault table has no memory row' if row.nil?

        "{fault,#{@codec.member('exit_kind', 'signal') + row.signal.number},{signaled,sig#{row.signal.name}}}"
      end
    end
  end
end
