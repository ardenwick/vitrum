#!/bin/bash
set -eE

${repr_logging}

${repr_misc}

${repr_VITRUM_CA_INSTALLER_YAML}
${repr_VITRUM_CA_INSTALLER_YAML_SCRIPT_UNINSTALL_CA}

VITRUM_HOSTS_SECTION_BEGIN='### VITRUM SECTION BEGIN'
VITRUM_HOSTS_SECTION_END='### VITRUM SECTION END'

# ==============================
# Kubernetes cluster segregate
# ==============================

if ! command -v kubectl &>/dev/null; then
    log_fatal "kubectl not found"
    exit 1
fi

log_notify "Segregating Vitrum k8s components from cluster"

# --- 1. Delete MutatingWebhookConfiguration ---
log_info "Deleting MutatingWebhookConfiguration"
kubectl delete --ignore-not-found=true mutatingwebhookconfiguration vitrum-ca-injector

# --- 2. Deleting existing workloads ---
if kubectl get ns vitrum-system &>/dev/null; then
    log_info "Deleting existing workloads in vitrum-system namespace"
    kubectl -n vitrum-system delete --ignore-not-found=true deployment,daemonset,statefulset,replicaset --all
fi

# --- 3. Delete vitrum-ca ConfigMaps from all namespaces ---
log_info "Deleting vitrum-ca ConfigMaps from all namespaces"
kubectl get configmap -A --field-selector metadata.name=vitrum-ca -o jsonpath='{range .items[*]}{.metadata.namespace}{"\n"}{end}' 2>/dev/null | \
    while read -r ns; do
        [ -n "$ns" ] && kubectl -n "$ns" delete --ignore-not-found=true configmap vitrum-ca
    done

# --- 4. Delete cluster-scoped RBAC ---
log_info "Deleting cluster-scoped RBAC"
kubectl delete --ignore-not-found=true clusterrolebinding vitrum-webhook-configmap-creator
kubectl delete --ignore-not-found=true clusterrole vitrum-configmap-creator

# --- 5. Deploy DaemonSet to remove CA from all nodes ---
log_info "Deploying vitrum-ca-uninstaller DaemonSet to remove CA from nodes"
# Recreate namespace temporarily for segregate DaemonSet
kubectl create namespace vitrum-system --dry-run=client -o yaml | kubectl apply -f -
# Create vitrum-ca ConfigMap (needed for volume mount, though we don't use its content)
kubectl -n vitrum-system create configmap vitrum-ca \
    --from-literal=VitrumCA.pem="placeholder" \
    --dry-run=client -o yaml | kubectl apply -f -
# Substitute segregate script and deploy
VITRUM_CA_INSTALLER_YAML="${VITRUM_CA_INSTALLER_YAML//VITRUM_CA_INSTALLER_YAML_SCRIPT_PLACEHOLDER/$VITRUM_CA_INSTALLER_YAML_SCRIPT_UNINSTALL_CA}"
echo "$VITRUM_CA_INSTALLER_YAML" | kubectl apply -f -
log_info "Waiting for CA removal on all nodes..."
kubectl -n vitrum-system rollout status daemonset/vitrum-ca-installer --timeout=5m
log_info "Deleting namespace vitrum-system"
kubectl delete --ignore-not-found=true ns vitrum-system

# --- 6. Restore CoreDNS Corefile ---
log_info "Restoring CoreDNS Corefile"

corefile=$(kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}')

# Check for forward plugin additions (v1.13.0+)
if grep -q '# ADDED BY VITRUM' <<<"$corefile"; then
    forward_block=""
    coredns_config_cut_plugin_block forward corefile forward_block

    # Extract the server IP from the comment that was added by integrate
    vitrum_ip=$(head -1 <<<"$forward_block" | grep -oP '# ADDED BY VITRUM: \K\S+' || true)
    if [[ -n "$vitrum_ip" ]]; then
        # Strip the added IP and the comment from the forward head line
        forward_block=$(sed -r "1s| *$vitrum_ip||; 1s| *# ADDED BY VITRUM.*||" <<<"$forward_block")
    fi
    # Remove option lines added by Vitrum
    forward_block=$(grep -v '# ADDED BY VITRUM' <<<"$forward_block")

    # Check if forward still has upstreams (i.e. it existed before /integrate)
    remaining=$(head -1 <<<"$forward_block" | grep -oP 'forward \.\s+\K[^{ ]+' || true)
    if [[ -z "$remaining" ]]; then
        # Forward was added entirely by us — drop it
        forward_block=""
    fi

    coredns_config_paste_plugin_block corefile "$forward_block"
    log_info "Removed forward block additions"
# Check for hosts plugin section (CoreDNS < v1.13.0)
elif grep -q "${VITRUM_HOSTS_SECTION_BEGIN}" <<<"$corefile"; then
    # Remove the hosts plugin section added by integrate
    corefile=$(sed -r "/${VITRUM_HOSTS_SECTION_BEGIN}/,/${VITRUM_HOSTS_SECTION_END}/d" <<<"$corefile")
    log_info "Removed hosts plugin section"
fi

kubectl -n kube-system patch configmap coredns --type merge \
    -p "{\"data\":{\"Corefile\":$(jq -Rs . <<<"$corefile")}}"
log_info "CoreDNS Corefile restored"

# --- 7. Restore CoreDNS Deployment (remove volume mounts for older versions) ---
log_info "Restoring CoreDNS Deployment"
if kubectl -n kube-system get deployment coredns -o jsonpath='{.spec.template.spec.volumes[*].configMap.name}' 2>/dev/null | grep -q 'vitrum-coredns-hosts'; then
    # Use kubectl replace (not apply) to force full replacement — apply merges lists back
    kubectl -n kube-system get deployment coredns -o json | \
        jq 'del(.spec.template.spec.volumes[] | select(.name == "vitrum-coredns-hosts")) |
            del(.spec.template.spec.containers[0].volumeMounts[] | select(.name == "vitrum-coredns-hosts"))' | \
        kubectl replace -f -
fi

# --- 8. Delete ConfigMap vitrum-coredns-hosts ---
log_info "Deleting ConfigMap vitrum-coredns-hosts"
kubectl -n kube-system delete --ignore-not-found=true configmap vitrum-coredns-hosts
# --- 9. Restart CoreDNS to apply changes ---
log_info "Restarting CoreDNS to apply changes"
kubectl -n kube-system rollout restart deployment/coredns
kubectl -n kube-system rollout status deployment/coredns --timeout=5m

log_notify "Vitrum k8s segregation complete"
