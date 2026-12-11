# Shared calibration helpers + closed-loop guide (Sensor is confirmation).
# Dot-source from cal_pid.ps1. Never continue on zero-edge impulses.
. (Join-Path $PSScriptRoot 'cal_config.ps1')
$script:CAL_PATH = Join-Path $PSScriptRoot 'cal.json'

function Read-Cal {
    if (Test-Path $script:CAL_PATH) {
        return Get-Content $script:CAL_PATH -Raw | ConvertFrom-Json
    }
    return [pscustomobject]@{
        x_mm_max = $script:CAL_X_MM; y_mm_max = $script:CAL_Y_MM
        step_accounts = $script:CAL_STEP
        s1_ini = $null; s1_fin = $null; s2_ini = $null; s2_fin = $null
        flancos_x = $null; flancos_y = $null
        mm_per_flanco_x = $null; mm_per_flanco_y = $null
        um_per_flanco_x = $null; um_per_flanco_y = $null
        um_per_count_x = $null; um_per_count_y = $null
        cmd_res_um_x = $null; cmd_res_um_y = $null
        target_cmd_um = 25
        eq_x = $null; eq_y = $null
        origin = 'bottom-left'
        origin_set = $false
        origin_s1 = $null; origin_s2 = $null
        origin_session = $null
        phase1_done = $false; phase2_done = $false
        phase2_mode = $null
        crawl_pct = $script:CAL_CRAWL_PCT
        sense_n = $script:CAL_SENSE_N; sense_pct = $script:CAL_SENSE_PCT
        sense_x = $null; sense_y = $null
        sense_set = $false
        cruise_pct_x_min = $script:CAL_CRUISE_X_MIN
        cruise_pct_x_max = $script:CAL_CRUISE_X_MAX
        cruise_pct_y_min = $script:CAL_CRUISE_Y_MIN
        cruise_pct_y_max = $script:CAL_CRUISE_Y_MAX
        cruise_pct_x = $script:CAL_CRUISE_X
        cruise_pct_y = $script:CAL_CRUISE_Y
        brake_pct_min = $script:CAL_BRAKE_PCT_MIN
        brake_pct_max = $script:CAL_BRAKE_PCT_MAX
        brake_pct = $script:CAL_BRAKE_PCT
    }
}

function Assert-OriginSet($c, [string]$Why = 'cal/move') {
    if (-not $c.origin_set) {
        throw ("REFUSE ${Why}: absolute origin not set. Run .\cal_pid.ps1 (Fase1 snapshot 0,0).")
    }
    if ($null -eq $c.origin_s1 -or $null -eq $c.origin_s2) {
        throw ("REFUSE ${Why}: origin_set but origin_s1/s2 missing. Re-run -Phase1.")
    }
}

# Free-direction command signs (upper-right / Sensor-up). Must be set via micro-pulse ID
# BEFORE any sustained A/F/Q crawl. sense_x/sense_y = pot sign that leaves bottom-left min.
function Assert-SenseSet($c, [string]$Why = 'cal/move') {
    $sx = $null; $sy = $null
    if ($c.PSObject.Properties.Name -contains 'sense_x') { $sx = $c.sense_x }
    if ($c.PSObject.Properties.Name -contains 'sense_y') { $sy = $c.sense_y }
    $okX = ($null -ne $sx -and [int]$sx -ne 0)
    $okY = ($null -ne $sy -and [int]$sy -ne 0)
    if (-not $okX -or -not $okY) {
        throw ("REFUSE ${Why}: sense_x/sense_y not set. Pre-identify free direction with micro pulses and save to cal.json first.")
    }
}

function Save-Cal($c) {
    $c | ConvertTo-Json | Set-Content $script:CAL_PATH -Encoding utf8
    Write-Cal "Guardado $($script:CAL_PATH)"
}

function Set-CalProp($obj, [string]$Name, $Value) {
    if ($obj.PSObject.Properties.Name -contains $Name) {
        $obj.$Name = $Value
    } else {
        $obj | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
    }
}

function Complete-Phase2FromPhase1 {
    param($c, [string]$Mode = 'derive_phase1')
    if (-not $c.phase1_done) { throw "Phase1 required before Phase2 derive" }
    if ($null -eq $c.s1_ini -or $null -eq $c.s1_fin -or $null -eq $c.s2_ini -or $null -eq $c.s2_fin) {
        throw "Phase1 min/max missing"
    }
    # Anclaje físico (cal_config):
    #   Sensor MIN (s*_ini, hardstop min)  →  0 µm
    #   Sensor MAX (s*_fin, hardstop max)  →  CAL_X_UM / CAL_Y_UM  (55 mm / 67.5 mm)
    $sx = [int]$c.s1_fin - [int]$c.s1_ini
    $sy = [int]$c.s2_fin - [int]$c.s2_ini
    if ($sx -le 0 -or $sy -le 0) { throw "Invalid Phase1 spans" }
    if (($sx % $script:CAL_STEP) -ne 0 -or ($sy % $script:CAL_STEP) -ne 0) {
        Write-Host "WARN: span not multiple of STEP=$($script:CAL_STEP) — rounding flancos" -ForegroundColor Yellow
    }
    $fx = [int][math]::Round($sx / [double]$script:CAL_STEP)
    $fy = [int][math]::Round($sy / [double]$script:CAL_STEP)
    if ($fx -lt 1 -or $fy -lt 1) { throw "flancos < 1" }

    $xUm = [int]$script:CAL_X_UM
    $yUm = [int]$script:CAL_Y_UM
    $mmx = [math]::Round($script:CAL_X_MM / $fx, 8)
    $mmy = [math]::Round($script:CAL_Y_MM / $fy, 8)
    $umx = [math]::Round([double]$xUm / $fx, 3)
    $umy = [math]::Round([double]$yUm / $fy, 3)

    Set-CalProp $c 'flancos_x' $fx
    Set-CalProp $c 'flancos_y' $fy
    Set-CalProp $c 'mm_per_flanco_x' $mmx
    Set-CalProp $c 'mm_per_flanco_y' $mmy
    Set-CalProp $c 'um_per_flanco_x' $umx
    Set-CalProp $c 'um_per_flanco_y' $umy
    Set-CalProp $c 'um_per_count_x' ([math]::Round([double]$xUm / $sx, 6))
    Set-CalProp $c 'um_per_count_y' ([math]::Round([double]$yUm / $sy, 6))
    Set-CalProp $c 'cmd_res_um_x' $umx
    Set-CalProp $c 'cmd_res_um_y' $umy
    Set-CalProp $c 'target_cmd_um' 100
    # Ecuaciones ancladas a travel real
    Set-CalProp $c 'eq_x' ("um_x = $xUm * (Sensor1 - $($c.s1_ini)) / ($($c.s1_fin) - $($c.s1_ini))   # min→0, max→${xUm} µm (${script:CAL_X_MM} mm)")
    Set-CalProp $c 'eq_y' ("um_y = $yUm * (Sensor2 - $($c.s2_ini)) / ($($c.s2_fin) - $($c.s2_ini))   # min→0, max→${yUm} µm (${script:CAL_Y_MM} mm)")
    Set-CalProp $c 'phase2_done' $true
    Set-CalProp $c 'phase2_mode' $Mode
    Set-CalProp $c 'x_mm_max' $script:CAL_X_MM
    Set-CalProp $c 'y_mm_max' $script:CAL_Y_MM
    Set-CalProp $c 'x_um_max' $xUm
    Set-CalProp $c 'y_um_max' $yUm
    Set-CalProp $c 'origin_um_x' 0
    Set-CalProp $c 'origin_um_y' 0
    Set-CalProp $c 'span_aligned' $true
    Set-CalProp $c 'step_accounts' $script:CAL_STEP
    Set-CalProp $c 'cruise_pct_x_min' $script:CAL_CRUISE_X_MIN
    Set-CalProp $c 'cruise_pct_x_max' $script:CAL_CRUISE_X_MAX
    Set-CalProp $c 'cruise_pct_y_min' $script:CAL_CRUISE_Y_MIN
    Set-CalProp $c 'cruise_pct_y_max' $script:CAL_CRUISE_Y_MAX
    Set-CalProp $c 'cruise_pct_x' $script:CAL_CRUISE_X
    Set-CalProp $c 'cruise_pct_y' $script:CAL_CRUISE_Y
    Set-CalProp $c 'brake_pct_min' $script:CAL_BRAKE_PCT_MIN
    Set-CalProp $c 'brake_pct_max' $script:CAL_BRAKE_PCT_MAX
    Set-CalProp $c 'brake_pct' $script:CAL_BRAKE_PCT
    Set-CalProp $c 'plant_model' 'min/max Hall = 0 .. travel_real_um (55mm/67.5mm); cruise+brake bands'
    Set-CalProp $c 'Kx_um_per_count' $c.um_per_count_x
    Set-CalProp $c 'Ky_um_per_count' $c.um_per_count_y
    Write-Cal ("MAP anclado  X: S={0}..{1} → 0..{2} um ({3} mm)  Y: S={4}..{5} → 0..{6} um ({7} mm)" -f `
        $c.s1_ini, $c.s1_fin, $xUm, $script:CAL_X_MM, $c.s2_ini, $c.s2_fin, $yUm, $script:CAL_Y_MM) Cyan
    return $c
}

function Parse-Tele([string]$line) {
    if ($line -notmatch '^[+-]\d{3},[+-]\d{3},\d+,\d+,\d+,\d+,') { return $null }
    $p = $line.Split(",")
    $set = 0
    if ($p.Count -ge 8) {
        $s = $p[7].Trim()
        if ($s -match '^\d') { $set = [int]$s.Substring(0,1) }
    }
    $pa = 0; $pb = 0
    if ($p[0] -match '^[+-](\d+)$') { $pa = [int]$p[0] }
    if ($p[1] -match '^[+-](\d+)$') { $pb = [int]$p[1] }
    return [pscustomobject]@{
        S1 = [int]$p[4]; S2 = [int]$p[5]
        PotA = $pa; PotB = $pb
        Settled = $set
        Estado = if ($p.Count -ge 7) { $p[6].Trim() } else { '' }
        Line = $line
    }
}

# Map sense_* (+1/-1) → I,ix,iy so AUTO PID (+cmd raises count) matches hardware.
function Apply-SenseInv($sp, $c) {
    Assert-SenseSet $c 'I'
    $ix = if ([int]$c.sense_x -lt 0) { 1 } else { 0 }
    $iy = if ([int]$c.sense_y -lt 0) { 1 } else { 0 }
    $sp.WriteLine("I,$ix,$iy")
    Start-Sleep -Milliseconds 40
    Write-Cal ("I,{0},{1}  (sense_x={2} sense_y={3})" -f $ix, $iy, $c.sense_x, $c.sense_y)
}

# Leave FPGA RESET sin congelar un fmax falso.
# IMPORTANTE: M hace lock_p → arma f_ok si fmax!=0. Si hubo un tope corto
# (~336) en la sesión, SIN reset previo el Sensor NO puede pasar ese techo
# (parecía "pocos flancos" en 52.1 mm). Siempre reset → fmax/f_ok=0 → M.
function Leave-Reset($sp) {
    $sp.WriteLine('reset')
    Start-Sleep -Milliseconds 120
    # Tras reset fmax=0 → lock de M no arma finales.
    $sp.WriteLine('M')
    Start-Sleep -Milliseconds 40
    $sp.WriteLine('B')
    Start-Sleep -Milliseconds 60
    Write-Cal 'reset+M+B — fmax libre, fuera de RESET, freno'
    [void](Snap-Tele $sp 200)
}

function Parse-Fdone([string]$line) {
    # FDONE (edge cutoff) or GDONE (goto absolute Sensor) — same fields.
    if ($line -notmatch '^[FG]DONE,') { return $null }
    $p = $line.Split(",")
    $h = { param($s) if ([string]::IsNullOrWhiteSpace($s)) { 0 } else { [Convert]::ToInt32($s.Trim(), 16) } }
    return [pscustomobject]@{
        Axis = $p[1]
        Kind = if ($line.StartsWith('G')) { 'G' } else { 'F' }
        Ep = & $h $p[5]; En = & $h $p[6]
        Sens = & $h $p[7]; Line = $line
    }
}

function Open-CalPort([string]$Port = 'COM4') {
    # One open per calibration session — caller must Close only in finally (no reconnect thrash).
    $last = $null
    foreach ($try in 1..8) {
        try {
            $sp = New-Object System.IO.Ports.SerialPort $Port, 115200, 'None', 8, 'One'
            $sp.ReadTimeout = 200; $sp.WriteTimeout = 3000
            $sp.ReadBufferSize = 65536
            $sp.NewLine = "`n"; $sp.DtrEnable = $true
            $sp.Encoding = [Text.Encoding]::ASCII
            $sp.Open()
            if ($try -gt 1) { Write-Cal ("COM {0} acquired on retry {1}" -f $Port, $try) Yellow }
            return $sp
        } catch {
            $last = $_
            try { if ($sp) { $sp.Dispose() } } catch {}
            Start-Sleep -Milliseconds (120 * $try)
        }
    }
    throw ("No se pudo abrir {0} (suelta el puerto / un solo dueño). Ultimo: {1}" -f $Port, $last)
}

