#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=scripts/modules
# shellcheck source=../lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

usage() {
    echo "Usage: auto-update.sh <profile> [--dry-run]"
}

parse_runtime_args "$@"

main() {
    if [ "$DRY_RUN" != "yes" ]; then
        require_root
    fi
    require_supported_os
    require_command systemctl
    load_profile "$PROFILE"

    local user schedule
    user="$(target_user)"
    [ "$user" != "root" ] || die "auto-update also updates the login user's tools; run via sudo from the target login user"
    # Explicit zone, so hosts in other local timezones fire at the same instant.
    schedule="${AUTO_UPDATE_SCHEDULE:-Fri *-*-* 05:00:00 America/Los_Angeles}"
    # Reject a malformed OnCalendar before writing it; read-only, so also in dry-run.
    systemd-analyze calendar "$schedule" >/dev/null ||
        die "AUTO_UPDATE_SCHEDULE is not a valid systemd OnCalendar: $schedule"

    log "Installing weekly update-and-reboot (user=$user, schedule=$schedule)"
    run install -m 0755 "$SCRIPT_DIR/auto-update/auto-update.runtime.sh" \
        "$AUTO_UPDATE_BIN"

    write_file /etc/systemd/system/cli-boot-kit-auto-update.service <<UNIT
# Managed by cli-boot-kit/scripts/modules/auto-update.sh
[Unit]
Description=cli-boot-kit weekly OS + user-tool update, then reboot
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
Environment=AUTO_UPDATE_USER=${user}
ExecStart=${AUTO_UPDATE_BIN}
UNIT

    # Stop a running timer first. systemd computes the next run from when the
    # timer was started, so a new schedule loaded in place fires at once (and
    # reboots) if its slot has passed since then.
    if systemctl is-active --quiet cli-boot-kit-auto-update.timer; then
        run systemctl stop cli-boot-kit-auto-update.timer
    fi

    # Persistent=false: a host that was off at the slot must not reboot itself
    # right after the next boot.
    write_file /etc/systemd/system/cli-boot-kit-auto-update.timer <<UNIT
# Managed by cli-boot-kit/scripts/modules/auto-update.sh
[Unit]
Description=cli-boot-kit weekly update-and-reboot

[Timer]
OnCalendar=${schedule}
Persistent=false

[Install]
WantedBy=timers.target
UNIT

    run systemctl daemon-reload
    run systemctl enable --now cli-boot-kit-auto-update.timer
    if [ "$DRY_RUN" != "yes" ]; then
        run systemctl list-timers cli-boot-kit-auto-update.timer --no-pager
    fi
}

main "$@"
