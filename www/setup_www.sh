#!/bin/bash
set -eE

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"

source "$mydir/misc.sh"
setup_stacktrace_trap

nexus_proxied_url_pairs=$(load_nexus_proxied_url_pairs)
domains=$(load_domains)

NGINX_VERSION=${NGINX_VERSION:-1.29.5}

# Deploy Nginx natively (standalone binary)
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

    # Ensure runtime directories exist
    # mkdir -p /var/log/nginx /var/cache/nginx

    remove_systemd_service vitrum-nginx false

    install_systemd_service vitrum-nginx "
[Unit]
Description=Vitrum Nginx
After=network.target

[Service]
ExecStart=$nginx_bin -c /etc/vitrum/nginx/nginx.conf -g 'daemon off;'
WorkingDirectory=$BASE/bin/
Restart=always
RestartSec=5
CPUQuota=500%
MemoryMax=1G

[Install]
WantedBy=multi-user.target
"

    log_info "Nginx is running (native)"
}

source "$mydir/dns.sh"
download_coredns_binary "$BASE/bin" & pid_linux=$!
download_coredns_windows_binary "$BASE/bin" & pid_win=$!
download_unzip "$BASE/bin"
download_nssm_binary "$BASE/bin" & pid_nssm=$!

# --- Main ---
update_etc_hosts $MY_IP "$domains"

source "$mydir/certs.sh"
generate_all_certs "$domains"
log_info "Installing CA to system trust store..."
install_ca "$(cat "$BASE/ca/VitrumCA.pem")"

source "$mydir/nginx.sh"
generate_nginx_config "$domains" "$nexus_proxied_url_pairs"
install_nginx_native

log_info "Waiting for CoreDNS and NSSM downloads"
wait $pid_linux $pid_win $pid_nssm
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
