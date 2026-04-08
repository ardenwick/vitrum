#!/bin/bash
# Kubernetes cluster setup script generation

function generate_k8s_script()
{
    local domains="$1"
    log_notify "Generating k8s setup script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/setup-k8s.sh"

    local VITRUM_SERVER="$MY_IP"
    local VITRUM_CA_CERT="$(cat "$BASE/ca/VitrumCA.pem")"
    local VITRUM_HOSTS_ENTRIES="$(generate_ip_host_pairs "$domains")"

    # Generate a TLS cert for the webhook service (signed by VitrumCA)
    sign_cert "$BASE/ca/VitrumCA.pem" "$BASE/ca/VitrumCA.key" \
        "$BASE/certs/webhook" \
        "vitrum-webhook.vitrum-system.svc" \
        "DNS:vitrum-webhook.vitrum-system.svc,DNS:vitrum-webhook.vitrum-system.svc.cluster.local"

    local VITRUM_WEBHOOK_CERT_B64="$(base64 -w0 "$BASE/certs/webhook/server.crt")"
    local VITRUM_WEBHOOK_KEY_B64="$(base64 -w0 "$BASE/certs/webhook/server.key")"

    declare -x repr_VITRUM_SERVER="$(declare -p VITRUM_SERVER)"
    declare -x repr_VITRUM_CA_CERT="$(declare -p VITRUM_CA_CERT)"
    declare -x repr_VITRUM_HOSTS_ENTRIES="$(declare -p VITRUM_HOSTS_ENTRIES)"
    declare -x repr_VITRUM_WEBHOOK_CERT_B64="$(declare -p VITRUM_WEBHOOK_CERT_B64)"
    declare -x repr_VITRUM_WEBHOOK_KEY_B64="$(declare -p VITRUM_WEBHOOK_KEY_B64)"
    declare -x repr_logging="$(tail -n +2 "$wwwdir/logging.sh")"

    envsubst '
        ${repr_VITRUM_SERVER} ${repr_VITRUM_CA_CERT}
        ${repr_VITRUM_HOSTS_ENTRIES}
        ${repr_VITRUM_WEBHOOK_CERT_B64} ${repr_VITRUM_WEBHOOK_KEY_B64}
        ${repr_logging}
    ' < "$wwwdir/templates/setup_k8s.sh.tpl" > "$script_file"

    chmod +x "$script_file"

    log_info "Generated k8s setup script at ${script_file}"
    log_info "K8s clusters can bootstrap with: curl -sS http://${MY_IP}/setup_k8s | INJECT_MODE=labeled bash"
}
