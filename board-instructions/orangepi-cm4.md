## Hardware revision

The board configuration has been tested on the Orange Pi CM4 V1.3.1.

## Internal storage

The board can boot Armbian from microSD or the onboard eMMC.

Do not keep the same Armbian image on microSD and eMMC at the same time. Both copies use the same filesystem UUIDs.

For eMMC boot, remove the microSD card before the first boot and let the root filesystem expand.

## Serial console

The debug UART uses 1500000 baud, 8N1.

- Mainline images use `ttyS2`.
- Vendor images use `ttyFIQ0`.
