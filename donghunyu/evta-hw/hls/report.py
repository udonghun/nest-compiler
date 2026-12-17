#!/usr/bin/env python3
"""Summarise EVTA csynth results as a markdown table.

usage: report.py <csynth out dir>   (the EVTA_OUT of hls/csynth.tcl)

Reads evta_<top>/soln/syn/report/csynth.xml for fetch, load, compute, store.
"""
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

TOPS = ["fetch", "load", "compute", "store"]
RES = ["BRAM_18K", "URAM", "DSP", "FF", "LUT"]


def text(node, path, default="-"):
    if node is None:
        return default
    e = node.find(path)
    return e.text.strip() if e is not None and e.text else default


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else "out/hls")
    rows, avail, total = [], None, {r: 0 for r in RES}
    for top in TOPS:
        x = out / f"evta_{top}" / "soln" / "syn" / "report" / "csynth.xml"
        if not x.exists():
            rows.append(f"| {top} | (보고서 없음) | | | | | | |")
            continue
        root = ET.parse(x).getroot()
        perf = root.find("PerformanceEstimates")
        target = text(root, "UserAssignments/TargetClockPeriod")
        est = text(perf, "SummaryOfTimingAnalysis/EstimatedClockPeriod")
        area = root.find("AreaEstimates/Resources")
        avail = root.find("AreaEstimates/AvailableResources")
        vals = []
        for r in RES:
            v = text(area, r, "0")
            vals.append(v)
            try:
                total[r] += int(v)
            except ValueError:
                pass
        fmax = f"{1000.0 / float(est):.0f}" if est not in ("-", "") else "-"
        rows.append(f"| {top} | {target} / {est} ns ({fmax} MHz) | " + " | ".join(vals) + " |")

    print("| 모듈 | 목표 / 추정 클록 | " + " | ".join(RES) + " |")
    print("|---|---|" + "---|" * len(RES))
    for r in rows:
        print(r)
    if avail is not None:
        tot = []
        for r in RES:
            a = text(avail, r, "0")
            pct = f" ({100.0 * total[r] / int(a):.1f}%)" if a.isdigit() and int(a) else ""
            tot.append(f"{total[r]}{pct}")
        print("| **코어 1개 합계** | | " + " | ".join(tot) + " |")
        print("| XCZU9EG 전체 | | " + " | ".join(text(avail, r) for r in RES) + " |")


if __name__ == "__main__":
    main()
