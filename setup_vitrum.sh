#!/bin/bash
set -e

mydir="$(cd "$(dirname "$BASH_SOURCE")" && pwd)"

source "$mydir/www/misc.sh"

if [ "$(id -u)" -ne 0 ]; then
    log_fatal "Must run as root (needs /etc/hosts, /etc/profile.d/, Docker, CA trust store access)"
    exit 1
fi

"$mydir/www/setup_www.sh"

# Install git wrapper on the server itself so `which git` resolves to the wrapper
GIT_WRAPPER_DIR="/usr/local/share/vitrum/bin"
mkdir -p "$GIT_WRAPPER_DIR"
cp "$mydir/bin/git" "$GIT_WRAPPER_DIR/git"
chmod +x "$GIT_WRAPPER_DIR/git"

bashrc="/etc/bash.bashrc"
if [ -f "$bashrc" ]; then
    # $GIT_WRAPPER_DIR expands now; \$PATH stays literal for login-time expansion.
    defs="[[ \":\$PATH:\" =~ \":${GIT_WRAPPER_DIR}:\" ]] || export PATH=\"${GIT_WRAPPER_DIR}:\$PATH\""
    del_vitrum_section "$bashrc" '###'
    add_vitrum_section "$bashrc" '###' "$defs" false false
fi

# /etc/profile.d/vitrum.sh: login shells (bash -lc) source profile.d unconditionally,
# whereas /etc/bash.bashrc is only sourced by /etc/profile when PS1 is set.
profile_d="/etc/profile.d/vitrum.sh"
echo "$defs" > "$profile_d"
chmod 644 "$profile_d"

log_notify "Vitrum setup complete"
