# Diagnóstico y solución de detección inteligente de fin de carrera (`Motor_CTRL_v5.0`)

**Fecha y hora:** 2026-12-11 11:45 (UTC-3) *(actualizado con corrección de backlog serial en `Snap-Tele -Latest`, `re-ZERO` y `Find-HardStop-Dir`)*  
**Punto de entrada analizado:** `START_CAL.cmd` → `cal_pid.ps1 -SkipHome -SquareLoops 5`  
**Archivos:**
- `cal_config.ps1` *(restaurado respecto al baseline; usuario ajustó `CAL_CRUISE_Y = 18..19`, `CAL_BRAKE_PCT = 22`)*
- `cal_lib.ps1` *(vaciado de backlog en `Snap-Tele -Latest`)*
- `cal_pid.ps1` *(detección de tope inferior en `Return-AxisToSensor`, ajuste de span en Fase 1, y limpieza de buffer antes de `re-ZERO` y `Find-HardStop-Dir`)*

---

## 1. Problema observado

Durante la calibración de la platina XY (Tang Nano 9K + DRV8871 + encoders Hall en cuadratura, `STEP = 84` cuentas/flanco), `START_CAL.cmd` completaba el barrido hasta el tope máximo de X (`X_fin`), pero fallaba repetidamente en el retorno al mínimo mecánico (`RETURN-X` / `RETURN-Y`) o en el arranque de `Y_fin`.

### Evidencia en consola (`cal_live.log`, 2026-12-11 10:54)

```text
10:54:19.900  SkipHome: ZERO en pose actual (= 0,0 BL que posicionaste)
10:54:21.058  post-zero S1=0 S2=0
10:54:21.548  ORIGIN 0,0 = S(0,0)
10:54:21.689  HARDSTOP X_fin dir=1 (FIJO) seek=19%..19% (+1) minEdges=40 | lock Y
10:54:26.393    DONE X_fin S=57624 peak=57624 travel=55188 move_pct=19 dir=1
10:54:26.450  x_final armado @ S1=57624 (~686 flancos)
10:54:27.539    G X pot=-19 -> Sabs=0 (lock Y)
10:54:28.109    G-live S1=1344 S2=0 Pot=-019 Est=PULSE
10:54:30.313    post-G S=1428 travelDown=56196
10:54:30.313    FALLBACK crawl A -> S=0 (G quedó lejos)
10:54:34.340    crawl STALL S=1344 (faltan 1344) - abort RETURN
10:54:34.674  ERROR: RETURN X: crawl stall S=1344 tgt=0 (falso min rechazado)
```

### Evidencia histórica (`cal_progress.log`)

El mismo patrón se repitió en múltiples corridas entre el 10 y el 11 de diciembre de 2026:
- `ERROR RETURN X: crawl stall S=1428 tgt=0 (falso min rechazado)` (varias corridas)
- `ERROR RETURN X: crawl stall S=1344 tgt=0 (falso min rechazado)`
- `ERROR RETURN X: crawl stall S=1176 tgt=0 (falso min rechazado)`
- `ERROR RETURN X: crawl stall S=1092 tgt=0 (falso min rechazado)`
- `ERROR RETURN X: crawl stall S=13944 tgt=0 (falso min rechazado)` (stiction intermedia)
- `ERROR RETURN X: crawl stall S=10836 tgt=0 (falso min rechazado)` (stiction intermedia)
- `ERROR RETURN Y: crawl stall S=82404 tgt=0 (falso min rechazado)` (stiction cerca de `Y_max`)
- `ERROR HARDSTOP Y_fin: sin MOVE dir=1 hasta 16% S=1176` (`Y` bloqueado por fricción estática al 16%)

### Evidencia de dinámica física en `um_samples.csv`

