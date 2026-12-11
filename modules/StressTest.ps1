#requires -Version 5.1
<#
.SYNOPSIS
    Stress Test Engine: testes internos com verificação de resultados, integração opcional com
    ferramentas externas confiáveis, limites térmicos com interrupção automática e comparação de benchmarks.

.DESCRIPTION
    Internos (sem dependências): CPU (cálculo verificado por thread), RAM (padrões), térmico e estabilidade.
    Externos (opcionais, nunca baixados pela ferramenta): OCCT, Cinebench, FurMark, Prime95,
    Superposition, PresentMon, CapFrameX - ver config\stress-tools.json.
    Cargas extremas simultâneas (CPU + GPU) nunca são o padrão: exigem confirmação explícita.
    Todos os testes rodam sob o watchdog (limites em config\hardware-limits.json) e consultam
    eventos WHEA/TDR/Xid/Kernel-Power antes, durante e depois.
#>

# ---------------------------------------------------------------------------
# Ferramentas externas
# ---------------------------------------------------------------------------
function Get-WOStressToolsConfigPath { return (Join-Path $global:WO.ConfigDir 'stress-tools.json') }

function Resolve-WOToolPath {
    param([string] $Pattern)
    if (-not $Pattern) { return $null }
    $expanded = [Environment]::ExpandEnvironmentVariables($Pattern)
    if ($expanded -match '[\*\?]') {
        $hit = Get-ChildItem -Path $expanded -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($hit) { return $hit.FullName }
        return $null
    }
    if (Test-Path -LiteralPath $expanded -PathType Leaf) { return $expanded }
    return $null
}

function Get-WOExternalTools {
    $cfg = Read-WOJsonFile -Path (Get-WOStressToolsConfigPath)
    if (-not $cfg) { return @() }
    $list = @()
    foreach ($t in @($cfg.Tools)) {
        $path = Resolve-WOToolPath $t.Path
        if (-not $path) { foreach ($c in @($t.Candidates)) { $path = Resolve-WOToolPath $c; if ($path) { break } } }
        $list += [pscustomobject]@{ Name = $t.Name; Type = $t.Type; Automated = [bool]$t.Automated; Path = $path; Args = $t.Args; LiveArgs = $t.LiveArgs; ProcessName = $t.ProcessName; ScoreRegex = $t.ScoreRegex; Notes = $t.Notes }
    }
    return $list
}

function Get-WOExternalTool {
    param([Parameter(Mandatory)] [string] $Name)
    return (Get-WOExternalTools | Where-Object { $_.Name -eq $Name } | Select-Object -First 1)
}

function Set-WOExternalToolPath {
    param([Parameter(Mandatory)] [string] $Name, [Parameter(Mandatory)] [string] $Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf) -or $Path -notmatch '\.exe$') { throw 'Informe o caminho completo de um .exe existente.' }
    $file = Get-WOStressToolsConfigPath
    $cfg = Read-WOJsonFile -Path $file
    $t = @($cfg.Tools) | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
    if (-not $t) { throw "Ferramenta '$Name' não existe na configuração." }
    $t['Path'] = $Path
    Write-WOJsonFile -Path $file -Object $cfg
}

function Start-WOExternalLoad {
    <# Inicia uma ferramenta externa e devolve controles para o watchdog (IsRunning/Stop). #>
    param([Parameter(Mandatory)] $Tool, [int] $Seconds = 60)
    if (-not $Tool.Path) { Write-WOStatus -Status ERROR -Message "$($Tool.Name) não encontrado. Configure o caminho em [26]." -NoRecord; return $null }
    $argList = if ($Tool.Args) { $Tool.Args -replace '\{seconds\}', $Seconds } else { $null }
    try {
        $p = if ($argList) { Start-Process -FilePath $Tool.Path -ArgumentList $argList -PassThru -ErrorAction Stop } else { Start-Process -FilePath $Tool.Path -PassThru -ErrorAction Stop }
    } catch { Write-WOStatus -Status ERROR -Message "Falha ao iniciar $($Tool.Name): $($_.Exception.Message)" -NoRecord; return $null }
    if (-not $Tool.Automated) { Write-Host "  $($Tool.Name) aberto: inicie o teste nele. O watchdog monitora e encerra o programa se um limite for atingido." -ForegroundColor Cyan }
    $proc = $p
    return @{
        Process = $proc
        IsRunning = { -not $proc.HasExited }.GetNewClosure()
        Stop = { try { if (-not $proc.HasExited) { $proc.CloseMainWindow() | Out-Null; Start-Sleep -Milliseconds 1500; if (-not $proc.HasExited) { $proc.Kill() } } } catch { } }.GetNewClosure()
    }
}

