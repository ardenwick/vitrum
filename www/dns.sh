
# --- Download CoreDNS binary (server-side only) ---
COREDNS_VERSION=${COREDNS_VERSION:-1.14.2}

function download_coredns_binary()
{
    local dest_dir="$1"

    mkdir -p "$dest_dir"
    local binary="$dest_dir/coredns"

    # Skip if already correct version
    if [[ -x "$binary" ]] && "$binary" -version 2>/dev/null | grep -qF "CoreDNS-$COREDNS_VERSION"; then
        log_info "CoreDNS $COREDNS_VERSION already downloaded at $binary"
        return 0
    fi

    # Detect architecture
    local arch
    case "$(uname -m)" in
        x86_64)  arch=amd64 ;;
        aarch64) arch=arm64 ;;
        *)       log_fatal "Unsupported architecture: $(uname -m)"; return 1 ;;
    esac

    local url="https://github.com/coredns/coredns/releases/download/v${COREDNS_VERSION}/coredns_${COREDNS_VERSION}_linux_${arch}.tgz"
    local tmpdir
    tmpdir=$(mktemp -d)

    log_info "Downloading CoreDNS $COREDNS_VERSION from $url"

    fetch_url "$url" "$tmpdir/coredns.tgz"
    tar xzf "$tmpdir/coredns.tgz" -C "$tmpdir"
    mv "$tmpdir/coredns" "$binary"
    chmod +x "$binary"

    rm -rf "$tmpdir"

    log_info "CoreDNS $COREDNS_VERSION installed at $binary"
}

# Download Windows CoreDNS binary (server-side only, pre-extracted as .exe)
function download_coredns_windows_binary()
{
    local dest_dir="$1"
    local binary="$dest_dir/coredns.exe"

    # Skip if already downloaded (verify via sha256)
    local expected_sha256
    expected_sha256=$(fetch_url "https://github.com/coredns/coredns/releases/download/v${COREDNS_VERSION}/coredns_${COREDNS_VERSION}_windows_amd64.tgz.sha256" /dev/stdout | awk '{print $1}')
    if [[ -f "$binary" ]] && echo "$expected_sha256 *$dest_dir/coredns_${COREDNS_VERSION}_windows_amd64.tgz" | sha256sum -c --quiet; then
        log_info "CoreDNS $COREDNS_VERSION (Windows) already downloaded at $binary"
        return 0
    fi

    local url="https://github.com/coredns/coredns/releases/download/v${COREDNS_VERSION}/coredns_${COREDNS_VERSION}_windows_amd64.tgz"
    local tmpdir
    tmpdir=$(mktemp -d)

    log_info "Downloading CoreDNS $COREDNS_VERSION (Windows) from $url"

    fetch_url "$url" "$tmpdir/coredns.tgz"

    # Verify sha256
    if [[ -n "$expected_sha256" ]]; then
        echo "$expected_sha256 *$tmpdir/coredns.tgz" | sha256sum -c --quiet || {
            log_error "SHA256 mismatch for Windows CoreDNS binary"
            rm -rf "$tmpdir"
            return 1
        }
    fi

    # Save a copy of the tgz for future skip-checks
    cp "$tmpdir/coredns.tgz" "$dest_dir/coredns_${COREDNS_VERSION}_windows_amd64.tgz"

    tar xzf "$tmpdir/coredns.tgz" -C "$tmpdir"
    mv "$tmpdir/coredns.exe" "$binary"
    chmod +x "$binary"

    rm -rf "$tmpdir"

    log_info "CoreDNS $COREDNS_VERSION (Windows) installed at $binary"
}

