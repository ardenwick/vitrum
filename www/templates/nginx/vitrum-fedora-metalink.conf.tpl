# Fedora mirror manager (metalink): parse repo= and arch= query params,
# return metalink XML pointing to the Nexus fedoraproject-pub repository.
# Included at http{} level from vitrum-default.conf.

map "$args" $fedora_repo {
    "~*(?:^|&)repo=([^&]+)" $1;
    default "";
}
map "$args" $fedora_arch {
    "~*(?:^|&)arch=([^&]+)" $1;
    default "x86_64";
}

# Base path before Everything/ — encodes repo category and version.
# (?:debug-|source-)? tolerates the infix without capturing it.
map "$fedora_repo" $fedora_base {
    "~^rawhide"                                       "fedora/linux/development/rawhide/";
    "~^fedora-(?:debug-|source-)?(\d+)$"             "fedora/linux/releases/$1/";
    "~^updates-released-(?:debug-|source-)?f(\d+)$"  "fedora/linux/updates/$1/";
    "~^updates-testing-(?:debug-|source-)?f(\d+)$"   "fedora/linux/updates/testing/$1/";
    default "";
}

# Suffix after Everything/ — encodes package type.
# Order matters: source and debug must precede the updates catch-all.
map "$fedora_repo" $fedora_suffix {
    "~-source(?:-|$)"  "source/tree/";
    "~-debug(?:-|$)"   "$fedora_arch/debug/tree/";
    "~^updates-"       "$fedora_arch/";
    default            "$fedora_arch/os/";
}

server {
    listen 443 ssl;
    server_name mirrors.fedoraproject.org;
    ssl_certificate     ${BASE}/certs/domains/mirrors.fedoraproject.org/server.crt;
    ssl_certificate_key ${BASE}/certs/domains/mirrors.fedoraproject.org/server.key;
    include ${NGINX_CONF_DIR}/vitrum-common.conf;

    location = /metalink {
        default_type application/metalink+xml;
        if ($fedora_base != "") {
            return 200 "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<metalink version=\"3.0\" xmlns=\"http://www.metalinker.org/\" type=\"dynamic\">\n <files>\n  <file name=\"repomd.xml\">\n   <resources maxconnections=\"1\">\n    <url protocol=\"http\" type=\"http\" preference=\"100\">http://mirrors.sangfor.org/nexus/repository/fedoraproject-pub/${fedora_base}Everything/$fedora_suffix repodata/repomd.xml</url>\n   </resources>\n  </file>\n </files>\n</metalink>\n";
        }
        return 200 "";
    }
}
