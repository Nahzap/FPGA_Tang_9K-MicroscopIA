# ============================================================
# Calibración v5 — Fase1 + Fase2 + Fase3 con PID (T) como lazo
# ============================================================
# 0) Home a tope mínimo mecánico (Sensor↓) + x_zero/y_zero
# Calibrar = controlar la TF de la planta:
#   u = % motor (cruise X=18..20, Y=15..16); y = posición µm
#   Fase1+2 → K estática (um/cuenta) + span; um_samples.csv → ID G(s)
#   Fase3 → validar lazo T/PID ±100 µm sobre el modelo
#
# Polaridad: Apply-SenseInv (I) → +cmd = Sensor↑ en ambos ejes.
# ============================================================
param(
    [string]$Port = 'COM4',
    [switch]$SkipHome,          # si ya estás en esquina bottom-left
    [switch]$SkipPhase1,        # reusa cal.json Fase1
    [switch]$SkipPhase3,
    [double]$SqUm = 10000.0,
    [double]$TolUm = 0,   # 0 = CAL_TOL_UM_FLOOR (±100 um)
    [int]$SquareLoops = 1,      # vueltas del cuadrado en Fase3
    [int]$CrawlPct = 15,
    [int]$CrawlPctMax = 30,
    [int]$StillMs = 1000   # flat confirm (antes 2000; mitad)
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'cal_lib.ps1')
$script:CAL_LIVE_LOG = Join-Path $PSScriptRoot 'cal_live.log'

$ProgressLog = Join-Path $PSScriptRoot 'cal_progress.log'
function Log-Progress([string]$msg) {
    $line = "{0}  {1}" -f (Get-Ts), $msg
    Add-Content -Path $ProgressLog -Value $line -Encoding utf8
    Write-Cal $line
}

