#!/bin/bash
set -eE

${repr_logging}

${repr_VITRUM_SERVER}
${repr_VITRUM_CA_CERT}
${repr_VITRUM_HOSTS_ENTRIES}
${repr_VITRUM_WEBHOOK_CERT_B64}
${repr_VITRUM_WEBHOOK_KEY_B64}

VITRUM_CA_CERT_B64=$(echo "$VITRUM_CA_CERT" | base64 -w0)

VITRUM_WEBHOOK_NJS='var fs = require("fs");

var CA_PEM = fs.readFileSync("/etc/vitrum/ca/VitrumCA.pem").toString();
var TOKEN_PATH = "/var/run/secrets/kubernetes.io/serviceaccount/token";
var K8S_API = "https://kubernetes.default.svc.cluster.local";

function ensureConfigMap(ns) {
    var token = fs.readFileSync(TOKEN_PATH).toString();
    var url = K8S_API + "/api/v1/namespaces/" + ns + "/configmaps";
    var cm = {
        apiVersion: "v1",
        kind: "ConfigMap",
        metadata: { name: "vitrum-ca", namespace: ns },
        data: { "VitrumCA.pem": CA_PEM }
    };
    return ngx.fetch(url, {
        method: "POST",
        headers: {
            "Content-Type": "application/json",
            "Authorization": "Bearer " + token
        },
        body: JSON.stringify(cm),
        verify: false
    }).then(function(resp) {
        if (resp.status === 201) {
            ngx.log(ngx.INFO, "vitrum-webhook: created configmap vitrum-ca in ns=" + ns);
            return true;
        } else if (resp.status === 409) {
            ngx.log(ngx.INFO, "vitrum-webhook: configmap vitrum-ca already exists in ns=" + ns);
            return true;
        }
        return resp.text().then(function(t) {
            ngx.log(ngx.WARN, "vitrum-webhook: ensureConfigMap ns=" + ns + " unexpected status=" + resp.status + " body=" + t);
            return false;
        });
    }).catch(function(e) {
        ngx.log(ngx.WARN, "vitrum-webhook: ensureConfigMap ns=" + ns + " fetch failed: " + (e.message || e));
        return false;
    });
}

function mutate(r) {
    var body = JSON.parse(r.requestText);
    var uid = body.request.uid;
    var ns = body.request.namespace || "default";
    var pod = body.request.object;
    var image = pod.spec.containers[0].image;

    ensureConfigMap(ns).then(function(ok) {
        var review = { apiVersion: "admission.k8s.io/v1", kind: "AdmissionReview",
            response: { uid: uid, allowed: true } };
        if (ok) {
            var patch = [
                {"op":"add","path":"/spec/volumes/-","value":{"name":"vitrum-ca","configMap":{"name":"vitrum-ca"}}},
                {"op":"add","path":"/spec/volumes/-","value":{"name":"vitrum-ssl","emptyDir":{}}}
            ];

            var initContainer = {
                name: "vitrum-ca-init", image: image,
                command: ["sh", "-c",
                    "cp -rL /etc/ssl/certs/. /vitrum-ssl/ 2>/dev/null || true; " +
                    "cat /vitrum-ca/VitrumCA.pem >> /vitrum-ssl/ca-certificates.crt 2>/dev/null; " +
                    "cat /vitrum-ca/VitrumCA.pem >> /vitrum-ssl/ca-bundle.crt 2>/dev/null; " +
                    "true"
                ],
                volumeMounts: [
                    {name: "vitrum-ca", mountPath: "/vitrum-ca", readOnly: true},
                    {name: "vitrum-ssl", mountPath: "/vitrum-ssl"}
                ]
            };

            if (pod.spec.initContainers && pod.spec.initContainers.length > 0) {
                patch.push({"op":"add","path":"/spec/initContainers/-","value": initContainer});
            } else {
                patch.push({"op":"add","path":"/spec/initContainers","value": [initContainer]});
            }

            patch.push({"op":"add","path":"/spec/containers/0/volumeMounts/-","value":
                {"name":"vitrum-ssl","mountPath":"/etc/ssl/certs"}});

            review.response.patchType = "JSONPatch";
            review.response.patch = Buffer.from(JSON.stringify(patch)).toString("base64");
        }
        r.return(200, JSON.stringify(review));
    });
}

export default { mutate };'

VITRUM_COREDNS_PATCH='{
  "spec": {
    "template": {
      "spec": {
        "volumes": [
          {
            "name": "vitrum-coredns-hosts",
            "configMap": {
              "name": "vitrum-coredns-hosts"
            }
          }
        ],
        "containers": [
          {
            "name": "coredns",
            "volumeMounts": [
              {
                "name": "vitrum-coredns-hosts",
                "mountPath": "/etc/coredns/custom",
                "readOnly": true
              }
            ]
          }
        ]
      }
    }
  }
}'

# Creating daemonset instead of doing SSH to each host and reuse /setup endpoint,
# because SSH may not be available with option '-oPasswordAuthentication=no'
VITRUM_DAEMONSET_YAML='apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: vitrum-ca-installer
  namespace: vitrum-system
  labels:
    app: vitrum-ca-installer