# ---------------------------------------------------------------------------
# Resultados (benchmarks\)
# ---------------------------------------------------------------------------
function Get-WOHardwareFingerprint {
    $hw = Get-WOHardwareInfo
    $plat = Get-WOPlatformInfo
    return [ordered]@{ Cpu = $hw.CPU.Name; Gpus = @($hw.GPUs | Where-Object { -not $_.IsVirtual } | ForEach-Object { $_.Name }); RamGB = $hw.Memory.TotalGB; RamMTs = $hw.Memory.ConfiguredSpeed; Bios = $plat.BiosVersion; Board = $plat.BoardProduct }
}

function Save-WOBenchmarkResult {
    param([Parameter(Mandatory)] $Result, [string] $Label = '')
    $dir = Join-Path $global:WO.Root 'benchmarks'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $o = [ordered]@{}
    foreach ($k in $Result.Keys) { $o[$k] = $Result[$k] }
    if (-not $o.Contains('Time')) { $o['Time'] = (Get-Date).ToString('o') }
    $o['Label'] = $Label
    $o['Hardware'] = Get-WOHardwareFingerprint
    $state = Get-WOHardwareState
    $o['HardwareState'] = if ($state) { "$($state.Status): $($state.Description)" } else { 'Stock' }
    $o['CpuPower'] = Get-WOCpuPowerState
    $path = Join-Path $dir ("{0}_{1}.json" -f $o['Type'], (Get-Date -Format 'yyyyMMdd_HHmmss'))
    Write-WOJsonFile -Path $path -Object $o
    return $path
}

function Get-WOBenchmarkResults {
    $dir = Join-Path $global:WO.Root 'benchmarks'
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    $list = @()
    foreach ($f in Get-ChildItem -LiteralPath $dir -Filter '*.json' | Sort-Object Name -Descending) {
        try { $d = Read-WOJsonFile -Path $f.FullName; if ($d -is [System.Collections.IDictionary] -and $d.Contains('Type')) { $list += [pscustomobject]@{ Path = $f.FullName; Type = $d.Type; Time = $d.Time; Label = $d.Label; State = $d.HardwareState; Data = $d } } } catch { }
    }
    return $list
}

# ---------------------------------------------------------------------------
# Testes internos
# ---------------------------------------------------------------------------
function Measure-WOCpuPerformance {
    <# Carga de CPU verificada sob watchdog. Pontuação = operações verificadas por segundo. #>
    param([int] $Seconds = 30, [int] $Threads = [Environment]::ProcessorCount, [string] $Activity = 'CPU', [switch] $NoTempRequirement)
    if (-not (Import-WONativeBridge -Name Stress)) { return [pscustomobject]@{ Score = $null; Stable = $false; AbortKind = 'Sensor'; Reason = 'Kernel indisponível' } }
    $run = New-Object WOWin32.Stress.CpuStressRun
    $start = Get-Date
    $run.Start($Threads)
    $w = Watch-WOWorkload -Activity $Activity -DurationSec $Seconds -RequiredSensors $(if ($NoTempRequirement) { @() } else { @('CpuTemp') }) -Workload @{
        IsRunning = { $run.Running }; Stop = { $run.Stop() }; Errors = { $run.Errors }
        Status = { "{0:N0} operações | erros {1}" -f $run.Operations, $run.Errors }
    }
    $elapsed = [math]::Max(0.1, ((Get-Date) - $start).TotalSeconds)
    $temps = @($w.Samples | ForEach-Object { $_.Cpu.TempC } | Where-Object { $null -ne $_ })
    $powers = @($w.Samples | ForEach-Object { if ($null -ne $_.Cpu.PowerW) { $_.Cpu.PowerW } elseif ($null -ne $_.Cpu.ApuPowerW) { $_.Cpu.ApuPowerW } } | Where-Object { $null -ne $_ })
    $clocks = @($w.Samples | ForEach-Object { $_.Cpu.EffectiveMHz } | Where-Object { $null -ne $_ })
    $limited = @($w.Samples | Where-Object { $_.Cpu.Limited }).Count
    return [pscustomobject]@{
        Score = [math]::Round($run.Operations / $elapsed, 2); Operations = $run.Operations; Errors = $run.Errors; Threads = $Threads
        Stable = ($w.Completed -and -not $w.Aborted -and $run.Errors -eq 0); AbortKind = $w.AbortKind; Reason = $w.Reason
        AvgTempC = if ($temps.Count) { [math]::Round(($temps | Measure-Object -Average).Average, 1) } else { $null }; MaxTempC = $w.MaxCpuTempC
        AvgPowerW = if ($powers.Count) { [math]::Round(($powers | Measure-Object -Average).Average, 1) } else { $null }
        AvgEffectiveMHz = if ($clocks.Count) { [math]::Round(($clocks | Measure-Object -Average).Average, 0) } else { $null }
        LimitedSamplesPct = if ($w.Samples.Count) { [math]::Round($limited * 100 / $w.Samples.Count, 1) } else { $null }
        DurationSec = $w.DurationSec; Events = $w.Events; TempSeries = $temps
    }
}

