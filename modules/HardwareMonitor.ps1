#requires -Version 5.1
<#
.SYNOPSIS
    Coleta de sensores e painel de monitoramento em tempo real no terminal.

.DESCRIPTION
    Fontes (em ordem de prioridade por métrica; a fonte usada é sempre informada):
      CPU  : contadores "Processor Information" do Windows (uso, frequência efetiva, % de limite de
             desempenho), HWiNFO (temperatura/potência, se a memória compartilhada estiver ativa),
             ADL (temperatura/clock de APUs AMD), Energy Meter do Windows (potência, se exposta),
             zona térmica ACPI (rotulada como tal; não é a temperatura do núcleo).
      GPU  : NVML (NVIDIA), ADL (AMD), contadores "GPU Engine/GPU Adapter Memory" do Windows (qualquer GPU),
             HWiNFO (hotspot/VRAM).
      FPS  : PresentMon (opcional, ferramenta externa) em execução ao vivo.
    Métrica sem fonte confiável = N/A. Nenhum valor é estimado ou inventado.
#>

$global:WOAdlSensorNames = @{
    1 = 'GFXCLK'; 2 = 'MEMCLK'; 3 = 'SOCCLK'; 8 = 'TEMP_EDGE'; 9 = 'TEMP_MEM'; 14 = 'FAN_RPM'; 15 = 'FAN_PERCENT'; 16 = 'SOC_VOLTAGE'
    19 = 'ACTIVITY_GFX'; 20 = 'ACTIVITY_MEM'; 21 = 'GFX_VOLTAGE'; 22 = 'MEM_VOLTAGE'; 23 = 'ASIC_POWER'; 27 = 'TEMP_HOTSPOT'; 28 = 'TEMP_GFX'
    29 = 'TEMP_SOC'; 30 = 'GFX_POWER'; 32 = 'TEMP_CPU'; 33 = 'CPU_POWER'; 34 = 'CPU_CLOCK'; 35 = 'THROTTLER_STATUS'
}
$global:WOPresentMonLive = $null

function Format-WOSensor {
    param($Value, [string] $Unit = '', [int] $Decimals = 0)
    if ($null -eq $Value -or "$Value" -eq '') { return 'N/A' }
    return ("{0:N$Decimals}{1}" -f [double]$Value, $Unit)
}

# ---------------------------------------------------------------------------
# HWiNFO
# ---------------------------------------------------------------------------
function Get-WOHwInfoReadings {
    if (-not (Import-WONativeBridge -Name HWiNFO)) { return @() }
    if (-not [WOWin32.HWiNFO.SharedMemory]::IsAvailable()) { return @() }
    return @([WOWin32.HWiNFO.SharedMemory]::Read())
}

function Find-WOHwInfoValue {
    param([object[]] $Readings, [string] $Type, [string[]] $LabelPatterns, [string] $SensorPattern = '')
    foreach ($pat in $LabelPatterns) {
        $r = $Readings | Where-Object { $_.Type -eq $Type -and $_.Label -match $pat -and ($SensorPattern -eq '' -or $_.Sensor -match $SensorPattern) } | Select-Object -First 1
        if ($r) { return [pscustomobject]@{ Value = $r.Value; Source = "HWiNFO: $($r.Sensor) / $($r.Label)" } }
    }
    return $null
}

