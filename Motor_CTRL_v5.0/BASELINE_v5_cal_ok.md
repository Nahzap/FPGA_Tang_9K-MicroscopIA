# Motor_CTRL_v5.0 — baseline cal-OK (referencia)

Fecha: 2026-12-10. Tag: `v5.0-cal-ok`.

Congela el estado validado en planta (Fase3 5 vueltas, 25/25 dentro de ±100 µm).
A partir de aquí: **firmware + `cal.json` = contrato**; calibración PS = tool offline;
runtime para GUI = SDK Python (`python/microscope_stage`).

## Planta / mapa

| Parámetro | Valor |
|-----------|-------|
| Travel X | **55 mm** (55000 µm) |
| Travel Y | **67.5 mm** (67500 µm) |
| Origen | bottom-left |
| Hall STEP | **84** cuentas/flanco |
| sense_x / sense_y | **+1 / −1** (`I,0,1` tras Apply-SenseInv) |
| Span Sensor | S1 0…61656 · S2 0…83412 |
| Flancos | 734 × 993 |
| um/flanco | ≈74.93 (X) · ≈67.98 (Y) |
| Tol guía | **±100 µm** (`CAL_TOL_UM_FLOOR`) |

Mapa lineal (anclas Fase1→Fase2):

```
um_x = 55000 * (S1 - s1_ini) / (s1_fin - s1_ini)
um_y = 67500 * (S2 - s2_ini) / (s2_fin - s2_ini)
```

Fuente: `cal.json` + `cal_config.ps1`.

## Potencia

| Rol | X | Y |
|-----|---|---|
| Cruise (move / T umax) | 17–19 % (default **19**) | 15–16 % (default **15**) |
| Brake hold (ambas PWM) | **21–22 %** (default 21) | idem |
| Crawl / sense | 15 % | 15 % |

## Fase3 (referencia de control)

- 5 vueltas, lado pedido 10000 µm, tol ±100 µm
- **OK = 25/25 (100%)**
- \|err_along\| mean ≈ 43 µm · max 75 µm
- \|err_cross\| mean ≈ 4 µm · max 75 µm
- Residuo típico = 0–1 flanco Hall (cuantización), no deriva entre vueltas
- Log: `fase3_errors.csv` · `cal_live.log`

## Invariantes RTL (no romper)

- Freno activo **11** (nunca coast 00)
- UART Lab 206, **115200** 8N1
- Comandos: M/N/B/A/T/I/P/Q/F/G + marcas + FDONE/GDONE
- Open-loop A/Q/F/G usable en cal / RESET
- Reverse = período completo en 11
- `legal()` ≥ 22 clocks (DRV8871)
- AUTO `T` → `pid_pos` mueve a Sensor (v5; distinto de v4)
- STEP efectivo = 84; `CFG_X_UM`/`CFG_Y_UM` = 55000/67500
- Zona muerta PID: `CFG_GATE` pasos

Ver también: `Motor_CTRL_v4.0/AUDIT_v4_baseline.md` (deudas heredadas).

## Separación de roles

| Capa | Rol |
|------|-----|
| RTL (`top`…`pid_pos`) | Runtime en FPGA |
| `cal_pid.ps1` / `cal_lib.ps1` | Calibración offline → escribe `cal.json` |
| `python/microscope_stage` | API runtime para GUI / otros programas |
| `XYZ_Ctrl_L206_GUI` (después) | Orquesta XY (este SDK) + Z + cámara |

## Deudas conocidas (no bloquean el tag)

1. Última Fase1 puede haber re-cero falso en X (~8k) — re-home mecánico si el span se acorta.
2. `fase3_errors.csv`: campo `s1` a veces serializa `System.Object[]`.
3. Post-lock: a veces hace falta remate Soft+G (host cal); el SDK runtime usa T→B.
4. README histórico mencionaba 52.1×67.2 mm — corregido a 55×67.5.
5. Host PS: `cal_lib` monolítico; no es el SDK (no reescribir en este baseline).

## Cómo reproducir la cal (offline)

```powershell
cd Motor_CTRL_v5.0
.\cal_pid.ps1                    # Fase1+2+3
.\cal_pid.ps1 -SkipHome -SkipPhase1 -SquareLoops 5
```

Runtime (sin recalibrar):

```python
from microscope_stage import StageController
stage = StageController.from_cal("Motor_CTRL_v5.0/cal.json", port="COM4")
stage.connect()
stage.move_abs_um(21000, 28000)
```
