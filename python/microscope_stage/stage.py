"""StageController — runtime XY API for Motor_CTRL_v5 (T/PID)."""

from __future__ import annotations

import time
from dataclasses import dataclass
from pathlib import Path
from typing import Optional, Union

from .cal_map import CalMap
from .protocol import (
    Telemetry,
    format_B,
    format_I_from_sense,
    format_M,
    format_T,
    format_reset,
    parse_tele,
)
from .serial_link import SerialLink


class StageError(RuntimeError):
    pass


@dataclass(frozen=True)
class Pose:
    s1: int
    s2: int
    x_um: float
    y_um: float
    state: str
    settled: bool
    pot_a: int = 0
    pot_b: int = 0
    tgt_x: int = 0
    tgt_y: int = 0


@dataclass(frozen=True)
class MoveResult:
    ok: bool
    pose: Pose
    target_um: tuple[float, float]
    err_um: tuple[float, float]
    elapsed_s: float
    reason: str


class StageController:
    """Connect → apply sense → move with FPGA AUTO (T) → brake."""

    def __init__(
        self,
        cal: CalMap,
        link: Optional[SerialLink] = None,
        port: str = "COM4",
        tol_um: Optional[float] = None,
    ):
        if not cal.ready:
            raise StageError("cal map not ready (need Fase1+2 / s*_fin)")
        self.cal = cal
        self.link = link or SerialLink(port=port)
        self.tol_um = float(tol_um if tol_um is not None else cal.tol_um)
        self._sense_applied = False

    @classmethod
    def from_cal(
        cls,
        cal_path: Union[str, Path],
        port: str = "COM4",
        tol_um: Optional[float] = None,
    ) -> "StageController":
        return cls(CalMap.from_path(cal_path), port=port, tol_um=tol_um)

    def connect(self, leave_reset: bool = True) -> Pose:
        self.link.open()
        if leave_reset:
            self._leave_reset()
        self.apply_sense()
        return self.get_pose()

    def close(self) -> None:
        try:
            if self.link.is_open:
                self.brake()
        except Exception:  # noqa: BLE001
            pass
        self.link.close()
        self._sense_applied = False

    def __enter__(self) -> "StageController":
        self.connect()
        return self

    def __exit__(self, *exc: object) -> None:
        self.close()

    def _leave_reset(self) -> None:
        self.link.write_line(format_reset())
        time.sleep(0.12)
        self.link.write_line(format_M())
        time.sleep(0.04)
        self.link.write_line(format_B())
        time.sleep(0.06)
        self.link.discard_input()

    def apply_sense(self) -> None:
        if not self.cal.sense_set:
            raise StageError("cal.sense_set is false; run sense ID / cal first")
        self.link.write_line(
            format_I_from_sense(self.cal.sense_x, self.cal.sense_y)
        )
        time.sleep(0.04)
        self._sense_applied = True

    def brake(self) -> None:
        self.link.write_line(format_B())
        time.sleep(0.05)

    def brake_soft(self) -> None:
        """Symmetric soft hold via A at brake_pct then leave PWM (B)."""
        p = abs(int(self.cal.brake_pct))
        self.link.write_line(f"A,{p},{p}")
        time.sleep(0.08)
        self.link.write_line(format_B())
        time.sleep(0.04)

    def read_tele(self, timeout_s: float = 0.35) -> Optional[Telemetry]:
        deadline = time.monotonic() + timeout_s
        latest: Optional[Telemetry] = None
        while time.monotonic() < deadline:
            line = self.link.readline()
            if not line:
                continue
            t = parse_tele(line)
            if t is not None:
                latest = t
                # Prefer freshest within window; break early if we got one and quiet
                if time.monotonic() + 0.05 >= deadline:
                    break
        return latest

    def get_pose(self, timeout_s: float = 0.4) -> Pose:
        t = self.read_tele(timeout_s=timeout_s)
        if t is None:
            raise StageError("no telemetry")
        x_um, y_um = self.cal.um_from_sensor(t.s1, t.s2)
        return Pose(
            s1=t.s1,
            s2=t.s2,
            x_um=x_um,
            y_um=y_um,
            state=t.state,
            settled=t.settled,
            pot_a=t.pot_a,
            pot_b=t.pot_b,
            tgt_x=t.tgt_x,
            tgt_y=t.tgt_y,
        )

    def home_origin(self, timeout_s: float = 90.0) -> MoveResult:
        """Go to cal origin (0,0 µm) via T — does not re-run Fase1."""
        return self.move_abs_um(0.0, 0.0, timeout_s=timeout_s)

    def move_abs_sensor(
        self,
        s1: int,
        s2: int,
        px: Optional[int] = None,
        py: Optional[int] = None,
        tol_um: Optional[float] = None,
        timeout_s: float = 90.0,
    ) -> MoveResult:
        if not self._sense_applied:
            self.apply_sense()
        px = int(self.cal.cruise_x if px is None else px)
        py = int(self.cal.cruise_y if py is None else py)
        tol = float(self.tol_um if tol_um is None else tol_um)
        tgt_um = self.cal.um_from_sensor(int(s1), int(s2))

        self.link.write_line(format_B())
        time.sleep(0.05)
        self.link.discard_input()
        cmd = format_T(int(s1), int(s2), px, py)
        t0 = time.monotonic()
        took = False
        for _ in range(4):
            self.link.write_line(cmd)
            time.sleep(0.09)
            t = self.read_tele(0.15)
            if t and "AUTO" in t.state.upper():
                took = True
                break
        if not took:
            pose = self.get_pose()
            err = (pose.x_um - tgt_um[0], pose.y_um - tgt_um[1])
            return MoveResult(
                ok=False,
                pose=pose,
                target_um=tgt_um,
                err_um=err,
                elapsed_s=time.monotonic() - t0,
                reason="T_NOT_TAKEN",
            )

        pose: Optional[Pose] = None
        while time.monotonic() - t0 < timeout_s:
            pose = self.get_pose(timeout_s=0.25)
            err_x = pose.x_um - tgt_um[0]
            err_y = pose.y_um - tgt_um[1]
            if abs(err_x) <= tol and abs(err_y) <= tol:
                self.brake()
                pose = self.get_pose()
                err_x = pose.x_um - tgt_um[0]
                err_y = pose.y_um - tgt_um[1]
                return MoveResult(
                    ok=True,
                    pose=pose,
                    target_um=tgt_um,
                    err_um=(err_x, err_y),
                    elapsed_s=time.monotonic() - t0,
                    reason="TOL",
                )
            if pose.settled and "AUTO" in pose.state.upper():
                # FPGA settled bit — still verify µm
                if abs(err_x) <= tol * 1.5 and abs(err_y) <= tol * 1.5:
                    self.brake()
                    pose = self.get_pose()
                    err_x = pose.x_um - tgt_um[0]
                    err_y = pose.y_um - tgt_um[1]
                    return MoveResult(
                        ok=abs(err_x) <= tol and abs(err_y) <= tol,
                        pose=pose,
                        target_um=tgt_um,
                        err_um=(err_x, err_y),
                        elapsed_s=time.monotonic() - t0,
                        reason="SETTLED",
                    )
            time.sleep(0.02)

        self.brake()
        pose = pose or self.get_pose()
        err = (pose.x_um - tgt_um[0], pose.y_um - tgt_um[1])
        return MoveResult(
            ok=False,
            pose=pose,
            target_um=tgt_um,
            err_um=err,
            elapsed_s=time.monotonic() - t0,
            reason="TIMEOUT",
        )

    def move_abs_um(
        self,
        x_um: float,
        y_um: float,
        px: Optional[int] = None,
        py: Optional[int] = None,
        tol_um: Optional[float] = None,
        timeout_s: float = 90.0,
    ) -> MoveResult:
        s1, s2 = self.cal.sensor_from_um(x_um, y_um)
        return self.move_abs_sensor(
            s1, s2, px=px, py=py, tol_um=tol_um, timeout_s=timeout_s
        )
