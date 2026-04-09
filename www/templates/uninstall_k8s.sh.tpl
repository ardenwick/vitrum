#!/bin/bash
set -eE

${repr_logging}

${repr_VITRUM_CA_INSTALLER_YAML}
${repr_VITRUM_CA_INSTALLER_YAML_SCRIPT_UNINSTALL_CA}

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

# --- 5. Deploy DaemonSet to uninstall CA from all nodes ---
log_info "Deploying vitrum-ca-uninstaller DaemonSet to remove CA from nodes"
# Recreate namespace temporarily for uninstall DaemonSet
kubectl create namespace vitrum-system --dry-run=client -o yaml | kubectl apply -f -
# Create vitrum-ca ConfigMap (needed for volume mount, though we don't use its content)
kubectl -n vitrum-system create configmap vitrum-ca \
    --from-literal=VitrumCA.pem="placeholder" \
    --dry-run=client -o yaml | kubectl apply -f -
# Substitute uninstall script and deploy
VITRUM_CA_INSTALLER_YAML="${VITRUM_CA_INSTALLER_YAML//VITRUM_CA_INSTALLER_YAML_SCRIPT_PLACEHOLDER/$VITRUM_CA_INSTALLER_YAML_SCRIPT_UNINSTALL_CA}"
echo "$VITRUM_CA_INSTALLER_YAML" | kubectl apply -f -
log_info "Waiting for CA uninstallation on all nodes..."
kubectl -n vitrum-system rollout status daemonset/vitrum-ca-installer --timeout=5m
log_info "Deleting namespace vitrum-system"
kubectl delete --ignore-not-found=true ns vitrum-system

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
# Use kubectl replace (not apply) to force full replacement — apply merges lists back
kubectl -n kube-system get deployment coredns -o json | \
    jq 'del(.spec.template.spec.volumes[] | select(.name == "vitrum-coredns-hosts")) |
        del(.spec.template.spec.containers[0].volumeMounts[] | select(.name == "vitrum-coredns-hosts"))' | \
    kubectl replace -f -

# --- 7. Remove CoreDNS hosts ConfigMap mount ---
log_info "Removing CoreDNS hosts ConfigMap"
kubectl -n kube-system delete --ignore-not-found=true configmap vitrum-coredns-hosts

# --- 7. Restart CoreDNS to apply changes ---
log_info "Restarting CoreDNS to apply changes"
kubectl -n kube-system rollout restart deployment/coredns
kubectl -n kube-system rollout status deployment/coredns --timeout=5m

log_notify "Vitrum k8s uninstall complete"
