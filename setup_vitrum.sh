#!/bin/bash
set -e

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"

source "$mydir/www/misc.sh"

if [ "$(id -u)" -ne 0 ]; then
    log_fatal "Must run as root (needs /etc/hosts, /etc/profile.d/, Docker, CA trust store access)"
    exit 1
fi

log_info "Git wrapper installed"

"$mydir/www/setup_www.sh"

log_notify "Vitrum setup complete"
