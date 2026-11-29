#!/bin/bash
# Build external FIT boot.img for ATK-DLRK3568 with official fnOS 6.18.18-trim ARM64 kernel.
# Key fix: strips stale 6.1 rk-kernel.dtb from resource.img so vendor next-dev U-Boot
# does not set GD_FLG_KDTB_READY and loads our 6.18 DTB from the FIT 'fdt' node.
set -e

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/out}"
BLD="${BLD:-/root/atk-work/atk-build}"
DTB="${ATK_DTB:-/root/atk-work/dtb618/rk3568-alientek-dlrk3568.dtb}"
VMLINUZ="${VMLINUZ:-/root/atk-work/dtb618/vmlinuz-6.18.18.c1145-trim}"
RES_ORIG="${RES_ORIG:-$BLD/resource.img}"
RES="${ATK_RES:-$BLD/resource-618.img}"
MKIMAGE="${MKIMAGE:-$(command -v mkimage || echo /root/atk-work/atk_dlrk3568_linux6.1/rkbin/tools/mkimage)}"
RTOOL="${RTOOL:-/root/atk-work/atk_dlrk3568_linux6.1/rkbin/tools/resource_tool}"
DUMPIMAGE="${DUMPIMAGE:-$(command -v dumpimage || echo /root/atk-work/atk_dlrk3568_linux6.1/u-boot/tools/dumpimage)}"

mkdir -p "$OUT_DIR" "$BLD"

echo "=== 1. Verify compiled 6.18 DTB properties ==="
echo "tcs4525 min/max uV: $(fdtget -t u "$DTB" /i2c@fdd40000/regulator@1c regulator-min-microvolt) / $(fdtget -t u "$DTB" /i2c@fdd40000/regulator@1c regulator-max-microvolt)"
echo "LDO_REG4 min/max uV: $(fdtget -t u "$DTB" /i2c@fdd40000/pmic@20/regulators/LDO_REG4 regulator-min-microvolt) / $(fdtget -t u "$DTB" /i2c@fdd40000/pmic@20/regulators/LDO_REG4 regulator-max-microvolt)"
echo "chosen stdout-path: $(fdtget -t s "$DTB" /chosen stdout-path)"
echo "chosen bootargs:    $(fdtget -t s "$DTB" /chosen bootargs)"
echo "aliases mmc0/mmc1:  $(fdtget -t s "$DTB" /aliases mmc0) | $(fdtget -t s "$DTB" /aliases mmc1)"
echo "gmac0: $(fdtget -t s "$DTB" /ethernet@fe2a0000 phy-mode) tx=$(fdtget -t x "$DTB" /ethernet@fe2a0000 tx_delay) rx=$(fdtget -t x "$DTB" /ethernet@fe2a0000 rx_delay)"
echo "gmac1: $(fdtget -t s "$DTB" /ethernet@fe010000 phy-mode) tx=$(fdtget -t x "$DTB" /ethernet@fe010000 tx_delay) rx=$(fdtget -t x "$DTB" /ethernet@fe010000 rx_delay)"
echo "pcie30phy: $(fdtget -t s "$DTB" /phy@fe8c0000 status)"
echo "pcie3x2:   $(fdtget -t s "$DTB" /pcie@fe280000 status) reset=$(fdtget -t x "$DTB" /pcie@fe280000 reset-gpios) supply=$(fdtget -t x "$DTB" /pcie@fe280000 vpcie3v3-supply)"

echo
echo "=== 2. Repack resource-618.img WITHOUT old 6.1 rk-kernel.dtb ==="
rm -rf /tmp/resc618 /tmp/resc618-chk
mkdir -p /tmp/resc618 /tmp/resc618-chk
"$RTOOL" --unpack --image="$RES_ORIG" /tmp/resc618 >/dev/null
rm -f /tmp/resc618/rk-kernel.dtb
(cd /tmp/resc618 && "$RTOOL" --pack --root=. --image="$RES" logo.bmp logo_kernel.bmp) >/dev/null
"$RTOOL" --unpack --image="$RES" /tmp/resc618-chk >/dev/null
[ ! -e /tmp/resc618-chk/rk-kernel.dtb ] || { echo "ERROR: rk-kernel.dtb still present!"; exit 1; }
ls -lh "$RES"

echo
echo "=== 3. Compress vmlinuz -> Image-6.18.18-trim.gz ==="
gzip -9 -c "$VMLINUZ" > "$BLD/Image-6.18.18-trim.gz"
ls -lh "$VMLINUZ" "$BLD/Image-6.18.18-trim.gz"

echo
echo "=== 4. Build external FIT boot-618-gz.img ==="
cat > "$BLD/boot-618-gz.its" <<EOF
/dts-v1/;
/ {
    description = "FnNAS 6.18.18-trim boot FIT (gzip kernel) for ATK-DLRK3568";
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
            data = /incbin/("$BLD/Image-6.18.18-trim.gz");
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

"$MKIMAGE" -f "$BLD/boot-618-gz.its" -E -p 0x800 "$BLD/boot-618-gz.img"
cp -f "$BLD/boot-618-gz.img" "$OUT_DIR/boot-618-gz.img"

echo
echo "=== 5. Verify FIT image size & structure ==="
BOOT_SLOT=40579584
SZ=$(stat -c%s "$BLD/boot-618-gz.img")
echo "boot-618-gz.img size = $SZ bytes (slot limit = $BOOT_SLOT)"
[ "$SZ" -le "$BOOT_SLOT" ] || { echo "ERROR: boot-618-gz.img exceeds slot!"; exit 1; }
"$DUMPIMAGE" -l "$BLD/boot-618-gz.img"
