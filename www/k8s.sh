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

function generate_uninstall_k8s_script()
{
    log_notify "Generating k8s uninstall script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/uninstall-k8s.sh"

    local VITRUM_SERVER="$MY_IP"

    # Extract DaemonSet YAML and scripts from setup template
    local ds_yaml ds_uninstall_script
    ds_yaml=$(sed -n "/^VITRUM_DAEMONSET_YAML='/,/^'$/p" "$wwwdir/templates/setup_k8s.sh.tpl" | head -n -1)
    ds_uninstall_script=$(sed -n "/^VITRUM_DAEMONSET_YAML_SCRIPT_UNINSTALL_CA='/,/^'$/p" "$wwwdir/templates/setup_k8s.sh.tpl" | head -n -1)

    declare -x repr_VITRUM_SERVER="$(declare -p VITRUM_SERVER)"
    declare -x repr_logging="$(tail -n +2 "$wwwdir/logging.sh")"
    declare -x repr_VITRUM_DAEMONSET_YAML="$ds_yaml"
    declare -x repr_VITRUM_DAEMONSET_YAML_SCRIPT_UNINSTALL_CA="$ds_uninstall_script"

    envsubst '
        ${repr_VITRUM_SERVER}
        ${repr_logging}
        ${repr_VITRUM_DAEMONSET_YAML}
        ${repr_VITRUM_DAEMONSET_YAML_SCRIPT_UNINSTALL_CA}
    ' < "$wwwdir/templates/uninstall_k8s.sh.tpl" > "$script_file"

    chmod +x "$script_file"

    log_info "Generated k8s uninstall script at ${script_file}"
    log_info "K8s clusters can uninstall with: curl -sS http://${MY_IP}/uninstall_k8s | bash"
}
