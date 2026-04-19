# Vitrum — 隔离网络透明镜像服务

Vitrum 用于在隔离/离线网络环境下，通过 Nexus 代理、DNS 劫持和 Nginx 反向代理，实现对 GitHub、PyPI、Maven、npm、Docker Registry 等软件源的透明访问，提供近似直连互联网的开发体验。

> **Vitrum**（拉丁语"玻璃"）— 取中文意象“玻璃房”。


## 工作原理

当应用程序发出 URL 请求时，按以下顺序处理：

1. **Nexus 代理改写** — URL 前缀匹配 `nexus-proxied-urls.txt` 中的条目时，Nginx 将请求改写并转发至内网 Nexus 服务器
2. **本地静态文件** — 无 Nexus 映射时，从 `/data/vitrum/www/` 下按 URL 路径查找对应的静态文件
3. **404 回退** — 以上均未命中则返回 404

### nexus-proxied-urls.txt

此文件记录了隔离网络下约 400 条 Nexus 代理映射。例如 `https://dl.k8s.io` 被 `https://mirrors.sangfor.com/nexus/repository/k8s/` 代理，当请求 `https://dl.k8s.io/v1.35.1/bin/linux/386/kubectl` 时，实际转发到对应的 Nexus 地址。Maven、PyPI 等依赖同理。

### SSL 证书

每个被代理的域名单独生成 SSL 证书（由内置 CA 签发），Nginx 利用 SNI 特性按域名返回对应证书。生成证书失败的域名回退到共享 SAN 证书。


## 部署

所有操作需要 root 权限。

### 服务端安装

```bash
# 完整安装（git wrapper + WWW 服务）
./setup_vitrum.sh

# 仅 WWW 服务（SSL 证书、/etc/hosts、Nginx + CoreDNS）
./www/setup_www.sh
```

### 客户端接入（Linux）

```bash
# 安装（在客户端机器上执行）
curl -sS http://<server-ip>/integrate | bash

# 卸载（在线）
curl -sS http://<server-ip>/segregate | bash

# 卸载（离线，使用安装时下载的脚本）
/usr/local/share/vitrum/bin/segregate.sh
```

> **提示：** 如果执行 `/integrate` 时未检测到 Docker，CoreDNS 会绑定到 `127.0.0.2`，该地址无法被 Docker 容器访问。安装 Docker 后，再次执行 `/integrate` 可将 CoreDNS 重新绑定到 docker0 网桥 IP，以使新创建的容器也能自动使用 Vitrum DNS。

### 客户端接入（Windows）

管理员 PowerShell 中执行（在Windows开始图标上右键）：

```powershell
# 安装
iex (curl http://<server-ip>/integrate_win).Content

# 卸载（在线）
iex (curl http://<server-ip>/segregate_win).Content

# 卸载（离线，使用安装时下载的脚本）
& 'C:\Program Files\vitrum\bin\segregate_win.ps1'
```


如果使用 Git for Windows，在 Git Bash 中执行：

```bash
# 安装
curl -sS http://<server-ip>/integrate | ASSUME_ROOT=true USE_DNS=false bash

# 卸载
curl -sS http://<server-ip>/segregate | ASSUME_ROOT=true bash
```

### Docker 容器信任 CA

客户端执行 `/integrate` 后，VitrumCA 存放在 `/etc/vitrum/VitrumCA.crt`。可挂载到容器中使用：

```bash
docker run -v /etc/vitrum/VitrumCA.crt:/etc/vitrum/VitrumCA.crt:ro ...
```

容器内初始化 CA 信任（根据基础镜像选择）：

如果镜像内 _有_ `update-ca-certificates` / `update-ca-trust` 工具：
```bash
# Debian/Ubuntu/Alpine
cp /etc/vitrum/VitrumCA.crt /usr/local/share/ca-certificates/VitrumCA.crt && update-ca-certificates

# RHEL/CentOS
cp /etc/vitrum/VitrumCA.crt /etc/pki/ca-trust/source/anchors/VitrumCA.crt && update-ca-trust
```

如果镜像内 _没有_ `update-ca-certificates` / `update-ca-trust` 工具：
```bash
# Debian/Ubuntu/Alpine
cat /etc/vitrum/VitrumCA.crt >> /etc/ssl/certs/ca-certificates.crt
# RHEL/CentOS
cat /etc/vitrum/VitrumCA.crt >> /etc/ssl/certs/ca-bundle.crt
```

### Kubernetes 集群接入

在拥有 cluster-admin 权限的机器上执行：

