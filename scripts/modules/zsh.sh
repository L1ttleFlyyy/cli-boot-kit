#!/usr/bin/env bash
# zsh as the interactive shell only. The login shell stays bash, so everything
# non-interactive (`ssh host cmd`, scp, scripts, agents) runs in bash; the
# dotfiles' ~/.bashrc.d/zsh hands every interactive bash over to zsh. This
# module makes the login shell bash and makes ~/.bashrc load ~/.bashrc.d
# (Fedora's skeleton already does; Ubuntu's does not).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=scripts/modules
# shellcheck source=../lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

usage() {
    echo "Usage: zsh.sh <profile> [--dry-run]"
}

parse_runtime_args "$@"

main() {
    if [ "$DRY_RUN" != "yes" ]; then
        require_root
    fi
    load_profile "$PROFILE"

    require_command chsh
    # base-packages installs it; the handoff needs one. A dry run has not.
    if [ "$DRY_RUN" = "yes" ] && ! command -v zsh >/dev/null 2>&1; then
        warn "zsh not installed yet (base-packages installs it)"
    else
        require_command zsh
    fi

    local user home login_shell bashrc
    user="$(target_user)"
    home="$(home_for_user "$user")"
    login_shell="$(getent passwd "$user" | cut -d: -f7)"

    if [ "$login_shell" != "/bin/bash" ] && [ "$login_shell" != "/usr/bin/bash" ]; then
        log "Changing login shell for $user from ${login_shell:-none} to /bin/bash"
        run chsh -s /bin/bash "$user"
    fi

    bashrc="$home/.bashrc"
    if [ -f "$bashrc" ] && grep -q 'bashrc\.d' "$bashrc"; then
        log "$bashrc already loads ~/.bashrc.d"
        return 0
    fi
    log "Making $bashrc load ~/.bashrc.d"
    if [ "$DRY_RUN" = "yes" ]; then
        show_command_text "append ~/.bashrc.d loader to $bashrc"
        return 0
    fi
    cat >> "$bashrc" <<'BASHRC'

# Added by cli-boot-kit/scripts/modules/zsh.sh: load ~/.bashrc.d (the dotfiles'
# zsh handoff lives there).
if [ -d "$HOME/.bashrc.d" ]; then
    for rc in "$HOME"/.bashrc.d/*; do
        [ -f "$rc" ] && . "$rc"
    done
    unset rc
fi
BASHRC
    chown "$user:" "$bashrc"
}

main "$@"
