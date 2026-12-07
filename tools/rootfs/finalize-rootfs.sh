#!/bin/bash
# SPDX-License-Identifier: MIT
# Stage 2: turn rootfs-minimal.tar.zst into a flashable btrfs image (linux.img).
#
# Adds what must NOT be published: your kernel modules, your firmware, your Wi-Fi MAC,
# your login password and (optionally) your Wi-Fi network. Run it on your own Linux
# machine or VPS, as root. Nothing here talks to the tablet.
#
#   sudo ./finalize-rootfs.sh \
#       --rootfs rootfs-minimal.tar.zst \
#       --modules /path/to/modules_install_output \
#       --fw fw.tar.gz \
#       --conf /path/to/device.local.conf \
#       --panel tianma|boe \
#       [--size 8G] [--out linux.img]
#
# --modules  directory you gave to `make INSTALL_MOD_PATH=... modules_install`
#            (it must contain lib/modules/<release>/)
# --fw       the archive made on the tablet (vendor/firmware, vendor/firmware_mnt/image,
#            vendor/bt_firmware/image)
# --conf     device.local.conf (only WIFI_MAC is used here)
# --panel    your touchscreen vendor. A wrong choice means no touch. See the notes
#            printed at the end.
# --size     size of the image. It MUST be no bigger than your `linux` partition.
#
# Needs: btrfs-progs, zstd, kmod (depmod), openssl, curl, loop devices.
#
# Firmware names for Bluetooth and Wi-Fi are NOT documented by the project. This
# script copies the obvious files, downloads a few upstream ones, and tells you
# what it could not place. Check dmesg after the first boot.
set -euo pipefail
shopt -s nullglob

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }

ROOTFS_TAR="" MODS="" FWTAR="" CONF="" PANEL="" SIZE="8G" OUT="linux.img"
while [ $# -gt 0 ]; do
	case "$1" in
		--rootfs)  ROOTFS_TAR="$2"; shift 2 ;;
		--modules) MODS="$2"; shift 2 ;;
		--fw)      FWTAR="$2"; shift 2 ;;
		--conf)    CONF="$2"; shift 2 ;;
		--panel)   PANEL="$2"; shift 2 ;;
		--size)    SIZE="$2"; shift 2 ;;
		--out)     OUT="$2"; shift 2 ;;
		*) echo "unknown option: $1" >&2; exit 1 ;;
	esac
done
[ -n "$ROOTFS_TAR" ] || { echo "missing --rootfs" >&2; exit 1; }
[ -n "$MODS" ]       || { echo "missing --modules" >&2; exit 1; }
[ -n "$FWTAR" ]      || { echo "missing --fw" >&2; exit 1; }
[ -n "$CONF" ]       || { echo "missing --conf" >&2; exit 1; }
[ -n "$PANEL" ]      || { echo "missing --panel (tianma or boe)" >&2; exit 1; }
case "$PANEL" in tianma|boe) ;; *) echo "--panel must be tianma or boe" >&2; exit 1 ;; esac
[ -f "$ROOTFS_TAR" ] || { echo "no such file: $ROOTFS_TAR" >&2; exit 1; }
[ -f "$FWTAR" ] || { echo "no such file: $FWTAR" >&2; exit 1; }
[ -r "$CONF" ] || { echo "cannot read $CONF" >&2; exit 1; }
ls -d "$MODS"/lib/modules/*/ >/dev/null 2>&1 || { echo "$MODS has no lib/modules/<release>/" >&2; exit 1; }
for t in btrfs mkfs.btrfs zstd depmod openssl curl chpasswd; do
	command -v "$t" >/dev/null || { echo "missing tool: $t" >&2; exit 1; }
done

OUT="$(realpath -m "$OUT")"
WORK="$(mktemp -d /var/tmp/tb520fu-final.XXXXXX)"
MNT=""
cleanup() {
	[ -n "$MNT" ] && mountpoint -q "$MNT" 2>/dev/null && umount "$MNT" || true
	rm -rf "$WORK"
}
trap cleanup EXIT
ROOT="$WORK/root"; FW="$WORK/fw"; mkdir -p "$ROOT" "$FW"
MISSING=()

echo "== unpack rootfs"
zstd -dc "$ROOTFS_TAR" | tar -C "$ROOT" --numeric-owner --xattrs --acls -xpf -

echo "== kernel modules"
mkdir -p "$ROOT/usr/lib/modules"
for d in "$MODS"/lib/modules/*/; do
	rel="$(basename "$d")"
	rm -rf "$ROOT/usr/lib/modules/$rel"
	cp -a "$d" "$ROOT/usr/lib/modules/$rel"
	rm -f "$ROOT/usr/lib/modules/$rel/build" "$ROOT/usr/lib/modules/$rel/source"
	depmod -b "$ROOT" "$rel"
	echo "   installed modules for $rel"
