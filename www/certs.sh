#!/bin/bash
# Certificate generation: CA, per-domain certs, shared SAN fallback

# Collapses subdomains into wildcard SAN entries where possible
function get_dns_alt_names()
{
    local domains="$1"
    local i=0
    for domain in $domains; do
        local clean_domain="${domain%%:*}"
        local current_domain="$clean_domain" prefix=""
        while [ $(echo -n "${current_domain#*.}" | wc -c) -gt 10 ]; do
            if [[ "$current_domain" == *"."* ]]; then
                current_domain="${current_domain#*.}"
                prefix="*."
            else break; fi
        done
        echo "DNS.$((i++)) = ${prefix}${current_domain}"
    done | sort -u
}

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

    # Shared SAN fallback
    log_info "Generating shared SAN server certificate..."
    declare -x DNS_ALT_NAMES
    DNS_ALT_NAMES=$(get_dns_alt_names "$domains")
    envsubst '${DNS_ALT_NAMES}' > "$certs_dir/server.conf" <<'EOF'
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
${DNS_ALT_NAMES}
EOF

    openssl genrsa -out "$certs_dir/server.key" 2048
    openssl req -new -key "$certs_dir/server.key" -out "$certs_dir/server.csr" -config "$certs_dir/server.conf"
    openssl x509 -req -in "$certs_dir/server.csr" -CA "$ca_dir/VitrumCA.pem" -CAkey "$ca_dir/VitrumCA.key" \
        -CAcreateserial -out "$certs_dir/server.crt" -days 3650 -sha256 -extensions v3_req -extfile "$certs_dir/server.conf"
}

function install_ca_to_trust_store()
{
    log_info "Installing CA to system trust store..."
    cp "$BASE/ca/VitrumCA.pem" /usr/local/share/ca-certificates/VitrumCA.crt
    update-ca-certificates
}
