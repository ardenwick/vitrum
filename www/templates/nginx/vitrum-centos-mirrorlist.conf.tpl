# CentOS mirrorlist: extract query parameters and map to Nexus centos-vault paths.
# Included at http{} level from vitrum-default.conf.

map "$args" $centos_releasever {
    "~*(?:^|&)release=([^&]+)" $1;
    default "";
}
map "$args" $centos_basearch {
    "~*(?:^|&)arch=([^&]+)"    $1;
    default "";
}
map "$args" $centos_repo {
    "~*(?:^|&)repo=([^&]+)"    $1;
    default "";
}

# Map short release to latest full version in centos-vault
map "$centos_releasever" $centos_vault_releasever {
    "7"     "7.9.2009";
    "8"     "8.5.2111";
    default "$centos_releasever";
}

# CentOS 8 vault paths have a trailing /os/ sub-directory; CentOS 7 does not
map "$centos_releasever" $centos_vault_os_suffix {
    "8"     "os/";
    default "";
}

# Extract SCL subtype before the path map so $1 is cached and not clobbered
# by later lazy evaluations (e.g. $centos_basearch overwriting $1).
# "sclo-rh" → "rh", "sclo-sclo" → "sclo", anything else → ""
map "$centos_repo" $centos_scl_type {
    "~^sclo-(.+)$" $1;
    default        "";
}

# SCL repos: "sclo-rh" → centos-vault/7.9.2009/sclo/x86_64/rh/
# Standard:  "os"      → centos-vault/7.9.2009/os/x86_64/
#            "BaseOS"  → centos-vault/8.5.2111/BaseOS/x86_64/os/
map "$centos_releasever:$centos_scl_type" $centos_mirrorlist_path {
    "~^[0-9]+:.+"  "centos-vault/$centos_vault_releasever/sclo/$centos_basearch/$centos_scl_type/";
    "~^[0-9]+:$"   "centos-vault/$centos_vault_releasever/$centos_repo/$centos_basearch/$centos_vault_os_suffix";
    default        "";
}

server {
    listen 80;
    server_name mirrorlist.centos.org;
    include ${NGINX_CONF_DIR}/vitrum-common.conf;

    location = / {
        default_type text/plain;
        if ($centos_mirrorlist_path != "") {
            return 200 "http://mirrors.sangfor.com/nexus/repository/$centos_mirrorlist_path\n";
        }
        return 200 "";
    }
}
