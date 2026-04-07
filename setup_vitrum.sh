#!/bin/bash
set -e

mydir="$(realpath "$(dirname "$BASH_SOURCE")")"
cd "$mydir"

source "$mydir/logging.sh"

if [ "$(id -u)" -ne 0 ]; then
    log_fatal "Must run as root (needs /etc/hosts, /etc/profile.d/, Docker, CA trust store access)"
    exit 1
fi

function setup_git()
{
    log_notify "Configuring git wrapper"
    local profile_file="/etc/profile.d/vitrum-git.sh"
    local repr="export PATH=\"$mydir/bin/:\$PATH\""
    mkdir -p /etc/profile.d/
    if [ -f "$profile_file" ] && grep -qF "$mydir/bin/" "$profile_file"; then
        log_info "Git wrapper already configured in $profile_file"
    else
        echo "$repr" > "$profile_file"
        log_info "Git wrapper installed to $profile_file"
    fi
}

setup_git
./www/setup_www.sh

log_notify "Vitrum setup complete"