function Invoke-WOCpuBenchmark {
    param([int] $Seconds = 30)
    Write-WOStatus -Status INFO -Message "Benchmark de CPU: $Seconds s multithread + $([math]::Max(10, [int]($Seconds / 2))) s em 1 thread." -NoRecord
    $multi = Measure-WOCpuPerformance -Seconds $Seconds -Activity 'Benchmark multithread'
    if (-not $multi.Stable) { Write-WOStatus -Status WARNING -Message "Benchmark interrompido: $($multi.Reason)"; return $multi }
    $single = Measure-WOCpuPerformance -Seconds ([math]::Max(10, [int]($Seconds / 2))) -Threads 1 -Activity 'Benchmark 1 thread'
    $r = [ordered]@{ Type = 'CpuBenchmark'; MultiScore = $multi.Score; SingleScore = $single.Score; Threads = $multi.Threads; AvgTempC = $multi.AvgTempC; MaxTempC = $multi.MaxTempC; AvgPowerW = $multi.AvgPowerW; AvgEffectiveMHz = $multi.AvgEffectiveMHz; LimitedSamplesPct = $multi.LimitedSamplesPct; Errors = $multi.Errors + $single.Errors; Stable = ($multi.Stable -and $single.Stable) }
    $path = Save-WOBenchmarkResult -Result $r -Label (Read-WOInput -Prompt 'Rótulo (ex.: stock, eco, pbo):')
    Write-WOKeyValue 'Pontuação multithread' ("{0:N0} op/s" -f $r.MultiScore) -Color White
    Write-WOKeyValue 'Pontuação 1 thread' ("{0:N0} op/s" -f $r.SingleScore) -Color White
    Write-WOKeyValue 'Temperatura média / máx.' ("{0} / {1}" -f (Format-WOSensor $r.AvgTempC ' °C' 1), (Format-WOSensor $r.MaxTempC ' °C' 1))
    Write-WOKeyValue 'Potência média' (Format-WOSensor $r.AvgPowerW ' W' 1)
    Write-WOKeyValue 'Frequência efetiva média' (Format-WOSensor $r.AvgEffectiveMHz ' MHz')
    Write-WOKeyValue 'Amostras com limitação' (Format-WOSensor $r.LimitedSamplesPct '%' 1)
    Write-Host "  Salvo em: $path" -ForegroundColor DarkGray
    return [pscustomobject]$r
}

