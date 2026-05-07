#!/bin/bash
set -eE

${repr_logging}

${repr_VITRUM_SERVER}

${repr_dns}
${repr_misc}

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
    del_vitrum_section /mingw64/ssl/certs/ca-bundle.crt '###'
else
    log_warn "VitrumCA not found in standard locations"
fi
# Clean up any dangling symlinks in common cert directories
rm -f /etc/ssl/certs/VitrumCA.{pem,crt} 2>/dev/null || true

# --- 1b. Remove Docker registry CA certificates ---
if [ -d /etc/docker/certs.d ]; then
    log_info "Removing Vitrum Docker registry certificates"
    find /etc/docker/certs.d -mindepth 2 -maxdepth 2 -name 'added_by_vitrum' | while read -r marker; do
        dir=$(dirname "$marker")
        rm -f "$dir/ca.crt" "$marker"
        rmdir "$dir" 2>/dev/null || true
    done
    rmdir /etc/docker/certs.d 2>/dev/null || true
fi

# --- 2. Restore /etc/hosts and /etc/resolv.conf ---
log_info "Restoring '/etc/hosts' (or '/etc/resolv.conf')"

if (! command -v systemctl >/dev/null 2>&1) || (! systemctl list-unit-files | grep -wq vitrum-coredns-public); then
    # server + client side on the same machine.
    del_vitrum_section /etc/hosts '###'
fi
del_vitrum_section /etc/resolv.conf '###'

# --- 3. Remove git wrapper ---
log_info "Removing git wrapper"
rm -rf /usr/local/share/vitrum

# --- 4. Remove PATH modifications ---
log_info "Removing PATH modifications"
rm -f /etc/profile.d/vitrum*.sh

for bashrc in /etc/bash.bashrc /etc/bashrc; do
    if [ -f "$bashrc" ]; then
        del_vitrum_section "$bashrc" '###'
    fi
done

# --- 5. Remove CoreDNS service ---
remove_systemd_service vitrum-coredns-local
rm -f /usr/local/share/vitrum/bin/coredns
rm -f /etc/logrotate.d/vitrum-coredns-local

rm -rf /etc/vitrum

log_notify "Vitrum client segregation complete"
log_info "Start a new shell for changes to take effect"
