#requires -Version 5.1
<#
.SYNOPSIS
    CPU Overclock Engine: detecção de capacidades, controle documentado de boost/frequência e
    instruções específicas de BIOS/ferramentas oficiais.

.DESCRIPTION
    Pesquisa de interfaces:
      Intel XTU         -> não possui API pública documentada para integração; o acesso a MSRs
                           (multiplicadores, PL1/PL2, undervolt) exige driver de kernel. Classificação:
                           EXTERNAL TOOL REQUIRED (XTU) ou BIOS REQUIRED.
      AMD Ryzen Master  -> o "Ryzen Master Monitoring SDK" oficial é apenas de MONITORAMENTO e depende
                           do Ryzen Master instalado; PBO/Curve Optimizer/PPT/TDC/EDC: Ryzen Master ou BIOS.
      Windows (PPM)     -> FULL SUPPORT: modo de boost do processador (PERFBOOSTMODE) e frequência
                           máxima (PROCFREQMAX), por plano de energia, documentados pela Microsoft.
    Esta ferramenta NUNCA acessa MSRs, nunca instala drivers (ex.: WinRing0) e nunca tenta contornar
    bloqueios (CPU bloqueada, "Undervolt Protection", CFG Lock, chipset sem OC).
#>

$global:WOCpuPower = @{
    Sub = '54533251-82be-4824-96c1-47b60b740d00'
    BoostMode = 'be337238-0d82-4146-a960-4f3749d470c7'
    MaxFreq = '75b0ae3f-bce0-45a7-8c89-c9611c25e100'
    MaxState = 'bc5038f7-23e0-4960-96da-33abaf5935ec'
}
$global:WOBoostModes = [ordered]@{ 0 = 'Desativado'; 1 = 'Ativado'; 2 = 'Agressivo'; 3 = 'Eficiente ativado'; 4 = 'Eficiente agressivo'; 5 = 'Agressivo no garantido'; 6 = 'Eficiente agressivo no garantido' }

function Get-WOCpuTuningInfo {
    $hw = Get-WOHardwareInfo
    $n = $hw.CPU.Name
    $plat = Get-WOPlatformInfo
    $mobileAmd = $n -match 'Ryzen.*\d{4}(U|H|HS|HX|C)\b|Ryzen AI'
    $isAmdDesktop = $hw.CPU.Vendor -eq 'AMD' -and -not $mobileAmd -and $n -match 'Ryzen|Threadripper'
    $amdSeries = if ($n -match 'Ryzen (?:\d|Threadripper)\s*(?:PRO\s*)?(\d)\d{3}') { [int]$Matches[1] } else { $null }
    $intelUnlocked = $hw.CPU.Vendor -eq 'Intel' -and $n -match '\b\d{3,5}K[FS]?\b|\d{4,5}XE?\b|Core\(TM\) Ultra \d \d{3}K'
    $intelHx = $hw.CPU.Vendor -eq 'Intel' -and $n -match '\d{4,5}HX\b'
    $intelRaptor = $hw.CPU.Vendor -eq 'Intel' -and $n -match 'i[3579]-1[34]\d{3}'
    $chipsetOc = $null
    if ($plat.Chipset) {
        if ($hw.CPU.Vendor -eq 'Intel') { $chipsetOc = $plat.Chipset -match '^[ZW]' }
        elseif ($hw.CPU.Vendor -eq 'AMD') { $chipsetOc = $plat.Chipset -match '^[XB]' }
    }
    $xtu = @("$env:ProgramFiles\Intel\Intel(R) Extreme Tuning Utility\Client\PerfTune.exe", "${env:ProgramFiles(x86)}\Intel\Intel(R) Extreme Tuning Utility\Client\PerfTune.exe") | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    $rm = @("$env:ProgramFiles\AMD\RyzenMaster\bin\AMD Ryzen Master.exe") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    return [pscustomobject]@{
        Name = $n; Vendor = $hw.CPU.Vendor; IsLaptop = $hw.Chassis.IsLaptop; Platform = $plat
        BaseMHz = $hw.CPU.MaxClockMHz; BaseMultiplier = if ($hw.CPU.MaxClockMHz) { [math]::Round($hw.CPU.MaxClockMHz / 100, 1) } else { $null }
        IntelUnlocked = [bool]$intelUnlocked; IntelHX = [bool]$intelHx; IntelRaptorLake = [bool]$intelRaptor
        AmdDesktop = [bool]$isAmdDesktop; AmdMobile = [bool]$mobileAmd; AmdSeries = $amdSeries
        PboCapable = [bool]($isAmdDesktop -and $amdSeries -ge 3 -and $chipsetOc -ne $false)
        CurveOptimizerCapable = [bool]($isAmdDesktop -and $amdSeries -ge 5 -and $chipsetOc -ne $false)
        ChipsetAllowsOc = $chipsetOc; XtuPath = $xtu; RyzenMasterPath = $rm
    }
}

