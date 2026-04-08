#!/bin/bash
# Client bootstrap script generation

function generate_client_script()
{
    local domains=$1
    log_notify "Generating client setup script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/setup-client.sh"

    local VITRUM_SERVER="$MY_IP"
    local VITRUM_CA_CERT="$(cat "$BASE/ca/VitrumCA.pem")"
    local VITRUM_HOSTS_ENTRIES="$(generate_ip_host_pairs "$domains")"
    local VITRUM_GIT_WRAPPER="$(cat "$wwwdir/../bin/git")"

    declare -x repr_VITRUM_SERVER="$(declare -p VITRUM_SERVER)"
    declare -x repr_VITRUM_CA_CERT="$(declare -p VITRUM_CA_CERT)"
    declare -x repr_VITRUM_HOSTS_ENTRIES="$(declare -p VITRUM_HOSTS_ENTRIES)"
    declare -x repr_VITRUM_GIT_WRAPPER="$(declare -p VITRUM_GIT_WRAPPER)"
    declare -x repr_install_git_wrapper="$(declare -pf install_git_wrapper)"
    declare -x repr_logging="$(tail -n +2 "$wwwdir/logging.sh")"

    envsubst '
        ${repr_VITRUM_SERVER} ${repr_VITRUM_CA_CERT} ${repr_VITRUM_HOSTS_ENTRIES} ${repr_VITRUM_GIT_WRAPPER}
        ${repr_install_git_wrapper} ${repr_logging}
    ' > "$script_file" <<'CLIENT_EOF'
#!/bin/bash
set -eE

${repr_logging}

${repr_VITRUM_SERVER}
${repr_VITRUM_CA_CERT}
${repr_VITRUM_HOSTS_ENTRIES}
${repr_VITRUM_GIT_WRAPPER}

# ==============================
# Client setup logic
# ==============================

if [ "$(id -u)" -ne 0 ]; then
    log_fatal "Must run as root"
    exit 1
fi

log_notify "Configuring this machine to use Vitrum server at $VITRUM_SERVER"

install_ca() {
    if [ -d /usr/local/share/ca-certificates ]; then
        echo "$VITRUM_CA_CERT" > /usr/local/share/ca-certificates/VitrumCA.crt
        update-ca-certificates
    elif [ -d /etc/pki/ca-trust/source/anchors ]; then
        echo "$VITRUM_CA_CERT" > /etc/pki/ca-trust/source/anchors/VitrumCA.pem
        update-ca-trust
    elif [ -d /etc/pki/trust/anchors ]; then
        echo "$VITRUM_CA_CERT" > /etc/pki/trust/anchors/VitrumCA.pem
        update-ca-certificates
    else
        log_warn "Unknown OS — manually install the CA certificate"
        echo "$VITRUM_CA_CERT"
        return 1
    fi
}

log_info "Installing VitrumCA into system trust store"
install_ca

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
${repr_install_git_wrapper}
install_git_wrapper "/usr/local/share/vitrum/bin" "$VITRUM_GIT_WRAPPER"

log_notify "Vitrum client setup complete (server: $VITRUM_SERVER)"
log_info "Start a new shell for the git wrapper to take effect"
CLIENT_EOF

    chmod +x "$script_file"

    log_info "Generated client setup script at ${script_file}"
    log_info "Clients can bootstrap with: curl -fsSLk https://${MY_IP}/setup | bash"
}
