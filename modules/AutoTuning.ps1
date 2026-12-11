#requires -Version 5.1
<#
.SYNOPSIS
    Automatic Overclock Scanner: busca incremental de configurações estáveis, sempre dentro dos
    limites do driver, SEM aumentar tensão e sem valores universais.

.DESCRIPTION
    Fluxo (Invoke-WOIncrementalSearch):
      1. identifica capacidades e limites; 2. registra valores originais (journal); 3. mede a linha de base;
      4. aplica pequenos incrementos; 5. testa cada passo com carga supervisionada pelo watchdog;
      6. monitora temperatura, consumo, eventos (TDR/Xid/WHEA) e desempenho;
      7. regressão de desempenho = instabilidade (clock stretching/correção de erros);
      8. reverte ao último valor aprovado ao detectar instabilidade;
      9. aplica margem de segurança e executa validação prolongada;
     10. apresenta somente ganhos MEDIDOS; 11. só salva o perfil com autorização.
    Interrupção imediata se sensores obrigatórios faltarem ou limites térmicos/elétricos forem atingidos.
    Artefatos visuais NÃO são detectáveis automaticamente: observe a tela durante o teste.
#>

function Get-WOTuningDecision {
    <# Decisão pura sobre o resultado de um passo: Accept | Reject | Abort. #>
    param(
        [Parameter(Mandatory)] $Result, [Parameter(Mandatory)] [double] $LastGoodScore, [double] $BaselineScore = 0,
        [double] $Tolerance = 0.01, [ValidateSet('Up', 'Down')] [string] $Direction = 'Up', [double] $MaxLossRatio = 0.03
    )
    if ($Result.AbortKind -in 'Limit', 'Sensor', 'User') { return 'Abort' }
    if (-not $Result.Stable) { return 'Reject' }
    if ($null -eq $Result.Score) { return 'Reject' }
    if ($Direction -eq 'Up') {
        if ([double]$Result.Score -lt $LastGoodScore * (1 - $Tolerance)) { return 'Reject' }   # regressão = instabilidade mascarada
    } else {
        if ($BaselineScore -gt 0 -and [double]$Result.Score -lt $BaselineScore * (1 - $MaxLossRatio)) { return 'Reject' }   # perda de desempenho acima do aceitável
    }
    return 'Accept'
}

