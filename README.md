# Overview

Vitrum 用于在隔离网络环境下，利用已有的 Nexus 代理服务，配合 DNS 劫持和 Nginx 代理，实现对 github.com、pypi.org、repo1.maven.org、mirrors.aliyun.com 等软件依赖包网址的“透明”访问。达到近似已连接 Internet 的开发体验。

# 实现方式

当应用程序发出一个 URL 请求，如果此 URL 的前缀已存在于 nexus-proxied-urls.txt，则 Nginx 规则将 URL 改写为 Nexus 链接地址并转发请求到 Nexus；
如果此 URL 无法找到对应的 Nexus 代理，则从本地文件系统寻找对应的静态文件；如果没有，返回 404 信息。

本地静态文件服务相应的 DNS 配置、CA 和证书生成、Nginx 部署、从外网下载静态文件的脚本在 www 目录中。

## 关于 nexus-proxied-urls.txt 文件

此文件列出了此隔离网络环境下被 Nexus 服务代理的 URL。例如 https://dl.k8s.io 被 https://mirrors.sangfor.com/nexus/repository/k8s/ 代理，当需要从链接 https://dl.k8s.io/v1.35.1/bin/linux/386/kubectl 下载 kubectl 工具，可以请求 Nexus 代理链接 https://mirrors.sangfor.com/nexus/repository/k8s/v1.35.1/bin/linux/386/kubectl。 Maven、PyPi 等依赖同理。

## 关于 Nginx 证书
由于 domains 和 里面包含的域名会非常多，应当为每个域名单独生成 SSL 证书，接到客户端请求后，Nginx 返回对应域名的证书。对于 HTTPS 协议，可以利用 SNI 特性。