function Invoke-WOCpuStressTest {
    param([int] $Minutes = 10, [switch] $Thermal)
    $name = if ($Thermal) { 'Teste térmico de CPU' } else { 'Teste de estabilidade de CPU' }
    $m = Measure-WOCpuPerformance -Seconds ($Minutes * 60) -Activity $name
    if ($Thermal -and $m.TempSeries.Count -ge 10) {
        $series = $m.TempSeries
        $plateau = ($series | Select-Object -Last ([math]::Max(5, [int]($series.Count / 5))) | Measure-Object -Average).Average
        $idx = 0; for ($i = 0; $i -lt $series.Count; $i++) { if ($series[$i] -ge 0.95 * $plateau) { $idx = $i; break } }
        Write-WOKeyValue 'Patamar térmico' ("{0:N1} °C (atingido em ~{1} s)" -f $plateau, $idx)
    }
    $r = [ordered]@{ Type = $(if ($Thermal) { 'CpuThermalTest' } else { 'CpuStressTest' }); Minutes = $Minutes; Score = $m.Score; Errors = $m.Errors; Stable = $m.Stable; Reason = $m.Reason; AvgTempC = $m.AvgTempC; MaxTempC = $m.MaxTempC; AvgPowerW = $m.AvgPowerW; AvgEffectiveMHz = $m.AvgEffectiveMHz; LimitedSamplesPct = $m.LimitedSamplesPct; DurationSec = $m.DurationSec }
    if ($m.Stable) { Write-WOStatus -Status SUCCESS -Message ("{0}: sem erros em {1} s (máx {2}). Testes curtos não garantem estabilidade definitiva." -f $name, $m.DurationSec, (Format-WOSensor $m.MaxTempC ' °C' 1)) }
    elseif ($m.Errors -gt 0) { Write-WOStatus -Status ERROR -Message "$name : $($m.Errors) erro(s) de cálculo: o processador está INSTÁVEL nas configurações atuais." }
    else { Write-WOStatus -Status WARNING -Message "$name interrompido: $($m.Reason)" }
    Write-Host "  Salvo em: $(Save-WOBenchmarkResult -Result $r)" -ForegroundColor DarkGray
    return [pscustomobject]$r
}

function Invoke-WOExternalStressTest {
    param([Parameter(Mandatory)] $Tool, [int] $Minutes = 10, [string[]] $RequiredSensors = @())
    $load = Start-WOExternalLoad -Tool $Tool -Seconds ($Minutes * 60)
    if (-not $load) { return }
    $w = Watch-WOWorkload -Activity $Tool.Name -DurationSec ($Minutes * 60) -RequiredSensors $RequiredSensors -Workload @{ IsRunning = $load.IsRunning; Stop = $load.Stop }
    $gpu = @($w.Samples | ForEach-Object { $_.Gpus } | Where-Object { $null -ne $_.TempC })
    $r = [ordered]@{ Type = "External_$($Tool.Name)"; Minutes = $Minutes; Completed = $w.Completed; Aborted = $w.Aborted; Reason = $w.Reason; MaxCpuTempC = $w.MaxCpuTempC; MaxGpuTempC = $w.MaxGpuTempC; MaxGpuPowerW = $w.MaxGpuPowerW
        AvgGpuTempC = if ($gpu.Count) { [math]::Round(($gpu | Measure-Object -Property TempC -Average).Average, 1) } else { $null }; Events = @($w.Events | ForEach-Object { "$($_.Time) $($_.Category)" }) }
    if ($w.Completed -and -not $w.Aborted) { Write-WOStatus -Status SUCCESS -Message "$($Tool.Name): concluído sem eventos de instabilidade nem limites atingidos (verifique também o resultado mostrado pela ferramenta)." }
    else { Write-WOStatus -Status WARNING -Message "$($Tool.Name): $($w.Reason)" }
    Write-Host "  Salvo em: $(Save-WOBenchmarkResult -Result $r)" -ForegroundColor DarkGray
}

function Read-WOMinutes {
    param([int] $Default = 10)
    $v = Read-WOInput -Prompt "Duração em minutos (ENTER = $Default):"
    if ($v -match '^\d+$' -and [int]$v -ge 1 -and [int]$v -le 600) { return [int]$v }
    return $Default
}