function Invoke-WOIncrementalSearch {
    <#
    .PARAMETER ApplyValue  scriptblock param($value): aplica o valor (deve usar as primitivas com journal).
    .PARAMETER Measure     scriptblock param($value, $seconds): retorna @{ Score; Stable; AbortKind; Reason; MaxTempC; AvgPowerW }.
    #>
    param(
        [Parameter(Mandatory)] [string] $Name, [Parameter(Mandatory)] [double] $Start, [Parameter(Mandatory)] [double] $Step,
        [Parameter(Mandatory)] [double] $Limit, [Parameter(Mandatory)] [scriptblock] $ApplyValue, [Parameter(Mandatory)] [scriptblock] $Measure,
        [ValidateSet('Up', 'Down')] [string] $Direction = 'Up', [int] $StepSeconds = 60, [int] $ValidationSeconds = 900,
        [double] $Tolerance = 0.01, [double] $MaxLossRatio = 0.03, [int] $MarginSteps = 1, [switch] $Quiet
    )
    $history = New-Object System.Collections.ArrayList
    $say = { param($s, $m) if (-not $Quiet) { Write-WOStatus -Status $s -Message $m -NoRecord } }
    & $say 'INFO' "[$Name] Linha de base em $Start..."
    & $ApplyValue $Start
    $base = & $Measure $Start $StepSeconds
    [void]$history.Add([pscustomobject]@{ Value = $Start; Score = $base.Score; Stable = $base.Stable; Decision = 'Baseline'; Reason = $base.Reason; MaxTempC = $base.MaxTempC; AvgPowerW = $base.AvgPowerW })
    if (-not $base.Stable -or $base.AbortKind) {
        & $say 'ERROR' "[$Name] A configuração inicial não passou no teste ($($base.Reason)). Busca cancelada."
        return [pscustomobject]@{ Name = $Name; Status = 'BaselineFailed'; Baseline = $base; Final = $Start; FinalScore = $null; Validated = $false; History = @($history); GainRatio = $null }
    }
    $lastGood = $Start; $lastScore = [double]$base.Score
    $v = $Start; $status = 'Completed'
    while ($true) {
        $next = if ($Direction -eq 'Up') { $v + $Step } else { $v - $Step }
        if (($Direction -eq 'Up' -and $next -gt $Limit) -or ($Direction -eq 'Down' -and $next -lt $Limit)) { & $say 'INFO' "[$Name] Limite de busca ($Limit) alcançado."; break }
        & $ApplyValue $next
        $r = & $Measure $next $StepSeconds
        $dec = Get-WOTuningDecision -Result $r -LastGoodScore $lastScore -BaselineScore ([double]$base.Score) -Tolerance $Tolerance -Direction $Direction -MaxLossRatio $MaxLossRatio
        [void]$history.Add([pscustomobject]@{ Value = $next; Score = $r.Score; Stable = $r.Stable; Decision = $dec; Reason = $r.Reason; MaxTempC = $r.MaxTempC; AvgPowerW = $r.AvgPowerW })
        if ($dec -eq 'Abort') {
            # Limite térmico/elétrico, sensor ausente ou interrupção do usuário: parar IMEDIATAMENTE e voltar ao original.
            & $say 'WARNING' "[$Name] Interrompido em $next : $($r.Reason). Restaurando o valor original ($Start)."
            & $ApplyValue $Start
            return [pscustomobject]@{ Name = $Name; Status = 'Aborted'; Baseline = $base; Final = $Start; FinalScore = $base.Score; Validated = $false; History = @($history); GainRatio = $null; LastApprovedBeforeAbort = $lastGood }
        }
        if ($dec -eq 'Reject') { & $say 'WARNING' "[$Name] $next reprovado ($(if ($r.Reason) { $r.Reason } else { 'desempenho caiu' })). Revertendo para $lastGood."; & $ApplyValue $lastGood; break }
        & $say 'SUCCESS' ("[$Name] {0} aprovado (pontuação {1:N2})." -f $next, [double]$r.Score)
        $lastGood = $next; $lastScore = [double]$r.Score; $v = $next
    }
    # Margem de segurança + validação prolongada
    $final = if ($Direction -eq 'Up') { [math]::Max($Start, $lastGood - $MarginSteps * $Step) } else { [math]::Min($Start, $lastGood + $MarginSteps * $Step) }
    $validated = $false; $finalScore = $null
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        & $ApplyValue $final
        & $say 'INFO' "[$Name] Validação prolongada de $final ($ValidationSeconds s)..."
        $val = & $Measure $final $ValidationSeconds
        [void]$history.Add([pscustomobject]@{ Value = $final; Score = $val.Score; Stable = $val.Stable; Decision = 'Validation'; Reason = $val.Reason; MaxTempC = $val.MaxTempC; AvgPowerW = $val.AvgPowerW })
        if ($val.Stable -and -not $val.AbortKind) { $validated = $true; $finalScore = $val.Score; break }
        if ($val.AbortKind -in 'Limit', 'Sensor', 'User') { break }
        $final = if ($Direction -eq 'Up') { [math]::Max($Start, $final - $Step) } else { [math]::Min($Start, $final + $Step) }
        & $say 'WARNING' "[$Name] Validação falhou; recuando para $final."
    }
    if (-not $validated) { & $ApplyValue $Start; $final = $Start; & $say 'WARNING' "[$Name] Nenhum valor validado; configuração original restaurada." }
    $gain = if ($validated -and $base.Score) { ([double]$finalScore - [double]$base.Score) / [double]$base.Score } else { $null }
    return [pscustomobject]@{ Name = $Name; Status = $status; Baseline = $base; Final = $final; FinalScore = $finalScore; Validated = $validated; History = @($history); GainRatio = $gain }
}

