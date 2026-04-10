#!/bin/bash
set -eE

${repr_logging}

${repr_VITRUM_SERVER}
${repr_VITRUM_CA_CERT}
${repr_VITRUM_GIT_WRAPPER}

${repr_domains}

${repr_misc}
${repr_install_ca}
${repr_install_git_wrapper}

# ==============================
# Client integrate logic
# ==============================

if [[ "$ASSUME_ROOT" != true && "$(id -u)" != 0 ]]; then
    log_fatal "Must run as root"
    exit 1
fi

log_notify "Configuring this machine to use Vitrum server at $VITRUM_SERVER"

log_info "Installing VitrumCA into system trust store"
install_ca "$VITRUM_CA_CERT"

mkdir -p /etc/vitrum
echo "$VITRUM_CA_CERT" > /etc/vitrum/VitrumCA.pem

log_info "Updating /etc/hosts"
update_etc_hosts "$VITRUM_SERVER" "$domains"

log_info "Installing git wrapper"
install_git_wrapper "/usr/local/share/vitrum/bin" "$VITRUM_GIT_WRAPPER"

setup_docker_dns

log_notify "Vitrum client integration complete (server: $VITRUM_SERVER)"
log_info "Start a new shell for the git wrapper to take effect"
