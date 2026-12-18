#!/usr/bin/env bash
# Remaster official devmfc Debian Trixie image: inject Unisoc UWE5621 WiFi support
# for Advan AT01 / Akari AX810.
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

for c in curl jq xz sfdisk losetup mount umount chroot sha256sum install modinfo; do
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
for m in uwe5621_bsp_sdio sprdwl_ng; do
    if [ ! -f "$MOD_SRC_DIR/$m.ko" ]; then
        echo "ERROR: modul prebuilt untuk $KREL tidak ditemukan: $MOD_SRC_DIR/$m.ko" >&2
        exit 1
    fi
done
VERMAGIC="$(modinfo -F vermagic "$MOD_SRC_DIR/uwe5621_bsp_sdio.ko")"
case "$VERMAGIC" in
    "$KREL "*) echo "[*] Vermagic OK: $VERMAGIC" ;;
    *)
        echo "ERROR: vermagic modul tidak cocok dengan $KREL: $VERMAGIC" >&2
        exit 1
        ;;
esac

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR/rootfs" "$OUT_DIR"
IMG_XZ="$WORK_DIR/$IMG_ASSET"
IMG="$WORK_DIR/image.img"
ROOTFS_DIR="$WORK_DIR/rootfs"
LOOP_DEV=""
QEMU_DEST=""
MOUNTED=0

cleanup() {
    set +e
    if [ -n "$QEMU_DEST" ] && [ -f "$QEMU_DEST" ]; then
        rm -f "$QEMU_DEST"
    fi
    if [ "$MOUNTED" = "1" ]; then
        sync
        umount "$ROOTFS_DIR" || umount -l "$ROOTFS_DIR"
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
echo "[*] Injecting firmware, ini, modules-load.d, kernel modules..."
install -d -m 755 "$LIB_DIR/firmware/unisoc"
install -m 644 "$REPO_ROOT/files/lib/firmware/unisoc/wcnmodem.bin" "$LIB_DIR/firmware/unisoc/wcnmodem.bin"

install -d -m 755 "$ROOTFS_DIR/vendor/etc"
install -m 644 "$REPO_ROOT/files/vendor/etc/wifi_56630001_3ant.ini" "$ROOTFS_DIR/vendor/etc/wifi_56630001_3ant.ini"

install -d -m 755 "$ROOTFS_DIR/etc/modules-load.d"
install -m 644 "$REPO_ROOT/files/etc/modules-load.d/wifi-uwe5621.conf" "$ROOTFS_DIR/etc/modules-load.d/wifi-uwe5621.conf"

# Jangan start wpa_supplicant@wlan0 sebelum ada profil WiFi, supaya fresh boot
# tidak menghasilkan unit failed/degraded (dan tetap tanpa auto-connect).
install -d -m 755 "$ROOTFS_DIR/etc/systemd/system/wpa_supplicant@wlan0.service.d"
cat > "$ROOTFS_DIR/etc/systemd/system/wpa_supplicant@wlan0.service.d/10-require-config.conf" <<'EOF'
[Unit]
ConditionPathExists=/etc/wpa_supplicant/wpa_supplicant-wlan0.conf
EOF
chmod 644 "$ROOTFS_DIR/etc/systemd/system/wpa_supplicant@wlan0.service.d/10-require-config.conf"

install -d -m 755 "$MODDIR/updates"
install -m 644 "$MOD_SRC_DIR/uwe5621_bsp_sdio.ko" "$MODDIR/updates/uwe5621_bsp_sdio.ko"
install -m 644 "$MOD_SRC_DIR/sprdwl_ng.ko" "$MODDIR/updates/sprdwl_ng.ko"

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
echo "[*] modules-load.d:"
sed 's/^/    /' "$ROOTFS_DIR/etc/modules-load.d/wifi-uwe5621.conf"

sync
umount "$ROOTFS_DIR"
MOUNTED=0

echo "[*] Checking filesystem..."
e2fsck -fn "$LOOP_DEV" >/dev/null
losetup -d "$LOOP_DEV"
LOOP_DEV=""

OUT_NAME="${IMG_ASSET%.img.xz}_AT01-WiFi.img.xz"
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
