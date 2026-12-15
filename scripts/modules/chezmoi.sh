#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=scripts/modules
# shellcheck source=../lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

usage() {
    echo "Usage: chezmoi.sh <profile> [--dry-run]"
}

parse_runtime_args "$@"

# Make Homebrew available even on a fresh host where the non-interactive
# Homebrew install has not yet added brew to the login PATH (chezmoi is normally
# provided by brew-bundle, which runs before this module).
# shellcheck disable=SC2016  # expansion is deferred to the target login shell
BREW_PRELUDE='[ -x /home/linuxbrew/.linuxbrew/bin/brew ] && eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"; '

# Run a command as the target user through a login shell with Homebrew on PATH.
# Falls back to a direct shell when already running as that user.
user_login_run() {
    local user="$1"
    local cmd="$2"

    if [ "${EUID}" -eq 0 ] && [ "$user" != "root" ]; then
        run sudo -H -u "$user" bash -lc "${BREW_PRELUDE}${cmd}"
    else
        run bash -lc "${BREW_PRELUDE}${cmd}"
    fi
}

user_has_chezmoi() {
    local user="$1"

    if [ "${EUID}" -eq 0 ] && [ "$user" != "root" ]; then
        sudo -H -u "$user" bash -lc "${BREW_PRELUDE}command -v chezmoi >/dev/null 2>&1"
    else
        bash -lc "${BREW_PRELUDE}command -v chezmoi >/dev/null 2>&1"
    fi
}

main() {
    require_supported_os --allow-atomic
    load_profile "$PROFILE"

    local user
    local repo
    user="$(target_user)"
    repo="${CHEZMOI_REPO:-l1ttleflyyy}"

    # Deliberate dry-run==apply exception: dry-run always previews the install
    # path even when chezmoi is present, so a fresh-host preview is complete.
    if [ "$DRY_RUN" = "yes" ] || ! user_has_chezmoi "$user"; then
        if [ "$DRY_RUN" != "yes" ]; then
            log "chezmoi not found on PATH; installing"
        fi
        if is_fedora; then
            if [ "$DRY_RUN" != "yes" ]; then
                require_root
            fi
            pkg_install chezmoi
        else
            # Debian/Ubuntu has no reliable chezmoi apt package; use the official
            # installer into the target user's ~/.local/bin. Expansion is
            # intentionally deferred to the target user's login shell.
            # shellcheck disable=SC2016
            user_login_run "$user" 'sh -c "$(curl -fsSL https://get.chezmoi.io)" -- -b "$HOME/.local/bin"'
        fi
    else
        log "chezmoi already installed for $user"
    fi

    # --force keeps bootstrap non-interactive: chezmoi otherwise prompts when a
    # target file changed since it last wrote it. The profile-declared dotfiles
    # are the target state, so they win.
    # On a re-run the source already exists and `chezmoi init` does not pull,
    # so update it first; init then regenerates the config from the current
    # template (a stale config misses newer template variables) and applies.
    log "Applying chezmoi dotfiles ($repo) for $user"
    # shellcheck disable=SC2016  # expanded by the target user's login shell
    user_login_run "$user" 'src="$(chezmoi source-path)"; if [ -d "$src/.git" ]; then git -C "$src" pull --ff-only; fi'
    user_login_run "$user" "chezmoi init $(printf '%q' "$repo") --apply --force"
}

main "$@"
