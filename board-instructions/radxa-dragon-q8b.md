## Notes

- Use a 20 V USB-C power adapter.
- The board boots from USB, microSD, NVMe and UFS, in this order.
- A normal boot shows a green power LED and a blinking blue status LED.
- The UEFI firmware (EDK2) is in SPI NOR flash. To update it from Armbian, run:

```sh
sudo armbian-install bootloader --target mtd --yes
```

The command overwrites the SPI NOR. It first saves the old contents to `/var/backups/spinor-<date>-<time>.bin`. Copy this file to other media. A new image on UFS erases it.

## Installation to UFS

Armbian writes to the onboard UFS in EDL (Emergency Download) mode.

- Use [Armbian Imager](https://imager.armbian.com/). It writes the image over EDL. No other tool is necessary.
- Use an image with `-ufs` in the filename. An SD card image does not boot from UFS.
- On Linux, give your user access to USB ID `05c6:9008` and blacklist the `qcserial` driver. See [Writing the image](https://docs.armbian.com/getting-started/writing-the-image/#qualcomm).

1. Disconnect the power adapter.
2. Hold the **EDL** button.
3. Connect the USB-C port to your computer.
4. Release the **EDL** button.
5. Connect the 20 V power adapter.
6. On Linux, run `lsusb`. The board shows as `05c6:9008`. On Windows, Device Manager shows `Qualcomm HS-USB QDLoader 9008`.
7. Open Armbian Imager, select the board and the image, and write it.
8. Disconnect the power adapter and the USB cable. Connect the power adapter again to boot.

The Radxa page [Entering EDL Mode](https://docs.radxa.com/en/dragon/q8b/low-level-dev/edl-mode) shows the button and the port.

## Rescue

Use this if the board does not boot.

1. If the UEFI firmware still starts, boot Armbian from USB or a microSD card.
   Both come before NVMe and UFS in the boot order. To write the SPI NOR
   firmware again, run the update command above. Armbian has no restore
   command for the `spinor-*.bin` backup. Keep the backup for an EDL restore.
2. If the UEFI firmware does not start, put the board in EDL mode. Write the
   firmware as the Radxa page
   [Flashing BIOS Firmware](https://docs.radxa.com/en/dragon/q8b/low-level-dev/spi-fw)
   describes.

EDL mode is in the boot ROM. A broken UFS image or SPI NOR image cannot stop it.
