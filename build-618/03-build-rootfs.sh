#!/bin/bash
# Build clean FnNAS 1.2.0701 + official 6.18.18.c1145-trim rootfs ext4 for ATK-DLRK3568
# Source: official fnos_Mainland-PE_arm_1.2.0701_fastrhino-r66s_2882.img partition 2
# Keeps native 6.18.18.c1145-trim modules (TrimACL, ZFS, RK vcodec/GPU, dwmac_rk, etc.)
# Removes all obsolete 6.1 workarounds (libfnacl, fnstat, mount/umount/zpool/zfs/mdadm shims, vol-mount mknod hack).
set -e

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
# One line containing the old volume ID, /dev/mapper name (without its path), and Btrfs UUID.
# The workspace-local manifest is ignored by Git. An empty override builds a generic image.
RECOVERY_VOLUME_FILE="${ATK_RECOVERY_VOLUME_FILE-$ROOT_DIR/work/atk-recovery-volume.conf}"
if [ -n "$RECOVERY_VOLUME_FILE" ]; then
    if [ -f "$RECOVERY_VOLUME_FILE" ]; then
        bash "$SCRIPT_DIR/fnnas-recover-volume.sh" --validate "$RECOVERY_VOLUME_FILE"
    elif [ "${ATK_RECOVERY_VOLUME_FILE+x}" ]; then
        echo "Missing recovery volume manifest: $RECOVERY_VOLUME_FILE" >&2
        exit 1
    else
        RECOVERY_VOLUME_FILE=
    fi
fi

R66S_IMG="${R66S_IMG:-/root/atk-work/fnnas/fnnas-arm64/fnos_Mainland-PE_arm_1.2.0701_fastrhino-r66s_2882.img}"
# Optional: pass SSH_PUBKEY_FILE=/path/to/key.pub to pre-install a root SSH public key.
SSH_PUBKEY_FILE="${SSH_PUBKEY_FILE:-}"
ATK_DTB="${ATK_DTB:-/root/atk-work/dtb618/rk3568-alientek-dlrk3568.dtb}"
BLD="${ATK_BUILD_DIR:-/root/atk-work/atk-build}"
ATK_RES="${ATK_RES:-$BLD/resource-618.img}"
IMG=$BLD/rootfs-618-ext4.img
SLOT=3577741312
W=/tmp/rfs618
KEEP_LOCALES="zh_CN zh_CN.utf8 en_US en_US.utf8"

cleanup() {
    sync || true
    umount "$W/src" 2>/dev/null || true
    umount "$W/mnt" 2>/dev/null || true
    umount "$W/chk" 2>/dev/null || true
    [ -n "${LOOP:-}" ] && losetup -d "$LOOP" 2>/dev/null || true
}
trap cleanup EXIT

umount -l "$W/src" "$W/mnt" "$W/chk" 2>/dev/null || true
rm -rf "$W"
mkdir -p "$W/src" "$W/dst" "$W/mnt" "$W/chk"

echo "==== 1. Unpack official R66S FnNAS rootfs (with native 6.18.18.c1145-trim modules) ===="
LOOP=$(losetup -P -f --show -r "$R66S_IMG")
mount -o ro "${LOOP}p2" "$W/src"
cp -a "$W/src"/. "$W/dst"/
umount "$W/src"
losetup -d "$LOOP"
LOOP=""
D="$W/dst"

echo "  Unpacked size: $(du -sh "$D" | awk '{print $1}')"
echo "  Kernel modules: $(ls "$D/lib/modules")"

