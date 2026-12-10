@echo off
chcp 65001 >nul
cd /d "%~dp0"
title MicroscopIA ? ESPERA 0,0
echo ============================================================
echo   ESPERANDO TU SENAL
echo ============================================================
echo.
echo  1) Coloca la platina en 0,0 (IZQUIERDA-INFERIOR).
echo  2) SOLO cuando este ahi, pulsa ENTER.
echo  3) Entonces empieza Fase1+2+3 (SkipHome = tu pose es origen).
echo.
echo  El agente NO arranca hasta que pulses ENTER.
echo ============================================================
echo.
pause
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Set-Location '%~dp0'; $log=Join-Path $PWD 'cal_live.log'; Set-Content $log ('USER_GO '+ (Get-Date -Format o)) -Encoding utf8; & .\cal_pid.ps1 -SkipHome *>&1 | Tee-Object -FilePath $log -Append; Write-Host ('ExitCode='+$LASTEXITCODE); pause"