# Download NSSM binary (server-side only, pre-extracted as nssm.exe)
# Uses python zipfile module (available since Python 2.6) to avoid any native unzip dependency.
function download_nssm_binary()
{
    local dest_dir="$1"
    local binary="$dest_dir/nssm.exe"

    if [[ -f "$binary" ]]; then
        log_info "NSSM already downloaded at $binary"
        return 0
    fi

    local python_bin
    python_bin=$(command -v python3 || command -v python2 || command -v python) || {
        log_fatal "No python interpreter found; cannot extract NSSM zip"
        return 1
    }

    local url="https://github.com/imvickykumar999/Non-Sucking-Service-Manager/releases/download/nssm-2.24/nssm-2.24.zip"
    local tmpdir
    tmpdir=$(mktemp -d)

    log_info "Downloading NSSM from $url"

    fetch_url "$url" "$tmpdir/nssm.zip"
    "$python_bin" - "$tmpdir/nssm.zip" "nssm-2.24/win32/nssm.exe" "$tmpdir/nssm.exe" <<'EOF'
import sys, zipfile, os
zip_path, member, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
with zipfile.ZipFile(zip_path) as z:
    data = z.read(member)
with open(out_path, 'wb') as f:
    f.write(data)
EOF
    mv "$tmpdir/nssm.exe" "$binary"
    chmod +x "$binary"

    rm -rf "$tmpdir"

    log_info "NSSM installed at $binary"
}

# --- Server-side: public CoreDNS on $MY_IP:53 ---
# Resolves only domains in /etc/hosts, returns SERVFAIL for unknown.
# Called from setup_www.sh with PUBLIC_DNS=true.
function setup_public_dns()
{
    if [[ "$PUBLIC_DNS" != true ]]; then
        return
    fi

    local coredns_bin="$BASE/bin/coredns"
    if [[ ! -x "$coredns_bin" ]]; then
        log_warn "PUBLIC_DNS=true but CoreDNS binary not found at $coredns_bin, skipping"
        return 1
    fi

    log_info "Setting up public restricted CoreDNS on $MY_IP:53"

    local conf_dir="/etc/vitrum/coredns"
    mkdir -p "$conf_dir"

    local log_file="/var/log/vitrum/coredns-public.log"
    mkdir -p "$(dirname "$log_file")"

    # Server Corefile: hosts only, no forwarding
    unindent "
        .:53 {
            bind $MY_IP
            log
            errors
            hosts /etc/hosts {
                ttl 60
                reload 5s
            }
        }
    " > "$conf_dir/Corefile-public-restricted"

    remove_systemd_service vitrum-coredns-public false

    install_systemd_service vitrum-coredns-public "
[Unit]
Description=Vitrum CoreDNS Public (restricted)
After=network.target

[Service]
ExecStart=$coredns_bin -conf $conf_dir/Corefile-public-restricted
WorkingDirectory=$(dirname "$coredns_bin")
Restart=always
RestartSec=5
CPUQuota=500%
MemoryMax=1G
StandardOutput=append:$log_file
StandardError=append:$log_file

[Install]
WantedBy=multi-user.target
"

    cat > /etc/logrotate.d/vitrum-coredns-public <<EOF
$log_file {
    size 10M
    rotate 5
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}
EOF

    log_info "Public restricted CoreDNS running on $MY_IP:53"
}

