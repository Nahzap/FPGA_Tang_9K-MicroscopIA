# Motor_CTRL_v5.0 — PID de posición (AUTO)

Tang Nano 9K + DRV8871. **AUTO (`T,cx,cy,px,py`) mueve** con PID en FPGA.

**Baseline:** [BASELINE_v5_cal_ok.md](BASELINE_v5_cal_ok.md) · tag `v5.0-cal-ok`  
Travel: **55 × 67.5 mm**. Protocolo: [protocol/UART_LAB206.md](protocol/UART_LAB206.md).

## Roles

| Qué | Dónde |
|-----|-------|
| Calibración offline Fase1–3 | `cal_pid.ps1` ← entry `START_CAL.cmd` |
| Helpers / mapa / guía | `cal_lib.ps1` + `cal_config.ps1` |
| Runtime GUI / otros | [`../python/microscope_stage`](../python/microscope_stage) |
| Firmware | RTL + `build.ps1` |

## Calibrar (laboratorio)

1. Platina en **mínimo mecánico X e Y** (bottom-left).
2. Doble clic `START_CAL.cmd` → ENTER.
3. Corre Fase1 (span) + Fase2 (mapa) + Fase3 (5× cuadrado ±100 µm).

```powershell
.\cal_pid.ps1 -SkipHome -SquareLoops 5
```

## Build

```powershell
.\build.ps1          # sim + synth + flash
.\build.ps1 -NoSim
.\build.ps1 -LoadOnly
```

## Invariantes

Freno 11, STEP=84, UART Lab 206 @ 115200, `T` = PID, A/F/G open-loop solo en cal.
