#!/usr/bin/env bash
# Remaster official devmfc Debian Trixie image: inject Unisoc UWE5621 WiFi,
# IR remote, and Bluetooth (sprdbt_tty) support for Advan AT01 / Akari AX810.
#
# Usage: sudo ./scripts/build-image.sh <devmfc_tag> [work_dir] [out_dir]
# Env:   GH_API_TOKEN (optional, avoids GitHub API rate limits)
set -euo pipefail

if [ "$#" -lt 1 ]; then
    echo "Usage: $0 <devmfc_tag> [work_dir] [out_dir]" >&2
    exit 1
fi

DEVMFC_TAG="$1"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${2:-$PWD/work}"
OUT_DIR="${3:-$PWD/out}"

FLAVOR_ASSET_REGEX='^Devmfc_Debian-Trixie_.*-meson64_Minimal-.*\.img\.xz$'

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || {
        echo "ERROR: command not found: $1" >&2
        exit 1
    }
}

for c in curl jq xz sfdisk losetup mount umount chroot sha256sum install modinfo dpkg-deb python3; do
    need_cmd "$c"
done

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: jalankan sebagai root (sudo)" >&2
    exit 1
fi

QEMU_BIN="$(command -v qemu-aarch64-static || command -v qemu-aarch64 || true)"
if [ -z "$QEMU_BIN" ]; then
    echo "ERROR: qemu-aarch64-static tidak ditemukan (apt install qemu-user-static)" >&2
    exit 1
fi

echo "[*] Repo      : $REPO_ROOT"
echo "[*] Devmfc tag: $DEVMFC_TAG"

API="https://api.github.com/repos/devmfc/debian-on-amlogic/releases/tags/$DEVMFC_TAG"
AUTH_HEADER=()
if [ -n "${GH_API_TOKEN:-}" ]; then
    AUTH_HEADER=(-H "Authorization: Bearer $GH_API_TOKEN")
fi
REL_JSON="$(curl -fsSL -H "Accept: application/vnd.github+json" -H "User-Agent: atdx-devmfc-at01-image" "${AUTH_HEADER[@]}" "$API")"

IMG_ASSET="$(jq -r --arg re "$FLAVOR_ASSET_REGEX" '.assets[].name | select(test($re))' <<<"$REL_JSON" | head -n1)"
if [ -z "$IMG_ASSET" ] || [ "$IMG_ASSET" = "null" ]; then
    echo "ERROR: aset image Debian Trixie tidak ditemukan di release $DEVMFC_TAG" >&2
    echo "Aset yang tersedia:" >&2
    jq -r '.assets[].name' <<<"$REL_JSON" >&2
    exit 1
fi
IMG_URL="$(jq -r --arg n "$IMG_ASSET" '.assets[] | select(.name == $n) | .browser_download_url' <<<"$REL_JSON")"
if [ -z "$IMG_URL" ] || [ "$IMG_URL" = "null" ]; then
    echo "ERROR: URL download aset $IMG_ASSET tidak ditemukan" >&2
    exit 1
fi

KREL="$(sed -E 's/^Devmfc_Debian-Trixie_(.+)-meson64_Minimal-.*\.img\.xz$/\1-meson64/' <<<"$IMG_ASSET")"
if ! [[ "$KREL" =~ ^[0-9]+\.[0-9]+.*-meson64$ ]]; then
    echo "ERROR: gagal menentukan versi kernel dari nama aset: $IMG_ASSET" >&2
    exit 1
fi
echo "[*] Asset     : $IMG_ASSET"
echo "[*] Kernel    : $KREL"

# Modul prebuilt harus cocok dengan kernel image.
MOD_SRC_DIR="$REPO_ROOT/prebuilt/$KREL"
for m in uwe5621_bsp_sdio sprdwl_ng sprdbt_tty; do
    if [ ! -f "$MOD_SRC_DIR/$m.ko" ]; then
        echo "ERROR: modul prebuilt untuk $KREL tidak ditemukan: $MOD_SRC_DIR/$m.ko" >&2
        exit 1
    fi
    VERMAGIC="$(modinfo -F vermagic "$MOD_SRC_DIR/$m.ko")"
    case "$VERMAGIC" in
        "$KREL "*) echo "[*] Vermagic OK ($m): $VERMAGIC" ;;
        *)
            echo "ERROR: vermagic modul $m tidak cocok dengan $KREL: $VERMAGIC" >&2
            exit 1
            ;;
    esac
done

# DTB kustom IR harus tersedia untuk kernel image.
DTB_NAME="meson-sc2-ah212-generic-at01-ir.dtb"
DTB_SRC="$REPO_ROOT/files/boot/dtb-$KREL/amlogic/$DTB_NAME"
if [ ! -f "$DTB_SRC" ]; then
    echo "ERROR: DTB kustom IR untuk $KREL tidak ditemukan: $DTB_SRC" >&2
    exit 1
