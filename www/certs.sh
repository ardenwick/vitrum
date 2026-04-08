#!/bin/bash
# Certificate generation: CA, per-domain certs, shared SAN fallback

# Generate a cert for a single domain, signed by VitrumCA
function generate_domain_cert()
{
    local domain="${1%%:*}"
    local cert_dir="$BASE/certs/domains/$domain"
    mkdir -p "$cert_dir"

    cat > "$cert_dir/server.conf" <<CERT_EOF
[req]
distinguished_name = req_dn
req_extensions = v3_req
prompt = no

[req_dn]
CN = $domain

[v3_req]
keyUsage = digitalSignature, keyEncipherment, dataEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:$domain
CERT_EOF

    openssl genrsa -out "$cert_dir/server.key" 2048 2>/dev/null
    openssl req -new -key "$cert_dir/server.key" -out "$cert_dir/server.csr" \
        -config "$cert_dir/server.conf" 2>/dev/null
    local serial
    serial=$(echo -n "$domain" | openssl dgst -sha256 -hex 2>/dev/null | awk '{print $NF}' | cut -c1-16)
    openssl x509 -req -in "$cert_dir/server.csr" \
        -CA "$BASE/ca/VitrumCA.pem" -CAkey "$BASE/ca/VitrumCA.key" \
        -set_serial "0x${serial}" -out "$cert_dir/server.crt" \
        -days 3650 -sha256 \
        -extensions v3_req -extfile "$cert_dir/server.conf" 2>/dev/null
}
declare -fx generate_domain_cert

function generate_all_certs()
{
    local domains=$1
    local ca_dir="$BASE/ca"
    local certs_dir="$BASE/certs"

    log_notify "Generating SSL certificates"
    mkdir -p "$ca_dir"
    rm -rf "$certs_dir" && mkdir -p "$certs_dir"

    if [ ! -f "$ca_dir/VitrumCA.key" ]; then
        log_info "CA certificate not found, generating a new one..."
        openssl genrsa -out "$ca_dir/VitrumCA.key" 2048
        openssl req -x509 -new -nodes -key "$ca_dir/VitrumCA.key" -sha256 -days 36500 -out "$ca_dir/VitrumCA.pem" \
            -subj "/C=CN/ST=Beijing/L=Beijing/O=InternalRepo/CN=VitrumCA"
    fi

    # Per-domain certs (parallel)
    log_info "Generating per-domain certificates..."
    local uniq_clean_domains
    uniq_clean_domains=$(printf '%s\n' $domains | sed 's/:.*$//' | sort -u)
    echo "$uniq_clean_domains" | xargs -P "$(nproc)" -I{} bash -c 'generate_domain_cert "{}"'
    local domain_cert_failures
    domain_cert_failures=$(echo "$uniq_clean_domains" | while read d; do [[ -f "$certs_dir/domains/$d/server.crt" ]] || echo fail; done | wc -l)
    log_info "Generated $(ls -1d "$certs_dir/domains"/*/ 2>/dev/null | wc -l) per-domain certificates ($domain_cert_failures failures)"

    # Shared SAN fallback — only include SANs for domains that failed per-domain generation.
    # If all per-domain certs succeeded, generate a minimal fallback with just the server IP.
    local fallback_san=""
    if [[ "$domain_cert_failures" -gt 0 ]]; then
        log_info "Generating shared SAN fallback for $domain_cert_failures failed domains..."
        local failed_domains
        failed_domains=$(echo "$uniq_clean_domains" | while read d; do [[ -f "$certs_dir/domains/$d/server.crt" ]] || echo "$d"; done)
        local i=0
        while read d; do
            fallback_san+="DNS.$((i++)) = $d"$'\n'
        done <<< "$failed_domains"
    else
        log_info "All per-domain certs succeeded, generating minimal fallback cert..."
        fallback_san="IP.0 = $MY_IP"
    fi

    declare -x FALLBACK_SAN="$fallback_san"
    envsubst '${FALLBACK_SAN}' > "$certs_dir/server.conf" <<'EOF'
[req]
distinguished_name = req_distinguished_name
req_extensions = v3_req
prompt = no

[req_distinguished_name]
CN = vitrum-proxy

[v3_req]
keyUsage = digitalSignature, keyEncipherment, dataEncipherment
extendedKeyUsage = serverAuth
subjectAltName = @alt_names

[alt_names]
${FALLBACK_SAN}
EOF

    openssl genrsa -out "$certs_dir/server.key" 2048
    openssl req -new -key "$certs_dir/server.key" -out "$certs_dir/server.csr" -config "$certs_dir/server.conf"
    openssl x509 -req -in "$certs_dir/server.csr" -CA "$ca_dir/VitrumCA.pem" -CAkey "$ca_dir/VitrumCA.key" \
        -CAcreateserial -out "$certs_dir/server.crt" -days 3650 -sha256 -extensions v3_req -extfile "$certs_dir/server.conf"
}
