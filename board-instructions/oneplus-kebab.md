## Before you start

This guide covers **OnePlus 8T (`oneplus-kebab`)** models KB2001, KB2003 and KB2005 with the three-image Armbian UEFI build. It excludes the T-Mobile KB2007. OxygenOS 14 is the tested firmware baseline.

**Back up the phone before unlocking it.** Unlocking wipes user data. Repartitioning can destroy Android and all existing files. Keep backups and a stock restore method for your exact model on another computer. Leave the bootloader unlocked while running Armbian.

Use a trusted computer with [Android Platform-Tools](https://developer.android.com/tools/releases/platform-tools), SSH and a USB-C data cable. Run `fastboot` and `ssh` on the computer. Disconnect other phones and bootable USB drives.

## Download the three images

On the [Armbian download page for the OnePlus 8T](https://armbian.com/boards/oneplus-kebab), expand **Required files · 2** below the release you want. Look for **EFI** and **U-Boot**. Download both files and the main rootfs image from the same row.

Check the SHA256 checksums and decompress the files. You should have three images with the same filename prefix. Rename them as shown below and run the flashing commands from their directory.

| Filename ending after extraction | Local name | Destination |
| --- | --- | --- |
| `.u-boot.img` | `kebab.u-boot.img` | One Android boot slot, with U-Boot and USB recovery |
| `.efi.img` | `kebab.efi.img` | EFI system partition (`esp`), mounted at `/boot/efi` |
| `.rootfs.img` | `kebab.rootfs.img` | Linux partition (`linux`), mounted at `/` |

If you see the older `.boot_sm8250-oneplus-kebab.img` file, go back to the download page and choose a release with all three images listed above. Switching from the old layout requires a fresh UEFI rootfs. GRUB on the EFI partition uses the matching root filesystem's UUID to find Linux.

## Enter the OnePlus bootloader

If the phone is locked, enable Developer options by tapping the Android build number repeatedly, then enable **OEM unlocking**. Power off and hold both volume buttons and Power to enter bootloader fastboot. Connect the cable and check that `fastboot devices` lists only your 8T.

On a locked phone, run `fastboot oem unlock` and confirm the wipe on the phone. After the reset, return to bootloader fastboot. Use the original OnePlus bootloader for flashing and slot selection. U-Boot's own fastboot interface cannot flash these partitions.

```sh
fastboot devices
fastboot getvar current-slot
```

Record the slot and back up any existing system you intend to replace, including the selected boot partition.

## Partition the phone for the first installation

**Already have `linux` and `esp`?** If both partitions are large enough and you are ready to overwrite them, skip to **Flash the images**. Do not shrink `userdata` again.

On a stock 8T, Android's `userdata` is the last partition on the main storage disk and takes up the remaining space. To make room for Armbian, shorten `userdata`, give most of the freed space to `linux` and save 500 MiB at the end for `esp`.

**This will destroy Android user data.** Back up your files first. Parted changes the partition boundary immediately. It [does not shrink the filesystem](https://www.gnu.org/software/parted/manual/parted.pdf#page=13) or preserve your Android installation.

### 1. Boot the built-in recovery

On your computer, start the downloaded U-Boot image without flashing it.

```sh
fastboot boot kebab.u-boot.img
```

U-Boot tries USB and internal EFI boot first. On a stock phone with no bootable EFI system, it should start recovery from RAM. If an existing Linux installation starts, leave its ESP intact.

Keep the USB cable connected. When your computer gets `172.16.42.2` over USB, log in with the recovery password `1234`. This password is public, so use a trusted computer.

```sh
ssh -o HostKeyAlias=kebab-recovery root@172.16.42.1
```

### 2. Find the last partition

In the SSH session, check that `cat /proc/cmdline` shows `kebab.recovery=1`. Use these commands to inspect the disk.

```sh
lsblk -o NAME,SIZE,TYPE,MOUNTPOINTS
parted -s /dev/sda unit MiB print free
```

Here are the last rows you might see **before resizing**. The Parted examples below simulate a 256 GB OnePlus 8T with `userdata` filling the rest of the disk. The final table shows the actual phone after partitioning.

```text
Disk /dev/sda: 241224MiB
...
Number  Start     End        Size       File system  Name         Flags
...
27      11080MiB  11380MiB   300MiB                  oem_cust2_b
28      11380MiB  241224MiB  229844MiB               userdata
```

Find `userdata` in Parted's **Name** column and read across that row. Its **Number** is `28`, its **Start** is `11380MiB` and its **End** matches the disk size. That is why there is no space for Linux yet.

Use your own disk and partition number throughout. Check in `lsblk` that the corresponding partition (`sda28` here) has no mount point. Only continue if `userdata` is unmounted and last on the disk.

In a second terminal on your **computer**, save the current partition table.

```sh
ssh -o HostKeyAlias=kebab-recovery root@172.16.42.1 'sfdisk --dump /dev/sda' > kebab-gpt.txt
```

Check that the file lists your partitions. You still need a separate backup of your files.

### 3. Make room for Linux

Back in the **recovery shell**, run `parted /dev/sda`. Type just the commands after each `(parted)` prompt.

```text
(parted) unit MiB
(parted) print
```

We chose `49591MiB` as the **new end** of `userdata`. With the start shown above, this leaves `49591 − 11380 = 38211 MiB` (about 37 GiB) for `userdata`. Check that `49591MiB` falls between **Start** and **End** on your phone and replace `28` with your partition number.

```text
(parted) resizepart 28 49591MiB
```

If you are ready to lose the Android data, answer `Yes` to the warning. Now check how much space you freed.

```text
(parted) print free

Number  Start     End        Size       File system  Name         Flags
...
28      11380MiB  49591MiB   38211MiB                userdata
        49591MiB  241224MiB  191633MiB  Free Space
```

The **Start** of `userdata` stays the same. Its **End** moves to `49591MiB`, and a large **Free Space** row appears below it. If you do not see that space, stop here.

### 4. Create `linux` and `esp`

Start Linux at 49592 MiB, just inside the space you freed. The minus signs below tell Parted to count backwards from the end of the disk. This gives Linux most of the space and leaves a 500 MiB ESP with 1 MiB of margin at the end.

```text
(parted) mkpart linux ext4 49592MiB -501MiB
(parted) mkpart esp fat32 -501MiB -1MiB
(parted) print

Number  Start      End        Size       File system  Name         Flags
...
29      49592MiB   240723MiB  191131MiB  ext4         linux
30      240723MiB  241223MiB  500MiB     fat32        esp          msftdata
```

Find `esp` under **Name**. Use the number at the start of that row (`30` here) to mark it as the EFI system partition.

```text
(parted) set 30 esp on
(parted) print free
(parted) quit
```

Here is how the last three partitions looked on the 256 GB OnePlus 8T after partitioning. Parted rounds the displayed positions.

| Number | Name | Start | End | Size | Flags |
| --- | --- | ---: | ---: | ---: | --- |
| 28 | userdata | 11380 MiB | 49591 MiB | 38211 MiB | |
| 29 | linux | 49592 MiB | 240723 MiB | 191131 MiB | |
| 30 | esp | 240723 MiB | 241223 MiB | 500 MiB | boot, esp |

On a smaller phone, expect a smaller `linux` partition. Check that both images fit and that `esp` has the `esp` flag. Skip formatting. The images already contain the filesystems.

Run `sync` in recovery, power off, then hold both volume buttons and Power to return to OnePlus fastboot.

## Flash the images

### 1. Check the phone and image sizes

On your **computer**, open a terminal in the folder with the three extracted images. Check that only your 8T is connected and see which slot is active.

```sh
fastboot devices
fastboot getvar current-slot
```

Choose **one** slot with working OnePlus firmware that you are prepared to overwrite. For example, if you choose **B**, U-Boot goes into `boot_b` and `boot_a` stays untouched. Both slots share `esp` and `linux`.

Check the space available for each image. For the U-Boot image, use the size of your chosen boot partition.

```sh
fastboot getvar partition-size:esp
fastboot getvar partition-size:linux
fastboot getvar partition-size:boot_b
fastboot getvar partition-size:boot_a
wc -c kebab.efi.img kebab.rootfs.img kebab.u-boot.img
```

Compare each image's byte count with its partition size. Fastboot may display hexadecimal bytes. The default FAT32 ESP uses 4096-byte sectors and needs at least 269484032 bytes (257 MiB). A 256 MiB partition is too small. If a label is missing or an image does not fit, stop. Never truncate an image.

### 2. Write the three images

**Run one command at a time.** Wait for each write to finish with `OKAY`. If any command fails, stop before changing the active slot or rebooting. Leave `userdata`, `dtbo_a` and `dtbo_b` untouched.

First write GRUB to the EFI partition.

```sh
fastboot flash esp kebab.efi.img
```

Next write the Linux filesystem. This is the largest image and may take several minutes.

```sh
fastboot -S 48M flash linux kebab.rootfs.img
```

Finally, write U-Boot and its built-in recovery. **Choose one row** below. Run the flash command first. Only after it succeeds, run the activation command in the same row.

| Slot | Flash U-Boot | Activate after `OKAY` |
| --- | --- | --- |
| B | `fastboot flash boot_b kebab.u-boot.img` | `fastboot set_active b` |
| A | `fastboot flash boot_a kebab.u-boot.img` | `fastboot set_active a` |

### 3. Check the active slot and reboot

```sh
fastboot getvar current-slot
```

Check that the result matches your choice (`b` in this example). If it does, reboot the phone.

```sh
fastboot reboot
```

## First login and boot checks

**Desktop images** open a graphical setup wizard on first boot. Use the OnePlus 8T touchscreen to create your account and set your password. If you prefer to finish setup from your computer, you can use SSH instead.

**Minimal (CLI) images** use text prompts. We recommend completing setup over SSH using the USB connection below.

### Set up over SSH

Connect the phone to your computer by USB. Once the computer gets `172.16.42.2` on the USB NCM network, run this command in a terminal on the computer.

```sh
ssh root@172.16.42.1
```

On a fresh image, enter the initial password `1234`. If asked whether to continue setup over SSH, type `y`. Follow the prompts to change the password and create your account. The separate recovery password remains `1234`.

### Check the boot slot

After setup, check the mounts and current slot over SSH or in a desktop terminal.

```sh
findmnt /
findmnt /boot/efi
cat /proc/cmdline
sudo qbootctl
systemctl status qbootctl.service
```

Expect the Linux filesystem at `/` and the ESP at `/boot/efi`. U-Boot passes the slot to GRUB through SMBIOS. Linux should receive exactly one `slot_suffix=_b` for B or `slot_suffix=_a` for A. Check that the same slot is active, bootable and marked successful. If it is missing or wrong, stop before updating U-Boot. Do not hard-code a suffix or set `abl_boot_partition_label`.

If you land in recovery instead, check the ESP flag, the matching EFI and rootfs images and the selected slot. SSH connectivity alone does not confirm that the installed system booted.

## Update U-Boot later

Kernel updates keep the kernel and initramfs under `/boot` on the Linux filesystem. They do not rewrite the Android boot slot. For an explicit U-Boot update, back up the current boot partition and preview the target from installed Armbian.

```sh
sudo kebab-install-uboot --dry-run
```

Confirm that the displayed UFS partition matches the running slot. Only then run `sudo kebab-install-uboot` to write and verify it. The installer includes `recovery.efi` from the installed `armbian-kebab-recovery` package. If it reports a missing recovery file, stop before writing. A normal kernel upgrade leaves the recovery snapshot unchanged.
