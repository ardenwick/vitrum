#!/bin/bash
set -eE

${repr_logging}

${repr_VITRUM_SERVER}
${repr_VITRUM_CA_CERT}
${repr_VITRUM_GIT_WRAPPER}

${repr_domains}

${repr_misc}
${repr_dns}
${repr_install_ca}
${repr_install_git_wrapper}

# ==============================
# Client integrate logic
# ==============================
USE_DNS=${USE_DNS:-true}

if [[ "$ASSUME_ROOT" != true && "$(id -u)" != 0 ]]; then
    log_fatal "Must run as root"
    exit 1
fi

log_notify "Configuring this machine to use Vitrum server at $VITRUM_SERVER"

log_info "Installing VitrumCA into system trust store"
install_ca "$VITRUM_CA_CERT"

mkdir -p /etc/vitrum
echo "$VITRUM_CA_CERT" > /etc/vitrum/VitrumCA.crt

log_info "Installing git wrapper"
install_git_wrapper "/usr/local/share/vitrum/bin" "$VITRUM_GIT_WRAPPER"

if (! command -v systemctl >/dev/null 2>&1) || (! systemctl list-unit-files | grep -wq vitrum-coredns-public); then
    # server + client side on the same machine.
    del_vitrum_section /etc/hosts '###'
fi
if [ -f /etc/resolv.conf ]; then # Git Bash
    del_vitrum_section /etc/resolv.conf '###'
fi
if [[ "$USE_DNS" == true ]]; then
    setup_local_dns
else
    log_info "Updating /etc/hosts for static domain names resolution. You may need to update it periodically by running the /integrate command."
    update_etc_hosts "$VITRUM_SERVER" "$domains"
fi

# Download segregate script for offline use
curl -sS "http://${VITRUM_SERVER}/segregate" -o /usr/local/share/vitrum/bin/segregate.sh
chmod +x /usr/local/share/vitrum/bin/segregate.sh
log_info "Downloaded segregate script as '/usr/local/share/vitrum/bin/segregate.sh'"

log_notify "Vitrum client integration complete (server: $VITRUM_SERVER)"
log_info "Start a new shell for the git wrapper to take effect"