```bash
# 仅 DNS 劫持 + 节点 CA 安装
curl -sS http://<server-ip>/integrate_k8s | bash

# 仅注入带 vitrum.io/inject-ca=true 标签的新 Pod
curl -sS http://<server-ip>/integrate_k8s | INJECT_MODE=labeled bash

# 自动注入 CA 到所有新 Pod
curl -sS http://<server-ip>/integrate_k8s | INJECT_MODE=all bash

# 卸载（在线）
curl -sS http://<server-ip>/segregate_k8s | bash

# 卸载（离线，使用安装时下载的脚本）
/usr/local/share/vitrum/bin/segregate_k8s.sh
```

**INJECT_MODE 说明：**

| 值 | 行为 |
|---|---|
| _(未设置)_ | 仅劫持 CoreDNS + 在每个节点安装 CA 证书 |
| `labeled` | 以上 + 仅注入带 `vitrum.io/inject-ca=true` 标签的 Pod |
| `all` | 以上 + 自动注入 CA 到所有 Pod（排除 kube-system、vitrum-system 命名空间） |

### 验证与工具

```bash
# 端到端健康检查
./check_vitrum.sh
./www/verify_certs.sh

# 下载静态文件到本地缓存
./www/download_www.sh -l urls.txt
./www/download_www.sh https://example.com/file.tar.gz
```


## 目录结构

```
vitrum/
├── setup_vitrum.sh             # 入口：安装 git wrapper，执行 www/setup_www.sh
├── check_vitrum.sh             # 端到端健康检查
├── bin/git                     # Git wrapper：改写 GitHub/Gitee/GitLab URL 到内部镜像
└── www/
    ├── setup_www.sh            # 编排脚本：加载各模块，执行安装流程
    ├── logging.sh              # 分级日志
    ├── misc.sh                 # 通用工具：域名加载、hosts 更新、git wrapper 安装等
    ├── certs.sh                # CA 生成 + 逐域名证书 + 共享 SAN 回退证书
    ├── nginx.sh                # Nginx 配置生成：代理 map、逐域名 SNI server block
    ├── client.sh               # 客户端脚本生成（GET /integrate, /segregate, /integrate_win, /segregate_win）
    ├── k8s.sh                  # K8s 脚本生成（GET /integrate_k8s, /segregate_k8s）
    ├── verify_certs.sh         # 逐域名证书校验
    ├── download_www.sh         # 从 URL 下载静态文件到本地缓存
    ├── nexus-proxied-urls.txt  # Nexus 代理 URL 映射（~400 条）
    ├── domains.txt             # 仅本地静态文件服务的域名列表
    └── templates/
        ├── integrate_client.sh.tpl     # 客户端安装模板（Linux + Git Bash）
        ├── integrate_k8s.sh.tpl        # K8s 集群安装模板
        ├── integrate_win.ps1.tpl       # Windows 客户端安装模板（PowerShell）
        ├── segregate_client.sh.tpl     # 客户端卸载模板（Linux + Git Bash）
        ├── segregate_k8s.sh.tpl        # K8s 集群卸载模板
        └── segregate_win.ps1.tpl       # Windows 客户端卸载模板（PowerShell）
```


## 关键基础设施

| 组件 | 路径/说明 |
|---|---|
| CA 根证书 | `/data/vitrum/ca/VitrumCA.pem`（100 年有效期，重复执行 ./setup_www.sh 会保留已有文件） |
| 各域名证书 | `/data/vitrum/certs/domains/<domain>/server.{key,crt}` |
| 共享 SAN 回退证书 | `/data/vitrum/certs/server.{key,crt}`（通配符合并的 SAN） |
| Nginx | systemd 服务 `vitrum-nginx`，配置在 `/etc/vitrum/nginx/`，二进制 `/data/vitrum/bin/nginx` |
| CoreDNS（服务端） | systemd 服务 `vitrum-coredns-public`，配置 `/etc/vitrum/coredns/Corefile-public-restricted` |
| CoreDNS（客户端） | systemd 服务 `vitrum-coredns-local`，二进制 `/usr/local/share/vitrum/bin/coredns` |
| 内部镜像地址 | `mirrors.sangfor.org`、`mirrors.sangfor.com` |

### Kubernetes 资源

集群级：
- MutatingWebhookConfiguration `vitrum-ca-injector`
- ClusterRole / ClusterRoleBinding `vitrum-configmap-creator`

命名空间 `vitrum-system`：
- Deployment `vitrum-webhook`（nginx + njs）
- Service `vitrum-webhook`
- ConfigMap：`vitrum-ca`、`vitrum-webhook-njs`、`vitrum-webhook-nginx`
- Secret `vitrum-webhook-tls`


## 技术栈

纯 Bash/Shell。外部依赖：OpenSSL、jq、wget/curl、envsubst。CoreDNS 和 Nginx 由脚本自动下载二进制文件。
