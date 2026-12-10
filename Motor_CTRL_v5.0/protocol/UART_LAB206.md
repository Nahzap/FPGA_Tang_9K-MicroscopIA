# UART Lab 206 — Motor_CTRL_v5 (contrato)

Enlace: Tang Nano 9K USB-UART (BL702), pines board TX/RX.  
**115200 8N1**, ASCII, líneas terminadas en `\n` (CRLF aceptado en RX).

Este documento es el contrato estable entre firmware y cualquier host
(Python SDK, GUI, scripts PS). No depende del lenguaje del cliente.

## Telemetría (FPGA frame)

Una línea periódica:

```
±PPP,±PPP,TTTTTT,TTTTTT,SSSSSS,SSSSSS,ESTADO,S
```

| Campo | Significado |
|-------|-------------|
| 0 PotA | % comando eje X (signed, 3 dígitos) |
| 1 PotB | % comando eje Y |
| 2 tgt X | pedido Sensor X (cuentas, AUTO) |
| 3 tgt Y | pedido Sensor Y |
| 4 Sensor1 | cuentas Hall **X** |
| 5 Sensor2 | cuentas Hall **Y** |
| 6 ESTADO | ver tabla |
| 7 Settled | `0`/`1` (bit; en BRAKE fuerza 1) |

Estados: `RESET` · `MANUAL` · `AUTO` · `BRAKE` · `PULSE` · `PWM_X` · `PWM_Y` · `PWM_XY` · `PWM_0`.

Ejemplo:

```
+019,+000,0025200,0035616,0025116,0035616,AUTO,0
```

## Comandos (host → FPGA)

| Cmd | Forma | Efecto |
|-----|-------|--------|
| `M` | `M` | MANUAL (potenciómetros); no usar en runtime SDK |
| `B` | `B` | Freno activo 11; sale de AUTO/PWM |
| `N` | `N` | Neutral / corta open-loop busy |
| `A` | `A,px,py` | Open-loop % (signed). Cal / jog; no lazo de posición v5 |
| `T` | `T,cx,cy,px,py` | **AUTO PID** a Sensor `(cx,cy)`; `px`/`py` = tope % (0 = eje idle) |
| `I` | `I,ix,iy` | Invierte signo open-loop/AUTO (`1` = invertir). De `sense_*`: ix=(sense_x\<0) |
| `P` | `P,axis,sign,idx` | Pulso atómico (legado) |
| `Q` | `Q,...` | Ráfaga cuantizada |
| `F` | `F,axis,pot,n,k` | Avance por flancos (cal) |
| `G` | `G,axis,pot,Sabs` | Goto Sensor absoluto open-loop (cal / remate) |
| marcas | `x_zero` `y_zero` `x_final` `y_final` `reset` | Calibración / leave RESET |

### Runtime recomendado (SDK / GUI)

1. `reset` → `M` → `B` (opcional al conectar; limpia fmax)
2. `I,ix,iy` desde `cal.json` sense
3. `T,s1,s2,px,py` con px/py en bandas cruise
4. Esperar tele `|err_um|≤tol` **o** `Settled=1` / estado estable
5. `B` (o hold simétrico según política; cal usa Soft o brake%)

### Calibración (solo tools PS)

Usar `A` / `F` / `G` / marcas; no mezclar con el path runtime de la GUI.

## Respuestas de evento

```
FDONE,X|Y,±ppp,NNNN,AAAA,PP,NN,SSSSSS
GDONE,X|Y,±ppp,NNNN,AAAA,PP,NN,SSSSSS
```

Campos hex tras el signo/pot: n, applied, pos edges, neg edges, sensor.

## Mapa host (fuera del UART)

Las cuentas Sensor **no** son µm. El host carga `cal.json`:

```
um = travel_um * (S - Smin) / (Smax - Smin)
```

con `travel` 55000 / 67500 y anclas `s*_ini` / `s*_fin`. Ver baseline.

## Baud / buffer

- Baud: `CFG_BAUD` = 115200
- Un solo dueño del COM por sesión
- DTR enable al abrir (Windows USB-UART)