function Get-WOCpuPowerState {
    $active = Get-WOActivePowerScheme
    if (-not $active) { return $null }
    $b = Get-WOPowerSettingValue -SchemeGuid $active -SubGuid $global:WOCpuPower.Sub -SettingGuid $global:WOCpuPower.BoostMode
    $f = Get-WOPowerSettingValue -SchemeGuid $active -SubGuid $global:WOCpuPower.Sub -SettingGuid $global:WOCpuPower.MaxFreq
    $m = Get-WOPowerSettingValue -SchemeGuid $active -SubGuid $global:WOCpuPower.Sub -SettingGuid $global:WOCpuPower.MaxState
    return [pscustomobject]@{
        Scheme = $active
        BoostModeAC = if ($b) { [int]$b.AC } else { $null }; BoostModeDC = if ($b) { [int]$b.DC } else { $null }
        MaxFrequencyAC = if ($f) { [int]$f.AC } else { $null }; MaxFrequencyDC = if ($f) { [int]$f.DC } else { $null }
        MaxStateAC = if ($m) { [int]$m.AC } else { $null }
    }
}

function Get-WOCpuCapabilities {
    param($Hardware = (Get-WOHardwareInfo))
    $i = Get-WOCpuTuningInfo
    $p = Get-WOCpuPowerState
    $c = 'CPU'; $d = $i.Name; $caps = @()
    $caps += New-WOCapability $c $d 'Frequência efetiva (por núcleo)' -Support 'READ ONLY' -Interface 'Contadores Processor Information'
    $caps += New-WOCapability $c $d 'Detecção de thermal/power throttling' -Support 'READ ONLY' -Interface '% Performance Limit / Limit Flags'
    $caps += New-WOCapability $c $d 'Gerenciamento de Turbo/Precision Boost' -Support $(if ($p -and $null -ne $p.BoostModeAC) { 'FULL SUPPORT' } else { 'UNSUPPORTED' }) -Interface 'Plano de energia: PERFBOOSTMODE (Microsoft PPM)'
    $caps += New-WOCapability $c $d 'Limite de frequência máxima' -Support $(if ($p -and $null -ne $p.MaxFrequencyAC) { 'FULL SUPPORT' } else { 'UNSUPPORTED' }) -Interface 'Plano de energia: PROCFREQMAX (Microsoft PPM)'
    if ($i.Vendor -eq 'Intel') {
        $mult = if ($i.IntelUnlocked -and $i.ChipsetAllowsOc -ne $false -and -not $i.IsLaptop) { 'BIOS REQUIRED' } elseif ($i.IntelHX) { 'EXTERNAL TOOL REQUIRED' } else { 'UNSUPPORTED' }
        $why = if ($mult -eq 'UNSUPPORTED') { 'CPU bloqueada (sem sufixo K/KF/KS/X) ou plataforma sem OC: não contornamos o bloqueio.' } elseif ($i.ChipsetAllowsOc -eq $false) { "Chipset $($i.Platform.Chipset) não permite OC de CPU." } else { 'BIOS (CPU Core Ratio) ou Intel XTU.' }
        $caps += New-WOCapability $c $d 'Multiplicadores / frequência por núcleo' -Support $mult -Interface $(if ($i.XtuPath) { 'BIOS ou Intel XTU (instalado)' } else { 'BIOS ou Intel XTU' }) -Detail $why
        $caps += New-WOCapability $c $d 'Limites PL1/PL2' -Support $(if ($i.IsLaptop) { 'EXTERNAL TOOL REQUIRED' } else { 'BIOS REQUIRED' }) -Interface $(if ($i.IsLaptop) { 'Software do fabricante do notebook' } else { 'BIOS (Long/Short Duration Power Limit) ou XTU' })
        $caps += New-WOCapability $c $d 'Undervolt' -Support $(if ($i.IsLaptop) { 'EXTERNAL TOOL REQUIRED' } else { 'BIOS REQUIRED' }) -Interface 'BIOS (offset de tensão) ou XTU' -Detail 'Bloqueado em muitas plataformas (Undervolt Protection/CFG Lock); o bloqueio é respeitado.'
        foreach ($f in 'PBO / Curve Optimizer', 'PPT / TDC / EDC') { $caps += New-WOCapability $c $d $f -Support 'UNSUPPORTED' -Interface 'Exclusivo de AMD Ryzen' }
    } elseif ($i.Vendor -eq 'AMD') {
        $pbo = if ($i.PboCapable) { 'BIOS REQUIRED' } else { 'UNSUPPORTED' }
        $why = if ($i.AmdMobile) { 'Ryzen para notebook: PBO/Curve Optimizer não disponíveis (limites definidos pelo fabricante).' } elseif ($i.ChipsetAllowsOc -eq $false) { "Chipset $($i.Platform.Chipset) (série A) não permite OC de CPU." } else { '' }
        $iface = if ($i.RyzenMasterPath) { 'BIOS ou AMD Ryzen Master (instalado)' } else { 'BIOS ou AMD Ryzen Master' }
        $caps += New-WOCapability $c $d 'Precision Boost Overdrive (PBO)' -Support $pbo -Interface $iface -Detail $why
        $caps += New-WOCapability $c $d 'Curve Optimizer (undervolt por núcleo)' -Support $(if ($i.CurveOptimizerCapable) { 'BIOS REQUIRED' } else { 'UNSUPPORTED' }) -Interface $iface -Detail $(if (-not $i.CurveOptimizerCapable -and -not $i.AmdMobile) { 'Requer Ryzen 5000 (desktop) ou mais novo.' } else { $why })
        $caps += New-WOCapability $c $d 'PPT / TDC / EDC' -Support $pbo -Interface $iface -Detail $why
        $caps += New-WOCapability $c $d 'Multiplicador manual' -Support $(if ($i.AmdDesktop -and $i.ChipsetAllowsOc -ne $false) { 'BIOS REQUIRED' } else { 'UNSUPPORTED' }) -Interface $iface -Detail $(if ($why) { $why } else { 'OC manual desativa o boost oportunista; PBO costuma ser melhor para jogos.' })
        foreach ($f in 'Limites PL1/PL2') { $caps += New-WOCapability $c $d $f -Support 'UNSUPPORTED' -Interface 'Exclusivo de Intel' }
    }
    return $caps
}

