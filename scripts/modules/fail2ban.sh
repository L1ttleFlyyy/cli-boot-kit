#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=scripts/modules
# shellcheck source=../lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

usage() {
    echo "Usage: fail2ban.sh <profile> [--dry-run]"
}

parse_runtime_args "$@"

main() {
    if [ "$DRY_RUN" != "yes" ]; then
        require_root
    fi
    require_supported_os
    require_command systemctl
    load_profile "$PROFILE"

    local ssh_port
    local banaction
    local tailnet
    ssh_port="${SSH_PORT:?SSH_PORT must be set in the profile or config/ssh.env}"
    tailnet="${TRUSTED_TAILNET_CIDR:-100.64.0.0/10}"

    log "Installing fail2ban"
    if is_fedora; then
        pkg_install fail2ban fail2ban-firewalld
        banaction="firewallcmd-rich-rules"
    else
        pkg_install fail2ban
        banaction="ufw"
    fi

    log "Writing fail2ban sshd jail (banaction=$banaction)"
    run install -d -m 755 /etc/fail2ban/jail.d
    write_file /etc/fail2ban/jail.d/sshd.local <<EOF
# Managed by cli-boot-kit/scripts/modules/fail2ban.sh
[sshd]
enabled = true
port = ${ssh_port}
filter = sshd[mode=aggressive]
backend = systemd
maxretry = 3
banaction = ${banaction}
findtime = 10800
# Incremental bans: a first offence (often our own key-scan or host-key
# mismatch, which mode=aggressive counts) costs 1h; each repeat doubles,
# capped at 5 weeks, so persistent scanners still end up banned long.
bantime = 3600
bantime.increment = true
bantime.maxtime = 3024000
ignoreip = 127.0.0.0/8 ::1 ${tailnet}${FAIL2BAN_EXTRA_IGNOREIP:+ ${FAIL2BAN_EXTRA_IGNOREIP}}
EOF

    # bantime.increment counts past bans from the fail2ban DB, which by default
    # forgets them after 1 day; keep history at least as long as maxtime.
    run install -d -m 755 /etc/fail2ban/fail2ban.d
    write_file /etc/fail2ban/fail2ban.d/cli-boot-kit.local <<EOF
# Managed by cli-boot-kit/scripts/modules/fail2ban.sh
[Definition]
dbpurgeage = 3024000
EOF

    run systemctl enable fail2ban
    run systemctl restart fail2ban
    if [ "$DRY_RUN" != "yes" ]; then
        wait_for_sshd_jail
        run fail2ban-client status sshd
    fi
}

# The client socket comes up asynchronously after restart; poll instead of a
# fixed sleep so a slow start doesn't abort the whole bootstrap via set -e.
wait_for_sshd_jail() {
    local tries=0
    until fail2ban-client status sshd >/dev/null 2>&1; do
        tries=$((tries + 1))
        [ "$tries" -lt 15 ] ||
            die "fail2ban sshd jail not up after 15s; check: fail2ban-client status sshd"
        sleep 1
    done
}

main "$@"
