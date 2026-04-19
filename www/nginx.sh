#!/bin/bash
# Nginx configuration generation: proxy map, per-domain server blocks, common config

# Parse nexus-proxied-urls.txt, validate entries, and emit sorted nginx map entries.
# Outputs map entries to stdout, one per line.
# Exits with error if any entries are invalid.
function build_proxy_map_entries()
{
    local nexus_proxied_url_pairs="$1"
    local map_entries=""
    local line_num=0
    local errors=0

    while IFS= read -r line || [[ -n "$line" ]]; do
        ((line_num++)) || :

        [[ -z "$line" || "$line" =~ ^[[:space:]]*$ || "$line" =~ ^# ]] && continue

        local original_url=$(echo "$line" | awk '{print $1}'); # original_url="${original_url%%/}/"
        local nexus_url=$(echo "$line" | awk '{print $2}'); # nexus_url="${nexus_url%%/}/"
        local extra_fields=$(echo "$line" | awk '{print $3}')

        if [[ -n "$extra_fields" ]]; then
            log_error "build_proxy_map_entries:${line_num}: too many fields (expected 2): $line"
            ((errors++)); continue
        fi
        if [[ -z "$original_url" ]]; then
            log_error "build_proxy_map_entries:${line_num}: missing second URL: $line"
            ((errors++)); continue
        fi
        if [[ ! "$nexus_url" =~ ^https?://[a-zA-Z0-9._-]+(:[0-9]+)?(/.*)?$ ]]; then
            log_error "build_proxy_map_entries:${line_num}: invalid nexus URL: $nexus_url"
            ((errors++)); continue
        fi
        if [[ ! "$original_url" =~ ^https?://[a-zA-Z0-9._-]+(:[0-9]+)?(/.*)?$ ]]; then
            log_error "build_proxy_map_entries:${line_num}: invalid original URL: $original_url"
            ((errors++)); continue
        fi

        local orig_domain=$(echo "$original_url" | sed -re 's|https?://([^/:]+).*|\1|')
        local orig_path=$(echo "$original_url" | sed -re 's|https?://[^/]+(/.*)$|\1|; t; s|.*||')
        [[ -z "$orig_path" ]] && orig_path="/"

        local escaped_domain=$(echo "$orig_domain" | sed 's/\./\\./g')
        local escaped_path=$(echo "$orig_path" | sed 's/\./\\./g')

        local nexus_base="$nexus_url"
        if [[ "$nexus_base" != */ && "$orig_path" == */ ]]; then
            nexus_base="${nexus_base}/"
        fi

        local entry_key="${escaped_domain}${escaped_path}(.*)"
        local entry_value="${nexus_base}\$1"
        local path_len=${#orig_path}
        map_entries+="${path_len}|${orig_domain}|\"~^${entry_key}\" \"${entry_value}\";"$'\n'

    done <<< "$(load_nexus_proxied_url_pairs)"

    if [[ "$errors" -gt 0 ]]; then
        log_error "build_proxy_map_entries: found ${errors} invalid entries. Fix them before continuing."
        return 1
    fi

    echo "$map_entries" | sort -t'|' -k2,2 -k1,1nr | awk -F'|' '{print "    "$3}' | sed '/^[[:space:]]*$/d'
}

# Build per-domain server blocks for domains that have a per-domain cert.
# Outputs nginx server block text to stdout.
function build_domain_server_blocks()
{
    local domains="$1"
    local extra_listen="$2"

    for domain in $domains; do
        local clean_domain="${domain%%:*}"
        local cert_dir="$BASE/certs/domains/$clean_domain"
        if [[ -f "$BASE/certs/domains/$clean_domain/server.crt" ]]; then
            # Special handling for mirrorlist.centos.org
            if [[ "$clean_domain" == "mirrorlist.centos.org" ]]; then
                cat <<BLOCK

server {
    listen 80;
    listen 443 ssl;
${extra_listen}
    server_name ${clean_domain};
    ssl_certificate     ${cert_dir}/server.crt;
    ssl_certificate_key ${cert_dir}/server.key;
    include /etc/vitrum/nginx/vitrum-common.conf;

    # CentOS mirrorlist redirection rules
    location = / {
        default_type text/plain;

        # Parse query parameters
        set \$releasever "";
        set \$basearch "";
        set \$repo "";

        if (\$args ~* "release=([^&]+)") {
            set \$releasever \$1;
        }
        if (\$args ~* "arch=([^&]+)") {
            set \$basearch \$1;
        }
        if (\$args ~* "repo=([^&]+)") {
            set \$repo \$1;
        }

        # Return appropriate mirror URL based on releasever
        if (\$releasever = "7") {
            return 200 "http://mirrors.sangfor.org/nexus/repository/centos-proxy/\$releasever/\$repo/\$basearch/\n";
        }
        if (\$releasever = "8") {
            return 200 "http://mirrors.sangfor.com/nexus/repository/centos-vault/8.5.2111/\$repo/\$basearch/os/\n";
        }
        return 200 "";
    }
}
BLOCK
            else
                cat <<BLOCK

server {
    listen 80;
    listen 443 ssl;
${extra_listen}
    server_name ${clean_domain};
    ssl_certificate     ${cert_dir}/server.crt;
    ssl_certificate_key ${cert_dir}/server.key;
    include /etc/vitrum/nginx/vitrum-common.conf;
}
BLOCK
            fi
        fi
    done
}

function generate_nginx_config()
{
    local domains="$1"
    local nexus_proxied_url_pairs="$2"

    log_notify "Generating Nginx configuration"
    local conf_dir="/etc/vitrum/nginx"
    mkdir -p "$conf_dir" "${BASE}/nginx"

    # Extra ports from original URLs
    local extra_ports=$(echo "$nexus_proxied_url_pairs" | awk '{print $1}' \
        | grep -oP '://[^/]+:(\d+)' | grep -oP '\d+$' \
        | sort -un | grep -vE '^(80|443)$' || true)

    local extra_listen=""
    for port in $extra_ports; do
        extra_listen+="    listen ${port};"$'\n'
    done

    # Common server directives (shared via include)
    declare -x RESOLVER=$(awk '/^nameserver/{print $2; exit}' /run/systemd/resolve/resolv.conf 2>/dev/null \
            || awk '/^nameserver/{print $2; exit}' /etc/resolv.conf)

    envsubst '${BASE} ${RESOLVER}' > "$conf_dir/vitrum-common.conf" <<'COMMON_EOF'
server_name_in_redirect off;
port_in_redirect off;
index NO_SUCH_FILE;

root ${BASE}/www;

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

# Client-facing endpoints
location = /integrate {
    alias ${BASE}/client/integrate-client.sh;
    default_type text/plain;
}

location = /segregate {
    alias ${BASE}/client/segregate-client.sh;
    default_type text/plain;
}

location = /integrate_k8s {
    alias ${BASE}/client/integrate-k8s.sh;
    default_type text/plain;
}

location = /segregate_k8s {
    alias ${BASE}/client/segregate-k8s.sh;
    default_type text/plain;
}

location = /integrate_win {
    alias ${BASE}/client/integrate-win.ps1;
    default_type text/plain;
}

location = /segregate_win {
    alias ${BASE}/client/segregate-win.ps1;
    default_type text/plain;
}

location = /bin/coredns {
    alias ${BASE}/bin/coredns;
    default_type application/octet-stream;
    gzip on;
    gzip_vary on;
    gzip_comp_level 6;
}

location = /bin/coredns.exe {
    alias ${BASE}/bin/coredns.exe;
    default_type application/octet-stream;
    gzip on;
    gzip_vary on;
    gzip_comp_level 6;
}

location = /bin/nssm.exe {
    alias ${BASE}/bin/nssm.exe;
    default_type application/octet-stream;
    gzip on;
    gzip_vary on;
    gzip_comp_level 6;
}

location / {
    if ($nexus_backend != "") {
        proxy_pass $nexus_backend;
    }

    try_files /$host$uri$safe_args =404;

    autoindex on;
    tcp_nopush on;
    sendfile on;
    # limit_rate 80m;
}

error_page 404 /404.html;
location = /404.html {
    return 404 "[Vitrum] File not found in local file system: /$host$request_uri\n";
}

error_log  ${BASE}/nginx/repo_error.log notice;
access_log ${BASE}/nginx/repo_access.log;
COMMON_EOF

    # Assemble main config
    local sorted_entries
    sorted_entries=$(build_proxy_map_entries "$nexus_proxied_url_pairs")
    local domain_blocks
    domain_blocks=$(build_domain_server_blocks "$domains" "$extra_listen")

    declare -x sorted_entries domain_blocks extra_listen
    envsubst '${BASE} ${sorted_entries} ${domain_blocks} ${extra_listen}' > "$conf_dir/default.conf" <<'NGINX_EOF'
# Auto-generated — do not edit manually

server_names_hash_bucket_size 128;

map "$host$request_uri" $nexus_backend {
    default "";
${sorted_entries}
}

# Encode query string separator for Windows-compatible static file lookup
# ? → @3f so that /path?v=1 maps to /path@3fv=1 on disk
map "$is_args$args" $safe_args {
    default "";
    "~^\?(.+)$" "@3f$1";
}
${domain_blocks}
# Default fallback server block (shared SAN cert)
server {
    listen 80 default_server;
    listen 443 ssl default_server;
${extra_listen}
    server_name _;
    ssl_certificate     ${BASE}/certs/server.crt;
    ssl_certificate_key ${BASE}/certs/server.key;
    include /etc/vitrum/nginx/vitrum-common.conf;
}
NGINX_EOF

    local entry_count=$(echo "$sorted_entries" | grep -c '~^' || true)
    log_info "Generated Nginx config with ${entry_count} proxy map entries"

    # Top-level nginx.conf
    cat > "$conf_dir/nginx.conf" <<NGINX_CONF
# Auto-generated — do not edit manually
worker_processes auto;
pid /run/vitrum-nginx.pid;

events {
    worker_connections 1024;
}

http {
    include /etc/vitrum/nginx/default.conf;
}
NGINX_CONF
}
