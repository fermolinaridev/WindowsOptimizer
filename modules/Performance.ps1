#requires -Version 5.1
<#
.SYNOPSIS
    CPU, energia e configurações do Windows relevantes para jogos.

.DESCRIPTION
    Estratégia de plano de energia (decidida pelo hardware detectado):
      - Desktop sem Modern Standby e sem Ryzen X3D de dois CCDs:
            cria "Windows Optimizer - Desempenho" duplicando o plano Alto desempenho
            (o plano original continua intacto) e o ativa. Reversível.
      - Notebook / Modern Standby: mantém o plano Equilibrado (único suportado em S0) e
            altera apenas valores EM TOMADA (AC); a bateria não é afetada.
      - Ryzen X3D com dois CCDs: mantém Equilibrado + Game Mode, exigidos pelo driver
            AMD 3D V-Cache Performance Optimizer para estacionar o CCD correto.
    Ajustes rejeitados por serem placebo/obsoletos/arriscados estão documentados no README
    (HPET/bcdedit, Win32PrioritySeparation, SystemResponsiveness, desativar mitigações, etc.).
#>

$global:WOPowerGuid = @{
    Balanced        = '381b4222-f694-41f0-9685-ff5bb260df2e'
    HighPerformance = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
    SubPciExpress   = '501a4d13-42af-4429-9fd1-a8218c268e20'
    Aspm            = 'ee12f906-d277-404b-b6da-e5fa1a576df5'
    SubUsb          = '2a737441-1930-4402-8d77-b2bebba308a3'
    UsbSuspend      = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
    SubDisk         = '0012ee47-9041-4b5d-9b77-535fba8b1442'
    DiskIdle        = '6738e2c4-e8a5-4a42-b16a-e040e769756e'
    SubProcessor    = '54533251-82be-4824-96c1-47b60b740d00'
    CoreParkingMin  = '0cc5b647-c1df-4637-891a-dec35c318583'
    ProcMinState    = '893dee8e-2bef-41e0-89c6-b55d0929964c'
    ProcMaxState    = 'bc5038f7-23e0-4960-96da-33abaf5935ec'
    BoostMode       = 'be337238-0d82-4146-a960-4f3749d470c7'
}
$global:WOPlanName = 'Windows Optimizer - Desempenho'

function Get-WOActiveSchemeSetting {
    param([string] $Sub, [string] $Setting)
    $active = Get-WOActivePowerScheme
    if (-not $active) { return $null }
    return Get-WOPowerSettingValue -SchemeGuid $active -SubGuid $Sub -SettingGuid $Setting
}

function Test-WODesktopPlanEligible {
    <# Retorna $null se o desktop pode usar o plano baseado em Alto desempenho, ou o motivo. #>
    param($hw)
    if ($hw.Chassis.IsVirtualMachine) { return 'Máquina virtual: plano de energia do host é que importa.' }
    if ($hw.Chassis.ModernStandby) { return 'Modern Standby (S0): a Microsoft suporta apenas o plano Equilibrado; use o modo de energia "Melhor desempenho".' }
    if ($hw.Chassis.IsLaptop) { return 'Notebook: mantenha Equilibrado e use o modo de energia "Melhor desempenho" na tomada (evita calor e consumo na bateria).' }
    if ($hw.CPU.IsDualCcdX3D) { return 'Ryzen X3D com dois CCDs: o driver AMD depende do plano Equilibrado + Game Mode para priorizar o CCD com 3D V-Cache.' }
    return $null
}

