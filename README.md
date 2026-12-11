# brcmfmac-iommu-fix

> Maintained by Tim Norman ([`@tnorman42`](https://github.com/tnorman42)). Co-developed with Google Antigravity (Gemini 4 Neon) and reviewed by Tim.

Least-privilege fix for Broadcom PCIe Wi-Fi (`brcmfmac`) firmware crashes caused by Intel VT-d IOMMU (`DMA-FQ`) faults on Linux — **without** globally disabling VT-d (`intel_iommu=off` or `iommu=pt`).

## The Problem

Upstream Linux commit `f0ba5fd51ff2` (*"wifi: brcmfmac: Set DMA direction for msgbuf packet IDs"*) changed `brcmfmac`'s `msgbuf->rx_pktids` DMA mapping from `DMA_BIDIRECTIONAL` to `DMA_FROM_DEVICE` (write-only from the device's perspective in Intel VT-d page tables). Because Broadcom PCIe firmware (`BCM4350`, `BCM43602`, `BCM4364`) also reads back from posted RX buffers, Intel VT-d (`DMA-FQ`) rejects the access on kernels carrying `f0ba5fd51ff2` without its upstream fix:

```text
DMAR: [DMA Read NO_PASID] Request device [02:00.0] fault addr 0xff...... [fault reason 0x06] PTE Read access is not set
```

Once VT-d rejects `brcmfmac`'s `msgbuf` DMA during association/EAPOL handshakes, the Broadcom firmware wedges:

```text
brcmf_msgbuf_query_dcmd: Timeout on response for query command
brcmf_run_escan: error (-5)
```

After that, Wi-Fi fails to connect and stops seeing nearby networks until the module is reloaded or the laptop is rebooted.

Upstream Linux already fixed this regression in commit [`7ed5dce55fa8`](https://git.kernel.org/linus/7ed5dce55fa8393972b1bf2bf5af1c818c5e7dc2) (*"wifi: brcmfmac: map msgbuf RX packet IDs bidirectional"*), mapping `msgbuf->rx_pktids` back to `DMA_BIDIRECTIONAL`. This repo provides a least-privilege workaround for distribution kernels that shipped `f0ba5fd51ff2` before backporting `7ed5dce55fa8` (for example, Ubuntu 26.04 `resolute` `linux` `7.0.0-45.45` via `LP: #2173979`, still present in `7.0.0-48.48`).

## Why Not `intel_iommu=off` or `iommu=pt`?

Most forum workarounds tell you to disable Intel VT-d globally in GRUB (`intel_iommu=off` or `iommu=pt`). That strips IOMMU DMA isolation from **every** device on the system — including external USB-C / Thunderbolt ports.

Because the Broadcom Wi-Fi card sits in its own isolated IOMMU group, Linux lets you switch **only that single device's IOMMU group** to `identity` (passthrough) via sysfs (`/sys/bus/pci/devices/<BDF>/iommu_group/type`) right before `brcmfmac` binds. The helper explicitly verifies the device is the sole member of its IOMMU group before switching, leaving every other group in full `DMA-FQ` (or `DMA`) protection.

## Hardware Applicability

- **Tested on:** Apple `MacBook10,1` (2017 12-inch MacBook, Broadcom `BCM4350` PCI ID `14e4:43a3`), Ubuntu 26.04.1 LTS, Linux `7.0.0-48-generic`.
- **Expected to apply to:** Other Intel MacBooks and Linux laptops with isolated Broadcom PCIe `brcmfmac` cards hitting VT-d `DMAR` faults from `f0ba5fd51ff2`:
  - `BCM4350` (`14e4:43a3`, default): `MacBook8,1`, `MacBook9,1`, `MacBook10,1`, `MacBookPro13,1`, `MacBookPro14,1`.
  - `BCM43602` (`14e4:43ba`, via `--pci-ids "14e4:43ba"`): `MacBookPro13,2`/`13,3`, `MacBookPro14,2`/`14,3`.
  - `BCM4364` (`14e4:4464`, via `--pci-ids "14e4:4464"`): 2018–2020 T2-era Intel Macs (with extracted Apple Wi-Fi firmware).
  - *Only `MacBook10,1` has been directly tested so far.*

> **Note on WPA3 / 6 GHz:** The 2015 `BCM4350` hardware/firmware (`7.35.180.133`) does not support WPA3-SAE or 6 GHz. That is a hardware/firmware limitation unrelated to IOMMU; use WPA2 or WPA2/WPA3 transition mode on 2.4/5 GHz for APs and phone hotspots.

## How It Works

1. `/usr/local/sbin/brcmfmac-iommu-identity.sh` scans `/sys/bus/pci/devices/*` for matching Broadcom PCI IDs (default `14e4:43a3`), verifies the device is the sole member of its IOMMU group, and writes `identity` to `iommu_group/type` if not already set. It always exits `0` so it can never prevent `brcmfmac` from loading.
2. `/etc/modprobe.d/brcmfmac-iommu.conf` runs the helper automatically before `brcmfmac` loads — covering cold boot (`systemd-udevd`), sleep/hibernate reload hooks, and manual `modprobe` invocations.

> **Upstream status:** Fixed upstream in Linux commit [`7ed5dce55fa8`](https://git.kernel.org/linus/7ed5dce55fa8393972b1bf2bf5af1c818c5e7dc2) (*"wifi: brcmfmac: map msgbuf RX packet IDs bidirectional"*), reverting `msgbuf->rx_pktids` from `DMA_FROM_DEVICE` (introduced by `f0ba5fd51ff2`) back to `DMA_BIDIRECTIONAL`. Use this hook as a least-privilege bridge on kernels that include `f0ba5fd51ff2` without `7ed5dce55fa8` yet; once your distro kernel backports `7ed5dce55fa8`, run `sudo ./uninstall.sh` and reboot to restore full VT-d DMA translation on the Wi-Fi card as well.

## Install

```bash
git clone https://github.com/tnorman42/brcmfmac-iommu-fix.git
cd brcmfmac-iommu-fix
sudo ./install.sh
```

To target different Broadcom PCI IDs (check yours with `lspci -nn | grep -i broadcom`):

```bash
sudo ./install.sh --pci-ids "14e4:43a3 14e4:43ba"
```

Pass `--no-reload` if you are installing from a live environment or over a Wi-Fi SSH session (live reload briefly interrupts Wi-Fi; local NetworkManager reconnects automatically).

## Verify

Check that **only** your Broadcom Wi-Fi card's isolated IOMMU group is `identity` and all others remain `DMA-FQ` (or `DMA`):

```bash
for g in /sys/kernel/iommu_groups/*/type; do
  dir="$(dirname "$g")"
  printf "group %-2s %-8s %s\n" "$(basename "$dir")" "$(cat "$g")" "$(ls "$dir/devices" | tr '\n' ' ')"
done
```

After connecting to 5 GHz WPA2, confirm the following command produces empty output (use `sudo` if required by your distro):

```bash
journalctl -b -k | grep -iE 'DMAR:.*fault|brcmf_msgbuf'
```

## Uninstall

```bash
sudo ./uninstall.sh
```

Then reboot to return the card to the kernel's default IOMMU domain.

## License

Dedicated to the public domain under **CC0 1.0 Universal** ([LICENSE](LICENSE)). No rights reserved; no attribution required.
