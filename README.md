# cli-boot-kit

Reusable, modular bootstrap for converging a fresh Linux server to a
repeatable CLI-first environment. Supports **Fedora** and **Debian/Ubuntu**
from the same high-level flow; platform differences live in the OS abstraction
(`scripts/lib/os.sh`).

Each host is described by a **profile** (`profiles/<name>.env`) that declares its
target state. Every script takes the profile as a required positional argument
and supports `--dry-run`, so you can preview every command before applying:

```
./scripts/<script>.sh <profile> [--dry-run]
```

Modules converge to the profile's declared state and re-run safely. The
historical single-shot scripts are archived under `docs/archive/`.

## Before you start (cloud hosts)

The SSH module moves the daemon to port `60022`. On a cloud instance, **open
`60022/tcp` in the provider security group (and keep `22` until you confirm the
new port works)** before running the bootstrap, or you can lock yourself out.

Review the tracked SSH public-key allowlist before running the SSH module:

```bash
$EDITOR config/authorized_keys   # your own devices: every account they reach
$EDITOR config/agent_keys        # the coding agents' accounts
# one public key per line
```

The two files are two trust levels. A server is seeded with both: the agents
operate the servers. A host that keeps an admin account apart from its agents'
(bazzite-kit) gives the admin only `authorized_keys`.

This repository is public, and both key files are intentionally
tracked: these are public keys, not private key material, so publishing them
exposes nothing. Keep site-private values (real IPs) in the untracked
`config/local.env` instead. The SSH module uses
the file only to seed a host that does not already have
`~/.ssh/authorized_keys`; existing host keys are never overwritten or merged.
The installed target file is written with mode `600`, regardless of the source
file's repository permissions.

## Bootstrap a new server

Pick a profile (or copy one) and preview the full flow (safe, no changes):

```bash
sudo ./scripts/bootstrap.sh ubuntu-gen --dry-run
```

Run the bootstrap:

```bash
sudo ./scripts/bootstrap.sh ubuntu-gen
```

Run via `sudo` from the **target login user** (e.g. the cloud image's default
`ubuntu`). The bootstrap does not create users; it configures whichever user
invoked `sudo`. Which optional modules run (fail2ban / passwordless sudo /
Tailscale / Podman-Quadlet / router sysctl / auto update) is declared in the
profile — there are no interactive toggles.
The runner shows numbered steps, runs `verify.sh` at the end, and only prompts
before reboot. Set `NO_COLOR=1` for plain output.

## Deployment runbook

Specifics learned from real deploys (arm-oci, beelink):

- **Don't lock yourself out.** `ssh-hardening` restarts SSH. Before applying to a
  remote host, open a **second SSH session** and keep it open — restarting
  `ssh.socket` (Ubuntu) / `sshd` (Fedora) does not drop established connections,
  but keep a safety line. Afterwards, confirm a **fresh** `ssh -p 60022` login
  works before closing everything. To revert SSH:
  `sudo rm /etc/ssh/sshd_config.d/10-cli-boot-kit.conf` and restart the SSH unit.
- **Policy-routed hosts need `TAILSCALE_NETDEV`.** If the default route goes
  through a tunnel (e.g. Cloudflare WARP → `warp0`), auto-detection picks the
  wrong interface for the UDP GRO service. Find the physical NIC and pin it in
  the host profile:
  ```bash
  ip -o route get 8.8.8.8      # what auto-detect would pick
  ls /sys/class/net/           # physical NIC is usually enp*/ens*
  ```
  (See `arm-oci.env` → `enp0s6`.)
- **chezmoi overwrites to the declared state.** bootstrap runs
  `chezmoi init <repo> --apply --force`. If the host has local edits to managed
  dotfiles you want to keep, run `chezmoi diff` and resolve them first.
- **Reboot.** The final upgrade may pull a new kernel: `dnf upgrade` on Fedora,
  `apt-get full-upgrade` on Ubuntu (not `upgrade`, which holds back new kernel
  ABI packages and so never applies kernel fixes). Reboot when convenient
  (`sudo systemctl reboot`); the weekly auto update reboots by itself.
- **Expect a green verify.** After a real apply, `verify.sh <profile>` should be
  all `[PASS]`. Running it *before* deploy naturally shows `[FAIL]`s (env-check).

## Profiles & config

A profile is the single source of truth for a host. `config/defaults.env` and
`config/ssh.env` only provide fallback baselines beneath the profile.

