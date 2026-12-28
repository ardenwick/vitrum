# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Vitrum is a transparent package mirroring system for isolated/air-gapped networks. It enables applications to transparently access software dependencies (GitHub, PyPI, Maven, npm, Docker registries, etc.) through DNS hijacking and Nginx — providing a near-Internet development experience without actual Internet access.

## Architecture

The system has two layers that handle URL requests in order:

1. **Local static file serving** — Nginx looks for a matching file under `/data/vitrum/www/` (directory structure mirrors URL paths)
2. **404 fallback** — If no file matches

1. **Local static file serving** — Nginx looks for a matching file under `/data/vitrum/www/` (directory structure mirrors URL paths)
2. **404 fallback** — If no file matches

Optional URL-prefix proxy mappings live in `www/nexus-proxied-urls.txt` (one `<ORIGINAL_URL> --> <MIRROR_URL>` pair per line).

## Repository Structure

```
vitrum/
├── setup_vitrum.sh          # Entry point: installs git wrapper, runs www/setup_www.sh
├── check_vitrum.sh          # End-to-end health checks (CA, git, hosts, nginx, certs, TLS)
├── bin/git                  # Git wrapper: passthrough shim (self-removes from PATH before calling real git)
├── CLAUDE.md
├── README.md
└── www/
    ├── logging.sh           # Leveled logging facility (shared by all scripts)
    ├── misc.sh              # Shared utilities: stacktrace trap, load_domains(), generate_ip_host_pairs(), update_etc_hosts(), install_git_wrapper()
    ├── setup_www.sh         # Thin orchestrator: sources siblings, runs setup pipeline
    ├── certs.sh             # CA + per-domain cert generation + shared SAN fallback
    ├── nginx.sh             # Nginx config generation: proxy map, per-domain SNI server blocks
    ├── client.sh            # Client script generation (served at /integrate, /segregate, /integrate_win, /segregate_win)
    ├── k8s.sh               # K8s script generation (served at /integrate_k8s, /segregate_k8s)
    ├── verify_certs.sh      # Per-domain cert validation (CA chain, SAN, keyUsage)
    ├── download_www.sh      # Downloads files from URLs into local static cache
    ├── nexus-proxied-urls.txt  # optional URL-prefix proxy mappings
    ├── domains.txt          # Domains served purely from local static files
    └── templates/
        ├── integrate_client.sh.tpl     # Client integrate template (Linux + Git Bash)
        ├── integrate_k8s.sh.tpl        # K8s cluster integrate template (DNS + optional pod CA injection)
        ├── integrate_win.ps1.tpl       # Windows client integrate template (PowerShell)
        ├── segregate_client.sh.tpl       # Client segregate template (Linux + Git Bash)
        ├── segregate_k8s.sh.tpl          # K8s cluster segregate template
        └── segregate_win.ps1.tpl         # Windows client segregate template (PowerShell)
```

## Setup Commands

```bash
# Full system setup (git wrapper + WWW server)
./setup_vitrum.sh

# WWW server only (SSL certs, /etc/hosts, Nginx Docker container)
./www/setup_www.sh

# Verify installation
./check_vitrum.sh
./www/verify_certs.sh

# Download static files for local serving
./www/download_www.sh -l urls.txt
./www/download_www.sh https://example.com/file.tar.gz

# Client integrate — Linux (run on client machines)
curl -sS http://<server-ip>/integrate | bash

# Client segregate — Linux
curl -sS http://<server-ip>/segregate | bash

# Client integrate — Windows (Administrator PowerShell + Git Bash)
iex (curl http://<server-ip>/integrate_win).Content              # PowerShell: hosts, CA, PATH
curl -sS http://<server-ip>/integrate | ASSUME_ROOT=true USE_DNS=false bash    # Git Bash: Git-for-Windows CA + git wrapper

# Client segregate — Windows
iex (curl http://<server-ip>/segregate_win).Content
curl -sS http://<server-ip>/segregate | ASSUME_ROOT=true bash

# Kubernetes cluster integrate (run on machine with kubectl + cluster-admin)
curl -sS http://<server-ip>/integrate_k8s | bash                      # DNS + node CA only
curl -sS http://<server-ip>/integrate_k8s | INJECT_MODE=all     bash  # Auto-inject CA into all pods
curl -sS http://<server-ip>/integrate_k8s | INJECT_MODE=labeled bash  # Only pods with label vitrum.io/inject-ca=true

# Kubernetes cluster segregate
curl -sS http://<server-ip>/segregate_k8s | bash
```

All setup requires root access.

## Key Infrastructure Details

- **CA cert**: `/data/vitrum/ca/VitrumCA.pem` (100-year validity, persists across cert regeneration)
- **Per-domain certs**: `/data/vitrum/certs/domains/<domain>/server.{key,crt}` (one per domain, parallel generation via xargs)
- **Shared SAN fallback cert**: `/data/vitrum/certs/server.{key,crt}` (wildcard-collapsed SANs for the default server block)
- **Nginx**: per-domain server blocks with SNI + default fallback, deployed as Docker container (`internal-nginx-www`) on ports 80/443
- **Client endpoint**: `GET /integrate` serves a self-contained bootstrap script with baked-in CA, hosts entries, and git wrapper
- The git wrapper removes itself from PATH before calling real `git` to avoid infinite recursion
- No internal mirror endpoints: upstream sources are public Chinese mirrors (repo.huaweicloud.com, mirrors.tuna.tsinghua.edu.cn, mirrors.aliyun.com, etc.) reached directly

## Kubernetes Integrate (`/integrate_k8s`)

The k8s setup script configures clusters via kubectl:

1. **CoreDNS hijacking** — patches Corefile to serve Vitrum domains from local hosts file
2. **Node CA installation** — DaemonSet installs VitrumCA into host trust stores
3. **Pod CA injection** (optional) — MutatingWebhook patches pods with init container that updates container trust store

**INJECT_MODE environment variable:**
- `INJECT_MODE=` (unset): DNS + node CA only
- `INJECT_MODE=all`: Inject CA into all pods (except kube-system, vitrum-system)
- `INJECT_MODE=annotated`: Only inject pods with label `vitrum.io/inject-ca=true`

**Cluster-scoped resources created:**
- MutatingWebhookConfiguration `vitrum-ca-injector`
- ClusterRole `vitrum-configmap-creator`
- ClusterRoleBinding `vitrum-webhook-configmap-creator`

**Namespace resources (vitrum-system):**
- Deployment `vitrum-webhook` (nginx + njs)
- Service `vitrum-webhook`
- ConfigMaps: `vitrum-ca`, `vitrum-webhook-njs`, `vitrum-webhook-nginx`
- Secret `vitrum-webhook-tls`

## Language and Tools

Pure Bash/Shell. No build system, test suite, or linter. External dependencies: OpenSSL, Nginx, Docker, wget/curl, envsubst.
