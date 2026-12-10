# Calibracion absoluta — procedimiento fijado
#
# FASE 1 (NO cazar minimos):
#   1) Origen = pose ACTUAL (snapshot Sensor → s*_ini = absolute 0)
#   2) Crawl X+ hasta hard-stop (Sensor plano, sin mas variacion) → s1_fin
#   3) Volver a origen
#   4) Crawl Y+ hasta hard-stop → s2_fin
#   5) Volver a origen
#
# FASE 2 — solo despues de ambos max bloqueados:
#   -Derive / -Phase2 / -ProbeMm
#
#   .\cal_abs.ps1 -Phase1
#   .\cal_abs.ps1 -Derive
#   .\cal_abs.ps1 -Phase2
#   .\cal_abs.ps1 -GoAbs -Xmm 30 -Ymm 25
#   .\cal_abs.ps1 -Show | -Brake
param(
    [string]$Port = "COM4",
    [ValidateSet('X','Y','Both')]$Axis = 'Both',
    [switch]$Phase1,
    [switch]$Phase2,
    [switch]$Derive,
    [switch]$Calibrate,           # Phase1 + Derive in ONE COM4 hold (no mid reconnect)
    [double]$ProbeMm = 0,
    [switch]$Show,
    [switch]$Brake,
    [switch]$GoAbs,
    [double]$Xmm = [double]::NaN,
    [double]$Ymm = [double]::NaN,
    [switch]$DeltaMm,
    [double]$Dxmm = 0,
    [double]$Dymm = 0,
    [int]$CrawlPct = 15,          # minimum-effort default (user mandate)
    [int]$CrawlPctMax = 20,       # final-approach only (reject friction false-max)
    [int]$StillMs = 1100,         # flat confirm (mitad de 2200)
    [int]$ConfirmBumps = 3,       # 3 confirmaciones (antes 4)
    [int]$SampleMs = 50,
    [int]$MaxPhase1Min = 10,
    [int]$SenseN = 25,
    [int]$SensePct = 15,          # F / pulses also 15%
    [int]$SensePctMax = 18        # stuck-only ceiling
)
if ($Calibrate) { $Phase1 = $true; $Derive = $true }

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot 'cal_lib.ps1')

