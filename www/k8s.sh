#!/bin/bash
# Kubernetes cluster integrate/segregate script generation

function generate_integrate_k8s_script()
{
    if ! declare -p wwwdir >/dev/null 2>&1; then
        log_error "Source misc.sh first."
        return 1
    fi
    local domains="$1"
    log_info "Generating k8s integrate script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/integrate-k8s.sh"

    local VITRUM_SERVER="$MY_IP"
    local VITRUM_CA_CERT="$(cat "$BASE/ca/VitrumCA.pem")"
    local VITRUM_HOSTS_ENTRIES="$(generate_ip_host_pairs "$MY_IP" "$domains")"

    # Generate a TLS cert for the webhook service (signed by VitrumCA)
    sign_cert "$BASE/ca/VitrumCA.pem" "$BASE/ca/VitrumCA.key" \
        "$BASE/certs/webhook" \
        "vitrum-webhook.vitrum-system.svc" \
        "DNS:vitrum-webhook.vitrum-system.svc,DNS:vitrum-webhook.vitrum-system.svc.cluster.local"

    local VITRUM_WEBHOOK_CERT_B64="$(base64 -w0 "$BASE/certs/webhook/server.crt")"
    local VITRUM_WEBHOOK_KEY_B64="$(base64 -w0 "$BASE/certs/webhook/server.key")"

    # Load template variables from yaml-vars.sh
    source "$wwwdir/templates/vars.sh"

    declare -x repr_VITRUM_SERVER="$(declare -p VITRUM_SERVER)"
    declare -x repr_VITRUM_CA_CERT="$(declare -p VITRUM_CA_CERT)"
    declare -x repr_VITRUM_HOSTS_ENTRIES="$(declare -p VITRUM_HOSTS_ENTRIES)"
    declare -x repr_VITRUM_WEBHOOK_CERT_B64="$(declare -p VITRUM_WEBHOOK_CERT_B64)"
    declare -x repr_VITRUM_WEBHOOK_KEY_B64="$(declare -p VITRUM_WEBHOOK_KEY_B64)"

    envsubst '
        ${repr_VITRUM_SERVER} ${repr_VITRUM_CA_CERT}
        ${repr_VITRUM_HOSTS_ENTRIES} ${repr_VITRUM_COREDNS_PATCH}
        ${repr_VITRUM_WEBHOOK_CERT_B64} ${repr_VITRUM_WEBHOOK_KEY_B64}
        ${repr_logging} ${repr_misc}
        ${repr_VITRUM_CA_INSTALLER_YAML}
        ${repr_VITRUM_CA_INSTALLER_YAML_SCRIPT_INSTALL_CA}
        ${repr_VITRUM_WEBHOOK_NGINX_CONF}
        ${repr_VITRUM_WEBHOOK_NJS}
        ${repr_VITRUM_WEBHOOK_YAML}
        ${repr_VITRUM_MWC_YAML}
    ' < "$wwwdir/templates/integrate_k8s.sh.tpl" > "$script_file"

    chmod +x "$script_file"

    log_info "Generated k8s integrate script at ${script_file}"
    log_info "K8s clusters can integrate with:       ${BOLD}${UNDERLINE}curl -sS http://${MY_IP}/integrate_k8s | INJECT_MODE=labeled bash"
}

function generate_segregate_k8s_script()
{
    if ! declare -p wwwdir >/dev/null 2>&1; then
        log_error "Source misc.sh first."
        return 1
    fi
    log_info "Generating k8s segregate script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/segregate-k8s.sh"

    local VITRUM_SERVER="$MY_IP"

    source "$wwwdir/templates/vars.sh"

    declare -x repr_VITRUM_SERVER="$(declare -p VITRUM_SERVER)"

    envsubst '
        ${repr_VITRUM_SERVER}
        ${repr_logging} ${repr_misc}
        ${repr_VITRUM_CA_INSTALLER_YAML}
        ${repr_VITRUM_CA_INSTALLER_YAML_SCRIPT_UNINSTALL_CA}
    ' < "$wwwdir/templates/segregate_k8s.sh.tpl" > "$script_file"

    chmod +x "$script_file"

    log_info "Generated k8s segregate script at ${script_file}"
    log_info "K8s clusters can segregate with:       ${BOLD}${UNDERLINE}curl -sS http://${MY_IP}/segregate_k8s | bash"
}