function Clamp-BrakePct([int]$Pct) {
    $lo = [int]$script:CAL_BRAKE_PCT_MIN
    $hi = [int]$script:CAL_BRAKE_PCT_MAX
    if ($Pct -lt $lo) { return $lo }
    if ($Pct -gt $hi) { return $hi }
    return $Pct
}

function Do-BrakeSoft($sp) {
    # Freno de modo (confirms / seek): misma consigna 0 en ambos PWM + B.
    # NO usar T@brake% aquí — traba el eje a media carrera (falso MIN).
    try { $sp.WriteLine("A,0,0") } catch {}
    Start-Sleep -Milliseconds 15
    $sp.WriteLine("B"); Start-Sleep -Milliseconds 35
    $sp.WriteLine("B"); Start-Sleep -Milliseconds 35
}

# Open-loop un eje: el otro queda en cmd=0 → brake 11 (pwm_drv).
# Evita A,px,py con el idle en coast accidental tras F/G.
function Drive-AxisA($sp, [string]$Axis, [int]$SignedPct) {
    $p = [int]$SignedPct
    if ($Axis -eq 'X') { $sp.WriteLine("A,$p,0") }
    elseif ($Axis -eq 'Y') { $sp.WriteLine("A,0,$p") }
    else { throw "Drive-AxisA: Axis X|Y" }
}

# Bloquea el eje idle (Fase1: mientras X corre, Y no debe moverse).
function Lock-Axis($sp, [string]$Axis, [string]$Why = '') {
    Drive-AxisA $sp $Axis 0
    Start-Sleep -Milliseconds 10
    $sp.WriteLine('B'); Start-Sleep -Milliseconds 30
    if ($Why) { Write-Cal ("LOCK {0} ({1})" -f $Axis, $Why) Cyan }
}

function Do-Brake($sp, [int]$Pct = 0, [switch]$Soft) {
    # -Soft → solo B (crawl/confirm). Default → asegura posición @ 21..22% ambas PWM.
    if ($Soft) { Do-BrakeSoft $sp; return }
    $p = Clamp-BrakePct $(if ($Pct -gt 0) { $Pct } else { [int]$script:CAL_BRAKE_PCT })
    $t = $null
    try { $t = Snap-Tele $sp 50 -Latest } catch {}
    if ($t) {
        $sp.WriteLine(("T,{0},{1},{2},{2}" -f [int]$t.S1, [int]$t.S2, $p))
        Start-Sleep -Milliseconds 70
    } else {
        try { $sp.WriteLine("A,$p,$p") } catch {}
        Start-Sleep -Milliseconds 25
    }
    $sp.WriteLine("B"); Start-Sleep -Milliseconds 40
    $sp.WriteLine("B"); Start-Sleep -Milliseconds 40
}

# FPGA: cuenta Hall = 0. Obligatorio en origen mecanico.
# reset primero: x_zero CON f_ok armado conserva fmax (techo falso).
function Do-ZeroSensors($sp) {
    Write-Cal 'ZERO sensores: reset + x_zero/y_zero (fmax libre)' Cyan
    Do-Brake $sp
    $sp.WriteLine('reset'); Start-Sleep -Milliseconds 120
    $sp.WriteLine('M'); Start-Sleep -Milliseconds 40
    $sp.WriteLine('B'); Start-Sleep -Milliseconds 40
    $sp.WriteLine('x_zero'); Start-Sleep -Milliseconds 80
    $sp.WriteLine('y_zero'); Start-Sleep -Milliseconds 80
    $t = Snap-Tele $sp 500
    if (-not $t) { throw 'Sin telemetria tras x_zero/y_zero' }
    Write-Cal ("post-zero S1={0} S2={1}" -f $t.S1, $t.S2)
    if ($t.S1 -gt (4 * $script:CAL_STEP) -or $t.S2 -gt (4 * $script:CAL_STEP)) {
        Write-Cal 'reintento zero...' Yellow
        $sp.WriteLine('reset'); Start-Sleep -Milliseconds 120
        $sp.WriteLine('M'); Start-Sleep -Milliseconds 40
        $sp.WriteLine('B'); Start-Sleep -Milliseconds 40
        $sp.WriteLine('x_zero'); Start-Sleep -Milliseconds 80
        $sp.WriteLine('y_zero'); Start-Sleep -Milliseconds 80
        $t = Snap-Tele $sp 500
        Write-Cal ("post-zero2 S1={0} S2={1}" -f $t.S1, $t.S2)
    }
    if ($t.S1 -gt (8 * $script:CAL_STEP) -or $t.S2 -gt (8 * $script:CAL_STEP)) {
        throw ("ZERO falló: Sensor sigue en ({0},{1}) — debe iniciar en ~0" -f $t.S1, $t.S2)
    }
    return $t
}

# Cada línea de telemetría queda en µm (0,1 µm). El CSV es la serie a evaluar;
# la consola sigue mostrando una muestra por lazo.
$script:UmLog = $null
$script:UmCal = $null
$script:UmT0 = $null
$script:UmN = 0

function Start-UmLog([string]$Path) {
    if ($script:UmLog) { Stop-UmLog | Out-Null }
    $script:UmT0 = Get-Date
    $script:UmN = 0
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    # UTF-8 sin BOM — graficable en Excel/Python sin basura UTF-16
    $utf8 = New-Object System.Text.UTF8Encoding $false
    $script:UmLog = New-Object System.IO.StreamWriter($Path, $false, $utf8)
    $script:UmLog.NewLine = "`n"
    $script:UmLog.AutoFlush = $true
    $script:UmLog.WriteLine('t_ms,x_um,y_um,s1,s2,tag')
    Write-Host ("UmLog → {0}" -f $Path) -ForegroundColor Cyan
}

function Note-TeleLine([string]$line, [string]$Tag = '') {
    if (-not $script:UmLog -or -not $script:UmCal -or [string]::IsNullOrEmpty($line)) { return }
    $t = Parse-Tele $line
    if (-not $t) { return }
    $um = Get-UmFromSensor $script:UmCal ([int]$t.S1) ([int]$t.S2)
    $ci = [Globalization.CultureInfo]::InvariantCulture
    $ms = ([math]::Round(((Get-Date) - $script:UmT0).TotalMilliseconds, 1)).ToString($ci)
    $x = ([math]::Round([double]$um.Xum, 1)).ToString($ci)
    $y = ([math]::Round([double]$um.Yum, 1)).ToString($ci)
    $tg = if ($Tag) { $Tag } else { '' }
    $script:UmLog.WriteLine(('{0},{1},{2},{3},{4},{5}' -f $ms, $x, $y, $t.S1, $t.S2, $tg))
    $script:UmN++
}

function Write-UmSample {
    param($c, $t, [string]$Tag = 'MARK')
    if (-not $script:UmLog -or -not $t) { return }
    if (-not $script:UmCal) { $script:UmCal = $c }
    $um = Get-UmFromSensor $script:UmCal ([int]$t.S1) ([int]$t.S2)
    $ci = [Globalization.CultureInfo]::InvariantCulture
    $ms = ([math]::Round(((Get-Date) - $script:UmT0).TotalMilliseconds, 1)).ToString($ci)
    $x = ([math]::Round([double]$um.Xum, 1)).ToString($ci)
    $y = ([math]::Round([double]$um.Yum, 1)).ToString($ci)
    $script:UmLog.WriteLine(('{0},{1},{2},{3},{4},{5}' -f $ms, $x, $y, $t.S1, $t.S2, $Tag))
    $script:UmN++
}

function Stop-UmLog {
    $n = [int]$script:UmN
    if ($script:UmLog) {
        try { $script:UmLog.Flush(); $script:UmLog.Close() } catch {}
        $script:UmLog = $null
    }
    return $n
}

