#!/bin/bash
set -eE

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"

source "$mydir/misc.sh"
setup_stacktrace_trap

nexus_proxied_url_pairs=$(load_nexus_proxied_url_pairs)
domains=$(load_domains)
domains_with_scheme_and_port=$(load_domains_with_scheme_and_port)

# --- Main ---

source "$mydir/dns.sh"
download_coredns_binary "$BASE/bin" & pid_linux=$!
download_coredns_windows_binary "$BASE/bin" & pid_win=$!
download_unzip "$BASE/bin"
download_nssm_binary "$BASE/bin" & pid_nssm=$!

update_etc_hosts $MY_IP "$domains"

source "$mydir/certs.sh"
generate_all_certs "$domains"
log_info "Installing CA to system trust store..."
install_ca "$(cat "$BASE/ca/VitrumCA.pem")"

source "$mydir/nginx.sh"
generate_nginx_config "$domains_with_scheme_and_port" "$nexus_proxied_url_pairs"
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
