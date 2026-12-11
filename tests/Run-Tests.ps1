#requires -Version 5.1
<#
.SYNOPSIS
    Executa a suíte de testes NÃO destrutivos do Windows Gaming Optimizer.

.DESCRIPTION
    Runner próprio (sem dependências). Se o Pester 3.x/4.x estiver disponível, use também:
        Invoke-Pester .\tests\WindowsOptimizer.Tests.ps1
    Nenhuma otimização é aplicada ao sistema: os testes usam uma raiz temporária e apenas a chave
    de registro HKCU:\Software\WindowsOptimizerTests, removida ao final.

.PARAMETER Group
    Executa somente um grupo (Estrutura, Segurança, Catálogo, Hardware, Backup, Utilitários, Benchmark, Integração).

.PARAMETER SkipIntegration
    Pula os testes que executam Main.ps1 em subprocesso (simulação completa).

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
#>
param([string] $Group, [switch] $SkipIntegration)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $PSScriptRoot 'TestCases.ps1')
. (Join-Path $PSScriptRoot 'HardwareTestCases.ps1')

$testRoot = New-WOTestRoot
. (Join-Path $global:WOTestProjectRoot 'modules\Core.ps1')
Initialize-WOEnvironment -Root $testRoot -NonInteractive -TestMode
foreach ($m in $global:WOTestModules) {
    . (Join-Path $global:WOTestProjectRoot "modules\$m.ps1")
}

$cases = @(Get-WOTestCases) + @(Get-WOHardwareTestCases)
if (-not $SkipIntegration) {
    $cases += @{ Group = 'Integração'; Name = 'Main.ps1 -Action ListOptimizations termina com código 0'; Test = {
            $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $global:WOTestProjectRoot 'Main.ps1') -Action ListOptimizations -NonInteractive 2>&1
            Assert-Equal 0 $LASTEXITCODE "Saída: $($out | Select-Object -Last 5)"
            Assert-True (($out -join "`n") -match 'Catálogo de otimizações') 'Cabeçalho esperado'
        }
    }
    $cases += @{ Group = 'Integração'; Name = 'Simulação completa do perfil Competitive não altera o sistema nem cria backups'; Test = {
            $probe = @(
                @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; N = 'SilentInstalledAppsEnabled' },
                @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR'; N = 'AppCaptureEnabled' },
                @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; N = 'TaskbarAnimations' },
                @{ P = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'; N = 'DirectXUserGlobalSettings' },
                @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications'; N = 'GlobalUserDisabled' }
            )
            $before = $probe | ForEach-Object { "$(Get-WORegistryValue $_.P $_.N)" }
            $plan = (Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/getactivescheme')).Text
            $backupDir = Join-Path $global:WOTestProjectRoot 'backups'
            $sessionsBefore = @(Get-ChildItem -LiteralPath $backupDir -Directory -ErrorAction SilentlyContinue).Count
            $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $global:WOTestProjectRoot 'Main.ps1') -Action Competitive -DryRun -NonInteractive 2>&1
            Assert-Equal 0 $LASTEXITCODE "Saída: $($out | Select-Object -Last 5)"
            $text = $out -join "`n"
            Assert-True ($text -match 'SIMULA') 'Saída deveria indicar simulação'
            Assert-False ($text -match '\[SUCCESS') 'Nenhum SUCCESS deveria ocorrer em simulação'
            $after = $probe | ForEach-Object { "$(Get-WORegistryValue $_.P $_.N)" }
            Assert-Equal $before $after 'Registro inalterado'
            Assert-Equal $plan (Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/getactivescheme')).Text 'Plano de energia inalterado'
            Assert-Equal $sessionsBefore @(Get-ChildItem -LiteralPath $backupDir -Directory -ErrorAction SilentlyContinue).Count 'Nenhuma sessão de backup criada'
        }
    }
}
if (-not $SkipIntegration) {
    $cases += @{ Group = 'Integração'; Name = 'Relatório de compatibilidade de hardware (somente leitura) termina com código 0'; Test = {
            $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $global:WOTestProjectRoot 'Main.ps1') -Action HardwareReport -NonInteractive 2>&1
            Assert-Equal 0 $LASTEXITCODE "Saída: $($out | Select-Object -Last 5)"
            Assert-True (($out -join "`n") -match 'FULL SUPPORT|READ ONLY') 'Matriz exibida'
        }
    }
    $cases += @{ Group = 'Integração'; Name = 'Restauração de hardware em simulação não altera o sistema'; Test = {
            $before = (Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/getactivescheme')).Text
            $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $global:WOTestProjectRoot 'Main.ps1') -Action RestoreHardware -DryRun -NonInteractive 2>&1
            Assert-Equal 0 $LASTEXITCODE "Saída: $($out | Select-Object -Last 5)"
            Assert-False (($out -join "`n") -match '\[SUCCESS') 'Nenhuma alteração em simulação'
            Assert-Equal $before (Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/getactivescheme')).Text 'Plano inalterado'
        }
    }
}
if (-not $SkipIntegration) {
    $cases += @{ Group = 'Integração'; Name = 'Menu clássico (entrada redirecionada) abre e encerra com 0'; Test = {
            $out = '0' | & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $global:WOTestProjectRoot 'Main.ps1') -DryRun 2>&1
            Assert-Equal 0 $LASTEXITCODE "Saída: $($out | Select-Object -Last 5)"
            Assert-True (($out -join "`n") -match '\[30\] Relatório de compatibilidade') 'Menu clássico exibido'
        }
    }
}
if ($Group) { $cases = @($cases | Where-Object { $_.Group -eq $Group }) }

Write-Host ''
Write-Host "Windows Gaming Optimizer - testes ($($cases.Count) casos)" -ForegroundColor White
Write-Host ("Admin: {0} | PowerShell {1} | raiz temporária: {2}" -f $global:WO.IsAdmin, $PSVersionTable.PSVersion, $testRoot) -ForegroundColor DarkGray
$passed = 0; $failed = 0; $failures = @()
$sw = [Diagnostics.Stopwatch]::StartNew()
try {
    foreach ($g in ($cases | Group-Object { $_.Group })) {
        Write-Host ''
        Write-Host "[$($g.Name)]" -ForegroundColor Cyan
        foreach ($c in $g.Group) {
            $t = [Diagnostics.Stopwatch]::StartNew()
            try {
                & $c.Test *> $null
                $passed++
                Write-Host ('  [PASS] {0} ({1} ms)' -f $c.Name, $t.ElapsedMilliseconds) -ForegroundColor Green
            } catch {
                $failed++
                $failures += "$($g.Name) / $($c.Name): $($_.Exception.Message)"
                Write-Host ('  [FAIL] {0}' -f $c.Name) -ForegroundColor Red
                Write-Host ('         {0}' -f $_.Exception.Message) -ForegroundColor Red
            } finally {
                if ($global:WO.Session) { Stop-WOBackupSession }
                $global:WO.DryRun = $false
            }
        }
    }
} finally {
    Remove-WOTestArtifacts -TestRoot $testRoot
}
Write-Host ''
Write-Host ("Resultado: {0} aprovados, {1} reprovados em {2:N1} s" -f $passed, $failed, $sw.Elapsed.TotalSeconds) -ForegroundColor $(if ($failed) { 'Red' } else { 'Green' })
if (Test-Path -LiteralPath $global:WOTestKey) { Write-Host 'AVISO: chave de teste não removida.' -ForegroundColor Yellow }
exit $failed
