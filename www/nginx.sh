#!/bin/bash
# Nginx configuration generation: proxy map, per-domain server blocks, common config

declare -gx NGINX_VERSION=${NGINX_VERSION:-1.29.5}

declare -gx NGINX_CONF_DIR="/etc/vitrum/nginx"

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
            log_error "$FUNCNAME:${line_num}: too many fields (expected 2): $line"
            ((errors++)); continue
        fi
        if [[ -z "$original_url" ]]; then
            log_error "$FUNCNAME:${line_num}: missing second URL: $line"
            ((errors++)); continue
        fi
        if [[ ! "$nexus_url" =~ ^https?://[a-zA-Z0-9._-]+(:[0-9]+)?(/.*)?$ ]]; then
            log_error "$FUNCNAME:${line_num}: invalid nexus URL: $nexus_url"
            ((errors++)); continue
        fi
        if [[ ! "$original_url" =~ ^https?://[a-zA-Z0-9._-]+(:[0-9]+)?(/.*)?$ ]]; then
            log_error "$FUNCNAME:${line_num}: invalid original URL: $original_url"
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
        log_error "$FUNCNAME: found ${errors} invalid entries. Fix them before continuing."
        return 1
    fi

    echo "$map_entries" | sort -t'|' -k2,2 -k1,1nr | awk -F'|' '{print "    "$3}' | sed '/^[[:space:]]*$/d'
}

# Build per-domain server blocks for domains that have a per-domain cert.
# Inputs: $1 - newline-separated entries (from load_domains_with_scheme_and_port)
#         e.g.: "http://example.com:80\nhttps://example.com:443\n"
# Outputs nginx server block text to stdout.
# Skips domains without certificates in $BASE/certs/domains/
function build_domain_server_blocks()
{
    local domains_with_scheme_and_port="$1"
    local entry_count=0
    local processed_count=0

    # Count for logging
    [[ -n "$domains_with_scheme_and_port" ]] && entry_count=$(echo "$domains_with_scheme_and_port" | grep -c .)

    while IFS= read -r entry; do
        [[ -z "$entry" ]] && continue

        local scheme domain port
        read -r scheme domain port <<<"$(echo "$entry" | tr ':/' '  ')"
        [[ -z "$domain" || -z "$port" ]] && {
            log_warn "build_domain_server_blocks: skipping invalid entry: $entry" # This shouldn't happen
            continue
        }

        # Check for per-domain certificate
        local cert_dir="$BASE/certs/domains/$domain"
        if [[ ! -f "$cert_dir/server.crt" ]]; then
            log_debug "build_domain_server_blocks: no cert found for $domain, skipping"
            continue
        fi

        ((++processed_count))

        local ssl_suffix=" ssl"
        [[ "$scheme" == "https" ]] || ssl_suffix=""

        local listen_directive="listen ${port}${ssl_suffix};"

        # Special handling for CentOS mirrorlist
        if [[ "$domain" == "mirrorlist.centos.org" ]]; then
            cat <<BLOCK

server {
    ${listen_directive}
    server_name ${domain};
    ssl_certificate     ${cert_dir}/server.crt;
    ssl_certificate_key ${cert_dir}/server.key;
    include ${NGINX_CONF_DIR}/vitrum-common.conf;

    # CentOS mirrorlist redirection rules
    location = / {
        default_type text/plain;

        # Parse query parameters
        set \$releasever "";
        set \$basearch "";
        set \$repo "";
        if (\$args ~* "release=([^&]+)") { set \$releasever \$1; }
        if (\$args ~* "arch=([^&]+)") { set \$basearch \$1; }
        if (\$args ~* "repo=([^&]+)") { set \$repo \$1; }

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
    ${listen_directive}
    server_name ${domain};
    ssl_certificate     ${cert_dir}/server.crt;
    ssl_certificate_key ${cert_dir}/server.key;
    include ${NGINX_CONF_DIR}/vitrum-common.conf;
}
BLOCK
        fi
    done <<< "$domains_with_scheme_and_port"

    [[ $entry_count -gt 0 ]] && log_debug "build_domain_server_blocks: processed $processed_count of $entry_count domains"
}


function generate_nginx_config()
{
    local domains_with_scheme_and_port="$1"
    local nexus_proxied_url_pairs="$2"

    log_notify "Generating Nginx configuration"
    mkdir -p "${NGINX_CONF_DIR}" "${BASE}/nginx"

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

    # TODO: make `RESOLVER` same as vitrum-coredns-local listen address
    cat "$wwwdir/templates/nginx/vitrum-common.conf.tpl" | envsubst '${BASE} ${RESOLVER}' > "${NGINX_CONF_DIR}/vitrum-common.conf"

    # Assemble main config
    local sorted_entries
    sorted_entries=$(build_proxy_map_entries "$nexus_proxied_url_pairs")
    local domain_blocks
    domain_blocks=$(build_domain_server_blocks "$domains_with_scheme_and_port")

    declare -x sorted_entries domain_blocks extra_listen
    cat "$wwwdir/templates/nginx/vitrum-default.conf.tpl" \
    | envsubst '
        ${BASE} ${NGINX_CONF_DIR}
        ${sorted_entries} ${domain_blocks} ${extra_listen}
    ' > "${NGINX_CONF_DIR}/vitrum-default.conf"

    local entry_count=$(echo "$sorted_entries" | grep -c '~^' || true)
    log_info "Generated Nginx config with ${entry_count} proxy map entries"

    # Top-level nginx.conf
cat <<"EOF" | envsubst '${NGINX_CONF_DIR}' > "${NGINX_CONF_DIR}/nginx.conf"
# Auto-generated — do not edit manually

worker_processes auto;
pid /run/vitrum-nginx.pid;

events {
    worker_connections 1024;
}

http {
    log_format full_scheme '$remote_addr - $remote_user [$time_local] '
                        '"$request_method $scheme://$host$request_uri" '
                        '$status $body_bytes_sent '
                        '"$http_referer" "$http_user_agent"';
    include ${NGINX_CONF_DIR}/vitrum-default.conf;
}
EOF
}

# Deploy Nginx natively (standalone binary)
# If vitrum-nginx is already running, reload config instead of re-deploying
function install_nginx_native() {
    log_notify "Deploying Nginx (native)"

    local nginx_bin="$BASE/bin/nginx"
    mkdir -p "$BASE/bin"

    # Download nginx binary if not present
    if [[ ! -x "$nginx_bin" ]]; then
        local arch=$(uname -m)
        if [[ ! $arch =~ ^('x86_64'|'aarch64')$ ]]; then
            log_fatal "Unsupported architecture: $(uname -m)"
            return 1
        fi
        local url="https://github.com/jirutka/nginx-binaries/raw/refs/heads/binaries/nginx-${NGINX_VERSION}-${arch}-linux"
        log_info "Downloading Nginx $NGINX_VERSION from $url"
        fetch_url "$url" "$nginx_bin" +x
    fi

    # Check if vitrum-nginx is already running
    if systemctl is-active --quiet vitrum-nginx 2>/dev/null; then
        log_info "Service vitrum-nginx is already running, reloading configuration"
        "$nginx_bin" -c "${NGINX_CONF_DIR}/nginx.conf" -s reload
        log_info "Nginx config reloaded"
        return 0
    fi

    # Ensure runtime directories exist
    # mkdir -p /var/log/nginx /var/cache/nginx

    remove_systemd_service vitrum-nginx false

    install_systemd_service vitrum-nginx "$(unindent "
        [Unit]
        Description=Vitrum Nginx
        After=network.target

        [Service]
        ExecStart=$nginx_bin -c ${NGINX_CONF_DIR}/nginx.conf -g 'daemon off;'
        WorkingDirectory=$BASE/bin/
        Restart=always
        RestartSec=5
        CPUQuota=500%
        MemoryMax=1G

        [Install]
        WantedBy=multi-user.target
    ")"

    log_info "Nginx is running (native)"
}
