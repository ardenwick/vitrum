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
        local type value
        IFS=',' read -ra entries <<< "$san"
        for entry in "${entries[@]}"; do
            IFS=':' read -r type value <<<"${entry// /}"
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
    openssl rand -hex 8 > "$dir/serial"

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
# Usage: install_system_ca <ca_cert_content>
function install_system_ca()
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
    elif [ -f /mingw64/ssl/certs/ca-bundle.crt ]; then # Git for Windows (Git Bash)
        del_vitrum_section '/mingw64/ssl/certs/ca-bundle.crt' '###'
        add_vitrum_section '/mingw64/ssl/certs/ca-bundle.crt' '###' "$ca_cert" false false
    else
        log_warn "Unknown OS — manually install the CA certificate"
        echo "$ca_cert"
        return 1
    fi
}

# Install VitrumCA into /etc/docker/certs.d/ for known Docker registries that are proxied.
# Docker reads per-registry CAs from that directory without requiring a daemon restart.
# Usage: install_docker_ca <ca_cert_content> [<registries>]
#   registries — newline-separated host list; omit to derive from known_docker_registries
#                intersected with load_nexus_proxied_url_pairs
function install_docker_ca()
{
    local ca_cert="$1"
    local registries="${2:-}"

    if ! command -v docker &>/dev/null && [ ! -d /etc/docker ]; then
        log_warn "Docker not found, skipping registry-specific CA installation"
        return 0
    fi

    if [ -z "$registries" ]; then
        # Remove stale markers from previous runs before computing the new set
        find /etc/docker/certs.d -mindepth 2 -maxdepth 2 -name 'added_by_vitrum' 2>/dev/null | while read -r marker; do
            local dir; dir=$(dirname "$marker")
            rm -f "$dir/ca.crt" "$marker"
            rmdir "$dir" 2>/dev/null || true
        done
        local known proxied
        known=$(grep -v '^\s*#' "$wwwdir/known_docker_registries" | awk 'NF {print $1}')
        proxied=$(load_nexus_proxied_url_pairs | awk '{print $1}' | sed -E 's|^https?://||; s|/.*||' | sort -u)
        registries=$(comm -12 <(sort <<< "$known") <(sort <<< "$proxied"))
    fi

    local count=0
    while read -r host; do
        [ -n "$host" ] || continue
        local cert_dir="/etc/docker/certs.d/$host"
        mkdir -p "$cert_dir"
        echo "$ca_cert" > "$cert_dir/ca.crt"
        touch "$cert_dir/added_by_vitrum"
        ((count++)) || :
    done <<< "$registries"

    log_info "Installed VitrumCA into /etc/docker/certs.d/ for $count registries"
}

# Wrapper: install CA into system trust store, then either restart Docker daemon
# (if ALLOW_DOCKER_RESTART=true) or install per-registry certs into /etc/docker/certs.d/.
# Usage: install_ca <ca_cert_content>
function install_ca()
{
    local ca_cert="$1"
    install_system_ca "$ca_cert"
    if [[ "${ALLOW_DOCKER_RESTART:-false}" == true ]]; then
        if command -v docker &>/dev/null || [ -d /etc/docker ]; then
            log_info "Restarting Docker daemon to pick up new CA"
            systemctl restart docker 2>/dev/null || service docker restart 2>/dev/null || \
                log_warn "Could not restart Docker — run 'systemctl restart docker' manually"
        fi
    else
        install_docker_ca "$ca_cert" "${docker_registries:-}"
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

# Generate a self-signed CA certificate (VitrumCA) with 100-year validity.
# Backdates notBefore by 1 day to tolerate clock skew across machines.
# Usage: init_ca_cert <ca_dir>
function init_ca_cert()
{
    if ! declare -p MY_IP >/dev/null 2>&1; then
        log_error "Source www/misc.sh first."
        return 1
    fi
    local ca_dir="$1" name="$2"
    local ca_key="$ca_dir/VitrumCA.key"
    local ca_csr="$ca_dir/VitrumCA.csr"
    local ca_pem="$ca_dir/VitrumCA.pem"
    local ca_subj="/C=CN/ST=Guangdong/L=Shenzhen/O=Sangfor/OU=Vitrum/CN=Vitrum Root CA ($MY_IP)"

    openssl genrsa -out "$ca_key" 2048
    openssl req -new -key "$ca_key" -out "$ca_csr" -subj "$ca_subj"

    init_ca_database "$ca_dir" "$ca_pem" "$ca_key" 36500
    cat >> "$ca_dir/ca.conf" <<'V3_CA_EOF'

[v3_ca]
basicConstraints = critical, CA:TRUE
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
V3_CA_EOF

    openssl ca -batch -selfsign -notext \
        -config "$ca_dir/ca.conf" \
        -in "$ca_csr" -out "$ca_pem" \
        -extensions v3_ca -create_serial \
        -startdate "$(date -u -d '1 day ago' +'%y%m%d%H%M%SZ')"
}

function generate_all_certs()
{
    local domains_with_scheme_and_port=$1
    local ca_dir="$BASE/ca"
    local certs_dir="$BASE/certs"

    log_notify "Generating SSL certificates"

    if [ ! -f "$ca_dir/VitrumCA.key" ]; then
        rm -rf "$ca_dir" && mkdir -p "$ca_dir"
        log_info "CA certificate not found, generating a new one..."
        init_ca_cert "$ca_dir"
    fi
    rm -rf "$certs_dir" && mkdir -p "$certs_dir"

    # Per-domain certs (parallel, HTTPS only)
    log_info "Generating per-domain certificates..."
    local uniq_clean_domains
    uniq_clean_domains=$(echo "$domains_with_scheme_and_port" | grep '^https://' | sed -re 's|^https://([^/:?]+).*|\1|' | sort -u)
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
