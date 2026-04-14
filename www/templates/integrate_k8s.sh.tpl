#!/bin/bash
set -eE

${repr_logging}

${repr_misc}

${repr_VITRUM_SERVER}
${repr_VITRUM_CA_CERT}
${repr_VITRUM_WEBHOOK_CERT_B64}
${repr_VITRUM_WEBHOOK_KEY_B64}
${repr_VITRUM_CA_INSTALLER_YAML}
${repr_VITRUM_CA_INSTALLER_YAML_SCRIPT_INSTALL_CA}
${repr_VITRUM_WEBHOOK_NGINX_CONF}
${repr_VITRUM_WEBHOOK_NJS}
${repr_VITRUM_WEBHOOK_YAML}
${repr_VITRUM_MWC_YAML}

VITRUM_CA_CERT_B64=$(echo "$VITRUM_CA_CERT" | base64 -w0)

VITRUM_OBJECT_SELECTOR='objectSelector:
      matchLabels:
        vitrum.io/inject-ca: "true"
'

if ! command -v kubectl &>/dev/null; then
    log_fatal "kubectl not found"
    exit 1
fi

# ==============================
# Kubernetes cluster integrate
# ==============================

if [ -n "$INJECT_MODE" ]; then
    [[ "$INJECT_MODE" =~ ^('all'|'labeled')$ ]] || {
        log_error "$RST\n
    Environment: INJECT_MODE=<empty>|'all'|'labeled'
        curl ... | bash                       - DNS + node CA only (no pod injection)
        curl ... | INJECT_MODE=all bash       - Inject all pods
        curl ... | INJECT_MODE=labeled bash   - Only pods with label 'vitrum.io/inject-ca=true'
        "
        exit 1;
    }
fi

log_notify "Configuring k8s cluster to use Vitrum server at $VITRUM_SERVER"

# --- 0. Clear existing vitrum-system related resources for fresh reinstall ---
kubectl delete mutatingwebhookconfiguration/vitrum-ca-injector \
    clusterrolebinding/vitrum-webhook-configmap-creator \
    clusterrole/vitrum-configmap-creator \
    2>/dev/null || true

if kubectl get ns vitrum-system >/dev/null 2>&1; then
    log_info "Deleting existing vitrum-system namespace (workloads first)"
    kubectl -n vitrum-system delete --ignore-not-found=true deployment,daemonset,statefulset,replicaset --all
    kubectl delete ns vitrum-system
    log_info "Waiting for namespace deletion to complete..."
    while kubectl get ns vitrum-system >/dev/null 2>&1; do sleep 1; done
fi

kubectl get configmap -A --field-selector metadata.name=vitrum-ca -o jsonpath='{range .items[*]}{.metadata.namespace}{"\n"}{end}' 2>/dev/null | \
    while read -r ns; do
        [ -n "$ns" ] && kubectl -n "$ns" delete --ignore-not-found=true configmap vitrum-ca
    done

# --- 1. Namespace ---
log_info "Creating namespace vitrum-system"
kubectl create namespace vitrum-system --dry-run=client -o yaml | kubectl apply -f -

# --- 2. CA ConfigMap (in vitrum-system; webhook creates it on-demand in other namespaces) ---
log_info "Creating vitrum-ca ConfigMap"
kubectl -n vitrum-system create configmap vitrum-ca \
    --from-literal=VitrumCA.pem="$VITRUM_CA_CERT" \
    --dry-run=client -o yaml | kubectl apply -f -

# --- 3. Patch CoreDNS to forward via Vitrum server ---
log_info "Patching CoreDNS to use Vitrum DNS at $VITRUM_SERVER"

corefile=$(kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}')

if grep -q "forward.*$VITRUM_SERVER" <<<"$corefile"; then
    log_info "CoreDNS already forwards to $VITRUM_SERVER, skipping"
elif grep -q '# ADDED BY VITRUM:' <<<"$corefile"; then
    # Another Vitrum server was previously integrated — refuse to overwrite
    prev_server=$(grep -oP '# ADDED BY VITRUM: \K\S+' <<<"$corefile" | head -1)
    log_fatal "Detected another Vitrum server ($prev_server) in CoreDNS forward block."
    log_fatal "Please run segregate_k8s first: curl -sS http://$prev_server/segregate_k8s | bash"
    exit 1
