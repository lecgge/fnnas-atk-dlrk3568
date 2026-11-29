#!/usr/bin/env python3
"""
Generate a mainline 6.18.18-trim compatible DTB for Alientek ATK-DLRK3568
starting from the official 6.18 rk3568-evb1-v10.dtb (same base schematic).

Env overrides:
  SRC_DTB  (default: /root/atk-work/dtb618/rk3568-evb1-v10.dtb)
  OUT_DTS  (default: /root/atk-work/dtb618/rk3568-alientek-dlrk3568.dts)
  OUT_DTB  (default: /root/atk-work/dtb618/rk3568-alientek-dlrk3568.dtb)
"""
import os
import re
import subprocess
import sys
from pathlib import Path

SRC_DTB = Path(os.environ.get("SRC_DTB", "/root/atk-work/dtb618/rk3568-evb1-v10.dtb"))
OUT_DTS = Path(os.environ.get("OUT_DTS", "/root/atk-work/dtb618/rk3568-alientek-dlrk3568.dts"))
OUT_DTB = Path(os.environ.get("OUT_DTB", "/root/atk-work/dtb618/rk3568-alientek-dlrk3568.dtb"))


def replace_node_body(txt: str, node_header_regex: str, transform_fn):
    lines = txt.splitlines()
    out = []
    i = 0
    matched = 0
    while i < len(lines):
        if re.match(node_header_regex, lines[i]):
            depth = 0
            started = False
            start = i
            while i < len(lines):
                depth += lines[i].count("{") - lines[i].count("}")
                if "{" in lines[i]:
                    started = True
                if started and depth == 0:
                    break
                i += 1
            block = "\n".join(lines[start : i + 1])
            new_block = transform_fn(block)
            out.extend(new_block.splitlines())
            matched += 1
        else:
            out.append(lines[i])
        i += 1
    assert matched == 1, f"Expected 1 match for {node_header_regex}, got {matched}"
    return "\n".join(out) + "\n"


