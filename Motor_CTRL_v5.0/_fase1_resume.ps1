# Reanuda Fase1: X_fin ya conocido (~24360). Vuelve a 0,0, mide Y_fin, derive Fase2, Fase3.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'cal_lib.ps1')

# Hard-stop Y (misma lógica conservadora, sin martillar tope)
function Find-Y-Max($sp) {
    $Dir = 1; $Pct = 15; $PctMax = 22; $FlatMs = 2500; $MinEdges = 150
    $pct = $Pct
    $ladder = @(15, 18, 20, 22)
    $confirm = 0
    $lastS = $null; $peak = $null; $s0 = $null; $stillStart = $null
    $saw = $false; $t0 = Get-Date
    $minCounts = $MinEdges * $script:CAL_STEP
    Write-Cal "HARDSTOP Y_fin dir=+1 cruise=15% max=22%" Cyan
    while (((Get-Date) - $t0).TotalMinutes -lt 10) {
        if ($confirm -gt 0) {
            $sp.WriteLine("A,0,$($Dir * $pct)"); Start-Sleep -Milliseconds 80
            $sp.WriteLine('B'); Start-Sleep -Milliseconds 120
        } else {
            $sp.WriteLine("A,0,$($Dir * $pct)"); Start-Sleep -Milliseconds 55
        }
        $t = Snap-Tele $sp 60; if (-not $t) { continue }
        $s = [int]$t.S2
        if ($null -eq $lastS) { $lastS = $s; $peak = $s; $s0 = $s; $stillStart = Get-Date; Write-Cal ("  start S2={0}" -f $s); continue }
        $delta = ($s - $lastS) * $Dir
        $travel = ($s - $s0) * $Dir
        if ($delta -ge (2 * $script:CAL_STEP)) {
            $saw = $true
            if ($s -gt $peak) { $peak = $s }
            if ($confirm -gt 0) { $confirm = 0; $pct = $Pct; Write-Cal ("  moved → reset confirm S2={0}" -f $s) Yellow }
            $stillStart = Get-Date; $lastS = $s
            if (((Get-Date) - $t0).TotalSeconds % 4 -lt 0.1) { Write-Cal ("  crawl S2={0} travel={1} pct={2}" -f $s, $travel, $pct) }
            continue
        }
        if ($delta -ge $script:CAL_STEP) {
            $saw = $true; if ($s -gt $peak) { $peak = $s }; $lastS = $s; $stillStart = Get-Date
        }
        if ($s -eq $lastS -and $saw) {
            $quiet = ((Get-Date) - $stillStart).TotalMilliseconds
            if ($quiet -ge $FlatMs) {
                if ($travel -lt $minCounts) {
                    $pct = [math]::Min($PctMax, $pct + 2)
                    Write-Cal ("  early-flat travel={0} → pct={1}" -f $travel, $pct) Yellow
                    $stillStart = Get-Date; $confirm = 0; continue
                }
                if ($confirm -lt $ladder.Count) {
                    $pct = [int]$ladder[$confirm]; $confirm++
                    Write-Cal ("  flat → bump pct={0} confirm={1}/4" -f $pct, $confirm) Yellow
                    $stillStart = Get-Date; continue
                }
                Do-Brake $sp
                Write-Cal ("  DONE Y_fin S2={0} peak={1}" -f $s, $peak) Green
                return $s
            }
        } else { $lastS = $s; $stillStart = Get-Date }
    }
    throw 'Y_fin timeout'
}

function Pulse-ToZero($sp, [string]$Ax, [int]$Pct = 15, [int]$TimeoutSec = 100) {
    $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt $TimeoutSec) {
        $t = Snap-Tele $sp 60; if (-not $t) { continue }
        $s = if ($Ax -eq 'X') { [int]$t.S1 } else { [int]$t.S2 }
        if ($s -le (2 * $script:CAL_STEP)) { Do-Brake $sp; return }
        if ($Ax -eq 'X') { $sp.WriteLine("A,-$Pct,0") } else { $sp.WriteLine("A,0,-$Pct") }
        Start-Sleep -Milliseconds 50; $sp.WriteLine('B'); Start-Sleep -Milliseconds 35
    }
    Do-Brake $sp
}

