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

# --- 2. Restore /etc/hosts and /etc/resolv.conf ---
log_info "Restoring '/etc/hosts' (or '/etc/resolv.conf')"
del_vitrum_section /etc/hosts '###'
del_vitrum_section /etc/resolv.conf '###'

# --- 3. Remove git wrapper ---
log_info "Removing git wrapper"
rm -rf /usr/local/share/vitrum

# --- 4. Remove PATH modifications ---
log_info "Removing PATH modifications"
rm -f /etc/profile.d/vitrum-git.sh

for bashrc in /etc/bash.bashrc /etc/bashrc; do
    if [ -f "$bashrc" ]; then
        del_vitrum_section "$bashrc" '###'
    fi
done

if command -v docker &>/dev/null && docker inspect vitrum-coredns-local &>/dev/null 2>&1; then
    log_info "Removing CoreDNS service container"
    (
        set -x;
        docker rm -f vitrum-coredns-local 2>/dev/null || true
    )
fi

rm -rf /etc/vitrum

log_notify "Vitrum client segregation complete"
log_info "Start a new shell for changes to take effect"
