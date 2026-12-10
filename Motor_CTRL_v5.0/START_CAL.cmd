@echo off
chcp 65001 >nul
cd /d "%~dp0"
title MicroscopIA — ESPERA 0,0
echo ============================================================
echo   ESPERANDO TU 0,0  (izquierda-inferior)
echo ============================================================
echo.
echo  1) Coloca la platina en ORIGEN 0,0
echo  2) Pulsa ENTER aqui — SOLO TU inicias
echo  3) Luego: ZERO + Fase1 + Fase2 + Fase3 (PID)
echo.
echo  Log UTF-8: cal_live.log
echo  Serie um:  um_samples.csv  (desde Fase1, para graficar)
echo  Stall → freno automatico (no impactar tope)
echo ============================================================
echo.
pause
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
  "$log=Join-Path $PWD 'cal_live.log'; $utf8=New-Object System.Text.UTF8Encoding $false; [IO.File]::WriteAllText($log, ('USER_START_0_0 '+ (Get-Date -Format o) + [Environment]::NewLine), $utf8); & .\cal_pid.ps1 -SkipHome; Write-Host ('ExitCode='+$LASTEXITCODE); pause"
