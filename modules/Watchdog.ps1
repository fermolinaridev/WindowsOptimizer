#requires -Version 5.1
<#
.SYNOPSIS
    Watchdog: avalia cada amostra de sensores contra os limites e supervisiona cargas de trabalho
    (testes de estresse, scanners), interrompendo e revertendo quando necessário.

.DESCRIPTION
    Interrupção imediata quando:
      - um limite térmico ou elétrico é atingido;
      - um sensor OBRIGATÓRIO para a operação fica indisponível (não se testa "às cegas");
      - surgem eventos de instabilidade (WHEA, TDR, Xid, LiveKernelEvent) durante a carga;
      - a carga verificada reporta erros de cálculo/memória;
      - o processo de carga externo termina inesperadamente.
#>

function Test-WOWatchdogSample {
    <# Avaliação pura (sem efeitos colaterais) de uma amostra. Retorna Ok/Abort/Messages/Reasons. #>
    param([Parameter(Mandatory)] $Sample, [Parameter(Mandatory)] $Limits, [string[]] $RequiredSensors = @())
    $msgs = New-Object System.Collections.ArrayList
    $abort = $false; $reasons = New-Object System.Collections.ArrayList
    $c = $Sample.Cpu
    if ($null -ne $c -and $null -ne $c.TempC) {
        if ([double]$c.TempC -ge [double]$Limits.CpuAbortC) { $abort = $true; [void]$reasons.Add('CpuTemp'); [void]$msgs.Add("CPU a $($c.TempC) °C (limite $($Limits.CpuAbortC) °C)") }
        elseif ([double]$c.TempC -ge [double]$Limits.CpuWarnC) { [void]$msgs.Add("CPU quente: $($c.TempC) °C") }
    }
    if ($null -ne $c -and $c.Limited) { [void]$msgs.Add("CPU com desempenho limitado pelo firmware ($($c.PerfLimitPct)%; flags $($c.LimitFlags))") }
    foreach ($g in @($Sample.Gpus)) {
        $gpuAbort = [double]$Limits.GpuAbortC
        if ($g.PSObject.Properties['SlowdownC'] -and $g.SlowdownC) { $gpuAbort = [math]::Min($gpuAbort, [double]$g.SlowdownC - 2) }
        if ($null -ne $g.TempC) {
            if ([double]$g.TempC -ge $gpuAbort) { $abort = $true; [void]$reasons.Add('GpuTemp'); [void]$msgs.Add("GPU $($g.Name) a $($g.TempC) °C (limite $gpuAbort °C)") }
            elseif ([double]$g.TempC -ge [double]$Limits.GpuWarnC) { [void]$msgs.Add("GPU quente: $($g.TempC) °C") }
        }
        if ($null -ne $g.HotspotC -and [double]$g.HotspotC -ge [double]$Limits.GpuHotspotAbortC) { $abort = $true; [void]$reasons.Add('GpuHotspot'); [void]$msgs.Add("Hotspot da GPU a $($g.HotspotC) °C") }
        if ($null -ne $g.VramTempC -and [double]$g.VramTempC -ge [double]$Limits.VramAbortC) { $abort = $true; [void]$reasons.Add('VramTemp'); [void]$msgs.Add("VRAM a $($g.VramTempC) °C") }
        if ($null -ne $g.PowerW -and $null -ne $g.PowerLimitW -and [double]$g.PowerLimitW -gt 0) {
            $maxW = [double]$g.PowerLimitW * [double]$Limits.GpuPowerAbortPercentOfMax / 100
            if ([double]$g.PowerW -gt $maxW) { $abort = $true; [void]$reasons.Add('GpuPower'); [void]$msgs.Add("GPU consumindo $($g.PowerW) W (acima de $([math]::Round($maxW)) W)") }
        }
        if ($g.ThermalThrottle) { [void]$msgs.Add("GPU $($g.Name): throttling TÉRMICO ativo") }
        if ($g.PowerThrottle) { [void]$msgs.Add("GPU $($g.Name): limitada por energia (power limit)") }
    }
    foreach ($r in $RequiredSensors) {
        $missing = switch ($r) {
            'CpuTemp' { $null -eq $c -or $null -eq $c.TempC }
            'GpuTemp' { @($Sample.Gpus | Where-Object { $null -ne $_.TempC }).Count -eq 0 }
            'GpuPower' { @($Sample.Gpus | Where-Object { $null -ne $_.PowerW }).Count -eq 0 }
            default { $false }
        }
        if ($missing) { $abort = $true; [void]$reasons.Add("Missing:$r"); [void]$msgs.Add("Sensor obrigatório indisponível: $r") }
    }
    return [pscustomobject]@{ Ok = -not $abort; Abort = $abort; Messages = @($msgs); Reasons = @($reasons) }
}

function Get-WORequiredSensorsReport {
    <# Verifica, antes de iniciar, se os sensores exigidos por uma operação existem. #>
    param([string[]] $Required)
    $s = Get-WOSensorSample
    $t = Test-WOWatchdogSample -Sample $s -Limits (Get-WOHardwareLimits) -RequiredSensors $Required
    $missing = @($t.Reasons | Where-Object { $_ -like 'Missing:*' } | ForEach-Object { $_ -replace '^Missing:', '' })
    return [pscustomobject]@{ Ok = ($missing.Count -eq 0); Missing = $missing; Sample = $s }
}

