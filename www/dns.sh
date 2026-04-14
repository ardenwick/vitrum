
# --- Server-side: public CoreDNS on $MY_IP:53 ---
# Resolves only domains in /etc/hosts, returns SERVFAIL for unknown.
# Called from setup_www.sh with PUBLIC_DNS=true.
function setup_public_dns()
{
    if [[ "$PUBLIC_DNS" != true ]]; then
        return
    fi

    if ! command -v docker &>/dev/null || [ ! -S /var/run/docker.sock ]; then
        log_warn "PUBLIC_DNS=true but Docker not found, skipping"
        return 1
    fi

    log_info "Setting up public restricted CoreDNS on $MY_IP:53"

    local conf_dir="/etc/vitrum/coredns"
    mkdir -p "$conf_dir"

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

    (
        set -x
        docker rm -f vitrum-coredns-public-restricted 2>/dev/null || true
        docker run --detach --name vitrum-coredns-public-restricted --restart always \
            --network=host \
            -v /etc/hosts:/etc/hosts:ro \
            -v "$conf_dir/Corefile-public-restricted:/etc/coredns/Corefile:ro" \
            coredns/coredns:latest -conf /etc/coredns/Corefile
    )

    log_info "Public restricted CoreDNS running on $MY_IP:53"
}

# --- Client-side: local CoreDNS on docker0 bridge ---
# Forwards to $VITRUM_SERVER:53 first (sequential), then upstream DNS.
function setup_local_coredns()
{
    if [[ "$USE_DNS" != true ]]; then
        return
    fi

    if ! command -v docker &>/dev/null || [ ! -S /var/run/docker.sock ]; then
        log_warn "USE_DNS=true but Docker not found, skipping"
        return
    fi

    local docker_ip
    docker_ip=$(docker_bridge_ip) || {
        log_warn "docker0 bridge not found, skipping Docker DNS setup"
        return
    }

    log_info "Setting up local CoreDNS on $docker_ip:53"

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
    upstream=$(echo -n $upstream | awk -vRS=' ' -vORS=' ' "\$0 !=\"$docker_ip\" {print}")

    local conf_dir="/etc/vitrum/coredns"
    mkdir -p "$conf_dir"

    # Client Corefile: try Vitrum server first, then upstream
    unindent "
        .:53 {
            bind $docker_ip
            log
            errors
            forward . $VITRUM_SERVER $upstream {
                failover SERVFAIL
                policy sequential
            }
        }
    " > "$conf_dir/Corefile-local"

    (
        set -x
        docker rm -f vitrum-coredns-local 2>/dev/null || true
        docker run --detach --name vitrum-coredns-local --restart always \
            --network=host \
            -v "$conf_dir/Corefile-local:/etc/coredns/Corefile:ro" \
            coredns/coredns:latest -conf /etc/coredns/Corefile
    )

    log_info "Local CoreDNS running on $docker_ip:53 (forwards to $VITRUM_SERVER then $upstream)"
}

function setup_local_dns()
{
    if ! command -v docker &>/dev/null || [ ! -S /var/run/docker.sock ]; then
        log_warn "Not found Docker, skipping local DNS setup"
        return
    fi

    log_info "Setting up to use Vitrum DNS (only for resolving domain names proxied by Vitrum) at $VITRUM_SERVER"
    setup_local_coredns;

    # Prepend Vitrum server as first nameserver, keep existing as fallback (when vitrum server is down)
    local docker_ip
    docker_ip=$(docker_bridge_ip)
    content=$(
        echo "# Added by /integrate (USE_DNS=true)"
        echo "nameserver $docker_ip"
    )
    del_vitrum_section '/etc/resolv.conf' '###'
    add_vitrum_section '/etc/resolv.conf' '###' "$content" true true
}

# Undo client-side DNS: remove local CoreDNS container and restore resolv.conf.
function teardown_local_dns()
{
    if command -v docker &>/dev/null && docker inspect vitrum-coredns-local &>/dev/null 2>&1; then
        docker rm -f vitrum-coredns-local 2>/dev/null || true
    fi

    del_vitrum_section '/etc/resolv.conf' '###' 2>/dev/null || true
    rm -rf /etc/vitrum/coredns
}

# Undo server-side DNS: remove public CoreDNS container.
function teardown_public_dns()
{
    if command -v docker &>/dev/null && docker inspect vitrum-coredns-public-restricted &>/dev/null 2>&1; then
        docker rm -f vitrum-coredns-public-restricted 2>/dev/null || true
    fi

    rm -f /etc/vitrum/coredns/Corefile-public-restricted
}

declare -gx repr_dns=$(declare -f setup_local_coredns setup_local_dns teardown_local_dns)
