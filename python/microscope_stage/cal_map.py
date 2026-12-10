"""Load cal.json and map Sensor counts <-> µm (same formulas as cal_lib.ps1)."""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Mapping, Union


def load_cal(path: Union[str, Path]) -> dict[str, Any]:
    """Load cal.json (PowerShell often writes UTF-8 BOM → utf-8-sig)."""
    p = Path(path)
    with p.open(encoding="utf-8-sig") as f:
        return json.load(f)


def _int(c: Mapping[str, Any], key: str, default: int = 0) -> int:
    v = c.get(key, default)
    if v is None:
        return default
    return int(v)


def _float(c: Mapping[str, Any], key: str, default: float = 0.0) -> float:
    v = c.get(key, default)
    if v is None:
        return default
    return float(v)


@dataclass(frozen=True)
class CalMap:
    """Linear workspace map from Motor_CTRL_v5 cal.json."""

    s1_ini: int
    s1_fin: int
    s2_ini: int
    s2_fin: int
    x_um_max: float
    y_um_max: float
    step: int
    sense_x: int
    sense_y: int
    cruise_x: int
    cruise_y: int
    brake_pct: int
    tol_um: float
    origin_set: bool
    sense_set: bool
    phase2_done: bool
    raw: Mapping[str, Any]

    @classmethod
    def from_dict(cls, c: Mapping[str, Any]) -> "CalMap":
        x_um = _float(c, "x_um_max", 0.0)
        if x_um <= 0:
            x_um = _float(c, "x_mm_max", 55.0) * 1000.0
        y_um = _float(c, "y_um_max", 0.0)
        if y_um <= 0:
            y_um = _float(c, "y_mm_max", 67.5) * 1000.0
        tol = _float(c, "point_tol_um", 0.0)
        if tol <= 0:
            tol = _float(c, "target_cmd_um", 100.0)
        return cls(
            s1_ini=_int(c, "s1_ini", 0),
            s1_fin=_int(c, "s1_fin", 0),
            s2_ini=_int(c, "s2_ini", 0),
            s2_fin=_int(c, "s2_fin", 0),
            x_um_max=x_um,
            y_um_max=y_um,
            step=_int(c, "step_accounts", 84),
            sense_x=_int(c, "sense_x", 1),
            sense_y=_int(c, "sense_y", -1),
            cruise_x=_int(c, "cruise_pct_x", _int(c, "move_pct_x", 19)),
            cruise_y=_int(c, "cruise_pct_y", _int(c, "move_pct_y", 15)),
            brake_pct=_int(c, "brake_pct", 21),
            tol_um=tol,
            origin_set=bool(c.get("origin_set", False)),
            sense_set=bool(c.get("sense_set", False)),
            phase2_done=bool(c.get("phase2_done", False)),
            raw=c,
        )

    @classmethod
    def from_path(cls, path: Union[str, Path]) -> "CalMap":
        return cls.from_dict(load_cal(path))

    @property
    def ready(self) -> bool:
        return (
            self.phase2_done
            and self.s1_fin > self.s1_ini
            and self.s2_fin > self.s2_ini
            and self.x_um_max > 0
            and self.y_um_max > 0
        )

    def um_from_sensor(self, s1: int, s2: int) -> tuple[float, float]:
        dx = float(self.s1_fin - self.s1_ini)
        dy = float(self.s2_fin - self.s2_ini)
        if dx <= 0 or dy <= 0:
            raise ValueError("cal map incomplete: need s1_fin/s2_fin > ini")
        x = self.x_um_max * (int(s1) - self.s1_ini) / dx
        y = self.y_um_max * (int(s2) - self.s2_ini) / dy
        x = max(0.0, min(self.x_um_max, x))
        y = max(0.0, min(self.y_um_max, y))
        return (round(x, 1), round(y, 1))

    def sensor_from_um(self, x_um: float, y_um: float) -> tuple[int, int]:
        if self.x_um_max <= 0 or self.y_um_max <= 0:
            raise ValueError("cal map incomplete: x_um_max/y_um_max")
        x = max(0.0, min(self.x_um_max, float(x_um)))
        y = max(0.0, min(self.y_um_max, float(y_um)))
        s1 = int(round(self.s1_ini + (x / self.x_um_max) * (self.s1_fin - self.s1_ini)))
        s2 = int(round(self.s2_ini + (y / self.y_um_max) * (self.s2_fin - self.s2_ini)))
        s1 = self._quantize(s1, self.s1_ini)
        s2 = self._quantize(s2, self.s2_ini)
        s1 = max(self.s1_ini, min(self.s1_fin, s1))
        s2 = max(self.s2_ini, min(self.s2_fin, s2))
        return s1, s2

    def _quantize(self, s: int, origin: int) -> int:
        step = max(1, self.step)
        return int(origin + round((s - origin) / step) * step)
