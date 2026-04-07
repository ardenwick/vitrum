#!/bin/bash
set -eE

BASE="${BASE:-/data/www}"
CA_CERT="${BASE}/ca/VitrumCA.pem"

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"
cd "$mydir"

source "$mydir/../logging.sh"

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

if [[ ! -f "$CA_CERT" ]]; then
    log_fatal "CA certificate not found at ${CA_CERT}. Run setup_www.sh first."
    exit 1
fi

nexus_proxied_url_pairs=$(cat ../nexus-proxied-urls.txt)

# Build combined unique domain list (same logic as setup_www.sh)
DOMAINS_FILE="domains.txt"
domains=$({ cat $DOMAINS_FILE; echo "$nexus_proxied_url_pairs" | awk '{print $2}' | sed -re 's|https?://([^/]+).*$|\1|g'; } | sort | uniq)

declare -A seen
pass=0
fail=0
skip=0

for domain in $domains; do
    clean_domain="${domain%%:*}"

    # Dedup
    if [[ -n "${seen[$clean_domain]+x}" ]]; then continue; fi
    seen[$clean_domain]=1

    # Check per-domain cert exists on disk
    cert_file="$BASE/certs/domains/$clean_domain/server.crt"
    if [[ ! -f "$cert_file" ]]; then
        log_warn "SKIP ${clean_domain} — no per-domain cert on disk"
        ((skip++)) || :
        continue
    fi

    # Verify cert is issued by VitrumCA
    if ! openssl verify -CAfile "$CA_CERT" "$cert_file" >/dev/null 2>&1; then
        log_error "FAIL ${clean_domain} — cert NOT issued by VitrumCA"
        ((fail++)) || :
        continue
    fi

    # Verify cert SAN matches exactly this domain (no wildcards, no extra SANs)
    san=$(openssl x509 -in "$cert_file" -noout -ext subjectAltName 2>/dev/null \
        | grep -oP 'DNS:\K[^,\s]+' || true)

    if [[ "$san" != "$clean_domain" ]]; then
        log_error "FAIL ${clean_domain} — SAN mismatch: expected '${clean_domain}', got '${san}'"
        ((fail++)) || :
        continue
    fi

    # Verify keyUsage includes digitalSignature
    key_usage=$(openssl x509 -in "$cert_file" -noout -ext keyUsage 2>/dev/null || true)
    if ! echo "$key_usage" | grep -q "Digital Signature"; then
        log_error "FAIL ${clean_domain} — missing digitalSignature in keyUsage"
        ((fail++)) || :
        continue
    fi

    log_info "PASS ${clean_domain}"
    ((pass++)) || :
done

log_notify "Verification complete: ${pass} passed, ${fail} failed, ${skip} skipped"

if [[ "$fail" -gt 0 ]]; then
    exit 1
fi