function Show-WOStressTestMenu {
    Write-WOHeader 'Stress Test'
    $limits = Get-WOHardwareLimits
    Write-Host ("  Interrupção automática: CPU {0} °C | GPU {1} °C | hotspot {2} °C | VRAM {3} °C | eventos WHEA/TDR/Xid | erros de cálculo." -f $limits.CpuAbortC, $limits.GpuAbortC, $limits.GpuHotspotAbortC, $limits.VramAbortC) -ForegroundColor DarkGray
    Write-Host '  Q interrompe qualquer teste. Salve seu trabalho antes de começar.' -ForegroundColor DarkGray
    $tools = @(Get-WOExternalTools)
    Write-WOSection 'Ferramentas externas (opcionais)'
    foreach ($t in $tools) { Write-Host ('  {0,-14} {1,-10} {2}' -f $t.Name, $t.Type, $(if ($t.Path) { $t.Path } else { 'não encontrado' })) -ForegroundColor $(if ($t.Path) { 'Gray' } else { 'DarkGray' }) }
    [void](Show-WOStabilityEvents -Since (Get-Date).AddDays(-7))
    while ($true) {
        Write-Host ''
        Write-Host '  [1] CPU (cálculo verificado)        [2] RAM (padrões)              [3] Térmico de CPU' -ForegroundColor Gray
        Write-Host '  [4] Estabilidade (CPU + RAM, sequencial)   [5] GPU (ferramenta externa)   [6] VRAM (OCCT)' -ForegroundColor Gray
        Write-Host '  [7] Combinado CPU + GPU (carga extrema)    [8] Benchmark de CPU (antes/depois)' -ForegroundColor Gray
        Write-Host '  [9] Executar/abrir ferramenta externa      [C] Configurar caminho de ferramenta   [0] Voltar' -ForegroundColor Gray
        $c = Read-WOInput -Prompt 'Escolha:'
        if ($c -eq '0' -or $c -eq '') { return }
        if ($c -match '^[Cc]$') {
            $n = Read-WOInput -Prompt "Nome ($(($tools | ForEach-Object { $_.Name }) -join ', ')):"
            $p = (Read-WOInput -Prompt 'Caminho completo do .exe:').Trim('"')
            try { Set-WOExternalToolPath -Name $n -Path $p; Write-WOStatus -Status SUCCESS -Message 'Caminho salvo.' -NoRecord; $tools = @(Get-WOExternalTools) } catch { Write-WOStatus -Status ERROR -Message $_.Exception.Message -NoRecord }
            continue
        }
        if (-not (Confirm-WOHardwareRisk)) { continue }
        $before = Get-Date
        switch ($c) {
            '1' { [void](Invoke-WOCpuStressTest -Minutes (Read-WOMinutes -Default 10)) }
            '2' { [void](Invoke-WORamPatternTest -SizeMB 0 -Passes 2) }
            '3' { [void](Invoke-WOCpuStressTest -Minutes (Read-WOMinutes -Default 10) -Thermal) }
            '4' { $r = Invoke-WOCpuStressTest -Minutes (Read-WOMinutes -Default 10); if ($r.Stable) { [void](Invoke-WORamPatternTest -SizeMB 0 -Passes 2) } }
            '5' { $t = Select-WOGpuLoadTool; if (-not $t) { $t = $tools | Where-Object { $_.Type -eq 'GPU' -and $_.Path } | Select-Object -First 1 }; if ($t) { Invoke-WOExternalStressTest -Tool $t -Minutes (Read-WOMinutes -Default 5) -RequiredSensors @('GpuTemp') } }
            '6' { $t = $tools | Where-Object { $_.Name -eq 'OCCT' } | Select-Object -First 1; if ($t -and $t.Path) { Write-Host '  No OCCT, escolha o teste "VRAM".' -ForegroundColor Cyan; Invoke-WOExternalStressTest -Tool $t -Minutes (Read-WOMinutes -Default 15) } else { Write-WOStatus -Status SKIPPED -Message 'Teste de VRAM requer OCCT (EXTERNAL TOOL REQUIRED).' -NoRecord } }
            '7' {
                if (-not (Confirm-WOAction -Message 'Carga combinada CPU + GPU gera o maior calor e consumo possíveis (fonte e VRMs no limite). Continuar?' -Strong)) { break }
                $t = Select-WOGpuLoadTool
                if ($t) {
                    $min = Read-WOMinutes -Default 5
                    $run = $null
                    if (Import-WONativeBridge -Name Stress) { $run = New-Object WOWin32.Stress.CpuStressRun; $run.Start([Environment]::ProcessorCount) }
                    try { Invoke-WOExternalStressTest -Tool $t -Minutes $min -RequiredSensors @('CpuTemp', 'GpuTemp') } finally { if ($run) { $run.Stop(); if ($run.Errors -gt 0) { Write-WOStatus -Status ERROR -Message "CPU: $($run.Errors) erro(s) de cálculo durante a carga combinada." } } }
                }
            }
            '8' { [void](Invoke-WOCpuBenchmark -Seconds 30) }
            '9' {
                for ($i = 0; $i -lt $tools.Count; $i++) { Write-Host ("   [{0}] {1}" -f ($i + 1), $tools[$i].Name) -ForegroundColor Gray }
                $k = Read-WOInput -Prompt 'Ferramenta:'
                if ($k -match '^\d+$' -and [int]$k -ge 1 -and [int]$k -le $tools.Count) { Invoke-WOExternalStressTest -Tool $tools[[int]$k - 1] -Minutes (Read-WOMinutes -Default 10) }
            }
        }
        $ev = @(Get-WOStabilityEvents -Since $before)
        if ($ev.Count) { Write-WOStatus -Status WARNING -Message "Eventos registrados durante o teste: $(($ev | Select-Object -ExpandProperty Category -Unique) -join ', ')" }
        Wait-WOKey
    }
}

