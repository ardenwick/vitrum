#!/bin/bash
set -eE

${repr_logging}

${repr_VITRUM_SERVER}

# ==============================
# Client uninstall logic
# ==============================

if [ "$(id -u)" -ne 0 ]; then
    log_fatal "Must run as root"
    exit 1
fi

log_notify "Uninstalling Vitrum client configuration"

# --- 1. Remove CA certificate from trust store ---
log_info "Removing VitrumCA from system trust store"
if [ -f /usr/local/share/ca-certificates/VitrumCA.crt ]; then
    rm -f /usr/local/share/ca-certificates/VitrumCA.crt
    update-ca-certificates 2>/dev/null || true
elif [ -f /etc/pki/ca-trust/source/anchors/VitrumCA.pem ]; then
    rm -f /etc/pki/ca-trust/source/anchors/VitrumCA.pem
    update-ca-trust 2>/dev/null || true
elif [ -f /etc/pki/trust/anchors/VitrumCA.pem ]; then
    rm -f /etc/pki/trust/anchors/VitrumCA.pem
    update-ca-certificates 2>/dev/null || true
else
    log_warn "VitrumCA not found in standard locations"
fi
# Clean up any dangling symlinks in common cert directories
rm -f /etc/ssl/certs/VitrumCA.pem 2>/dev/null || true

# --- 2. Remove Vitrum entries from /etc/hosts ---
log_info "Restoring /etc/hosts"
start_marker="### SELF_MIRRORED_DOMAINS BEGIN"
end_marker="### SELF_MIRRORED_DOMAINS END"

tmp_hosts="/tmp/vitrum_hosts_uninstall.$$"
cp /etc/hosts "$tmp_hosts"
sed -i "/$start_marker/,/$end_marker/d" "$tmp_hosts"
mv "$tmp_hosts" /etc/hosts

# --- 3. Remove git wrapper ---
log_info "Removing git wrapper"
rm -f /usr/local/share/vitrum/bin/git 2>/dev/null || true
rmdir /usr/local/share/vitrum/bin 2>/dev/null || true
rmdir /usr/local/share/vitrum 2>/dev/null || true

# --- 4. Remove PATH modifications ---
log_info "Removing PATH modifications"
rm -f /etc/profile.d/vitrum-git.sh

for bashrc in /etc/bash.bashrc /etc/bashrc; do
    if [ -f "$bashrc" ]; then
        sed -i '/\/usr\/local\/share\/vitrum\/bin/d' "$bashrc"
    fi
done

log_notify "Vitrum client uninstall complete"
log_info "Start a new shell for changes to take effect"