| File | Purpose |
| --- | --- |
| `profiles/<name>.env` | **Per-host target state**: hostname (`HOST_NAME`, optional; also pins it against cloud-init), timezone, `SSH_PORT`, egress proxy (`EGRESS_PROXY`, optional), chezmoi repo, trusted tailnet CIDR, dev-tool + optional-module toggles. Required argument to every script. |
| `profiles/ubuntu-gen.env` | Generic Ubuntu 24.04 baseline (from arm-oci). No AI CLIs: servers are managed from elsewhere and run none. |
| `profiles/fedora-gen.env` | Generic Fedora 44 baseline. Copy this for a new Fedora host. |
| `profiles/hs-oci.env` | Host-specific: the Headscale control server, kept minimal: no AI CLIs or Tailscale; Podman for the private `headscale-bundle` repo's rootless containers. |
| `profiles/aliyun.env` | Host-specific: Alibaba Cloud ECS in mainland China. Sets `HOST_NAME` and `EGRESS_PROXY` (downloads through the host's own xray client); no Tailscale/Podman. |
| `profiles/arm-oci.env` | Host-specific example: Ubuntu on OCI, WARP forces `TAILSCALE_NETDEV=enp0s6`. Do not inherit for fresh hosts. |
| `config/defaults.env` | Fallback defaults beneath the profile. |
| `config/ssh.env` | Fallback `SSH_PORT` (default `60022`). |
| `config/local.env` | **Untracked** (gitignored) site-private layer for values this public repo must not hold, e.g. `FAIL2BAN_EXTRA_IGNOREIP` (real public IPs never banned by the sshd jail). Start from `config/local.env.example`. |
| `config/authorized_keys` | Tracked SSH public-key allowlist: your own devices. Used only to seed hosts without an existing `~/.ssh/authorized_keys`; existing host keys are never overwritten. |
| `config/agent_keys` | Tracked SSH public keys of the coding agents' accounts; seeded together with `authorized_keys`. |
| `Brewfile` | Cross-platform CLI tools installed via Homebrew. |

To onboard a new host, copy the closest profile and edit it:

```bash
cp profiles/ubuntu-gen.env profiles/myhost.env
sudo ./scripts/bootstrap.sh myhost --dry-run
```

Profile layers are **linted against an allowlist** before they are sourced:
every key must appear in `KNOWN_PROFILE_KEYS` (`scripts/lib/common.sh`), so a
typo'd toggle (`INSTALL_TAILSCLE=yes`) fails fast instead of silently no-oping
through both bootstrap and verify. Introducing a new profile key starts by
declaring it there.

## Modules

Every module runs standalone with the same `<profile> [--dry-run]` signature:

```bash
sudo ./scripts/modules/egress-proxy.sh ubuntu-gen --dry-run
sudo ./scripts/modules/base-packages.sh ubuntu-gen --dry-run
sudo ./scripts/modules/ssh-hardening.sh ubuntu-gen --dry-run
sudo ./scripts/modules/firewall.sh ubuntu-gen --dry-run
sudo ./scripts/modules/fail2ban.sh ubuntu-gen --dry-run
sudo ./scripts/modules/homebrew.sh ubuntu-gen --dry-run
sudo ./scripts/modules/brew-bundle.sh ubuntu-gen --dry-run
sudo ./scripts/modules/chezmoi.sh ubuntu-gen --dry-run
sudo ./scripts/modules/zsh.sh ubuntu-gen --dry-run
sudo ./scripts/modules/bubblewrap.sh ubuntu-gen --dry-run
sudo ./scripts/modules/developer-tools.sh ubuntu-gen --dry-run
sudo ./scripts/modules/sudo-nopasswd.sh ubuntu-gen --dry-run
sudo ./scripts/modules/tailscale.sh ubuntu-gen --dry-run
sudo ./scripts/modules/podman-quadlet.sh ubuntu-gen --dry-run
sudo ./scripts/modules/router-sysctl.sh ubuntu-gen --dry-run
sudo ./scripts/modules/auto-update.sh ubuntu-gen --dry-run
```

`esp-mirror-sync.sh` is the one exception: a host-specific, Fedora-only tool for
mirroring a second ESP. It is **not** profile-driven and **not** wired into
`bootstrap.sh`; it keeps its own CLI and `config/esp-mirror-sync.env`, and is run
manually on the host that has the second ESP:

```bash
sudo ./scripts/modules/esp-mirror-sync.sh --dry-run
```

See `docs/esp-mirror-sync.md`.

Recommended order and platform behavior:

| Module | Fedora | Debian/Ubuntu | Notes |
| --- | --- | --- | --- |
| `egress-proxy.sh` | same | same | Runs first. With `EGRESS_PROXY` set, writes the proxy variables to a managed block in `/etc/environment` (pam_env loads it for SSH logins and every `sudo -u <user>`), so Homebrew, chezmoi, git and the weekly auto-update reach out through it; `load_profile` exports it for the kit's own commands. Unset, the block is removed. For hosts that cannot reach GitHub directly; the proxy client is the host's own. |
| `base-packages.sh` | dnf, `procps-ng gcc gcc-c++ make` | apt, `procps build-essential` | First package step. |
| `ssh-hardening.sh` | SELinux `ssh_port_t`, firewalld, restart `sshd` | no SELinux, ufw rule, restart `ssh.socket` | Reads `SSH_PORT` from profile + `authorized_keys`. |
| `firewall.sh` | firewalld baseline | ufw default-deny in/routed, allow `SSH_PORT` then enable | Allows SSH before enabling to avoid lockout. `deny routed` is safe for the exit node (ts-forward precedes ufw) and for userspace proxies (they never traverse FORWARD). |
| `fail2ban.sh` | `fail2ban-firewalld`, firewalld action | `banaction = ufw` | Optional (`INSTALL_FAIL2BAN`, default on). sshd jail on `SSH_PORT`; ignores tailnet plus `FAIL2BAN_EXTRA_IGNOREIP`. |
| `homebrew.sh` | Linuxbrew as target user | same | After base packages. |
| `brew-bundle.sh` | `Brewfile` | same | After Homebrew. |
| `chezmoi.sh` | dnf `chezmoi` if missing | official installer / Homebrew | Applies `CHEZMOI_REPO`. |
| `zsh.sh` | login shell bash; `~/.bashrc` loads `~/.bashrc.d` | same | After dotfiles. zsh is interactive-only: the dotfiles' `~/.bashrc.d/zsh` hands every interactive bash over to it, so `ssh host cmd`, scripts and agents run in bash. |
| `bubblewrap.sh` | dnf `bubblewrap` | apt + AppArmor `bwrap-userns-restrict` | Verifies `bwrap`. Codex sandbox dep. |
| `developer-tools.sh` | official installers | same | Claude Code + Codex into `~/.local`. |
| `sudo-nopasswd.sh` | same | same | Optional (`SUDO_NOPASSWD`, default off). Validated `/etc/sudoers.d` drop-in granting the login user passwordless sudo. |
| `tailscale.sh` | official installer + `ethtool` | same | Optional (`INSTALL_TAILSCALE`). Installs but leaves node unauthenticated. |
| `podman-quadlet.sh` | dnf `podman` + Quadlet | apt `podman` + Quadlet | Optional (`INSTALL_PODMAN_QUADLET`). Toolchain only; deploys no workload. |
| `router-sysctl.sh` | sysctl (bbr/fq/...) | same | Optional (`APPLY_ROUTER_SYSCTL`). |
| `auto-update.sh` | systemd timer, `dnf upgrade --refresh` | same, `apt-get full-upgrade` | Optional (`AUTO_UPDATE`, default off). Weekly at `AUTO_UPDATE_SCHEDULE` (default Fri 05:00 PT): OS packages, then the login user's `brew upgrade` and the tools user's `chezmoi update`, `claude update`, `codex update`, then the hooks other repos register, then reboot. Also on Fedora Atomic (uupd). See [Weekly auto update](#weekly-auto-update). |

## Tailscale exit node

`INSTALL_TAILSCALE=yes` installs tailscale + `ethtool` and, via
`setup-tailscale-exit-node.sh`, the OS-level networking an exit node needs: IP
forwarding sysctl + a UDP GRO optimization service (interface from
`TAILSCALE_NETDEV`, empty = auto-detect). It also opens **inbound UDP 41641**
(Tailscale's default port) so peers can establish direct connections / punch
through NAT instead of relaying via DERP. On `ufw` this is a global
`allow 41641/udp`; on `firewalld` the rule is added to the zone bound to
`TAILSCALE_NETDEV` (falling back to the default zone), since the physical NIC is
not always in the default zone. To apply just that networking:

```bash
sudo ./scripts/setup-tailscale-exit-node.sh <profile>
```

The kit **only installs services** — it never touches Tailscale account state.
Registration and advertising are a manual step (`tailscale up`), e.g.:

```bash
sudo tailscale up --advertise-exit-node
```

Then approve the exit node in the Tailscale admin console (Machines → this host →
route settings → enable "Use as exit node").

## Passwordless sudo

`SUDO_NOPASSWD=yes` installs a validated `/etc/sudoers.d/99-cli-boot-kit-nopasswd`
drop-in granting the target login user `NOPASSWD:ALL`. It exists to **pair with a
login password**: console login authenticates the account through PAM,
which a locked/passwordless cloud account cannot satisfy — but once you run
`sudo passwd <user>`, `sudo` would start prompting. This module keeps `sudo`
prompt-free after that. The drop-in is written to a dotted temp name (ignored by
sudo's `includedir`), checked with `visudo -cf`, installed `0440 root:root`, then
the whole config is re-checked with `visudo -c`, so an invalid file is never
activated.

**Security model:** the account password is *not* the security boundary here —
the firewall is. What protects these hosts is reachability, not passwords:

- SSH is **always key-only** (`PasswordAuthentication no`); password login is
  never enabled. The login password therefore only serves console PAM.

Given that, passwordless sudo does **not** widen the attack surface: reaching the
host at all already requires the SSH key or tailnet access, and re-prompting for
that same password would add nothing an attacker on the inside couldn't bypass.
So there is no reason to flip `SUDO_NOPASSWD` back to `no` for a host that is
merely reachable — the exposure is controlled at the firewall, not the sudo
prompt. It stays `off` in `config/defaults.env` only so that enabling it remains
an explicit per-host choice; the `ubuntu-gen`/`arm-oci` profiles turn it on.

## Weekly auto update

`AUTO_UPDATE=yes` installs `/usr/local/sbin/cli-boot-kit-auto-update` and a
`cli-boot-kit-auto-update.timer` (`OnCalendar=$AUTO_UPDATE_SCHEDULE`, default
`Fri *-*-* 05:00:00 America/Los_Angeles`). It is the host's only weekly
updater: everything that updates on the host's maintenance slot runs inside
this one run, in order. Each run:

1. upgrades OS packages: `uupd --disable-module-brew` on Universal Blue images
   (Bazzite: image staged, Flatpak; the service runs `unconfined_t` like
   `uupd.service`), else `dnf upgrade --refresh -y` /
   `apt-get full-upgrade -y` then `apt-get autoremove -y` for the replaced
   kernels, keeping locally edited conffiles;
2. updates what no package manager owns: as the login user `brew update &&
   brew upgrade`; as the tools user the dotfiles (`chezmoi update --init
   --no-tty --keep-going`: a dotfile edited on the host is kept and fails the
   step), `claude update`, `codex update` (each only if installed);
3. runs the hooks in `/etc/cli-boot-kit/auto-update.d/`, in name order;
4. reboots; on an rpm-ostree host only when a new image is staged.

The login user is the one that ran the module (`sudo` from it).
`AUTO_UPDATE_TOOLS_USER` (default: the login user) names another user for the
dotfiles and AI CLIs, on a host where the coding agents have their own account
and the login user's dotfiles are not updated unattended.

**Hooks** are how other repos put their updates on this run; the kit knows no
hook by name. A hook is a root-owned executable file in `auto-update.d/`,
named `NN-name`. It runs as root with no stdin, after steps 1–2, one at a
time. It must finish in bounded time and must not reboot. The usual hook is
one line that starts the repo's own oneshot service, which keeps its user,
timeout and journal: `exec systemctl start my-update.service`. The repo that
installs a hook turns off its own timer.

Failure policy: an OS-package failure aborts **before** the user tools, hooks
and reboot, and leaves the unit failed; a user-tool or hook failure is logged
and the run continues to the reboot. `Persistent=false`, so a host that was off
at the slot does not reboot right after it next boots. `AUTO_UPDATE_WAKE=yes`
(timer `WakeSystem=`) wakes a suspended host for the slot, and the run holds a
sleep inhibitor so it does not suspend midway. logind refuses inhibitors until
it has finished the suspend the timer woke the host from, so the unit first
waits for that (at most a minute).

Every run writes `/var/lib/cli-boot-kit/auto-update.last` before it reboots
(world-readable, for monitoring): a line `start <epoch>`, one line
`<step> <exit code|skipped>` per step (`os`, `brew`, `dotfiles`, `claude`,
`codex`, `hook:<file>`), then `end <epoch>`. A run that dies without
finishing leaves the previous file in place.

Hosts that back each other up must not share a slot: `arm-oci` runs a day
before `ash-oci`. The schedule of each host is in its profile.

```bash
systemctl list-timers cli-boot-kit-auto-update.timer   # next run
journalctl -u cli-boot-kit-auto-update.service -b -1   # last run (previous boot)
cat /var/lib/cli-boot-kit/auto-update.last             # last run, per step
sudo systemctl start cli-boot-kit-auto-update.service  # update now (and reboot)
sudo cli-boot-kit-auto-update --no-reboot              # update now, no reboot
```

## Fedora Atomic (Bazzite)

Fedora Atomic images (Bazzite, Kinoite and other uBlue images: rpm-ostree,
`ID_LIKE=fedora`, `/run/ostree-booted`) have no dnf package flow, so only the
**user-level modules** support them: `homebrew.sh`, `brew-bundle.sh`,
`chezmoi.sh`, `developer-tools.sh`, plus `auto-update.sh` (run with `sudo`).
`bootstrap.sh`, `verify.sh` and the other system modules keep rejecting these
hosts. System configuration for such a host belongs
in its own repo, which vendors this kit and calls the four modules with the
`bazzite` profile:

```bash
for m in homebrew brew-bundle chezmoi developer-tools; do
    ./scripts/modules/$m.sh bazzite      # as the target user; sudo also works
done
```

The `Brewfile` installs `zsh` from Homebrew only on ostree hosts, since the
image ships none. `zsh.sh` is not used there: bash is already the login shell and
Fedora's `~/.bashrc` already loads `~/.bashrc.d`, where the dotfiles' handoff to
Homebrew's zsh lives.

## Verify

`verify.sh` checks a host against its profile and prints a grouped
`[PASS]/[FAIL]/[SKIP]` report with a summary; it exits non-zero on any failure.
Run it **before** deploy (env-check) or **after** (acceptance) — `bootstrap.sh`
also runs it automatically at the end.

```bash
sudo ./scripts/verify.sh ubuntu-gen
```

Checks that need root (ufw/firewalld status, `fail2ban-client`, `sshd -t`) are
reported as `[SKIP]` when run without it.

## Conventions

Durable design rules for anyone extending the kit:

- **The firewall is the security boundary, not passwords.** Management surfaces
  are protected by reachability: nothing but SSH is opened publicly, and SSH is
  always key-only (`PasswordAuthentication no`). Account passwords exist only for
  PAM (console), not as the thing keeping the host safe — which is why
  passwordless sudo is an accepted setting on these hosts rather than a
  regression.
- **Declarative.** A profile is a host's single source of truth; scripts converge
  and verify, they don't hard-code configurable values.
- **Uniform CLI.** Every script is `<profile> [--dry-run]`. `esp-mirror-sync.sh`
  is the one deliberate exception (host-specific, Fedora-only, its own CLI).
- **dry-run == apply.** All actions go through `run` / `run_eval` / `write_file`,
  so what dry-run prints is exactly what apply executes.
- **Idempotent and non-destructive.** Re-running converges to the profile;
  existing `~/.ssh/authorized_keys` is never overwritten.
- **Platform differences live in `lib/os.sh`.** Host-specific values go in a host
  profile, never in the generic baseline.
- **Homebrew is a baseline, not a toggle.** Every host installs Homebrew and the
  `Brewfile`; there is deliberately no `INSTALL_HOMEBREW` switch. Only genuinely
  optional capabilities (Tailscale / Podman / router sysctl / fail2ban) are
  per-host toggles; the CLI baseline is not.
- **Ubuntu networking assumes `systemd-networkd`.** On Debian/Ubuntu hosts the
  kit treats `systemd-networkd` as a precondition rather than managing or
  choosing the network stack itself.
- **Official `curl | bash` installers are part of the trust base.** Homebrew,
  chezmoi, Tailscale, Claude Code and Codex are installed from their vendors'
  install scripts without checksumming. Accepted deliberately: these vendors
  offer no stable pinned artifacts, and their install URLs are as much a part
  of this kit's TCB as the firewall.

## References

- Homebrew on Linux: https://docs.brew.sh/Homebrew-on-Linux
- Homebrew Bundle: https://docs.brew.sh/Brew-Bundle-and-Brewfile
- Claude Code install: https://code.claude.com/docs/en/setup
- Codex CLI: https://github.com/openai/codex
- Tailscale performance: https://tailscale.com/docs/reference/best-practices/performance
- Tailscale exit node: https://tailscale.com/docs/features/exit-nodes/how-to/setup
