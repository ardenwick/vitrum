#!/bin/bash
set -e

mydir="$(realpath "$(dirname "$BASH_SOURCE")")"
cd "$mydir"

source "$mydir/logging.sh"

if [ "$(id -u)" -ne 0 ]; then
    log_fatal "Must run as root (needs /etc/hosts, /etc/profile.d/, Docker, CA trust store access)"
    exit 1
fi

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

log_info "Configuring git wrapper"
install_git_wrapper "$mydir/bin"
log_info "Git wrapper installed"

./www/setup_www.sh

log_notify "Vitrum setup complete"
