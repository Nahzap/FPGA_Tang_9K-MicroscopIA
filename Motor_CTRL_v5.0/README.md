# Motor_CTRL_v5.0 — PID de posición (AUTO)

Tang Nano 9K + DRV8871. Parte de v4; **AUTO (`T,cx,cy,px,py`) mueve** con PID en FPGA.

**Baseline de referencia:** [BASELINE_v5_cal_ok.md](BASELINE_v5_cal_ok.md) · tag `v5.0-cal-ok`  
Travel real: **55 × 67.5 mm**. Protocolo: [protocol/UART_LAB206.md](protocol/UART_LAB206.md).

## Separación: cal vs runtime

| Qué | Dónde | Uso |
|-----|-------|-----|
| Calibración offline (Fase1–3) | `cal_pid.ps1` + `cal_lib.ps1` | Escribe `cal.json` |
| Constantes de planta | `cal_config.ps1` | Cruise/brake/tol |
| **Runtime para GUI / otros programas** | [`../python/microscope_stage`](../python/microscope_stage) | `T` + mapa µm |
| Firmware | RTL + `build.ps1` | Flash Tang Nano |

No uses los scripts `_phase3_only` / `cal_abs` como API de aplicación: son tools de laboratorio.
La GUI (`XYZ_Ctrl_L206_GUI`) debe hablar el SDK Python (o UART directo), no PowerShell.

## Qué cambió vs v4

| | v4 | v5 |
| --- | --- | --- |
| `T` / AUTO | Solo muestra pedido; puente en 11 | PID a Sensor; `px/py` = tope % |
| Lazo | Bang-bang MANUAL (pot) | + `pid_pos.v` (pipeline, sin mul) |
| Host cuadrado | A/F/G remate | `T` + espera tol / Settled |

## Invariantes

Freno 11 (no coast), STEP=84, UART Lab 206 @ 115200, A/Q/F/G open-loop, `legal()` ≥22 clk.

## Build

```powershell
cd Motor_CTRL_v5.0
.\build.ps1          # sim + synth + flash
.\build.ps1 -NoSim   # sin benches
.\build.ps1 -LoadOnly
```

LUT ~65 %. Timing ≥27 MHz (seed 5 en el build de referencia).

## PID (`config.vh`)

Ganancias efectivas en RTL (shifts): P=`e<<1`, I=`i>>4`, D=`-vel`.  
`CFG_PID_*` documenta la intención; cambiar lógica requiere editar `pid_pos.v`.

Zona muerta: `CFG_GATE` pasos (~75 µm/flanco en X).

## Host — calibración

1. `I` según `sense_x/y` (`Apply-SenseInv`)
2. Fase1+2 → `cal.json` (anclas min/max → 0…55000 / 0…67500 µm)
3. Fase3 valida lazo `T` ±100 µm

```powershell
.\cal_pid.ps1
.\cal_pid.ps1 -SkipHome -SkipPhase1 -SquareLoops 5
```

## Host — runtime (Python)

```powershell
cd ..\python
pip install -e .
python -m pytest tests
python examples\move_square.py --port COM4 --dry-run
```

Ver [BASELINE_v5_cal_ok.md](BASELINE_v5_cal_ok.md) para spans, potencias y deudas conocidas.
