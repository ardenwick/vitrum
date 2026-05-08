# Auto-generated — do not edit manually

server_names_hash_bucket_size 128;

map "$host$request_uri" $nexus_backend {
    default "";
${sorted_entries}
}

# Encode query string separator for Windows-compatible static file lookup
# ? → @3f so that /path?v=1 maps to /path@3fv=1 on disk
map "$is_args$args" $safe_args {
    default "";
    "~^\?(.+)$" "@3f$1";
}

include ${NGINX_CONF_DIR}/vitrum-centos-mirrorlist.conf;
include ${NGINX_CONF_DIR}/vitrum-fedora-metalink.conf;

${domain_blocks}

# Default fallback server block (shared SAN cert)
server {
    listen 80 default_server;
    listen 443 ssl default_server;
${extra_listen}

    server_name _;
    ssl_certificate     ${BASE}/certs/server.crt;
    ssl_certificate_key ${BASE}/certs/server.key;

    # Client-facing endpoints
    location = /integrate {
        alias ${BASE}/client/integrate-client.sh;
        default_type text/plain;
    }

    location = /segregate {
        alias ${BASE}/client/segregate-client.sh;
        default_type text/plain;
    }

    location = /integrate_k8s {
        alias ${BASE}/client/integrate-k8s.sh;
        default_type text/plain;
    }

    location = /segregate_k8s {
        alias ${BASE}/client/segregate-k8s.sh;
        default_type text/plain;
    }

    location = /integrate_win {
        alias ${BASE}/client/integrate-win.ps1;
        default_type text/plain;
    }

    location = /segregate_win {
        alias ${BASE}/client/segregate-win.ps1;
        default_type text/plain;
    }

    location = /bin/coredns {
        alias ${BASE}/bin/coredns;
        default_type application/octet-stream;
        gzip on;
        gzip_vary on;
        gzip_comp_level 6;
    }

    location = /bin/coredns.exe {
        alias ${BASE}/bin/coredns.exe;
        default_type application/octet-stream;
        gzip on;
        gzip_vary on;
        gzip_comp_level 6;
    }

    location = /bin/nssm.exe {
        alias ${BASE}/bin/nssm.exe;
        default_type application/octet-stream;
        gzip on;
        gzip_vary on;
        gzip_comp_level 6;
    }

    include ${NGINX_CONF_DIR}/vitrum-common.conf;
}