# ---------------------------------------------------------------------------
# Medição de GPU sob carga externa
# ---------------------------------------------------------------------------
function Measure-WOGpuPerformance {
    <# Executa a carga externa configurada; pontuação = FPS médio (PresentMon) ou, sem PresentMon, clock médio sob carga. #>
    param([Parameter(Mandatory)] $Device, [Parameter(Mandatory)] $Tool, [Parameter(Mandatory)] [int] $Seconds)
    $load = Start-WOExternalLoad -Tool $Tool -Seconds $Seconds
    if (-not $load) { return [pscustomobject]@{ Score = $null; Stable = $false; AbortKind = 'Sensor'; Reason = 'Carga externa não iniciou.' } }
    $pmOk = $false
    if ($Tool.ProcessName) { Start-Sleep -Seconds 3; $pmOk = Start-WOPresentMonLive -ProcessName ("$($Tool.ProcessName).exe") }
    $fps = New-Object System.Collections.Generic.List[double]
    $w = Watch-WOWorkload -Activity "Carga: $($Tool.Name)" -DurationSec $Seconds -RequiredSensors @('GpuTemp', 'GpuPower') -Workload @{
        IsRunning = $load.IsRunning; Stop = $load.Stop
        Status = { $s = Get-WOPresentMonLiveStats; if ($s) { [void]$fps.Add($s.Fps); "FPS $($s.Fps)" } else { '' } }
    }
    Stop-WOPresentMonLive
    $gs = @($w.Samples | ForEach-Object { $_.Gpus | Where-Object { $_.Name -eq $Device.Name } } | Where-Object { $_.UsagePct -ge 90 })
    $score = $null; $scoreKind = $null
    if ($pmOk -and $fps.Count -ge 5) { $score = ($fps | Measure-Object -Average).Average; $scoreKind = 'FPS médio (PresentMon)' }
    elseif ($gs.Count -ge 5) { $score = ($gs | Measure-Object -Property CoreMHz -Average).Average; $scoreKind = 'clock médio sob carga (sem PresentMon)' }
    $stable = $w.Completed -and -not $w.Aborted
    return [pscustomobject]@{ Score = $score; ScoreKind = $scoreKind; Stable = ($stable -and $null -ne $score); AbortKind = $w.AbortKind; Reason = $(if ($null -eq $score -and $stable) { 'Sem dados suficientes de desempenho' } else { $w.Reason })
        MaxTempC = $w.MaxGpuTempC; AvgPowerW = (@($gs | Where-Object { $null -ne $_.PowerW }) | Measure-Object -Property PowerW -Average).Average; Events = $w.Events }
}

function Select-WOGpuLoadTool {
    $tools = @(Get-WOExternalTools | Where-Object { $_.Type -in 'GPU', 'Combined' -and $_.Path -and $_.Automated })
    if ($tools.Count -eq 0) {
        Write-WOStatus -Status SKIPPED -Message 'Nenhuma carga de GPU automatizável encontrada (EXTERNAL TOOL REQUIRED). Instale o FurMark 2 ou configure em [26] > Ferramentas.' -NoRecord
        return $null
    }
    if ($tools.Count -eq 1) { return $tools[0] }
    for ($i = 0; $i -lt $tools.Count; $i++) { Write-Host ("  [{0}] {1} ({2})" -f ($i + 1), $tools[$i].Name, $tools[$i].Path) -ForegroundColor Gray }
    $c = Read-WOInput -Prompt 'Carga de GPU:'
    if ($c -match '^\d+$' -and [int]$c -ge 1 -and [int]$c -le $tools.Count) { return $tools[[int]$c - 1] }
    return $null
}

