## Before you start

- The image is not a microSD image. It has a rootfs image and an Android boot image for fastboot.
- The Armbian kernel boots from the `boot_b` partition.
- The kernel finds the root file system by UUID. Flash the rootfs image to a free partition.

## Installation

1. Put the device in fastboot mode.
2. Flash the rootfs image to a free partition. Flash the boot image to `boot_b`. Set slot B active:

```sh
fastboot flash <partition> Armbian_*.rootfs.img
fastboot flash boot_b Armbian_*.boot_sm8250-oneplus-kebab.img
fastboot set_active b
```

## Charging and USB-C

The `current` kernel (6.18) has this support. The `edge` kernel does not.

- The phone charges from the USB-C port. It asks a USB-PD charger for 9 V at 2 A. A charger without USB-PD gives 5 V.
- The charge current is 1.1 A. The phone charges only when the battery is between 0 °C and 45 °C.
- The USB-C port is also a USB host port. It gives 5 V to a USB device, at USB 3 speed.
- Charging and USB host power do not run together.

Read the charger state:

```sh
cat /sys/class/power_supply/mp2650-charger/status
cat /sys/class/power_supply/mp2650-charger/health
```

Stop the charge at 80 %. The range is 40 to 100, and 100 is the default. The charge starts again below `charge_control_start_threshold` (default 75):

```sh
echo 80 | sudo tee /sys/class/power_supply/mp2650-charger/charge_control_end_threshold
```

Stop charging, then allow it again:

```sh
echo inhibit-charge | sudo tee /sys/class/power_supply/mp2650-charger/charge_behaviour
echo auto | sudo tee /sys/class/power_supply/mp2650-charger/charge_behaviour
```

- `health` shows `Unspecified failure` after a charger error. Charging then stays off. Restart the phone.
- `health` shows `Over voltage` when the battery is above 8.80 V. Charging then stays off.
- Suspend is not tested.

## Notes

- An Android update can change the active slot. If the Armbian kernel is in `boot_a`, set `abl_boot_partition_label=boot_a` in `/boot/armbianEnv.txt`.
- The [Xiaomi Elish flashing guide](https://github.com/amazingfate/armbian-xiaomi-elish/wiki/Flashing-Guide) shows the same flow, with a partition example.