function Get-WOCpuCoreFrequencies {
    $pi = @(Get-WOCim -ClassName Win32_PerfFormattedData_Counters_ProcessorInformation | Where-Object { $_.Name -match '^\d+,\d+$' })
    return @($pi | ForEach-Object {
            [pscustomobject]@{ Core = $_.Name; EffectiveMHz = [math]::Round([double]$_.ProcessorFrequency * [double]$_.PercentProcessorPerformance / 100, 0); UsagePct = [double]$_.PercentProcessorTime; LimitPct = [double]$_.PercentPerformanceLimit }
        } | Sort-Object { [int]($_.Core -split ',')[1] })
}

function Set-WOCpuBoostMode {
    param([Parameter(Mandatory)] [ValidateRange(0, 6)] [int] $Mode)
    $active = Get-WOActivePowerScheme
    return (Set-WOPowerSettingAC -SchemeGuid $active -SubGuid $global:WOCpuPower.Sub -SettingGuid $global:WOCpuPower.BoostMode -Value $Mode -Label "Modo de boost da CPU = $($global:WOBoostModes[$Mode])")
}

function Set-WOCpuMaxFrequency {
    <# Limita a frequência máxima (MHz) em tomada. 0 = sem limite (padrão do Windows). #>
    param([Parameter(Mandatory)] [ValidateRange(0, 10000)] [int] $MHz)
    if ($MHz -gt 0 -and $MHz -lt 800) { throw 'Valor muito baixo (mínimo 800 MHz).' }
    $active = Get-WOActivePowerScheme
    return (Set-WOPowerSettingAC -SchemeGuid $active -SubGuid $global:WOCpuPower.Sub -SettingGuid $global:WOCpuPower.MaxFreq -Value $MHz -Label "Frequência máxima da CPU = $(if ($MHz) { "$MHz MHz" } else { 'sem limite' })")
}