# --- Client-side: local CoreDNS ---
# Forwards to $VITRUM_SERVER:53 first (sequential), then upstream DNS.
function setup_local_coredns()
{
    if [[ "$USE_DNS" != true ]]; then
        return
    fi

    # Choose bind address: docker bridge IP if Docker is present (containers need reachable DNS),
    # otherwise 127.0.0.153 (avoids conflict with systemd-resolved on 127.0.0.53).
    local bind_ip
    if command -v docker &>/dev/null; then
        bind_ip=$(docker_bridge_ip 2>/dev/null) || true
    fi
    if [[ -z "$bind_ip" ]]; then
        bind_ip="127.0.0.153"
    fi

    # Download CoreDNS binary from Vitrum server
    local coredns_bin="/usr/local/share/vitrum/bin/coredns"
    mkdir -p "$(dirname "$coredns_bin")"

    if [[ ! -x "$coredns_bin" ]]; then
        log_info "Downloading CoreDNS binary from Vitrum server"
        fetch_url "http://${VITRUM_SERVER}/bin/coredns" "$coredns_bin" +x \
            || { log_warn "Failed to download CoreDNS binary, skipping DNS setup"; return 1; }
    fi

    log_info "Setting up local CoreDNS on $bind_ip:53"

    # Detect upstream DNS servers
    local upstream
    if command -v resolvectl &>/dev/null; then
        # systemd-resolved: get real upstream, not 127.0.0.53
        upstream=$(resolvectl dns 2>/dev/null | grep -oP '\d+\.\d+\.\d+\.\d+' | head -3 | tr '\n' ' ')
    fi
    if [[ -z "$upstream" ]]; then
        upstream=$(awk '/^nameserver/{print $2}' /etc/resolv.conf | grep -v '127.0.0' | head -3 | tr '\n' ' ')
    fi
    if [[ -z "$upstream" ]]; then
        upstream=$DEFAULT_UPSTREAM_DNS
        log_warn "No upstream DNS found, falling back to $upstream"
    fi
    upstream=$(echo -n $upstream | awk -vRS=' ' -vORS=' ' "\$0 !=\"$bind_ip\" {print}")

    local conf_dir="/etc/vitrum/coredns"
    mkdir -p "$conf_dir"

    local log_file="/var/log/vitrum/coredns-local.log"
    mkdir -p "$(dirname "$log_file")"

    # Client Corefile: try Vitrum server first, then upstream
    unindent "
        .:53 {
            bind $bind_ip
            log
            errors
            forward . $VITRUM_SERVER $upstream {
                failover SERVFAIL
                policy sequential
            }
        }
    " > "$conf_dir/Corefile-local"

    remove_systemd_service vitrum-coredns-local false

    install_systemd_service vitrum-coredns-local "
[Unit]
Description=Vitrum CoreDNS Local
After=network.target

[Service]
ExecStart=$coredns_bin -conf $conf_dir/Corefile-local
WorkingDirectory=$(dirname "$coredns_bin")
Restart=always
RestartSec=5
CPUQuota=500%
MemoryMax=1G
StandardOutput=append:$log_file
StandardError=append:$log_file

[Install]
WantedBy=multi-user.target
"

    cat > /etc/logrotate.d/vitrum-coredns-local <<EOF
$log_file {
    size 10M
    rotate 5
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}
EOF

    log_info "Local CoreDNS running on $bind_ip:53 (forwards to $VITRUM_SERVER then $upstream)"
}

function setup_local_dns()
{
    log_info "Setting up to use Vitrum DNS (only for resolving domain names proxied by Vitrum) at $VITRUM_SERVER"
    setup_local_coredns || return

    # Use same bind address logic as setup_local_coredns
    local bind_ip
    if command -v docker &>/dev/null; then
        bind_ip=$(docker_bridge_ip 2>/dev/null) || true
    fi
    if [[ -z "$bind_ip" ]]; then
        bind_ip="127.0.0.153"
    fi

    # Prepend Vitrum DNS server as first nameserver, keep existing as fallback (when vitrum server is down)
    local content
    content=$(
        echo "# Added by /integrate (USE_DNS=true)"
        echo "nameserver $bind_ip"
    )
    del_vitrum_section '/etc/resolv.conf' '###'
    add_vitrum_section '/etc/resolv.conf' '###' "$content" true true
}

# Undo client-side DNS: remove CoreDNS service and restore resolv.conf.
function teardown_local_dns()
{
    remove_systemd_service vitrum-coredns-local

    rm -f /usr/local/share/vitrum/bin/coredns
    rm -f /etc/logrotate.d/vitrum-coredns-local

    del_vitrum_section '/etc/resolv.conf' '###' 2>/dev/null || true
    rm -rf /etc/vitrum/coredns
}

# Undo server-side DNS: remove public CoreDNS service.
function teardown_public_dns()
{
    remove_systemd_service vitrum-coredns-public

    rm -f /etc/logrotate.d/vitrum-coredns-public
    rm -f /etc/vitrum/coredns/Corefile-public-restricted
}

declare -gx repr_dns=$(declare -f setup_local_coredns setup_local_dns teardown_local_dns)
