#!/bin/bash
set -eE

_stacktrace() {
    local exit_code=$?
    log_error "Command failed with exit code ${exit_code}"
    log_error "Stack trace (most recent call last):"
    local i
    for (( i=${#FUNCNAME[@]}-1; i>=1; i-- )); do
        log_error "  ${BASH_SOURCE[$i]}:${BASH_LINENO[$i-1]} in ${FUNCNAME[$i]}()"
    done
}
trap '_stacktrace' ERR

declare -x BASE="/data/www"
declare -x DOMAINS_FILE="domains.txt"
declare -x MY_IP=$(ip route get 8 | grep -Po '(?<=src )[^ ]+')

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"
cd "$mydir"

source "$mydir/../logging.sh"

nexus_proxied_url_pairs=$(cat ../nexus-proxied-urls.txt)

# Build combined unique domain list from domains.txt and nexus-proxied-urls.txt
domains=$({ cat $DOMAINS_FILE; echo "$nexus_proxied_url_pairs" | awk '{print $2}' | sed -re 's|https?://([^/]+).*$|\1|g'; } | sort | uniq)

# Generate DNS alt names for the SSL certificate from the combined domain list.
# Collapses subdomains into wildcard entries where possible.
function get_dns_alt_names()
{
    local i=0
    for domain in $domains; do
        # Strip port number if present (certs use hostnames only)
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

function generate_ip_host_pairs()
{
    local domain_list=$1
    for domain in $domain_list; do
        [[ -z "$domain" || "$domain" =~ ^# ]] && continue
        echo "$MY_IP ${domain%%:*}"
    done
}

# Update /etc/hosts with DNS entries for ALL proxied domains
function update_etc_hosts() {
    TMP_FILE="/tmp/hosts"
    START_MARKER="### SELF_MIRRORED_DOMAINS BEGIN"
    END_MARKER="### SELF_MIRRORED_DOMAINS END"

    cp "/etc/hosts" "$TMP_FILE"

    sed -i "/$START_MARKER/,/$END_MARKER/d" "$TMP_FILE"

    echo "$START_MARKER" >> "$TMP_FILE"
    generate_ip_host_pairs "$domains" >> "$TMP_FILE"
    echo "$END_MARKER" >> "$TMP_FILE"

    command mv "$TMP_FILE" /etc/hosts
    log_info "Updated /etc/hosts with $(echo $domains | wc -w) domain entries"
}
update_etc_hosts


log_info "Generating SSL certificates"
mkdir -p $BASE/ca && cd $BASE/ca
rm -rf $BASE/certs && mkdir -p $BASE/certs

if [ ! -f VitrumCA.key ]; then
    log_info "CA certificate not found, generating a new one..."
    openssl genrsa -out VitrumCA.key 2048
    openssl req -x509 -new -nodes -key VitrumCA.key -sha256 -days 36500 -out VitrumCA.pem \
        -subj "/C=CN/ST=Beijing/L=Beijing/O=InternalRepo/CN=VitrumCA"
fi

# Generate a cert for a single domain, signed by VitrumCA
function generate_domain_cert()
{
    local domain="${1%%:*}"
    local cert_dir="$BASE/certs/domains/$domain"
    mkdir -p "$cert_dir"

    openssl genrsa -out "$cert_dir/server.key" 2048 2>/dev/null
    openssl req -new -key "$cert_dir/server.key" -out "$cert_dir/server.csr" \
        -subj "/CN=$domain" \
        -addext "subjectAltName=DNS:$domain" \
        -addext "keyUsage=digitalSignature,keyEncipherment,dataEncipherment" \
        -addext "extendedKeyUsage=serverAuth" 2>/dev/null
    # Derive a unique serial from the domain name (avoids shared .srl race in parallel)
    local serial
    serial=$(echo -n "$domain" | openssl dgst -sha256 -hex 2>/dev/null | awk '{print $NF}' | cut -c1-16)
    openssl x509 -req -in "$cert_dir/server.csr" \
        -CA "$BASE/ca/VitrumCA.pem" -CAkey "$BASE/ca/VitrumCA.key" \
        -set_serial "0x${serial}" -out "$cert_dir/server.crt" \
        -days 3650 -sha256 \
        -copy_extensions copyall 2>/dev/null
}
declare -fx generate_domain_cert

# Generate per-domain certs
log_info "Generating per-domain certificates..."

uniq_clean_domains=$(printf '%s\n' $domains | sed 's/:.*$//' | sort -u)
echo "$uniq_clean_domains" | xargs -P "$(nproc)" -I{} bash -c 'generate_domain_cert "{}"'
domain_cert_failures=$(echo "$uniq_clean_domains" | while read d; do [[ -f "$BASE/certs/domains/$d/server.crt" ]] || echo fail; done | wc -l)
log_info "Generated $(ls -1d "$BASE/certs/domains"/*/ 2>/dev/null | wc -l) per-domain certificates ($domain_cert_failures failures)"

# Generate shared SAN server certificate as fallback for the default server block
log_info "Generating shared SAN server certificate..."
cd "$BASE/certs"
DNS_ALT_NAMES=$(get_dns_alt_names)
declare -x DNS_ALT_NAMES
envsubst '${DNS_ALT_NAMES}' > server.conf <<'EOF'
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

openssl genrsa -out server.key 2048
openssl req -new -key server.key -out server.csr -config server.conf
openssl x509 -req -in server.csr -CA "$BASE/ca/VitrumCA.pem" -CAkey "$BASE/ca/VitrumCA.key" \
    -CAcreateserial -out server.crt -days 3650 -sha256 -extensions v3_req -extfile server.conf

# Install CA to system trust store
log_info "Installing CA to system trust store..."
cp "$BASE/ca/VitrumCA.pem" /usr/local/share/ca-certificates/VitrumCA.crt
update-ca-certificates


cd "$mydir"

# Generate Nginx configuration with proxy rules from nexus-proxied-urls.txt
function generate_nginx_config()
{
    log_info "Generating Nginx configuration"
    mkdir -p "$BASE/nginx_conf/"

    local config_file="$BASE/nginx_conf/default.conf"

    # Collect non-standard ports from original URLs for listen directives
    local extra_ports=$(echo "$nexus_proxied_url_pairs" | awk '{print $2}' \
        | grep -oP '://[^/]+:(\d+)' | grep -oP '\d+$' \
        | sort -un | grep -vE '^(80|443)$' || true)

    # Build map entries: parse nexus-proxied-urls.txt
    # Format: NEXUS_URL ORIGINAL_URL
    # We need to map "$host$request_uri" -> NEXUS_URL with path rewriting
    local map_entries=""
    local line_num=0
    local errors=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        ((line_num++)) || :;

        # Skip empty lines and comments
        [[ -z "$line" || "$line" =~ ^[[:space:]]*$ || "$line" =~ ^# ]] && continue

        # Parse the two URLs (whitespace-separated)
        local nexus_url=$(echo "$line" | awk '{print $1}')
        local original_url=$(echo "$line" | awk '{print $2}')
        local extra_fields=$(echo "$line" | awk '{print $3}')

        # Reject lines with extra fields
        if [[ -n "$extra_fields" ]]; then
            log_error "nexus-proxied-urls.txt:${line_num}: too many fields (expected 2): $line"
            ((errors++)); continue
        fi

        # Reject lines with only one field
        if [[ -z "$original_url" ]]; then
            log_error "nexus-proxied-urls.txt:${line_num}: missing second URL: $line"
            ((errors++)); continue
        fi

        # Validate nexus URL format (must be http:// or https:// with a valid host)
        if [[ ! "$nexus_url" =~ ^https?://[a-zA-Z0-9._-]+(:[0-9]+)?(/.*)?$ ]]; then
            log_error "nexus-proxied-urls.txt:${line_num}: invalid nexus URL: $nexus_url"
            ((errors++)); continue
        fi

        # Validate original URL format (must be http:// or https:// with a valid host)
        if [[ ! "$original_url" =~ ^https?://[a-zA-Z0-9._-]+(:[0-9]+)?(/.*)?$ ]]; then
            log_error "nexus-proxied-urls.txt:${line_num}: invalid original URL: $original_url"
            ((errors++)); continue
        fi

        # Extract domain and path prefix from original URL
        local orig_domain=$(echo "$original_url" | sed -re 's|https?://([^/]+).*|\1|')
        local orig_path=$(echo "$original_url" | sed -re 's|https?://[^/]+(/.*)$|\1|; t; s|.*||')

        # If no path extracted, default to /
        [[ -z "$orig_path" ]] && orig_path="/"

        # Escape dots in domain for regex
        local escaped_domain=$(echo "$orig_domain" | sed 's/\./\\./g')

        # Escape dots in path prefix for regex
        local escaped_path=$(echo "$orig_path" | sed 's/\./\\./g')

        # Ensure nexus_url ends with / for clean path joining
        # (unless it's a path like /download which shouldn't get a trailing slash)
        local nexus_base="$nexus_url"
        if [[ "$nexus_base" != */ && "$orig_path" == */ ]]; then
            nexus_base="${nexus_base}/"
        fi

        # Build the map entry
        # The regex captures everything after the matched domain+path prefix
        local entry_key="${escaped_domain}${escaped_path}(.*)"
        local entry_value="${nexus_base}\$1"

        # Store with a sortable key: domain + path length (for longest-prefix-first ordering)
        local path_len=${#orig_path}
        map_entries+="${path_len}|${orig_domain}|\"~^${entry_key}\" \"${entry_value}\";"$'\n'

    done <<< "$nexus_proxied_url_pairs"

    if [[ "$errors" -gt 0 ]]; then
        log_error "nexus-proxied-urls.txt has ${errors} invalid entries. Fix them before continuing."
        exit 1
    fi

    # Sort map entries: by domain, then by path length descending (longest prefix first)
    # This ensures more specific paths match before catch-all paths for the same domain
    local sorted_entries=$(echo "$map_entries" | sort -t'|' -k2,2 -k1,1nr | awk -F'|' '{print "    "$3}' | sed '/^[[:space:]]*$/d')

    # Build listen directives for extra ports
    local extra_listen=""
    for port in $extra_ports; do
        extra_listen+="    listen ${port};"$'\n'
    done

    # Write common server directives shared by all server blocks
    local common_file="$BASE/nginx_conf/vitrum-common.conf"
    declare -x RESOLVER=$(awk '/^nameserver/{print $2; exit}' /run/systemd/resolve/resolv.conf 2>/dev/null \
            || awk '/^nameserver/{print $2; exit}' /etc/resolv.conf)

    envsubst '${BASE} ${RESOLVER}' > "$common_file" <<'COMMON_EOF'
server_name_in_redirect off;
port_in_redirect off;
index NO_SUCH_FILE;

root ${BASE}/www;

# Proxy settings (applied when forwarding to Nexus)
# resolver is required when proxy_pass uses a variable ($nexus_backend)
resolver ${RESOLVER} valid=30s;
proxy_ssl_verify off;
proxy_http_version 1.1;
proxy_set_header X-Real-IP $remote_addr;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
proxy_connect_timeout 30s;
proxy_read_timeout 300s;
proxy_send_timeout 300s;
proxy_buffering off;

# Client bootstrap endpoint
location = /setup {
    alias ${BASE}/client/setup-client.sh;
    default_type text/plain;
}

location / {
    # If a Nexus backend mapping exists, proxy the request
    if ($nexus_backend != "") {
        proxy_pass $nexus_backend;
    }

    # Otherwise, serve from local static files
    try_files /$host$request_uri =404;

    autoindex on;
    tcp_nopush on;
    sendfile on;
    limit_rate 80m;
}

error_page 404 /404.html;
location = /404.html {
    return 404 "File Not Found in Local Repo: $host$request_uri\n";
}

error_log  /var/log/nginx/repo_error.log notice;
access_log /var/log/nginx/repo_access.log;
COMMON_EOF

    # Build per-domain server blocks
    local domain_blocks=""
    for domain in $domains; do
        local clean_domain="${domain%%:*}"
        local cert_dir="/etc/nginx/certs/domains/$clean_domain"
        # Only emit a block if the per-domain cert was generated successfully
        if [[ -f "$BASE/certs/domains/$clean_domain/server.crt" ]]; then
            domain_blocks+="
server {
    listen 80;
    listen 443 ssl;
${extra_listen}
    server_name ${clean_domain};
    ssl_certificate     ${cert_dir}/server.crt;
    ssl_certificate_key ${cert_dir}/server.key;
    include /etc/nginx/vitrum-common.conf;
}
"
        fi
    done

    # Write the complete Nginx configuration
    declare -x sorted_entries domain_blocks extra_listen
    envsubst '${sorted_entries} ${domain_blocks} ${extra_listen}' > "$config_file" <<'NGINX_EOF'
# Auto-generated by setup_www.sh — do not edit manually

server_names_hash_bucket_size 128;

# Map request host+uri to Nexus backend URL
# Entries are sorted longest-path-prefix-first per domain for correct matching
map "$host$request_uri" $nexus_backend {
    default "";
${sorted_entries}
}
${domain_blocks}
# Default fallback server block (shared SAN cert)
server {
    listen 80 default_server;
    listen 443 ssl default_server;
${extra_listen}
    server_name _;
    ssl_certificate     /etc/nginx/certs/server.crt;
    ssl_certificate_key /etc/nginx/certs/server.key;
    include /etc/nginx/vitrum-common.conf;
}
NGINX_EOF

    local entry_count=$(echo "$sorted_entries" | grep -c '~^' || true)
    log_info "Generated Nginx config with ${entry_count} proxy map entries at ${config_file}"
}

generate_nginx_config


# Generate a self-contained client bootstrap script
# Bakes in: server IP, CA cert, domain list, git wrapper
function generate_client_script()
{
    log_info "Generating client setup script"
    mkdir -p "$BASE/client"

    local script_file="$BASE/client/setup-client.sh"

    # Prepare variables for envsubst
    local VITRUM_SERVER="$MY_IP"
    local VITRUM_CA_CERT="$(cat "$BASE/ca/VitrumCA.pem")"
    local VITRUM_HOSTS_ENTRIES="$(generate_ip_host_pairs "$domains")"
    local VITRUM_GIT_WRAPPER="$(cat "$mydir/../bin/git")"

    # declare -p produces properly quoted shell declarations, safe for embedding
    declare -x repr_VITRUM_SERVER="$(declare -p VITRUM_SERVER)"
    declare -x repr_VITRUM_CA_CERT="$(declare -p VITRUM_CA_CERT)"
    declare -x repr_VITRUM_HOSTS_ENTRIES="$(declare -p VITRUM_HOSTS_ENTRIES)"
    declare -x repr_VITRUM_GIT_WRAPPER="$(declare -p VITRUM_GIT_WRAPPER)"

    # Single heredoc template — envsubst expands only repr_* placeholders into
    # full declare statements; all other $ references pass through to the client
    envsubst '${repr_VITRUM_SERVER} ${repr_VITRUM_CA_CERT} ${repr_VITRUM_HOSTS_ENTRIES} ${repr_VITRUM_GIT_WRAPPER}' > "$script_file" <<'CLIENT_EOF'
#!/bin/bash
set -eE

${repr_VITRUM_SERVER}
${repr_VITRUM_CA_CERT}
${repr_VITRUM_HOSTS_ENTRIES}
${repr_VITRUM_GIT_WRAPPER}

# ==============================
# Client setup logic
# ==============================

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Must run as root" >&2
    exit 1
fi

echo "==> Configuring this machine to use Vitrum server at $VITRUM_SERVER"

install_ca() {
    if [ -d /usr/local/share/ca-certificates ]; then
        # Debian / Ubuntu
        echo "$VITRUM_CA_CERT" > /usr/local/share/ca-certificates/VitrumCA.crt
        update-ca-certificates
    elif [ -d /etc/pki/ca-trust/source/anchors ]; then
        # RHEL / CentOS / Fedora
        echo "$VITRUM_CA_CERT" > /etc/pki/ca-trust/source/anchors/VitrumCA.pem
        update-ca-trust
    elif [ -d /etc/pki/trust/anchors ]; then
        # SUSE
        echo "$VITRUM_CA_CERT" > /etc/pki/trust/anchors/VitrumCA.pem
        update-ca-certificates
    else
        echo "WARNING: Unknown OS — manually install the CA certificate" >&2
        echo "$VITRUM_CA_CERT"
        return 1
    fi
}

echo "==> Installing VitrumCA into system trust store"
install_ca

echo "==> Updating /etc/hosts"
START_MARKER="### SELF_MIRRORED_DOMAINS BEGIN"
END_MARKER="### SELF_MIRRORED_DOMAINS END"

TMP_HOSTS="/tmp/vitrum_hosts.$$"
cp /etc/hosts "$TMP_HOSTS"
sed -i "/$START_MARKER/,/$END_MARKER/d" "$TMP_HOSTS"

{
    echo "$START_MARKER"
    echo "$VITRUM_HOSTS_ENTRIES"
    echo "$END_MARKER"
} >> "$TMP_HOSTS"

mv "$TMP_HOSTS" /etc/hosts

echo "==> Installing git wrapper"
install_git_wrapper() {
    local bin_dir="$1" wrapper_content="$2"
    mkdir -p "$bin_dir"
    echo "$wrapper_content" > "$bin_dir/git"
    chmod +x "$bin_dir/git"

    local profile_line="export PATH=\"${bin_dir}:\$PATH\""

    mkdir -p /etc/profile.d/
    if ! grep -qsF "$bin_dir" /etc/profile.d/vitrum-git.sh; then
        echo "$profile_line" > /etc/profile.d/vitrum-git.sh
    fi

    local bashrc="/etc/bash.bashrc"
    [ -f "$bashrc" ] || bashrc="/etc/bashrc"
    if [ -f "$bashrc" ] && ! grep -qF "$bin_dir" "$bashrc"; then
        echo "$profile_line" >> "$bashrc"
    fi
}
install_git_wrapper "/usr/local/share/vitrum/bin" "$VITRUM_GIT_WRAPPER"

echo "==> Vitrum client setup complete"
echo "    Server: $VITRUM_SERVER"
echo "    NOTE: Start a new shell for the git wrapper to take effect"
CLIENT_EOF

    chmod +x "$script_file"

    log_info "Generated client setup script at ${script_file}"
    log_info "Clients can bootstrap with: curl -fsSLk https://${MY_IP}/setup | bash"
}

generate_client_script


log_info "Deploying Nginx Docker container"
(
    set -x;
    docker stop internal-nginx-www 2>/dev/null || true
)

# Build port mapping arguments, skipping ports already in use
port_args="-p 80:80 -p 443:443"
for port in $(echo "$nexus_proxied_url_pairs" | awk '{print $2}' \
    | grep -oP '://[^/]+:(\d+)' | grep -oP '\d+$' \
    | sort -un | grep -vE '^(80|443)$'); do
    if ! ss -tlnp | grep -q ":${port} "; then
        port_args+=" -p ${port}:${port}"
    else
        log_warn "Port ${port} already in use, skipping"
    fi
done

(
    set -x;
    docker rm --force internal-nginx-www 2>/dev/null || true
    docker run -d --name internal-nginx-www --restart always \
    $port_args \
    -v $BASE/www:$BASE/www:ro \
    -v $BASE/client:$BASE/client:ro \
    -v $BASE/nginx_conf/default.conf:/etc/nginx/conf.d/default.conf:ro \
    -v $BASE/nginx_conf/vitrum-common.conf:/etc/nginx/vitrum-common.conf:ro \
    -v $BASE/certs:/etc/nginx/certs:ro \
    nginx:latest
)

log_info "Nginx container 'internal-nginx-www' is running"
log_info "Vitrum WWW server setup complete"
