#!/usr/bin/env bash
# Install per-device Intel IOMMU identity hook for Broadcom brcmfmac PCIe cards.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PCI_IDS_ARG=""
PCI_IDS_SET=0
RELOAD=1

usage() {
  cat <<'EOF'
Usage: sudo ./install.sh [--pci-ids "14e4:43a3 ..."] [--no-reload]

Options:
  --pci-ids IDS   Space-separated vendor:device hex PCI IDs (default: "14e4:43a3").
                  Writes /etc/brcmfmac-iommu.conf when specified.
  --no-reload     Install files without reloading brcmfmac live (recommended over Wi-Fi SSH).
  -h, --help      Show this help message and exit.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --pci-ids)
      [[ $# -ge 2 ]] || { echo "ERROR: --pci-ids requires a value (e.g. '14e4:43a3')" >&2; exit 2; }
      PCI_IDS_ARG="$2"
      PCI_IDS_SET=1
      shift 2
      ;;
    --no-reload)
      RELOAD=0
      shift
      ;;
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

validate_pci_ids() {
  local raw="$1"
  local -a tokens=()
  local -a cleaned=()
  local tok

  # Reject newlines or shell metacharacters before tokenizing
  if [[ "${raw}" == *$'\n'* || "${raw}" == *$'\r'* ]]; then
    echo "ERROR: --pci-ids must be a single line of space-separated vendor:device hex pairs." >&2
    return 1
  fi
  read -r -a tokens <<< "${raw}"
  if [[ ${#tokens[@]} -eq 0 ]]; then
    echo "ERROR: --pci-ids must specify at least one vendor:device pair (e.g. 14e4:43a3)." >&2
    return 1
  fi
  for tok in "${tokens[@]}"; do
    if ! [[ "${tok}" =~ ^[0-9a-fA-F]{4}:[0-9a-fA-F]{4}$ ]]; then
      echo "ERROR: Invalid PCI ID '${tok}'. Expected format 'vvvv:dddd' (e.g. 14e4:43a3, without brackets or 0x)." >&2
      return 1
    fi
    cleaned+=("${tok,,}")
  done
  printf '%s\n' "${cleaned[*]}"
}

NORMALIZED_PCI_IDS=""
if [[ "${PCI_IDS_SET}" -eq 1 ]]; then
  NORMALIZED_PCI_IDS="$(validate_pci_ids "${PCI_IDS_ARG}")" || exit 2
fi

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

echo "==> Installing pre-load IOMMU hook..."
install -Dm755 -o root -g root "${SCRIPT_DIR}/brcmfmac-iommu-identity.sh" \
  /usr/local/sbin/brcmfmac-iommu-identity.sh
install -Dm644 -o root -g root "${SCRIPT_DIR}/brcmfmac-iommu.conf" \
  /etc/modprobe.d/brcmfmac-iommu.conf

if [[ "${PCI_IDS_SET}" -eq 1 ]]; then
  echo "==> Writing /etc/brcmfmac-iommu.conf (PCI_IDS=\"${NORMALIZED_PCI_IDS}\")..."
  tmp_conf="$(mktemp)"
  trap 'rm -f "${tmp_conf}"' EXIT
  printf 'PCI_IDS="%s"\n' "${NORMALIZED_PCI_IDS}" > "${tmp_conf}"
  install -Dm644 -o root -g root "${tmp_conf}" /etc/brcmfmac-iommu.conf
fi

ACTIVE_IDS="14e4:43a3"
if [[ -r /etc/brcmfmac-iommu.conf ]]; then
  # shellcheck disable=SC1091
  . /etc/brcmfmac-iommu.conf
  ACTIVE_IDS="${PCI_IDS:-14e4:43a3}"
fi
read -r -a TARGET_IDS <<< "${ACTIVE_IDS}"

echo "==> Verifying modprobe install rule..."
modprobe --show-depends brcmfmac

scan_matching_devices() {
  local dev v d pair target bdf type_file cur
  local -a members=()
  MATCHED_DEVS=()
  NEEDS_RELOAD=0
  SHARED_GROUP=0

  for dev in /sys/bus/pci/devices/*; do
    [[ -r "${dev}/vendor" && -r "${dev}/device" ]] || continue
    v="$(cat "${dev}/vendor")"
    d="$(cat "${dev}/device")"
    pair="${v#0x}:${d#0x}"
    pair="${pair,,}"

    for target in "${TARGET_IDS[@]}"; do
      if [[ "${pair}" == "${target,,}" ]]; then
        bdf="$(basename "${dev}")"
        MATCHED_DEVS+=("${dev}")
        type_file="${dev}/iommu_group/type"
        if [[ -r "${type_file}" ]]; then
          cur="$(cat "${type_file}")"
          members=()
          for m in "${dev}"/iommu_group/devices/*; do
            [[ -e "${m}" ]] && members+=("$(basename "${m}")")
          done
          echo "  ${bdf} (${pair}) IOMMU group type: ${cur} (group devices: ${members[*]})"
          if [[ ${#members[@]} -gt 1 ]]; then
            echo "  WARNING: ${bdf} shares an IOMMU group with other devices (${members[*]})." >&2
            echo "           Refusing to switch a shared IOMMU group to identity." >&2
            SHARED_GROUP=1
          elif [[ "${cur}" != "identity" ]]; then
            NEEDS_RELOAD=1
          fi
        else
          echo "  ${bdf} (${pair}): no iommu_group/type found (IOMMU may be disabled)"
        fi
        break
      fi
    done
  done
}

echo "==> Checking matching PCI device(s)..."
scan_matching_devices

if [[ ${#MATCHED_DEVS[@]} -eq 0 ]]; then
  echo "  Warning: no PCI device matched (${ACTIVE_IDS}). Check 'lspci -nn | grep -i broadcom'."
elif [[ "${NEEDS_RELOAD}" -eq 1 ]]; then
  if [[ "${RELOAD}" -eq 0 ]]; then
    echo "  Note: --no-reload specified. Reboot (or reload brcmfmac) for identity mode to take effect."
  elif [[ ! -d /sys/module/brcmfmac ]]; then
    echo "==> brcmfmac is not currently loaded; applying identity mode directly..."
    /usr/local/sbin/brcmfmac-iommu-identity.sh
    scan_matching_devices
  else
    echo "==> Reloading brcmfmac so the new hook takes effect immediately..."
    holders=()
    for h in /sys/module/brcmfmac/holders/*; do
      [[ -e "${h}" ]] && holders+=("$(basename "${h}")")
    done
    for h in "${holders[@]}"; do
      modprobe -r "${h}" 2>/dev/null || true
    done
    modprobe -r brcmfmac 2>/dev/null || true

    if [[ -d /sys/module/brcmfmac ]]; then
      echo "  WARNING: Could not unload brcmfmac while in use; restoring holders." >&2
      for h in "${holders[@]}"; do
        modprobe "${h}" 2>/dev/null || true
      done
      echo "  Reboot so brcmfmac loads cleanly with the new IOMMU identity hook." >&2
    else
      sleep 1
      modprobe brcmfmac
      for h in "${holders[@]}"; do
        modprobe "${h}" 2>/dev/null || true
      done
      echo "==> Updated IOMMU group type:"
      scan_matching_devices
      if [[ "${NEEDS_RELOAD}" -eq 1 ]]; then
        echo "  WARNING: IOMMU group did not switch to identity live. Reboot to verify." >&2
      fi
    fi
  fi
fi

echo "==> Done!"
