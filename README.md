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
$EDITOR config/authorized_keys
# one public key per line
```

This repository is private, and `config/authorized_keys` is intentionally
tracked. These are public keys, not private key material. The SSH module uses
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
Tailscale / Podman-Quadlet / router sysctl / Cockpit) is declared in the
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
  (See `arm-oci.env` → `enp0s6`, `beelink.env` → `enp2s0`.)
- **chezmoi overwrites to the declared state.** bootstrap runs
  `chezmoi init <repo> --apply --force`. If the host has local edits to managed
  dotfiles you want to keep, run `chezmoi diff` and resolve them first.
- **Reboot.** On Fedora the final `dnf upgrade` may pull a new kernel. On
  Ubuntu the kit deliberately uses `apt-get upgrade` (never `dist-upgrade`),
  which does not install new packages — new kernel ABI packages are held back,
  keeping the host on its LTS kernel cadence. Reboot when convenient
  (`sudo systemctl reboot`).
- **Expect a green verify.** After a real apply, `verify.sh <profile>` should be
  all `[PASS]`. Running it *before* deploy naturally shows `[FAIL]`s (env-check).

## Profiles & config

A profile is the single source of truth for a host. `config/defaults.env` and
`config/ssh.env` only provide fallback baselines beneath the profile.

| File | Purpose |
| --- | --- |
| `profiles/<name>.env` | **Per-host target state**: timezone, `SSH_PORT`, shell, chezmoi repo, trusted tailnet CIDR, dev-tool + optional-module toggles. Required argument to every script. |
| `profiles/ubuntu-gen.env` | Generic Ubuntu 24.04 baseline (from arm-oci). |
| `profiles/fedora-gen.env` | Generic Fedora 44 baseline. Copy this for a new Fedora host. |
| `profiles/beelink.env` | Host-specific example: a customized Fedora box (WARP policy routing forces `TAILSCALE_NETDEV=enp2s0`). Do not inherit for fresh hosts. |
| `profiles/arm-oci.env` | Host-specific example: Ubuntu on OCI, WARP forces `TAILSCALE_NETDEV=enp0s6`. Do not inherit for fresh hosts. |
| `config/defaults.env` | Fallback defaults beneath the profile. |
| `config/ssh.env` | Fallback `SSH_PORT` (default `60022`). |
| `config/local.env` | **Untracked** (gitignored) site-private layer for values this public repo must not hold, e.g. `FAIL2BAN_EXTRA_IGNOREIP` (real public IPs never banned by the sshd jail). Start from `config/local.env.example`. |
| `config/authorized_keys` | Tracked SSH public-key allowlist. Used only to seed hosts without an existing `~/.ssh/authorized_keys`; existing host keys are never overwritten. |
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
sudo ./scripts/modules/cockpit.sh ubuntu-gen --dry-run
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
| `base-packages.sh` | dnf, `procps-ng gcc gcc-c++ make` | apt, `procps build-essential` | Run first. |
| `ssh-hardening.sh` | SELinux `ssh_port_t`, firewalld, restart `sshd` | no SELinux, ufw rule, restart `ssh.socket` | Reads `SSH_PORT` from profile + `authorized_keys`. |
| `firewall.sh` | firewalld baseline | ufw default-deny in/routed, allow `SSH_PORT` then enable | Allows SSH before enabling to avoid lockout. `deny routed` is safe for the exit node (ts-forward precedes ufw) and for userspace proxies (they never traverse FORWARD). |
| `fail2ban.sh` | `fail2ban-firewalld`, firewalld action | `banaction = ufw` | Optional (`INSTALL_FAIL2BAN`, default on). sshd jail on `SSH_PORT`; ignores tailnet plus `FAIL2BAN_EXTRA_IGNOREIP`. |
| `homebrew.sh` | Linuxbrew as target user | same | After base packages. |
| `brew-bundle.sh` | `Brewfile` | same | After Homebrew. |
| `chezmoi.sh` | dnf `chezmoi` if missing | official installer / Homebrew | Applies `CHEZMOI_REPO`. |
| `zsh.sh` | sets login shell | same | After dotfiles. |
| `bubblewrap.sh` | dnf `bubblewrap` | apt + AppArmor `bwrap-userns-restrict` | Verifies `bwrap`. Codex sandbox dep. |
| `developer-tools.sh` | official installers | same | Claude Code + Codex into `~/.local`. |
| `sudo-nopasswd.sh` | same | same | Optional (`SUDO_NOPASSWD`, default off). Validated `/etc/sudoers.d` drop-in granting the login user passwordless sudo. |
| `tailscale.sh` | official installer + `ethtool` | same | Optional (`INSTALL_TAILSCALE`). Installs but leaves node unauthenticated. |
| `podman-quadlet.sh` | dnf `podman` + Quadlet | apt `podman` + Quadlet | Optional (`INSTALL_PODMAN_QUADLET`). Toolchain only; deploys no workload. |
| `router-sysctl.sh` | sysctl (bbr/fq/...) | same | Optional (`APPLY_ROUTER_SYSCTL`). |
| `cockpit.sh` | no-op (ships by default) | apt from `${codename}-backports` + `cockpit.socket` | Optional (`INSTALL_COCKPIT`). Web console on tcp/9090; no firewall rule (tailnet-only). Adds `cockpit-podman` when `INSTALL_PODMAN_QUADLET=yes` (PCP/metrics is built into cockpit-bridge). |
| `auto-update.sh` | systemd timer, `dnf upgrade --refresh` | same, `apt-get upgrade` | Optional (`AUTO_UPDATE`, default off). Weekly at `AUTO_UPDATE_SCHEDULE` (default Fri 05:00 PT): OS packages, then the login user's `brew upgrade`, `claude update`, `codex update`, then reboot. See [Weekly auto update](#weekly-auto-update). |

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

## Cockpit web console

`INSTALL_COCKPIT=yes` installs the [Cockpit](https://cockpit-project.org/) web
console and enables `cockpit.socket`. It targets Debian/Ubuntu, where Cockpit is
pulled from the distro's **backports pocket** (`apt install -t
${VERSION_CODENAME}-backports cockpit`) — a much newer release than the base
pocket. The pocket is enabled by default on Ubuntu. On **Fedora** the module is
a deliberate no-op, since Fedora Server ships Cockpit by default.

When the host also runs the Podman/Quadlet toolchain
(`INSTALL_PODMAN_QUADLET=yes`) it adds **`cockpit-podman`** — the container UI —
and enables `podman.socket` so the page works on first load. Quadlet-managed
containers appear there for inspection, but their lifecycle stays owned by
systemd. The Metrics/PCP integration is built into `cockpit-bridge` (Cockpit
236+, which `Conflicts` with the obsolete standalone `cockpit-pcp`), so the kit
does not install that package; for long-term history graphs, install the `pcp`
daemon separately.

The module **opens no firewall port**. Cockpit listens on `tcp/9090`, and the
public path to it is protected by **two independent locks plus the password**:
on cloud hosts, `ufw` default-deny *and* the provider's security list (OCI)
would both have to be opened; on home hosts, the upstream router does not
port-forward 9090. Even then, Cockpit still requires the account password
(PAM). Reachability comes from trusted networks only: Tailscale's own
`ts-input` iptables chain accepts traffic arriving on `tailscale0` ahead of
the `ufw` chains, so tailnet peers reach `9090` without any explicit rule —
access it at `https://<tailnet-ip-or-name>:9090`. On Fedora hosts sitting on a
trusted LAN (beelink), the default firewalld zone admitting the `cockpit`
service is deliberate: the LAN is inside the boundary there. `verify.sh`
asserts that no `ufw` rule ever names 9090.

