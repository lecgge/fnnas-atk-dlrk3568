#!/bin/bash
# Splice 6.18.18-trim FIT boot.img + clean ext4 rootfs into vendor RKAF update.img and verify every segment.
set -e

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/out}"
BLD="${BLD:-/root/atk-work/atk-build}"
SRC="${VENDOR_IMG:-$ROOT_DIR/hdmi_ubuntu26.04.1_update.img}"
DST="${DST_IMG:-$OUT_DIR/fnnas_ATK-DLRK3568_FnNAS-k6.18-trim_$(date +%Y.%m.%d).img}"
FIT="${FIT_IMG:-$BLD/boot-618-gz.img}"
RFS="${RFS_IMG:-$BLD/rootfs-618-ext4.img}"

BOOT_OFF=$((0x4F9226)); BOOT_SLOT=40579584
ROOT_OFF=$((0x5B8C226)); ROOT_SLOT=3577741312

mkdir -p "$OUT_DIR"
FSZ=$(stat -c%s "$FIT")
RSZ=$(stat -c%s "$RFS")
echo "==== 1. Slot size check ===="
printf "  boot.img  : %12d / %12d\n" "$FSZ" "$BOOT_SLOT"
printf "  rootfs.img: %12d / %12d\n" "$RSZ" "$ROOT_SLOT"
[ "$FSZ" -le "$BOOT_SLOT" ] || { echo "ERROR: boot FIT too large"; exit 1; }
[ "$RSZ" -eq "$ROOT_SLOT" ] || { echo "ERROR: rootfs size != ROOT_SLOT"; exit 1; }

echo "==== 2. Copy vendor RKAF base image ===="
rm -f "$DST"
cp -f "$SRC" "$DST"

echo "==== 3. Splice 6.18-trim FIT boot.img @0x$(printf %X $BOOT_OFF) ===="
dd if="$FIT" of="$DST" bs=1M oflag=seek_bytes seek="$BOOT_OFF" conv=notrunc,fsync status=none

echo "==== 4. Splice 6.18-trim rootfs-618-ext4.img @0x$(printf %X $ROOT_OFF) ===="
dd if="$RFS" of="$DST" bs=1M oflag=seek_bytes seek="$ROOT_OFF" conv=notrunc,fsync status=none

echo "==== 5. Independent read-back verification ===="
dd if="$DST" of=/tmp/v618_boot bs=1M iflag=skip_bytes,count_bytes skip=$BOOT_OFF count=$FSZ status=none
cmp -s /tmp/v618_boot "$FIT" && echo "  OK  boot FIT exact match" || { echo "  FAIL boot FIT mismatch"; exit 1; }

dd if="$DST" of=/tmp/v618_rfs_head bs=1M iflag=skip_bytes,count_bytes skip=$ROOT_OFF count=$((64*1024*1024)) status=none
dd if="$RFS" of=/tmp/r618_rfs_head bs=1M count=64 status=none
cmp -s /tmp/v618_rfs_head /tmp/r618_rfs_head && echo "  OK  rootfs head 64MB exact match" || { echo "  FAIL rootfs head"; exit 1; }

dd if="$DST" of=/tmp/v618_rfs_tail bs=1M iflag=skip_bytes,count_bytes skip=$((ROOT_OFF + RSZ - 64*1024*1024)) count=$((64*1024*1024)) status=none
dd if="$RFS" of=/tmp/r618_rfs_tail bs=1M skip=$(( (RSZ - 64*1024*1024) / (1024*1024) )) count=64 status=none
cmp -s /tmp/v618_rfs_tail /tmp/r618_rfs_tail && echo "  OK  rootfs tail 64MB exact match" || { echo "  FAIL rootfs tail"; exit 1; }

echo "==== 6. Verify untouched regions ===="
cmp -n "$BOOT_OFF" -s "$SRC" "$DST" && echo "  OK  [0 .. 0x$(printf %X $BOOT_OFF)) untouched" || { echo "  FAIL pre-boot modified"; exit 1; }
SRC_SZ=$(stat -c%s "$SRC")
DST_SZ=$(stat -c%s "$DST")
[ "$SRC_SZ" -eq "$DST_SZ" ] && echo "  OK  total size exact match ($DST_SZ bytes)" || { echo "  FAIL total size mismatch"; exit 1; }
TAIL_OFF=$((ROOT_OFF + ROOT_SLOT))
TAIL_LEN=$((DST_SZ - TAIL_OFF))
dd if="$SRC" of=/tmp/s_tail bs=1M iflag=skip_bytes,count_bytes skip=$TAIL_OFF count=$TAIL_LEN status=none
dd if="$DST" of=/tmp/d_tail bs=1M iflag=skip_bytes,count_bytes skip=$TAIL_OFF count=$TAIL_LEN status=none
cmp -s /tmp/s_tail /tmp/d_tail && echo "  OK  [rootfs_end .. EOF) ($TAIL_LEN bytes) untouched" || { echo "  FAIL tail modified"; exit 1; }

rm -f /tmp/v618_boot /tmp/v618_rfs_head /tmp/r618_rfs_head /tmp/v618_rfs_tail /tmp/r618_rfs_tail /tmp/s_tail /tmp/d_tail

echo "==== 7. Final image summary ===="
ls -lh "$DST"
md5sum "$DST"