function Watch-WOWorkload {
    <#
    .SYNOPSIS
        Supervisiona uma carga até o fim da duração, até ela terminar ou até o watchdog abortar.
    .PARAMETER Workload
        Hashtable com scriptblocks: IsRunning, Stop, e opcionalmente Status (texto) e Errors (contador).
    #>
    param(
        [Parameter(Mandatory)] [hashtable] $Workload, [Parameter(Mandatory)] [int] $DurationSec,
        [string[]] $RequiredSensors = @(), [string] $Activity = 'Teste', [int] $IntervalMs = 1000, [switch] $Quiet
    )
    $limits = Get-WOHardwareLimits
    $start = Get-Date
    $samples = New-Object System.Collections.ArrayList
    $result = [ordered]@{ Completed = $false; Aborted = $false; Reason = ''; DurationSec = 0; Samples = $samples; MaxCpuTempC = $null; MaxGpuTempC = $null; MaxGpuPowerW = $null; Events = @(); WorkloadErrors = 0; UserStopped = $false; AbortKind = '' }
    $lastEventCheck = $start
    try {
        while ($true) {
            $elapsed = ((Get-Date) - $start).TotalSeconds
            $sample = Get-WOSensorSample
            [void]$samples.Add($sample)
            $check = Test-WOWatchdogSample -Sample $sample -Limits $limits -RequiredSensors $RequiredSensors
            if ($null -ne $sample.Cpu.TempC) { $result.MaxCpuTempC = [math]::Max([double]$result.MaxCpuTempC, [double]$sample.Cpu.TempC) }
            foreach ($g in $sample.Gpus) {
                if ($null -ne $g.TempC) { $result.MaxGpuTempC = [math]::Max([double]$result.MaxGpuTempC, [double]$g.TempC) }
                if ($null -ne $g.PowerW) { $result.MaxGpuPowerW = [math]::Max([double]$result.MaxGpuPowerW, [double]$g.PowerW) }
            }
            $errs = if ($Workload.ContainsKey('Errors')) { [long](& $Workload.Errors) } else { 0 }
            $result.WorkloadErrors = $errs
            $status = if ($Workload.ContainsKey('Status')) { & $Workload.Status } else { '' }
            if (-not $Quiet) {
                $pct = if ($DurationSec -gt 0) { [int]([math]::Min(100, $elapsed * 100 / $DurationSec)) } else { 0 }
                Write-Progress -Activity $Activity -Status ("{0:N0}/{1} s | CPU {2} | GPU {3} | {4}" -f $elapsed, $DurationSec, (Format-WOSensor $sample.Cpu.TempC ' °C'), (Format-WOSensor (@($sample.Gpus | Where-Object { $null -ne $_.TempC } | Select-Object -First 1).TempC) ' °C'), $status) -PercentComplete $pct
            }
            if ($check.Abort) { $result.Aborted = $true; $result.AbortKind = if (@($check.Reasons | Where-Object { $_ -like 'Missing:*' }).Count) { 'Sensor' } else { 'Limit' }; $result.Reason = ($check.Messages -join '; '); break }
            if ($errs -gt 0) { $result.Aborted = $true; $result.AbortKind = 'Instability'; $result.Reason = "A carga verificada detectou $errs erro(s) de cálculo/memória (instabilidade)."; break }
            if (((Get-Date) - $lastEventCheck).TotalSeconds -ge 10) {
                $ev = @(Get-WOStabilityEvents -Since $start | Where-Object { $_.Category -notmatch 'Falha de aplicativo' })
                $lastEventCheck = Get-Date
                if ($ev.Count) { $result.Events = $ev; $result.Aborted = $true; $result.AbortKind = 'Instability'; $result.Reason = "Evento de instabilidade: $($ev[0].Category)"; break }
            }
            if (-not (& $Workload.IsRunning)) {
                if ($elapsed -lt $DurationSec - 2) { $result.Aborted = $true; $result.AbortKind = 'Instability'; $result.Reason = 'A carga terminou antes do previsto (possível falha/travamento do aplicativo).' }
                else { $result.Completed = $true }
                break
            }
            if ($elapsed -ge $DurationSec) { $result.Completed = $true; break }
            try { if ([Console]::KeyAvailable -and ([Console]::ReadKey($true)).Key -in 'Q', 'Escape') { $result.Aborted = $true; $result.UserStopped = $true; $result.AbortKind = 'User'; $result.Reason = 'Interrompido pelo usuário.'; break } } catch { }
            Start-Sleep -Milliseconds $IntervalMs
        }
    } finally {
        try { & $Workload.Stop } catch { }
        if (-not $Quiet) { Write-Progress -Activity $Activity -Completed }
        $result.DurationSec = [math]::Round(((Get-Date) - $start).TotalSeconds, 1)
        $late = @(Get-WOStabilityEvents -Since $start | Where-Object { $_.Category -notmatch 'Falha de aplicativo' })
        if ($late.Count -and -not $result.Events.Count) { $result.Events = $late; if (-not $result.Aborted) { $result.Aborted = $true; $result.AbortKind = 'Instability'; $result.Completed = $false; $result.Reason = "Evento de instabilidade: $($late[0].Category)" } }
    }
    return [pscustomobject]$result
}
