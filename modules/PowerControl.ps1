#requires -Version 5.1
<#
.SYNOPSIS
    Power Limit Control: limites de energia de GPU e CPU pelos mecanismos suportados em cada plataforma.

.DESCRIPTION
    GPU NVIDIA : power limit via NVML, sempre dentro da faixa min/max do firmware (FULL SUPPORT).
    GPU AMD/Intel: Adrenalin / Intel Graphics Software (EXTERNAL TOOL REQUIRED).
    CPU        : o Windows controla boost e frequência máxima (FULL SUPPORT). Limites elétricos
                 PL1/PL2 (Intel) e PPT/TDC/EDC (AMD) são definidos na BIOS ou nas ferramentas oficiais.
    Notebooks  : o "Modo de energia" do Windows e o software do fabricante controlam os limites.
#>

function Show-WOPowerControlMenu {
    Write-WOHeader 'Power Limit Control'
    $gpus = @(Get-WOGpuTuningDevices)
    foreach ($d in $gpus) {
        if ($d.Backend -eq 'NVML') {
            $s = Get-WONvmlState -Device $d
            Write-WOKeyValue "GPU $($d.Name)" ("{0} W (padrão {1} W; faixa {2}-{3} W)" -f $s.PowerLimitW, $s.PowerDefaultW, $s.PowerMinW, $s.PowerMaxW)
        } else {
            Write-WOKeyValue "GPU $($d.Name)" $(if ($d.IsIntegrated) { 'gerenciado pelo processador/plataforma' } else { 'ajuste no software do fabricante (EXTERNAL TOOL REQUIRED)' }) -Color DarkGray
        }
    }
    $p = Get-WOCpuPowerState
    Write-WOKeyValue 'CPU: modo de boost (tomada)' $global:WOBoostModes[[int]$p.BoostModeAC]
    Write-WOKeyValue 'CPU: frequência máxima (tomada)' $(if ($p.MaxFrequencyAC) { "$($p.MaxFrequencyAC) MHz" } else { 'sem limite' })
    $i = Get-WOCpuTuningInfo
    Write-WOKeyValue 'CPU: PL1/PL2 ou PPT/TDC/EDC' $(if ($i.Vendor -eq 'Intel') { 'BIOS ou Intel XTU' } elseif ($i.AmdDesktop) { 'BIOS ou AMD Ryzen Master' } else { 'definidos pelo fabricante (notebook)' }) -Color DarkGray
    while ($true) {
        Write-Host ''
        Write-Host '  [1] Power limit da GPU NVIDIA   [2] Modo de boost da CPU   [3] Frequência máxima da CPU' -ForegroundColor Gray
        Write-Host '  [4] Instruções para PL1/PL2, PPT/TDC/EDC e modo de energia   [0] Voltar' -ForegroundColor Gray
        switch (Read-WOInput -Prompt 'Escolha:') {
            '1' {
                $dev = Select-WOGpuDevice -Backend 'NVML'
                if (-not $dev) { Write-WOStatus -Status SKIPPED -Message 'Nenhuma GPU NVIDIA com NVML.' -NoRecord; break }
                $s = Get-WONvmlState -Device $dev
                $v = Read-WOInput -Prompt "Power limit em W ($($s.PowerMinW)-$($s.PowerMaxW)) ou % do padrão (ex.: 80%):"
                $w = if ($v -match '^(\d+)%$') { [math]::Round([double]$s.PowerDefaultW * [int]$Matches[1] / 100, 0) } elseif ($v -match '^\d+([.,]\d+)?$') { [double]($v -replace ',', '.') } else { $null }
                if ($w) { Invoke-WOHardwareChange -Description "Power limit $w W em $($dev.Name)" -Experimental:($w -gt $s.PowerDefaultW) -Action { Set-WOGpuPowerLimit -Device $dev -Watts $w } }
            }
            '2' {
                foreach ($k in $global:WOBoostModes.Keys) { Write-Host ("   {0} = {1}" -f $k, $global:WOBoostModes[$k]) -ForegroundColor Gray }
                $v = Read-WOInput -Prompt 'Modo (tomada):'
                if ($v -match '^[0-6]$') { Invoke-WOHardwareChange -Description "Modo de boost da CPU = $($global:WOBoostModes[[int]$v])" -Action { Set-WOCpuBoostMode -Mode ([int]$v) } }
            }
            '3' {
                $v = Read-WOInput -Prompt 'Frequência máxima em MHz (0 = sem limite):'
                if ($v -match '^\d+$') { Invoke-WOHardwareChange -Description "Frequência máxima da CPU = $v MHz" -Action { Set-WOCpuMaxFrequency -MHz ([int]$v) } }
            }
            '4' {
                Add-WOCpuBiosNotes
                if ((Get-WOHardwareInfo).Chassis.IsLaptop) { Add-WOManualNote -Area 'Energia (notebook)' -Text 'Configurações > Sistema > Energia > Modo de energia: "Melhor eficiência energética" (ECO/SILENT) ou "Melhor desempenho" (GAMING), além do modo do software do fabricante.' }
                Show-WOManualNotes
            }
            default { return }
        }
        Wait-WOKey
    }
}
