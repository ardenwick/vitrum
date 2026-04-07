# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Vitrum is a transparent package mirroring system for isolated/air-gapped networks. It enables applications to transparently access software dependencies (GitHub, PyPI, Maven, npm, Docker registries, etc.) through Nexus proxies, DNS hijacking, and Nginx — providing a near-Internet development experience without actual Internet access.

## Architecture

The system has three layers that handle URL requests in order:

1. **Nexus proxy rewriting** — If the requested URL prefix matches an entry in `nexus-proxied-urls.txt`, Nginx rewrites it to the corresponding internal Nexus mirror URL
2. **Local static file serving** — If no Nexus mapping exists, Nginx looks for a matching file under `www/www/` (directory structure mirrors URL paths)
3. **404 fallback** — If neither source has the file

Key components:
- **`bin/git`** — Git wrapper that transparently rewrites `https://github.com/` to `http://mirrors.sangfor.org/github/` using `git -c url.*.insteadOf`. Installed via PATH prepend in `/etc/profile.d/`
- **`www/setup_www.sh`** — Sets up the entire serving infrastructure: generates a self-signed CA + server cert with SAN for all proxied domains, configures `/etc/hosts` DNS hijacking, generates Nginx config, and deploys as Docker container (`internal-nginx-www`) on ports 80/443
- **`www/download_www.sh`** — Downloads files from URLs and caches them locally under `www/www/` with directory structure matching the URL path (handles URL decoding)
- **`nexus-proxied-urls.txt`** — ~400 mappings of `NEXUS_URL ORIGINAL_URL` (space-separated, one per line)
- **`www/domains.txt`** — Domains served purely from local static files (not through Nexus)

## Setup Commands

```bash
# Full system setup (adds git wrapper to PATH)
./setup_vitrum.sh

# WWW server setup (SSL certs, /etc/hosts, Nginx Docker container)
cd www && ./setup_www.sh

# Download static files for local serving
cd www && ./download_www.sh -l ../urls.txt
cd www && ./download_www.sh https://example.com/file.tar.gz
```

All setup requires root access. The WWW server stores everything under `/data/www/` (certs, nginx config, static files).

## Language and Tools

Pure Bash/Shell. No build system, test suite, or linter. External dependencies: OpenSSL, Nginx, Docker, wget/curl.

## Key Infrastructure Details

- CA cert: `/data/www/certs/VitrumCA.pem` (100-year validity)
- Server cert uses SAN entries generated from both `domains.txt` and domains extracted from `nexus-proxied-urls.txt`
- Nginx container auto-restarts, rate-limited to 80 Mbps
- The git wrapper carefully removes itself from PATH before calling real `git` to avoid infinite recursion
- Internal mirror endpoints: `mirrors.sangfor.org` and `mirrors.sangfor.com`