echo "==== 2. Prune non-essential bloat to fit 3.33 GiB ext4 slot comfortably ===="
cut_path() {
    if [ -e "$D/$1" ]; then
        rm -rf "${D:?}/$1"
        printf "  - %s\n" "$1"
    fi
}
for p in \
    usr/share/AAVMF \
    usr/lib/firmware/intel \
    usr/lib/firmware/mediatek \
    usr/lib/firmware/qcom \
    usr/lib/firmware/amlogic \
    usr/lib/firmware/uwe5622 \
    usr/lib/firmware/amdgpu \
    usr/lib/firmware/nvidia \
    usr/lib/firmware/i915 \
    usr/lib/firmware/xe \
    usr/lib/firmware/mrvl \
    usr/lib/firmware/ath10k \
    usr/lib/firmware/ath11k \
    usr/lib/firmware/ath12k \
    usr/lib/aarch64-linux-gnu/libLLVM-14.so.1 \
    usr/lib/aarch64-linux-gnu/libLLVM-15.so.1 \
    usr/bin/aarch64-linux-gnu-lto-dump-12 \
    usr/bin/aarch64-linux-gnu-ld.gold \
    usr/bin/qemu-system-aarch64 \
    usr/bin/qemu-system-arm \
    usr/bin/qemu-aarch64-static \
    usr/lib/grub \
    usr/lib/git-core \
    usr/src \
    usr/share/doc \
    usr/share/man \
    usr/share/info \
    usr/include \
    var/cache \
    var/lib/apt/lists \
    usr/lib/gcc \
    usr/bin/aarch64-linux-gnu-gcc-12 \
    usr/bin/aarch64-linux-gnu-cpp-12 \
    usr/bin/aarch64-linux-gnu-ld \
    usr/bin/aarch64-linux-gnu-ld.bfd \
    usr/bin/aarch64-linux-gnu-as \
    usr/bin/aarch64-linux-gnu-objcopy \
    usr/bin/aarch64-linux-gnu-objdump \
    usr/bin/aarch64-linux-gnu-readelf \
    usr/bin/aarch64-linux-gnu-strip \
    usr/bin/aarch64-linux-gnu-ar \
    usr/bin/aarch64-linux-gnu-nm \
    usr/bin/aarch64-linux-gnu-ranlib \
    usr/share/pocketsphinx \
    usr/share/vim \
    usr/share/emacs \
    usr/share/ghostscript \
    usr/share/icons \
    usr/share/proj \
    usr/share/qemu \
    usr/share/qt5 \
    usr/share/poppler \
    usr/lib/aarch64-linux-gnu/gconv \
    usr/lib/aarch64-linux-gnu/libvulkan_radeon.so \
    usr/lib/aarch64-linux-gnu/libvulkan_freedreno.so \
    usr/lib/aarch64-linux-gnu/libvulkan_broadcom.so \
    usr/lib/aarch64-linux-gnu/libvulkan_nouveau.so \
    usr/lib/firmware/aic8800 \
    usr/lib/firmware/brcm \
    usr/lib/firmware/seekwave \
    usr/lib/firmware/cypress \
    usr/lib/firmware/meson \
    usr/libexec/docker/cli-plugins/docker-buildx \
    usr/share/i18n; do
    cut_path "$p"
done

