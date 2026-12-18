# codewars-lean4

Reproducible scaffolding for adding Lean 4 support to
[Codewars](https://www.codewars.com).

Codewars currently supports
[only Lean 3](https://docs.codewars.com/languages/lean/). Lean 3 is
end-of-life. This repo packages everything Codewars' runner team would
need to drop Lean 4 into their infrastructure:

- pinned toolchain (`leanprover/lean4:v4.37.1`), whose Lake includes
  the judge, `lake comparator`,
- pinned build of [bubblewrap](https://github.com/containers/bubblewrap)
  0.12.0, the sandbox `lake comparator` requires (the judging stack
  [`lean-eval`](https://github.com/leanprover/lean-eval) uses),
- a slim Docker image that the Codewars runner can invoke directly,
- a `judge` entrypoint that adapts Codewars' existing
  `Preloaded.lean` / `Solution.lean` / `SolutionTest.lean` file
  convention into a comparator workspace,
- a seccomp profile that lets the sandbox start inside Docker,
- worked examples and a written pitch
  ([`docs/proposal.md`](docs/proposal.md)) to send upstream.

A Mathlib-bundled image was prototyped and then dropped. Per-kata
wall time for `import Mathlib` was ~50s on a standard CI runner —
well over Codewars' 20s Lean budget and past the slowest documented
language on the platform (Scala at 27s). The corpus-migration story
is documented in [`docs/proposal.md`](docs/proposal.md) as future
work; Lean 4 katas at launch target core Lean only.

## Quick start (development)

```bash
bash scripts/prepare-runner.sh         # installs toolchain + tools
bash scripts/verify-installation.sh    # runs the example kata end-to-end
```

## Quick start (Docker)

```bash
docker build -t codewars-lean4:slim -f docker/Dockerfile.slim .
docker run --rm --network=none \
  --cap-drop=ALL --security-opt no-new-privileges \
  --security-opt seccomp=docker/seccomp-bwrap.json \
  --security-opt systempaths=unconfined \
  --security-opt apparmor=unconfined \
  -v "$(pwd)/examples/codewars-shape:/workdir:ro" \
  codewars-lean4:slim
```

The `--security-opt` flags let bubblewrap create its namespaces inside
the container. Ubuntu 23.10+ hosts also need
`sysctl kernel.apparmor_restrict_unprivileged_userns=0`. Without
these the judge exits 2 and does not run unsandboxed; see
[`docs/trust-model.md`](docs/trust-model.md#host-requirements).

## Layout

```
versions.env              # All pins (Lean version, bubblewrap version + SHA-256)
lean-toolchain            # leanprover/lean4:v4.37.1
scripts/                  # prepare-runner + install-* scripts
runner/                   # judge entrypoint + adapter + templates
docker/Dockerfile.slim    # runner image
docker/seccomp-bwrap.json # Docker default seccomp + the syscalls bwrap needs
examples/                 # example katas (both file conventions)
starter-katas/            # ten launch katas (7–4 kyu), CI-verified
docs/                     # kata-format, solver-guide, trust-model, proposal
```

## Lean toolchain

This repository tracks stable Lean releases only (no release candidates); the current
version is in [`lean-toolchain`](lean-toolchain) (duplicated in
[`versions.env`](versions.env) and `runner/workspace-template/lean-toolchain`). The judge
ships with the toolchain, so there are no other Lean dependencies to wait for. It is kept
current by an AI agent, see [kim-em/toolchain-bumps](https://github.com/kim-em/toolchain-bumps).

## Trust model (short version)

Codewars needs to trust:

- **the Lean toolchain** `leanprover/lean4:v4.37.1`: its kernel and
  its built-in judge (`lake comparator`, with the bundled `leanexport`
  exporter and `leanchecker` kernel replay). This replaces the
  separately built `comparator` and `lean4export`, which are archived;
- **bubblewrap 0.12.0** and the **Linux kernel's user namespaces**,
  which sandbox every step that touches the submission: read-only
  `/`, home directories and `/tmp` hidden, only the workspace's
  `.lake/` writable, no network. This replaces `landrun`/Landlock;
- **the container configuration** that lets bubblewrap run: Docker's
  default seccomp profile plus five namespace syscalls, unmasked
  `/proc`, and no AppArmor confinement on Ubuntu hosts. bubblewrap,
  not Docker, is now the layer that confines submitted code. Docker
  still gives no network, no capabilities and a non-root user;
- **the runner** (`runner/`, including the template `lakefile.toml`
  and `lake-manifest.json`), the `ubuntu:24.04` image and its packages
  (notably `git`, which comparator runs), and
- **the kata author's** `Preloaded.lean` / `SolutionTest.lean` (the
  trusted statement of the problem).

They do *not* need to trust the submitter's `Solution.lean`. It is
elaborated only inside comparator's sandbox, and nothing in the
workspace is built outside it. If the sandbox cannot start, the judge
exits 2 (infra error) and doesn't run anything unsandboxed.

See [`docs/trust-model.md`](docs/trust-model.md) for the long version,
including what changed from the landrun-based runner.

## Status

Slim image green in CI on a standard `ubuntu-24.04` runner. Both
example katas and all starter katas PASS. The sorry, `native_decide`,
local-axiom and spec-rewriting negative tests FAIL as expected, and a
run without the sandbox's container options exits 2.
Measured size ~4.0 GB; per-kata wall time a few seconds (well inside Codewars'
20s budget). Ready to draft a runner-side PR / discussion with
Codewars maintainers.
