#!/bin/bash
# Certificate generation: CA, per-domain certs, shared SAN fallback


# Generate an OpenSSL config file for certificate signing.
# Usage: generate_ssl_conf <output_file> <cn> <san>
#   cn  — Common Name (e.g. "github.com", "vitrum-proxy")
#   san — subjectAltName entries for [alt_names] section.
#         Single-line: "DNS:github.com" or "DNS:a.com,DNS:b.com"
#         Multi-line: "DNS.0 = a.com\nDNS.1 = b.com" (pre-formatted [alt_names] body)
#   For single-line values, automatically converts to numbered [alt_names] format.
declare -x CERT_CONF_TEMPLATE='[req]
distinguished_name = req_dn
req_extensions = v3_req
prompt = no

[req_dn]
CN = ${CERT_CN}

[v3_req]
keyUsage = digitalSignature, keyEncipherment, dataEncipherment
extendedKeyUsage = serverAuth
subjectAltName = @alt_names

[alt_names]
${CERT_SAN}'

function generate_ssl_conf()
{
    local output_file="$1" cn="$2" san="$3"

    # Convert single-line comma-separated SANs to numbered [alt_names] format
    if [[ "$san" != *$'\n'* ]]; then
        local i=0 converted=""
        IFS=',' read -ra entries <<< "$san"
        for entry in "${entries[@]}"; do
            entry="${entry# }"
            local type="${entry%%:*}"
            local value="${entry#*:}"
            converted+="${type}.${i} = ${value}"$'\n'
            ((i++)) || :
        done
        san="$converted"
    fi

    declare -x CERT_CN="$cn" CERT_SAN="$san"
    envsubst '${CERT_CN} ${CERT_SAN}' <<< "$CERT_CONF_TEMPLATE" > "$output_file"
}
declare -fx generate_ssl_conf

# Initialize an openssl ca database in a directory.
# Usage: init_ca_database <dir> <ca_cert> <ca_key> [default_days]
#   Creates index.txt, serial, and ca.conf for use with `openssl ca`.
# Intended for parallel `openssl ca` operations rather than typical usage.
function init_ca_database()
{
    local dir="$1" ca_cert="$2" ca_key="$3" default_days="${4:-3650}"

    touch "$dir/index.txt"
    echo "01" > "$dir/serial"

    cat > "$dir/ca.conf" <<CA_CONF_EOF
[ca]
default_ca = vitrum_ca

[vitrum_ca]
database       = $dir/index.txt
serial         = $dir/serial
new_certs_dir  = $dir
certificate    = $ca_cert
private_key    = $ca_key
default_md     = sha256
default_days   = $default_days
policy         = policy_any
copy_extensions = copyall

[policy_any]
countryName            = optional
stateOrProvinceName    = optional
organizationName       = optional
organizationalUnitName = optional
commonName             = supplied
emailAddress           = optional
CA_CONF_EOF
}
declare -fx init_ca_database

# Generate and sign a certificate in one step.
# Usage: sign_cert <ca_cert> <ca_key> <cert_dir> <cn> <san>
function sign_cert()
{
    local ca_cert="$1" ca_key="$2" cert_dir="$3" cn="$4" san="$5"
    mkdir -p "$cert_dir"

    generate_ssl_conf "$cert_dir/server.conf" "$cn" "$san"
    init_ca_database "$cert_dir" "$ca_cert" "$ca_key"

    openssl genrsa -out "$cert_dir/server.key" 2048 2>/dev/null
    openssl req -new -key "$cert_dir/server.key" -out "$cert_dir/server.csr" \
        -config "$cert_dir/server.conf" 2>/dev/null
    openssl ca -batch -notext \
        -config "$cert_dir/ca.conf" \
        -in "$cert_dir/server.csr" -out "$cert_dir/server.crt" \
        -extensions v3_req -extfile "$cert_dir/server.conf" \
        -startdate "$(date -u -d '1 day ago' +'%y%m%d%H%M%SZ')" \
        2>"$cert_dir/openssl_ca.err.log"
    find "$cert_dir/openssl_ca.err.log" -size 0 -delete
}
declare -fx sign_cert

# Install a CA certificate into the system trust store.
# Usage: install_ca <ca_cert_content>
function install_ca()
{
    local ca_cert="$1"
    if [ -d /usr/local/share/ca-certificates ]; then
        echo "$ca_cert" > /usr/local/share/ca-certificates/VitrumCA.crt
        update-ca-certificates
    elif [ -d /etc/pki/ca-trust/source/anchors ]; then
        echo "$ca_cert" > /etc/pki/ca-trust/source/anchors/VitrumCA.pem
        update-ca-trust
    elif [ -d /etc/pki/trust/anchors ]; then
        echo "$ca_cert" > /etc/pki/trust/anchors/VitrumCA.pem
        update-ca-certificates
    else
        log_warn "Unknown OS — manually install the CA certificate"
        echo "$ca_cert"
        return 1
    fi
}

# Generate a cert for a single domain, signed by VitrumCA
function generate_domain_cert()
{
    local domain="${1%%:*}"
    sign_cert "$BASE/ca/VitrumCA.pem" "$BASE/ca/VitrumCA.key" \
        "$BASE/certs/domains/$domain" "$domain" "DNS:$domain"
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
        fallback_san="IP:$MY_IP"
    fi

    sign_cert "$ca_dir/VitrumCA.pem" "$ca_dir/VitrumCA.key" \
        "$certs_dir" "vitrum-proxy" "$fallback_san"
}
