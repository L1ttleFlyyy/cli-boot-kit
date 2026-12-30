#!/usr/bin/env bash
# OS abstraction for cli-boot-kit.
#
# Sourced by lib/common.sh. Provides platform detection plus package-manager,
# firewall, and SELinux helpers so modules can stay distro-agnostic. Functions
# here rely on run/show_command/info/die from common.sh, so this file is sourced
# after those are defined.

OS_ID=""
OS_ID_LIKE=""
OS_VERSION_ID=""
# Deduplicates apt-get update. Inherited from the environment so bootstrap.sh
# can refresh once up front and export it — modules run as child processes, so
# without the inherit each of them would re-run apt-get update. A module run
# standalone still refreshes on first use.
APT_INDEX_UPDATED="${APT_INDEX_UPDATED:-no}"

# apt fails immediately when another apt/dpkg holds the lock instead of
# waiting. A fresh boot routinely races the apt-daily / unattended-upgrades
# timers (seen in the wild: bootstrap died mid-run on the dpkg frontend lock
# while apt-daily.service was active), so every apt-get call waits up to this
# many seconds for the lock. dnf queues on its own lock natively.
APT_LOCK_TIMEOUT=300

os_detect() {
    if [ -n "$OS_ID" ]; then
        return 0
    fi
    if [ ! -r /etc/os-release ]; then
        die "cannot read /etc/os-release"
    fi
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_ID="${ID:-}"
    OS_ID_LIKE="${ID_LIKE:-}"
    # shellcheck disable=SC2034  # consumed by callers (e.g. bootstrap.sh)
    OS_VERSION_ID="${VERSION_ID:-}"
}

is_fedora() {
    os_detect
    [ "$OS_ID" = "fedora" ]
}

is_ubuntu() {
    os_detect
    [ "$OS_ID" = "ubuntu" ]
}

is_debian_like() {
    os_detect
    case " $OS_ID $OS_ID_LIKE " in
        *" debian "*) return 0 ;;
    esac
    [ "$OS_ID" = "ubuntu" ]
}

# Fedora Atomic derivatives (Bazzite, Kinoite, other uBlue images): rpm-ostree
# images with ID_LIKE=fedora and no dnf package flow. Only the user-level
# modules (homebrew, brew-bundle, chezmoi, developer-tools) support them.
is_fedora_atomic() {
    os_detect
    [ -e /run/ostree-booted ] || return 1
    case " $OS_ID $OS_ID_LIKE " in
        *" fedora "*) return 0 ;;
    esac
    return 1
}

# require_supported_os [--allow-atomic] — user-level modules pass
# --allow-atomic; system modules (dnf/apt, SSH, firewall) keep rejecting
# Fedora Atomic hosts.
require_supported_os() {
    os_detect
    if is_fedora || is_debian_like; then
        return 0
    fi
    if [ "${1:-}" = "--allow-atomic" ] && is_fedora_atomic; then
        return 0
    fi
    die "unsupported OS: ID=${OS_ID:-unknown}; cli-boot-kit targets Fedora and Debian/Ubuntu (user-level modules also accept Fedora Atomic)"
}

pkg_manager() {
    if command -v dnf >/dev/null 2>&1; then
        printf 'dnf\n'
    elif command -v apt-get >/dev/null 2>&1; then
        printf 'apt\n'
    else
        printf 'none\n'
    fi
}

pkg_refresh() {
    case "$(pkg_manager)" in
        apt)
            if [ "$APT_INDEX_UPDATED" != "yes" ]; then
                run apt-get -o "DPkg::Lock::Timeout=${APT_LOCK_TIMEOUT}" update
                APT_INDEX_UPDATED="yes"
            fi
            ;;
        dnf|none) : ;;
    esac
}

pkg_install() {
    case "$(pkg_manager)" in
        dnf)
            run dnf install -y "$@"
            ;;
        apt)
            pkg_refresh
            run env DEBIAN_FRONTEND=noninteractive \
                apt-get -o "DPkg::Lock::Timeout=${APT_LOCK_TIMEOUT}" install -y "$@"
            ;;
        *)
            die "no supported package manager (dnf/apt-get) found"
            ;;
    esac
}

system_upgrade() {
    case "$(pkg_manager)" in
        dnf)
            run dnf upgrade --refresh -y
            ;;
        apt)
            pkg_refresh
            run env DEBIAN_FRONTEND=noninteractive \
                apt-get -o "DPkg::Lock::Timeout=${APT_LOCK_TIMEOUT}" full-upgrade -y
            ;;
        *)
            die "no supported package manager (dnf/apt-get) found"
            ;;
    esac
}

selinux_enforcing() {
    command -v getenforce >/dev/null 2>&1 && [ "$(getenforce 2>/dev/null)" = "Enforcing" ]
}

