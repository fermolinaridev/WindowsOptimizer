#requires -Version 5.1
<#
.SYNOPSIS
    Adaptador Pester (3.x / 4.x, incluído no Windows) para os mesmos casos de Run-Tests.ps1.

.EXAMPLE
    Invoke-Pester .\tests\WindowsOptimizer.Tests.ps1

.NOTES
    O Pester 5 mudou o modelo de execução (fases de descoberta/execução). Com Pester 5, use
    o runner próprio: .\tests\Run-Tests.ps1 (mesmos casos, sem dependências).
#>
$pester = Get-Module Pester
if ($pester -and $pester.Version.Major -ge 5) {
    throw 'Este adaptador suporta Pester 3.x/4.x. Com Pester 5, execute .\tests\Run-Tests.ps1.'
}

. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $PSScriptRoot 'TestCases.ps1')
$testRoot = New-WOTestRoot
. (Join-Path $global:WOTestProjectRoot 'modules\Core.ps1')
Initialize-WOEnvironment -Root $testRoot -NonInteractive -TestMode
foreach ($m in 'Hardware', 'Backup', 'Restore', 'Performance', 'GPU', 'Memory', 'Storage', 'Network', 'Services', 'Debloat', 'Benchmark') {
    . (Join-Path $global:WOTestProjectRoot "modules\$m.ps1")
}

try {
    foreach ($g in (Get-WOTestCases | Group-Object { $_.Group })) {
        Describe "Windows Gaming Optimizer - $($g.Name)" {
            foreach ($c in $g.Group) {
                It $c.Name {
                    try { & $c.Test *> $null }
                    finally { if ($global:WO.Session) { Stop-WOBackupSession }; $global:WO.DryRun = $false }
                }
            }
        }
    }
} finally {
    Remove-WOTestArtifacts -TestRoot $testRoot
}
