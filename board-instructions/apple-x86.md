## Before you start

This image is for Intel Macs with the Apple T2 chip (2018 to 2020), such as the MacBook Pro 16-inch 2019. It boots from a USB drive and leaves the internal disk alone.

Older Intel Macs, without the T2 chip, should also boot, but are not tested. Nvidia and older AMD (Radeon) graphics have no driver in this image.

On a Mac with the T2 chip, allow it to boot Linux from USB:

1. Hold **Command-R** at power on to start macOS Recovery.
2. Open **Utilities** > **Startup Security Utility**.
3. Set **Secure Boot** to **No Security**.
4. Set **External Boot** to **Allow booting from external media**.

## Installation

1. Write the image to a USB drive.
2. Hold **Option** at power on. Select the **EFI Boot** drive.
3. GRUB starts Armbian.

## Wi-Fi and Bluetooth

Apple's Wi-Fi and Bluetooth firmware is not included. If macOS is still on the internal disk, copy the firmware from there:

```sh
sudo armbian-apple-firmware
```

## Boot options

GRUB on these Macs does not take **Ctrl-X** or **F10**, so you cannot boot an edited entry. To add kernel arguments, press **c**, run `set extra="foo=1 bar"`, press **Esc**, then select an entry. The debug entries boot without the AMD GPU or without Wi-Fi, on the screen or on a USB serial console (`ttyUSB0`).
