#!/bin/bash
# Template YAML/JSON/config variables for k8s setup

mydir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

VITRUM_CA_INSTALLER_YAML=$(cat "$mydir/vitrum-ca-installer.yaml")
VITRUM_COREDNS_PATCH=$(cat "$mydir/vitrum-coredns-patch.json")
VITRUM_WEBHOOK_NGINX_CONF=$(cat "$mydir/vitrum-webhook-nginx.conf")
VITRUM_WEBHOOK_NJS=$(cat "$mydir/vitrum-webhook-njs.js")
VITRUM_WEBHOOK_YAML=$(cat "$mydir/vitrum-webhook.yaml")
VITRUM_MWC_YAML=$(cat "$mydir/vitrum-mwc.yaml")

VITRUM_CA_INSTALLER_YAML_SCRIPT_INSTALL_CA='
              # Copy CA to trust store only if directory exists (RHEL or Debian)
              # Mounting /etc and /usr to avoid creating OS-specific directories
              if [ -d /host-etc/pki/ca-trust/source/anchors ]; then
                cp /vitrum-ca/VitrumCA.pem /host-etc/pki/ca-trust/source/anchors/VitrumCA.pem
              fi
              if [ -d /host-usr/local/share/ca-certificates ]; then
                cp /vitrum-ca/VitrumCA.pem /host-usr/local/share/ca-certificates/VitrumCA.crt
              fi
              # Run the appropriate trust store update on the host via nsenter
              nsenter --target 1 --mount -- sh -exc "
                if command -v update-ca-trust >/dev/null 2>&1; then
                  update-ca-trust
                elif command -v update-ca-certificates >/dev/null 2>&1; then
                  update-ca-certificates
                else
                  echo \"ERROR: no CA trust update tool found on host\" >&2
                  exit 1
                fi
              "
'

VITRUM_CA_INSTALLER_YAML_SCRIPT_UNINSTALL_CA='
              # Remove CA from trust store only if directory exists (RHEL or Debian)
              if [ -d /host-etc/pki/ca-trust/source/anchors ]; then
                rm -f /host-etc/pki/ca-trust/source/anchors/VitrumCA.pem
              fi
              if [ -d /host-usr/local/share/ca-certificates ]; then
                rm -f /host-usr/local/share/ca-certificates/VitrumCA.crt
              fi
              # Run the appropriate trust store update on the host via nsenter
              nsenter --target 1 --mount -- sh -exc "
                if command -v update-ca-trust >/dev/null 2>&1; then
                  update-ca-trust
                elif command -v update-ca-certificates >/dev/null 2>&1; then
                  update-ca-certificates
                else
                  echo \"WARNING: no CA trust update tool found on host\" >&2
                fi
              "
'

declare -gx repr_VITRUM_CA_INSTALLER_YAML=$(declare -p VITRUM_CA_INSTALLER_YAML)
declare -gx repr_VITRUM_COREDNS_PATCH=$(declare -p VITRUM_COREDNS_PATCH)
declare -gx repr_VITRUM_WEBHOOK_NGINX_CONF=$(declare -p VITRUM_WEBHOOK_NGINX_CONF)
declare -gx repr_VITRUM_WEBHOOK_NJS=$(declare -p VITRUM_WEBHOOK_NJS)
declare -gx repr_VITRUM_WEBHOOK_YAML=$(declare -p VITRUM_WEBHOOK_YAML)
declare -gx repr_VITRUM_MWC_YAML=$(declare -p VITRUM_MWC_YAML)
declare -gx repr_VITRUM_CA_INSTALLER_YAML_SCRIPT_INSTALL_CA=$(declare -p VITRUM_CA_INSTALLER_YAML_SCRIPT_INSTALL_CA)
declare -gx repr_VITRUM_CA_INSTALLER_YAML_SCRIPT_UNINSTALL_CA=$(declare -p VITRUM_CA_INSTALLER_YAML_SCRIPT_UNINSTALL_CA)
