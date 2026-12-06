#!/usr/bin/env python3
"""
Automated ASIC Physical Design PPA (Power, Performance, Area) Sweep & VCD Toggle-Power Analyzer.
Runs Yosys TCL synthesis across multiple FIFO depths and optimization recipes (area / balanced / speed),
executes standalone TCL SDC & PPA sign-off checks, and parses the Verilator VCD waveform to quantify
dynamic switching activity and zero-operand skipping energy savings.
"""

import json
import os
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
EDA_OUT = ROOT / "build" / "eda"
REPORTS = ROOT / "reports"
SDC_FILE = ROOT / "eda" / "constraints" / "mac_accel_top.sdc"
SYNTH_TCL = ROOT / "eda" / "tcl" / "synth_ppa.tcl"
CHECK_TCL = ROOT / "eda" / "tcl" / "ppa_check.tcl"


def run(cmd, env=None, check=True):
    full_env = os.environ.copy()
    full_env["TMPDIR"] = "/tmp"
    if env:
        full_env.update(env)
    proc = subprocess.run(cmd, cwd=ROOT, env=full_env, text=True, capture_output=True)
    if check and proc.returncode != 0:
        print(proc.stdout)
        print(proc.stderr)
        raise RuntimeError(f"Command failed (rc={proc.returncode}): {' '.join(cmd)}")
    return proc


def parse_stat(path: Path):
    txt = path.read_text()
    m_area = re.search(r"Chip area for (?:top )?module[^\n]*:\s*([0-9.]+)", txt)
    m_cells = re.search(r"\n\s*([0-9]+)\s+[0-9.]+\s+cells\b", txt)
    m_dffs = re.search(r"\n\s*([0-9]+)\s+[0-9.]+\s+DFF_X1\b", txt)
    m_seq_pct = re.search(r"sequential elements:\s*[0-9.]+\s*\(([0-9.]+)%\)", txt)
    cells_by_type = {}
    for cell_name in (
        "INV_X1", "BUF_X1", "NAND2_X1", "NOR2_X1", "AND2_X1", "OR2_X1",
        "XOR2_X1", "XNOR2_X1", "AOI21_X1", "OAI21_X1", "MUX2_X1", "DFF_X1"
    ):
        m = re.search(rf"\n\s*([0-9]+)\s+[0-9.]+\s+{cell_name}\b", txt)
        if m:
            cells_by_type[cell_name] = int(m.group(1))
    return {
        "area_um2": float(m_area.group(1)) if m_area else 0.0,
        "total_cells": int(m_cells.group(1)) if m_cells else 0,
        "dff_cells": int(m_dffs.group(1)) if m_dffs else 0,
        "seq_area_pct": float(m_seq_pct.group(1)) if m_seq_pct else 0.0,
        "cells_by_type": cells_by_type,
    }


def parse_ltp(path: Path):
    txt = path.read_text()
    m = re.search(r"length=([0-9]+)", txt)
    return int(m.group(1)) if m else 0


def analyze_vcd_switching(vcd_path: Path):
    """Computes real signal toggle counts from the Verilator VCD waveform."""
    if not vcd_path.exists():
        return {"vcd_found": False}

    toggles = 0
    timestamps = 0
    in_dump = False
    with vcd_path.open("r", errors="ignore") as fh:
        for line in fh:
            s = line.strip()
            if not s:
                continue
            if s.startswith("#"):
                timestamps += 1
                in_dump = True
            elif in_dump and not s.startswith("$"):
                if s[0] in ("0", "1", "b", "B"):
                    toggles += 1

    # Estimate dynamic power reduction from zero-operand skipping using regression telemetry
    reg_path = REPORTS / "regression_summary.json"
    zero_skip_pct = 0.0
    if reg_path.exists():
        reg = json.loads(reg_path.read_text())
        cpp = reg.get("cpp_cosim", {})
        beats = cpp.get("beats", 0)
        zskip = cpp.get("zero_skip_cycles", 0)
        if beats > 0:
            zero_skip_pct = round(100.0 * zskip / beats, 2)

    return {
        "vcd_found": True,
        "vcd_file": str(vcd_path.relative_to(ROOT)),
        "vcd_timestamps": timestamps,
        "total_signal_toggles": toggles,
        "avg_toggles_per_step": round(toggles / max(timestamps, 1), 2),
        "zero_skip_multiplier_activity_reduction_pct": zero_skip_pct,
    }