spec:
  selector:
    matchLabels:
      app: vitrum-ca-installer
  template:
    metadata:
      labels:
        app: vitrum-ca-installer
    spec:
      hostPID: true
      tolerations:
        - operator: Exists
      initContainers:
        - name: install-ca
          image: busybox:latest
          securityContext:
            privileged: true
          command:
            - sh
            - -exc
            - |
              VITRUM_DAEMONSET_YAML_SCRIPT_PLACEHOLDER
          volumeMounts:
            - name: vitrum-ca
              mountPath: /vitrum-ca
              readOnly: true
            - name: host-ca-anchors-pki
              mountPath: /host-ca-anchors-pki
            - name: host-ca-anchors-usr
              mountPath: /host-ca-anchors-usr
      containers:
        - name: sleep
          image: busybox:latest
          command: [ 'sleep', 'infinity' ]
      volumes:
        - name: vitrum-ca
          configMap:
            name: vitrum-ca
        - name: host-ca-anchors-pki
          hostPath:
            path: /etc/pki/ca-trust/source/anchors
            type: DirectoryOrCreate
        - name: host-ca-anchors-usr
          hostPath:
            path: /usr/local/share/ca-certificates
            type: DirectoryOrCreate
'

VITRUM_DAEMONSET_YAML_SCRIPT_INSTALL_CA='
              # Copy CA to both trust store locations (Debian + RHEL)
              cp /vitrum-ca/VitrumCA.pem /host-ca-anchors-pki/VitrumCA.pem
              cp /vitrum-ca/VitrumCA.pem /host-ca-anchors-usr/VitrumCA.crt
              # Run the appropriate trust store update on the host via nsenter
              nsenter --target 1 --mount -- sh -exc "
                if command -v update-ca-trust >/dev/null 2>&1; then
                  update-ca-trust
                elif command -v update-ca-certificates >/dev/null 2>&1; then
                  update-ca-certificates
                else
                  echo \"ERROR: no CA trust update tool found on host\" >&2
                  exit 1
                fi
              "
'

VITRUM_DAEMONSET_YAML_SCRIPT_UNINSTALL_CA='
              # Remove CA from both trust store locations (Debian + RHEL)
              rm -f /host-ca-anchors-pki/VitrumCA.pem
              rm -f /host-ca-anchors-usr/VitrumCA.crt
              # Run the appropriate trust store update on the host via nsenter
              nsenter --target 1 --mount -- sh -exc "
                if command -v update-ca-trust >/dev/null 2>&1; then
                  update-ca-trust
                elif command -v update-ca-certificates >/dev/null 2>&1; then
                  update-ca-certificates
                else
                  echo \"WARNING: no CA trust update tool found on host\" >&2
                fi
              "
'

VITRUM_WEBHOOK_NGINX_CONF='load_module modules/ngx_http_js_module.so;

error_log /dev/stderr info;

events {}

http {
    js_import webhook from /etc/nginx/njs/webhook.js;
    js_fetch_verify off;
    resolver kube-dns.kube-system.svc.cluster.local valid=5s;

    server {
        listen 8443 ssl;
        ssl_certificate /etc/nginx/certs/tls.crt;
        ssl_certificate_key /etc/nginx/certs/tls.key;
        client_body_buffer_size 4m;
        client_body_in_single_buffer on;

        location /mutate {
            js_content webhook.mutate;
        }

        location /healthz {
            return 200 "ok";
        }
    }
}'