# ---------------------------------------------------------------------------
# Catálogo
# ---------------------------------------------------------------------------
Register-WOOptimization -Id 'power.plan' -Module 'Performance' `
    -Title 'Plano de energia de desempenho (desktop)' `
    -Description "Cria '$($global:WOPlanName)' a partir do Alto desempenho e o ativa. O plano original permanece intacto." `
    -Justification 'Em desktops, o Alto desempenho mantém frequência mínima elevada e reduz a latência de transição de estados do processador, o que ajuda frametimes em cargas de jogo variáveis. Não é aplicado em notebooks, Modern Standby ou Ryzen X3D de dois CCDs.' `
    -Evidence 'Recomendada' -Reference 'https://learn.microsoft.com/windows-hardware/customize/power-settings/configure-power-settings' `
    -Requirement { param($hw) Test-WODesktopPlanEligible $hw } `
    -IsApplied {
        param($hw)
        $active = Get-WOActivePowerScheme
        if ($active -eq $global:WOPowerGuid.HighPerformance) { return $true }
        $plan = Get-WOPowerSchemes | Where-Object { $_.Guid -eq $active } | Select-Object -First 1
        return ($plan -and $plan.Name -eq $global:WOPlanName)
    } `
    -Apply {
        param($hw)
        $guid = New-WOPowerScheme -BaseGuid $global:WOPowerGuid.HighPerformance -Name $global:WOPlanName
        Set-WOActivePowerScheme -Guid $guid | Out-Null
    }

Register-WOOptimization -Id 'power.pcie-aspm-ac' -Module 'Performance' `
    -Title 'PCI Express: gerenciamento de energia do link desligado (na tomada)' `
    -Description 'Define "Gerenciamento de Energia do Estado do Link" = Desativado apenas em AC no plano ativo.' `
    -Justification 'ASPM coloca o link PCIe da GPU/NVMe em estados L0s/L1; a saída desses estados adiciona latência a transferências esporádicas. Na tomada, o custo energético é pequeno. Bateria não é alterada.' `
    -Evidence 'Recomendada' -Reference 'https://learn.microsoft.com/windows-hardware/customize/power-settings/pci-express-settings-link-state-power-management' `
    -Requirement { param($hw) if ($hw.Chassis.IsVirtualMachine) { 'Máquina virtual.' } } `
    -IsApplied { param($hw) $v = Get-WOActiveSchemeSetting $global:WOPowerGuid.SubPciExpress $global:WOPowerGuid.Aspm; return ($v -and $v.AC -eq 0) } `
    -Apply { param($hw) Set-WOPowerSettingAC -SchemeGuid (Get-WOActivePowerScheme) -SubGuid $global:WOPowerGuid.SubPciExpress -SettingGuid $global:WOPowerGuid.Aspm -Value 0 -Label 'PCIe ASPM' | Out-Null } `
    -DependsOn @()

Register-WOOptimization -Id 'power.usb-suspend-ac' -Module 'Performance' `
    -Title 'USB: suspensão seletiva desativada (na tomada)' `
    -Description 'Define "Configuração de suspensão seletiva USB" = Desabilitado apenas em AC no plano ativo.' `
    -Justification 'Evita que mouses, teclados, headsets e interfaces de áudio USB entrem em suspensão, o que pode causar atraso no primeiro evento após ociosidade ou desconexões momentâneas.' `
    -Evidence 'Recomendada' -Reference 'https://learn.microsoft.com/windows-hardware/drivers/usbcon/usb-selective-suspend' `
    -Requirement { param($hw) if ($hw.Chassis.IsVirtualMachine) { 'Máquina virtual.' } } `
    -IsApplied { param($hw) $v = Get-WOActiveSchemeSetting $global:WOPowerGuid.SubUsb $global:WOPowerGuid.UsbSuspend; return ($v -and $v.AC -eq 0) } `
    -Apply { param($hw) Set-WOPowerSettingAC -SchemeGuid (Get-WOActivePowerScheme) -SubGuid $global:WOPowerGuid.SubUsb -SettingGuid $global:WOPowerGuid.UsbSuspend -Value 0 -Label 'USB selective suspend' | Out-Null }