done

echo "== firmware"
tar -C "$FW" -xzf "$FWTAR"
V="$FW/vendor/firmware"; MI="$FW/vendor/firmware_mnt/image"; BT="$FW/vendor/bt_firmware/image"
D="$ROOT/usr/lib/firmware"; T="$D/qcom/sm8650/lenovo/tb520fu"
mkdir -p "$T" "$D/qcom/vpu" "$D/ath12k/WCN7850/hw2.0" "$D/qca"
[ -d "$V" ] && [ -d "$MI" ] && [ -d "$BT" ] || { echo "firmware archive is missing one of the three folders" >&2; exit 1; }

place() {	# place SRC DESTDIR   (silently records missing sources)
	local f=0
	for s in $1; do cp -a "$s" "$2/"; f=1; done
	[ "$f" -eq 1 ] || MISSING+=("$1")
}
place "$MI/adsp*" "$T"
place "$MI/cdsp*" "$T"
place "$MI/ipa_fws*" "$T"
place "$V/gen70900_zap.mbn" "$T"
place "$V/gen70900_sqe.fw" "$D/qcom"
place "$V/gen70900_aqe.fw" "$D/qcom"
place "$V/gmu_gen70900.bin" "$D/qcom"
place "$V/aw882xx_acf.bin" "$D"
# the device tree asks for one file name, novatek_ts_fw.bin; pick the panel vendor
if [ -f "$V/novatek_ts_${PANEL}_fw.bin" ]; then
	cp -a "$V/novatek_ts_${PANEL}_fw.bin" "$T/novatek_ts_fw.bin"
else
	MISSING+=("novatek_ts_${PANEL}_fw.bin")
fi
# Wi-Fi: tablet files named in the project's install guide
place "$MI/kiwi/amss.bin" "$D/ath12k/WCN7850/hw2.0"
place "$MI/kiwi/bdwlan*" "$D/ath12k/WCN7850/hw2.0"
# Bluetooth: copy everything for the 20 series; naming is checked after first boot
place "$BT/hmtbtfw20*" "$D/qca"
place "$BT/hmtnv20*" "$D/qca"

echo "== upstream linux-firmware files (best effort)"
UP=https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain
fetch() {	# fetch UPSTREAM_PATH [only-if-missing]
	local dest="$D/$1"
	[ -s "$dest" ] && [ "${2:-}" = keep ] && return 0
	mkdir -p "$(dirname "$dest")"
	if curl -fsSL --retry 2 -o "$dest.tmp" "$UP/$1"; then mv "$dest.tmp" "$dest"
	else rm -f "$dest.tmp"; MISSING+=("upstream:$1"); fi
}
fetch qcom/vpu/vpu33_p4.mbn
fetch ath12k/WCN7850/hw2.0/board-2.bin keep
fetch ath12k/WCN7850/hw2.0/m3.bin keep
fetch ath12k/WCN7850/hw2.0/regdb.bin keep
fetch qcom/gen70900_sqe.fw keep
fetch qcom/gmu_gen70900.bin keep
find "$D" -type f -exec chmod 644 {} +
find "$D" -type d -exec chmod 755 {} +

