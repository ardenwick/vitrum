#!/bin/bash
set -eE

BASE="${BASE:-/data/www}"

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"
cd "$mydir"

source "$mydir/logging.sh"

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

# Verify git wrapper is in PATH (either via profile.d or bashrc)
check "/etc/profile.d/vitrum-git.sh exists" test -f /etc/profile.d/vitrum-git.sh

# Verify the wrapper actually intercepts 'git'
git_path=$(bash -lc 'which git' 2>/dev/null || true)
check "git wrapper is first in PATH" test "$git_path" != "/usr/bin/git"

# Verify the wrapper rewrites github.com
git_config=$(bash -lc 'git config --show-origin --get-regexp "url.*insteadof"' 2>/dev/null || true)
check "git wrapper rewrites github.com" 'echo "$git_config" | grep -q "github.com"'

# --- /etc/hosts ---
log_notify "Checking /etc/hosts"
check "/etc/hosts has SELF_MIRRORED_DOMAINS block" grep -q "SELF_MIRRORED_DOMAINS BEGIN" /etc/hosts

# Spot-check a few key domains
for domain in github.com registry.npmjs.org pypi.org; do
    check "/etc/hosts maps $domain" grep -qw "$domain" /etc/hosts
done

# --- Nginx container ---
log_notify "Checking Nginx"
check "Docker container running" 'docker inspect -f "{{.State.Running}}" internal-nginx-www | grep -q true'
check "Nginx config exists" test -f "$BASE/nginx_conf/default.conf"
check "Nginx common config exists" test -f "$BASE/nginx_conf/vitrum-common.conf"

# --- Per-domain certs ---
log_notify "Checking per-domain certificates"
cert_count=$(ls -1d "$BASE/certs/domains"/*/ 2>/dev/null | wc -l)
check "Per-domain certs generated (${cert_count} found)" test "$cert_count" -gt 0

# Spot-check a cert
for domain in github.com registry.npmjs.org; do
    check "Per-domain cert exists: $domain" test -f "$BASE/certs/domains/$domain/server.crt"
done

check "Shared SAN fallback cert exists" test -f "$BASE/certs/server.crt"

# --- HTTP/HTTPS connectivity ---
log_notify "Checking connectivity"
check "HTTP port 80 responds" 'curl -so /dev/null -w "%{http_code}" http://localhost/ | grep -qE "^[2-4]"'
check "/setup endpoint serves script" 'curl -sf http://localhost/setup | grep -q "#!/bin/bash"'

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