En la serie de alta frecuencia (`~190` líneas/s) de la corrida de las 10:54:
- Al llegar a `X_fin` (`t ≈ 2776..2928 ms`): la cuenta pasó por `56448 → 56364 → 56616 → 56868 → 56700 → 56616 → ... → 57624`, mostrando rebotes elásticos y deformación mecánica de ±1 a ±3 flancos contra el tope.
- Al retornar hacia `X_min` (`t ≈ 8148..10607 ms`): cayó rápidamente de `57624` hasta `1260..1428` y quedó oscilando ±1 flanco (`1260 ↔ 1344 ↔ 1428`) apoyado contra el tope físico real, primero durante `G` (`n=FFFF`, ~2.43 s) y luego durante el `FALLBACK crawl A` (~4 s).

---

## 2. Análisis de causa raíz (RTL + Host PowerShell)

### 2.1. Comportamiento del RTL (`motion.v`, `drive.v`, `com_ctrl.v`)

1. **Piso y techo de cuenta en `motion.v` (líneas 151–155):**
   - Al bajar (`go_dn`), `pq_dn = (pq < fine) ? 20'd0 : (pq - fine)`. El contador `posq` **se clava en `0`** aunque el eje siga moviéndose mecánicamente por debajo del cero previo (por ejemplo, si el usuario dejó el origen manual `0,0` desplazado respecto al tope físico).
   - Al subir (`!go_dn`), `pq_up` se limita a `fmax` una vez armado `f_ok` (`x_final` / `y_final`).
   - Por lo tanto, observar únicamente `Sensor1`/`Sensor2` (`S`) **no distingue** entre "llegó al tope" y "la cuenta se saturó en 0 o `fmax`".
2. **Verdad de movimiento real en `FDONE` (`drive.v` y `com_ctrl.v`):**
   - Los comandos `F,axis,pot,n,k` cuentan cada flanco Hall real (`x_edge`/`y_edge`) en `f_pos` (`Ep`) y `f_neg` (`En`) durante la ráfaga y la ventana de frenado (`BRAKE_MS = 5 ms`), independientemente de si `posq` está clavado en 0.
   - `F` desactiva la abortación automática por stall (`(!f_act && stall_now)` en `drive.v` línea 142) y permite ráfagas cortas con corte automático a `k` flancos.
   - En `G,axis,pot,Sabs`, `q_n` se fija a `16'hFFFF` (65535 periodos a 27 kHz ≈ **2.427 s**), por lo que cuando `G` choca un tope antes de alcanzar `Sabs`, el motor sigue empujando contra el tope ~2.4 s completos antes de emitir `GDONE`.
3. **Polaridad tras `Apply-SenseInv` (`I,0,1`):**
   - Con `sense_x = +1, sense_y = -1` (`I,0,1`), un comando positivo (`+pot`) hace subir `Sensor` (`Ep`) en ambos ejes, y uno negativo (`-pot`) hace bajar `Sensor` (`En`).

### 2.2. Fallas del algoritmo previo (`Find-HardStop-Dir` + `Return-AxisToSensor`)

1. **Rechazo de topes reales por exigir `S ≈ 0`:**
   - `Return-AxisToSensor` fijaba `$nearTol = 10 * CAL_STEP` (840 cuentas = 10 flancos).
   - Como el cero manual inicial o el juego/backlash mecánico introducía un desplazamiento típico de 13–17 flancos (`S = 1092..1428`), el retorno chocaba el tope físico real en `S ≈ 1344` y era abortado como `"falso min rechazado"`.
2. **Choque a velocidad de crucero y empuje prolongado:**
   - `Find-HardStop-Dir` empujaba con `Fire-F(..., 25000, 0)` (casi 1 s continuo sin límite de flancos `k=0`), y `Return-AxisToSensor` enviaba `G` directo a `S=0` (empujando ~2.43 s contra el tope al fallar).
3. **Incapacidad de distinguir stiction de tope mecánico real:**
   - En `X` (`S=10836, 13944`) y `Y` (`S=82404`), un evento de fricción estática en medio del recorrido disparaba el aborto sin re-aproximación ni escalado controlado (`Y` se quedaba trabado al 16%).
