#!/bin/bash
# Client bootstrap script generation

function generate_client_script()
{
    if ! declare -p wwwdir >/dev/null 2>&1; then
        log_error "Source misc.sh first."
        return 1
    fi
    local domains=$1
    log_notify "Generating client setup script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/setup-client.sh"

    local VITRUM_SERVER="$MY_IP"
    local VITRUM_CA_CERT="$(cat "$BASE/ca/VitrumCA.pem")"
    local VITRUM_GIT_WRAPPER="$(cat "$wwwdir/../bin/git")"

    declare -x repr_VITRUM_SERVER="$(declare -p VITRUM_SERVER)"
    declare -x repr_VITRUM_CA_CERT="$(declare -p VITRUM_CA_CERT)"
    declare -x repr_VITRUM_GIT_WRAPPER="$(declare -p VITRUM_GIT_WRAPPER)"
    declare -x repr_domains="$(declare -p domains)"
    declare -x repr_install_ca="$(declare -f install_ca)"
    declare -x repr_install_git_wrapper="$(declare -f install_git_wrapper)"

    envsubst '
        ${repr_VITRUM_SERVER} ${repr_VITRUM_CA_CERT} ${repr_VITRUM_GIT_WRAPPER}
        ${repr_domains} ${repr_misc}
        ${repr_install_ca} ${repr_install_git_wrapper}
        ${repr_logging}
    ' < "$wwwdir/templates/setup_client.sh.tpl" > "$script_file"

    chmod +x "$script_file"

    log_info "Generated client setup script at ${script_file}"
    log_info "Clients can bootstrap with: curl -sS http://${MY_IP}/setup | bash"
}

function generate_uninstall_client_script()
{
    if ! declare -p wwwdir >/dev/null 2>&1; then
        log_error "Source misc.sh first."
        return 1
    fi
    log_notify "Generating client uninstall script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/uninstall-client.sh"

    local VITRUM_SERVER="$MY_IP"

    declare -x repr_VITRUM_SERVER="$(declare -p VITRUM_SERVER)"

    envsubst '
        ${repr_VITRUM_SERVER}
        ${repr_logging}
    ' < "$wwwdir/templates/uninstall_client.sh.tpl" > "$script_file"

    chmod +x "$script_file"

    log_info "Generated client uninstall script at ${script_file}"
    log_info "Clients can uninstall with: curl -sS http://${MY_IP}/uninstall | bash"
}
