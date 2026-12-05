#!/usr/bin/env python3
"""
Automated ASIC Design Verification Regression & Coverage Runner.
Executes:
  1. Verilator strict RTL lint (-Wall)
  2. Multi-seed SystemVerilog UVM-style DV regression (functional coverage + SVA + scoreboard)
  3. C++17 Verilator cycle-accurate co-simulation (1,500 vectors / ~35,000+ cycles) with code coverage
  4. Negative / Mutation Bug-Injection test (-DBUG_INJECT_SKIP_LAST) proving scoreboard fault detection
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
REPORTS = ROOT / "reports"
RTL_FILES = [
    "rtl/skid_fifo.sv",
    "rtl/mac_pe_pipe.sv",
    "rtl/mac_accel_top.sv",
]


def run(cmd, check=True):
    print(f"\n$ {' '.join(cmd)}")
    proc = subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True)
    if proc.stdout:
        print(proc.stdout.rstrip())
    if proc.stderr:
        print(proc.stderr.rstrip())
    if check and proc.returncode != 0:
        raise RuntimeError(f"Command failed (rc={proc.returncode}): {' '.join(cmd)}")
    return proc


def main():
    BUILD.mkdir(exist_ok=True)
    REPORTS.mkdir(exist_ok=True)

    summary = {
        "lint_clean": False,
        "sv_seeds": [],
        "cpp_cosim": {},
        "code_coverage": {},
        "bug_injection_caught": False,
    }

    # 1. Strict RTL Lint (-Wall)
    run(["verilator", "--lint-only", "-Wall", *RTL_FILES, "--top-module", "mac_accel_top"])
    summary["lint_clean"] = True

    # 2. Build & Run SystemVerilog UVM-style DV across 5 seeds
    sv_dir = BUILD / "sv_obj"
    run([
        "verilator", "--binary", "--timing", "-Wno-WIDTHTRUNC", "-Wno-WIDTHEXPAND",
        "--trace", "--Mdir", str(sv_dir),
        *RTL_FILES, "rtl/mac_accel_sva.sv", "dv/sv/mac_dv_pkg.sv", "dv/sv/tb_top.sv",
        "--top-module", "tb_top",
    ])

    seeds = [101, 2026, 4096, 8888, 99991]
    for idx, seed in enumerate(seeds):
        args = [str(sv_dir / "Vtb_top"), f"+SEED={seed}"]
        if idx == 0:
            args.append("+TRACE")
        proc = run(args)
        m_cov = re.search(r"TOTAL FUNCTIONAL COVERAGE:\s+([\d.]+)%", proc.stdout)
        m_sum = re.search(
            r"beats=(\d+)\s+vectors_checked=(\d+)\s+sb_mismatches=(\d+)\s+sva_checks=(\d+)\s+sva_errors=(\d+)",
            proc.stdout,
        )
        summary["sv_seeds"].append({
            "seed": seed,
            "functional_coverage_pct": float(m_cov.group(1)) if m_cov else 0.0,
            "beats": int(m_sum.group(1)) if m_sum else 0,
            "vectors_checked": int(m_sum.group(2)) if m_sum else 0,
            "sb_mismatches": int(m_sum.group(3)) if m_sum else -1,
            "sva_checks": int(m_sum.group(4)) if m_sum else 0,
            "sva_errors": int(m_sum.group(5)) if m_sum else -1,
            "passed": "[DV_RESULT] PASS" in proc.stdout,
        })

    # 3. Build & Run C++17 Verilator Co-Simulation with Code Coverage
    cpp_dir = BUILD / "cpp_obj"
    run([
        "verilator", "--cc", "--exe", "--build", "--coverage", "--trace",
        "-j", "0", "--Mdir", str(cpp_dir),
        *RTL_FILES, "dv/cpp/sim_main.cpp", "--top-module", "mac_accel_top",
    ])
    cov_dat = REPORTS / "verilator_coverage.dat"
    cpp_proc = run([
        str(cpp_dir / "Vmac_accel_top"),
        "--seed", "20261205",
        "--vectors", "1500",
        "--cov", str(cov_dat),
    ])
    m_cpp = re.search(
        r"cycles=(\d+)\s+beats=(\d+)\s+vectors_checked=(\d+)\s+mismatches=(\d+)\s+active=(\d+)\s+stall=(\d+)\s+zero_skip=(\d+)\s+idle=(\d+)",
        cpp_proc.stdout,
    )
    if m_cpp:
        summary["cpp_cosim"] = {
            "cycles": int(m_cpp.group(1)),
            "beats": int(m_cpp.group(2)),
            "vectors_checked": int(m_cpp.group(3)),
            "mismatches": int(m_cpp.group(4)),
            "active_cycles": int(m_cpp.group(5)),
            "stall_cycles": int(m_cpp.group(6)),
            "zero_skip_cycles": int(m_cpp.group(7)),
            "idle_cycles": int(m_cpp.group(8)),
            "passed": "[CPP_DV_RESULT] PASS" in cpp_proc.stdout,
        }

    # Generate Verilator Code Coverage Annotation Report
    cov_annot_dir = REPORTS / "coverage_annotated"
    cov_proc = run([
        "verilator_coverage", "--annotate", str(cov_annot_dir), str(cov_dat)
    ])
    cov_metrics = {}
    for metric in ("line", "toggle", "branch", "expr"):
        m = re.search(rf"{metric}\s*:\s*([\d.]+)%\s*\(\s*(\d+)/\s*(\d+)\)", cov_proc.stdout)
        if m:
            cov_metrics[metric] = {
                "pct": float(m.group(1)),
                "hit": int(m.group(2)),
                "total": int(m.group(3)),
            }
    summary["code_coverage"] = cov_metrics

    # 4. Negative / Mutation Bug-Injection Test (proves scoreboard catches RTL defects)
    mut_dir = BUILD / "mut_obj"
    run([
        "verilator", "--binary", "--timing", "-Wno-WIDTHTRUNC", "-Wno-WIDTHEXPAND",
        "-DBUG_INJECT_SKIP_LAST", "--Mdir", str(mut_dir),
        *RTL_FILES, "rtl/mac_accel_sva.sv", "dv/sv/mac_dv_pkg.sv", "dv/sv/tb_top.sv",
        "--top-module", "tb_top",
    ])
    mut_proc = run([str(mut_dir / "Vtb_top"), "+SEED=101"], check=False)
    caught = (mut_proc.returncode != 0) and ("[SB_FAIL]" in mut_proc.stdout or "[SB_FAIL]" in mut_proc.stderr)
    summary["bug_injection_caught"] = caught
    if not caught:
        raise RuntimeError("Mutation test FAILED: scoreboard did not catch injected RTL bug!")

    out_json = REPORTS / "regression_summary.json"
    out_json.write_text(json.dumps(summary, indent=2) + "\n")
    print(f"\nWrote regression summary -> {out_json}")
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
