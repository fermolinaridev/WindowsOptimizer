#requires -Version 5.1
<#
.SYNOPSIS
    Fan Control: velocidade manual e curvas personalizadas para ventoinhas controláveis por interface oficial.

.DESCRIPTION
    - GPUs NVIDIA: NVML (nvmlDeviceSetFanSpeed_v2 / SetDefaultFanSpeed_v2) - FULL SUPPORT quando o driver permite.
    - GPUs AMD dedicadas: curva no AMD Software: Adrenalin (EXTERNAL TOOL REQUIRED).
    - Ventoinhas da placa-mãe/CPU/gabinete: o Windows não oferece API de escrita; use as curvas da BIOS
      (recomendado, independem do sistema) ou um aplicativo dedicado (EXTERNAL TOOL REQUIRED).
    Segurança das curvas: pontos validados (temperatura crescente, rotação não decrescente, piso mínimo),
    100% obrigatório até a temperatura de segurança, e failsafe: se o sensor falhar, o controle
    automático do driver é restaurado imediatamente. A curva só fica ativa enquanto o modo estiver
    em execução; ao sair, o controle automático volta.
#>

function Get-WOFanCurveDirectory { return (Join-Path (Join-Path $global:WO.Root 'profiles') 'fan-curves') }

function Get-WOBuiltInFanCurves {
    return @(
        [pscustomobject]@{ Name = 'Silencioso'; HysteresisC = 3; Points = @(@{ TempC = 40; Percent = 30 }, @{ TempC = 60; Percent = 40 }, @{ TempC = 70; Percent = 55 }, @{ TempC = 78; Percent = 75 }, @{ TempC = 83; Percent = 100 }) },
        [pscustomobject]@{ Name = 'Equilibrado'; HysteresisC = 3; Points = @(@{ TempC = 40; Percent = 30 }, @{ TempC = 55; Percent = 45 }, @{ TempC = 65; Percent = 60 }, @{ TempC = 75; Percent = 80 }, @{ TempC = 82; Percent = 100 }) },
        [pscustomobject]@{ Name = 'Desempenho'; HysteresisC = 2; Points = @(@{ TempC = 35; Percent = 40 }, @{ TempC = 50; Percent = 55 }, @{ TempC = 60; Percent = 70 }, @{ TempC = 70; Percent = 90 }, @{ TempC = 78; Percent = 100 }) }
    )
}

function Get-WOFanCurves {
    $curves = @(Get-WOBuiltInFanCurves)
    $dir = Get-WOFanCurveDirectory
    if (Test-Path -LiteralPath $dir) {
        foreach ($f in Get-ChildItem -LiteralPath $dir -Filter *.json) {
            try { $c = Read-WOJsonFile -Path $f.FullName; $curves += [pscustomobject]@{ Name = $c.Name; HysteresisC = $c.HysteresisC; Points = @($c.Points) } } catch { }
        }
    }
    return $curves
}

function Test-WOFanCurve {
    <# Retorna lista de problemas (vazia = curva válida). #>
    param([Parameter(Mandatory)] $Curve, $Limits = (Get-WOHardwareLimits))
    $problems = @()
    $pts = @($Curve.Points)
    if ($pts.Count -lt 2) { return @('A curva precisa de pelo menos 2 pontos.') }
    for ($i = 0; $i -lt $pts.Count; $i++) {
        $t = [double]$pts[$i].TempC; $p = [double]$pts[$i].Percent
        if ($t -lt 0 -or $t -gt 110) { $problems += "Temperatura fora da faixa no ponto $($i + 1)." }
        if ($p -lt [double]$Limits.FanMinimumPercent -or $p -gt 100) { $problems += "Rotação do ponto $($i + 1) fora de $($Limits.FanMinimumPercent)-100%." }
        if ($i -gt 0) {
            if ($t -le [double]$pts[$i - 1].TempC) { $problems += "Temperaturas devem ser crescentes (ponto $($i + 1))." }
            if ($p -lt [double]$pts[$i - 1].Percent) { $problems += "Rotação não pode diminuir com a temperatura (ponto $($i + 1))." }
        }
    }
    $hundred = @($pts | Where-Object { [double]$_.Percent -ge 100 } | Sort-Object { [double]$_.TempC } | Select-Object -First 1)
    if ($hundred.Count -eq 0 -or [double]$hundred[0].TempC -gt [double]$Limits.FanFailsafeTempC) { $problems += "A curva deve atingir 100% até $($Limits.FanFailsafeTempC) °C." }
    return $problems
}

