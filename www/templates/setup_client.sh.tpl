#!/bin/bash
set -eE

${repr_logging}

${repr_VITRUM_SERVER}
${repr_VITRUM_CA_CERT}
${repr_VITRUM_HOSTS_ENTRIES}
${repr_VITRUM_GIT_WRAPPER}

${repr_install_ca}
${repr_install_git_wrapper}

# ==============================
# Client setup logic
# ==============================

if [ "$(id -u)" -ne 0 ]; then
    log_fatal "Must run as root"
    exit 1
fi

log_notify "Configuring this machine to use Vitrum server at $VITRUM_SERVER"

log_info "Installing VitrumCA into system trust store"
install_ca "$VITRUM_CA_CERT"

log_info "Updating /etc/hosts"
start_marker="### SELF_MIRRORED_DOMAINS BEGIN"
end_marker="### SELF_MIRRORED_DOMAINS END"

tmp_hosts="/tmp/vitrum_hosts.$$"
cp /etc/hosts "$tmp_hosts"
sed -i "/$start_marker/,/$end_marker/d" "$tmp_hosts"

{
    echo "$start_marker"
    echo "$VITRUM_HOSTS_ENTRIES"
    echo "$end_marker"
} >> "$tmp_hosts"

mv "$tmp_hosts" /etc/hosts

log_info "Installing git wrapper"
install_git_wrapper "/usr/local/share/vitrum/bin" "$VITRUM_GIT_WRAPPER"

log_notify "Vitrum client setup complete (server: $VITRUM_SERVER)"
log_info "Start a new shell for the git wrapper to take effect"