function Add-WOCpuBiosNotes {
    $i = Get-WOCpuTuningInfo
    if ($i.IntelRaptorLake) {
        Add-WOManualNote -Area 'CPU Intel 13ª/14ª geração' -Text 'Atualize a BIOS para uma versão com microcódigo 0x12B ou mais recente e use o perfil "Intel Default Settings" (correção oficial da Intel para instabilidade por Vmin Shift). Evite perfis de energia ilimitados da placa.'
    }
    if ($i.Vendor -eq 'Intel' -and $i.IntelUnlocked -and -not $i.IsLaptop) {
        Add-WOManualNote -Area 'BIOS - CPU Intel' -Text 'OC: menu Ai Tweaker/OC Tweaker > CPU Core Ratio (Sync All Cores ou Per Core). Aumente 1x por vez e teste (Stress Test [26] + jogos). Não altere tensões manualmente sem conhecimento; mantenha os limites de corrente (IccMax) padrão.'
        Add-WOManualNote -Area 'BIOS - CPU Intel' -Text 'Limites de energia: Long Duration Power Limit (PL1) e Short Duration Power Limit (PL2). Para menos calor/ruído, reduza PL2/PL1; para desempenho sustentado, use os valores "Intel Default" do seu modelo.'
    }
    if ($i.Vendor -eq 'Intel' -and $i.IsLaptop) { Add-WOManualNote -Area 'CPU Intel (notebook)' -Text 'PL1/PL2 e modos térmicos são definidos pelo fabricante: use o modo "Desempenho/Turbo" do software do notebook na tomada.' }
    if ($i.AmdDesktop -and $i.PboCapable) {
        Add-WOManualNote -Area 'BIOS - CPU AMD' -Text 'PBO: AMD Overclocking (ou Advanced > AMD CBS > XFR) > Precision Boost Overdrive = Advanced. PBO Limits = Motherboard (ou Manual: PPT/TDC/EDC). Max CPU Boost Clock Override: +0 a +200 MHz.'
        if ($i.CurveOptimizerCapable) { Add-WOManualNote -Area 'BIOS - CPU AMD' -Text 'Curve Optimizer: All Cores, sinal Negative, magnitude 10 para começar. Teste com cargas leves e de núcleo único (ex.: OCCT/CoreCycler por núcleo), pois a instabilidade de CO aparece em baixa carga. Ajuste por núcleo depois.' }
        Add-WOManualNote -Area 'BIOS - CPU AMD' -Text 'Ryzen Master pode aplicar PBO/CO pelo Windows, mas exige reinício e desativa a "Memory Context Restore"/proteções em alguns modos; a BIOS é o método mais estável.'
    }
    if ($i.AmdMobile) { Add-WOManualNote -Area 'CPU AMD (notebook)' -Text 'Ryzen de notebook não oferece PBO/Curve Optimizer. Para menos temperatura/ruído use os perfis ECO/SILENT [25] (boost eficiente e limite de frequência pelo Windows).' }
}

