# ugos-mt7925u-usb

Build kit for a reliable **mt7925u** (USB) Wi‑Fi setup on **UGREEN NAS models running UGOS Pro**, for USB Wi‑Fi 7 adapters with the MediaTek MT7925U chip (for example the Netgear Nighthawk A9000, USB ID `0846:9072`).

It installs two things together:

1. a **patched mt76 driver**, built on the NAS itself against the NAS's own kernel inside a throwaway Docker container, which refuses to install anything that does not match the running kernel;
2. the **August 2026 MT7925 firmware** from linux-firmware, downloaded and checked against pinned SHA-256 checksums.

> **Status: experimental, tested on one device.**
> UGREEN DXP2800 GT, UGOS Pro (Debian 12 based), kernel 6.18.15, Netgear A9000.
> Use at your own risk. Loading self-built kernel modules can crash the NAS. Keep a wired network connection available while testing.

## The problem

With the stock UGOS driver, the MT7925U firmware occasionally hangs. The kernel log shows lines such as

```
mt7925u 2-4:1.0: Message 00020008 (seq 1) timeout
mt7925u 2-4:1.0: Failed to get patch semaphore
mt7925u 2-4:1.0: chip reset failed
```

after which Wi‑Fi stays down until the adapter is unplugged or the NAS is rebooted.

## What this kit changes

| | Stock UGOS 6.18.15 | This kit |
|---|---|---|
| Driver | stock mt76: after a firmware hang, Wi‑Fi stays down | mt76 with 7 stable-branch fixes: a firmware hang is followed by a chip reset, and Wi‑Fi returns after about 4 s |
| MT7925 firmware | October 2026 build (`20261016…`), hangs under heavy upload | August 2026 build (`20260813…`), no hangs seen so far |

## Firmware

The hangs are tied to the **October 2026** MT7925 firmware (patch build `20261016232915a`, RAM build `20261016233029`). A report by Devin Wittmayer on the Linux kernel mailing list describes the same symptoms with an A9000 on USB 3: uploads stalled with `Message 00020016 timeout` in 6 of 21 runs on the October build and in 0 of 26 runs on the **August 2026** build (`20260813113015a` / `20260813113118`, linux-firmware commit `3c11e660d3a8`): <https://lists.openwall.net/linux-kernel/2026/11/19/3217>.

The test device first ran the patched driver on the October firmware, then switched to the August firmware. Results from the Wi‑Fi logger:

| Firmware | Logged | Hangs | Notes |
|---|---|---|---|
| October 2026 (`20261016…`) | 12.8 h | 6 | during heavy uploads on a 160 MHz channel; each recovered by itself thanks to the patched driver |
| August 2026 (`20260813…`) | 9.7 h so far | 0 | includes copies of 15 GB and 25 GB from the NAS at about 55 MB/s without a stall; longer run in progress |

`Install-NasMt76.ps1 -Mode try` and `-Mode persist` install the August firmware before the driver. The two files are downloaded on the PC from the pinned linux-firmware commit on gitlab.com and installed only if their SHA-256 matches. The original firmware is first copied to `/lib/firmware/mediatek/mt7925/backup-original`; `-Mode undo` puts it back. A UGOS update may replace the firmware files, which is one more reason to run `-Mode undo` before an update and install again afterwards.

## What it consists of

* **`patches/01`–`07`**: mt76 fixes taken unchanged from the stable kernel branch linux‑6.18.y, applied to the 6.18.15 source:

  | Patch | Fix | Author | Upstream commit |
  |---|---|---|---|
  | 01 | mt792x: describe USB WFSYS reset with a descriptor (preparation for 02) | Sean Wang | `e6f48512c1ce` |
  | 02 | mt792x: fix mt7925u USB WFSYS reset handling | Sean Wang | `56154fef47d1` |
  | 03 | mt7925: cancel pending mlo_pm_work | Wentao Guan | `2889e84282dd` |
  | 04 | mt7925: cancel mlo_pm_work on stop | Devin Wittmayer | `81faf578320d` |
  | 05 | mt7925: cancel mlo_pm_work on the USB stop path | Devin Wittmayer | `9f299215d1d8` |
  | 06 | mt7925: fix potential deadlock in mt7925_roc_abort_sync | Sean Wang, co-developed by Quan Zhou | `dd08ca3f092f` |
  | 07 | mt792x: fix use-after-free in mt76_rx_poll_complete | Eason Lai | `217f9e7bb025` |

  Patch 02 is the one that makes the chip reset work on mt7925u; the others fix crashes and hangs in the same reset and teardown paths.

* **`patches/90-ugos-compat-leds.patch`**: the UGOS kernel adds two members to `struct led_classdev` and `struct led_trigger` that upstream Linux does not have. mt76 embeds these structs, so without this patch the module's memory layout would not match the running kernel. The member positions come from the NAS's own BTF type information.

* **`nas/build.sh`**: runs in a `debian:12` container on the NAS (gcc‑12, the compiler of the UGOS 6.18 kernel). Downloads the kernel source for the NAS's kernel version from kernel.org, applies the patches, takes a Debian kernel config as a base, aligns it with the NAS's module lists (`nas/align.py`) and `nas/extra-config.txt`, and builds only the mt76 directory.

