"""Lab 206 / Motor_CTRL_v5 UART framing (commands + telemetry parse)."""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Optional

_TELE_RE = re.compile(
    r"^[+-]\d{3},[+-]\d{3},\d+,\d+,\d+,\d+,"
)


@dataclass(frozen=True)
class Telemetry:
    pot_a: int
    pot_b: int
    tgt_x: int
    tgt_y: int
    s1: int
    s2: int
    state: str
    settled: bool
    line: str


def format_B() -> str:
    return "B"


def format_M() -> str:
    return "M"


def format_reset() -> str:
    return "reset"


def format_A(px: int, py: int) -> str:
    return f"A,{int(px)},{int(py)}"


def format_T(cx: int, cy: int, px: int, py: int) -> str:
    """AUTO PID: Sensor targets + per-axis power ceiling %."""
    return f"T,{int(cx)},{int(cy)},{int(px)},{int(py)}"


def format_I(inv_x: bool, inv_y: bool) -> str:
    return f"I,{1 if inv_x else 0},{1 if inv_y else 0}"


def format_I_from_sense(sense_x: int, sense_y: int) -> str:
    """sense_+1 → no invert; sense_-1 → invert (matches Apply-SenseInv)."""
    return format_I(int(sense_x) < 0, int(sense_y) < 0)


def format_G(axis: str, pot: int, s_abs: int) -> str:
    ax = axis.strip().upper()
    if ax not in ("X", "Y"):
        raise ValueError(f"axis must be X or Y, got {axis!r}")
    return f"G,{ax},{int(pot)},{int(s_abs)}"


def parse_tele(line: str) -> Optional[Telemetry]:
    """Parse FPGA telemetry frame; None if not a tele line."""
    raw = (line or "").strip()
    if not raw or not _TELE_RE.match(raw):
        return None
    parts = raw.split(",")
    if len(parts) < 7:
        return None
    try:
        pot_a = int(parts[0])
        pot_b = int(parts[1])
        tgt_x = int(parts[2])
        tgt_y = int(parts[3])
        s1 = int(parts[4])
        s2 = int(parts[5])
        state = parts[6].strip()
        settled = False
        if len(parts) >= 8:
            s = parts[7].strip()
            settled = s[:1] == "1"
    except ValueError:
        return None
    return Telemetry(
        pot_a=pot_a,
        pot_b=pot_b,
        tgt_x=tgt_x,
        tgt_y=tgt_y,
        s1=s1,
        s2=s2,
        state=state,
        settled=settled,
        line=raw,
    )


def parse_fdone(line: str) -> Optional[dict]:
    raw = (line or "").strip()
    if not raw.startswith(("FDONE,", "GDONE,")):
        return None
    parts = raw.split(",")
    if len(parts) < 8:
        return None
    kind = "G" if raw.startswith("G") else "F"
    return {
        "kind": kind,
        "axis": parts[1].strip().upper(),
        "line": raw,
    }
