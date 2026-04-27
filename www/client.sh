#!/bin/bash
# Client integrate/segregate script generation

function generate_integrate_client_script()
{
    if ! declare -p wwwdir >/dev/null 2>&1; then
        log_error "Source misc.sh first."
        return 1
    fi
    local domains=$1
    log_info "Generating client integrate script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/integrate-client.sh"

    local VITRUM_SERVER="$MY_IP"
    local VITRUM_CA_CERT="$(cat "$BASE/ca/VitrumCA.pem")"
    local VITRUM_GIT_WRAPPER="$(cat "$wwwdir/../bin/git")"

    local docker_registries
    local _known _proxied
    _known=$(grep -v '^\s*#' "$wwwdir/known_docker_registries" | awk 'NF {print $1}')
    _proxied=$(load_nexus_proxied_url_pairs | awk '{print $1}' | sed -E 's|^https?://||; s|/.*||' | sort -u)
    docker_registries=$(comm -12 <(sort <<< "$_known") <(sort <<< "$_proxied"))

    declare -x repr_VITRUM_SERVER="$(declare -p VITRUM_SERVER)"
    declare -x repr_VITRUM_CA_CERT="$(declare -p VITRUM_CA_CERT)"
    declare -x repr_VITRUM_GIT_WRAPPER="$(declare -p VITRUM_GIT_WRAPPER)"
    declare -x repr_domains="$(declare -p domains)"
    declare -x repr_docker_registries="$(declare -p docker_registries)"
    declare -x repr_install_system_ca="$(declare -f install_system_ca)"
    declare -x repr_install_docker_ca="$(declare -f install_docker_ca)"
    declare -x repr_install_ca="$(declare -f install_ca)"

    envsubst '
        ${repr_VITRUM_SERVER} ${repr_VITRUM_CA_CERT} ${repr_VITRUM_GIT_WRAPPER}
        ${repr_domains} ${repr_misc} ${repr_dns}
        ${repr_docker_registries} ${repr_install_system_ca} ${repr_install_docker_ca} ${repr_install_ca}
        ${repr_logging}
    ' < "$wwwdir/templates/integrate_client.sh.tpl" > "$script_file"

    chmod +x "$script_file"

    log_info "Generated client integrate script at ${script_file}"
    log_info "Clients can integrate with:            ${BOLD}${UNDERLINE}curl -sS http://${MY_IP}/integrate | bash"
    log_info "  without DNS (static hosts):          ${BOLD}${UNDERLINE}curl -sS http://${MY_IP}/integrate | USE_DNS=false bash"
    log_info "Windows (Git Bash) can integrate with: ${BOLD}${UNDERLINE}curl -sS http://${MY_IP}/integrate | ASSUME_ROOT=true USE_DNS=false bash"
}

function generate_segregate_client_script()
{
    if ! declare -p wwwdir >/dev/null 2>&1; then
        log_error "Source misc.sh first."
        return 1
    fi
    log_info "Generating client segregate script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/segregate-client.sh"

    local VITRUM_SERVER="$MY_IP"

    declare -x repr_VITRUM_SERVER="$(declare -p VITRUM_SERVER)"

    envsubst '
        ${repr_VITRUM_SERVER}
        ${repr_logging} ${repr_misc}
    ' < "$wwwdir/templates/segregate_client.sh.tpl" > "$script_file"

    chmod +x "$script_file"

    log_info "Generated client segregate script at ${script_file}"
    log_info "Clients can segregate with:            ${BOLD}${UNDERLINE}curl -sS http://${MY_IP}/segregate | bash"
    log_info "Windows (Git Bash) can segregate with: ${BOLD}${UNDERLINE}curl -sS http://${MY_IP}/segregate | ASSUME_ROOT=true bash"
}

function generate_integrate_win_script()
{
    local domains=$1
    log_info "Generating Windows integrate script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/integrate-win.ps1"

    declare -x VITRUM_SERVER="$MY_IP"
    declare -x VITRUM_CA_CERT="$(cat "$BASE/ca/VitrumCA.pem")"
    declare -x VITRUM_CA_CN
    VITRUM_CA_CN=$(openssl x509 -in "$BASE/ca/VitrumCA.pem" -noout -subject -nameopt multiline \
        | grep commonName | sed 's/.*= //')
    declare -x VITRUM_HOSTS_ENTRIES="$(generate_ip_host_pairs "$MY_IP" "$domains")"

    declare -x VITRUM_GIT_CMD="$(cat "$wwwdir/../bin/git.cmd")"

    envsubst '${VITRUM_SERVER} ${VITRUM_CA_CERT} ${VITRUM_CA_CN} ${VITRUM_HOSTS_ENTRIES} ${VITRUM_GIT_CMD}' \
        < "$wwwdir/templates/integrate_win.ps1.tpl" > "$script_file"

    log_info "Generated Windows integrate script at ${script_file}"
    log_info "Windows (PowerShell admin):            ${BOLD}${UNDERLINE}iex (curl http://${MY_IP}/integrate_win).Content"
}

function generate_segregate_win_script()
{
    log_info "Generating Windows segregate script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/segregate-win.ps1"

    declare -x VITRUM_SERVER="$MY_IP"
    declare -x VITRUM_CA_CN
    VITRUM_CA_CN=$(openssl x509 -in "$BASE/ca/VitrumCA.pem" -noout -subject -nameopt multiline \
        | grep commonName | sed 's/.*= //')

    envsubst '${VITRUM_SERVER} ${VITRUM_CA_CN}' \
        < "$wwwdir/templates/segregate_win.ps1.tpl" > "$script_file"

    log_info "Generated Windows segregate script at ${script_file}"
    log_info "Windows (PowerShell admin):            ${BOLD}${UNDERLINE}iex (curl http://${MY_IP}/segregate_win).Content"
}
