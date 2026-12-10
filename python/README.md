# microscope_stage — runtime XY para Motor_CTRL_v5

SDK Python que habla UART Lab 206 y usa `cal.json` (salida de `cal_pid.ps1`).
Pensado para `XYZ_Ctrl_L206_GUI` y cualquier orquestador que coordine stage + Z + cámara.

**No calibra.** La calibración sigue en PowerShell (`Motor_CTRL_v5.0/cal_pid.ps1`).

## Install

```powershell
cd python
pip install -e ".[dev]"
```

## Uso

```python
from microscope_stage import StageController

stage = StageController.from_cal(
    r"..\Motor_CTRL_v5.0\cal.json",
    port="COM4",
)
stage.connect()
try:
    pose = stage.get_pose()
    print(pose.x_um, pose.y_um, pose.state)
    stage.move_abs_um(21000, 28000)   # µm, T/PID en FPGA
finally:
    stage.close()
```

## Tests (sin hardware)

```powershell
python -m pytest tests
python examples\move_square.py --dry-run
```

Protocolo: `../Motor_CTRL_v5.0/protocol/UART_LAB206.md`  
Baseline: `../Motor_CTRL_v5.0/BASELINE_v5_cal_ok.md`
