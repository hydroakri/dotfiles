# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository overview

- `flake/` — multi-host NixOS flake (4 hosts: `omen15` desktop, `oci` cloud server, `rpi4-side-gateway`, `rpi4-switch`). Excluded from chezmoi deployment (`.chezmoiignore`).
- Everything else (`dot_config/`, `dot_zshrc`, `dot_zsh_plugins.txt`) — chezmoi-managed dotfiles.
- `utils/` — static exports only (`backup/`: browser-extension settings, package lists), excluded from chezmoi deployment. Unrelated to `flake/modules/features/utils.nix` (monitoring module).

Read `README.md` first for the module table and dotfile gotchas.

## Commands

```bash
# Build and switch a host (run from repo root, not inside flake/)
nh os switch -H omen15 ./flake
nh os switch -H oci ./flake

# Build without activating (fast correctness check after editing modules)
nixos-rebuild build --flake ./flake#omen15

# Check flake evaluates for all hosts (cheap sanity check, no build)
nix flake check ./flake

# Format nix files (run from flake/, pass file paths; `nix fmt ./flake` from the repo root errors)
(cd flake && nix fmt hosts/oci/oci.nix)

# Update flake inputs
nix flake update --flake ./flake

# Secrets (sops-nix) — run from flake/modules/features/secrets/
sops secrets.yaml            # edit (shared by all hosts)
sops oci.yaml                # edit (oci only)
sops updatekeys <file>.yaml  # re-encrypt after changing .sops.yaml recipients

# Dotfiles
chezmoi diff
chezmoi apply
chezmoi apply ~/.config/niri   # single target
```

No test suite. Correctness = `nixos-rebuild build` succeeding + CI building all four hosts on push to `main`.

## Rules

### Verification

- Nix change (`flake/**`) → run `nix flake check ./flake` (it covers the formatter and dead-code gate CI runs first; a host build does not) and `nixos-rebuild build --flake ./flake#<host>` before calling it done.
- Non-nix change (dotfiles, `dot_config/`, `dot_zshrc`, `utils/`) → do **not** run `nix flake check` or `nixos-rebuild build`; it's irrelevant to those paths. `chezmoi diff`/`chezmoi apply` is the only check needed.
- A build ran only if its result link exists. A background build runs as `cmd >"$out" 2>&1; echo "exit=$?" >>"$out"` (no pipe; a hook refuses piped background commands).
- Never present a fix as root-caused until it's tested against live behavior, not just judged plausible from source. Two wrong "confident" fixes in a row on the same symptom = stop guessing, reproduce directly (run the binary by hand, curl the endpoint) before a third attempt.
- Debug with safe, non-mutating commands first (logs, status, dry-run, read-only checks) to gather evidence before changing any config or state — don't jump straight to an edit-and-see fix loop.
- A check that doesn't exercise the actual failure mode isn't verification. E.g. `restic check --read-data-subset` only proves a backup repo isn't corrupted, not that a restore produces usable data — for anything claimed "verified," confirm against the real thing it needs to survive (actually restore it, actually run the binary, actually hit the endpoint).
- A log line that names an action proves it started, not that it finished. Cite the line or probe that records the outcome (row count, result link, status read, source) before stating "X succeeded"; otherwise label the claim inferred.
- Service config change: run the daemon's own checker (e.g. `unbound-checkconf`, `sing-box check`) on the built config before asking for a switch, and run one read-only live probe before describing a data path as fact.
- Migration: diff source objects field by field against the target (every address, alias, quota, forwarding rule) and list each source field with no counterpart before cutover; test each kind of traffic that existed before, including non-primary addresses.
- Failover/fallback claims ("falls back to X when every member is down"): the test must start healthy, then break everything. A cold-start run takes a different code path (nothing selected yet) and proves nothing about the live steady state.
- On a branch used for external device/hardware testing: don't commit or push a fix until the user explicitly confirms the overall test passed. A reported test *failure* is not permission to commit.
- Destructive verification steps (restore → inspect → cleanup): separate commands, never bundled — cleanup must not run before the result is inspected.
- Before saying a host is safe to reboot, read its project notes and list every runtime-only step (hand-applied rules, mounts, scripts staged under temporary directories) with its re-apply command. Unit and config probes cannot see that state.
- Option or sysctl/modprobe/udev change: read the device or runtime state the option is meant to change, not only the parameter. Before handing over the switch command, say what a module reload does not reset.
- Changing a systemd unit's user, or adding a network step to one: grep `flake/modules/features/networking/proxy.nix` for uid-based tun exclusion and fake-IP DNS first. Root is excluded from the tun while DNS still answers fake addresses, so the connection hangs in SYN-SENT; build and `nix flake check` show none of it.
- Before asking for a switch that restarts a service, run the post-switch probe list against every path the restart touches and keep the results. A post-switch failure is only attributable if the same probe ran before.
- Edit to a module shared across hosts: also `nix eval ./flake#nixosConfigurations.<host>.config.system.build.toplevel.drvPath` for every host. `nix flake check` on x86 prints that it omitted aarch64, and a host build covers only one host.
- Script handed over for the user to run: resolve every external command with `command -v` under the PATH the script sets. `bash -n` and shellcheck do not check that the commands exist.
- Migration/parallel-install scaffolding: the host name the bare `nh os switch` resolves to must carry the layout of the running machine before the first boot (a warning is not a barrier). Name the end condition when creating the scaffolding; fold it back once the new system boots and prove the refactor with an identical toplevel store path.

