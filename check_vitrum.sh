#!/bin/bash
set -eE

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"
cd "$mydir"

source "$mydir/www/misc.sh"
setup_stacktrace_trap

pass=0
fail=0

check() {
    local desc="$1"; shift
    if eval "$@" >/dev/null 2>&1; then
        log_info "PASS $desc"
        ((pass++)) || :
    else
        log_error "FAIL $desc"
        ((fail++)) || :
    fi
}

# --- CA certificate ---
log_notify "Checking CA certificate"
check "CA key exists" test -f "$BASE/ca/VitrumCA.key"
check "CA cert exists" test -f "$BASE/ca/VitrumCA.pem"
check "CA cert is valid" openssl x509 -in "$BASE/ca/VitrumCA.pem" -noout -checkend 0
check "CA in system trust store" test -f /usr/local/share/ca-certificates/VitrumCA.crt

# --- Git wrapper ---
log_notify "Checking git wrapper"
check "bin/git exists" test -x "$mydir/bin/git"

# Verify git wrapper is in PATH via bashrc
check "/etc/bash.bashrc has VITRUM git wrapper section" grep -q " VITRUM SECTION BEGIN" /etc/bash.bashrc

# Verify the wrapper actually intercepts 'git'
git_path=$(bash -lc 'which git' 2>/dev/null || true)
check "git wrapper is first in PATH" test "$git_path" != "/usr/bin/git"

# Verify the wrapper rewrites github.com
git_config=$(bash -lc 'git config --show-origin --get-regexp "url.*insteadof"' 2>/dev/null || true)
check "git wrapper rewrites github.com" 'echo "$git_config" | grep -q "github.com"'

# --- /etc/hosts ---
log_notify "Checking /etc/hosts"
check "/etc/hosts has VITRUM SECTION BEGIN block" grep -q "VITRUM SECTION BEGIN" /etc/hosts

# Spot-check a few key domains
for domain in github.com registry.npmjs.org pypi.org; do
    check "/etc/hosts maps $domain" grep -qw "$domain" /etc/hosts
done

# --- Services (systemd) ---
log_notify "Checking systemd services"
check "vitrum-nginx.service is active" 'systemctl is-active vitrum-nginx.service'
check "vitrum-coredns-public.service is active" 'systemctl is-active vitrum-coredns-public.service'

# --- Nginx config files ---
log_notify "Checking Nginx config"
check "Nginx config exists" test -f /etc/vitrum/nginx/vitrum-default.conf
check "Nginx common config exists" test -f /etc/vitrum/nginx/vitrum-common.conf

# --- Per-domain certs ---
log_notify "Checking per-domain certificates"
cert_count=$(ls -1d "$BASE/certs/domains"/*/ 2>/dev/null | wc -l)
check "Per-domain certs generated (${cert_count} found)" test "$cert_count" -gt 0

# Spot-check a cert
for domain in github.com registry.npmjs.org; do
    check "Per-domain cert exists: $domain" test -f "$BASE/certs/domains/$domain/server.crt"
done

check "Shared SAN fallback cert exists" test -f "$BASE/certs/server.crt"

# --- Docker registry certs ---
log_notify "Checking Docker registry certificates"
docker_cert_count=$(find /etc/docker/certs.d -mindepth 2 -maxdepth 2 -name 'added_by_vitrum' 2>/dev/null | wc -l)
check "Docker registry certs installed (${docker_cert_count} found)" test "$docker_cert_count" -gt 0
for registry in ghcr.io registry-1.docker.io quay.io; do
    check "Docker cert exists: $registry" test -f "/etc/docker/certs.d/$registry/ca.crt"
    check "Docker cert marker exists: $registry" test -f "/etc/docker/certs.d/$registry/added_by_vitrum"
done

# --- HTTP/HTTPS connectivity ---
log_notify "Checking connectivity"
check "HTTP port 80 responds" 'curl -so /dev/null -w "%{http_code}" http://localhost/ | grep -qE "^[2-4]"'
check "/integrate endpoint serves script" 'curl -sf http://localhost/integrate | grep -q "#!/bin/bash"'

# Test TLS with SNI for a known domain
for domain in github.com registry.npmjs.org; do
    check "TLS handshake succeeds: $domain" \
        openssl s_client -connect "${domain}:443" -servername "$domain" \
            -CAfile "$BASE/ca/VitrumCA.pem" -verify_return_error -brief </dev/null
done

# --- Summary ---
log_notify "Check complete: ${pass} passed, ${fail} failed"

if [[ "$fail" -gt 0 ]]; then
    exit 1
fi
