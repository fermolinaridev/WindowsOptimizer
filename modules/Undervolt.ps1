#requires -Version 5.1
<#
.SYNOPSIS
    Automatic Undervolt Scanner: menos consumo, temperatura e ruído preservando desempenho medido.

.DESCRIPTION
    O que é possível por interfaces oficiais SEM tocar diretamente em tensão:
      CPU (qualquer)  : "undervolt efetivo" por limite de frequência máxima (PROCFREQMAX). O processador
                        não sobe aos degraus mais altos da curva V/F, onde a tensão é maior; busca o
                        menor limite cuja perda de desempenho MEDIDA fique dentro do aceitável.
                        Undervolt real (offset/Curve Optimizer): BIOS, XTU ou Ryzen Master.
      GPU NVIDIA      : fase 1 - limite de clock (nvmlDeviceSetGpuLockedClocks), mesma lógica;
                        fase 2 (opcional) - offset positivo com o clock travado: o mesmo clock passa a
                        ser atingido em um ponto de tensão menor (técnica equivalente à da curva no
                        Afterburner). Cada passo é testado; instabilidade = reversão.
      GPU AMD/Intel   : Adrenalin / Intel Graphics Software (EXTERNAL TOOL REQUIRED).
#>

function Invoke-WOCpuEfficiencyScan {
    param([switch] $DryRun)
    $limits = Get-WOHardwareLimits
    $stepSec = [int]$limits.Scanner.StepTestSeconds
    $maxLoss = [double]$limits.Scanner.UndervoltMaxPerformanceLossRatio
    if ($DryRun -or $global:WO.DryRun) {
        Write-WOSimulation ("CPU: mede a linha de base ({0} s), depois limita a frequência máxima em degraus de 5% do pico observado, aceitando até {1:P0} de perda de desempenho; validação de {2} s." -f $stepSec, $maxLoss, $limits.Scanner.ValidationSeconds)
        return $null
    }
    $req = Get-WORequiredSensorsReport -Required @('CpuTemp')
    if (-not $req.Ok) { Write-WOStatus -Status ERROR -Message 'Temperatura da CPU indisponível: scanner cancelado (ative o HWiNFO com Shared Memory Support).'; return $null }
    $orig = Get-WOCpuPowerState
    if (-not (Start-WOHardwareSession -Reason 'Scanner de eficiência da CPU')) { return $null }
    try {
        Set-WOHardwareState -Status Testing -Description 'Scanner de eficiência da CPU'
        [void](Set-WOCpuMaxFrequency -MHz 0)
        Write-WOStatus -Status INFO -Message 'Medindo pico de frequência sob carga...' -NoRecord
        $probe = Measure-WOCpuPerformance -Seconds ([math]::Min(20, $stepSec)) -Activity 'Pico de frequência'
        $peakMHz = [int]$probe.AvgEffectiveMHz
        if (-not $probe.Stable -or -not $peakMHz) { Write-WOStatus -Status ERROR -Message "Linha de base falhou: $($probe.Reason)"; return $null }
        $step = [math]::Max(100, [int]([math]::Round($peakMHz * 0.05 / 50) * 50))
        $floor = [int]($peakMHz * 0.6)
        $res = Invoke-WOIncrementalSearch -Name 'Eficiência CPU (MHz máx.)' -Start $peakMHz -Step $step -Limit $floor -Direction Down `
            -StepSeconds $stepSec -ValidationSeconds ([int]$limits.Scanner.ValidationSeconds) -MaxLossRatio $maxLoss -MarginSteps 0 `
            -ApplyValue { param($v) [void](Set-WOCpuMaxFrequency -MHz $(if ([int]$v -ge $peakMHz) { 0 } else { [int]$v })) } `
            -Measure { param($v, $sec) Measure-WOCpuPerformance -Seconds $sec -Activity "CPU limitada a $v MHz" }
        Show-WOTuningResult -Result $res -Unit 'MHz'
        $b = $res.Baseline; $f = $res.History | Where-Object { $_.Decision -eq 'Validation' -and $_.Stable } | Select-Object -Last 1
        if ($f) { Write-WOKeyValue 'Temperatura máx. (base -> final)' ("{0} -> {1}" -f (Format-WOSensor $b.MaxTempC ' °C' 1), (Format-WOSensor $f.MaxTempC ' °C' 1)); Write-WOKeyValue 'Potência média (base -> final)' ("{0} -> {1}" -f (Format-WOSensor $b.AvgPowerW ' W' 1), (Format-WOSensor $f.AvgPowerW ' W' 1)) }
        Save-WOBenchmarkResult -Result ([ordered]@{ Type = 'CpuEfficiencyScan'; PeakMHz = $peakMHz; Result = $res }) | Out-Null
        if ($res.Validated -and $res.Final -lt $peakMHz -and (Confirm-WOAction -Message "Salvar limite de $($res.Final) MHz como resultado validado (usado pelos perfis ECO/SILENT)?")) {
            Save-WOScannerResult -Device $null -Key 'CpuEfficientMaxMHz' -Value ([int]$res.Final) -Evidence $res
        }
        return $res
    } finally {
        try { [void](Set-WOCpuMaxFrequency -MHz ([int]$orig.MaxFrequencyAC)) } catch { }
        Set-WOHardwareState -Status Stock -Description 'Scanner de eficiência encerrado (valor original restaurado)'
        if ($global:WO.Session) { Stop-WOBackupSession }
    }
}

function Invoke-WOGpuUndervoltScan {
    param([Parameter(Mandatory)] $Device, [switch] $DryRun)
    $limits = Get-WOHardwareLimits
    $s = Get-WONvmlState -Device $Device
    if (-not $s.MaxCoreMHz) { Write-WOStatus -Status ERROR -Message 'Travamento de clock não suportado nesta GPU.'; return $null }
    $step = [int]$limits.Scanner.UndervoltClockStepMHz
    if ($DryRun -or $global:WO.DryRun) {
        Write-WOSimulation ("GPU {0}: fase 1 limita o clock máximo a partir do clock médio sob carga, em passos de {1} MHz, aceitando até {2:P0} de perda; fase 2 opcional: offset +{3} MHz por passo com o clock travado." -f $Device.Name, $step, $limits.Scanner.UndervoltMaxPerformanceLossRatio, $limits.Scanner.CoreOffsetStepMHz)
        return $null
    }
    $tool = Select-WOGpuLoadTool
    if (-not $tool) { return $null }
    $req = Get-WORequiredSensorsReport -Required @('GpuTemp', 'GpuPower')
    if (-not $req.Ok) { Write-WOStatus -Status ERROR -Message "Sensores obrigatórios indisponíveis: $($req.Missing -join ', ')."; return $null }
    if (-not (Start-WOHardwareSession -Reason "Scanner de undervolt $($Device.Name)")) { return $null }
    $origOffset = [int]$s.CoreOffsetMHz
    try {
        Set-WOHardwareState -Status Testing -Description 'Scanner de undervolt da GPU'
        [void](Set-WOGpuLockedClocks -Device $Device -Reset)
        $probe = Measure-WOGpuPerformance -Device $Device -Tool $tool -Seconds ([int]$limits.Scanner.StepTestSeconds)
        if (-not $probe.Stable) { Write-WOStatus -Status ERROR -Message "Linha de base falhou: $($probe.Reason)"; return $null }
        $start = [int]([math]::Floor([double]$(if ($probe.ScoreKind -like 'clock*') { $probe.Score } else { $s.MaxCoreMHz }) / 15) * 15)
        $res = Invoke-WOIncrementalSearch -Name 'Undervolt GPU (clock máx.)' -Start $start -Step $step -Limit ([int]($start * 0.75)) -Direction Down `
            -StepSeconds ([int]$limits.Scanner.StepTestSeconds) -ValidationSeconds ([int]$limits.Scanner.ValidationSeconds) -MaxLossRatio ([double]$limits.Scanner.UndervoltMaxPerformanceLossRatio) -MarginSteps 0 `
            -ApplyValue { param($v) [void](Set-WOGpuLockedClocks -Device $Device -MinMHz 0 -MaxMHz ([int]$v)) } `
            -Measure { param($v, $sec) Measure-WOGpuPerformance -Device $Device -Tool $tool -Seconds $sec }
        Show-WOTuningResult -Result $res -Unit 'MHz'
        $offsetRes = $null
        if ($res.Validated -and $s.CoreOffsetMax -and (Confirm-WOAction -Message 'Fase 2: testar offset positivo com o clock travado (reduz a tensão para o mesmo clock; pode ser instável)?')) {
            $offsetRes = Invoke-WOIncrementalSearch -Name 'Undervolt GPU (offset com clock travado)' -Start $origOffset -Step ([int]$limits.Scanner.CoreOffsetStepMHz) -Limit ([math]::Min([int]$s.CoreOffsetMax, [int]$limits.Scanner.CoreOffsetCapMHz)) -Direction Up `
                -StepSeconds ([int]$limits.Scanner.StepTestSeconds) -ValidationSeconds ([int]$limits.Scanner.ValidationSeconds) -MarginSteps ([int]$limits.Scanner.SafetyMarginSteps) `
                -ApplyValue { param($v) [void](Set-WOGpuClockOffset -Device $Device -Domain Core -OffsetMHz ([int]$v)) } `
                -Measure { param($v, $sec) $m = Measure-WOGpuPerformance -Device $Device -Tool $tool -Seconds $sec; if ($m.AvgPowerW) { $m.Score = [math]::Round(1000 / [double]$m.AvgPowerW, 4) }; $m }
            Show-WOTuningResult -Result $offsetRes -Unit 'MHz (pontuação = eficiência 1000/W)'
        }
        Save-WOBenchmarkResult -Result ([ordered]@{ Type = 'GpuUndervoltScan'; Device = $Device.Name; ClockResult = $res; OffsetResult = $offsetRes }) | Out-Null
        if ($res.Validated -and (Confirm-WOAction -Message "Salvar clock máximo $($res.Final) MHz$(if ($offsetRes -and $offsetRes.Validated) { " + offset $($offsetRes.Final) MHz" }) como resultado validado (perfis ECO/SILENT)?")) {
            Save-WOScannerResult -Device $Device -Key 'EfficientLockedMaxMHz' -Value ([int]$res.Final) -Evidence $res
            if ($offsetRes -and $offsetRes.Validated) { Save-WOScannerResult -Device $Device -Key 'EfficientCoreOffsetMHz' -Value ([int]$offsetRes.Final) -Evidence $offsetRes }
        }
        return $res
    } catch { Write-WOStatus -Status ERROR -Message "Scanner interrompido: $($_.Exception.Message)" }
    finally {
        try { [void](Set-WOGpuLockedClocks -Device $Device -Reset); [void](Set-WOGpuClockOffset -Device $Device -Domain Core -OffsetMHz $origOffset) } catch { }
        Set-WOHardwareState -Status Stock -Description 'Scanner de undervolt encerrado (padrões restaurados)'
        if ($global:WO.Session) { Stop-WOBackupSession }
    }
}

function Show-WOUndervoltMenu {
    Write-WOHeader 'Automatic Undervolt Scanner'
    $cpu = Get-WOCpuTuningInfo
    $dev = Select-WOGpuDevice -Backend 'NVML'
    Write-WOSection 'Disponibilidade'
    Write-WOKeyValue 'CPU: limite de frequência (eficiência)' 'FULL SUPPORT (Windows PPM)'
    Write-WOKeyValue 'CPU: undervolt por tensão' $(if ($cpu.CurveOptimizerCapable) { 'BIOS REQUIRED (Curve Optimizer) / Ryzen Master' } elseif ($cpu.Vendor -eq 'Intel' -and -not $cpu.IsLaptop) { 'BIOS REQUIRED / Intel XTU (se a plataforma permitir)' } else { 'UNSUPPORTED (bloqueado pelo fabricante)' })
    Write-WOKeyValue 'GPU' $(if ($dev) { "FULL SUPPORT via clock travado + offset ($($dev.Name))" } else { 'EXTERNAL TOOL REQUIRED (Adrenalin/Afterburner/Intel Graphics Software)' })
    Write-Host ''
    Write-Host '  [1] Scanner de eficiência da CPU   [2] Scanner de undervolt da GPU NVIDIA   [3] Simular planos   [4] Instruções de undervolt por tensão' -ForegroundColor Gray
    Write-Host '  [0] Voltar' -ForegroundColor Gray
    switch (Read-WOInput -Prompt 'Escolha:') {
        '1' { if (Confirm-WOHardwareRisk) { [void](Invoke-WOCpuEfficiencyScan) } }
        '2' { if ($dev) { if (Confirm-WOHardwareRisk) { [void](Invoke-WOGpuUndervoltScan -Device $dev) } } else { Write-WOStatus -Status SKIPPED -Message 'Sem GPU NVIDIA com NVML.' -NoRecord } }
        '3' { [void](Invoke-WOCpuEfficiencyScan -DryRun); if ($dev) { [void](Invoke-WOGpuUndervoltScan -Device $dev -DryRun) } }
        '4' { Add-WOCpuBiosNotes; foreach ($g in Get-WOGpuTuningDevices | Where-Object { -not $_.IsIntegrated }) { Add-WOGpuExternalToolNotes -Device $g }; Show-WOManualNotes }
    }
}