function Snap-Tele($sp, [int]$Ms = 350, [switch]$Latest) {
    $samples = @()
    $t0 = Get-Date
    $maxMs = if ($Latest) { [math]::Max($Ms + 600, 1200) } else { $Ms }
    while ($true) {
        $el = ((Get-Date) - $t0).TotalMilliseconds
        if ($el -ge $Ms) {
            if (-not $Latest) { break }
            $avail = 0
            try { $avail = [int]$sp.BytesToRead } catch {}
            if ($avail -le 0 -or $el -ge $maxMs) { break }
        }
        try {
            $raw = $sp.ReadLine()
            Note-TeleLine $raw
            $t = Parse-Tele $raw
            if ($t) { $samples += $t }
        } catch {
            if (((Get-Date) - $t0).TotalMilliseconds -ge $Ms) { break }
        }
    }
    if ($samples.Count -eq 0) { return $null }
    # Durante seek/crawl: SIEMPRE la muestra más nueva (la "estable" ocultaba avance real).
    if ($Latest -or $samples.Count -eq 1) { return $samples[-1] }
    # Prefer a stable tail sample: last reading within 2 edges of the previous.
    if ($samples.Count -ge 2) {
        for ($i = $samples.Count - 1; $i -ge 1; $i--) {
            $a = $samples[$i]; $b = $samples[$i - 1]
            if ([math]::Abs($a.S1 - $b.S1) -le (2 * $script:CAL_STEP) -and `
                [math]::Abs($a.S2 - $b.S2) -le (2 * $script:CAL_STEP)) {
                return $a
            }
        }
    }
    return $samples[-1]
}

function Get-MmFromSensor($c, [int]$S1, [int]$S2) {
    $s1i = 0; $s2i = 0
    if ($null -ne $c.s1_ini) { $s1i = [int]$c.s1_ini }
    if ($null -ne $c.s2_ini) { $s2i = [int]$c.s2_ini }
    $dx = 0.0; $dy = 0.0
    if ($null -ne $c.s1_fin -and $null -ne $c.s1_ini) { $dx = [double]($c.s1_fin - $c.s1_ini) }
    if ($null -ne $c.s2_fin -and $null -ne $c.s2_ini) { $dy = [double]($c.s2_fin - $c.s2_ini) }

    # Fase1 incompleta: NO devolver 0,0 (borra la serie). Usar K provisional o raw counts→µm.
    if ($dx -le 0 -or $dy -le 0) {
        $ucx = 2.0; $ucy = 1.5
        if ($c.PSObject.Properties['um_per_count_x'] -and $c.um_per_count_x) { $ucx = [double]$c.um_per_count_x }
        if ($c.PSObject.Properties['um_per_count_y'] -and $c.um_per_count_y) { $ucy = [double]$c.um_per_count_y }
        $mx = (($S1 - $s1i) * $ucx) / 1000.0
        $my = (($S2 - $s2i) * $ucy) / 1000.0
        return [pscustomobject]@{ X = [math]::Round($mx, 4); Y = [math]::Round($my, 4) }
    }
    $mx = [math]::Max(0.0, [math]::Min([double]$c.x_mm_max, [double]$c.x_mm_max * ($S1 - $s1i) / $dx))
    $my = [math]::Max(0.0, [math]::Min([double]$c.y_mm_max, [double]$c.y_mm_max * ($S2 - $s2i) / $dy))
    return [pscustomobject]@{ X = [math]::Round($mx, 4); Y = [math]::Round($my, 4) }
}

# Mapa lineal 2 puntos (semilla Fase2 / probe del grid).
function Get-SensorFromMmLinear($c, [double]$Xmm, [double]$Ymm) {
    $Xmm = [math]::Max(0.0, [math]::Min([double]$c.x_mm_max, $Xmm))
    $Ymm = [math]::Max(0.0, [math]::Min([double]$c.y_mm_max, $Ymm))
    $s1 = [int][math]::Round($c.s1_ini + ($Xmm / [double]$c.x_mm_max) * ($c.s1_fin - $c.s1_ini))
    $s2 = [int][math]::Round($c.s2_ini + ($Ymm / [double]$c.y_mm_max) * ($c.s2_fin - $c.s2_ini))
    $s1 = [int]($c.s1_ini + [math]::Round(($s1 - $c.s1_ini) / [double]$script:CAL_STEP) * $script:CAL_STEP)
    $s2 = [int]($c.s2_ini + [math]::Round(($s2 - $c.s2_ini) / [double]$script:CAL_STEP) * $script:CAL_STEP)
    $s1 = [math]::Max([int]$c.s1_ini, [math]::Min([int]$c.s1_fin, $s1))
    $s2 = [math]::Max([int]$c.s2_ini, [math]::Min([int]$c.s2_fin, $s2))
    return [pscustomobject]@{ S1 = $s1; S2 = $s2 }
}

# Workspace listo = Fase1+2 con Xmax×Ymax flancos (no hace falta sondear NxN).
function Test-CalGridReady($c) {
    if (-not $c.phase2_done) { return $false }
    if (-not $c.phase2b_done) { return $false }
    $nx = 0; $ny = 0
    if ($c.PSObject.Properties.Name -contains 'grid_nx') { $nx = [int]$c.grid_nx }
    if ($c.PSObject.Properties.Name -contains 'grid_ny') { $ny = [int]$c.grid_ny }
    if ($nx -lt 1) { $nx = [int]$c.flancos_x }
    if ($ny -lt 1) { $ny = [int]$c.flancos_y }
    return ($nx -ge 1 -and $ny -ge 1 -and $null -ne $c.s1_fin -and $null -ne $c.s2_fin)
}

# Declara el grid del workspace: [Xmax × Ymax] = flancos_x × flancos_y puntos Hall.
# Cada punto = 1 flanco (STEP cuentas). No sondea NxN — el mapa es lineal 0..Xmax, 0..Ymax.
function Build-WorkspaceGrid($c) {
    if (-not $c.phase2_done) { throw 'Build-WorkspaceGrid requiere Fase2' }
    $nx = [int]$c.flancos_x
    $ny = [int]$c.flancos_y
    if ($nx -lt 1 -or $ny -lt 1) { throw 'flancos_x/y invalidos — falta Phase1 span' }
    $xUmMax = [math]::Round([double]$c.x_mm_max * 1000.0, 0)
    $yUmMax = [math]::Round([double]$c.y_mm_max * 1000.0, 0)
    $umEdgeX = [double]$c.um_per_flanco_x
    $umEdgeY = [double]$c.um_per_flanco_y
    Set-CalProp $c 'grid_nx' $nx
    Set-CalProp $c 'grid_ny' $ny
    Set-CalProp $c 'grid_n' $null
    Set-CalProp $c 'grid_points' @()
    Set-CalProp $c 'x_um_max' $xUmMax
    Set-CalProp $c 'y_um_max' $yUmMax
    Set-CalProp $c 'phase2b_done' $true
    Set-CalProp $c 'phase2_mode' ("workspace_{0}x{1}" -f $nx, $ny)
    Set-CalProp $c 'grid_session' ((Get-Date).ToString('s'))
    Set-CalProp $c 'target_cmd_um' 100
    Set-CalProp $c 'point_tol_um' 100
    Write-Host ("========== WORKSPACE GRID = {0} x {1} puntos ==========" -f $nx, $ny) -ForegroundColor Magenta
    Write-Host ("  X: 0 .. {0} um   ({1} flancos, {2} um/flanco)" -f $xUmMax, $nx, $umEdgeX)
    Write-Host ("  Y: 0 .. {0} um   ({1} flancos, {2} um/flanco)" -f $yUmMax, $ny, $umEdgeY)
    Write-Host ("  Sensor X: {0} .. {1}   Y: {2} .. {3}" -f $c.s1_ini, $c.s1_fin, $c.s2_ini, $c.s2_fin)
    Write-Host ("  precision objetivo = 100 um/punto  |  quantum X={0} um  Y={1} um" -f $umEdgeX, $umEdgeY) -ForegroundColor Cyan
    Write-Host ("  total addressable = {0} puntos" -f ($nx * $ny)) -ForegroundColor Green
    return $c
}

function Format-Um([double]$Um) {
    return ([int][math]::Round($Um)).ToString([Globalization.CultureInfo]::InvariantCulture)
}

# Timestamp con milisegundos (todos los mensajes de cal).
function Get-Ts {
    return (Get-Date).ToString('HH:mm:ss.fff')
}

function Write-Cal {
    param(
        [Parameter(Mandatory)][string]$Msg,
        $Color = $null
    )
    $line = "{0}  {1}" -f (Get-Ts), $Msg
    if ($null -ne $Color) { Write-Host $line -ForegroundColor $Color }
    else { Write-Host $line }
    # Espejo UTF-8 (sin Tee-Object: Tee escribe UTF-16 y rompe el graficado)
    try {
        $live = if ($script:CAL_LIVE_LOG) { $script:CAL_LIVE_LOG }
                 else { Join-Path $PSScriptRoot 'cal_live.log' }
        $utf8 = New-Object System.Text.UTF8Encoding $false
        [System.IO.File]::AppendAllText($live, ($line + "`n"), $utf8)
    } catch {}
}

# Muestreo en vivo: ahora / objetivo / Δ / falta + dt.
#   Δ = ahora - tgt   (negativo = aún falta en +X/+Y)
#   falta = |Δ|
#   viaje = remanente en sentido de marcha (0 si ya pasó el tgt)
function Write-LiveSample {
    param(
        $c, $t,
        [string]$Tag = 'LIVE',
        [int]$DtMs = -1,
        [double]$TgtXum = [double]::NaN,
        [double]$TgtYum = [double]::NaN,
        [double]$RemXum = [double]::NaN,
        [double]$RemYum = [double]::NaN,
        [double]$SpanXum = [double]::NaN,
        [double]$SpanYum = [double]::NaN,
        [string]$Mode = ''
    )
    if (-not $t) { return }
    $um = Get-UmFromSensor $c ([int]$t.S1) ([int]$t.S2)
    $nx = [int][math]::Round($um.Xum)
    $ny = [int][math]::Round($um.Yum)
    $parts = @(
        $Tag
        ("S=({0},{1})" -f $t.S1, $t.S2)
        ("ahora=({0},{1})" -f (Format-Um $nx), (Format-Um $ny))
    )
    $haveTgt = (-not [double]::IsNaN($TgtXum)) -and (-not [double]::IsNaN($TgtYum))
    if ($haveTgt) {
        $tx = [int][math]::Round($TgtXum)
        $ty = [int][math]::Round($TgtYum)
        $dx = $nx - $tx
        $dy = $ny - $ty
        $parts += ("tgt=({0},{1})" -f (Format-Um $tx), (Format-Um $ty))
        # err = ahora - tgt (vector mapa: +X derecha, +Y arriba desde BL)
        $parts += ("err=({0},{1})" -f $dx, $dy)
        $parts += ("falta=({0},{1})" -f (Format-Um ([math]::Abs($dx))), (Format-Um ([math]::Abs($dy))))
        # % avance del tramo (0..100) usando span del movimiento
        $sx = if (-not [double]::IsNaN($SpanXum) -and $SpanXum -gt 0) { [double]$SpanXum } else { [math]::Max([math]::Abs($tx), 1.0) }
        $sy = if (-not [double]::IsNaN($SpanYum) -and $SpanYum -gt 0) { [double]$SpanYum } else { [math]::Max([math]::Abs($ty), 1.0) }
        $px = [int][math]::Max(0, [math]::Min(100, [math]::Round(100.0 * (1.0 - [math]::Abs($dx) / $sx))))
        $py = [int][math]::Max(0, [math]::Min(100, [math]::Round(100.0 * (1.0 - [math]::Abs($dy) / $sy))))
        $parts += ("avance=({0}%,{1}%)" -f $px, $py)
    }
    if (-not [double]::IsNaN($RemXum) -or -not [double]::IsNaN($RemYum)) {
        $rx = if ([double]::IsNaN($RemXum)) { '-' } else { Format-Um $RemXum }
        $ry = if ([double]::IsNaN($RemYum)) { '-' } else { Format-Um $RemYum }
        $parts += ("viaje=({0},{1})" -f $rx, $ry)
    }
    if ($Mode) { $parts += $Mode }
    if ($t.PSObject.Properties['PotA'] -and $t.PSObject.Properties['PotB']) {
        $parts += ("Pot={0},{1}" -f $t.PotA, $t.PotB)
    }
    if ($t.PSObject.Properties['Estado'] -and $t.Estado) {
        $parts += ("Est={0}" -f $t.Estado)
    }
    if ($DtMs -ge 0) { $parts += ("dt={0}ms" -f $DtMs) }
    Write-Cal ($parts -join ' ')
    # Marca explícita en CSV para graficar (además del stream UART)
    Write-UmSample $c $t $Tag
}

# Power-to-move (entrada u) — bandas en cal_config.ps1
#   X cruise: CAL_CRUISE_X_MIN..MAX (17..19)
#   Y cruise: CAL_CRUISE_Y_MIN..MAX (15..16)
#   Brake:    CAL_BRAKE_PCT_MIN..MAX (21..22) vía Clamp-BrakePct / Do-Brake
function Clamp-MotorPct([int]$Pct, [string]$Axis = 'Y') {
    if ($Axis -eq 'X') {
        $lo = [int]$script:CAL_CRUISE_X_MIN; $hi = [int]$script:CAL_CRUISE_X_MAX
        if ($Pct -lt $lo) { return $lo }
        if ($Pct -gt $hi) { return $hi }
        return $Pct
    }
    $lo = [int]$script:CAL_CRUISE_Y_MIN; $hi = [int]$script:CAL_CRUISE_Y_MAX
    if ($Pct -lt $lo) { return $lo }
    if ($Pct -gt $hi) { return $hi }
    return $Pct
}

function Get-CruisePct([string]$Axis = 'Y', $c = $null) {
    if ($Axis -eq 'X') {
        $p = [int]$script:CAL_CRUISE_X
        if ($c -and $c.PSObject.Properties['move_pct_x'] -and $c.move_pct_x) { $p = [int]$c.move_pct_x }
        elseif ($c -and $c.PSObject.Properties['cruise_pct_x'] -and $c.cruise_pct_x) { $p = [int]$c.cruise_pct_x }
        return (Clamp-MotorPct $p 'X')
    }
    $p = [int]$script:CAL_CRUISE_Y
    if ($c -and $c.PSObject.Properties['move_pct_y'] -and $c.move_pct_y) { $p = [int]$c.move_pct_y }
    elseif ($c -and $c.PSObject.Properties['cruise_pct_y'] -and $c.cruise_pct_y) { $p = [int]$c.cruise_pct_y }
    return (Clamp-MotorPct $p 'Y')
}

function Get-GridNode($c, [int]$I, [int]$J) {
    $n = [int]$c.grid_n
    foreach ($p in @($c.grid_points)) {
        if ([int]$p.i -eq $I -and [int]$p.j -eq $J) { return $p }
    }
    throw ("Grid node ($I,$J) missing (n=$n)")
}

# Bilineal sobre grid físico medido (mm regulares → Sensor real).
function Get-SensorFromMmGrid($c, [double]$Xmm, [double]$Ymm) {
    $n = [int]$c.grid_n
    $xmax = [double]$c.x_mm_max
    $ymax = [double]$c.y_mm_max
    $Xmm = [math]::Max(0.0, [math]::Min($xmax, $Xmm))
    $Ymm = [math]::Max(0.0, [math]::Min($ymax, $Ymm))
    $dx = $xmax / ($n - 1)
    $dy = $ymax / ($n - 1)
    $i0 = [int][math]::Floor($Xmm / $dx)
    $j0 = [int][math]::Floor($Ymm / $dy)
    if ($i0 -gt ($n - 2)) { $i0 = $n - 2 }
    if ($j0 -gt ($n - 2)) { $j0 = $n - 2 }
    if ($i0 -lt 0) { $i0 = 0 }
    if ($j0 -lt 0) { $j0 = 0 }
    $x0 = $i0 * $dx; $x1 = ($i0 + 1) * $dx
    $y0 = $j0 * $dy; $y1 = ($j0 + 1) * $dy
    $tx = if (($x1 - $x0) -gt 1e-9) { ($Xmm - $x0) / ($x1 - $x0) } else { 0.0 }
    $ty = if (($y1 - $y0) -gt 1e-9) { ($Ymm - $y0) / ($y1 - $y0) } else { 0.0 }
    $tx = [math]::Max(0.0, [math]::Min(1.0, $tx))
    $ty = [math]::Max(0.0, [math]::Min(1.0, $ty))
    $p00 = Get-GridNode $c $i0 $j0
    $p10 = Get-GridNode $c ($i0 + 1) $j0
    $p01 = Get-GridNode $c $i0 ($j0 + 1)
    $p11 = Get-GridNode $c ($i0 + 1) ($j0 + 1)
    $s1 = (1 - $tx) * (1 - $ty) * [double]$p00.s1 + $tx * (1 - $ty) * [double]$p10.s1 +
          (1 - $tx) * $ty * [double]$p01.s1 + $tx * $ty * [double]$p11.s1
    $s2 = (1 - $tx) * (1 - $ty) * [double]$p00.s2 + $tx * (1 - $ty) * [double]$p10.s2 +
          (1 - $tx) * $ty * [double]$p01.s2 + $tx * $ty * [double]$p11.s2
    $s1i = [int][math]::Round($s1)
    $s2i = [int][math]::Round($s2)
    $s1i = [int]($c.s1_ini + [math]::Round(($s1i - $c.s1_ini) / [double]$script:CAL_STEP) * $script:CAL_STEP)
    $s2i = [int]($c.s2_ini + [math]::Round(($s2i - $c.s2_ini) / [double]$script:CAL_STEP) * $script:CAL_STEP)
    $s1i = [math]::Max([int]$c.s1_ini, [math]::Min([int]$c.s1_fin, $s1i))
    $s2i = [math]::Max([int]$c.s2_ini, [math]::Min([int]$c.s2_fin, $s2i))
    return [pscustomobject]@{ S1 = $s1i; S2 = $s2i; Mode = 'grid_bilinear'; Cell = @($i0, $j0) }
}

function Get-SensorFromMm($c, [double]$Xmm, [double]$Ymm) {
    # Workspace = grid Xmax×Ymax flancos → mapa lineal. Solo bilineal si hubo sondeo NxN legacy.
    if ($c.grid_points -and @($c.grid_points).Count -ge 4 -and $c.grid_n -and [int]$c.grid_n -ge 2) {
        return Get-SensorFromMmGrid $c $Xmm $Ymm
    }
    $t = Get-SensorFromMmLinear $c $Xmm $Ymm
    return [pscustomobject]@{ S1 = $t.S1; S2 = $t.S2; Mode = 'workspace_linear' }
}

# Quantize a Δmm to whole Hall edges (best available vs 25 µm target).
function Quantize-DeltaMm($c, [string]$Axis, [double]$Dmm) {
    $umEdge = if ($Axis -eq 'X') { [double]$c.um_per_flanco_x } else { [double]$c.um_per_flanco_y }
    if ($umEdge -le 0) { throw "Missing um_per_flanco for $Axis" }
    $edges = [int][math]::Round(($Dmm * 1000.0) / $umEdge)
    if ($edges -eq 0 -and [math]::Abs($Dmm) -ge 1e-6) { $edges = if ($Dmm -gt 0) { 1 } else { -1 } }
    $mmQ = $edges * $umEdge / 1000.0
    return [pscustomobject]@{ Edges = $edges; Mm = $mmQ; UmPerEdge = $umEdge }
}

# Pin sign for Sensor-up (free / upper-right). Prefer cal.json sense_x/sense_y;
# fallback hardcoded: X pot+, Y pot- (inverted poles) — only for sense-ID itself.
function Get-PinSign([string]$Axis, [int]$WantSensorUp) {
    $sense = $null
    try {
        $c = Read-Cal
        if ($Axis -eq 'X' -and ($c.PSObject.Properties.Name -contains 'sense_x') -and $null -ne $c.sense_x -and [int]$c.sense_x -ne 0) {
            $sense = [int]$c.sense_x
        } elseif ($Axis -eq 'Y' -and ($c.PSObject.Properties.Name -contains 'sense_y') -and $null -ne $c.sense_y -and [int]$c.sense_y -ne 0) {
            $sense = [int]$c.sense_y
        }
    } catch {}
    if ($null -eq $sense) {
        $sense = if ($Axis -eq 'X') { 1 } else { -1 }
    }
    if ($WantSensorUp -ge 0) { return $sense }
    return (-1 * $sense)
}

function Fire-F($sp, [string]$Axis, [int]$Pot, [int]$N, [int]$K) {
    $other = if ($Axis -eq 'X') { 'Y' } else { 'X' }
    Lock-Axis $sp $other
    $sp.WriteLine("F,$Axis,$Pot,$N,$K")
    $t0 = Get-Date
    $limit = 2500 + [int](($N * 37) / 1000)
    if ($limit -gt 12000) { $limit = 12000 }
    while (((Get-Date) - $t0).TotalMilliseconds -lt $limit) {
        try {
            $raw = $sp.ReadLine()
            Note-TeleLine $raw
            $f = Parse-Fdone $raw
            if ($f) {
                Lock-Axis $sp $other
                return $f
            }
        } catch {}
    }
    Lock-Axis $sp $other
    return $null
}

# G,axis,pot,Sabs — FPGA drives until Sensor hits absolute count, then brake.
function Fire-G($sp, [string]$Axis, [int]$Pot, [int]$Sabs, [int]$TimeoutMs = 90000) {
    if ($Sabs -lt 0) { $Sabs = 0 }
    $other = if ($Axis -eq 'X') { 'Y' } else { 'X' }
    Lock-Axis $sp $other
    $sp.WriteLine("G,$Axis,$Pot,$Sabs")
    $t0 = Get-Date
    $lastLog = Get-Date
    while (((Get-Date) - $t0).TotalMilliseconds -lt $TimeoutMs) {
        try {
            $raw = $sp.ReadLine()
            Note-TeleLine $raw
            $f = Parse-Fdone $raw
            if ($f -and ($f.Kind -eq 'G' -or $f.Kind -eq 'F')) {
                Lock-Axis $sp $other
                return $f
            }
            if ($raw -match '^[+-]\d{3},' -and (((Get-Date) - $lastLog).TotalMilliseconds -ge 500)) {
                $p = $raw.Split(',')
                if ($p.Count -ge 6) {
                    Write-Cal ("  G-live S1={0} S2={1} Pot={2} Est={3}" -f `
                        [int]$p[4], [int]$p[5], $p[0], $p[6].Trim())
                    $lastLog = Get-Date
                }
            }
        } catch {}
    }
    Lock-Axis $sp $other
    Write-Cal ("Fire-G timeout {0}→{1}" -f $Axis, $Sabs) Yellow
    return $null
}

# Coarse A crawl until within FineEdges of target (re-assert A vs 300 ms stall).
# Bumps % if Sensor stuck (stiction near ends). Never trusts FDONE.
function Crawl-TowardSensor {
    param(
        $sp,
        [string]$Axis,
        [int]$STarget,
        [int]$WantUp,
        [int]$CrawlPct = 15,
        [int]$CrawlPctMax = 18,
        [int]$FineEdges = 6,
        [int]$TimeoutSec = 120
    )
    $pin = Get-PinSign $Axis $WantUp
    $pct = $CrawlPct
    $fineAcc = $FineEdges * $script:CAL_STEP
    $t0 = Get-Date
    $lastReport = -1
    $lastS = $null
    $stillMs = 0
    while (((Get-Date) - $t0).TotalSeconds -lt $TimeoutSec) {
        $px = 0; $py = 0
        if ($Axis -eq 'X') { $px = $pin * $pct } else { $py = $pin * $pct }
        $sp.WriteLine("A,$px,$py")
        Start-Sleep -Milliseconds 40
        $t = Snap-Tele $sp 60
        if (-not $t) { continue }
        $s = if ($Axis -eq 'X') { $t.S1 } else { $t.S2 }
        # Runaway / noise: large jump opposite to commanded direction
        if ($null -ne $lastS) {
            $jump = ($s - $lastS) * $WantUp
            if ($jump -lt -(40 * $script:CAL_STEP)) {
                Do-Brake $sp
                throw ("Sensor reverse-jump $Axis $($lastS)->$s — freno")
            }
        }
        $remain = ($STarget - $s) * $WantUp
        if ($remain -le 0) {
            # Already at/past target — brake immediately (no slam past locked min).
            Do-Brake $sp
            return $t
        }
        if ($remain -le $fineAcc) {
            Do-Brake $sp
            return $t
        }
        # Hold mandate crawl % (15); do not drop below CrawlPct near target.
        $pct = $CrawlPct
        if ($null -ne $lastS -and $s -eq $lastS) {
            $stillMs += 100
            if ($stillMs -ge 600) {
                # Toward MIN: only accept flat as end-stop when already near target.
                # Mid-travel stiction must escalate / reverse-bump, not re-define origin.
                if ($WantUp -lt 0 -and $remain -le [math]::Max($fineAcc, 8 * $script:CAL_STEP)) {
                    Do-Brake $sp
                    Write-Host ("  crawl {0}: flat near target S={1} — stop (no grind)" -f $Axis, $s)
                    return $t
                }
                if ($pct -lt $CrawlPctMax) {
                    $pct = [math]::Min($CrawlPctMax, $pct + 5)
                    Write-Host ("  crawl stuck → {0}%" -f $pct)
                    $stillMs = 0
                } else {
                    # Reverse bump to break mid-travel bind, then resume.
                    $bump = -($pin * [math]::Min(35, $pct))
                    $bx = 0; $by = 0
                    if ($Axis -eq 'X') { $bx = $bump } else { $by = $bump }
                    Write-Host ("  crawl {0}: reverse bump then resume @ {1}%" -f $Axis, $pct)
                    $sp.WriteLine("A,$bx,$by"); Start-Sleep -Milliseconds 180; Do-Brake $sp
                    $stillMs = 0
                    $lastS = $null  # intentional bump — don't trip reverse-jump guard
                }
            }
        } else {
            $stillMs = 0
            $lastS = $s
        }
        if ([math]::Abs($s - $lastReport) -ge (20 * $script:CAL_STEP)) {
            Write-Host ("  crawl $Axis S={0} remainAcc={1} pct={2}" -f $s, $remain, $pct)
            $lastReport = $s
        }
    }
    Do-Brake $sp
    throw "Timeout crawl $Axis -> $STarget"
}

# Closed-loop: A coarse if far, then F bursts; stop when Sensor target reached.
# Progress = tele Sensor delta only. FDONE edges without Sensor change = fail/retry.
function Move-ToSensor {
    param(
        $sp, $c,
        [string]$Axis,
        [int]$STarget,
        [int]$Pct = 15,
        [int]$PctMax = 18,
        [int]$SenseN = 25,
        [int]$MaxEdgesPerBurst = 4,
        [int]$TimeoutSec = 180,
        [switch]$NoCrawl
    )
    $t = Snap-Tele $sp 300
    if (-not $t) { throw "Sin telemetria en Move-ToSensor" }
    $sNow = if ($Axis -eq 'X') { $t.S1 } else { $t.S2 }
    $wantUp = if ($STarget -ge $sNow) { 1 } else { -1 }
    $pin = Get-PinSign $Axis $wantUp
    $remain0 = ($STarget - $sNow) * $wantUp
    if ($remain0 -le 0) {
        Do-Brake $sp
        return $t
    }

    # Minimum-effort: prefer cal.json crawl_pct (15%). Never inflate above PctMax unless stuck path.
    $crawlPct = 15
    if ($c.crawl_pct -and [int]$c.crawl_pct -gt 0) { $crawlPct = [int]$c.crawl_pct }
    if ($Pct -gt 0) { $crawlPct = [math]::Min($crawlPct, $Pct) }
    if (-not $NoCrawl -and $remain0 -gt (8 * $script:CAL_STEP)) {
        $cPct = $crawlPct
        $cMax = [math]::Max($cPct, [math]::Min(18, $PctMax))
        $fineE = if ($wantUp -lt 0) { 60 } else { 25 }
        Write-Host ("  coarse A ~{0}%..{1}% -> cerca de {2} (fineE={3})" -f $cPct, $cMax, $STarget, $fineE)
        [void](Crawl-TowardSensor $sp $Axis $STarget $wantUp -CrawlPct $cPct -CrawlPctMax $cMax -FineEdges $fineE)
    }

    $pct = $Pct
    $n = $SenseN
    $t0 = Get-Date
    $guard = 0
    $zeroStreak = 0
    while ($guard -lt 50000) {
        $guard++
        if (((Get-Date) - $t0).TotalSeconds -gt $TimeoutSec) {
            Do-Brake $sp
            throw "Timeout Move-ToSensor $Axis -> $STarget (S=$sNow)"
        }
        $t = Snap-Tele $sp 120
        if (-not $t) { continue }
        $sNow = if ($Axis -eq 'X') { $t.S1 } else { $t.S2 }
        $remainAcc = ($STarget - $sNow) * $wantUp
        if ($remainAcc -le 0) { break }

        $remainEdges = [int][math]::Ceiling($remainAcc / [double]$script:CAL_STEP)
        $k = [math]::Max(1, [math]::Min($MaxEdgesPerBurst, $remainEdges))
        $pot = $pin * $pct
        $sBefore = $sNow
        $fd = Fire-F $sp $Axis $pot $n $k
        $t = Snap-Tele $sp 150
        if (-not $t) { continue }
        $sNow = if ($Axis -eq 'X') { $t.S1 } else { $t.S2 }
        $dAcc = ($sNow - $sBefore) * $wantUp
        # Regression (spring-back): re-engage coarse A instead of escalating useless F.
        if ($dAcc -lt -($script:CAL_STEP) -and $remainAcc -gt (8 * $script:CAL_STEP)) {
            Write-Host ("  Move-ToSensor {0}: Sensor regress S={1} — re-crawl" -f $Axis, $sNow) -ForegroundColor Yellow
            $cPct = [math]::Min(28, [math]::Max(18, $crawlPct))
            $cMax = [math]::Max(35, [math]::Min(55, $PctMax))
            [void](Crawl-TowardSensor $sp $Axis $STarget $wantUp -CrawlPct $cPct -CrawlPctMax $cMax -FineEdges 12)
            $zeroStreak = 0
            continue
        }
        if ($dAcc -lt $script:CAL_STEP) {
            $zeroStreak++
            $fdE = 0; if ($fd) { $fdE = $fd.Ep + $fd.En }
            if ($fdE -ge 1) {
                Write-Host ("  FDONE={0} pero Sensor quieto S={1} — no cuenta" -f $fdE, $sNow) -ForegroundColor Yellow
            }
            # Toward MIN: accept flat only when already near target (not mid-span stick).
            if ($wantUp -lt 0 -and $zeroStreak -ge 3 -and $remainAcc -le (8 * $script:CAL_STEP)) {
                Do-Brake $sp
                Write-Host ("  Move-ToSensor {0}: flat near target S={1} — accept (no grind)" -f $Axis, $sNow)
                break
            }
            # Sticky X toward MAX: short A assist when F reports edges but Sensor quiet.
            if ($wantUp -gt 0 -and $fdE -ge 1 -and $zeroStreak -ge 2) {
                $px = 0; $py = 0
                if ($Axis -eq 'X') { $px = $pin * [math]::Min($PctMax, $pct) } else { $py = $pin * [math]::Min($PctMax, $pct) }
                $sp.WriteLine("A,$px,$py"); Start-Sleep -Milliseconds 80; Do-Brake $sp
            }
            if ($n -lt 120) { $n = [math]::Min(120, $n + 10) }
            elseif ($pct -lt $PctMax) {
                $pct = [math]::Min($PctMax, $pct + 5)
                $n = $SenseN
                Write-Host ("  ↑ pct={0} n={1} (Sensor sin avance)" -f $pct, $n)
            } elseif ($zeroStreak -gt 8 -and $wantUp -lt 0) {
                $bump = -($pin * [math]::Min(40, $pct))
                $bx = 0; $by = 0
                if ($Axis -eq 'X') { $bx = $bump } else { $by = $bump }
                Write-Host ("  Move-ToSensor {0}: reverse bump (mid stick)" -f $Axis)
                $sp.WriteLine("A,$bx,$by"); Start-Sleep -Milliseconds 200; Do-Brake $sp
                $zeroStreak = 0
            } elseif ($zeroStreak -gt 15) {
                Do-Brake $sp
                throw "Sin movimiento Sensor $Axis @ $PctMax% (S=$sNow target=$STarget)"
            }
            continue
        }
        $zeroStreak = 0
        if ((($sNow - $STarget) * $wantUp) -gt $script:CAL_STEP) {
            Do-Brake $sp
            Write-Host ("  overshoot cap $Axis S={0} target={1}" -f $sNow, $STarget) -ForegroundColor Yellow
            break
        }
    }
    Do-Brake $sp
    $t = Snap-Tele $sp 250
    return $t
}

# Trayectoria guiada por mapa. UNA sola dirección: cruise A continuo lejos,
# freno al acercarse, pulsos cortos al final. NUNCA invierte (evita oscilar).
function Guide-AxisToSensor {
    param(
        $sp, $c,
        [string]$Axis,
        [int]$STarget,
        [int]$Pct = 16,
        [int]$TimeoutSec = 120
    )
    $t = Snap-Tele $sp 200
    if (-not $t) { throw "Sin telemetria Guide-AxisToSensor" }
    $s0 = if ($Axis -eq 'X') { [int]$t.S1 } else { [int]$t.S2 }
    $wantUp = if ($STarget -ge $s0) { 1 } else { -1 }
    $pin = Get-PinSign $Axis $wantUp
    $tol = 3 * $script:CAL_STEP
    # Y es más rápida: cortar cruise antes
    $cruiseStop = if ($Axis -eq 'Y') { 90 * $script:CAL_STEP } else { 45 * $script:CAL_STEP }
    $t0 = Get-Date
    $last = $s0
    $px0 = 0; $py0 = 0
    if ($Axis -eq 'X') { $px0 = $pin * $Pct } else { $py0 = $pin * $Pct }

    # --- Cruise continuo (sin freno por tick = sin avanza/retrocede) ---
    $sp.WriteLine("A,$px0,$py0")
    while (((Get-Date) - $t0).TotalSeconds -lt $TimeoutSec) {
        $t = Snap-Tele $sp 35; if (-not $t) { continue }
        $s = if ($Axis -eq 'X') { [int]$t.S1 } else { [int]$t.S2 }
        $remain = ($STarget - $s) * $wantUp
        if ($remain -le $cruiseStop -or $remain -le $tol -or $remain -lt 0) {
            Do-Brake $sp
            break
        }
        # reafirma misma dirección (nunca al revés)
        $sp.WriteLine("A,$px0,$py0")
        if ([math]::Abs($s - $last) -ge (20 * $script:CAL_STEP)) {
            Write-Host ("  guide {0} CRUISE S={1} → {2} remain={3}" -f $Axis, $s, $STarget, $remain)
            $last = $s
        }
    }

    # Sin FINE: cruise hasta tol y freno
    Do-Brake $sp
    return (Snap-Tele $sp 200)
}

function Get-UmFromSensor($c, [int]$S1, [int]$S2) {
    $mm = Get-MmFromSensor $c $S1 $S2
    return [pscustomobject]@{
        Xum = [math]::Round([double]$mm.X * 1000.0, 1)
        Yum = [math]::Round([double]$mm.Y * 1000.0, 1)
    }
}

# Tras Apply-SenseInv: +cmd sube Sensor. No mezclar con Get-PinSign (doble inv).
function Get-SensorCmdSign([int]$SNow, [int]$STgt) {
    $d = [math]::Sign($STgt - $SNow)
    if ($d -eq 0) { return 1 }
    return $d
}

function Send-AutoT {
    param($sp, [int]$S1c, [int]$S2c, [int]$Px, [int]$Py)
    $sp.WriteLine('B'); Start-Sleep -Milliseconds 50
    try { $sp.DiscardInBuffer() } catch {}
    $cmd = "T,$S1c,$S2c,$Px,$Py"
    foreach ($try in 1..4) {
        $sp.WriteLine($cmd)
        Start-Sleep -Milliseconds 90
        $tt = Snap-Tele $sp 140
        if ($tt -and $tt.Estado -match 'AUTO') {
            Write-Cal ("T OK try={0} Pot={1},{2} {3}" -f $try, $tt.PotA, $tt.PotB, $cmd) Cyan
            return $tt
        }
    }
    Write-Cal ("T FAIL lastEst={0} {1}" -f $(if ($tt) { $tt.Estado } else { '?' }), $cmd) Yellow
    return $null
}

# Guía a Sensor — v5: AUTO-PID (T) es el lazo. A solo patada anti-stiction.
# Requiere Apply-SenseInv en la sesión (I → +cmd = Sensor↑).
function Guide-ToSensorXY {
    param(
        $sp, $c,
        [int]$S1t, [int]$S2t,
        [int]$Pct = 16,
        [int]$TimeoutSec = 90,
        [double]$TolUm = 0
    )
    # Crucero: X usa al menos CAL_CRUISE_X (18), nunca quedarse en piso 17 si hay banda
    $PctX = Clamp-MotorPct ([math]::Max((Get-CruisePct 'X' $c), [int]$script:CAL_CRUISE_X)) 'X'
    $PctY = Clamp-MotorPct (Get-CruisePct 'Y' $c) 'Y'
    $ucx = [double]$c.um_per_count_x; if ($ucx -le 0) { $ucx = 1.0 }
    $ucy = [double]$c.um_per_count_y; if ($ucy -le 0) { $ucy = 1.0 }
    if ($TolUm -le 0) { $TolUm = Get-GuideTolUm $c }
    $progressStep = 2 * $script:CAL_STEP
    $t0 = Get-Date
    $t = Snap-Tele $sp 100
    if (-not $t) { throw 'Sin telemetria Guide-ToSensorXY' }
    $s1start = [int]$t.S1; $s2start = [int]$t.S2
    $wantX = ([math]::Abs($S1t - $s1start) * $ucx -gt $TolUm)
    $wantY = ([math]::Abs($S2t - $s2start) * $ucy -gt $TolUm)
    $umT = Get-UmFromSensor $c $S1t $S2t
    $spanX0 = [math]::Max(1.0, [math]::Abs($S1t - $s1start) * $ucx)
    $spanY0 = [math]::Max(1.0, [math]::Abs($S2t - $s2start) * $ucy)
    Write-Cal ("→ tgt=({0}, {1}) um  PID-T  S0=({2},{3}) span=({4},{5}) cruise={6}/{7}" -f `
        (Format-Um $umT.Xum), (Format-Um $umT.Yum), $s1start, $s2start,
        (Format-Um $spanX0), (Format-Um $spanY0), $PctX, $PctY)
    Write-LiveSample $c $t 'START' -DtMs 0 -TgtXum $umT.Xum -TgtYum $umT.Yum `
        -RemXum $spanX0 -RemYum $spanY0 -SpanXum $spanX0 -SpanYum $spanY0 -Mode 'init'

    if (-not $wantX -and -not $wantY) {
        Do-BrakeSoft $sp
        Write-Cal 'ya en tol — sin move'
        return $t
    }

    # umax en banda crucero. Eje activo: su cruise; idle: mismo piso de banda (simétrico).
    $s1cmd = if ($wantX) { $S1t } else { $s1start }
    $s2cmd = if ($wantY) { $S2t } else { $s2start }
    $umaxX = $PctX
    $umaxY = $PctY
    $pBoth = [math]::Max($umaxX, $umaxY)
    $umaxX = Clamp-MotorPct $pBoth 'X'
    $umaxY = Clamp-MotorPct $pBoth 'Y'
    # 2 flancos ≈ cuantización Hall; aceptar settle sin pelear 1 flanco
    $idleTolCounts = 2 * $script:CAL_STEP
    $settleN = 0

    $ta = Send-AutoT $sp $s1cmd $s2cmd $umaxX $umaxY
    if (-not $ta) { throw 'Guide: FPGA no entro en AUTO (T)' }

    $lastLog = Get-Date
    $lastS1 = [int]$ta.S1; $lastS2 = [int]$ta.S2
    $stillSince = Get-Date
    $kickN = 0
    $idleFixN = 0
    $lastIdleFix = [datetime]::MinValue

    while (((Get-Date) - $t0).TotalSeconds -lt $TimeoutSec) {
        $t = Snap-Tele $sp 50
        if (-not $t) { continue }
        $s1 = [int]$t.S1; $s2 = [int]$t.S2
        $errX = [math]::Abs($S1t - $s1) * $ucx
        $errY = [math]::Abs($S2t - $s2) * $ucy
        $remX = if ($wantX) { $errX } else { 0.0 }
        $remY = if ($wantY) { $errY } else { 0.0 }
        # |err| ≤ TolUm (±100) → ACEPTAR YA. Sin 2ª muestra, sin re-check post-brake
        # (re-T/Brake@21 sacaban de tol un flanco y re-cazaban 83↔166).
        $tolSettle = $TolUm
        $okX = (-not $wantX) -or ($errX -le $tolSettle)
        $okY = (-not $wantY) -or ($errY -le $tolSettle)

        if (((Get-Date) - $lastLog).TotalMilliseconds -ge 250) {
            Write-LiveSample $c $t 'LIVE' -DtMs 0 -TgtXum $umT.Xum -TgtYum $umT.Yum `
                -RemXum $remX -RemYum $remY -SpanXum $spanX0 -SpanYum $spanY0 -Mode 'PID'
            $lastLog = Get-Date
        }

        if ($okX -and $okY) {
            Write-Cal ("OK PID err=({0},{1})um ≤ tol={2} — lock sin T@21" -f `
                (Format-Um $errX), (Format-Um $errY), (Format-Um $tolSettle)) Green
            break
        }

        # Idle drift ≥2 flancos (solo si aún NO en tol)
        $idleDriftX = (-not $wantX) -and ([math]::Abs($s1 - $s1cmd) -ge $idleTolCounts)
        $idleDriftY = (-not $wantY) -and ([math]::Abs($s2 - $s2cmd) -ge $idleTolCounts)
        if (($idleDriftX -or $idleDriftY) -and $idleFixN -lt 6 -and `
            (((Get-Date) - $lastIdleFix).TotalMilliseconds -ge 500)) {
            $idleFixN++
            $lastIdleFix = Get-Date
            if ($idleDriftX) {
                Write-Cal ("idle-hold X drift S1={0} lock={1} → re-T {2}%/{3}% (sim)" -f `
                    $s1, $s1cmd, $umaxX, $umaxY) Yellow
            }
            if ($idleDriftY) {
                Write-Cal ("idle-hold Y drift S2={0} lock={1} → re-T {2}%/{3}% (sim)" -f `
                    $s2, $s2cmd, $umaxX, $umaxY) Yellow
            }
            [void](Send-AutoT $sp $s1cmd $s2cmd $umaxX $umaxY)
        }

        $progress = ($wantX -and ([math]::Abs($s1 - $lastS1) -ge $progressStep)) -or `
                    ($wantY -and ([math]::Abs($s2 - $lastS2) -ge $progressStep))
        if ($progress) { $lastS1 = $s1; $lastS2 = $s2; $stillSince = Get-Date }

        if ($t.Estado -notmatch 'AUTO') {
            [void](Send-AutoT $sp $s1cmd $s2cmd $umaxX $umaxY)
            $stillSince = Get-Date
            continue
        }

        # Cerca del target (98–99% / 1–3 flancos): G remata — T@18 se corta corto
        $nearX = $wantX -and ($errX -gt $tolSettle) -and ($errX -le (4.0 * $tolSettle))
        $nearY = $wantY -and ($errY -gt $tolSettle) -and ($errY -le (4.0 * $tolSettle))
        if (((Get-Date) - $stillSince).TotalMilliseconds -ge 900 -and ($nearX -or $nearY)) {
            $pG = [math]::Max($umaxX, [int]$script:CAL_CRUISE_X)
            if ($nearX) {
                $sgn = Get-SensorCmdSign $s1 $S1t
                if ($sgn -eq 0) { $sgn = 1 }
                Write-Cal ("  remate G X pot={0} → S={1} (faltan {2} um)" -f ($sgn * $pG), $S1t, (Format-Um $errX)) Yellow
                Do-BrakeSoft $sp
                [void](Fire-G $sp 'X' ($sgn * $pG) $S1t 20000)
            }
            if ($nearY) {
                $sgn = Get-SensorCmdSign $s2 $S2t
                if ($sgn -eq 0) { $sgn = 1 }
                $pGy = Clamp-MotorPct $umaxY 'Y'
                Write-Cal ("  remate G Y pot={0} → S={1} (faltan {2} um)" -f ($sgn * $pGy), $S2t, (Format-Um $errY)) Yellow
                Do-BrakeSoft $sp
                [void](Fire-G $sp 'Y' ($sgn * $pGy) $S2t 20000)
            }
            [void](Send-AutoT $sp $s1cmd $s2cmd $umaxX $umaxY)
            $stillSince = Get-Date
            continue
        }

        # Stiction lejos: +1% en banda + patada A
        if (((Get-Date) - $stillSince).TotalMilliseconds -ge 1500) {
            $kickN++
            if ($kickN -ge 12) {
                Do-BrakeSoft $sp
                Write-Cal ("STALL ABORT S=({0},{1}) tgt=({2},{3}) kicks={4} umax={5},{6}" -f `
                    $s1, $s2, $s1cmd, $s2cmd, $kickN, $umaxX, $umaxY) Red
                Write-UmSample $c $t 'STALL'
                break
            }
            $umaxX = Clamp-MotorPct ($umaxX + 1) 'X'
            $umaxY = Clamp-MotorPct ([math]::Max($umaxY, [math]::Min($script:CAL_CRUISE_Y_MAX, $umaxX))) 'Y'
            $pKick = [math]::Max($umaxX, $umaxY)
            $ka = 0; $kb = 0
            if ($wantX) { $ka = (Get-SensorCmdSign $s1 $S1t) * $pKick }
            if ($wantY) { $kb = (Get-SensorCmdSign $s2 $S2t) * $pKick }
            if ($wantX -and -not $wantY) { $kb = 0 }
            if ($wantY -and -not $wantX) { $ka = 0 }
            $kickMs = [math]::Min(180, 80 + 30 * $kickN)
            Write-Cal ("stiction kick#{0} A,{1},{2} {3}ms → T umax={4},{5} Pot={6},{7}" -f `
                $kickN, $ka, $kb, $kickMs, $umaxX, $umaxY, $t.PotA, $t.PotB) Yellow
            $sp.WriteLine("A,$ka,$kb")
            Start-Sleep -Milliseconds $kickMs
            [void](Send-AutoT $sp $s1cmd $s2cmd $umaxX $umaxY)
            $stillSince = Get-Date
        }
    }
    # Lock final ±TolUm: Soft + G remate si el freno/slip sacó del target (NO T@21 suelto).
    $tolSettle = $TolUm
    for ($fix = 0; $fix -lt 4; $fix++) {
        Do-BrakeSoft $sp
        Start-Sleep -Milliseconds 80
        $t = Snap-Tele $sp 180 -Latest
        if (-not $t) { continue }
        $s1 = [int]$t.S1; $s2 = [int]$t.S2
        $errX = [math]::Abs($S1t - $s1) * $ucx
        $errY = [math]::Abs($S2t - $s2) * $ucy
        $badX = $wantX -and ($errX -gt $tolSettle)
        $badY = $wantY -and ($errY -gt $tolSettle)
        # También corregir eje idle si se fue > tol (brake cruzado)
        if (-not $wantX -and ([math]::Abs($s1 - $s1cmd) * $ucx -gt $tolSettle)) { $badX = $true; $S1t = $s1cmd }
        if (-not $wantY -and ([math]::Abs($s2 - $s2cmd) * $ucy -gt $tolSettle)) { $badY = $true; $S2t = $s2cmd }
        if (-not $badX -and -not $badY) { break }
        Write-Cal ("  post-lock fuera tol err=({0},{1}) — G remate #{2}" -f `
            (Format-Um $errX), (Format-Um $errY), ($fix + 1)) Yellow
        if ($badX) {
            $sgn = Get-SensorCmdSign $s1 $S1t
            if ($sgn -eq 0) { $sgn = 1 }
            [void](Fire-G $sp 'X' ($sgn * [int]$script:CAL_CRUISE_X) $S1t 15000)
        }
        if ($badY) {
            $sgn = Get-SensorCmdSign $s2 $S2t
            if ($sgn -eq 0) { $sgn = 1 }
            [void](Fire-G $sp 'Y' ($sgn * [int]$script:CAL_CRUISE_Y_MAX) $S2t 15000)
        }
    }
    Do-BrakeSoft $sp
    # Hold corto T al target exacto @ cruise (no brake%), luego soft — asegura sin empujar
    [void](Send-AutoT $sp $S1t $S2t $umaxX $umaxY)
    Start-Sleep -Milliseconds 120
    Do-BrakeSoft $sp
    $t = Snap-Tele $sp 200 -Latest
    if ($t) {
        $um = Get-UmFromSensor $c ([int]$t.S1) ([int]$t.S2)
        $dx = [double]$um.Xum - [double]$umT.Xum
        $dy = [double]$um.Yum - [double]$umT.Yum
        $elapsed = [int]((Get-Date) - $t0).TotalMilliseconds
        Write-Cal ("llegada S=({0},{1}) um=({2},{3}) err=({4},{5}) um  elapsed={6}ms Est={7}" -f `
            $t.S1, $t.S2, (Format-Um $um.Xum), (Format-Um $um.Yum), (Format-Um $dx), (Format-Um $dy),
            $elapsed, $t.Estado)
        if ([math]::Abs($dx) -gt $TolUm -or [math]::Abs($dy) -gt $TolUm) {
            Write-Cal ("  WARN llegada fuera ±{0} um — último G" -f (Format-Um $TolUm)) Yellow
            if ([math]::Abs($dx) -gt $TolUm) {
                $sgn = Get-SensorCmdSign ([int]$t.S1) $S1t
                if ($sgn -eq 0) { $sgn = 1 }
                [void](Fire-G $sp 'X' ($sgn * [int]$script:CAL_CRUISE_X) $S1t 12000)
            }
            if ([math]::Abs($dy) -gt $TolUm) {
                $sgn = Get-SensorCmdSign ([int]$t.S2) $S2t
                if ($sgn -eq 0) { $sgn = 1 }
                [void](Fire-G $sp 'Y' ($sgn * [int]$script:CAL_CRUISE_Y_MAX) $S2t 12000)
            }
            Do-BrakeSoft $sp
            $t = Snap-Tele $sp 200 -Latest
            if ($t) {
                $um = Get-UmFromSensor $c ([int]$t.S1) ([int]$t.S2)
                $dx = [double]$um.Xum - [double]$umT.Xum
                $dy = [double]$um.Yum - [double]$umT.Yum
                Write-Cal ("llegada2 S=({0},{1}) err=({2},{3}) um" -f `
                    $t.S1, $t.S2, (Format-Um $dx), (Format-Um $dy))
            }
        }
        Write-UmSample $c $t 'ARRIVAL'
    }
    return $t
}

# Tol Guide: ±CAL_TOL_UM_FLOOR (100 µm) duro — no agrandar por flanco.
function Get-GuideTolUm($c, [double]$FloorUm = 0) {
    if ($FloorUm -le 0) { $FloorUm = [double]$script:CAL_TOL_UM_FLOOR }
    return $FloorUm
}

# Un lado del cuadrado en el mapa vectorial (origen bottom-left, +X/+Y = Sensor↑).
# Sign = sentido del mapa (±1): +Y = ↑Yum, -X = ↓Xum. Mide Δ CON SIGNO + error cruzado.
function Move-SquareLeg {
    param(
        $sp, $c,
        [string]$Axis,   # 'X' | 'Y'
        [int]$Sign,      # +1 o -1 en el mapa (Sensor / um)
        [double]$Um,     # longitud del lado en µm
        [int]$Pct = 16,
        [double]$TolUm = 0
    )
    if ($Axis -ne 'X' -and $Axis -ne 'Y') { throw "Move-SquareLeg Axis must be X|Y" }
    if ($Sign -eq 0) { throw "Move-SquareLeg Sign ±1" }
    $umEdge = if ($Axis -eq 'X') { [double]$c.um_per_flanco_x } else { [double]$c.um_per_flanco_y }
    if ($umEdge -le 0) { throw "um_per_flanco_$Axis missing" }
    if ($TolUm -le 0) { $TolUm = Get-GuideTolUm $c }
    $edges = [int][math]::Round($Um / $umEdge)
    if ($edges -lt 1) { $edges = 1 }
    $cmdUm = [math]::Round($edges * $umEdge, 1)
    $dS = $Sign * $edges * $script:CAL_STEP
    $pedidoX = if ($Axis -eq 'X') { $Sign * $cmdUm } else { 0.0 }
    $pedidoY = if ($Axis -eq 'Y') { $Sign * $cmdUm } else { 0.0 }

    $t0 = Snap-Tele $sp 250
    if (-not $t0) { throw 'Sin telemetria Move-SquareLeg' }
    $s1t = [int]$t0.S1; $s2t = [int]$t0.S2
    $um0 = Get-UmFromSensor $c $s1t $s2t
    if ($Axis -eq 'X') { $s1t = $s1t + $dS } else { $s2t = $s2t + $dS }
    $s1t = [math]::Max([int]$c.s1_ini, [math]::Min([int]$c.s1_fin, $s1t))
    $s2t = [math]::Max([int]$c.s2_ini, [math]::Min([int]$c.s2_fin, $s2t))
    $umTleg = Get-UmFromSensor $c $s1t $s2t
    # err_pedido = med - tgt (vector mapa)
    Write-Cal ("LEG {0}{1}  pedido_vec=({2},{3}) um  {4} flancos  ahora=({5},{6}) tgt=({7},{8})" -f `
        $(if ($Sign -gt 0) { '+' } else { '-' }), $Axis,
        (Format-Um $pedidoX), (Format-Um $pedidoY), $edges,
        (Format-Um $um0.Xum), (Format-Um $um0.Yum), (Format-Um $umTleg.Xum), (Format-Um $umTleg.Yum))
    Write-LiveSample $c $t0 'LEG-START' -DtMs 0 -TgtXum $umTleg.Xum -TgtYum $umTleg.Yum `
        -SpanXum ([math]::Abs($um0.Xum - $umTleg.Xum)) -SpanYum ([math]::Abs($um0.Yum - $umTleg.Yum))

    [void](Guide-ToSensorXY $sp $c $s1t $s2t -Pct $Pct -TolUm $TolUm)
    $t1 = Snap-Tele $sp 250
    $um1 = Get-UmFromSensor $c ([int]$t1.S1) ([int]$t1.S2)
    # Si el eje cruzado se fue > tol: remate solo idle al S de inicio del lado
    $crossPre = if ($Axis -eq 'X') {
        [math]::Abs([double]$um1.Yum - [double]$um0.Yum)
    } else {
        [math]::Abs([double]$um1.Xum - [double]$um0.Xum)
    }
    if ($crossPre -gt $TolUm) {
        $lockS1 = if ($Axis -eq 'X') { [int]$t1.S1 } else { [int]$t0.S1 }
        $lockS2 = if ($Axis -eq 'Y') { [int]$t1.S2 } else { [int]$t0.S2 }
        Write-Cal ("LEG cross={0}um → remate idle lock S=({1},{2})" -f (Format-Um $crossPre), $lockS1, $lockS2) Yellow
        [void](Guide-ToSensorXY $sp $c $lockS1 $lockS2 -Pct $Pct -TolUm $TolUm)
        $t1 = Snap-Tele $sp 250
        $um1 = Get-UmFromSensor $c ([int]$t1.S1) ([int]$t1.S2)
    }
    # Vector medido en mapa um (bottom-left): Δ = final - inicio
    $dX = [math]::Round([double]$um1.Xum - [double]$um0.Xum, 1)
    $dY = [math]::Round([double]$um1.Yum - [double]$um0.Yum, 1)
    $along = if ($Axis -eq 'X') { $dX } else { $dY }
    $cross = if ($Axis -eq 'X') { $dY } else { $dX }
    $esperado = if ($Axis -eq 'X') { $pedidoX } else { $pedidoY }
    $errAlong = [math]::Round($along - $esperado, 1)
    $errCross = [math]::Round($cross, 1)
    $dirOk = (($Sign -gt 0) -and ($along -gt 0)) -or (($Sign -lt 0) -and ($along -lt 0)) -or ([math]::Abs($along) -le $TolUm)
    $ok = $dirOk -and ([math]::Abs($errAlong) -le $TolUm) -and ([math]::Abs($errCross) -le $TolUm)
    $sideUm = [math]::Round([math]::Abs($along), 1)
    Write-Cal ("LEG-END vec=({0},{1}) pedido=({2},{3}) err_along={4} err_cross={5} dir={6} [{7}]  S=({8},{9})" -f `
        (Format-Um $dX), (Format-Um $dY), (Format-Um $pedidoX), (Format-Um $pedidoY),
        (Format-Um $errAlong), (Format-Um $errCross), $(if ($dirOk) { 'OK' } else { 'INV' }),
        $(if ($ok) { 'LADO OK' } else { 'LADO FUERA' }), $t1.S1, $t1.S2)
    return [pscustomobject]@{
        Axis = $Axis; Sign = $Sign; Edges = $edges; CmdUm = $cmdUm
        PedidoX = $pedidoX; PedidoY = $pedidoY
        DX = $dX; DY = $dY
        Along = $along; Cross = $cross
        ErrAlong = $errAlong; ErrCross = $errCross
        DirOk = $dirOk; SideUm = $sideUm; ErrUm = $errAlong
        Ok100 = $ok; TolUm = $TolUm
        S0 = @([int]$t0.S1, [int]$t0.S2); S1 = @([int]$t1.S1, [int]$t1.S2)
        Um0 = @($um0.Xum, $um0.Yum); Um1 = @($um1.Xum, $um1.Yum)
        Xum = $um1.Xum; Yum = $um1.Yum
    }
}

function Move-AbsMm {
    param(
        $sp, $c,
        [double]$Xmm, [double]$Ymm,
        [int]$Pct = 16,
        [int]$SenseN = 25,
        [int]$MaxEdgesPerBurst = 4,
        [switch]$LegacyF,
        [switch]$LinearSeed,
        [switch]$AxisByAxis,  # X luego Y (referencia de calibracion)
        [switch]$Quiet
    )
    if (-not $c.phase2_done) { throw "cal.json Phase2 required for absolute mm" }
    $xum = [math]::Round($Xmm * 1000.0, 1)
    $yum = [math]::Round($Ymm * 1000.0, 1)
    $tgt = if ($LinearSeed) { Get-SensorFromMmLinear $c $Xmm $Ymm } else { Get-SensorFromMm $c $Xmm $Ymm }
    $t = Snap-Tele $sp 250
    if (-not $t) { throw "Sin telemetria" }

    if ($AxisByAxis) {
        # Primero SOLO X (Y congelada en S actual). Luego SOLO Y (X congelada en S real).
        # No re-atacar X en el tramo Y (evita overshoot cruzado).
        $umNow = Get-UmFromSensor $c $t.S1 $t.S2
        $umTx = Get-UmFromSensor $c ([int]$tgt.S1) ([int]$t.S2)
        $tolG = Get-GuideTolUm $c
        Write-Cal ("ABS eje X  ahora=({0},{1}) tgt=({2},{3}) err=({4},{5})" -f `
            (Format-Um $umNow.Xum), (Format-Um $umNow.Yum), (Format-Um $umTx.Xum), (Format-Um $umTx.Yum),
            ([int][math]::Round($umNow.Xum - $umTx.Xum)), ([int][math]::Round($umNow.Yum - $umTx.Yum)))
        Write-LiveSample $c $t 'ABS-X0' -DtMs 0 -TgtXum $umTx.Xum -TgtYum $umTx.Yum `
            -SpanXum ([math]::Abs($umNow.Xum - $umTx.Xum)) -SpanYum 1
        [void](Guide-ToSensorXY $sp $c ([int]$tgt.S1) ([int]$t.S2) -Pct $Pct -TolUm $tolG)
        Do-BrakeSoft $sp; Start-Sleep -Milliseconds 60
        $t = Snap-Tele $sp 200
        $umNow = Get-UmFromSensor $c $t.S1 $t.S2
        $umTy = Get-UmFromSensor $c ([int]$t.S1) ([int]$tgt.S2)
        Write-Cal ("ABS eje Y  ahora=({0},{1}) tgt=({2},{3}) err=({4},{5})" -f `
            (Format-Um $umNow.Xum), (Format-Um $umNow.Yum), (Format-Um $umTy.Xum), (Format-Um $umTy.Yum),
            ([int][math]::Round($umNow.Xum - $umTy.Xum)), ([int][math]::Round($umNow.Yum - $umTy.Yum)))
        Write-LiveSample $c $t 'ABS-Y0' -DtMs 0 -TgtXum $umTy.Xum -TgtYum $umTy.Yum `
            -SpanXum 1 -SpanYum ([math]::Abs($umNow.Yum - $umTy.Yum))
        [void](Guide-ToSensorXY $sp $c ([int]$t.S1) ([int]$tgt.S2) -Pct $Pct -TolUm $tolG)
        Do-BrakeSoft $sp; Start-Sleep -Milliseconds 60
    } elseif ($LegacyF) {
        if ($t.S1 -ne $tgt.S1) {
            [void](Move-ToSensor $sp $c 'X' $tgt.S1 -Pct $Pct -SenseN $SenseN -MaxEdgesPerBurst $MaxEdgesPerBurst)
        }
        $t = Snap-Tele $sp 200
        if ($t.S2 -ne $tgt.S2) {
            [void](Move-ToSensor $sp $c 'Y' $tgt.S2 -Pct $Pct -SenseN $SenseN -MaxEdgesPerBurst $MaxEdgesPerBurst)
        }
    } else {
        $tolG = Get-GuideTolUm $c
        [void](Guide-ToSensorXY $sp $c ([int]$tgt.S1) ([int]$tgt.S2) -Pct $Pct -TolUm $tolG)
    }
    $t = Snap-Tele $sp 250
    $mm = Get-MmFromSensor $c $t.S1 $t.S2
    $um = Get-UmFromSensor $c $t.S1 $t.S2
    $tolOk = Get-GuideTolUm $c
    $dx = [math]::Abs([double]$um.Xum - $xum)
    $dy = [math]::Abs([double]$um.Yum - $yum)
    $ok100 = ($dx -le $tolOk -and $dy -le $tolOk)
    return [pscustomobject]@{
        S1 = $t.S1; S2 = $t.S2; X = $mm.X; Y = $mm.Y
        Xum = $um.Xum; Yum = $um.Yum
        TargetS1 = $tgt.S1; TargetS2 = $tgt.S2
        TargetXum = $xum; TargetYum = $yum
        ErrXum = $dx; ErrYum = $dy; Ok100 = $ok100
    }
}

# Fase2b: sondea grid N×N (mm regulares), guarda Sensor real. Usa mapa lineal semilla.
function Probe-WorkspaceGrid {
    param(
        $sp, $c,
        [int]$N = 5,
        [int]$Pct = 16
    )
    if (-not $c.phase2_done) { throw 'Probe-WorkspaceGrid requiere Fase2 lineal' }
    if ($N -lt 2) { throw 'grid N>=2' }
    Write-Host ("========== FASE 2b — GRID {0}x{0} (serpentina) ==========" -f $N) -ForegroundColor Magenta
    $xmax = [double]$c.x_mm_max
    $ymax = [double]$c.y_mm_max
    $dx = $xmax / ($N - 1)
    $dy = $ymax / ($N - 1)
    $points = @()
    $idx = 0
    $total = $N * $N
    for ($j = 0; $j -lt $N; $j++) {
        $iRange = if (($j % 2) -eq 0) { 0..($N - 1) } else { ($N - 1)..0 }
        foreach ($i in $iRange) {
            $idx++
            $xmm = [math]::Round($i * $dx, 4)
            $ymm = [math]::Round($j * $dy, 4)
            $xum = [math]::Round($xmm * 1000.0, 1)
            $yum = [math]::Round($ymm * 1000.0, 1)
            Write-Host ("  [{0}/{1}] nodo (i={2},j={3}) um=({4:N0},{5:N0})" -f $idx, $total, $i, $j, $xum, $yum) -ForegroundColor Yellow
            [void](Move-AbsMm $sp $c $xmm $ymm -Pct $Pct -LinearSeed)
            Start-Sleep -Milliseconds 60
            $t = Snap-Tele $sp 300
            if (-not $t) { throw "Sin telemetria en grid ($i,$j)" }
            $umM = Get-UmFromSensor $c ([int]$t.S1) ([int]$t.S2)
            $pt = [pscustomobject]@{
                i = $i; j = $j
                xmm = $xmm; ymm = $ymm
                xum = $xum; yum = $yum
                s1 = [int]$t.S1; s2 = [int]$t.S2
                meas_xum = $umM.Xum; meas_yum = $umM.Yum
            }
            Write-Host ("    medido S=({0},{1}) um=({2:N0},{3:N0})" -f $pt.s1, $pt.s2, $pt.meas_xum, $pt.meas_yum) -ForegroundColor Green
            $points += $pt
        }
    }
    # Ordenar por (j,i) para lookup estable
    $points = @($points | Sort-Object j, i)
    Set-CalProp $c 'grid_n' $N
    Set-CalProp $c 'grid_points' $points
    Set-CalProp $c 'phase2b_done' $true
    Set-CalProp $c 'phase2_mode' ("grid_{0}x{0}" -f $N)
    Set-CalProp $c 'grid_session' ((Get-Date).ToString('s'))
    Save-Cal $c
    Write-Host ("  GRID OK: {0} puntos guardados" -f $points.Count) -ForegroundColor Green
    return $c
}

function Move-DeltaMm {
    param(
        $sp, $c,
        [double]$Dxmm, [double]$Dymm,
        [int]$Pct = 35,
        [int]$SenseN = 25,
        [int]$MaxEdgesPerBurst = 4
    )
    $t = Snap-Tele $sp 250
    if (-not $t) { throw "Sin telemetria" }
    $cur = Get-MmFromSensor $c $t.S1 $t.S2
    return Move-AbsMm $sp $c ($cur.X + $Dxmm) ($cur.Y + $Dymm) -Pct $Pct -SenseN $SenseN -MaxEdgesPerBurst $MaxEdgesPerBurst
}

function Show-CalModel($c) {
    Write-Host ""
    Write-Host "=== Modelo de planta (TF) ==="
    $xUm = [int]([double]$c.x_mm_max * 1000)
    $yUm = [int]([double]$c.y_mm_max * 1000)
    Write-Host ("  y=[0..{0}]x[0..{1}] um   STEP={2}" -f $xUm, $yUm, $c.step_accounts)
    $mx = if ($c.PSObject.Properties['move_pct_x'] -and $c.move_pct_x) { $c.move_pct_x } else { '?' }
    $my = if ($c.PSObject.Properties['move_pct_y'] -and $c.move_pct_y) { $c.move_pct_y } else { '?' }
    Write-Host ("  u cruise: X=18..20%  Y=15..16%   move_pct X={0} Y={1}" -f $mx, $my)
    Write-Host ("FASE1: X [{0}..{1}]  Y [{2}..{3}]  done={4}" -f $c.s1_ini, $c.s1_fin, $c.s2_ini, $c.s2_fin, $c.phase1_done)
    if ($c.phase2_done) {
        Write-Host ("FASE2 K estatica ({0}):" -f $c.phase2_mode)
        Write-Host ("  Kx={0} um/cuenta  Ky={1} um/cuenta" -f $c.um_per_count_x, $c.um_per_count_y)
        Write-Host ("  flancos X={0}  um/flanco={1}  um/cuenta={2}" -f `
            $c.flancos_x, $c.um_per_flanco_x, $c.um_per_count_x)
        Write-Host ("  flancos Y={0}  um/flanco={1}  um/cuenta={2}" -f `
            $c.flancos_y, $c.um_per_flanco_y, $c.um_per_count_y)
        Write-Host ("  cmd quantum (1 Hall edge): X={0} um  Y={1} um" -f $c.cmd_res_um_x, $c.cmd_res_um_y)
        if ($c.phase2b_done) {
            $nx = if ($c.grid_nx) { [int]$c.grid_nx } else { [int]$c.flancos_x }
            $ny = if ($c.grid_ny) { [int]$c.grid_ny } else { [int]$c.flancos_y }
            Write-Host ("  WORKSPACE GRID = {0} x {1} puntos  (Xmax x Ymax flancos)" -f $nx, $ny) -ForegroundColor Green
        }
    } else {
        Write-Host "FASE2 pendiente"
    }
    Write-Host ""
}