## Passwordless sudo

`SUDO_NOPASSWD=yes` installs a validated `/etc/sudoers.d/99-cli-boot-kit-nopasswd`
drop-in granting the target login user `NOPASSWD:ALL`. It exists to **pair with a
login password**: Cockpit and console login authenticate the account through PAM,
which a locked/passwordless cloud account cannot satisfy — but once you run
`sudo passwd <user>`, `sudo` would start prompting. This module keeps `sudo`
prompt-free after that. The drop-in is written to a dotted temp name (ignored by
sudo's `includedir`), checked with `visudo -cf`, installed `0440 root:root`, then
the whole config is re-checked with `visudo -c`, so an invalid file is never
activated.

**Security model:** the account password is *not* the security boundary here —
the firewall is. What protects these hosts is reachability, not passwords:

- The management panel (Cockpit, `tcp/9090`) is **never opened publicly** —
  two independent locks (`ufw` default-deny *and* the cloud security list /
  home router) sit on the public path, and the PAM password is still required
  behind them. Only trusted networks (tailnet; the LAN on home hosts) reach it.
- SSH is **always key-only** (`PasswordAuthentication no`); password login is
  never enabled. The login password therefore only serves Cockpit/console PAM.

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
`Fri *-*-* 05:00:00 America/Los_Angeles`). Each run:

1. upgrades OS packages (`dnf upgrade --refresh -y` / `apt-get upgrade -y`,
   keeping locally edited conffiles);
2. as the login user, updates what no package manager owns: `brew update &&
   brew upgrade`, `claude update`, `codex update` (each only if installed);
3. reboots.

Failure policy: an OS-package failure aborts **before** the reboot and leaves
the unit failed; a user-tool failure is logged and the run continues to the
reboot. `Persistent=false`, so a host that was off at the slot does not reboot
right after it next boots.

Hosts that back each other up must not share a slot: `arm-oci` runs at 05:30,
30 minutes after `ash-oci`.

```bash
systemctl list-timers cli-boot-kit-auto-update.timer   # next run
journalctl -u cli-boot-kit-auto-update.service -b -1   # last run (previous boot)
```

## Fedora Atomic (Bazzite)

Fedora Atomic images (Bazzite, Kinoite and other uBlue images: rpm-ostree,
`ID_LIKE=fedora`, `/run/ostree-booted`) have no dnf package flow, so only the
**user-level modules** support them: `homebrew.sh`, `brew-bundle.sh`,
`chezmoi.sh`, `developer-tools.sh`. `bootstrap.sh`, `verify.sh` and the system
modules keep rejecting these hosts. System configuration for such a host belongs
in its own repo, which vendors this kit and calls the four modules with the
`bazzite` profile:

```bash
for m in homebrew brew-bundle chezmoi developer-tools; do
    ./scripts/modules/$m.sh bazzite      # as the target user; sudo also works
done
```

The `Brewfile` installs `zsh` from Homebrew only on ostree hosts, since the
image ships none. `zsh.sh` is not used there (`chsh` to a Homebrew shell is not
supported on Bazzite); the terminal profile launches Homebrew's zsh instead.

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
  are protected by reachability: Cockpit (`tcp/9090`) is never opened publicly
  and is reachable only from trusted networks (the tailnet; on home hosts also
  the LAN), and SSH is always key-only (`PasswordAuthentication no`). Account passwords exist only for PAM
  (Cockpit/console), not as the thing keeping the host safe — which is why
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