function Invoke-WOGpuOverclockScan {
    param([Parameter(Mandatory)] $Device, [ValidateSet('Core', 'Memory')] [string] $Domain = 'Core', [switch] $DryRun)
    $limits = Get-WOHardwareLimits
    $s = Get-WONvmlState -Device $Device
    $max = if ($Domain -eq 'Core') { $s.CoreOffsetMax } else { $s.MemOffsetMax }
    if ($null -eq $max) { Write-WOStatus -Status ERROR -Message "Offset de $Domain não suportado via NVML (use MSI Afterburner + OC Scanner da NVIDIA)."; return $null }
    $cap = if ($Domain -eq 'Core') { [math]::Min([int]$max, [int]$limits.Scanner.CoreOffsetCapMHz) } else { [math]::Min([int]$max, [int]$limits.Scanner.MemOffsetCapMHz) }
    $step = if ($Domain -eq 'Core') { [int]$limits.Scanner.CoreOffsetStepMHz } else { [int]$limits.Scanner.MemOffsetStepMHz }
    $start = if ($Domain -eq 'Core') { [int]$s.CoreOffsetMHz } else { [int]$s.MemOffsetMHz }
    if ($DryRun -or $global:WO.DryRun) {
        Write-WOSimulation ("Scanner {0}: de {1} até {2} MHz em passos de {3} MHz, {4} s por passo, validação de {5} s, margem de {6} passo(s)." -f $Domain, $start, $cap, $step, $limits.Scanner.StepTestSeconds, $limits.Scanner.ValidationSeconds, $limits.Scanner.MarginSteps)
        return $null
    }
    $tool = Select-WOGpuLoadTool
    if (-not $tool) { return $null }
    $req = Get-WORequiredSensorsReport -Required @('GpuTemp', 'GpuPower')
    if (-not $req.Ok) { Write-WOStatus -Status ERROR -Message "Sensores obrigatórios indisponíveis: $($req.Missing -join ', '). Scanner cancelado."; return $null }
    if (-not (Start-WOHardwareSession -Reason "Scanner de OC ($Domain) $($Device.Name)")) { return $null }
    try {
        Set-WOHardwareState -Status Testing -Description "Scanner de OC $Domain"
        $res = Invoke-WOIncrementalSearch -Name "OC $Domain" -Start $start -Step $step -Limit $cap -Direction Up `
            -StepSeconds ([int]$limits.Scanner.StepTestSeconds) -ValidationSeconds ([int]$limits.Scanner.ValidationSeconds) `
            -Tolerance ([double]$limits.Scanner.PerformanceToleranceRatio) -MarginSteps ([int]$limits.Scanner.SafetyMarginSteps) `
            -ApplyValue { param($v) [void](Set-WOGpuClockOffset -Device $Device -Domain $Domain -OffsetMHz ([int]$v)) } `
            -Measure { param($v, $sec) Measure-WOGpuPerformance -Device $Device -Tool $tool -Seconds $sec }
        Show-WOTuningResult -Result $res -Unit 'MHz'
        Save-WOBenchmarkResult -Result ([ordered]@{ Type = 'GpuOcScan'; Domain = $Domain; Device = $Device.Name; Uuid = $Device.Uuid; Tool = $tool.Name; Result = $res }) | Out-Null
        if ($res.Validated -and $res.Final -ne $start -and (Confirm-WOAction -Message ("Salvar offset de {0} {1:+0;-0} MHz como resultado validado (usado pelos perfis PERFORMANCE/COMPETITIVE/MAX)?" -f $Domain, $res.Final))) {
            Save-WOScannerResult -Device $Device -Key "${Domain}OffsetMHz" -Value ([int]$res.Final) -Evidence $res
            Set-WOHardwareState -Status Validated -Description "Offset $Domain validado"
        } else {
            [void](Set-WOGpuClockOffset -Device $Device -Domain $Domain -OffsetMHz $start)
            Set-WOHardwareState -Status Stock -Description 'Scanner encerrado sem salvar'
        }
        return $res
    } catch {
        Write-WOStatus -Status ERROR -Message "Scanner interrompido: $($_.Exception.Message). Revertendo."
        try { [void](Set-WOGpuClockOffset -Device $Device -Domain $Domain -OffsetMHz $start) } catch { }
    } finally { if ($global:WO.Session) { Stop-WOBackupSession } }
}

