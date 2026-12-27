## Before you start

- The Qidi Q2 (`X-9-1`, RK3308B-S) has no microSD slot; the boot ROM loads the bootloader from internal eMMC (`/dev/mmcblk0`).
- Back up the first 16 MiB (ideally the full eMMC) before making changes so you can return to stock firmware.
- Opening the enclosure is not required if you have SSH access to the stock Linux system; it is only needed for Maskrom recovery (`rkdeveloptool`).

## Installation

1. Write the Armbian image to a USB flash drive:
   ```sh
   dd if=Armbian-*.img of=/dev/sdX bs=4M conv=fsync status=progress
   ```
2. Copy `u-boot-rockchip.bin` from the Armbian U-Boot package (or extract it from the image: `dd if=Armbian-*.img of=u-boot-rockchip.bin bs=512 skip=64 count=32704`) to the printer over SSH.
3. Back up the stock bootloader area and flash mainline U-Boot:
   ```sh
   dd if=/dev/mmcblk0 of=/root/emmc-first16m.bak bs=1M count=16 conv=fsync
   dd if=u-boot-rockchip.bin of=/dev/mmcblk0 bs=512 seek=64 conv=fsync
   sync
   ```
4. Insert the USB flash drive and reboot. Mainline U-Boot (`v2026.10`) prioritizes USB boot before eMMC.

## Install to internal storage

1. After booting Armbian from USB, run `armbian-install` (or write the `.img` directly to `/dev/mmcblk0`) to install to the internal eMMC. This replaces the stock Qidi partition table.
2. Power off, unplug the USB flash drive, and power on.

## Notes

- Serial console: `UART3` (`0xff0d0000`, `115200n8`, `ttyS3`).
- Recovery: follow Qidi's stock Q2 eMMC recovery guide on the [Qidi Wiki](https://wiki.qidi3d.com/en/Q2) (Rockchip Maskrom/LOADER mode via the internal USB-C port with `rkdeveloptool` or `RKDevTool`).
