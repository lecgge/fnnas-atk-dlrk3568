#!/bin/bash
# Splice 6.18.18-trim FIT boot.img + clean ext4 rootfs into RKAF update.img and verify every segment.
set -e

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
SRC="${ATK_VENDOR_IMAGE:-$ROOT_DIR/hdmi_ubuntu26.04.1_update.img}"
DST="${ATK_OUTPUT_IMAGE:-$ROOT_DIR/out/fnnas_ATK-DLRK3568_FnNAS-k6.18-trim_$(date +%Y.%m.%d).img}"
BLD="${ATK_BUILD_DIR:-/root/atk-work/atk-build}"
FIT="${FIT_IMG:-$BLD/boot-618-gz.img}"
RFS="${RFS_IMG:-$BLD/rootfs-618-ext4.img}"
mkdir -p "$(dirname -- "$DST")"

BOOT_OFF=$((0x4F9226)); BOOT_SLOT=40579584
ROOT_OFF=$((0x5B8C226)); ROOT_SLOT=3577741312

FSZ=$(stat -c%s "$FIT")
RSZ=$(stat -c%s "$RFS")
echo "==== 1. Slot size check ===="
printf "  boot.img  : %12d / %12d\n" "$FSZ" "$BOOT_SLOT"
printf "  rootfs.img: %12d / %12d\n" "$RSZ" "$ROOT_SLOT"
[ "$FSZ" -le "$BOOT_SLOT" ] || { echo "ERROR: boot FIT too large"; exit 1; }
[ "$RSZ" -eq "$ROOT_SLOT" ] || { echo "ERROR: rootfs size != ROOT_SLOT"; exit 1; }
SRC_SZ=$(stat -c%s "$SRC")
TAIL_OFF=$((ROOT_OFF + ROOT_SLOT))
[ "$SRC_SZ" -ge "$TAIL_OFF" ] || { echo "ERROR: base image is shorter than the rootfs slot"; exit 1; }

echo "==== 2. Copy vendor RKAF base image ===="
STAGED=$(mktemp "${DST}.part.XXXXXX")
trap 'rm -f "$STAGED"' EXIT
cp -f "$SRC" "$STAGED"

echo "==== 3. Splice 6.18-trim FIT boot.img @0x$(printf %X $BOOT_OFF) ===="
dd if="$FIT" of="$STAGED" bs=1M oflag=seek_bytes seek="$BOOT_OFF" conv=notrunc,fsync status=none

echo "==== 4. Splice 6.18-trim rootfs-618-ext4.img @0x$(printf %X $ROOT_OFF) ===="
dd if="$RFS" of="$STAGED" bs=1M oflag=seek_bytes seek="$ROOT_OFF" conv=notrunc,fsync status=none

echo "==== 5. Independent read-back verification ===="
cmp -n "$FSZ" -i "$BOOT_OFF:0" "$STAGED" "$FIT"
echo "  OK  boot FIT exact match"
cmp -n "$RSZ" -i "$ROOT_OFF:0" "$STAGED" "$RFS"
echo "  OK  entire rootfs exact match"

echo "==== 6. Verify untouched regions (pre-boot, between boot & rootfs, post-rootfs) ===="
cmp -n "$BOOT_OFF" "$SRC" "$STAGED"
FIT_END=$((BOOT_OFF + FSZ))
cmp -n "$((ROOT_OFF - FIT_END))" -i "$FIT_END" "$SRC" "$STAGED"
cmp -i "$TAIL_OFF" "$SRC" "$STAGED"
echo "  OK  every byte outside the FIT and rootfs matches the base image"
DST_SZ=$(stat -c%s "$STAGED")
[ "$SRC_SZ" -eq "$DST_SZ" ] && echo "  OK  total size exact match ($DST_SZ bytes)" || { echo "  FAIL total size mismatch"; exit 1; }

echo "==== 7. Final image summary ===="
mv -f "$STAGED" "$DST"
ls -lh "$DST"
sha256sum "$DST"