### Secrets (sops-nix)

- Never decrypt. No `sops -d`, `sops secrets.yaml`, `--decrypt`, or anything that reveals plaintext — not even to confirm a key exists. Check presence structurally (encrypted key names, `.sops.yaml` recipients), or have the user run the command and report back.
- Never rotate a secret that's fixed after first use without asking first (check the app's own docs — some secrets are baked into already-encrypted data at creation and rotating breaks it).
- Any secret read via bare `._secret`/`.path` (not `sops.placeholder`) by a non-root service needs that service's `owner` set explicitly — sops-nix defaults to `root:root 0400`.
- Don't add/remove/re-encrypt `.sops.yaml` recipients (no `sops updatekeys`) without user confirmation — it changes who can decrypt every secret in the file.
- Any script written for the user to run must redact private keys, tokens and password hashes in everything it prints; name the redacted fields before handing it over.

### Module boundaries

- `modules/desktop.nix` and `modules/server.nix` are mutually exclusive — never import both on one host.
- `core`, `desktop`/`server`, `performance`, `security`, `privacy`, `gaming`, `filesystem-btrfs`, `hardware-amd` are always-active once imported (no enable flag) — a change here applies to every host importing it, not just the one you're focused on.
- `virtualisation`: podman + aarch64 binfmt are always-on once imported; KVM/QEMU + libvirtd is gated behind `modules.virtualisation.libvirtd.enable` (default `false`).
- Renaming or changing the default of an option exposed under `nixosModules` (`flake/flake.nix`) is a breaking change for external consumers — treat it as higher-risk than an internal-only option rename.
- Networking feature modules (`networking-sqm`, `networking-tuning`, `networking-router`, `networking-proxy`) can touch the same NIC/qdisc/sysctl surface — check the others aren't already configuring the same interface before adding to one.

### Comments and docs

- Comments/docs: facts only. No investigation narrative, no dated "compared X against Y" citations.
- Inline `.nix` comments: non-obvious WHY only, 1-2 lines max. Longer rationale (design tradeoffs, redeploy gotchas) goes in that host's `README.md`, not a growing comment block.
- Tradeoff/decision records: one compact table, not prose duplicated across files.

### Ad-hoc tooling

- Missing CLI tool → run it via `, <cmd> <args>` (nix-comma) instead of asking to install or declaring it unavailable.
- If output must be piped/captured, use `nix shell nixpkgs#<pkg> --command <tool> ...` instead — `,` needs a real tty and fails silently (empty output) when piped in a non-interactive call.