VITRUM_WEBHOOK_YAML='apiVersion: v1
kind: ServiceAccount
metadata:
  name: vitrum-webhook
  namespace: vitrum-system
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: vitrum-configmap-creator
rules:
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["create", "get"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: vitrum-webhook-configmap-creator
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: vitrum-configmap-creator
subjects:
  - kind: ServiceAccount
    name: vitrum-webhook
    namespace: vitrum-system
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: vitrum-webhook
  namespace: vitrum-system
  labels:
    app: vitrum-webhook
spec:
  replicas: 1
  selector:
    matchLabels:
      app: vitrum-webhook
  template:
    metadata:
      labels:
        app: vitrum-webhook
    spec:
      serviceAccountName: vitrum-webhook
      containers:
        - name: nginx
          image: nginx:latest
          ports:
            - containerPort: 8443
          command: ["nginx", "-c", "/etc/nginx/custom/nginx.conf", "-g", "daemon off;"]
          volumeMounts:
            - name: tls
              mountPath: /etc/nginx/certs
              readOnly: true
            - name: njs
              mountPath: /etc/nginx/njs
              readOnly: true
            - name: conf
              mountPath: /etc/nginx/custom
              readOnly: true
            - name: vitrum-ca
              mountPath: /etc/vitrum/ca
              readOnly: true
          readinessProbe:
            httpGet:
              path: /healthz
              port: 8443
              scheme: HTTPS
            initialDelaySeconds: 5
      volumes:
        - name: tls
          secret:
            secretName: vitrum-webhook-tls
        - name: njs
          configMap:
            name: vitrum-webhook-njs
        - name: conf
          configMap:
            name: vitrum-webhook-nginx
        - name: vitrum-ca
          configMap:
            name: vitrum-ca
---
apiVersion: v1
kind: Service
metadata:
  name: vitrum-webhook
  namespace: vitrum-system
spec:
  selector:
    app: vitrum-webhook
  ports:
    - port: 443
      targetPort: 8443'

VITRUM_MWC_YAML='apiVersion: admissionregistration.k8s.io/v1
kind: MutatingWebhookConfiguration
metadata:
  name: vitrum-ca-injector
webhooks:
  - name: ca-injector.vitrum.io
    admissionReviewVersions: ["v1"]
    sideEffects: None
    namespaceSelector:
      matchExpressions:
        - key: kubernetes.io/metadata.name
          operator: NotIn
          values: ["kube-system", "vitrum-system"]
    VITRUM_OBJECT_SELECTOR_PLACEHOLDER
    rules:
      - apiGroups: [""]
        apiVersions: ["v1"]
        operations: ["CREATE"]
        resources: ["pods"]
    clientConfig:
      service:
        name: vitrum-webhook
        namespace: vitrum-system
        path: /mutate
      caBundle: VITRUM_CA_CERT_B64_PLACEHOLDER
    failurePolicy: Ignore'

VITRUM_OBJECT_SELECTOR='objectSelector:
      matchLabels:
        vitrum.io/inject-ca: "true"
'

if ! command -v kubectl &>/dev/null; then
    log_fatal "kubectl not found"
    exit 1
fi

# ==============================
# Kubernetes cluster setup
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
    kubectl -n vitrum-system delete deployment,daemonset,statefulset,replicaset --all --ignore-not-found=true 2>/dev/null || true
    kubectl delete ns vitrum-system
    log_info "Waiting for namespace deletion to complete..."
    while kubectl get ns vitrum-system >/dev/null 2>&1; do sleep 1; done
fi

# --- 1. Namespace ---
log_info "Creating namespace vitrum-system"
kubectl create namespace vitrum-system --dry-run=client -o yaml | kubectl apply -f -

# --- 2. CA ConfigMap (in vitrum-system; webhook creates it on-demand in other namespaces) ---
log_info "Creating vitrum-ca ConfigMap"
kubectl -n vitrum-system create configmap vitrum-ca \
    --from-literal=VitrumCA.pem="$VITRUM_CA_CERT" \
    --dry-run=client -o yaml | kubectl apply -f -

# --- 3. CoreDNS hosts ConfigMap ---
log_info "Creating vitrum-coredns-hosts ConfigMap"
kubectl -n kube-system create configmap vitrum-coredns-hosts \
    --from-literal=vitrum-hosts="$VITRUM_HOSTS_ENTRIES" \
    --dry-run=client -o yaml | kubectl apply -f -

# --- 4. Patch CoreDNS Corefile ---
log_info "Patching CoreDNS Corefile"
COREDNS_CM=$(kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}')

if echo "$COREDNS_CM" | grep -q '# VITRUM_SECTION_START'; then
    log_info "CoreDNS already patched, skipping"
else
    PATCHED_COREFILE=$(echo "$COREDNS_CM" | sed '/^\s*kubernetes /i\
    # VITRUM_SECTION_START\
    hosts /etc/coredns/custom/vitrum-hosts {\
        fallthrough\
    }\
    # VITRUM_SECTION_END')
    kubectl -n kube-system patch configmap coredns --type merge \
        -p "{\"data\":{\"Corefile\":$(echo "$PATCHED_COREFILE" | jq -Rs .)}}"
    log_info "CoreDNS Corefile patched"
fi

# --- 5. Patch CoreDNS Deployment to mount hosts file ---
log_info "Patching CoreDNS Deployment"
kubectl -n kube-system patch deployment coredns --type=strategic -p "$VITRUM_COREDNS_PATCH"

# --- 6. Restart CoreDNS ---
log_info "Restarting CoreDNS"
kubectl -n kube-system rollout restart deployment/coredns
kubectl -n kube-system rollout status deployment/coredns --timeout=5m

# --- 7. DaemonSet: CA installer on nodes ---
log_info "Deploying vitrum-ca-installer DaemonSet"
VITRUM_DAEMONSET_YAML="${VITRUM_DAEMONSET_YAML//VITRUM_DAEMONSET_YAML_SCRIPT_PLACEHOLDER/$VITRUM_DAEMONSET_YAML_SCRIPT_INSTALL_CA}"
echo "$VITRUM_DAEMONSET_YAML" | kubectl apply -f -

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

log_notify "Vitrum k8s setup complete (server: $VITRUM_SERVER)"
log_info "

    DNS hijacking active via CoreDNS$([ -n "$INJECT_MODE" ] && echo "
    New pods will automatically get VitrumCA injected ($INJECT_MODE)")
"