# ---------- FASE 1 helpers ----------
# Crawl Sensor-UP until true hard-stop: flat while still commanding, then bump %
# and require flat again. Early 300 ms stalls are NOT accepted as fin.
function Find-Max-HardStop($sp, [string]$Ax, [string]$Label) {
    $wantUp = 1
    # v5: tras Apply-SenseInv, +cmd = Sensor↑. No Get-PinSign (sense_y=-1 + inv = doble).
    $pin = 1
    $pct = $CrawlPct
    # Final-approach ladder: 15 → 18 → 20. False max at 15% friction must resume when 18/20 moves Sensor.
    $finalLadder = @(
        [math]::Max($CrawlPct, 15),
        [math]::Min($CrawlPctMax, 18),
        [math]::Min($CrawlPctMax, 20),
        [math]::Min($CrawlPctMax, 20)
    )
    while ($finalLadder.Count -lt $ConfirmBumps) { $finalLadder += [math]::Min($CrawlPctMax, 20) }
    Write-Host ""
    Write-Host ("FASE1 {0}: +crawl pin=+1 (post-I Sensor↑) cruise={1}% final={2}-{3}%, flat>={4} ms x{5} confirm" -f `
        $Label, $CrawlPct, 18, $CrawlPctMax, $StillMs, $ConfirmBumps) -ForegroundColor Cyan

    $lastS = $null
    $sFloor = $null   # Sensor at crawl start; regress below → STOP
    $peakS = $null    # highest Sensor seen — fin must be at/near peak
    $stillStart = $null
    $t0 = Get-Date
    $reported = -1
    $sawMotion = $false
    $confirmRound = 0
    $regressHits = 0
    while (((Get-Date) - $t0).TotalMinutes -lt $MaxPhase1Min) {
        $px = 0; $py = 0
        if ($Ax -eq 'X') { $px = $pin * $pct } else { $py = $pin * $pct }
        # Re-assert A every sample: clears 300 ms stall guard on slow crawls.
        $sp.WriteLine("A,$px,$py")
        Start-Sleep -Milliseconds $SampleMs
        $t = Snap-Tele $sp ([math]::Max(40, $SampleMs))
        if (-not $t) { continue }
        $s = if ($Ax -eq 'X') { $t.S1 } else { $t.S2 }

        if ($null -eq $lastS) {
            $lastS = $s; $sFloor = $s; $peakS = $s; $stillStart = Get-Date
            Write-Host ("  crawl start S={0} floor/min={0} pin={1}" -f $s, $pin)
            continue
        }
        if ($s -gt $peakS) { $peakS = $s }

        # STOP if Sensor regresses toward/into min while commanding free/max sense.
        if ($s -lt ($sFloor - (2 * $script:CAL_STEP))) {
            Do-Brake $sp
            throw ("FASE1 {0}: REGRESS into min S={1} < floor={2} while pin={3} — STOP (fix sense/wiring)" -f `
                $Label, $s, $sFloor, $pin)
        }
        if (($s - $lastS) * $wantUp -lt 0) {
            $regressHits++
            if ($regressHits -ge 8) {
                Do-Brake $sp
                throw ("FASE1 {0}: repeated Sensor regress toward min (S={1}) while commanding free — STOP" -f $Label, $s)
            }
        } else {
            $regressHits = 0
        }

        if ($s -eq $lastS) {
            $quiet = ((Get-Date) - $stillStart).TotalMilliseconds
            if ($quiet -ge $StillMs -and $sawMotion) {
                if ($confirmRound -lt $ConfirmBumps) {
                    $pct = [int]$finalLadder[$confirmRound]
                    $confirmRound++
                    Write-Host ("  candidate S={0} — final-approach @ {1}% confirm {2}/{3} (reject friction stall)" -f `
                        $s, $pct, $confirmRound, $ConfirmBumps)
                    $stillStart = Get-Date
                    continue
                }
                # Flat through cruise + 18/20% confirms while still commanding → true hard stop.
                Do-Brake $sp
                Start-Sleep -Milliseconds 200
                $t = Snap-Tele $sp 500
                $s = if ($Ax -eq 'X') { $t.S1 } else { $t.S2 }
                Write-Host ("  => TRUE HARD STOP {0}  Sensor={1}  peak={2}  (flat @ {3}% confirms)" -f `
                    $Label, $s, $peakS, $pct) -ForegroundColor Green
                return $s
            }
        } else {
            # Any Sensor change resets confirm — friction "false max" must resume crawl at 15%.
            if (($s - $lastS) * $wantUp -gt 0) {
                $sawMotion = $true
                if ($confirmRound -gt 0) {
                    Write-Host ("  Sensor advanced S={0} during confirm — NOT max, resume cruise {1}%" -f $s, $CrawlPct)
                }
                $confirmRound = 0
                $pct = $CrawlPct
            }
            if (($s - $reported) -ge (10 * $script:CAL_STEP) -or ($reported - $s) -ge (10 * $script:CAL_STEP)) {
                Write-Host ("  crawl S={0} pct={1}" -f $s, $pct)
                $reported = $s
            }
            $lastS = $s
            $stillStart = Get-Date
        }
    }
    Do-Brake $sp
    if (-not $sawMotion) {
        throw ("FASE1 {0}: sin movimiento hacia max. Comprueba polaridad/alimentacion/Hall." -f $Label)
    }
    throw ("FASE1 timeout en {0} (Sensor nunca quedo plano en el max)" -f $Label)
}