Register-WOOptimization -Id 'power.disk-idle-ac' -Module 'Performance' `
    -Title 'Discos rígidos (HDD) não desligam na tomada' `
    -Description 'Define "Desligar disco rígido após" = Nunca apenas em AC.' `
    -Justification 'Um HDD que desliga leva segundos para voltar a girar; se jogos ou assets estiverem no HDD, isso causa travamentos longos durante carregamentos. Só aplicado quando há HDD.' `
    -Evidence 'Comprovada' `
    -Requirement { param($hw) if (-not $hw.HasHDD) { 'Nenhum HDD detectado (SSDs não são afetados por este ajuste).' } } `
    -IsApplied { param($hw) $v = Get-WOActiveSchemeSetting $global:WOPowerGuid.SubDisk $global:WOPowerGuid.DiskIdle; return ($v -and $v.AC -eq 0) } `
    -Apply { param($hw) Set-WOPowerSettingAC -SchemeGuid (Get-WOActivePowerScheme) -SubGuid $global:WOPowerGuid.SubDisk -SettingGuid $global:WOPowerGuid.DiskIdle -Value 0 -Label 'Desligar HDD após' | Out-Null }

Register-WOOptimization -Id 'power.core-parking-ac' -Module 'Performance' `
    -Title 'Estacionamento de núcleos mínimo = 100% (na tomada)' `
    -Description 'Mantém todos os núcleos desestacionados em AC (CPMINCORES = 100) no plano ativo.' `
    -Justification 'Em CPUs homogêneas (não híbridas, não X3D) pode reduzir a latência de despertar núcleos em picos de carga. O ganho varia por jogo e CPU; meça com PresentMon/CapFrameX antes e depois. NUNCA aplicado em CPUs híbridas Intel ou Ryzen X3D, cujo agendamento depende do estacionamento.' `
    -Evidence 'Experimental' -Risk 'Medio' `
    -Requirement {
        param($hw)
        if ($hw.CPU.IsHybrid) { return 'CPU híbrida (P/E-cores): o Thread Director/agendador depende do estacionamento.' }
        if ($hw.CPU.IsX3D) { return 'Ryzen X3D: o driver AMD usa o estacionamento para priorizar o CCD com V-Cache.' }
        if ($hw.Chassis.IsLaptop) { return 'Notebook: aumenta consumo e temperatura.' }
        if ($hw.Chassis.IsVirtualMachine) { return 'Máquina virtual.' }
        return $null
    } `
    -IsApplied { param($hw) $v = Get-WOActiveSchemeSetting $global:WOPowerGuid.SubProcessor $global:WOPowerGuid.CoreParkingMin; return ($v -and $v.AC -eq 100) } `
    -Apply { param($hw) Set-WOPowerSettingAC -SchemeGuid (Get-WOActivePowerScheme) -SubGuid $global:WOPowerGuid.SubProcessor -SettingGuid $global:WOPowerGuid.CoreParkingMin -Value 100 -Label 'Core parking mínimo' | Out-Null }

Register-WOOptimization -Id 'perf.gamemode' -Module 'Performance' `
    -Title 'Modo de Jogo do Windows ativado' `
    -Description 'Garante HKCU\Software\Microsoft\GameBar\AutoGameModeEnabled = 1 (só altera se estiver desativado).' `
    -Justification 'O Modo de Jogo impede que o Windows Update instale drivers e exiba notificações de reinício durante o jogo e prioriza o processo do jogo. Em Ryzen X3D de dois CCDs é exigido pelo driver da AMD.' `
    -Evidence 'Comprovada' -Reference 'https://support.xbox.com/help/games-apps/game-setup-and-play/use-game-mode-gaming-on-pc' `
    -IsApplied { param($hw) $v = Get-WORegistryValue -Path 'HKCU:\Software\Microsoft\GameBar' -Name 'AutoGameModeEnabled'; return ($null -eq $v -or $v -eq 1) } `
    -Apply { param($hw) Set-WORegistryValue -Path 'HKCU:\Software\Microsoft\GameBar' -Name 'AutoGameModeEnabled' -Value 1 -Type DWord | Out-Null }

Register-WOOptimization -Id 'perf.background-apps' -Module 'Performance' `
    -Title 'Aplicativos da Store em segundo plano desativados' `
    -Description 'Define a opção global do usuário que impede apps da Microsoft Store (UWP) de rodar em segundo plano.' `
    -Justification 'Reduz despertares e tráfego de apps da Store (Notícias, Clima, Fotos etc.) durante o jogo. Efeito colateral: apps como Email/Calendário/Phone Link deixam de atualizar em segundo plano. Programas Win32 (Steam, Discord) não são afetados.' `
    -Evidence 'Recomendada' -RequiresConfirmation $true `
    -IsApplied { param($hw) (Get-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' -Name 'GlobalUserDisabled') -eq 1 } `
    -Apply {
        param($hw)
        Set-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' -Name 'GlobalUserDisabled' -Value 1 -Type DWord | Out-Null
        Set-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' -Name 'BackgroundAppGlobalToggle' -Value 0 -Type DWord | Out-Null
    }

Register-WOOptimization -Id 'perf.visual-effects' -Module 'Performance' `
    -Title 'Efeitos visuais não essenciais desativados' `
    -Description 'Desativa animações de janelas/barra de tarefas, Aero Peek e transparência. Mantém suavização de fontes e miniaturas.' `
    -Justification 'Reduz trabalho do DWM, perceptível principalmente em GPUs integradas ou ao alternar entre jogo e área de trabalho. Em GPUs dedicadas o ganho em jogo tende a ser nulo; é uma preferência de responsividade.' `
    -Evidence 'Recomendada' `
    -IsApplied {
        param($hw)
        ((Get-WORegistryValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations') -eq 0) -and
        ((Get-WORegistryValue 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate') -eq '0') -and
        ((Get-WORegistryValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency') -eq 0)
    } `
    -Apply {
        param($hw)
        Set-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' -Name 'VisualFXSetting' -Value 3 -Type DWord | Out-Null
        Set-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -Name 'TaskbarAnimations' -Value 0 -Type DWord | Out-Null
        Set-WORegistryValue -Path 'HKCU:\Control Panel\Desktop\WindowMetrics' -Name 'MinAnimate' -Value '0' -Type String | Out-Null
        Set-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\DWM' -Name 'EnableAeroPeek' -Value 0 -Type DWord | Out-Null
        Set-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'EnableTransparency' -Value 0 -Type DWord | Out-Null
        Add-WOManualNote -Area 'Efeitos visuais' -Text 'Faça logoff/login para que as animações desativadas tenham efeito completo.'
    }