fi

IR_DEB="$REPO_ROOT/files/extra-debs/ir-keytable_1.30.1-1_arm64.deb"
IR_DEB_SHA256="f70c3afc00fb2fcea6c4fabe24135f110b3642a195e09764202759bfa948e1d7"
if [ ! -f "$IR_DEB" ]; then
    echo "ERROR: paket ir-keytable tidak ditemukan: $IR_DEB" >&2
    exit 1
fi
echo "$IR_DEB_SHA256  $IR_DEB" | sha256sum -c - >/dev/null || {
    echo "ERROR: checksum $IR_DEB tidak cocok" >&2
    exit 1
}

# Paket arm64 untuk BlueALSA (A2DP) + usbutils (lsusb), diambil dari Debian Trixie.
AUDIO_USB_DEB_DIR="$REPO_ROOT/files/extra-debs/at01-audio-usb"
if [ ! -f "$AUDIO_USB_DEB_DIR/SHA256SUMS" ]; then
    echo "ERROR: manifest paket audio/USB tidak ditemukan: $AUDIO_USB_DEB_DIR/SHA256SUMS" >&2
    exit 1
fi
if [ "$(find "$AUDIO_USB_DEB_DIR" -maxdepth 1 -name '*.deb' | wc -l)" -eq 0 ]; then
    echo "ERROR: paket .deb audio/USB tidak ditemukan di $AUDIO_USB_DEB_DIR" >&2
    exit 1
fi
(cd "$AUDIO_USB_DEB_DIR" && sha256sum -c SHA256SUMS >/dev/null) || {
    echo "ERROR: checksum paket audio/USB tidak cocok" >&2
    exit 1
}
echo "[*] Paket audio/USB OK: $(find "$AUDIO_USB_DEB_DIR" -maxdepth 1 -name '*.deb' | wc -l) deb"

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR/rootfs" "$OUT_DIR"
IMG_XZ="$WORK_DIR/$IMG_ASSET"
IMG="$WORK_DIR/image.img"
ROOTFS_DIR="$WORK_DIR/rootfs"
BOOTFS_DIR="$WORK_DIR/bootfs"
LOOP_DEV=""
BOOT_LOOP_DEV=""
QEMU_DEST=""
MOUNTED=0
BOOT_MOUNTED=0

cleanup() {
    set +e
    if [ -n "$QEMU_DEST" ] && [ -f "$QEMU_DEST" ]; then
        rm -f "$QEMU_DEST"
    fi
    if [ "$BOOT_MOUNTED" = "1" ]; then
        sync
        umount "$BOOTFS_DIR" || umount -l "$BOOTFS_DIR"
    fi
    if [ "$MOUNTED" = "1" ]; then
        sync
        umount "$ROOTFS_DIR" || umount -l "$ROOTFS_DIR"
    fi
    if [ -n "$BOOT_LOOP_DEV" ]; then
        losetup -d "$BOOT_LOOP_DEV" 2>/dev/null
    fi
    if [ -n "$LOOP_DEV" ]; then
        losetup -d "$LOOP_DEV" 2>/dev/null
    fi
}
trap cleanup EXIT

echo "[*] Downloading official image..."
curl -fL --retry 3 --retry-delay 3 -H "User-Agent: atdx-devmfc-at01-image" -o "$IMG_XZ" "$IMG_URL"

echo "[*] Decompressing..."
xz -dc "$IMG_XZ" > "$IMG"
rm -f "$IMG_XZ"

echo "[*] Reading partition table..."
PT_JSON="$(sfdisk --json "$IMG")"
ROOT_PART="$(jq -c '([.partitiontable.partitions[] | select((.type // "") == "83")][0]) // (.partitiontable.partitions | max_by(.size))' <<<"$PT_JSON")"
ROOT_START="$(jq -r '.start' <<<"$ROOT_PART")"
ROOT_SIZE="$(jq -r '.size' <<<"$ROOT_PART")"
if ! [[ "$ROOT_START" =~ ^[0-9]+$ && "$ROOT_SIZE" =~ ^[0-9]+$ ]]; then
    echo "ERROR: gagal membaca partisi rootfs dari image" >&2
    exit 1
fi
echo "[*] Rootfs part: start=$ROOT_START sectors, size=$ROOT_SIZE sectors"

BOOT_PART="$(jq -c '[.partitiontable.partitions[] | select((.type // "") | ascii_downcase | test("^(c|e|b|6)$"))][0]' <<<"$PT_JSON")"
BOOT_START="$(jq -r '.start // empty' <<<"$BOOT_PART")"
BOOT_SIZE="$(jq -r '.size // empty' <<<"$BOOT_PART")"
if ! [[ "$BOOT_START" =~ ^[0-9]+$ && "$BOOT_SIZE" =~ ^[0-9]+$ ]]; then
    echo "ERROR: gagal membaca partisi boot (FAT) dari image" >&2
    exit 1
