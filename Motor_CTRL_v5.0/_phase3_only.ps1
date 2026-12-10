# ============================================================
# REFERENCIA CALIBRACION — cuadrado 1 cm = 4 puntos
# ============================================================
# 1) Ir a P1 pedido (mejor esfuerzo absoluto)
# 2) 4 lados RELATIVOS por flancos Hall (= 10000 um cada uno):
#      P1 → P2 (+Y) → P3 (+X) → P4 (-Y) → P1 (-X)
# Asi los lados miden lo mismo aunque P1 no sea perfecto.
# Impulso X 18-20% / Y 15-16% (cruise planta). Tol ±100 um.
# Todos los mensajes: timestamp HH:mm:ss.fff + muestreo LIVE.
# ============================================================
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'cal_lib.ps1')

$Port = 'COM4'
$Pct = 16
$SqUm = 10000.0
$TolUm = 0.0   # 0 = auto Get-GuideTolUm (≥1 flanco)
$ProgressLog = Join-Path $PSScriptRoot 'cal_progress.log'

function Log-Progress([string]$msg) {
    $line = "{0}  {1}" -f (Get-Ts), $msg
    Add-Content -Path $ProgressLog -Value $line -Encoding utf8
    Write-Host $line
}

$sp = $null
try {
    $c = Read-Cal
    if (-not $c.phase2_done) { throw 'Falta Fase1+2 en cal.json' }
    if (-not (Test-CalGridReady $c)) {
        $c = Build-WorkspaceGrid $c
        Save-Cal $c
    }
    Set-CalProp $c 'sense_x' 1
    Set-CalProp $c 'sense_y' ([int]-1)
    Set-CalProp $c 'sense_set' $true

    $cx = [double]$c.x_mm_max / 2.0
    $cy = [double]$c.y_mm_max / 2.0
    $h = ($SqUm / 1000.0) / 2.0
    $P1ped = @{
        Xmm = [math]::Round($cx - $h, 3)
        Ymm = [math]::Round($cy - $h, 3)
        Xum = [int](($cx - $h) * 1000)
        Yum = [int](($cy - $h) * 1000)
    }
    $eX = [int][math]::Round($SqUm / [double]$c.um_per_flanco_x)
    $eY = [int][math]::Round($SqUm / [double]$c.um_per_flanco_y)
    if ($TolUm -le 0) { $TolUm = Get-GuideTolUm $c }

    Write-Cal '################################################' Magenta
    Write-Cal '#  REFERENCIA — CUADRADO 4 PUNTOS (lados =)    #' Magenta
    Write-Cal '################################################' Magenta
    Write-Cal ("P1 pedido = ({0}, {1}) um" -f (Format-Um $P1ped.Xum), (Format-Um $P1ped.Yum))
    Write-Cal ("Lado = {0} um  |  X={1} flancos  Y={2} flancos" -f (Format-Um $SqUm), $eX, $eY)
    Write-Cal 'Tras P1: +Y → +X → -Y → -X (mapa vectorial BL, err=med-pedido)'
    Write-Cal ("Impulso X 18..20%  Y 15..16%  tol=±{0} um" -f (Format-Um $TolUm))
    Log-Progress ("START square P1pedido=({0},{1}) lado={2}um edges=({3},{4})" -f $P1ped.Xum, $P1ped.Yum, $SqUm, $eX, $eY)

    $umCsv = Join-Path $PSScriptRoot 'um_samples.csv'
    $script:UmCal = $c
    Start-UmLog $umCsv
    Write-Cal ("Serie µm → {0}  (cada trama UART, no el resumen LIVE)" -f $umCsv)

    $sp = Open-CalPort $Port
    Do-Brake $sp
    Leave-Reset $sp
    Apply-SenseInv $sp $c
    $t = Snap-Tele $sp 300
    Write-LiveSample $c $t 'BOOT' -DtMs 0 -TgtXum 0 -TgtYum 0 -SpanXum ([math]::Max(1, [math]::Abs((Get-UmFromSensor $c $t.S1 $t.S2).Xum))) -SpanYum ([math]::Max(1, [math]::Abs((Get-UmFromSensor $c $t.S1 $t.S2).Yum)))
    # El mapa de Fase1 ya está en cuentas absolutas. No re-zero a mitad de mesa.
    Write-Cal ("[0] S=({0},{1}) — mapa Fase1, sin re-zero" -f $t.S1, $t.S2) Green
    Write-Cal '>>> MIRA LA PLATINA <<<' Yellow

    # --- P1 absoluto ---
    Write-Cal '========================================' Cyan
    Write-Cal ("[1/5] P1  PEDIDO ({0}, {1}) um" -f (Format-Um $P1ped.Xum), (Format-Um $P1ped.Yum)) Cyan
    Write-Cal '========================================' Cyan
    $tP1 = Get-Date
    $got = Move-AbsMm $sp $c ([double]$P1ped.Xmm) ([double]$P1ped.Ymm) -Pct $Pct -AxisByAxis -Quiet
    Do-Brake $sp; Start-Sleep -Milliseconds 100
    $t = Snap-Tele $sp 250
    $um = Get-UmFromSensor $c $t.S1 $t.S2
    $corners = @()
    $corners += [pscustomobject]@{
        Name = 'P1'; PedX = $P1ped.Xum; PedY = $P1ped.Yum
        MedX = [int][math]::Round($um.Xum); MedY = [int][math]::Round($um.Yum)
        ErrX = [int][math]::Round([math]::Abs($um.Xum - $P1ped.Xum))
        ErrY = [int][math]::Round([math]::Abs($um.Yum - $P1ped.Yum))
        S1 = [int]$t.S1; S2 = [int]$t.S2
    }
    $corners[0] | Add-Member Ok (($corners[0].ErrX -le $TolUm) -and ($corners[0].ErrY -le $TolUm))
    $msP1 = [int]((Get-Date) - $tP1).TotalMilliseconds
    Write-LiveSample $c $t 'P1-MED' -DtMs $msP1
    Write-Cal ("MEDIDO ({0}, {1})  err=({2},{3})  [{4}]  elapsed={5}ms" -f `
        (Format-Um $corners[0].MedX), (Format-Um $corners[0].MedY),
        (Format-Um $corners[0].ErrX), (Format-Um $corners[0].ErrY),
        $(if ($corners[0].Ok) { 'P1 OK' } else { 'P1 FUERA (sigue cuadrado relativo)' }),
        $msP1)
    Log-Progress ("P1 med=({0},{1}) err=({2},{3}) ok={4} ms={5}" -f $corners[0].MedX, $corners[0].MedY, $corners[0].ErrX, $corners[0].ErrY, $corners[0].Ok, $msP1)

    # --- 4 lados relativos ---
    $legs = @(
        @{ Name = 'P2'; Axis = 'Y'; Sign = 1;  Tramo = '+Y' },
        @{ Name = 'P3'; Axis = 'X'; Sign = 1;  Tramo = '+X' },
        @{ Name = 'P4'; Axis = 'Y'; Sign = -1; Tramo = '-Y' },
        @{ Name = 'P1c'; Axis = 'X'; Sign = -1; Tramo = '-X' }
    )
    $sides = @()
    $tSq = Get-Date
    $step = 1
    foreach ($leg in $legs) {
        $step++
        Write-Cal '========================================' Cyan
        Write-Cal ("[{0}/5] {1}  lado {2} = {3} um (flancos Hall)" -f $step, $leg.Name, $leg.Tramo, (Format-Um $SqUm)) Cyan
        Write-Cal '========================================' Cyan
        $tLeg = Get-Date
        $p = Move-SquareLeg $sp $c $leg.Axis ([int]$leg.Sign) $SqUm -Pct $Pct -TolUm $TolUm
        Do-Brake $sp; Start-Sleep -Milliseconds 80
        $t = Snap-Tele $sp 250
        $um = Get-UmFromSensor $c $t.S1 $t.S2
        $okL = [bool]$p.Ok100
        $msLeg = [int]((Get-Date) - $tLeg).TotalMilliseconds
        $sides += [pscustomobject]@{
            Name = $leg.Tramo; To = $leg.Name; Um = [math]::Round($p.Along, 0)
            DX = $p.DX; DY = $p.DY; ErrAlong = $p.ErrAlong; ErrCross = $p.ErrCross
            DirOk = $p.DirOk; Edges = $p.Edges; Ok = $okL; Ms = $msLeg
        }
        $corners += [pscustomobject]@{
            Name = $leg.Name
            MedX = [int][math]::Round($um.Xum); MedY = [int][math]::Round($um.Yum)
            S1 = [int]$t.S1; S2 = [int]$t.S2
            SideUm = [math]::Round($p.Along, 0); SideOk = $okL
        }
        Write-LiveSample $c $t ("CORNER-{0}" -f $leg.Name) -DtMs $msLeg
        Write-Cal ("LADO {0} vec=({1},{2}) err_along={3} err_cross={4} dir={5} [{6}]  {7}ms" -f `
            $leg.Tramo, (Format-Um $p.DX), (Format-Um $p.DY),
            (Format-Um $p.ErrAlong), (Format-Um $p.ErrCross),
            $(if ($p.DirOk) { 'OK' } else { 'INV' }),
            $(if ($okL) { 'LADO OK' } else { 'LADO FUERA' }), $msLeg)
        Write-Cal ("ESQUINA {0} = ({1}, {2}) um" -f $leg.Name, (Format-Um $um.Xum), (Format-Um $um.Yum))
        Log-Progress ("{0} vec=({1},{2}) err_along={3} err_cross={4} ok={5} ms={6}" -f `
            $leg.Tramo, $p.DX, $p.DY, $p.ErrAlong, $p.ErrCross, $okL, $msLeg)
    }

    $sec = [math]::Round(((Get-Date) - $tSq).TotalSeconds, 1)
    $msTotal = [int]((Get-Date) - $tSq).TotalMilliseconds
    $sidesOk = -not ($sides | Where-Object { -not $_.Ok })
    $p1Ok = [bool]$corners[0].Ok

    Write-Cal '################################################' Green
    Write-Cal '#           TABLA REFERENCIA FINAL             #' Green
    Write-Cal '################################################' Green
    Write-Cal 'Esquina | Medido (X,Y) um'
    Write-Cal '--------+----------------'
    foreach ($co in $corners) {
        Write-Cal ("{0,-7} | ({1}, {2})" -f $co.Name, (Format-Um $co.MedX), (Format-Um $co.MedY))
    }
    Write-Cal 'Lado | Medido | Pedido | Estado | ms'
    Write-Cal '-----+--------+--------+--------+------'
    foreach ($s in $sides) {
        Write-Cal ("{0,-4} | {1,6} | {2,6} | {3,-3} | {4}" -f $s.Name, (Format-Um $s.Um), (Format-Um $SqUm), $(if ($s.Ok) { 'OK' } else { 'MAL' }), $s.Ms)
    }
    Write-Cal ("P1 absoluto: [{0}]  err=({1},{2}) um" -f $(if ($p1Ok) { 'OK' } else { 'FUERA' }), (Format-Um $corners[0].ErrX), (Format-Um $corners[0].ErrY))
    Write-Cal ("Tiempo lados: {0}s ({1}ms)" -f $sec, $msTotal)

    if ($sidesOk) {
        Write-Cal 'RESULTADO: CUADRADO OK — 4 lados ±100 um' Green
        Log-Progress 'RESULT CUADRADO_OK'
    } else {
        Write-Cal 'RESULTADO: lados fuera — seguir ajustando' Yellow
        Log-Progress 'RESULT CUADRADO_MAL'
    }

    Set-CalProp $c 'cal_reference_square' ([pscustomobject]@{
        mode = 'relative_hall_legs_after_P1'
        side_um = $SqUm
        tol_um = $TolUm
        p1_pedido = @($P1ped.Xum, $P1ped.Yum)
        corners = $corners
        sides = $sides
        ok_sides = $sidesOk
        ok_p1 = $p1Ok
        seconds = $sec
        pct = 'X19-20_Y15-16'
        session = (Get-Date).ToString('s')
    })
    Save-Cal $c
    if (-not $sidesOk) { exit 2 } else { exit 0 }
}
catch {
    Write-Cal ("FALLO: {0}" -f $_.Exception.Message) Red
    Log-Progress ("FAIL {0}" -f $_.Exception.Message)
    exit 1
}
finally {
    try { if ($sp) { Do-Brake $sp } } catch {}
    try { if ($sp -and $sp.IsOpen) { $sp.Close() } } catch {}
    try { if ($sp) { $sp.Dispose() } } catch {}
    $nUm = Stop-UmLog
    Write-Cal ("Serie µm: {0} muestras en {1}" -f $nUm, (Join-Path $PSScriptRoot 'um_samples.csv'))
    Write-Cal 'COM4 cerrado + freno'
}
