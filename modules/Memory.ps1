#requires -Version 5.1
<#
.SYNOPSIS
    Análise de memória RAM e correção de configurações que fogem do padrão recomendado.

.DESCRIPTION
    Princípios (e o que NÃO é feito):
      - Não há "limpador de RAM", nem esvaziamento periódico da lista standby: a memória em cache
        é reaproveitada instantaneamente pelo Windows e descartá-la piora carregamentos/stutter.
      - O arquivo de paginação nunca é desativado. Só é devolvido ao modo "gerenciado pelo sistema"
        quando está desativado ou pequeno demais (causa de travamentos por falta de commit).
      - A compressão de memória (padrão do Windows) só é reativada caso alguém a tenha desligado.
#>

function Get-WOMemoryStatus {
    $os = Get-WOCim -ClassName Win32_OperatingSystem
    $perf = Get-WOCim -ClassName Win32_PerfFormattedData_PerfOS_Memory
    $pf = @(Get-WOCim -ClassName Win32_PageFileUsage)
    $cs = Get-WOCim -ClassName Win32_ComputerSystem
    $totalMB = if ($os) { [double]$os.TotalVisibleMemorySize / 1KB } else { $null }
    $freeMB = if ($os) { [double]$os.FreePhysicalMemory / 1KB } else { $null }
    $availMB = if ($perf) { [double]$perf.AvailableMBytes } else { $freeMB }
    $commitUsed = if ($perf) { [double]$perf.CommittedBytes } else { $null }
    $commitLimit = if ($perf) { [double]$perf.CommitLimit } else { $null }
    $mm = $null
    try { $mm = Get-MMAgent -ErrorAction Stop } catch { }
    return [pscustomobject]@{
        TotalMB            = $totalMB
        AvailableMB        = $availMB
        UsedMB             = if ($totalMB) { $totalMB - $availMB } else { $null }
        AvailablePercent   = if ($totalMB) { [math]::Round($availMB / $totalMB * 100, 1) } else { $null }
        CommitUsedGB       = if ($commitUsed) { [math]::Round($commitUsed / 1GB, 2) } else { $null }
        CommitLimitGB      = if ($commitLimit) { [math]::Round($commitLimit / 1GB, 2) } else { $null }
        CommitPercent      = if ($commitLimit) { [math]::Round($commitUsed / $commitLimit * 100, 1) } else { $null }
        HardFaultsPerSec   = if ($perf) { $perf.PageReadsPersec } else { $null }
        PagesInputPerSec   = if ($perf) { $perf.PagesInputPersec } else { $null }
        CacheMB            = if ($perf) { [math]::Round(([double]$perf.StandbyCacheNormalPriorityBytes + [double]$perf.StandbyCacheReserveBytes + [double]$perf.StandbyCacheCoreBytes) / 1MB, 0) } else { $null }
        PagefileAutomatic  = if ($cs) { [bool]$cs.AutomaticManagedPagefile } else { $null }
        Pagefiles          = @($pf | ForEach-Object { [pscustomobject]@{ Name = $_.Name; AllocatedMB = $_.AllocatedBaseSize; CurrentMB = $_.CurrentUsage; PeakMB = $_.PeakUsage } })
        MemoryCompression  = if ($mm) { [bool]$mm.MemoryCompression } else { $null }
        PageCombining      = if ($mm) { [bool]$mm.PageCombining } else { $null }
    }
}

function Get-WOTopMemoryProcesses {
    param([int] $Top = 15)
    $groups = Get-Process -ErrorAction SilentlyContinue | Group-Object ProcessName | ForEach-Object {
        [pscustomobject]@{
            Name      = $_.Name
            Count     = $_.Count
            PrivateMB = [math]::Round((($_.Group | Measure-Object -Property PrivateMemorySize64 -Sum).Sum) / 1MB, 0)
            WorkingMB = [math]::Round((($_.Group | Measure-Object -Property WorkingSet64 -Sum).Sum) / 1MB, 0)
        }
    }
    return @($groups | Sort-Object WorkingMB -Descending | Select-Object -First $Top)
}

