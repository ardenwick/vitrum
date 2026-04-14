#!/bin/bash
set -eE

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"

source "$mydir/misc.sh"
setup_stacktrace_trap

nexus_proxied_url_pairs=$(load_nexus_proxied_url_pairs)
domains=$(load_domains)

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
    all_ports+=" $(echo "$nexus_proxied_url_pairs" | awk '{print $1}' \
        | grep -oP '://[^/]+:(\d+)' | grep -oP '\d+$' \
        | sort -un | grep -vE '^(80|443)$')"

    # Check each port, only bind free ones
    local port_args=""
    for port in $all_ports; do
        if ! ss -tlnp | grep -q ":${port} "; then
            port_args+=" -p ${MY_IP}:${port}:${port}"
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
update_etc_hosts $MY_IP "$domains"

source "$mydir/certs.sh"
generate_all_certs "$domains"
log_info "Installing CA to system trust store..."
install_ca "$(cat "$BASE/ca/VitrumCA.pem")"

source "$mydir/nginx.sh"
generate_nginx_config "$domains" "$nexus_proxied_url_pairs"
deploy_nginx_container "$nexus_proxied_url_pairs"

source "$mydir/dns.sh"
PUBLIC_DNS=${PUBLIC_DNS:-true} setup_public_dns

log_notify "Vitrum WWW server setup complete"

source "$mydir/client.sh"
generate_integrate_client_script "$domains"
generate_segregate_client_script

generate_integrate_win_script "$domains"
generate_segregate_win_script

source "$mydir/k8s.sh"
generate_integrate_k8s_script "$domains"
generate_segregate_k8s_script