# ---------------------------------------------------------------------------
# Análise (somente leitura)
# ---------------------------------------------------------------------------
function Measure-WOCpuUsage {
    <# Média de uso total da CPU em N amostras de 1 s (classe CIM independente de idioma). #>
    param([int] $Samples = 5)
    $values = @()
    for ($i = 0; $i -lt $Samples; $i++) {
        $p = Get-WOCim -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'"
        if ($p) { $values += [double]$p.PercentProcessorTime }
        Start-Sleep -Seconds 1
    }
    return Get-WOStatistics -Values $values
}

function Get-WOTopCpuProcesses {
    <# Processos que mais consumiram CPU em uma janela de medição (delta de TotalProcessorTime). #>
    param([int] $WindowSeconds = 3, [int] $Top = 10)
    $first = @{}
    foreach ($p in Get-Process -ErrorAction SilentlyContinue) { try { $first[$p.Id] = $p.TotalProcessorTime.TotalMilliseconds } catch { } }
    Start-Sleep -Seconds $WindowSeconds
    $cores = [Environment]::ProcessorCount
    $rows = foreach ($p in Get-Process -ErrorAction SilentlyContinue) {
        if (-not $first.ContainsKey($p.Id)) { continue }
        try {
            $delta = $p.TotalProcessorTime.TotalMilliseconds - $first[$p.Id]
            [pscustomobject]@{ Name = $p.ProcessName; Id = $p.Id; CpuPercent = [math]::Round($delta / ($WindowSeconds * 1000 * $cores) * 100, 2); WorkingSetMB = [math]::Round($p.WorkingSet64 / 1MB, 0) }
        } catch { }
    }
    return @($rows | Where-Object { $_.Name -ne 'Idle' } | Sort-Object CpuPercent -Descending | Select-Object -First $Top)
}

function Get-WOKnownBackgroundSoftware {
    <# Detecta processos conhecidos por causar stutter/overhead (lista em config/settings.json). Somente relata. #>
    $known = Get-WOSetting -Name 'KnownBackgroundSoftware' -Default @()
    $running = @(Get-Process -ErrorAction SilentlyContinue | Select-Object -ExpandProperty ProcessName -Unique)
    $found = @()
    foreach ($k in @($known)) {
        $match = @($running | Where-Object { $_ -like $k.Process })
        if ($match.Count -gt 0) { $found += [pscustomobject]@{ Process = ($match -join ', '); Category = $k.Category; Note = $k.Note } }
    }
    return $found
}