function Show-WOBenchmarkCompareMenu {
    Write-WOHeader 'Comparar benchmarks'
    $all = @(Get-WOBenchmarkResults)
    if ($all.Count -lt 2) { Write-WOStatus -Status SKIPPED -Message 'São necessários ao menos dois resultados em benchmarks\ (execute [26] > [8] antes e depois). Capturas de jogos: use [13].' -NoRecord; return }
    $i = 0
    foreach ($r in $all) { $i++; Write-Host ('  [{0,2}] {1,-22} {2,-16} {3:yyyy-MM-dd HH:mm}  {4}' -f $i, $r.Type, $r.Label, [datetime]$r.Time, $r.State) -ForegroundColor Gray }
    $a = Read-WOInput -Prompt 'Número do ANTES:'; $b = Read-WOInput -Prompt 'Número do DEPOIS:'
    if (-not ($a -match '^\d+$' -and $b -match '^\d+$') -or [int]$a -lt 1 -or [int]$b -lt 1 -or [int]$a -gt $all.Count -or [int]$b -gt $all.Count) { return }
    $x = $all[[int]$a - 1]; $y = $all[[int]$b - 1]
    if ($x.Type -ne $y.Type) { Write-WOStatus -Status WARNING -Message 'Tipos diferentes: comparação não faz sentido.' -NoRecord; return }
    Compare-WOBenchmarkData -Before $x.Data -After $y.Data
}

function Compare-WOBenchmarkData {
    param([Parameter(Mandatory)] $Before, [Parameter(Mandatory)] $After)
    Write-WOSection "Antes x depois ($($Before.Type)) - valores medidos"
    $higherIsBetter = @('MultiScore', 'SingleScore', 'Score', 'AvgEffectiveMHz')
    foreach ($k in $Before.Keys) {
        $vb = $Before[$k]; $va = $After[$k]
        if (-not ($vb -is [ValueType]) -or $vb -is [bool] -or $null -eq $va) { continue }
        $d = [double]$va - [double]$vb
        $pct = if ([double]$vb -ne 0) { $d / [double]$vb * 100 } else { $null }
        $good = if ($k -in $higherIsBetter) { $d -gt 0 } else { $d -lt 0 }
        $color = if ($d -eq 0) { 'Gray' } elseif ($good) { 'Green' } else { 'Yellow' }
        Write-Host ('  {0,-22} {1,14} {2,14} {3,14}' -f $k, $vb, $va, $(if ($null -ne $pct) { '{0:+0.0;-0.0;0}%' -f $pct } else { '' })) -ForegroundColor $color
    }
    if ("$($Before.Hardware.Bios)" -ne "$($After.Hardware.Bios)") { Write-WOStatus -Status WARNING -Message 'A versão da BIOS mudou entre as medições.' -NoRecord }
    Write-Host '  Diferenças de poucos % podem ser variação natural: repita cada medição 3 vezes.' -ForegroundColor DarkGray
}
