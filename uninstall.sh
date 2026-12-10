#!/usr/bin/env bash
# Remove the per-device Intel IOMMU identity hook for Broadcom brcmfmac.
set -euo pipefail

usage() {
  echo "Usage: sudo ./uninstall.sh"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

rm -f \
  /etc/modprobe.d/brcmfmac-iommu.conf \
  /usr/local/sbin/brcmfmac-iommu-identity.sh \
  /etc/brcmfmac-iommu.conf

echo "Removed brcmfmac-iommu-fix hooks."
echo "Reboot (or unload brcmfmac, write 'auto' to iommu_group/type, and reload brcmfmac) to return to the kernel default IOMMU domain."
