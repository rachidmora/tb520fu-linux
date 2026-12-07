#!/bin/bash
# SPDX-License-Identifier: MIT
# Build a MINIMAL Debian 13 (trixie) arm64 root filesystem for the TB520FU.
#
# Stage 1 of a two-stage plan: this gives a system you can log into (USB serial
# console, USB Ethernet at 10.52.0.1/30, Wi-Fi via NetworkManager, SSH) so you can
# prove the kernel and boot image work. The desktop (Niri, Rust shell, BlueZ 5.88,
# cameras, sensors) is NOT included.
#
# Nothing device-specific or proprietary goes in here: no firmware, no kernel
# modules, no Bluetooth address, no Wi-Fi MAC, no passwords. Add those afterwards.
#
# Run as root on an x86_64 or arm64 Debian/Ubuntu host with:
#   debootstrap qemu-user-static (binfmt registered) zstd curl
#
#   sudo SSH_PUBKEY='ssh-ed25519 AAAA... you@host' ./build-minimal-rootfs.sh [outdir]
#
# Environment:
#   SSH_PUBKEY   optional public key for user "debian" (key-only SSH when set)
#   MIRROR       Debian mirror (default http://deb.debian.org/debian)
#   OUTDIR       output directory (default: ./out, or first argument)
#
# Output: $OUTDIR/rootfs-minimal.tar.zst and its .sha256
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OVERLAY="$REPO/system/overlay"
MIRROR="${MIRROR:-http://deb.debian.org/debian}"
OUTDIR="$(realpath -m "${1:-${OUTDIR:-$PWD/out}}")"
SSH_PUBKEY="${SSH_PUBKEY:-}"
ROOT="$OUTDIR/rootfs"
export LC_ALL=C DEBIAN_FRONTEND=noninteractive

for t in debootstrap zstd curl dpkg-deb; do
	command -v "$t" >/dev/null || { echo "missing tool: $t" >&2; exit 1; }
done
QEMU="$(command -v qemu-aarch64-static || true)"
if [ "$(uname -m)" != aarch64 ] && [ -z "$QEMU" ]; then
	echo "missing qemu-aarch64-static (install qemu-user-static)" >&2
	exit 1
fi

# Basic sanity check on the key so a typo fails now, not after a 20 minute build.
if [ -n "$SSH_PUBKEY" ]; then
	case "$SSH_PUBKEY" in
		ssh-ed25519\ *|ssh-rsa\ *|ecdsa-sha2-*\ *|sk-ssh-ed25519@openssh.com\ *) ;;
		*) echo "SSH_PUBKEY does not look like a public key" >&2; exit 1 ;;
	esac
	case "$SSH_PUBKEY" in
		*PRIVATE*) echo "that looks like a PRIVATE key. Use the .pub file." >&2; exit 1 ;;
	esac
fi

mkdir -p "$OUTDIR"
[ ! -e "$ROOT" ] || { echo "$ROOT already exists; remove it first" >&2; exit 1; }

cleanup() {
	for m in dev/pts dev sys proc; do
		mountpoint -q "$ROOT/$m" 2>/dev/null && umount -l "$ROOT/$m" || true
	done
	[ -n "${KRTMP:-}" ] && rm -rf "$KRTMP" || true
}
trap cleanup EXIT

# ---------- Debian archive keyring: Ubuntu's copy predates trixie's signing keys
echo "== fetching current debian-archive-keyring"
KRTMP="$(mktemp -d)"
KRDEB="$(curl -fsS "$MIRROR/pool/main/d/debian-archive-keyring/" \
	| grep -o 'debian-archive-keyring_[0-9][^"<>]*_all\.deb' | sort -Vu | tail -1)"
[ -n "$KRDEB" ] || { echo "could not find debian-archive-keyring on $MIRROR" >&2; exit 1; }
curl -fsSL -o "$KRTMP/k.deb" "$MIRROR/pool/main/d/debian-archive-keyring/$KRDEB"
dpkg-deb -x "$KRTMP/k.deb" "$KRTMP/x"
KEYRING="$KRTMP/x/usr/share/keyrings/debian-archive-keyring.gpg"
[ -s "$KEYRING" ] || { echo "keyring extraction failed" >&2; exit 1; }