function Get-WOFanCurvePercent {
    <# Interpolação linear da curva; abaixo do 1º ponto usa o 1º; acima do último, 100%. #>
    param([Parameter(Mandatory)] $Curve, [Parameter(Mandatory)] [double] $TempC)
    $pts = @($Curve.Points | Sort-Object { [double]$_.TempC })
    if ($TempC -le [double]$pts[0].TempC) { return [int]$pts[0].Percent }
    for ($i = 1; $i -lt $pts.Count; $i++) {
        $a = $pts[$i - 1]; $b = $pts[$i]
        if ($TempC -le [double]$b.TempC) {
            $r = ($TempC - [double]$a.TempC) / ([double]$b.TempC - [double]$a.TempC)
            return [int][math]::Ceiling([double]$a.Percent + $r * ([double]$b.Percent - [double]$a.Percent))
        }
    }
    return 100
}

function Get-WOFanCurveTarget {
    <# Aplica histerese: só reduz a rotação quando a temperatura cai HysteresisC abaixo do ponto anterior. #>
    param([Parameter(Mandatory)] $Curve, [Parameter(Mandatory)] [double] $TempC, [int] $CurrentPercent = -1, [double] $FailsafeC = 85)
    if ($TempC -ge $FailsafeC) { return 100 }
    $up = Get-WOFanCurvePercent -Curve $Curve -TempC $TempC
    if ($CurrentPercent -lt 0 -or $up -ge $CurrentPercent) { return $up }
    $down = Get-WOFanCurvePercent -Curve $Curve -TempC ($TempC + [double]$Curve.HysteresisC)
    return [int][math]::Max($up, [math]::Min($CurrentPercent, $down))
}

function Save-WOFanCurve {
    param([Parameter(Mandatory)] $Curve)
    $problems = @(Test-WOFanCurve -Curve $Curve)
    if ($problems.Count) { throw ($problems -join ' ') }
    $dir = Get-WOFanCurveDirectory
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $path = Join-Path $dir (($Curve.Name -replace '[^\w\-]', '_') + '.json')
    Write-WOJsonFile -Path $path -Object ([ordered]@{ Name = $Curve.Name; HysteresisC = $Curve.HysteresisC; Points = @($Curve.Points) })
    return $path
}

