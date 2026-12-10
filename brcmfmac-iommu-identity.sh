#!/bin/sh
# /usr/local/sbin/brcmfmac-iommu-identity.sh
# Switch isolated Broadcom brcmfmac PCIe IOMMU group(s) to "identity"
# (passthrough) before brcmfmac binds, preventing Intel VT-d DMA-FQ PTE faults
# that wedge Broadcom Wi-Fi firmware during WPA2 handshakes.
#
# Safety: Only switches an IOMMU group when the matched device is the SOLE
# device in that group. Full Intel VT-d DMA protection remains active for
# USB-C/Thunderbolt and all other PCIe devices.
#
# Optional configuration: /etc/brcmfmac-iommu.conf
#   PCI_IDS="14e4:43a3"   # space-separated lowercase vendor:device hex pairs

PATH="/usr/sbin:/usr/bin:/sbin:/bin${PATH:+:$PATH}"

PCI_IDS="14e4:43a3"
if [ -r /etc/brcmfmac-iommu.conf ]; then
  # shellcheck disable=SC1091
  . /etc/brcmfmac-iommu.conf
fi
: "${PCI_IDS:=14e4:43a3}"
PCI_IDS="$(printf '%s' "$PCI_IDS" | tr 'A-Z' 'a-z')"

for dev in /sys/bus/pci/devices/*; do
  [ -r "$dev/vendor" ] && [ -r "$dev/device" ] || continue
  IFS= read -r vendor < "$dev/vendor" || continue
  IFS= read -r device < "$dev/device" || continue
  pair="$(printf '%s:%s' "${vendor#0x}" "${device#0x}" | tr 'A-Z' 'a-z')"

  matched=0
  set -f
  for target in $PCI_IDS; do
    if [ "$pair" = "$target" ]; then
      matched=1
      break
    fi
  done
  set +f
  [ "$matched" -eq 1 ] || continue

  # Only switch isolated IOMMU groups containing solely this device
  grp_count=0
  for member in "$dev"/iommu_group/devices/*; do
    [ -e "$member" ] || continue
    grp_count=$((grp_count + 1))
  done
  [ "$grp_count" -eq 1 ] || continue

  type_file="$dev/iommu_group/type"
  if [ -w "$type_file" ]; then
    IFS= read -r cur_type < "$type_file" || cur_type=""
    if [ "$cur_type" != "identity" ]; then
      echo identity > "$type_file" 2>/dev/null || true
    fi
  fi
done

exit 0
