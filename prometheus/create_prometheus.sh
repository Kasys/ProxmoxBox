#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Configuration
CTID="$((${ID:-0} * 2 + 102))"
HOSTNAME=prometheus
IP="192.168.213.$((${ID:-0} * 2 + 61))/24"
GATEWAY=192.168.213.254
BRIDGE=vmbr0
PASSWORD=${PASSWORD:?Set PASSWORD environment variable}

# Storage names depend on your Proxmox installation
TEMPLATE_STORAGE=local
ROOTFS_STORAGE=local-lvm

# Download Debian template
pveam update

TEMPLATE=$(pveam available --section system | grep "debian-13-standard" | grep "amd64" | tail -1 | awk '{print $2}')

if [ -z "$TEMPLATE" ]; then
    echo "No Debian template found"
    exit 1
fi

pveam download $TEMPLATE_STORAGE $TEMPLATE

# Convert filename into Proxmox template volume ID
TEMPLATE="$TEMPLATE_STORAGE:vztmpl/$TEMPLATE"

# Remove existing container
if pct status $CTID &>/dev/null; then
    echo "Removing existing container $CTID"

    pct stop $CTID || true
    pct destroy $CTID
fi

# Create LXC
pct create $CTID $TEMPLATE \
    --hostname $HOSTNAME \
    --password $PASSWORD \
    --cores 2 \
    --memory 2048 \
    --swap 512 \
    --rootfs $ROOTFS_STORAGE:8 \
    --net0 name=eth0,bridge=$BRIDGE,ip=$IP,gw=$GATEWAY \
    --features nesting=1 \
    --unprivileged 1 \
    --onboot 1

# Start container
pct start $CTID

sleep 5

# Dings äh Port for alle sperren außer Grafaner
pct exec $CTID -- bash <<EOF
nft add rule inet filter input iifname lo accept
nft add rule inet filter input ct state established,related accept
nft add rule inet filter input tcp dport 22 accept
nft add rule inet filter input ip saddr 192.168.213.$((${ID:-0} * 2 + 60)) tcp dport 9090 accept
nft add rule inet filter input tcp dport 9090 drop
nft list ruleset > /etc/nftables.conf && systemctl enable --now nftables
EOF

# Install Prometheus
pct exec $CTID -- bash <<'EOF'
apt update
apt install -y prometheus

systemctl enable prometheus
EOF

# Put config files
pct push $CTID "$SCRIPT_DIR/prometheus.yml" "/etc/prometheus/prometheus.yml"

pct exec $CTID -- bash <<'EOF'#
systemctl restart prometheus
systemctl start prometheus

apt install -y prometheus-snmp-exporter
EOF

# Put config files
pct push $CTID "$SCRIPT_DIR/snmp.yml" "/etc/prometheus/snmp.yml"
pct push $CTID "$SCRIPT_DIR/snmp_exporter_default" "/etc/default/prometheus-snmp-exporter"

# restart arsch nötig
pct exec $CTID -- bash <<'EOF'
systemctl enable prometheus-snmp-exporter
systemctl start prometheus-snmp-exporter
systemctl restart prometheus-snmp-exporter
EOF

echo "Prometheus and exporter installed!"
echo "Open: http://$IP:9090 and http://$IP:9116"