function Start-WOFanCurveControl {
    <# Executa a curva em primeiro plano (Q = sair). Ao sair ou em falha de sensor: controle automático. #>
    param([Parameter(Mandatory)] $Device, [Parameter(Mandatory)] $Curve, [int] $IntervalMs = 1500, [int] $DurationSec = 0)
    $problems = @(Test-WOFanCurve -Curve $Curve)
    if ($problems.Count) { Write-WOStatus -Status ERROR -Message "Curva inválida: $($problems -join ' ')"; return }
    $limits = Get-WOHardwareLimits
    $s = Get-WONvmlState -Device $Device
    if (-not ($s.FanCount -gt 0)) { Write-WOStatus -Status ERROR -Message 'Esta GPU não permite controle de ventoinha via NVML.'; return }
    if ($global:WO.DryRun) {
        foreach ($t in 40, 60, 75, 85) { Write-WOSimulation ("{0} °C -> {1}%" -f $t, (Get-WOFanCurveTarget -Curve $Curve -TempC $t -FailsafeC $limits.FanFailsafeTempC)) }
        return
    }
    if (-not (Start-WOHardwareSession -Reason "Curva de ventoinha '$($Curve.Name)'")) { return }
    $current = @{}
    $start = Get-Date
    try {
        # Journal: garante que o rollback/emergência devolva o controle automático.
        for ($f = 0; $f -lt $s.FanCount; $f++) { [void](Add-WOJournalEntry -Type 'GpuFanSpeed' -Data @{ Uuid = $Device.Uuid; Name = $Device.Name; Fan = $f; Percent = -1; Label = "Curva de ventoinha $f $($Device.Name)" }) }
        Set-WOHardwareState -Status Applying -Description "Curva de ventoinha $($Curve.Name)"
        Write-Host "  Curva '$($Curve.Name)' ativa em $($Device.Name). Pressione Q para sair (o controle automático será restaurado)." -ForegroundColor Cyan
        while ($true) {
            $t = [uint32]0
            if ([WOWin32.NVIDIA.Nvml]::Temperature($Device.Handle, [ref]$t) -ne 0) { Write-WOStatus -Status ERROR -Message 'Falha ao ler a temperatura: restaurando controle automático (failsafe).'; break }
            for ($f = 0; $f -lt $s.FanCount; $f++) {
                $cur = if ($current.ContainsKey($f)) { $current[$f] } else { -1 }
                $target = [math]::Max([int]$s.FanMinPct, (Get-WOFanCurveTarget -Curve $Curve -TempC $t -CurrentPercent $cur -FailsafeC $limits.FanFailsafeTempC))
                if ($target -ne $cur) {
                    $rc = [WOWin32.NVIDIA.Nvml]::SetFanSpeed($Device.Handle, [uint32]$f, [uint32]$target)
                    if ($rc -ne 0) { throw "Driver recusou a velocidade da ventoinha: $([WOWin32.NVIDIA.Nvml]::ErrorString($rc))" }
                    $current[$f] = $target
                }
            }
            Write-Host ("`r  {0:HH:mm:ss}  GPU {1} °C  ->  ventoinha {2}%      " -f (Get-Date), $t, $current[0]) -NoNewline
            if ($DurationSec -gt 0 -and ((Get-Date) - $start).TotalSeconds -ge $DurationSec) { break }
            $deadline = (Get-Date).AddMilliseconds($IntervalMs); $quit = $false
            while ((Get-Date) -lt $deadline) { try { if ([Console]::KeyAvailable -and ([Console]::ReadKey($true)).Key -in 'Q', 'Escape') { $quit = $true; break } } catch { }; Start-Sleep -Milliseconds 50 }
            if ($quit) { break }
        }
    } catch { Write-WOStatus -Status ERROR -Message $_.Exception.Message }
    finally {
        for ($f = 0; $f -lt $s.FanCount; $f++) { [void][WOWin32.NVIDIA.Nvml]::SetFanDefault($Device.Handle, [uint32]$f) }
        foreach ($e in $global:WO.Session.Entries) { $e['Restored'] = $true; $e['RestoreResult'] = 'Restored' }
        Stop-WOBackupSession
        Set-WOHardwareState -Status Stock -Description 'Curva de ventoinha encerrada'
        Write-Host ''
        Write-WOStatus -Status SUCCESS -Message 'Controle automático da ventoinha restaurado.'
    }
}

function Get-WOFanCapabilities {
    param($Hardware = (Get-WOHardwareInfo))
    $caps = @()
    foreach ($d in Get-WOGpuTuningDevices) {
        if ($d.Backend -eq 'NVML') {
            $s = Get-WONvmlState -Device $d
            $caps += New-WOCapability 'Ventoinhas' $d.Name 'Ventoinha da GPU (manual/curva)' -Support $(if ($s.FanCount -gt 0) { 'FULL SUPPORT' } else { 'UNSUPPORTED' }) -Interface 'NVML'
        } elseif (-not $d.IsIntegrated) {
            $caps += New-WOCapability 'Ventoinhas' $d.Name 'Ventoinha da GPU (manual/curva)' -Support 'EXTERNAL TOOL REQUIRED' -Interface $(if ($d.Vendor -eq 'AMD') { 'AMD Adrenalin > Ajuste de ventoinha' } else { 'Software do fabricante' })
        }
    }
    if ($Hardware.Chassis.IsLaptop) {
        $caps += New-WOCapability 'Ventoinhas' 'Notebook' 'Ventoinhas do sistema' -Support 'EXTERNAL TOOL REQUIRED' -Interface 'Software do fabricante (modos silencioso/desempenho)' -Detail 'O Windows não expõe controle de ventoinhas do notebook.'
    } else {
        $caps += New-WOCapability 'Ventoinhas' 'Placa-mãe' 'Ventoinhas de CPU/gabinete' -Support 'BIOS REQUIRED' -Interface 'BIOS (Q-Fan/Smart Fan/Fan Xpert) ou aplicativo dedicado' -Detail 'Sem API de escrita no Windows; curvas na BIOS funcionam mesmo com o sistema travado.'
    }
    return $caps
}

