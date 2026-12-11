#requires -Version 5.1
<#
.SYNOPSIS
    Windows Gaming Optimizer - ponto de entrada PowerShell (use WindowsOptimizer.bat).

.DESCRIPTION
    Menu interativo de diagnóstico e otimização do Windows 10/11 para jogos.
    Todas as alterações passam pelo motor de otimizações (modules/Core.ps1), que cria backup
    por sessão, tenta criar ponto de restauração, valida cada alteração e permite rollback.

.PARAMETER Action
    Menu (padrão) | Diagnose | Recommended | Balanced | Gaming | Competitive | Restore |
    Snapshot | ListOptimizations

.PARAMETER DryRun
    Simula: mostra exatamente o que seria alterado, sem alterar nada.

.PARAMETER NonInteractive
    Não faz perguntas; toda confirmação é respondida como NÃO (útil para testes/simulação).

.EXAMPLE
    .\WindowsOptimizer.bat
.EXAMPLE
    .\WindowsOptimizer.bat -Action Gaming -DryRun
#>
[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Diagnose', 'Recommended', 'Balanced', 'Gaming', 'Competitive', 'Restore', 'Snapshot', 'ListOptimizations', 'RestoreHardware', 'HardwareReport', 'HardwareMonitor')]
    [string] $Action = 'Menu',
    [switch] $DryRun,
    [switch] $NonInteractive
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'Continue'
$root = $PSScriptRoot
if (-not $root) { $root = Split-Path -Parent $MyInvocation.MyCommand.Path }

$moduleOrder = @('Core', 'Hardware', 'Backup', 'Restore', 'Performance', 'GPU', 'Memory', 'Storage', 'Network', 'Services', 'Debloat', 'Benchmark',
    'HardwareSafety', 'Watchdog', 'HardwareMonitor', 'GPUOverclock', 'CPUOverclock', 'RAMTuning', 'FanControl', 'PowerControl', 'StressTest', 'AutoTuning', 'Undervolt', 'GameProfiles')
. (Join-Path $root 'modules\Core.ps1')
Initialize-WOEnvironment -Root $root -DryRun:$DryRun -NonInteractive:$NonInteractive
foreach ($m in $moduleOrder | Where-Object { $_ -ne 'Core' }) {
    $file = Join-Path $root "modules\$m.ps1"
    try { . $file }
    catch {
        Write-Host "ERRO ao carregar o módulo $m : $($_.Exception.Message)" -ForegroundColor Red
        Write-WOLog -Level ERROR -Message "Falha ao carregar $file : $($_.Exception.Message)"
        exit 2
    }
}

# ---------------------------------------------------------------------------
# Perfis
# ---------------------------------------------------------------------------
function Get-WOProfileIds {
    param([Parameter(Mandatory)] [string] $Name)
    if ($Name -eq 'Custom') { return @($global:WO.Catalog.Keys) }
    $p = $global:WO.Config['profiles']
    if (-not $p -or -not $p.Contains($Name)) { throw "Perfil '$Name' não encontrado em config/profiles.json" }
    return @($p[$Name].Optimizations)
}

function Get-WORecommendedProfile {
    $hw = Get-WOHardwareInfo
    $reasons = @()
    $name = 'Gaming'
    if ($hw.Chassis.IsVirtualMachine) { $name = 'Balanced'; $reasons += 'Máquina virtual: apenas ajustes conservadores.' }
    elseif ($hw.Chassis.IsLaptop) { $reasons += 'Notebook: perfil Gaming com plano Equilibrado preservado e ajustes de energia somente na tomada.' }
    else { $reasons += 'Desktop: perfil Gaming completo.' }
    if ($hw.CPU.IsDualCcdX3D) { $reasons += 'Ryzen X3D com dois CCDs: plano Equilibrado + Modo de Jogo preservados.' }
    if ($hw.CPU.IsHybrid) { $reasons += 'CPU híbrida: estacionamento de núcleos não é alterado.' }
    $reasons += 'O perfil Competitive (itens experimentais) nunca é escolhido automaticamente.'
    return [pscustomobject]@{ Name = $name; Reasons = $reasons }
}

function Invoke-WOProfile {
    param([Parameter(Mandatory)] [ValidateSet('Balanced', 'Gaming', 'Competitive', 'Recommended')] [string] $Name, [switch] $DryRun)
    if ($Name -eq 'Recommended') {
        $rec = Get-WORecommendedProfile
        Write-WOHeader "Otimização automática recomendada: perfil $($rec.Name.ToUpper())"
        foreach ($r in $rec.Reasons) { Write-Host "  - $r" -ForegroundColor Gray }
        $Name = $rec.Name
    }
    $profileCfg = $global:WO.Config['profiles'][$Name]
    if ($profileCfg) { Write-Host ''; Write-Host "  $($profileCfg.Description)" -ForegroundColor DarkGray }
    $ids = Get-WOProfileIds -Name $Name
    $simulate = $DryRun -or $global:WO.DryRun

    $before = $null
    if (-not $simulate -and $global:WO.IsAdmin -and (Confirm-WOAction -Message 'Coletar um snapshot de diagnóstico ANTES (recomendado para comparar; ~1 min)?')) {
        $before = New-WOSnapshot -Label "antes_$Name"
    }
    Invoke-WOOptimizations -Ids $ids -Label "Perfil $($Name.ToUpper())" -DryRun:$simulate
    Show-WOManualNotes
    if ($before -and (Confirm-WOAction -Message 'Coletar snapshot DEPOIS e comparar? (para métricas de repouso, o ideal é reiniciar antes)')) {
        $after = New-WOSnapshot -Label "depois_$Name"
        Compare-WOSnapshots -Before $before.Data -After $after.Data
    }
}

function Invoke-WOModuleSelection {
    <# Lista as otimizações de um módulo (ou ids) com estado atual e permite escolher, simular ou aplicar. #>
    param([string] $Module, [string[]] $Ids, [string] $Title = 'Otimizações', [string[]] $Exclude = @())
    $hw = Get-WOHardwareInfo
    $defs = if ($Ids) { @(Get-WOOptimization -Id $Ids) } elseif ($Module) { @(Get-WOOptimization -Module $Module) } else { @(Get-WOOptimization) }
    $defs = @($defs | Where-Object { $Exclude -notcontains $_.Id })
    if ($defs.Count -eq 0) { Write-WOStatus -Status SKIPPED -Message 'Nenhuma otimização disponível.' -NoRecord; return }
    Write-Host '  Avaliando estado atual...' -ForegroundColor DarkGray
    $items = foreach ($d in $defs) {
        $s = Get-WOOptimizationState -Definition $d -Hardware $hw
        $tag = switch ($s.State) { 'Pendente' { '' } 'JaAplicada' { ' (já aplicada)' } default { ' (N/A)' } }
        $flags = @($d.Evidence)
        if ($d.Reversible -ne 'Total') { $flags += "reversível: $($d.Reversible)" }
        if ($d.RequiresReboot) { $flags += 'reinício' }
        [pscustomobject]@{
            Label    = ('{0}{1}  [{2}]' -f $d.Title, $tag, ($flags -join ', '))
            # Pré-seleciona apenas itens pendentes, não experimentais, totalmente reversíveis e sem confirmação obrigatória.
            Selected = ($s.State -eq 'Pendente' -and -not $d.RequiresConfirmation)
            Disabled = ($s.State -ne 'Pendente')
            Note     = if ($s.State -eq 'NaoAplicavel') { "motivo: $($s.Reason)" } else { $null }
            Detail   = @("Id: $($d.Id)", "Evidência: $($d.Evidence) | Reversível: $($d.Reversible) | Risco: $($d.Risk) | Reinício: $($d.RequiresReboot)", '', $d.Description, '', "Justificativa: $($d.Justification)", $(if ($d.Reference) { "Referência: $($d.Reference)" } else { '' }))
            Id       = $d.Id
        }
    }
    $items = @($items)
    if (@($items | Where-Object { -not $_.Disabled }).Count -eq 0) {
        foreach ($it in $items) { Write-Host "  - $($it.Label)" -ForegroundColor DarkGray; if ($it.Note) { Write-Host "      $($it.Note)" -ForegroundColor DarkGray } }
        Write-WOStatus -Status SKIPPED -Message 'Nada pendente neste grupo: tudo já aplicado ou não aplicável a este hardware.' -NoRecord
        return
    }
    $action = Show-WOChecklist -Items $items -Title $Title
    if ($action -eq 'Cancel') { return }
    $selected = @($items | Where-Object { $_.Selected -and -not $_.Disabled } | ForEach-Object { $_.Id })
    if ($selected.Count -eq 0) { Write-WOStatus -Status SKIPPED -Message 'Nenhum item selecionado.' -NoRecord; return }
    Invoke-WOOptimizations -Ids $selected -Label $Title -DryRun:($action -eq 'Simulate') -SkipPlanConfirmation
    Show-WOManualNotes
}

# ---------------------------------------------------------------------------
# Telas
# ---------------------------------------------------------------------------
function Show-WOBanner {
    Clear-Host
    $hw = $global:WO.Hardware
    Write-Host ''
    Write-Host '  ======================================================================' -ForegroundColor DarkCyan
    Write-Host "   WINDOWS GAMING OPTIMIZER  v$($global:WO.Version)" -ForegroundColor White
    Write-Host '   Desempenho real, estabilidade, segurança e reversibilidade' -ForegroundColor DarkGray
    Write-Host '  ======================================================================' -ForegroundColor DarkCyan
    if ($hw) {
        Write-Host ("   {0} (build {1}.{2}){3}" -f $hw.OS.Caption, $hw.OS.Build, $hw.OS.UBR, $(if ($hw.OS.IsInsider) { ' [Insider]' } else { '' })) -ForegroundColor Gray
        Write-Host ("   CPU: {0}" -f $hw.CPU.Name) -ForegroundColor Gray
        Write-Host ("   GPU: {0}" -f (($hw.GPUs | Where-Object { -not $_.IsVirtual } | ForEach-Object { $_.Name }) -join ' | ')) -ForegroundColor Gray
        Write-Host ("   RAM: {0} GB {1} | {2}" -f $hw.Memory.TotalGB, $hw.Memory.Type, $(if ($hw.Chassis.IsLaptop) { 'Notebook' } else { 'Desktop' })) -ForegroundColor Gray
    }
    if (-not $global:WO.IsAdmin) { Write-Host '   MODO SOMENTE LEITURA: sem privilégios de administrador (análises e simulações funcionam).' -ForegroundColor Yellow }
    if ($global:WO.DryRun) { Write-Host '   MODO SIMULAÇÃO ATIVO: nenhuma alteração será aplicada.' -ForegroundColor Magenta }
    Write-Host ''
}

function Show-WOMainMenu {
    Write-Host '  [01] Diagnóstico completo do computador' -ForegroundColor Gray
    Write-Host '  [02] Otimização automática recomendada' -ForegroundColor Gray
    Write-Host '  [03] Perfil Gaming' -ForegroundColor Gray
    Write-Host '  [04] Perfil Competitive' -ForegroundColor Gray
    Write-Host '  [05] Otimização de internet' -ForegroundColor Gray
    Write-Host '  [06] Otimização de CPU e energia' -ForegroundColor Gray
    Write-Host '  [07] Otimização de GPU' -ForegroundColor Gray
    Write-Host '  [08] Otimização de memória RAM' -ForegroundColor Gray
    Write-Host '  [09] Otimização de armazenamento' -ForegroundColor Gray
    Write-Host '  [10] Windows Debloat' -ForegroundColor Gray
    Write-Host '  [11] Gerenciar programas de inicialização' -ForegroundColor Gray
    Write-Host '  [12] Otimização personalizada' -ForegroundColor Gray
    Write-Host '  [13] Comparar resultados' -ForegroundColor Gray
    Write-Host '  [14] Restaurar configurações originais' -ForegroundColor Gray
    Write-Host '  [15] Visualizar logs' -ForegroundColor Gray
    Write-Host '  [16] Simular otimizações sem aplicar alterações' -ForegroundColor Gray
    Write-Host '  ---------------------------- HARDWARE ----------------------------' -ForegroundColor DarkCyan
    Write-Host '  [17] Hardware Monitor - tempo real      [24] Power Limit Control' -ForegroundColor Gray
    Write-Host '  [18] GPU Overclock                      [25] Hardware Performance Profiles' -ForegroundColor Gray
    Write-Host '  [19] CPU Overclock                      [26] Stress Test' -ForegroundColor Gray
    Write-Host '  [20] RAM Tuning                         [27] Game Profiles' -ForegroundColor Gray
    Write-Host '  [21] Automatic Overclock Scanner        [28] Comparar benchmarks' -ForegroundColor Gray
    Write-Host '  [22] Automatic Undervolt Scanner        [29] Restaurar configurações de hardware' -ForegroundColor Gray
    Write-Host '  [23] Fan Control                        [30] Relatório de compatibilidade' -ForegroundColor Gray
    Write-Host '  [00] Sair' -ForegroundColor Gray
    Write-Host ''
}

function Show-WOHardwareRestoreMenu {
    Write-WOHeader 'Restaurar configurações de hardware'
    $sessions = @(Get-WOHardwareSessions)
    Write-Host ("  Sessões de hardware com alterações pendentes de reversão: {0}" -f @($sessions | Where-Object { $_.Pending -gt 0 }).Count) -ForegroundColor Gray
    foreach ($s in $sessions | Select-Object -First 10) { Write-Host ('   {0}  {1,-40} alterações {2,3}  pendentes {3,3}' -f $s.Id, $s.Reason, $s.Changes, $s.Pending) -ForegroundColor DarkGray }
    if (Confirm-WOAction -Message 'Simular a restauração primeiro?') { Restore-WOHardwareDefaults -DryRun }
    if (Confirm-WOAction -Message 'Restaurar agora as configurações de hardware originais (journal + padrões do driver)?') { Restore-WOHardwareDefaults }
}

function Invoke-WOFullDiagnosis {
    $transcript = Join-Path $global:WO.LogDir ("Diagnostico_{0}.txt" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
    $started = $false
    try { Start-Transcript -LiteralPath $transcript -Force | Out-Null; $started = $true } catch { }
    try {
        Write-WOHeader 'Diagnóstico completo'
        $hw = Get-WOHardwareInfo -Refresh
        Show-WOHardwareSummary -Hardware $hw
        Write-WOHeader 'Métricas do sistema (medidas)'
        $snap = New-WOSnapshot -Label 'diagnostico'
        Show-WOSnapshot -Snapshot $snap.Data
        Show-WOPerformanceAnalysis
        Show-WOGpuAnalysis
        Show-WOMemoryAnalysis
        Show-WOStorageAnalysis
        Show-WONetworkAnalysis
        Show-WOServicesAnalysis
        Write-WOHeader 'Estado das otimizações disponíveis'
        $states = @(Get-WOOptimization | ForEach-Object { Get-WOOptimizationState -Definition $_ -Hardware $hw })
        Show-WOOptimizationPlan -States $states
        $rec = Get-WORecommendedProfile
        Write-Host ''
        Write-Host "  Perfil recomendado para este hardware: $($rec.Name.ToUpper())" -ForegroundColor Cyan
        foreach ($r in $rec.Reasons) { Write-Host "   - $r" -ForegroundColor DarkGray }
        $report = Write-WOReport -Title 'Diagnóstico completo'
        Write-Host ''
        Write-Host "  Snapshot: $($snap.Path)" -ForegroundColor DarkGray
        if ($report) { Write-Host "  Relatório: $report" -ForegroundColor DarkGray }
        if ($started) { Write-Host "  Transcrição completa: $transcript" -ForegroundColor DarkGray }
    } finally { if ($started) { try { Stop-Transcript | Out-Null } catch { } } }
}

function Show-WONetworkMenu {
    while ($true) {
        Write-WOHeader 'Otimização de internet'
        Write-Host '  [1] Diagnóstico de latência, jitter e perda de pacotes' -ForegroundColor Gray
        Write-Host '  [2] Análise da configuração (TCP/IP, RSS, energia, QoS, gargalos)' -ForegroundColor Gray
        Write-Host '  [3] Otimizar (teste antes -> ajustes escolhidos -> teste depois)' -ForegroundColor Gray
        Write-Host '  [4] Testar servidores DNS e escolher' -ForegroundColor Gray
        Write-Host '  [5] Limpar cache DNS' -ForegroundColor Gray
        Write-Host '  [0] Voltar' -ForegroundColor Gray
        switch (Read-WOInput -Prompt 'Escolha:') {
            '1' { [void](Invoke-WONetworkDiagnostics); Wait-WOKey }
            '2' { Show-WONetworkAnalysis; Wait-WOKey }
            '3' {
                Write-WOSection 'Teste ANTES das alterações'
                $before = Invoke-WONetworkDiagnostics
                $global:WO.Results.Clear()
                Invoke-WOModuleSelection -Module 'Network' -Title 'Otimizações de rede'
                $changed = @($global:WO.Results | Where-Object { $_.Status -in 'SUCCESS', 'WARNING' -and $_.Id -like 'net.*' }).Count -gt 0
                if ($changed) {
                    Write-Host '  Aguardando 5 s para o adaptador estabilizar...' -ForegroundColor DarkGray
                    Start-Sleep -Seconds 5
                    [void](Get-WOHardwareInfo -Refresh)
                    Write-WOSection 'Teste DEPOIS das alterações'
                    $after = Invoke-WONetworkDiagnostics
                    Compare-WONetworkDiagnostics -Before $before -After $after
                }
                Wait-WOKey
            }
            '4' { Invoke-WODnsSelection; Wait-WOKey }
            '5' { if ($global:WO.IsAdmin -or $global:WO.DryRun) { Clear-WODnsCache } else { Write-WOStatus -Status ERROR -Message 'Requer administrador.' -NoRecord }; Wait-WOKey }
            default { return }
        }
    }
}

function Show-WOCpuMenu {
    Show-WOPerformanceAnalysis
    while ($true) {
        Write-WOSection 'CPU e energia'
        Write-Host '  [1] Escolher e aplicar otimizações de CPU/energia/Windows' -ForegroundColor Gray
        Write-Host '  [2] Análise de serviços (consumo de recursos)' -ForegroundColor Gray
        Write-Host '  [3] Definir serviços de terceiros como Manual' -ForegroundColor Gray
        Write-Host '  [0] Voltar' -ForegroundColor Gray
        switch (Read-WOInput -Prompt 'Escolha:') {
            '1' { Invoke-WOModuleSelection -Module 'Performance' -Title 'CPU, energia e Windows'; Wait-WOKey }
            '2' { Show-WOServicesAnalysis; Wait-WOKey }
            '3' { Invoke-WOThirdPartyServiceTuning; Wait-WOKey }
            default { return }
        }
    }
}

function Show-WOGpuMenu {
    Show-WOGpuAnalysis
    while ($true) {
        Write-WOSection 'GPU'
        Write-Host '  [1] Escolher e aplicar otimizações de GPU' -ForegroundColor Gray
        Write-Host '  [2] Definir GPU de alto desempenho para um jogo (.exe)' -ForegroundColor Gray
        Write-Host '  [0] Voltar' -ForegroundColor Gray
        switch (Read-WOInput -Prompt 'Escolha:') {
            '1' { Invoke-WOModuleSelection -Module 'GPU' -Title 'Otimizações de GPU'; Wait-WOKey }
            '2' {
                $exe = (Read-WOInput -Prompt 'Caminho completo do executável do jogo:').Trim('"')
                if ($exe) {
                    if (-not $global:WO.IsAdmin -and -not $global:WO.DryRun) { Write-WOStatus -Status WARNING -Message 'Sem administrador o ponto de restauração não é criado; o backup da sessão continua sendo feito.' -NoRecord }
                    Set-WOAppGpuPreference -ExePath $exe
                }
                Wait-WOKey
            }
            default { return }
        }
    }
}

function Show-WOStorageMenu {
    Show-WOStorageAnalysis
    while ($true) {
        Write-WOSection 'Armazenamento'
        Write-Host '  [1] Escolher e aplicar (TRIM, otimização agendada, limpeza de temporários)' -ForegroundColor Gray
        Write-Host '  [2] Manutenção agora: ReTrim em SSDs / análise e desfragmentação de HDDs' -ForegroundColor Gray
        Write-Host '  [0] Voltar' -ForegroundColor Gray
        switch (Read-WOInput -Prompt 'Escolha:') {
            '1' { Invoke-WOModuleSelection -Module 'Storage' -Title 'Armazenamento'; Wait-WOKey }
            '2' { Invoke-WOVolumeMaintenance; Wait-WOKey }
            default { return }
        }
    }
}

function Show-WOLogsMenu {
    Write-WOHeader 'Logs e relatórios'
    $files = @(Get-ChildItem -LiteralPath $global:WO.LogDir -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 20)
    if ($files.Count -eq 0) { Write-Host '  Nenhum log.' -ForegroundColor DarkGray; return }
    $i = 0
    foreach ($f in $files) { $i++; Write-Host ('  [{0,2}] {1:yyyy-MM-dd HH:mm}  {2,-45} {3,10}' -f $i, $f.LastWriteTime, $f.Name, (Format-WOBytes $f.Length)) -ForegroundColor Gray }
    Write-Host ''
    Write-Host "  Pasta: $($global:WO.LogDir)" -ForegroundColor DarkGray
    $c = Read-WOInput -Prompt 'Número para exibir as últimas 60 linhas (N<n> abre no Bloco de Notas, 0 volta):'
    if ($c -match '^[Nn](\d+)$' -and [int]$Matches[1] -ge 1 -and [int]$Matches[1] -le $files.Count) { Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$($files[[int]$Matches[1] - 1].FullName)`""; return }
    if ($c -match '^\d+$' -and [int]$c -ge 1 -and [int]$c -le $files.Count) {
        Write-Host ''
        Get-Content -LiteralPath $files[[int]$c - 1].FullName -Tail 60 -Encoding UTF8 | ForEach-Object { Write-Host "  $_" -ForegroundColor Gray }
    }
}

function Show-WOSimulationMenu {
    Write-WOHeader 'Simulação (nenhuma alteração será feita)'
    Write-Host '  [1] Otimização automática recomendada' -ForegroundColor Gray
    Write-Host '  [2] Perfil Balanced' -ForegroundColor Gray
    Write-Host '  [3] Perfil Gaming' -ForegroundColor Gray
    Write-Host '  [4] Perfil Competitive' -ForegroundColor Gray
    Write-Host '  [5] Personalizada (escolher itens)' -ForegroundColor Gray
    Write-Host '  [0] Voltar' -ForegroundColor Gray
    switch (Read-WOInput -Prompt 'Escolha:') {
        '1' { Invoke-WOProfile -Name Recommended -DryRun }
        '2' { Invoke-WOProfile -Name Balanced -DryRun }
        '3' { Invoke-WOProfile -Name Gaming -DryRun }
        '4' { Invoke-WOProfile -Name Competitive -DryRun }
        '5' {
            $prev = $global:WO.DryRun; $global:WO.DryRun = $true
            try { Invoke-WOModuleSelection -Title 'Simulação personalizada' } finally { $global:WO.DryRun = $prev }
        }
    }
}

function Show-WOOptimizationList {
    $hw = Get-WOHardwareInfo
    Write-WOHeader 'Catálogo de otimizações'
    foreach ($g in (Get-WOOptimization | Group-Object Module)) {
        Write-WOSection $g.Name
        $states = @($g.Group | ForEach-Object { Get-WOOptimizationState -Definition $_ -Hardware $hw })
        Show-WOOptimizationPlan -States $states
    }
}

function Start-WOMenuLoop {
    [void](Get-WOHardwareInfo)
    # Recuperação após reinício inesperado durante ajuste/teste de hardware (nada é aplicado sem confirmação).
    try { Test-WOHardwareRecovery } catch { Write-WOLog -Level WARNING -Message "Verificação de recuperação: $($_.Exception.Message)" }
    while ($true) {
        Show-WOBanner
        Show-WOMainMenu
        $choice = Read-WOInput -Prompt 'Escolha uma opção:'
        $global:WO.Results.Clear(); $global:WO.ManualNotes.Clear(); $global:WO.NotesShown = 0; $global:WO.RebootRequired = $false
        $pause = $true
        try {
            switch ($choice) {
                { $_ -in '1', '01' } { Invoke-WOFullDiagnosis; break }
                { $_ -in '2', '02' } { Invoke-WOProfile -Name Recommended; break }
                { $_ -in '3', '03' } { Invoke-WOProfile -Name Gaming; break }
                { $_ -in '4', '04' } { Invoke-WOProfile -Name Competitive; break }
                { $_ -in '5', '05' } { Show-WONetworkMenu; $pause = $false; break }
                { $_ -in '6', '06' } { Show-WOCpuMenu; $pause = $false; break }
                { $_ -in '7', '07' } { Show-WOGpuMenu; $pause = $false; break }
                { $_ -in '8', '08' } { Show-WOMemoryAnalysis; Invoke-WOModuleSelection -Module 'Memory' -Title 'Memória'; break }
                { $_ -in '9', '09' } { Show-WOStorageMenu; $pause = $false; break }
                '10' { Show-WODebloatMenu; $pause = $false; break }
                '11' { Show-WOStartupManager; $pause = $false; break }
                '12' { Invoke-WOModuleSelection -Title 'Otimização personalizada (todas as otimizações)'; break }
                '13' { Show-WOCompareMenu; $pause = $false; break }
                '14' { Show-WORestoreMenu; break }
                '15' { Show-WOLogsMenu; break }
                '16' { Show-WOSimulationMenu; break }
                '17' { Start-WOMonitorMenu; break }
                '18' { Show-WOGpuOverclockMenu; $pause = $false; break }
                '19' { Show-WOCpuOverclockMenu; $pause = $false; break }
                '20' { Show-WORamTuningMenu; $pause = $false; break }
                '21' { Show-WOAutoOverclockMenu; break }
                '22' { Show-WOUndervoltMenu; break }
                '23' { Show-WOFanControlMenu; $pause = $false; break }
                '24' { Show-WOPowerControlMenu; $pause = $false; break }
                '25' { Show-WOHardwareProfilesMenu; $pause = $false; break }
                '26' { Show-WOStressTestMenu; $pause = $false; break }
                '27' { Show-WOGameProfilesMenu; $pause = $false; break }
                '28' { Show-WOBenchmarkCompareMenu; break }
                '29' { Show-WOHardwareRestoreMenu; break }
                '30' { Show-WOCompatibilityReport; break }
                { $_ -in '0', '00' } { Write-WOLog -Level INFO -Message 'Encerrado pelo usuário.'; return }
                default { Write-Host '  Opção inválida.' -ForegroundColor Yellow; Start-Sleep -Milliseconds 700; $pause = $false }
            }
        } catch {
            Write-WOStatus -Status ERROR -Message "Erro inesperado: $($_.Exception.Message)" -NoRecord
            Write-WOLog -Level ERROR -Message ($_ | Out-String)
        }
        if ($pause) { Wait-WOKey }
    }
}

# ---------------------------------------------------------------------------
# Execução
# ---------------------------------------------------------------------------
try {
    switch ($Action) {
        'Menu' { Start-WOMenuLoop }
        'Diagnose' { Invoke-WOFullDiagnosis }
        'Recommended' { Invoke-WOProfile -Name Recommended -DryRun:$DryRun }
        'Balanced' { Invoke-WOProfile -Name Balanced -DryRun:$DryRun }
        'Gaming' { Invoke-WOProfile -Name Gaming -DryRun:$DryRun }
        'Competitive' { Invoke-WOProfile -Name Competitive -DryRun:$DryRun }
        'Restore' { Show-WORestoreMenu }
        'Snapshot' { $s = New-WOSnapshot -Label 'cli'; Show-WOSnapshot -Snapshot $s.Data; Write-Host "  Salvo em: $($s.Path)" }
        'ListOptimizations' { Show-WOOptimizationList }
        'RestoreHardware' { Restore-WOHardwareDefaults -DryRun:$DryRun }
        'HardwareReport' { Show-WOCompatibilityReport }
        'HardwareMonitor' { [void](Show-WOHardwareMonitor -DurationSec $(if ($NonInteractive) { 5 } else { 0 })) }
    }
    exit 0
} catch {
    Write-Host "ERRO FATAL: $($_.Exception.Message)" -ForegroundColor Red
    Write-WOLog -Level ERROR -Message ($_ | Out-String)
    exit 1
}
