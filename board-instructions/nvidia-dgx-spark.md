## Before you start

These images are for NVIDIA GB10 machines (DGX Spark series), such as the NVIDIA DGX Spark and the Lenovo ThinkStation PGX. They use the generic UEFI arm64 image with the current kernel. They boot with ACPI.

- The images include the NVIDIA driver and the NVIDIA container toolkit.
- Support is work in progress. USB, the GPU and ConnectX-7 hotplug use patches from the NVIDIA kernel.

## Installation

1. Write the image to a USB drive. See [Writing the image](https://docs.armbian.com/getting-started/writing-the-image/).
2. Insert the USB drive and power on the machine.
3. Start from the USB drive in the UEFI boot menu.
4. Install Armbian to the internal NVMe drive with `armbian-install`.

## GPU

- Check the GPU: `nvidia-smi`.
- Run a GPU container (install Docker first): `docker run --rm --gpus all <image> nvidia-smi`.
- Install CUDA: `sudo apt install cuda-toolkit`.
