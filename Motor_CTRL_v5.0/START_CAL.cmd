@echo off
chcp 65001 >nul
cd /d "%~dp0"
title MicroscopIA — ESPERA 0,0
echo ============================================================
echo   ESPERANDO TU 0,0  (izquierda-inferior / min mecanico X+Y)
echo ============================================================
echo.
echo  1) Coloca la platina en ORIGEN 0,0
echo  2) Pulsa ENTER aqui — SOLO TU inicias
echo  3) ZERO + Fase1 + Fase2 + Fase3 (5 vueltas, tol ±100 um)
echo.
echo  Log: cal_live.log / cal_progress.log
echo  Serie um: um_samples.csv
echo  Errores Fase3: fase3_errors.csv
echo ============================================================
echo.
pause
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
  "$log=Join-Path $PWD 'cal_live.log'; $utf8=New-Object System.Text.UTF8Encoding $false; [IO.File]::WriteAllText($log, ('USER_START_0_0 '+ (Get-Date -Format o) + [Environment]::NewLine), $utf8); & .\cal_pid.ps1 -SkipHome -SquareLoops 5; Write-Host ('ExitCode='+$LASTEXITCODE); pause"
