#!/bin/bash
set -eE

BASE="${BASE:-/data/www}"
CA_CERT="${BASE}/certs/VitrumCA.pem"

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

declare -A seen
pass=0
fail=0
skip=0

while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" =~ ^[[:space:]]*$ || "$line" =~ ^# ]] && continue

    original_url=$(echo "$line" | awk '{print $2}')
    [[ -z "$original_url" ]] && continue

    # Extract host and port from the original URL
    host=$(echo "$original_url" | sed -re 's|https?://([^/:]+).*|\1|')
    port=$(echo "$original_url" | grep -oP '://[^/]+:\K\d+' || true)

    # Skip plain HTTP URLs — no TLS cert to verify
    if [[ "$original_url" == http://* ]]; then
        port=${port:-80}
        log_debug "SKIP ${host}:${port} (plain HTTP, no TLS)"
        ((skip++)) || :
        continue
    fi

    port=${port:-443}

    # Dedup by host:port — same endpoint, same cert
    key="${host}:${port}"
    if [[ -n "${seen[$key]+x}" ]]; then continue; fi
    seen[$key]=1

    # Fetch the server certificate and verify against VitrumCA
    if verify_output=$(openssl s_client -connect "${host}:${port}" -CAfile "$CA_CERT" \
            -verify_return_error -brief </dev/null 2>&1); then
        log_info "PASS ${host}:${port}"
        ((pass++)) || :
    else
        # Distinguish connection failures from verification failures
        if echo "$verify_output" | grep -qi "verify error\|certificate verify failed"; then
            log_error "FAIL ${host}:${port} — cert NOT issued by VitrumCA"
            log_error "  $(echo "$verify_output" | grep -i 'verify error')"
        else
            log_warn "SKIP ${host}:${port} — connection failed"
            log_warn "  $(echo "$verify_output" | tail -1)"
            ((skip++)) || :
            continue
        fi
        ((fail++)) || :
    fi
done <<< "$nexus_proxied_url_pairs"

log_notify "Verification complete: ${pass} passed, ${fail} failed, ${skip} skipped"

if [[ "$fail" -gt 0 ]]; then
    exit 1
fi
