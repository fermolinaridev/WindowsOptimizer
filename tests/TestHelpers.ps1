#requires -Version 5.1
<#
.SYNOPSIS
    Infraestrutura comum dos testes: ambiente isolado + asserções.

.DESCRIPTION
    Os testes NÃO alteram configurações reais do sistema. O ambiente usa uma raiz temporária
    (logs/backups descartáveis) e as únicas escritas no registro acontecem na chave dedicada
    HKCU:\Software\WindowsOptimizerTests, removida ao final.
#>

$global:WOTestProjectRoot = Split-Path -Parent $PSScriptRoot
$global:WOTestKey = 'HKCU:\Software\WindowsOptimizerTests'
$global:WOTestModules = @('Hardware', 'Backup', 'Restore', 'Performance', 'GPU', 'Memory', 'Storage', 'Network', 'Services', 'Debloat', 'Benchmark',
    'HardwareSafety', 'Watchdog', 'HardwareMonitor', 'GPUOverclock', 'CPUOverclock', 'RAMTuning', 'FanControl', 'PowerControl', 'StressTest', 'AutoTuning', 'Undervolt', 'GameProfiles', 'UI')

function New-WOTestRoot {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("WOTests_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path (Join-Path $tmp 'config') -Force | Out-Null
    Copy-Item -Path (Join-Path $global:WOTestProjectRoot 'config\*.json') -Destination (Join-Path $tmp 'config') -Force
    return $tmp
}

function Remove-WOTestArtifacts {
    param([string] $TestRoot)
    if ($TestRoot -and (Test-Path -LiteralPath $TestRoot) -and $TestRoot -like '*WOTests_*') { Remove-Item -LiteralPath $TestRoot -Recurse -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $global:WOTestKey) { Remove-Item -LiteralPath $global:WOTestKey -Recurse -Force -ErrorAction SilentlyContinue }
}

function Assert-True {
    param($Condition, [string] $Message = 'Esperado verdadeiro')
    if (-not $Condition) { throw "ASSERT: $Message" }
}

function Assert-False {
    param($Condition, [string] $Message = 'Esperado falso')
    if ($Condition) { throw "ASSERT: $Message" }
}

function Assert-Equal {
    param($Expected, $Actual, [string] $Message = '')
    if ($Expected -is [array] -or $Actual -is [array]) {
        $e = @($Expected); $a = @($Actual)
        if ($e.Count -ne $a.Count -or (Compare-Object $e $a -SyncWindow 0)) { throw "ASSERT: $Message esperado [$($e -join ',')] obtido [$($a -join ',')]" }
        return
    }
    if ("$Expected" -ne "$Actual") { throw "ASSERT: $Message esperado '$Expected' obtido '$Actual'" }
}

function Assert-Near {
    param([double] $Expected, [double] $Actual, [double] $Tolerance = 0.01, [string] $Message = '')
    if ([math]::Abs($Expected - $Actual) -gt $Tolerance) { throw "ASSERT: $Message esperado ~$Expected obtido $Actual" }
}

function Assert-Throws {
    param([scriptblock] $Script, [string] $Message = 'Esperada exceção')
    $threw = $false
    try { & $Script } catch { $threw = $true }
    if (-not $threw) { throw "ASSERT: $Message" }
}
