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
${repr_VITRUM_HOSTS_ENTRIES}
${repr_VITRUM_COREDNS_PATCH}

VITRUM_CA_CERT_B64=$(echo "$VITRUM_CA_CERT" | base64 -w0)

VITRUM_OBJECT_SELECTOR='objectSelector:
      matchLabels:
        vitrum.io/inject-ca: "true"
'

VITRUM_HOSTS_SECTION_BEGIN='### VITRUM SECTION BEGIN'
VITRUM_HOSTS_SECTION_END='### VITRUM SECTION END'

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
    log_info "Waiting for namespace deletion to complete"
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

# --- 3. Check CoreDNS version ---
log_info "Checking CoreDNS version"
COREDNS_VERSION=$(kubectl -n kube-system get deployment coredns -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null | grep -oP '/coredns:v?\K[0-9.]+' || echo "0.0.0")
IFS='.' read COREDNS_MAJOR COREDNS_MINOR _ <<<"$COREDNS_VERSION"
[[ "$COREDNS_MAJOR$COREDNS_MINOR" =~ ^[0-9]+$ ]] || {
    log_error "Error retriving CoreDNS version, got '$COREDNS_VERSION', parsed version major $COREDNS_MAJOR, version minor $COREDNS_MINOR"
    exit 1
}

# v1.13.0 and later use forward plugin, older versions use hosts plugin
USE_FORWARD=true
if [[ "$COREDNS_MAJOR" -lt 1 ]] || [[ "$COREDNS_MAJOR" -eq 1 && "$COREDNS_MINOR" -lt 13 ]]; then
    USE_FORWARD=false
fi

if [ "$USE_FORWARD" = true ]; then
    # --- 3a. Patch CoreDNS to forward via Vitrum server (v1.13.0+) ---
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
else
    # --- 3b. Use hosts entries method (CoreDNS < v1.13.0) ---
    log_info "Using 'hosts' plugin for old CoreDNS version v$COREDNS_VERSION"

    corefile=$(kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}')

    # Check for previous forward block additions (from newer CoreDNS integration)
    if grep -q '# ADDED BY VITRUM:' <<<"$corefile"; then
        prev_server=$(grep -oP '# ADDED BY VITRUM: \K\S+' <<<"$corefile" | head -1)
        log_fatal "Detected previous Vitrum server ($prev_server) in CoreDNS forward block."
        log_fatal "Please run segregate first: curl -sS http://$prev_server/segregate_k8s | bash"
        exit 1
    fi

    # Clean up any existing hosts plugin section
    corefile=$(sed -r "/${VITRUM_HOSTS_SECTION_BEGIN}/,/${VITRUM_HOSTS_SECTION_END}/d" <<<"$corefile")

    # --- 3b-1. CoreDNS hosts ConfigMap ---
    log_info "Creating vitrum-coredns-hosts ConfigMap"
    kubectl -n kube-system create configmap vitrum-coredns-hosts \
        --from-literal=vitrum-hosts="$VITRUM_HOSTS_ENTRIES" \
        --dry-run=client -o yaml | kubectl apply -f -

    # --- 3b-2. Patch CoreDNS Corefile ---
    log_info "Patching CoreDNS Corefile"
    PATCHED_COREFILE=$(echo "$corefile" | sed "/^\s*kubernetes /i\\
    $VITRUM_HOSTS_SECTION_BEGIN\\
    hosts /etc/coredns/custom/vitrum-hosts {\\
        fallthrough\\
    }\\
    $VITRUM_HOSTS_SECTION_END")
    kubectl -n kube-system patch configmap coredns --type merge \
        -p "{\"data\":{\"Corefile\":$(echo "$PATCHED_COREFILE" | jq -Rs .)}}"
    log_info "CoreDNS Corefile patched"

    # --- 3b-3. Patch CoreDNS Deployment to mount hosts file ---
    log_info "Patching CoreDNS Deployment"
    kubectl -n kube-system patch deployment coredns --type=strategic -p "$VITRUM_COREDNS_PATCH"
fi

# --- 4. Restart CoreDNS ---
log_info "Restarting CoreDNS"
kubectl -n kube-system rollout restart deployment/coredns
kubectl -n kube-system rollout status deployment/coredns --timeout=5m

# --- 5. DaemonSet: CA installer on nodes ---
log_info "Deploying vitrum-ca-installer DaemonSet"
VITRUM_CA_INSTALLER_YAML="${VITRUM_CA_INSTALLER_YAML//VITRUM_CA_INSTALLER_YAML_SCRIPT_PLACEHOLDER/$VITRUM_CA_INSTALLER_YAML_SCRIPT_INSTALL_CA}"
echo "$VITRUM_CA_INSTALLER_YAML" | kubectl apply -f -

log_info "Waiting for CA installation on all nodes"
kubectl -n vitrum-system rollout status daemonset/vitrum-ca-installer --timeout=5m

log_info "Removing vitrum-ca-installer DaemonSet (CA already installed on all nodes)"
kubectl -n vitrum-system delete daemonset vitrum-ca-installer

# --- 6. Webhook: auto-inject CA into pods ---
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
mkdir -p /usr/local/share/vitrum/bin/
fetch_url "http://${VITRUM_SERVER}/segregate_k8s" /usr/local/share/vitrum/bin/segregate_k8s.sh +x
log_info "Downloaded segregate script as '/usr/local/share/vitrum/bin/segregate_k8s.sh'"

log_notify "Vitrum k8s integration complete (server: $VITRUM_SERVER)"
log_info "

    DNS hijacking active via CoreDNS$([ -n "$INJECT_MODE" ] && echo "
    New pods will automatically get VitrumCA injected ($INJECT_MODE)")
"
