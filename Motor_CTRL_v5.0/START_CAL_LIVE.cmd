@echo off
chcp 65001 >nul
cd /d "%~dp0"
title MicroscopIA CAL LIVE
echo ============================================================
echo   CAL LIVE — Fase1+2+3  (log UTF-8: cal_live.log)
echo ============================================================
echo  Home automatico a minimos, luego max, mapa y cuadrado PID.
echo  Serie: um_samples.csv  |  Stall = freno (no impactar)
echo  No cierres esta ventana.
echo ============================================================
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
  "$log=Join-Path $PWD 'cal_live.log'; $utf8=New-Object System.Text.UTF8Encoding $false; [IO.File]::WriteAllText($log, ('START '+ (Get-Date -Format o) + [Environment]::NewLine), $utf8); & .\cal_pid.ps1; Write-Host ('ExitCode='+$LASTEXITCODE); pause"