# ---------------------------------------------------------------------------
# CPU
# ---------------------------------------------------------------------------
function Get-WOCpuSensorSample {
    param([object[]] $HwInfo = @(), $AdlCpu = $null)
    $pi = @(Get-WOCim -ClassName Win32_PerfFormattedData_Counters_ProcessorInformation)
    $total = $pi | Where-Object { $_.Name -eq '_Total' } | Select-Object -First 1
    $cores = @($pi | Where-Object { $_.Name -match '^\d+,\d+$' })
    $eff = $null; $maxCore = $null
    if ($total -and $total.ProcessorFrequency) { $eff = [math]::Round([double]$total.ProcessorFrequency * [double]$total.PercentProcessorPerformance / 100, 0) }
    if ($cores.Count) { $maxCore = ($cores | ForEach-Object { [double]$_.ProcessorFrequency * [double]$_.PercentProcessorPerformance / 100 } | Measure-Object -Maximum).Maximum }
    $limitPct = if ($total) { [double]$total.PercentPerformanceLimit } else { $null }
    $flags = if ($total) { [int]$total.PerformanceLimitFlags } else { $null }

    $temp = $null; $tempSrc = $null; $power = $null; $powerSrc = $null
    $t = Find-WOHwInfoValue -Readings $HwInfo -Type 'temp' -LabelPatterns @('^CPU \(Tctl/Tdie\)$', '^CPU Package$', '^CPU Die \(average\)$', '^Core Max$', '^CPU$')
    if ($t) { $temp = $t.Value; $tempSrc = $t.Source }
    elseif ($AdlCpu -and $null -ne $AdlCpu.TempC) { $temp = $AdlCpu.TempC; $tempSrc = 'ADL (APU AMD)' }
    else {
        $tz = @(Get-WOCim -ClassName Win32_PerfFormattedData_Counters_ThermalZoneInformation | Where-Object { $_.HighPrecisionTemperature -gt 0 })
        if ($tz.Count) { $temp = [math]::Round((($tz | Measure-Object -Property HighPrecisionTemperature -Maximum).Maximum / 10) - 273.15, 1); $tempSrc = 'zona térmica ACPI (não é o sensor do núcleo)' }
    }
    $p = Find-WOHwInfoValue -Readings $HwInfo -Type 'power' -LabelPatterns @('^CPU Package Power$', '^CPU PPT$', '^Package Power$')
    if ($p) { $power = $p.Value; $powerSrc = $p.Source }
    else {
        $em = @(Get-WOCim -ClassName Win32_PerfFormattedData_Counters_EnergyMeter | Where-Object { $_.Name -match 'PKG|Package' })
        if ($em.Count) { $power = [math]::Round(($em | Measure-Object -Property Power -Sum).Sum / 1000, 1); $powerSrc = 'Energy Meter do Windows (RAPL)' }
    }
    return [pscustomobject]@{
        UsagePct = if ($total) { [double]$total.PercentProcessorTime } else { $null }
        EffectiveMHz = $eff; MaxCoreMHz = if ($maxCore) { [math]::Round($maxCore, 0) } else { $null }
        BaseMHz = if ($total) { [double]$total.ProcessorFrequency } else { $null }
        PerfLimitPct = $limitPct; LimitFlags = $flags; Limited = (($null -ne $limitPct -and $limitPct -lt 100) -or ($flags -gt 0))
        TempC = $temp; TempSource = $tempSrc; PowerW = $power; PowerSource = $powerSrc
        ApuPowerW = if ($AdlCpu) { $AdlCpu.ApuPowerW } else { $null }
    }
}

# ---------------------------------------------------------------------------
# GPU
# ---------------------------------------------------------------------------
function Get-WOWindowsGpuCounters {
    <# Uso 3D e memória dedicada por adaptador (LUID), válidos para qualquer fabricante. #>
    $eng = @(Get-WOCim -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine | Where-Object { $_.Name -match 'engtype_3D' })
    $mem = @(Get-WOCim -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUAdapterMemory | Where-Object { $_ })
    $byLuid = @{}
    foreach ($e in $eng) {
        if ($e.Name -match '(luid_0x[0-9a-fA-F]+_0x[0-9a-fA-F]+)') { $l = $Matches[1]; $byLuid[$l] = [double]$byLuid[$l] + [double]$e.UtilizationPercentage }
    }
    $list = @()
    foreach ($m in $mem) {
        if ($m.Name -match '(luid_0x[0-9a-fA-F]+_0x[0-9a-fA-F]+)') {
            $l = $Matches[1]
            $list += [pscustomobject]@{ Luid = $l; UsagePct = [math]::Min(100, [double]$byLuid[$l]); DedicatedMB = [math]::Round([double]$m.DedicatedUsage / 1MB, 0) }
        }
    }
    return $list
}

