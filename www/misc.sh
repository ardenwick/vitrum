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

function unindent()
{
    local text=$1; [ -n "$text" ] || text=$(cat)
    local indent=$(sed -nr '/^ +/{s|^( +)[^ ].*$|\1|p}' <<<"$text" | head -1)
    sed -r "s|^$indent||g" <<<"$text"
}

function load_nexus_proxied_url_pairs()
{
    # remove commented lines
    awk '! /^ *#/' "$wwwdir/nexus-proxied-urls.txt"
}

function load_domains()
{
    {
        cat "$wwwdir/$DOMAINS_FILE"
        load_nexus_proxied_url_pairs | awk '{print $1}' | sed -re 's|https?://([^/]+).*$|\1|g'
    } | sort -u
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
function update_etc_hosts()
{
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

# Configure dnsmasq (as Docker container) + Docker daemon.json so containers
# resolve Vitrum domains. dnsmasq reads /etc/hosts (already populated by
# update_etc_hosts) and /etc/resolv.conf, so no extra hosts file is needed.
function setup_docker_dns()
{
    if [[ "$DOCKER_DNS" != true ]]; then
        return
    fi

    if ! command -v docker &>/dev/null || [ ! -S /var/run/docker.sock ]; then
        log_warn "DOCKER_DNS=true but Docker not found, skipping"
        return
    fi

    log_info "Configuring DNS for Docker containers"

    local docker_ip
    docker_ip=$(ip -4 addr show docker0 2>/dev/null | grep -oP '(?<=inet )\S+' | cut -d/ -f1)
    if [[ -z "$docker_ip" ]]; then
        log_warn "docker0 bridge not found, skipping Docker DNS setup"
        return
    fi

    # Generate dnsmasq config
    local conf_dir="/etc/vitrum/dnsmasq"
    mkdir -p "$conf_dir"
    unindent "
        # Vitrum DNS for Docker containers
        log-queries
        listen-address=$docker_ip
        bind-interfaces
    " > "$conf_dir/dnsmasq.conf"

    # Run dnsmasq as a Docker container with host /etc/hosts and /etc/resolv.conf
    (
        set -x;
        docker rm -f vitrum-dnsmasq 2>/dev/null || true
        docker run --detach --name vitrum-dnsmasq --restart always \
            --network=host \
            -v /etc/hosts:/etc/hosts:ro \
            -v /etc/resolv.conf:/etc/resolv.conf:ro \
            -v "$conf_dir/dnsmasq.conf:/etc/dnsmasq.conf:ro" \
            strm/dnsmasq --no-daemon --log-facility=-
    )

    # Merge 'dns' key into Docker daemon.json

    # Skip if dockerd was started with --dns (conflicts with daemon.json dns key)
    if tr '\0' ' ' < /proc/$(pgrep -xo dockerd)/cmdline 2>/dev/null | grep -q -- '--dns'; then
        log_warn "dockerd started with --dns flag, cannot set dns in daemon.json — please configure manually"
        return
    fi

    local daemon_json="/etc/docker/daemon.json"
    if [ -f "$daemon_json" ] && command -v jq &>/dev/null; then
        jq --arg ip "$docker_ip" '.dns = [$ip] + ([.dns // [] | .[] | select(. != $ip)])' \
            "$daemon_json" > "$daemon_json.tmp" && mv "$daemon_json.tmp" "$daemon_json"
    elif [ -f "$daemon_json" ]; then
        log_warn "jq not found, cannot merge daemon.json — add {\"dns\": [\"$docker_ip\"]} manually"
        return
    else
        mkdir -p /etc/docker
        echo "{\"dns\": [\"$docker_ip\"]}" > "$daemon_json"
    fi

    (
        set -x;
        systemctl restart docker
    )
    log_info "Docker DNS configured via dnsmasq at $docker_ip"
}

# Undo setup_docker_dns: remove dnsmasq container and Docker daemon.json dns entry.
function teardown_docker_dns()
{
    if ! docker inspect vitrum-dnsmasq &>/dev/null 2>&1; then
        return
    fi

    log_info "Removing Docker DNS configuration"

    docker rm -f vitrum-dnsmasq 2>/dev/null || true
    rm -rf "$BASE/dnsmasq"

    local daemon_json="/etc/docker/daemon.json"
    if [ -f "$daemon_json" ] && command -v jq &>/dev/null; then
        local docker_ip
        docker_ip=$(ip -4 addr show docker0 2>/dev/null | grep -oP '(?<=inet )\S+' | cut -d/ -f1)
        if [[ -n "$docker_ip" ]]; then
            jq --arg ip "$docker_ip" '
                if .dns then .dns |= map(select(. != $ip)) |
                if .dns == [] then del(.dns) else . end
                else . end
            ' "$daemon_json" > "$daemon_json.tmp" && mv "$daemon_json.tmp" "$daemon_json"
            (
                set -x
                systemctl restart docker
            )
        fi
    fi
}

declare -gx repr_logging=$(tail -n +2 "$wwwdir/logging.sh")
declare -gx repr_misc=$(declare -f setup_stacktrace_trap unindent generate_ip_host_pairs update_etc_hosts install_git_wrapper setup_docker_dns teardown_docker_dns)