def main():
    assert SRC_DTB.exists(), f"Missing {SRC_DTB}"
    dts = subprocess.check_output(
        ["dtc", "-I", "dtb", "-O", "dts", str(SRC_DTB)], stderr=subprocess.DEVNULL
    ).decode("utf-8")

    # Sanity check: verify phandle assumptions from rk3568-evb1-v10.dtb
    phs = [int(x, 16) for x in re.findall(r"phandle = <(0x[0-9a-f]+)>", dts)]
    assert max(phs) < 0x100, f"Unexpected phandle >= 0x100: {hex(max(phs))}"
    assert "gpio@fdd60000 {" in dts and "gpio@fe750000 {" in dts

    # 1. Model & compatible
    dts = re.sub(
        r'^\tmodel = "[^"]+";',
        '\tmodel = "Alientek ATK-DLRK3568 Board";',
        dts,
        count=1,
        flags=re.M,
    )
    dts = re.sub(
        r'^\tcompatible = "[^"]+";',
        '\tcompatible = "alientek,atk-dlrk3568", "rockchip,rk3568-evb1-v10", "rockchip,rk3568";',
        dts,
        count=1,
        flags=re.M,
    )

    # 2. Aliases: eMMC = mmc0 (mmcblk0), SD/TF = mmc1 (mmcblk1)
    def fix_aliases(block: str) -> str:
        block = block.replace('mmc0 = "/mmc@fe2b0000";', 'mmc0 = "/mmc@fe310000";')
        block = block.replace('mmc1 = "/mmc@fe310000";', 'mmc1 = "/mmc@fe2b0000";')
        return block

    dts = replace_node_body(dts, r"^\taliases\s*\{", fix_aliases)

    # 3. Chosen: mainline UART2 ttyS2 + full 36-char PARTUUID for mmcblk0p6
    def fix_chosen(block: str) -> str:
        return (
            "\tchosen {\n"
            '\t\tstdout-path = "serial2:1500000n8";\n'
            '\t\tbootargs = "earlycon=uart8250,mmio32,0xfe660000 console=ttyS2,1500000n8 '
            'root=PARTUUID=614e0000-0000-4b53-8000-1d28000054a9 rootfstype=ext4 rw rootwait cma=256M";\n'
            "\t};"
        )

    dts = replace_node_body(dts, r"^\tchosen\s*\{", fix_chosen)

    # 4. GMAC0 (fe2a0000): YT8531 phy-mode = rgmii + ATK delays (0x3c/0x2f) + snps,reset-gpio
    #    Move PHY reset GPIO from mdio child to gmac parent so stmmac_mdio_reset()
    #    releases PHY reset BEFORE of_mdiobus_register() scans MDIO address 0.
    def fix_gmac0(block: str) -> str:
        assert 'phy-mode = "rgmii-id";' in block
        assert 'assigned-clock-parents = <0x12 0x183>;' in block
        block = block.replace(
            'assigned-clock-parents = <0x12 0x183>;',
            'assigned-clock-parents = <0x12 0x183 0x12 0xb6>;',
            1,
        )
        block = block.replace(
            'phy-mode = "rgmii-id";',
            'phy-mode = "rgmii";\n'
            '\t\tsnps,reset-gpio = <0x57 0x1b 0x01>;\n'
            '\t\tsnps,reset-active-low;\n'
            '\t\tsnps,reset-delays-us = <0x00 0x4e20 0x186a0>;\n'
            '\t\ttx_delay = <0x3c>;\n'
            '\t\trx_delay = <0x2f>;',
            1,
        )
        block = re.sub(r'\n\t\t\t\treset-assert-us = <[^>]+>;', '', block)
        block = re.sub(r'\n\t\t\t\treset-deassert-us = <[^>]+>;', '', block)
        block = re.sub(r'\n\t\t\t\treset-gpios = <[^>]+>;', '', block)
        return block

    dts = replace_node_body(dts, r"^\tethernet@fe2a0000\s*\{", fix_gmac0)

    # 5. GMAC1 (fe010000): YT8531 phy-mode = rgmii + ATK delays (0x4f/0x26) + snps,reset-gpio
    def fix_gmac1(block: str) -> str:
        assert 'phy-mode = "rgmii-id";' in block
        assert 'assigned-clock-parents = <0x12 0x187>;' in block
        block = block.replace(
            'assigned-clock-parents = <0x12 0x187>;',
            'assigned-clock-parents = <0x12 0x187 0x12 0xc5>;',
            1,
        )
        block = block.replace(
            'phy-mode = "rgmii-id";',
            'phy-mode = "rgmii";\n'
            '\t\tsnps,reset-gpio = <0x57 0x19 0x01>;\n'
            '\t\tsnps,reset-active-low;\n'
            '\t\tsnps,reset-delays-us = <0x00 0x4e20 0x186a0>;\n'
            '\t\ttx_delay = <0x4f>;\n'
            '\t\trx_delay = <0x26>;',
            1,
        )
        block = re.sub(r'\n\t\t\t\treset-assert-us = <[^>]+>;', '', block)
        block = re.sub(r'\n\t\t\t\treset-deassert-us = <[^>]+>;', '', block)
        block = re.sub(r'\n\t\t\t\treset-gpios = <[^>]+>;', '', block)
        return block

    dts = replace_node_body(dts, r"^\tethernet@fe010000\s*\{", fix_gmac1)

    # 6. PCIe30PHY (fe8c0000) & PCIe3x2 (fe280000) for M.2 NVMe
    def enable_pcie30phy(block: str) -> str:
        assert 'status = "disabled";' in block
        return block.replace('status = "disabled";', 'status = "okay";', 1)

    dts = replace_node_body(dts, r"^\tphy@fe8c0000\s*\{", enable_pcie30phy)

    def enable_pcie3x2(block: str) -> str:
        assert 'status = "disabled";' in block
        # gpio2 phandle = 0x57, RK_PD6 = 30 = 0x1e, GPIO_ACTIVE_HIGH = 0x00
        # regulator-vcc3v3-pcie phandle = 0x100
        return block.replace(
            'status = "disabled";',
            'reset-gpios = <0x57 0x1e 0x00>;\n'
            '\t\tvpcie3v3-supply = <0x100>;\n'
            '\t\tstatus = "okay";',
            1,
        )

    dts = replace_node_body(dts, r"^\tpcie@fe280000\s*\{", enable_pcie3x2)

    # 7. SATA2 (fc800000) + combphy2 (fe840000)
    dts = replace_node_body(
        dts,
        r"^\tphy@fe840000\s*\{",
        lambda b: b.replace('status = "disabled";', 'status = "okay";', 1),
    )
    dts = replace_node_body(
        dts,
        r"^\tsata@fc800000\s*\{",
        lambda b: b.replace('status = "disabled";', 'status = "okay";', 1),
    )

    # 8. eMMC sdhci (fe310000): add no-sdio / no-sd
    def fix_sdhci(block: str) -> str:
        return block.replace(
            "non-removable;",
            "no-sdio;\n\t\tno-sd;\n\t\tnon-removable;",
            1,
        )

    dts = replace_node_body(dts, r"^\tmmc@fe310000\s*\{", fix_sdhci)

    # 9. USB host 5V regulator: always-on + boot-on (matching ATK DTS)
    def fix_usb_host_reg(block: str) -> str:
        return block.replace(
            'regulator-name = "vcc5v0_usb_host";',
            'regulator-name = "vcc5v0_usb_host";\n\t\tregulator-always-on;\n\t\tregulator-boot-on;',
            1,
        )

    dts = replace_node_body(dts, r"^\tregulator-vcc5v0-usb-host\s*\{", fix_usb_host_reg)

    # 10. Disable unused MIPI DSI panel (board is HDMI)
    dts = replace_node_body(
        dts,
        r"^\tdsi@fe060000\s*\{",
        lambda b: b.replace('status = "okay";', 'status = "disabled";', 1),
    )

    # 11. RK809 LDO_REG4 (vccio_acodec): 3.0V (0x2dc6c0) matching ATK schematic
    def fix_ldo4(block: str) -> str:
        block = block.replace("regulator-min-microvolt = <0x325aa0>;", "regulator-min-microvolt = <0x2dc6c0>;", 1)
        block = block.replace("regulator-max-microvolt = <0x325aa0>;", "regulator-max-microvolt = <0x2dc6c0>;", 1)
        return block

    dts = replace_node_body(dts, r"^\t\t\t\tLDO_REG4\s*\{", fix_ldo4)

    # 12. PWM2 (fdd70020) for fan (phandle = 0x101)
    def enable_pwm2(block: str) -> str:
        assert 'status = "disabled";' in block
        return block.replace(
            'status = "disabled";',
            'status = "okay";\n\t\tphandle = <0x101>;',
            1,
        )

    dts = replace_node_body(dts, r"^\tpwm@fdd70020\s*\{", enable_pwm2)

    # 13. I2C5 (fe5e0000): enable + PCF8563 RTC at 0x51
    def enable_i2c5(block: str) -> str:
        assert 'status = "disabled";' in block
        return block.replace(
            'status = "disabled";',
            'status = "okay";\n\n'
            '\t\trtc@51 {\n'
            '\t\t\tcompatible = "nxp,pcf8563";\n'
            '\t\t\treg = <0x51>;\n'
            '\t\t\t#clock-cells = <0x00>;\n'
            '\t\t};',
            1,
        )

    dts = replace_node_body(dts, r"^\ti2c@fe5e0000\s*\{", enable_i2c5)

    # 14. Append board-level nodes (regulator-vcc3v3-pcie + pwm-fan) before final "};"
    extra_nodes = """
\tregulator-vcc3v3-pcie {
\t\tcompatible = "regulator-fixed";
\t\tregulator-name = "vcc3v3_pcie";
\t\tregulator-min-microvolt = <0x325aa0>;
\t\tregulator-max-microvolt = <0x325aa0>;
\t\tenable-active-high;
\t\tgpio = <0x26 0x1c 0x00>;
\t\tstartup-delay-us = <0x1388>;
\t\tvin-supply = <0xe4>;
\t\tphandle = <0x100>;
\t};

\tpwm-fan {
\t\tcompatible = "pwm-fan";
\t\t#cooling-cells = <0x02>;
\t\tpwms = <0x101 0x00 0xc350 0x00>;
\t\tcooling-levels = <0x00 0x32 0x64 0x96 0xc8 0xff>;
\t};
};
"""
    assert dts.rstrip().endswith("};")
    dts = dts.rstrip()[:-2] + extra_nodes

    OUT_DTS.write_text(dts, encoding="utf-8")
    print(f"Wrote {OUT_DTS} ({OUT_DTS.stat().st_size} bytes)")

    cmd = ["dtc", "-I", "dts", "-O", "dtb", "-o", str(OUT_DTB), str(OUT_DTS)]
    p = subprocess.run(cmd, capture_output=True, text=True)
    if p.stderr:
        print("dtc stderr:", p.stderr[:1000])
    if p.returncode != 0:
        sys.exit(p.returncode)
    print(f"Compiled {OUT_DTB} ({OUT_DTB.stat().st_size} bytes)")

    check = subprocess.check_output(
        ["dtc", "-I", "dtb", "-O", "dts", str(OUT_DTB)], stderr=subprocess.DEVNULL
    ).decode("utf-8")
    for needle in [
        'model = "Alientek ATK-DLRK3568 Board";',
        'mmc0 = "/mmc@fe310000";',
        'console=ttyS2,1500000n8',
        'root=PARTUUID=614e0000-0000-4b53-8000-1d28000054a9',
        'tx_delay = <0x3c>;',
        'rx_delay = <0x2f>;',
        'tx_delay = <0x4f>;',
        'rx_delay = <0x26>;',
        'snps,reset-gpio = <0x57 0x1b 0x01>;',
        'snps,reset-gpio = <0x57 0x19 0x01>;',
        'assigned-clock-parents = <0x12 0x183 0x12 0xb6>;',
        'assigned-clock-parents = <0x12 0x187 0x12 0xc5>;',
        'reset-gpios = <0x57 0x1e 0x00>;',
        'vpcie3v3-supply = <0x100>;',
        'regulator-name = "vcc3v3_pcie";',
        'compatible = "nxp,pcf8563";',
        'compatible = "pwm-fan";',
    ]:
        assert needle in check, f"Verification failed: missing {needle!r}"
    print("ALL 17 DTB ROUND-TRIP ASSERTIONS PASSED!")


if __name__ == "__main__":
    main()
