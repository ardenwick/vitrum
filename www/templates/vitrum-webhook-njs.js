var fs = require("fs");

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
                    "cp -rL /etc/ssl/certs/. /vitrum-ssl/; " +
                    "cat /vitrum-ca/VitrumCA.pem >> /vitrum-ssl/ca-certificates.crt; " +
                    "cat /vitrum-ca/VitrumCA.pem >> /vitrum-ssl/ca-bundle.crt; " +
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

export default { mutate };
