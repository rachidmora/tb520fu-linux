# Minimal rootfs (stage 1)

`build-minimal-rootfs.sh` builds a small Debian 13 arm64 system for the TB520FU so
you can check that your kernel and boot image work before building the desktop.

It contains: systemd, NetworkManager + wpa_supplicant, OpenSSH, btrfs-progs, and the
repository's USB gadget overlay (serial console on `/dev/ttyGS0`, USB Ethernet
`10.52.0.1/30`). It does **not** contain firmware, kernel modules, any address
(Bluetooth or Wi-Fi), any password, or the desktop.

Run it on GitHub: Actions > "Build minimal rootfs" > Run workflow, then download the
`rootfs-minimal` artifact. Or on any Debian/Ubuntu host as root:

    sudo SSH_PUBKEY="$(cat ~/.ssh/id_ed25519.pub)" tools/rootfs/build-minimal-rootfs.sh out

Still to do on your own machine afterwards (these must stay private): add the kernel
modules for your kernel, the firmware from your tablet, your Wi-Fi MAC
(`10.52`-link template `10-tb520fu-wifi.link.in`), set a password for `debian`, and
pack the btrfs image with subvolumes `@daily` and `@home`.

This script is untested on real hardware. Treat the first boot as an experiment.
