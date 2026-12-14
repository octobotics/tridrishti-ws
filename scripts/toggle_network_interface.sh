#!/usr/bin/env bash

set -Eeuo pipefail

PROFILE="robot-network-mode"

INTER_DEVICE_ADDRESS="10.0.0.1"
INTER_DEVICE_PEER="10.0.0.2"
INTER_DEVICE_SUBNET="10.0.0.0/24"
INTER_DEVICE_DNS="1.1.1.1,8.8.8.8"
INTER_DEVICE_DEFAULT_METRIC="50"

NORMAL_ADDRESS="192.168.0.10"
NORMAL_GATEWAY="192.168.0.1"
NORMAL_DNS="192.168.0.1,8.8.8.8,1.1.1.1"

MULTICAST_ROUTE="224.0.0.0/4"
MULTICAST_TEST_ADDRESS="239.0.0.1"
ROUTE_METRIC="10"

usage() {
    cat <<EOF
Usage: $(basename "$0") [MODE] [--interface IFACE]

Default: inter-device ($INTER_DEVICE_ADDRESS/24)

Modes:
  inter-device  Use $INTER_DEVICE_ADDRESS/24 with gateway $INTER_DEVICE_PEER
  normal        Use $NORMAL_ADDRESS/24 with gateway $NORMAL_GATEWAY
  toggle        Switch between inter-device and normal mode
  status        Show routes, DNS and the commands to configure the Linux host
  help          Show this help

Both modes route $MULTICAST_ROUTE through the selected Ethernet interface.
Use --interface IFACE to select a port when automatic detection is ambiguous.
Changing modes can disconnect an SSH session on the selected interface.
EOF
}

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

require_system() {
    command -v nmcli >/dev/null 2>&1 ||
        die "nmcli is not installed"

    command -v ip >/dev/null 2>&1 ||
        die "iproute2 is not installed"
}

