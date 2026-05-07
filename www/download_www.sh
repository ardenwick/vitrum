#!/bin/bash
set -e

mydir="$(cd "$(dirname "$0")" && pwd)"
source "$mydir/logging.sh"

if ! command -v wget &>/dev/null; then
    log_fatal "wget not found, please install it first"
    exit 1
fi

urldecode() {
  local url_encoded="${1//+/ }"
  printf "%b" "${url_encoded//%/\\x}"
}

# Encode characters that are invalid on Windows/NTFS filesystems
sanitize_path() {
    local p="$1"
    p="${p//@/@40}"
    p="${p//\?/@3f}"
    echo "$p"
}

download_url() {(
    cd www
    local url=$1
    # Strip scheme (http:// or https://)
    local clean_url=${url#*://}
    # Split into domain and decoded path
    local domain=${clean_url%%/*}

    local path
    path=$(urldecode "/${clean_url#*/}")

    # No path component — default to index.html
    if [[ "$domain" == "$path" ]]; then
        path="/index.html"
    fi

    local local_dir
    local_dir=$(sanitize_path "$domain${path%/*}")
    local local_file
    local_file=$(sanitize_path "$domain$path")

    if [ -f "$local_file" ]; then
        log_debug "Already exists: $local_file"
        return 0
    fi

    log_info "Downloading: $url"
    log_debug "  -> $local_file"

    mkdir -p "$local_dir"

    local wget_status=0
    wget -c --no-check-certificate "$url" -O "$local_file" || wget_status=$?

    if [[ $wget_status -eq 0 ]]; then
        log_info "Downloaded: $local_file"
    else
        log_error "Download failed: $url"
    fi
)}

# --- main ---

if [[ $# -eq 0 ]]; then
    echo "Usage:"
    echo "  $0 http://example.com/file1.zip http://example.com/file2.zip"
    echo "  $0 -l list.txt"
    exit 1
fi

if [[ "$1" == "-l" ]]; then
    if [[ -f "$2" ]]; then
        while IFS= read -r url || [[ -n "$url" ]]; do
            [[ -n "$url" && ! "$url" =~ ^# ]] || continue
            download_url "$url"
        done < <(tr -d '\r' < "$2")
    else
        log_error "File not found: $2"
        exit 1
    fi
else
    for url in "$@"; do
        download_url "$url"
    done
fi

log_info "All tasks complete"
