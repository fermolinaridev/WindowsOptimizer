@echo off
rem ==========================================================================
rem  Windows Gaming Optimizer - ponto unico de entrada
rem  Uso: WindowsOptimizer.bat [-Action <acao>] [-DryRun] [-NonInteractive]
rem  Solicita privilegios de administrador automaticamente (UAC).
rem ==========================================================================
setlocal EnableExtensions
title Windows Gaming Optimizer
cd /d "%~dp0"

if not exist "%~dp0Main.ps1" (
    echo [ERROR] Main.ps1 nao encontrado em "%~dp0".
    pause
    exit /b 1
)

where powershell.exe >nul 2>&1
if errorlevel 1 (
    echo [ERROR] Windows PowerShell 5.1 nao encontrado.
    pause
    exit /b 1
)

rem --- Verifica privilegios de administrador -------------------------------
fltmc >nul 2>&1
if errorlevel 1 (
    if /i "%~1"=="--no-elevate" goto :run_limited
    echo Solicitando privilegios de administrador...
    if "%~1"=="" (
        powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath '%~f0' -Verb RunAs -ErrorAction Stop } catch { exit 1 }"
    ) else (
        powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs -ErrorAction Stop } catch { exit 1 }"
    )
    if errorlevel 1 (
        echo.
        echo [WARNING] Elevacao recusada. Para executar somente diagnosticos e simulacoes
        echo           sem administrador, use: WindowsOptimizer.bat --no-elevate
        pause
        exit /b 1
    )
    exit /b 0
)
goto :run

:run_limited
shift
echo [WARNING] Executando SEM privilegios de administrador: somente leitura e simulacao.

:run
rem -ExecutionPolicy Bypass vale somente para este processo; a politica do sistema nao e alterada.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Main.ps1" %1 %2 %3 %4 %5 %6
set "WO_EXIT=%ERRORLEVEL%"
echo.
if not "%WO_EXIT%"=="0" echo [ERROR] Encerrado com codigo %WO_EXIT%. Consulte a pasta logs.
pause
endlocal & exit /b %WO_EXIT%