# Older debootstrap (Ubuntu 24.04) may not ship a trixie script; it is the same as sid's.
if [ ! -e /usr/share/debootstrap/scripts/trixie ]; then
	ln -s sid /usr/share/debootstrap/scripts/trixie
fi

# ---------- stage 1: unpack
echo "== debootstrap (first stage)"
debootstrap --arch=arm64 --foreign --variant=minbase \
	--keyring="$KEYRING" trixie "$ROOT" "$MIRROR"
[ -z "$QEMU" ] || install -D "$QEMU" "$ROOT/usr/bin/qemu-aarch64-static"

mount -t proc proc "$ROOT/proc"
mount --rbind /sys "$ROOT/sys" && mount --make-rslave "$ROOT/sys"
mount --rbind /dev "$ROOT/dev" && mount --make-rslave "$ROOT/dev"

ch() { chroot "$ROOT" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root \
	LANG=C.UTF-8 DEBIAN_FRONTEND=noninteractive "$@"; }

echo "== debootstrap (second stage, runs under qemu)"
ch /debootstrap/debootstrap --second-stage

# Do not let package scripts start services inside the build chroot.
printf '#!/bin/sh\nexit 101\n' > "$ROOT/usr/sbin/policy-rc.d"
chmod 755 "$ROOT/usr/sbin/policy-rc.d"
cat /etc/resolv.conf > "$ROOT/etc/resolv.conf"

echo "== apt sources"
cat > "$ROOT/etc/apt/sources.list" <<EOF
deb $MIRROR trixie main
deb $MIRROR trixie-updates main
deb http://security.debian.org/debian-security trixie-security main
EOF
ch apt-get -q update
ch apt-get -y -q full-upgrade

echo "== packages"
PKGS="systemd-sysv systemd-timesyncd systemd-resolved udev dbus
 network-manager wpasupplicant iw rfkill wireless-regdb iproute2 iputils-ping
 openssh-server sudo locales tzdata ca-certificates
 btrfs-progs gdisk kmod nftables procps
 less nano curl usbutils pciutils bash-completion"
# shellcheck disable=SC2086
ch apt-get install -y -q --no-install-recommends $PKGS

echo "== identity, locale, fstab"
echo yoga-tb520fu > "$ROOT/etc/hostname"
printf '127.0.0.1\tlocalhost\n127.0.1.1\tyoga-tb520fu\n' > "$ROOT/etc/hosts"
sed -i -E 's/^# *(en_US.UTF-8)/\1/' "$ROOT/etc/locale.gen"
ch locale-gen >/dev/null
echo 'LANG=en_US.UTF-8' > "$ROOT/etc/default/locale"
ch ln -sf /usr/share/zoneinfo/UTC /etc/localtime

# The kernel's built-in initramfs finds the GPT partition named "linux", mounts
# subvolume @daily and switches into it. These lines let systemd keep it mounted.
cat > "$ROOT/etc/fstab" <<'EOF'
# TB520FU: partition named "linux" (btrfs) with subvolumes @daily (/) and @home
PARTLABEL=linux  /      btrfs  subvol=@daily,noatime,compress=zstd:1  0 0
PARTLABEL=linux  /home  btrfs  subvol=@home,noatime,compress=zstd:1,nofail  0 0
EOF

# Quiet kernel messages on the text consoles.
echo "kernel.printk = 3 4 1 3" > "$ROOT/etc/sysctl.d/10-tb520fu-quiet-console.conf"