def main():
    EDA_OUT.mkdir(parents=True, exist_ok=True)
    REPORTS.mkdir(parents=True, exist_ok=True)

    # Sweep matrix: (recipe, fifo_depth, target_delay_ps)
    configs = [
        ("area",     4, 4000),
        ("balanced", 4, 1500),
        ("speed",    4, 700),
        ("area",     8, 4000),
        ("balanced", 8, 1500),
        ("speed",    8, 700),
        ("balanced", 16, 1500),
    ]

    results = []
    for recipe, depth, target_ps in configs:
        print(f"\n>>> Synthesizing recipe={recipe} FIFO_DEPTH={depth} target={target_ps}ps")
        synth_proc = run(
            ["yosys", "-c", str(SYNTH_TCL)],
            env={
                "PPA_RECIPE": recipe,
                "FIFO_DEPTH": str(depth),
                "TARGET_DELAY_PS": str(target_ps),
                "EDA_OUT_DIR": str(EDA_OUT),
            },
        )

        # Parse actual ABC NLDM static timing delay (ps) and mapped logic levels from `stime`/`print_stats`
        m_abc_delay = re.findall(r"Delay\s*=\s*([0-9.]+)\s*ps", synth_proc.stdout)
        abc_delay_ps = float(m_abc_delay[-1]) if m_abc_delay else 0.0
        m_abc_lev = re.findall(r"\blev\s*=\s*([0-9]+)", synth_proc.stdout)
        levels = int(m_abc_lev[-1]) if m_abc_lev else 0

        stat_path = EDA_OUT / f"stat_{recipe}_d{depth}.txt"
        stats = parse_stat(stat_path)

        total_path_ps = round(70.0 + abc_delay_ps + 35.0, 1)
        est_fmax_mhz = round(1_000_000.0 / (total_path_ps + 120.0), 1)
        est_slack_ps = round(1880.0 - total_path_ps, 1)

        # Run standalone TCL SDC + PPA sign-off checker
        tcl_proc = run(
            ["tclsh", str(CHECK_TCL), str(SDC_FILE), str(stat_path), f"{abc_delay_ps:.2f}", str(levels), "25000", "45"],
            check=False,
        )
        print(tcl_proc.stdout.rstrip())

        results.append({
            "recipe": recipe,
            "fifo_depth": depth,
            "target_delay_ps": target_ps,
            "total_cells": stats["total_cells"],
            "dff_cells": stats["dff_cells"],
            "seq_area_pct": stats["seq_area_pct"],
            "area_um2": round(stats["area_um2"], 2),
            "mapped_logic_levels": levels,
            "abc_sta_comb_delay_ps": round(abc_delay_ps, 1),
            "reg_to_reg_path_ps": total_path_ps,
            "est_fmax_mhz": est_fmax_mhz,
            "est_slack_ps_at_500mhz": est_slack_ps,
            "tcl_signoff_pass": tcl_proc.returncode == 0,
        })

    vcd_stats = analyze_vcd_switching(REPORTS / "mac_accel_wave.vcd")

    report = {
        "liberty_library": "cmos_green_28nm (eda/lib/cmos_stdcells.lib)",
        "sdc_target_mhz": 500.0,
        "ppa_sweep": results,
        "vcd_power_activity": vcd_stats,
    }

    out_path = REPORTS / "ppa_sweep_report.json"
    out_path.write_text(json.dumps(report, indent=2) + "\n")
    print(f"\nWrote PPA sweep report -> {out_path}")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