* **`nas/compare.py`**: the safety gate. Before anything can be installed it checks that
  1. every built module carries the NAS's exact `vermagic`;
  2. the same set of mt76 modules is built as the NAS has;
  3. every kernel struct the new modules use has the same size and member offsets as in the NAS's own BTF (`/sys/kernel/btf`), with special attention to structs that mt76 embeds by value;
  4. every symbol the modules import exists in the running kernel.

  Result: `PASS - safe to try loading` or `FAIL - do NOT install`.

  On UGOS 6.18.15 a passing run still lists 7 non-critical mismatches (`inode`, `inode_operations`, `kstat`, `super_block`, `super_operations`, `file_system_type`, `task_struct`). These are UGREEN's own file-system and permission fields, added after all existing members, so no shared member moves; mt76 does not embed any of these structs. A mismatch in a struct that mt76 embeds is reported as `CRIT` and fails the gate.

* **PowerShell scripts** to drive all of it from a Windows PC over SSH.

No compiled modules and no firmware files are included. Modules only load on the exact kernel they were built for, and the firmware is downloaded from linux-firmware at install time.

## Requirements

* UGREEN NAS with UGOS Pro, SSH enabled, an account with sudo rights.
* Docker on the NAS (the Docker app from the UGOS app centre).
* Internet access on the NAS during the build (kernel.org, deb.debian.org, Docker Hub). A wired connection is the safest choice.
* Several GB free on a data volume for the work folder.
* A Windows PC with PowerShell 5.1 or 7, the built-in OpenSSH client, and internet access to gitlab.com for the firmware download.

## Setup

1. Copy `nas-config.example.psd1` to `nas-config.psd1` and fill in the NAS address, the SSH user, optionally an SSH key, and a work folder on a data volume, e.g. `/volume1/docker/kbuild`. The file is ignored by git.
2. Each script asks for the SSH key passphrase (or SSH password) and then the sudo password on the NAS.

## Usage

```powershell
.\Build-NasMt76.ps1                 # build + safety gate, installs nothing (takes a while the first time)
.\Install-NasMt76.ps1 -Mode try     # install the August firmware, load the new driver until the next reboot
.\Install-NasMt76.ps1 -Mode status  # which driver and firmware are in use, Wi-Fi link, recent kernel messages
.\Install-NasMt76.ps1 -Mode persist # install the August firmware, use the new driver at every boot
.\Install-NasMt76.ps1 -Mode undo    # back to the stock driver and the original firmware (reboot afterwards)
```

`Test-NasMt76.ps1` re-runs only the safety gate on an existing build.

`-Mode try` installs the firmware, unloads the stock modules and loads the new ones, so the chip starts on the August firmware right away; a reboot restores the stock driver but keeps the August firmware. `-Mode persist` installs the firmware, copies the modules to `/lib/modules/<kernel>/updates/mt76` and runs `depmod`; it takes effect at the next reboot. The stock module files are never modified. Loaded self-built modules show taint flags `OE` (`O` out of tree, `E` unsigned), which is expected.

### Before every UGOS update

Run `.\Install-NasMt76.ps1 -Mode undo` **before** updating UGOS. After the update, run `Build-NasMt76.ps1` again: it picks up the new kernel version automatically. If the patches no longer apply, or the safety gate fails, nothing is installed.

## Wi‑Fi freeze logger

`WifiLogger-Nas.ps1 -Mode start|status|report|stop` records every 10 seconds: traffic, adapter temperature, signal, link rate, system load, and whether the firmware hung. `-Mode report` prints the two minutes before each hang. It writes only to the work folder and stops at reboot.

## Limitations

* Tested only on a DXP2800 GT with UGOS kernel 6.18.15. Other UGREEN models with the same kernel should behave the same, but this is not verified.
* The patches were picked for 6.18.15. On another kernel version they may fail to apply; the build then stops.
* `nas/extra-config.txt` holds config options found to differ between the Debian base config and the UGOS 6.18.15 kernel. Another UGOS kernel may need different entries; the safety gate reports layout mismatches if so.
* The `try` and `persist` modes load both mt7921u and mt7925u; only the one with matching hardware binds to a device.

## Credits

* **Patch authors:** Sean Wang, Quan Zhou and Eason Lai (MediaTek), Wentao Guan (UnionTech) and Devin Wittmayer wrote the fixes in patches 01–07. Each patch file keeps its original upstream header with the author, every sign-off and the mailing-list link.
* **Maintainers:** Felix Fietkau maintains mt76 and merged the fixes; Greg Kroah-Hartman and Sasha Levin brought them to the stable branch linux‑6.18.y.
* **Firmware finding:** Devin Wittmayer's report on the Linux kernel mailing list linked the USB upload stalls to the October 2026 firmware and showed that the August 2026 build does not have them.
* **Firmware:** MediaTek, distributed through [linux-firmware](https://gitlab.com/kernel-firmware/linux-firmware).

## Licence

* `patches/`: GPL‑2.0, like the Linux kernel they modify (`LICENSES/GPL-2.0.txt`). Patches 01–07 are unchanged upstream commits by their original authors (see Credits).
* Everything else: MIT (`LICENSE`).

Not affiliated with UGREEN, Netgear or MediaTek.
