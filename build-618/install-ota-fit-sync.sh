#!/bin/bash
# Deploy /etc/kernel/postinst.d/99-atk-fit-sync and /etc/fnnas-atk/{dtb,resource} to a live ATK-DLRK3568 NAS.
# Usage:
#   NAS_HOST=root@<nas-ip> [SSH_KEY=/path/to/key] bash tools/install-atk-fit-sync.sh
set -e

NAS_HOST="${1:-${NAS_HOST:?Usage: NAS_HOST=root@<nas-ip> [SSH_KEY=/path/to/key] $0}}"
SSH_KEY="${SSH_KEY:-}"
DTB="${ATK_DTB:-/root/atk-work/dtb618/rk3568-alientek-dlrk3568.dtb}"
RES="${ATK_RES:-/root/atk-work/atk-build/resource-618.img}"
TEST_VMLINUZ="${TEST_VMLINUZ:-}"

SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=no -o ConnectTimeout=8)
if [ -n "$SSH_KEY" ]; then
    SSH_OPTS+=(-i "$SSH_KEY" -o IdentitiesOnly=yes)
fi

ssh "${SSH_OPTS[@]}" "$NAS_HOST" 'mkdir -p /etc/fnnas-atk /etc/kernel/postinst.d'
scp "${SSH_OPTS[@]}" "$DTB" "$NAS_HOST:/etc/fnnas-atk/rk3568-alientek-dlrk3568.dtb"
scp "${SSH_OPTS[@]}" "$RES" "$NAS_HOST:/etc/fnnas-atk/resource-618.img"

ssh "${SSH_OPTS[@]}" "$NAS_HOST" 'cat > /etc/kernel/postinst.d/99-atk-fit-sync' <<'HOOK'
#!/bin/bash
# Automatically repack & flash external FIT to /dev/disk/by-partlabel/boot
# whenever fnOS OTA installs a new linux-image-*-trim kernel.
set -e

VERSION="$1"
KERNEL_IMG="${2:-/boot/vmlinuz-$VERSION}"
DRY_RUN="${ATK_FIT_DRY_RUN:-0}"
LOG=/var/log/atk-fit-sync.log
log() { echo "$*" | tee -a "$LOG"; }

log "=== $(date '+%F %T') 99-atk-fit-sync version=$VERSION img=$KERNEL_IMG dry=$DRY_RUN ==="

case "$VERSION" in
    *trim*) ;;
    *) log "Not a trim kernel ($VERSION), skipping."; exit 0 ;;
esac

if [ -n "$DEB_MAINT_PARAMS" ]; then
    eval set -- "$DEB_MAINT_PARAMS"
    [ "$1" = "configure" ] || { log "Phase=$1, skipping."; exit 0; }
fi

[ -f "$KERNEL_IMG" ] || { log "ERROR: kernel image not found: $KERNEL_IMG"; exit 1; }
DTB=/etc/fnnas-atk/rk3568-alientek-dlrk3568.dtb
RES=/etc/fnnas-atk/resource-618.img
BOOT_DEV=/dev/disk/by-partlabel/boot
[ -f "$DTB" ] && [ -f "$RES" ] || { log "ERROR: missing $DTB or $RES"; exit 1; }
[ -b "$BOOT_DEV" ] || { log "ERROR: missing $BOOT_DEV"; exit 1; }
command -v mkimage >/dev/null 2>&1 || { log "ERROR: mkimage not found"; exit 1; }
command -v dtc >/dev/null 2>&1 || { log "ERROR: dtc not found"; exit 1; }

WORK=$(mktemp -d /tmp/atk-fit.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

file "$KERNEL_IMG" | grep -qi "ARM64" || { log "ERROR: $KERNEL_IMG is NOT ARM64! Refusing to flash."; exit 1; }

gzip -6 -c "$KERNEL_IMG" > "$WORK/Image.gz"
cat > "$WORK/boot.its" <<EOF
/dts-v1/;
/ {
    description = "FnNAS $VERSION boot FIT (auto-OTA) for ATK-DLRK3568";
    images {
        fdt {
            data = /incbin/("$DTB");
            type = "flat_dt";
            arch = "arm64";
            compression = "none";
            load = <0xffffff00>;
            hash { algo = "sha256"; };
        };
        kernel {
            data = /incbin/("$WORK/Image.gz");
            type = "kernel";
            arch = "arm64";
            os = "linux";
            compression = "gzip";
            entry = <0xffffff01>;
            load = <0xffffff01>;
            hash { algo = "sha256"; };
        };
        resource {
            data = /incbin/("$RES");
            type = "multi";
            arch = "arm64";
            compression = "none";
            hash { algo = "sha256"; };
        };
    };
    configurations {
        default = "conf";
        conf { fdt = "fdt"; kernel = "kernel"; multi = "resource"; };
    };
};
EOF

mkimage -f "$WORK/boot.its" -E -p 0x800 "$WORK/boot.img" >/dev/null
SZ=$(stat -c%s "$WORK/boot.img")
PART_SZ=$(blockdev --getsize64 "$BOOT_DEV")
echo "Built FIT boot.img: $SZ bytes (boot partition: $PART_SZ bytes)" | tee -a "$LOG"
[ "$SZ" -gt 1048576 ] && [ "$SZ" -le "$PART_SZ" ] || { log "ERROR: invalid FIT size $SZ"; exit 1; }
MAGIC=$(od -An -tx1 -N4 "$WORK/boot.img" | tr -d ' \n')
[ "$MAGIC" = "d00dfeed" ] || { log "ERROR: invalid FIT magic $MAGIC"; exit 1; }

if [ "$DRY_RUN" = "1" ]; then
    log "DRY RUN OK: FIT valid (magic=$MAGIC, size=$SZ), not writing to $BOOT_DEV"
    exit 0
fi

dd if="$WORK/boot.img" of="$BOOT_DEV" bs=1M conv=fsync status=none
dd if="$BOOT_DEV" of="$WORK/verify.img" bs=1M iflag=count_bytes count="$SZ" status=none
cmp -s "$WORK/boot.img" "$WORK/verify.img" || { log "ERROR: read-back verify failed!"; exit 1; }
log "SUCCESS: Flashed and verified $VERSION to $BOOT_DEV ($SZ bytes)"
HOOK

ssh "${SSH_OPTS[@]}" "$NAS_HOST" 'chmod 755 /etc/kernel/postinst.d/99-atk-fit-sync'
if [ -n "$TEST_VMLINUZ" ] && [ -f "$TEST_VMLINUZ" ]; then
    scp "${SSH_OPTS[@]}" "$TEST_VMLINUZ" "$NAS_HOST:/tmp/test-vmlinuz"
    ssh "${SSH_OPTS[@]}" "$NAS_HOST" 'ATK_FIT_DRY_RUN=1 /etc/kernel/postinst.d/99-atk-fit-sync 6.18.18.c1145-trim /tmp/test-vmlinuz && rm -f /tmp/test-vmlinuz'
fi
