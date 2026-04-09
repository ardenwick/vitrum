#!/bin/bash
set -eE

${repr_logging}

${repr_VITRUM_SERVER}
${repr_VITRUM_DAEMONSET_YAML}
${repr_VITRUM_DAEMONSET_YAML_SCRIPT_UNINSTALL_CA}

# ==============================
# Kubernetes cluster uninstall
# ==============================

if ! command -v kubectl &>/dev/null; then
    log_fatal "kubectl not found"
    exit 1
fi

log_notify "Uninstalling Vitrum k8s components from cluster"

# --- 1. Delete MutatingWebhookConfiguration ---
log_info "Deleting MutatingWebhookConfiguration"
kubectl delete mutatingwebhookconfiguration vitrum-ca-injector 2>/dev/null || true

# --- 2. Delete vitrum-system namespace (and all resources within) ---
if kubectl get ns vitrum-system &>/dev/null; then
    log_info "Deleting vitrum-system namespace"
    kubectl delete ns vitrum-system --ignore-not-found=true
fi

# --- 3. Delete vitrum-ca ConfigMaps from all namespaces ---
log_info "Deleting vitrum-ca ConfigMaps from all namespaces"
kubectl get configmap -A --field-selector metadata.name=vitrum-ca -o jsonpath='{range .items[*]}{.metadata.namespace}{"\n"}{end}' 2>/dev/null | \
    while read -r ns; do
        [ -n "$ns" ] && kubectl -n "$ns" delete configmap vitrum-ca --ignore-not-found=true 2>/dev/null || true
    done

# --- 4. Delete cluster-scoped RBAC ---
log_info "Deleting cluster-scoped RBAC"
kubectl delete clusterrolebinding vitrum-webhook-configmap-creator 2>/dev/null || true
kubectl delete clusterrole vitrum-configmap-creator 2>/dev/null || true

# --- 5. Deploy DaemonSet to uninstall CA from all nodes ---
log_info "Deploying vitrum-ca-uninstaller DaemonSet to remove CA from nodes"
# Recreate namespace temporarily for uninstall DaemonSet
kubectl create namespace vitrum-system --dry-run=client -o yaml | kubectl apply -f -
# Create vitrum-ca ConfigMap (needed for volume mount, though we don't use its content)
kubectl -n vitrum-system create configmap vitrum-ca \
    --from-literal=VitrumCA.pem="placeholder" \
    --dry-run=client -o yaml | kubectl apply -f -
# Substitute uninstall script and deploy
VITRUM_DAEMONSET_YAML="${VITRUM_DAEMONSET_YAML//VITRUM_DAEMONSET_YAML_SCRIPT_PLACEHOLDER/$VITRUM_DAEMONSET_YAML_SCRIPT_UNINSTALL_CA}"
echo "$VITRUM_DAEMONSET_YAML" | kubectl apply -f -
log_info "Waiting for CA uninstallation on all nodes..."
kubectl -n vitrum-system rollout status daemonset/vitrum-ca-installer --timeout=5m || true
log_info "Removing vitrum-ca-uninstaller DaemonSet"
kubectl delete ns vitrum-system --ignore-not-found=true

# --- 6. Restore CoreDNS Corefile ---
log_info "Restoring CoreDNS Corefile"
if kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}' 2>/dev/null | grep -q '# VITRUM_SECTION_START'; then
    COREDNS_CM=$(kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}')
    RESTORED_COREFILE=$(echo "$COREDNS_CM" | sed '/# VITRUM_SECTION_START/,/# VITRUM_SECTION_END/d')
    kubectl -n kube-system patch configmap coredns --type merge \
        -p "{\"data\":{\"Corefile\":$(echo "$RESTORED_COREFILE" | jq -Rs .)}}"
    log_info "CoreDNS Corefile restored"
else
    log_info "CoreDNS not patched by Vitrum, skipping"
fi

# --- 6. Remove CoreDNS hosts volume from Deployment (before deleting ConfigMap) ---
log_info "Removing CoreDNS volume mount from Deployment"
# Remove specific vitrum-coredns-hosts volume by strategic merge (name-based)
kubectl -n kube-system patch deployment coredns --type strategic \
    -p '{"spec":{"template":{"spec":{"volumes":[{"name":"vitrum-coredns-hosts","$patch":"delete"}]}}}}'
# Remove specific volumeMount from coredns container
kubectl -n kube-system patch deployment coredns --type strategic \
    -p '{"spec":{"template":{"spec":{"containers":[{"name":"coredns","volumeMounts":[{"name":"vitrum-coredns-hosts","$patch":"delete"}]}]}}}}'

# --- 7. Remove CoreDNS hosts ConfigMap mount ---
log_info "Removing CoreDNS hosts ConfigMap"
kubectl -n kube-system delete configmap vitrum-coredns-hosts 2>/dev/null || true

# --- 7. Restart CoreDNS to apply changes ---
log_info "Restarting CoreDNS to apply changes"
kubectl -n kube-system rollout restart deployment/coredns 2>/dev/null || true
kubectl -n kube-system rollout status deployment/coredns --timeout=5m 2>/dev/null || true

log_notify "Vitrum k8s uninstall complete"
