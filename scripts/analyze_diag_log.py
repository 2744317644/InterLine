#!/usr/bin/env python3
"""
InterLine 开发者离线日志检测脚本（仅开发者自用）：
解析用户从「设置 → 关于行间 → 导出诊断日志」导出的 .log 文件，
汇总翻页动画缺失、画布底色错配、章尾空页与卷页引擎停滞等异常上下文。

用法:
    python3 scripts/analyze_diag_log.py path/to/InterLine-diag-xxxx.log
"""

import re
import sys
from collections import Counter
from pathlib import Path

RULES = [
    ("ANIMATION_DROPPED", re.compile(r"curl no-snapshot direct|curlBurst:|burst:|comicTurn: fallback-no-anim|animated=false(?!.*(style=none|expectedNoAnim=true))")),
    ("FRAME_DROPPED", re.compile(r"curlStats:.*(?:dropped=(?:[3-9]|\d{2,})|maxMs=(?:[3-9]\d|\d{3,}))")),
    ("CANVAS_MISMATCH", re.compile(r"canvasMismatch=true|ANOMALY:canvas")),
    ("BLANK_PAGE_OR_FRAME", re.compile(r"blank image rejected|trailingGuard: trimmed=|ANOMALY:blank")),
    ("CURL_ENGINE_STALL", re.compile(r"animateTurn: refused|animateTurn: watchdog fired|refresh: heal gave up|shader compile FAILED")),
]


def analyze(path: Path) -> int:
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    headers = [l for l in lines if l.startswith("#")]
    events = [l for l in lines if l and not l.startswith("#")]

    print(f"=== InterLine Diagnostic Analyzer: {path.name} ===")
    for h in headers[:12]:
        print(h)
    print(f"\nEvents: {len(events)}")

    counts = Counter()
    samples = {}
    for idx, line in enumerate(events):
        for code, pattern in RULES:
            if pattern.search(line):
                counts[code] += 1
                samples.setdefault(code, []).append((idx, line))

    if not counts:
        print("\n[OK] No anomalies detected.")
        return 0

    print("\n=== Detected Anomalies ===")
    for code, _ in RULES:
        if not counts[code]:
            continue
        print(f"\n[{code}] count={counts[code]}")
        for idx, line in samples[code][:5]:
            start = max(0, idx - 2)
            end = min(len(events), idx + 3)
            print(f"  -- context around event #{idx} --")
            for j in range(start, end):
                mark = ">>>" if j == idx else "   "
                print(f"  {mark} {events[j]}")
    return 1


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print("Usage: python3 scripts/analyze_diag_log.py <log-file>", file=sys.stderr)
        sys.exit(2)
    sys.exit(analyze(Path(sys.argv[1])))
