# Source origin

Repository: https://git.musl-libc.org/musl

Revision: v1.2.6

The inventory records the imported bytes and their license evidence.
Third-party notices remain in their original files.

```json
{
  "version": 1,
  "repository": "https://git.musl-libc.org/musl",
  "revision": "v1.2.6",
  "archive_sha256": "d585fd3b613c66151fc3249e8ed44f77020cb5e6c1e635a616d3f9f82460512a",
  "exclusions": [

  ],
  "removed": [
    {
      "path": "arch/generic/bits/termios.h",
      "reason": "the bits/termios.h generated from abi/termios.txt gives FreeBSD's struct termios, flags, c_cc indices and speeds"
    },
    {
      "path": "arch/generic/bits/errno.h",
      "reason": "the bits/errno.h generated from abi/errno.txt gives FreeBSD's numbers"
    },
    {
      "path": "src/signal/sigrtmax.c",
      "reason": "SIGRTMAX is a constant of the bits/signum.h generated from abi/signals.txt"
    },
    {
      "path": "src/signal/sigrtmin.c",
      "reason": "SIGRTMIN is a constant of the bits/signum.h generated from abi/signals.txt"
    },
    {
      "path": "src/process/_Fork.c",
      "reason": "the first tier has no fork and no exec family, so a program calling them fails to link (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/process/aarch64/vfork.s",
      "reason": "the first tier has no fork and no exec family, so a program calling them fails to link (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/process/execl.c",
      "reason": "the first tier has no fork and no exec family, so a program calling them fails to link (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/process/execle.c",
      "reason": "the first tier has no fork and no exec family, so a program calling them fails to link (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/process/execlp.c",
      "reason": "the first tier has no fork and no exec family, so a program calling them fails to link (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/process/execv.c",
      "reason": "the first tier has no fork and no exec family, so a program calling them fails to link (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/process/execve.c",
      "reason": "the first tier has no fork and no exec family, so a program calling them fails to link (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/process/execvp.c",
      "reason": "the first tier has no fork and no exec family, so a program calling them fails to link (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/process/fexecve.c",
      "reason": "the first tier has no fork and no exec family, so a program calling them fails to link (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/process/fork.c",
      "reason": "the first tier has no fork and no exec family, so a program calling them fails to link (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/process/vfork.c",
      "reason": "the first tier has no fork and no exec family, so a program calling them fails to link (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/passwd/nscd.h",
      "reason": "users and groups are looked up in /etc/passwd and /etc/group alone, with no nscd to ask (docs/design-programs.md, \"The POSIX-lite personality\")"
    },
    {
      "path": "src/passwd/nscd_query.c",
      "reason": "users and groups are looked up in /etc/passwd and /etc/group alone, with no nscd to ask (docs/design-programs.md, \"The POSIX-lite personality\")"
    }
  ],
  "files": {
    ".gitignore": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e1f989c86d56b398983202852c663ac88e8ca77b2de65a2defa8a1ec98345ce5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    ".mailmap": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "79d5dda954b706a52b338f600c4d2c148112063ead0d24e38c78283c93a1485c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "COPYRIGHT": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b870108ec5e7790e9f9919064f1b9421d62d5f9b0e6c230c6adf7ea2da62e97b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "INSTALL": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7b0686ac4289e2be69023299dbc0734de2a5ba75b805f2cf06d22acbdd62fff3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "Makefile": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "55962ce997212ed323f1fc19e26a8a220d65f2d9025d82fadafc2e170db8d6d2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "README": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "99be6432b41de50d702dbee423149c8abcd52d06e29dc1715013c25865a2eda8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "VERSION": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5844ffcc346f89c07b13ba7596bfb3788ed73f4755e541182d7822d43b7c7a24",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "WHATSNEW": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "911fba2d46e3ccf6041a51aa13baa309369e9fd56ef6c3d5d223ef937d7e761d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "68121d17f5d852fff33945d8bd70aef2d7c25f35d6932cd7d4ab4a9270881ca1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c7539171f4717d228e770837a8dd586232aa76f6d1b131fb85c259bf7506d5a8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/bits/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "66c37030b995805fb951315d3b0935d5fb6d0c3e1ddcf651ddf42c6e418b61b7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6dce4d336ee430421fb1dae8b074a5283f90b68d274ec52571964e1b73addb2c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b0e7f9732c198c36c6af4f4836c8a9079a8955f514fb7a39046f4881fe7eefb0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/bits/hwcap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7be3c72e8d6440e46582b6ca73415bcca44fb60188ee3b10f18fcdedfdc1a66c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/bits/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "01991d8d7135012fc9047355e2020abb106e6dbb35bbdb7ae1fffdc61e964180",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "78213ff8a529db45cb1baf5310546e5c297e556e1c2a8e959627a32d80c973ba",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "82bc3d39e13cbb85ba355fc6e8e2b2d157e31d46e5c37369e67c22c5807cefa4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "384a465d0f677301e3faed0f3d0e38aa991e65132d360da9eb0ce1d3494d48bf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "32a1db0929d11fec9fd800b8ce0715c7bd04955b3c5ec3212bdda0b21877a2db",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "14dcdc316f356e3d51217c1a2d73e7942d852d7f42be3308afce19e927a97999",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/fp_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4a2018637e5cf7dad14b85245589bbe11d7b37c75de49bfdc22c8c4a3217019b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "be6e67c66f879ec8365f40305fe770c2e79bf5580b10981a4426715ae2aac9b4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e21f0af30f4d3f72d924c0e322a18ab0e2782eacf052d8b29ddb96536cebade5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1a02884ed856a68e4a7e110c5e3ff47e7743863962564c30979e4e9dcb450747",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/aarch64/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5970af348d822761bd89c19c13c9f3eac14126a5ad328afb3cd7fa55ef09bb42",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/arch.mak": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3706774179e73134264d57a86232fcfd3413389007ef9b7cbe9c5cd31216373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d11f13d3158de74b3ede76bca36b1c0d0980c1e7b0ad40ae7dfd2f501cd8929",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dcb2216be602ec6fe76eb4889694a2a2753cfff9b3eeea5388e0d30bd01b0b9b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "61ef448ccdc6b93b0f95530fe2d11406e3b7982afc2a570bdb94e674165a9829",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef1bbac411f83e85bbb36d7f2928d8e8d1be1000913f8d8a542c68b8e7450853",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cbde7e32f07c8601516ad291b61a26264c77069c93026ab927eb91771964cfd7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/hwcap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1db198a8579c493cdee52e7ed82006b79b79f779f8eabf8cb2b9335a77bb76ad",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/ioctl_fix.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48e9008ab6e7c16acf356175877ea4aacc1d75b5b0482b47490ee14c62548bda",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/ipcstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6595d5feb360d325da39fb18aa73bad3fbfe4eba529aa3e115f7eacc2a840f4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b08f01caae20aa29654181a2b83539b2bbbaa5c69d53903fcaa176691cbad0b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "891ae65f491c6bd3d0f3b4385a20f5edf2966195938a6b42d2aca48dc46fba3f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f3197ba1db9332d14c45339507efea1a5bff9353e607ef079ff10239e1d8171c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "112f0f8cf2e66ce167cef3a00f797a219cba946995b3d44cf4683f45af872114",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "84f578a5e44d0de09ed1f526407b4ea99680e22d0264d0687f02725d08d52b82",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7e36c03ba27b497a278d97a2c4c85834ae1e9b4922392f4dc1911c8e320add39",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ddd398b475596f2a5e68fcdbbc6167c2bb0468ef489d42e9a82e6a40bb81fbaf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a173a6dbd6707c8c6bc514d2cab7cf606b2bc1d1f27a7a027a10c61519c9b4ff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "28d1864a6b40b96507169994c897b5cfd959efee67a1d24e65a76a7fe8b97c83",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d1eada7e062170a942289d67f3026b04426aab668fd5efb4de5173e1ae38c58f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ec92d39052bb822d4b1339877b4b1b5335edeaaa5374a547849cd741a89bf12",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f0a792be39eb78e76b29788010da57582df14da63ad5b03db4b8daee6f0c813e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2bc1acdba532cedde1237378b0795e31cedbf3bbffec243a22f2e81eb927b70a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/arm/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "21bf5204b6b97bb5d03aace56d3d46a69cc0c40226a4482925d43b0a0ee3c4dd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/dirent.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a1c1ccd32905b6304606802aea2a417a22be848ae2a219dff3e0315d2f6aa8b5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/errno.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1760adb5572357ae1fa93625bd501e975c1ba03fdb3f97fc4fce46398772ae7b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3526dbb894665ab3b155a60d730c8527edce4fa597b3d5e51364a345d0cbdaeb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d92477205f3f6bf3e8076194417f39ec2aa3080cba089bb22042c2440660f500",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/hwcap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/io.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/ioctl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a1ef9fa70d6d1f14e1a370b21c428b27c5f89e88ebe7500174d60683b096219e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/ioctl_fix.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/ipc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3b90d790c859bcf8fa47f9fd7e188e6093b008c64191f7dbf0b7c542f2b6adca",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/ipcstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d4d0a193a653131def47e5f9e099dc089b1407d8936578def78080a6dce4876d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/kd.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "59be3e83a6f50b751687a23cc0ac0e6bc3c20426906cbe2f301fda86ea2e61e9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/limits.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/link.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "527de5bcb140fa0da21f258e2f6fd855fbdbb0fb243cc8579acbdcd2d9188147",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8c4f9b4c9761c601a16f8c5c7586204ae4d2431a8cc60ce736adaf06ec35891e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/poll.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/reg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/resource.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "371c8d4f6136624607ba49faa9c2921f7e2237c3c4325510e607d50583566ddf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "61d6102c230e3d9d52b75ba36ecc887aafa29a97118521626c327860cae55f3c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/socket.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/soundcard.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e52f4a87168f60c2860afe01fa7cc3f235bd6f3c9be2e997597672332fb0e56e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5c3c51b0dfd3167f6d1d691cfebddaf63e571df39d70797c70e8a6e43c28a258",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/statfs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6ce681e292fa857adae906fdc7a2ac641c931659d9c3ac824203eed2980199a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/stdint.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "da756261a2d5fcd7b64bcc323d91897c75a1f9b3883cf2dbf6d066454ae6f511",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/termios.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9d2247d093e9ed7b6dd2c4305f500987d0bbb8a5b1c4df10d51154d2e41d133a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/bits/vt.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "59da9715f2ef97be98dc151d0c990b5b29885d72b21fce3b0e8182ac06f17c6a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/generic/fp_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/arch.mak": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3706774179e73134264d57a86232fcfd3413389007ef9b7cbe9c5cd31216373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cc00b5d98b04209de8673a5c5244d7fac3f89d10f381394422abd8716f4a03fb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8f378ba38d89638201a62821cecdf5cd13e982129b58f22ded140f81faf7f4a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "99b39d94b60248c44422540b8ee4cbb852fe407f20fff7bb390912424e111e83",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "69cc447f65ab1327ab0a277148bf44db94b389e3daeb121544270841959dede9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/io.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "980f6fede4761e20b269323f368305d7879a81324eba0a4a4ad446e344a48c5e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/ipcstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6595d5feb360d325da39fb18aa73bad3fbfe4eba529aa3e115f7eacc2a840f4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/limits.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1cf68647701c5ccf850d6f092f1dbd1460c2b25931699b423cd3b6a98081885f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48869831c0f6fdad38f1e91b8a19349ce9fa0380b196fcf384bb9bbff44b8d33",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b08f01caae20aa29654181a2b83539b2bbbaa5c69d53903fcaa176691cbad0b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "df5d1e7d83a5a7831eee1fea369332086cd1993bd5ba29d2eb5dd717fcb3e8d2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/reg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c167a4b8cbc299bfc3576821d1d1a1984d9e4fd7384c3c73a83a545f512054f3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3e4c4aa30296ad014cfd263469a8bb51f09b5be63b21fc8a30784b09719b89c3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0db48c3d16df7d3a772667207657e4463335b0eaa6a197b98f76a995047754f7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "84f578a5e44d0de09ed1f526407b4ea99680e22d0264d0687f02725d08d52b82",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0df78c907ac308051afe3f96a49796e276c09752a7fefbb2abfefc88b1621966",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ddd398b475596f2a5e68fcdbbc6167c2bb0468ef489d42e9a82e6a40bb81fbaf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9a65f8258ffc51cb43ad4c3773854c78cef657b1191f90ccc9ba51b9c25ca92a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2e4a3c9aa70b1d45e99f9df3b74378136c69b9ec5f737e8a0502b1f4752141c4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dd5fc7e89f51d70b424d56e815f221e236e3269a9c3a01ce8b99fdce4f876af8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ec92d39052bb822d4b1339877b4b1b5335edeaaa5374a547849cd741a89bf12",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eb9bd4f53adc4e26ada17616222c4cf8e3f3bdf2c639ee713c78944ef8495242",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4f1bfe007f0f60b60f377b6b1ca3099e87cfdb8fddeafcbd4696a2aadfefc55a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/i386/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8dcc0bf000cc86728657e5c038081066e2eec298147a520548cd540b571d72a3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aa9d63dc83cdf2a907bbabbb4dcbedcdffa2826c3d3ecc809e3bd76dd5e87951",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b31620dcab18adbf8e715cfc63326698f93e76cb49710e169dd459f267b5277f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d2b4e56586c0f2378efbcf292f769756e3929ff734c47158c8e041b31f5f9e69",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b0e7f9732c198c36c6af4f4836c8a9079a8955f514fb7a39046f4881fe7eefb0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/bits/hwcap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c02ad8d1a0813c0261584394568d7b34a20938307715d1c227528462217926fc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3a7ae3531bd38ec3c2f9952312c285ac6ec40da7e546f8a020fdda1706332df6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "898c32df26b4e0623aa9f7b335c1827c06376953be422f4898e5b1e78af5e6de",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "74b9a4dfddd88a93a194c9ff3782da79c59dfb477ea04490446afc8765025285",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7710316f319ee632b024e69d5d203ab429c5a1fa69c3dfed12fd8ad67cd3529d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "93b27bd69a02a4b7a4ac4861bc2e2e673ce9ac50cafe4bde2c3f749f5f7b18d9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ea4e746c0c9d037def2c02d85d73ecdc1218fa039421aa96306e1b4f4ab25fd4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f1c63defc4a2e6f7eba695620a80d5f7ee40d0b46878f204c08ecd5b5f5491ae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/loongarch64/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3b318efc85c9db3e2309a927ee044ea58881e7ec1f8da4363d2599dd144fdeb5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/arch.mak": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3706774179e73134264d57a86232fcfd3413389007ef9b7cbe9c5cd31216373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "195ba9de032d04c48cd4f8e03667e734bee7c6c464b0e95dacd8d379d6f31237",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "135408279c1af65c5694f2b3dc3c2a9fec43de618007436fdab561cc56c01bd0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "84d3ee1551ec37db2d8e84e2c4a57f3886e91d65119b3593662ad97a8d5508ba",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "59e5b86571e34b2984a53b7e97400a7eef1bb9363b0abbcc573ecadefbcd4956",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3cb384d2afb4b7bb5bad419d0368553357bd073c3fc12f717c4f77251ed4611c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/ipcstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6595d5feb360d325da39fb18aa73bad3fbfe4eba529aa3e115f7eacc2a840f4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b08f01caae20aa29654181a2b83539b2bbbaa5c69d53903fcaa176691cbad0b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/poll.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e764da4429b5758f22eede1a5d649588d6383750e846c7db5bb60ded0ae9be6e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b6ddacda5a0a53d309686c9eb846bdcba5a37b2d45484fe991630968923cd597",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/reg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cf4d0e33f4859a4b612c95c8ae0dbd234ae2fa77236ecaa68f221d0570e763dc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "135001bd580eef5a2a2111723f9e1e0e19acd5f310f3488dc8529973a4c3ec76",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "632cc8bf7eaad963397c3e00eb691744438ca2ccdd4feab8f2d20d5cc0541542",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "84f578a5e44d0de09ed1f526407b4ea99680e22d0264d0687f02725d08d52b82",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4e6d087dd8b23e5010fdafe0d4d3eb70b80970b2220c5b573d868cdebcbd83ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "107280677fb750543e01b2c58d262de5e24cfd92687208f82d9a632e0130cac7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ff36d587ab1a202a8361fcd3c12d5fc6f004bb25ffbec1126718ea6bfb4594ff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4191e50249041cde8e21a8ba26c04f23a60c8001eabd167b304781865e4fb476",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c4bac8e4c9e13cb8e78c72e55d95b4b31489f9f8cfe25fdf9bab780892ddb59b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e8f8646f39d0c9870ff7cf7cfe462d5e40fcc45b3b175d70b00cb082a670dd46",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a07023377a5cab29b0a45cb6bbd073abb1e2c3e519a31c199e7ae09d61ffab28",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aec6c9b401e1cfd0650c10f916e1fd328494bf95c235b7f45326a790e45c0543",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/m68k/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c6765f973b28de6b228bff2cc4c564b5be92e398061e07987ca822d511ad0e6c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/arch.mak": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3706774179e73134264d57a86232fcfd3413389007ef9b7cbe9c5cd31216373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "27aca57f096e2fe7dffb9a6067a58656c8ee5c269b6cbde0ba83f9a3e1cc0286",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a569342145a865c2bc2c01131a29f1d95d58da404e54d6989fa8e065948bbc54",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cbde7e32f07c8601516ad291b61a26264c77069c93026ab927eb91771964cfd7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/bits/ipcstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6595d5feb360d325da39fb18aa73bad3fbfe4eba529aa3e115f7eacc2a840f4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b08f01caae20aa29654181a2b83539b2bbbaa5c69d53903fcaa176691cbad0b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f3197ba1db9332d14c45339507efea1a5bff9353e607ef079ff10239e1d8171c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b4f640fb7c99b9ae23a131e9b351e138e95848dd3d2d1f02077c7fa3cc1c5253",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "84f578a5e44d0de09ed1f526407b4ea99680e22d0264d0687f02725d08d52b82",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "94784fb33fedca3f08d6667bd807cffe9aa0229ae0adaa543b4aed771b8105df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "11c5eb101c6e1f03727b36dc9404fb9aa03dcb644f2cf317293efcb0b4de25d2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5d62a4b885612eb21c227297ae57129d49abac390d3cdaedbc85aa4c3acbabd8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4bdd09e13282bec714b4e610ef189c5930d626cfc41ad57f42a351dc4fd6b92a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9aaa1aeb099d0140e0520ed808462f9e0778dc7f21a8d3fd5b88fc0e305f1b25",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "baa927548f6575a4ce17f51d191b640f6b1570a75ca50450db3506cecd842349",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6797b9f674ea6e2aec3295bae936179e69c9334d335864d6a494ddfa60a0c417",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b6a12ad4da359d9bd552fdd635672cd5bc8be12fd888327c8c6a3769729e3949",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/microblaze/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "620bf2c4a44b0a36c61e2a58d932905da6042412cff0897ce0d1ecebcbff55f5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/arch.mak": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3706774179e73134264d57a86232fcfd3413389007ef9b7cbe9c5cd31216373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "64dde0be677c9fc0a58cef9c721d980ec5c110296817a6b7350b2404e9f7fcc7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4bfcc9b1f8b55a36c7176b27e31a9df273a670a428bcf96294339a4eb225cbe9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/errno.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8bfc6e94af0fc24c77a15462165f1c056c0331c19099957465df6d3a8dd69040",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "79630b1746fc6a9a93b40f47c06f223cf7c2417a0e650f198e609669bd859e00",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b5565dd4ab23b8923f0c0ebeef36cae9ad6593b6812446c599dbefa3c932d398",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cbde7e32f07c8601516ad291b61a26264c77069c93026ab927eb91771964cfd7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/hwcap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "640d0116a36d5911b568c71a5d0a692c1c30213147bf273c308e2787a923bfcc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/ioctl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7125a8b247c7f74c1770d9087341096218f66cd5d30081deb204b4194c6d787b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/ipcstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6595d5feb360d325da39fb18aa73bad3fbfe4eba529aa3e115f7eacc2a840f4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2c4a812047c647e16bea6f619d7d232e7e4cdac1e89d859af27dac4de97e8c60",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "07846f952baf0293cb7b1bad71cd1311fdd0d1ced0f6a3eff34336589f5acd97",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/poll.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bec9beb8b894c3f4b279997a68ff06a94edc01ff2e8b738f37fe25800700c9f4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9cb48afb01d665076529ad32d3812b169bc5cd5e05af77c9a7ec81c0dd9022f1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/reg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fe984a8f269eaedb4a1defa79effe7445280f0d753f14969643bdcf432b48660",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/resource.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "555843f3222730a32f78147e370a9d1ca5cd03b406806d72765efe58d4c39757",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a8cbc6960bae6490f596aecc939c2baecc85a21ac4583d5ee1e1a9192829d783",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ded55f76102566d9e4dc70f469a80302e727f1397cb619a3ea80baf3eebbfa4a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f009e7815c80be737e365e067c6779650ad3cda77d99e3f6bc52be895f8757eb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d9379e918eb16d0e59c20ad90d1e018303e50894623c87b8f838d20118307d18",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/socket.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9e3dd20c79191f0d1796a97afd3ee0dd95f1c43213033cc11984d9a4ae1fbd1a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb448ade27078ba6c423c6e17834a4e76d894a582b11c6e84b4967f119b2741e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/statfs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "866b5db8fddcf67dd0e8bad4900c9430fb0ad6177fef39be45fa98e3c8f7ec4d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6f018d5bf553a82346564388569ffa1091cfe56ec0c134b8afaf414f820d22c4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/termios.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3b65d6a34f5ff924306055a12cb9b6d3e8132c369b156853d07498228354a82e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b3ff8b12bc5a249516e885803a3b23800a1602ab4e5191dc8e824ffc7f0fc501",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7f081208a13f9c0e92f82309ba4ea5d677b06116909d49e811c06722297fface",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/ksigaction.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "561801f9f0a2259159420f336921ba4725320e5b47f434f93f8dbd7e7d1f9402",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "75359af35d76a48404dbbc148ce0a21991f6c82b8062c62245a53c848e2f1a36",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ec01b386fadc3b3b93d5c38986771f0bc0fda1832339a9167f186e58e9b2a5d1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "81258de42dc35fb3318064045c387e88a90c955821b51a15af34ef25c9a85e13",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9cff95af28c2c840344dd779c01ed2c68e7cdbadac544aaff9c4287bab257111",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7f7e6fca691e0f3376f3bb9f440f7e56433646c5ac958521b7c1924214702e1d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "234e6a3c440b26d34e74f635e50c831e5557ac8deef559bc1b6c64c38f8eb5ec",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/errno.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8bfc6e94af0fc24c77a15462165f1c056c0331c19099957465df6d3a8dd69040",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0120822db091ca064fc893a137fe9c8074fed4ee8e3daec7e959965fb71a3b8d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "28d738303d9245bd29152519827faf1b62acbe650d79a283c02f8def48791a43",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b0e7f9732c198c36c6af4f4836c8a9079a8955f514fb7a39046f4881fe7eefb0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/hwcap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fddaed7bb17e97de6d82e09ccac8cfd9d79cf58400cd73b29cdeac3b2c8638fd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/ioctl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ee3034aca683cf201d707a609c11a3e029e93111d413e5cede3dd3f35691de7a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/ipc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "da7144992d6a2d519c0882f507f277749f407f7b608ce6ae8f7035e36621a95a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2c4a812047c647e16bea6f619d7d232e7e4cdac1e89d859af27dac4de97e8c60",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/poll.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bec9beb8b894c3f4b279997a68ff06a94edc01ff2e8b738f37fe25800700c9f4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9cb48afb01d665076529ad32d3812b169bc5cd5e05af77c9a7ec81c0dd9022f1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/reg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5cdc85ab6cae5a42c6b0f94b33d6bce5f7554aae8a47d398021551d50f5b99d7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/resource.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "555843f3222730a32f78147e370a9d1ca5cd03b406806d72765efe58d4c39757",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5e0bfcbdd9e8677fa80cc05ef59edd7e2c85b2b5e0fb3d32a0e4bc32c1c5a839",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3e79f7be0bf00a05bfc90a0a41696c469471081be6e00aabd89726d6f6384b79",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/socket.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5cf0d72b9e44a62a70b7d53a6cd2edb01e998e5b10bba7527c5c3c013bddcb61",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ebe1303dc6c6d9b774e33916826793ddad9197408c4d83a5c1b888dbe2b6dd1f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/statfs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "866b5db8fddcf67dd0e8bad4900c9430fb0ad6177fef39be45fa98e3c8f7ec4d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "60b1a5575397d6a646d4441c0b7964a9e78efc728438cde294a4788b84558c67",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/termios.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3b65d6a34f5ff924306055a12cb9b6d3e8132c369b156853d07498228354a82e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e295cc3773119360b55479b2542b3709354f75a261cdbcc4ace31328e00928a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "550f9581c4b2c25198d6f62f9f137cc6d1beb6725467e1f582ba65fc89384d56",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/ksigaction.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4a67f48e88f80cf38d6027e5efcf73ec63c2e60a7632a888be73b30efcf33ef8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c1b595966f3f29d1c3436cae1f1d19adc56b01589302230a951d2157b483a681",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9eac349f091b0ec449b7a0d13071dff3b7174f3ce0db77da526d63641cc4f3bd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "002bb8fc0c2c6cb22bfa33911aa8a6db67fde69cf29313ae338f7cd4e4c81840",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mips64/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "12b09d3173820324ef5c4d0807aff7d9304cec82db8885dbf97aea60cc215ef0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/arch.mak": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3706774179e73134264d57a86232fcfd3413389007ef9b7cbe9c5cd31216373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c5c581d4e1b768571df65eb41c8900bb06736739f7aeb700e174454c2c0e965",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4bfcc9b1f8b55a36c7176b27e31a9df273a670a428bcf96294339a4eb225cbe9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/errno.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8bfc6e94af0fc24c77a15462165f1c056c0331c19099957465df6d3a8dd69040",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "79630b1746fc6a9a93b40f47c06f223cf7c2417a0e650f198e609669bd859e00",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b5565dd4ab23b8923f0c0ebeef36cae9ad6593b6812446c599dbefa3c932d398",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b0e7f9732c198c36c6af4f4836c8a9079a8955f514fb7a39046f4881fe7eefb0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/hwcap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fddaed7bb17e97de6d82e09ccac8cfd9d79cf58400cd73b29cdeac3b2c8638fd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/ioctl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7125a8b247c7f74c1770d9087341096218f66cd5d30081deb204b4194c6d787b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/ipcstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6595d5feb360d325da39fb18aa73bad3fbfe4eba529aa3e115f7eacc2a840f4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2c4a812047c647e16bea6f619d7d232e7e4cdac1e89d859af27dac4de97e8c60",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "07846f952baf0293cb7b1bad71cd1311fdd0d1ced0f6a3eff34336589f5acd97",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/poll.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bec9beb8b894c3f4b279997a68ff06a94edc01ff2e8b738f37fe25800700c9f4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9cb48afb01d665076529ad32d3812b169bc5cd5e05af77c9a7ec81c0dd9022f1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/reg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5cdc85ab6cae5a42c6b0f94b33d6bce5f7554aae8a47d398021551d50f5b99d7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/resource.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "555843f3222730a32f78147e370a9d1ca5cd03b406806d72765efe58d4c39757",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a8cbc6960bae6490f596aecc939c2baecc85a21ac4583d5ee1e1a9192829d783",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5e0bfcbdd9e8677fa80cc05ef59edd7e2c85b2b5e0fb3d32a0e4bc32c1c5a839",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f009e7815c80be737e365e067c6779650ad3cda77d99e3f6bc52be895f8757eb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3e79f7be0bf00a05bfc90a0a41696c469471081be6e00aabd89726d6f6384b79",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/socket.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9e3dd20c79191f0d1796a97afd3ee0dd95f1c43213033cc11984d9a4ae1fbd1a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e575b0827d80f4536f5dab27232019c442f574da962db2b62409d3dec23fec4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/statfs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "866b5db8fddcf67dd0e8bad4900c9430fb0ad6177fef39be45fa98e3c8f7ec4d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f4f6fc0d0fa85aea5b3affc8ffb4c5f1b3d9ae5e19b7846fda81debaaad05103",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/termios.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3b65d6a34f5ff924306055a12cb9b6d3e8132c369b156853d07498228354a82e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e295cc3773119360b55479b2542b3709354f75a261cdbcc4ace31328e00928a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5a48573ad41099321404a8981a391586db95c4c083a9179c0276f6d56f2ed562",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/ksigaction.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "561801f9f0a2259159420f336921ba4725320e5b47f434f93f8dbd7e7d1f9402",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "60d4a686de4439f57eb3d4ae3ad0358642d2576771fa4ef9df83acdfff5c4e8f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9eac349f091b0ec449b7a0d13071dff3b7174f3ce0db77da526d63641cc4f3bd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e4f017d273b98899695a220c05f8d541c50456f3ebed6b38059b95b858258b59",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/mipsn32/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b8f393f588a763d4126e677bffd0b2789006137d3933911dac6e2dff3edb50c5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/arch.mak": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3706774179e73134264d57a86232fcfd3413389007ef9b7cbe9c5cd31216373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d8478bbd41d287b2b76e3a744f385bc34c815fdec2adfbce41451a647a997f5f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ac48fa83436094c4411345a34ba4f0bf7a62e0c1cfd53a1698bcec28dc0e123d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cbde7e32f07c8601516ad291b61a26264c77069c93026ab927eb91771964cfd7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/ipcstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6595d5feb360d325da39fb18aa73bad3fbfe4eba529aa3e115f7eacc2a840f4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/limits.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e4e9ac7351b7ceefc7bb77fcbac7c768b4235484bbb267830780cd77be0715cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b08f01caae20aa29654181a2b83539b2bbbaa5c69d53903fcaa176691cbad0b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "135001bd580eef5a2a2111723f9e1e0e19acd5f310f3488dc8529973a4c3ec76",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8d691bd8abbec8e624d296778ed6f462ff32a6d5c289a37e5c63e369258ea389",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "84f578a5e44d0de09ed1f526407b4ea99680e22d0264d0687f02725d08d52b82",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b9e6ba44a676e6a4e7c2bde2d86a5f3b2830ed8c4a0c54a578666239590683c9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "76f7aaa3c9ffdda544f02b70ab5f159ff585f530c03a63541feea674fdeb4c18",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "18036b11fa40a97e14aa4359ae6019f0d281cf76f0d542cf472775348aad5a87",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2b5486125c0270dd5a6329be5705c8a4ec20d3f9cec49d098b553eb9d5a08d2c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "baa927548f6575a4ce17f51d191b640f6b1570a75ca50450db3506cecd842349",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "57aa192fcf52f7ab7b10d28812fd3d0fac02e1bdb7c2341bc01bf62d57f3668b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ac21017ae3b1c7a0eb4902f4c062a7e0dbb356c3969e5431c058944f9f14cdd2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/or1k/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1f5c442209e6d469b614fb828a1e0eab525321ab39f93e7b0d76816c3ba0b565",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/arch.mak": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3706774179e73134264d57a86232fcfd3413389007ef9b7cbe9c5cd31216373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "68caff47ee83951fd1375c090ecb1bbf4aa31b35708c7acbefd2a451e72a6508",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a1fa51128e3dc79fb723fb60de4754c4885685ee81fb33e92bad556ce4d54dc3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/errno.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c38fe2c4264d4cfdd597ee8f64afe25476959d936d5a4fa06d82dff478426352",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e4a7466959f3a81f2ae4f3f70a90d50a0e7a85d9f31db375af88a27fe7024d1e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "56f9bda143cca6e34999897b73cb2c3c3e857c7ce5b4a68fc8b656e6a941693c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cbde7e32f07c8601516ad291b61a26264c77069c93026ab927eb91771964cfd7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/hwcap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d26066a940089207cbe32afdc4ee2514e3cae7d4f9bc14d033c6b308f5aa2ca1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/ioctl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e75391c0406fb4988b597779e6a47dcdd125f075e8f2cfb12fd7719892cdb0a9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/ipc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "63c1c9cf9979359e4db0dd24c9cd58886e3513dfca0c997f61baab549fcda07b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/ipcstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6595d5feb360d325da39fb18aa73bad3fbfe4eba529aa3e115f7eacc2a840f4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "544c45d96989c2f8aceac53f557c6b002b67c9709a02b823a7779c09da6c9681",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b275e73429937689c40513c4a05afdb8ba2e50e2f5ca3285dcb323682895a2b0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f98508005f93563158f3f257bc1d13a19ddacf2a4a3e336dbc5bacfabb18936e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0bcc27e904d2273abc4a2e70d2c4cd44b98f34523a89150bb6645792b0f9875b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3f6486c016a667a4b7986b6f7a0682385b373ea4bcfe4d1743f8aa9dc9cb74bd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f788f58e3f55d929f3bc666fc052f876146b2f89981ec17876ad11b988ad8416",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7d42ca1792f9d35ce7ace6167b7a43820dff7a0f52bb075822bb8c6d77bfbbe6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/socket.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "992c3e16060b5723279a283ffa8611890e92fc4cf031e8eecaf1de8c657a0259",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a7c06e8da65e143e1484b511aa8fad42fdb5b3fb4614c851f3cd8a5863b788ef",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "81fd05476a05b874644e6fbae0edee2d6f40aadfedcd31762b6479e0e3cd79dd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/termios.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9b337ef5f1887d0704d17465c413e7e1f62c924831da1fa6a73aa08faf7b2e2d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e2263c09988af93a6b5211ab7096c32f874f6a999513fb678f93c895e6e559a0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a844b76c4cdb440045a5b1afb1da29477d4dea3d29ff46037bc418dec37aaeec",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a387bf9b514dfd8aa517e44a395169e559e0a5339d3113c6e56bad441baad41d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b356bfc0a86a7b47aa812277e3e34b992bc0498554c6edf0af676099fb33ee5d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c151f6d2d6c61051fb7808f674c4b26d1149c05a315ff234e81d1a49f5ea167",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ee37e1c4dfac668c77d11333db90ca8398238da742195ac979d7d55cf1ede85e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d959e817c4e0797cabbd349f4a0ba221b30acfff8bcbf3dec20939208aa0d139",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "173a9ae3d6488cfc8999afa11eeb20d010e20a82fd6de4b8360300c42c71489b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/errno.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c38fe2c4264d4cfdd597ee8f64afe25476959d936d5a4fa06d82dff478426352",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "74243c7163c602a5235d37ccff0e11d852f750f12f53367df03a5e5f658e5d27",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2d6ad208871bac638c94605072438aac7a90d49dd7b2d2c0dc989eff0f33b481",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cbde7e32f07c8601516ad291b61a26264c77069c93026ab927eb91771964cfd7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/hwcap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d26066a940089207cbe32afdc4ee2514e3cae7d4f9bc14d033c6b308f5aa2ca1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/ioctl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d20077b733365b6ccd952a98078f7f9f029f94a9dc79d5079594d1850fec1338",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/ipc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "63c1c9cf9979359e4db0dd24c9cd58886e3513dfca0c997f61baab549fcda07b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "544c45d96989c2f8aceac53f557c6b002b67c9709a02b823a7779c09da6c9681",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f98508005f93563158f3f257bc1d13a19ddacf2a4a3e336dbc5bacfabb18936e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c2ee99c96ea8dd6cfaf5c89a4a78069a48f32f2a147a5f3ee6b8cd2738ba6017",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1d5cb541f2f64f2cbd11b5907b0fac4dfb259ef5d59f30dfe786c0bf453eff88",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c6c1d7325c1b0a135871824eec1d311acee9d0f2b4dfc1dd2f6c5704cc70126e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/socket.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cd8145c5265023ddafdda816961ba186d119fcbf34889111359fc3449b98c72f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "78e7e415aed0f4570f62c5f7c16f6b2a9497cba9d2450ca37dcf0acf19d78a11",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "363c1e1c24844372383190ff4ffbdee47905653b74df48acac08f2f1f71351b7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/termios.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9b337ef5f1887d0704d17465c413e7e1f62c924831da1fa6a73aa08faf7b2e2d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c4ad3c491b2fddb8767211d10da2287d2a084659a81ff13b671de4d5583ccab0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "367c90c83052df07be945dd114dcb8e2b244967413bf4aeab1bba281ca5f2fec",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a95e634bb3d12fb3c0790ec213f8d3a8b1ea50ec5a19d21152416ad11a1010e1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6b4970f33b47f65299ae8de5e54f55eeb69f7ca171d2c7c2a2a38b0fb23cbf69",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "33e3cf0d0c301f183bdc8794b1ac3a09fca4a49aff66bd2fc7383289539f90cb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/powerpc64/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "267d10ff0b2248442015c61998ab6153da326cbcf629308e8028106d02b6a47a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "980cd360a91606ec751d7db67d19a474d3c2317ae80c99eeae728c18ee6b5302",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "145a25df6f2100b0d7e5685858a3233265711f277cfdfb6d9b3c47061a8e0a81",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f978efd742503ed8c3db431827a95ef8e47308f5f745fa4a6c75b62cbd3a3331",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b0e7f9732c198c36c6af4f4836c8a9079a8955f514fb7a39046f4881fe7eefb0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/bits/ipcstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6595d5feb360d325da39fb18aa73bad3fbfe4eba529aa3e115f7eacc2a840f4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b08f01caae20aa29654181a2b83539b2bbbaa5c69d53903fcaa176691cbad0b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f3197ba1db9332d14c45339507efea1a5bff9353e607ef079ff10239e1d8171c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ba4d9ba04db86677e760db45022e23a14244a804a5e28c9d4a5cf8199561e280",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "84f578a5e44d0de09ed1f526407b4ea99680e22d0264d0687f02725d08d52b82",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2575352b7991c33cf72341353ddf4f55761c68eb3d46a7963aa6f4a2c70805f5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fc77bccdc7bce58a77e634888d3c4e218cd3a9fd5d5f706d1dc5e5f518d6bb8d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5a90cab50583cb1067d40f60c03574c12f1636364da35747cfc17ca46ab9d008",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d998789c799cc499debe0d4b04ab38e8ec3df91bac8fe11eceaa303e18cbe7a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb734eed5e92d1c79624e8e9bdff04c86564d3084669a69a78bb7d1ac6b8ab6e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "61c4634514603e57d56009b6892a3de8b4f7cf007fc2bb09ac8fa85382254a3a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv32/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d8c79cf9dd6c28b22dcb44d096f43f32993c9139ac59c0a9bd99fd8607ccaadc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "801fea442f77a513bfd9bbd4e97f2de351119db3a089c541978d9b96b0c5d37f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "42579e79043e59c14997350a49ef22d5edd41cf39ef21bb405c72297b5a0268d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f978efd742503ed8c3db431827a95ef8e47308f5f745fa4a6c75b62cbd3a3331",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b0e7f9732c198c36c6af4f4836c8a9079a8955f514fb7a39046f4881fe7eefb0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5f883846898fd0379844bc6db9082a7888fa8ab36c81c46b5b40fabf348961f5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b62ee8535e28366fbe421a0902eaf331fc44bb2c8a31d17e8ef46c6ad0239b81",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8768925c6a0ab18e181513211f2a1eddff11da689eac3b23e39fdb1943189760",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5a90cab50583cb1067d40f60c03574c12f1636364da35747cfc17ca46ab9d008",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d998789c799cc499debe0d4b04ab38e8ec3df91bac8fe11eceaa303e18cbe7a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "be6e67c66f879ec8365f40305fe770c2e79bf5580b10981a4426715ae2aac9b4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb734eed5e92d1c79624e8e9bdff04c86564d3084669a69a78bb7d1ac6b8ab6e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "11a04ba4466e3e7af8b1ef381d80eceb0ec6f1d6bf06637cdc72af616b9b494e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/riscv64/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aee79388b17a87c75c99491d937967fae8fbbd8bcea081503be86118e27562a8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a7266d366e7626e5ae31941a4200fd919e9b168309aad244290991bdf369c7fc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0fb609b69f89c464df750dd0b57e25278ef1b9baa59c1063bfb61aa1020691ff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e7bcc6d6cc70e87197811e81460afcffd896de2a31c9aab93db8b9e2a06428cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d4522b0e4b80959408eb8faf686892ae25b6cc17ea407a246759e83fc8fe18e8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "948ad75e9afe991a97b1ebde7d38c77e1b6d53828759610500e4f884577c3bfd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/hwcap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "153430fd91ee789e5d2d008d9077a55cc6dcf9b3ec5c1004924035d78f34c176",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/ioctl_fix.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48e9008ab6e7c16acf356175877ea4aacc1d75b5b0482b47490ee14c62548bda",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/limits.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1cf68647701c5ccf850d6f092f1dbd1460c2b25931699b423cd3b6a98081885f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/link.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9255cb063783a12d3b37f6ac636dc6bc582f768e6793315d9a9ec11260c89531",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4b340d40c15886d6601470de976033327f8ae60eb0ba3d16180e670b39bd52b9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b4f640fb7c99b9ae23a131e9b351e138e95848dd3d2d1f02077c7fa3cc1c5253",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c30471467517850ba651d6dd10aa46a040200166c1b6cb666ff89f86ba67d952",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "667867b840b421d15093847320ed5e1cc3d67966d4b4b712b1c5c8053297b2d6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/statfs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4fe416ea851982eeab8b453171a09d5b4aa0e25a6a85e74410325a03d059b978",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2dbce12407a049702a701bc9ca1911594f42faa51348ea999c0c790435011885",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a6021813ab5fcdd7240632cedbf157dfba683b9b611f2e1ccb04b63e83cb64be",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "33e1710a590811d2adf96fa900b65e4ea96574032ce57874e58f344e45253316",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8d00c8533f8fcc293ef6fbd9162e7da5a2b79add3af145a196c7ac85d94b3654",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ebb6523968737dfc5bd718a1fa0bc4a850f9355cd1a42ac30d2e4b18f6886cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "97f0a35801bf67334e6fabb607f38f8fa20adfb182f86f25aa7db63e3f959f96",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/s390x/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "02312cad4045e2b962c5e82f598d9ff0f4ac257c1910835e7d863383a83ddad4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/arch.mak": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3706774179e73134264d57a86232fcfd3413389007ef9b7cbe9c5cd31216373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aec76b87948601de6d212caaeac74bbfbecd1f168ee6c4758809e7bd91b871d1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "82621473c1e9ea973622123b1648a3945e4170d68d1e2eec9524b77b22314965",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e5ee1234c28c5a8ba6b00e5565ebe401edcdb3d20e7f2797e490e54f32e27175",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cbde7e32f07c8601516ad291b61a26264c77069c93026ab927eb91771964cfd7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/hwcap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e1485251f36987f5a77fbc4cad94b3c4676a7dc47b857db68ea33e6b3befc218",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/ioctl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6de9bad6625b032b7384923fdac6b24267ff4a3df08c6903011be9174aa8d62e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/ipcstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6595d5feb360d325da39fb18aa73bad3fbfe4eba529aa3e115f7eacc2a840f4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/limits.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1cf68647701c5ccf850d6f092f1dbd1460c2b25931699b423cd3b6a98081885f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b08f01caae20aa29654181a2b83539b2bbbaa5c69d53903fcaa176691cbad0b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6700ab94b72bcb49b7a35a39b36d35a7e3a6e58580c500d82283dcc0a43390e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f3197ba1db9332d14c45339507efea1a5bff9353e607ef079ff10239e1d8171c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "111a8641f3b8c7c0208c18fcdd1b74584c7f67cb65228fdc405a140ca823431d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0d593507d39f76fb9c0094f6fc053fef9d5768560f6e26d15ebe7a42e9047e1c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1d75b99dfa6e0e932d3a047bd42c9b96c96c0da26240d0f8a0740466fc991153",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ddd398b475596f2a5e68fcdbbc6167c2bb0468ef489d42e9a82e6a40bb81fbaf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "24230c79bd2778d923ef9b0f01fbe1368a317af4771238cb2be33b21f8ed3de3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4c8deb6c9f6a32e4bc08aec78b53d743a93b954accc907f45d1c138bef2ea526",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5f213fa47ac056db6daea21b08bf1cb44a5b8f63ecd71f6402f218a502a40d79",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/ksigaction.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48875838ee95ba9ca4d8298c947b6e168ad9a4f84a1030886fad7e774cda1b23",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ec92d39052bb822d4b1339877b4b1b5335edeaaa5374a547849cd741a89bf12",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "33c666712ae55e178b8a85bef3a61eb62d9483d0f9164b50c36e583e4f9c3b85",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "77b841cb8261f800bafcfa28ea3774597639ceec65cce6775aa5c944320b36dc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/sh/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "568301e13df59c525851996438eb52e55dc68fc8c0ea28bf0c303b681439735a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f6db976cf25e5f6e28182169c623903420f9a3b39b6da5b83101a01b2c7d0230",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7b0c6c383819ff5aad348ed8131f825199e8c45112322fbdf5edadb2c236de2d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ac6636322cbc3ed8f7a92daab02bb49286d8189125a1c08f496721e3710193eb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "406af96f4d9e50a1191873aa00f3d4c4918065cc791492fad93bdc45640dde79",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "de4738aaf93195145476108f536039c28dc572aa34ccf3ce099142266f9007df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/io.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "980f6fede4761e20b269323f368305d7879a81324eba0a4a4ad446e344a48c5e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/ioctl_fix.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "27ae9669913d348ba770988935f48d5b946cf99ab69c2df7bf55d29a63574423",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/ipc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1e28622be1c66746d8583631285e2f54531306492b8cb44e00475140559e0c32",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/limits.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1cf68647701c5ccf850d6f092f1dbd1460c2b25931699b423cd3b6a98081885f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48869831c0f6fdad38f1e91b8a19349ce9fa0380b196fcf384bb9bbff44b8d33",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bdbf9c4602883b17aec0327e161a1a4d36f2df64789c85e48ce330780dfdecd9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b4c6ba3d3f4c468fe975592d3468d41695437fb7cc7a6957af6ef88578c11513",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/reg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "264f7fa96d77808c80c34e8d2527c1f2f41e5f35d358fceafd6c525f65839420",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "55a33a75477620d54fe90ff5bf9047496b1af37a5cac8c941a6c27e507c28cb8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d5436951a85ff2798da0c2bd9fe86e6058d30c64bf0f40f9d71af2c5878083bc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4840ce407ade966ee34779cef2e60837f61bd0b58b2537d164cbbcac11fde691",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d5e7714ba44f31f2a52c331e254aa19553d21d3367bb16815559eb22b58e1b7b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/socket.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9c4926eee0f24b08dc72a616fede3cf914715650f8ca048dc6a1afb78cb8de51",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9a5a8a09b887e3037c7d2562716a86c2cd7b06d4c178730f701447e4e83071bf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/statfs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "14b834e5deab3ef04219d041e975e2c63c410d1cf1200e26b4d7c8329dc6ea2b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1bf1c9cc891a61038358c49802c1618419fcfc4c6b6a13e1c30ea44b6f50f2f8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d61030d091d6e283b5499f0d2a6af29eaa62575ef8f6e7a546c15e1a8353e2c0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3dceeb0644f95a5003201705ac78ba869b595c729d868d56f4fd84824a857a7b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/ksigaction.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "42e3904f80c1a6b56b0df08a09428ebc30115e7b5916ee401d1cee08c0cacbbb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f665c811e90d690a66a933661f3ec4d1947519adebb774dfe3f0c0e0fa900960",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e20e6911c4197c40088a487be5447817442bddfdaedfdb03da8ba7e322e8a553",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "432af2ac568cadb1f6d43b811e1c8b3fef4525bde11397486e2c31a828f7cea4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x32/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cfdc5cec5fa4c847b34f94fea44fd247b518c626aceb6e08b00caab4168f22ea",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/atomic_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "61825911e6ff432180829f3fa51abbcd41618b05fdc746006901c69f2df41306",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3178d6112df2fac8d2ad0331ea956a9161ca38780f1e01569a97a4d76a40071e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "406af96f4d9e50a1191873aa00f3d4c4918065cc791492fad93bdc45640dde79",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "de4738aaf93195145476108f536039c28dc572aa34ccf3ce099142266f9007df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/io.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "980f6fede4761e20b269323f368305d7879a81324eba0a4a4ad446e344a48c5e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/limits.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1cf68647701c5ccf850d6f092f1dbd1460c2b25931699b423cd3b6a98081885f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48869831c0f6fdad38f1e91b8a19349ce9fa0380b196fcf384bb9bbff44b8d33",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b4c6ba3d3f4c468fe975592d3468d41695437fb7cc7a6957af6ef88578c11513",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/reg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "264f7fa96d77808c80c34e8d2527c1f2f41e5f35d358fceafd6c525f65839420",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "06fb35f5f6ea72aa944795600d8bdf05a59b501f13964cef6f925f52e602c5a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e6a786d963fa17e3f14986b63860c07d3872061f4e964c3d899214888a1f70df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2d19278fada3340d48888783f0567b7f82946fc6964b19b77c07190ba2717400",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8cc7bb3263e979b7fc3bacd39a9ce5fcb33d07806944f05b1be977d97780e462",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/syscall.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9a1f95e86f647cb81c94b70cbddba8989df6dae2dc51f86ac198399fc9e1f0ad",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/bits/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d61030d091d6e283b5499f0d2a6af29eaa62575ef8f6e7a546c15e1a8353e2c0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/crt_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3dceeb0644f95a5003201705ac78ba869b595c729d868d56f4fd84824a857a7b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/ksigaction.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "42e3904f80c1a6b56b0df08a09428ebc30115e7b5916ee401d1cee08c0cacbbb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/kstat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c1fca63f2aeb85bfa2343d42e73a80c8ce42c84f4dbfacaed43864da5f2bb85",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/pthread_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aeed976249571c9150401ee20e3d307516872bdac13665d40f0e5bdb62ffb57a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/reloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6ed9364cb135d9dd13f626691b713f73e6bb3d114121aff99dd26f389381925b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "arch/x86_64/syscall_arch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "11982f6196c27975d0ab0c55e0810eaf8ff7abcf4d4166fc06917b30d025f306",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/__xstat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bf72a1c4b149dfef04211c4236ed97698b9be17964226d5665cdc2425e59b148",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/adjtime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d9647f8a026ecb24572411cda68d3c6904f323c0532c44839cd589cf7b5decda",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/adjtimex_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2c41a727cd13c83124befc25b19016a863f0d02a2eace4b6013850a6b60c0220",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/aio_suspend_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0176c2b573ce053d835f79bd2e5c7620c27529573e98090ffbb41b8a81eae3eb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/clock_adjtime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "328bf604d1ff25d8e5a3305d815c6a5944ed018a28a5962fd87fc9cafbca0fee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/clock_getres_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5a936338a118d7bca8fc5e7f7dbcd4ea1592531848c0ee645782663816f9f341",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/clock_gettime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "da16d06876ad967cdc0eef5142c7dc9cf6626b4c18636b1ffb66f9bec4043157",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/clock_nanosleep_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e615c3e152cc535d2193c6488817cb8a7f9b340d048e09269f63596361fcba70",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/clock_settime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0db58067cb2a311c339ce89e646135e54f2a6d78d3d3c60790717d379ced3d12",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/cnd_timedwait_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "763a13bf63a01215e020767a253af42af78e9280edf71f66f9ee9ed2f146ce71",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/ctime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "115a757ced23097ab47de4ce3bf5bbd351f538093d7ff04da29832f1983a42ad",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/ctime32_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "90e62153463f41284765f46378807ed2b5bf4bf87b5425664358ede7c0c0f8e6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/difftime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f9a50df1abccf3c127fdf6eecbe5c55b6f518b217db212c5c21530d1f1cac707",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/fstat_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cdeb63d91c7f9f37ffa38b73d5080e2b96d7456c95614b2715205f1bfe38bcd3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/fstatat_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fa2941f6cb50cc3d55edefd236f97d58fc515c846b953a66f62097b537899164",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/ftime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aa57d729f81fc03b3de2f584c2b65fc1c2da43275b3ce2b1145c9b6b7664daf1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/futimens_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9d7901cbb48190e024832d0d0a4f135faf92d1f5203fe001f23cd006109ffe95",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/futimes_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a9dc6b817d9df5ff943e902c2d38168dc9f910e86d34eef9e6f601f0d390e2e4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/futimesat_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dfc9960c0ff8e94ac016bd17995d271744ded03febead2d949f86c3ac1c0dacf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/getitimer_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bb2b5fffb3dc23f5f1c42db49ff7c0273fed751b9640f0c1ac82a654c85b0ef9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/getrusage_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5d7a72bab91caa991d56e749a39e15b54ca77669e9de3aa1c793776bd717515e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/gettimeofday_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c335ce504bdb9e475319210809f616bfc30c579c12f63aea9ec686300069e22",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/gmtime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "412c19b6f0fb97d683863a1aac24bf371cff5fe711ea955b2cd1ad6e5364b6ec",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/gmtime32_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e45a339588f139c58de006460e914356e51b8cc95dc8cf24ba5cfc448a2582e3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/localtime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "197c88b7871ad11a3ce5dd608eb44cc4b1e1ac72155357f75958086270d6abc5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/localtime32_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fe9ab0535b23f291e3d56cf80a57a4d92f7e6c8f3d3b440ad678cd08b5cce19a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/lstat_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b3798bcada47cb9052324c89585d73045454a39622cde3bf98b26573b20b0ae3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/lutimes_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d09efca021585ac9dd5bb029b7c6489ffcbbd2a2f3d4d621b4afef31e74c6494",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/mktime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a6752e10f569dbc576242fec4d12ae8d2a5edd52d848a23fc0d741f631804f4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/mq_timedreceive_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6f7da5e44eed6b8f79da57292e2ab9b2587100394a75828374c60e13917c5fb1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/mq_timedsend_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f3a45f9df704835ed4a4559c7fb5d54f87265bc58f3af2c03d2bac4791c11b49",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/mtx_timedlock_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "47d7fdf57c34233afa69aa52b375881ac9a16b64e137b74318c0b8ed176d8b89",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/nanosleep_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ba29427372b487af1c5e8a7089bf07f52035d6307408121d986415f016e36b55",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/ppoll_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a83e6460e95d33bb52188ba1440b07be71f95caeae6a5124f7f6ef5cac77e1e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/pselect_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7097f44996a57c27bacee95c10d004ba5a4e09a9a6ced5e375ce729e698a9147",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/pthread_cond_timedwait_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e7eb4fdfaa50e5341c2e4053d6911540dad56d73e5de35ec77fc4b50d9ccbc3b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/pthread_mutex_timedlock_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "40ce5d2771ef9ea7df84323b6ce68842b460db6fbba91f15c727759c5f15880f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/pthread_rwlock_timedrdlock_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "69886a742c94c5a65e0fd9eed3b276621c666036b1590e37ca788ff66dec8b91",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/pthread_rwlock_timedwrlock_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a982572a8d25e2aef6c106b9d121eb75d9ce55910117348918a6256dde790376",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/pthread_timedjoin_np_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8e50ed49d6424b44e26aebf5768b055dbc9b1bb9685adbf8c7af6fa1f04fb2a5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/recvmmsg_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cce6e472ce6e7fa68d8861e2d0182541c4e47409171ba2f847efeca7c8de04e2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/sched_rr_get_interval_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cbef9dcc61abb94ff51e3cb4871ff5f1780f0ddcfddbc5e21e25d45e9b0d7a31",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/select_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fdfbd432d147beedbfdb26ad10107ea4945964cb99641153be3d6f44ec3ffd08",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/sem_timedwait_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4f747ce6f7302160a0cf2e041c1e7c118af8a11d7d8ab2b5baf7cc8a4b156cff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/semtimedop_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ece982ad8b1cead366e777df08e2ac014f729ab4915f4c16c9c628d928839c7f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/setitimer_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "90063da0c0f0cc761a65ee1b72d29826ec1364b79430d32109a26bd8c5cc1ed6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/settimeofday_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "83255028634bec38988a6c7c394048f191bc11a9fa6a6df4d0315984b162cc56",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/sigtimedwait_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "122de363424827c0b382afcc70b59d38802887e5f8363ec9a1a68f89f0464e02",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/stat_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b37f071c7d5cc81c7528c5e3360fbcdfa0a5003007cab0070dfce91d9cd6f29f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/stime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c77368b11f9459891d686d4752d07194b7de04abd5f8c8d71ec3517e4cec923e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/thrd_sleep_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "db9f4abf7ae13319676beb41e7c0202229474e182341d36fca67198b22ab58d2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a8650b08c55a12d2a251f117e3b2e6e1cab866f24f294a4a1f2b1710f443854d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/time32.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5313ada45085bc06420685b0781194c9dccba4e02a3d70a4035cab1f6f8d14c1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/time32gm.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2008e123d376ab38c80afa08e0f5c8dc3fd72e666e15a415e0cecb50b1a39152",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/timer_gettime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8b75b8830afd6e55110e9d08b343cab46a6268e186fd1e31e13e068eeab538ba",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/timer_settime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6037e6c2235866b6365d238f933501ec6ca0e27a0d43e31b72b7dc8696a1ed8f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/timerfd_gettime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1eed5c5847046cb34ff1b117de91d31b877f82be511341c0598a24ce47993a8a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/timerfd_settime32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "95d6052acb26f693e709fe4c994345ee37d3fee511b3ccbaac89918651f5707e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/timespec_get_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8148f80ae74fc6511114878a05f460ca8b8ff01188c37f35b0da047993350c78",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/utime_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d7f1a461c2181566a722021f746eaeac0d4b3f85e524ad9ece10000c604f861e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/utimensat_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7372333f17541988f17aacaccb16e58f1a07642a35657a8ec4cb9985e6a1e99c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/utimes_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e2d68dcc570adb2eaa190d5a461f06f18bc8f8af563d0a6554a86bf1b2c1284",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/wait3_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6954606e7ff5e3cd3516506ca694fbad941fb0517c632dd677209f3994810e6b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "compat/time32/wait4_time32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b18f3508d1b99cf9ace37b5d39f1eea089426e01c7e61429a7f3a23218b627c7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "configure": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aa6574f8049f80f3b0a464bc20ab377a57bc0d3464478ac7ccb500f10002cd78",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/Scrt1.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3927b1f5417e5a513a404dc30d218616f0a3f6dc5631a7017417e67fddb44bcd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/aarch64/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "26105e1ee3194f01eaeb0d7bb8b73212f0a55219f9f42df8ee047f08c8dc18f7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/aarch64/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7201078c30e74f5825b580d86ba51636adb73a2fce6dfaa9c03f3bd22772cd8f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/arm/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "02664ecdfdf065b55720401a47287f5c9e41b8553db04c17f3d5850e3ca35737",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/arm/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ffe964f048b6c7008d3e92f252dda2343636fcfd0636ffae3ba603e2ddf654bb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/crt1.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "012269a9166c76a4812d5b2437a43589ad1759999bd369d571527ef345615999",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/crti.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/crtn.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/i386/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bff350e32aa617bb4695b2f97abba2dd417a1239d106af646fb68dce81b3b1fd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/i386/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c46f98626364ff7e48ad7dcbb1f329d65f5e199b4b090356692317bba391b530",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/microblaze/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7f65622d29d5223c4cc22ba2ba3c451a7bb6ff3cd7f45d83fa7e3495f0da7a8b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/microblaze/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b1dfffdbfed2aef2590ad4b664fda6762a82309c00df98be1911ef8d744d5ae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/mips/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "886837c0ce0f412fd50d38a9ca5fe73643a68567c7ebc871c3680be65a02a886",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/mips/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a5042c104a19d872500a50ffa14ff6a57b0f49d6b44c45b144a6c1684c3902e4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/mips64/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cefd8b66e4ded1f91ff8fd271b205208af6d0e5a687300ed97d41cac7c26ef18",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/mips64/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f87628e29b0152fed82e8ca5efe0af5fa6d084bc380d40ad44d8d66858af6eb7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/mipsn32/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0204eecf381104944de07f7f50cd3f649dd0a5f786fd4a7edb65710ce2314195",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/mipsn32/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6a7f15efe865a935f7cc0be35a5874aea0b722b3c60ff77135cfdf6362628910",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/or1k/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "028509131cf6faf5794adb5f212c93464d8591c339a6e35c9eb006081a17999f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/or1k/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ff5a78a4822e82ff1ff82a0f838049aaaadaf05f82118a97205d4ecfb82f60fc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/powerpc/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c17ae5a77d6e523c9dea1cf20b1ec9118759cd4f29cf11388f896a3c5776528c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/powerpc/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0fb3c726f59522d31267457089b61179ae6fd10d453170d0a12ab259cb2898b6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/powerpc64/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cf022f6ab9f09af473d27716c62525248c6b302872a275a255d30c9b55065af8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/powerpc64/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f91149f0d5c41a6fbfb0fc52a68d0f0af9ed9fd516b8d60ed970066778511887",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/rcrt1.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7540730b9b5bb77a7a054ece8312c4316754460c01ebf2e9d3a238d501deee9b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/s390x/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "47d425b1a9316427cbec34877ff25527913bcb0bc1d5a9da339665dd2fa7505f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/s390x/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2b53deacce93043060b471b43b7163cdf7a4dcc7d1a320d369f3931000c5e10d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/sh/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a9be204646ce6eaa1dea9a74139326f14b1b9c23de10f3e21402344fbda62172",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/sh/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "32f62f01776e010615ba1b7ef473237561684fe9ac61dc61657b542185af08a0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/x32/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6adaa8a049cf1c5a743161832cabc36256e6ffd8f6a74dcd46a28b1568f42414",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/x32/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0dfa9ac7ac5ebb5f2d3e81da34e72520ec4358f1d5c43d6d730c2d420b5f4f60",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/x86_64/crti.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6adaa8a049cf1c5a743161832cabc36256e6ffd8f6a74dcd46a28b1568f42414",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "crt/x86_64/crtn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0dfa9ac7ac5ebb5f2d3e81da34e72520ec4358f1d5c43d6d730c2d420b5f4f60",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "dist/config.mak": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e06fea08cd7b3d635b75fb042d24123ba90fc3adb0562d69ed4845a56b09d46",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "dynamic.list": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "264ae3bf630a7f6d894a51f91f9acae45b89a5f639537353d03af1a04e9da0f9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/aio.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fdb50a494eb52d43b674f8debe75d72224bc022d52dfbc53fc519895305ab1ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/alloca.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8768404d7cf4af5fb135b1a2ca91765bd2be311ac072e0ec8b68f5cb3e6e0f3e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/alltypes.h.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0258a616386b1c33c1a539317bdfd0de381dd43d7e5bebb205c4b4e1e71eef56",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/ar.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a32ed9d5a0e19c2d40781a05e4a0ef094d24b69a5752dc3849b92e4502481bd4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/arpa/ftp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6424bd423562f20ff9c9fc4fe36b2e5aacf971149d73dbcf6ae3cb5bd51aa770",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/arpa/inet.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8356bc3cbbdfd5671d010fdc45286c5cf40fe113ca4a2d584ad7497fc42cc29f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/arpa/nameser.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c0829694b0e7506674be6ceccb2b5ed4b388499796adeefb884f075a45fbcf51",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/arpa/nameser_compat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "51483cd3492d6448a32ca98d66420c2210f67779849e32762641115f61a0a235",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/arpa/telnet.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4dc41f35778e57506923be0ab1bc15716b96e47e19ee2757753696ec640b7d00",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/arpa/tftp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b596df5660906a555b12f450388d09cfafd3589db738100b806eae9437409ff5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/assert.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "477f9fcf67e8eccb59dea935f0dc7abd40829f8d61a3e73e4151ff6a18ef25f9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/byteswap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e51244bc6433d77aba368aa53863850d6d06890c3d8691b27619a737401ec1e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/complex.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4cf3568e8ab98be6d2ee34023a8d3376d0b2cdce5f3fc867ecd96ea95728e91c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/cpio.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fd1fdd0848156a84d2af916be5069cc688117b38f4d44012e19f02bd14b6a8a9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/crypt.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "26565e8fc37e6cff0f870dd5e7a1bc2035a494470b35d05114b0404673990bed",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/ctype.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0bf45ee657538bf2033a9a17f286f5a4cbcba22a19667deb28d43ac8952c6d30",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/dirent.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "53e879b8cf0228286f5e85e0afd6dd359f360f2c3a17e06923ba0288a7c80fae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/dlfcn.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5e0ca32c6bd7e817e55d36513efef3070bf27f36496be39fb6d52d83b93f3d6a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/elf.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d62fe51eb318a17d5d6a6669172eb7ba522dad03698a9b521265af3b6b23b489",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/endian.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4414084736937798abcc075d1f8053e116d873c81dda0908013bfca3331771b9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/err.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d13794712c2b56a15b3d095034a07ba79f0bbc3b76997808e39275f815169099",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/errno.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a461912e4058202de8ec414cbd67e04a84965bbff9aff61523bd3baf090b217d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "22fb6921bcfbfd1ca74cdbea97ad811c9ce3df9ec410f6c9dedacd1da3d9680c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/features.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6d228e77b88b69f70f9157548b6ec673ffc6b998ce6035fbbee0caddb8442903",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/fenv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9b6d535409cac95bb00e3305f7724af42b7003909a833b7622d6d18d7e650e2c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/float.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d513aa2c48b2d60672ab10dbab0ab80347db9f1b353db4ea3fae2018907964c1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/fmtmsg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0f7f7ee214fa88a63c23ce123520ed3ef34339d9c32128d4d937a19bb2431cd2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/fnmatch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "31f19cc2974807ef2c516816a8188e4fbd99e35b85df9514c13276594bc30107",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/ftw.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1a1cae62ae50cb0d21b899b931ace769d129d1af0ad8787c60a076801e2677b8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/getopt.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f1d0e215fba663710ca0108338fdafa334b7095e512d0b0f29f8110d78fbb4e4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/glob.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c794618de7c80782719d82279e02683fc147b359bc58176cd20efe7ab70a05db",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/grp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e602ccbb836b06b2824671a7609ef139744e7c4f47e257ca3dbeb6086d5d6e74",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/iconv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c9edd7c6ed3d036f11ec2a24f46a203c0657e5d7eea8b8cc8cd22ab705c873e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/ifaddrs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "130ca46a90011e4e2db4bae62c7ea686d86938a879226d0c2c7dac4c61635423",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/inttypes.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "01a5b59471e351039310fc1cfb8bf8cf89e53ef957236118876ea20aea743bfb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/iso646.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e2f3fe42ea3e1f7b236a5b37bf8c3e9a870094b81b264ad1df32845546662c08",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/langinfo.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a5117674322bf3a85f4e6db2c8c7bd375f90366020549cb665ebf99d4241b1f2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/lastlog.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3c33c9e2fee950cd8545f69d5a8db1f529934b31f940a43ef9c7aadc40e4b2c0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/libgen.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8dc8c0b1ed63e0d411b2a8742aa7aa7ed9612c2e9b8c125f17bfc4a5a6f21aa9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/libintl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fc92ac87ad9726228173fbd47c162187c6e35ffc56696209a2d6d39df3bca350",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/limits.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d6fb743478f7a8dd27f057db844a806165709641b0d0e78fbf0cabf5c88f1e12",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/link.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "696718093684a61944d7a00ef39d723b05f691fd2edc895af2c526751c74ff22",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/locale.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "34f98ecb36b5dd160ca0991dcc59bf0d86ca7ee82c6da831dbb6284826ea8e9d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/malloc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8aba27d6cf64d9a93cf3fbd534f5c81b00e6e8419a2f3ec075ee012e834b2c02",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/math.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5559892c51d9625616fde0c4d25609f1e68e0aa3aee090d1842c6f894e63352a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/memory.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c7dfb862fbd4063378bb2086e49db0857322c3de8cb9d570f175da1d253a682",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/mntent.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "da0f41bd65ee34c3c909de7c94792b30e67f558a29b64599738ecadb6c6a1fcc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/monetary.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4c02befe1f9197f86e2f1128d1f31c369289cb4917b2c80b5aa87b387c76aef8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/mqueue.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4379aac3732e6285f41f6d7af993e6a69eb61979dc96f7c214923dd98b07adb9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/net/ethernet.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ed7310b44ab44d283421a9338a7f8c17775f09694d42c0be89f6536667c51f06",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/net/if.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "728025efbd38d94330cb5cfa4efbb8ad067f6c7dd27aabc557d08d95d9597974",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/net/if_arp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "74c50186936542bbe8c7c284734e52d9b397acafdeaba8bbbcec8b8ac30c7509",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/net/route.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ccf63326088a850307eff9a2042bc3f966158d4b119ac1e4fa623af273655c79",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netdb.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6f069a2a0a72a1e03866f426cc6a03990e6bfe3b601215e7b7780b6536c8f50b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netinet/ether.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1ce6f4350eef5a4e4e4e35f8668c7bb91464c0dfac213aab90eca56a85aed220",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netinet/icmp6.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fe70d612960cf4939b258304f0b510b691da715c70ca964da72502d96e457f82",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netinet/if_ether.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9735936ae7fb1903e08de9bfa4b78f8666b4b5d03d2666bfa96aa173e822f1a3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netinet/igmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d92f1cff8afeb617afb7cdb041b66121f31a7c1df174658c63bb4a9ad1140d09",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netinet/in.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eaef358ce4d5715373198047fc81fd831515cb1d704b5725f780813b89e4c795",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netinet/in_systm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ac876b513fb7c5a3f9bef9f1c2cdf55e8c72e01528a3c018bcc65b205d22e93a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netinet/ip.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f15258c1e651431dce2cf8bf375c0f8f218b7b048a90aadaa1a28cf27aba428c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netinet/ip6.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "86057e7af80df24bb13873bb44df8f76c754491ddb935b503634075b7fc0fc51",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netinet/ip_icmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8176c270da5102e0bde740f098a2b0cd2e419c38842645d14fa094b0969297f4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netinet/tcp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f3e1ba1c55578e4c9b80a7300f32e3a32258c3835e85a2494e31810aaa9ed9b5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netinet/udp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e74ef0f1c45e82c480d32bc6d68f9fc8fc7abd2ac60fd1154ceec300275a4384",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/netpacket/packet.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1d628a33d18e4ff51a05f8d86b33335bebf4b384f9e81abd0da1b641e9b6738d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/nl_types.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a0275f524b09db6dae742b73409214ef1836cc54fad803816254055008c97654",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/paths.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9653e09329756ef2c1c51ac65f0519cc5a40156373e59bfcd3a67b8dc94c1629",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/poll.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef87cc4be6730c93f508e5ebde9e67f9cb3697486d92d607e26e5a7b562cbddc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/pthread.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "85ecd05b6e9845851bf5444b480326281fb1484d3e4646742a50aaea612c4ef3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/pty.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b5a3539229b3c2f578febf901f8971518489d97ba706cdd5aa61ec536c4ffc7f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/pwd.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eb3f630e09e209770f6771488e8938c22067e13f6b97cea83898b3944a0f740f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/regex.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4acf94cf0e0f14b2eb50accac93fee886fcc4f821a9b7bb5347a5d035a027ad3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/resolv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "adcdb3600df635f2b6fee42987e33f3ca7a8a1e142d2f2b5d83be6fb585e8453",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sched.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eccd11f1781515f51ef1b21f6bd4e5f238d7e173cbf8bbf5fe50fbf4c0869d82",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/scsi/scsi.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "daa7847fca1fc34b6d5848f8dcd5323acb9df21451dcbf66f97eb62511261b93",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/scsi/scsi_ioctl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "359bfaa3dd01efaee782deae0f2e0f123d47c35bb6899bc46bad267f2801d732",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/scsi/sg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "affb61e1e89c8b32f962141d050268040648eae02d9e546b2fb5d039d57e951f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/search.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fd1e900bedd1b91d98772ead5624a0f1f23efa70fc8272b1dac1d47e9ba2617e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/semaphore.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c20f266e552137e6827b6622f2ddf60cf09f08175cf0c34f673910cb14a0cc05",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/setjmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "24bc8a19bbd58f75c8223af762dfd9bd41f6aaca6cb3246145c58203c8a0e42e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/shadow.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f39dd6dea80e107e7df9bd16b91f0d30df2c960a200d7e1ac6c20c9a0db8c147",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2410adbea406ecb28e00e2f376ef772837dae5a7ce187ace1d9eb2aec9cc9d44",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/spawn.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "edec771e83d270d98aab7e8ceebcd9920d719f9148dd226b84a397b28ddba41f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/stdalign.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "54289e3284182b1a521dd7f8bdd8e9f4b2a85879b8da761b4ad8c421598a12f1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/stdarg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "20b903cf4ddd7e0244e0bee6e615e24e1921bab2f0986957fe4f7869c608890a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/stdbool.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5cd1f701b5e927e4e39bcc69f4b7e437a98c8821168e69171c626502a6fc13d9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/stdc-predef.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "92e5ff5d4e37556d9eaab2a0e6069650a7e56bacf7f43f093b0bef69b0776bb5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/stddef.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "14e9b057525207b625943c8cdfeac111807a1c26e73af8a5415a965d37f19d78",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/stdint.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b6e77f1611e56cf499233172cab8bc09c0f7d937f3daa5ad552e1712fc6663e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/stdio.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f158cf8fed586a99533f0d16de2f5e0b4678a3b5bd2aac619c1d277e7bc2811b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/stdio_ext.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d16a5f865a20b7ed68803f3da8fdc5011989e6fb1ecae31049654423899e4ffd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/stdlib.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9dade04aa761839017a0de3023d9e5500cb1e431682fc89d84f9a956e4a7c9d6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/stdnoreturn.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f5a2d37ef43395cd433e95b238a27f9be5bf20355ffaea66afe7df90fab04f50",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/string.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "714a7724b0051be159c0fb7ec7f97c4ff9dd16c22e1be926c957f747cc6a8906",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/strings.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b8fde0a141ac481de1f88abafbf5678ddfd8d89b309e3253adea1fa0ecb8d9e4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/stropts.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8b02f372fc4c5c0399181013b7b949475df3dafbd33787f7fcc6898a9ce43336",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/acct.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "171396226021c35eaf3436afc069b460a0216dcb4c032c3544d32b3c9716b7d5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/auxv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6bb5575bb4a8544e355b5b123a6db4b9f6ff5531bcdc838f3cf01e45e65e96a3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/cachectl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6a1567f2b1b61f8a3bcd858269e769342968eb0b8bb95cb817c14ffef5963a66",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/dir.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2a97ee58b0ab37afbe5a7166c8b478a8e00e0b7fd9349144ffcbe38174aba5cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/epoll.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bd1bd93e96a8a0d0ccdd0392118770028609e9f95ec4d0e9f733dc2d9becf581",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/errno.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "832219916d414a0571f91b56e3628904db9284010b05f49501ddd139d0e1d66c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/eventfd.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bd12447de1421dff8465d0ee9287562179e39b6c9e3445a7acc261641195ee59",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/fanotify.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d0f079b694a3621a90025ed29fdf211566fb6f6064f19ed6fa523600851e9609",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/fcntl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6f3708b141d1886107e6fd6a85f00015c0a63f29b7c985f0e1026c9f3a74ad4b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/file.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f4a67f7000a8519b9ec76f781db389242ae2e03a3f3fe2abe38e55753d0c1fe2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/fsuid.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0a642cde1a9b0f8c21dfeed86ceac1a19546b31670d708e7a18abac00c7f855f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/inotify.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f6af7ff2154c7036457624525369affff95719e125c46e32eb910ead860a1fc4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/io.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7b614d47423cb114a378aeb35eaeb25884de6c0871648036ce65a14bdc9bd4a1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/ioctl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "18cc2b9eee923943e198f03f77cae411bd8f34d9a3fc2202851a1e95dc73532e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/ipc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "878d3f818aa5495bcaa4135a6a52e400eeff249918b2618520684e93d0da23d3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/kd.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "004dcf98bb72c0214c802dab96976774d6d115b4478609b3f8cde4cea09e39ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/klog.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "53fe42935799f4ccb9a141f08dac71e6f9221e3de0d5703c8870997e94b45fb1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/membarrier.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6372eb814b5d9e062b18e32c98c9333819cae8a28f464b2f17bb39f06f0a97f0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2a5bc20332e2dd686cf506f1e5512b410577f105a70828b510dc6b20498c776d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/mount.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f217bc6987f9e420949c31ece18720d14e80b71c87be1dcfd7542d052c43d992",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/msg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "44b328261a10b08c61d223b3f090b5146444e3c6995aa2224d481f207a7cde44",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/mtio.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "072a8fc2ccd780ece06c76b18cacb928aa9417b06575c1d753e4290409f56b13",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/param.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a7c797bfda03ae10b92535ad8ba628faab5947f61fb45fcb2a166d6cdb9f987e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/personality.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "de0bd27a0bd2cce8f880d38884eac0174b562cca715737c98af839c87020f953",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/poll.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "23aa157dacb23075d28e71b466b00e10d577d576615f6514fd1a4db3eb2827a0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/prctl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "957b4bcfd2919686e385ef13f45ae132b7cdd41ade7a6e1fa40adc937f0248b3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/procfs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dfc3b303106056ec39e3d9dfa6dd931777ac7108dfc6a032efc2e3163a36d2bf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/ptrace.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "92f7481f257a805432e082de8fa6ec1178cbd1867d73f352cb021ad454fa0f39",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/quota.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d22a39574b82ca24f56dced381f276d5d2dd0574b98a419f3a0007caffe8d42",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/random.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d86b275a5b27a69ae29d69508a19e934d82aa85c6441d3ac1d809cee2a233ef9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/reboot.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e8c3200ec7f113cb32a8ccb82f9b1c03a7bc337170523025a00843f245352819",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/reg.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2a2a8e7bfe14b06646067f381f97aa65bfda62ccd3021e4f4145504c0d4eafea",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/resource.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "72450db0aa279bc66100654c177e1d16475a52cc32848156f1c6cff44a3fc836",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/select.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cda463ae12b5b189bea17a69b403d6f53949f013d926d92fb325be11f95db3ae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/sem.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "27229445bd693e7c1307c040bd759d754f675bee978cdb8ea31f730e46b1898e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/sendfile.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "394011937a3c8c22d93be793b4e44fe922ad4911cf0c6f07679b6de4f55b0ea8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/shm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d84bad10e6519fc63da424f351450c2a512532b2127dc118668016b55c1216ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3bfebd107e526b68211eb95501397458ca1b9c740847e50c3700c1731020af0f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/signalfd.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e28b65b3a5dabe0f41bec490fd139f35e3e7323f9c5260d20fc22e9f8d648308",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/socket.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1e6f196e7ae112b3295078b45e705b7f69ae2a1ade7f3b72522f66fb695eda65",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/soundcard.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "905c551bef504720ebc8c05b19630fca6e9aa18eac6121e1f472a595e10c08a9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "db664a6dcc1a348460e427b5910e40bc0fd36db153b15ebb36de080a0401e173",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/statfs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aba62ed459ef032953beaba67a3711af9e85642d47d4f2ee77acfde48d7489f4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/statvfs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cc74ef408bf5f37a076197eee7149932f7ba41f00376b622a9e2c10efb0a52d5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/stropts.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6c8c3877ad2a4f0ff17b62742f70533f7fc7e85b2935d851eaff3144c1dab14e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/swap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d1f91b539dbfb9e17b7e3a680415fb78c6aa2457a6f2988bf8d366663cca0723",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/syscall.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cba521ae5dabe3709896a250707426a1d8aa95dbbb90b2fa03f1a2a9f27ab4cc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/sysinfo.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "125d59e5ffc9063bc98506ad7eab31ca375618f990414bc2c3c438c68b75928a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/syslog.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0371ac60bc185fd52145764c21cde79d6b541adf870f4a8e801e3072db95b508",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/sysmacros.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5fda7d3b3af6553c9499ffb428c42e5d0da1e4e8627bd3c2211f4aaa7525a37e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/termios.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bf4eeb215f6684b451b00237d7cbfa608ed053a7f786e24f8a98a463abbdfaac",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/time.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2199cd4c44b3ebc8a18ca2ff146983e43b8747cc4ed2b4c2f71b583895b4e3cb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/timeb.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f6d6e45fb13008f7c4348c76e3e539607bb367a72c87116478aeaf32eca55a46",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/timerfd.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d9e9fdbc773309427ff460c7c2847aeeaa67616402fd0b56da196bfc9ac486d6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/times.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "04376924e0732ed03553dd5be1131cd065533ecdbd41e2af937e1eccede54145",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/timex.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0a28946f15a5bacccb3096606d20f0fccd8fa8170ee3d882ad11f1044806cd4d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/ttydefaults.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "59604b11fa421a4f6c14a9baf0268d298dc999f5dc85a22f55f09915373e7c71",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/types.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "341f6883a4b4be125847d0d4edf3ec5e5bd966e0632569837e9211bb399bf47d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/ucontext.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "09d1285d50658127d79c98b70b1206391203a7c20c5f2d1c9c0c790c40f4330e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/uio.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cf890499773871473992d6f014837d11325a88652b1a857ead008d06fa791c8c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/un.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "186fe17ae60beb1c76395f0642bfd6ec126793987d39b04e94662be8f581cb70",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/user.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1752da8dcdc4f1030dc4f9952e7febe349c666d6e1304fafbaffa5f3a32e7b71",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/utsname.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "702dc2cc191ae231a7ed092349e4cc8c0ac4369ff3848562c9a15ca4b391b268",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/vfs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d89f8caeb624bcd74592aabe3d67009b85bcd553e9372a44e0893a165f2ca7a7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/vt.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1472e3923cf0ef0fcd2b9bf9bd801a1ba9fa113d4d5271e3471cedc849f14c92",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/wait.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "acde94b89d03174f7ae945e3fe671f5fefc3beb815c99cbff0b596958377d36f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sys/xattr.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4f1e3d3b75fe34805cc1d95566dc10630947c16cd5239413a80fa9f54ab78de5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/syscall.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b7bd8aa55ec85e943bb746706a569f5a455594c4e493bbbe8cf32149545de9e4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/sysexits.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "821f3fce57e599da2bfa414fbc7aa79a2b6d5d2aeeb1e79cc61c570b23f7b001",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/syslog.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d002c25540e6c996f90a833f0847ca1ca80a5feb57c0b6356913a0acbbe31193",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/tar.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "93bcefe2026e4909baae5f6de2357ebc0dbc6344c96c9eeb6f648bf8accf6809",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/termios.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "09b969e2fc65d080cd77a889cc728fa464de38a1edabbed145d9cbf1d567da51",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/tgmath.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c4b6a2e99f4e72a6ebad763ac452c60fede23e99f27106ab3b03edf24b60769",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/threads.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "492800b04a38491e2da73fbcfee02bf006717898fcd7568329bc2d641b5d7aff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/time.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f1574ec543bc9e810f7369a0e50290d51f5b7b57082eedc41db5060ff3b9c0a6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/uchar.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "53230de6c8fa9309ddd35de9ee75fcaac703b72fc0422117ad492a717d3aa77d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/ucontext.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "75108c66f9904f2034ef4113762dd16a929dead6ce09438b6da87911d6d091d4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/ulimit.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a61e61d1ed7a81a26d0890a2148c0cd68d122d25dfe661e4821eb413a0e0fc6b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/unistd.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab2782955f7f5cd22b4feaa7dd48195a4e6d86c6d022bfd39e14ebb610b165e1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/utime.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "43a15b0733f47a396b40d525cb1764d5973d4d6e9b4791bb64be92c12a54ecbb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/utmp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4efac28368f7a32374de846c266e2444c864ae548746aa581f50db1f56f9ea8a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/utmpx.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "20f84b9fad1c60fbbd81eda0088ceae7acf014d3e9d29c067d5b9209c05e59df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/values.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c5f56c3e180acfe7008a7369700bde9ecc3b85d5d457fbf94efa1a0df1ba3d8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/wait.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7884d0a3b7b729c10ab9d074292be42c2bb4f73104bc9d2a27eec96c145341aa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/wchar.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "18c5adbb8fe770aeccc0a1721b03352c6a07fb8ea373a6fcdfe88be76ca5e312",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/wctype.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cfb9a3d564aad013b7bb8d326fd9b01263c87ff73fb69c823e7695b4989fc2e9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "include/wordexp.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f72323c01c310d9a7aabb4ea62e6a20d3f2be8a390173796c100dd85e2915855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "ldso/dlstart.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "004ef1460ba6e530b46485f1a5074e49a8a187bdae65e8664543171299aeb37e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "ldso/dynlink.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a12efe3464982f83fab5da801b61d4124f0f6c836db8eae90862914aa22b5b38",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/aio/aio.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a094ee091f0afc34789be384d450e8c5960d14d651ee924f6e08542554202ca4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/aio/aio_suspend.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8e066c114a861cb2816b9e9661d1a52127b80a1dd7c996938bca3613802eb7c7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/aio/lio_listio.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "782cff6af764b518c4de1652809c91a698c015a9248bb5cca50fa90e2cc58abd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/__cexp.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/__cexp.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "ffcf569466b0ac3defff943c989b6b181c7c41dc4f9538c32944459a5272203b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/__cexpf.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/__cexpf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "3cedd5c25cc80d78713bd44c53c7f3170dad26fde14ea5eb3b0028bfede24517",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a38b33d24ffbcf028ef523648e0899ebb65f3031dadcdb1a0d7577c7b5186e26",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7e193826d498b2e2dd637cc3bd3078bc8095994dc2ac52e6df6f02296a60254c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cabsl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "660186119204e778801a49545fc83413fee87c29f510ef9fe5aa48767f300b7c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cacos.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fcb046caddea093996fd0e8cf5a9ce5e4f767ebce00dd1d8a52c2c3f466a3e86",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cacosf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9e8b49a8b55858582fecfd1dffc5d2ecfaa5f5f4edc8f788f6dbd1cdd4aff0d1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cacosh.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6481e5f921c1f6f476af8b8dadcdbfa85f8d499942c2c7ce41efa9f09aed2ea6",
      "kind": "file",
      "non_ascii_lines": [
        "8289076966e10dde8bce722e2e837e0619557e63b2609f0260fea9817edb77ac"
      ]
    },
    "src/complex/cacoshf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e24bcecec775567bc94272d2d714cb7d2fa17b0101db9eec72c56d60925ffb66",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cacoshl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "416d0c10545400d923f7896d48f311b9dca240981c789068df5bf8f9ea4f41d0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cacosl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3672638e4f2d99434367a15123149cead69cb36b32345c037833438355d13a4a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/carg.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8033c3145d2032cb0f4e1da1ced705f2925ed104e5930b86adf96b5ff34b64d2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cargf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "497bd73f2f9486046e0830719ea0130ed32698afd0b717bc880b94f82611638f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cargl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1c8ab281f47ca4eba88133b204a558c9e7d9d59e7d84240042d058e40427010c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/casin.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2e04a7209c37e5a555290ec6713d0a312fd33996a5f7a9c23b3fb7bddb1a4503",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/casinf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e3e15d826eda1fef3dcd02a61cb75b4a389f197deeac8e0c558f9e28f1de3c7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/casinh.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "791dacdbba5b8c071178bae61ba0c3c664476c56b036a2e2988f912649121c7b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/casinhf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "78c79d2be9e74cce0f25a7e018c2c85dfbbbb266192344948ecb0b65f440d8b4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/casinhl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "56e0cac12746f6372775e2f79dd69ef8aa5ee91b124d415c4d6a9591dfeeb49b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/casinl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3e1f1df8337d2785bffeaeea281f8f0cdc1a5380070b357bb313c93991f127a8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/catan.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/complex/catan.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "b83556e819c8fe98e9396662b60d91377f063f7f6825a38a807303e1aa5065ef",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/catanf.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/complex/catanf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "cda26231faad4c6abcd09006255abba34bf5d1093e92b8f1bbf62f1c82af033d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/catanh.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ee35815141c85bd3b28c65bffbe38176966002a088acac494934f517c9e283b0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/catanhf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0613b7ddfcedc9f14c470e40aae1d57ff1ececa1d4767bbe6eeedf9b50a96beb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/catanhl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "656c6bf26f2c864a3c452cd5bb9a8aeacf98540bb3f1c34833d0998976c702b1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/catanl.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/complex/catanl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "b7b08a341a00ecb3e5169f648c95f30efc910a7ad0f3fc180c4345d2dd920d7f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ccos.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5cb0e3cf6387fedaf96ed4b9bb364ce34b5f97722440d08f75549e04b4edcca2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ccosf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "719542cfe042b36cdd9a35934b76c0c5360b06e2015ccf7aaf4ce233906b2c54",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ccosh.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/ccosh.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "9997abb272468781bc9b6b61a1550e95d1f956df109e0a646d578a3dc2c3aef9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ccoshf.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/ccoshf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "6ebf4355682268356685ba79621a47f2f955ca910bf13ca6ed32bb52e893574f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ccoshl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ea721dbeaacc27dcf712ef59dcc41008046a6aaeb17d45d4290b947a393d7d37",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ccosl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b9282162e4b46c5ab70f2f48b4580922c95e6bfe8f289157a20be7bfd3ecd761",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cexp.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/cexp.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "30943458b19d417812e326d8a61a2413ebce139c826c997ad6598dcddb6e673d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cexpf.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/cexpf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "7de06c6bebd823987c5eefe19821b8a473332ec724d6cc0a6a27955a33ba3734",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cexpl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "33d80da45c1620cc545192039e77dc24b8c5e9b3529b26dc3370025dd6fc9364",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cimag.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a2eb49489802bda5bc25d4c5b9560dc587ed5a2e78731e094dd1d99cc37c3f36",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cimagf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e7765c7dabe6ab96df44aa9bdeef862428fe6e6b184eff01f69c65d0bb783387",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cimagl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "06747629c57b54fb9fc7724dfda37429393b461a7c5a5680324ff3aa810e053a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/clog.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "31d39749e4a35bfcd155727be82f093b0d82cb150f6036921a6c336ce5213389",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/clogf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "26e345b2ab6a02a239c82119d3c45d4dc8d272cc0dcd8dcc0c81f5bccd298e2a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/clogl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3dc4312e175401657800add8a4394b95d5cf252244e586edbf79cf0128328cb0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/conj.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ba7c2b01e379fb6a66a22291a7f02001875b029f825b9ddd299df9cea83b7be5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/conjf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8e09652efad147c4d319d984fa146983d6d7cadbb8736bb9e1b185ab2c712df9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/conjl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3555f8d0aa4f00905ea04a40afc89108b7e6def0b9e51a63eb17b3949b966b6c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cpow.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "806e7dbb2cae7f15d3d8d7a9d658b14accda94e1f290f1e7477b719ebac96b27",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cpowf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7f65e0517cb70879c5bff0b6dfaa676e3fca52d55a5765eb9cfa47b8ea006129",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cpowl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "22514fd3419dddde145eb7b0d198427403c93cf2233e5d7b27395f21b2e0b6ba",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cproj.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "89255e9127bcc359b6946f9a58696c563872ff075a19efc2b59737d8a6c1a132",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cprojf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b05d33fdd46901f0370271f031c28a6046c3defb3f5cc63efd6a8227207c9b21",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/cprojl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b57fa641286cc0734646e43f17e3afe3e633df17a3e983e1566b59f0312e143c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/creal.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "65e27c3cd33fdbecffff88565d99d104601dcbb37300144f8c2dca755e9c026f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/crealf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9d8fa302a9a2a71ef2588b9b83cbb4201fcb8fc15f304a265fc9268d6ffcb258",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/creall.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d2d759da51b035e2fbc37c49bfee04973025ffcaeb8056a0eb32f34921276ddc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/csin.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "179640769b92bbb1975bff452eea3259513a14d0640dacd9734ac62017748002",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/csinf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "490a4fda5123edeecb6baed7eadeaabcdbed62012737e5628e24560883fa94f7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/csinh.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/csinh.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "ed236ed0232c73d39a372a6799ba63b2eaeccc5f03aca0045fcb1504bb489489",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/csinhf.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/csinhf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "4ed3be03188b48d701d8edaa88b0e282cb2ec88b8af1c2f0e2a3f76fba60a773",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/csinhl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "501fd7e0313f58de43a0bc0d57e90a0c38fb9c2d0be64cf4b75513fa429cf5da",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/csinl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8413c00a45e0ac9312c2f3771c98eacd2253fa206ca0d5e8b8de7e487f547fae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/csqrt.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/csqrt.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "4f6cfa6aec61754c1ee2ea683ec00e7837eaa1993edafbc516c6c4978e3567b4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/csqrtf.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/csqrtf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "8dd69a3ec2052cf54f38e61156b057c2ff74d00da9db64da63f646e30a36e8e3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/csqrtl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7dfdf3fa8ac3497d470ec1dbaf897437e75e5ec40162a15cb319ab318cf7f267",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ctan.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e07dae94234591effaa0c5601da4c13999418fec12bf01c0f2fa20bbf0785fa1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ctanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7504acfe45feeb50a1d9263c8891b80d024b536f59530c43ba137fbc5c459528",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ctanh.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/ctanh.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "7daa31e0831e9805934bd0e6a33816daf16c0bf1076babeb9799fe6e185ac045",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ctanhf.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/complex/ctanhf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "1ebb7bddc872c96bf3e7c8d1a529c14f28db4cf75cc8237fdb1ad62764b405bf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ctanhl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "570fc5ffdcc132efd24373704d7a434d561fccf95075837c86654bfb31355b8e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/complex/ctanl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2cda6502b21ec15bd77e6c1345e0770f5fbe55cb952940ca868c86497f3290cc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/conf/confstr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1c0c27db0ff6b013b16691eb2ef74453bb974b516ce3e83e91b1d1a81bd8cdfe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/conf/fpathconf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "301cf7c0ecd13a12fd090ee8f6fa6de90af2c1bcea85df2e387a48b7d7baf4f9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/conf/legacy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ec68f7279132927bac1a3fb57e21fd5d6b093f7045ac7a01d1e38657d4b95f25",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/conf/pathconf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ede2994972d93f1951dbddf4194d6764f9e4f1c5ac9bfa56dbdd4f8d64455848",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/conf/sysconf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "803fa64a3da9fac2377d96929d964e9e39c825fbd382c101885ea96693db61ec",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/crypt/crypt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9b69ea0289cdb04779b017d99f80eabc89c162f3cf433fddf88c985765ba0cc6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/crypt/crypt_blowfish.c": {
      "license": "LicenseRef-musl-Solar-Designer",
      "evidence": "reviewed explicit public-domain dedication or fallback grant in src/crypt/crypt_blowfish.c; full notice retained",
      "reviewed": true,
      "sha256": "0f9054739e295e3e981e7aa29c8f287a190aef065b84a82a4c6817120d5da05d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/crypt/crypt_des.c": {
      "license": "BSD-3-Clause",
      "evidence": "reviewed license grant in src/crypt/crypt_des.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "546b4ee35446fb2a551d7414779395789f81d53aefbabd8914375686af5d228e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/crypt/crypt_des.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8ab0f562557b5dc61268e70a23f0872e18512340453549ef9c20d60dda81840c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/crypt/crypt_md5.c": {
      "license": "LicenseRef-musl-public-domain AND BSD-2-Clause",
      "evidence": "reviewed explicit public-domain dedication or fallback grant in src/crypt/crypt_md5.c; full notice retained",
      "reviewed": true,
      "sha256": "85d1d364c100fc982e99adb0d176e1d4475d175fc5c12bba696cda9c62d62c6b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/crypt/crypt_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "22c953e917c28f59608493913f3f132dc9343baff228ff198dbee197e39ad143",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/crypt/crypt_sha256.c": {
      "license": "LicenseRef-musl-public-domain",
      "evidence": "reviewed explicit public-domain dedication or fallback grant in src/crypt/crypt_sha256.c; full notice retained",
      "reviewed": true,
      "sha256": "26f3ae83a89a52640f3979df81eb50a431e75c83d5c18f1487325a39ee84fb73",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/crypt/crypt_sha512.c": {
      "license": "LicenseRef-musl-public-domain",
      "evidence": "reviewed explicit public-domain dedication or fallback grant in src/crypt/crypt_sha512.c; full notice retained",
      "reviewed": true,
      "sha256": "7148156d195d9bef7eb57a1b2108439679a02372d0fac418004722513bd7b95c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/crypt/encrypt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a96361b2c1557fb554c31865397ef259effe950552aac77014aa7ce0c40c6ce7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/__ctype_b_loc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9b983d5c35e6f1e85a57e0fc5e26797ac932deb7c4191376918688b9460412a8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/__ctype_get_mb_cur_max.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "015867da303b1abe55f526f7592d66141aea90fbfbc33efaeb18085baf1582c1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/__ctype_tolower_loc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1373a48224527afa03baf0930e035978ae0b7b0d428db5aaf6d54bc2ae674b00",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/__ctype_toupper_loc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a7629e7f94e24379f2909bf643075b740b97b14c92091130b156ca3e000aec0a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/alpha.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bf14a0a8e2e3722e8d618d00f903be102a0214c4ab30d96dc8d7f3e15c5106e7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/casemap.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e69896dc36e5b1c0f0f30917cad6dcda2f55c2d691be1b84625880ebf22fb618",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/isalnum.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2c82aaca8d3037dd57d432896d9b3771874230c763bbb1a790f216e2577bd8bf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/isalpha.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b7fdb98ed32f7e30acca92115685952adf983fe0a58c10c080543ab723518ebd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/isascii.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "82c7e70afe3a58b237c994b3d8fb2ec0212d2c3c629f9310b1fa2c88fe9f1ff2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/isblank.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2fe71bd5c48604d04f2582e35e1230c2c302bd175ebcfa3c7ed15cf191156bd3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iscntrl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c4790426059cd35679f133bbb328793bbcd392b92fd6db58b2622bb450aaf1da",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/isdigit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7e224dac8298f55d05eccc1238d97a99b9811825b6ddfa1b2242576064c210da",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/isgraph.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3de06a27ed178f61385ae2327ce7f45c1f1316b8b5921a97799d409d0436f142",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/islower.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "765bcfd0db456145badfd97ed5ff45619951783f936760aca7c08e6ae3e5d0d1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/isprint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5d32f5dd37c41c74ca3eac890c627a95abe6bc0fb894e6ea4c5fd4f8024ef324",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/ispunct.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c35d2a85ff92dce9538626365d540edd2602e85bc62f6c8337994999d74bf896",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/isspace.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c1dbd26bc677fade40299d7a8383762143c4807aec3284e72a26a36c330cc539",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/isupper.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f8f161355220063d468fdf79fc427f516c22144dc2f672f8bb936e7bcc9ecca7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswalnum.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "647f8fc54b33790c1de8a26acd2f5b7212952c2e60db0ada433f9ddd639ce186",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswalpha.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c22480b08b6943bbecfb6e0ab6677bf3b41c0371d5df51286f437b3cb37c130e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswblank.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6f3a3161506c01d7a425c766e6de722101618d14548b56998bc147e86077e744",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswcntrl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e03ab1620084e9d33569fcc27f87fa1a6458f7c0296c152a650707c6f9c3acd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswctype.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eab7d58535088e9ddd250ff246181aa147218d0935723b88faf13e09bada6ca3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswdigit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d7e9bda18ff14bd8ace47884d8bd021130e95c69a2dc747f83effc1a2714895b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswgraph.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cde1051bf810063ec4d9c33ec45955c60047ff5919065be748e28989f54b2ed2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswlower.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e51bb97002c407e416bfca5689abef2e9b9dc625bef19ae684753722e98d0392",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswprint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ae2a5e7411f0f781df42e2a699e863829c6e583bea117a980702622ab227377f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswpunct.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6bc6c0a07485c87aa556c265f37968c42d635e4a2fd89e701efdb57f8a111b66",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswspace.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c8592c0fb5463b314c38926e3df26b9efdfe5f1437958ba20c7c36f81facba80",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswupper.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f6b68aa9983a6fb5c09479e1349a2b35721cb7aef308192584fdea5585032cd8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/iswxdigit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1f6dc78efe7c313ddcf47401101f903ce194af5dacd89922f483a995075f52cb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/isxdigit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8dfb7d82bbf4c0e876ef047e094642a38d1e23294ed227077a5fa6422be340b5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/nonspacing.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bd6c1d48616ca2663821a8c21e4e6b03469236d6df7e7033bed8efe007556133",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/punct.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "45382a2b630fc896057871ac9abe9e3f1580048f1f3b1c96505aaf3dc522832d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/toascii.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "47c28aebaf1d741ffe347809c828fad7046aadd81e2c69572a227348332904be",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/tolower.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ecdd1dedb49853eab7a79381726c4bf3c70c08be6b8fc9b9ece270769355ff7a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/toupper.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d63476d65fa366bd1e3fe2e0af1dd0b7b50327b8ade2e6c7820bbc1dc90c00da",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/towctrans.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "43f4374b7dfcd24a957b4be4cfa304611e24912529183174ec724fcbaedf82cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/wcswidth.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c42a12549231427ab5127fc3c8d38615fa50843b0b05ea3a15c91e6f9e21114e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/wctrans.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b9165ecc2e440011c9a80e60e36ead6f1a871f553faa8721a6528a50d6dd1f88",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/wcwidth.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "29e1c61c02df0c4d814a342d691d98c9be33bf6db3897e68dcbeee28858a7603",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ctype/wide.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ba5df884821541a2c90db29c08823dd54b8b3c78d620d1a7c41287c57d2c4c34",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/__dirent.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "66e394f7f0b6921e15af4f81b6a5f9fd21345b9810272012eed6821e1b1166b3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/alphasort.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cd85d345137a9f313947db9030137efeab71fe97a0ef8850511566655190beb3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/closedir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6aa80e09176c48e3f1097ca385cc3092a82b10be020ff40e874d707c3f167184",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/dirfd.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7a2f2895d724ada2c6bd3c27cefff3b11a220f83b97fecdb5fad11f094a71198",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/fdopendir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "69ba74ce4ae269d0bb545a21be68328254b42e780f9563f138784cafb2d23201",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/opendir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "da4ad78781da4d61461adf6b8915188842b234c7af586418cb460a1da8918a81",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/posix_getdents.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb09b43d2530089940920a17a87e57c62ff8a355f1e262cfa16417b69a297a74",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/readdir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3f239d10c9305f61949f8f70b0ff138f6d9eef19e43a89889380f3fcb6ed743",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/readdir_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb1e327f1ea15fc584ce7447fcf682baf33b98b450f2e58889de1eb756c2383d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/rewinddir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "60986885407275263940c88f158d2288e44c4a6bb9e50cc02aa4d4cbf7215fea",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/scandir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4c1ce76cbe00ba6717e6a00212105c050d487118b01c6c520e615f739c1ad0af",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/seekdir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6bdc200fb6044299e4dc545bd06ca59b9e30010da6105caa5d09817db19ad104",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/telldir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e882bc5497c1333505355bc74185af5a372ead0627f6286bd5482e72c814ab3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/dirent/versionsort.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "04e9674fb1ae7cf109d05429a2bed46bc44fe250a16731f5720b20cdf3ea32f8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/env/__environ.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8b4c59369bc0ff1ceea35451349728052000977fa67bb0d94c6bc8d6a228d4b1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/env/__init_tls.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6cb2c2f1ce53b87b9c7f2452010925ddf3356c4ae40d5e8a77f7bee3960febd6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/env/__libc_start_main.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5e5487e579a3c8f14fcb38bb54f2ede10a74f94130ebb9134dcba8d5f28c0cf4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/env/__reset_tls.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "90caeedf95fc4da5730d7f11901b9e1af14fd02d54edaaf4eeba2e0e08baf072",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/env/__stack_chk_fail.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2ea4d8cf6758daddecf8973913ac196ffa76fdb355cea391ca890aeafdc2ac6c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/env/clearenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c09e857e54014c7a838446fc1f9d2ecb4e3610f0aedf308a148d15cd9d48c6db",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/env/getenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "40d803615b9ef1e1f59cfd0a8fc025ff50d5308b56d4b76ecaec7a596bc92ec9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/env/putenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "89744985a70d778f7c9f75eae5af218df4c4b3f8698219513dd9eb271466e7a2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/env/secure_getenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "831fde293645c312ed482d6fe28efbddbe42d63d83772cebbe6ed1e6ba0d4abe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/env/setenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "647c038697cec287d793a8b6365e6ef6d381bc48fb9e623aa51203166a9bc814",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/env/unsetenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "47d9ee56e37ea1b678e965eab3892c1172566fec791de980e2aad7096a62bc57",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/errno/__errno_location.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8ad0eaf7dc502eabbd68a6e1fb4303293f92d656b6ef9950278fb5d267ff4b60",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/errno/__strerror.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a2fb8bacc34a5f5580c6a5fd16cf2ba1a93ba5f22047a927a0709ec427b39088",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/errno/strerror.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b8f04516efae18ed1d474523e0c019229a957c791012ffe9283a5e11315e2a8d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/exit/_Exit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "624597e4f70b5dd19e4a1458e6e2e6314c07ed016ac93e065c1d3de70d06fc6e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/exit/abort.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "741708119483358228e1ab704b5cac0bcad5226c3b85b72936757ec5cd21b957",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/exit/abort_lock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "09ccc9ee65b94765b5ee2966899c2ee13ca7fc461e347adedd297dc2ba4e7d1e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/exit/arm/__aeabi_atexit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8a9963687d4dd7bdf0bd22d9881f9706e07f41cebe40fefc030e0411a483b6a2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/exit/assert.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "373661f0ce4881a50467a746eea83b4063b075f5b002e8b44b85d4c4533b0d70",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/exit/at_quick_exit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "356b6c22e418ae2b754a1eaeafce9261bcf2a880453ef0177107d159cedf1149",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/exit/atexit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb7374c2045d1eef5bba63cf75138f9b708b23d8de512eb2ab37a28d6d0d039e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/exit/exit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "65942b44a804ddd3f669c156cf0736ec235febb4a8a3266e8c506b95b9bfa572",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/exit/quick_exit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7be925e9ab251bc5d2d7c8843660f9d168c5d0ec9e77f9e81536f0638966f521",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fcntl/creat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3ebe9ebcbe19eabf56b1df17a11d3cd33e2d284763d0aa9b6621ef874f49fe75",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fcntl/fcntl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6dbdeac47ffce25607ce4b1ea6dcb6205ba7e03489ffc10e3ba5946a9c655cf7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fcntl/open.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ada3215946a79da13834950cdacab667c0bffdbb6bd7fbbb348bd0bf82fe2c88",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fcntl/openat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "95b55f682229c3f360d55179470944425d1527a127b7695cd10af17d34000568",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fcntl/posix_fadvise.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "363843e99787cdeb79f553c882064c7328355f5905cf044345ac64b8cfb44352",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fcntl/posix_fallocate.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3ca192c6d55d36d1c5ff5bbead4032a37a53dc322b391e6f34e2e12c48e9dcf9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/__flt_rounds.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6587833bfcf51253cfd26bedaf333783c88ada357589371556d4e344fe2332e8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/aarch64/fenv.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dc50c70f384723d1a0dc38cee6fa53dd991f73ca43dfd8aa53ceec30fbe6cbd1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/arm/fenv-hf.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "77d9bd415abc4d7162e50abd7df7a0e99a3092f6d87bb468966c48c670d12650",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/arm/fenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ff4d66ccd74b98795ca24f127430dc9e676786e4191663abe6b015aaa98ab795",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/fegetexceptflag.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "217dd9fdf866fee4c4cbaf640cf9f93cce18e472c6802467c3e7f467b33352b8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/feholdexcept.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0da7883c73cca264df92d3bf8992754f8fa67828ba1be7d6fc197a020ebea692",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/fenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6994f1dc4cb270072277d61fd3f7836f3df3455c873727a33e59713e0c058d93",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/fesetexceptflag.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f235f5e49c6f1e8acb4844ae883671b461da9a8e3155e70b4968c3a7f6bca8dc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/fesetround.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "977d5b1221c51f14f49b8d210095b61ba0411f7215eaea57aae197df6b6d87af",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/feupdateenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b51dc0cc2a9161109667a65f41e132198199327b54988fe9c65172c60d39b296",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/i386/fenv.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "85a9c372009c6a3502a45f64c3fc8caf139afd1a8cc549b72e8d817ea77e98f9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/loongarch64/fenv-sf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cc3bc86148ffc0c29ac8c10f752ed653338a0bc06ab6c6e06e32de13e54ec280",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/loongarch64/fenv.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8a2c2b2f5a796fcedc09fd7d72c0e846a1833dece89889e206d939bd45bbe5c1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/m68k/fenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "376ec050963793a649c67e60d2c0db5b664f45fc1f858441df98b6c834b5bc1b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/mips/fenv-sf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "90399c925830f257059544a7aa4fab6a8ee68316938902afd776c9f7a2b81c5a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/mips/fenv.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e6ff3075232f84b6353afbd951e22b324556e3c74f3cc8e599cdc1ee4f762450",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/mips64/fenv-sf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "90399c925830f257059544a7aa4fab6a8ee68316938902afd776c9f7a2b81c5a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/mips64/fenv.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0607eb940247059d39d1311331c453f0755e73ee21d1505b5d097a634eb66a18",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/mipsn32/fenv-sf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "90399c925830f257059544a7aa4fab6a8ee68316938902afd776c9f7a2b81c5a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/mipsn32/fenv.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0ce8579f454789356bff55da3010d244fd2dc141eaef059b2615b071c7f1b8ec",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/powerpc/fenv-sf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ebe5a20978b1d4ba22a2a887e446901fb747793c071ef13ef7b3cb5d7e2bf521",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/powerpc/fenv.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6639d8f160bac556fe3191278ec588264e1ad3914876e596c48e5933bf64c806",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/powerpc64/fenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8eab2701200f43b52e43191d7b46a74343af30f00dcc1da3f2e361085dc0ef1f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/riscv32/fenv-sf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "580a7f02d31d5d308c1fb07b2e1aca669e5ba4420212305dca3e8ec65dcd0e7f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/riscv32/fenv.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "de937b58273fc7752986c222000d7f86fd65a34381d481e379f64077a86b7c09",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/riscv64/fenv-sf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "580a7f02d31d5d308c1fb07b2e1aca669e5ba4420212305dca3e8ec65dcd0e7f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/riscv64/fenv.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "de937b58273fc7752986c222000d7f86fd65a34381d481e379f64077a86b7c09",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/s390x/fenv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d11d60571bbf393b361a10db767d448392bc5d022ab3c9304abcbe52733690b6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/sh/fenv-nofpu.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ba93b6eedd7bdc2f39d0fcae02942b2faa2b76d90812523c2949946c4348f30",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/sh/fenv.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ed9eced8c93dd59372231292982dd588ff71a150a2014d6f8e4759011f50790a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/x32/fenv.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4f6e6bc45df3e9432b3a8f2a6c2fc91485fc3deab839d48331b620c2362c692d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/fenv/x86_64/fenv.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9a1a2872f39987016e922e8a88e80c737a2f8a5a5e68503aff0edce17db7b283",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/arpa/inet.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3f19b3af6cbc4f1804647bdbbb7c828ed67aa7deec10ccfb122a57cdc6d27962",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/crypt.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1d34876da8f9bcf8541b56c6c5b127c2c7c5f4945a0ac7913709c28eb6c72d17",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/errno.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9ab9c81f3e2f6a579cf174223745a50b62d3e88c16a66fc7a60b04c67ff95e75",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/features.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9b199f92f5949f23a224995e0e1578b2f1be0e95879fbc1c4abfa2784658490c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/langinfo.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "baf201b5ee6116931630313855c91562a43d7e320c0af9bd7535527b2bc61639",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/pthread.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "12a08d5b3b078460ca7ba19c0e58c9b1a0f0bd818612d36f372775899eabf0b6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/resolv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7393c8a90b6e0d6d5522cd47678d50802e5acfd661deccfeff09c888ccb17c91",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/signal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bfa2a79b2650474353909bb36a12bfbf31942d786f9c35eeb3a0970a88dde32d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/stdio.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c3c36b1f0009797d9290e265e45e1971f30d724e8bae9425ff8f1a28d9a1ae24",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/stdlib.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bdbd2121cc736b79adb91816d0e1d81b1e515977d871c5ce5ef48abe8d64f909",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/string.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "93a9f37d69566fe060496888e32ce151592340ceebe541014dd2276eab71e8b7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/sys/auxv.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef2689f7643ebb2d4e1715c305bfec51551ec68cf125f81a78ba614873995e5c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/sys/membarrier.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "89b4365c55795dd85308771c09f9c51990e914b0eaa0a33ee3478b2e17045ea4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/sys/mman.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "11d734913ad7202f53164d8dddfe0159f9b89e796e680530acfd3413dc5d1430",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/sys/stat.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5264ef5a3fc74563511f464a3e58595ddffe0a4ad46284034b22fec84b9cd178",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/sys/sysinfo.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "992032ee9b812c5e5d1da22d07f451a4d919c7a9239a37e229b8172d69438032",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/sys/time.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c683cc3e016e03664d44d62ca3a355dc52d8659edca41eb3f70af50d7d8ac83b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/time.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "05455dc89cebd2ff6248cc39264c26b9bb09901af9874671436d10fd1b4bd232",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/unistd.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cc3a04c802249835905820d5acf91f197dd1f90c2cb28d79ee26a5dcd1d232b5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/include/wchar.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cb41ce60bb48f3441882ebccd2c57b6e70117484fe867cfb34c083d0c417111a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/aio_impl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d89b582d5f2e49890b4830f942555b6a513b1c5125613f9e9f121db267185b16",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/atomic.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7564773807b69ceeb5542882ab20e92253ded8289d8944eafe7208903aaa2e18",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/complex_impl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c5e626cfe7fc14554ff71dcd542a66be59340ea1ad66c4e8015707a3009c80ac",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/defsysinfo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0ce37dda6ec22a1c02cca74ca9e7df924377790e50a04d0b286c14031d269ba8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/dynlink.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5fff39006dfff489f9bb5747b72cfa81654a69fe6fab91fe132b55b07a777690",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/emulate_wait4.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0a23c9821ea56e0d45767a8ea7495e7010bfa035ab4e46247bfae7371267af33",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/fdpic_crt.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "271a3c4d34f9afcd2f47c4bf2f8dbd80d79429b1f18f799e991cbabbba3a13d8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/floatscan.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "13a007ee0be8682efa12c80e088a1758a425d8be1842980609f20c0f9d6d9ad5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/floatscan.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "84b09ffb83d5bf7d0751f8cf21b7a1ab241576057b275339807b6a3af0f07f6b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/fork_impl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f1d91a7a5228546a0b6a1600ce00e733098f8667881587793dc21a9ff3d33c1b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/futex.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d61eaf8e17b481214fd24f0dc93b67abfded7e7e2774fb1d84d1757666a399db",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/i386/defsysinfo.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6642c45dc31fd700680fd60271050e70a906c7c566730021f34d21ed81e07ce2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/intscan.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ed96c758c94666f2557059bd8fca26db8340b9e6b417852f1599e7c30f67deca",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/intscan.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0fda860250bd54a01384bb693be886e5f64fe01316d2be8e21b4db72244220f9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/ksigaction.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e1b61f93586a56191b20ed80ad7430ed927c9a1185a8edece0e64119f06fc4d1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/libc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d711bafee2e0ae88769f30835909455c50f16d039b73c6768f76da6ecb9395b0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/libc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "28c2656a8b7e8ef827113c0daeb55a270f77542291a2e3518064b57ac6e54f52",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/libm.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d5a11757541471030d8f4bf7a39a29de35732ecbb291b2f45bf03296be4f25a2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/locale_impl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "97cc1cac641a474e58f44a894b5c50a0425a76ece5110eb8cf3fc4531a763087",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/lock.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8965f717284e8a82264278fb2707796aa6fd45b595d63e7e43e2f0776386713d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/procfdname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "87152d06fc7821873c5be9584dfa2180eba472ca195e1a77519825969688fc78",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/pthread_impl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "31d6608bb8325e2acd8311d54f6c9ba4217bb2fe9e468532f96a8aaf9273958b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/sh/__shcall.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "51981d897fc916c2ffb04571e928233ec04b3c0fb1fbf0c27edf4e2885b80b8f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/shgetc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0b076498bc7e64f0756692f431bf5d39ea3964a175b9eba4ce6cfe23d4c76dd2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/shgetc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8bf68f99a81d25c7a7b17b3f862498c94e5dbd6d2daa2a94765ef7a5d950563d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/stdio_impl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "08218110ff564226559854a3caab0209f411e8b3ee01d659d453f6c3c68da28d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/syscall.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4f9158fa2a76d09d5e51c432c47f3ea67eb5ded62b3964cb277791a4997b79c8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/syscall_ret.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d7d4192a8265f4d5ade02b9666b9cb4e164a734c49fec3f5eca965e91404dd98",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/vdso.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e1e9cdd19dbc10e3e1e901185c74df0580b4a7bf0dff1c15b3d15cc03c9eb0a1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/internal/version.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0d82bdc039649401f79301a2d8f5fc034f73ae552049b158ebb8321e057fbf97",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/ftok.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f4c3c3e96a658c666baf327eac1d462127222f6388c323af76c10bf35cf0d81c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/ipc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8943010001224a65b57bd890fa886b854ba501d48e94188dfadb10410f5eeea1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/msgctl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9f49d9ea68a27cb12a6acc3794c7e380d656e7554565a840ae59d77696326da4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/msgget.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "58e72bab6ba4f027edad7d1e17477cec32ef412b8809b1b9eec79d32063383df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/msgrcv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b221657176b6538e3cfd9d75095bb5fb36b5184eaef3906279060f520cfe9c8d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/msgsnd.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d767f6d193fd051e534aa211e6c75b3db7d6c9468da9abae4e5992a67ea8c0f5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/semctl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "73a4457fafd84ec52fafcdaf8c260853692ca0db64bef7efa8bd3a31c2beeb3e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/semget.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c198f908878a19ad63628accd01a515722a3c9a343e4491f6e4fe42cced3314e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/semop.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c0441fd7b26ea3494f97793cee3fdc8755d774773f0a3f5b8d68a661954cbb6c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/semtimedop.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3d5012fabc10cd8bcaa08bd3c88bf1ee85ca50e0348b3f5279fad857cb9f07bc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/shmat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "61cb0b0cd7fd1f13f807019a78f9e766d263c3af60c3cd149ccf203aa42575c6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/shmctl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c119e351d865305ee7ad732d4355ea725e2243b15bb9c30a75e269b8c6fde644",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/shmdt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "276d33ac6e9f3dfe2c7146c2d5133db2d2cd2082232c32c3b087c7d45a2c064c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ipc/shmget.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "87ace19713dd01f5fe8dd62415495f86f23bdd4b129fa6af230e3fd0fbb8d63e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/__dlsym.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "95ef9a37da276c4bcc467fd4e784dd3dbe1ccd012cba2a080e3a81fbdc221629",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/aarch64/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a5fdb45a7b903aaf3427fd024b2c31e12b3cf8b6a453ac8ab0b483f7758c8bb3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/aarch64/tlsdesc.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "678e237884796f4d76b0ebd51b3df64616cf58231e83e66a8592fd2e9b125d35",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/arm/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c5bb496f04086092495e06cc26dcba444f3ff6ff5427395a44897dc3aeab1f2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/arm/dlsym_time64.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab051f3d0aa8d8a92f2db46f57c676e7283cb7f24c6c5028c5df42c4c533b5e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/arm/find_exidx.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "426e5cba5d908d673ee1acf7f7c50b787fa5e6ce553885c5c89b67bde4ddf979",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/arm/tlsdesc.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1283b43b5f169bc0d967f1181af0a93af30064c932d54460dc38a5aeed29c944",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/dl_iterate_phdr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "802a537924c900ff607b65bda465bf66899890b7b0707c0cd55c7b800db20327",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/dladdr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2f4f4ca861c87963620919e4f4304ea7e47770a9ebe5e7aa4d8d323a44044581",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/dlclose.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ca552b58bc685a2a08784dc7cf33aa53fe682bcc57e3c6e065acb372c934ed94",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/dlerror.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c2b1bef1990e37c259b98d4eeddcc62f28c51026a5bcd62b7ebdc5b606935189",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/dlinfo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "be3c001be003d1ed9cd7bcfab81ce6edffae1792672ab0580e2403a72ae7a1a6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/dlopen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "71d2136173da73e3853c51cc477194befc7bc6072e2e227f4b8ec9c86d50217c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/dlsym.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1646f1e313caf41c444edb3e2716135970852f769c6cbecc3c6c9d4eb126676a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/i386/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ac9f187d68173d20682634d5a08fbf59882a247824e65450f3e8b54f6e620bf6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/i386/dlsym_time64.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab051f3d0aa8d8a92f2db46f57c676e7283cb7f24c6c5028c5df42c4c533b5e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/i386/tlsdesc.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb6b1a303006bd308aff10a342682c23a5213adc0766324ef0c8a9ee9ff96740",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/loongarch64/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1fbd6e443a8d3b5eb47482ce285a43acf218eddeb0f0c633340e152e3cb07fa3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/loongarch64/tlsdesc.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9c4a3f4dad9bc46a7e45194ae55bd5d4e2ef8a2afd2a1c6c74d3a1bd4eea34e3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/m68k/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fdbb1c5aecf3abb3e762aff7f51350424fd7728a6a241b50eb386046762270e7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/m68k/dlsym_time64.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab051f3d0aa8d8a92f2db46f57c676e7283cb7f24c6c5028c5df42c4c533b5e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/microblaze/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0403e6384466e5fba7d8a1e0b558894d21b65cf7583546a7318f7d0089317132",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/microblaze/dlsym_time64.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab051f3d0aa8d8a92f2db46f57c676e7283cb7f24c6c5028c5df42c4c533b5e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/mips/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "21a33a556765a785e6e45136bb8c2a95013fcab00bc4d1efe88f4431c7189133",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/mips/dlsym_time64.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab051f3d0aa8d8a92f2db46f57c676e7283cb7f24c6c5028c5df42c4c533b5e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/mips64/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "55c1992caa0d855e4e02b0ae6e52b11d2004538f8fff252077f77a1cc6615b6c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/mipsn32/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8c35717198e57b5b43ddc507712d1cf44bc297c0a34cbfdded2799b17fd540d7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/mipsn32/dlsym_time64.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab051f3d0aa8d8a92f2db46f57c676e7283cb7f24c6c5028c5df42c4c533b5e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/or1k/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "26641bc075a70cc79b56cbead16814e75cf477f698431cdd092caebe5272586c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/or1k/dlsym_time64.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab051f3d0aa8d8a92f2db46f57c676e7283cb7f24c6c5028c5df42c4c533b5e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/powerpc/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "23beabaa6b46feb17ecb3b799b9bf7d18736a726aa8765cf48e24afb29d2ff07",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/powerpc/dlsym_time64.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab051f3d0aa8d8a92f2db46f57c676e7283cb7f24c6c5028c5df42c4c533b5e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/powerpc64/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "75751dcf44e893749d7f83fddf61056c486eaf5140df952e12ca0a2d03392874",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/riscv32/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d347972c55d39c8a9cdc06ddab362aa83fd5296243744fd3c1408046a1fd9ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/riscv64/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d347972c55d39c8a9cdc06ddab362aa83fd5296243744fd3c1408046a1fd9ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/riscv64/tlsdesc.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8da0d74b06865215ed0c03b00827e82c914117b9206f9b52ff8b4cab0ce7f8a6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/s390x/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1f14498af51e9d3e4e49e026c718871f8f550aab1b1261996d18182642eea9c7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/sh/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4b05c88a70cffa66f690dc121d124f9b35d30e5ceacde745b7ebf06f1b065d12",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/sh/dlsym_time64.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab051f3d0aa8d8a92f2db46f57c676e7283cb7f24c6c5028c5df42c4c533b5e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/tlsdesc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bed393a866bae6a6f8135a588d57dc8dea2eee4374bd2a84de411b25295faca3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/x32/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f050e596ad943db660f9c06e20caf7b0dda21b138f9e7c437c9f2086e3102484",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/x86_64/dlsym.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f050e596ad943db660f9c06e20caf7b0dda21b138f9e7c437c9f2086e3102484",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/ldso/x86_64/tlsdesc.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "812f3232bbff1106905aa091738babce2063bf113a7858e59df27d9be0f42fd5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/cuserid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2b535e75996253ab9eb43d77690fb7487538b0c5516722c43a4fd688f365ff40",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/daemon.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "732174e4ffdd70c07a57f41d39d3b71a8bdd405436d14e27bcff8b5c184a4f85",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/err.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b35cb7a5bca923fcecc6021bbaaa0870906e78b459f897ee5273930d2b455ec2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/euidaccess.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "536b382002dc32c97d0cd26789edb9c4634eb6003fe7c5b93606954ffdd7eeea",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/ftw.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ce453d2f4639d896f76ebd64fdf011cc7d84695fec8471466972b94f6e104a4d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/futimes.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4c27f8b78c54181eb93e3489fc86d989a187109a508d1034b901b018ac6dd218",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/getdtablesize.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c349f99a17482af1284ef1a899a0039396263a54334f8b64cd75d87f447aa51f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/getloadavg.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cc57f1c9f14afd131100f267914996532eb0aa1832a1100634d4e2223fe739fa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/getpagesize.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "afc641eacb6080ffca8c953d9a0ded5be0f7b7b6f9eae3972d2a182d2ec8a6ff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/getpass.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "203e1fbff5aa9fb4d930ee05c99fea51f6d4f52502e6a868b9212f09bbf0936c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/getusershell.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cc9db6faa24725cfc696c9b2cf1d46ca3f936435af6bdc03bc743cce7371d8fa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/isastream.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e44d8bff7a9b0c5c0c3586c13813b24abd41006e58bdeca5fcbe0813dcc21b3d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/lutimes.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "526d24cd4f5a29dee04ccf575ff4f77e54a0493411c22e6cccbb1424140363ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/ulimit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6b9224afbf7ee89fcf51361a133f2bb8bc74fa1fd803e7771296f2777b3da0d0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/utmpx.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3138ac427b05fc86177bf80e5e62a3b84b5d1e14daba1e6b935edc3b9839ce56",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/legacy/valloc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "63e11ddeb6e7b1098154fb9f18241d28c0e367047bd7a5862a18ce2ca95f52e9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/adjtime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "80030833e02173c6d83c69108039d487e867b5f3300c5ca6df88241733543e65",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/adjtimex.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "337139a6ed82ae31e972a4771f812c21f96dc1c3450a6be6e0cdd1ccee7f9172",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/arch_prctl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f0721508f1a8d4dc40adf6d18c83f68416086d4393c27aece7506d924171d577",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/brk.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3c2529f798e371e00e9e6efac8333d4900ea72c218fc04db1c2f9ce655cda8ae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/cache.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5a84d8ff2b27a0075e1855245c8550da8e00c3069bc030c5537d2ef6ce4a64bd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/cap.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eaa0dc469a7b1e203f213dfb1ec5116e69b52911f23fd226e96c4c839e138c53",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/chroot.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "569fef21ae76230db020a1c9865ff02b841584221ddd18011642c2d4f6e5582a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/clock_adjtime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c6bdacfab91453fabdb13a63c0819b27d6df9b9883c297423a4ce84948a0281f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/clone.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "280c3ab82dbe46355dbff3edb823d9a506b5cec466d8be09cebaa5692cb610d1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/copy_file_range.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "024da64e5c4c4e8ea56c82b752307ace1f534b02117be56a43a8d128f53afb55",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/epoll.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8ac54a26ee8d2eb22b623fdb4cd0fcfad075391a85877bf6f95352f4b31d5e4c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/eventfd.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a2b32c23d5d45c383f801ff803a58bab8f1848bb7976aad63be78b5fde94aef4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/fallocate.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f7cd47c7c8e95bf92d52c77bf8c33dfea74eb57482926a75e6502aef02e2f906",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/fanotify.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "30eb8677a94bfcf54ad06b64469c60705fe631cbb17551a142a238391fb43efd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/flock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b7f62ab3aaaa2e48063cc2cc7c295dac1fbb3054f4343b1e805b87ac0794a74",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/getdents.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2d1214b9744a52117371875b460f1d5c4a93f21284c95f625ba5a45a32301797",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/getrandom.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0505355dcc2612bef8ced50ee78597b76583bcb380e5bc0198a3e35feebd6778",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/gettid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c61e9079fd3cfb5f63cb1f4b0bbc93834c55afb2824a5d74ecbd00c9a881beb9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/inotify.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3c7215c716cdee2c30d3ab1ae1aafbc6e77e470dd9d3bc1ec4a59b1a5631da64",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/ioperm.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "76ad96a6b42be4c8fac0b77c267086b6135bb1a7429fb9c41101f725c02d2133",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/iopl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5e99819655a373c403d41b9c3ce5b9af3d764aab0d92529813667841b15f2063",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/klogctl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "317ad670411882284ef8ef9b9b81fe179a0e1299240c6bb3411ae9668368159a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/membarrier.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d795babf26356a2dde16ab0769932e6697e8ce30965a6e646c240e3871111caa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/memfd_create.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ed60b75130d9d40248d8d821d032a52d1fb1acb9e3697209224cd5c038e725aa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/mlock2.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "916754ffa099f2366973afd97c5e93b4fa7ba4dbd461c0a38b6286413d8f3f37",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/module.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cd63d3a5646cf69bf88e22d1303df277c8dd38a64f864af607e5b4f1ee15de02",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/mount.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb77e1dfb4e4dbcbd72f85f0a560db7394a880664ddba451e17c9865a536644d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/name_to_handle_at.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8f16afd94b60718069f86ac0b8fe05d1ae0da1a542c773ad68b5370d429af092",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/open_by_handle_at.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ceb88317e0dcd95fa722f791a5578d23de348bbc1a01d31785027b6d80e26ff0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/personality.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "13f480ef0398a4e5d0b909c118b6c98532298d87fedef21953e24b3b4220a127",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/pivot_root.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0b9f4e2eccd0319dc98aba2abf1fa65b5f6c9e3754b2fd97022badef39b5c3d3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/prctl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d1de5a2130df12754e5bc01f65bb6528747bbad54fe9bf4a4cf7663c139c4112",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/preadv2.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7d67e2bc15f4ee06c56c9aea6ccd5acffff1e63606539dd95afba36919161044",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/prlimit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "567060fc5488ecd249a1139608b145f9141ea0cbf2942d71bdfa2ad7bf000a1d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/process_vm.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1728fd0c403c0d840f3a428b73d032090bcd2471b6cac6b9155175840dff2a4e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/ptrace.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5d1a4d8057c69287a43d228ebe1a74baf8a7d1f0e33804e0139dbcba07b2416e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/pwritev2.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b667320758929c381e056c4c75fdd54290e5db9c7b6f5a1e7c5a3782d83742c5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/quotactl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8b77af2146942017039fd647c12c4568925dec979ab80a7be56fe381f05f8a0e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/readahead.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4fdb6a53c6a0f4d4ee3198746b7718894c40f89864a5c3a2fe7e4f3f02215645",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/reboot.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d60ddf69079a66a6d94fdfbf7a6770eebaffc29a78986ad753b7047940365447",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/remap_file_pages.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4158b5c801bcf7ddae384ffb02c71c8d74a03bd98d4d3503d5f706d4a95be645",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/renameat2.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "45cadc035ac946496135d505efa5e6124bff987ebc0f267dd9c7b63c172209ef",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/sbrk.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "16eb44c1a16f5b49608a5f1abce9746b1b471acaf248e0c415b0086fb6fc36c4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/sendfile.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f192d62c02f164f0bd3787a6e2f0159c346e91612c9cd5b3258e99d979e9e55f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/setfsgid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c3892df352916197d28d590d224a039e81743d1e254adc4a3a7d1ec539b2c4c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/setfsuid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0669eab1946e28714a8683965469f23974f93b90ee9ce583dbe2ebae1bef4779",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/setgroups.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aa1c7cb963c15c41b9be5c48c09a1000e090bce4d74e6b8b6362ab14de45bc19",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/sethostname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d3727827f0bc9dbecc922c36cc5fa22f56d6b0e81d0e2d74960a023ae90dfecc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/setns.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c62b1b44bc41efde7ba715542767fc1e5fdfe8395e7e38042a0dd7fd692cec9b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/settimeofday.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5778960ad2a4f6d7d2a6e5b55178ea453163a07c0ebc3b4c03a031ae23442949",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/signalfd.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f6e6bb9e564b3c3da11019c037665496370ac8ae294660b0ff618b74cdf9f324",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/splice.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2e86954b0183f2c082c35aeef3d66a1d8d02899fd523f257f81e28203d1b7d1a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/statx.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0d590dd387046a684bf4d69fd8a370891ade9c3e450348602f54531eaeb3e97e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/stime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "821fb1dbc09f23e7d35f9e0bb52bdc743ce9f43bde6517a5dc5aa4145e496060",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/swap.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d567b6b5647691e2591934db11e9dda2ea9b4b0afd1887992720cfee7bc0711f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/sync_file_range.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb711271207b8f6eabd21c64f31cd3f73187fd5489089beff2a1152d3fafd42d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/syncfs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2743344b3f801b410f1993a328c1700fd20f924dba3f91f311dcad49f9e1f903",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/sysinfo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9e36c54932028ecefa9102fe6526c04234239ea114a10973c2e2743c9114516f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/tee.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "374b9e817c7e36adf944b899dfa7268dae34697997d4571d5bf0e774327bfddc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/timerfd.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c8fdc4078bb030fd0138e160478a007d56f8e9152f599401946d3820cb37dc7c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/unshare.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f50984a283bae73ebd9e653d97b2234fe804054d28b779bc213d6287059b4daf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/utimes.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b699e63621bfed8b7c143d59dd52b98b22d5e884514badede8754d550407b69e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/vhangup.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7bd24a42645f1c44669029354a8d94f6871cd839186d7b2a783c3a0ce9f111cb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/vmsplice.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a976dfd9466e1ede74f18374a0ec48b2cbe8ebbbb48680f7a86e327b1256ba17",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/wait3.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8e7be13beaa35aeeec51133e745d97bdf89b34dc9a5475de83ec0c0587beafd8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/wait4.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "24361ea58e4b352f4c1068167f9497ad4f8f5a0a58828ddb6a5746dc0c96d5d3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/x32/sysinfo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6fb22a002053316c9c129ce05d14f654df23ef5735292e77f942d99046d286a8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/linux/xattr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6f898345b3e1bcc56ed2584277f29b017be5752e4da4b1bdf35f2d3df78f9256",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/__lctrans.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8b0d0000e3c2d945365d57d2bb73f6ca6ce87f70708449186acac3166083345a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/__mo_lookup.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ac05ca3ea0ef1d3118b42fd27f6bc0a8d9ba70ab2d75482ef657d3d896c7321d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/big5.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ebc98f5b5c1204f8b1bf2ce7cd70217d556977ba66434880433189fc26072e9a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/bind_textdomain_codeset.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e7b021161b226505bf38f47f4ce8e8fe84c7a7ffe5efe78526b3d269313f8ddd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/c_locale.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9c01611db90c818a79012dac13d3334c122ad42f8c42064b94064e4f6b3d3276",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/catclose.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bbc773fa5e9358b745076aee880a8ffe73903b2c2b32fb6abd8d910dfa08eaf9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/catgets.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a4ebacf55a593cab15e2a23f5d191803a01d171993410633c57d94ec10893466",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/catopen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7a11e8104f9ab22615cea8052de64ee585cec8ccf52c88ddc1a21324f2e77898",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/codepages.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f70b872305b58fa74fff1a95769b15d4806ccb83171b7a7c5545b58f31d781b1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/dcngettext.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7d08c74d930c2b8d5e620aa0dc05eca7c65453be4487c346879b5bf18a009e63",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/duplocale.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7a78ca815ae5de1f1577d7bf0ece60fe3f50f68957ecc80fe73232abb387a6b5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/freelocale.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ba3b15e646cb16d4a6196ebf67d3db92f484d1a1dcc65ce21327dbb72ae13c18",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/gb18030.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5483eb15124a1eda15b61599ad0337703901ec405e470ace9432b551a0e6b78d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/hkscs.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eecda093db9247302fb5f35a4af4be83344a34a6ded9192ebed950fab919c8ce",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/iconv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "84bdddca954b137f0bd4ae2e81f26fcfe0e174eb23193cd4e5543a1b31526ee9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/iconv_close.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8aad2c604ac698d1a26ff2c60859c25ef0d3addef2413d70174bfa47d549487b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/jis0208.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "108d33c3fab7a4f483b0c5de13a8c568c9cbb6e070aae0c03422cc3ba5732918",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/ksc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bcbf1997fadda19c93ee86e68da2b19b08e5208640bebf6f267d8a3f595fc6d2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/langinfo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e6ec8692b91ebb6dc49a00a36b51f6c9c26eaca82e6d21c937ad616a7db84946",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/legacychars.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "68abfad867f517a18804b15bd5bfe8fd03c8401b6f5727a7248a0e78d86c8fbe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/locale_map.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "888cbca6ed32b1d1a674678cd03adb27369c244a2963a2e6170ea7dfd69aa51a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/localeconv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7dae69907954209d40d09d43267de9960fadc1ccab4bd64a9a3706f09c5992c5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/newlocale.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "55e7e5b9278283474650adbdb537562a9b269b9d29f1886de0f0431db3f2fc35",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/pleval.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6cc5ed2cf8bf0c67e5ad7188e057f7115dc120f26a2fb6d41fe4211b550e2258",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/pleval.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "269b0f56b7cd606110ee7314e063756dd548dceb4567b4f961b9ccdbceed0351",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/revjis.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "223a2df26987ad079f01bc70389ab2dd50c660935a03379585f813f19a0bc9e7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/setlocale.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "70d643bc5628c281e59a0acaf47bc53fb8535488096c11fd31b5c59a296700e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/strcoll.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "31f4b8eca018511427ad85809327d2a6f850f72cb92d4c391684712ebc771d11",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/strfmon.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "394f52a2eaafe8bfbf9f5f7333d5fa04064df26821cc3f8dfac7c1fc0e48a169",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/strtod_l.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6ae181b5012b78ac483d14f132c6be5d55258c50c278354babb90a8b7d4ec1c3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/strxfrm.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6ef828cfecd93527eec6cb476abfb69d7b8b7b149b157f9cb42d0d9a9db2db85",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/textdomain.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7e3badae72579fb79d92833c5c5ed03ff2590fbd467f227c269287aceec4fbde",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/uselocale.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1acf4e2140b18430b5948f3e6cfe36844ec7b24cdc6d4dd9efb8ee1319508ce7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/wcscoll.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "22e5a9b5e1f3623de61ea8282cf70738df2f180498c9aaa02dc3eadf8aaa5561",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/locale/wcsxfrm.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fc301b8c011b09d9fe6a51260a7fe395d4242477c0b8264a5f3650c609e29dc0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/calloc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "df5ae020c1babce30975f16831eeafed47bc2e9e3e5a60799bf31f1054c18b1d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/free.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c236260612a87f37a444fb91beac28ef742149e94dc657940b03187db226ff69",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/libc_calloc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "54ca0dc7147ccd8af4a16083aa975af1e28ab5062fdbb8c721176c522d4bc566",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/lite_malloc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7ee902268de1c1d3542d61ead38ca56c002630a2890f150f5959edee8f8506d9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/mallocng/aligned_alloc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8a1c955672db354c52fe3d743725d3a1dffd4d758ec792ff7a38c35fb9762348",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/mallocng/donate.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c4c7137621a51c70b92350c641797aa99ff1cca36f4da5d2f7fba263c1f002fa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/mallocng/free.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c8c06d9847b3cfce57fd1067e8c886370bdfb81c0d198573871721b20a7e817b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/mallocng/glue.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "56268d71ebb44e1b105850c57c7d47657b984a308df6575e6e6979f7c67363c6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/mallocng/malloc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ea50e97cccc60331d7306f6226949d2af94797ce2d39d474d226aa53cfb830d3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/mallocng/malloc_usable_size.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "03ae4274f35aa0fb93771414ddf3f55b64f82a96484b8fbf4194c57f3b192c63",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/mallocng/meta.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "42865d840d0724b6925d79dc5bc5a8595a67b19466cfd16dff903586211d0fe7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/mallocng/realloc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b8ef6d11c48a1c188b8ba888b6d857c46f151f615612c014a2195944fbcbc858",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/memalign.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fcf8b42dad1e37190d670307db5da093a79d857216bf40d3fdc2c2df2ea13f6f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/oldmalloc/aligned_alloc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f1770d6eca835d0a66b745e177eabdcf70d946f2db0aa720a6ebfcb7bdffe2a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/oldmalloc/malloc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ad3997af84eacba8b1c232ce5e7d6fdd82a664e2bf521b5dc945817d38d699b7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/oldmalloc/malloc_impl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "25b3e46771219bd5e53e13eccaa4c09ec1e1ff1a79d5c635d1f8c78642ce8721",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/oldmalloc/malloc_usable_size.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "87ee2b69f5cdbc7e2d6c010db0d2ac5ba407d800ba01459761c835f76a54de1f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/posix_memalign.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5e3faebd5d1c7e4931d55ea5ba3206efa604e8f9b1c6f5ad8fe00d7406a2e566",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/realloc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a633ebe5dfe39273c7b160363be6a34636e8fe02818403c0b2fab80a9f5e9366",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/reallocarray.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6d677fb7387bfc58ad6b10c6a91d26fc82f43f6caa0896fc46d04ce3f2ef73e9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/malloc/replaced.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e4c5e946902653fe931b7869bba9ea4cd196928a6c5ab8e3e00f259351f01fc5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__cos.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__cos.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "3f0f774aab60a18d7ef935ffdf121bcda17cbadabff14096c614da22e31a42c1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__cosdf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__cosdf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "0ba872cc7e26b93bb9784d19fee84b263e1fa3543a76ec3c0893aea47453a2a7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__cosl.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__cosl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "fd644ce4ab8797b1220e2197b284212094a3b299bdf2c4faf66ead81b0fc620d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__expo2.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "29cc9dd6d656cd0fbf921a8a1aeee81b430558d880194832a8d44d82c8d37d94",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__expo2f.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "329525397cc2169cad5ab60d2f75886a2ea97f9b27dbe708e9773ea77f20fa4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__fpclassify.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "09acf45259c987c39385ac96ca51a064b9481fe7dcac7cb1d5ba86687137862a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__fpclassifyf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a98b8a1b78ccd98ba0cf19cfea91f6c322e8b770d523dded84556b00f1a6c9cf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__fpclassifyl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "79a2f6d1f56dd3c3cc316d6fc5891ec0bd04b69a1b0f6688e028fb29c8f85a84",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__invtrigl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1763b953d04928db3952438204678e5b9036a4a273bafe6f3cc06a0694e51f91",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__invtrigl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c48442943bf12b09d6961724495b9aed5761556b86df2c449af493c17bca257f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__math_divzero.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "84aa910bdc5e7ccfed42098c37c44e278aa942d46e5a51d5ee8273336c79e719",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__math_divzerof.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "194c95f6cd238ffa14e78087b9acffca3a064f2fe46320d67b090bb7a559b1ca",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__math_invalid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b56440ed59fa1e1aaaf6bf8b672c8bb71eaf844457906f7773da1d67d7ef013b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__math_invalidf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d2af8360271109d77dfab3c538eb158e34633454707dea4efa9f2f1e7e2bd0c7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__math_invalidl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8199ee40bc69573df684543f30e18aaaf2e84de7c838afda7647600362fc3d0b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__math_oflow.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "74669de53bc4b250183cfa262a8a03ee8106f33a83e3aca6b217bafc7363b83c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__math_oflowf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "69414934bb798f5261e2d80f4b878e2bbe4dfa6025adbd06586195ba5554b04a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__math_uflow.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9a841197bbe9ade9bbd684f8bc65424a97c481d37dabb9fa1790bafe7959034a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__math_uflowf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2371ed08fc95e48833a67122b5ef538ce7fc87f40fc7a4df451d71e1787d1d42",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__math_xflow.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5feafe10347636884a071a5096f912d5ca4a0939844804ca09b88241405648ad",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__math_xflowf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "38da031cfed0ba90e68a14dfbc57404ebcb827c9ac34648161c7d11cb212c9ba",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__polevll.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/math/__polevll.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "4fef0127318ba19fd5796b6b69a938030d22adb16aaab2ade3e634c8c5c93479",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__rem_pio2.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__rem_pio2.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "938329e0939cd83ee2185a52154b41242f618d4a6df1b08395f344da33d4f1e6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__rem_pio2_large.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__rem_pio2_large.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "b97f19fb5951c83a0c10506fab35646caefde13bd03100ad2af55ef00af0b9fb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__rem_pio2f.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__rem_pio2f.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "b73a0219ba4a34e39ed904b5008126ff1b12dfa1a4a380941363c8db5088d756",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__rem_pio2l.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__rem_pio2l.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "70f1c69285c0d211d696d5c048e269d46000e5d75fc6a80623ef45e861447a94",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__signbit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4a0fb47ca9b52e417050707156bd9f70eb62f5669aa4629b8d96ab03f5790d22",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__signbitf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "98bc074237938654f4bce1f5bd5bf94f98f808399f5221595b022850bd7d6010",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__signbitl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "53e77b86e2b7cf42a4a80c4b063d05519b50070c6b5c77b18d5a3e5d07812a3c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__sin.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__sin.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "f3a37ef9bcfb8a2f9c809d8c7f1aa2c17c8c3319ad7fb2fe7c0a6284ea8859d2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__sindf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__sindf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "de7026bcd159b7d06a8cbcc162df722014f3b1a3cc4183116b6b7829eef1d118",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__sinl.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__sinl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "b6dfffc327cac147a0a2b17a12e9f4ec8ff6df463733db55c316a55ef4bcdb96",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__tan.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__tan.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "e18b65b69fced8dbb2d3ed1a3dc6daea0e9f857f2762f274380bd89a6f89d2c4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__tandf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__tandf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "60455f3cc0ac743f3eaf0017a3a4f0adbab37c0ee30d29397852d22904c40444",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/__tanl.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/__tanl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "3788db7251d2e14b17e761bc2eccd0d8faa3c72c16eef7a56ca2ca75eca177df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/ceil.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1c58140459ec34a841f16add77439146534bf367a2a13f469d151e27c813b5f9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/ceilf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "da3ab10fe38ce2bbc5c784b8217ec8b2c51ef492c9d74de4edbcf94b444f8f4c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/fabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f88ec830e25158cf7a86b1209e80c120a72536983807fbc978bfde60871d7985",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/fabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8725f7ae804a9b0b6203bfe2c5020184601d7f08778e82605a1f0fddeaefa6f7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/floor.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "97835fb159e8f2e1808da1465ea733287ff9b2beeefcfcffe28c961b95d17028",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/floorf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "be5a77bec9e8c1ca376b488a6dae3623f094c395ca7671817a47fe2323d0e92f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/fma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "643a898ff16fb21c9372a5e4fdfd8f843c860e2b89d70080e132d7299a3edb9b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/fmaf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a0fd6e030005972d6bbb5a853f38586ffa3204356f8038d981da8eff348b5334",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/fmax.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6378a13ce1de62a8f0678b3b12c272622f2ef1a7dd09fc0d2d4aadc77197edd3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/fmaxf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7aec4cf768cd08c61f82e68e7e535f16695cd67020553dfeb998bcd444832007",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/fmin.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7d99699c979ba83a0d933f2e992c2095d70a0d6d25bf536ec9e01880e908b373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/fminf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cd144249bf19437e0aa4c6f8976bf713db971caf5049b0f9d33567d97f5a1ab3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/llrint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8da247a280c7c1d66572359df52df63fedbc6d8bfc367d2a5bbb7f8639995d9a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/llrintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "72bf92c2d5906eaeb28a49fa7a4259d38af46c7de61472699c9317eb9bc7ad84",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/llround.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7a08d647b07f12012fa602df183785dd9eb1a08060fc44261e11cf63689a54c3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/llroundf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "35b43efaf76c8d42fc250e8395be1618a2a3c9df8fd7fcfbdfa6262d01843f02",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/lrint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8b8200cf5693b9e11908012328c6480149be65c1b5c427c13221c12268f893aa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/lrintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7f377015d137d19f0e92a3e7790ecc33a038aca1e0bc92689ed4668fc3a32732",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/lround.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d82cebd8ee2cfc62def2f3953684e15f231a89ddbe65f73b3039303a98ba4275",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/lroundf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b424b9b073fcf47031e11f96b668e381788e14f298e5ec1e843d377d4a2dc76b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/nearbyint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f9b1c0ceb8063a3dd7bcad5cd785f66ddc06b98d7f73b227b92dd56c66d68a5d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/nearbyintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "63376aca502b00344a1b8ba8febc9aa8bf3455bd5a2eff0b0cb3ca7e80b069c7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/rint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f8d087de19f855381f13635d042ffe2433b018f02aba2ef11a771376b27dcb26",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/rintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "28f31f6728c43b210a4cb12a2e0b51313086fa3b0d2b4065518363b710ec1281",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/round.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1d996581c99ee8040529449e397de0e090e72019e41a486683d7a2451e9620d8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/roundf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ceb66a0575daad689487ef4e24f50e2e8c506b4edfbc737fb87540711764a532",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/sqrt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3154c2dcc1e210c018c2fe4d0685a5945d29283dd99a1579b2038477c19a3d67",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/sqrtf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "76e1c80b32f61e46cd7f7a8f4927620b2b6e39091a09f506c1cdeae3b97b9628",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/trunc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f6f8a6d49de627f129432e9ebd1c17db03e68631d0e16dd7f21cabf590343854",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/aarch64/truncf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef0fa5684ec797f7018380a7148d4143de391026e92921eea71ee2d2cbd50c18",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/acos.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/acos.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "cc6f9017e7e2e0ef01516fa12c68aa63865e6415c90dc039dfce9abffae09a4c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/acosf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/acosf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "b20b3dcb58ce7cc55963945f8cb83efbf064b29d2da3011f2cec5d08459f2aa7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/acosh.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eef97dad984a78f7afabb0a62aee7b11113753984157cf44ffb8ac137697207c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/acoshf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "063f1480944d44cc850f2c75215aff6d30c8ba5b34e9a883c7e62d206a64bcdf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/acoshl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5831f9644f5fa531d90969c3386ca82e85bea97486d62c7bc8985a731d15df1f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/acosl.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/acosl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "ed40b99c604aa593ee2ee71c02f928cb68c1afdf8a18243b0e7b6cc9a65586c1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/arm/fabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b1d5a5ba6c9348a4f59f31a90ea0119c4bff38ef1d23f6071aac1ad68cdea1f4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/arm/fabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b1764dd8cdae8b40ea67d19f87a1e26749d85aa05e8a8e39021e1a69d40a1f46",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/arm/fma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1532b6839cb419f91435f9e82bfd2cc999617811ba3f5d0737b000c5aca9078a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/arm/fmaf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3c97426cda9c9d32b7c7a4c8bfc78c33917fa8b6c5a31011ddbc9d7432764bea",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/arm/sqrt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8245d0b5d879962b07eba5a38dc097187f940294fa9e6bd630ae78e127d63f8b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/arm/sqrtf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8dcb3501687b143f3394bfacf6c32fc7c4ffeb2694faa53a09b182678ce3c2fd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/asin.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/asin.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "9302dd0b2f302f7b7decce82e737ed250bae1bcc65c19eaf3d7ec19010892e63",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/asinf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/asinf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "6bc9b2392b81efa4c6a80c8602a2c0898d3b5c77444f6d3266ac71c18df222c5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/asinh.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a0a31b87d1f7b11c43500602fc537097c7f59a483c27a82513944df0b1d6c4f3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/asinhf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "86c6ccaf2da48664366fb876b4858564d780ab2e437d64a406b43ea0dffd4518",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/asinhl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e7f4245e90efe3ca4fbbd20252b69194ef977eed49631311f43ec55e6499ea30",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/asinl.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/asinl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "4a0e729842b1bf3181bad43b2f048dd3652b73456e0a3f44f6e65c2c51765e9f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/atan.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/atan.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "1cffb67a65456ae0bc5f07a94df04a4f18ebc1ac0bffe3219250c4e0555ee01d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/atan2.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/atan2.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "a5f94b09b10b4e72bb15d94ae403c9dfd27d7ad881ecd729000004429acfca63",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/atan2f.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/atan2f.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "31a61a0a4c7b00db625b708525f24673a83df868a3e363042c9cc9dcf0aaeec8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/atan2l.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/atan2l.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "c13d4d9e1329ffcbbf3ef1dd755602c771612f2dd98f38464fc9fb0f7bdf3c68",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/atanf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/atanf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "e0533d7b72aabce311a758a1f94fd15e5d4067be73b716cb1f425df5bc9039d6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/atanh.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1bfda6f427e5cb7e350cfc2ab08e022968f5d13e9728d35cbe7d601e9977d44f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/atanhf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3de72682dc18817fcc3b521d574cbe5a0f3c01af371ca4ccb2fd1bc3441b359a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/atanhl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d8a07b1833be974874ccae06f105f1bc00ad39efd9e5a62410abe4d3f6893c05",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/atanl.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/atanl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "5c6f655740e6f594db8a045e529582f20613d14ac2bca8bf3f881145bf459325",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/cbrt.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/cbrt.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "af442893d4048c0eb485b93b5628792fb796d45ffc0f88c682041366c7da611d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/cbrtf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/cbrtf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "87b7065f44ac0cef6d21385c2b453dde7e15a51e9008ae0d726cd9eaa2dc43da",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/cbrtl.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/cbrtl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "ee82c17b1a24681dfd7de0161088b45ecbd2d0346ddeda9d4594b48e4da0d3e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/ceil.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f616b50efc61eb35f946308b222f5f83ca707b4efaf7ea175969a5b62d2d6637",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/ceilf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "691d3a8e183ebe5f09a68120766877872e10f9267fe6e2bba0341b93d2863cc8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/ceill.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fd18da5d5f7ee0dc80b8fd6570ebd108572ae310c20dd9ab273514742479ed53",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/copysign.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7a5ae1fbedc6da808c69b1769f21624c20709c93eaa846fdf89546ab6bccecae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/copysignf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "71d74b1169dbea28d12adbd98a30975777b79d951f03b1111480911922fe37d0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/copysignl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "17851a8156e37d0c412e9347a48739b0c33b92ad7eb868a9825b865984b9534c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/cos.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/cos.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "3a74e054057d636fa494bdd76a53a40db5cee618264f6ab31cb0538ba63c6bda",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/cosf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/cosf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "33cf828e8e733da2b72c723b9ff20057b9a4f10df72a3923dadcb626c23d222c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/cosh.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5e5ed87e1a80e68734f4c87a4907a55f50a54df58261698aa94d5cb3276a3d43",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/coshf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c834656b0af1d4055167badf60afb062b4d71385a7d5a44769d1039bb9417b7c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/coshl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dae73b174c81e48fd3db2403f5293ff791c822a071a18d8f85c3aaac1e220f65",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/cosl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "35e7b531fb8d836960bcd41cd5d8f6dbfce9a35c050828c4fe171c2e0816ec15",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/erf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/erf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "795f05c9388ac277ab27cb5dc63fb4f82620a0ee11eaf8403201df5bc65c0f5b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/erff.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/erff.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "876ad823d25e58330628ccdc5d24a3f10cc255135046a4e2903daf33cb75c18f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/erfl.c": {
      "license": "SunPro AND ISC",
      "evidence": "reviewed license grant in src/math/erfl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "dcce5b86a37215aee265ae27c1a00526542ab13d1dd609a560de3e3e9049a3e6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/exp.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "7db56f21ca9b8915d36dd5099b707aafeb6a736eae798e19b76b074764e75f34",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/exp10.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a489cd8fbe2406ea2ccdc00cfccfecc529e9904061082dd9183aee8192be33cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/exp10f.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9dba65dc30153819eb30cdcaf8d37eb9b3d222777da0c6844ec4d59e78ae13df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/exp10l.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "79085a74790fd49e4aa30e4611d1dd31224e33b8d9d0dbd229a34e842d2e7806",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/exp2.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "b771de769e1b69b931d1f95baa39b429a73c9904e8b5607e1736771c6ace92b1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/exp2f.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "1753e636d3b395160a03e9dd4a4ed4fba2abcd9ee12e4cf2d919f5a6bd7e2732",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/exp2f_data.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "3da38c471cc5eb8dc1c2e283c6c00a36b1d353ba5c8ca1e82d95180948e26bd5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/exp2f_data.h": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "fb52b690bef63df2e8996f2d2b3fd77f9ea08795863e73afdc882df04460e850",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/exp2l.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/math/exp2l.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "0eeba2725b540b0d5dd84b732d4c496d8e8d9492cf863dbb5c83fe102771352c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/exp_data.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "c55dff64e369fe816cd8ce367064989bb119f85783599680d1a329031c660689",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/exp_data.h": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "df77fca837edd02b260dd09a2914202775909ae67a059218ae38cfab104e6d16",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/expf.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "225123b9b3a47a083c06f2580c6b73d5cadae5cec545f9e928f7041ff837b4b4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/expl.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/math/expl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "7218f10e56cd73c76f01a6924373dd1918730a0e793cf3c64670a34346173e68",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/expm1.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/expm1.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "c4764166cea03420f2dfc1840a6a7615934192d851b96d5d2dcc321cc1e39460",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/expm1f.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/expm1f.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "a7d4e8f8b41f04d4b977deb59e6bf96067371387062a5987fcc3b4464f54f5e9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/expm1l.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/math/expm1l.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "a8362abd18ef31f00a7dd74c8b618ef658a4e9c3919c456d03d65a12fe445c2f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "99880a7802d67077fa54a2bbb5d3388cf42b00c96d3e2b1c16d63f2918157754",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8fea1977b6b8913e7db76d8576f95f30fceb35e47122af299fb49dd452cf74c8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fabsl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5837d6f134333ec433c14f46b09e0ebafbd86b7d2febce244bf6507ffa4c8c18",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fdim.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "220a4138ffc1aba87eb27a917c063c76e32afc08a52dba1187e5cc528b478268",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fdimf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e69978804e88cf0e056ce246b3ae94af8b92a67201ed32fbcdeb3c677b98b63d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fdiml.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e08d5e8b64f1072d51ea9afdf2b9313a687ccce46f43913a498009bb91839511",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/finite.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a508a90313df7aca06f0f83178866030538e3b1ab85ce77f17df15bef53223f0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/finitef.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b0e6f32db9521dc84f3a18ecd411c33b3963604773dab33b72e3623e17cb72cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/floor.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b9ccb9363719a84be218d60c56717f4fb0234e170c305e36ce21c30e1f42f8e1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/floorf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "55a62f12a4bcd151ca3a82e9ec98b1744c15017f1b6cdea56b33220ffdb166f3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/floorl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2e8587117da3b71b111e899b9a9372926e1656d06a228b027d0cb733cd445c20",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f3e328da492e4818f83737bab2b8b7d8cf281c4ce3730773c99ab8c7efc41dc7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fmaf.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/math/fmaf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "e5baf54228b74b036da629902d811f9f57de26133a03ce290879b5ec6de04433",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fmal.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/math/fmal.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "1c7587e59b9f249bd5e8dfabb154b602978fbb490348f92af5300ee8eadce518",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fmax.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "70d8ee2a5c78bf10a45a5e39ab346a9527867cfc16246d162e07c39d29e77c1f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fmaxf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7a65b1d245de6d52925a24d11dd09b47cc5ccfa4a4bcd7958f05a27ed91e04f1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fmaxl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9c2d49e72f416c416827e3ac6cd68d95995add2cfb96c34c815f3f9dd9951d59",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fmin.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8f174565b041802c3ee1b141caf2c7240b4ed5f45e920caec11c1585682199a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fminf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3dbde7d5e5ebe1a91c9f45eebb2ff8dfebc3a381db2630fbab0f1f4b06369821",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fminl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c15f9d8948fba8392a065d90db350f89ff5e964903f4fc0c9bb425ffb8f4a6a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fmod.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "33fb61093e04783081b9e8f8a8a303456b2f919c215cd0c378c1ed0acf41934c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fmodf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eecc1cf499f143181880a33a95f1614be323aca704815a7b57d4969a7cacc2d4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/fmodl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2e0331976ad4414bae10293befdb06a36b89cb8a7fcd66522cdb48c8485b97cb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/frexp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "58a2973f80f9def7940708850e97f8080da38be2496cd473f7cb9023e9d59e94",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/frexpf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "508dff44e12172d6f43002c8cddedcbaa0e327a9dcf16bfcaebdfda76a4696bc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/frexpl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "69d438311e12c803275c68d12c541e255ed393fa8e7af3e6d1a6559ac198ac7e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/hypot.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a5532b3328310bb3ac9f7cd9074fd26c5fe7288c719c907c5c03a615442f9e7e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/hypotf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aea5ebf39a0dd8ad3d905d54fb59847381f79823f5f1e8ff52b16292fcc47f7d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/hypotl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a6a4b8ee90aec01a225f4a135f506faa96ae4a50c2b16ef8d7a7f2216903abcb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/__invtrigl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/acos.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "87c4372bb01d271ecf3dd9055dd2f3e9697b0a50efb14761c68f474feae9dbdd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/acosf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e385004e5fb6700a2978287f52ef7606390c02ffffe712f81fb74c4daaf30d2d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/acosl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0cca7bb4e63a468b6605d74528d352dc3e0f521c2fbeabac206a754aa68acd19",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/asin.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "209910f217e7bcff3eab817c881bacc173d7c590d8f1d5a4d52c7c619e556679",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/asinf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bff68d71d277d451b4ced4d4edac49e932974fe9ccf33448d03af50611deac18",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/asinl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "97773e782d302d885e40e5cef4a359ed0cab0185cc139d44c275a142fadba0c7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/atan.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "74264a0941ab910690758e24153e74252098990a9d9af6fe0574b44f4e26b599",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/atan2.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bea8e5131aa51584b74e651681ebb644ce95888ffe5bc3e82c843b76ab5dca00",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/atan2f.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "046c85a9cf68ff6aabc7f08c91986a96bb4ec6c414399cf46f35b398e719898e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/atan2l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6a68a47032aeaddbc123aff86483d8f589bf446d28b024921711c8213e98fdcf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/atanf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e474bddfb0d1e22ad6ec6fbe00647b339f799df4201be4e5cfefadbc9aece539",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/atanl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4e27a9613407aabdd1f916d0593cf7f35c7135439adafc6e18ecf638d2ac18c8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/ceil.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d81a1ffed73f93239cbe397ba5bc360db85c55c5dd14dcd675a85e8877a009e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/ceilf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d81a1ffed73f93239cbe397ba5bc360db85c55c5dd14dcd675a85e8877a009e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/ceill.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d81a1ffed73f93239cbe397ba5bc360db85c55c5dd14dcd675a85e8877a009e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/exp2l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f9400e4b6a6ef6fada28a905a72f91b11dbd900c420063e0ea8e00b9b4c9164b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/exp_ld.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "25787fa7620d866768df9eb1eedef06cd706a11609fbe3ac602a28a8f1208275",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/expl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "18731ddc8f5743e5137f4d600beb8f55314226067fe192c5a2ca72bce77b3f53",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/expm1l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f9400e4b6a6ef6fada28a905a72f91b11dbd900c420063e0ea8e00b9b4c9164b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/fabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "13390d4b6bd787d8a36b9a995e2f208ee413ae66dfe3120eeb0295d28c1e7201",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/fabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "999259fc577d6f2ebf6889ab02c1eafc921da5adf0b9aa6fa795905d75e9e537",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/fabsl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e7952c531008b7a4f26b68eb51557a89f3d107ec1aba88e3e328915ad507745",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/floor.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7f649bcaa80756a8c271d9f380ce0e209a8036b1054a655fdb6b356931c43317",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/floorf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d81a1ffed73f93239cbe397ba5bc360db85c55c5dd14dcd675a85e8877a009e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/floorl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d81a1ffed73f93239cbe397ba5bc360db85c55c5dd14dcd675a85e8877a009e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/fmod.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f1ab2be2ccb9f25914def9b0083ed6f210f4e664a60ff368e3aba0d622f93ffe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/fmodf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6ad532e2b64b01b04f3f7c29f295a4656c42d043627bea83fe7882b2c2336ccf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/fmodl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8e833e85a537369f5bfd718052bd3b37fed1fb7c74cba05e21b51a3893ae8b9d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/hypot.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bd007ea8e1c691166d7a18f1022183d4e61fac8d0d3e0866d05d06e04efe03e4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/hypotf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ae2138bf60b4257bb82f57dd59e48a9404eac37a8f19b8280c405430d6181b8b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/ldexp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9364f9eb3bc57d3775cf902f2d59586feafda05e11b17b663648bbe6397fff93",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/ldexpf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "391cc41c42cf755c5858b1dda419f5c3dd885ed1dc61b95c0489e887f17138d0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/ldexpl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a5a1f32c630102fe899be39c83ca1e249d1f504491bb771cbba5155b7e3fa036",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/llrint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5409c6f1869b736ea3b753b368909291f3a33501c599d3a80c3aeb9da7465aa4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/llrintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "05a438e0aca8170c67b53bca5d3cdd4038df56162adc10433713b5404111cd80",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/llrintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab5e428a84aa3a5076faaf8737222113e6eff2abea41ff965bdeb83d8d7cbdd2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/log.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c9b6ea8d27e2cd1334fbc110c245b0439797978d126e43171a1307f093a0d2be",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/log10.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bcfc9f537bbb6724369b1f3de34d92fc3b5aaa60f03f5d37a8933947ed27c606",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/log10f.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d3a6a6b5d74cab949379d8a7fe6744de91d0c93abe71255202bae97bf7455171",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/log10l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8e9809d47d57702a56147919ecafa9da5876508afbc1e32d3ffcfa3932970e50",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/log1p.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3e0327f7cd824c2d70b4fee0aed174108c9bd1aea4ee2abd61ef9f118b51adc1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/log1pf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9735d19f00e25be6082942996caea69012327013d7dd9c63047b068840703634",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/log1pl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "81311138ff80dc19f1198a8084dcf7e192e2a8fc69e0178fa610a1aaf4878b29",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/log2.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "de96551ecd6d2f4cf77100eb0e90eab4a09aef6e969b2e22a13152934090c803",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/log2f.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b835a5bb40ee4f4b1c3fa64142ea26df2257a16e6ac798d457ff82c902a7d86f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/log2l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3d8e2dea0c9def4c441ec923e2bb1d7746a5ae60c14876eb72d214ce4282eaa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/logf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "970858efaa8057c0b953ecf66d4c5d6e29fbc8e5d10bb2042780631809e46aff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/logl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "56f88543416da1a3481efed987470e6a3ffb316f2cce3e172a2af919ebc25273",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/lrint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "89f7ef57ae6cf5adf3d476acc89a596abfd6ea0b17f816854e38862d6afd839b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/lrintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5c30364a077477cfa4b8e99c42133fb0ec4317e4a91db80398e21ba1776b2988",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/lrintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d6843e8307cc80445c156365d7d59cd488ad3bb0db3ddef224d27f4b50761e6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/remainder.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ff13bb1a56693660ffc9a23c8619938ec05a822953cfc21a128d5c9479562885",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/remainderf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "efed4887d21c2c8d531743619f145c11594a323525a2b75c2c9348940184bb95",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/remainderl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e83d52815283e76420618c55c9011988a0da23187ee9be1a67f4776786351a8c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/remquo.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3af760cd428ecb6c5483f00bc8d7a1d7477edba41e1b5d716c2b61a7c9542a2d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/remquof.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "23bb59fef6ccfb081d8b9c27748e9051a118aafc2687777888006e5af5388e66",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/remquol.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "23bb59fef6ccfb081d8b9c27748e9051a118aafc2687777888006e5af5388e66",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/rint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2c2dfbf235e0b0d72af4d25908142ff80b8017d096dbab43144751f0c5426e58",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/rintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "620ebe93453825d222f0ad80e452b868f9d1cbf8a89d9155a463ff9f0764ff73",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/rintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "17a0b056f800f22dd9b66c841f3af4a2002d72bfb77bb5fd3d723eef4b813713",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/scalbln.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9364f9eb3bc57d3775cf902f2d59586feafda05e11b17b663648bbe6397fff93",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/scalblnf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "391cc41c42cf755c5858b1dda419f5c3dd885ed1dc61b95c0489e887f17138d0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/scalblnl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a5a1f32c630102fe899be39c83ca1e249d1f504491bb771cbba5155b7e3fa036",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/scalbn.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "798243c2b77e30d6c7009e97fa8b8c8f1a43328be5b949951965457064789262",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/scalbnf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b16b0196f68ced6f8e27316842ea4f3d20be97dfed21080c7d4f40fbd35fb80d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/scalbnl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e17388778d38f6e22da95bd7e842f36f53813ee5dcbb86898704124c1902e745",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/sqrt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f7efe7567feb6eda675502e6e403f7e14eb9d8f3dbbad0a54b7dd20600a9fd3b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/sqrtf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a5d5b5e96b8421ff5a1915399f57717c25a10890ee52886629765b0f6fe19da5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/sqrtl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "346dd2ad32d7a3f6635ffd1831cd535d9e4c671e4ba19c73f91e6610b45953e7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/trunc.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d81a1ffed73f93239cbe397ba5bc360db85c55c5dd14dcd675a85e8877a009e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/truncf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d81a1ffed73f93239cbe397ba5bc360db85c55c5dd14dcd675a85e8877a009e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/i386/truncl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d81a1ffed73f93239cbe397ba5bc360db85c55c5dd14dcd675a85e8877a009e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/ilogb.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c9875bc2118b90b16f2a8f3770a61dad59e2e5e076e744d4c054191ba00611be",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/ilogbf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d872a912229d178401482fc6b7cc7c3397a838b43d30f61bfdad8f8d03f63f4d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/ilogbl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1d2ac88f9b2316e6cf5e73878800c5b96c26de6813e8f528c4c60cceb98fa3ea",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/j0.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/j0.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "88fc190ff03d253791b9fab281caf82e5943e5d4251052c91cc29b14b39055bd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/j0f.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/j0f.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "d0721c1c30f12badb67820e33299a2db0d9cec0209f7993fddee2a40d8d296a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/j1.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/j1.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "73ec22fae7f2e3fccd2cc6ea777b296d0022a7c1d137035f1ef45cbf0c75ed4e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/j1f.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/j1f.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "1b16747ce913d4e65dec522710265bd004f923a7f33b5e88d7e4057b9c7b8d79",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/jn.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/jn.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "cd602fc99cea2f33d8b39462f9f0523c8bc3da646fa349de87e206eb3bb2aded",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/jnf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/jnf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "cab6c734e9a718a3e7c41b22e0e69893453befa805f2ebdafca3264d81dbcf71",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/ldexp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "702b608d3a5cf9c5d26c26ef2c528a3003555ee48ececec3b817c817d297bfe8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/ldexpf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4edbe502fab04f8dc618550f4418a636606842deefdbb997103e3d8a39d03094",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/ldexpl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8a4a5d7a93efa6f46c4ad7c0e56102a972bdc9acf21038f26219978cc2fd22fc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/lgamma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b3ccf046dc3ca8457811b67d72623677f94a47f938681eba055131d3beb43636",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/lgamma_r.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/lgamma_r.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "df81910c12c2ba5e82295cea6bfc6f3863e367cc6043d1bf91be1fb9597b2811",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/lgammaf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ee327f45901f9e596fe0e1038cbb260221a2ff2bfc0f2968dca85d5aa2b86d38",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/lgammaf_r.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/lgammaf_r.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "5aa1db729889e0705ef94b2cb4d7ab5fa6a615d28fd74b7bdf7579a22f6e7ed4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/lgammal.c": {
      "license": "SunPro AND ISC",
      "evidence": "reviewed license grant in src/math/lgammal.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "852284cc7fb67db860bcf39a3a33c74481ef28ffa7818a16de82d7e2d534c312",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/llrint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "16839c5a71ccb7f030d4d4663a1a75f5ca28ae307d85d1955e31f916cdd121f4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/llrintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3085e54d25c37171a029fcb0cab475891dfd19bd44bdf51cb4efaa9607276cc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/llrintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "05224713c222af3a5ad8d9f86db2ede48a5c2c681f592bdc4b94bfdfacd6aae1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/llround.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5389849134e22dce7f210ba4c7508b48a651c6ed05a63bd9e38dacdb51712b3c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/llroundf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1d15d1aab1706d818b026f5530769a123f725e71977ab827e8647b13613d2f10",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/llroundl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aea21f5a0517c9ff2a1dc6a595f05f55366d8d206518960575912ed37c11b46e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "a0694d8587a0d145d0f8ae87cbffba014d7988bc2ebcbfad94cea73b394c9ecc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log10.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/log10.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "ef9b4b1f0918cf1fcb797f9fa4d4ffe177bfa27f668d74a41d613bfbcd83850a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log10f.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/log10f.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "b8de5c0f14be2c622eca1cb33e80e5b131576c7c229aeffb8ea9f1d61555f6b9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log10l.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/math/log10l.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "d23e3d61fe4111628efdef794ae7cd614e3443a81f70742e29070f99fdd078c4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log1p.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/log1p.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "c76bbf714cd456a9f0de6e2c94853c27e7865581a2edfdef6d1f861739bbcb46",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log1pf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/log1pf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "6c01aff9fcee1dcaca4d4581f17357e0f069643321c00288c672adc3521d0cc8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log1pl.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/math/log1pl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "3846b55cbd55e3d3f90d7484216663030ec98c4c353e644ce3c4e3122080e4c4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log2.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "281e4fc0f737419e245019d8bc8a8ca53032c2d88c31d08561e9e59dcb4b4640",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log2_data.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "5a62bb213f19dc1364cddb612e3d13831e382f5ae6f7fafd7064362f53478dfb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log2_data.h": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "b56e1a56f73a8700caa9787cd399fecf7f96038af56c2a590aeb6f0f8662ea8e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log2f.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "f2393ef18e78e6dc540e7349dbfea000018246d64fca3eefe73f11a286403352",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log2f_data.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "9261d7fdef29db26bd75310f029823593639ecf7c1cc089a6014623d49d21abe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log2f_data.h": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "cb65ee48f557b19c8a6366a05f16ffba38aa46b00c4c136faf2dea8f53675a9b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log2l.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/math/log2l.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "c3294ef6fcf96c061c4511fb3f6cd2886b2f513938deadcfb16fc19fb2a9ff03",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log_data.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "e96bcd99d88fc57e0f3686299014f4b949a6212603ce237f39e16cedc155617a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/log_data.h": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "a8dced6f0821f30cad040ba326b03e419fbe0a750ed8f3b0d7145992bee4bccc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/logb.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "46f89d69993da5a4b329d8958fbf1c93427b85cca53e45b4d4aa9a91bcc043b1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/logbf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7490638a90bc5f6b916f073bc52a7ce29cbcb194f7b38935f207de2336efea9d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/logbl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "15c2cbb4072eb339039fbdbd8bf17375007d311a28a40f9e7e69e93f1a9bf324",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/logf.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "eecf8e5dd0afd5f64f938ccae07c85b0a8e82919f5d4269936a3b8493fb64e47",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/logf_data.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "60b08342fcef877b393a76fc36d92c576d6340ce153459aad03aad3d4716f9b5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/logf_data.h": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "80176d1f045f162e917ca5c2879994ab0ed9e27b479086d752e5793c91135adf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/logl.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/math/logl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "e1612b2bb9a010c1914beb93fa242981f69f323392bd9816415cafaaec0d94b0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/lrint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef099c61a442a79c5e7afc11ddc6915e31022a1b8c1c44d74dd03184f068d02b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/lrintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d6673476094b190bd80f92bf89d3c6254beaf1c33fc7f7245059bcdcd7f4c6c9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/lrintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f200d3d4a04d1461adfef5d8212a07940a5611509c4b424bcf7369540c4809f8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/lround.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "72b8f2b833b8d4bc5ba24c7321b18b4307c0d333555646c8d6af637631efb2e8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/lroundf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "585d7cc9e92ddd8f622e687ccbfd1865757981620e25391e0a181c1ad8a2f0d9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/lroundl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0807bd458c378f5e25e1792613140015faec3f3eb97961f09fe604f401b80ce4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/m68k/sqrtl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "31bec8fb18448476d479bfcdb6e893c282b1483e57dc3ece9d7aadafd941e4b2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/mips/fabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8694208aeeee5d6f4bb775ad60419b79dee23c2e8bbededaf01f5f1ef1053079",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/mips/fabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9cc6a66e5e25af688b464e5e1b77d8b84d584d809948b7ad6c377c1a3f69e7c7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/mips/sqrt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e6db736a67ce6460172008db5a69781349636fe2d05f1f1af45399af3a2f00f8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/mips/sqrtf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eae89214b53d39c3d35737f297108fc8c000a0fcbd38fcd39e94852c3dc3f781",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/modf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9681ec8b49299a6fc2b2592241232535a1bc8e785f149efadfbb7637d006ca00",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/modff.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a22d1b522e59fc08400cf79523fd631891bc67ff60099df7b651887811e05112",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/modfl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7071f715cab5797d2ae6085292f03b82ab53a3af25367966a2f0bf103a07956e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nan.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ec3049b4d2befe26b8c8b2238412db18419080a0aeae8189ac1250828cd5aba1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "499eb8f829d9b61cdefc2f257c450d7a01da807b006d4f2a7bef8038521315f0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nanl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "df925bb856129f442c4b72a59dfbe06939790b67a3304955e924c43a3558c5a6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nearbyint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0d0e0f810ad45a94feda189045f73ecc9097c20a56165ab56d3e40459c13f8ef",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nearbyintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "07b89a812cbd246f9b08d6ac0545cd7c54284cf051583e60cc4b88212c049001",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nearbyintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "77051e3f302b7917133f8ca8ab4320eab9c22c9052872b6c11ad962dbce2d987",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nextafter.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3ad4982e7e7b77ab6c23c3199fad3f2baa878f709424d598e2aa7a968eb31a1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nextafterf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d4ef2208316c8d18a2c076d899fa798376be2d7a159569c50222c99f5bca6fef",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nextafterl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "909b5a2688783331317349a8831bd58feeaf6d5b12dc6e944bbafb79f8d9d553",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nexttoward.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ad4a0c12aae4a1d1c52abb2c38bdc025228883844706a606f4f763f24be12382",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nexttowardf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5041be5f1cfd74da514cda3b1165390c62a5fe25892032eccdcdf04f07cec9a0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/nexttowardl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "316ad764c0cefa6c37f57a62a4b7418fe95a0064e4273664e3afc3b2c0655058",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/pow.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "b06f0a08d74fcff8cced7afa2c0e47e301e3e8a19c0de5becdec28cd7b014027",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/pow_data.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "2052ec913f9b4a2170a98a6fcbcd7694f5dec220036b00c36106a2b4b65a4c55",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/pow_data.h": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "5014345a7958adcf6ff835b5e96afa99dd5a98c40dfe968442288e002b8e01a3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc/fabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0c0d8038542060257b29e164f072a87f5238eae2e7480bf01675e35e4afbaa42",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc/fabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "662646ec1dc2b1410c7d74f167748ccba843359faadf624c7351931f29d67936",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc/fma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "494d11cdd130a1b25987154a6f7166d5fbad027f4d389957788c8bc5241bba01",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc/fmaf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3f6fc2bbb17fd565427ae56dccc60f07d3597e5e079da99029be4cba7890f416",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc/sqrt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9090522c9b83a9628da9785014930c80737f2c7410213fd9ebc0b951aab90fcd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc/sqrtf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bfecb8cb0265aacf64668293a39aefd39cce838adbd02be61535de1445f20c8d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/ceil.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "256a064a3778f908bdc77dac15b942b96e3fc80beff446b7a0a3d76a4dc52769",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/ceilf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9d3d056129317447c71691a7098c30fa08bc110fae64db2d0bb3b95b3e6fa2cc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/fabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8349bd0dcc048dc9b5454bc5675557254d61d74d1fbfde55cc5da24e8f174a99",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/fabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e8eb50845baa074a46e5ca08629d6044a3f594e7390d342c2f1dd1080255675f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/floor.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3a0ce38dc6c2013326103dd4c9bb6db27c1e2397b61fb121623f20ceac7366e4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/floorf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4ffac124e2acdb97e962f16b6801b44ea52a4a3dee3b1e51dcb4fedad192c36a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/fma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "996c0f815b81c17dfa06fae49b976890e07f42286cb152ef39e96367128f5b7b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/fmaf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f0874d89760f5f413e8ec8026a57e5ff03927ed0c027919119e0de367e966023",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/fmax.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "157a823f37feff7f6431826ed2f4c9666059bf29dc5ca197a2a321c0f68d1716",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/fmaxf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "28bfc25f9b3ff91dc28ad2e5a9faa20f5c2019dd78ece27cdf38465c8d76696f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/fmin.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a7f826dcd96c904a20761d9f989f18a298a7fc374420bfd70d5c43ab353b1cc9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/fminf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "90c6036722ca7383f776a76b7523ac87d4af616c6107addc52a013b43158e373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/lrint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "702a6f5c5b2210a0fcca12c4aef3b22cdd4150b2d8305d9ce37ec38f0bfd186f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/lrintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d0320ea75b59cba2098b90e58f6b12d80310f8082d082b6fad67ef61779d52ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/lround.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "da89bb8fdb43055b5035c8930b9b2ffbf068d820e3fe6910e93ae7ad3cbdb327",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/lroundf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5261d2e0793cfbc3c69f49999d5780f07d3dddc4d263b6f6016d41c479c74786",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/round.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0c37edb451a9fb39d7f45db82805aea9c244394f4cc71a4ebbf9c9b349f7c737",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/roundf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4887c8ff3a1d899e4942e37e2188ae97d96f262192bcae64bb7cbdd3aad6abb1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/sqrt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "37439d247e47b620785576bf0bf88aff036737147d7a3598db8a360438cdc29c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/sqrtf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e77e170b85ff7ad0bf76d75f7859db2ddd0a416eb7c4dd7adf2ba5c3bbf91ef8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/trunc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3154e6e5ba9955c5ddf2e05c89b491afb51a60af164b259acd2fe349097f8fed",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powerpc64/truncf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1226920ec984d351b64975d959ee0c42e7a803e1e54ca581f5c513999ba059e9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powf.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "74069b3a380cf954361e0243b38de2094ae680e2ecfb3e50af61ab576f13babf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powf_data.c": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "136f491b0f904842b926784134d0adba7a9103d2ce8a226276dd6e9260457398",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powf_data.h": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "5d632276e5f21cdcd47f35c53cf792640ad347aabce1e1bd5774fad5371fc8d8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/powl.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/math/powl.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "be5f736310432efadcab58189a207f79f790d35a5ad11df778711ea5570f5bba",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/remainder.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1996546b761c35236155ef3c4740ce6c108e83e26c2e610f46e0b78e689a12cb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/remainderf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c9706aa3f83efbf2fe4f00c688ec1cadbedcfb99ad538b97cddf4e74c8249756",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/remainderl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f742d447e5d1cd513297c774d096bcf96d0d70dec0f6fbe1eac9315b5b2a61a5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/remquo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7ccf8f5c1376de85a8741dcbdcd9feb69fe8268ddd49aebc796036f80a9eaee9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/remquof.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f40401d2bc1732932375a64590a6844229d566c1a6907a6aa6480a455284fcf9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/remquol.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ce2ab067c4780ef11482b40c6e93d0ce27b5c5df4fdb117716243b533ee1a829",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/rint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6f393f377e693f6887c0f6495eba476abc45d2f4127fc93366fc02f1f49e2fef",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/rintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9adef215d38823468cd77d7d5a9b305041d7020196ce65caba35f05ba2dd6f34",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/rintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e2d0341001eebb03e73a79fd7bd53576efd4011548c334c039712435a548d6aa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/copysign.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "00f305c6b1fe07fd04b72810a6dfa820b3648ed37f3d81a6a491c927939ccd1a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/copysignf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0ebf08ab7e7c9bca389e54402c5fb851575824f002a3265b4a5d439e02058847",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/fabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9933a6fb884a131e5d1355591c8a20ef7483a25a4d57174581624f9c68faf0d5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/fabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4859cfaa87e541bd62262b5d6ba1b621afc63712dc91048053e14d5f98e0524d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/fma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a7713e8d54e62834bcb9169a017fc5de285b11e36de63ad4c2d1834225be5222",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/fmaf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c581166babf8ac2cd79ba38a16968ff3ff60cf3305bf74d720d3a07a94959a06",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/fmax.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3e0ef871dc5c20553573e1619f2c5a84537fb1588f6138f15f3e44e07e5a3a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/fmaxf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f9b05da0b8f923f7cd032c7adb5dc5df4624c05594ee370fe3be644c6d309bd8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/fmin.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d4ccc56773f3bd203c6f8a53c41bb75187bc58d20fb7d9d72aa7a02feea71b3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/fminf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8e6a8c4ae8de6eb4c1c3776e88ccf43f7c1c7228699da835056466b19278525e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/sqrt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "748190a18bce4dfc532c3f1f462183b5afbcd77cdc9af02165bd7b0d7d7ccdf7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv32/sqrtf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "416c612ad1fac0d72702b4264c8030ac163ddfa247c45c31b0c741afef2c27a2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/copysign.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "00f305c6b1fe07fd04b72810a6dfa820b3648ed37f3d81a6a491c927939ccd1a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/copysignf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0ebf08ab7e7c9bca389e54402c5fb851575824f002a3265b4a5d439e02058847",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/fabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9933a6fb884a131e5d1355591c8a20ef7483a25a4d57174581624f9c68faf0d5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/fabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4859cfaa87e541bd62262b5d6ba1b621afc63712dc91048053e14d5f98e0524d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/fma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a7713e8d54e62834bcb9169a017fc5de285b11e36de63ad4c2d1834225be5222",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/fmaf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c581166babf8ac2cd79ba38a16968ff3ff60cf3305bf74d720d3a07a94959a06",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/fmax.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3e0ef871dc5c20553573e1619f2c5a84537fb1588f6138f15f3e44e07e5a3a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/fmaxf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f9b05da0b8f923f7cd032c7adb5dc5df4624c05594ee370fe3be644c6d309bd8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/fmin.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d4ccc56773f3bd203c6f8a53c41bb75187bc58d20fb7d9d72aa7a02feea71b3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/fminf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8e6a8c4ae8de6eb4c1c3776e88ccf43f7c1c7228699da835056466b19278525e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/sqrt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "748190a18bce4dfc532c3f1f462183b5afbcd77cdc9af02165bd7b0d7d7ccdf7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/riscv64/sqrtf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "416c612ad1fac0d72702b4264c8030ac163ddfa247c45c31b0c741afef2c27a2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/round.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2349e599e99052603794087193725d28180b5d3466d43d6e6e1b254627bf37ae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/roundf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3f8cc14771a866a06184a3d9d654f63de9a077316a4905aae19884cc9b292d2e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/roundl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ce7ed66ff0df4f6254103bb56486ddc14f701e5582148f882ee071d15de96f5c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/ceil.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "031cf982ca2470f91b28f7e607c33cc8ddbd88b4199ac0802447ef801bb3bcb2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/ceilf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "73ee4f6a4999801210d9fae29bd76491573bf021aa97c9523e76f108b50d1ae6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/ceill.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "86fde832f06d77ff51643ddd85fe558638a4952d838f88f7b801c35b109518a1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/fabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ca6de21beda794adc5b66214bd36920175576a6405cf58f9b7132e2760ec2843",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/fabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "efecfa297080c908d2ea0ddeb8fb972e93560d261681843ea88bedcacb376f34",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/fabsl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c62201190d05e280c3f04d70f9c23a81e7cb363083435febfe0c77494c9c19e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/floor.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "43d99d010bca275a0ce05475888dd40c0a8a58fb81670c67c98f606ba931a648",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/floorf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c5f978475a10b6e4fca7ba04e27ee6d9debea125ecd413bd3eb7b51fef961d0f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/floorl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e2298ee244e9f106c4fed11cb3ac47fbd04a7d8eb8bfc0fa1cb7a2c482550a02",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/fma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a636da31e4cae68cf08096066c1156ad259ab6d6fc16cc4dbf9feb471e21183e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/fmaf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6e998ef9f81e890a7258608347653dad6834b8decd6ff0f8ad736565fc746823",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/nearbyint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "28dcd8815a962528de6767229f4d79f80f038bd20286c0a25a12898d46de8a6d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/nearbyintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b42c7c6bf8c632eaf498cd6093af13ad376427d6260e87fbda9c48f9af845c9a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/nearbyintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0ed4e8120fe35697f1917c384ed5fedaae23274dfd6a1dd9b43b518072bc9607",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/rint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb607207b2450ac713cfd35036db6d1c99407f36ce3091e8f7f090aecc4247ff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/rintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e2be2aaa24c71c7b20e027fe5077b4d90872137bd915a5a9eaafaa2466c59b05",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/rintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f732e7f5e8e4d9dfc46cd29ddb38444697c7e9c18040514fac98a185410529a1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/round.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a2c4a756963e8b3889c115f8708743407de6bf69503773d17861a8b16a6fc800",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/roundf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "52743098a605d7f8876f151ca4806a08e18fff355752bae6948e232181ddcdc2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/roundl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b4efebe65a1b108db4bebfb68091e02929d6cdc3a298655d733f2521168ef92b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/sqrt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "34c050aad349383d20ba45730d2625c2c91b8d5e86b241caa94cf6cfcd03b70a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/sqrtf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b53c1d50c4fc891fc14611f70d91535c96430be79d2e6c2a73b80c8622e72875",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/sqrtl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "352bdea98e592a4b1c2c7c762c01dc2bd6302cb76c12095c6dbaae94094a8401",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/trunc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "74677c3b94ee14b933b2fb3e770b18e644cf1bea032960747ec683950734ebdc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/truncf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cb6f050aa50c208b0d821f2ded8ff02fa049d893ec1e9a81361445da1e5910ab",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/s390x/truncl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f855d50661b565dcb4b146a0a393e1259c86b0421fe2b4db2930c548f70b8957",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/scalb.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/scalb.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "7f7eda8fd9d537105136d56661d70788f912b9584bb116dea185db340c78ada5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/scalbf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/scalbf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "b4a0485f7a11d994960c31947f0132c45afd47f599abbae4a9f2041f7f346a3f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/scalbln.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "89c39e17be41cb09e8b1e7de187573d571326200648127ab6bb3302f5c520589",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/scalblnf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9c57f71877e0a0ff1c502c4c16e1bbf9207c3f6d5587eeeb515fbc52a30d0d5c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/scalblnl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1fd0d4ee300e414ac999876cc90c073549bd6ea2d5541c75616e2c9a3a69160c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/scalbn.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a2e766283ed30c2b30c71e01dbdabef58faf92cc9aa84a01c1ce1069b6625696",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/scalbnf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3fb36f1cf8d9c118bfe85b462e6e0c034543835e5ffee4661f5ab8de997813e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/scalbnl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f4da2cc8aa06122ce93867a80516abf3f4002abb9fdaf2da826c2c1986759345",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/signgam.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d07db3ba0c94c807cb5651b170f6931cefc2e1fcedbf5dccbbdf55fe9eae0059",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/significand.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1505264cd11def2cc069f9d0da88c1498f273fe6c451ffbca25dbeea584ea787",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/significandf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f4c6f2d5b6cdb4fd8718f703d518afcede1ca511bedbd5c8ce4d70c103bd9d66",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sin.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/sin.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "24e53a9d85f196f66919cc19247be5480bb607ef38844b1a24bc47c4fe4974ef",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sincos.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/sincos.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "2b88cfba380b8d5aa8f8f6b9f055aee91fe112de9f967a4484807afcb5405d9d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sincosf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/sincosf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "0196bf2ccfa370be120b917f2379bb533950ea50818d329aeee076081690c95d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sincosl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b3ca83d96032345e03afc67592ea503fd8de691b760d6786b7f55f30c87903d4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sinf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/sinf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "2583af55446f07da3225186c368a7aae5a0a0a0edab268967f4122b92e222b87",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sinh.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab082814c4b1bbad8ea7dcfde1e36167cd72be5ef0e8b3ef3def0e052dd74261",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sinhf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2c52f2c26163f8b7a0048465343510a5856d9c8cc954931722e121040fe81024",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sinhl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b831736fbbd0c4669c1b11c66ecfcca2f9857fdf464455aebecf87819bd8aa9e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sinl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef6c9704017e2af353a27fd1e57db1864704fb9f9e92badc2753c1c2961b2424",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sqrt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "688908f94c3edf7a439cb64094034a596a1fbff08445b9158a22874cb52ead4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sqrt_data.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "590aaadff964dcfc36ef9e5302423a779cda4f1608e15dbeee8e43e6e5f1c6fe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sqrt_data.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5fa47a8b8c1afbee4dcd10f71d2f6c433a24f9aa5ce7a90924cd1db236cbc03c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sqrtf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bd7c19c2c4efdbd1259f04a919c88f7119d9402cdd41584c7b0f854acb203b42",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/sqrtl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "55d20e817e8b685f0f18618dd30390842c3a074b249b0b6da3f4edabd3d15f3d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/tan.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/tan.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "422d411bac962a1077ae394d14e54313012a6faa3476c20b2a66d3fb3f7a923f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/tanf.c": {
      "license": "SunPro",
      "evidence": "reviewed license grant in src/math/tanf.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "38b39aaf03d33341e606b67b3743ee5fa436b7e8338af155994d4b794b366003",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/tanh.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7e290e86729cba6ccc8eb1f7db2452736daf1a2a8ce01b210db5787fee5cb762",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/tanhf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4787b2f6be28bb2ae9721d510b12d2b9aebf96a594f26f25a3dc267f029800df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/tanhl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "459c4edb87e20d9d3abfdd5c9f1806cfa8fcf19f4e95759bca64da4969290355",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/tanl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aa2fa3676c4a8754982e5da9308aa9f14dfc268ef9f709e7ef7792d523d2c3a0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/tgamma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5dc226d9456bdd35754d7295f373d545e835f1509c1de7262ab0335da732b562",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/tgammaf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b827e09c7e2387a6d95fe91fe1c74fc01e709524a676aa25a8f3bd8ec364beae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/tgammal.c": {
      "license": "ISC",
      "evidence": "reviewed license grant in src/math/tgammal.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "b9f00584454232f6d4c6cf76b8198221a4cc047c92fa749e5f41476c9b54579f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/trunc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2f2941542db65a5c3a8a6fa952b978a5ff757f8b14ffdaef8ad28e0cafead644",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/truncf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dd67c4d71894da6c93bc41ec6a141de45124d3d3f4d012bc95aac4fc792abccb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/truncl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e58a1a25cb4a1446bf087f681fd191cbf2ed6a69297b099e2a5d99691966ac80",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/__invtrigl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/acosl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "63db066ac7407adc071b079d747a5db8c92a51bdb874125af26b3eb1b125dba2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/asinl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f80ce3969b28a03b6ea3a065c0da9b5deef71f6298506da425ae92eab627b7c8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/atan2l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3dcb55b66761fb8b683d2e84dd61843940e02d16fa431b45fa090389f4ef2f19",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/atanl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cf981bff312327114d23e58632ab521bf49454053a63612e83ec751b67f2cb9a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/ceill.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "68788d3d8e61c93ffb89ccecf8a462c30ac3de27cf1319037105a30a8ab96f61",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/exp2l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "93e3f3b3572b9328249e6873f0a617306404cbc1fdfe07e3fbdafa0f2231a5c6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/expl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2daafd658072dd96d00057e0eb34b8127bc48d5a43d681debfcd1a6545c5b33d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/expm1l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a463efa053072a40be7b7f7b1c8111f6162c24c1e03699889e227783fd688f42",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/fabs.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4aa1e0714c3660d4c1707242148663b50662c9e9769c6b2c205ae34903439ecf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/fabsf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2f472faff581fc0055d18d6b7e427ce4424d2ca4236dc20cc564d8295fe240fa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/fabsl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6df2fc32e75b9490000e746c6406923f5f6d276df38c8f0b40e68ea3b8fc932c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/floorl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9216f10356a05c486a3a6daba497da401c71bd29f69364cf4cb0676fc6410ac1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/fma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "29f3f32709ce63bea229cc49e0823b8cb0deb63a222eb18710bde9595f9fa70f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/fmaf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c4c24f41adad86c3ebce57d63c30df8fa5efd2cddf5eaee90f6baf7a4039f7dd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/fmodl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0a76f69dedf28f9cdd66c0712f07aa9d164426c2d0665914058cd71c7e0af2df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/llrint.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cbdeee9b3f5f17aa478f8ff231a760fb567e37ea79b12e23a5a963e801374eff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/llrintf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "75d2d7a58bf05b80a3302e21f124fbc9bb4b3fa23c3dbe1ba37bcbfcc5028cc9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/llrintl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a301b9426da2371683d0faf51cecf3400c22c2168b1dd9d5d23a6ce1239ed5d8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/log10l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "49fd73a0b44a7f0d794d701177780733aaf4b788d51b83afc40295cd18e59d23",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/log1pl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aa3fa3d49f184a930281cdc3e8b9d35982383b3a78a15cf044b7728c1f1027c9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/log2l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bacbd1284e52e9a66284ab7271599966b7fb738a5bbd7712d67c04408199ed39",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/logl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d16bbf7bc6b84cdd18d1ea7dc3409da414701d18eb36024989bb3ff467b2c00e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/lrint.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ed60d1af9305a8f8c28fdb5bf929370dac7e63cd843c647e722f847c1df6a0cc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/lrintf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b2cdd49e7122a4c6ecdede6591f29527839791f49a87d8c5e2f8eac2e3b57074",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/lrintl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d75579caa7bf039c80bc50c8af2cdc9cfc1265c97c73c7cbc7b32514e977cc80",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/remainderl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "49803432c3cf7d600b13dead28a1af7cb0f8a0ec5873a5b9d010a0a90bfbe42f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/rintl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d325da248d3e74bcc28696e985bdce6796e2760c382e0ce22acb08440943d7eb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/sqrt.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f65dff7e35c244c4f22e5e3cfb796bd178e4c0d046dfdb2e78b550c8fbfdc158",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/sqrtf.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "12aff65bfde2307553e72fe25ec5c5ef702fd6abd8fb07079f622278cd62bed6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/sqrtl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a6a31f222cd033d72edd49cd25eb8e989f2ae1d1efa870d37c980fb5f88f158c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x32/truncl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "68788d3d8e61c93ffb89ccecf8a462c30ac3de27cf1319037105a30a8ab96f61",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/__invtrigl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/acosl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5939312883874af957eeca12cf93b086e443db0cbc888d5b0e480d572a66dbc7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/asinl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d38d56281dde6ebfb5c3585b9919cc27b002b355d9255b6981e7e8c71b7ede15",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/atan2l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d369429a0a11e07072b6048b099da0511755e272a8af4f24dc08df2b544fc2e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/atanl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8298348eec828247421885f5be9fabd0b558316e006b9555ba354b730932a02c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/ceill.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "68788d3d8e61c93ffb89ccecf8a462c30ac3de27cf1319037105a30a8ab96f61",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/exp2l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b658ccf6a0d61442d13bbf687a28c84a9f724790864ba3c6b670d9870d420e07",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/expl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0ef3d9ddf89a06262bf61026e4788e7849c3ae339cbb42738b854d7b22997c4c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/expm1l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a463efa053072a40be7b7f7b1c8111f6162c24c1e03699889e227783fd688f42",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/fabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "22405ae75afb4313452dbb7ba2a83e58ebb1e8de820b1a0e8b3e6772fc7e7cad",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/fabsf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dfcb0d221b645ad4c16fb78a5e5e4727ed14bd59aa647ba2984fbe7e76988dfd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/fabsl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e7952c531008b7a4f26b68eb51557a89f3d107ec1aba88e3e328915ad507745",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/floorl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7becffe9735d5a9f0098f4ad6350717dfce1397cc0dfa00c5df538a6bd2c1850",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/fma.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "29f3f32709ce63bea229cc49e0823b8cb0deb63a222eb18710bde9595f9fa70f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/fmaf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c4c24f41adad86c3ebce57d63c30df8fa5efd2cddf5eaee90f6baf7a4039f7dd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/fmodl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8e833e85a537369f5bfd718052bd3b37fed1fb7c74cba05e21b51a3893ae8b9d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/llrint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "34d9892bd659cbdf9db64d81842df51e98f0153a283d4fe9577f8c95ac113675",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/llrintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9d6ea3ce5bcd567ffebefa1299019ed9422802fcf6401fcb0a01ef2e7d521dab",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/llrintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ab5e428a84aa3a5076faaf8737222113e6eff2abea41ff965bdeb83d8d7cbdd2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/log10l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b60d92352b0511490545af1798aa09702eb37a159f9a7bce6da11c5099fd6a75",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/log1pl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "459a90c316cf83eb78767b83acddf62173b2a02c00744655c1c57bd7c39cda79",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/log2l.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d483c9197bbf46eb23126412d9154bf97834eff257528c651d92a46c903bbbae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/logl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "53530c16f9f2d05436fe89c5736e55234c770340541c6f5ddd1a0d243e5a8b9d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/lrint.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e5935a1ebc2995b148d380f10a00abec0c1134be03d12551210e1d25fc0fa95",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/lrintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "61b47983e70a4f7f8a0489080fbdf674e8fdcbdb71c968ec21d519792dd03621",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/lrintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5deb5d2bc7e7029852612b63eedca46325ba754d625c5c66ef696a4daeff5781",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/remainderl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e83d52815283e76420618c55c9011988a0da23187ee9be1a67f4776786351a8c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/remquol.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1698154f815eea19d250359ac799ec84057c71b6a08e20cb02ccc20fb5159f2d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/rintl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "17a0b056f800f22dd9b66c841f3af4a2002d72bfb77bb5fd3d723eef4b813713",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/sqrt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9f1c582b8190d858b69406f231dca9d441a987a5c5822ee0bd47e6d4089480b4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/sqrtf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b1384cb4a4aa0b1ddb9565c458f1dd87a605bd46f88d2e0f920be5517d8b57e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/sqrtl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "346dd2ad32d7a3f6635ffd1831cd535d9e4c671e4ba19c73f91e6610b45953e7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/math/x86_64/truncl.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "68788d3d8e61c93ffb89ccecf8a462c30ac3de27cf1319037105a30a8ab96f61",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/a64l.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4f9cbca307c727d42181f9daa4206cf45f54f5ed7f82b712b00ec14c3dff2bb3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/basename.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f9a432e472c2fd5b593723a378af0098281695eda02016b75379f3ad595f1c00",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/dirname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bf14eac9c43c98f9777c05208c34de8d77b363fb90fc7614b57eb8a8f299c573",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/ffs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0df3efa40501170e195e4fe4592ecae1658f9d981dbf80d262930e1db5fcd7d3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/ffsl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b77bcc0a766b2b9a8337121ed2720bbcfee51b30ba968f381e0e66da3df0c55c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/ffsll.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e98307be86613d043cf0d9992d79e22f496cab1811ff417cb1f6a6baeab3e165",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/fmtmsg.c": {
      "license": "LicenseRef-musl-public-domain",
      "evidence": "reviewed explicit public-domain dedication or fallback grant in src/misc/fmtmsg.c; full notice retained",
      "reviewed": true,
      "sha256": "27354c57b1827561585a73dbe9f2d7f97cd73563d4043cf2907912c8faaebb6e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/forkpty.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "70f77bb015cfde7dcf8bbe68062527dc1a904357d698577a30061676ab60fa17",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/get_current_dir_name.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2091ea255a8ce85605b5b1bfb75ea8826fa2095850b3575f19d0c0c79857b20e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/getauxval.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8602d75dfc06775f0597c8f4285278c76c36e6865018d7ce5fb908e1939e2604",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/getdomainname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2f629e42eeef4d0da814da8e38bb63c5abd8036d5567f23f86e950265d7f5247",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/getentropy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "43214a07a2561d82284489f2b030bf1d9578c6a1376cdc85a2f0159c8a6ea4f2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/gethostid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7636d6e06abccbbbbe715de8a643370b379a8a19559f7e37d824b64e94b539a2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/getopt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6b027d4054958f58e8b626b28f84562c3616cc40eb196960c4d11f624cd4f2e2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/getopt_long.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b72f7b3747ce7c902b8b86a955737afa0f8afa25ab0245a0323c68205da22212",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/getpriority.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c96b600a345b85a9ce0fefca064e358876c8a69f13be08fa27816fe2b393a9b3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/getresgid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d2575d945ee97d4aaf64cb235440d9f32d3220e4534746356de004cb0f9124f1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/getresuid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "00af69821f4682f1da793fd0e3ece25291b3ac170a19fbaebcdf46e755c994ac",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/getrlimit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "99e91e5ec0a39257e5e81236e6d526d4b8c87eac46fac08797c49bac001ccc88",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/getrusage.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c5edcb8482a44598d42e8f4366f0a971c2f012d5726595055084dd5b9b689d27",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/getsubopt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ea65614e3e6d325c768c243e152672e2c30461634dce75523adeb0fc1ee4869e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/initgroups.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "341ec58b8887dda4dcf26736905bc6d2c22f264e6fcc05a84d922fc1ae357ac3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/ioctl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "da7e3d443f3a3117faa22a50201a34e6fe21cda153b1770f2e0f2349603c5f88",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/issetugid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7c3ec91e0cef55856c53abbba53c1f3bdd452f32cd2151b09c68b9bd72695d99",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/lockf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "649ed6fa9fe6e17bc540e3a52da2a07284c801b5aba097368f7494496d13bb0f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/login_tty.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c1e89cfb7ae4f4a2740a87b7001d45b21825d9eb99b4af03db8278990fdac85a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/mntent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d6a40fe8879ba2711ba7eb11e84067f52f3f3047eca784e112e5a042f515acc9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/nftw.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0958e69995ed09a4f5045d6614e8b8b159aafb77974c5d7ea31192b5e874bc64",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/openpty.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "31d2740a5fb8e5239ad345a971f4b9dd12e041d89faee537d49e518bc650c4b2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/ptsname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8451840b16f9a51a9994d346b9dbb9f9b0d4c868a8ffb3b7a45d81e2df92a404",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/pty.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "096e58b64eaea78a5a4d4eca9e3dff2a21f5a15165d09847ff54134205010e0f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/realpath.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "722f14030bf9e172b87becff580cc8e31a4f5b2dc568beb64f7ac47edec6650e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/setdomainname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "89f2975ca74d1f757e4d2e4b09366c42f219b3ccfc42fe628779dee7df5a1180",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/setpriority.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "06728d9a7e2ca18de710743739bd784ccbd795f34ad77a5eb35956553958d703",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/setrlimit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c5b386562673ebc5530f3ef75572099246c311bde9adaa19f811f2712aee44d3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/syscall.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f886b08872fdd682257573c1808826553a76d7da57a9df0446a41082a4dcd970",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/syslog.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7d64573fb6a14034ed12db915f580d23f790b2e7ebddf17beb160a896b4c8a54",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/uname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e6847951267ce12c2a873fa5d8ee00d7fe54f5c76d67ae20bd4ec285fc7baf0b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/misc/wordexp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "018c97c999cb60966a0376b71f2c8c187179ef31cf5ddde47b959e8f440e08f8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/madvise.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e359f8dbb171e144e6241c26533225bf66113224f1d5e66f1972fb0d81be2ec",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/mincore.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "670bf685ea1f30b761068f0f13ff58640a0dc62fa06c2cd8bf54646c6a25fed2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/mlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "510b947b840e54874d576d81840e132ff11ad61a561dbafc95023c6b4bdaa85f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/mlockall.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "788de06f595452510117597f4901f14bbb98b18e0baad6cf897967c2cca0ec59",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/mmap.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f0acee38db856ed16a9dd647af69b8dce22cc950b38a1e65f16fa51c336ba37b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/mprotect.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6086bef900c10b86151f427c007329a6ca843dbd466f19fab432a13dfc4c1b58",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/mremap.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "efdc69408cbf46c000089e482ad31be1ac65a95b3ecebb4a891d425b5712ae23",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/msync.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ce22459466fcb37ab50c9e35dcf1598261c3272eb3b4fec5487ab45e866c4b9b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/munlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6fc6b46bef4d33bacc342057ae3b63cdf9ac9d6e48d720d896f3d22ebba16d1f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/munlockall.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ce70701d84af13aa5944a86d0192eab4a2cb666241500205f76d2151189865ea",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/munmap.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a5aaf66e9bd5444866791fa0175c85a7357719812495a67f20802a12a7880018",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/posix_madvise.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "79bcb11b3eb6d7b487d3ee8653bf6aadf08af90e09c9c854ea81898e36837a5b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mman/shm_open.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1d2f59b83bcecd69fb268d79d846b4280add30ce9f88120fffc3dd17ab983cc7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/mq_close.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0b489e518cefceff0b6335be2b3eaa1dbe0d58383fb48683b6ddb59491c19ba7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/mq_getattr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eb9324b14a27c157a82405a61ceb000d1e9c85ded89a38b545c804290c97e9a5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/mq_notify.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "da89e5c381dc11f551ecdc4f576ea6d6f21051cabca3c12d218a974046f48457",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/mq_open.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9ecaffed8953f0d7348aa6d46d35a63398835725d4daa85ed64b9be286493d20",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/mq_receive.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9f7d884e564a9c07ddb5a208d6e45c5fba69f742f26fc3ba89690c369f8340ce",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/mq_send.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a9cc175749964b5319665327cbfd646d414ba1361fc59ae6ec6971e978fdfea4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/mq_setattr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cd3c1a92bf08a189d252e7e58b32f678868b4f12d3358fc9bc1423b72ef8d5b1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/mq_timedreceive.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "59739dfde3894673007f087fb02b54dc3f0f0379f3e74cdbd67dc224b670a485",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/mq_timedsend.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b93ffe26a74a277f3ef9f5e5885c13de1fa924ff9ef5f121e88884ef1a015ea2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/mq_unlink.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2bffe8cf62c17271912726a709f05333188188faeabfdec9271e8ca126f488b8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/x32/mq_open.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3cbf5a1c71c751c7c27a71c6e3d77ea824c841a8170e2baf56dc9e1f43c80c3d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/mq/x32/mq_setattr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f3c192977177406f570ab435c45acd08b38f66728de44d0a7e17b0bb8158a8af",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/btowc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6596721b682c74b58e6f43538012dd38ad796cd70f986cdb488b368383085aba",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/c16rtomb.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c1a73855bf6b0450b09274b5de29e6b21ad39c1d817060bb13dfd58694b279e1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/c32rtomb.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "96fc1db9d6d2e211ffdcbd040271a6dad208771b2b90b8b5bfde58e4a0d1cf67",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/internal.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "925f6ac1d116631148076f868700689913ab6c2040b21be16d3abefa598514bd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/internal.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e5ba77a0870b47c515e610827fe4a62842ec9c7a8e04edd6ece3498495e22a83",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/mblen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "949137534e0e6c08b03083cd9f1fd22c926a47d2c0691dafd599a77bf8230b14",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/mbrlen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7bd9496322fce43a66a63c9656bbf51b302f074f3c51ca3f40bd7e62762ef489",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/mbrtoc16.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6a4851fa5eba90ca8780856c457a23c1051a360dbd29c551ad443da2389df413",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/mbrtoc32.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "884719a721f71f0d425f62ad694658561801bd0b1bff443b93a471ff3d18f0ab",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/mbrtowc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5e54562b56d55cee9ffafd42bc37bee9428610f657e001c0905153ed698fe43d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/mbsinit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "efa33b1b2d0ce4b2eaaa8dfbcde901e745f6e047d744a401dfc4be01be1f09ec",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/mbsnrtowcs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "91f9cf9b29581c478c592b60342b5c810def80f6a6866f938714ab0f8d1fa817",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/mbsrtowcs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "008523694e6cb2a8d7c43830e8c466cab4d252e397eecd202302e3c8db275767",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/mbstowcs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "05ab18ff92e32721a1c7dadc6b4d07f389501762069d9022a6361b68336e9a38",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/mbtowc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ae0d9e5879735862a5c2cf65c32af8e6c4a4bb695bfcd269fef1cd3ab0be2656",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/wcrtomb.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a8f5bfa624c88f1e3214bcd46d909fb9c5b172ac9b634fb32a101161ab680693",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/wcsnrtombs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "692b0daf62c9db77c6b67a35f10481be16841df458e7041df643e94a154f5796",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/wcsrtombs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "640d00915f6896ca4352ec82f2e1b182cda5a675f3ffb074483ccdf8c1c94db5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/wcstombs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7a7b2a54d1545ac30e84af7527cc57f35619d35a3433b758380e067a2a5c0b92",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/wctob.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9a78877b06efdaec3f031a9e6f40ce89f7919a86c40a71ec09cf1cf20ae39aeb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/multibyte/wctomb.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "046e38f206c7203d0b1295dcdcd3080e3b1c335ff2e1433f0626066a73e8befc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/accept.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2b49e81322abde38c7ac13b1235e46a610f6fab1912f33aa33cdea833a852fed",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/accept4.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "455c6d1d0f843da340de15a7ce24b0d9fbf0dff4e7de001f597c7c690fe7dc3e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/bind.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "957d135b9d9f22db1275aa0d88b913a26cb006bb7120cbfb28d8f0d2de864f28",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/connect.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "992e26a686ba0c72068aec62981e275d83455eec876e9e1b612db0bd93923a10",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/dn_comp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3e0cb70d9963eca64c39881ca8cf2b31bda56f524cca984c52495329f237965",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/dn_expand.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "65f33dceff184f13aa3f9a6d5617d1ef5c33ae144c8b0940c9a4265a51bac463",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/dn_skipname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "76080e686cf1ffb7a2247bcf3f85457bf51c9a31ad9a5673e9f5c128db477a1a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/dns_parse.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "96f686c4f906d1a69d660797c35d1f2e80089c417c15ed655b0401ec33c10c31",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/ent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9141212c2ea15e58dd5628c75e19cb4ccf120a8ad7223cf29285535d432b5210",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/ether.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "31d1549189d1b1aebd88565ff9e7683e6074c4d6960f4a78f261d8e2ef0d0384",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/freeaddrinfo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f64b3a80e86155b879a3aa3a053c1b015261b4dd86dab7592dd59d8b4ea9df03",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/gai_strerror.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e6fe5731763217684cb44a48f246f68d7c83590ae85cd8b7b1165c35a43963d0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/getaddrinfo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9f421f973abe33d86df031722c9411c8cd93d3984e2459dc2b69186cc2223bba",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/gethostbyaddr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "94565ab5c55cebb6cdbd30673289d7522e3c61838fd9c47d1aa25aa67fdecbb2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/gethostbyaddr_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ce66581caf6e8ed8e081491531cf39c0fb511baef7bfec5119e15e8df306f079",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/gethostbyname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8faa9a6c78dc807a3e5c86aba1e53489bee59a4409a9016fb21bcb7422d4e7cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/gethostbyname2.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "10e782b44712c014a696f33b28fe95ede340a964e652e41dbf90e6089396cb06",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/gethostbyname2_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b72d5fdb7839b5fc571217ba0fafadd3de0ab4e6707e29be829a8a086fe33977",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/gethostbyname_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "78734e65d81ed56b8f371ff9aa951d4e446fefc90bc673fbfcb8855be4bb69d1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/getifaddrs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e1a23cdaea22edc8a8c9dff1579caae09e0e6f551250e71bac1a348156e8b4b0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/getnameinfo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c9732e0c95b6e865878c8778ae317b8ca439cddb040adb7dc563b7091b11dc69",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/getpeername.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "db4f44a981b56897edf4e9e31b6c5f214ca8f33a87c14d0de3c0e282029741ae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/getservbyname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "be0eac6559c72195e05ae736c50c44c4c7ce7834bd15c3cc1d40485a48b34b89",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/getservbyname_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a8ca85d0815a18c5afc704a0168cd90573b0f6152b0713348ad2c20fe0ebbe1f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/getservbyport.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0faa4baba0b8273f1c6206a410b9b3707db52ffd21abd9802936bd43b38c12cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/getservbyport_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "22374d6cd75aaceda2bc8cdf3928932ea71a346cbe790ffe087063183454b6a9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/getsockname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1c4ad3381053331aa1b4c008208f328651f94fe0fa970ffa79d7d48e269ab84f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/getsockopt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "35cd59aefe6ebdf00e9a33b44d95e2b747796c1bea7d7d6ff689db8dce164b47",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/h_errno.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb97cb19fa3e8647b951640bb953e7aeb9c568c31f9c1876277013ae38d7862e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/herror.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "18913f28a9d5da6e6efff226dc0eae948f89272359588093486f09a8b03d556d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/hstrerror.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9c64154bd39c74e8bffc095474d22312be695ff825073540b45cf41e8c866355",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/htonl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9a86ae2f1b88f76831d02da672f686a349ff9cde2d62ad4c20774a8823e1f76f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/htons.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3fbbb56bad58de916d95dacf94ff875cdba2961a95d1aa99128820c351b3c530",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/if_freenameindex.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "98a9d3413f2b7312f0ab5170ad4ad982db03ccc6f2c5e3269ce76fd098793bf1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/if_indextoname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ff0e1d6117d63147f94d48e3b5ae58b4cc5d27734e6c47aa8874df98c9e644f5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/if_nameindex.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "def37c8439d2e5563e01f0840f6948046f9546797472fdc89fca9ea6d3e0e875",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/if_nametoindex.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2f8327f51124d255a506b8644a7dab8430a6f040b8b25619f2376d054f7f30f6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/in6addr_any.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "115cda902dca8c9717007dbf8559ffe3d23d2c3225823997208c8487bee6a621",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/in6addr_loopback.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5b956b3ae18f74c83c72e8f10e95e5cd707baddfc0c81a57997d671e8e533828",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/inet_addr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a2cd5075c6fbbc834e90bcfb7cce9d7bf1654636603197e6bf304c40e5e8eb59",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/inet_aton.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b2c4bb22f74da864412a12b8c6c702d62a5789255f698aba18146cb9233a75ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/inet_legacy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dfc502cdaeb31aa03bbc4c77830c6d5526bc3d0451f9a4bdac7989488042c7d7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/inet_ntoa.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4e4e6038c9177a05568f08d35160ff45808319b2814c9fff320903f3b4826016",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/inet_ntop.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3e5ebbbb8f4bbd2e113c3eb23d6cbb1c5b7f0d9036c1aa5d182322cc9a5b68f7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/inet_pton.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "32a7094a7dc9eea10d067f5fcafbcf2651b86c459ff89cd3cd3f7b7f16e58bbe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/listen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d6d98f5ce91c6d6c4d34edb6394ae70d297e493087ac34fd4a82d990209ba7d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/lookup.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b15429f00d8e71cf32fcd47264c5fcf7a41f94e58612d6fb9ddac29907bd67e8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/lookup_ipliteral.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1e18387d86995bb2e0e6f56f6fe22460db0c2c5be76f6bea95bc2aec3507d193",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/lookup_name.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dc2444b5626bb0549a1611e35174ac8722d71541000c44c96a303a16e7c43a69",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/lookup_serv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "012d0861a067b8736a0162a2882b265ae6e411b7fee89adeb9bd5b9df264264e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/netlink.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3bc73e935dd4b14c0a2053dfcba03717fa83c9429bb218150e4da79056c4a680",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/netlink.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ed0daabbdfd03a0fd76faf6b7399e20b0bb18593bcd00f1ac1a0c577e8531de5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/netname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "912f59a79bacc08fb10800c9ef7d2f2674409232de03e9b270ebed8c63d4649f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/ns_parse.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1902806ee66d1a096102f9c44031d3c976e8c2c2022f02b6396c65e3c9752f01",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/ntohl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "065f939c41333d967ed11b9e7511065a526bbaba2a64cbe957c85e8d4e1a392d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/ntohs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5aae3832b9ebc0325243b49bed2b9ddc5aba3f901d2a5fbdc844e7cdf5fb79fd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/proto.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d287362c52aa12bc5af4c45d89f125f552fef6d9ff8579ab9ba6d2cc9389fb9b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/recv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0c1b5f7c695ffae81034b25d3157d24e9a70f7f4f38244838daa321717c0d80f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/recvfrom.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bf2dae45a2d00bd7ced5c5ecf98a83f06819a97f4177dcf526f3e1d86ff2fe2a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/recvmmsg.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "af977f62b733bf94f55f1275c3163db2cd63bf085f0ab495efdb65284aaeb275",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/recvmsg.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9e7ac58c94be6f875c1d302957327bdcc2aeaeebfdd3d08ddffef6236be19bd4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/res_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "72d6af142b48fff9ce4efe5fec730ccf5cdf308c4b41dde66696ae21fece12fc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/res_mkquery.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "182f2b4c11c04ab11e3783fce2d2b371b7b545c9c033f38601fdfe621c02c7cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/res_msend.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c14dc4baca3608efb40b0ab15de53018ac057fd22ad47b8b309b56a7834139b4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/res_query.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "57776b77344ccd2a991e4b6fcb20bafb159889a8ca93151521f7296a22ce9c48",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/res_querydomain.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "45058836fb4dd7680c61dcf100cca0d8dbed75b0a54cfcc28157c8059504ba3a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/res_send.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4cf538c7f3b0f0cafb2361d4c453c421d3cceb1ca80b896383cf801050c57f9f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/res_state.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c02d0851abea624ba8468bd793f8352563638624ba5d3a9a68525b0b7a908b43",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/resolvconf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c0bed0bcab66b3e47a0190565d8fbf1211da125777749210c3e0155452655469",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/send.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "01a71f9d9b88206ba97f17ebff6e486d0f8865ab9c2a9814239573dee1fe2053",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/sendmmsg.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "62e2ef4287895bf9474c6a23e2fbc40605d34616bd9e915f40c02f0406c51503",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/sendmsg.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ca63a4b163d41d6111c67fc5894046361d9e59f1da16cdff147f1e6ea24e62e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/sendto.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b17763ed2450e9bdb101bc28e381ee670d74e65f3e134a1a8a22a0b0eadc79b6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/serv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0997dfc22fc73e99d306ca35dce5945aa5306c1875948fd22f6e62f31503010a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/setsockopt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "616263cb4618cd322d368213cc09347a25280b4d51f52ec90aaefc7b0787cb76",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/shutdown.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "35f99ab6bedff1875c2c136896d72643aeb30860584c4c79d8d4705d1086c162",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/sockatmark.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7d897cbb9d30ae426ed3e8591733ecd5a889d6e815c9a21d1c5f1c213896f64c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/socket.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "00e47104cc064ac8321d817f0cdf3eb4a30ed83831fef8a9da6d6cd869792312",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/network/socketpair.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3205c2934f631ad7b1ac79a9367db62d33eca767c5641eebfd7cb2c646c58f84",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/fgetgrent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1e4746af2b2f3ff62416b6c5f6349716f3159ca15270d31f933b86b42a7f3ac6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/fgetpwent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "363e93cd98ce91045d26642b99097f4ecd57117bada618610c4922f187f0524c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/fgetspent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e81db6aebfa337e30d478d10a933044d7960a1fd8b8e952a6d250d33b8b504a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getgr_a.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ece1903d7dde8223d8d1dd432dc9dbd867a446b2b317566cc3c427cd1c6b1238",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getgr_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "26101207c64131d145da71552385f73e459bdb6ba4e7ebcc19940d39a2ab1456",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getgrent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9a6224b69411057be4c9cb1801a9bf00f22a69c2c870650d04fb2380e1e52f01",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getgrent_a.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1bef36dae5c8c3ad4d82d65a872c13f6b252fa74d44dcffccf20c6230c851a81",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getgrouplist.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "025350ea7e5220af59dac08457a876743566949081bbc503401ecb24641cca91",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getpw_a.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "197786fd9aac474f6087faf1e3a00f0b74071753bdb5c5326475cd97c8ed3bb5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getpw_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "22081d552363bc7c968f3b41ab0e42d8a46d8351b2430086b234f8fbab33a416",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getpwent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ff29309c05bedd13414b9f2eaf8cdb7950d9bbeebee5e3f305dd0c7d96c015ae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getpwent_a.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d78ca765d20a948870b8e29872f0f128fe6ece44a4a52bda6f0f0a2b93c71286",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getspent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ff51e025d46e18d362ff37ba68c5025cd18437d4f08e499db2b8e48af3e01f99",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getspnam.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dbc13dbbd8fcc7698801cb82845adc1196e5aaa280356fccf5678a7f4fed1466",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/getspnam_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f40349a00c75b2d2a8075fdc6a80e54daa9ddc9b162b89cd358a5bc93bd5d884",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/lckpwdf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "744d2f5a8b33aabec44f36b31f58ab3b5d845c10b88ede2fa86fce397b06a7a6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/nscd.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "563a16603cbe1c2277f844e14b1d15af07862681b0171f7cf1e1848ef77731f3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/nscd_query.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dd4f1affe651bfee17cc8e962a22a861c37729e39b34f8871d0bdcfc3ac88576",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/putgrent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a966ca5ef4db17734978328abb0ad048232737d8b89c0a0a1e17096360d8a14a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/putpwent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "45dcbc96283396f3ac7a27fe3f200c1686b1065b009537dc804b99272bf671ed",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/putspent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "39cbd6f3f9a82830a7c7772ca1760ab31a92f3d354450d2e332857e22988531b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/passwd/pwf.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "61df7ac8807db4a8f838ca67f96072cc0c62d2be3a114ee06fea77bdc94a523a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/__rand48_step.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "32260343465e08c7bafc5c123b839caba579151ac4356f6956f47de0cea09555",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/__seed48.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d44bf00112baded1de6b8b9d9669e5f3523312cb3d1335fe7dec02f27841c792",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/drand48.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8154c6a6b983cd888fe64adc2fe90dfe9893b15c7697bd491b5130343b8b5f17",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/lcong48.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "341575a33c1e29e53019acccf9a3007effe611d12c794a34cf0ca444869e111a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/lrand48.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6202df382cf2eb7dc754df6253acbf2289dc9c83defd36cb1c3d9626d7abeec6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/mrand48.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3bc15038791113ab381e10280aec7fabd4e06487c0f3342b746b5a0bc6fe7e6d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/rand.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "83ac507f40f71ce90477290ca255dffb91e4256226616e46fa044ad1b136c24d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/rand48.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "38edfabff2e72a7ce539f395bbbb7fe5992425227d32542bc8f9a2dbfef92a27",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/rand_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e24467fe56ce76bccce85c2766bbb34d7dc1de44bbbd5f8b77cf347af3957c92",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/random.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3a47a757115e2a2ea7b1242a0000100ad802c27c2a398b4d8b8360d768780209",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/seed48.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "662e5dc3e19be239075909acd0e67c4d26e1020e6e3c53d5fea03048088526de",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/prng/srand48.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6fba902ca7dba095d78543a56a274e6b2888a04167800c3242771c4d60271d42",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/_Fork.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3821faa03c1718620f1f4804133aa7473065c2f34f9cb49708b7930787e0e9e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/aarch64/vfork.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "438852373a68b4e07c3080702a9521ae49390f4a6ed81e08de18e8919c34be0f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/arm/vfork.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "270768e1cdd6124b3f126615a5d8f494179b75162311b2976eac811f969e8dfb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/execl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6c83c38ae90ada2985c1fd9b6b6adfc2fce1b0e69f57a8059b755130f2f6d50f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/execle.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dbefc32c2b94e8b707ff9760f49fc43beb1746cbab12715a01056fd63f362944",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/execlp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7bebb3a46dce24f19c63b634efd83418e2c3286be87209828cff95f8799c5fee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/execv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ac47b2b9aabddeb8ea86dfa5e42526857136e71b527e1c3be5c3941d063714a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/execve.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e75d0c7893a58d9cba5795d3435a0b2a1d71e6e5597345cd8d8085ab25270997",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/execvp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7598e894f65360b1a01e00c12d630e2b6c85147f923027fc032ab55cb9c34d78",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/fdop.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "041e5e009bd2b250ece234fbace9892e6ca51e69ef8b04529dfa9e1902411190",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/fexecve.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "45d4abe9056b7b8a04ba3ec577ff1175ea8ea1f06852eeeeed799c15ea1f60cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/fork.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f8905c8b826131ef7cc89ba37ab18cc2e4f29ced4e26c55818f1deb2eb5fe65d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/i386/vfork.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef97a769145e07703e0dca2e83dc00bd3fa4684a6bc769e3eada6cb172ce02d8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawn.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d223cd70ee0bc2c5b8b1004cf9878ff9e4eba8b7f26187b8cda8770d1f375fc9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawn_file_actions_addchdir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4c84ea61a3a7df055883b8f85f5e0450488d52d76778ef501e29098d489669c6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawn_file_actions_addclose.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8ab65da5cd7289d09918071893b35c1652e768d58380673ea511dd17ef2416a5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawn_file_actions_adddup2.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d4980b755e77bbf230feecc42e8faf41b9c9e601c488b48060d89b3f38c04f47",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawn_file_actions_addfchdir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8a7d1c2adfb88a7ca631991de5b070cc4b864b5d8e7a1652ef64c24204cf3c6a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawn_file_actions_addopen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "348ba686bd62cfeab789ff53f008b303d5b706fdb76bdde22c6d3e8ff24913a7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawn_file_actions_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ba7678cd8fa182cc6eb34a97734d04f01a62fd06629a9d4ee0c64b58d85986fe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawn_file_actions_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cf7350d8243eb7b4daf3c881c2a266bfda2dc707d0a17ff9d906d171df5e48df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnattr_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "07860ebe9377c64fbf044f405ac0419ff4f0375aff8b440f3e6f6158dec3a29b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnattr_getflags.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b5b3c1699a429f0486d92fb5f3b4a463e84d8e0cd26b567503f5ad8c63bced5c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnattr_getpgroup.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0f9fece4aa11a00689bad5ebbccee6d7d9d429740d87fd71af18863f557ef787",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnattr_getsigdefault.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "386c3a7aa439a697e657fb740e4a80ab9f0ad1e9a5b3e56e76ebe8e29faac5d0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnattr_getsigmask.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "63188aad13be5a0fa5d97bcef97776b8a57960d98adf23c7f1280f39ace24369",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnattr_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6f64d2b7cab2aaeca79f04916b492232ba55df502ee3035bb9513db98e31f3ff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnattr_sched.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "53a3e7e64831f7bc4b49b8442f3dcf87956b648cfd66a0c61ab7821522945678",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnattr_setflags.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e853c788ed74dff66c7b26b0209276bce4bad5919e6147c190ea18b4a0ab051f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnattr_setpgroup.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b80a47dae9056c572f023161855b2cf8171b868402bf1e76ee4b0a8f079f4561",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnattr_setsigdefault.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ce03a057debe18600f768212bb8c08915683d285837758f31c98a9db621479ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnattr_setsigmask.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "892a38d386e75e5f6c1d633836a922f58bf6204b52a61be916f1edab87025ee0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/posix_spawnp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "34d60c90b59e37ca2c6d40426351f9fcc9f90cde6f3b0054ff682b66e9159be7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/riscv64/vfork.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b19cde4e945b419cc16b01dc68f729a916661cd76aab12ca6297f2dadee928c5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/s390x/vfork.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4f5db33acf268c0f117fa22dffaa7d6dbbf6ec28ec4e1b15f98b930bf256cc71",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/sh/vfork.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a582863c8cd7a02770d69b9beabb3cc58fb815cf952bfc7d8d155b5fa840cd63",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/system.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "089ae16e4a7913c7746e6bef8f0fbcbead4575a3b7ece507ece5aa8a38b6d6be",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/vfork.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "00908166908e051b2cab515f883f73fcc338902571ba185019bb7f235f820b54",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/wait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1201894c0e45c0e0550f9c2700f15ffee542f20419f76779f42d9b8eb2a45784",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/waitid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f8ab58e2bb821844b039e1e97cca72a302d8dfa97c2966f6ce7c57e66b5ee7dd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/waitpid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e39ffad4f998751c747a5973d2660796d7207f68d0b75df89c3765cf79798a1f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/x32/vfork.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "060b919604a2458ba1c4e3709ea9e91aea2b7b97850ccc52778b85d9bce50b7a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/process/x86_64/vfork.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d5aad85cb686f9cf66e32f5889471614d7b564503cb2038d21aa6e442287fdd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/regex/fnmatch.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b6b0d4f973210b3c825100a3dd684a3147a588e7e61835919096b432334761fe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/regex/glob.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ceb34d24986c6eb39b8ee4f85c5f942559bdb6e0dcd1bcf3e6cff0bc57815fe9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/regex/regcomp.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/regex/regcomp.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "56b0a765e084a5cd3ed7113a893b50d259265ba76b6bea98889c45d7aec302a0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/regex/regerror.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "72b3ab9c63c88c43aa37c4a4d4a89d07f892f42cbbf8801806b7b40135466bb9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/regex/regexec.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/regex/regexec.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "072e8a1092c98830b48e784fb74ce486f7c39e27207f79f1dd161e2c5d86ba77",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/regex/tre-mem.c": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/regex/tre-mem.c; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "4721979ce365a395fd7644335c847a8a97913e87f14348641f7f199b57b93e28",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/regex/tre.h": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/regex/tre.h; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "e734e68decc33b5ee983db12cabcbdd2589c2d16088677228087b0e5dc365cf3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/sched/affinity.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3f4e78c6767cc3a06735c2d0f6b94987ba69fe8d3f1ca2adc5f991948adc6acc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/sched/sched_cpucount.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "28b2a0941a45189161f14093746503229c7a31e4ee22c5d31f527bb8f2c825be",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/sched/sched_get_priority_max.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ea5947c6ce667a0457d6b1476d9870b7bceb074e9de9ac1a91f6acfd55dbeac0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/sched/sched_getcpu.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8d8fe0880b6baacbbaf5140f4a50abac2530bc8213c5c6bd8fdefe27ec1e9601",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/sched/sched_getparam.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8df67fb663bff94738826fd5e7a08543c4364d797a508fde174970070a82609e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/sched/sched_getscheduler.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cc6f868c91b1f2a0f7b024657b2af40a219ba835343b618994c94d9739dabfde",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/sched/sched_rr_get_interval.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "de29e7897c5e1a594bf769e29daaa9858b595aa94a11655c633ae5659b914101",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/sched/sched_setparam.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9c300994d5dfc1e30a7bb32e46fccf28cff3ea9c8f87c7b6b1ab660781825460",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/sched/sched_setscheduler.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "581d8667d8a855df57cf79421153349a08c8ef72e6f67889d8a2acd163077559",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/sched/sched_yield.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5f168bec1416e2b3813dab55607aa8d971a2122b8a0730b3c658957279a30ca9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/search/hsearch.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f2412d0959655f2aa8f63545ee414fa938875c47f0d081231d036cbf6b1b42e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/search/insque.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2f16aeabe85a54fa81ea6c22b9e83f1ae9b6e474cf64e3d637cca0f527102c18",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/search/lsearch.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2a42feea258b9751480fb679d5c73f19e8dd2b422a1b526649474786d3645675",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/search/tdelete.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b45dba463d919500bfb83bac123490e7fb4b934a4f8665cca684da7b01cbdb1d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/search/tdestroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8edb026f0e6a05b4c346b19bd96488ef041eef7eb21c75533c012f1bb1947c10",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/search/tfind.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "08b00beeffdd3ba5b8853c1e6a0b8cfc9cf7a789086164ffa59866d4b010f941",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/search/tsearch.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2b694a0b5d5298ae62df241f5729a36016d2ec5f95b2546f7f05d23ff51373dd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/search/tsearch.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8d3e27ca196493b5c96f32ba1f1adf0ded1792ca472ec33a6190fb785c2b0722",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/search/twalk.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "840581c1330b960234eee1424e3c95d5feba1244e526dfc3bd89ae7562d8ca29",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/select/poll.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8be43ce3826bc12035299d8d88443856cc2c5f139e7d2ddfdfe3fa83f9a7dedb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/select/ppoll.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6c6650e6029354ecac9c3ed9f0e8491ffe10c33eacab1bfd573be5d38406bf29",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/select/pselect.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a02cbcbe4a13cb6ea22558d1d6b562cf0f2f8daaa7bb0d3014efa3a601bf624a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/select/select.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a52f8e60ae644a7cb5fc77ec6d5e339dcf27b41d1a46196dc7eaf10d6058105c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/aarch64/longjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2333947c6aae6df011b6f1d6d92e29c0a38c5f4982cd67cfc929c160dcdda63f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/aarch64/setjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0c06b1b8653aa93217c00b6cd13f987b3eb8630fad1a72bd1554c2641c799389",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/arm/longjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "66cb6db4c6b578db354e5d726f7237214ff8b85628b368c9fd5cca1d301491e2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/arm/setjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ba34b07e27293500904959e57023d1ee72e639cc25d9056da03268c18c2de42e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/i386/longjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eb1fb76aea0bba9e125a44f160c0157e4ddd14ae8f404920407b5e04658c979f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/i386/setjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "910a59359af637dd0429b090bfa70d5d5f8be65c98ece1fb262a9481e91e2a56",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/longjmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/loongarch64/longjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7d25c36289026c0642a285e73e77b59c779eb2f582bc7a90f6aca7943b89202a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/loongarch64/setjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6d16be68fe4b40eb335e918eb1697100d0743367e8c0d3a404f5fcb78f2d1e37",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/m68k/longjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ec0624c44a802eedf00041334e57895368c8516581b77acf5fcc9db5cce117b5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/m68k/setjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5721b725cae79851e86aae06bddf412e880361d875fb0c8caa450cf224f45295",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/microblaze/longjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dd110d5feec5eed884e18ae3e250caaf9eac1f195f5ff5bbac73c22a1bf619b5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/microblaze/setjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f28be81f5cf5d98918908300c3e80624a67dfa5380f0ef4b7e2a2d43b3a2e8ea",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/mips/longjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ea5bc9136522f628b1382c3849a83fa618b1fed6011ccecfdf3f813fdbfce0d0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/mips/setjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d031a75e0283380481433b733bba7ef5148976d5ddd5b4dcb71e03c0adc96407",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/mips64/longjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b827cf2a439a1e76c3c98f25bb0e9c55846625eb03edf2b6ee16f35d4f94d95",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/mips64/setjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6b83bea6476b081b219c6fe0764fdee93a408aa6b9991bed6824221975ac1bda",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/mipsn32/longjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d81a94e1cd9e6e519b9bd68202f4568c04905bb5abde336ce756cf896c1d7eec",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/mipsn32/setjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6b83bea6476b081b219c6fe0764fdee93a408aa6b9991bed6824221975ac1bda",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/or1k/longjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "837e36236b21655a7be650f65f6a7ce3da84c3b9ef92ee5a2a8524912f86c5c6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/or1k/setjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d6eaa1159bf9c85d34935ab298cd5e7854994c8f040fe141a5fb01bf488ee47b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/powerpc/longjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d4da5fd2b882cfffc03db6f1b3c589c0b8b7a7ca22c336c3a3685de79aefd73e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/powerpc/setjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4cca3eaab44463fe2eee059d4ad4adc3d9ba1dda4ca7df1f2db839d3b29fb05e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/powerpc64/longjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f24a85cdb004c7a5f21328e6eaf0d89e5f9782ba88800369e107c07cbcabcd77",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/powerpc64/setjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "404206d7314879c9bf0cac9dc5d81b1c7cfff13456f4392ac4445376531f0586",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/riscv32/longjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f4a1d4e2a34977f96764d7d0b1a247eba978247d50aa7205b04584aa11bffa7c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/riscv32/setjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "41badcb6407fbbdde4bcee0b99573e58d4ef638587d48710a84d8458d23247b1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/riscv64/longjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1050f98c34b42c1da07f91b76d765c11f364a710ea2c8378123269ed2f21d9f5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/riscv64/setjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bd49ba7874d73880b2baa96344a571f59b4eafe92235e48e8538c1d56788fb90",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/s390x/longjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "14bc4b563f7a636a51479982fe05869c90f151ca71e87ee55c630e376f8bac28",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/s390x/setjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1979a576bcce5792f696456b2551e02530fbd9129454d8d68d1adc760aeb9359",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/setjmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/sh/longjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e94dc595a4c101d5ae5bfb8fdf290a6841f26cf4677d46284d7c6e171203a138",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/sh/setjmp.S": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bd09bad36b76c9a47637811719e6bcac76081440936862ecb6b99cbc7afd44af",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/x32/longjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c505c42f1a48b1150f9b8ef5f8f13b224c65ee1a7c0765354dbdf66d9eb177e6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/x32/setjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7b74b13ad4bdacf019ff72dc55486119b6d8caa5ba1417f88d73d2b583223425",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/x86_64/longjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c505c42f1a48b1150f9b8ef5f8f13b224c65ee1a7c0765354dbdf66d9eb177e6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/setjmp/x86_64/setjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7b74b13ad4bdacf019ff72dc55486119b6d8caa5ba1417f88d73d2b583223425",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/aarch64/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6b4f46cfe165df449792e77f0f9a0d37d6520288a3bc6246d10d191fe0aec682",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/aarch64/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "93fc8be0a88594f461f46e94b432516ca3f837acf3a862d8adc3283778c74058",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/arm/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "56ff92f35660bd37e49fc0df9871a1a18532260971dfbfca578fba581b34f582",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/arm/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d0efbb97da1e6169c16a7b0c5e1e53e3386740adfe5d24d59e89c6699cc3e345",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/block.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c0288b630002171684c42830f219ac2bc94a108f52e18dcddbd7405b3d5477e7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/getitimer.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9d787a7786ffaab9339138e3bb6dd7133459d9f23fa6957ac10deae24f246c02",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/i386/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eefa1f8266eedcb1c56f6ca6f40220affb896a759cc666cf99d028b1262362c6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/i386/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c153dde580b1ddcb264da3985ab6dcb92bbbe5ef4f0de9b5c53473267905c15a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/kill.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6733ef4d982a9b1496c9d5bf5012c9f8e12da7f3ec6ff961094039dfd1e022f5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/killpg.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "602d2012b9c85eb64d5f3ddeb2213f22738ddc07442d463d0ecb389d4c4cee2e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/loongarch64/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f15024f1d8749e35a6e2d53e247a8a28152ad93fdef97a158348be666ea71c68",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/loongarch64/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2423ba7398d865621d7650921271b7d1757679d20375c552388f4bb920207b3e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/m68k/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e2ae95344b670fa603627d413f96db00be55071336942ecb8a19d09abd992c34",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/microblaze/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b396202da24873807b93057b6002f858ead5d514f35f60b2aeef09f608ecfdb2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/microblaze/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e300578357427b86261efd6017a92aec9c6e182564345e5858336fc07eef4b81",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/mips/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "92df36324ba0a22ca9492a99de3fe4cff479501f1d0e452a356f9624c6ccf0a9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/mips64/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2658ee4535abc8281dd556ec9a5c0eca3d042d5c442fe555caaf5c3a99ad1388",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/mipsn32/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5769724fd42bea0d7ea665157744d10986198a1e4042a49f01c91ec386d705a1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/or1k/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "11963bc98dc05ad0969fe33602f6f568d4c81e282a1143a6c08d35d63d7ac7e6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/powerpc/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef698570161b1842998bb5285d142aee938745be221ebedbc7e28faaf0401de4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/powerpc/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ace461a3de4abc59bb0c390f0f61af6caaa67ebb0169961ae78f41b232462549",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/powerpc64/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef698570161b1842998bb5285d142aee938745be221ebedbc7e28faaf0401de4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/powerpc64/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "14fd52d6590cedac6fb1e8be62ba9a946a9a0c67615bc113ac286fd71f3cea05",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/psiginfo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8b5d382794b6c28bfe3f2d302f27b9846a38fc9ef729b0ea4f329eccdcdf9605",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/psignal.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bb43bfe765f96a56efa86fc924d28df00ed8ce7a5594c00d6161acd8cd01c66b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/raise.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2c662f584cb042b82cf69608aeb11a27bde26066610877fbfc7a5f8de29d43fc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/restore.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b0d6c7c35db9fc20402ac69190b8d3b996a5686e02037d647023438b90f27208",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/riscv32/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "155aedcec5e3688fdd7eacb058bea78b7bc3affbe9f7a82b72b82a303050fb0e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/riscv32/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6735caf80e2f10f6633c804c187a7f14c3a7e118795d75ff892aa247b6e5f50b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/riscv64/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "155aedcec5e3688fdd7eacb058bea78b7bc3affbe9f7a82b72b82a303050fb0e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/riscv64/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c40419213caac2fb29bae95573ec6ff728e2e51cf8f94758e0caece7f8798492",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/s390x/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0c69536266e4a96d071a0cd03243790f118b4a5e65d7a032e37792766536c423",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/s390x/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1de17b15ca6d645e0ba5fd04ccd29f7db2c8cdcb09ca26c644feb7bccf580310",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/setitimer.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "888cca7645b233c5ab61b59bdd9d0dbc5b5c821596f3636efbc6027c1f3ec798",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sh/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cf6334924d05898e95d4e8a7bccaad419576acc453b06b25be6e63dec6a0529b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sh/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a8928821e4c6a4a5de7b2272969cafd2552acefc94c6a41211849474ec99061f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigaction.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f552c570774c9092b83cae411681e9036550dbf8078348b06a1abf8171ce3646",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigaddset.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cd1ca87b0c108ddb9fbb90f0fb869c9f051aacb0b483d542d2a7588873f7e558",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigaltstack.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7914bb4b0b8c1f348e3057e4429693873052aa021046847e18f8deb5edf7b501",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigandset.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bcd164c99adacddff60cdba5ab1a4a89fb61a5504cc8f8631da2ef07485807f3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigdelset.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ee067941f4f10964594a45f2c01d626562512b41e0cb1436cd0d55d3009d688a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigemptyset.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9cd943f0b64dc05f8e4e6e44ed996c37c26e11a6fcbcb6c909efc74fa3fe63b3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigfillset.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3816983f1aa8c19807652ab3176d0b84375c6de10415c0739754d09cb525d1e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sighold.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f1a52b40fb2065ba3ad57fe93cfc84c754b9503a4d39e09d23908daee5d458b1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigignore.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7592692265c6d9e7ae7ea788ad0c933e928ac768bebdcfd83586f4279815624c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/siginterrupt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3e81bb523b22a7f5fb52466c4a7c36658ecc60f295c3eb23161913f413c92c3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigisemptyset.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fc6003adf9d4074c38225a42fa50ae617cc5ad57615c68d866ade642c0bfc1a7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigismember.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48f40fc6e8a1b64d54c4084a083ea177ee1c1d5779d9f2b5a26de40ab72bf21f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/siglongjmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b4d8acb7c7edd9683d77c69cf7c67a8a776c6f9f40010501518ff5e9890abe23",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/signal.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ffb46a04122de060329c46c1d3a0410db1fd9a629745bba75525365dfc01cd0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigorset.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0854f8628777b4838675c6d16811517333ceea4e703cd1a6458e6631cb394af7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigpause.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aff2161054f1192eb374464883b1d11cf94da565cd28858aec77fe5681caf344",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigpending.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "58466de259abd12ea5b0d2e6ab3d6515d48839edbea0465dc38f4cf5d15d9b87",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigprocmask.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48c66663ec46741ef28ff42d21a6bc61cf44d65896271c3515209872e9b1f6bf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigqueue.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dc0599bfe5ce2e5082502adbe1b30c13e74e42f3a8425cea020ced6eb4ef3e3d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigrelse.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "124b92b823d7fe184360f2d311e1b778197290349c971ef7db62834cfa4f367b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigrtmax.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "64eae0fd6eeb11dabacd7588b77242799ac5fdc107bb3aab9189127ee50434b9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigrtmin.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a5ba29460347d153d582809b88e42a6b43cae63fef05c1c136a9527820e7ebc6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigset.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d58e22f4d51dad5200e3f691c3ea5f6109b0c31ea7d0395cf57b133257cd3b98",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigsetjmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigsetjmp_tail.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dab69f8ea2efb291ba6765390e287c6e3d030ddfebd9174d6ccc2ac573533f50",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigsuspend.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b828fa3313e1b88bc6940ef83b961836e8048073086dd9b12198503a8c62304d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigtimedwait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b4a019683d8993f48d6337acb3587fa522c45bc02e138d7c78008bf7918f702f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigwait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ec40a2bae533387834432bd0267ffefe93a368148337d8bf303486a11032878b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/sigwaitinfo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "81bb0d0abe09554c24ee017b7330294a32eaaa9fa1554c5fc14f826336616a5f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/x32/getitimer.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cdeb947b8202d69c028a9aef8cb49973baed692927fcc5f25199c872b11cf026",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/x32/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "47079dfbee63afd6e4d8a4da205a474251c7d0e306a1c4203d33ed2cfcbe3f42",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/x32/setitimer.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5cb2a0277493c6d5b96ff095c2c66cbbb616a06f49a37e94a23c0c426537f287",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/x32/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "335d21706c78605b133fa38fdd4565f7f758beb85d3a46299d3e907f1b2a4a24",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/x86_64/restore.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1aa9c1d8b1d809a64f5edcfcb518f9d95e8cf538ddeab74d6048e489e63b3ea1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/signal/x86_64/sigsetjmp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "95ceb12988f7eb92e292b58ef5aa4af16f3b76767e7b4bead1b606e716befa92",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/__xstat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "19b5ed0e2a6c97a37eda8a1cd2b2e45670ea9c1d44296f534cf2f1d26757502e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/chmod.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b32affda1d62a2acd5414d1506adcb6948512a5304b6f6a5617e9d170e02a045",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/fchmod.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dc17e4ebe30bdfa40aa4107ed44a87a90934a05a41f8de9707dbb177cb302394",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/fchmodat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c9dac4549b9dab3fc5ddf0219f297a8b5a58f0fc64a82c979912b0455dda3bea",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/fstat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1cacf94233df48ff4cbddb4050704ed91f07f7148fa333ae062161a2784a76b6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/fstatat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "735486ee5c43ee405bc1d0b713d676ac66ef681572e2d93440c8125534df8fc3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/futimens.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d2b523b127482debfdfe8c7df6d7265d07269f214b55845c4d5accb914734420",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/futimesat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eb02f55b0b01f73e939e2d8b156971be839b6003299b95d976881b85cce43d86",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/lchmod.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6fd2170677e4df177caedd8f62bed0037e48d45bcf0d205758617a72b0b19e88",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/lstat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "908d60b942a0c17593702b71909e892c196f673a32d0d927cc0b965d2c073089",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/mkdir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aa13e56b7ae22dd7f7987091189dd144d2c5569cd324a356d9c488fc366a09c6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/mkdirat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "439d2a3a203f711c4ee0e4cf04c13e5b573b8ebcaf71f39883c14edc25df5eb5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/mkfifo.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "343ec5b8b9206966102c669c2b9f06ad32de4db1e8bf5c07a713b144e79712c6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/mkfifoat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b58d736d9cc954e1c08091e3b0a38c11cfa7a0d953328c5ebfd31ef6f41c3f5e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/mknod.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b665e0f0871015b0dc6f4dfb344efcdbe1bfb7e275cba995d24eb19bb44cf90d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/mknodat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef51f072d0a716afb17edc8790da8424eaf8b285dde2bfe2fe4fae3f245fc3bb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/stat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "64bb2371a4e7e97bfab49194d4715547149a4929e4327b5fbfcb6d4d7719917d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/statvfs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eb0137f2d85dd719a37dadb0a6cd579ec8ac643b6ea0116b76a76d9a9dc85134",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/umask.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a7cf31f3b028acbd756189c3bcb63237ccac317723bc99814e103f9ea86eedfd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stat/utimensat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0412e9f3b8ebcd356203dd522d9d609555b8cfe6f871ed80837cc854558d8778",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__fclose_ca.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c39ad7d2921c7b41f7b948b10d2d1dc70ca87a1a883de07643f28dd367e30e07",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__fdopen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "709b39da1b9ef5a8b9bf7f1dba17355f9743300c7142069d7a5c9ebbd3f0e565",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__fmodeflags.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "33b0a1af60462e61663c20180ea0d375a7cd5fb6c1da6d41716ad0046ac03344",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__fopen_rb_ca.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7fc6f97e2409b6bb88a6bf8834d0722fb9223b56c1c02525de4eb93e739f9d0f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__lockfile.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dc16d32a802123b549bd1e3ed4f473ff3ce8b5e38ad184229c398b3fd2e5cfe9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__overflow.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1d4606389714e1ccd180cd411cac9d766e087e4efc9ded513c92050969366491",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__stdio_close.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "125f88ccbad7f1a6189dd20d862cd5baefb25531d9646689ac7c38564f995bcc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__stdio_exit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9862e7c37e38efca52e0174401c717afc49c327fcd6954e8a0d241252ff4ee56",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__stdio_read.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "22c7bf41ecc8427ef69a2aefe4aa5f19e5504ed377a47ea9c06b62866d8c2a5f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__stdio_seek.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "02a6231c5ba3b012d097ea9646d6e85bfb396d6f49061363915a3277a25e57b6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__stdio_write.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9a3f5c2e4b226552afe7b527569a5eeb08d66df59d5bf14bb9fbda01f2d8cdcd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__stdout_write.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "14bd1a69cfcc4f1d5dd31776cac7a0f0027d8dd970331cc20f5280624a820331",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__toread.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a48c3ea1a42ea1b2836d64ab97807e89a6adf5c5bf22c6094944510c8c17adca",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__towrite.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b9cb9369502a6d10165bc4b959b4be6a11cfcd43af62d2132d521f860c9bfa4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/__uflow.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "08938f226a4dd5246eaa7fd0bd93495763de8fc0d2f7f715a2907e3f4de5fc4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/asprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3efff465539f6a5d9f4e220461b42bcba6a2cf626cbdc30f30d1aeac672d8cea",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/clearerr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0a34f5083aaed1b3ee766e1c33f786ffcf5753414d8989a11082c12e946ae7a9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/dprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "92b958405734041b02a94934db6eec4df3250fa6c8d434d45c64d962941e0813",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/ext.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f1704460f5ac353b6abb569a374737da63686becd422f3d10ff62a6ba6570b28",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/ext2.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3e2339c0571048ad733e987a164af3fa7736d1fa828c7d5db255f6b295ef340a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fclose.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e6988cb0307c03aedfd2748bbdb5a1d734df728e1db8fbb248a9ff6be1b27b98",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/feof.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "93c744d37284cb5b2ada4648688464aeeb860aebfece3d792e300fcf11f6e3aa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/ferror.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4c4c9ac34014d847c325823b7d2f0b2dd66e46fff3ec17e42d4d88043f88f322",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fflush.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "856ac1841cdeeeb3df3f47bfbea5fae0746b5c9ac67d9113588f8d1375f6eb55",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fgetc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "28535c5d5f43589677b8af4730509ee492228d73406954ff01000b5beb8d1ab2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fgetln.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8c47f2d13ceb90a5e4475a44f288b5b0b9988340c6915dfd00468d2dea52e42a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fgetpos.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8f7d2f8179024049c99c3f1f720d20b5e80cf60d911bc3abe4b492f4809e12c6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fgets.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b832104a1a5453b74ae4609c911a00586e89fb4eaddb457717bdb65f7041aecb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fgetwc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f0367cf2c6fa7a0c97ecf4497b41a74206c98b51dd6781e67e7cbf75d9b0b160",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fgetws.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "15bb86c0d4759d9c3f1c32d794109b1b7f1b4e403fcbefe59cb81a9f77abd979",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fileno.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "239efa861cffcc71a4d11691a8b7e367905ffca70e310180ece1db20d20203ff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/flockfile.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4785e11648701ebaf3b8b97c1292f992120813ad105b69dd182e58e31b39f1bc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fmemopen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e739d5e0021b80220dd81b3d8ce9684e861e537f0fec8dd0c43bd1a632bdd920",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fopen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "acc229d7ab6b99808b59615a860dcb023058737ed757aa74672c45cdafdef34e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fopencookie.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ddb2c119cc721d1d3a936b4b42e15fcff86d7d956b50e3c838e62d8ea547e0bd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ffb5e485efbcaf6f6918375b08f0fc1592ade56dc6df620c99e471624f32877",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fputc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3f8178bfae26f9b6dec69cd13997a6316d43840db5e956eb4fadc0e74fb7a240",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fputs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "accd1554f54b5be4537ceda6be283b021e381370b7efa10105b288ed74521886",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fputwc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "31d79eeb4826d1242b0cfef854c8574f5a4620016c12047dc9b1fe8f7e02b8dd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fputws.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3d24b90265464fbfccc5a55da53c7c9e0e315bb4d289481a5660911578a3064b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fread.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d690a3072af0dd833d3cf94569ec0f8ac295b95deb1bfaeb80ca4e693d9c24cc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/freopen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8cd889308b563e631c112b0bdf2273e46e7596af498ba0ebfd376e7bcb00b6ac",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fscanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d94bc5c753001438213ae9f9530b25f25cca19e4d46f3822298de5de07928cf8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fseek.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "69a716a8f8d8601a4d0c9fd24689ec4c43da0a45d8b37a166e91e3517b18aecb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fsetpos.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6d73b806ea55865f1cab6bcbef827a0f5b58c88dfda1d73ae8859063b2395dcc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/ftell.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c678b9751a4b5d2c96d070522b42d4e2d02b481efb804cdd799bcdb2f866d35d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/ftrylockfile.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9d35066af7688ad13cee22a529eb8f7ce5c85a727730058324f510712d41c35a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/funlockfile.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "27cf2ab8cde01e56bb9c544d2dd8c6d48285c0b306b4d5ec2e24f06f99e4ec4a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fwide.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3de6ad035f81880d46159c2db713767ef27df09dc3eae9d7b8181cb5fbae1396",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fwprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "847018d129fc5711a29ae1330b790813717db110ed86a01dfa939998409d2ef6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fwrite.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "91b1cbf23660e909dfe788f1c7cc46e19a937342dbaa357eda1946d2daf5c9c8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/fwscanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d0d76d350c79d0eb96092b1e6d15fd2ca806960c80a292492ddb5652535eeffe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/getc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d9dfc4eb9e49e7edfa5153c1203d866d78aa0dabc27891ec1e954b0582823156",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/getc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d363b905b5c1959d3e627199eb2c40a0852766386a0790182996b99cdf09740b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/getc_unlocked.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "91c4c482908a4217ff4d57e079e1252d2c3d71886d7949434bee2a9cd3524fb8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/getchar.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "24d7b7c4d931507c2af401007bd46936c6535772913e1c5b0b7b8a510a771634",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/getchar_unlocked.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48166be1849bf6551684910b4261597782f43ce748e770273971f16d36bb6513",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/getdelim.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2e8ba08543b8d2b8f8ba50af9b934dedf7014698e1e37d1f1fd2830939a48cac",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/getline.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "36fa40c6cd4615c6324551f4c70662e3d75164d56681ce6886e35d41bd54403d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/gets.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "81fec2e0d7c826d48d98b3a234168515da76df18df2c2fce0f0baaf7a6dc4ff0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/getw.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "47631d1c4b459361bde98e365c1df109ed634e804a9fd625e27b2b6ab5291fe7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/getwc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "71fbaf26f0784d7f6a07d28b980507c9828bae35d7ce8f6dbfe62376643e07e9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/getwchar.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c2987c94b2015babce217e26bfe02179639d7b46d70b8e69a7ab49c49398ad44",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/ofl.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0cc470e24f70349bc897db361266a6f0b59f64d29e1ccba5ff770e603242deb3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/ofl_add.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9ff596e40eefcd69205be5358e44d9c4e257f5484d9adcc63b67fa3b6f3e2e81",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/open_memstream.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b6dc2ae69d00fcc2c5d2f61e6567ada292ae8fa21883de5bc9e5416b4b1aca33",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/open_wmemstream.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e7dc87787e75a3f2c295355bb3b091c7e3c79b486fd195d0bd2bf2f0919b5bcc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/pclose.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2113102dee12628cdcbb9f5329b00d92a64c5b4ae15bd524d4ce46b964864126",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/perror.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "68870526f79a3638463309891a006acf6e84303c615ed5eeca1b35179eaab096",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/popen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a3251c0dc6d158b3e6d9e4883e7c5266a2fa86c29d6c83c5ea02d0bf92e4a21d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/printf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "593392914543ab5bfccb967db68ca3529674e316870ecc5b6fc427ebf3edf777",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/putc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "062c049a8ce00ba03661d89b88bc078e4b6f8d90ee5367244ba4d96fd8b6f130",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/putc.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f7c496989e9f4aeb95a9756549756226a5c97f5df489b001f73d100aee585d4b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/putc_unlocked.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0185bda3299b02ca2eb36be5eea442c6a164052959d6f7210ed864bee85c2104",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/putchar.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a16f500be6e2487f25d11ba633e077ce037fe1b503db43ccc5f53b957a717032",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/putchar_unlocked.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9de4f15964f0553a2662aa7e4e11c98e922176a1e5773e3cc93e55f6e134be38",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/puts.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0f7520fffe5f8792692ae9078df45507c1dbe4924fe612c365001e12ca4b90ae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/putw.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cce72c642edb53560728822542c70a86facd53911e2d67c31e3101233e26c4ed",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/putwc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bb4a35d606e03e4bdef69cbfe02a6f1da831bbcf364404d19dc1786067e39fee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/putwchar.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8a464d4338979a439e7606a650c35fe8821551ecf5aa7fb280f088a67156db32",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/remove.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb4eaff9c5bd2d20884b0e669bd03543c9b29229ca4b62299b09b24605264719",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/rename.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48087ba007f7736aef77a0382a30a7e059a29384be100d2fd8906cd95721d067",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/rewind.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4076cc0b6f0a42b3b0935a8ce9e5a2d06ce7ac14b6ce2557caf367a8a4b88cf3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/scanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5d68cc4ed633c9d3fc832167b3ddedc7fb71f94e1a889f6cf592d11d73d46f3b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/setbuf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c565a7aeee904ff67c06027ca433cfa37d55d806af92a15299ee872cce97c9fe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/setbuffer.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a62e5f080f3e798cd25b94752c7001fd3f5a3ba0fabed364737afd6398532091",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/setlinebuf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9f814b6b5430efef55faa357e31eceee8572b6e3c03430e89ab74bd9a0d2bc27",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/setvbuf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "535cc2ebdd0eee2a989f2de5992e48966825ac2860b454325493161d5f07b20a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/snprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "be661cb258170863a1372b8e5998ef345bb8ef8e3f06d38a603dfda77eed4d4d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/sprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f758fc864ff028c4d2e3430a1ff3f7d40c6c5f04a6e97e80f54784957bcb6d81",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/sscanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5eb4ae1a1527b41a0a5ad9c2b0d122952f246827e8deb5ff47162ffa7692b847",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/stderr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "328cd28a186bec37f37df12aac17c68e08f6aa75bce3c08509b5982dbe66d14b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/stdin.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3965d3b597369fa6fdf3819511bd3cd5a7b13967d5fa85054ab2904d5343d729",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/stdout.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b00b5913f6692417da978f38b4e505a6b1a0a05ff10de34e0b51de83546a1e74",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/swprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "49ad358b90c9e351c0f16b481087aa74b2adf3391ef69dbed0bda75e8dc10852",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/swscanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "955b1e5e361fc91daf59e340921c3b45dc68ff6f82dd3e09ba4927d31632d72c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/tempnam.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7df77234c9b1cea9e8427fa3fc7032d9a0d76da52d19a8b34efb8aa511ad17fd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/tmpfile.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "39bedc3be4953e952d7034157f0bfffb67e74e9e0317ba86ee30db2cec86843f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/tmpnam.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7aa3791a6a255c09c8483f1a56654d7bf4d83cbfaed5a7ff08cfca998587591f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/ungetc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1a0d5f75b81301e13054976a47d60b74639c9b7cc632d42498d4a93b228adbc8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/ungetwc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b9eafa7265ca1ebfb2378fed01e1a307f8c5e85c0cc2ebbd54fd5baac6a08df1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vasprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2fbc06e6cd620a8826c4ade37b3ec5aa79bb5ba15dfab016496283707f49eecc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vdprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4b3c4102410505c8df6249d40fbbee68930f4b846413cf440516d2bd0f0847e0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vfprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "642d9649d96702ca689f9b0cb47e78e8585a04e2de4478d987e5718691909b2e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vfscanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d4940fce26d88baa8d0c0f84fb68230c93323f518d0153f0dd293b5c78113b0c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vfwprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cbd9abf5ac90ea9510250c925456a5aaf9c70fbb1f3e42d35ef462ee4fb1a641",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vfwscanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "50d29e39b33125dfe03d048918bfde86f1169f6fbfc491986e649fe767cf4def",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "543306a39ffc2e626edaddac93e5c1ddff821b0172f6ddadb134a569b81ed440",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vscanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "da888914d386aafa15034b48ce826287976f98efdc03a802507104721b550233",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vsnprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "999811bfd545bdd6f953b71893ad9b6075b1784d7debc53abda6f3d6129fb50b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vsprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7290ad13793a6668b68d075e2aa57678f08639aa4ce7345eeff16d9f9cb4bf7c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vsscanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "88c56beb64ca4d4c6688404b1a16e10d8dd903f3447a5f88017ca927c5f15d0f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vswprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f7e39fa19805e01401fdd5a4386d510b8cf76d8446f3aec3d0e373518be9ca71",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vswscanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e138f02174119c208d1ab846f0f7d0c59d63b05327264ef78ca8c4c4000eb376",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vwprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a906a7aad681e71e01f6077e52c6b0c75dd52009f381bdda953ecfb520407b86",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/vwscanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b3d78690adec4abeca39c7b7c9dfb6255c497d16074238b545585f674c81c4e7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/wprintf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dde7c79a54cdb7ba49aba7fd160b46fa2280e856a23cddbd3b3888ecedf0a575",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdio/wscanf.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8dffcff6a048a25dda50b93e441806150f48ba7a3a20d9359a5ba7a6fd6f45c6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/abs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ac564f78ab8f3d301e1e6b31ae8145a460e515e31026f81da55775c800a37929",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/atof.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2d5733fbc1ae1b50b0b0b5bd6533551a6e69dae5491b0150f3b4c459dd722e45",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/atoi.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "76cf48cf82b18f7f5350209e453e5ad003d7a75c60a64b9c5c5d6db0f4e9db27",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/atol.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8262cd55bd64fc505a660ac5736be610fed712e0615553ae561878f3f15ca5e7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/atoll.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8d3646e048efde88cceddcc095baa34f9a3f3597539f1153a83aae103bf9b53c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/bsearch.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "91d170a3505dff3d9605e241122ba60d0c4e98b0d0fd6b30ee6a726f70045189",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/div.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7ff1bca64c5a9a625819e138ad0de98d3888cf853d5a24d2ea5c2e9c7a0aa987",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/ecvt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8c2954c93f86aa873b7b0c109b18f534291149a3648d13c2e659dd718f35cf32",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/fcvt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "807c9281587c25d5c7481c9efcf8e5e88e203467bfcb4ebdfe8af94707583f27",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/gcvt.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4e180b2129e0484359af3d660505f1ea16972ea41d201ddad063103dbce39f8e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/imaxabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ca8a3f78f746320434deb5ca237abb41f4b13f04cad88765fa5d10104eed78a1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/imaxdiv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "94fe4d29e24ffe9856e0e9e8755229e6ff59ac479699f435b1bfeb5730301cfd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/labs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "78a5995f16e631532914bb5bc967462b5b6a9780f4be68a00b2414503df8adb7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/ldiv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9dfb239a258ea96be56a7f264898cb91d480b4290848c8f97477a162952b5df0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/llabs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4c9baf574b5d64e409b1a0a97e499bec3e6d1ed579cd13ddb39c9094174bb071",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/lldiv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ff228ea90ce6ce6f1c63d4bf51294b41b24363a716dc23b2f25a411758ca2ef9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/qsort.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dc9a8fd43bd2c98c437c05c214a8715df22ed746a2912969eb154fa9090213f4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/qsort_nr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ba6ce7460e7b4b22d70c8d7acab2bdb5d3916f428d50b42bb29e4da5eec484d9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/strtod.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4b1945084cb6bf53a6d5684ca3bfd0c824eab9cbdb2b2fdfc9811fb526dd67ab",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/strtol.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2291cd02a25622bd31de831d7dfaff5c618ed7846b3123033a714188de78e61e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/wcstod.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b2aa59fd169e699c10d4bd7576ac346550e71a8f04cc75e120e71b4383528e27",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/stdlib/wcstol.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ff9bdb00a80a11494d96617ee22774b433c2bfe1a7b4a8c44c120f4fbc82ac7f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/aarch64/memcpy.S": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "1ead3716276e8a58e2e015e89fd565d9f33c10b2bc482c303b68b90c9d0f7cef",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/aarch64/memset.S": {
      "license": "MIT",
      "evidence": "file SPDX",
      "reviewed": false,
      "sha256": "4eacce5e57f178a284fd5a48925f4398d593df6cb2b6f727bb495a78fd3cbabf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/arm/__aeabi_memcpy.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2838b448e4919816242e268c276b862e5ae60e9a30e70c822b7b8b3575bff1e4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/arm/__aeabi_memset.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7a6294ff407ec5f290955b4c5bca1f32994f6ed5a06430f3166071fff27b3358",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/arm/memcpy.S": {
      "license": "BSD-2-Clause",
      "evidence": "reviewed license grant in src/string/arm/memcpy.S; musl COPYRIGHT identifies this exception family",
      "reviewed": true,
      "sha256": "f963aa07a7e5296c62dbe892b9e3e8383a95683bb282e68d75a3c0553ba184ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/bcmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "15cf97fb0fbba4f484ad6bbafdf7df0e6772658e83cb26668df793726f66a167",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/bcopy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "05ac51132fe66be79dce93307ac61cec22f0ffc3dc8e910591bff47ba33765e3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/bzero.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "14afb69ec5a84fa9901f1ef167a6c9fb558701084641492d0433bb7db57e1397",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/explicit_bzero.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fbd2b46b1b8ca5ad1f47476741eb552beb8b12b9dff9ce2a773f747e1ea07189",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/i386/memcpy.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a1521bfbf6345599bca3d01f9a979d7078a49929fcb8535a30c5bde92b7e0130",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/i386/memmove.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a2a29497efa741f200a25b6b4c69bfb8dec4bb0e71556fd9fa4f959709570e3c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/i386/memset.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "701526cab2925b6b7702f824985101359270cf8e38888a79837460e17ab0be3d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/index.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b069d45c0bd55865b451e4940739df7169ebb74f86fd380d46247a732841b20",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/memccpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6553b856b9e76c30705de05e36a2ce42957fd118405fad71a9eae4122b46ef32",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/memchr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9c641c12fbcc6acd2cc18f6d969d9ccdcf11b27fdfb1f47b8804206bbef05581",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/memcmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "826b1b5e84d3c0fb68be827c051f6dc0d67da17ee3a444e94be0e5360586916f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/memcpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1664d565f968b053ac33c5ac615c057a255a5821c8fa510fba61d4f63dee08e9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/memmem.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1a17bb31fb38dac1b7e90f521ca4d2a0fe1b249f15d90ea16e89d9af9ce6bd39",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/memmove.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1304f9ddfc18594f5d9a84691892b9fdaf3be8ecc6d7f365c691abb138eaf74e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/mempcpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "212007d0595d4f08c12aceb63eb688b7526c225b47051128c040e0b1c87b90f9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/memrchr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3926a6c6ef783c440c65f762a1693cc83a53035abfe80059586b7bc7b1e8a97f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/memset.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2a74d9e7f988945e0d691d480b78d77a228da0d2be401c1000637cc879b2c0be",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/rindex.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cd90edee53b85fc917cf326637b72ebd9c01ad465e164dd74f639fa230da4059",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/stpcpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "05231b57f01b5d192d6ac50bf376e1adb987feda4ea79c22248b8bba3d64f04a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/stpncpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "12f0e4fd1005104a6c1200af5b90e1694d75ad0fb2586305b560341be0ef6481",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strcasecmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "825849aa29c5844b47bc932041606189d9fee51fe17d78baaa4ae8e7c7257ed6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strcasestr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f3e15f5bcec5b7ec4b6c71216cc35b27d1600d70caeabad9a4311f1618524223",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strcat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "20d9a630bbcf17e072d3c1bc9081d441b9bc4839b14808fff19223964bee2068",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strchr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "629d401b95d07ddff9560eb5a9cfbda1652caaec273dc6a79013a56b1790af53",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strchrnul.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dbb7756732bb4241681ab2c8e0a1a7953ba5caf21851678ac9034a7f4a616c55",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strcmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3e1793ea2dd358e5c884c4dd232083605d0f6775f7ebe19d03d64fe97068a78f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strcpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3785cd5bc3e08049617db754a3677f7485e5e7bc4a7901102af1604cee290b71",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strcspn.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b66dc7ead73fadbae54dcf2d4a913bf13b5d05dc9ee49961994c2e185692868d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strdup.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1d6181f9220e7189a48900e5f603f113e8e5c3cba2eeccbabf36cf9c4c54eeb1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strerror_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "74c82a1394b092f0626286168947768733736db53b5882a74225cc295eb65354",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strlcat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4ba425ce07aea72e04a9a2264f1c8eee78edc94d03ebe950331536810eb8e66b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strlcpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "30b3821fd755698905bddd3778e390de7c1db9ecf477915bce5a9c781d470714",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strlen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cf9359c1bcee96df1f3a7ef0fb969339b7ed87b202d80dc7e7fcd6d1239b7484",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strncasecmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eccc4ea3f7776772f6234eea193ccbf97040518372e317abe482c025639be195",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strncat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "784dbc83b122671f97711ab6cbcb1ee871513e8d0da3462a8ce267e1367353af",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strncmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "df801c43304b27dcda67f219a7a3ca34a8fb06f4e63d21e8a6bcb36b03c3c012",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strncpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "88301f7a48004250e1833e9155c7d2fa607ffdddca3b1b1804774d93c82acb96",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strndup.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4f3cf1652551ceef6ba415b7123f9de4ef5e39d8a007b7e4262f92249161f77d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strnlen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3a72ef5250b314ca0d8ff0fed2f6aa10c8b2b26605806c759faf0d1a9b835a9e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strpbrk.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4ad60f73e32e0b01b2829dbd734daaf59c7dcd190e1d14a6f4dc2159701c8dc7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strrchr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a39143d07d79906d370d268bb7934a203918d7b7b54bae0a81da277a41bb9960",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strsep.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4836f7531d480ac00430fb9d54a3a4d351ac00c9dc7b49cc698ca3a9137e41b4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strsignal.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d1c78895b1c1b63857ce16fb6a12f26a8fbb73ce6a3f4190f984f8957956c36a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strspn.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "906d82e1ffe26848e99bcc8b3179812f00a8717c44b409c1fdfd24beae2566ef",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strstr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "11158e28318076b70bbaa40c04294b01d02cae475ff72385087c9b966aa14d44",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strtok.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0662e8030cc9371ad91d9520875a0c66e505f80ed0b81f00e8d6b339121bc440",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strtok_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5e0f79b18865f2b79cb4cf0b530d011adb21fb6a780ced952d8be11416d8e7a7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/strverscmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a930674aa1b018d6ef5a256e01cd64639f11b1376d151e6a9c979c2b1eba7d82",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/swab.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "37c12849072e2283498cfd129465be016b1afcf282930e89d382a9e2af859550",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcpcpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "341341c04f069f341efdf219e3b9d6b2d506ffb55a6dea490d8c345dc731be51",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcpncpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d1717f4b871807833362769610bdee91db112c276ec517de4ab610eb56fbc38",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcscasecmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "56c33c815d05b4c2b3ae703588cd25033efe889b5783657967720b70b174ffb1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcscasecmp_l.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9e37e65b537dcd87e3b44c5c1fd9b19078dc31867a55557fae8b210d794b01f8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcscat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2c4567a3168a89491fcc5064326a53182c29b6a98f74980ee0d26618055b2553",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcschr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c9ac14e131c281bef6ab9228ae4e0aea824b3b96c32ed4c2b1a573d7529e7194",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcscmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "29dafcdbf28bfbb0a7bbabd890dbb1e51f7f9a6158df8cab2c0ba9a8c81a6753",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcscpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "300017b09f58f836bb01692e47f58379355f067a10489b5424bba03e61264c6a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcscspn.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "52b2f304fe689ec516f7bec890f3d48bcd2cfc3526d7968aa8ad3a789f76419f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcsdup.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c28d3877b47f4c7df5dbd17aff3cf54ed6f104a3e70844de2712c2ac8e3b91b2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcslen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4baada75103e9906fa85dd6650c07752c1803b36cbdfc1b5e0678c5e3f3223a6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcsncasecmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "30957b7eba921aaa539457b25eec6f7d0346c0f937fe3db9e19575f46ead6d55",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcsncasecmp_l.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "07d393e856e2d1b7d2f1b8beb0af8e3bde869497b4e6138cbe816d58da7597bf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcsncat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "057c4fd45cd23aa34d0712ebbdff28e3f06bc6c8340b22563748795328fd01a6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcsncmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d0a7c4b8a2f8fdb0dd467aa2f19a2474d7d0577cd1400376449f15f829ea022f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcsncpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "891265d78d643167891d8edc56a3f776b2cef59c69c98b87e589da5e70b43cde",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcsnlen.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d566a44cd36402f1b0d04fcf33fed64fa84bb75c2ff5d80fb77da1b70f9589b7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcspbrk.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4ac92b6bf7dc8a5e208d2822c9ac48c030193e36c7fa86baeef3187684ad264e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcsrchr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dd7edca51a38a7343d1a54702f13b968be33477935ef469aaa3ecebfd22ef70a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcsspn.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "85d0c21dd204d5625f33de89d57a6cac4754482b216b43d74729ffec4df7c388",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcsstr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "19fe376f48fa46f416b93cebccf9437a82bbae2bc456a1ef1eabae3950753f1e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcstok.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "73b6ab905b31370d71549d53bd5347dc26884f3a08d90711dc19b89eaea8cad6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wcswcs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "38dc62ed340c72060d7bd7e611c536c4fbe55e127525b4329881c8d5a40f85be",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wmemchr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "19179fce3e85b1af3a798454e8f6d3b9c6336031ac2c74d51e6e8800f07512b8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wmemcmp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0f8b415fd2559918ad4a3a4676d4bdf07609d6dce3d5865147d7ba1cf7cdbbd4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wmemcpy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "22e0f68711d744027f09a24a108c6531d7f1fb7542fab9dded62b059fd6b7dc8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wmemmove.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bd221ffbbb94a7b7e8c4507e213564c0fbaa137d8b21dc4bc3303ea654ad78e4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/wmemset.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6a5005ff81bc21b764a423ef5ebfe378cd8180708f993e580234ef77fb3f8615",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/x86_64/memcpy.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "790bdd75f7736c83ed7a21f8813b20454ead1ccfc49e806a88692d2a471024eb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/x86_64/memmove.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d954e18e94bf276f8117e3bf5d67089018ed20fce837c8f8ebb5bda2d18a8373",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/string/x86_64/memset.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aa843bcfb5b75e232df8d26dab6e5cec4f7123b33bebe655ce957f95f839f2e1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/temp/__randname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5f2a26373e0cfe254bf137d738ab93df967be0cb8ec274b24a16d124699cfcb4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/temp/mkdtemp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f514904b252582f7f7f983118423f99c7b63f3622fec3301674069165ae938f9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/temp/mkostemp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5fc607f5ca82da5460c8c366bd4e4881dc99ba5f8616cbeb0ac22e7c3c5707e9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/temp/mkostemps.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cb459a4daab2956b14c4d980077206b0cd5616d1b46e61c9b3f17d6fee637e7d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/temp/mkstemp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b60a1f2ead92823cb080a3d38d98e7758248095501e2c6405b07723bdc78e21",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/temp/mkstemps.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "168aaad0b93c1f51d0a07e6c77288c0ed8d8f339d65a59e756ce28c418c119d2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/temp/mktemp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "41cdd2537697e3755864cc8bd628d86c9c78af3cefcce8df92ec6fbf568736b7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/cfgetospeed.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aa85094216c8df12c1239d325252fcb423dacb793d5d429365639054108cf888",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/cfmakeraw.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "58b1b28d72cf6565a9221eac550322b61cadf447e6eb5d322022e5a00ccd47c4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/cfsetospeed.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fe65799984decbcded5a15242777258ddad97acdd46e0ca0cc32ae24e4f80a99",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/cfsetspeed.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f2c3681d396bb59fc33fc10336e4917721f2b6009bc3e396f9cfd1aff03692d3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/tcdrain.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7ad71128294a1cd705f4dd3b584c837d1c475a0b5ba239fe4d6d345f9b714a5a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/tcflow.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "734ef1e6fda837b1c26ae41b3d4a0817c6ce21316ee5d9b14104eb3a4be493e5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/tcflush.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d7ff2aff418013e1a075130a6eb302e5f05108252f65d77d09afd0dddbb922ec",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/tcgetattr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2442903f174c86d3340e56626f8619982fa3d606bf711ab9cc2a0a5ae31ee996",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/tcgetsid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "929b70d12679d39f3a427e9611ccadb09704f6ddf1ae4a788b54e3a5d24ac3b8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/tcgetwinsize.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f6f98a091673264c4a3e2685a2ea1dd7ba0c16b882adb8e056233bca108a1367",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/tcsendbreak.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4e4199af08c86ba10a427173a6b13d13ad34fddcbba3d3980ba85bf287ac263a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/tcsetattr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0ddb0b03f3d4b9ba495009e2c45341ce0c46d5398f2d15de494f17fb2bf65033",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/termios/tcsetwinsize.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f6d3b28a6e00aeee8dfc290871ba890c6a0ac35735aad74acd6ecea38775c3c3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/__lock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6a0ff64f760ead915f4fea00cb4069052eb0753b86478bec642c435d4a38b551",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/__set_thread_area.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b1c5bf1f5cefd7d727849f9ffd7125eb71bc1fd6eb5a8fa741a873c75e0e0e1f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/__syscall_cp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9bf39f2e3d932dcee04e145bc7fce93f2f6908d08f3a0512a20d642450c437c2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/__timedwait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8171d93c889f41456cb50647c482bc0e6d8896fc71f759adf86525015fbe4d53",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/__tls_get_addr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "86abd6a68af64e4fc1eec3580d4c6687c906bdd44f6ce393aebf5274b0ea4a44",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/__unmapself.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "293e42bc0bd105d1c358165617d41b3c65aadd35930876ec99330573f709be60",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/__wait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dcd6cbad9aafd635788749c407ac13e111c2ccd854cc9e15d271167daa6f3151",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/aarch64/__set_thread_area.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7a0e9b3afecb9d0d5e02d07994f402a90f2e082209ce6565f4e0cdd03721832a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/aarch64/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ca4db25bff4c5c063fc5fed3e5dc609bdd43acbea43816553dd148abddde171f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/aarch64/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f3bd47baef722642e57d222aa601c00f1f6dce1d16fd363437071a6c4c222b2b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/aarch64/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5216f39b30b3a5ba66cbba9b1d5096f76de744110977d6be84b08d5fbc033a53",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/arm/__aeabi_read_tp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c5408d8e95479357213f718d7a46f9ed60fd17dd9b4bf078ca8002feb07c1db9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/arm/__set_thread_area.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "92586b6f57c3143b2ba44e2bc80937f27d74517bc736eb01ddd7915f08cf0806",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/arm/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bf47c7ea981c8149f25930573f142db2f2516b7b1983569c409b887393c3c96f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/arm/atomics.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "559cd57e0ff1d2a519f428cc142c2a375b20d5f9223685d3f599f6e8f694763f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/arm/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "77ae8303099f06d5a04ecbe020a2f7e02043e5d98914f632d12b6bd4df4a693a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/arm/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d3097b7340aae58ccce931e883e27b0427779c00c4732187ca9321fceff6a2a5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/call_once.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2ba2643224915d7d26bc5623076aa1117b9e52cabf376f09c586597bcd58990b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/clone.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2c0fdb2394e1dc62d029c5243618feaad438d69a35d9a6706dd4f1d4db1c0749",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/cnd_broadcast.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0035c1c91877c2102711fa7428f14361b8472b4033809cbb37ade12702318fff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/cnd_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "131c5ffc8bdc6a67c990090843dd11723715d032b5773f991e073a0835fb7b06",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/cnd_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "670138c6ed2512be4ccca4662c5b4d7b07da87b04d26e11c8625f804514742c0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/cnd_signal.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b2f40a604a99b82e7164c8885b4dc40ebf622af937c2d8bf1a2f93a17c9e8a37",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/cnd_timedwait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9d8b67e5adea4908c33093598773d79b4c137791baaafc0e5d5250dc39d585f0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/cnd_wait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9fa22068185eecb364d9016f18cfcd81ed22f01b1113b3f2f24bc0fcf090e164",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/default_attr.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "99be8ab4db8a5ca9278af138db6b3bb7132170c3715f82628acc1d772e3d2680",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/i386/__set_thread_area.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "201a81dafe66d7f72a92e3d43d0a475850bf46b2d62f62f9b665a7189f5620cd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/i386/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fd7b5733d62c672e6ed4b87c6f168e415313a7283641ac252b42928a624736ef",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/i386/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9f3d433a6da937b373fd2ca83b7f83de2335196cd7492500d423c97f1ebd9476",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/i386/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "51fc94a53886df004c85979f5effaa54aa3a72000fc6f24a3b60d8f196d9e093",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/i386/tls.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "294b59c2056dcae03d2ec43e4f592c71ea7c4df3f778b108a0570b55fc5575c8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/lock_ptc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3d5524788c9af1bbc0dad76fab254f1bb43a5b046684866ad8c1e2d0ee3ccb5e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/loongarch64/__set_thread_area.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5f2a9261998d9f54d56b232873d91b870fe3827814d53ca0a6677b4a7be56c51",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/loongarch64/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eedd737c533eb18adbfe7dcbcf1aaf27f06b3b433e89e99e92fc56a93b412e17",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/loongarch64/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0d353b9fb4534d7d6a2b8e36817f2a84a8b85fedaffd2ea8817b5b0a03cd60ce",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/loongarch64/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5441f05bc9bc41c4a1674e570acdc90643b08f6f027237faeece5dc532b0692d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/m68k/__m68k_read_tp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "951bffe1b24e450ccdfe7cad7310cd386ee3e9948dea2d9a8bdffe87823b23b0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/m68k/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb24a13eb2e67073c8d1392c2cac3eb59d24f15e53cffb731ec9db532c48d7cf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/m68k/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "812c25ddf38f6b4091c2368055e39f0aa8473a96c86bc988611386bfb6ad2a7a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/microblaze/__set_thread_area.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2991b07de8cd98b45937623a31314a0d12779749082aedfe474dc9e955b03e6c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/microblaze/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "abca3995ed9a92ee1342749516d1e88ba62c0a8793e3cb3fdddbbc02d86d9fa7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/microblaze/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ac479a3895417a9f179408d52f9f7e741ab96f34bcd0560b78d884bed8a866a7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/microblaze/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb402170f5162c0dbc05946e1838c6f33fa20e37b39dc1f8cd0e99abf68a6f70",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mips/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0e43b3f4b33073a0f15e0ee17a4e4576a4aed90331f6b7d323a0c11ea6727e14",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mips/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2ff663c7bb8c1af35c834ad35c27733de5d72957b50d4d086da8c52ebdf98afb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mips/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "57aab80c7d27fa1b9592c92ed9adf70658ace5dc8b245b0bccd6ea23a63393be",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mips64/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "24df44b6f519cd7292b9c80041cc7b41fb7def4d3b543ba85c13584bff4f3c4a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mips64/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "98448d92b63d0b53d0ce936a9aad8f63b948414a13513b4ba4583f663a626b69",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mips64/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2bba3e890a25b93f336ada4f07dc50d9301e84d0f8c85802b9f55c058ae51e76",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mipsn32/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bc6d26cdbbc66afce51914cb0ccc971b6d282cab91105d677fef40664708d6d7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mipsn32/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a377f7ea5631b0ba8c31342f7e315f1476c82d603d90932eba83577514a0b149",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mipsn32/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e1132dc489ce6d4cff5b90bb00358e5460e5005a9172b66d4cc0a8466b23c1b9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mtx_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a165d2fec542ba2753a648a5d4d7130f37d03de37024ea4e5f30853cdcaac9bc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mtx_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "36edcb31e25c196eecade18a509351f66d84cfd4aadf041803be9b061d8b1892",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mtx_lock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9e7a0765296e65eb71a3ee7b3277ae613e884fd1a34be69e7cb3b6b747d2e9dd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mtx_timedlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d0febddea645ed8e21098a61d2a5879377c4f62d5f147343e9a325156ad0bbf3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mtx_trylock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6cead3b6a2c28fcb5de6b60e6a79e431366151c5078a96decea7c4d9be5bcc3e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/mtx_unlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5119b40440f1e844215fe45b023c625bc634ff6b96c259ee8baffaf63c23b260",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/or1k/__set_thread_area.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c2d9d308aef236c968f2bf0052bd6acf9dcb00c4291a5039910999e602e2cec6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/or1k/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "15fcdc5c787d023a5e8665149af23f81b3cd2109f7ebe2f9cdb831ef32e9dd7e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/or1k/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d5e5fb2a58f14e85b6ff4f936ffc542da2c7933e8cae909a52e2fb42ed3d330a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/or1k/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4aec894c901ab53fbfb13051ecd34f9e0a9ebaa6dcc06a8309a6117aeed3dff8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/powerpc/__set_thread_area.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9aedd096cb8197d09a50d2a007d84806c4ded07a86abd93dfc9706be9a606c16",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/powerpc/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "170e4ec9596786f034bc20af08bb73b5dd711c660dd8b437bb7b326a722afae3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/powerpc/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "32c438279bad5d6b60ff20b88d59b6ac7b6efb0b8d3ea96d3a25650cb296a9ca",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/powerpc/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "140225046d1cf335a78b9d64c09e47ad9b15cc04211a2ad1587fef0b445c326e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/powerpc64/__set_thread_area.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3b10cff3f3f5199ea950ceaa1dbe4736913d06b96e32b33dbaf0fc52451d36b9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/powerpc64/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "170e4ec9596786f034bc20af08bb73b5dd711c660dd8b437bb7b326a722afae3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/powerpc64/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b189cada1fe004efd8047855469d623b6a74d2f1ec1d06569f8d1ac963278984",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/powerpc64/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a068955f6fbe6a6f1ef1ce3040379da138da19f89da99caf56b476d3272fa522",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_atfork.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fd25a7f7ddbe5e5de3439d31b01c3d4f8e9b8bd7a844d2c55ca8280bb22962b8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_attr_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "45043b25fed46f852daac89685ecc10ed17ae8db848bf8d1baca758031d605eb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_attr_get.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b1cf396094b8e276571e81b2e11d27f5913dae81837d565f983bc84c559538ae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_attr_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e78ddd6cf0ab1038ac2455f1a26b0c33208ea45a8447db795a02a040928469f5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_attr_setdetachstate.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e00ed158a01c382124f43622e1967f293bd2ba99fd8ca12d3c7507ef09755c53",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_attr_setguardsize.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "51f6383d12992145ced1cfe93283d535259aa99b59595ce27ab97d75cdfec6ed",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_attr_setinheritsched.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ce2f0c6fd7ad6c93359e789c317b8cc01c517d4643bce906d5a90ed2a1915992",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_attr_setschedparam.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5c6e5f58c80d80e6b50cc5ecd1d26ae3cfb2112782d3b67191d2f9d7d44f31db",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_attr_setschedpolicy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6e14dce42ad036cf9ed43e99abd47a52015edf0b3066405bc528ed0aaa3f0d96",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_attr_setscope.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a6528c6c38d6c09162a1ff369cec98a8969f49e3087a4775d2872b06247b0c06",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_attr_setstack.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "83a0a745480cc4c1bb3a7a9c794093fd78c81db37b9188cd631ba093689ca540",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_attr_setstacksize.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6c5ac35724b937f9b09d62f7aa0a4ff7a53cc50cc633c84df48f035d82308662",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_barrier_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a6adf866b5c72d4e696faf907b9cbd0551b1b1e2befa2c366ceaee37c45fe0a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_barrier_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8d664b4ff27f9a404bae427376061136dd4130ea18b7b087584f4524688da124",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_barrier_wait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6ac03090d9f07e17695a8717b793c9599e3db21f1ef6860384a513d70f32ff57",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_barrierattr_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5e3c807cc0374ca65a1d89d3042d31141c66ff7e36eefc015495afda38d797d4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_barrierattr_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2ad0a80634ccc89c6c409bdfd54c8b6a46608f2ee359f5746d78b234a151269c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_barrierattr_setpshared.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1b3a109056c2da032f16c38c8ecf764ede5c703dcf4244f97cf403fe0125dad6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_cancel.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aedb26402bbafc18e00129040379d906f9e391302e41752584e3ac1ac3259fb1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_cleanup_push.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4ba7e36f2f9a2109b21b6788111407d6c33f09bb87c19f89fa3ae39bb3cd2455",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_cond_broadcast.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "77f06bf070fbcff36427ebb710150a66f97be8cbc3a7e3789ba824e7a121ce28",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_cond_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "df5536a1490a6fe6aeddc85c113b4ad85e719f0c320e04b9da099627f4b62de0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_cond_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d43dbd4ec6bf071a83b2098f4b3142fdcd4422994027c3c77e502130f3f449b7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_cond_signal.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ce64c3423ef7a8dad0b9e86c330e9c344f37791adc5cbc59f82e275745c045a6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_cond_timedwait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2a3413f7e63a59bffb4a5a9d32692bb5f16554e1356318000ce372a9ecfbb4f8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_cond_wait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48f47766333cc87727e148cf2c081b8e1ffb23d2a9439e5c62237f8da2ae0eef",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_condattr_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "61a41cafedb55806a931fb106b3dec257ae7f730a28bf01a1acb3db5b559396e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_condattr_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "05e830ca0721c9926aba95d7d94adce579ba5e4968dac4e579bb87099bcebf51",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_condattr_setclock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "25889165c0a2bb3ac0abc7bbec77eb67d0adfe006e8578129d6fbb90343b5e9c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_condattr_setpshared.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c9551015abe1e222ca98969cd52b4baf40239f0a6bac153805845ce6fed728ae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_create.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "48c232fbc6bb80e0c2cc27a95b22b208274aa424080620c078d130ece02f6dbf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_detach.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5a9f697ddea72d943b3a5dcdc7117eb6c67cb5e531ca31352a2a4bb12aafefa0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_equal.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a2fe834d78a147f6a7250ece30ea74913d8bd7e265a8fdffcfe3a61a1004d316",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_getattr_np.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bd73b72d4f93ba938d4bfa126ade19d15b0c08327149662de19312ae7d8d3bc3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_getconcurrency.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c325ef5c631c589e5b8b094a1f636e4d2a8a5c30af06f83cc89316b137048e11",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_getcpuclockid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "77faa091f68b29c73d729fbbaec08b85348f938dceebdb5aea119a6e58f24eb4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_getname_np.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f2ae1e477e6ad2ede87a8a650092020d07efea3a8a9fcb0782ecc787c28f12d5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_getschedparam.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "68c4c5f732cd30df1a89d517a528865771ba3c3bda174952449c041d2686d1a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_getspecific.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5b0e9479040a4a891d021daf202dfab5def79233ec948558eaa3c36fd0203cf7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_join.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4032ba942c4093200996edd5ec0c9637124a2e15ec8391ee0c01f1a834c056dd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_key_create.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ae53fb6c10e64cfe05d2f69d5d202e79189c4061efcf1cbc7d07c719dee1c5ba",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_kill.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fdf8fe834b9bdc90ecfb28eeb54bfedf9dba92eae17b052b39a56baac2d4aefa",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutex_consistent.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d2abd2bd6c0820310551c2a7fddab855de3b564f687918efffdb97e027853db6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutex_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d86609607ceaeb32d05e42d6f46f372eb4df19ef942a36cf9b3f9ae1b08b7600",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutex_getprioceiling.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "006e0b039f1a631415ad77a3c8465c2a2a61a543612c3b793e610d8e6a85655c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutex_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eb50e7c22bc070e65f8ad57d3b33b2cec28df4a544916cd0860567ce3fa75095",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutex_lock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4ebfa08d466b5981c2319f75481d52a3f6e4efc279c0eb802a943b6517d1bbd8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutex_setprioceiling.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8c5f6c7e4bdc7978b74e463ff6f8eb02922926ac8588f1a69df0b69a2090883b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutex_timedlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "22e02cc72f5030ba0b2e79bf8d12eef2657669ed92b88f4eb753fc5f1468f488",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutex_trylock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b980d28ac9bfb9d38c888ee54eb57fbdc9e88866dc2b23c580a1b428d464a585",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutex_unlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3eeb18d0104cf96768f708cdd765ff45ef8ebf1edcedc70246cf518a34bea49b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutexattr_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0203d157e1358aa41353a75dd1a3f406919bca54de93e8b145b4372c3c903bd2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutexattr_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ec1b86b65f81da30e01c777473058e0014258f9042c17c74dc4aff553f30f836",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutexattr_setprotocol.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e1734c783e3f52a44bb1549d7ca731332b33e0c9916dc4e3599fe537a630f1dc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutexattr_setpshared.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "726ac9e871184f617e1142a4dd9d86aad35af09c29b99f2a8ca0e505b2c23505",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutexattr_setrobust.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "400ecba5257a9eff08f099193b07c5c0b01627a4a202ddaa556bcbf90938c52f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_mutexattr_settype.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "382d865084652de4ff81b29a36e6cdc97034124bcc31771ee91c082659139c40",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_once.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5a72861e19fac5033aa45dc443e2aa3fd72f31614c3756eb689c3c5e69c082af",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlock_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b17ff09878f097afc3cead8b9aa7b70686dff98233ccecf88b49905d065fe5fc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlock_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb9d07e113e5eabaec35a1f96a1eeffb84c9429d9df698623f8bbe1bd1700300",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlock_rdlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "64b6258b486b305c22504fc78af8a4bde4ae8765bf0cfdbec32fa5f5b05db4e6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlock_timedrdlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "63142ac776ff82d0736f926962cd5757604948ff0e5eb77b2eb50a10153c2a2a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlock_timedwrlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "32afcae34f55e92443c3ca54282795b5723b8d9e86abb608b54471865efb79d1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlock_tryrdlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5dc3f7495eaee990d4a2c0b35fa8f7ae512552ab9a8be4593a38b49fb5e5344a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlock_trywrlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6390f4efa4f14c17daa2cc946f3223eb3c3a8c30d81a33d1bb21dd3542652bc5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlock_unlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9cf1b4b79278dccf4ccb0b1a33dca77797c67b397c723f8695b7fefaf2b816f2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlock_wrlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bb40b9e8501a878f29352d6a2f881a7a41abc9587fc690712e8ebde9d444e398",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlockattr_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ea7e030e826c0c874f54c60f53c3414b146fecfbed5edfb35902696d47d643d6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlockattr_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cae088966015ba2d46315b1dfc8c81ccc938bf7b6aefe6d8d6e9c5586ab5bc3c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_rwlockattr_setpshared.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d7e215c09bf4c571dbe8374600b177c9e71071291c79bd454c1f4beaf2ca2389",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_self.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aaaa2602892e93074240ed6017c4c7c1a3fdb65aa69fa975e6e89818ea2fc1f6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_setattr_default_np.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "450ecb248beaaaeb132e855814ebf10b784ee91c601adc36541e731b21dc660a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_setcancelstate.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1ada511c83509d9c32c768ba516b544ee0d6c060357d90d904204aa1af040e78",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_setcanceltype.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "70edf4b348b769b76e25648aef47565316702610d1b634052de69edce0c9b379",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_setconcurrency.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e382b2a96fe17c5c9da0e60059d355530b072d68ce203d609e89eab1fa493ff6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_setname_np.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6e2cce860c29788a370cc006ebfa66603c40074f27ec43edd6c6fd1f8acd73b8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_setschedparam.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fbf484e00dd447e2b3c41b21b63fe83569a9d3757b1df5f0d2c4529444463158",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_setschedprio.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "00fd2964a36b74e21c7c4ab0a7b0a6f0685bcb7dec33b03753f37d02678503a5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_setspecific.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e588f3345a6c8d636fae1b0832827474c74c171fa3dd7861b2a3e5cbe87b5520",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_sigmask.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a08decb52c73a8e01d47f1ff8afd9c18e7ac942a66037aba5402e5daa387b079",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_spin_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a7ba74bbc5721402e62e6cda869cec1a9669187b9b81aef7f6c513f42a8f12dd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_spin_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a2a6ee9331fb581950c658224ae12f2378b207981a46118f13f44874d628a94f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_spin_lock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8d4670e8ab8be0921d9d0485c8d9fb4f00182cff87e4d5ac6d2e811cbe58d9c4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_spin_trylock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8752be115b62772093bec7bcc7a318dc1dd4e70fb71c9ac6f9a5c726d72db0d4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_spin_unlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5405d5a20d6e3d59b554284c943a7053b37fc1d5970d819ae22475071a785038",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/pthread_testcancel.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7d2f67295f5ea33d5840400f2e20122448475c2bc9b07d218e65f243afa6efbd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/riscv32/__set_thread_area.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2dadd1139824f6094c778b6c7c93ca0d5e02dcd46ad944ef73510f29dc3b6561",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/riscv32/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d82a7681cb8f55b9d54548de2b4c54b631d069c2e70de87254b5d33e38964ca",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/riscv32/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8103b2b1dd32be07f638686ec659d9d5439733b7b199fe322e204c5e1373fa74",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/riscv32/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "97fed49846f35904faa0332162c33abcb67193c80e62eebfdf90457b41ff04c4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/riscv64/__set_thread_area.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2dadd1139824f6094c778b6c7c93ca0d5e02dcd46ad944ef73510f29dc3b6561",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/riscv64/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d82a7681cb8f55b9d54548de2b4c54b631d069c2e70de87254b5d33e38964ca",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/riscv64/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2d595b4c489150fbdad8c4544b122a5198295c1cce223d5281bb4b14f3edafc5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/riscv64/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b48b3cbded20744eee7808e41701f0653deb4574cfdcae2afbf1c36c74025127",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/s390x/__set_thread_area.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ff536eaf4b4455a645b319f4b88df1f88942b98148008e4739bf4144f9dd1d2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/s390x/__tls_get_offset.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1562ec0c03c0de067e4e144b6b433b147466a176cc84b5448600ad54a950bcc7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/s390x/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef03a0eefedd981008b587d6e4efdf25afac8e625364889117c6a7585997862c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/s390x/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cff07c6f5fd1332f4512c8f3b218cd31f513e349d27b190d9f02e43a4e6d61d3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/s390x/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3a2083edff5cb00105a9816102706ef88876b3c2a4f43948cec4ac18f380ef91",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sem_destroy.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "eade312e29b51a9812394f876088f60548ec536ac45a60fdaa1ad026988e5c72",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sem_getvalue.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d7cdca7fc67ba76f69eca39a169f24531f9e234bc29c42bdf4cdb7c085c71233",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sem_init.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6d651e16322418b8c9659a7190ec326a53a64751931a03ef38a53877f11761f7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sem_open.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "28c7592ec2eff63b563992c4564b0f6daf920000e6d7c6e3f0201951372ab903",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sem_post.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "382ebcbf42ada882d5d8f067e9dd397f621cd197f0dca8c41e9f35faadb086c8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sem_timedwait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e013e5365d6b3f4bc1a9dbdf48b63ed46b46681c1c84fb008221e20ca28cffe5",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sem_trywait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8b8e27011d461c4b4c0108cbe4697ee7fc338c34939122d546f99eaa35febc5a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sem_unlink.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8138760c707dc45b4d91366b78f79106fa863f8a3a5b57788c3491529623b208",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sem_wait.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2662deae88df26b1e4fb2f88b67f7f7a2ce671b863153be76b928ee927363bd4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sh/__set_thread_area.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8609564abfc4eb0bc1d731f69c8b0459b515f4153ac37ca9b35db3566efdec9e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sh/__unmapself.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e37916620a1cf60b8bb7d7ec5d3e96eb22812dbd975afb25fa3b598e19e8437a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sh/__unmapself_mmu.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a26ad97456d2602acf68928df4359ddbd40ae8d31f75111be24bb5e2ab7e8cf0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sh/atomics.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "46bc0e8cae6ff26496de161ef7bf2084ae443910caf497d403d8541875255e44",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sh/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7f54576a2d7e751c2a627d322c42395382122d3a166a0d4ccb2099f94a2cdac8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/sh/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d4090be7741bb87f40fbd73465ba636e077959bec9f455e76c5aa7171dbfb736",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/synccall.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "220dd1bb651710e4206768856472e9853a8ab4ba25eb2e6dbd3c1cf6607d3c3d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/syscall_cp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/thrd_create.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f32301bd6559545eb15a8f892f058dd09bdbb3409c776b1baf4ee7be7431538c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/thrd_exit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "efda8cfc6482a40ab0098e81e72ee5a7c7cc23d3fac2f878a04601575ac86ab7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/thrd_join.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "12f880e6ade406c7605d88133f2a31a5f68e1c7202ec36fd94610c3e8c02b3fc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/thrd_sleep.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3322d96b4eff9238ba6a33ae28826527317df08b365f15908a19faafaccc37d7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/thrd_yield.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b2a25a0e1ef2d5ea8a37dae2f5dcf8b89301fc30734303429fed5f297364cd67",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/tls.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/tss_create.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8e263dc0e9d556eeefb0e42b93a6a39f528d9ee23e9e1b5c2db207b928bde000",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/tss_delete.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "852493bab261586a977fd5371aff2f4ed507bf8de82ecf0f006412ae38657d4b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/tss_set.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2dbc898eadabcd478ce8028a0b450e47f02f454d5d66de220805dbd45adcce23",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/vmlock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "03cea690d4f01ba8fd88b869936d64a88e89354832aacec33bc0fb9211b87db7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/x32/__set_thread_area.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "caa8ff84428a49714f4dc7145f7cb22a7607e9ba90c14200b660582fa51fb5da",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/x32/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8e81781f37f871d82c87a1afe4cf690aa0e3ef2574db6a0e99ea99ea9f551bac",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/x32/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1fb937004e6d06a8c87170873932e2eebf8d05df59aa4adf22db7fc849d4e0da",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/x32/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3d84c844e6a26b934f80fd35e0c7d814b184e489fdd71cd95b176b8ed15be618",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/x86_64/__set_thread_area.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9a6299228be5f8f467652263e8f98c1f9ab2e0937243589b8c5642f0ebe3236d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/x86_64/__unmapself.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dab063e96f4c9874892b39545e3ea02cd6f6e71532d84705422bd0a8ad62eb00",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/x86_64/clone.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1046d162ddd8d902a657b8774bc9c0e8f029c24ea6394055b4ffb0a5c39d39f1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/thread/x86_64/syscall_cp.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3d84c844e6a26b934f80fd35e0c7d814b184e489fdd71cd95b176b8ed15be618",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/__map_file.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a11b16b64f607d0344278f09c059150fd3698306d2f85c121a3c8d6d88b2834d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/__month_to_secs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ec626ffe4ac4521d7376b148b74cf6eecfe17142e4a1daefd18f9f68c4b01eae",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/__secs_to_tm.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "36562b874b867912bf5368d505a6402244fab067d5fdf3c905904d225f3e3d06",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/__tm_to_secs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dbba28fd7ccb3a774b50732b77d675a3b5b6e4a48a7c713bd31d625018be88c1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/__tz.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "36b2f947da983c7420cf922ebead479734b101be817213fc04c12eb7a960bf3a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/__utc.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c3ea0b7f749e684755a005fd7d478bc80c43cc3db39e9dcfa1f58564d2d5b703",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/__year_to_secs.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c11dea580c3810de90a2222c07bbb0b0a127fb326b60ed92e4205bbaace999f1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/asctime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "17a307e8f0692f09a9266a8a9abf10cfc2c63847ec5a9a7700530e023023469a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/asctime_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ddf7eee8be1f8ed310a2b20fa88f65b5a98210adc6c12babe1fd36353d5316a3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/clock.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9802d9cfeb49e2c2f02d51b21721266d328af56e299f105a375b1fc870737266",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/clock_getcpuclockid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c7f290b875176168dcb84c22c725f447ab0037fbae066bf8bbc958e4647fb1e2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/clock_getres.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8b50d9ad7d200e8d9abbde23ccb0947ec8de95d663fa4b4a4a4ce60050bdea9c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/clock_gettime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b767ffab3299d29ecfff46807b3dd106ad99d503de7f853733ac592ebd51047c",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/clock_nanosleep.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e4ee1b947194e1c32a9c3a669cad2a64010b98e0ef2b23c39b9622abc7affdd8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/clock_settime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "785dae6a37a18afef3a7bd3c47d2a29457a0fcf0ba885c25ed32d8676b935985",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/ctime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ed504f63339be57b6e143d1d4df3f4c1e13555c0127af124a99ca7077d978b84",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/ctime_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "53123b650dec7193e1a4c855b41d051277c86c1f5bb212ec2a7d75d951e659a4",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/difftime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "db4ad5923b27d68b032d37a0a1e02f023d295e83bba2aa0b13135460667b985d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/ftime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "83add494824da21171a612dfaf0b2bb72cba2a6eac047ca292fc745d20b5347a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/getdate.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "be3183b8bc14d6163e0a96d468dda5c60ce95d21a349e85c3ca2a832a9393d43",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/gettimeofday.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c531bf32b9d305808ec78e699a29415eb63fa196203bd0a6d914f08018c04059",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/gmtime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "11225ec9f85979a515551a23aa89e761a2ddb291628e68d7c989b69c9fc7c77d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/gmtime_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c9d54a7acd47b1f777da4a049eff55786c755bf9ae643422d9f9b614d2cd0fc3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/localtime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f49c8610cc848d1d96421cc5800d28a25cbd7671d65b492938f404583fcff1b7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/localtime_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "dce838262d6adb8a6f1ced91ea9c8c335514b5836b0acb2b1c0e655ea45ec022",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/mktime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d51e48e0832b5eeb2cffbe7b774edad3d61f71533160743b63eb351db5d97fec",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/nanosleep.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ad9738734680a61ac941173a478374a23f9bd2297336d3013a35d51e6030ff7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/strftime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "89d63a7d0eab750829a12dcefdc513cd3cee6d7261c883df08f630ead46e3a51",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/strptime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9d3eb656b897a82c3b43a6ef973239a014ee9ee89361c1b308b0a2429a4766ff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/time.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d10837980fcfffa1bd4c7e6f3bfc0904ce002f9ccab9b0458fe4aac6415c2c98",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/time_impl.h": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "266237304c1524f9af6d2ac0e85534e421da6be35a62e5f0c47c0501e4a2e013",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/timegm.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1bf6510b27590ef41e9cb181cf8fec3e5b6435f3e57127d95053237ad1a863f8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/timer_create.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d38fa6f9e9a1620f01affb24e177a7c87a7d7d46d4b4890e25898481b5db3dee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/timer_delete.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "243eccd2a4e6a7ea0d5a9844391afe5ced55d10fb26b6d80ef18d051ad7695c2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/timer_getoverrun.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "770835d98c243629d551d29c9acc9950091051f82d9d4d5181f3cba73d681e57",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/timer_gettime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b5090c6f60819698238f2a53fe69a8438c2d2c2b46ab5871254ee572626e59db",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/timer_settime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2c38bce39bde91ba17ce24313be92bc37e8201655c6bcff6b5dc3ccc00c55973",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/times.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "73d2af2dd7937f038f553d5900d5227c1cf6865558621624ae430c8fcb6d034a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/timespec_get.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "166172fc4bee57193d9f5d4017d0dec1db2e351340c01eb53087f480b1c85d33",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/utime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ae94674bc9930851e8e8c4893ddd979be97f9c3ac56e26682e5bd79c3b88b90b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/time/wcsftime.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "895d612ebf63998db116fe78ec867006d0172b786b6c5bd364c551f0d14667b6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/_exit.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "020b31978d29f1c6dcfbb349a92e4c7cff38623dcf556715271dd0a825f6dc9d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/access.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "35d4db9f8d1bca35a16a13fda70de8f072a98412e704eabfc55d227432b25504",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/acct.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "11684bde59db73a7d6563a63708fdb868c5a4da4575add6563f28a368d97ea1d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/alarm.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "df4fdca5c538c12a86778f7e7c4cb91c1c7f3f39221e0ae4a47132c2b8eb4b61",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/chdir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5ea9969e788215ab892eb73b8fdb1ff3d8352cbeb024ded853b6ed72219c8abf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/chown.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "576a0fb04a9989d8981f30bc0f14e852baccfbd4dc42aeb179563c8f86ce7cf2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/close.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0a287fdef55394bdedfafc924efcec2d27e584a252cd2c71553fae0bb8ec9672",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/ctermid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "24c7aa15fa9e0e2369339218e55c7e481b198ed213e50dfa8192736b115e9186",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/dup.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b98dbdf4a6fb9ac81aafaa3bc31dcf2c6ebfbc65e864ebee6862d39341a1fcb8",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/dup2.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cba463e4d44ae7e9a388ba02ea785dfdd66fdd660456efde7e23bab4d93d301e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/dup3.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ebe3d52ea96ad1f810e1b6b46d8aaa896925dd243936c5d3bf5d13021d87aacf",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/faccessat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4073be36eca0d929bf4bb6994c5a0ab1c01054a8ab58fbeefd2f7b5fe3157046",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/fchdir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c9af2ff1bd5b32807ad596d58e7f182ffd4cfccec669cd2150b2211a65dbb27b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/fchown.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3163a70232ff116d15400054b3055768ac4b3105a0817eae2e3212bd763e65ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/fchownat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "60dbe117e963fc09fa1cb7103d60faf183949ee9b60b5e8acc0077fcc6abd3bd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/fdatasync.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4a418dee81b3a471730725a7acdc0f27df067a3667c3c86c28be49084e3de027",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/fsync.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "260ca42e18a364b8fd0a2e8ce1a35b73ee1e7657bf2c1014d4de760f855b78fe",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/ftruncate.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "696f38df3b1229ba9378182c200d324cfb97e4d7b0000c53cff6748ba2705ce2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getcwd.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7101e9ce4e6f16a313deab6196ce8f04ca70a0a060d40a7c5b79733e03c2bf23",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getegid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "efb42be5312fbc0142345beacb599684c37e030f4cceac68feb1425e9bc5f153",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/geteuid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d2bccdce936a7eb90eb87d3d2b4a2bc050b28a73e4aa531623518eac4ac9c137",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getgid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1dfa6f79608601bef267931b61864ea09f6e57e321406decae16f087f3584604",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getgroups.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1125d5d8c8abc645fddf3b02338d4fed8e1aea1dfaf3fb9e7087e98172be427f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/gethostname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "40215d3eb5a5d944523fe969d006d2d162078f1eff0b70b94a0eda3990925f35",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getlogin.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "00cab271e92ce886e5e74026af2ceb70bd6a7a8a33ea5e0cb262dcdf06240252",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getlogin_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "76207872b13922ecfb5ca8f17c52ddd6e44048b3a8250429e2a9b2946a584d5e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getpgid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e99ef4b8ec9feae0fb48f1144e797ff26077ad2604d3e689b88446a0a1168c70",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getpgrp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3a8bf0f553b8be229bd5b7ceb182486c3400e54364322a1febfd9d66386db7c9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getpid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "17b3add7a6d6f26d1a97b627bbeb2078a9c863d57a74d0fed2405174f3ba3b3d",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getppid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0b3bb03f9d09f4a64d07caf6bba69b57d96a78a33dbdb219f02fe303be170cb9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getsid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2ad7f44acab768c2dec0f8d8acd791e5ee5a3a7a848ec7581c98fbd2468f3762",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/getuid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "cc4498f9c63fe24093f8f4d3ef3eb1cec0e07a312d22e5dcb0105a5e305664e7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/isatty.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fa627211f092963980d623597e5a9fcaa976dccaa359bf33d9ffbf86fcf289c2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/lchown.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a8a1bebd2dcccda500e7d44508c6c52ed7b722f08c706f36d61d196bf4406a4f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/link.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ec062b7dd552c03934f156ba3c02e0806b9b6112c3e09a1eaa53f5952492629f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/linkat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "7953e796983793ce40b18c68000c9bd7fad66a74f342308dca2f81f01092939a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/lseek.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "aa3e90b93e192921f7ef455e60ab9e9f68677978ab0c9617912af3cb19578771",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/mips/pipe.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "984dd77ad55e5a5f0bea249f7a8f68727e82b13dfd1f62e512d65c33cce21b94",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/mips64/pipe.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "99f9669f6197c7b34f5953e16d3c8d91d858fa4c18942ee1ecf184d4e9b354e6",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/mipsn32/lseek.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "32e48f3c7c44e3250d1bb0b5668c4b03a67717c7fcffd2f39649ad64de2853a0",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/mipsn32/pipe.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b6c4fb4a25f451043c432349b0246f13e16e62091f70006406d1b994c5c0c9ad",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/nice.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "95f992415b2ac41f2b6f60bd1c1a997d535c042562cc75673779c0511d08706a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/pause.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "2affd94d6b5b6d4926a74407e4ed8bacb1b66555b74f69298d68201c63a80e68",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/pipe.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3ca3d2ad2511ee4d62703296643513c6e9cd90426927e0128684bbcb9d6f1e6f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/pipe2.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4eed462d9419cbaedeea23869fc24cd764ea5cdca6a219ad111a0c35a9a5d919",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/posix_close.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f64372916cd153820c807086850f4d3690421058d852305be274abc551789b30",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/pread.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5bcf66862af1a495893d48b24ceac655d469c04d10475635666bbd57e5ca71df",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/preadv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d94799b0a93bf49a7ad83f3300c0f1ebba130da62c93a03d066e91f19205969a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/pwrite.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "f817c3122957329d0fbaa26a84df3785ff4b80cb2002268003cb10bfaee5db04",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/pwritev.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1d9e003f7aeb66cde9f023aaf2c4405e9a2c5f38ca9f8a69404de45f163de612",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/read.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ca661af47db6b1484ba1ca74e0dbe80de784597dda0b853f79d5cf2b4a74eae3",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/readlink.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "bf071fbe0b72a5ea65727d578575386d7eb91d55e9a97bbd354dfd2fd44e06c9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/readlinkat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1bc3675c7863687663d43d9e2f05511add1dba7c1e725596534b0e329c048f25",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/readv.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "3f8f029853ed2ddace6ce795033d6bbd28aedae07f3f73fc8c8551e01368a351",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/renameat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "72699e887950f7a420f57f3b53f8a2c700b7d99267d8c84f4f0a79449312b073",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/rmdir.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0d592c279471195c95964f37c1d917c774da3fc04611363e4aedb2c0ca1e712b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/setegid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "6d34ebb2d1df14aa9c51308071779154d7d7bbd59799a554dee010892b00077a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/seteuid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb4332398fe35d853e11fc42e291893ca69e2d9c607643bf0ec890dc6912e6c1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/setgid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "d096b5c5585f6fcf1e06a44364964559f6355e6a36c05351ff0d994b8f919968",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/setpgid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5f5f87a72dc1cb20493bfd9a7784d4871df6867641ace0be9e268ff68cf632fd",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/setpgrp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4af22e529f35af0297db8d41194c5b3ac77dde6653b821bdebe1c3b44b5427ff",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/setregid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "760558515f54c2852588b912bd52ef3d2df0ab086a64fc1d507e38906822e075",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/setresgid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ad0f38671ecd5f170188de481ed059290e0ce425d393db8bfabc5d3ce982126e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/setresuid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "03e52df44b9705be972d6738456c24b630b39106c0544c03352e417fbaf93f98",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/setreuid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "85df398876a5e1bc7a88b06244b189671daf1c2ab0647372ab4edf250806efb1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/setsid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "55f48783b622fd2df90f55ce8517db0bd4527e2099801a99973987576467490a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/setuid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "349044b6b5c4ee4f54d989475c743d45c2553071c26402f068d2632b275ab8c9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/setxid.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4749040d87f264aa13d47fe74dc785b89da6612ec54b79f2a671f56bc1dfa4a7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/sh/pipe.s": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "c0a6711f4aadb030c84fc53bfa0ec73aa5f2f1f3976de575b44eb198f5dcee3e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/sleep.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "5e8066339b94b4fae331d5fcc3f08b5bbd0948d7ad3a814049b9a12c995d6e3f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/symlink.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fb0d1585ce1c03d4545eacb8647ffa9766c8f248ad8c1014cf4f8b17330412ee",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/symlinkat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "53dbad9423694760f0bd6647649bb001915a7187d7d744af241a455202488ddc",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/sync.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4c1b3e5a58a3d8bf611e76eda73c216639a08bf3eb976e5b77e1182905949400",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/tcgetpgrp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "57c1c8ff7ead4d098a7c7afcf1efb211a25188cce2cd5b6f932a241eddc36ee9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/tcsetpgrp.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "a68becf0c813d92806b50f2069a9b3c15b7f6c6fe2ed1637468a1501342e63a1",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/truncate.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "1e0624839c1fbb97717fa3da92d31933c8a476854df371190cf6c2b4fde4a1a7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/ttyname.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "db89ff7bda2997f1c7cf3c8a25def6c9dff48dd00aff1d986a1d14d31ff91cd2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/ttyname_r.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "fbb4807e4772630cd50cea943265357e619f258c350e7b88ad27855788bd8fb7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/ualarm.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "94503f307596237b32334348e9b603c187cbddb5479439588e35546fc25719c7",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/unlink.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0b8cee9833681811c2be980624f2a9e5bd8be6ee7884853acf36771b63ca6927",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/unlinkat.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "51b70eebf9a719208ad9a45523bf02969df9dafdecf49fbe2f7987a337821464",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/usleep.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "9e319e7cd501318009d6b48f982210160668629f494a99b6c80863a383a2d83f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/write.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "30ac4ae6d10c9273476f83370b023bc437cc0584c36cfae77861891a8ee5fb4a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/writev.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "09c788ddd49d6964a52450e1081088de2624fa403715a02765398f21b4b11bb9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "src/unistd/x32/lseek.c": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "43d778b005b62d85417a98c73e9ee73b244e1c1334c6b02a0742ac80cc82015b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "tools/add-cfi.common.awk": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "42d794af3da089a64965c55536ce47cf781a1d485aeb0ee2ee92f8ba1d85779e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "tools/add-cfi.i386.awk": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "e182da82008d82a0e9b6f768e0ac9d89f57d54561cd805666e9a497eb59c20b9",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "tools/add-cfi.x86_64.awk": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "b639516afd29ccd161fa3b1ff1afd329ef78c0fbff16a870d077f00cb71bd76a",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "tools/install.sh": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "53e2413c0277659a66f03717874e1b0385a58f67ee7ac2a0cf28122ebeb336eb",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "tools/ld.musl-clang.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8eee52b636e0dd854a62848eff7b5ae20158c9b56cab0b6b8a108590ea86b59f",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "tools/mkalltypes.sed": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "8ccea9ec27a8450a52973cab8cdea0af8b4bd93d246b1f206b37ccc6fa0b8b7b",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "tools/musl-clang.in": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "4d1a89c5b6da7ab081c9423ccd5ed55ac67ba3802a957bb0825a4be23214e0e2",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "tools/musl-gcc.specs.sh": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "ef7baf50ae403b3bf40c7403754daac024de9acf3c83e9b7b4cb9f80eaead343",
      "kind": "file",
      "non_ascii_lines": [

      ]
    },
    "tools/version.sh": {
      "license": "MIT",
      "evidence": "reviewed musl COPYRIGHT package grant and no-notice original-file clause",
      "reviewed": true,
      "sha256": "0a728e940376c9df6922ca2a723aef4900c02af462bdd91b7348f20af07e216e",
      "kind": "file",
      "non_ascii_lines": [

      ]
    }
  },
  "changes": {
  }
}
```
