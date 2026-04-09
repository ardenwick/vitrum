#!/bin/bash
# Common utilities shared by all www/ scripts

declare -x BASE="${BASE:-/data/vitrum}"
declare -x DOMAINS_FILE="domains.txt"
declare -x MY_IP=$(ip route get 8 | grep -Po '(?<=src )[^ ]+')

wwwdir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"
source "$wwwdir/logging.sh"

function setup_stacktrace_trap()
{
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
}

function load_domains()
{
    local nexus_file="$wwwdir/nexus-proxied-urls.txt"
    { cat "$wwwdir/$DOMAINS_FILE"; awk '{print $2}' "$nexus_file" | sed -re 's|https?://([^/]+).*$|\1|g'; } | sort -u
}

function generate_ip_host_pairs()
{
    local ip=$1 domains=$2
    for domain in $domains; do
        [[ -z "$domain" || "$domain" =~ ^# ]] && continue
        echo "$ip ${domain%%:*}"
    done
}

# Update /etc/hosts with DNS entries for ALL proxied domains
function update_etc_hosts() {
    local ip=$1 domains=$2
    local tmp_file="/tmp/hosts.$$"
    local start_marker="### VITRUM_MIRRORED_DOMAINS BEGIN"
    local end_marker="### VITRUM_MIRRORED_DOMAINS END"

    ETC_HOSTS=${ETC_HOSTS:-"/etc/hosts"}

    cp "$ETC_HOSTS" "$tmp_file"
    sed -i "/$start_marker/,/$end_marker/d" "$tmp_file"

    echo "$start_marker" >> "$tmp_file"
    generate_ip_host_pairs "$ip" "$domains" >> "$tmp_file"
    echo "$end_marker" >> "$tmp_file"

    command mv "$tmp_file" "$ETC_HOSTS"
    log_info "Updated $ETC_HOSTS with $(echo $domains | wc -w) domain entries"
}

# Install a git wrapper into PATH for all shell types.
# Usage: install_git_wrapper <bin_dir> [wrapper_content]
#   bin_dir         — directory containing the git wrapper (must already exist or be created)
#   wrapper_content — if provided, written to <bin_dir>/git; otherwise the file must already exist
function install_git_wrapper()
{
    local bin_dir="$1"
    local wrapper_content="${2:-}"

    if [[ -n "$wrapper_content" ]]; then
        mkdir -p "$bin_dir"
        echo "$wrapper_content" > "$bin_dir/git"
        chmod +x "$bin_dir/git"
    fi

    local profile_line="export PATH=\"${bin_dir}:\$PATH\""

    # Login shells: /etc/profile sources /etc/profile.d/*.sh
    mkdir -p /etc/profile.d/
    if ! grep -qsF "$bin_dir" /etc/profile.d/vitrum-git.sh; then
        echo "$profile_line" > /etc/profile.d/vitrum-git.sh
    fi

    # Non-login interactive shells: /etc/bash.bashrc (Debian) or /etc/bashrc (RHEL)
    local bashrc="/etc/bash.bashrc"
    [ -f "$bashrc" ] || bashrc="/etc/bashrc"
    if [ -f "$bashrc" ] && ! grep -qF "$bin_dir" "$bashrc"; then
        echo "$profile_line" >> "$bashrc"
    fi
}

declare -gx repr_logging=$(tail -n +2 "$wwwdir/logging.sh")
declare -gx repr_misc=$(declare -f setup_stacktrace_trap generate_ip_host_pairs update_etc_hosts install_git_wrapper)