echo "== Wi-Fi MAC"
WIFI_MAC="$(sed -n 's/^WIFI_MAC=//p' "$CONF" | tr -d ' \r' | head -1)"
if [ -n "$WIFI_MAC" ]; then
	printf '%s' "$WIFI_MAC" | grep -Eq '^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$' \
		|| { echo "WIFI_MAC in $CONF is not aa:bb:cc:dd:ee:ff" >&2; exit 1; }
	IN="$ROOT/etc/systemd/network/10-tb520fu-wifi.link.in"
	sed "s/@WIFI_MAC@/$WIFI_MAC/g" "$IN" > "${IN%.in}"
	chmod 644 "${IN%.in}"
	echo "   written"
else
	echo "   no WIFI_MAC set: Wi-Fi will use a random address each boot"
fi
rm -f "$ROOT/etc/systemd/network/10-tb520fu-wifi.link.in"

echo "== password for user debian (console and sudo; typed here, never stored in plain text)"
while :; do
	read -r -s -p "password: " P1; echo
	read -r -s -p "again:    " P2; echo
	[ -n "$P1" ] && [ "$P1" = "$P2" ] && break
	echo "empty or not matching, try again"
done
printf 'debian:%s\n' "$(printf '%s' "$P1" | openssl passwd -6 -stdin)" | chpasswd -R "$ROOT" -e
unset P1 P2

echo "== Wi-Fi network (optional; press Enter to skip)"
read -r -p "SSID: " SSID
if [ -n "$SSID" ]; then
	if [ "${SHOW_PSK:-}" = 1 ]; then
		read -r -p "Wi-Fi password (shown while typing): " PSK
	else
		read -r -s -p "Wi-Fi password: " PSK; echo
	fi
	read -r -p "Is this a HIDDEN network (SSID not broadcast)? [y/N] " HID
	case "$SSID$PSK" in *$'\n'*|*'\'*) echo "unsupported character in SSID/password" >&2; exit 1 ;; esac
	NM="$ROOT/etc/NetworkManager/system-connections/home-wifi.nmconnection"
	umask 077
	{
		echo "[connection]"
		echo "id=home-wifi"
		echo "type=wifi"
		echo "autoconnect=true"
		echo
		echo "[wifi]"
		echo "mode=infrastructure"
		echo "ssid=$SSID"
		case "$HID" in y|Y|yes|YES) echo "hidden=true" ;; esac
		echo
		echo "[wifi-security]"
		echo "key-mgmt=wpa-psk"
		echo "psk=$PSK"
		echo
		echo "[ipv4]"
		echo "method=auto"
		echo
		echo "[ipv6]"
		echo "method=auto"
	} > "$NM"
	chmod 600 "$NM"; umask 022
	unset PSK HID
fi

echo "== btrfs image ($SIZE) with subvolumes @daily and @home"
rm -f "$OUT"
truncate -s "$SIZE" "$OUT"
mkfs.btrfs -q -f -L linux "$OUT"
MNT="$WORK/mnt"; mkdir -p "$MNT"
mount -o loop,compress=zstd:1 "$OUT" "$MNT"
btrfs subvolume create "$MNT/@daily" >/dev/null
btrfs subvolume create "$MNT/@home" >/dev/null
tar -C "$ROOT" --numeric-owner --xattrs --acls -cf - . \
	| tar -C "$MNT/@daily" --numeric-owner --xattrs --acls -xpf -
cp -a "$MNT/@daily/home/." "$MNT/@home/"
find "$MNT/@daily/home" -mindepth 1 -delete
sync
btrfs filesystem df "$MNT" || true
umount "$MNT"; MNT=""
sha256sum "$OUT" > "$OUT.sha256"
ls -lh "$OUT"

echo
echo "================ DONE: $OUT ================"
if [ ${#MISSING[@]} -gt 0 ]; then
	echo "NOT PLACED (check these; the device may still boot without some):"
	printf '   %s\n' "${MISSING[@]}"
fi
cat <<'EOF'

After the first boot, check what the kernel asked for:
   dmesg | grep -i -E "firmware|bluetooth|ath12k|novatek"
Names the kernel requests but cannot find show up as "Direct firmware load ... failed".
Known unknown: the device tree asks Bluetooth for hmtnv20_Lapis.bin. The tablet has
hmtnv20.b* files instead; if that is the missing name, try copying the right one under
that name in /usr/lib/firmware/qca/ and report back.

The image must not be larger than your `linux` partition.
EOF
