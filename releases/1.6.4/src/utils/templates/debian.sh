
#!/bin/sh
# Smart Debian Static IP Configuration
# POSIX Shell compatible
# Supported: NetworkManager / systemd-networkd / ifupdown

set -eu

# ==================================================
# User configuration
# ==================================================

IPADDR=#{address}
NETMASK=#{netmask}
GATEWAY=#{gateway}
DNS1=#{dns1}
DNS2=#{dns2}

# ==================================================

BACKUP_DIR="/var/backups/smart-set-static-ip"
MANAGED_FILE_PREFIX="opendesk"

log() {
    echo "[INFO] $*"
}

error() {
    echo "[ERROR] $*" >&2
    exit 1
}

# ==================================================
# Root check
# ==================================================

if [ "$(id -u)" -ne 0 ]; then
    error "Please run as root"
fi

# ==================================================
# IPv4 validation
# ==================================================

valid_ipv4() {
    awk -v ip="$1" '
    BEGIN {
        n = split(ip, a, ".")
        if (n != 4) exit 1

        for (i = 1; i <= 4; i++) {
            if (a[i] !~ /^[0-9]+$/) exit 1
            if (length(a[i]) > 3) exit 1
            if (a[i] + 0 > 255) exit 1
        }
        exit 0
    }'
}

case "$IPADDR" in
    *'#{'*) error "IPADDR is not configured" ;;
esac

case "$NETMASK" in
    *'#{'*) error "NETMASK is not configured" ;;
esac

case "$GATEWAY" in
    *'#{'*) error "GATEWAY is not configured" ;;
esac

valid_ipv4 "$IPADDR" || error "Invalid IP address: $IPADDR"
valid_ipv4 "$NETMASK" || error "Invalid netmask: $NETMASK"
valid_ipv4 "$GATEWAY" || error "Invalid gateway: $GATEWAY"

# ==================================================
# Netmask to CIDR
# ==================================================

mask_to_prefix() {
    awk -F. -v mask="$1" '
    BEGIN {
        n = split(mask, a, ".")

        if (n != 4) exit 1

        prefix = 0
        zero_seen = 0

        for (i = 1; i <= 4; i++) {
            if (a[i] !~ /^[0-9]+$/ || length(a[i]) > 3 || a[i] + 0 > 255)
                exit 1

            value = a[i] + 0

            for (j = 0; j < 8; j++) {
                bit = int(value / 128)
                value = (value * 2) % 256

                if (bit == 1) {
                    if (zero_seen) exit 1
                    prefix++
                } else {
                    zero_seen = 1
                }
            }
        }

        print prefix
    }'
}

PREFIX=$(mask_to_prefix "$NETMASK") || error "Invalid subnet mask"

# ==================================================
# DNS validation
# ==================================================

DNS_SPACE=""
DNS_CSV=""

if [ -n "$DNS1" ]; then
    case "$DNS1" in
        *'#{'*) DNS1="" ;;
    esac
fi

if [ -n "$DNS2" ]; then
    case "$DNS2" in
        *'#{'*) DNS2="" ;;
    esac
fi

if [ -n "$DNS1" ]; then
    valid_ipv4 "$DNS1" || error "Invalid DNS1: $DNS1"
    DNS_SPACE="$DNS1"
    DNS_CSV="$DNS1"
fi

if [ -n "$DNS2" ]; then
    valid_ipv4 "$DNS2" || error "Invalid DNS2: $DNS2"

    if [ -n "$DNS_SPACE" ]; then
        DNS_SPACE="$DNS_SPACE $DNS2"
        DNS_CSV="$DNS_CSV,$DNS2"
    else
        DNS_SPACE="$DNS2"
        DNS_CSV="$DNS2"
    fi
fi

if [ -z "$DNS_SPACE" ]; then
    error "At least one DNS server is required"
fi

# ==================================================
# Detect network interface
# ==================================================

IFACE=""

# First: UP non-loopback interface
IFACE=$(
    ip -o link show up 2>/dev/null |
    awk -F': ' '{print $2}' |
    cut -d@ -f1 |
    grep -v '^lo$' |
    head -n 1 || true
)