# Restore absolute origin (s*_ini). Ini is LOCKED — never re-anchor on mid-travel stick.
# Approach from above with sticky-aware Move-ToSensor; accept only near target.
function Return-ToOrigin($sp, $c, [string]$Which = 'Both') {
    Write-Host ("RETURN ORIGIN (S1={0} S2={1}) [{2}]" -f $c.s1_ini, $c.s2_ini, $Which) -ForegroundColor Cyan
    $t = Snap-Tele $sp 300
    if (-not $t) { throw "Sin telemetria en Return-ToOrigin" }
    $tol = 4 * $script:CAL_STEP
    $senseN = if ($SenseN) { [int]$SenseN } else { 25 }
    $doX = ($Which -eq 'Both' -or $Which -eq 'X')
    $doY = ($Which -eq 'Both' -or $Which -eq 'Y')

    # Pulsed A toward locked min: X slips under sustained A, so brake every pulse.
    function Pulse-TowardIni($sp, [string]$Ax, [int]$Ini, [int]$WantUp, [int]$Pct, [int]$PulseMs, [int]$TimeoutSec) {
        # post-I: WantUp +1/-1 es el signo de cmd directo
        $pin = if ($WantUp -ge 0) { 1 } else { -1 }
        $t0 = Get-Date
        $reported = -1
        while (((Get-Date) - $t0).TotalSeconds -lt $TimeoutSec) {
            $t = Snap-Tele $sp 80
            if (-not $t) { continue }
            $s = if ($Ax -eq 'X') { $t.S1 } else { $t.S2 }
            $remain = ($Ini - $s) * $WantUp
            if ($remain -le $script:CAL_STEP) { Do-Brake $sp; return $t }
            # Hold pot at mandate % (15); shorten pulse ms near target instead of dropping %.
            $usePct = $Pct
            $useMs = $PulseMs
            if ($remain -lt (40 * $script:CAL_STEP)) { $useMs = [math]::Min($useMs, 35) }
            if ($remain -lt (15 * $script:CAL_STEP)) { $useMs = [math]::Min($useMs, 25) }
            $px = 0; $py = 0
            if ($Ax -eq 'X') { $px = $pin * $usePct } else { $py = $pin * $usePct }
            $sp.WriteLine("A,$px,$py")
            Start-Sleep -Milliseconds $useMs
            Do-Brake $sp
            Start-Sleep -Milliseconds 40
            $t2 = Snap-Tele $sp 60
            if ($t2) {
                $s2 = if ($Ax -eq 'X') { $t2.S1 } else { $t2.S2 }
                # Past target: stop (caller may recover opposite).
                if (($Ini - $s2) * $WantUp -lt 0) { return $t2 }
                if ([math]::Abs($s2 - $reported) -ge (10 * $script:CAL_STEP)) {
                    Write-Host ("  pulse {0} S={1} remain={2} pct={3}" -f $Ax, $s2, (($Ini - $s2) * $WantUp), $usePct)
                    $reported = $s2
                }
            }
        }
        Do-Brake $sp
        return (Snap-Tele $sp 200)
    }

    function Approach-IniAxis($sp, $c, [string]$Ax, [int]$Ini) {
        $t = Snap-Tele $sp 200
        $s = if ($Ax -eq 'X') { $t.S1 } else { $t.S2 }
        if ([math]::Abs($s - $Ini) -le $script:CAL_STEP) {
            Do-Brake $sp
            return
        }
        $p15 = if ($CrawlPct -gt 0) { $CrawlPct } else { 15 }
        $pMax = if ($CrawlPctMax -gt 0) { $CrawlPctMax } else { 18 }
        if ($s -lt $Ini) {
            # Below locked ini: gentle free-sense nudge UP only — never redefine origin.
            Write-Host ("  {0} below ini S={1}<{2} — nudge UP @ {3}% (free sense)" -f $Ax, $s, $Ini, $p15)
            [void](Pulse-TowardIni $sp $Ax $Ini 1 $p15 40 90)
            return
        }
        # Toward lower Sensor / locked min — pulsed @ 15% (no sustained A race).
        Write-Host ("  {0} pulsed approach to ini={1} (from S={2}) @ {3}%" -f $Ax, $Ini, $s, $p15)
        [void](Pulse-TowardIni $sp $Ax $Ini -1 $p15 45 180)
        $t = Snap-Tele $sp 200
        $s = if ($Ax -eq 'X') { $t.S1 } else { $t.S2 }
        if ($s -lt ($Ini - (2 * $script:CAL_STEP))) {
            Write-Host ("  {0} overshoot S={1}<ini — recover UP @ {2}%" -f $Ax, $s, $p15) -ForegroundColor Yellow
            [void](Pulse-TowardIni $sp $Ax $Ini 1 $p15 40 90)
        } elseif ($s -gt ($Ini + (4 * $script:CAL_STEP))) {
            # Still high: one more pulsed trim (stuck ceiling only if needed).
            [void](Pulse-TowardIni $sp $Ax $Ini -1 $p15 30 60)
        }
    }

    $passes = if ($Which -eq 'Both') { 2 } else { 1 }
    for ($p = 0; $p -lt $passes; $p++) {
        if ($doX) { Approach-IniAxis $sp $c 'X' ([int]$c.s1_ini) }
        if ($doY) { Approach-IniAxis $sp $c 'Y' ([int]$c.s2_ini) }
    }
    # Final recovery pass if still below locked ini (overshoot into physical min).
    Do-Brake $sp
    $t = Snap-Tele $sp 300
    if ($doX -and $t.S1 -lt ([int]$c.s1_ini - $tol)) {
        Write-Host ("  FINAL recover X {0} -> {1}" -f $t.S1, $c.s1_ini) -ForegroundColor Yellow
        Approach-IniAxis $sp $c 'X' ([int]$c.s1_ini)
    }
    if ($doY -and $t.S2 -lt ([int]$c.s2_ini - $tol)) {
        Write-Host ("  FINAL recover Y {0} -> {1}" -f $t.S2, $c.s2_ini) -ForegroundColor Yellow
        Approach-IniAxis $sp $c 'Y' ([int]$c.s2_ini)
    }
    Do-Brake $sp
    $t = Snap-Tele $sp 400
    $dx = [math]::Abs($t.S1 - [int]$c.s1_ini)
    $dy = [math]::Abs($t.S2 - [int]$c.s2_ini)
    Write-Host ("  at S1={0} S2={1} (target ini {2},{3}) dAcc=({4},{5})" -f `
        $t.S1, $t.S2, $c.s1_ini, $c.s2_ini, $dx, $dy)
    if (($doX -and $dx -gt $tol) -or ($doY -and $dy -gt $tol)) {
        throw ("Return-ToOrigin residual too large: S=({0},{1}) target=({2},{3})" -f `
            $t.S1, $t.S2, $c.s1_ini, $c.s2_ini)
    }
    return $t
}

