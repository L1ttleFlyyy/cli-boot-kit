#!/usr/bin/env bash
# Egress proxy for hosts that cannot reach GitHub & co. directly (a host in
# mainland China, behind a local proxy client). With EGRESS_PROXY set, the
# proxy variables go into a managed block of /etc/environment: pam_env loads it
# for SSH logins and for every `sudo -u <user>` the other modules and the weekly
# auto-update use, so Homebrew, chezmoi and git all reach out through it.
# load_profile also exports it for this kit's own commands. Unset, the block is
# removed. The proxy client itself is the host's business, not the kit's.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=scripts/modules
# shellcheck source=../lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

usage() {
    echo "Usage: egress-proxy.sh <profile> [--dry-run]"
}

parse_runtime_args "$@"

ENV_FILE=/etc/environment
BEGIN_MARK="# BEGIN cli-boot-kit egress-proxy"
END_MARK="# END cli-boot-kit egress-proxy"

main() {
    if [ "$DRY_RUN" != "yes" ]; then
        require_root
    fi
    load_profile "$PROFILE"

    local current desired
    current="$(cat "$ENV_FILE" 2>/dev/null || true)"
    desired="$(printf '%s\n' "$current" | sed "/^${BEGIN_MARK}\$/,/^${END_MARK}\$/d")"
    if [ -n "${EGRESS_PROXY:-}" ]; then
        log "Routing login and sudo sessions through $EGRESS_PROXY"
        desired="$desired
$BEGIN_MARK
http_proxy=$EGRESS_PROXY
https_proxy=$EGRESS_PROXY
HTTP_PROXY=$EGRESS_PROXY
HTTPS_PROXY=$EGRESS_PROXY
no_proxy=$EGRESS_NO_PROXY
NO_PROXY=$EGRESS_NO_PROXY
$END_MARK"
    else
        info "EGRESS_PROXY is empty; no proxy in $ENV_FILE."
    fi

    if [ "$current" = "$desired" ]; then
        log "$ENV_FILE already as declared"
        return 0
    fi
    printf '%s\n' "$desired" | write_file "$ENV_FILE"
}

main "$@"