$sp = $null
try {
    $c = Read-Cal
    Assert-SenseSet $c 'fase1_resume'
    $sp = Open-CalPort 'COM4'
    Do-Brake $sp
    Leave-Reset $sp
    Apply-SenseInv $sp $c

    $t = Snap-Tele $sp 250
    Write-Cal ("NOW S=({0},{1}) — volver a 0,0 BL" -f $t.S1, $t.S2) Cyan
    Pulse-ToZero $sp 'X' 15
    Pulse-ToZero $sp 'Y' 15
    Do-ZeroSensors $sp
    $t = Snap-Tele $sp 250
    Write-Cal ("ORIGIN S=({0},{1})" -f $t.S1, $t.S2) Green

    Set-CalProp $c 's1_ini' 0
    Set-CalProp $c 's2_ini' 0
    Set-CalProp $c 'origin_s1' 0
    Set-CalProp $c 'origin_s2' 0
    Set-CalProp $c 's1_fin' 24360
    Set-CalProp $c 'origin_set' $true
    Set-CalProp $c 'origin' 'bottom-left'
    Set-CalProp $c 'phase1_done' $false
    Set-CalProp $c 'phase2_done' $false
    Save-Cal $c
    Write-Cal 'X_fin=24360 (medido, no re-crawl)' Yellow

    Write-Cal '======== FASE1 Y_fin ========' Cyan
    $c.s2_fin = Find-Y-Max $sp
    Set-CalProp $c 's2_fin' $c.s2_fin
    Save-Cal $c

    Write-Cal 'RETURN Y → 0' Cyan
    Pulse-ToZero $sp 'Y' 15
    Pulse-ToZero $sp 'X' 15
    Do-ZeroSensors $sp
    Set-CalProp $c 'phase1_done' $true
    Save-Cal $c
    Write-Cal ("FASE1 OK  X=0..{0}  Y=0..{1}" -f $c.s1_fin, $c.s2_fin) Green

    Write-Cal '======== FASE2 derive ========' Cyan
    $c = Complete-Phase2FromPhase1 $c 'derive_phase1_pid'
    $c = Build-WorkspaceGrid $c
    Save-Cal $c
    Show-CalModel $c
    Write-Cal 'FASE2 OK' Green

    Leave-Reset $sp
    Apply-SenseInv $sp $c

    Write-Cal '======== FASE3 cuadrado PID ========' Cyan
    $SqUm = 10000.0; $TolUm = 100.0
    $cx = [double]$c.x_mm_max / 2.0
    $cy = [double]$c.y_mm_max / 2.0
    $h = ($SqUm / 1000.0) / 2.0
    $P1x = [math]::Round($cx - $h, 3)
    $P1y = [math]::Round($cy - $h, 3)
    Write-Cal ("P1=({0},{1}) mm  lado={2} um" -f $P1x, $P1y, $SqUm)
    Write-Cal '>>> MIRA LA PLATINA — P1 <<<' Yellow
    [void](Move-AbsMm $sp $c $P1x $P1y -Pct 16 -AxisByAxis)
    Do-Brake $sp
    $t = Snap-Tele $sp 250
    $um = Get-UmFromSensor $c $t.S1 $t.S2
    Write-Cal ("P1 med=({0},{1})" -f (Format-Um $um.Xum), (Format-Um $um.Yum))

    $legs = @(
        @{ Axis = 'Y'; Sign = 1;  Tramo = '+Y' },
        @{ Axis = 'X'; Sign = 1;  Tramo = '+X' },
        @{ Axis = 'Y'; Sign = -1; Tramo = '-Y' },
        @{ Axis = 'X'; Sign = -1; Tramo = '-X' }
    )
    foreach ($leg in $legs) {
        Write-Cal (">>> MIRA — lado {0} <<<" -f $leg.Tramo) Yellow
        $t0 = Snap-Tele $sp 200
        $u0 = Get-UmFromSensor $c $t0.S1 $t0.S2
        [void](Move-SquareLeg $sp $c $leg.Axis $leg.Sign $SqUm -Pct 16)
        Do-Brake $sp
        $t1 = Snap-Tele $sp 250
        $u1 = Get-UmFromSensor $c $t1.S1 $t1.S2
        $d = if ($leg.Axis -eq 'X') { [math]::Abs($u1.Xum - $u0.Xum) } else { [math]::Abs($u1.Yum - $u0.Yum) }
        $err = [math]::Abs($d - $SqUm)
        Write-Cal ("{0} side={1} err={2} [{3}]" -f $leg.Tramo, (Format-Um $d), (Format-Um $err), $(if ($err -le $TolUm) { 'OK' } else { 'FUERA' }))
    }
    Do-Brake $sp
    Write-Cal 'DONE fase1_resume' Green
} catch {
    try { if ($sp) { Do-Brake $sp } } catch {}
    Write-Cal ("ERROR: {0}" -f $_) Red
    exit 1
} finally {
    try { if ($sp) { Do-Brake $sp } } catch {}
    try { if ($sp -and $sp.IsOpen) { $sp.Close() }; if ($sp) { $sp.Dispose() } } catch {}
}