# Second: interface with carrier
if [ -z "$IFACE" ]; then
    for path in /sys/class/net/*; do
        name=$(basename "$path")

        [ "$name" = "lo" ] && continue

        if [ -f "$path/carrier" ]; then
            carrier=$(cat "$path/carrier" 2>/dev/null || true)

            if [ "$carrier" = "1" ]; then
                IFACE="$name"
                break
            fi
        fi
    done
fi

# Third: first non-loopback interface
if [ -z "$IFACE" ]; then
    for path in /sys/class/net/*; do
        name=$(basename "$path")

        [ "$name" = "lo" ] && continue

        IFACE="$name"
        break
    done
fi

[ -n "$IFACE" ] || error "No network interface found"

log "Interface: $IFACE"
log "IP: $IPADDR/$PREFIX"
log "Gateway: $GATEWAY"
log "DNS: $DNS_CSV"

# ==================================================
# Detect actual network manager
# ==================================================

MANAGER=""
NM_CONNECTION=""
NETWORK_FILE=""

# 1. NetworkManager
if command -v nmcli >/dev/null 2>&1 &&
   systemctl is-active --quiet NetworkManager; then

    NM_MANAGED=$(
        nmcli -g GENERAL.NM-MANAGED device show "$IFACE" 2>/dev/null ||
        true
    )

    if [ "$NM_MANAGED" = "yes" ]; then
        MANAGER="NetworkManager"

        NM_CONNECTION=$(
            nmcli -g GENERAL.CONNECTION device show "$IFACE" 2>/dev/null ||
            true
        )
    fi
fi

# 2. systemd-networkd
if command -v networkctl >/dev/null 2>&1 &&
   systemctl is-active --quiet systemd-networkd; then

    NETWORK_FILE=$(
        networkctl status --no-pager "$IFACE" 2>/dev/null |
        sed -n 's/^[[:space:]]*Network File: //p' |
        head -n 1 || true
    )

    if [ -n "$NETWORK_FILE" ] && [ "$NETWORK_FILE" != "n/a" ]; then
        if [ -n "$MANAGER" ]; then
            error "Multiple network managers detected"
        fi

        MANAGER="systemd-networkd"
    fi
fi

# 3. ifupdown
if systemctl is-active --quiet networking; then

    IFUPDOWN_CONFIG=""

    for cfg in /etc/network/interfaces /etc/network/interfaces.d/*; do
        [ -f "$cfg" ] || continue

        if awk -v iface="$IFACE" '
            $1 == "iface" && $2 == iface { found = 1 }
            $1 == "auto" {
                for (i = 2; i <= NF; i++)
                    if ($i == iface) found = 1
            }
            $1 == "allow-hotplug" {
                for (i = 2; i <= NF; i++)
                    if ($i == iface) found = 1
            }
            END { exit !found }
        ' "$cfg"; then
            IFUPDOWN_CONFIG="yes"
            break
        fi
    done

    if [ -n "$IFUPDOWN_CONFIG" ]; then
        if [ -n "$MANAGER" ]; then
            error "Multiple network managers detected"
        fi

        MANAGER="ifupdown"
    fi
fi

if [ -z "$MANAGER" ]; then
    error "Cannot determine the network manager for $IFACE"
fi

log "Detected network manager: $MANAGER"

# ==================================================
# Backup
# ==================================================

mkdir -p "$BACKUP_DIR"

TIMESTAMP=$(date +%Y%m%d_%H%M%S)

backup_file() {
    BACKUP_SOURCE="$1"

    if [ -f "$BACKUP_SOURCE" ]; then
        BACKUP_DEST="$BACKUP_DIR$BACKUP_SOURCE.$TIMESTAMP"

        mkdir -p "$(dirname "$BACKUP_DEST")"
        cp -p "$BACKUP_SOURCE" "$BACKUP_DEST"
    fi
}

# ==================================================
# NetworkManager configuration
# ==================================================

configure_networkmanager() {

    log "Configuring NetworkManager..."

    if [ -z "$NM_CONNECTION" ] || [ "$NM_CONNECTION" = "--" ]; then
        error "No active NetworkManager connection found for $IFACE"
    fi

    # Backup connection profiles
    if [ -d /etc/NetworkManager/system-connections ]; then
        mkdir -p "$BACKUP_DIR/NetworkManager"

        cp -a /etc/NetworkManager/system-connections \
            "$BACKUP_DIR/NetworkManager/system-connections.$TIMESTAMP"
    fi

    log "Connection: $NM_CONNECTION"

    nmcli connection modify "$NM_CONNECTION" \
        ipv4.method manual \
        ipv4.addresses "$IPADDR/$PREFIX" \
        ipv4.gateway "$GATEWAY" \
        ipv4.dns "$DNS_CSV" \
        ipv4.ignore-auto-dns yes \
        ipv4.ignore-auto-routes yes \
        connection.autoconnect yes

    nmcli connection up "$NM_CONNECTION" ifname "$IFACE"

    log "NetworkManager configuration applied"
}

# ==================================================
# systemd-networkd configuration
# ==================================================

configure_networkd() {

    log "Configuring systemd-networkd..."

    mkdir -p /etc/systemd/network

    CONFIG_FILE="/etc/systemd/network/00-${MANAGED_FILE_PREFIX}-${IFACE}.network"

    if [ -n "$NETWORK_FILE" ] && [ "$NETWORK_FILE" != "$CONFIG_FILE" ]; then
        error "Interface is managed by existing file: $NETWORK_FILE"
    fi

    backup_file "$CONFIG_FILE"

    cat > "$CONFIG_FILE" <<EOF
# Managed by smart-set-static-ip.sh

[Match]
Name=$IFACE

[Network]
DHCP=no
Address=$IPADDR/$PREFIX
Gateway=$GATEWAY
EOF

    for dns in $DNS_SPACE; do
        echo "DNS=$dns" >> "$CONFIG_FILE"
    done

    ip -4 addr flush dev "$IFACE"

    networkctl reload
    networkctl reconfigure "$IFACE"

    log "systemd-networkd configuration applied"
}

# ==================================================
# ifupdown configuration
# ==================================================

configure_ifupdown() {

    log "Configuring ifupdown..."

    command -v ifup >/dev/null 2>&1 || error "ifup command not found"
    command -v ifdown >/dev/null 2>&1 || error "ifdown command not found"

    mkdir -p /etc/network/interfaces.d

    CONFIG_FILE="/etc/network/interfaces.d/${MANAGED_FILE_PREFIX}-${IFACE}"

    # Check existing interface configuration
    EXISTING_CONFIG=""

    for cfg in /etc/network/interfaces /etc/network/interfaces.d/*; do
        [ -f "$cfg" ] || continue

        if awk -v iface="$IFACE" '
            $1 == "iface" && $2 == iface { found = 1 }
            $1 == "auto" {
                for (i = 2; i <= NF; i++)
                    if ($i == iface) found = 1
            }
            $1 == "allow-hotplug" {
                for (i = 2; i <= NF; i++)
                    if ($i == iface) found = 1
            }
            END { exit !found }
        ' "$cfg"; then
            EXISTING_CONFIG="$cfg"
            break
        fi
    done

    if [ -n "$EXISTING_CONFIG" ] && [ "$EXISTING_CONFIG" != "$CONFIG_FILE" ]; then
        error "Existing ifupdown configuration found: $EXISTING_CONFIG"
    fi

    backup_file "$CONFIG_FILE"

    # Ensure interfaces.d is included
    if ! awk '
        $1 == "source" || $1 == "source-directory" {
            if (index($0, "interfaces.d") > 0) found = 1
        }
        END { exit !found }
    ' /etc/network/interfaces; then

        backup_file /etc/network/interfaces

        {
            echo ""
            echo "source /etc/network/interfaces.d/*"
        } >> /etc/network/interfaces
    fi

    cat > "$CONFIG_FILE" <<EOF
# Managed by smart-set-static-ip.sh

auto $IFACE
iface $IFACE inet static
    address $IPADDR
    netmask $NETMASK
    gateway $GATEWAY
EOF

    if command -v resolvconf >/dev/null 2>&1; then
        for dns in $DNS_SPACE; do
            echo "    dns-nameservers $dns" >> "$CONFIG_FILE"
        done
    fi

    # Apply configuration
    ifdown --force "$IFACE" 2>/dev/null || true

    ip -4 addr flush dev "$IFACE"

    ifup "$IFACE"

    # DNS fallback
    if ! command -v resolvconf >/dev/null 2>&1; then

        if [ -L /etc/resolv.conf ]; then
            log "WARNING: resolv.conf is a symlink. DNS was not modified."
        else
            backup_file /etc/resolv.conf

            {
                for dns in $DNS_SPACE; do
                    echo "nameserver $dns"
                done
            } > /etc/resolv.conf

            chmod 644 /etc/resolv.conf
        fi
    fi

    log "ifupdown configuration applied"
}

# ==================================================
# Apply configuration
# ==================================================

case "$MANAGER" in

    NetworkManager)
        configure_networkmanager
        ;;

    systemd-networkd)
        configure_networkd
        ;;

    ifupdown)
        configure_ifupdown
        ;;

    *)
        error "Unsupported manager: $MANAGER"
        ;;
esac

# ==================================================
# Verification
# ==================================================

sleep 2

echo ""
echo "=========================================="
echo " Network configuration completed"
echo "=========================================="

echo "Manager:   $MANAGER"
echo "Interface: $IFACE"
echo "IP:        $IPADDR/$PREFIX"
echo "Gateway:   $GATEWAY"
echo "DNS:       $DNS_CSV"

echo ""
echo "Current IPv4 addresses:"
ip -4 addr show dev "$IFACE"

echo ""
echo "Current default routes:"
ip -4 route show default

echo ""
echo "DNS configuration:"
cat /etc/resolv.conf 2>/dev/null || true

echo ""
echo "Backup directory: $BACKUP_DIR"

# Verify expected IP
if ip -o -4 addr show dev "$IFACE" |
    awk -v target="$IPADDR/$PREFIX" '$4 == target { found = 1 }
    END { exit !found }'; then

    echo "[SUCCESS] Static IP configuration verified"
else
    error "Expected IP $IPADDR/$PREFIX was not found on $IFACE"
fi

echo "Done."
