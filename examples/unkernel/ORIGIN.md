# Source origin

The unkernel demo ([design-unkernel.md](../../docs/design-unkernel.md)) is the
git submodule `unkernel/` beside this file: erXos's fork of unkernel_beam. Its
history is upstream's up to the commit below, then erXos's commits: the three
host changes of [The host's changes](../../docs/design-unkernel.md#the-hosts-changes),
each a commit of its own, and `erxos/`, the app (`unkernel_app`, the kernel and
package tables, the `Makefile` that writes the app directories, and the host
tests), with `deps.lock`, which pins every download. No part of it is erXos's
tree. Its packages enter only a builder's local development images, an example
under the dependency status `example` ([design.md](../../docs/design.md#dependencies)).

| | |
| --- | --- |
| Upstream repository | `https://github.com/benoitc/unkernel_beam` |
| Upstream commit | `1273f1de8b4ad5f8eded6a71bccfb4e1ab3d668e`, the fork's base |
| Upstream archive SHA-256 | `d947ed956a1396c431a6f298f081b0c839d11fc1c74aa49b930fc2176e0034f3`, of `https://codeload.github.com/benoitc/unkernel_beam/tar.gz/1273f1de8b4ad5f8eded6a71bccfb4e1ab3d668e` |
| erXos's fork | `https://github.com/stass/erxos-unkernel` |
| Fork commit | the superproject's gitlink (`git ls-tree HEAD examples/unkernel/unkernel`) |
| Licenses | upstream's code and the host changes Apache-2.0 (the fork's `LICENSE`); `erxos/` BSD-2-Clause (`erxos/LICENSE`) |
| Downloads | erlang_wasm, erlang_h1, h2 and the Linux unkernel, each with its release, URL, license and SHA-256 in the submodule's `deps.lock` |

The superproject's gitlink records the commit the submodule is checked out at:
that commit is the pin, and this file does not name it, so it cannot disagree
with it. The kernels are GPL binaries the fork's `deps.lock` pins; none of their
source, and no kernel file, is in the fork.

`git clone` does not check the submodule out, and no gate, test build or check
reads it. `tools/erx fetch --example unkernel` clones it at the recorded commit,
with no history, and fetches its downloads against their SHA-256 into
`build/examples/unkernel`; nothing of either runs. A checkout that is there is
left as it is. `make -C examples/unkernel/unkernel/erxos` then writes the app
directories under its `out/`, which `tools/erx pack --app DIR --local` packs into
a local development image.