has_semanage() {
    command -v semanage >/dev/null 2>&1
}

firewall_kind() {
    if command -v firewall-cmd >/dev/null 2>&1; then
        printf 'firewalld\n'
    elif command -v ufw >/dev/null 2>&1; then
        printf 'ufw\n'
    elif is_fedora; then
        printf 'firewalld\n'
    else
        printf 'ufw\n'
    fi
}

# Deliberate dry-run==apply exception: in dry-run this reports active so the
# preview shows the firewall rules a real apply would add, even on a host where
# firewalld has not been started yet.
firewalld_active() {
    [ "${DRY_RUN:-no}" = "yes" ] || systemctl is-active --quiet firewalld
}

# ensure_ufw — install ufw if missing. Some cloud images ship
# iptables-persistent instead (OCI's Ubuntu 26.04): apt removes it, because ufw
# Breaks it, but the rules it loaded at boot stay in the kernel until reboot, and
# their catch-all REJECT shadows every port ufw opens (SSH on its new port would
# lock us out). Delete only those rules: a full flush would also drop what Docker
# or Tailscale inserted on a re-run.
ensure_ufw() {
    command -v ufw >/dev/null 2>&1 && return 0
    log "Installing ufw"
    pkg_install ufw
    local chain
    for chain in INPUT FORWARD; do
        if iptables -C "$chain" -j REJECT --reject-with icmp-host-prohibited 2>/dev/null; then
            run iptables -D "$chain" -j REJECT --reject-with icmp-host-prohibited
        fi
    done
}

# firewall_allow_port PORT [PROTO]
firewall_allow_port() {
    local port="$1"
    local proto="${2:-tcp}"

    case "$(firewall_kind)" in
        firewalld)
            if firewalld_active; then
                run firewall-cmd --permanent --add-port="${port}/${proto}"
                run firewall-cmd --reload
            else
                info "firewalld is not active; skipping firewall port ${port}/${proto}"
            fi
            ;;
        ufw)
            ensure_ufw
            run ufw allow "${port}/${proto}"
            ;;
        *)
            info "no supported firewall manager; skipping port ${port}/${proto}"
            ;;
    esac
}

# firewalld_zone_for_netdev NETDEV — echo the firewalld zone bound to NETDEV, or
# the default zone when NETDEV has no explicit assignment (the common case under
# NetworkManager / systemd-networkd). Read-only, so it is safe to call in dry-run
# and the previewed --zone matches what a real apply would target.
firewalld_zone_for_netdev() {
    local netdev="$1"
    local zone=""

    if [ -n "$netdev" ]; then
        zone="$(firewall-cmd --get-zone-of-interface="$netdev" 2>/dev/null || true)"
    fi
    case "$zone" in
        ""|"no zone")
            zone="$(firewall-cmd --get-default-zone 2>/dev/null || printf 'public\n')"
            ;;
    esac
    printf '%s\n' "$zone"
}

# firewall_allow_port_on_netdev PORT PROTO NETDEV — open PORT/PROTO for inbound
# traffic arriving on NETDEV. ufw has no per-interface zones, so it opens the
# port globally; firewalld targets the zone actually bound to NETDEV (falling
# back to the default zone) so the rule lands where the traffic arrives instead
# of on whatever the default zone happens to be — the physical NIC is not always
# in the default zone.
firewall_allow_port_on_netdev() {
    local port="$1"
    local proto="$2"
    local netdev="$3"

    case "$(firewall_kind)" in
        firewalld)
            if firewalld_active; then
                local zone
                zone="$(firewalld_zone_for_netdev "$netdev")"
                info "Opening ${port}/${proto} on firewalld zone ${zone} (interface ${netdev:-unknown})"
                run firewall-cmd --permanent --zone="$zone" --add-port="${port}/${proto}"
                run firewall-cmd --reload
            else
                info "firewalld is not active; skipping firewall port ${port}/${proto}"
            fi
            ;;
        ufw)
            ensure_ufw
            run ufw allow "${port}/${proto}"
            ;;
        *)
            info "no supported firewall manager; skipping port ${port}/${proto}"
            ;;
    esac
}

# ssh_unit echoes the unit name used to (re)start the SSH daemon.
ssh_unit() {
    if is_fedora; then
        printf 'sshd\n'
    else
        printf 'ssh\n'
    fi
}

# ssh_socket_activated returns success when sshd is started via ssh.socket
# (Debian/Ubuntu default). In that model the listening port is derived from
# sshd_config by systemd-ssh-generator, and ssh.socket must be reloaded.
ssh_socket_activated() {
    is_debian_like || return 1
    systemctl list-unit-files ssh.socket >/dev/null 2>&1 || return 1
    [ "$(systemctl is-enabled ssh.socket 2>/dev/null)" = "enabled" ] ||
        systemctl is-active --quiet ssh.socket
}