function Get-WOGpuSensorSamples {
    param([object[]] $HwInfo = @())
    $samples = @()
    $win = @(Get-WOWindowsGpuCounters)
    $hw = Get-WOHardwareInfo
    $hot = Find-WOHwInfoValue -Readings $HwInfo -Type 'temp' -LabelPatterns @('GPU Hot ?Spot Temperature')
    $vt = Find-WOHwInfoValue -Readings $HwInfo -Type 'temp' -LabelPatterns @('GPU Memory Junction Temperature', 'GPU Memory Temperature')

    foreach ($d in Get-WOGpuTuningDevices) {
        $s = [ordered]@{ Name = $d.Name; Vendor = $d.Vendor; Source = $d.Backend; UsagePct = $null; CoreMHz = $null; MemMHz = $null; TempC = $null; HotspotC = $null; VramTempC = $null
            PowerW = $null; PowerLimitW = $null; FanPct = $null; FanRpm = $null; VramUsedMB = $null; VramTotalMB = $null; ThermalThrottle = $null; PowerThrottle = $null; ThrottleRaw = $null }
        if ($d.Backend -eq 'NVML') {
            $h = $d.Handle; $u = 0; $v = 0; $mm = 0; $tot = 0; $used = 0; $reasons = 0
            if ([WOWin32.NVIDIA.Nvml]::Util($h, [ref]$u, [ref]$mm) -eq 0) { $s.UsagePct = $u }
            if ([WOWin32.NVIDIA.Nvml]::Clock($h, 0, [ref]$v) -eq 0) { $s.CoreMHz = $v }
            if ([WOWin32.NVIDIA.Nvml]::Clock($h, 2, [ref]$v) -eq 0) { $s.MemMHz = $v }
            if ([WOWin32.NVIDIA.Nvml]::Temperature($h, [ref]$v) -eq 0) { $s.TempC = $v }
            if ([WOWin32.NVIDIA.Nvml]::Power($h, [ref]$v) -eq 0) { $s.PowerW = [math]::Round($v / 1000, 1) }
            if ([WOWin32.NVIDIA.Nvml]::PowerLimit($h, [ref]$v) -eq 0) { $s.PowerLimitW = [math]::Round($v / 1000, 0) }
            if ([WOWin32.NVIDIA.Nvml]::FanSpeed($h, 0, [ref]$v) -eq 0) { $s.FanPct = $v }
            if ([WOWin32.NVIDIA.Nvml]::MemoryInfo($h, [ref]$tot, [ref]$used) -eq 0) { $s.VramTotalMB = [math]::Round($tot / 1MB, 0); $s.VramUsedMB = [math]::Round($used / 1MB, 0) }
            if ([WOWin32.NVIDIA.Nvml]::ClockReasons($h, [ref]$reasons) -eq 0) {
                $s.ThrottleRaw = ('0x{0:X}' -f $reasons)
                $s.PowerThrottle = (($reasons -band 0x4) -ne 0) -or (($reasons -band 0x80) -ne 0)
                $s.ThermalThrottle = (($reasons -band 0x20) -ne 0) -or (($reasons -band 0x40) -ne 0) -or (($reasons -band 0x8) -ne 0)
            }
            if ($hot) { $s.HotspotC = $hot.Value }
            if ($vt) { $s.VramTempC = $vt.Value }
        } elseif ($d.Backend -eq 'ADL') {
            $r = [WOWin32.AMD.Adl]::ReadSensors($d.AdlIndex)
            if ($r) {
                $get = { param($i) if ($r[$i][0] -ne 0) { $r[$i][1] } else { $null } }
                $s.CoreMHz = & $get 1; $s.MemMHz = & $get 2; $s.TempC = & $get 8; $s.VramTempC = & $get 9; $s.HotspotC = & $get 27
                $s.FanRpm = & $get 14; $s.FanPct = & $get 15; $s.UsagePct = & $get 19; $s.PowerW = & $get 23
                $thr = & $get 35
                if ($null -ne $thr) { $s.ThrottleRaw = ('0x{0:X}' -f $thr); $s.ThermalThrottle = $null; $s.PowerThrottle = $null }
            }
            if ($null -eq $s.HotspotC -and $hot) { $s.HotspotC = $hot.Value }
        }
        $dev = $hw.GPUs | Where-Object { $_.Name -eq $d.Name } | Select-Object -First 1
        if ($null -eq $s.VramTotalMB -and $dev -and $dev.VramGB) { $s.VramTotalMB = [math]::Round($dev.VramGB * 1024, 0) }
        if ($null -eq $s.VramUsedMB -and $win.Count) {
            # Contadores do Windows não informam o nome do adaptador: só são associados quando há um único adaptador com memória dedicada em uso.
            $active = @($win | Where-Object { $_.DedicatedMB -gt 0 })
            if ($active.Count -eq 1) { $s.VramUsedMB = $active[0].DedicatedMB; if ($null -eq $s.UsagePct) { $s.UsagePct = [math]::Round($active[0].UsagePct, 0) } }
        }
        $samples += [pscustomobject]$s
    }
    return $samples
}