function Get-WOPagefileAssessment {
    <# Retorna @{NeedsFix; Reason}. Só sinaliza paginação desativada ou pequena demais. #>
    $cs = Get-WOCim -ClassName Win32_ComputerSystem
    if (-not $cs) { return [pscustomobject]@{ NeedsFix = $false; Reason = 'Não foi possível ler a configuração.' } }
    if ($cs.AutomaticManagedPagefile) { return [pscustomobject]@{ NeedsFix = $false; Reason = 'Arquivo de paginação já é gerenciado pelo sistema (recomendado).' } }
    $settings = @(Get-WOCim -ClassName Win32_PageFileSetting)
    if ($settings.Count -eq 0) { return [pscustomobject]@{ NeedsFix = $true; Reason = 'Arquivo de paginação DESATIVADO: jogos podem fechar por falta de memória comprometida e despejos de falha não são gerados.' } }
    $maxTotal = ($settings | Measure-Object -Property MaximumSize -Sum).Sum
    $systemManagedEntries = @($settings | Where-Object { $_.MaximumSize -eq 0 })
    if ($systemManagedEntries.Count -gt 0) { return [pscustomobject]@{ NeedsFix = $false; Reason = 'Arquivo de paginação com tamanho gerenciado pelo sistema por unidade.' } }
    if ($maxTotal -lt 4096) { return [pscustomobject]@{ NeedsFix = $true; Reason = "Arquivo de paginação personalizado com máximo de $maxTotal MB: pequeno demais para jogos modernos." } }
    return [pscustomobject]@{ NeedsFix = $false; Reason = "Tamanho personalizado ($maxTotal MB máx.) considerado adequado; não será alterado." }
}

# ---------------------------------------------------------------------------
# Catálogo
# ---------------------------------------------------------------------------
Register-WOOptimization -Id 'mem.compression-default' -Module 'Memory' `
    -Title 'Compressão de memória ativada (padrão do Windows)' `
    -Description 'Reativa a compressão de memória somente se ela tiver sido desativada.' `
    -Justification 'Comprimir páginas na RAM é muito mais rápido do que enviá-las ao disco. Desativá-la (dica comum em tutoriais) aumenta a paginação e o stutter quando a RAM enche.' `
    -Evidence 'Comprovada' -RequiresReboot $true -Reference 'https://learn.microsoft.com/powershell/module/mmagent/enable-mmagent' `
    -Requirement { param($hw) if ($hw.OS.Build -lt 10240) { 'Requer Windows 10 ou superior.' } } `
    -IsApplied { param($hw) [bool](Get-MMAgent -ErrorAction Stop).MemoryCompression } `
    -Apply { param($hw) Set-WOMemoryCompression -Enabled $true | Out-Null }

Register-WOOptimization -Id 'mem.pagefile-system-managed' -Module 'Memory' `
    -Title 'Arquivo de paginação gerenciado pelo sistema (somente se desativado/pequeno)' `
    -Description 'Devolve o arquivo de paginação ao modo automático apenas quando ele está desativado ou com máximo < 4 GB.' `
    -Justification 'A Microsoft recomenda o tamanho gerenciado pelo sistema. Sem arquivo de paginação o limite de commit fica igual à RAM física e jogos podem fechar com "memória insuficiente" mesmo com RAM livre. Tamanhos personalizados razoáveis não são alterados.' `
    -Evidence 'Comprovada' -RequiresReboot $true -Reference 'https://learn.microsoft.com/troubleshoot/windows-client/performance/how-to-determine-the-appropriate-page-file-size-for-64-bit-versions-of-windows' `
    -Requirement { param($hw) $a = Get-WOPagefileAssessment; if (-not $a.NeedsFix) { $a.Reason } } `
    -IsApplied { param($hw) [bool](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).AutomaticManagedPagefile } `
    -Apply { param($hw) Set-WOPagefileSystemManaged | Out-Null }

