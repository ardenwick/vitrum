#!/bin/bash

set -ex;

export BASE="/data/www"
export DOMAINS_FILE="domains.txt"
export MY_IP=$(ip route get 8 | head -1 | rev | awk '{print$3}' | rev)

# 生成 DNS alt names
function get_dns_alt_names()
{
    domains=$(cat $DOMAINS_FILE)
    local i=0
    for domain in $domains; do
        local current_domain="$domain" prefix=""
        while [ $(echo -n "${current_domain#*.}" | wc -c) -gt 10 ]; do
            if [[ "$current_domain" == *"."* ]]; then
                current_domain="${current_domain#*.}"
                prefix="*."
            else break; fi
        done
        echo "DNS.$((i++)) = ${prefix}${current_domain}"
    done
}
DNS_ALT_NAMES=$(get_dns_alt_names)

function update_etc_hosts() {
    TMP_FILE="/tmp/hosts"
    START_MARKER="### SELF_MIRRORED_DOMAINS BEGIN"
    END_MARKER="### SELF_MIRRORED_DOMAINS END"

    # 1. Copy /etc/hosts to /tmp/hosts
    cp "/etc/hosts" "$TMP_FILE"

    # 2. Remove content between markers (and the markers themselves)
    # sed -i command deletes the range between markers
    sed -i "/$START_MARKER/,/$END_MARKER/d" "$TMP_FILE"

    # 3. Append the markers and the domain list to the end of the file
    echo "$START_MARKER" >> "$TMP_FILE"

    while IFS= read -r domain; do
        # Skip empty lines or comment lines if needed
        [[ -z "$domain" || "$domain" =~ ^# ]] && continue
        echo "$MY_IP $domain" >> "$TMP_FILE"
    done < "$DOMAINS_FILE"

    echo "$END_MARKER" >> "$TMP_FILE"

    command mv $TMP_FILE /etc/hosts
    echo "Updated /etc/hosts with new domain list."
}
update_etc_hosts

# 生成 SSL 证书
mkdir -p $BASE/certs && cd $BASE/certs

if [ ! -f SRDevInternalCA.key ]; then
    echo  "CA 证书不存在，正在生成一个新的"
    # 1. 生成私钥
    openssl genrsa -out SRDevInternalCA.key 2048
  
    # 2. 生成自签名根证书 (有效期100年)
    # 注意：把 "SRDevInternalCA" 改成你喜欢的名字
    openssl req -x509 -new -nodes -key SRDevInternalCA.key -sha256 -days 36500 -out SRDevInternalCA.pem \
        -subj "/C=CN/ST=Beijing/L=Beijing/O=InternalRepo/CN=SRDevInternalCA"
fi

# 3. 创建服务器证书的配置文件 (关键：列出你需要伪造的所有域名)
cat > server.conf <<EOF
[req]
distinguished_name = req_distinguished_name
req_extensions = v3_req
prompt = no

[req_distinguished_name]
CN = sr-compiler106

[v3_req]
keyUsage = keyEncipherment, dataEncipherment
extendedKeyUsage = serverAuth
subjectAltName = @alt_names

[alt_names]
$DNS_ALT_NAMES
EOF

# 4. 生成服务器私钥和签名请求 (CSR)
 openssl genrsa -out server.key 2048
openssl req -new -key server.key -out server.csr -config server.conf

# 5. 用 CA 签发服务器证书
openssl x509 -req -in server.csr -CA SRDevInternalCA.pem -CAkey SRDevInternalCA.key \
    -CAcreateserial -out server.crt -days 3650 -sha256 -extensions v3_req -extfile server.conf

# 6. 加入 CA 信任列表
cp SRDevInternalCA.pem /usr/local/share/ca-certificates/SRDevInternalCA.crt
update-ca-certificates


# Nginx 配置
mkdir -p $BASE/nginx_conf/ && cat <<"EOF" | envsubst '${BASE}' > $BASE/nginx_conf/default.conf
server {
    listen 80;
    listen 443 ssl;
    server_name _;

    # 证书路径（对应容器内的路径）
    ssl_certificate     /etc/nginx/certs/server.crt;
    ssl_certificate_key /etc/nginx/certs/server.key;

    # 关闭自动重定向（防止 Nginx 自动给目录加斜杠导致 301）
    server_name_in_redirect off;
    port_in_redirect off;
    # 禁用默认 index 行为
    index NO_SUCH_FILE;

    root ${BASE}/www;

    location / {
        try_files /$host$request_uri =404;
        # 优化设置
        autoindex on;               # 如果你想在浏览器里直接看目录结构
        tcp_nopush on;
        sendfile on;                # 开启高效传输模式
        limit_rate 80m;             # 可选：限制下载速度，防止内网带宽被占满
    }
    # 专门处理 404，方便排查
    error_page 404 /404.html;
    location = /404.html {
        return 404 "File Not Found in Local Repo: $host$request_uri\n";
    }

    error_log  /var/log/nginx/repo_error.log notice;
    access_log /var/log/nginx/repo_access.log;
}
EOF


docker rm --force internal-nginx-www;
docker run -d --name internal-nginx-www --restart always \
  -p 80:80 -p 443:443 \
  -v $BASE/www:$BASE/www:ro \
  -v $BASE/nginx_conf/default.conf:/etc/nginx/conf.d/default.conf:ro \
  -v $BASE/certs:/etc/nginx/certs:ro \
  nginx:latest