function FireSense($sp, [string]$Ax, [int]$Pot, [int]$N) {
    $fd = Fire-F $sp $Ax $Pot $N 1
    if ($fd) { return ($fd.Ep + $fd.En) }
    return 0
}

# WantUp: +1 Sensor must rise toward STarget; PinSign is DRV polarity (Y inverted).
function Count-Span-Sensitive($sp, [string]$Ax, [int]$WantUp, [int]$STarget, [string]$Label) {
    $pin = Get-PinSign $Ax $WantUp
    Write-Host ""
    Write-Host ("FASE2 {0}: F n={1} k=1 %={2} pin={3} hasta S~{4}" -f `
        $Label, $SenseN, $SensePct, $pin, $STarget) -ForegroundColor Cyan

    $pct = $SensePct
    $n = $SenseN
    $edges = 0
    $t = Snap-Tele $sp 300
    $s0 = if ($Ax -eq 'X') { $t.S1 } else { $t.S2 }
    Write-Host ("  inicio S={0}" -f $s0)

    $guard = 0
    while ($guard -lt 200000) {
        $guard++
        $t = Snap-Tele $sp 80
        if (-not $t) { continue }
        $s = if ($Ax -eq 'X') { $t.S1 } else { $t.S2 }

        if ($WantUp -gt 0) {
            if ($s -ge $STarget) { break }
        } else {
            if ($s -le $STarget) { break }
        }

        $sBefore = $s
        $e = FireSense $sp $Ax ($pin * $pct) $n
        $t = Snap-Tele $sp 100
        if (-not $t) { continue }
        $s = if ($Ax -eq 'X') { $t.S1 } else { $t.S2 }
        $dAcc = ($s - $sBefore) * $WantUp
        if ($dAcc -ge $script:CAL_STEP) {
            $edges += [math]::Max(1, [int]($dAcc / $script:CAL_STEP))
            if (($edges % 25) -eq 0) {
                Write-Host ("  flancos_S={0}  S={1} FDONE={2}" -f $edges, $s, $e)
            }
        } else {
            if ($e -ge 1) {
                Write-Host ("  FDONE={0} Sensor quieto — ignore" -f $e) -ForegroundColor Yellow
            }
            # Stiction break: brief low-% A only when far from target (never near fin).
            $remainAcc = ($STarget - $sBefore) * $WantUp
            if ($n -ge 50 -and $pct -ge $SensePct -and $remainAcc -gt (40 * $script:CAL_STEP)) {
                $kickPct = $CrawlPct
                $px = 0; $py = 0
                if ($Ax -eq 'X') { $px = $pin * $kickPct } else { $py = $pin * $kickPct }
                $sp.WriteLine("A,$px,$py")
                Start-Sleep -Milliseconds 60
                Do-Brake $sp
                $t = Snap-Tele $sp 120
                if ($t) {
                    $s = if ($Ax -eq 'X') { $t.S1 } else { $t.S2 }
                    $kick = ($s - $sBefore) * $WantUp
                    # Cap: if A overshot target, stop counting span at target.
                    if (($s - $STarget) * $WantUp -gt 0) {
                        Write-Host ("  A-kick overshoot S={0} > target {1} — stop" -f $s, $STarget) -ForegroundColor Yellow
                        break
                    }
                    if ($kick -ge $script:CAL_STEP) {
                        $edges += [math]::Max(1, [int]($kick / $script:CAL_STEP))
                        Write-Host ("  A-kick Sensor avance dS={0} S={1}" -f $kick, $s)
                        continue
                    }
                }
            }
            if ($n -lt 80) { $n += 5; Write-Host "  ↑ n=$n (sin Sensor)" }
            elseif ($pct -lt $SensePctMax) { $pct += 5; $n = $SenseN; Write-Host "  ↑ pct=$pct" }
            else { throw ("FASE2 {0}: sin movimiento Sensor @ {1} %" -f $Label, $SensePctMax) }
        }
    }
    Do-Brake $sp
    $t = Snap-Tele $sp 300
    $s1 = if ($Ax -eq 'X') { $t.S1 } else { $t.S2 }
    Write-Host ("  fin S={0}  flancos_F={1}  dSensor={2}" -f $s1, $edges, [Math]::Abs($s1 - $s0))
    return [pscustomobject]@{ Edges = $edges; S0 = $s0; S1 = $s1 }
}

function Probe-FineSpan($sp, $c, [double]$Mm) {
    Write-Host ("PROBE F k=1 ~{0} mm (valida um/flanco)" -f $Mm) -ForegroundColor Cyan
    $t = Snap-Tele $sp 300
    $mm0 = Get-MmFromSensor $c $t.S1 $t.S2
    Write-Host ("  pos mm=({0},{1}) S=({2},{3})" -f $mm0.X, $mm0.Y, $t.S1, $t.S2)

    # Prefer Y (finer quantum) if room; else X.
    $roomY = [double]$c.y_mm_max - $mm0.Y
    $useY = ($roomY -ge ($Mm + 1.0))
    $ax = if ($useY) { 'Y' } else { 'X' }
    $s0 = if ($useY) { $t.S2 } else { $t.S1 }
    $q = Quantize-DeltaMm $c $ax $Mm
    $need = [math]::Abs([int]$q.Edges)
    if ($need -lt 1) { throw "ProbeMm too small for Hall quantum" }

    $wantUp = 1
    if ($ax -eq 'Y') {
        # moving +mm increases Sensor2
        $STarget = $s0 + $need * $script:CAL_STEP
        if ($STarget -gt $c.s2_fin) { $wantUp = -1; $STarget = $s0 - $need * $script:CAL_STEP }
    } else {
        $STarget = $s0 + $need * $script:CAL_STEP
        if ($STarget -gt $c.s1_fin) { $wantUp = -1; $STarget = $s0 - $need * $script:CAL_STEP }
    }
    $pin = Get-PinSign $ax $wantUp

    $edgesF = 0
    $pct = $SensePct
    $n = $SenseN
    $guard = 0
    while ($guard -lt 20000) {
        $guard++
        $t = Snap-Tele $sp 100
        if (-not $t) { continue }
        $s = if ($ax -eq 'X') { $t.S1 } else { $t.S2 }
        $gotAcc = ($s - $s0) * $wantUp
        $gotEdges = [int][math]::Floor([math]::Max(0, $gotAcc) / [double]$script:CAL_STEP)
        if ($gotEdges -ge $need) { break }
        if ($wantUp -gt 0) { if ($s -ge $STarget) { break } }
        else { if ($s -le $STarget) { break } }

        $sBefore = $s
        $e = FireSense $sp $ax ($pin * $pct) $n
        $t = Snap-Tele $sp 120
        $s = if ($ax -eq 'X') { $t.S1 } else { $t.S2 }
        $dAcc = ($s - $sBefore) * $wantUp
        if ($dAcc -ge $script:CAL_STEP) {
            $edgesF += [math]::Max(1, $e)
            $gotEdges = [int][math]::Floor((($s - $s0) * $wantUp) / [double]$script:CAL_STEP)
            if (($gotEdges % 5) -eq 0) {
                Write-Host ("  flancos_S={0}/{1} S={2} FDONE={3}" -f $gotEdges, $need, $s, $e)
            }
        } else {
            if ($e -ge 1) {
                Write-Host ("  FDONE={0} Sensor quieto S={1} — ignore" -f $e, $s) -ForegroundColor Yellow
            }
            if ($n -lt 100) { $n += 5 }
            elseif ($pct -lt $SensePctMax) { $pct += 5; $n = $SenseN; Write-Host "  ↑ pct=$pct" }
            else { throw "Probe: sin movimiento Sensor" }
        }
    }
    Do-Brake $sp
    $t = Snap-Tele $sp 300
    $s1 = if ($ax -eq 'X') { $t.S1 } else { $t.S2 }
    $dAcc = [math]::Abs($s1 - $s0)
    $dEdges = [int][math]::Round($dAcc / [double]$script:CAL_STEP)
    $spanMm = if ($ax -eq 'X') { [double]$c.x_mm_max } else { [double]$c.y_mm_max }
    $spanAcc = if ($ax -eq 'X') { $c.s1_fin - $c.s1_ini } else { $c.s2_fin - $c.s2_ini }
    $mmMeas = $spanMm * $dAcc / [double]$spanAcc
    $umPer = if ($dEdges -gt 0) { 1000.0 * $mmMeas / $dEdges } else { 0 }
    Write-Host ("  {0}: dS={1} flancos_S={2} flancos_Fok={3} mm_modelo={4:N3} um/flanco~{5:N2}" -f `
        $ax, $dAcc, $dEdges, $edgesF, $mmMeas, $umPer)
    return [pscustomobject]@{
        Axis = $ax; EdgesF = $edgesF; EdgesS = $dEdges; Mm = $mmMeas; UmPerEdge = $umPer
    }
}

