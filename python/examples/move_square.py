#!/usr/bin/env python3
"""Square move via StageController (Motor_CTRL_v5 T/PID).

  python examples/move_square.py --dry-run
  python examples/move_square.py --port COM4 --side-um 10000
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from microscope_stage import CalMap, StageController


def default_cal() -> Path:
    return ROOT.parent / "Motor_CTRL_v5.0" / "cal.json"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--port", default="COM4")
    ap.add_argument("--cal", type=Path, default=default_cal())
    ap.add_argument("--side-um", type=float, default=10000.0)
    ap.add_argument("--p1-x", type=float, default=21000.0)
    ap.add_argument("--p1-y", type=float, default=28000.0)
    ap.add_argument("--tol-um", type=float, default=100.0)
    ap.add_argument(
        "--dry-run",
        action="store_true",
        help="Only print Sensor targets from cal.json (no serial)",
    )
    args = ap.parse_args()

    if not args.cal.is_file():
        print(f"cal not found: {args.cal}", file=sys.stderr)
        return 2

    cal = CalMap.from_path(args.cal)
    side = args.side_um
    corners = [
        ("P1", args.p1_x, args.p1_y),
        ("+Y", args.p1_x, args.p1_y + side),
        ("+X", args.p1_x + side, args.p1_y + side),
        ("-Y", args.p1_x + side, args.p1_y),
        ("-X", args.p1_x, args.p1_y),
    ]

    print(f"cal={args.cal} ready={cal.ready} tol={args.tol_um}")
    for name, x, y in corners:
        s1, s2 = cal.sensor_from_um(x, y)
        print(f"  {name:3}  um=({x:.0f},{y:.0f})  S=({s1},{s2})")

    if args.dry_run:
        print("dry-run OK")
        return 0

    stage = StageController(cal, port=args.port, tol_um=args.tol_um)
    stage.connect()
    try:
        for name, x, y in corners:
            r = stage.move_abs_um(x, y)
            print(
                f"{name}: ok={r.ok} err=({r.err_um[0]:+.1f},{r.err_um[1]:+.1f}) "
                f"{r.reason} {r.elapsed_s:.2f}s"
            )
            if not r.ok:
                return 1
    finally:
        stage.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