if [ -d "$D/usr/share/locale" ]; then
    mkdir -p "$W/keep"
    for l in $KEEP_LOCALES; do
        [ -e "$D/usr/share/locale/$l" ] && mv "$D/usr/share/locale/$l" "$W/keep/"
    done
    rm -rf "${D:?}/usr/share/locale"
    mkdir -p "$D/usr/share/locale"
    for f in "$W/keep"/*; do
        [ -e "$f" ] && mv "$f" "$D/usr/share/locale/"
    done
    echo "  - usr/share/locale trimmed to: $KEEP_LOCALES"
fi
mkdir -p "$D/var/cache" "$D/var/lib/apt/lists"
echo "  After prune size: $(du -sh "$D" | awk '{print $1}')"

echo "==== 3. Configure fstab, mainline UART2 ttyS2, modules-load, zram ===="
cat > "$D/etc/fstab" <<'EOF'
# <file system> <mount point>   <type>  <options>       <dump> <pass>
PARTUUID=614e0000-0000-4b53-8000-1d28000054a9  /  ext4  defaults,noatime  0 1
tmpfs                     /tmp   tmpfs  defaults,nosuid  0 0
EOF

# Serial console: mainline 6.18 UART2 is ttyS2 @ 1500000
rm -rf "$D/etc/systemd/system/serial-getty@ttyAMA0.service" \
       "$D/etc/systemd/system/getty.target.wants/serial-getty@ttyAMA0.service" \
       "$D/etc/systemd/system/serial-getty@ttyAMA0.service.d" \
       "$D/etc/systemd/system/serial-getty@ttyFIQ0.service" \
       "$D/etc/systemd/system/getty.target.wants/serial-getty@ttyFIQ0.service" \
       "$D/etc/systemd/system/serial-getty@ttyFIQ0.service.d"
mkdir -p "$D/etc/systemd/system/getty.target.wants" \
         "$D/etc/systemd/system/serial-getty@ttyS2.service.d"
ln -sf /lib/systemd/system/serial-getty@.service \
       "$D/etc/systemd/system/getty.target.wants/serial-getty@ttyS2.service"
cat > "$D/etc/systemd/system/serial-getty@ttyS2.service.d/override.conf" <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty -o '-p -- \\u' --keep-baud 1500000,115200,38400,9600 %I $TERM
EOF

# Ensure RK3568 GMAC driver loads early at boot
mkdir -p "$D/etc/modules-load.d"
cat > "$D/etc/modules-load.d/atk-rk3568.conf" <<'EOF'
dwmac_rk
EOF
printf '%s\n' raid1 > "$D/etc/modules-load.d/atk-raid1.conf"

# Remove x86-only msr. fnOS loads the RK3568 RGA2 through the rga3 module.
[ -f "$D/etc/modules" ] && sed -i 's/^msr$/#msr/' "$D/etc/modules"

# Fix nmbd Type=forking (nmbd -D forks, default Type=notify fails with protocol)
mkdir -p "$D/etc/systemd/system/nmbd.service.d"
cat > "$D/etc/systemd/system/nmbd.service.d/forking.conf" <<'EOF'
[Service]
Type=forking
EOF

# Ensure zramswap uses zstd (supported by 6.18-trim)
if [ -f "$D/etc/default/zramswap" ]; then
    sed -i 's/^#*ALGO=.*/ALGO=zstd/' "$D/etc/default/zramswap"
fi

echo "==== 4. Mask resize-rootfs.service & install fnnas-grow-rootfs.service ===="
mkdir -p "$D/etc/systemd/system" "$D/usr/local/sbin"
rm -f "$D/etc/systemd/system/multi-user.target.wants/resize-rootfs.service"
ln -sf /dev/null "$D/etc/systemd/system/resize-rootfs.service"

if [ -f "$D/etc/fnnas.conf" ]; then
    sed -i 's/^rootfs_limit_gib=.*/rootfs_limit_gib="128"/' "$D/etc/fnnas.conf"
fi

cat > "$D/usr/local/sbin/fnnas-grow-rootfs.sh" <<'GROW'
#!/bin/bash
# Expand eMMC root partition (p6) to fill the whole 64GB eMMC by removing unused Android p7/p8.
set -u
LOG=/var/log/fnnas-grow-rootfs.log
exec >>"$LOG" 2>&1 || true
echo "=== $(date '+%F %T') start ==="

