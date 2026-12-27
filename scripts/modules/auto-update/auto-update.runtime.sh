#!/usr/bin/env bash
# Installed by cli-boot-kit/scripts/modules/auto-update.sh as
# /usr/local/sbin/cli-boot-kit-auto-update; run weekly by its systemd timer.
#
# OS packages first, then the login user's tools that no package manager owns
# (Homebrew, then the dotfiles that configure those tools, Claude Code, Codex),
# then reboot. A failed OS upgrade aborts
# before the reboot and leaves the unit failed; a failed user-tool update is
# logged and skipped so one flaky download does not cancel the weekly reboot.
set -euo pipefail

user="${AUTO_UPDATE_USER:?AUTO_UPDATE_USER must be set by the service unit}"

echo "==> OS packages"
if command -v dnf >/dev/null 2>&1; then
    dnf upgrade --refresh -y
else
    # Kit convention: `full-upgrade`, so new kernel ABI packages come in too, then
    # `autoremove` for the kernels they replace (see README runbook).
    # confdef/confold keep locally edited conffiles without prompting.
    export DEBIAN_FRONTEND=noninteractive
    apt-get -o DPkg::Lock::Timeout=300 update
    apt-get -o DPkg::Lock::Timeout=300 \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
        full-upgrade -y
    apt-get -o DPkg::Lock::Timeout=300 autoremove -y
fi

# user_step LABEL BIN CMD — run CMD as the login user when BIN is installed.
user_step() {
    local label="$1" bin="$2" cmd="$3"
    # shellcheck disable=SC2016  # expanded by the user's login shell
    local prelude='export PATH="$HOME/.local/bin:$PATH"; [ -x /home/linuxbrew/.linuxbrew/bin/brew ] && eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"; '
    if ! sudo -H -u "$user" bash -lc "${prelude}command -v $bin" >/dev/null 2>&1; then
        echo "==> $label: $bin not installed, skipping"
        return 0
    fi
    echo "==> $label"
    sudo -H -u "$user" bash -lc "${prelude}${cmd}" </dev/null ||
        echo "warning: $label failed (exit $?); continuing" >&2
}

user_step "Homebrew" brew 'brew update && brew upgrade'
# Without --force: a dotfile edited on this host is kept and fails the step
# (no TTY to ask); --keep-going still applies every other file. --init
# re-renders the chezmoi config, whose data the templates read.
user_step "Dotfiles" chezmoi 'chezmoi update --init --no-tty --keep-going'
user_step "Claude Code" claude 'claude update'
user_step "Codex CLI" codex 'CODEX_NON_INTERACTIVE=1 codex update'

echo "==> reboot"
systemctl reboot