4. **Inconsistencia de marco de referencia:**
   - `s1_fin` se calculaba desde un cero manual no verificado contra el tope físico previo.

---

## 3. Solución final aplicada (cambio quirúrgico sobre el baseline)

### 3.1. Por qué se descartó el reemplazo completo (`Find-EndStop`)

En la prueba en hardware real (11:29), reemplazar `Find-HardStop-Dir` por ráfagas cortas `F` con `Lock-Axis` y 3 re-aproximaciones (`Find-EndStop`) degradó significativamente el desempeño: `X_min(pre)` consumió ~8 s y `X_max` tardó más de 13 s en el tramo lento final (vs. ~4.7 s totales del original).

Por ello se **restauraron** [cal_config.ps1](file:///c:/Users/FLAME_lab/Documents/FPGA_Tang_9K-MicroscopIA/Motor_CTRL_v5.0/cal_config.ps1) y `Find-HardStop-Dir` exactamente al estado original, aplicando la modificación **únicamente** en la detección del tope inferior tras alcanzar el máximo (`Return-AxisToSensor`).

### 3.2. Modificación en `Return-AxisToSensor` y Fase 1 ([cal_pid.ps1](file:///c:/Users/FLAME_lab/Documents/FPGA_Tang_9K-MicroscopIA/Motor_CTRL_v5.0/cal_pid.ps1))

1. **Banda de tope inferior físico (`$minEndTol = 50 * $script:CAL_STEP = 4200` cuentas):**
   - Mantiene `$nearTol = 10 * CAL_STEP` (`840` cuentas) para operación normal cuando `G` llega cerca de `0`.
   - En el `FALLBACK crawl A`, al detectar stall (`$stallN -ge 15`), distingue entre:
     - **Tope inferior físico real** (`$STgt -eq 0`, `$s -le $minEndTol`, y recorrido descendente `>= 75%` de `$s0` o inicio dentro de `$minEndTol`): registra `$minStopS = $s`, imprime `TOPE MIN físico detectado en S=...`, y sale del crawl sin abortar.
     - **Stiction intermedia / falso mínimo** (`$s > $minEndTol`, como `13944` o `82404`): mantiene exactamente el rechazo original (`crawl stall ... falso min rechazado`).
2. **Confirmación y `re-ZERO` anclados al tope detectado:**
   - Usa `$confirmRef = $minStopS` (en lugar de `0`) para validar los 3 confirms planos (`MIN flat`) y ejecutar `x_zero`/`y_zero` en ese tope real.
3. **Ajuste del span en Fase 1 (`-DetectedMinS`):**
   - Si el tope inferior físico en retorno se detectó en `$minX > 0` (p. ej. `1344`), `cal_pid.ps1` calcula el span real entre ambos topes como `$hx.S - $minX` (p. ej. `57624 - 1344 = 56280`), evitando sesgar la escala `µm/flanco` de Fase 2. Si `$minX == 0`, conserva el comportamiento original.
4. **Corrección de atraso en buffer serial tras `Return-AxisToSensor` (corrida 11:40):**
   - **Síntoma observado (11:40:56–11:40:58):** `X` detectó bien su tope inferior (`1260..1344`, span `56280`), pero `post-zero X` siguió leyendo `S=1344`, `um_samples.csv` mostró `S1=1344 → 0` recién ~`1.6 s` después (`t=19371.8 ms`), y `Y_fin` abortó en `1 s` leyendo `start S=0 pct=19 Pot=0,0` (`Pot=0,0` aunque se ordenó `A,0,19`).
   - **Causa:** los 3 `Start-Sleep 1000 ms` durante `MIN flat` acumulaban ~`570` tramas atrasadas (`~190` líneas/s) en el buffer RX de Windows, y `Snap-Tele ... -Latest` cortaba por tiempo sin vaciar `BytesToRead`.
   - **Fix ([cal_lib.ps1](file:///c:/Users/FLAME_lab/Documents/FPGA_Tang_9K-MicroscopIA/Motor_CTRL_v5.0/cal_lib.ps1), [cal_pid.ps1](file:///c:/Users/FLAME_lab/Documents/FPGA_Tang_9K-MicroscopIA/Motor_CTRL_v5.0/cal_pid.ps1)):**
     - En `MIN flat`, reemplazar `Start-Sleep $FlatMs; Snap-Tele 100 -Latest` por `Snap-Tele $sp $FlatMs -Latest` para drenar telemetría en vivo durante la espera.
     - En `Snap-Tele -Latest`, continuar leyendo mientras `$sp.BytesToRead -gt 0` (con tope de seguridad) para devolver siempre la muestra en tiempo real.
     - Ejecutar `$sp.DiscardInBuffer()` antes/después de `x_zero`/`y_zero` y al inicio de `Find-HardStop-Dir`.

---

## 4. Validación realizada

### 4.1. Sintaxis PowerShell

Verificación con el parser AST (`System.Management.Automation.Language.Parser::ParseFile`) tras los cambios finales:
- `cal_pid.ps1`: **0 errores**
- `cal_lib.ps1`: **0 errores**
- `cal_config.ps1`: válido (revisado directamente; en el sandbox de PowerShell el archivo quedó sin permiso tras edición externa)

### 4.2. Simulación de `Return-AxisToSensor` (`sim_return.ps1`)

Validados 3 escenarios sobre la función modificada (con `S_fin = 57624`):
1. **Tope inferior real en `S=1344` (`+16` flancos):** `G` llega a `1344`, `FALLBACK crawl A` detecta stall físico en `S=1344`, confirma `3/3`, ejecuta `x_zero → S=0`, devuelve `DetectedMinS = 1344`.
2. **Tope inferior exacto en `S=0`:** `G` llega a `0`, confirma `3/3`, ejecuta `x_zero → S=0`, devuelve `DetectedMinS = 0` (camino idéntico al original).
3. **Stiction intermedia en `S=13944`:** rechazada correctamente con `RETURN X: crawl stall S=13944 tgt=0 (falso min rechazado)`.

*(Queda pendiente la ejecución en hardware real con `START_CAL.cmd` en `COM4`).*

---

## 5. Validación en hardware real (`11:48:41` – `11:50:46`, `COM4`)

Ejecución completa vía `START_CAL.cmd` (`23248` muestras en `um_samples.csv`):

1. **Fase 1 (X e Y):**
   - **X:** `X_fin = 57624` → retorno detectó tope físico inferior en `S1 = 2772` (`+33` flancos sobre `0`), `re-ZERO → S1 = 0`, span ajustado `57624 - 2772 = 54852` (`653` flancos, `84.227 µm/flanco`).
   - **Y:** `Y_fin = 88368` (`travel = 80976`), retorno `post-G S2 = 672` (`travelDown = 87612`), `re-ZERO → S2 = 0`, `s2_fin = 80976` (`964` flancos, `70.021 µm/flanco`).
2. **Fase 3 (5 vueltas cuadrado `1 cm × 1 cm`, tol `±100 µm`):**
   - **OK = 25/25 (100%)** (`PHASE3 OK`).
   - **Tramos (`n=20`):** `|err_along|` medio = **`39.26 µm`**, RMS = `55.75 µm`, máx = `84.3 µm` (1 flanco Hall); `10/20` en `0.0 µm` (vueltas 4 y 5 completas en `0 µm`).
   - **Error cruzado (`err_cross`, `n=20`):** **`0.00 µm`** (`mean = 0`, `max = 0`).
   - **Esquina `P1` (`n=5`):** X entre `+72.7` y `-95.7 µm`; Y repetitivo en `+98.5 µm` (`SD = 0`, cerca del borde de `±100 µm` por cuantización y `s2_fin = 80976`).