# ===== dispatch =====
if ($Brake) {
    $sp = Open-CalPort $Port
    try { Do-Brake $sp; "Frenado" } finally { try { if ($sp.IsOpen) { $sp.Close() }; $sp.Dispose() } catch {} }
    exit 0
}
$anyCal = $Phase1 -or $Phase2 -or $Derive -or ($ProbeMm -gt 0) -or $GoAbs -or $DeltaMm
if ($Show -and -not $anyCal) {
    Show-CalModel (Read-Cal); exit 0
}
if (-not $Brake -and -not $Show -and -not $anyCal) {
    Write-Host @"

  REQUISITO: sense_x/sense_y en cal.json (micro-pulse free dir) antes de mover.
  FASE1  origen=pose actual; X+ max → origen → Y+ max → origen:
         .\cal_abs.ps1 -Phase1
  FASE2  derive mapa mm:            .\cal_abs.ps1 -Derive
  FASE2  full F k=1:                .\cal_abs.ps1 -Phase2
  Abs / Delta:  .\cal_abs.ps1 -GoAbs -Xmm 30 -Ymm 25
                .\cal_abs.ps1 -DeltaMm -Dxmm 1 -Dymm -0.5
  Ver / B:      .\cal_abs.ps1 -Show | -Brake

"@
    exit 0
}

