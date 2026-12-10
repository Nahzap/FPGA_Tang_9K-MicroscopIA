"""Stage helpers without opening a serial port."""

from microscope_stage.cal_map import CalMap
from microscope_stage.protocol import format_I_from_sense, format_T
from microscope_stage.stage import StageController, StageError
import pytest

_FIXTURE = {
    "s1_ini": 0,
    "s1_fin": 61656,
    "s2_ini": 0,
    "s2_fin": 83412,
    "x_um_max": 55000,
    "y_um_max": 67500,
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


def test_controller_builds_and_maps():
    cal = CalMap.from_dict(_FIXTURE)
    st = StageController(cal, port="COM9")
    assert st.tol_um == 100.0
    s1, s2 = cal.sensor_from_um(21000, 28000)
    assert format_T(s1, s2, cal.cruise_x, cal.cruise_y).startswith("T,")
    assert format_I_from_sense(cal.sense_x, cal.sense_y) == "I,0,1"


def test_rejects_incomplete_cal():
    bad = dict(_FIXTURE)
    bad["phase2_done"] = False
    bad["s1_fin"] = 0
    with pytest.raises(StageError):
        StageController(CalMap.from_dict(bad))