function Show-WOCpuOverclockMenu {
    Write-WOHeader 'CPU Overclock'
    $i = Get-WOCpuTuningInfo
    Write-WOKeyValue 'Processador' $i.Name
    Write-WOKeyValue 'Clock base / multiplicador' ("{0} MHz / {1}x" -f $i.BaseMHz, $i.BaseMultiplier)
    Write-WOKeyValue 'Placa / chipset / BIOS' ("{0} {1} / {2} / {3}" -f $i.Platform.BoardManufacturer, $i.Platform.BoardProduct, $(if ($i.Platform.Chipset) { $i.Platform.Chipset } else { '?' }), $i.Platform.BiosVersion)
    Write-WOKeyValue 'XTU / Ryzen Master' ("{0} / {1}" -f $(if ($i.XtuPath) { 'instalado' } else { 'não' }), $(if ($i.RyzenMasterPath) { 'instalado' } else { 'não' }))
    Show-WOCapabilityTable -Capabilities @(Get-WOCpuCapabilities)
    while ($true) {
        $p = Get-WOCpuPowerState
        Write-WOSection 'Estado atual (plano de energia ativo)'
        Write-WOKeyValue 'Modo de boost (tomada / bateria)' ("{0} / {1}" -f $global:WOBoostModes[[int]$p.BoostModeAC], $global:WOBoostModes[[int]$p.BoostModeDC])
        Write-WOKeyValue 'Frequência máxima (tomada)' $(if ($p.MaxFrequencyAC) { "$($p.MaxFrequencyAC) MHz" } else { 'sem limite' })
        Write-Host ''
        Write-Host '  [1] Modo de boost (Turbo/Precision Boost)   [2] Limitar frequência máxima   [3] Frequências por núcleo agora' -ForegroundColor Gray
        Write-Host '  [4] Instruções de BIOS/XTU/Ryzen Master para este processador   [0] Voltar' -ForegroundColor Gray
        switch (Read-WOInput -Prompt 'Escolha:') {
            '1' {
                foreach ($k in $global:WOBoostModes.Keys) { Write-Host ("   {0} = {1}" -f $k, $global:WOBoostModes[$k]) -ForegroundColor Gray }
                $v = Read-WOInput -Prompt 'Modo (tomada):'
                if ($v -match '^[0-6]$') { Invoke-WOHardwareChange -Description "Modo de boost da CPU = $($global:WOBoostModes[[int]$v])" -Action { Set-WOCpuBoostMode -Mode ([int]$v) } }
            }
            '2' {
                $v = Read-WOInput -Prompt 'Frequência máxima em MHz (0 = sem limite):'
                if ($v -match '^\d+$') { Invoke-WOHardwareChange -Description "Frequência máxima da CPU = $v MHz" -Action { Set-WOCpuMaxFrequency -MHz ([int]$v) } }
            }
            '3' {
                Write-Host '  Amostrando...' -ForegroundColor DarkGray
                foreach ($c in Get-WOCpuCoreFrequencies) { Write-Host ('  {0,-6} {1,6} MHz  uso {2,5:N1}%  limite {3,4}%' -f $c.Core, $c.EffectiveMHz, $c.UsagePct, $c.LimitPct) -ForegroundColor Gray }
            }
            '4' { Add-WOCpuBiosNotes; Show-WOManualNotes }
            default { return }
        }
        Wait-WOKey
    }
}