if ($Derive) {
    $c = Read-Cal
    $c = Complete-Phase2FromPhase1 $c 'derive_phase1'
    Set-CalProp $c 'sense_n' $SenseN
    Set-CalProp $c 'sense_pct' $SensePct
    Set-CalProp $c 'crawl_pct' $CrawlPct
    Save-Cal $c
    Show-CalModel $c
    Write-Host "DERIVE OK (mapa lineal Phase1). Opcional: -ProbeMm 5  o  -Phase2 full."
}

if ($GoAbs -or $DeltaMm) {
    $c = Read-Cal
    if (-not $c.phase2_done) { throw "Primero -Derive o -Phase2" }
    Assert-OriginSet $c 'GoAbs/Delta'
    Assert-SenseSet $c 'GoAbs/Delta'
    $sp = Open-CalPort $Port
    try {
        Do-Brake $sp
        if ($DeltaMm) {
            $r = Move-DeltaMm $sp $c $Dxmm $Dymm -Pct $SensePct -SenseN $SenseN -MaxEdgesPerBurst 3
        } else {
            if ([double]::IsNaN($Xmm) -or [double]::IsNaN($Ymm)) { throw "Usa -Xmm y -Ymm" }
            $r = Move-AbsMm $sp $c $Xmm $Ymm -Pct $SensePct -SenseN $SenseN -MaxEdgesPerBurst 3
        }
        Write-Host ("OK mm=({0},{1}) S=({2},{3}) targetS=({4},{5})" -f `
            $r.X, $r.Y, $r.S1, $r.S2, $r.TargetS1, $r.TargetS2)
    } catch {
        Do-Brake $sp
        Write-Host "ERROR: $_" -ForegroundColor Red
        exit 1
    } finally {
        try { Do-Brake $sp } catch {}
        try { if ($sp -and $sp.IsOpen) { $sp.Close() }; if ($sp) { $sp.Dispose() } } catch {}
    }
}

if ($ProbeMm -gt 0) {
    $c = Read-Cal
    Assert-SenseSet $c 'ProbeMm'
    if (-not $c.phase2_done) {
        $c = Complete-Phase2FromPhase1 $c 'derive_phase1'
        Save-Cal $c
    }
    $sp = Open-CalPort $Port
    try {
        Do-Brake $sp
        $p = Probe-FineSpan $sp $c $ProbeMm
        Set-CalProp $c 'sense_n' $SenseN
        Set-CalProp $c 'probe_um_per_flanco' ([math]::Round($p.UmPerEdge, 3))
        Set-CalProp $c 'probe_axis' $p.Axis
        Set-CalProp $c 'probe_mm' ([math]::Round($p.Mm, 4))
        Save-Cal $c
        Show-CalModel $c
    } catch {
        Do-Brake $sp
        Write-Host "ERROR: $_" -ForegroundColor Red
        exit 1
    } finally {
        try { Do-Brake $sp } catch {}
        try { if ($sp -and $sp.IsOpen) { $sp.Close() }; if ($sp) { $sp.Dispose() } } catch {}
    }
}

# ===== FASE 1: origin = current pose; max = hard stop only =====
if ($Phase1) {
    $c = Read-Cal
    Assert-SenseSet $c 'Phase1'
    $sp = Open-CalPort $Port
    try {
        Do-Brake $sp
        Leave-Reset $sp
        Apply-SenseInv $sp $c
        Write-Host "FASE 1 — origen = pose ACTUAL YA (no esperar, no re-home, no cazar minimos)."
        Write-Host "v5 PID: I aplicado → crawl/return con +cmd=Sensor↑. Misma sesion COM."
        Write-Host ("sense_x={0} sense_y={1} (solo para I,ix,iy)." -f $c.sense_x, $c.sense_y)

        $t0 = Snap-Tele $sp 500
        if (-not $t0) { throw "Sin telemetria al origen" }
        # Snapshot mins from current pose. Single-axis keeps the other axis locks.
        if ($Axis -eq 'Both' -or $Axis -eq 'X') {
            Set-CalProp $c 's1_ini' $t0.S1
            Set-CalProp $c 'origin_s1' $t0.S1
            Set-CalProp $c 's1_fin' $null
        }
        if ($Axis -eq 'Both' -or $Axis -eq 'Y') {
            Set-CalProp $c 's2_ini' $t0.S2
            Set-CalProp $c 'origin_s2' $t0.S2
            Set-CalProp $c 's2_fin' $null
        }
        Set-CalProp $c 'origin_set' $true
        Set-CalProp $c 'origin' 'bottom-left'
        Set-CalProp $c 'origin_session' ((Get-Date).ToString('s'))
        Set-CalProp $c 'phase1_done' $false
        Set-CalProp $c 'phase2_done' $false
        Save-Cal $c
        Write-Host ("ORIGIN ABSOLUTO 0,0  S1_ini={0}  S2_ini={1} (Axis={2})" -f $c.s1_ini, $c.s2_ini, $Axis) -ForegroundColor Green
        Write-Host "Phase1 drives ONLY toward MAX (Sensor up). Never into min stops."

        if ($Axis -eq 'Both' -or $Axis -eq 'X') {
            $c.s1_fin = Find-Max-HardStop $sp 'X' 'X_fin'
            if ($c.s1_fin -le $c.s1_ini) { throw "X fin<=ini (Sensor no subio hacia max)" }
            Set-CalProp $c 's1_fin' $c.s1_fin
            Save-Cal $c
            [void](Return-ToOrigin $sp $c 'X')
        }
        if ($Axis -eq 'Both' -or $Axis -eq 'Y') {
            if ($Axis -eq 'Both') { [void](Return-ToOrigin $sp $c 'Both') }
            $c.s2_fin = Find-Max-HardStop $sp 'Y' 'Y_fin'
            if ($c.s2_fin -le $c.s2_ini) { throw "Y fin<=ini (Sensor no subio hacia max)" }
            Set-CalProp $c 's2_fin' $c.s2_fin
            Save-Cal $c
            [void](Return-ToOrigin $sp $c 'Y')
        }

        [void](Return-ToOrigin $sp $c $(if ($Axis -eq 'Both') { 'Both' } else { $Axis }))
        # Phase1 complete only when both fins present
        $bothOk = ($null -ne $c.s1_ini -and $null -ne $c.s1_fin -and $null -ne $c.s2_ini -and $null -ne $c.s2_fin)
        Set-CalProp $c 'phase1_done' $bothOk
        Set-CalProp $c 'phase2_done' $false
        Set-CalProp $c 'crawl_pct' $CrawlPct
        Save-Cal $c
        Show-CalModel $c
        if ($bothOk) {
            Write-Host "FASE1 OK (mins=origen, maxes=hard-stop). Siguiente: .\cal_abs.ps1 -Derive"
        } else {
            Write-Host "FASE1 parcial (Axis=$Axis). Completa el otro eje antes de -Derive."
        }
    } catch {
        try { Do-Brake $sp } catch {}
        Write-Host "ERROR: $_" -ForegroundColor Red
        exit 1
    } finally {
        try { Do-Brake $sp } catch {}
        try { if ($sp -and $sp.IsOpen) { $sp.Close() }; if ($sp) { $sp.Dispose() } } catch {}
    }
}

# ===== FASE 2 full F k=1 =====
if ($Phase2) {
    $c = Read-Cal
    if (-not $c.phase1_done) { throw "Primero FASE1" }
    Assert-SenseSet $c 'Phase2'
    Assert-OriginSet $c 'Phase2'
    $sp = Open-CalPort $Port
    try {
        Do-Brake $sp
        Write-Host "FASE 2 — conteo fino F k=1 entre topes de la FASE1."
        [void](Return-ToOrigin $sp $c 'Both')
        $rx = $null; $ry = $null
        if ($Axis -eq 'Both' -or $Axis -eq 'X') {
            Write-Host "X: Phase2 F k=1 origen → fin (mins locked, no re-hunt)."
            $savedFinX = [int]$c.s1_fin
            $rx = Count-Span-Sensitive $sp 'X' 1 $savedFinX 'X_span'
            # Keep locked ini; update fin to measured end if higher
            if ($rx.S1 -gt [int]$c.s1_fin) { Set-CalProp $c 's1_fin' $rx.S1 }
            if ($rx.Edges -lt 1) { throw "X: 0 flancos en fase2" }
            [void](Return-ToOrigin $sp $c 'X')
        }
        if ($Axis -eq 'Both' -or $Axis -eq 'Y') {
            Write-Host "Y: Phase2 F k=1 origen → fin (mins locked, no re-hunt)."
            [void](Return-ToOrigin $sp $c 'Both')
            $savedFinY = [int]$c.s2_fin
            $ry = Count-Span-Sensitive $sp 'Y' 1 $savedFinY 'Y_span'
            if ($ry.S1 -gt [int]$c.s2_fin) { Set-CalProp $c 's2_fin' $ry.S1 }
            if ($ry.Edges -lt 1) { throw "Y: 0 flancos en fase2" }
            [void](Return-ToOrigin $sp $c 'Y')
        }
        $c = Complete-Phase2FromPhase1 $c 'full_f_k1'
        # Prefer counted F edges if they match Sensor span (±5%); else keep Sensor-derived.
        if ($null -ne $rx -and $rx.Edges -gt 0) {
            $expectX = [int][math]::Round(($c.s1_fin - $c.s1_ini) / [double]$script:CAL_STEP)
            Set-CalProp $c 'flancos_x_f' $rx.Edges
            if ([math]::Abs($rx.Edges - $expectX) -le [math]::Max(3, 0.05 * $expectX)) {
                Set-CalProp $c 'flancos_x' $rx.Edges
                Set-CalProp $c 'mm_per_flanco_x' ([math]::Round($script:CAL_X_MM / $c.flancos_x, 8))
                Set-CalProp $c 'um_per_flanco_x' ([math]::Round(1000.0 * $c.mm_per_flanco_x, 3))
                Set-CalProp $c 'cmd_res_um_x' $c.um_per_flanco_x
            } else {
                Write-Host ("WARN X: F edges={0} vs Sensor edges={1} — uso Sensor" -f $rx.Edges, $expectX) -ForegroundColor Yellow
            }
        }
        if ($null -ne $ry -and $ry.Edges -gt 0) {
            $expectY = [int][math]::Round(($c.s2_fin - $c.s2_ini) / [double]$script:CAL_STEP)
            Set-CalProp $c 'flancos_y_f' $ry.Edges
            if ([math]::Abs($ry.Edges - $expectY) -le [math]::Max(3, 0.05 * $expectY)) {
                Set-CalProp $c 'flancos_y' $ry.Edges
                Set-CalProp $c 'mm_per_flanco_y' ([math]::Round($script:CAL_Y_MM / $c.flancos_y, 8))
                Set-CalProp $c 'um_per_flanco_y' ([math]::Round(1000.0 * $c.mm_per_flanco_y, 3))
                Set-CalProp $c 'cmd_res_um_y' $c.um_per_flanco_y
            } else {
                Write-Host ("WARN Y: F edges={0} vs Sensor edges={1} — uso Sensor" -f $ry.Edges, $expectY) -ForegroundColor Yellow
            }
        }
        $c.sense_n = $SenseN
        $c.sense_pct = $SensePct
        Save-Cal $c
        Show-CalModel $c
        Write-Host "FASE2 OK"
    } catch {
        try { Do-Brake $sp } catch {}
        Write-Host "ERROR: $_" -ForegroundColor Red
        exit 1
    } finally {
        try { Do-Brake $sp } catch {}
        try { if ($sp -and $sp.IsOpen) { $sp.Close() }; if ($sp) { $sp.Dispose() } } catch {}
    }
}