function Show-WOFanControlMenu {
    Write-WOHeader 'Fan Control'
    Show-WOCapabilityTable -Capabilities @(Get-WOFanCapabilities)
    $dev = Select-WOGpuDevice -Backend 'NVML'
    if (-not $dev) {
        Add-WOManualNote -Area 'Ventoinhas' -Text 'BIOS: procure Q-Fan Control / Smart Fan / Fan Control, escolha a ventoinha e defina a curva pela temperatura da CPU (ou "Super I/O"/sensor do gabinete). Mantenha 100% a partir de ~85 °C.'
        Show-WOManualNotes
        return
    }
    $curves = @(Get-WOFanCurves)
    while ($true) {
        Write-WOSection "Ventoinhas de $($dev.Name)"
        Write-Host '  [1] Velocidade fixa (manual)   [2] Executar curva   [3] Criar curva personalizada   [4] Simular curva' -ForegroundColor Gray
        Write-Host '  [5] Devolver controle automático ao driver   [0] Voltar' -ForegroundColor Gray
        $c = Read-WOInput -Prompt 'Escolha:'
        switch ($c) {
            '1' {
                $v = Read-WOInput -Prompt 'Velocidade em %:'
                if ($v -match '^\d+$') {
                    $n = (Get-WONvmlState -Device $dev).FanCount
                    Invoke-WOHardwareChange -Description "Ventoinha da GPU em $v%" -Action { $r = 'Unchanged'; for ($f = 0; $f -lt $n; $f++) { $r = Set-WOGpuFanSpeed -Device $dev -Fan $f -Percent ([int]$v) }; $r }
                }
            }
            { $_ -in '2', '4' } {
                for ($i = 0; $i -lt $curves.Count; $i++) { Write-Host ("   [{0}] {1}: {2}" -f ($i + 1), $curves[$i].Name, (($curves[$i].Points | ForEach-Object { "$($_.TempC)°C=$($_.Percent)%" }) -join ' ')) -ForegroundColor Gray }
                $k = Read-WOInput -Prompt 'Curva:'
                if ($k -match '^\d+$' -and [int]$k -ge 1 -and [int]$k -le $curves.Count) {
                    $prev = $global:WO.DryRun
                    if ($c -eq '4') { $global:WO.DryRun = $true }
                    try { Start-WOFanCurveControl -Device $dev -Curve $curves[[int]$k - 1] } finally { $global:WO.DryRun = $prev }
                }
            }
            '3' {
                $name = Read-WOInput -Prompt 'Nome da curva:'
                $raw = Read-WOInput -Prompt 'Pontos temp=% separados por vírgula (ex.: 40=30,60=45,72=65,80=100):'
                $pts = @(); foreach ($p in ($raw -split ',')) { if ($p.Trim() -match '^(\d+)\s*=\s*(\d+)$') { $pts += @{ TempC = [int]$Matches[1]; Percent = [int]$Matches[2] } } }
                $curve = [pscustomobject]@{ Name = $name; HysteresisC = 3; Points = $pts }
                try { $path = Save-WOFanCurve -Curve $curve; Write-WOStatus -Status SUCCESS -Message "Curva salva em $path" -NoRecord; $curves = @(Get-WOFanCurves) }
                catch { Write-WOStatus -Status ERROR -Message "Curva rejeitada: $($_.Exception.Message)" -NoRecord }
            }
            '5' { Invoke-WOHardwareChange -Description "Ventoinha automática em $($dev.Name)" -Action { $r = 'Unchanged'; for ($f = 0; $f -lt (Get-WONvmlState -Device $dev).FanCount; $f++) { $r = Set-WOGpuFanSpeed -Device $dev -Fan $f -Default }; $r } }
            default { return }
        }
        Wait-WOKey
    }
}
