
server_name_in_redirect off;
port_in_redirect off;
index NO_SUCH_FILE;

root ${BASE}/www;

# resolver is required when proxy_pass uses a variable ($nexus_backend)
resolver ${RESOLVER} valid=30s;
proxy_ssl_verify off;
# Send SNI for variable proxy_pass targets (https upstreams like Huawei Cloud CDN require it)
proxy_ssl_server_name on;
proxy_http_version 1.1;
proxy_set_header X-Real-IP $remote_addr;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
proxy_connect_timeout 30s;
proxy_read_timeout 300s;
proxy_send_timeout 300s;
proxy_buffering off;

location / {
    if ($nexus_backend != "") {
        proxy_pass $nexus_backend;
    }

    try_files /$host$uri$safe_args =404;

    autoindex on;
    tcp_nopush on;
    sendfile on;
    # limit_rate 80m;
}

error_page 404 /404.html;
location = /404.html {
    return 404 "[Vitrum] File not found in local file system: /$host$request_uri\n";
}

error_log  ${BASE}/nginx/repo_error.log notice;
access_log ${BASE}/nginx/repo_access.log full_scheme;
