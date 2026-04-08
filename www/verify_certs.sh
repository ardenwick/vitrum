#!/bin/bash
set -eE

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"
cd "$mydir"

source "$mydir/misc.sh"
setup_stacktrace_trap

CA_CERT="${BASE}/ca/VitrumCA.pem"

if [[ ! -f "$CA_CERT" ]]; then
    log_fatal "CA certificate not found at ${CA_CERT}. Run setup_www.sh first."
    exit 1
fi

domains=$(load_domains)

declare -A seen
pass=0
fail=0
skip=0

for domain in $domains; do
    clean_domain="${domain%%:*}"

    if [[ -n "${seen[$clean_domain]+x}" ]]; then continue; fi
    seen[$clean_domain]=1

    cert_file="$BASE/certs/domains/$clean_domain/server.crt"
    if [[ ! -f "$cert_file" ]]; then
        log_warn "SKIP ${clean_domain} — no per-domain cert on disk"
        ((skip++)) || :
        continue
    fi

    if ! openssl verify -CAfile "$CA_CERT" "$cert_file" >/dev/null 2>&1; then
        log_error "FAIL ${clean_domain} — cert NOT issued by VitrumCA"
        ((fail++)) || :
        continue
    fi

    san=$(openssl x509 -in "$cert_file" -noout -ext subjectAltName 2>/dev/null \
        | grep -oP 'DNS:\K[^,\s]+' || true)
    if [[ "$san" != "$clean_domain" ]]; then
        log_error "FAIL ${clean_domain} — SAN mismatch: expected '${clean_domain}', got '${san}'"
        ((fail++)) || :
        continue
    fi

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