# Crawl Sensor↓/↑ hasta hard-stop real.
# post-I: dir +1/-1 = cmd.
# Busca POWER-TO-MOVE de a +1% (unitario) hasta que el Sensor avance.
# Luego crucero continuo a ese %; en el tope real: 3 confirms con pulsos cortos.
function Find-HardStop-Dir {
    param(
        $sp, [string]$Ax, [int]$Dir, [string]$Label,
        [int]$Pct = 0, [int]$PctMax = 0, [int]$FlatMs = 0,
        [int]$TimeoutMin = 12, [int]$MinEdges = 40,
        [int]$SeekFlatMs = 700
    )
    # Dir FIJO (post-I: +1 = Sensor↑ hacia max). NUNCA auto-invertir.
    # Bandas: cal_config.ps1 (X cruise 17..19, Y 15..16).
    if ($Ax -eq 'X') {
        $Pct = [int]$script:CAL_CRUISE_X      # 18 — no empezar en piso 17
        $PctMax = [int]$script:CAL_CRUISE_X_MAX
    } else {
        if ($Pct -le 0) { $Pct = [int]$script:CAL_CRUISE_Y }
        if ($PctMax -le 0) { $PctMax = [int]$script:CAL_CRUISE_Y_MAX }
        $Pct = Clamp-MotorPct $Pct 'Y'
        $PctMax = Clamp-MotorPct $PctMax 'Y'
    }
    if ($FlatMs -le 0) { $FlatMs = [int]$script:CAL_FLAT_MS }
    $pct = $Pct
    $movePct = $null
    $confirm = 0
    $confirmN = [int]$script:CAL_CONFIRM_N
    $lastS = $null; $peak = $null; $s0 = $null; $stillStart = $null
    $saw = $false
    $postMoveFlat = 0          # flats seguidos DESPUÉS de MOVE sin nuevo flanco
    $maxPostMoveFlat = 2       # 2 flats → es TOPE (no seguir +1 contra el fin)
    $noMoveBumps = 0           # flats ANTES de MOVE (seek power)
    $t0 = Get-Date
    $minCounts = $MinEdges * $script:CAL_STEP
    $other = if ($Ax -eq 'X') { 'Y' } else { 'X' }
    Lock-Axis $sp $other ("HARDSTOP $Label")
    Write-Cal ("HARDSTOP {0} dir={1} (FIJO) seek={2}%..{3}% (+1) minEdges={4} | lock {5}" -f `
        $Label, $Dir, $pct, $PctMax, $MinEdges, $other) Cyan
    try { $sp.DiscardInBuffer() } catch {}
    while (((Get-Date) - $t0).TotalMinutes -lt $TimeoutMin) {
        $cmd = $Dir * $pct

        if ($confirm -gt 0) {
            # TOPE: pulsos cortos A al movePct — potencia CONGELADA; idle locked
            $pct = if ($null -ne $movePct) { $movePct } else { $pct }
            $cmd = $Dir * $pct
            Drive-AxisA $sp $Ax $cmd
            Start-Sleep -Milliseconds 45
            Do-BrakeSoft $sp
            Lock-Axis $sp $other
            Start-Sleep -Milliseconds 160
            $t = Snap-Tele $sp 80 -Latest
        } elseif ($saw -and $null -ne $movePct) {
            # CRUISE: F largo; Fire-F re-lockea el otro eje
            $fPot = $Dir * $movePct
            [void](Fire-F $sp $Ax $fPot 25000 0)
            $t = Snap-Tele $sp 120 -Latest
        } else {
            # SEEK power: A corto +1% (idle = 0 → brake)
            Drive-AxisA $sp $Ax $cmd
            Start-Sleep -Milliseconds 80
            $t = Snap-Tele $sp 80 -Latest
        }
        if (-not $t) { continue }
        $s = if ($Ax -eq 'X') { [int]$t.S1 } else { [int]$t.S2 }
        $um = $null
        if ($script:UmCal) {
            $um = Get-UmFromSensor $script:UmCal ([int]$t.S1) ([int]$t.S2)
            Write-UmSample $script:UmCal $t ("SEEK-{0}" -f $Ax)
        }

        if ($null -eq $lastS) {
            $lastS = $s; $peak = $s; $s0 = $s; $stillStart = Get-Date
            Write-Cal ("  start S={0} pct={1} Pot={2},{3} um=({4},{5})" -f `
                $s, $pct, $t.PotA, $t.PotB,
                $(if ($um) { Format-Um $um.Xum } else { '?' }),
                $(if ($um) { Format-Um $um.Yum } else { '?' }))
            continue
        }

        $delta = ($s - $lastS) * $Dir
        $travel = ($s - $s0) * $Dir

        if ($delta -ge $script:CAL_STEP) {
            $saw = $true
            $postMoveFlat = 0
            $noMoveBumps = 0
            $confirm = 0
            if ($null -eq $movePct) {
                $movePct = $pct
                Write-Cal ("  MOVE-POWER {0} = {1}% S={2} travel={3} Pot={4},{5}" -f `
                    $Ax, $movePct, $s, $travel, $t.PotA, $t.PotB) Green
            }
            if (($s - $peak) * $Dir -gt 0) { $peak = $s }
            $stillStart = Get-Date
            $lastS = $s
            Write-Cal ("  crawl S={0} travel={1} pct={2} Pot={3},{4} um=({5},{6})" -f `
                $s, $travel, $pct, $t.PotA, $t.PotB,
                $(if ($um) { Format-Um $um.Xum } else { '?' }),
                $(if ($um) { Format-Um $um.Yum } else { '?' }))
            continue
        }

        $quietNeed = if ($confirm -gt 0) { 600 } elseif ($saw) { $FlatMs } else { $SeekFlatMs }
        if (((Get-Date) - $stillStart).TotalMilliseconds -lt $quietNeed) {
            $lastS = $s
            continue
        }

        # ===== FLAT =====
        # Tras MOVE: S no avanza = LLEGÓ AL FINAL. Máx 2 +1 de stiction, luego TOPE.
        if ($saw) {
            $postMoveFlat++
            if ($postMoveFlat -le $maxPostMoveFlat -and $travel -lt $minCounts -and $pct -lt $PctMax) {
                # Un/dos +1 por si es stiction mid-path (no martillar)
                $pct = $pct + 1
                Write-Cal ("  post-MOVE flat#{0} stiction +1 → pct={1}% S={2} travel={3}" -f `
                    $postMoveFlat, $pct, $s, $travel) Yellow
                $stillStart = Get-Date
                $lastS = $s
                continue
            }
            # TOPE: congelar en movePct y confirmar
            $pct = if ($null -ne $movePct) { $movePct } else { $pct }
            $confirm++
            Write-Cal ("  TOPE detectado S={0} peak={1} travel={2} confirm={3}/{4} pct={5} (congelado)" -f `
                $s, $peak, $travel, $confirm, $confirmN, $pct) Cyan
            $stillStart = Get-Date
            if ($confirm -ge $confirmN) {
                Do-BrakeSoft $sp   # NO T@21 en el tope — deja libre el return
                $sFin = if (($peak - $s0) * $Dir -gt ($s - $s0) * $Dir) { $peak } else { $s }
                Write-Cal ("  DONE {0} S={1} peak={2} travel={3} move_pct={4} dir={5}" -f `
                    $Label, $sFin, $peak, $travel, $movePct, $Dir) Green
                return [pscustomobject]@{
                    S = $sFin; MovePct = $movePct; Peak = $peak
                    Travel = $travel; Dir = $Dir; Flipped = $false
                }
            }
            continue
        }

        # Aún no MOVE: seek +1 unitario
        $noMoveBumps++
        if ($pct -lt $PctMax) {
            $pct = $pct + 1
            Write-Cal ("  seek +1 → pct={0}% S={1} travel={2} Pot={3},{4}" -f `
                $pct, $s, $travel, $t.PotA, $t.PotB) Yellow
            $stillStart = Get-Date
            $lastS = $s
            continue
        }
        Do-BrakeSoft $sp
        throw ("HARDSTOP {0}: sin MOVE dir={1} hasta {2}% S={3}" -f $Label, $Dir, $pct, $s)
    }
    Do-BrakeSoft $sp
    throw ("HARDSTOP timeout {0}" -f $Label)
}

# Retorno / mínimo: G a Sabs (vence stiction de Y; F/A se traban ~85k).
# Luego 3 confirms flat + brake@21. Opcional re-zero.
function Return-AxisToSensor {
    param(
        $sp, [string]$Ax, [int]$STgt,
        [int]$Pct = 0, [int]$PctMax = 0,
        [int]$TimeoutSec = 180, [int]$TolStep = 2,
        [int]$ConfirmN = 0,
        [int]$FlatMs = 0,
        [switch]$ReZero,
        $DetectedMinS = $null
    )
    if ($Ax -eq 'X') {
        $Pct = [int]$script:CAL_CRUISE_X_MIN
        $PctMax = [int]$script:CAL_CRUISE_X_MAX
    } else {
        $Pct = [int]$script:CAL_CRUISE_Y_MIN
        $PctMax = [int]$script:CAL_CRUISE_Y_MAX
    }
    if ($ConfirmN -le 0) { $ConfirmN = [int]$script:CAL_CONFIRM_N }
    if ($FlatMs -le 0) { $FlatMs = [int]$script:CAL_FLAT_MS }
    $tol = $TolStep * $script:CAL_STEP
    # No aceptar "MIN" lejos del pedido (falso flat mid-travel, caso Y @67284 / X @13944).
    $nearTol = 10 * $script:CAL_STEP
    # Al volver al tope inferior tras MAX (STgt=0), aceptar stall físico real hasta ~50 flancos
    # sobre 0 (p.ej. S=1092..1428 por juego/desfase) si ya recorrió >=75% del retorno.
    $minEndTol = 50 * $script:CAL_STEP
    $minStopS = $null
    $pct = $Pct
    $t = Snap-Tele $sp 120 -Latest
    if (-not $t) { throw "RETURN $Ax sin tele" }
    $s = if ($Ax -eq 'X') { [int]$t.S1 } else { [int]$t.S2 }
    $s0 = $s
    Write-Cal ("RETURN/MIN {0} → S={1} via G+crawl + {2} confirms cruise={3}..{4} brake={5}" -f `
        $Ax, $STgt, $ConfirmN, $Pct, $PctMax, $script:CAL_BRAKE_PCT) Cyan
    Write-Cal ("  start S={0} pct={1}" -f $s, $pct)

    # Seek +1 si hace falta movimiento inicial
    if ([math]::Abs($s - $STgt) -gt $tol) {
        $sgn = Get-SensorCmdSign $s $STgt
        if ($sgn -eq 0) { $sgn = -1 }
        $other = if ($Ax -eq 'X') { 'Y' } else { 'X' }
        Lock-Axis $sp $other 'RETURN'
        $moved = $false
        $s2 = $s
        while ($pct -le $PctMax) {
            Drive-AxisA $sp $Ax ($sgn * $pct)
            Start-Sleep -Milliseconds 120
            $t = Snap-Tele $sp 80 -Latest
            $s2 = if ($t) { if ($Ax -eq 'X') { [int]$t.S1 } else { [int]$t.S2 } } else { $s }
            if ([math]::Abs($s2 - $s) -ge $script:CAL_STEP) {
                $moved = $true
                Write-Cal ("  MOVE-POWER {0} return = {1}% S={2}" -f $Ax, $pct, $s2) Green
                break
            }
            if ($pct -ge $PctMax) { break }
            $pct++
            Write-Cal ("  return seek +1 → pct={0}%" -f $pct) Yellow
        }
        if (-not $moved) { $pct = $PctMax }
        Do-BrakeSoft $sp
        Lock-Axis $sp $other

        $sgn = Get-SensorCmdSign $s2 $STgt
        if ($sgn -eq 0) { $sgn = -1 }
        $gPot = $sgn * $pct
        Write-Cal ("  G {0} pot={1} → Sabs={2} (lock {3})" -f $Ax, $gPot, $STgt, $other) Cyan
        [void](Fire-G $sp $Ax $gPot $STgt ([int]($TimeoutSec * 1000)))
        $t = Snap-Tele $sp 200 -Latest
        $s = if ($t) { if ($Ax -eq 'X') { [int]$t.S1 } else { [int]$t.S2 } } else { $s2 }
        if ([math]::Abs($s - $STgt) -gt (30 * $script:CAL_STEP)) {
            Write-Cal ("  G incomplete S={0} — retry G @{1}%" -f $s, $PctMax) Yellow
            $sgn = Get-SensorCmdSign $s $STgt
            if ($sgn -eq 0) { $sgn = -1 }
            [void](Fire-G $sp $Ax ($sgn * $PctMax) $STgt ([int]($TimeoutSec * 1000)))
            $t = Snap-Tele $sp 200 -Latest
            $s = if ($t) { if ($Ax -eq 'X') { [int]$t.S1 } else { [int]$t.S2 } } else { $s }
        }
        Write-Cal ("  post-G S={0} travelDown={1}" -f $s, ($s0 - $s))

        # Fallback: G se quedó alto → crawl continuo A hacia STgt (idle locked).
        if ([math]::Abs($s - $STgt) -gt $nearTol) {
            Write-Cal ("  FALLBACK crawl A → S={0} (G quedó lejos)" -f $STgt) Yellow
            $pct = $PctMax
            $tCrawl0 = Get-Date
            $lastS = $s
            $stallN = 0
            while (((Get-Date) - $tCrawl0).TotalSeconds -lt $TimeoutSec) {
                $sgn = Get-SensorCmdSign $s $STgt
                if ($sgn -eq 0) { break }
                Drive-AxisA $sp $Ax ($sgn * $pct)
                Start-Sleep -Milliseconds 80
                $t = Snap-Tele $sp 60 -Latest
                if (-not $t) { continue }
                $s = if ($Ax -eq 'X') { [int]$t.S1 } else { [int]$t.S2 }
                if ([math]::Abs($s - $STgt) -le $nearTol) {
                    Write-Cal ("  crawl near tgt S={0}" -f $s) Green
                    break
                }
                if ([math]::Abs($s - $lastS) -lt $script:CAL_STEP) {
                    $stallN++
                    if ($stallN -ge 15) {
                        if ($STgt -eq 0 -and $s -le $minEndTol -and ($s0 -le $minEndTol -or ($s0 - $s) -ge (0.75 * $s0))) {
                            $minStopS = $s
                            Write-Cal ("  TOPE MIN físico detectado en S={0} (+{1} flancos sobre 0; travelDown={2})" -f `
                                $s, [int][math]::Round($s / $script:CAL_STEP), ($s0 - $s)) Green
                            break
                        }
                        Write-Cal ("  crawl STALL S={0} (faltan {1}) — abort RETURN" -f `
                            $s, [math]::Abs($s - $STgt)) Red
                        Do-BrakeSoft $sp
                        throw ("RETURN {0}: crawl stall S={1} tgt={2} (falso min rechazado)" -f $Ax, $s, $STgt)
                    }
                } else {
                    $stallN = 0
                    $lastS = $s
                }
            }
            Do-BrakeSoft $sp
            Lock-Axis $sp $other
            Write-Cal ("  post-crawl S={0} travelDown={1}" -f $s, ($s0 - $s))
        }
    }

    $other = if ($Ax -eq 'X') { 'Y' } else { 'X' }
    $confirmRef = if ($null -ne $minStopS) { [int]$minStopS } else { $STgt }
    # 3 confirms SOLO cerca del pedido (o del tope MIN físico detectado) — sin patadas A (rebote Y).
    if ([math]::Abs($s - $confirmRef) -gt $nearTol) {
        Do-BrakeSoft $sp
        throw ("RETURN {0}: lejos de tgt antes de confirm S={1} tgt={2}" -f $Ax, $s, $confirmRef)
    }

    $confirm = 0
    $peak = $s
    $tConfirm0 = Get-Date
    while ($confirm -lt $ConfirmN -and (((Get-Date) - $tConfirm0).TotalSeconds -lt 60)) {
        Do-BrakeSoft $sp
        Lock-Axis $sp $other
        $t = Snap-Tele $sp $FlatMs -Latest
        if (-not $t) { continue }
        $s = if ($Ax -eq 'X') { [int]$t.S1 } else { [int]$t.S2 }
        if ($s -lt $peak) { $peak = $s }
        if ([math]::Abs($s - $confirmRef) -gt $nearTol) {
            Write-Cal ("  confirm abort: S={0} salió de near-tgt" -f $s) Yellow
            break
        }
        $confirm++
        Write-Cal ("  MIN flat S={0} confirm={1}/{2} (hold/B, no A kick)" -f `
            $s, $confirm, $ConfirmN) Cyan
    }
    Do-BrakeSoft $sp
    Lock-Axis $sp $other
    $t = Snap-Tele $sp 200 -Latest
    $s = if ($t) { if ($Ax -eq 'X') { [int]$t.S1 } else { [int]$t.S2 } } else { $s }
    if ($confirm -lt $ConfirmN -or [math]::Abs($s - $confirmRef) -gt $nearTol) {
        throw ("RETURN {0}: MIN no validado S={1} tgt={2} confirms={3}/{4}" -f `
            $Ax, $s, $confirmRef, $confirm, $ConfirmN)
    }
    Write-Cal ("  DONE MIN {0} S={1} peakMin={2} (3 confirms)" -f $Ax, $s, $peak) Green
    if ($DetectedMinS -is [ref]) {
        $DetectedMinS.Value = if ($null -ne $minStopS) { [int]$s } else { 0 }
    }
    if ($ReZero -or $STgt -eq 0) {
        if ([math]::Abs($s - $confirmRef) -gt $nearTol) {
            throw ("RETURN {0}: refuse re-ZERO lejos S={1} tgt={2}" -f $Ax, $s, $confirmRef)
        }
        Write-Cal ("  re-ZERO en mínimo mecánico S={0}" -f $s) Cyan
        try { $sp.DiscardInBuffer() } catch {}
        if ($Ax -eq 'X') { $sp.WriteLine('x_zero') } else { $sp.WriteLine('y_zero') }
        Start-Sleep -Milliseconds 100
        try { $sp.DiscardInBuffer() } catch {}
        $t = Snap-Tele $sp 250 -Latest
        $s = if ($t) { if ($Ax -eq 'X') { [int]$t.S1 } else { [int]$t.S2 } } else { 0 }
        Write-Cal ("  post-zero {0} S={1}" -f $Ax, $s) Green
    }
    return $s
}

$sp = $null
try {
    $c = Read-Cal
    Assert-SenseSet $c 'cal_pid'
    Set-CalProp $c 'sense_x' 1
    Set-CalProp $c 'sense_y' ([int]-1)
    Set-CalProp $c 'sense_set' $true
    Save-Cal $c

    Write-Cal '################################################' Magenta
    Write-Cal '#  CAL v5 PID — Fase1 + Fase2 + Fase3         #' Magenta
    Write-Cal '################################################' Magenta
    Log-Progress 'START cal_pid Phase1+2+3'

    $sp = Open-CalPort $Port
    Do-Brake $sp
    Leave-Reset $sp
    Apply-SenseInv $sp $c

    # Serie µm desde el primer sample (Fase1+2+3) — no solo Fase3
    $umCsv = Join-Path $PSScriptRoot 'um_samples.csv'
    $script:UmCal = $c
    Start-UmLog $umCsv
    Write-Cal ("UmLog activo → {0}" -f $umCsv) Cyan

    # ---------- 0) HOME mínimo mecánico ----------
    if (-not $SkipHome) {
        Write-Cal '======== [0] HOME → tope mínimo (Sensor↓) ========' Cyan
        Lock-Axis $sp 'Y' 'HOME-X'
        [void](Find-HardStop-Dir $sp 'X' -1 'X_min' -FlatMs $StillMs -MinEdges 0)
        Lock-Axis $sp 'X' 'HOME-Y'
        [void](Find-HardStop-Dir $sp 'Y' -1 'Y_min' -FlatMs $StillMs -MinEdges 0)
        Do-ZeroSensors $sp
        Apply-SenseInv $sp $c   # I otra vez: reset borra sentido
        $t = Snap-Tele $sp 300
        Write-Cal ("HOME+ZERO S=({0},{1})" -f $t.S1, $t.S2) Green
        Log-Progress ("HOME S=({0},{1})" -f $t.S1, $t.S2)
    }

    # ---------- 1) FASE 1 ----------
    if (-not $SkipPhase1) {
        Write-Cal '======== [1] FASE1 origen + max X/Y ========' Cyan
        if ($SkipHome) {
            Write-Cal 'SkipHome: ZERO en pose actual (= 0,0 BL que posicionaste)' Cyan
            Do-ZeroSensors $sp
            Apply-SenseInv $sp $c   # I otra vez tras reset del zero
        }
        $t0 = Snap-Tele $sp 400
        if (-not $t0) { throw 'Sin telemetria Fase1' }
        Set-CalProp $c 's1_ini' ([int]$t0.S1)
        Set-CalProp $c 's2_ini' ([int]$t0.S2)
        Set-CalProp $c 'origin_s1' ([int]$t0.S1)
        Set-CalProp $c 'origin_s2' ([int]$t0.S2)
        Set-CalProp $c 's1_fin' $null
        Set-CalProp $c 's2_fin' $null
        Set-CalProp $c 'origin_set' $true
        Set-CalProp $c 'origin' 'bottom-left'
        Set-CalProp $c 'origin_session' ((Get-Date).ToString('s'))
        Set-CalProp $c 'phase1_done' $false
        Set-CalProp $c 'phase2_done' $false
        Set-CalProp $c 'phase2b_done' $false
        Save-Cal $c
        Write-Cal ("ORIGIN 0,0 = S({0},{1})" -f $c.s1_ini, $c.s2_ini) Green

        # --- Eje X (Y bloqueado) ---
        Write-Cal '======== Fase1-X (Y LOCK) ========' Magenta
        Lock-Axis $sp 'Y' 'Fase1-X'
        $hx = Find-HardStop-Dir $sp 'X' 1 'X_fin' -FlatMs $StillMs -MinEdges 40
        $c.s1_fin = [int]$hx.S
        if ($c.s1_fin -le $c.s1_ini) { throw 'X fin<=ini' }
        Set-CalProp $c 's1_fin' $c.s1_fin
        $mx = Clamp-MotorPct ([int]$hx.MovePct) 'X'
        Set-CalProp $c 'move_pct_x' $mx
        $sp.WriteLine('x_final'); Start-Sleep -Milliseconds 40
        Write-Cal ("x_final armado @ S1={0} (~{1} flancos)" -f $c.s1_fin, [int][math]::Round($c.s1_fin / $script:CAL_STEP)) Green
        Save-Cal $c
        Lock-Axis $sp 'Y' 'RETURN-X'
        Write-Cal ("RETURN/MIN X @ {0}% — 3 confirms; Y locked" -f $mx) Cyan
        $minX = 0
        [void](Return-AxisToSensor $sp 'X' 0 -ReZero -DetectedMinS ([ref]$minX))
        $spanX = if ($minX -gt 0 -and ([int]$hx.S - $minX) -gt 0) { [int]$hx.S - $minX } elseif ([int]$hx.Travel -gt 0) { [int]$hx.Travel } else { [int]$hx.S }
        if ($minX -gt 0) { Write-Cal ("X span ajustado por tope MIN={0}: {1} − {0} = {2}" -f $minX, $hx.S, $spanX) Yellow }
        Do-BrakeSoft $sp
        Lock-Axis $sp 'Y' 'post-X'
        $tZ = Snap-Tele $sp 250 -Latest
        Write-Cal ("post-X lock check S1={0} S2={1} (S2 debe ~0)" -f $tZ.S1, $tZ.S2)
        if ([int]$tZ.S2 -gt (20 * $script:CAL_STEP)) {
            throw ("Y se movió durante cal X: S2={0} — abort" -f $tZ.S2)
        }
        Set-CalProp $c 's1_ini' ([int]$tZ.S1)
        Set-CalProp $c 'origin_s1' ([int]$tZ.S1)
        Set-CalProp $c 's1_fin' $spanX
        Save-Cal $c

        # --- Eje Y (X bloqueado) ---
        Write-Cal '======== Fase1-Y (X LOCK) ========' Magenta
        Lock-Axis $sp 'X' 'Fase1-Y'
        $hy = Find-HardStop-Dir $sp 'Y' 1 'Y_fin' -FlatMs $StillMs -MinEdges 40
        $c.s2_fin = [int]$hy.S
        if ($c.s2_fin -le $c.s2_ini) { throw 'Y fin<=ini' }
        Set-CalProp $c 's2_fin' $c.s2_fin
        $my = Clamp-MotorPct ([int]$hy.MovePct) 'Y'
        Set-CalProp $c 'move_pct_y' $my
        $sp.WriteLine('y_final'); Start-Sleep -Milliseconds 40
        Write-Cal ("y_final armado @ S2={0} (~{1} flancos)" -f $c.s2_fin, [int][math]::Round($c.s2_fin / $script:CAL_STEP)) Green
        Save-Cal $c
        Lock-Axis $sp 'X' 'RETURN-Y'
        Write-Cal ("RETURN/MIN Y @ {0}% — 3 confirms; X locked" -f $my) Cyan
        $minY = 0
        [void](Return-AxisToSensor $sp 'Y' 0 -ReZero -DetectedMinS ([ref]$minY))
        $spanY = if ($minY -gt 0 -and ([int]$hy.S - $minY) -gt 0) { [int]$hy.S - $minY } elseif ([int]$hy.Travel -gt 0) { [int]$hy.Travel } else { [int]$hy.S }
        if ($minY -gt 0) { Write-Cal ("Y span ajustado por tope MIN={0}: {1} − {0} = {2}" -f $minY, $hy.S, $spanY) Yellow }
        Do-BrakeSoft $sp
        Lock-Axis $sp 'X' 'post-Y'
        $tZ = Snap-Tele $sp 250 -Latest
        Write-Cal ("post-Y lock check S1={0} S2={1}" -f $tZ.S1, $tZ.S2)
        if ([int]$tZ.S1 -gt (20 * $script:CAL_STEP)) {
            throw ("X se movió durante cal Y: S1={0} — abort" -f $tZ.S1)
        }
        Set-CalProp $c 's2_ini' ([int]$tZ.S2)
        Set-CalProp $c 'origin_s2' ([int]$tZ.S2)
        Set-CalProp $c 's2_fin' $spanY
        Do-BrakeSoft $sp
        Set-CalProp $c 'phase1_done' $true
        Set-CalProp $c 'crawl_pct' $CrawlPct
        Set-CalProp $c 'cruise_pct_x' $mx
        Set-CalProp $c 'cruise_pct_y' $my
        Set-CalProp $c 'brake_pct' $script:CAL_BRAKE_PCT
        Set-CalProp $c 's1_ini' 0
        Set-CalProp $c 's2_ini' 0
        Set-CalProp $c 's1_fin' $spanX
        Set-CalProp $c 's2_fin' $spanY
        Save-Cal $c
        Write-Cal ("FASE1 OK  X=0..{0}  Y=0..{1}  cruise X={2} Y={3} brake={4}" -f `
            $c.s1_fin, $c.s2_fin, $mx, $my, $script:CAL_BRAKE_PCT) Green
        Log-Progress ("PHASE1 OK s1={0}..{1} s2={2}..{3}" -f $c.s1_ini, $c.s1_fin, $c.s2_ini, $c.s2_fin)
    } else {
        $c = Read-Cal
        if (-not $c.phase1_done) { throw 'SkipPhase1 pero phase1_done=false' }
        Write-Cal 'Skip Fase1 — usando cal.json' Yellow
    }

    # ---------- 2) FASE 2 derive + grid ----------
    Write-Cal '======== [2] FASE2 derive + grid ========' Cyan
    $c = Read-Cal
    $c = Complete-Phase2FromPhase1 $c 'derive_phase1_pid'
    $c = Build-WorkspaceGrid $c
    Save-Cal $c
    Show-CalModel $c
    Write-Cal ("FASE2 OK  um/flanco X={0} Y={1}" -f $c.um_per_flanco_x, $c.um_per_flanco_y) Green
    Log-Progress ("PHASE2 OK um_flanco=({0},{1})" -f $c.um_per_flanco_x, $c.um_per_flanco_y)
    $script:UmCal = $c   # actualizar escala del CSV tras derive

    # Re-armar I tras posibles resets de estado
    Leave-Reset $sp
    Apply-SenseInv $sp $c

    # ---------- 3) FASE 3 cuadrado PID (N vueltas) ----------
    if (-not $SkipPhase3) {
        if ($SquareLoops -lt 1) { $SquareLoops = 1 }
        Write-Cal ("======== [3] FASE3 cuadrado 1 cm × {0} vueltas ========" -f $SquareLoops) Cyan
        if ($TolUm -le 0) { $TolUm = [double]$script:CAL_TOL_UM_FLOOR }
        Write-Cal ("tol = ±{0} um  travel=({1},{2}) mm" -f `
            (Format-Um $TolUm), $script:CAL_X_MM, $script:CAL_Y_MM) Yellow

        $cx = [double]$c.x_mm_max / 2.0
        $cy = [double]$c.y_mm_max / 2.0
        $h = ($SqUm / 1000.0) / 2.0
        $P1 = @{
            Xmm = [math]::Round($cx - $h, 3)
            Ymm = [math]::Round($cy - $h, 3)
            Xum = [int](($cx - $h) * 1000)
            Yum = [int](($cy - $h) * 1000)
        }
        Write-Cal ("P1 pedido=({0},{1}) um  lado={2} um  tol=±{3}" -f `
            (Format-Um $P1.Xum), (Format-Um $P1.Yum), (Format-Um $SqUm), (Format-Um $TolUm))

        $script:UmCal = $c
        Write-Cal ("UmLog continúa → {0} (n={1})" -f (Join-Path $PSScriptRoot 'um_samples.csv'), [int]$script:UmN) Cyan

        $errCsv = Join-Path $PSScriptRoot 'fase3_errors.csv'
        $errLines = New-Object System.Collections.Generic.List[string]
        $errLines.Add('loop,tramo,ok,dir_ok,err_along_um,err_cross_um,err_x_um,err_y_um,dx_um,dy_um,corner_x_um,corner_y_um,s1,s2,pedido_um')

        $legs = @(
            @{ Name = 'P2'; Axis = 'Y'; Sign = 1;  Tramo = '+Y' },
            @{ Name = 'P3'; Axis = 'X'; Sign = 1;  Tramo = '+X' },
            @{ Name = 'P4'; Axis = 'Y'; Sign = -1; Tramo = '-Y' },
            @{ Name = 'P1c'; Axis = 'X'; Sign = -1; Tramo = '-X' }
        )

        $allOk = $true
        $nFuera = 0
        $nLegs = 0

        for ($loop = 1; $loop -le $SquareLoops; $loop++) {
            Write-Cal ("######## VUELTA {0}/{1} ########" -f $loop, $SquareLoops) Magenta

            Write-Cal (">>> [{0}] P1 absoluto PID <<<" -f $loop) Yellow
            [void](Move-AbsMm $sp $c ([double]$P1.Xmm) ([double]$P1.Ymm) -Pct 16 -AxisByAxis)
            Do-BrakeSoft $sp
            $t = Snap-Tele $sp 250 -Latest
            $um = Get-UmFromSensor $c $t.S1 $t.S2
            $e1x = [math]::Round([double]$um.Xum - [double]$P1.Xum, 1)
            $e1y = [math]::Round([double]$um.Yum - [double]$P1.Yum, 1)
            $p1Ok = ([math]::Abs($e1x) -le $TolUm) -and ([math]::Abs($e1y) -le $TolUm)
            $nLegs++
            if (-not $p1Ok) { $allOk = $false; $nFuera++ }
            Write-Cal ("P1[{0}] med=({1},{2}) err_vec=({3},{4}) [{5}]" -f `
                $loop, (Format-Um $um.Xum), (Format-Um $um.Yum), $e1x, $e1y,
                $(if ($p1Ok) { 'OK' } else { 'FUERA' }))
            Log-Progress ("P1 loop={0} err=({1},{2}) ok={3}" -f $loop, $e1x, $e1y, $p1Ok)
            $fmt = { param($v) ([double]$v).ToString('0.###', [Globalization.CultureInfo]::InvariantCulture) }
            $errLines.Add(('{0},P1,{1},1,{2},{3},{2},{3},0,0,{4},{5},{6},{7},{8}' -f `
                $loop, $(if ($p1Ok) { '1' } else { '0' }),
                (& $fmt $e1x), (& $fmt $e1y),
                (& $fmt $um.Xum), (& $fmt $um.Yum), $t.S1, $t.S2, (& $fmt $SqUm)))

            foreach ($leg in $legs) {
                Write-Cal ("======== [{0}/{1}] {2} lado {3} = {4} um ========" -f `
                    $loop, $SquareLoops, $leg.Name, $leg.Tramo, (Format-Um $SqUm)) Cyan
                Write-Cal '>>> MIRA LA PLATINA <<<' Yellow
                $p = Move-SquareLeg $sp $c $leg.Axis $leg.Sign $SqUm -Pct 16 -TolUm $TolUm
                Do-BrakeSoft $sp
                $nLegs++
                if (-not $p.Ok100) { $allOk = $false; $nFuera++ }
                $ex = [math]::Round([double]$p.ErrAlong, 1)
                $ey = [math]::Round([double]$p.ErrCross, 1)
                # err cartesianos aproximados según eje
                $errX = 0.0; $errY = 0.0
                if ($leg.Axis -eq 'X') { $errX = [double]$p.ErrAlong; $errY = [double]$p.ErrCross }
                else { $errY = [double]$p.ErrAlong; $errX = [double]$p.ErrCross }
                Write-Cal ("{0}[{1}] vec=({2},{3}) err_along={4} err_cross={5} dir={6} [{7}] corner=({8},{9})" -f `
                    $leg.Tramo, $loop, (Format-Um $p.DX), (Format-Um $p.DY),
                    (Format-Um $p.ErrAlong), (Format-Um $p.ErrCross),
                    $(if ($p.DirOk) { 'OK' } else { 'INV' }),
                    $(if ($p.Ok100) { 'OK' } else { 'FUERA' }),
                    (Format-Um $p.Xum), (Format-Um $p.Yum))
                Log-Progress ("{0} loop={1} along={2} cross={3} ok={4}" -f `
                    $leg.Tramo, $loop, $p.ErrAlong, $p.ErrCross, $p.Ok100)
                $s1e = if ($p.S1 -is [Array]) { [int]$p.S1[0] } else { [int]$p.S1 }
                $s2e = if ($p.S1 -is [Array]) { [int]$p.S1[1] } else { 0 }
                $fmt = { param($v) ([double]$v).ToString('0.###', [Globalization.CultureInfo]::InvariantCulture) }
                $errLines.Add(('{0},{1},{2},{3},{4},{5},{6},{7},{8},{9},{10},{11},{12},{13},{14}' -f `
                    $loop, $leg.Tramo,
                    $(if ($p.Ok100) { '1' } else { '0' }),
                    $(if ($p.DirOk) { '1' } else { '0' }),
                    (& $fmt $p.ErrAlong), (& $fmt $p.ErrCross),
                    (& $fmt $errX), (& $fmt $errY),
                    (& $fmt $p.DX), (& $fmt $p.DY),
                    (& $fmt $p.Xum), (& $fmt $p.Yum),
                    $s1e, $s2e, (& $fmt $SqUm))
                )
            }
        }

        [IO.File]::WriteAllLines($errCsv, $errLines, (New-Object System.Text.UTF8Encoding $false))
        Write-Cal ("Errores guardados → {0}  (n={1} filas)" -f $errCsv, ($errLines.Count - 1)) Cyan

        # Resumen control
        $along = @()
        $cross = @()
        foreach ($line in ($errLines | Select-Object -Skip 1)) {
            $p = $line.Split(',')
            if ($p.Count -lt 6) { continue }
            if ($p[1] -eq 'P1') { continue }
            $along += [double]::Parse($p[4], [Globalization.CultureInfo]::InvariantCulture)
            $cross += [double]::Parse($p[5], [Globalization.CultureInfo]::InvariantCulture)
        }
        if ($along.Count -gt 0) {
            $absA = $along | ForEach-Object { [math]::Abs($_) }
            $absC = $cross | ForEach-Object { [math]::Abs($_) }
            $meanA = ($absA | Measure-Object -Average).Average
            $maxA = ($absA | Measure-Object -Maximum).Maximum
            $meanC = ($absC | Measure-Object -Average).Average
            $maxC = ($absC | Measure-Object -Maximum).Maximum
            $pctOk = [math]::Round(100.0 * ($nLegs - $nFuera) / [math]::Max(1, $nLegs), 1)
            Write-Cal ("RESUMEN {0} vueltas: OK={1}/{2} ({3}%)  |along| mean={4} max={5}  |cross| mean={6} max={7}  tol=±{8}" -f `
                $SquareLoops, ($nLegs - $nFuera), $nLegs, $pctOk,
                (Format-Um $meanA), (Format-Um $maxA),
                (Format-Um $meanC), (Format-Um $maxC),
                (Format-Um $TolUm)) Green
            Log-Progress ("RESUMEN loops={0} ok={1}/{2} meanAlong={3} maxAlong={4} meanCross={5} maxCross={6}" -f `
                $SquareLoops, ($nLegs - $nFuera), $nLegs, $meanA, $maxA, $meanC, $maxC)
        }

        Do-BrakeSoft $sp
        if ($allOk) {
            Write-Cal ("FASE3 OK — {0}× cuadrado tol=±{1} um" -f $SquareLoops, (Format-Um $TolUm)) Green
            Log-Progress 'PHASE3 OK'
            exit 0
        } else {
            Write-Cal ("FASE3 PARTIAL — {0} fuera de ±{1} um (ver fase3_errors.csv)" -f $nFuera, (Format-Um $TolUm)) Yellow
            Log-Progress 'PHASE3 PARTIAL'
            exit 2
        }
    } else {
        Write-Cal 'Skip Fase3' Yellow
        Log-Progress 'PHASE3 SKIPPED'
    }
} catch {
    try { if ($sp) { Do-Brake $sp } } catch {}
    Write-Cal ("ERROR: {0}" -f $_) Red
    Log-Progress ("ERROR {0}" -f $_)
    exit 1
} finally {
    try { if ($sp) { Do-Brake $sp } } catch {}
    try {
        $nUm = Stop-UmLog
        Write-Cal ("UmLog cerrado: {0} muestras → um_samples.csv" -f $nUm) Cyan
    } catch {}
    try { if ($sp -and $sp.IsOpen) { $sp.Close() }; if ($sp) { $sp.Dispose() } } catch {}
}
