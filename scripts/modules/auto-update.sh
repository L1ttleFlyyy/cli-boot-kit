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
    # Atomic hosts too: the runtime runs uupd there instead of dnf/apt.
    require_supported_os --allow-atomic
    require_command systemctl
    load_profile "$PROFILE"

    local user tools_user schedule selinux=""
    user="$(target_user)"
    [ "$user" != "root" ] || die "auto-update also updates the login user's tools; run via sudo from the target login user"
    tools_user="${AUTO_UPDATE_TOOLS_USER:-$user}"
    id "$tools_user" >/dev/null 2>&1 || die "AUTO_UPDATE_TOOLS_USER is not a user: $tools_user"
    # Explicit zone, so hosts in other local timezones fire at the same instant.
    schedule="${AUTO_UPDATE_SCHEDULE:-Fri *-*-* 05:00:00 America/Los_Angeles}"
    # Reject a malformed OnCalendar before writing it; read-only, so also in dry-run.
    systemd-analyze calendar "$schedule" >/dev/null ||
        die "AUTO_UPDATE_SCHEDULE is not a valid systemd OnCalendar: $schedule"

    # As in uupd.service: bootc relabels the new deployment, which a confined
    # domain may not do.
    if is_fedora_atomic; then
        selinux="SELinuxContext=system_u:unconfined_r:unconfined_t:s0"
    fi

    log "Installing weekly update-and-reboot (user=$user, tools user=$tools_user, schedule=$schedule)"
    run install -m 0755 "$SCRIPT_DIR/auto-update/auto-update.runtime.sh" \
        "$AUTO_UPDATE_BIN"
    # Other repos register their update steps here (README: Weekly auto update).
    run install -d -m 0755 "$AUTO_UPDATE_HOOKS"

    write_file /etc/systemd/system/cli-boot-kit-auto-update.service <<UNIT
# Managed by cli-boot-kit/scripts/modules/auto-update.sh
[Unit]
Description=cli-boot-kit weekly OS + user-tool update, then reboot
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
Environment=AUTO_UPDATE_USER=${user}
Environment=AUTO_UPDATE_TOOLS_USER=${tools_user}
${selinux}
# Woken by the timer, the run can start before logind has finished the suspend it
# woke from, and logind refuses inhibitors until then (its PreparingForSleep):
# wait for that, at most a minute; "-": then try the inhibitor regardless.
ExecStartPre=-/usr/bin/timeout 60 /bin/sh -c 'while busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager PreparingForSleep | grep -q true; do sleep 1; done'
# A host that suspends when idle must not fall asleep mid-update.
ExecStart=/usr/bin/systemd-inhibit --what=sleep --mode=block --who=cli-boot-kit-auto-update --why="weekly update" ${AUTO_UPDATE_BIN}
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
WakeSystem=${AUTO_UPDATE_WAKE:-no}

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
