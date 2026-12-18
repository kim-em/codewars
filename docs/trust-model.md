# Trust model

This document describes what Codewars' operators have to trust to run
Lean 4 katas, and what they don't.

The judge is `lake comparator`, which ships inside the Lean toolchain
(merged into core at v4.35.0; the standalone
[`leanprover/comparator`](https://github.com/leanprover/comparator)
and [`lean4export`](https://github.com/leanprover/lean4export) repos
are archived). Its sandbox is [bubblewrap](https://github.com/containers/bubblewrap).
`lake comparator --help` states the judge's own requirements; this
document maps them onto the runner image.

## What Codewars must trust

1. **The Lean kernel** shipped in `leanprover/lean4:v4.37.1`. Comparator
   replays the exported solution through the toolchain's `leanchecker`
   (the standard Lean kernel). This is the same trust assumption every
   Lean 4 proof rests on. (`lake comparator --paranoid` would also run
   the other bundled checkers, such as nanoda and lean4lean; the runner
   does not enable it.)

2. **The toolchain build**: that the elan-distributed
   `leanprover/lean4:v4.37.1` Linux release corresponds to the source
   at that tag. This one artifact now contains the whole judge:
   - `lake comparator` (Lake's `Lake/CLI/Check.lean`,
     `Lake/Check/*`): drives the sandboxed builds, compares each
     named theorem's statement in Solution with Challenge's, and audits
     axioms against `permitted_axioms`;
   - `leanexport`, the exporter (always the toolchain's own, so the
     export format always matches the compiler that wrote the
     `.olean`s);
   - `leanchecker`, the kernel replay.

   There is no longer a separately built comparator or exporter to
   pin, audit, or keep version-matched with the toolchain.

3. **bubblewrap 0.12.0** (`bwrap`), built in the image from the
   upstream release tarball, checked against the SHA-256 in
   `versions.env`, and installed without setuid. 0.12.0 is the first
   release fixing GHSA-pxhw-h44j-8pfx, which concerns bind mounts into
   trees an earlier sandboxed phase could write; comparator does
   exactly that with `.lake`. Every step that touches the submission
   (dependency resolution, both builds, both exports, the kernel replay)
   runs under `bwrap` with:
   - `/` bound **read-only**; `/home`, `/root`, `/run/user`, `/tmp`
     covered by empty tmpfs (and `/run`, `/var` for build, export and
     kernel steps), with only the workspace, the toolchain and Lake's
     home bound back, read-only;
   - **only the workspace's `.lake/`** writable;
   - **no network** for builds, exports and the kernel: they run in an
     empty network namespace (only dependency resolution, which
     evaluates the trusted lakefile and fetches nothing for these
     dependency-free workspaces, gets one; the outer `docker run
     --network=none` removes it there too);
   - new user, mount, PID, IPC, UTS and cgroup namespaces, a cleared
     environment, `--new-session`, `--die-with-parent`.

4. **The Linux kernel's namespace implementation.** The sandbox *is*
   unprivileged user namespaces plus mount namespaces, so the kernel
   is in the trusted base, and its user-namespace code is reachable
   from submitted code. (Previously the equivalent was Landlock.)

5. **The container configuration** (see "Host requirements"). Docker's
   default profile forbids the syscalls bubblewrap needs, so the
   runner relaxes three of Docker's own protections. bubblewrap, not
   Docker, is now the layer that confines submitted code. Docker
   still provides `--network=none`, a non-root UID, `--cap-drop=ALL`,
   `no-new-privileges`, a read-only input mount, and cgroup limits.

6. **The runner itself**: `runner/judge`, `runner/adapter.py`,
   `runner/emit-codewars.sh` and `runner/workspace-template/`
   (`lakefile.toml`, `lake-manifest.json`). They run before any
   submitted code and lay out the workspace. The template lakefile
   declares four libraries and no dependencies. Comparator evaluates it
   inside the sandbox, but must still trust it (comparator requirement
   2).

7. **The image build inputs**: the `ubuntu:24.04` base image and its
   apt packages (notably `git`, which comparator runs inside the
   sandbox, and `python3`, which runs the adapter), and the elan
   installer and toolchain download. This is unchanged from before,
   except that Go and the `landrun` sources are no longer pulled in.

8. **The kata author's `Preloaded.lean` and `SolutionTest.lean`** for
   each kata. These are the human-auditable parts: they define the
   problem, and everything Challenge imports is trusted (comparator
   requirement 1). Codewars already trusts kata authors today for
   Lean 3 katas in exactly this sense.

The judge runs as the unprivileged `judge` user (UID 1100). Comparator
gives no guarantees when it runs as a privileged user (requirement 5).

## What Codewars does NOT need to trust

- **The submitter's `Solution.lean`**. `lake comparator` and bubblewrap
  together ensure that even maliciously crafted submissions can't:

  - Forge a proof of the statement. Comparator checks that each named
    theorem in the export has Challenge's statement, then replays it
    through the kernel.

  - Bypass the axiom allowlist. Comparator audits every transitive
    dependency for any axiom outside `permitted_axioms`.

  - Tamper with the judge's inputs. Inside the sandbox the workspace
    sources (Challenge, Solution, config, lakefile, manifest) are
    read-only and only `.lake/` is writable. Challenge is built and
    exported before the submission is first elaborated, and the export
    is held outside the sandbox.

  - Reach the network, the invoking user's home directory, or other
    processes. Submitted code gets its own network, PID and mount
    namespaces.

- **Anything already in the workspace's `.lake`**. In
  comparator-direct mode the judge deletes any `.lake` it was given
  (comparator requirement 3: a clean build), and in codewars mode the
  workspace is generated fresh. Nothing in the workspace is built
  outside the sandbox: the previous trusted `workspace_test` launcher
  executable is gone.

- **The contents of `~/.elan/`, `~/.lake/`, or anything else under the
  judge user's `$HOME`**, beyond the toolchain itself. The runner
  works with a fresh `/tmp/codewars-lean4-XXXXX` workspace per
  submission and discards it after the verdict.

## Changes from the landrun-based runner

| | Before (to v4.35.0) | Now (v4.37.1) |
|---|---|---|
| Judge | `leanprover/comparator` and `lean4export`, built from pinned SHAs | `lake comparator` and `leanexport` in the toolchain |
| Sandbox | `landrun` (Landlock), Go build from a pinned SHA | bubblewrap 0.12.0 (namespaces), SHA-256-checked release |
| Outside the sandbox | a trusted `workspace_test` exe was built first | nothing in the workspace is built |
| Processes in the sandbox | landrun refused to `exec` other programs | allowed, but confined to the sandbox |
| Files visible in the sandbox | only allowlisted paths | read-only `/`, minus home dirs, `/tmp`, `/run`, `/var` |
| Docker | default profile | custom seccomp, unmasked `/proc`, AppArmor off (see below) |
| Infra failure | sandbox errors were reported as rejections | judge probes `bwrap` first and exits 2 if it cannot start |

The consequence of the "files visible" row: submitted code can **read**
(never write) system files in the image, the kata's own files and the
read-only `/workdir` input mount. None of these are secret; the theorem
statements are, by design, shown to the solver. Don't put secrets in
the image outside the paths the sandbox covers.

## Host requirements

bubblewrap needs to create unprivileged user namespaces inside the
container. The judge probes this first. If the probe fails it exits 2
(infra error) and never runs unsandboxed. CI checks that a run under
Docker's default profile exits 2. Run the image as CI does:

```bash
docker run --rm --network=none \
  --cap-drop=ALL --security-opt no-new-privileges \
  --security-opt seccomp=docker/seccomp-bwrap.json \
  --security-opt systempaths=unconfined \
  --security-opt apparmor=unconfined \
  -v "$KATA:/workdir:ro" codewars-lean4:slim
```

- `seccomp=docker/seccomp-bwrap.json`: Docker's default profile
  (moby v25.0.5 `profiles/seccomp/default.json`, SHA-256
  `9c1025c88ccaa517b648da571961838744ea2137f176bfe6a48b21294cae9c76`) plus a single rule allowing `clone`, `unshare`,
  `mount`, `umount2` and `pivot_root` without `CAP_SYS_ADMIN`. Use
  this in place of `seccomp=unconfined`: every other syscall restriction
  stays.
- `systempaths=unconfined`: Docker masks parts of `/proc`, and the
  kernel refuses to mount a fresh `/proc` (which bwrap's PID namespace
  needs) over a masked one. This unmasks `/proc/kcore`,
  `/proc/sys`, and similar paths for the container. They are still
  root-only or read-only to UID 1100.
- `apparmor=unconfined`, plus `sysctl kernel.apparmor_restrict_unprivileged_userns=0`
  on Ubuntu 23.10+ hosts: the `docker-default` AppArmor profile denies
  `mount`, and Ubuntu's sysctl denies user namespaces to unconfined
  processes. A host-specific AppArmor profile granting the container
  `userns` and `mount` is a tighter alternative. Hosts without AppArmor
  need neither.

## Anti-cheat surface

| Vector                                | Defended by              |
|---------------------------------------|--------------------------|
| `sorry` in proof body                 | `permitted_axioms` audit |
| Adding a local `axiom` declaration    | same                     |
| `native_decide` with rigged native    | same                     |
| `Lean.ofReduceBool` rigged native     | same                     |
| `@[implemented_by]` overriding a fn   | same (axiom audit catches the rigged const) |
| Statement differs from the spec       | comparator's statement comparison |
| `#eval`/macros doing IO to rewrite the spec or config | bwrap: workspace read-only, only `.lake/` writable; Challenge exported before Submission is built |
| Network access during elaboration     | bwrap empty network namespace (and `docker --network=none`) |
| `unsafe def` calling unverified C    | axiom audit + kernel replay of the export |

CI exercises the sorry, `native_decide`, local-axiom and
write-the-spec-from-`#eval` cases on every push.

Vectors that comparator alone does NOT close, and which therefore
remain in scope for future hardening (tracked in
`docs/proposal.md` as follow-ups, not MVP blockers):

- **Resource exhaustion during elaboration.** bubblewrap imposes no
  memory/CPU limits. Codewars' container-level limits (cgroups) still
  apply, but a malicious submission could try to time out the build.

- **Kernel exploits via user namespaces.** Unprivileged user
  namespaces expose more kernel code to submitted code than Landlock
  did. A kernel bug there is a sandbox escape into the container,
  which still has no network, no capabilities and a non-root UID.

- **Workspace tampering via Lake configuration.** The workspace's
  `lakefile.toml` and `lake-manifest.json` are trusted (comparator
  requirement 2). Codewars-shape mode always uses the template versions;
  comparator-direct mode is author-trusted.

- **Toolchain-version pinning attacks.** A submission can't change
  `lean-toolchain`, and the runner overwrites the workspace's
  `lean-toolchain` with the template's pin (`v4.37.1`), so kata authors
  get one Lean version per runner image.

## Why we chose comparator over simpler heuristics

Earlier in the design we considered cheaper guards (regex for
`sorry`/`axiom`, `#print axioms` audit, warnings-as-errors compile).
The trouble with all of those: Lean 4's metaprogramming surface lets a
sufficiently determined cheater hide forbidden axioms behind macros,
generated declarations, or names that look innocuous to a regex.

Comparator gets a structural proof: it exports both Challenge and
Solution with the toolchain's exporter and replays the solution
through the kernel, so the trust story doesn't depend on heuristic
scans of source text. That's worth the few seconds of cold-start cost
it adds.
