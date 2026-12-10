from pathlib import Path

import pytest

from microscope_stage.cal_map import CalMap

# Prefer live cal.json from Motor_CTRL_v5.0; fall back to embedded fixture.
_REPO_CAL = (
    Path(__file__).resolve().parents[2] / "Motor_CTRL_v5.0" / "cal.json"
)

_FIXTURE = {
    "s1_ini": 0,
    "s1_fin": 61656,
    "s2_ini": 0,
    "s2_fin": 83412,
    "x_um_max": 55000,
    "y_um_max": 67500,
    "x_mm_max": 55,
    "y_mm_max": 67.5,
    "step_accounts": 84,
    "sense_x": 1,
    "sense_y": -1,
    "sense_set": True,
    "origin_set": True,
    "phase2_done": True,
    "cruise_pct_x": 19,
    "cruise_pct_y": 15,
    "brake_pct": 21,
    "point_tol_um": 100,
}


@pytest.fixture
def cal() -> CalMap:
    if _REPO_CAL.is_file():
        return CalMap.from_path(_REPO_CAL)
    return CalMap.from_dict(_FIXTURE)


def test_ready(cal: CalMap):
    assert cal.ready
    assert cal.x_um_max == 55000
    assert cal.y_um_max == 67500
    assert cal.step == 84


def test_origin_um(cal: CalMap):
    x, y = cal.um_from_sensor(cal.s1_ini, cal.s2_ini)
    assert x == 0.0
    assert y == 0.0


def test_max_um(cal: CalMap):
    x, y = cal.um_from_sensor(cal.s1_fin, cal.s2_fin)
    assert x == cal.x_um_max
    assert y == cal.y_um_max


def test_roundtrip_mid(cal: CalMap):
    s1, s2 = cal.sensor_from_um(27500, 33750)
    x, y = cal.um_from_sensor(s1, s2)
    assert abs(x - 27500) < 80  # within ~1 Hall edge
    assert abs(y - 33750) < 80


def test_quantize_to_step(cal: CalMap):
    s1, s2 = cal.sensor_from_um(1000, 1000)
    assert (s1 - cal.s1_ini) % cal.step == 0
    assert (s2 - cal.s2_ini) % cal.step == 0


def test_eq_baseline_anchors():
    """Explicit anchors from BASELINE / cal.json eqs."""
    m = CalMap.from_dict(_FIXTURE)
    # um_x = 55000 * S1 / 61656
    x, _ = m.um_from_sensor(30828, 0)
    assert abs(x - 27500) < 1.0
