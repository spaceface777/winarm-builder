# winarm-builder

Builds a patched, slimmed Windows 11 IoT Enterprise LTSC 2024 ARM64 disk image for virtual machines, entirely on GitHub Actions.

[`build.ps1`](build.ps1) installs the latest cumulative and .NET updates into the ISO's `install.wim`, removes Edge (WebView2 stays) and other unused components, and adds the virtio network driver. Only then does it write the finished image to a blank VHDX, with wimlib's LZX compression, and make it bootable. The files in [`image/`](image) go into the image:

- `system.reg`: no page file or hibernation, and a few services disabled, including the ones that schedule Windows Update
- `unattend.xml`: skips setup and creates the administrator account `dev`
- `sshd_config`: SSH with keys only
- `SetupComplete.cmd`: on first boot, installs OpenSSH and turns off automatic updates (Windows may still install a small setup update during that boot)

## Images

Windows can't be redistributed, so images are published in a private repository. That repository needs:

- a release named `base` with the Windows ISO, split into parts under 2 GiB: `split -b 1900m <iso> windows.iso.`
- a workflow with `contents: write` permission that calls `spaceface777/winarm-builder/.github/workflows/build.yml@master`

Running the workflow in this repository tests the build with Microsoft's evaluation ISO and publishes nothing.

## Use an image

Download and unpack the latest release:

```sh
gh release download --repo spaceface777/winarm-images --pattern 'winarm.vhdx.zst.*'
cat winarm.vhdx.zst.* | zstd -d -o winarm.vhdx
```

Boot it on an Apple Silicon Mac:

```sh
qemu-system-aarch64 -M virt -accel hvf -cpu host -smp 4 -m 4G \
  -bios /opt/homebrew/share/qemu/edk2-aarch64-code.fd \
  -device ramfb -device qemu-xhci -device usb-kbd -device usb-tablet \
  -drive if=none,id=disk,format=vhdx,file=winarm.vhdx -device nvme,drive=disk,serial=winarm \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22
```

The first boot takes a few minutes. After that, connect with a key from the image repository owner's GitHub account:

```sh
ssh -p 2222 dev@127.0.0.1
```

`dev` has a blank password, which Windows accepts only at the VM's own screen.
