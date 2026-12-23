## Before you start

This image is for Macs with the Apple M1 or M2 chip, including the Pro, Max and Ultra variants. Macs with M3 or newer chips are not supported.

Armbian installs next to macOS on the internal disk. macOS stays, and you select the system at power on. You need:

- macOS 13.5 or newer.
- Free space on the internal disk. The installer shows the minimum and lets you shrink macOS.
- The password of a macOS administrator account.
- An internet connection.

Make a backup of your data in macOS before you start.

## Installation

1. In macOS, open **Terminal**.
2. Run the installer:
   ```sh
   curl -sL https://k-space.ee.armbian.com/incoming/apple-arm64/install | sh
   ```
3. Follow the installer. Select the free space or shrink macOS, then select **Armbian**.
4. When the installer tells you, shut down the Mac. Wait 15 seconds.
5. Hold the power button until **Loading startup options** shows. Select **Armbian**.
6. Follow the steps on the screen. macOS Recovery asks for your administrator user name and password to allow Armbian to boot.
7. The Mac restarts and Armbian starts its first-run setup.

## Select the system at power on

Hold the power button until **Loading startup options** shows. Then select **Armbian** or **Macintosh HD**. To change the default, select a system, hold **Option**, and click **Always Use**.

## Wi-Fi and Bluetooth

The installer copies the Wi-Fi and Bluetooth firmware from macOS. Armbian loads it at every boot. You do not need to install firmware.

## Known limits

- Thunderbolt, DisplayPort over USB-C and Touch ID do not work.
- The Mac Pro (2023) is not supported.