echo "== user"
ch useradd -m -u 1000 -s /bin/bash -G sudo,users,video,audio,dialout debian
ch passwd -l debian >/dev/null
ch passwd -l root >/dev/null
for g in render input; do ch getent group "$g" >/dev/null && ch usermod -aG "$g" debian || true; done
# Same as the project's own system: the debian user runs sudo without a password.
# Safe only because login is by SSH key or by the console after you set a password.
printf 'debian ALL=(ALL:ALL) NOPASSWD: ALL\n' > "$ROOT/etc/sudoers.d/90-tb520fu-debian"
chmod 440 "$ROOT/etc/sudoers.d/90-tb520fu-debian"
ch visudo -c >/dev/null

echo "== SSH"
install -d -m 755 "$ROOT/etc/ssh/sshd_config.d"
if [ -n "$SSH_PUBKEY" ]; then
	install -d -m 700 -o 1000 -g 1000 "$ROOT/home/debian/.ssh"
	printf '%s\n' "$SSH_PUBKEY" > "$ROOT/home/debian/.ssh/authorized_keys"
	chown 1000:1000 "$ROOT/home/debian/.ssh/authorized_keys"
	chmod 600 "$ROOT/home/debian/.ssh/authorized_keys"
	printf '%s\n' "# key login only" "PermitRootLogin no" "PasswordAuthentication no" \
		"KbdInteractiveAuthentication no" > "$ROOT/etc/ssh/sshd_config.d/10-tb520fu.conf"
else
	printf '%s\n' "# no key was baked in: password login allowed until you add one" \
		"PermitRootLogin no" > "$ROOT/etc/ssh/sshd_config.d/10-tb520fu.conf"
fi
rm -f "$ROOT"/etc/ssh/ssh_host_*   # generated on first boot, never shared between devices

echo "== overlay (USB console + USB Ethernet + NetworkManager tweaks)"
inst() {	# inst MODE relative/path
	[ -f "$OVERLAY/$2" ] || { echo "overlay file missing: $2" >&2; exit 1; }
	install -D -m "$1" "$OVERLAY/$2" "$ROOT/$2"
}
inst 600 etc/NetworkManager/system-connections/tb520fu-link.nmconnection
inst 644 etc/NetworkManager/conf.d/60-tb520fu-mac.conf
inst 644 etc/NetworkManager/conf.d/61-tb520fu-link.conf
inst 644 etc/udev/rules.d/86-tb520fu-link-nm.rules
inst 644 etc/systemd/system/tb520fu-usb-gadget.service
inst 755 usr/local/sbin/tb520fu-usb-gadget
# The Wi-Fi MAC .link file is a template; finalize-rootfs fills it in later.
inst 644 etc/systemd/network/10-tb520fu-wifi.link.in

echo "== enable services"
systemctl --root="$ROOT" enable \
	NetworkManager.service ssh.service systemd-resolved.service \
	systemd-timesyncd.service tb520fu-usb-gadget.service \
	serial-getty@ttyGS0.service
ln -sf ../run/systemd/resolve/stub-resolv.conf "$ROOT/etc/resolv.conf"

echo "== clean up"
rm -f "$ROOT/usr/sbin/policy-rc.d" "$ROOT/usr/bin/qemu-aarch64-static"
ch apt-get clean
rm -rf "$ROOT"/var/lib/apt/lists/* "$ROOT"/var/cache/apt/* "$ROOT"/tmp/* "$ROOT"/debootstrap
: > "$ROOT/etc/machine-id"          # regenerated on first boot
rm -f "$ROOT/var/lib/dbus/machine-id"

# unmount before packing
for m in dev/pts dev sys proc; do
	mountpoint -q "$ROOT/$m" && umount -R -l "$ROOT/$m" || true
done

echo "== pack"
tar -C "$ROOT" --numeric-owner --xattrs --acls -cf - . \
	| zstd -T0 -10 -o "$OUTDIR/rootfs-minimal.tar.zst" -f
( cd "$OUTDIR" && sha256sum rootfs-minimal.tar.zst > rootfs-minimal.tar.zst.sha256 )
ls -l "$OUTDIR/rootfs-minimal.tar.zst"
echo "done: $OUTDIR/rootfs-minimal.tar.zst"
