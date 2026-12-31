#!/usr/bin/env bash
# Installed by cli-boot-kit/scripts/modules/auto-update.sh as
# /usr/local/sbin/cli-boot-kit-auto-update; run weekly by its systemd timer, or
# by hand: `sudo cli-boot-kit-auto-update [--no-reboot]`.
#
# Layers bottom up (README: Weekly auto update): OS packages, then the users'
# tools that no package manager owns, then the hooks other repos put in
# auto-update.d, then the reboot. Every step's exit code goes to the result
# file, which monitoring reads.
set -euo pipefail

user="${AUTO_UPDATE_USER:-${SUDO_USER:?run with sudo, or from cli-boot-kit-auto-update.service}}"
tools_user="${AUTO_UPDATE_TOOLS_USER:-$user}"
reboot=yes
case "${1:-}" in
    "") ;;
    --no-reboot) reboot=no ;;
    *) echo "usage: cli-boot-kit-auto-update [--no-reboot]" >&2; exit 2 ;;
esac

hooks=/etc/cli-boot-kit/auto-update.d
result=/var/lib/cli-boot-kit/auto-update.last

# The timer and a run by hand must not overlap.
exec 9>/run/lock/cli-boot-kit-auto-update.lock
flock -n 9 || { echo "another cli-boot-kit-auto-update run holds the lock" >&2; exit 1; }

mkdir -p "${result%/*}"
echo "start $(date +%s)" > "$result.tmp"
record() { echo "$1 $2" >> "$result.tmp"; }
finish() { echo "end $(date +%s)" >> "$result.tmp"; mv "$result.tmp" "$result"; }

# Steps are chained with && rather than set -e: errexit is off inside a
# function called from `||`.
os_update() {
    if command -v uupd >/dev/null 2>&1; then
        # Universal Blue (Bazzite): image (staged only), Flatpak, Distrobox;
        # uupd's own timer is the host repo's to turn off. Its brew module is
        # off: brew is a user step below, where a failure does not stop the run.
        uupd --disable-module-brew
    elif command -v dnf >/dev/null 2>&1; then
        dnf upgrade --refresh -y
    else
        # Kit convention: `full-upgrade`, so new kernel ABI packages come in too, then
        # `autoremove` for the kernels they replace (see README runbook).
        # confdef/confold keep locally edited conffiles without prompting.
        export DEBIAN_FRONTEND=noninteractive
        apt-get -o DPkg::Lock::Timeout=300 update &&
            apt-get -o DPkg::Lock::Timeout=300 \
                -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
                full-upgrade -y &&
            apt-get -o DPkg::Lock::Timeout=300 autoremove -y
    fi
}

echo "==> OS packages"
rc=0
os_update || rc=$?
record os "$rc"
if [ "$rc" -ne 0 ]; then
    finish
    echo "OS update failed (exit $rc): stopping, no reboot" >&2
    exit "$rc"
fi

# user_step USER NAME BIN CMD — run CMD as USER when BIN is installed for it; a
# failure is logged and the run goes on.
user_step() {
    local user="$1" name="$2" bin="$3" cmd="$4" rc=0
    # shellcheck disable=SC2016  # expanded by the user's login shell
    local prelude='export PATH="$HOME/.local/bin:$PATH"; [ -x /home/linuxbrew/.linuxbrew/bin/brew ] && eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"; '
    if ! sudo -H -u "$user" bash -lc "${prelude}command -v $bin" >/dev/null 2>&1; then
        echo "==> $name: $bin not installed, skipping"
        record "$name" skipped
        return 0
    fi
    echo "==> $name"
    sudo -H -u "$user" bash -lc "${prelude}${cmd}" </dev/null || rc=$?
    [ "$rc" -eq 0 ] || echo "warning: $name failed (exit $rc); continuing" >&2
    record "$name" "$rc"
}

user_step "$user" brew brew 'brew update && brew upgrade'
# Without --force: a dotfile edited on this host is kept and fails the step
# (no TTY to ask); --keep-going still applies every other file. --init
# re-renders the chezmoi config, whose data the templates read.
user_step "$tools_user" dotfiles chezmoi 'chezmoi update --init --no-tty --keep-going'
user_step "$tools_user" claude claude 'claude update'
user_step "$tools_user" codex codex 'CODEX_NON_INTERACTIVE=1 codex update'

for hook in "$hooks"/*; do
    [ -x "$hook" ] || continue
    echo "==> hook ${hook##*/}"
    rc=0
    "$hook" </dev/null || rc=$?
    [ "$rc" -eq 0 ] || echo "warning: hook ${hook##*/} failed (exit $rc); continuing" >&2
    record "hook:${hook##*/}" "$rc"
done

if [ "$reboot" = no ]; then
    finish
    echo "==> --no-reboot: done"
    exit 0
fi
# On an image-based host only a staged image needs the reboot; a failed query
# fails the run (set -e) instead of passing for "nothing staged".
if command -v rpm-ostree >/dev/null 2>&1; then
    staged=$(rpm-ostree status --json | jq '[.deployments[] | select(.staged)] | length')
    if [ "$staged" -eq 0 ]; then
        finish
        echo "==> no new image staged: no reboot"
        exit 0
    fi
fi
finish
echo "==> reboot"
systemctl reboot