ROOT_SRC=$(findmnt -n -o SOURCE / 2>/dev/null) || { echo "root source not found"; exit 0; }
ROOT_PART=${ROOT_SRC##*[!0-9]}
[ -n "$ROOT_PART" ] || { echo "cannot parse partno from $ROOT_SRC"; exit 0; }
DEV=$(lsblk -no PKNAME "$ROOT_SRC" 2>/dev/null | head -1)
[ -n "$DEV" ] || { echo "cannot find parent disk"; exit 0; }
DISK=/dev/$DEV
echo "root=/dev/${DEV}p${ROOT_PART} disk=$DISK"

for sysdir in /sys/block/$DEV/${DEV}p*; do
    [ -e "$sysdir/partition" ] || continue
    n=$(cat "$sysdir/partition")
    [ "$n" -gt "$ROOT_PART" ] || continue
    node=/dev/${DEV}p${n}
    [ -b "$node" ] || continue
    if lsblk -no MOUNTPOINT "$node" 2>/dev/null | tr -d '[:space:]' | grep -q .; then
        echo "  p$n mounted, skip"; continue
    fi
    if [ -d "$sysdir/holders" ] && [ -n "$(ls -A "$sysdir/holders" 2>/dev/null)" ]; then
        echo "  p$n has holders, skip"; continue
    fi
    parted -s "$DISK" rm "$n" >/dev/null 2>&1 && echo "  removed p$n" || echo "  failed rm p$n"
done
partprobe "$DISK" >/dev/null 2>&1 || partx -u "$DISK" >/dev/null 2>&1 || true
sleep 2

ST=$(cat "/sys/block/$DEV/${DEV}p${ROOT_PART}/start" 2>/dev/null)
SZ=$(cat "/sys/block/$DEV/${DEV}p${ROOT_PART}/size" 2>/dev/null)
TOT=$(cat "/sys/block/$DEV/size" 2>/dev/null)
if [ -n "$ST" ] && [ -n "$SZ" ] && [ -n "$TOT" ] && [ $((ST + SZ)) -lt $((TOT - 2048)) ]; then
    parted -s "$DISK" unit MiB resizepart "$ROOT_PART" 100% >/dev/null 2>&1 \
        && echo "  resizepart 100% ok" || { echo "  resizepart failed"; exit 0; }
    partprobe "$DISK" >/dev/null 2>&1 || partx -u "$DISK" >/dev/null 2>&1 || true
    sleep 3
else
    echo "  partition already full"
fi

NEW=$(lsblk -bn -o SIZE "/dev/${DEV}p${ROOT_PART}" 2>/dev/null | head -1 | tr -d '[:space:]')
CUR=$(df -B1 --output=size / 2>/dev/null | tail -1 | tr -d '[:space:]')
echo "  part=$NEW fs=$CUR"
if [ -n "$NEW" ] && [ -n "$CUR" ] && [ "$NEW" -gt $((CUR + 10485760)) ]; then
    resize2fs "/dev/${DEV}p${ROOT_PART}" >/dev/null 2>&1 \
        && echo "  resize2fs ok" || echo "  resize2fs failed"
else
    echo "  fs already full"
fi
echo "=== $(date '+%F %T') done ==="
exit 0
GROW
chmod 755 "$D/usr/local/sbin/fnnas-grow-rootfs.sh"

cat > "$D/etc/systemd/system/fnnas-grow-rootfs.service" <<'SVCEOF'
[Unit]
Description=Grow root partition to fill the whole eMMC
DefaultDependencies=no
After=local-fs.target
Before=resmon_service.service sysinfo_service.service multi-user.target
ConditionPathExists=/usr/local/sbin/fnnas-grow-rootfs.sh

[Service]
Type=oneshot
RemainAfterExit=yes
TimeoutStartSec=180
ExecStart=/usr/local/sbin/fnnas-grow-rootfs.sh

[Install]
WantedBy=multi-user.target
SVCEOF
mkdir -p "$D/etc/systemd/system/multi-user.target.wants"
ln -sf ../fnnas-grow-rootfs.service "$D/etc/systemd/system/multi-user.target.wants/fnnas-grow-rootfs.service"

echo "==== 5. Install ONLY minimal eMMC smartctl shim (nvme/sd pass straight through) ===="
mkdir -p "$D/usr/local/sbin/fnnas-compat"
cat > "$D/usr/local/sbin/fnnas-compat/smartctl" <<'SHIM'
#!/bin/bash
# eMMC has no ATA SMART interface; pass nvme/sd straight through to smartctl.real.
REAL=/usr/sbin/smartctl.real
[ -x "$REAL" ] || { echo "smartctl.real missing" >&2; exit 127; }

DEV=""; prev=""
for a in "$@"; do
    case "$prev" in -d|--device) DEV="$a" ;; esac
    case "$a" in /dev/*) DEV="$a" ;; esac
    case "$a" in -*) ;; *) prev="$a" ;; esac
done
case "$DEV" in
    ""|/dev/mmcblk*) ;;
    *) exec "$REAL" "$@" ;;
esac

if OUT=$("$REAL" "$@" 2>/dev/null) && [ $? -eq 0 ]; then
    printf '%s\n' "$OUT"; exit 0
fi

JSON=no
for a in "$@"; do [ "$a" = "--json" ] && JSON=yes; done
if [ "$JSON" = yes ]; then
    cat <<JSONEOF
{
  "json_format_version": [ 1, 0 ],
  "smartctl": {
    "version": [ 7, 3 ],
    "platform_info": "fnnas-compat",
    "argv": [ "smartctl", "$DEV" ],
    "exit_status": 0
  },
  "device": {
    "name": "$DEV",
    "info_name": "$DEV",
    "type": "scsi",
    "protocol": "SCSI"
  },
  "smart_support": { "available": false, "enabled": false },
  "smart_status": { "passed": true }
}
JSONEOF
else
    echo "$DEV: eMMC does not support ATA SMART"
    echo "SMART Support is: Unavailable"
fi
exit 0
SHIM
chmod 755 "$D/usr/local/sbin/fnnas-compat/smartctl"
if [ -e "$D/usr/sbin/smartctl" ] && [ ! -L "$D/usr/sbin/smartctl" ]; then
    mv "$D/usr/sbin/smartctl" "$D/usr/sbin/smartctl.real"
    ln -s /usr/local/sbin/fnnas-compat/smartctl "$D/usr/sbin/smartctl"
    echo "  + installed eMMC-only smartctl shim"
fi

echo "==== 6. Optional root SSH public key & OTA FIT sync hook ===="
if [ -n "$SSH_PUBKEY_FILE" ] && [ -s "$SSH_PUBKEY_FILE" ]; then
    mkdir -p "$D/root/.ssh" "$D/etc/ssh/sshd_config.d"
    chmod 700 "$D/root/.ssh"
    cp -f "$SSH_PUBKEY_FILE" "$D/root/.ssh/authorized_keys"
    chmod 600 "$D/root/.ssh/authorized_keys"
    cat > "$D/etc/ssh/sshd_config.d/99-fnnas-atk-rootkey.conf" <<'SSHEOF'
PermitRootLogin prohibit-password
PubkeyAuthentication yes
SSHEOF
    echo "  + installed SSH public key from SSH_PUBKEY_FILE into /root/.ssh/authorized_keys"
else
    echo "  - SSH_PUBKEY_FILE not set; skipping root authorized_keys pre-install"
fi

if [ -f "$ATK_DTB" ] && [ -f "$ATK_RES" ]; then
    mkdir -p "$D/etc/fnnas-atk" "$D/etc/kernel/postinst.d"
    cp -f "$ATK_DTB" "$D/etc/fnnas-atk/rk3568-alientek-dlrk3568.dtb"
    cp -f "$ATK_RES" "$D/etc/fnnas-atk/resource-618.img"
    cat > "$D/etc/kernel/postinst.d/99-atk-fit-sync" <<'HOOK'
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
    chmod 755 "$D/etc/kernel/postinst.d/99-atk-fit-sync"
    echo "  + installed /etc/kernel/postinst.d/99-atk-fit-sync + /etc/fnnas-atk/{dtb,resource}"
fi

if [ -n "$RECOVERY_VOLUME_FILE" ]; then
    echo "==== Install first-boot fnOS volume recovery ===="
    install -d "$D/etc/fnnas-atk" "$D/usr/local/sbin" \
        "$D/etc/systemd/system/trim_init.service.wants"
    install -m 0600 "$RECOVERY_VOLUME_FILE" "$D/etc/fnnas-atk/recovery-volume.conf"
    install -m 0755 "$SCRIPT_DIR/fnnas-recover-volume.sh" "$D/usr/local/sbin/fnnas-recover-volume.sh"
    cat > "$D/etc/systemd/system/fnnas-recover-volume.service" <<'EOF'
[Unit]
Description=Recover the configured fnOS storage volume
Wants=postgresql@15-main.service
After=systemd-modules-load.service systemd-udev-trigger.service systemd-udev-settle.service postgresql@15-main.service
Before=trim_init.service
ConditionPathExists=/etc/fnnas-atk/recovery-volume.conf
ConditionPathExists=!/var/lib/fnnas-atk/storage-recovered

[Service]
Type=oneshot
TimeoutStartSec=60s
ExecStart=/usr/local/sbin/fnnas-recover-volume.sh
EOF
    ln -s ../fnnas-recover-volume.service \
        "$D/etc/systemd/system/trim_init.service.wants/fnnas-recover-volume.service"
fi

echo "==== 7. Build journaled ext4 rootfs-618-ext4.img ($SLOT bytes) ===="
rm -f "$IMG"
truncate -s "$SLOT" "$IMG"
mkfs.ext4 -F -q -m 0 -L ROOTFS -I 256 -O ^dir_index -J size=64 "$IMG"
mount -o loop "$IMG" "$W/mnt"
cp -a "$D"/. "$W/mnt"/
sync
df -h "$W/mnt" | tail -1
sync
umount "$W/mnt"

echo "==== 8. e2fsck ===="
e2fsck -f -y -D "$IMG" 2>&1 | tail -5

echo "==== 9. Final rootfs verification ===="
mount -o loop,ro "$IMG" "$W/chk"
df -h "$W/chk" | tail -1
tune2fs -l "$IMG" 2>/dev/null | grep -iE "^Filesystem state|^Filesystem features|Journal" | sed 's/^/  /'
for p in sbin/init usr/trim/bin usr/bin/dockerd usr/bin/containerd \
         usr/libexec/docker/cli-plugins/docker-compose var/lib/postgresql \
         lib/modules/6.18.18.c1145-trim \
         lib/modules/6.18.18.c1145-trim/updates/trim/zfs/zfs.ko \
         lib/modules/6.18.18.c1145-trim/updates/trim/rk_vcodec/rk_vcodec.ko \
         lib/modules/6.18.18.c1145-trim/kernel/drivers/net/ethernet/stmicro/stmmac/dwmac-rk.ko \
         etc/openvswitch etc/fstab etc/modules-load.d/atk-rk3568.conf; do
    if [ -e "$W/chk/$p" ]; then
        echo "  OK  $p"
    else
        echo "  MISS $p"
    fi
done
grep -Fx raid1 "$W/chk/etc/modules-load.d/atk-raid1.conf"
if [ -n "$RECOVERY_VOLUME_FILE" ]; then
    cmp "$RECOVERY_VOLUME_FILE" "$W/chk/etc/fnnas-atk/recovery-volume.conf"
    cmp "$SCRIPT_DIR/fnnas-recover-volume.sh" "$W/chk/usr/local/sbin/fnnas-recover-volume.sh"
    test -f "$W/chk/etc/systemd/system/trim_init.service.wants/fnnas-recover-volume.service"
    echo "  OK  verified the recovery manifest, script and boot dependency"
fi
umount "$W/chk"
echo "DONE: $IMG ($(stat -c%s "$IMG") bytes)"