function Show-WOPerformanceAnalysis {
    $hw = Get-WOHardwareInfo
    Write-WOHeader 'Análise de CPU e energia'
    $active = Get-WOActivePowerScheme
    $plan = Get-WOPowerSchemes | Where-Object { $_.Guid -eq $active } | Select-Object -First 1
    Write-WOKeyValue 'Plano ativo' ("{0} ({1})" -f $plan.Name, $active)
    $planReason = Test-WODesktopPlanEligible $hw
    if ($planReason) { Write-WOKeyValue 'Estratégia recomendada' $planReason -Color Cyan }
    else { Write-WOKeyValue 'Estratégia recomendada' "Desktop: plano '$($global:WOPlanName)' (base Alto desempenho)" -Color Cyan }

    $settings = @(
        @{ L = 'Estado mínimo do processador'; S = $global:WOPowerGuid.SubProcessor; G = $global:WOPowerGuid.ProcMinState; U = '%' },
        @{ L = 'Estado máximo do processador'; S = $global:WOPowerGuid.SubProcessor; G = $global:WOPowerGuid.ProcMaxState; U = '%' },
        @{ L = 'Modo de boost do processador'; S = $global:WOPowerGuid.SubProcessor; G = $global:WOPowerGuid.BoostMode; U = '' },
        @{ L = 'Core parking mínimo'; S = $global:WOPowerGuid.SubProcessor; G = $global:WOPowerGuid.CoreParkingMin; U = '%' },
        @{ L = 'PCIe ASPM (0 = desligado)'; S = $global:WOPowerGuid.SubPciExpress; G = $global:WOPowerGuid.Aspm; U = '' },
        @{ L = 'USB suspensão seletiva (0 = off)'; S = $global:WOPowerGuid.SubUsb; G = $global:WOPowerGuid.UsbSuspend; U = '' },
        @{ L = 'Desligar disco após'; S = $global:WOPowerGuid.SubDisk; G = $global:WOPowerGuid.DiskIdle; U = ' s' }
    )
    foreach ($s in $settings) {
        $v = if ($active) { Get-WOPowerSettingValue -SchemeGuid $active -SubGuid $s.S -SettingGuid $s.G } else { $null }
        if ($v) { Write-WOKeyValue $s.L ("AC: {0}{2}  |  bateria: {1}{2}" -f $v.AC, $v.DC, $s.U) } else { Write-WOKeyValue $s.L 'indisponível' -Color DarkGray }
    }

    $gm = Get-WORegistryValue -Path 'HKCU:\Software\Microsoft\GameBar' -Name 'AutoGameModeEnabled'
    Write-WOKeyValue 'Modo de Jogo' $(if ($gm -eq 0) { 'DESATIVADO' } else { 'ativado' }) -Color $(if ($gm -eq 0) { 'Yellow' } else { 'Green' })
    $bg = Get-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' -Name 'GlobalUserDisabled'
    Write-WOKeyValue 'Apps da Store em segundo plano' $(if ($bg -eq 1) { 'bloqueados' } else { 'permitidos' })

    Write-WOSection 'Uso de CPU em repouso (5 amostras)'
    $cpu = Measure-WOCpuUsage -Samples 5
    if ($cpu) {
        Write-WOKeyValue 'Média / máx' ("{0:N1}% / {1:N1}%" -f $cpu.Mean, $cpu.Max) -Color $(if ($cpu.Mean -gt 10) { 'Yellow' } else { 'Green' })
        if ($cpu.Mean -gt 10) { Write-WOStatus -Status WARNING -Message 'Uso de CPU em repouso acima de 10%: verifique os processos abaixo.' -NoRecord }
    }
    Write-WOSection 'Processos com maior uso de CPU (janela de 3 s)'
    foreach ($p in Get-WOTopCpuProcesses -WindowSeconds 3 -Top 8) {
        Write-Host ('  {0,-34} {1,6:N2}%  {2,6} MB' -f $p.Name, $p.CpuPercent, $p.WorkingSetMB) -ForegroundColor Gray
    }

    Write-WOSection 'Fontes conhecidas de stutter/overhead em execução'
    $found = @(Get-WOKnownBackgroundSoftware)
    if ($found.Count -eq 0) { Write-WOStatus -Status SUCCESS -Message 'Nenhuma detectada.' -NoRecord }
    foreach ($f in $found) {
        Write-Host ("  [{0}] {1}" -f $f.Category, $f.Process) -ForegroundColor Yellow
        Write-Host ("        {0}" -f $f.Note) -ForegroundColor DarkGray
    }

    Write-WOSection 'Jogos CPU-bound x GPU-bound'
    Write-Host '  Para saber qual é o gargalo, capture o jogo com PresentMon 2.x (colunas FrameTime e GPUBusy)' -ForegroundColor Gray
    Write-Host '  e importe em [13] Comparar resultados: a ferramenta classifica a captura com base em dados medidos.' -ForegroundColor Gray
    Write-Host '  - CPU-bound: priorize plano de energia, Modo de Jogo, RAM em XMP/EXPO, menos processos em segundo plano.' -ForegroundColor DarkGray
    Write-Host '  - GPU-bound: priorize HAGS/drivers, upscaling (DLSS/FSR/XeSS), limites de energia/temperatura da GPU.' -ForegroundColor DarkGray

    if ($hw.Chassis.IsLaptop) {
        Add-WOManualNote -Area 'Energia' -Text 'Notebook: na tomada, use Configurações > Sistema > Energia > Modo de energia = "Melhor desempenho" e o perfil de desempenho do software do fabricante (ex.: Armoury Crate, Vantage, Omen Hub).'
    }
    if ($hw.CPU.IsDualCcdX3D) {
        Add-WOManualNote -Area 'Energia' -Text 'Ryzen X3D (dois CCDs): mantenha o driver de chipset AMD atualizado, o plano Equilibrado, o Modo de Jogo ativo e a Xbox Game Bar atualizada.'
    }
    Show-WOManualNotes
}
