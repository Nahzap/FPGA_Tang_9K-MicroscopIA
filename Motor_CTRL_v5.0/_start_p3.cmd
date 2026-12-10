@echo off
chcp 65001 >nul
cd /d "%~dp0"
title MicroscopIA — Fase3 x5
echo ============================================================
echo   Fase3: cuadrado 1cm x 5 vueltas + fase3_errors.csv
echo   travel 55 x 67.5 mm  tol +-100 um
echo   Coloca cerca del origen del cuadrado / BL y ENTER
echo ============================================================
pause
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0cal_pid.ps1" -SkipHome -SkipPhase1 -SquareLoops 5
echo ExitCode=%ERRORLEVEL%
pause
