#!/bin/bash
set -eE

${repr_logging}

${repr_VITRUM_SERVER}
${repr_VITRUM_CA_CERT}
${repr_VITRUM_GIT_WRAPPER}

${repr_domains}

${repr_misc}
${repr_dns}
${repr_docker_registries}
${repr_install_system_ca}
${repr_install_docker_ca}
${repr_install_ca}

# Install a git wrapper script into the specified directory.
# Usage: install_git_wrapper <bin_dir> <wrapper_content>
#   bin_dir         — directory to create the git wrapper in (created if needed)
#   wrapper_content — the content to write to the git wrapper script
function install_git_wrapper()
{
    local bin_dir="$1"
    local wrapper_content="$2"

    mkdir -p "$bin_dir"
    echo "$wrapper_content" > "$bin_dir/git"
    chmod +x "$bin_dir/git"
}

function configure_environments()
{
    local bin_dir="$1"

    declare -x bin_dir
    local defs=$(unindent '
        [[ ":$PATH:" =~ ":${bin_dir}:" ]] || export PATH="${bin_dir}:$PATH"
        [[ " $NODE_OPTIONS " =~ " --use-openssl-ca " ]] || export NODE_OPTIONS="${NODE_OPTIONS:+$NODE_OPTIONS }--use-openssl-ca"
    ' | envsubst '${bin_dir}')

    # Login shells: /etc/profile sources /etc/profile.d/*.sh
    # mkdir -p /etc/profile.d/
    # if ! grep -qsF "$bin_dir" /etc/profile.d/vitrum.sh; then
    #     echo "$defs" > /etc/profile.d/vitrum.sh
    # fi

    # Non-login interactive shells: /etc/bash.bashrc (Debian) or /etc/bashrc (RHEL)
    local bashrc="/etc/bash.bashrc"
    [ -f "$bashrc" ] || bashrc="/etc/bashrc"
    if [ -f "$bashrc" ]; then
        del_vitrum_section "$bashrc" '###'
        add_vitrum_section "$bashrc" '###' "$defs" false false
    fi
}

# ==============================
# Client integrate logic
# ==============================
USE_DNS=${USE_DNS:-true}
ALLOW_DOCKER_RESTART=${ALLOW_DOCKER_RESTART:-false}

if [[ "$ASSUME_ROOT" != true && "$(id -u)" != 0 ]]; then
    log_fatal "Must run as root"
    exit 1
fi

log_notify "Configuring this machine to use Vitrum server at $VITRUM_SERVER"

log_info "Installing VitrumCA into system trust store and configuring Docker"
install_ca "$VITRUM_CA_CERT"

mkdir -p /etc/vitrum
echo "$VITRUM_CA_CERT" > /etc/vitrum/VitrumCA.crt

log_info "Installing git wrapper"
install_git_wrapper "/usr/local/share/vitrum/bin" "$VITRUM_GIT_WRAPPER"
configure_environments "/usr/local/share/vitrum/bin"

if (! command -v systemctl >/dev/null 2>&1) || (! systemctl list-unit-files | grep -wq vitrum-coredns-public); then
    # server + client side on the same machine.
    del_vitrum_section /etc/hosts '###'
fi
if [ -f /etc/resolv.conf ]; then # not Git Bash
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