fi
echo "[*] Boot part  : start=$BOOT_START sectors, size=$BOOT_SIZE sectors"

LOOP_DEV="$(losetup -f --show --offset $((ROOT_START * 512)) --sizelimit $((ROOT_SIZE * 512)) "$IMG")"
echo "[*] Loop device: $LOOP_DEV"
mount -o rw "$LOOP_DEV" "$ROOTFS_DIR"
MOUNTED=1

if [ -L "$ROOTFS_DIR/lib" ]; then
    LIB_REL="$(readlink "$ROOTFS_DIR/lib")"
    case "$LIB_REL" in
        /*) LIB_DIR="$ROOTFS_DIR$LIB_REL" ;;
        *)  LIB_DIR="$ROOTFS_DIR/$LIB_REL" ;;
    esac
else
    LIB_DIR="$ROOTFS_DIR/lib"
fi
MODDIR="$LIB_DIR/modules/$KREL"
if [ ! -d "$MODDIR/kernel" ]; then
    echo "ERROR: direktori modul kernel tidak ditemukan di rootfs: $MODDIR" >&2
    exit 1
fi
echo "[*] Rootfs lib dir: $LIB_DIR"
echo "[*] Kernel modules dir: $MODDIR"

# --- Inject WiFi driver files ---
echo "[*] Injecting WiFi firmware, ini, modules-load.d, kernel modules..."
install -d -m 755 "$LIB_DIR/firmware/unisoc"
install -m 644 "$REPO_ROOT/files/lib/firmware/unisoc/wcnmodem.bin" "$LIB_DIR/firmware/unisoc/wcnmodem.bin"

install -d -m 755 "$ROOTFS_DIR/vendor/etc"
install -m 644 "$REPO_ROOT/files/vendor/etc/wifi_56630001_3ant.ini" "$ROOTFS_DIR/vendor/etc/wifi_56630001_3ant.ini"

install -d -m 755 "$ROOTFS_DIR/etc/modules-load.d"
install -m 644 "$REPO_ROOT/files/etc/modules-load.d/wifi-uwe5621.conf" "$ROOTFS_DIR/etc/modules-load.d/wifi-uwe5621.conf"

# --- Inject Bluetooth files (UWE5621 sprdbt_tty + in-kernel vendor init) ---
echo "[*] Injecting Bluetooth firmware, module, autoload and btattach unit..."
install -m 644 "$REPO_ROOT/files/lib/firmware/unisoc/bt_configure_pskey.ini" "$LIB_DIR/firmware/unisoc/bt_configure_pskey.ini"
install -m 644 "$REPO_ROOT/files/lib/firmware/unisoc/bt_configure_rf.ini" "$LIB_DIR/firmware/unisoc/bt_configure_rf.ini"
install -m 644 "$REPO_ROOT/files/etc/modules-load.d/bt-sprdbt.conf" "$ROOTFS_DIR/etc/modules-load.d/bt-sprdbt.conf"

install -d -m 755 "$ROOTFS_DIR/etc/systemd/system"
install -m 644 "$REPO_ROOT/files/etc/systemd/system/btattach-at01.service" "$ROOTFS_DIR/etc/systemd/system/btattach-at01.service"
install -d -m 755 "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants"
ln -sfn /etc/systemd/system/btattach-at01.service \
    "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/btattach-at01.service"
# bluetooth.service sudah enabled di image devmfc; pastikan tetap begitu.
install -d -m 755 "$ROOTFS_DIR/etc/systemd/system/bluetooth.target.wants"
ln -sfn /usr/lib/systemd/system/bluetooth.service \
    "$ROOTFS_DIR/etc/systemd/system/bluetooth.target.wants/bluetooth.service"

# --- Inject IR remote (ir-keytable + keymap + auto-load udev) ---
echo "[*] Injecting ir-keytable and AT01 IR keymap..."
dpkg-deb -x "$IR_DEB" "$ROOTFS_DIR"
install -d -m 755 "$ROOTFS_DIR/etc/rc_keymaps"
install -m 644 "$REPO_ROOT/files/etc/rc_keymaps/at01-remote.toml" "$ROOTFS_DIR/etc/rc_keymaps/at01-remote.toml"
python3 - "$ROOTFS_DIR/etc/rc_maps.cfg" <<'PY'
import re, sys
p = sys.argv[1]
with open(p, 'r', encoding='utf-8', newline='') as f:
    s = f.read()
if 'at01-remote.toml' not in s:
    m = re.search(r'^#driver table[ \t]+file[ \t]*$', s, re.M)
    if not m:
        raise SystemExit('marker "#driver table file" not found in rc_maps.cfg')
    block = "\n# AT01 / AX810 (Advan/Akari SC2): B043 original + LM-B02 remote\n*\trc-empty\t\tat01-remote.toml"
    s = s[:m.end()] + block + s[m.end():]
    with open(p, 'w', encoding='utf-8', newline='') as f:
        f.write(s)
PY

# Jangan start wpa_supplicant@wlan0 sebelum ada profil WiFi, supaya fresh boot
# tidak menghasilkan unit failed/degraded (dan tetap tanpa auto-connect).
install -d -m 755 "$ROOTFS_DIR/etc/systemd/system/wpa_supplicant@wlan0.service.d"
cat > "$ROOTFS_DIR/etc/systemd/system/wpa_supplicant@wlan0.service.d/10-require-config.conf" <<'EOF'
[Unit]
ConditionPathExists=/etc/wpa_supplicant/wpa_supplicant-wlan0.conf
EOF
chmod 644 "$ROOTFS_DIR/etc/systemd/system/wpa_supplicant@wlan0.service.d/10-require-config.conf"

# --- Injeksi konfigurasi sistem lanjutan (zram, regdom, wait-online, audio/USB) ---
echo "[*] Injecting zram tmpfiles, cfg80211 regdom, wait-online, network, audio/USB packages..."
install -d -m 755 "$ROOTFS_DIR/etc/tmpfiles.d"
install -m 644 "$REPO_ROOT/files/etc/tmpfiles.d/zram-config-log.conf" "$ROOTFS_DIR/etc/tmpfiles.d/zram-config-log.conf"
# /etc/ztab: hanya swap zram (entri log /var/log dinonaktifkan agar journald tidak dihentikan)
install -d -m 755 "$ROOTFS_DIR/etc"
install -m 644 "$REPO_ROOT/files/etc/ztab" "$ROOTFS_DIR/etc/ztab"

install -d -m 755 "$ROOTFS_DIR/etc/modprobe.d"
install -m 644 "$REPO_ROOT/files/etc/modprobe.d/cfg80211.conf" "$ROOTFS_DIR/etc/modprobe.d/cfg80211.conf"

# wait-online: ganti override qubian 20s dengan drop-in 5s sendiri.
# Qu Bian membuat symlink /etc/systemd/system/systemd-networkd-wait-online.service.d -> /usr/lib/qubian/...
rm -f "$ROOTFS_DIR/etc/systemd/system/systemd-networkd-wait-online.service.d"
install -d -m 755 "$ROOTFS_DIR/etc/systemd/system/systemd-networkd-wait-online.service.d"
install -m 644 "$REPO_ROOT/files/etc/systemd/system/systemd-networkd-wait-online.service.d/10-at01.conf" \
    "$ROOTFS_DIR/etc/systemd/system/systemd-networkd-wait-online.service.d/10-at01.conf"

# wlan0 tidak dijadikan syarat network-online.target (tanpa kredensial WiFi).
install -d -m 755 "$ROOTFS_DIR/etc/systemd/network/20-wlan0.network.d"
install -m 644 "$REPO_ROOT/files/etc/systemd/network/20-wlan0.network.d/10-required-for-online.conf" \
    "$ROOTFS_DIR/etc/systemd/network/20-wlan0.network.d/10-required-for-online.conf"

# Paket BlueALSA (A2DP) + libasound2-plugin-bluez + usbutils diekstrak ke rootfs.
for deb in "$AUDIO_USB_DEB_DIR"/*.deb; do
    dpkg-deb -x "$deb" "$ROOTFS_DIR"
done
# bluealsa.service/bluealsa-aplay.service di-enable via bluetooth.target.wants.
install -d -m 755 "$ROOTFS_DIR/etc/systemd/system/bluetooth.target.wants"
ln -sfn /usr/lib/systemd/system/bluealsa.service \
    "$ROOTFS_DIR/etc/systemd/system/bluetooth.target.wants/bluealsa.service"
ln -sfn /usr/lib/systemd/system/bluealsa-aplay.service \
    "$ROOTFS_DIR/etc/systemd/system/bluetooth.target.wants/bluealsa-aplay.service"

# Regulatory DB: paket wireless-regdb Debian memasang sig Debian yang tidak dikenali key
# dalam kernel devmfc; pakai database upstream yang ditandatangani key kernel.
ALTERNATIVES_DB="$ROOTFS_DIR/etc/alternatives/regulatory.db"
ALTERNATIVES_P7S="$ROOTFS_DIR/etc/alternatives/regulatory.db.p7s"
if [ -f "$ROOTFS_DIR/lib/firmware/regulatory.db-upstream" ] && [ -f "$ROOTFS_DIR/lib/firmware/regulatory.db.p7s-upstream" ]; then
    ln -sfn /lib/firmware/regulatory.db-upstream "$ALTERNATIVES_DB"
    ln -sfn /lib/firmware/regulatory.db.p7s-upstream "$ALTERNATIVES_P7S"
    echo "    /etc/alternatives/regulatory.db -> /lib/firmware/regulatory.db-upstream"
else
    echo "ERROR: firmware regulatory.db-upstream / p7s-upstream tidak ditemukan" >&2
    exit 1
fi

install -d -m 755 "$MODDIR/updates"
install -m 644 "$MOD_SRC_DIR/uwe5621_bsp_sdio.ko" "$MODDIR/updates/uwe5621_bsp_sdio.ko"
install -m 644 "$MOD_SRC_DIR/sprdwl_ng.ko" "$MODDIR/updates/sprdwl_ng.ko"
install -m 644 "$MOD_SRC_DIR/sprdbt_tty.ko" "$MODDIR/updates/sprdbt_tty.ko"

if [ -x "$ROOTFS_DIR/root/wifi-connect.sh" ]; then
    echo "[*] Helper manual /root/wifi-connect.sh ada di image (dari devmfc)"
else
    echo "[!] PERINGATAN: /root/wifi-connect.sh tidak ditemukan di image" >&2
fi

# --- depmod di dalam rootfs arm64 via qemu-user ---
echo "[*] Running depmod for $KREL inside rootfs (qemu)..."
QEMU_DEST="$ROOTFS_DIR/usr/bin/qemu-aarch64-static"
install -m 755 "$QEMU_BIN" "$QEMU_DEST"
chroot "$ROOTFS_DIR" /usr/bin/qemu-aarch64-static /usr/sbin/depmod -a "$KREL"
rm -f "$QEMU_DEST"
QEMU_DEST=""

# --- Verify ---
echo "[*] Verifying module dependencies..."
grep -q 'updates/uwe5621_bsp_sdio\.ko' "$MODDIR/modules.dep" || {
    echo "ERROR: uwe5621_bsp_sdio.ko tidak ada di modules.dep" >&2
    exit 1
}
grep -q 'updates/sprdwl_ng\.ko' "$MODDIR/modules.dep" || {
    echo "ERROR: sprdwl_ng.ko tidak ada di modules.dep" >&2
    exit 1
}
SPRD_LINE="$(grep -E '^updates/sprdwl_ng\.ko:' "$MODDIR/modules.dep" || true)"
echo "    $SPRD_LINE"
grep -q 'uwe5621_bsp_sdio\.ko' <<<"$SPRD_LINE" || {
    echo "ERROR: modules.dep tidak mencatat dependensi sprdwl_ng -> uwe5621_bsp_sdio" >&2
    exit 1
}
grep -q 'cfg80211\.ko' <<<"$SPRD_LINE" || {
    echo "ERROR: modules.dep tidak mencatat dependensi sprdwl_ng -> cfg80211" >&2
    exit 1
}
VERMAGIC_WIFI="$(modinfo -F vermagic "$MODDIR/updates/sprdwl_ng.ko")"
case "$VERMAGIC_WIFI" in
    "$KREL "*) echo "[*] Vermagic sprdwl_ng OK: $VERMAGIC_WIFI" ;;
    *)
        echo "ERROR: vermagic sprdwl_ng tidak cocok: $VERMAGIC_WIFI" >&2
        exit 1
        ;;
esac

echo "[*] Verifying Bluetooth setup..."
grep -q 'updates/sprdbt_tty\.ko' "$MODDIR/modules.dep" || {
    echo "ERROR: sprdbt_tty.ko tidak ada di modules.dep" >&2
    exit 1
}
SPRD_BT_LINE="$(grep -E '^updates/sprdbt_tty\.ko:' "$MODDIR/modules.dep" || true)"
echo "    $SPRD_BT_LINE"
grep -q 'uwe5621_bsp_sdio\.ko' <<<"$SPRD_BT_LINE" || {
    echo "ERROR: modules.dep tidak mencatat dependensi sprdbt_tty -> uwe5621_bsp_sdio" >&2
    exit 1
}
VERMAGIC_BT="$(modinfo -F vermagic "$MODDIR/updates/sprdbt_tty.ko")"
case "$VERMAGIC_BT" in
    "$KREL "*) echo "[*] Vermagic sprdbt_tty OK: $VERMAGIC_BT" ;;
    *)
        echo "ERROR: vermagic sprdbt_tty tidak cocok: $VERMAGIC_BT" >&2
        exit 1
        ;;
esac
grep -qx 'sprdbt_tty' "$ROOTFS_DIR/etc/modules-load.d/bt-sprdbt.conf" || {
    echo "ERROR: /etc/modules-load.d/bt-sprdbt.conf tidak berisi sprdbt_tty" >&2
    exit 1
}
grep -q '^feature_set = 0xBF, 0xFE, 0x8D' "$LIB_DIR/firmware/unisoc/bt_configure_pskey.ini" || {
    echo "ERROR: patch feature_set (Park bit off, byte ke-2 0xFE) tidak ada di bt_configure_pskey.ini" >&2
    exit 1
}
[ -f "$LIB_DIR/firmware/unisoc/bt_configure_rf.ini" ] || {
    echo "ERROR: bt_configure_rf.ini tidak ada" >&2
    exit 1
}
[ -f "$ROOTFS_DIR/etc/systemd/system/btattach-at01.service" ] || {
    echo "ERROR: unit btattach-at01.service tidak ada" >&2
    exit 1
}
[ -L "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/btattach-at01.service" ] || {
    echo "ERROR: symlink enable btattach-at01.service tidak ada" >&2
    exit 1
}
[ -L "$ROOTFS_DIR/etc/systemd/system/bluetooth.target.wants/bluetooth.service" ] || {
    echo "ERROR: symlink enable bluetooth.service tidak ada" >&2
    exit 1
}

echo "[*] Verifying IR remote setup..."
[ -x "$ROOTFS_DIR/usr/bin/ir-keytable" ] || {
    echo "ERROR: /usr/bin/ir-keytable tidak terpasang" >&2
    exit 1
}
[ -f "$ROOTFS_DIR/usr/lib/udev/rules.d/70-infrared.rules" ] || {
    echo "ERROR: udev rule 70-infrared.rules tidak terpasang" >&2
    exit 1
}
[ -f "$ROOTFS_DIR/etc/rc_keymaps/at01-remote.toml" ] || {
    echo "ERROR: keymap /etc/rc_keymaps/at01-remote.toml tidak ada" >&2
    exit 1
}
grep -q 'at01-remote.toml' "$ROOTFS_DIR/etc/rc_maps.cfg" || {
    echo "ERROR: /etc/rc_maps.cfg tidak memuat entri at01-remote.toml" >&2
    exit 1
}

echo "[*] Verifying advanced config (zram, regdom, wait-online, audio/USB)..."
[ -f "$ROOTFS_DIR/etc/tmpfiles.d/zram-config-log.conf" ] || {
    echo "ERROR: tmpfiles.d/zram-config-log.conf tidak ada" >&2
    exit 1
}
grep -q '^d /usr/local/share/zram-config/log 0755 root root -$' "$ROOTFS_DIR/etc/tmpfiles.d/zram-config-log.conf" || {
    echo "ERROR: isi tmpfiles.d/zram-config-log.conf tidak sesuai" >&2
    exit 1
}
grep -q '^swap[[:space:]]' "$ROOTFS_DIR/etc/ztab" || {
    echo "ERROR: /etc/ztab tidak memuat entri swap" >&2
    exit 1
}
if grep -q '^log[[:space:]]' "$ROOTFS_DIR/etc/ztab"; then
    echo "ERROR: /etc/ztab masih mengaktifkan entri log /var/log" >&2
    exit 1
fi
grep -qx 'options cfg80211 ieee80211_regdom=ID' "$ROOTFS_DIR/etc/modprobe.d/cfg80211.conf" || {
    echo "ERROR: /etc/modprobe.d/cfg80211.conf tidak sesuai" >&2
    exit 1
}
[ -f "$ROOTFS_DIR/etc/systemd/system/systemd-networkd-wait-online.service.d/10-at01.conf" ] || {
    echo "ERROR: drop-in wait-online 10-at01.conf tidak ada" >&2
    exit 1
}
grep -q 'timeout=5' "$ROOTFS_DIR/etc/systemd/system/systemd-networkd-wait-online.service.d/10-at01.conf" || {
    echo "ERROR: drop-in wait-online tidak memakai timeout=5" >&2
    exit 1
}
[ ! -L "$ROOTFS_DIR/etc/systemd/system/systemd-networkd-wait-online.service.d" ] || {
    echo "ERROR: direktori drop-in wait-online masih berupa symlink ke qubian" >&2
    exit 1
}
grep -qx 'RequiredForOnline=no' "$ROOTFS_DIR/etc/systemd/network/20-wlan0.network.d/10-required-for-online.conf" || {
    echo "ERROR: drop-in wlan0 RequiredForOnline=no tidak ada" >&2
    exit 1
}
[ -x "$ROOTFS_DIR/usr/bin/bluealsa" ] || {
    echo "ERROR: /usr/bin/bluealsa tidak terpasang" >&2
    exit 1
}
[ -x "$ROOTFS_DIR/usr/bin/bluealsa-aplay" ] || {
    echo "ERROR: /usr/bin/bluealsa-aplay tidak terpasang" >&2
    exit 1
}
[ -x "$ROOTFS_DIR/usr/bin/lsusb" ] || {
    echo "ERROR: /usr/bin/lsusb tidak terpasang" >&2
    exit 1
}
[ -f "$ROOTFS_DIR/usr/lib/systemd/system/bluealsa.service" ] || {
    echo "ERROR: unit bluealsa.service tidak ada" >&2
    exit 1
}
[ -L "$ROOTFS_DIR/etc/systemd/system/bluetooth.target.wants/bluealsa.service" ] || {
    echo "ERROR: symlink enable bluealsa.service tidak ada" >&2
    exit 1
}
[ -L "$ROOTFS_DIR/etc/systemd/system/bluetooth.target.wants/bluealsa-aplay.service" ] || {
    echo "ERROR: symlink enable bluealsa-aplay.service tidak ada" >&2
    exit 1
}
[ -e "$ROOTFS_DIR/usr/lib/aarch64-linux-gnu/alsa-lib/libasound_module_pcm_bluealsa.so" ] || {
    echo "ERROR: plugin ALSA bluealsa tidak terpasang" >&2
    exit 1
}
readlink "$ALTERNATIVES_DB" | grep -q 'regulatory.db-upstream' || {
    echo "ERROR: alternatives regulatory.db tidak menunjuk upstream" >&2
    exit 1
}
readlink "$ALTERNATIVES_P7S" | grep -q 'regulatory.db.p7s-upstream' || {
    echo "ERROR: alternatives regulatory.db.p7s tidak menunjuk upstream" >&2
    exit 1
}

# --- Cleanup image (selesai injeksi, sebelum unmount) ---
echo "[*] Cleaning apt caches and disabling unattended upgrades..."
rm -f "$ROOTFS_DIR"/var/cache/apt/archives/*.deb
find "$ROOTFS_DIR/var/lib/apt/lists" -mindepth 1 -maxdepth 1 ! -name partial -exec rm -rf {} + 2>/dev/null || true
rm -f "$ROOTFS_DIR/etc/systemd/system/timers.target.wants/apt-daily.timer" \
      "$ROOTFS_DIR/etc/systemd/system/timers.target.wants/apt-daily-upgrade.timer" \
      "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/unattended-upgrades.service"
cat > "$ROOTFS_DIR/etc/apt/apt.conf.d/20auto-upgrades" <<'EOF'
APT::Periodic::Update-Package-Lists "0";
APT::Periodic::Unattended-Upgrade "0";
EOF
chmod 644 "$ROOTFS_DIR/etc/apt/apt.conf.d/20auto-upgrades"
# Timezone Asia/Jakarta (WIB)
ln -sfn /usr/share/zoneinfo/Asia/Jakarta "$ROOTFS_DIR/etc/localtime"
printf 'Asia/Jakarta\n' > "$ROOTFS_DIR/etc/timezone"
chmod 644 "$ROOTFS_DIR/etc/timezone"

grep -qx 'APT::Periodic::Unattended-Upgrade "0";' "$ROOTFS_DIR/etc/apt/apt.conf.d/20auto-upgrades" || {
    echo "ERROR: 20auto-upgrades tidak menonaktifkan unattended-upgrade" >&2
    exit 1
}
[ ! -e "$ROOTFS_DIR/etc/systemd/system/timers.target.wants/apt-daily.timer" ] || {
    echo "ERROR: apt-daily.timer masih enabled" >&2
    exit 1
}
[ ! -e "$ROOTFS_DIR/etc/systemd/system/timers.target.wants/apt-daily-upgrade.timer" ] || {
    echo "ERROR: apt-daily-upgrade.timer masih enabled" >&2
    exit 1
}
[ "$(readlink "$ROOTFS_DIR/etc/localtime")" = "/usr/share/zoneinfo/Asia/Jakarta" ] || {
    echo "ERROR: /etc/localtime bukan Asia/Jakarta" >&2
    exit 1
}
echo "    apt: cache .deb=$(find "$ROOTFS_DIR/var/cache/apt/archives" -name '*.deb' | wc -l), lists=$(find "$ROOTFS_DIR/var/lib/apt/lists" -type f | wc -l), tz=$(cat "$ROOTFS_DIR/etc/timezone")"

echo "[*] modules-load.d:"
sed 's/^/    /' "$ROOTFS_DIR/etc/modules-load.d/wifi-uwe5621.conf"
sed 's/^/    /' "$ROOTFS_DIR/etc/modules-load.d/bt-sprdbt.conf"

# --- Inject IR boot files into FAT boot partition ---
echo "[*] Injecting AT01 IR DTB + box config into boot partition..."
mkdir -p "$BOOTFS_DIR"
BOOT_LOOP_DEV="$(losetup -f --show --offset $((BOOT_START * 512)) --sizelimit $((BOOT_SIZE * 512)) "$IMG")"
mount -o rw,umask=0177,dmask=0177 "$BOOT_LOOP_DEV" "$BOOTFS_DIR"
BOOT_MOUNTED=1

if [ ! -d "$BOOTFS_DIR/dtb-$KREL/amlogic" ] || [ ! -f "$BOOTFS_DIR/boot.config" ] \
   || [ ! -f "$BOOTFS_DIR/box-config/box-s905x4_generic.config" ]; then
    echo "ERROR: struktur partisi boot devmfc tidak sesuai (dtb-$KREL / boot.config / box-config)" >&2
    exit 1
fi

# Backup file asli di partisi boot untuk rollback.
[ -f "$BOOTFS_DIR/boot.config.bak-at01" ] || cp "$BOOTFS_DIR/boot.config" "$BOOTFS_DIR/boot.config.bak-at01"
if [ ! -f "$BOOTFS_DIR/box-config/box-s905x4_generic.config.bak-at01" ]; then
    cp "$BOOTFS_DIR/box-config/box-s905x4_generic.config" "$BOOTFS_DIR/box-config/box-s905x4_generic.config.bak-at01"
fi

cp -f "$DTB_SRC" "$BOOTFS_DIR/dtb-$KREL/amlogic/$DTB_NAME"
cp -f "$REPO_ROOT/files/boot/box-config/box-at01.config" "$BOOTFS_DIR/box-config/box-at01.config"

python3 - "$BOOTFS_DIR/boot.config" <<'PY'
import re, sys
p = sys.argv[1]
with open(p, 'r', encoding='utf-8', newline='') as f:
    s = f.read()
if re.search(r'^box=at01[ \t]*\r?$', s, re.M):
    print("    boot.config sudah box=at01")
else:
    m = re.search(r'^box=[^\s#][^\r\n]*', s, re.M)
    if m:
        # Ada baris box= aktif (mis. box=s905x4_generic): komentari lalu ganti box=at01.
        old = m.group(0).rstrip('\r')
        s = s[:m.start()] + '#' + old + '\nbox=at01' + s[m.end():]
        print("    boot.config: %s -> box=at01" % old)
    else:
        # Image resmi devmfc memakai auto-guess (tidak ada baris box= aktif).
        k = re.search(r'^# Kernel version config[ \t]*\r?$', s, re.M)
        if not k:
            raise SystemExit('ERROR: marker "# Kernel version config" tidak ditemukan di boot.config')
        s = s[:k.start()] + 'box=at01\n\n' + s[k.start():]
        print("    boot.config: box=at01 ditambahkan (sebelumnya auto-guess)")
    with open(p, 'w', encoding='utf-8', newline='') as f:
        f.write(s)
PY

[ -f "$BOOTFS_DIR/dtb-$KREL/amlogic/$DTB_NAME" ] || {
    echo "ERROR: DTB kustom gagal disalin ke partisi boot" >&2
    exit 1
}
[ -f "$BOOTFS_DIR/box-config/box-at01.config" ] || {
    echo "ERROR: box-at01.config gagal disalin ke partisi boot" >&2
    exit 1
}
grep -Eq '^box=at01\r?$' "$BOOTFS_DIR/boot.config" || {
    echo "ERROR: boot.config tidak mengaktifkan box=at01" >&2
    exit 1
}
grep -q 'at01-ir.dtb' "$BOOTFS_DIR/box-config/box-at01.config" || {
    echo "ERROR: box-at01.config tidak menunjuk DTB IR" >&2
    exit 1
}
echo "    boot.config: $(grep -E '^box=' "$BOOTFS_DIR/boot.config")"
echo "    box-at01.config: $(grep -E '^dtb_img=' "$BOOTFS_DIR/box-config/box-at01.config")"

sync
umount "$BOOTFS_DIR"
BOOT_MOUNTED=0
if command -v fsck.vfat >/dev/null 2>&1; then
    fsck.vfat -n "$BOOT_LOOP_DEV" >/dev/null || {
        echo "ERROR: filesystem FAT partisi boot korup setelah injeksi" >&2
        exit 1
    }
fi
losetup -d "$BOOT_LOOP_DEV"
BOOT_LOOP_DEV=""

sync
umount "$ROOTFS_DIR"
MOUNTED=0

echo "[*] Checking filesystem..."
e2fsck -fn "$LOOP_DEV" >/dev/null
losetup -d "$LOOP_DEV"
LOOP_DEV=""

OUT_NAME="${IMG_ASSET%.img.xz}_AT01-WiFi-IR-BT.img.xz"
OUT_PATH="$OUT_DIR/$OUT_NAME"
echo "[*] Compressing image -> $OUT_NAME"
rm -f "$OUT_PATH"
xz -T0 -6 -c "$IMG" > "$OUT_PATH"
(cd "$OUT_DIR" && sha256sum "$OUT_NAME" > "$OUT_NAME.sha256")
SHA256="$(awk '{print $1}' "$OUT_DIR/$OUT_NAME.sha256")"
SIZE_BYTES="$(stat -c %s "$OUT_PATH")"

cat > "$OUT_DIR/build.env" <<EOF
DEVMFC_TAG=$DEVMFC_TAG
KREL=$KREL
SOURCE_IMAGE=$IMG_ASSET
IMAGE_NAME=$OUT_NAME
SHA256=$SHA256
SIZE_BYTES=$SIZE_BYTES
EOF
cat "$OUT_DIR/build.env"
echo "[*] Done: $OUT_PATH"