else
    forward_block=""
    coredns_config_cut_plugin_block forward corefile forward_block

    if [[ -n "$forward_block" ]]; then
        # Existing forward — prepend VITRUM_SERVER to server list
        forward_block=$(sed -r "s|(forward +[^ ]+ +)(.*)$|\1$VITRUM_SERVER \2 # ADDED BY VITRUM: $VITRUM_SERVER|" <<<"$forward_block")
    else
        # No forward — create a new block
        forward_block="    forward . $VITRUM_SERVER {
    }"
    fi

    coredns_config_plugin_block_insert_option forward_block failover SERVFAIL
    coredns_config_plugin_block_insert_option forward_block policy sequential

    coredns_config_paste_plugin_block corefile "$forward_block"

    kubectl -n kube-system patch configmap coredns --type merge \
        -p "{\"data\":{\"Corefile\":$(jq -Rs . <<<"$corefile")}}"
    log_info "CoreDNS Corefile patched with forward to $VITRUM_SERVER"
fi

# --- 6. Restart CoreDNS ---
log_info "Restarting CoreDNS"
kubectl -n kube-system rollout restart deployment/coredns
kubectl -n kube-system rollout status deployment/coredns --timeout=5m

# --- 7. DaemonSet: CA installer on nodes ---
log_info "Deploying vitrum-ca-installer DaemonSet"
VITRUM_CA_INSTALLER_YAML="${VITRUM_CA_INSTALLER_YAML//VITRUM_CA_INSTALLER_YAML_SCRIPT_PLACEHOLDER/$VITRUM_CA_INSTALLER_YAML_SCRIPT_INSTALL_CA}"
echo "$VITRUM_CA_INSTALLER_YAML" | kubectl apply -f -

log_info "Waiting for CA installation on all nodes..."
kubectl -n vitrum-system rollout status daemonset/vitrum-ca-installer --timeout=5m

log_info "Removing vitrum-ca-installer DaemonSet (CA already installed on all nodes)"
kubectl -n vitrum-system delete daemonset vitrum-ca-installer

# --- 8. Webhook: auto-inject CA into pods ---
if [ -n "$INJECT_MODE" ]; then
    log_info "Deploying vitrum-webhook"

    kubectl -n vitrum-system create secret tls vitrum-webhook-tls \
        --cert=<(echo "$VITRUM_WEBHOOK_CERT_B64" | base64 -d) \
        --key=<(echo "$VITRUM_WEBHOOK_KEY_B64" | base64 -d) \
        --dry-run=client -o yaml | kubectl apply -f -

    kubectl -n vitrum-system create configmap vitrum-webhook-njs \
        --from-literal=webhook.js="$VITRUM_WEBHOOK_NJS" \
        --dry-run=client -o yaml | kubectl apply -f -

    kubectl -n vitrum-system create configmap vitrum-webhook-nginx \
        --from-literal=nginx.conf="$VITRUM_WEBHOOK_NGINX_CONF" \
        --dry-run=client -o yaml | kubectl apply -f -

    echo "$VITRUM_WEBHOOK_YAML" | kubectl apply -f -

    log_info "Registering MutatingWebhookConfiguration"
    if [ "$INJECT_MODE" = "all" ]; then VITRUM_OBJECT_SELECTOR=''; fi
    VITRUM_MWC_YAML="${VITRUM_MWC_YAML//VITRUM_OBJECT_SELECTOR_PLACEHOLDER/$VITRUM_OBJECT_SELECTOR}"
    echo "${VITRUM_MWC_YAML//VITRUM_CA_CERT_B64_PLACEHOLDER/$VITRUM_CA_CERT_B64}" | kubectl apply -f -

    log_info "Waiting for webhook deployment"
    kubectl -n vitrum-system rollout status deployment/vitrum-webhook --timeout=5m
fi

# Download segregate_k8s script for offline use
log_info "Downloading segregate_k8s script"
curl -sS "http://${VITRUM_SERVER}/segregate_k8s" -o /usr/local/share/vitrum/bin/segregate_k8s.sh 2>/dev/null \
    && chmod +x /usr/local/share/vitrum/bin/segregate_k8s.sh \
    || log_warn "Could not download segregate_k8s script"

log_notify "Vitrum k8s integration complete (server: $VITRUM_SERVER)"
log_info "

    DNS hijacking active via CoreDNS$([ -n "$INJECT_MODE" ] && echo "
    New pods will automatically get VitrumCA injected ($INJECT_MODE)")
"
