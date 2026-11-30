#!/usr/bin/env python3
"""
Generate a mainline 6.18.18-trim compatible DTB for Alientek ATK-DLRK3568
starting from the official 6.18 rk3568-evb1-v10.dtb (same base schematic).
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

SRC_DTB = Path("/root/atk-work/dtb618/rk3568-evb1-v10.dtb")
MEDIA_DTB = SRC_DTB.with_name("rk3568-fastrhino-r66s.dtb")
OUT_DTS = Path("/root/atk-work/dtb618/rk3568-alientek-dlrk3568.dts")
OUT_DTB = Path("/root/atk-work/dtb618/rk3568-alientek-dlrk3568.dtb")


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


def index_nodes(lines):
    """Index the node spans and direct phandle properties of dtc output."""
    nodes = {}
    handles = {}
    stack = []
    for i, line in enumerate(lines):
        if match := re.fullmatch(r"\t*([\w,.+@/-]+) \{", line):
            stack.append((match[1], i))
        elif re.fullmatch(r"\t*};", line):
            name, start = stack.pop()
            path = "/" + "/".join([*(part for part, _ in stack[1:]), name]) if stack else "/"
            nodes[path] = (start, i)
        elif match := re.fullmatch(r"\t*phandle = <(0x[0-9a-f]+)>;", line):
            path = "/" + "/".join(name for name, _ in stack[1:])
            handles[path] = int(match[1], 16)
    return nodes, handles


def add_trim_acceleration(dts: str, donor: str) -> str:
    """Use the matching fnOS RK3568 accelerator bindings with ATK providers."""
    board = dts.splitlines()
    source = donor.splitlines()
    nodes, handles = index_nodes(board)
    donor_nodes, donor_handles = index_nodes(source)
    donor_paths = {value: path for path, value in donor_handles.items()}
    next_handle = max(handles.values()) + 1
    replacements = {}
    insertions = {}
    otp = "/efuse@fe38c000/nvmem-layout"

    paths = [
        "/sram@fdcc0000", "/mpp-srv", "/vdpu@fdea0400", "/iommu@fdea0800",
        "/rk_rga@fdeb0000", "/jpegd@fded0000", "/iommu@fded0480",
        "/vepu@fdee0000", "/iommu@fdee0800", "/iep@fdef0000", "/iommu@fdef0800",
        "/rkvenc@fdf40000", "/iommu@fdf40f00", "/rkvdec@fdf80200", "/iommu@fdf80800",
        "/npu@fde40000", "/npu-opp-table", "/bus-npu", "/bus-npu-opp-table",
        "/iommu@fde4b000", "/power-management@fdd90000/power-controller/power-domain@6",
        "/gpu@fde60000/power-model",
        *(f"{otp}/{cell}" for cell in (
            "mbist-vmin@9", "core-pvtm@2a", "specification-serial-number@7",
            "remark-spec-serial-number@56", "npu-opp-info@42",
        )),
    ]

    def board_handle(path):
        nonlocal next_handle
        if path not in handles:
            handles[path] = next_handle
            next_handle += 1
            in_import = any(path == node or path.startswith(node + "/") for node in paths)
            if not in_import:
                start, _ = nodes[path]
                indent = "\t" * (path.count("/") + 1)
                props = [f"{indent}phandle = <{handles[path]:#x}>;"]
                if path.endswith("/DCDC_REG4"):
                    # Match the ATK SDK's vdd_npu startup configuration.
                    props.extend(f"{indent}{prop};" for prop in (
                        "regulator-always-on", "regulator-boot-on",
                        "regulator-init-microvolt = <0xdbba0>",
                    ))
                insertions.setdefault(start + 1, []).extend(props)
        return handles[path]

    # Provider specifiers use one argument for clocks, resets and power domains.
    # The selected IOMMUs use zero arguments. Other selected references are bare phandles.
    strides = {"clocks": 2, "assigned-clocks": 2, "resets": 2, "power-domains": 2,
               "iommus": 1, "nvmem-cells": 1, "operating-points-v2": 1,
               "pm_qos": 1, "rockchip,srv": 1, "rockchip,sram": 1}

    def remap(line):
        match = re.fullmatch(r"(\t+)([\w,#-]+) = <([0-9a-fx ]+)>;", line)
        if not match:
            return line
        indent, prop, raw = match.groups()
        cells = raw.split()
        stride = strides.get(prop, 1 if prop == "phandle" or prop.endswith("-supply") else None)
        if stride is None:
            return line
        if len(cells) % stride:
            raise ValueError(f"Invalid {prop} specifier: {raw}")
        for i in range(0, len(cells), stride):
            cells[i] = f"{board_handle(donor_paths[int(cells[i], 0)]):#x}"
        return f"{indent}{prop} = <{' '.join(cells)}>;"

    for path in paths:
        start, end = donor_nodes[path]
        block = [remap(line) for line in source[start:end + 1]]
        if path in nodes:
            start, end = nodes[path]
            replacements[start] = (end + 1, block)
        else:
            parent = path.rsplit("/", 1)[0] or "/"
            insertions.setdefault(nodes[parent][1], []).extend(["", *block])

    # Bring over fnOS GPU devfreq tuning thresholds alongside /gpu@fde60000/power-model.
    if "/gpu@fde60000" in nodes and "/gpu@fde60000" in donor_nodes:
        gpu_start, gpu_end = nodes["/gpu@fde60000"]
        gpu_body = "\n".join(board[gpu_start:gpu_end + 1])
        d_start, d_end = donor_nodes["/gpu@fde60000"]
        gpu_props = []
        for line in source[d_start + 1:d_end]:
            if re.fullmatch(r"\t\t(?:upthreshold|downdifferential) = <[^>]+>;", line):
                prop_name = line.strip().split(" ", 1)[0]
                if f"{prop_name} =" not in gpu_body:
                    gpu_props.append(line)
        if gpu_props:
            insertions.setdefault(gpu_end, [])
            insertions[gpu_end] = gpu_props + insertions[gpu_end]

    # These mainline nodes cover the same hardware registers as the fnOS drivers.
    for path in ("/video-codec@fdea0400", "/video-codec@fdee0000", "/rga@fdeb0000"):
        if path in handles:
            raise ValueError(f"Cannot replace a board node with a phandle: {path}")
        start, end = nodes[path]
        replacements[start] = (end + 1, [])

    for start in sorted(replacements.keys() | insertions.keys(), reverse=True):
        end, block = replacements.get(start, (start, []))
        board[start:end] = insertions.get(start, []) + block
    return "\n".join(board) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-dtb", type=Path, default=SRC_DTB)
    parser.add_argument("--media-dtb", type=Path, default=MEDIA_DTB)
    parser.add_argument("--output-dir", type=Path, default=OUT_DTB.parent)
    args = parser.parse_args()
    args.output_dir.mkdir(parents=True, exist_ok=True)
    out_dts = args.output_dir / OUT_DTS.name
    out_dtb = args.output_dir / OUT_DTB.name
    dts = subprocess.check_output(
        ["dtc", "-I", "dtb", "-O", "dts", str(args.base_dtb)], stderr=subprocess.DEVNULL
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

    donor = subprocess.check_output(
        ["dtc", "-I", "dtb", "-O", "dts", str(args.media_dtb)], stderr=subprocess.DEVNULL
    ).decode("utf-8")
    dts = add_trim_acceleration(dts, donor)
    out_dts.write_text(dts, encoding="utf-8")
    print(f"Wrote {out_dts} ({out_dts.stat().st_size} bytes)")

    # Compile with dtc
    cmd = ["dtc", "-I", "dts", "-O", "dtb", "-o", str(out_dtb), str(out_dts)]
    p = subprocess.run(cmd, capture_output=True, text=True)
    if p.stderr:
        print("dtc stderr:", p.stderr[:1000])
    if p.returncode != 0:
        sys.exit(p.returncode)
    print(f"Compiled {out_dtb} ({out_dtb.stat().st_size} bytes)")

    # Round-trip verify
    check = subprocess.check_output(
        ["dtc", "-I", "dtb", "-O", "dts", str(out_dtb)], stderr=subprocess.DEVNULL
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
    for node in ("mpp-srv", "rk_rga@fdeb0000", "rkvdec@fdf80200", "rkvenc@fdf40000", "npu@fde40000", "bus-npu"):
        status = subprocess.check_output(["fdtget", str(out_dtb), f"/{node}", "status"], text=True)
        assert status.strip() == "okay", f"Accelerator disabled: {node}"
    assert subprocess.check_output(
        ["fdtget", "-t", "s", str(out_dtb), "/gpu@fde60000/power-model", "compatible"], text=True
    ).strip() == "simple-power-model"
    assert subprocess.check_output(
        ["fdtget", "-t", "u", str(out_dtb), "/gpu@fde60000", "upthreshold"], text=True
    ).strip() == "40"
    assert subprocess.check_output(
        ["fdtget", "-t", "u", str(out_dtb), "/gpu@fde60000", "downdifferential"], text=True
    ).strip() == "10"
    assert subprocess.check_output(
        ["fdtget", "-t", "u", str(out_dtb), "/power-management@fdd90000/power-controller/power-domain@6", "reg"],
        text=True,
    ).strip() == "6"
    for removed in ("video-codec@fdea0400", "video-codec@fdee0000", "rga@fdeb0000"):
        assert f"\t{removed} {{" not in check, f"Conflicting mainline node still present: {removed}"
    print("ATK board and acceleration DTB checks passed")


if __name__ == "__main__":
    main()