function Get-WOAdlCpuSample {
    <# Em APUs AMD, a ADL também expõe temperatura/clock da CPU e potência total do APU. #>
    $hw = Get-WOHardwareInfo
    if ($hw.CPU.Vendor -ne 'AMD') { return $null }
    $apu = Get-WOGpuTuningDevices | Where-Object { $_.Backend -eq 'ADL' -and $_.IsIntegrated } | Select-Object -First 1
    if (-not $apu) { return $null }
    $r = [WOWin32.AMD.Adl]::ReadSensors($apu.AdlIndex)
    if (-not $r) { return $null }
    return [pscustomobject]@{
        TempC = if ($r[32][0]) { $r[32][1] } else { $null }
        ClockMHz = if ($r[34][0]) { $r[34][1] } else { $null }
        ApuPowerW = if ($r[23][0]) { $r[23][1] } else { $null }
    }
}

# ---------------------------------------------------------------------------
# Amostra completa
# ---------------------------------------------------------------------------
function Get-WOSensorSample {
    $hwi = @(Get-WOHwInfoReadings)
    $adlCpu = Get-WOAdlCpuSample
    $cpu = Get-WOCpuSensorSample -HwInfo $hwi -AdlCpu $adlCpu
    $gpus = @(Get-WOGpuSensorSamples -HwInfo $hwi)
    $os = Get-WOCim -ClassName Win32_OperatingSystem
    $fans = @($hwi | Where-Object { $_.Type -eq 'fan' })
    $fps = Get-WOPresentMonLiveStats
    return [pscustomobject]@{
        Time = Get-Date
        Cpu = $cpu
        Gpus = $gpus
        RamUsedGB = if ($os) { [math]::Round(([double]$os.TotalVisibleMemorySize - [double]$os.FreePhysicalMemory) / 1MB, 2) } else { $null }
        RamTotalGB = if ($os) { [math]::Round([double]$os.TotalVisibleMemorySize / 1MB, 2) } else { $null }
        Fans = @($fans | ForEach-Object { [pscustomobject]@{ Name = "$($_.Sensor) / $($_.Label)"; Rpm = $_.Value } })
        HwInfoActive = ($hwi.Count -gt 0)
        Fps = if ($fps) { $fps.Fps } else { $null }
        FrametimeMs = if ($fps) { $fps.FrametimeMs } else { $null }
        FrametimeP99Ms = if ($fps) { $fps.P99Ms } else { $null }
    }
}

