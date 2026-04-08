#!/bin/bash
set -eE

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"

source "$mydir/misc.sh"
setup_stacktrace_trap

nexus_proxied_url_pairs=$(cat "$mydir/nexus-proxied-urls.txt")
domains=$(load_domains)

# Update /etc/hosts with DNS entries for ALL proxied domains
function update_etc_hosts() {
    local domains="$1"
    local tmp_file="/tmp/hosts.$$"
    local start_marker="### SELF_MIRRORED_DOMAINS BEGIN"
    local end_marker="### SELF_MIRRORED_DOMAINS END"

    cp "/etc/hosts" "$tmp_file"
    sed -i "/$start_marker/,/$end_marker/d" "$tmp_file"

    echo "$start_marker" >> "$tmp_file"
    generate_ip_host_pairs "$domains" >> "$tmp_file"
    echo "$end_marker" >> "$tmp_file"

    command mv "$tmp_file" /etc/hosts
    log_info "Updated /etc/hosts with $(echo $domains | wc -w) domain entries"
}

# Deploy Nginx Docker container
function deploy_nginx_container() {
    local nexus_proxied_url_pairs="$1"
    log_notify "Deploying Nginx Docker container"
    (
        set -x;
        docker stop internal-nginx-www 2>/dev/null || true
    )

    # Collect all desired ports: 80, 443, plus non-standard ports from nexus URLs
    local all_ports="80 443"
    all_ports+=" $(echo "$nexus_proxied_url_pairs" | awk '{print $2}' \
        | grep -oP '://[^/]+:(\d+)' | grep -oP '\d+$' \
        | sort -un | grep -vE '^(80|443)$')"

    # Check each port, only bind free ones
    local port_args=""
    for port in $all_ports; do
        if ! ss -tlnp | grep -q ":${port} "; then
            port_args+=" -p ${port}:${port}"
        else
            log_warn "Port ${port} already in use, skipping"
        fi
    done

    if [[ -z "$port_args" ]]; then
        log_error "No ports available — cannot start Nginx container"
        return 1
    fi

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
}


# --- Main ---
update_etc_hosts "$domains"

source "$mydir/certs.sh"
generate_all_certs "$domains"
log_info "Installing CA to system trust store..."
install_ca "$(cat "$BASE/ca/VitrumCA.pem")"

source "$mydir/nginx.sh"
generate_nginx_config "$domains" "$nexus_proxied_url_pairs"

source "$mydir/client.sh"
generate_client_script "$domains"

source "$mydir/k8s.sh"
generate_k8s_script "$domains"

deploy_nginx_container "$nexus_proxied_url_pairs"

log_notify "Vitrum WWW server setup complete"