function Show-WOTuningResult {
    param([Parameter(Mandatory)] $Result, [string] $Unit = '')
    Write-WOSection "Resultado: $($Result.Name)"
    Write-Host ('  {0,10} {1,14} {2,9} {3,10} {4,8}  {5}' -f 'Valor', 'Pontuação', 'Estável', 'Decisão', 'Temp', 'Motivo') -ForegroundColor DarkGray
    foreach ($h in $Result.History) { Write-Host ('  {0,10} {1,14} {2,9} {3,10} {4,8}  {5}' -f $h.Value, (Format-WOSensor $h.Score '' 2), $h.Stable, $h.Decision, (Format-WOSensor $h.MaxTempC ' °C'), $h.Reason) -ForegroundColor Gray }
    if ($Result.Validated) {
        Write-WOStatus -Status SUCCESS -Message ("Valor validado: {0} {1}. Diferença MEDIDA na pontuação: {2:+0.0;-0.0}% em relação à linha de base." -f $Result.Final, $Unit, ($Result.GainRatio * 100)) -NoRecord
        Write-Host '  Um teste de minutos não garante estabilidade definitiva: use o perfil por alguns dias e rode testes longos.' -ForegroundColor DarkGray
    } else { Write-WOStatus -Status WARNING -Message 'Nenhuma configuração foi validada; valores originais mantidos.' -NoRecord }
}

function Show-WOAutoOverclockMenu {
    Write-WOHeader 'Automatic Overclock Scanner'
    Write-Host '  Busca incremental com teste de estabilidade, watchdog e reversão automática. Nunca altera tensão.' -ForegroundColor Gray
    $dev = Select-WOGpuDevice -Backend 'NVML'
    $cpu = Get-WOCpuTuningInfo
    Write-WOSection 'Disponibilidade'
    Write-WOKeyValue 'GPU (offset de core/memória)' $(if ($dev -and (Get-WONvmlState -Device $dev).CoreOffsetMax) { "FULL SUPPORT ($($dev.Name))" } elseif ($dev) { 'EXTERNAL TOOL REQUIRED (MSI Afterburner OC Scanner)' } else { 'NVIDIA não detectada: AMD/Intel usam o auto-OC do Adrenalin/Intel Graphics Software' })
    Write-WOKeyValue 'CPU (multiplicador)' $(if ($cpu.Vendor -eq 'AMD' -and $cpu.PboCapable) { 'BIOS REQUIRED (PBO/Curve Optimizer)' } elseif ($cpu.IntelUnlocked) { 'BIOS REQUIRED / Intel XTU' } else { 'UNSUPPORTED' })
    Write-Host '  O Windows não oferece API documentada para alterar multiplicadores da CPU sem driver de kernel; use a BIOS.' -ForegroundColor DarkGray
    if (-not $dev) { Add-WOCpuBiosNotes; Show-WOManualNotes; return }
    Write-Host ''
    Write-Host '  [1] Scanner de core   [2] Scanner de memória   [3] Simular plano do scanner   [0] Voltar' -ForegroundColor Gray
    switch (Read-WOInput -Prompt 'Escolha:') {
        '1' { if (Confirm-WOHardwareRisk) { [void](Invoke-WOGpuOverclockScan -Device $dev -Domain Core) } }
        '2' { if (Confirm-WOHardwareRisk) { [void](Invoke-WOGpuOverclockScan -Device $dev -Domain Memory) } }
        '3' { [void](Invoke-WOGpuOverclockScan -Device $dev -Domain Core -DryRun); [void](Invoke-WOGpuOverclockScan -Device $dev -Domain Memory -DryRun) }
    }
}
