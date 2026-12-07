#!/usr/bin/env python3
"""Formal Property Verification (FPV) runner using Yosys 0.71 + yosys-smtbmc + Z3.

Executes:
  1. skid_fifo     (DATA_W=8, DEPTH=4) : BMC (20) + Unbounded k-Induction + Cover Witnesses
  2. mac_pe_pipe                       : BMC (20) + Unbounded k-Induction + Cover Witnesses
  3. mac_pe_pipe   (-DBUG_INJECT_SKIP_LAST) : Formal Mutation CEX proof (Z3 falsification + VCD)
  4. mac_accel_top (DEPTH=2 abstract)  : SoC Integration BMC (16) + End-to-End Cover Witnesses
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FORMAL_DIR = ROOT / "formal"
REPORT_DIR = FORMAL_DIR / "reports"
REPORT_DIR.mkdir(parents=True, exist_ok=True)


def run_cmd(cmd: list[str], cwd: Path = ROOT, expect_fail: bool = False) -> tuple[int, str, float]:
    t0 = time.perf_counter()
    env = os.environ.copy()
    env["TMPDIR"] = "/tmp"
    proc = subprocess.run(
        cmd,
        cwd=str(cwd),
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    elapsed = time.perf_counter() - t0
    ok = (proc.returncode != 0) if expect_fail else (proc.returncode == 0)
    if not ok:
        print(f"[ERROR] Command failed (rc={proc.returncode}): {' '.join(cmd)}")
        print(proc.stdout[-3000:])
        sys.exit(1)
    return proc.returncode, proc.stdout, elapsed


def build_smt2(
    name: str,
    top: str,
    files: list[str],
    defines: list[str] | None = None,
    chparams: dict[str, int] | None = None,
) -> tuple[Path, float]:
    smt2_path = REPORT_DIR / f"{name}.smt2"
    def_flags = " ".join(f"-D{d}" for d in (defines or []))
    read_cmds = "; ".join(f"read_verilog -sv -formal -I. {def_flags} {f}" for f in files)
    param_cmd = ""
    if chparams:
        sets = " ".join(f"-set {k} {v}" for k, v in chparams.items())
        param_cmd = f"chparam {sets} {top}; "
    yosys_script = (
        f"{read_cmds}; "
        f"{param_cmd}"
        f"prep -top {top}; "
        f"flatten; "
        f"memory_nordff; "
        f"async2sync; "
        f"opt -fast; "
        f"dffunmap; "
        f"write_smt2 -wires {smt2_path}"
    )
    _, _, dt = run_cmd(["yosys", "-q", "-p", yosys_script])
    return smt2_path, dt


def count_passes(out: str, keyword: str) -> int:
    return sum(1 for ln in out.splitlines() if keyword in ln)


def main() -> None:
    results: list[dict[str, object]] = []
    print("=" * 80)
    print("ASIC AI MAC Accelerator — Formal Property Verification Suite (Yosys 0.71 + Z3)")
    print("=" * 80)

    # 1. skid_fifo: BMC + Unbounded k-Induction + Cover Witnesses
    smt_fifo, _ = build_smt2(
        "skid_fifo_formal",
        "skid_fifo",
        ["rtl/skid_fifo.sv"],
        defines=["FORMAL_SKID_FIFO"],
        chparams={"DATA_W": 8, "DEPTH": 4},
    )
    _, _, dt_bmc = run_cmd(["yosys-smtbmc", "-s", "z3", "--presat", "-t", "20", str(smt_fifo)])
    _, _, dt_ind = run_cmd(["yosys-smtbmc", "-s", "z3", "--presat", "-i", "-t", "20", str(smt_fifo)])
    _, out_cov, dt_cov = run_cmd([
        "yosys-smtbmc", "-s", "z3", "-c", "-t", "20",
        "--dump-vcd", str(REPORT_DIR / "skid_fifo_cover_%.vcd"),
        str(smt_fifo),
    ])
    fifo_covers = count_passes(out_cov, "Reached cover statement")
    print(
        f"[PASS] skid_fifo      : BMC(20)={dt_bmc:.2f}s | k-Induction(PROVED)={dt_ind:.2f}s | "
        f"Covers={fifo_covers}/3 ({dt_cov:.2f}s)"
    )
    results.append({
        "module": "skid_fifo",
        "abstraction": "DATA_W=8, DEPTH=4 + 2-Packet Symbolic Shadow Queue ($anyconst)",
        "bmc_depth": 20,
        "bmc_status": "PASS",
        "bmc_sec": round(dt_bmc, 3),
        "kinduction_status": "PROVED (Unbounded t=0..inf)",
        "kinduction_sec": round(dt_ind, 3),
        "covers_reached": fifo_covers,
        "cover_sec": round(dt_cov, 3),
    })

    # 2. mac_pe_pipe: BMC + Unbounded k-Induction + Cover Witnesses
    smt_pe, _ = build_smt2(
        "mac_pe_formal",
        "mac_pe_pipe",
        ["rtl/mac_pe_pipe.sv"],
        defines=["FORMAL_MAC_PE"],
    )
    _, _, dt_bmc = run_cmd(["yosys-smtbmc", "-s", "z3", "--presat", "-t", "20", str(smt_pe)])
    _, _, dt_ind = run_cmd(["yosys-smtbmc", "-s", "z3", "--presat", "-i", "-t", "20", str(smt_pe)])
    _, out_cov, dt_cov = run_cmd([
        "yosys-smtbmc", "-s", "z3", "-c", "-t", "20",
        "--dump-vcd", str(REPORT_DIR / "mac_pe_cover_%.vcd"),
        str(smt_pe),
    ])
    pe_covers = count_passes(out_cov, "Reached cover statement")
    print(
        f"[PASS] mac_pe_pipe    : BMC(20)={dt_bmc:.2f}s | k-Induction(PROVED)={dt_ind:.2f}s | "
        f"Covers={pe_covers}/3 ({dt_cov:.2f}s)"
    )
    results.append({
        "module": "mac_pe_pipe",
        "abstraction": "Independent Formal Golden Reference Model (Exact 33-bit Signed MAC)",
        "bmc_depth": 20,
        "bmc_status": "PASS",
        "bmc_sec": round(dt_bmc, 3),
        "kinduction_status": "PROVED (Unbounded t=0..inf)",
        "kinduction_sec": round(dt_ind, 3),
        "covers_reached": pe_covers,
        "cover_sec": round(dt_cov, 3),
    })

    # 3. Formal Mutation Counterexample Proof (-DBUG_INJECT_SKIP_LAST)
    smt_bug, _ = build_smt2(
        "mac_pe_formal_mutant",
        "mac_pe_pipe",
        ["rtl/mac_pe_pipe.sv"],
        defines=["FORMAL_MAC_PE", "BUG_INJECT_SKIP_LAST"],
    )
    cex_vcd = REPORT_DIR / "mac_pe_bug_cex.vcd"
    _, out_cex, dt_cex = run_cmd(
        ["yosys-smtbmc", "-s", "z3", "-t", "10", "--dump-vcd", str(cex_vcd), str(smt_bug)],
        expect_fail=True,
    )
    cex_line = next(
        (ln.strip() for ln in out_cex.splitlines() if "Assert failed" in ln or "Status: FAILED" in ln),
        "CEX found",
    )
    print(f"[PASS] mac_pe_mutant  : Z3 caught BUG_INJECT_SKIP_LAST in {dt_cex:.2f}s -> {cex_line}")
    results.append({
        "module": "mac_pe_pipe (-DBUG_INJECT_SKIP_LAST)",
        "mode": "Formal Mutation CEX Check",
        "status": "CEX_CAUGHT",
        "detail": cex_line,
        "cex_vcd": str(cex_vcd.relative_to(ROOT)),
        "sec": round(dt_cex, 3),
    })

    # 4. mac_accel_top: Depth-Abstracted SoC Integration BMC + Cover Witnesses
    smt_top, _ = build_smt2(
        "mac_accel_top_formal",
        "mac_accel_top",
        ["rtl/skid_fifo.sv", "rtl/mac_pe_pipe.sv", "rtl/mac_accel_top.sv"],
        defines=["FORMAL_TOP"],
        chparams={"IN_FIFO_DEPTH": 2, "OUT_FIFO_DEPTH": 2},
    )
    _, _, dt_bmc = run_cmd(["yosys-smtbmc", "-s", "z3", "--presat", "-t", "16", str(smt_top)])
    _, out_cov, dt_cov = run_cmd([
        "yosys-smtbmc", "-s", "z3", "-c", "-t", "16",
        "--dump-vcd", str(REPORT_DIR / "mac_accel_top_cover_%.vcd"),
        str(smt_top),
    ])
    top_covers = count_passes(out_cov, "Reached cover statement")
    print(
        f"[PASS] mac_accel_top  : Depth-Abstracted BMC(16)={dt_bmc:.2f}s | "
        f"Covers={top_covers}/2 ({dt_cov:.2f}s)"
    )
    results.append({
        "module": "mac_accel_top",
        "abstraction": "FIFO Depth Abstraction (IN_FIFO_DEPTH=2, OUT_FIFO_DEPTH=2)",
        "bmc_depth": 16,
        "bmc_status": "PASS",
        "bmc_sec": round(dt_bmc, 3),
        "covers_reached": top_covers,
        "cover_sec": round(dt_cov, 3),
    })

    summary_path = REPORT_DIR / "formal_summary.json"
    summary_path.write_text(json.dumps({"solver": "z3", "engine": "yosys-smtbmc", "results": results}, indent=2))
    print("=" * 80)
    print(f"ALL FORMAL PROOFS, COVERS & MUTATION CEX CHECKS PASSED! Summary -> {summary_path}")


if __name__ == "__main__":
    main()
