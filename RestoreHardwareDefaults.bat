@echo off
rem ==========================================================================
rem  Windows Gaming Optimizer - MODO DE EMERGENCIA DE HARDWARE
rem  Restaura as configuracoes de hardware suportadas:
rem   - reverte todas as sessoes de hardware registradas (journal);
rem   - GPUs NVIDIA: offsets 0, power limit padrao, clocks e ventoinhas automaticos;
rem   - CPU: modo de boost e frequencia maxima originais do plano de energia.
rem  Nao depende do menu principal. Ajustes feitos na BIOS ou em ferramentas
rem  externas (Afterburner, Adrenalin, XTU, Ryzen Master) devem ser restaurados nelas.
rem ==========================================================================
setlocal EnableExtensions
title Windows Gaming Optimizer - Restaurar hardware
cd /d "%~dp0"

if not exist "%~dp0Main.ps1" (
    echo [ERROR] Main.ps1 nao encontrado em "%~dp0".
    pause
    exit /b 1
)

fltmc >nul 2>&1
if errorlevel 1 (
    echo Solicitando privilegios de administrador...
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath '%~f0' -Verb RunAs -ErrorAction Stop } catch { exit 1 }"
    if errorlevel 1 (
        echo [ERROR] A restauracao de hardware requer administrador.
        pause
        exit /b 1
    )
    exit /b 0
)

echo.
echo  Esta acao restaura as configuracoes de hardware originais registradas pela ferramenta.
echo  Pressione qualquer tecla para continuar ou feche esta janela para cancelar.
pause >nul

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Main.ps1" -Action RestoreHardware
set "WO_EXIT=%ERRORLEVEL%"
echo.
if "%WO_EXIT%"=="0" (
    echo [SUCCESS] Restauracao concluida. Recomenda-se reiniciar o computador.
) else (
    echo [ERROR] Restauracao terminou com codigo %WO_EXIT%. Consulte a pasta logs.
    echo         Reiniciar o computador tambem devolve ao padrao do driver os ajustes de GPU.
)
pause
endlocal & exit /b %WO_EXIT%