function ConvertTo-WOFlatSample {
    <# Achata uma amostra para exportação CSV (uma linha por instante). #>
    param([Parameter(Mandatory)] $Sample)
    $o = [ordered]@{
        Time = $Sample.Time.ToString('yyyy-MM-dd HH:mm:ss.fff'); CpuUsagePct = $Sample.Cpu.UsagePct; CpuEffectiveMHz = $Sample.Cpu.EffectiveMHz; CpuMaxCoreMHz = $Sample.Cpu.MaxCoreMHz
        CpuPerfLimitPct = $Sample.Cpu.PerfLimitPct; CpuLimited = $Sample.Cpu.Limited; CpuTempC = $Sample.Cpu.TempC; CpuPowerW = $Sample.Cpu.PowerW; ApuPowerW = $Sample.Cpu.ApuPowerW
        RamUsedGB = $Sample.RamUsedGB; Fps = $Sample.Fps; FrametimeMs = $Sample.FrametimeMs; FrametimeP99Ms = $Sample.FrametimeP99Ms
    }
    $i = 0
    foreach ($g in $Sample.Gpus) {
        foreach ($k in 'UsagePct', 'CoreMHz', 'MemMHz', 'TempC', 'HotspotC', 'VramTempC', 'PowerW', 'PowerLimitW', 'FanPct', 'FanRpm', 'VramUsedMB', 'ThermalThrottle', 'PowerThrottle', 'ThrottleRaw') { $o["Gpu${i}_$k"] = $g.$k }
        $i++
    }
    return [pscustomobject]$o
}

# ---------------------------------------------------------------------------
# PresentMon ao vivo (opcional)
# ---------------------------------------------------------------------------
function Start-WOPresentMonLive {
    param([Parameter(Mandatory)] [string] $ProcessName)
    $tool = Get-WOExternalTool -Name 'PresentMon'
    if (-not $tool -or -not $tool.Path) { Write-WOStatus -Status SKIPPED -Message 'PresentMon não configurado/encontrado (config/stress-tools.json). FPS = N/A.' -NoRecord; return $false }
    $csv = Join-Path ([IO.Path]::GetTempPath()) ("wo_presentmon_{0}.csv" -f $PID)
    if (Test-Path -LiteralPath $csv) { Remove-Item -LiteralPath $csv -Force -ErrorAction SilentlyContinue }
    $argList = ($tool.LiveArgs -replace '\{process\}', $ProcessName -replace '\{output\}', $csv)
    try {
        $p = Start-Process -FilePath $tool.Path -ArgumentList $argList -WindowStyle Hidden -PassThru -ErrorAction Stop
        $global:WOPresentMonLive = @{ Process = $p; Csv = $csv; Position = 0L; Header = $null; FtIndex = -1; Frames = (New-Object System.Collections.Generic.List[double]) }
        return $true
    } catch { Write-WOStatus -Status ERROR -Message "Falha ao iniciar o PresentMon: $($_.Exception.Message)" -NoRecord; return $false }
}

