#!/bin/bash
set -eE

${repr_logging}

${repr_VITRUM_SERVER}

# ==============================
# Client segregate logic
# ==============================

if [[ "$ASSUME_ROOT" != true && "$(id -u)" != 0 ]]; then
    log_fatal "Must run as root"
    exit 1
fi

log_notify "Segregating Vitrum client configuration"

# --- 1. Remove CA certificate from trust store ---
log_info "Removing VitrumCA from system trust store"
if [ -f /usr/local/share/ca-certificates/VitrumCA.crt ]; then
    rm -f /usr/local/share/ca-certificates/VitrumCA.crt
    update-ca-certificates
elif [ -f /etc/pki/ca-trust/source/anchors/VitrumCA.pem ]; then
    rm -f /etc/pki/ca-trust/source/anchors/VitrumCA.pem
    update-ca-trust
elif [ -f /etc/pki/trust/anchors/VitrumCA.pem ]; then
    rm -f /etc/pki/trust/anchors/VitrumCA.pem
    update-ca-certificates
elif [ -f /mingw64/ssl/certs/ca-bundle.crt ]; then
    sed -i '/### VITRUM_CA BEGIN/,/### VITRUM_CA END/d' /mingw64/ssl/certs/ca-bundle.crt
else
    log_warn "VitrumCA not found in standard locations"
fi
# Clean up any dangling symlinks in common cert directories
rm -f /etc/ssl/certs/VitrumCA.pem 2>/dev/null || true

# --- 2. Remove Vitrum entries from /etc/hosts ---
log_info "Restoring /etc/hosts"
start_marker="### VITRUM_MIRRORED_DOMAINS BEGIN"
end_marker="### VITRUM_MIRRORED_DOMAINS END"

tmp_hosts="/tmp/vitrum_hosts_segregate.$$"
cp /etc/hosts "$tmp_hosts"
sed -i "/$start_marker/,/$end_marker/d" "$tmp_hosts"
command mv "$tmp_hosts" /etc/hosts

# --- 3. Remove git wrapper ---
log_info "Removing git wrapper"
rm -rf /usr/local/share/vitrum

# --- 4. Remove PATH modifications ---
log_info "Removing PATH modifications"
rm -f /etc/profile.d/vitrum-git.sh

for bashrc in /etc/bash.bashrc /etc/bashrc; do
    if [ -f "$bashrc" ]; then
        sed -i '/\/usr\/local\/share\/vitrum\/bin/d' "$bashrc"
    fi
done

# --- 5. Remove Docker DNS (if configured) ---
if docker inspect vitrum-dnsmasq &>/dev/null 2>&1; then
    log_info "Removing Docker DNS configuration"
    docker rm -f vitrum-dnsmasq 2>/dev/null || true
    rm -rf "${BASE:-/data/vitrum}/dnsmasq"

    if [ -f /etc/docker/daemon.json ] && command -v jq &>/dev/null; then
        docker_ip=$(ip -4 addr show docker0 2>/dev/null | grep -oP '(?<=inet )\S+' | cut -d/ -f1)
        if [[ -n "$docker_ip" ]]; then
            jq --arg ip "$docker_ip" '
                if .dns then .dns |= map(select(. != $ip)) |
                if .dns == [] then del(.dns) else . end
                else . end
            ' /etc/docker/daemon.json > /tmp/daemon.json.$$ && mv /tmp/daemon.json.$$ /etc/docker/daemon.json
            systemctl restart docker 2>/dev/null || true
        fi
    fi
fi

# --- 6. Remove /etc/vitrum ---
rm -rf /etc/vitrum

log_notify "Vitrum client segregation complete"
log_info "Start a new shell for changes to take effect"