# ---------------------------------------------------------------------------
# Análise
# ---------------------------------------------------------------------------
function Show-WOMemoryAnalysis {
    $hw = Get-WOHardwareInfo
    Write-WOHeader 'Análise de memória RAM'
    $m = Get-WOMemoryStatus
    Write-WOKeyValue 'Total' ("{0:N1} GB {1} @ {2} MT/s" -f ($m.TotalMB / 1KB), $hw.Memory.Type, $hw.Memory.ConfiguredSpeed)
    Write-WOKeyValue 'Disponível' ("{0:N1} GB ({1}%)" -f ($m.AvailableMB / 1KB), $m.AvailablePercent) -Color $(if ($m.AvailablePercent -lt 15) { 'Yellow' } else { 'Green' })
    Write-WOKeyValue 'Cache (standby, reutilizável)' ("{0:N1} GB" -f ($m.CacheMB / 1KB))
    Write-WOKeyValue 'Memória comprometida' ("{0} / {1} GB ({2}%)" -f $m.CommitUsedGB, $m.CommitLimitGB, $m.CommitPercent) -Color $(if ($m.CommitPercent -gt 85) { 'Yellow' } else { 'Gray' })
    Write-WOKeyValue 'Leituras de página/s (hard faults)' $m.HardFaultsPerSec
    Write-WOKeyValue 'Compressão de memória' $(if ($null -eq $m.MemoryCompression) { 'requer admin para ler' } elseif ($m.MemoryCompression) { 'ativada (padrão)' } else { 'DESATIVADA' })
    Write-WOKeyValue 'Paginação gerenciada pelo sistema' $m.PagefileAutomatic
    foreach ($p in $m.Pagefiles) { Write-WOKeyValue "  $($p.Name)" ("alocado {0} MB, em uso {1} MB, pico {2} MB" -f $p.AllocatedMB, $p.CurrentMB, $p.PeakMB) }
    $pa = Get-WOPagefileAssessment
    if ($pa.NeedsFix) { Write-WOStatus -Status WARNING -Message $pa.Reason -NoRecord } else { Write-Host "  $($pa.Reason)" -ForegroundColor DarkGray }

    Write-WOSection 'Avaliação de pressão de memória'
    $pressure = @()
    if ($m.AvailablePercent -lt 15) { $pressure += "Menos de 15% de RAM disponível em uso normal." }
    if ($m.CommitPercent -gt 85) { $pressure += "Memória comprometida acima de 85% do limite." }
    if ($m.HardFaultsPerSec -gt 200) { $pressure += "Leituras de página do disco elevadas ($($m.HardFaultsPerSec)/s) neste momento." }
    if ($pressure.Count -eq 0) { Write-WOStatus -Status SUCCESS -Message 'Sem sinais de pressão de memória neste momento.' -NoRecord }
    foreach ($p in $pressure) { Write-WOStatus -Status WARNING -Message $p -NoRecord }
    if ($hw.Memory.TotalGB -lt 15) { Add-WOManualNote -Area 'Memória' -Text "Com $($hw.Memory.TotalGB) GB de RAM, jogos AAA atuais tendem a paginar. 16 GB (2x8) é o mínimo recomendado; 32 GB (2x16) para AAA + Discord/navegador." }

    Write-WOSection 'Configuração dos módulos'
    foreach ($mod in $hw.Memory.Modules) { Write-Host ("  {0,-16} {1,5} GB  {2}  nominal {3}  configurado {4}  {5} {6}" -f $mod.Slot, $mod.CapacityGB, $mod.Type, $mod.RatedSpeed, $mod.ConfiguredSpeed, $mod.Manufacturer, $mod.PartNumber) -ForegroundColor Gray }
    if ($hw.Memory.ModuleCount -eq 1 -and -not $hw.Chassis.IsLaptop) {
        Write-WOStatus -Status WARNING -Message 'Apenas um módulo de RAM: provavelmente operando em canal único (single channel), o que reduz FPS mínimos em jogos CPU-bound.' -NoRecord
        Add-WOManualNote -Area 'Memória' -Text 'Instale módulos em pares (dual channel) nos slots indicados pelo manual da placa-mãe (geralmente A2/B2).'
    } elseif ($hw.Memory.ModuleCount -eq 1 -and $hw.Chassis.IsLaptop) {
        Write-WOStatus -Status WARNING -Message 'Notebook com um único módulo de RAM reportado: possivelmente em canal único. Em APUs (gráficos integrados) isso reduz bastante o desempenho da GPU.' -NoRecord
        Add-WOManualNote -Area 'Memória' -Text 'Consulte o manual do notebook: se houver um slot livre, um segundo módulo idêntico ativa dual channel (ganho expressivo em gráficos integrados). Se a memória for soldada, ignore.'
    }
    if ($hw.Memory.PossiblyJedecOnly) {
        Write-WOStatus -Status WARNING -Message "RAM a $($hw.Memory.ConfiguredSpeed) MT/s (velocidade padrão JEDEC): se seus módulos forem de velocidade maior, o perfil XMP/EXPO pode estar desativado." -NoRecord
        Add-WOManualNote -Area 'Memória' -Text 'Verifique na BIOS se o perfil XMP (Intel) ou EXPO/DOCP (AMD) está ativo, conforme a velocidade anunciada dos seus módulos. Isso é configuração de fábrica do kit, não overclock manual; teste a estabilidade após ativar.'
    }

    Write-WOSection 'Processos com maior uso de memória'
    Write-Host ('  {0,-34} {1,5} {2,12} {3,12}' -f 'Processo', 'Qtd', 'Working set', 'Privada') -ForegroundColor DarkGray
    foreach ($p in Get-WOTopMemoryProcesses -Top 15) { Write-Host ('  {0,-34} {1,5} {2,9} MB {3,9} MB' -f $p.Name, $p.Count, $p.WorkingMB, $p.PrivateMB) -ForegroundColor Gray }

    Write-Host ''
    Write-Host '  Observação: RAM "em uso" alta com bastante cache é normal. O Windows usa memória livre como cache' -ForegroundColor DarkGray
    Write-Host '  e a libera instantaneamente. Esta ferramenta não usa limpadores de RAM por isso.' -ForegroundColor DarkGray
    Write-Host '  Para reduzir consumo em repouso, use [11] Gerenciar programas de inicialização.' -ForegroundColor DarkGray
    Show-WOManualNotes
}
