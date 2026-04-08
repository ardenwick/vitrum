# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Vitrum is a transparent package mirroring system for isolated/air-gapped networks. It enables applications to transparently access software dependencies (GitHub, PyPI, Maven, npm, Docker registries, etc.) through Nexus proxies, DNS hijacking, and Nginx — providing a near-Internet development experience without actual Internet access.

## Architecture

The system has three layers that handle URL requests in order:

1. **Nexus proxy rewriting** — If the requested URL prefix matches an entry in `www/nexus-proxied-urls.txt`, Nginx rewrites it to the corresponding internal Nexus mirror URL
2. **Local static file serving** — If no Nexus mapping exists, Nginx looks for a matching file under `/data/www/www/` (directory structure mirrors URL paths)
3. **404 fallback** — If neither source has the file

## Repository Structure

```
vitrum/
├── setup_vitrum.sh          # Entry point: installs git wrapper, runs www/setup_www.sh
├── check_vitrum.sh          # End-to-end health checks (CA, git, hosts, nginx, certs, TLS)
├── bin/git                  # Git wrapper: rewrites github/gitee/gitlab URLs to internal mirror
├── CLAUDE.md
├── README.md
└── www/
    ├── logging.sh           # Leveled logging facility (shared by all scripts)
    ├── misc.sh              # Shared utilities: stacktrace trap, load_domains(), generate_ip_host_pairs(), update_etc_hosts(), install_git_wrapper()
    ├── setup_www.sh         # Thin orchestrator: sources siblings, runs setup pipeline
    ├── certs.sh             # CA + per-domain cert generation + shared SAN fallback
    ├── nginx.sh             # Nginx config generation: proxy map, per-domain SNI server blocks
    ├── client.sh            # Client bootstrap script generation (served at /setup)
    ├── verify_certs.sh      # Per-domain cert validation (CA chain, SAN, keyUsage)
    ├── download_www.sh      # Downloads files from URLs into local static cache
    ├── nexus-proxied-urls.txt  # ~400 NEXUS_URL ORIGINAL_URL mappings
    └── domains.txt          # Domains served purely from local static files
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

# Client bootstrap (run on client machines)
curl -fsSLk https://<server-ip>/setup | bash
```

All setup requires root access.

## Key Infrastructure Details

- **CA cert**: `/data/www/ca/VitrumCA.pem` (100-year validity, persists across cert regeneration)
- **Per-domain certs**: `/data/www/certs/domains/<domain>/server.{key,crt}` (one per domain, parallel generation via xargs)
- **Shared SAN fallback cert**: `/data/www/certs/server.{key,crt}` (wildcard-collapsed SANs for the default server block)
- **Nginx**: per-domain server blocks with SNI + default fallback, deployed as Docker container (`internal-nginx-www`) on ports 80/443
- **Client endpoint**: `GET /setup` serves a self-contained bootstrap script with baked-in CA, hosts entries, and git wrapper
- The git wrapper removes itself from PATH before calling real `git` to avoid infinite recursion
- Internal mirror endpoints: `mirrors.sangfor.org` and `mirrors.sangfor.com`

## Language and Tools

Pure Bash/Shell. No build system, test suite, or linter. External dependencies: OpenSSL, Nginx, Docker, wget/curl, envsubst.