detect_interface() {
    local requested="$1" action="$2"
    local devices saved device type state addresses
    local -a candidates=() matching_address=() with_carrier=()

    devices="$(LC_ALL=C nmcli -t --escape no -f DEVICE,TYPE,STATE device status)" ||
        die "could not list devices from NetworkManager"
    saved="$(nmcli -g connection.interface-name connection show id "$PROFILE" 2>/dev/null || true)"

    while IFS=: read -r device type state; do
        [[ "$type" == ethernet && "$state" != unmanaged ]] || continue
        candidates+=("$device")
        if [[ -n "$requested" ]]; then
            if [[ "$device" == "$requested" ]]; then
                printf '%s\n' "$device"
                return
            fi
            continue
        fi
        if [[ "$device" == "$saved" ]]; then
            printf '%s\n' "$device"
            return
        fi

        addresses="$(nmcli -g IP4.ADDRESS device show "$device" 2>/dev/null || true)"
        if [[ $'\n'$addresses == *$'\n'"$INTER_DEVICE_ADDRESS/"* ||
              $'\n'$addresses == *$'\n'"$NORMAL_ADDRESS/"* ]]; then
            matching_address+=("$device")
        fi
        if [[ "$(LC_ALL=C nmcli -g WIRED-PROPERTIES.CARRIER device show "$device" 2>/dev/null)" == on ]]; then
            with_carrier+=("$device")
        fi
    done <<< "$devices"

    [[ -z "$requested" ]] || die "$requested is not a NetworkManager-managed Ethernet interface"
    if (( ${#matching_address[@]} == 1 )); then
        printf '%s\n' "${matching_address[0]}"
    elif (( ${#matching_address[@]} > 1 )); then
        print_interface_choices "$action" "${matching_address[@]}"
    elif (( ${#with_carrier[@]} == 1 )); then
        printf '%s\n' "${with_carrier[0]}"
    elif (( ${#candidates[@]} == 1 )); then
        printf '%s\n' "${candidates[0]}"
    elif (( ${#candidates[@]} == 0 )); then
        die "no NetworkManager-managed Ethernet interfaces found"
    else
        if (( ${#with_carrier[@]} > 1 )); then
            print_interface_choices "$action" "${with_carrier[@]}"
        else
            print_interface_choices "$action" "${candidates[@]}"
        fi
    fi
}

print_interface_choices() {
    local action="$1" device
    shift

    printf 'Multiple Ethernet ports match. Run the command for the port you want:\n' >&2
    for device in "$@"; do
        printf '  bash %q %q --interface %q\n' "$0" "$action" "$device" >&2
    done
    return 1
}

require_root() {
    if (( EUID != 0 )); then
        exec sudo -- bash "$0" "$@"
    fi
}

ensure_profile() {
    if ! nmcli -g connection.id connection show "$PROFILE" >/dev/null 2>&1; then
        nmcli connection add \
            type ethernet \
            con-name "$PROFILE" \
            ifname "$INTERFACE"
    fi
}

verify_multicast_route() {
    local route

    route="$(ip -4 route get "$MULTICAST_TEST_ADDRESS" 2>/dev/null || true)"

    printf '\nMulticast route:\n%s\n' "${route:-not available}"

    if [[ " $route " != *" dev $INTERFACE "* ]]; then
        printf 'Warning: multicast is not using %s\n' "$INTERFACE" >&2
        return 1
    fi
}

activate_profile() {
    nmcli connection up "$PROFILE" ifname "$INTERFACE"
    verify_multicast_route
}

set_inter_device() {
    ensure_profile

    nmcli connection modify "$PROFILE" \
        connection.interface-name "$INTERFACE" \
        connection.autoconnect yes \
        connection.autoconnect-priority 999 \
        ipv4.method manual \
        ipv4.addresses "$INTER_DEVICE_ADDRESS/24" \
        ipv4.gateway "" \
        ipv4.dns "$INTER_DEVICE_DNS" \
        ipv4.dns-search "~." \
        ipv4.never-default no \
        ipv4.routes "$MULTICAST_ROUTE, 0.0.0.0/0 $INTER_DEVICE_PEER $INTER_DEVICE_DEFAULT_METRIC" \
        ipv4.route-metric "$ROUTE_METRIC" \
        ipv6.method link-local

    activate_profile

    printf '\nInter-device mode active:\n'
    printf '  Interface: %s\n' "$INTERFACE"
    printf '  Address:   %s/24\n' "$INTER_DEVICE_ADDRESS"
    printf '  Gateway:   %s (metric %s)\n' "$INTER_DEVICE_PEER" "$INTER_DEVICE_DEFAULT_METRIC"
    printf '  DNS:       %s\n' "$INTER_DEVICE_DNS"
}

set_normal() {
    ensure_profile

    nmcli connection modify "$PROFILE" \
        connection.interface-name "$INTERFACE" \
        connection.autoconnect yes \
        connection.autoconnect-priority 999 \
        ipv4.method manual \
        ipv4.addresses "$NORMAL_ADDRESS/24" \
        ipv4.gateway "$NORMAL_GATEWAY" \
        ipv4.dns "$NORMAL_DNS" \
        ipv4.dns-search "" \
        ipv4.never-default no \
        ipv4.routes "$MULTICAST_ROUTE" \
        ipv4.route-metric "$ROUTE_METRIC" \
        ipv6.method link-local

    activate_profile

    printf '\nNormal mode active:\n'
    printf '  Interface: %s\n' "$INTERFACE"
    printf '  Address:   %s/24\n' "$NORMAL_ADDRESS"
    printf '  Gateway:   %s\n' "$NORMAL_GATEWAY"
}

current_address() {
    nmcli -g IP4.ADDRESS device show "$INTERFACE" 2>/dev/null |
        awk -F/ 'NF && !seen++ { print $1 }'
}

show_host_commands() {
    cat <<EOF

Linux host setup (copy the whole block to the host that shares its internet connection):
# Prerequisite: the host has an active, saved NetworkManager profile with $INTER_DEVICE_PEER/24.
sudo bash -s <<'HOST_SETUP'
set -euo pipefail

peer="$INTER_DEVICE_PEER"
subnet="$INTER_DEVICE_SUBNET"
multicast="$MULTICAST_TEST_ADDRESS"
EOF

    cat <<'EOF'
command -v iptables >/dev/null || { printf 'Install iptables on the host first.\n' >&2; exit 1; }
addresses="$(ip -4 -o address show to "$peer/32")"
mapfile -t ports < <(awk -v addr="$peer/24" '$4 == addr && !seen[$2]++ {print $2}' <<< "$addresses")
ethernet="${1:-}"
if [[ -z "$ethernet" && "${#ports[@]}" -eq 1 ]]; then
    ethernet="${ports[0]}"
elif [[ -z "$ethernet" && "${#ports[@]}" -gt 1 ]]; then
    printf 'Multiple host ports have %s/24. Paste the block again, replacing the first command with one of these:\n' "$peer" >&2
    for port in "${ports[@]}"; do
        printf '  sudo bash -s -- %q <<%s\n' "$port" "'HOST_SETUP'" >&2
    done
    exit 1
fi
if [[ -z "$ethernet" ]] ||
    ! printf '%s\n' "${ports[@]}" | grep -Fxq -- "$ethernet"; then
    printf 'No matching host interface has %s/24. Activate the Ethernet profile first.\n' "$peer" >&2
    exit 1
fi

uplink="$(ip -4 route get 1.1.1.1 | awk 'NR == 1 {for (i = 1; i < NF; i++) if ($i == "dev") {print $(i+1); break}}')" || {
    printf 'No IPv4 route to the internet on the host.\n' >&2
    exit 1
}
if [[ -z "$uplink" || "$uplink" == "$ethernet" || "$uplink" == lo ]]; then
    printf 'The host needs an internet route on a different interface than %s.\n' "$ethernet" >&2
    exit 1
fi

printf 'Host inter-device port: %s\nHost internet uplink: %s\n' "$ethernet" "$uplink"
printf '%s\n' 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/90-jetson-ip-forward.conf
sysctl -w net.ipv4.ip_forward=1
install -d -m 0755 /etc/NetworkManager/dispatcher.d
dispatcher=/etc/NetworkManager/dispatcher.d/90-jetson-internet
{
    printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail'
    printf 'ethernet=%q\nuplink=%q\npeer=%q\nsubnet=%q\nmulticast=%q\n' \
        "$ethernet" "$uplink" "$peer" "$subnet" "$multicast"
    cat <<'HOST_SCRIPT'

[[ "${1:-}" == "$ethernet" && "${2:-}" == "up" ]] || exit 0

# Apply only when the host's inter-device IPv4 address is active.
address="$(ip -4 -o address show dev "$ethernet" to "$peer/32")"
[[ -n "$address" ]] || exit 0

ip -4 route replace "$multicast/32" dev "$ethernet" src "$peer" metric 1

ensure_rule() {
    local table="$1" chain="$2"
    shift 2

    iptables -w -t "$table" -C "$chain" "$@" 2>/dev/null ||
        iptables -w -t "$table" -I "$chain" 1 "$@"
}

ensure_rule filter FORWARD -i "$ethernet" -o "$uplink" -s "$subnet" -j ACCEPT
ensure_rule filter FORWARD -i "$uplink" -o "$ethernet" -d "$subnet" \
    -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
ensure_rule nat POSTROUTING -s "$subnet" -o "$uplink" -j MASQUERADE
HOST_SCRIPT
} > "$dispatcher"
chmod 0755 "$dispatcher"
"$dispatcher" "$ethernet" up
sysctl net.ipv4.ip_forward
ip -4 route get "$multicast"
HOST_SETUP

Jetson checks (after switching to inter-device mode):
ip -4 route get 1.1.1.1
ping -c 3 1.1.1.1
getent ahostsv4 example.com
EOF
}

show_status() {
    local address active_profile mode multicast_status=0

    address="$(current_address || true)"
    active_profile="$(
        nmcli -g GENERAL.CONNECTION device show "$INTERFACE" 2>/dev/null || true
    )"

    case "$address" in
        "$INTER_DEVICE_ADDRESS") mode="inter-device" ;;
        "$NORMAL_ADDRESS")       mode="normal" ;;
        "")                      mode="unconfigured" ;;
        *)                       mode="other" ;;
    esac

    printf 'Interface:      %s\n' "$INTERFACE"
    printf 'Mode:           %s\n' "$mode"
    printf 'IPv4 address:   %s\n' "${address:-none}"
    printf 'Active profile: %s\n' "${active_profile:---}"

    printf '\nRoutes on %s:\n' "$INTERFACE"
    ip -4 route show dev "$INTERFACE"

    printf '\nRoute to 1.1.1.1:\n'
    ip -4 route get 1.1.1.1 || true

    printf '\nDNS servers on %s:\n' "$INTERFACE"
    nmcli -f IP4.DNS device show "$INTERFACE"
    if command -v resolvectl >/dev/null 2>&1; then
        resolvectl domain "$INTERFACE" || true
    fi

    verify_multicast_route || multicast_status=$?
    show_host_commands
    return "$multicast_status"
}

main() {
    local action=inter-device requested_interface=""

    if [[ $# -gt 0 && "$1" != --interface ]]; then
        action="$1"
        shift
    fi
    if [[ $# -gt 0 ]]; then
        if [[ $# -ne 2 || "$1" != --interface || -z "$2" ]]; then
            usage >&2
            return 2
        fi
        requested_interface="$2"
    fi

    case "$action" in
        help|-h|--help)
            usage
            return
            ;;
        inter-device|interdevice|device|normal|node|toggle|status)
            require_system
            if ! INTERFACE="$(detect_interface "$requested_interface" "$action")"; then
                if [[ "$action" == status ]]; then
                    show_host_commands
                fi
                return 1
            fi
            ;;
        *)
            usage >&2
            exit 2
            ;;
    esac

    case "$action" in
        inter-device|interdevice|device)
            require_root "$action" --interface "$INTERFACE"
            set_inter_device
            ;;
        normal|node)
            require_root "$action" --interface "$INTERFACE"
            set_normal
            ;;
        toggle)
            require_root "$action" --interface "$INTERFACE"

            if [[ "$(current_address || true)" == "$INTER_DEVICE_ADDRESS" ]]; then
                set_normal
            else
                set_inter_device
            fi
            ;;
        status)
            show_status
            ;;
    esac
}

main "$@"
