#!/bin/bash
# Common utilities shared by all www/ scripts

declare -x BASE="${BASE:-/data/vitrum}"
declare -x DOMAINS_FILE="domains.txt"
declare -x IFACE MY_IP

declare -x DEFAULT_UPSTREAM_DNS=${DEFAULT_UPSTREAM_DNS:-'10.8.8.8 10.6.6.6'}

read -r IFACE MY_IP <<<"$([[ "$(ip route get 8 | head -1)" =~ 'dev '([^ ]+)' src '([^ ]+) ]]; echo ${BASH_REMATCH[1]} ${BASH_REMATCH[2]})"

wwwdir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"
source "$wwwdir/logging.sh"

function setup_stacktrace_trap()
{
    _stacktrace() {(
        set +x;
        local exit_code=$?
        log_error "Command failed with exit code ${exit_code}"
        log_error "Stack trace (most recent call last):"
        local i
        for (( i=${#FUNCNAME[@]}-1; i>=1; i-- )); do
            log_error "  ${BASH_SOURCE[$i]}:${BASH_LINENO[$i-1]} in ${FUNCNAME[$i]}()"
        done
    )}
    trap '_stacktrace' ERR
}

function unindent()
{
    local text=$1; [ -n "$text" ] || text=$(cat)
    local indent=$(sed -nr '/^ +/{s|^( +)[^ ].*$|\1|p}' <<<"$text" | head -1)
    sed -r "s|^$indent||g; s|^\s+$||g" <<<"$text"
}

# file=$1 comment=${2:-'#'} content=$3 top=${4:-'true'} backup=${5:-'true'}
function add_vitrum_section()
{
    local file=$1 comment=${2:-'#'} content=$3 top=${4:-'true'} backup=${5:-'true'}
    # Backup original file (only if not already backed up by us)
    if [[ "$backup" == true && ! -f "$file.bak" ]]; then
        command cp "$file" "$file.bak"
    fi
    content=$(
        echo "$comment VITRUM SECTION BEGIN"
        echo "$content"
        echo "$comment VITRUM SECTION END"
    )
    if [ "$top" == true ]; then
        echo "$content"
        cat "$file"
    else
        cat "$file"
        echo "$content"
    fi > "$file.tmp.$$"
    command mv -f "$file.tmp.$$" "$file"
}

# file=$1 comment=${2:-'#'}
function del_vitrum_section()
{
    local file=$1 comment=${2:-'#'}
    sed -i "/^$comment VITRUM SECTION BEGIN/,/^$comment VITRUM SECTION END/d" "$file"
}

function has_vitrum_section()
{
    { if [ $# -gt 0 ]; then echo "$*"; else cat; fi } | grep -q ' VITRUM SECTION BEGIN'
}

function coredns_config_cut_plugin_block()
{
    local plugin=$1
    local var_text=$2 var_plugin_block=$3
    local _text="${!var_text}" _plugin_block=''

    [[ "$plugin" =~ ^[a-z][a-z0-9_]+$ ]] || {
        echo "Invalid plugin name: '$plugin'."
        return 1
    }
    # without brace
    _plugin_block=$(sed -nr "/^(\s*$plugin [^{]+)$/p" <<<"$_text")
    if [ -n "$_plugin_block" ]; then
        _text=$(sed -r "/^(\s*$plugin [^{]+)$/c\\
# CONTENT DELETED BY VITRUM: $plugin
" <<<"$_text")
        _plugin_block="$_plugin_block {
}"
    else # braced (allow trailing comment after {)
        _plugin_block=$(sed -nr "/^(\s*$plugin\s[^{]*)\\{.*$/,/^\s*}/p" <<<"$_text")
        if [ -n "$_plugin_block" ]; then
            _text=$(sed -r "/^(\s*$plugin\s[^{]*)\\{.*$/,/^\s*}/c\\
# CONTENT DELETED BY VITRUM: $plugin
" <<<"$_text")
        fi
    fi
    eval "$var_text=\${_text}"
    eval "$var_plugin_block=\${_plugin_block}"
}

# Re-insert a plugin block into a corefile that was previously cut.
# If the placeholder marker exists, replaces it. Otherwise appends
# before the last closing brace of the server block.
# If plugin_block is empty, just removes the placeholder.
function coredns_config_paste_plugin_block()
{
    local var_corefile=$1 plugin_block=$2
    local _corefile=${!var_corefile}
    local _placeholder="# CONTENT DELETED BY VITRUM:"

    if grep -q "$_placeholder" <<<"$_corefile"; then
        # Replace the placeholder line with the block (or remove it)
        local _line
        _line=$(grep "$_placeholder" <<<"$_corefile")
        if [[ -n "$plugin_block" ]]; then
            _corefile="${_corefile/"$_line"/$plugin_block}"
        else
            _corefile=$(grep -v "$_placeholder" <<<"$_corefile")
        fi
    elif [[ -n "$plugin_block" ]]; then
        # No placeholder — append before the last closing brace
        _corefile=$(awk -v block="$plugin_block" '
            /^\}/ && !done { print block; done=1 }
            { print }
        ' <<<"$_corefile")
    fi
    eval "$var_corefile=\${_corefile}"
}

function coredns_config_plugin_block_insert_option()
{
    local var_block=$1
    local option=$2 arguments=$3
    local _block=${!var_block}
    local head=$(echo "$_block" | head -1)
    local body=$(echo "$_block" | tail -n+2)
    local indent=$(echo "$head" | grep -Po '^ +')

    # normalize spaces and comments for comparison
    option_with_params=$(echo "$option $arguments" | grep -P "^\s*$option\b" | sed -r 's|#.*$||; s|^ +||; s| +$||; s| +| |;')
    existing_option_with_params=$(echo "$body" | grep -P "^\s*$option\b" | sed -r 's|#.*$||; s|^ +||; s| +$||; s| +| |;')

    if [ -n "$existing_option_with_params" ]; then
        if [ "$option_with_params" != "$existing_option_with_params" ]; then
            echo "Option '$option' already exists and differs in arguments to insert."
            return 1
        else # same
            return 0
        fi
    fi
    _block="$head"$'\n'"$indent    $option $arguments # ADDED BY VITRUM"$'\n'"$body"
    eval "$var_block=\${_block}"
}

# Rewrite a URL through nexus-proxied-urls.txt prefix substitution.
# E.g. https://github.com/foo/bar → http://mirrors.sangfor.org/nexus/repository/github/foo/bar
# Returns the original URL unchanged if no mapping matches (or if mapping file is unavailable).
function rewrite_url()
{
    local url="$1"
    if ! declare -p wwwdir &>/dev/null; then
        echo "$url"
        return
    fi
    local pairs
    pairs=$(load_nexus_proxied_url_pairs 2>/dev/null) || { echo "$url"; return; }
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        local original=$(echo "$line" | awk '{print $1}')
        if [[ "$url" == "$original"* ]]; then
            local nexus=$(echo "$line" | awk '{print $2}')
            echo "${nexus}${url#${original}}"
            return
        fi
    done <<< "$pairs"
    echo "$url"
}

function fetch_url()
{
    local url=$1 dest=$2 chmod=$3
    url=$(rewrite_url "$url")
    if command -v wget &>/dev/null; then
        wget -q -O "$dest" "$url"
    else
        curl -sSfL -o "$dest" "$url"
    fi
    [ -z "$chmod" ] || chmod $chmod "$dest"
}

function load_nexus_proxied_url_pairs()
{
    # remove commented lines
    awk '! /^ *#/' "$wwwdir/nexus-proxied-urls.txt"
}

function docker_bridge_ip()
{(
    set -o pipefail
    ip -4 addr show docker0 | awk -v FS='[ /]+' '/ inet /{print $3}'
)}

function load_domains_with_scheme_and_port()
{(
    set -eo pipefail
    local result
    result=$(
        {
            grep -v '^[[:space:]]*#' "$wwwdir/$DOMAINS_FILE"
            load_nexus_proxied_url_pairs | awk '{print $1}'
        } \
        | grep -v '^[[:space:]]*$' \
        | sed -re '
                s|^https://([^/:?]+):([0-9]+)(/.*)?$|https://\1:\2|;  # Normalize https://host:port (remove path)
                s|^http://([^/:?]+):([0-9]+)(/.*)?$|http://\1:\2|;    # Normalize http://host:port (remove path)
                s|^https://([^/:?]+)(/.*)?$|https://\1:443|;          # Add default port 443 for https without port
                s|^http://([^/:?]+)(/.*)?$|http://\1:80|;             # Add default port 80 for http without port
                s|^([^/:]+):443$|https://\1:443|;                     # Convert host:443 to https://host:443
                s|^([^/:]+):([0-9]+)$|http://\1:\2|;                  # Convert host:port to http://host:port
                s|^([^/:]+)$|http://\1:80|;                           # Convert bare host to http://host:80
        ' \
        | sort -u
    )

    # Validate: each line must match scheme://domain:port
    local invalid=$(echo "$result" | grep -vE '^https?://[^/:?]+:[0-9]+$' || :)
    if [[ -n "$invalid" ]]; then
        log_error "$FUNCNAME: found entries not in scheme://domain:port format:"
        echo "$invalid" | sed 's|^|    |g'
        return 1
    fi
    echo "$result"
)}

function load_domains()
{
    load_domains_with_scheme_and_port | sed -re 's|^https?://([^/:?]+).*$|\1|' | sort -u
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
    ETC_HOSTS=${ETC_HOSTS:-"/etc/hosts"}
    del_vitrum_section "$ETC_HOSTS" '###'
    add_vitrum_section "$ETC_HOSTS" '###' "$(generate_ip_host_pairs "$ip" "$domains")" false false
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
    if [ -f "$bashrc" ]; then
        del_vitrum_section "$bashrc" '###'
        add_vitrum_section "$bashrc" '###' "$profile_line" false false
    fi
}

# --- Helper: create and start a systemd service ---
function install_systemd_service()
{
    local name="$1"
    local content="$2"

    echo "$content" > "/etc/systemd/system/${name}.service"
    (
        set -x
        systemctl daemon-reload
        systemctl enable "$name"
        systemctl start "$name"
    )
}

# --- Helper: stop and remove a systemd service ---
function remove_systemd_service()
{
    local name=$1 reload=${2:-'true'}

    if [ -f "/etc/systemd/system/${name}.service" ]; then
        (
            set -x
            systemctl stop "$name" 2>/dev/null || true
            systemctl disable "$name" 2>/dev/null || true
            rm -f "/etc/systemd/system/${name}.service"
        )
        if [ $reload == true ]; then
            systemctl daemon-reload
        fi
    fi
}

declare -gx repr_logging=$(tail -n +2 "$wwwdir/logging.sh")
declare -gx repr_misc=$(declare -f setup_stacktrace_trap unindent docker_bridge_ip rewrite_url fetch_url add_vitrum_section del_vitrum_section has_vitrum_section coredns_config_cut_plugin_block coredns_config_paste_plugin_block coredns_config_plugin_block_insert_option generate_ip_host_pairs update_etc_hosts install_git_wrapper install_systemd_service remove_systemd_service)
