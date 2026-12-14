## Before you start

- This is for the OnePlus 8T (kebab): model KB2001, KB2003 or KB2005. The T-Mobile KB2007 can't be unlocked the normal way and isn't supported.
- Installing erases the phone, and Android will be gone. OnePlus's MSM Download Tool puts stock Android back.
- Update Android to the latest OxygenOS first. Armbian was tested on OxygenOS 14 firmware.
- The image is not a microSD image. It has a rootfs image and an Android boot image for fastboot. Both are compressed: uncompress them (`xz -d`) before you flash them.
- You need a computer with `fastboot` (Android platform-tools) and a USB-C cable.
- On macOS, `fastboot` 37 can't flash `userdata`. Use platform-tools 35.0.2.

## Installation

1. Unlock the bootloader. In Android, go to Settings > About phone and tap the build number until Developer options appear. Turn on OEM unlocking. Then power the phone off and hold volume up + volume down + power until fastboot mode appears. Connect it and run `fastboot oem unlock`, then confirm on the phone. This wipes the phone, and it restarts into Android setup.
2. Power off again and go back into fastboot mode (volume up + volume down + power).
3. Flash the rootfs image to `userdata` and the boot image to `boot_a`, set slot A active and reboot:

```sh
fastboot -S 48M flash userdata Armbian_*.rootfs.img
fastboot flash boot_a Armbian_*.boot_sm8250-oneplus-kebab.img
fastboot set_active a
fastboot reboot
```

4. Leave the cable in. The screen shows the Armbian logo and stays there: that is the first-run setup, waiting for a keyboard. Within a minute the phone appears as a USB network device. Log in with `ssh root@172.16.42.1`. The password is `1234`. When it asks `Continue it here?`, answer `y` and finish the setup over SSH.

## Notes

- A short press of the power button shuts the phone down. With the cable in, it restarts instead.
- Hold power + volume up to force a restart.
- Wi-Fi doesn't work yet (the PCIe PHY fails to start). Use the USB network.
- Leave the stock `dtbo` partitions as they are. The Armbian kernel boots with them.
- Kernel updates write the boot partition of the active slot. To always use one slot, set `abl_boot_partition_label=boot_a` or `boot_b` in `/boot/armbianEnv.txt`.