function Get-WOPresentMonLiveStats {
    $s = $global:WOPresentMonLive
    if (-not $s -or -not (Test-Path -LiteralPath $s.Csv)) { return $null }
    try {
        $fs = [IO.File]::Open($s.Csv, 'Open', 'Read', 'ReadWrite')
        try {
            [void]$fs.Seek($s.Position, 'Begin')
            $sr = New-Object IO.StreamReader($fs)
            while (-not $sr.EndOfStream) {
                $line = $sr.ReadLine()
                if (-not $line) { continue }
                if (-not $s.Header) {
                    $s.Header = $line.Split(',')
                    $s.FtIndex = [array]::IndexOf($s.Header, 'MsBetweenPresents')
                    if ($s.FtIndex -lt 0) { $s.FtIndex = [array]::IndexOf($s.Header, 'FrameTime') }
                    continue
                }
                $f = $line.Split(',')
                $v = 0.0
                if ($s.FtIndex -ge 0 -and $f.Length -gt $s.FtIndex -and [double]::TryParse($f[$s.FtIndex], [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$v) -and $v -gt 0) { $s.Frames.Add($v) }
            }
            $s.Position = $fs.Position
        } finally { $fs.Dispose() }
    } catch { return $null }
    if ($s.Frames.Count -eq 0) { return $null }
    # Janela: último ~1 s de quadros
    $acc = 0.0; $window = New-Object System.Collections.Generic.List[double]
    for ($i = $s.Frames.Count - 1; $i -ge 0 -and $acc -lt 1000; $i--) { $acc += $s.Frames[$i]; $window.Add($s.Frames[$i]) }
    if ($s.Frames.Count -gt 20000) { $s.Frames.RemoveRange(0, $s.Frames.Count - 5000) }
    $st = Get-WOStatistics -Values $window.ToArray()
    return [pscustomobject]@{ Fps = [math]::Round($window.Count / ($acc / 1000), 1); FrametimeMs = [math]::Round($st.Mean, 2); P99Ms = [math]::Round($st.P99, 2) }
}

function Stop-WOPresentMonLive {
    $s = $global:WOPresentMonLive
    if (-not $s) { return }
    try { if (-not $s.Process.HasExited) { $s.Process.Kill() } } catch { }
    $global:WOPresentMonLive = $null
}

# ---------------------------------------------------------------------------
# Painel
# ---------------------------------------------------------------------------
function Get-WOMonitorLines {
    param([Parameter(Mandatory)] $Sample, [object[]] $Warnings = @())
    $c = $Sample.Cpu
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add(("  WINDOWS GAMING OPTIMIZER - MONITOR DE HARDWARE   {0:HH:mm:ss}   (Q = sair)" -f $Sample.Time))
    [void]$lines.Add('  ' + ('-' * 74))
    [void]$lines.Add(("  CPU  uso {0,6}  efetiva {1,9}  núcleo máx {2,9}  limite {3,6}{4}" -f (Format-WOSensor $c.UsagePct '%'), (Format-WOSensor $c.EffectiveMHz ' MHz'), (Format-WOSensor $c.MaxCoreMHz ' MHz'), (Format-WOSensor $c.PerfLimitPct '%'), $(if ($c.Limited) { '  [LIMITADA]' } else { '' })))
    [void]$lines.Add(("       temp {0,7}  potência {1,8}  APU total {2,7}" -f (Format-WOSensor $c.TempC ' °C' 1), (Format-WOSensor $c.PowerW ' W' 1), (Format-WOSensor $c.ApuPowerW ' W')))
    [void]$lines.Add(("       fonte temp: {0}" -f $(if ($c.TempSource) { $c.TempSource } else { 'N/A (instale/ative o HWiNFO para sensores da CPU)' })))
    foreach ($g in $Sample.Gpus) {
        $thr = @(); if ($g.ThermalThrottle) { $thr += 'TÉRMICO' }; if ($g.PowerThrottle) { $thr += 'ENERGIA' }
        [void]$lines.Add(("  GPU  {0} [{1}]" -f $g.Name, $g.Source))
        [void]$lines.Add(("       uso {0,6}  core {1,9}  VRAM clk {2,9}  temp {3,7}  hotspot {4,7}  VRAM {5,7}" -f (Format-WOSensor $g.UsagePct '%'), (Format-WOSensor $g.CoreMHz ' MHz'), (Format-WOSensor $g.MemMHz ' MHz'), (Format-WOSensor $g.TempC ' °C'), (Format-WOSensor $g.HotspotC ' °C'), (Format-WOSensor $g.VramTempC ' °C')))
        [void]$lines.Add(("       potência {0,8} / limite {1,7}  ventoinha {2,5} {3,9}  VRAM {4} / {5}  {6}" -f (Format-WOSensor $g.PowerW ' W' 1), (Format-WOSensor $g.PowerLimitW ' W'), (Format-WOSensor $g.FanPct '%'), (Format-WOSensor $g.FanRpm ' RPM'), (Format-WOSensor $g.VramUsedMB ' MB'), (Format-WOSensor $g.VramTotalMB ' MB'), $(if ($thr) { '[' + ($thr -join '+') + ']' } elseif ($g.ThrottleRaw) { "throttle $($g.ThrottleRaw)" } else { '' })))
    }
    [void]$lines.Add(("  RAM  {0} / {1}" -f (Format-WOSensor $Sample.RamUsedGB ' GB' 1), (Format-WOSensor $Sample.RamTotalGB ' GB' 1)))
    $fanText = if ($Sample.Fans.Count) { ($Sample.Fans | Select-Object -First 4 | ForEach-Object { "{0}: {1:N0} RPM" -f ($_.Name -replace '^.*/\s*', ''), $_.Rpm }) -join ' | ' } else { 'N/A (sem fonte; HWiNFO necessário para ventoinhas da placa)' }
    [void]$lines.Add("  FANS $fanText")
    [void]$lines.Add(("  FPS  {0,7}  frametime {1,9}  p99 {2,9}" -f (Format-WOSensor $Sample.Fps '' 1), (Format-WOSensor $Sample.FrametimeMs ' ms' 2), (Format-WOSensor $Sample.FrametimeP99Ms ' ms' 2)))
    [void]$lines.Add('  ' + ('-' * 74))
    if ($Warnings.Count -eq 0) { [void]$lines.Add('  Watchdog: dentro dos limites.') } else { foreach ($w in $Warnings) { [void]$lines.Add("  ! $w") } }
    return $lines.ToArray()
}

function Show-WOHardwareMonitor {
    param([int] $IntervalMs = 1000, [int] $DurationSec = 0, [string] $CsvPath, [string] $JsonPath, [string] $FpsProcess)
    foreach ($b in 'NVML', 'ADL') { [void](Import-WONativeBridge -Name $b) }
    if ($FpsProcess) { [void](Start-WOPresentMonLive -ProcessName $FpsProcess) }
    $limits = Get-WOHardwareLimits
    $history = New-Object System.Collections.ArrayList
    $interactive = $true
    try { $interactive = -not [Console]::IsOutputRedirected -and -not [Console]::IsInputRedirected } catch { $interactive = $false }
    $start = Get-Date
    try {
        if ($interactive) { Clear-Host }
        while ($true) {
            $sample = Get-WOSensorSample
            $check = Test-WOWatchdogSample -Sample $sample -Limits $limits
            $lines = Get-WOMonitorLines -Sample $sample -Warnings $check.Messages
            if ($interactive) {
                [Console]::SetCursorPosition(0, 0)
                $width = [Math]::Max(80, [Console]::WindowWidth - 1)
                foreach ($l in $lines) { Write-Host ($l.PadRight($width).Substring(0, $width)) }
                for ($k = 0; $k -lt 3; $k++) { Write-Host (' ' * $width) }
            } else { $lines | ForEach-Object { Write-Host $_ } }
            $flat = ConvertTo-WOFlatSample -Sample $sample
            if ($CsvPath) { $flat | Export-Csv -LiteralPath $CsvPath -Append -NoTypeInformation -Encoding UTF8 -Force }
            [void]$history.Add($flat)
            if ($DurationSec -gt 0 -and ((Get-Date) - $start).TotalSeconds -ge $DurationSec) { break }
            $deadline = (Get-Date).AddMilliseconds($IntervalMs)
            $quit = $false
            while ((Get-Date) -lt $deadline) {
                if ($interactive -and [Console]::KeyAvailable) { $key = [Console]::ReadKey($true); if ($key.Key -eq 'Q' -or $key.Key -eq 'Escape') { $quit = $true; break } }
                Start-Sleep -Milliseconds 50
            }
            if ($quit) { break }
        }
    } finally {
        Stop-WOPresentMonLive
        if ($JsonPath) { Write-WOJsonFile -Path $JsonPath -Object @($history) }
    }
    Write-Host ''
    if ($CsvPath) { Write-Host "  CSV:  $CsvPath" -ForegroundColor DarkGray }
    if ($JsonPath) { Write-Host "  JSON: $JsonPath" -ForegroundColor DarkGray }
    return $history.Count
}

function Start-WOMonitorMenu {
    Write-WOHeader 'Hardware Monitor - tempo real'
    $iv = Read-WOInput -Prompt 'Intervalo de atualização em ms (ENTER = 1000):'
    $interval = if ($iv -match '^\d+$' -and [int]$iv -ge 250) { [int]$iv } else { 1000 }
    $exp = Read-WOInput -Prompt 'Exportar? [C]SV, [J]SON, [A]mbos, ENTER = não:'
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $dir = Join-Path $global:WO.Root 'benchmarks'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $csv = if ($exp -match '^[CcAa]') { Join-Path $dir "monitor_$stamp.csv" } else { $null }
    $json = if ($exp -match '^[JjAa]') { Join-Path $dir "monitor_$stamp.json" } else { $null }
    $proc = Read-WOInput -Prompt 'Processo do jogo para FPS via PresentMon (ex.: cs2.exe; ENTER = sem FPS):'
    [void](Show-WOHardwareMonitor -IntervalMs $interval -CsvPath $csv -JsonPath $json -FpsProcess $proc)
}

function Get-WOSensorCapabilities {
    param($Hardware)
    $caps = @()
    $hwiOk = (Import-WONativeBridge -Name HWiNFO) -and [WOWin32.HWiNFO.SharedMemory]::IsAvailable()
    $pi = Get-WOCim -ClassName Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'"
    $caps += New-WOCapability -Component 'Sensores' -Feature 'Uso e frequência efetiva da CPU' -Support $(if ($pi) { 'READ ONLY' } else { 'UNSUPPORTED' }) -Interface 'Contadores Processor Information (Windows)'
    $caps += New-WOCapability -Component 'Sensores' -Feature 'Throttling da CPU (% limite de desempenho)' -Support $(if ($pi) { 'READ ONLY' } else { 'UNSUPPORTED' }) -Interface 'Processor Information: % Performance Limit / Limit Flags'
    $adlCpu = Get-WOAdlCpuSample
    $cpuTemp = if ($hwiOk) { 'READ ONLY' } elseif ($adlCpu -and $null -ne $adlCpu.TempC) { 'READ ONLY' } else { 'EXTERNAL TOOL REQUIRED' }
    $caps += New-WOCapability -Component 'Sensores' -Feature 'Temperatura da CPU' -Support $cpuTemp -Interface $(if ($hwiOk) { 'HWiNFO (memória compartilhada)' } elseif ($cpuTemp -eq 'READ ONLY') { 'AMD ADL (APU)' } else { 'HWiNFO com "Shared Memory Support"' }) -Detail 'O Windows não expõe a temperatura do núcleo sem driver; não usamos drivers de acesso direto.'
    $em = @(Get-WOCim -ClassName Win32_PerfFormattedData_Counters_EnergyMeter | Where-Object { $_ })
    $cpuPow = if ($hwiOk -or $em.Count) { 'READ ONLY' } else { 'EXTERNAL TOOL REQUIRED' }
    $caps += New-WOCapability -Component 'Sensores' -Feature 'Consumo da CPU' -Support $cpuPow -Interface $(if ($hwiOk) { 'HWiNFO' } elseif ($em.Count) { 'Energy Meter (Windows)' } else { 'HWiNFO' }) -Detail $(if ($adlCpu -and $adlCpu.ApuPowerW) { 'Potência total do APU (CPU+GPU) disponível via ADL.' } else { '' })
    $caps += New-WOCapability -Component 'Sensores' -Feature 'Ventoinhas da placa-mãe/CPU (RPM)' -Support $(if ($hwiOk) { 'READ ONLY' } else { 'EXTERNAL TOOL REQUIRED' }) -Interface 'HWiNFO'
    $pm = Get-WOExternalTool -Name 'PresentMon'
    $caps += New-WOCapability -Component 'Sensores' -Feature 'FPS e frametime em tempo real' -Support $(if ($pm -and $pm.Path) { 'READ ONLY' } else { 'EXTERNAL TOOL REQUIRED' }) -Interface 'PresentMon (Intel, código aberto)'
    return $caps
}
