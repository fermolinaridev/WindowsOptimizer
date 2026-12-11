#requires -Version 5.1
<#
.SYNOPSIS
    Diagnóstico (snapshots do sistema) e análise de capturas de frametime (PresentMon / CapFrameX).

.DESCRIPTION
    Regra fundamental: apenas dados MEDIDOS são apresentados. Não há estimativas de ganho de FPS.

    Snapshot: RAM, CPU em repouso, processos, serviços, inicialização, espaço livre, latência/jitter/
    perda e energia. Salvo em logs\snapshots\snapshot_*.json para comparação antes/depois.

    Capturas suportadas:
      - PresentMon 1.x CSV (MsBetweenPresents), PresentMon 2.x CSV (FrameTime, GPUBusy, ...)
      - CapFrameX: CSV exportado (MsBetweenPresents) e arquivo de captura JSON (Runs[].CaptureData).
    Métricas (definições documentadas no README):
      FPS médio = quadros / tempo total
      1% / 0,1% low = FPS equivalente à MÉDIA dos 1% / 0,1% piores frametimes
      P1 / P0,1 = FPS equivalente aos percentis 99 / 99,9 do frametime
      Stutter = quadros com frametime > 2,5 x mediana (fator configurável em settings.json)
#>

# ---------------------------------------------------------------------------
# Snapshot do sistema
# ---------------------------------------------------------------------------
function New-WOSnapshot {
    param([string] $Label = 'diagnostico', [switch] $SkipNetwork)
    $hw = Get-WOHardwareInfo
    Write-Host '  Coletando métricas (aguardando 3 s de estabilização; CPU em repouso: 10 amostras de 1 s)...' -ForegroundColor DarkGray
    Start-Sleep -Seconds 3   # evita medir o próprio carregamento da ferramenta
    $cpu = Measure-WOCpuUsage -Samples 10
    $mem = Get-WOMemoryStatus
    $sysVol = Get-Volume -DriveLetter ($env:SystemDrive.TrimEnd(':')) -ErrorAction SilentlyContinue
    $services = @(Get-Service -ErrorAction SilentlyContinue)
    $startup = @(Get-WOStartupItems)
    $active = Get-WOActivePowerScheme
    $plan = Get-WOPowerSchemes | Where-Object { $_.Guid -eq $active } | Select-Object -First 1
    $net = $null
    if (-not $SkipNetwork) { $net = Invoke-WONetworkDiagnostics -Count ([int](Get-WOSetting -Name 'SnapshotPingCount' -Default 20)) -Quiet }

    $snap = [ordered]@{
        Type             = 'SystemSnapshot'
        Label            = $Label
        Time             = (Get-Date).ToString('o')
        Computer         = $env:COMPUTERNAME
        OSBuild          = "$($hw.OS.Build).$($hw.OS.UBR)"
        UptimeHours      = if ($hw.OS.LastBoot) { [math]::Round(((Get-Date) - $hw.OS.LastBoot).TotalHours, 1) } else { $null }
        RamTotalGB       = [math]::Round($mem.TotalMB / 1KB, 2)
        RamUsedGB        = [math]::Round($mem.UsedMB / 1KB, 2)
        RamAvailableGB   = [math]::Round($mem.AvailableMB / 1KB, 2)
        CommitPercent    = $mem.CommitPercent
        CpuIdleAvg       = if ($cpu) { [math]::Round($cpu.Mean, 2) } else { $null }
        CpuIdleStdDev    = if ($cpu) { [math]::Round($cpu.StdDev, 2) } else { $null }
        CpuIdleMax       = if ($cpu) { [math]::Round($cpu.Max, 2) } else { $null }
        ProcessCount     = @(Get-Process -ErrorAction SilentlyContinue).Count
        ServicesRunning  = @($services | Where-Object { $_.Status -eq 'Running' }).Count
        StartupEnabled   = @($startup | Where-Object { $_.Enabled }).Count
        StartupTotal     = $startup.Count
        SystemDriveFreeGB = if ($sysVol) { [math]::Round($sysVol.SizeRemaining / 1GB, 2) } else { $null }
        SystemDriveFreePct = if ($sysVol -and $sysVol.Size) { [math]::Round($sysVol.SizeRemaining / $sysVol.Size * 100, 1) } else { $null }
        PowerPlan        = if ($plan) { $plan.Name } else { $active }
        PowerPlanGuid    = $active
        GameMode         = ((Get-WORegistryValue 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled') -ne 0)
        Hags             = (Get-WORegistryValue 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode')
        Network          = if ($net) { @($net.Ping | ForEach-Object { [ordered]@{ Label = $_.Label; Target = $_.Target; AvgMs = $_.AvgMs; JitterMs = $_.JitterMs; LossPercent = $_.LossPercent; MaxMs = $_.MaxMs } }) } else { @() }
    }
    $file = Join-Path $global:WO.SnapshotDir ("snapshot_{0}_{1}.json" -f (Get-Date -Format 'yyyyMMdd_HHmmss'), ($Label -replace '[^\w\-]', '_'))
    Write-WOJsonFile -Path $file -Object $snap
    Write-WOLog -Level INFO -Message "Snapshot salvo: $file"
    return [pscustomobject]@{ Path = $file; Data = $snap }
}

function Show-WOSnapshot {
    param([Parameter(Mandatory)] $Snapshot)
    $s = $Snapshot
    Write-WOSection "Métricas medidas ($($s.Label), $($s.Time))"
    Write-WOKeyValue 'RAM em uso / disponível' ("{0} GB / {1} GB (total {2} GB)" -f $s.RamUsedGB, $s.RamAvailableGB, $s.RamTotalGB)
    Write-WOKeyValue 'Memória comprometida' "$($s.CommitPercent)%"
    Write-WOKeyValue 'CPU em repouso (média ± desvio)' ("{0}% ± {1} (máx {2}%)" -f $s.CpuIdleAvg, $s.CpuIdleStdDev, $s.CpuIdleMax)
    Write-WOKeyValue 'Processos' $s.ProcessCount
    Write-WOKeyValue 'Serviços em execução' $s.ServicesRunning
    Write-WOKeyValue 'Inicialização (ativos/total)' ("{0}/{1}" -f $s.StartupEnabled, $s.StartupTotal)
    Write-WOKeyValue "Livre em $env:SystemDrive" ("{0} GB ({1}%)" -f $s.SystemDriveFreeGB, $s.SystemDriveFreePct)
    Write-WOKeyValue 'Plano de energia' $s.PowerPlan
    Write-WOKeyValue 'Tempo ligado' "$($s.UptimeHours) h"
    foreach ($n in @($s.Network)) { Write-WOKeyValue "Rede: $($n.Label)" ("média {0} ms | jitter {1} ms | perda {2}%" -f $n.AvgMs, $n.JitterMs, $n.LossPercent) }
}

function Get-WOSnapshots {
    if (-not (Test-Path -LiteralPath $global:WO.SnapshotDir)) { return @() }
    $list = @()
    foreach ($f in Get-ChildItem -LiteralPath $global:WO.SnapshotDir -Filter '*.json' | Sort-Object Name -Descending) {
        try { $d = Read-WOJsonFile -Path $f.FullName; if ($d) { $list += [pscustomobject]@{ Path = $f.FullName; Name = $f.Name; Type = $d.Type; Label = $d.Label; Time = $d.Time; Data = $d } } } catch { }
    }
    return $list
}

function Compare-WOSnapshots {
    param([Parameter(Mandatory)] $Before, [Parameter(Mandatory)] $After)
    $b = $Before; $a = $After
    Write-WOSection "Comparação: '$($b.Label)' ($($b.Time)) x '$($a.Label)' ($($a.Time))"
    Write-Host ('  {0,-32} {1,16} {2,16} {3,14}' -f 'Métrica', 'Antes', 'Depois', 'Diferença') -ForegroundColor DarkGray
    $rows = @(
        @{ L = 'RAM em uso (GB)'; K = 'RamUsedGB'; Lower = $true },
        @{ L = 'Memória comprometida (%)'; K = 'CommitPercent'; Lower = $true },
        @{ L = 'CPU em repouso (%)'; K = 'CpuIdleAvg'; Lower = $true },
        @{ L = 'Processos'; K = 'ProcessCount'; Lower = $true },
        @{ L = 'Serviços em execução'; K = 'ServicesRunning'; Lower = $true },
        @{ L = 'Inicialização ativos'; K = 'StartupEnabled'; Lower = $true },
        @{ L = "Livre em $env:SystemDrive (GB)"; K = 'SystemDriveFreeGB'; Lower = $false }
    )
    foreach ($r in $rows) {
        $vb = $b[$r.K]; $va = $a[$r.K]
        $diff = if ($null -ne $vb -and $null -ne $va) { [math]::Round([double]$va - [double]$vb, 2) } else { $null }
        $color = if ($null -eq $diff -or $diff -eq 0) { 'Gray' } elseif (($diff -lt 0) -eq $r.Lower) { 'Green' } else { 'Yellow' }
        Write-Host ('  {0,-32} {1,16} {2,16} {3,14}' -f $r.L, $vb, $va, $(if ($null -ne $diff) { '{0:+0.##;-0.##;0}' -f $diff } else { '-' })) -ForegroundColor $color
    }
    Write-Host ('  {0,-32} {1,16} {2,16}' -f 'Plano de energia', $b.PowerPlan, $a.PowerPlan) -ForegroundColor Gray
    foreach ($nb in @($b.Network)) {
        $na = @($a.Network) | Where-Object { $_.Target -eq $nb.Target } | Select-Object -First 1
        if ($na) {
            Write-Host ('  {0,-32} {1,16} {2,16}' -f "Latência $($nb.Label) (ms)", $nb.AvgMs, $na.AvgMs) -ForegroundColor Gray
            Write-Host ('  {0,-32} {1,16} {2,16}' -f "Jitter $($nb.Label) (ms)", $nb.JitterMs, $na.JitterMs) -ForegroundColor Gray
            Write-Host ('  {0,-32} {1,16} {2,16}' -f "Perda $($nb.Label) (%)", $nb.LossPercent, $na.LossPercent) -ForegroundColor Gray
        }
    }
    Write-Host ''
    Write-Host ("  Observações: métricas em repouso variam entre medições (desvio da CPU: {0} / {1}). Compare snapshots" -f $b.CpuIdleStdDev, $a.CpuIdleStdDev) -ForegroundColor DarkGray
    Write-Host '  feitos em condições semelhantes (mesmo tempo após o boot, mesmos programas abertos). Para FPS, use capturas.' -ForegroundColor DarkGray
}

# ---------------------------------------------------------------------------
# Capturas de frametime
# ---------------------------------------------------------------------------
function Split-WOCsvLine {
    <# Divisão de CSV simples com suporte a campos entre aspas. #>
    param([string] $Line)
    if ($Line.IndexOf('"') -lt 0) { return $Line.Split(',') }
    $fields = New-Object System.Collections.Generic.List[string]
    $sb = New-Object System.Text.StringBuilder
    $inQuotes = $false
    foreach ($ch in $Line.ToCharArray()) {
        if ($ch -eq '"') { $inQuotes = -not $inQuotes }
        elseif ($ch -eq ',' -and -not $inQuotes) { $fields.Add($sb.ToString()); [void]$sb.Clear() }
        else { [void]$sb.Append($ch) }
    }
    $fields.Add($sb.ToString())
    return $fields.ToArray()
}

function Import-WOFrametimeCapture {
    <# Lê uma captura e retorna frametimes (ms) e, se disponível, tempo de GPU ocupada por quadro. #>
    param([Parameter(Mandatory)] [string] $Path, [string] $Application)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Arquivo não encontrado: $Path" }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $ext = [IO.Path]::GetExtension($Path).ToLowerInvariant()

    if ($ext -eq '.json') {
        $j = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
        $runs = @($j.Runs)
        if ($runs.Count -eq 0 -or -not $runs[0].CaptureData) { throw 'JSON não reconhecido (esperado arquivo de captura do CapFrameX com Runs[].CaptureData).' }
        $ft = New-Object System.Collections.Generic.List[double]
        foreach ($r in $runs) { foreach ($v in @($r.CaptureData.MsBetweenPresents)) { $ft.Add([double]$v) } }
        $app = if ($j.Info -and $j.Info.ProcessName) { $j.Info.ProcessName } else { [IO.Path]::GetFileNameWithoutExtension($Path) }
        return [pscustomobject]@{ Source = 'CapFrameX (JSON)'; File = $Path; Application = $app; FrameTimes = $ft.ToArray(); GpuBusy = @(); Column = 'MsBetweenPresents' }
    }

    $reader = New-Object System.IO.StreamReader($Path)
    try {
        $header = $null
        while (-not $reader.EndOfStream) {
            $line = $reader.ReadLine()
            if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('//') -or $line.StartsWith('#')) { continue }
            $header = Split-WOCsvLine $line
            break
        }
        if (-not $header) { throw 'CSV vazio.' }
        $idx = @{}
        for ($i = 0; $i -lt $header.Length; $i++) { $idx[$header[$i].Trim()] = $i }
        $ftCol = @('MsBetweenPresents', 'msBetweenPresents', 'FrameTime', 'Frametime', 'MsBetweenAppStart') | Where-Object { $idx.ContainsKey($_) } | Select-Object -First 1
        if (-not $ftCol) { throw "Coluna de frametime não encontrada. Colunas: $($header -join ', ')" }
        $gpuCol = @('GPUBusy', 'MsGPUBusy', 'msGPUActive', 'MsGPUActive') | Where-Object { $idx.ContainsKey($_) } | Select-Object -First 1
        $appCol = @('Application', 'ProcessName') | Where-Object { $idx.ContainsKey($_) } | Select-Object -First 1
        $iFt = $idx[$ftCol]; $iGpu = if ($gpuCol) { $idx[$gpuCol] } else { -1 }; $iApp = if ($appCol) { $idx[$appCol] } else { -1 }

        $perApp = @{}
        while (-not $reader.EndOfStream) {
            $line = $reader.ReadLine()
            if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('//')) { continue }
            $f = Split-WOCsvLine $line
            if ($f.Length -le $iFt) { continue }
            $v = 0.0
            if (-not [double]::TryParse($f[$iFt], [Globalization.NumberStyles]::Float, $inv, [ref]$v)) { continue }
            if ($v -le 0) { continue }
            $app = if ($iApp -ge 0 -and $f.Length -gt $iApp) { $f[$iApp] } else { '(captura)' }
            if (-not $perApp.ContainsKey($app)) { $perApp[$app] = @{ Ft = (New-Object System.Collections.Generic.List[double]); Gpu = (New-Object System.Collections.Generic.List[double]) } }
            $perApp[$app].Ft.Add($v)
            if ($iGpu -ge 0 -and $f.Length -gt $iGpu) {
                $g = 0.0
                if ([double]::TryParse($f[$iGpu], [Globalization.NumberStyles]::Float, $inv, [ref]$g)) { $perApp[$app].Gpu.Add($g) }
            }
        }
    } finally { $reader.Dispose() }
    if ($perApp.Count -eq 0) { throw 'Nenhum quadro válido encontrado.' }
    $chosen = if ($Application -and $perApp.ContainsKey($Application)) { $Application } else { ($perApp.GetEnumerator() | Sort-Object { $_.Value.Ft.Count } -Descending | Select-Object -First 1).Key }
    $src = if ($ftCol -eq 'FrameTime') { 'PresentMon 2.x (CSV)' } else { 'PresentMon/CapFrameX (CSV)' }
    return [pscustomobject]@{ Source = $src; File = $Path; Application = $chosen; FrameTimes = $perApp[$chosen].Ft.ToArray(); GpuBusy = $perApp[$chosen].Gpu.ToArray(); Column = $ftCol; OtherApplications = @($perApp.Keys | Where-Object { $_ -ne $chosen }) }
}

function Get-WOFrametimeMetrics {
    <# Calcula métricas a partir de frametimes em ms. Retorna $null se não houver dados suficientes. #>
    param([Parameter(Mandatory)] [double[]] $FrameTimes, [double[]] $GpuBusy = @(), [double] $StutterFactor = 0)
    if ($StutterFactor -le 0) { $StutterFactor = [double](Get-WOSetting -Name 'StutterFactor' -Default 2.5) }
    $n = $FrameTimes.Count
    if ($n -lt 10) { return $null }
    $sorted = [double[]]($FrameTimes.Clone()); [Array]::Sort($sorted)
    $total = 0.0; foreach ($v in $FrameTimes) { $total += $v }
    $mean = $total / $n
    $sq = 0.0; foreach ($v in $FrameTimes) { $sq += ($v - $mean) * ($v - $mean) }
    $median = Get-WOPercentile -SortedValues $sorted -Percentile 50
    $p99 = Get-WOPercentile -SortedValues $sorted -Percentile 99
    $p999 = Get-WOPercentile -SortedValues $sorted -Percentile 99.9

    $worstAvg = {
        param([double] $fraction)
        $k = [math]::Max(1, [int][math]::Floor($n * $fraction))
        $s = 0.0
        for ($i = $n - $k; $i -lt $n; $i++) { $s += $sorted[$i] }
        return ($s / $k)
    }
    $low1 = & $worstAvg 0.01
    $low01 = & $worstAvg 0.001

    $threshold = $median * $StutterFactor
    $stutters = 0; $stutterTime = 0.0
    foreach ($v in $FrameTimes) { if ($v -gt $threshold) { $stutters++; $stutterTime += $v } }

    $bound = $null; $gpuRatio = $null
    $g = @($GpuBusy | Where-Object { $_ -gt 0 })
    if ($g.Count -ge [math]::Min(10, $n)) {
        $gs = [double[]]$g; [Array]::Sort($gs)
        $gpuRatio = [math]::Round((Get-WOPercentile -SortedValues $gs -Percentile 50) / $median, 3)
        $bound = if ($gpuRatio -ge 0.9) { 'GPU-bound' } elseif ($gpuRatio -le 0.75) { 'CPU/sistema-bound' } else { 'Misto' }
    }

    return [pscustomobject]@{
        Frames          = $n
        DurationSec     = [math]::Round($total / 1000, 2)
        AvgFps          = [math]::Round($n / ($total / 1000), 2)
        Low1Fps         = [math]::Round(1000 / $low1, 2)
        Low01Fps        = [math]::Round(1000 / $low01, 2)
        P1Fps           = [math]::Round(1000 / $p99, 2)
        P01Fps          = [math]::Round(1000 / $p999, 2)
        FrametimeAvgMs  = [math]::Round($mean, 3)
        FrametimeMedMs  = [math]::Round($median, 3)
        FrametimeP99Ms  = [math]::Round($p99, 3)
        FrametimeP999Ms = [math]::Round($p999, 3)
        FrametimeMaxMs  = [math]::Round($sorted[$n - 1], 3)
        FrametimeStdMs  = [math]::Round([math]::Sqrt($sq / [math]::Max(1, $n - 1)), 3)
        StutterThresholdMs = [math]::Round($threshold, 2)
        StutterCount    = $stutters
        StutterPercentFrames = [math]::Round($stutters / $n * 100, 3)
        StutterPercentTime   = [math]::Round($stutterTime / $total * 100, 3)
        GpuBusyRatio    = $gpuRatio
        Bound           = $bound
    }
}

function Show-WOFrametimeMetrics {
    param([Parameter(Mandatory)] $Capture, [Parameter(Mandatory)] $Metrics)
    $m = $Metrics
    Write-WOSection "Captura: $($Capture.Application) [$($Capture.Source)]"
    Write-WOKeyValue 'Arquivo' $Capture.File
    Write-WOKeyValue 'Quadros / duração' ("{0} / {1} s" -f $m.Frames, $m.DurationSec)
    Write-WOKeyValue 'FPS médio' $m.AvgFps -Color White
    Write-WOKeyValue '1% low (média do pior 1%)' $m.Low1Fps -Color White
    Write-WOKeyValue '0,1% low (média do pior 0,1%)' $m.Low01Fps -Color White
    Write-WOKeyValue 'P1 / P0,1 (percentil)' ("{0} / {1} FPS" -f $m.P1Fps, $m.P01Fps)
    Write-WOKeyValue 'Frametime méd./mediana' ("{0} / {1} ms" -f $m.FrametimeAvgMs, $m.FrametimeMedMs)
    Write-WOKeyValue 'Frametime p99 / p99,9 / máx' ("{0} / {1} / {2} ms" -f $m.FrametimeP99Ms, $m.FrametimeP999Ms, $m.FrametimeMaxMs)
    Write-WOKeyValue 'Desvio padrão do frametime' ("{0} ms" -f $m.FrametimeStdMs)
    Write-WOKeyValue 'Stutters (> limiar)' ("{0} quadros ({1}% dos quadros, {2}% do tempo); limiar {3} ms" -f $m.StutterCount, $m.StutterPercentFrames, $m.StutterPercentTime, $m.StutterThresholdMs) -Color $(if ($m.StutterPercentTime -gt 1) { 'Yellow' } else { 'Gray' })
    if ($m.Bound) { Write-WOKeyValue 'Gargalo (GPUBusy/frametime)' ("{0} (razão {1})" -f $m.Bound, $m.GpuBusyRatio) -Color Cyan }
    if ($m.Frames -lt 1000) { Write-WOStatus -Status WARNING -Message 'Captura curta (< 1000 quadros): 1%/0,1% lows têm baixa confiabilidade estatística.' -NoRecord }
    if ($Capture.PSObject.Properties['OtherApplications'] -and @($Capture.OtherApplications).Count -gt 0) { Write-Host "  Outros processos no arquivo (ignorados): $(@($Capture.OtherApplications) -join ', ')" -ForegroundColor DarkGray }
}

function Save-WOCaptureResult {
    param([Parameter(Mandatory)] $Capture, [Parameter(Mandatory)] $Metrics, [string] $Label = '')
    $obj = [ordered]@{ Type = 'FrametimeCapture'; Label = $Label; Time = (Get-Date).ToString('o'); Application = $Capture.Application; Source = $Capture.Source; File = $Capture.File; Metrics = $Metrics }
    $file = Join-Path $global:WO.SnapshotDir ("capture_{0}_{1}.json" -f (Get-Date -Format 'yyyyMMdd_HHmmss'), ($Label -replace '[^\w\-]', '_'))
    Write-WOJsonFile -Path $file -Object $obj
    return $file
}

function Compare-WOFrametimeMetrics {
    param([Parameter(Mandatory)] $Before, [Parameter(Mandatory)] $After, [string] $LabelBefore = 'Antes', [string] $LabelAfter = 'Depois')
    Write-WOSection "Comparação de capturas: $LabelBefore x $LabelAfter (valores medidos)"
    Write-Host ('  {0,-30} {1,14} {2,14} {3,12}' -f 'Métrica', $LabelBefore, $LabelAfter, 'Diferença') -ForegroundColor DarkGray
    $rows = @(
        @{ L = 'FPS médio'; K = 'AvgFps'; Higher = $true }, @{ L = '1% low (FPS)'; K = 'Low1Fps'; Higher = $true },
        @{ L = '0,1% low (FPS)'; K = 'Low01Fps'; Higher = $true }, @{ L = 'P1 (FPS)'; K = 'P1Fps'; Higher = $true },
        @{ L = 'Frametime médio (ms)'; K = 'FrametimeAvgMs'; Higher = $false }, @{ L = 'Frametime p99 (ms)'; K = 'FrametimeP99Ms'; Higher = $false },
        @{ L = 'Frametime p99,9 (ms)'; K = 'FrametimeP999Ms'; Higher = $false }, @{ L = 'Desvio do frametime (ms)'; K = 'FrametimeStdMs'; Higher = $false },
        @{ L = 'Stutter (% do tempo)'; K = 'StutterPercentTime'; Higher = $false }, @{ L = 'Quadros capturados'; K = 'Frames'; Higher = $null }
    )
    foreach ($r in $rows) {
        $vb = [double]$Before.($r.K); $va = [double]$After.($r.K)
        $d = [math]::Round($va - $vb, 3)
        $color = if ($null -eq $r.Higher -or $d -eq 0) { 'Gray' } elseif (($d -gt 0) -eq $r.Higher) { 'Green' } else { 'Yellow' }
        Write-Host ('  {0,-30} {1,14} {2,14} {3,12}' -f $r.L, $vb, $va, ('{0:+0.###;-0.###;0}' -f $d)) -ForegroundColor $color
    }
    if ($Before.DurationSec -gt 0 -and [math]::Abs($After.DurationSec - $Before.DurationSec) / $Before.DurationSec -gt 0.2) {
        Write-WOStatus -Status WARNING -Message 'Durações diferem mais de 20%: a comparação é menos confiável.' -NoRecord
    }
    Write-Host '  Para conclusões confiáveis: mesma cena/rota, mesmas configurações do jogo e 3+ capturas de cada lado.' -ForegroundColor DarkGray
}

function Show-WOCompareMenu {
    while ($true) {
        Write-WOHeader 'Comparar resultados'
        Write-Host '  [1] Novo snapshot do sistema (diagnóstico rápido medido)' -ForegroundColor Gray
        Write-Host '  [2] Comparar dois snapshots do sistema' -ForegroundColor Gray
        Write-Host '  [3] Importar captura PresentMon/CapFrameX e analisar' -ForegroundColor Gray
        Write-Host '  [4] Comparar duas capturas (antes x depois)' -ForegroundColor Gray
        Write-Host '  [0] Voltar' -ForegroundColor Gray
        switch (Read-WOInput -Prompt 'Escolha:') {
            '1' {
                $label = Read-WOInput -Prompt 'Rótulo do snapshot (ex.: antes, depois):'
                if (-not $label) { $label = 'manual' }
                $s = New-WOSnapshot -Label $label
                Show-WOSnapshot -Snapshot $s.Data
                Write-Host "  Salvo em: $($s.Path)" -ForegroundColor DarkGray
                Wait-WOKey
            }
            '2' {
                $snaps = @(Get-WOSnapshots | Where-Object { $_.Type -eq 'SystemSnapshot' })
                if ($snaps.Count -lt 2) { Write-WOStatus -Status SKIPPED -Message 'São necessários pelo menos dois snapshots.' -NoRecord; Wait-WOKey; continue }
                $pair = Select-WOTwoItems -Items $snaps
                if ($pair) { Compare-WOSnapshots -Before $pair[0].Data -After $pair[1].Data }
                Wait-WOKey
            }
            '3' {
                $path = (Read-WOInput -Prompt 'Caminho do arquivo .csv/.json:').Trim('"')
                if (-not $path) { continue }
                try {
                    $cap = Import-WOFrametimeCapture -Path $path
                    $m = Get-WOFrametimeMetrics -FrameTimes $cap.FrameTimes -GpuBusy $cap.GpuBusy
                    if (-not $m) { throw 'Quadros insuficientes (mínimo 10).' }
                    Show-WOFrametimeMetrics -Capture $cap -Metrics $m
                    $label = Read-WOInput -Prompt 'Rótulo para salvar (ENTER = não salvar):'
                    if ($label) { Write-Host "  Salvo em: $(Save-WOCaptureResult -Capture $cap -Metrics $m -Label $label)" -ForegroundColor DarkGray }
                } catch { Write-WOStatus -Status ERROR -Message "Falha ao importar: $($_.Exception.Message)" -NoRecord }
                Wait-WOKey
            }
            '4' {
                $caps = @(Get-WOSnapshots | Where-Object { $_.Type -eq 'FrametimeCapture' })
                if ($caps.Count -lt 2) {
                    Write-Host '  Menos de duas capturas salvas. Informe dois arquivos diretamente.' -ForegroundColor DarkGray
                    $p1 = (Read-WOInput -Prompt 'Arquivo ANTES:').Trim('"'); $p2 = (Read-WOInput -Prompt 'Arquivo DEPOIS:').Trim('"')
                    try {
                        $c1 = Import-WOFrametimeCapture -Path $p1; $c2 = Import-WOFrametimeCapture -Path $p2
                        $m1 = Get-WOFrametimeMetrics -FrameTimes $c1.FrameTimes -GpuBusy $c1.GpuBusy
                        $m2 = Get-WOFrametimeMetrics -FrameTimes $c2.FrameTimes -GpuBusy $c2.GpuBusy
                        Compare-WOFrametimeMetrics -Before $m1 -After $m2
                    } catch { Write-WOStatus -Status ERROR -Message $_.Exception.Message -NoRecord }
                } else {
                    $pair = Select-WOTwoItems -Items $caps
                    if ($pair) { Compare-WOFrametimeMetrics -Before $pair[0].Data.Metrics -After $pair[1].Data.Metrics -LabelBefore $pair[0].Label -LabelAfter $pair[1].Label }
                }
                Wait-WOKey
            }
            default { return }
        }
    }
}

function Select-WOTwoItems {
    param([Parameter(Mandatory)] [object[]] $Items)
    $i = 0
    foreach ($it in $Items) { $i++; Write-Host ('  [{0,2}] {1,-28} {2}' -f $i, $it.Label, $it.Time) -ForegroundColor Gray }
    $a = Read-WOInput -Prompt 'Número do ANTES:'; $b = Read-WOInput -Prompt 'Número do DEPOIS:'
    if ($a -match '^\d+$' -and $b -match '^\d+$' -and [int]$a -ge 1 -and [int]$b -ge 1 -and [int]$a -le $Items.Count -and [int]$b -le $Items.Count) { return @($Items[[int]$a - 1], $Items[[int]$b - 1]) }
    Write-WOStatus -Status WARNING -Message 'Seleção inválida.' -NoRecord
    return $null
}
