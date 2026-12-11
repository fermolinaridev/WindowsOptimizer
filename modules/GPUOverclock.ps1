#requires -Version 5.1
<#
.SYNOPSIS
    GPU Overclock Engine: detecção de capacidades reais e ajustes por interfaces oficiais.

.DESCRIPTION
    Pesquisa de interfaces (resumo; detalhes em native\*\README.md e no README principal):
      NVIDIA NVML   (nvml.dll, público)  -> leitura completa; escrita de power limit, offsets V/F de
                                            core/memória, travamento de clocks, ventoinha e limite
                                            acústico de temperatura. SEM controle de tensão.
      NVIDIA NVAPI  (público)            -> o SDK público NÃO inclui as funções de curva V/F/tensão
                                            (restritas por NDA). Curva e undervolt por tensão =
                                            EXTERNAL TOOL REQUIRED (MSI Afterburner).
      nvidia-smi                          -> mesma base da NVML; usado apenas como referência.
      AMD ADL SDK   (atiadlxx.dll)       -> telemetria (implementada). Escrita Overdrive legada,
                                            substituída pela ADLX.
      AMD ADLX      (amdadlx64.dll)      -> API C++/COM (interfaces vtable); ajuste fica no AMD
                                            Software: Adrenalin (EXTERNAL TOOL REQUIRED).
      Intel IGCL    (ControlLib.dll)     -> presente com drivers Arc; ajuste via Intel Graphics
                                            Software (EXTERNAL TOOL REQUIRED). Monitoramento pelos
                                            contadores de GPU do Windows.
    As capacidades são SONDADAS por dispositivo: uma função ausente/não suportada pelo driver vira
    UNSUPPORTED ou EXTERNAL TOOL REQUIRED, nunca é presumida.
#>

$global:WOGpuDevices = $null

function Get-WOGpuTuningDevices {
    param([switch] $Refresh)
    if ($global:WOGpuDevices -and -not $Refresh) { return $global:WOGpuDevices }
    $hw = Get-WOHardwareInfo
    $list = @()
    $physical = @($hw.GPUs | Where-Object { -not $_.IsVirtual -and $_.Vendor -in 'NVIDIA', 'AMD', 'Intel' })
    $covered = @{}
    if (@($physical | Where-Object { $_.Vendor -eq 'NVIDIA' }).Count -and (Import-WONativeBridge -Name NVML) -and [WOWin32.NVIDIA.Nvml]::Init()) {
        $count = [uint32]0
        if ([WOWin32.NVIDIA.Nvml]::DeviceCount([ref]$count) -eq 0) {
            for ($i = 0; $i -lt $count; $i++) {
                $h = [IntPtr]::Zero
                if ([WOWin32.NVIDIA.Nvml]::Handle([uint32]$i, [ref]$h) -ne 0) { continue }
                $name = [WOWin32.NVIDIA.Nvml]::Name($h)
                $list += [pscustomobject]@{ Backend = 'NVML'; Vendor = 'NVIDIA'; Name = $name; Uuid = [WOWin32.NVIDIA.Nvml]::Uuid($h); Handle = $h; Index = $i; AdlIndex = $null; IsIntegrated = $false }
                $covered[$name] = $true
            }
        }
    }
    if (@($physical | Where-Object { $_.Vendor -eq 'AMD' }).Count -and (Import-WONativeBridge -Name ADL) -and [WOWin32.AMD.Adl]::IsAvailable()) {
        foreach ($a in [WOWin32.AMD.Adl]::GetAdapters()) {
            $dev = $physical | Where-Object { $_.Vendor -eq 'AMD' -and $_.Name -eq $a.Name } | Select-Object -First 1
            $list += [pscustomobject]@{ Backend = $(if ($a.PmLogSupported) { 'ADL' } else { 'Windows' }); Vendor = 'AMD'; Name = $a.Name; Uuid = $a.Udid; Handle = $null; Index = $null; AdlIndex = $a.Index; IsIntegrated = if ($dev) { $dev.IsIntegrated } else { $false } }
            $covered[$a.Name] = $true
        }
    }
    foreach ($g in $physical) {
        if ($covered.ContainsKey($g.Name)) { continue }
        $list += [pscustomobject]@{ Backend = 'Windows'; Vendor = $g.Vendor; Name = $g.Name; Uuid = $g.PnpId; Handle = $null; Index = $null; AdlIndex = $null; IsIntegrated = $g.IsIntegrated }
    }
    $global:WOGpuDevices = $list
    return $list
}

function Get-WONvmlState {
    <# Estado legível de uma GPU NVIDIA (para baseline, menu e perfis). #>
    param([Parameter(Mandatory)] $Device)
    $h = $Device.Handle; $a = 0; $b = 0; $u = [uint32]0; $u2 = [uint32]0; $i = 0
    $st = [ordered]@{ Uuid = $Device.Uuid; Name = $Device.Name }
    if ([WOWin32.NVIDIA.Nvml]::PowerLimit($h, [ref]$u) -eq 0) { $st.PowerLimitW = [math]::Round($u / 1000, 1) }
    if ([WOWin32.NVIDIA.Nvml]::PowerDefault($h, [ref]$u) -eq 0) { $st.PowerDefaultW = [math]::Round($u / 1000, 1) }
    if ([WOWin32.NVIDIA.Nvml]::PowerConstraints($h, [ref]$u, [ref]$u2) -eq 0) { $st.PowerMinW = [math]::Round($u / 1000, 1); $st.PowerMaxW = [math]::Round($u2 / 1000, 1) }
    if ([WOWin32.NVIDIA.Nvml]::CoreOffset($h, [ref]$i) -eq 0) { $st.CoreOffsetMHz = $i }
    if ([WOWin32.NVIDIA.Nvml]::MemOffset($h, [ref]$i) -eq 0) { $st.MemOffsetMHz = $i }
    if ([WOWin32.NVIDIA.Nvml]::CoreOffsetRange($h, [ref]$a, [ref]$b) -eq 0) { $st.CoreOffsetMin = $a; $st.CoreOffsetMax = $b }
    if ([WOWin32.NVIDIA.Nvml]::MemOffsetRange($h, [ref]$a, [ref]$b) -eq 0) { $st.MemOffsetMin = $a; $st.MemOffsetMax = $b }
    if ([WOWin32.NVIDIA.Nvml]::MaxClock($h, 0, [ref]$u) -eq 0) { $st.MaxCoreMHz = $u }
    if ([WOWin32.NVIDIA.Nvml]::MaxClock($h, 2, [ref]$u) -eq 0) { $st.MaxMemMHz = $u }
    if ([WOWin32.NVIDIA.Nvml]::TempThreshold($h, 1, [ref]$u) -eq 0) { $st.SlowdownC = $u }
    if ([WOWin32.NVIDIA.Nvml]::TempThreshold($h, 5, [ref]$u) -eq 0) { $st.TempLimitC = $u }
    if ([WOWin32.NVIDIA.Nvml]::TempThreshold($h, 4, [ref]$u) -eq 0) { $st.TempLimitMinC = $u }
    if ([WOWin32.NVIDIA.Nvml]::TempThreshold($h, 6, [ref]$u) -eq 0) { $st.TempLimitMaxC = $u }
    if ([WOWin32.NVIDIA.Nvml]::FanCount($h, [ref]$u) -eq 0) { $st.FanCount = [int]$u }
    if ([WOWin32.NVIDIA.Nvml]::FanRange($h, [ref]$u, [ref]$u2) -eq 0) { $st.FanMinPct = $u; $st.FanMaxPct = $u2 }
    return [pscustomobject]$st
}

function Get-WOGpuCapabilities {
    param([Parameter(Mandatory)] $Device)
    $c = 'GPU'; $d = $Device.Name; $caps = @()
    $hwiOk = (Import-WONativeBridge -Name HWiNFO) -and [WOWin32.HWiNFO.SharedMemory]::IsAvailable()
    switch ($Device.Backend) {
        'NVML' {
            $s = Get-WONvmlState -Device $Device
            $h = $Device.Handle; $u = [uint32]0; $r = [uint64]0
            $caps += New-WOCapability $c $d 'Temperatura do núcleo' -Support $(if ([WOWin32.NVIDIA.Nvml]::Temperature($h, [ref]$u) -eq 0) { 'READ ONLY' } else { 'UNSUPPORTED' }) -Interface 'NVML'
            $caps += New-WOCapability $c $d 'Consumo e limite de energia (leitura)' -Support $(if ([WOWin32.NVIDIA.Nvml]::Power($h, [ref]$u) -eq 0) { 'READ ONLY' } else { 'UNSUPPORTED' }) -Interface 'NVML'
            $caps += New-WOCapability $c $d 'Throttling térmico/energia' -Support $(if ([WOWin32.NVIDIA.Nvml]::ClockReasons($h, [ref]$r) -eq 0) { 'READ ONLY' } else { 'UNSUPPORTED' }) -Interface 'NVML clocks event reasons'
            $caps += New-WOCapability $c $d 'Hotspot e temperatura da VRAM' -Support $(if ($hwiOk) { 'READ ONLY' } else { 'EXTERNAL TOOL REQUIRED' }) -Interface 'HWiNFO' -Detail 'NVML pública não expõe hotspot/junção de memória em GeForce.'
            $plOk = ($null -ne $s.PowerMinW -and $s.PowerMaxW -gt $s.PowerMinW)
            $caps += New-WOCapability $c $d 'Power Limit' -Support $(if ($plOk) { 'FULL SUPPORT' } else { 'UNSUPPORTED' }) -Interface 'nvmlDeviceSetPowerManagementLimit' -Detail $(if ($plOk) { "faixa $($s.PowerMinW)-$($s.PowerMaxW) W (padrão $($s.PowerDefaultW) W); requer administrador" } else { 'o firmware desta placa não permite ajuste' })
            $coreOk = ($null -ne $s.CoreOffsetMax -and $s.CoreOffsetMax -gt $s.CoreOffsetMin)
            $caps += New-WOCapability $c $d 'Core Clock Offset' -Support $(if ($coreOk) { 'FULL SUPPORT' } else { 'EXTERNAL TOOL REQUIRED' }) -Interface $(if ($coreOk) { 'nvmlDeviceSetGpcClkVfOffset' } else { 'MSI Afterburner' }) -Detail $(if ($coreOk) { "faixa $($s.CoreOffsetMin) a +$($s.CoreOffsetMax) MHz" } else { 'driver não expõe offsets V/F via NVML' })
            $memOk = ($null -ne $s.MemOffsetMax -and $s.MemOffsetMax -gt $s.MemOffsetMin)
            $caps += New-WOCapability $c $d 'Memory Clock Offset' -Support $(if ($memOk) { 'FULL SUPPORT' } else { 'EXTERNAL TOOL REQUIRED' }) -Interface $(if ($memOk) { 'nvmlDeviceSetMemClkVfOffset' } else { 'MSI Afterburner' }) -Detail $(if ($memOk) { "faixa $($s.MemOffsetMin) a +$($s.MemOffsetMax) MHz (unidade NVML)" } else { '' })
            $caps += New-WOCapability $c $d 'Controle de frequência (travar clocks)' -Support $(if ($s.MaxCoreMHz) { 'FULL SUPPORT' } else { 'UNSUPPORTED' }) -Interface 'nvmlDeviceSetGpuLockedClocks' -Detail 'Volta ou mais nova; confirmado pelo driver ao aplicar'
            $tlOk = ($null -ne $s.TempLimitMaxC -and $s.TempLimitMaxC -gt $s.TempLimitMinC)
            $caps += New-WOCapability $c $d 'Temperature Limit' -Support $(if ($tlOk) { 'FULL SUPPORT' } else { 'UNSUPPORTED' }) -Interface 'nvmlDeviceSetTemperatureThreshold (acústico)' -Detail $(if ($tlOk) { "faixa $($s.TempLimitMinC)-$($s.TempLimitMaxC) °C" } else { '' })
            $fanOk = ($s.FanCount -gt 0 -and $null -ne $s.FanMaxPct)
            $caps += New-WOCapability $c $d 'Ventoinhas (manual e curva)' -Support $(if ($fanOk) { 'FULL SUPPORT' } else { 'UNSUPPORTED' }) -Interface 'nvmlDeviceSetFanSpeed_v2' -Detail $(if ($fanOk) { "$($s.FanCount) ventoinha(s), $($s.FanMinPct)-$($s.FanMaxPct)%" } else { '' })
            $caps += New-WOCapability $c $d 'Curva tensão/frequência' -Support 'EXTERNAL TOOL REQUIRED' -Interface 'MSI Afterburner (Ctrl+F)' -Detail 'Funções de curva/tensão da NVAPI não são públicas.'
            $caps += New-WOCapability $c $d 'Undervolt' -Support $(if ($coreOk) { 'FULL SUPPORT' } else { 'EXTERNAL TOOL REQUIRED' }) -Interface $(if ($coreOk) { 'Limite de clock + offset (sem alterar tensão diretamente)' } else { 'MSI Afterburner' }) -Detail 'Undervolt por curva exige Afterburner; o scanner [22] usa clock travado + offset.'
        }
        'ADL' {
            $r = [WOWin32.AMD.Adl]::ReadSensors($Device.AdlIndex)
            $has = { param($i) $r -and $r[$i][0] -ne 0 }
            $caps += New-WOCapability $c $d 'Temperatura do núcleo (edge)' -Support $(if (& $has 8) { 'READ ONLY' } else { 'UNSUPPORTED' }) -Interface 'ADL PMLog'
            $caps += New-WOCapability $c $d 'Hotspot (junction)' -Support $(if (& $has 27) { 'READ ONLY' } elseif ($hwiOk) { 'READ ONLY' } else { 'UNSUPPORTED' }) -Interface 'ADL PMLog / HWiNFO'
            $caps += New-WOCapability $c $d 'Temperatura da VRAM' -Support $(if (& $has 9) { 'READ ONLY' } else { 'UNSUPPORTED' }) -Interface 'ADL PMLog'
            $caps += New-WOCapability $c $d 'Consumo' -Support $(if (& $has 23) { 'READ ONLY' } else { 'UNSUPPORTED' }) -Interface 'ADL PMLog (ASIC power)'
            $caps += New-WOCapability $c $d 'Clocks de núcleo e memória' -Support $(if (& $has 1) { 'READ ONLY' } else { 'UNSUPPORTED' }) -Interface 'ADL PMLog'
            $caps += New-WOCapability $c $d 'Status de throttling' -Support $(if (& $has 35) { 'READ ONLY' } else { 'UNSUPPORTED' }) -Interface 'ADL PMLog (bitmask do firmware)'
            $tune = if ($Device.IsIntegrated) { 'UNSUPPORTED' } else { 'EXTERNAL TOOL REQUIRED' }
            $iface = if ($Device.IsIntegrated) { 'GPU integrada: energia/clock geridos pelo APU' } else { 'AMD Software: Adrenalin > Desempenho > Ajuste' }
            foreach ($f in 'Core Clock (frequência máx.)', 'Memory Clock', 'Power Limit', 'Undervolt (tensão)', 'Curva de ventoinha') { $caps += New-WOCapability $c $d $f -Support $tune -Interface $iface -Detail $(if (-not $Device.IsIntegrated) { 'Escrita via ADLX (C++/COM) não implementada; use o Adrenalin, que salva perfis.' } else { '' }) }
        }
        default {
            $caps += New-WOCapability $c $d 'Uso e memória dedicada' -Support 'READ ONLY' -Interface 'Contadores de GPU do Windows'
            $isArc = ($Device.Vendor -eq 'Intel' -and -not $Device.IsIntegrated)
            $why = if ($Device.Vendor -eq 'NVIDIA') { 'NVML indisponível (driver NVIDIA ausente/antigo)' } elseif ($Device.Vendor -eq 'AMD') { 'ADL indisponível (driver AMD ausente)' } elseif ($isArc) { 'Intel Graphics Software (IGCL não implementado)' } else { 'GPU integrada Intel: sem ajuste de clock/energia pelo usuário' }
            $sup = if ($Device.IsIntegrated -and $Device.Vendor -eq 'Intel') { 'UNSUPPORTED' } else { 'EXTERNAL TOOL REQUIRED' }
            foreach ($f in 'Temperatura e consumo', 'Overclock (clock/memória)', 'Power Limit', 'Undervolt', 'Ventoinhas') { $caps += New-WOCapability $c $d $f -Support $(if ($f -eq 'Temperatura e consumo' -and $hwiOk) { 'READ ONLY' } else { $sup }) -Interface $(if ($f -eq 'Temperatura e consumo' -and $hwiOk) { 'HWiNFO' } else { $why }) }
        }
    }
    $caps += New-WOCapability $c $d 'Perfis (salvar/restaurar)' -Support $(if ($Device.Backend -eq 'NVML') { 'FULL SUPPORT' } else { 'EXTERNAL TOOL REQUIRED' }) -Interface $(if ($Device.Backend -eq 'NVML') { 'profiles\*.json + journal' } else { 'perfis do software do fabricante' })
    return $caps
}

# ---------------------------------------------------------------------------
# Primitivas de escrita (NVML) com journal, simulação e validação
# ---------------------------------------------------------------------------
function Assert-WONvmlResult {
    param([int] $Code, [string] $Operation)
    if ($Code -eq 0) { return }
    $msg = switch ($Code) { 3 { 'não suportado por esta GPU/driver' } 4 { 'sem permissão (execute como administrador)' } 13 { 'função ausente nesta versão do driver' } default { [WOWin32.NVIDIA.Nvml]::ErrorString($Code) } }
    throw "$Operation falhou: $msg (NVML $Code)"
}

function Find-WOGpuDeviceByUuid {
    param([string] $Uuid)
    return (Get-WOGpuTuningDevices | Where-Object { $_.Uuid -eq $Uuid } | Select-Object -First 1)
}

function Set-WOGpuPowerLimit {
    param([Parameter(Mandatory)] $Device, [Parameter(Mandatory)] [double] $Watts)
    $s = Get-WONvmlState -Device $Device
    if ($null -eq $s.PowerMinW) { throw 'Power limit não ajustável nesta GPU.' }
    if ($Watts -lt $s.PowerMinW -or $Watts -gt $s.PowerMaxW) { throw "Fora da faixa permitida pelo firmware ($($s.PowerMinW)-$($s.PowerMaxW) W)." }
    if ([math]::Abs($s.PowerLimitW - $Watts) -lt 0.5) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation "GPU $($Device.Name): power limit $($s.PowerLimitW) W -> $Watts W"; return 'Simulated' }
    Assert-WOSessionActive
    $e = Add-WOJournalEntry -Type 'GpuPowerLimit' -Data @{ Uuid = $Device.Uuid; Name = $Device.Name; OldW = $s.PowerLimitW; NewW = $Watts; Label = "Power limit $($Device.Name)" }
    Assert-WONvmlResult -Code ([WOWin32.NVIDIA.Nvml]::SetPowerLimit($Device.Handle, [uint32]([math]::Round($Watts * 1000)))) -Operation 'Definir power limit'
    if ([math]::Abs((Get-WONvmlState -Device $Device).PowerLimitW - $Watts) -ge 1) { throw 'Validação falhou: power limit não refletido pelo driver.' }
    Complete-WOJournalEntry -Entry $e
    return 'Changed'
}

function Set-WOGpuClockOffset {
    param([Parameter(Mandatory)] $Device, [Parameter(Mandatory)] [ValidateSet('Core', 'Memory')] [string] $Domain, [Parameter(Mandatory)] [int] $OffsetMHz)
    $s = Get-WONvmlState -Device $Device
    $cur = if ($Domain -eq 'Core') { $s.CoreOffsetMHz } else { $s.MemOffsetMHz }
    $min = if ($Domain -eq 'Core') { $s.CoreOffsetMin } else { $s.MemOffsetMin }
    $max = if ($Domain -eq 'Core') { $s.CoreOffsetMax } else { $s.MemOffsetMax }
    if ($null -eq $max) { throw "Offset de $Domain não suportado via NVML nesta GPU." }
    if ($OffsetMHz -lt $min -or $OffsetMHz -gt $max) { throw "Offset fora da faixa permitida pelo driver ($min a $max MHz)." }
    if ($cur -eq $OffsetMHz) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation "GPU $($Device.Name): offset $Domain $cur -> $OffsetMHz MHz"; return 'Simulated' }
    Assert-WOSessionActive
    $e = Add-WOJournalEntry -Type 'GpuClockOffset' -Data @{ Uuid = $Device.Uuid; Name = $Device.Name; Domain = $Domain; Old = $cur; New = $OffsetMHz; Label = "Offset $Domain $($Device.Name)" }
    $rc = if ($Domain -eq 'Core') { [WOWin32.NVIDIA.Nvml]::SetCoreOffset($Device.Handle, $OffsetMHz) } else { [WOWin32.NVIDIA.Nvml]::SetMemOffset($Device.Handle, $OffsetMHz) }
    Assert-WONvmlResult -Code $rc -Operation "Definir offset de $Domain"
    $after = Get-WONvmlState -Device $Device
    $now = if ($Domain -eq 'Core') { $after.CoreOffsetMHz } else { $after.MemOffsetMHz }
    if ($now -ne $OffsetMHz) { throw "Validação falhou: offset lido = $now MHz." }
    Complete-WOJournalEntry -Entry $e
    return 'Changed'
}

function Set-WOGpuLockedClocks {
    <# Trava a faixa de clock do núcleo (0 = sem mínimo). -Reset volta ao comportamento padrão do driver. #>
    param([Parameter(Mandatory)] $Device, [int] $MinMHz = 0, [int] $MaxMHz = 0, [switch] $Reset)
    $s = Get-WONvmlState -Device $Device
    if (-not $Reset) {
        if ($MaxMHz -le 0 -or $MaxMHz -lt $MinMHz) { throw 'Faixa de clock inválida.' }
        if ($s.MaxCoreMHz -and $MaxMHz -gt $s.MaxCoreMHz) { throw "Máximo acima do clock máximo reportado ($($s.MaxCoreMHz) MHz)." }
    }
    $desc = if ($Reset) { 'restaurar clocks padrão' } else { "travar clocks $MinMHz-$MaxMHz MHz" }
    if ($global:WO.DryRun) { Write-WOSimulation "GPU $($Device.Name): $desc"; return 'Simulated' }
    Assert-WOSessionActive
    $e = Add-WOJournalEntry -Type 'GpuLockedClocks' -Data @{ Uuid = $Device.Uuid; Name = $Device.Name; MinMHz = $MinMHz; MaxMHz = $MaxMHz; Reset = [bool]$Reset; Label = "Clocks travados $($Device.Name)" }
    $rc = if ($Reset) { [WOWin32.NVIDIA.Nvml]::ResetClocks($Device.Handle) } else { [WOWin32.NVIDIA.Nvml]::LockClocks($Device.Handle, [uint32]$MinMHz, [uint32]$MaxMHz) }
    Assert-WONvmlResult -Code $rc -Operation $desc
    Complete-WOJournalEntry -Entry $e
    return 'Changed'
}

function Set-WOGpuTempLimit {
    param([Parameter(Mandatory)] $Device, [Parameter(Mandatory)] [int] $Celsius)
    $s = Get-WONvmlState -Device $Device
    if ($null -eq $s.TempLimitMaxC) { throw 'Limite de temperatura não ajustável nesta GPU.' }
    if ($Celsius -lt $s.TempLimitMinC -or $Celsius -gt $s.TempLimitMaxC) { throw "Fora da faixa ($($s.TempLimitMinC)-$($s.TempLimitMaxC) °C)." }
    if ($s.TempLimitC -eq $Celsius) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation "GPU $($Device.Name): limite de temperatura $($s.TempLimitC) -> $Celsius °C"; return 'Simulated' }
    Assert-WOSessionActive
    $e = Add-WOJournalEntry -Type 'GpuTempLimit' -Data @{ Uuid = $Device.Uuid; Name = $Device.Name; Old = $s.TempLimitC; New = $Celsius; Label = "Limite de temperatura $($Device.Name)" }
    Assert-WONvmlResult -Code ([WOWin32.NVIDIA.Nvml]::SetTempThreshold($Device.Handle, 5, $Celsius)) -Operation 'Definir limite de temperatura'
    Complete-WOJournalEntry -Entry $e
    return 'Changed'
}

function Set-WOGpuFanSpeed {
    <# Velocidade manual (%) de uma ventoinha, ou -Default para devolver o controle automático ao driver. #>
    param([Parameter(Mandatory)] $Device, [int] $Fan = 0, [int] $Percent = -1, [switch] $Default, [switch] $NoJournal)
    $s = Get-WONvmlState -Device $Device
    if (-not ($s.FanCount -gt 0)) { throw 'Controle de ventoinha não suportado nesta GPU.' }
    if (-not $Default) {
        $floor = [math]::Max([int]$s.FanMinPct, [int](Get-WOHardwareLimits).FanMinimumPercent)
        if ($Percent -lt $floor -or $Percent -gt [int]$s.FanMaxPct) { throw "Velocidade fora da faixa segura ($floor-$($s.FanMaxPct)%)." }
    }
    if ($global:WO.DryRun) { Write-WOSimulation ("GPU {0}: ventoinha {1} -> {2}" -f $Device.Name, $Fan, $(if ($Default) { 'automático' } else { "$Percent%" })); return 'Simulated' }
    if (-not $NoJournal) {
        Assert-WOSessionActive
        $e = Add-WOJournalEntry -Type 'GpuFanSpeed' -Data @{ Uuid = $Device.Uuid; Name = $Device.Name; Fan = $Fan; Percent = $Percent; Label = "Ventoinha $Fan $($Device.Name)" }
    }
    $rc = if ($Default) { [WOWin32.NVIDIA.Nvml]::SetFanDefault($Device.Handle, [uint32]$Fan) } else { [WOWin32.NVIDIA.Nvml]::SetFanSpeed($Device.Handle, [uint32]$Fan, [uint32]$Percent) }
    Assert-WONvmlResult -Code $rc -Operation 'Controle de ventoinha'
    if (-not $NoJournal) { Complete-WOJournalEntry -Entry $e }
    return 'Changed'
}

# --- Reversões (chamadas por Restore-WOJournalEntry pelo nome Restore-WOHwEntry_<Tipo>) ---
function Get-WOGpuForRestore {
    param($Data)
    if (-not (Import-WONativeBridge -Name NVML) -or -not [WOWin32.NVIDIA.Nvml]::Init()) { throw 'NVML indisponível para reverter.' }
    $d = Find-WOGpuDeviceByUuid -Uuid $Data.Uuid
    if (-not $d) { $d = Get-WOGpuTuningDevices -Refresh | Where-Object { $_.Uuid -eq $Data.Uuid } | Select-Object -First 1 }
    if (-not $d) { throw "GPU $($Data.Name) não encontrada." }
    return $d
}
function Restore-WOHwEntry_GpuPowerLimit { param($Entry) $d = Get-WOGpuForRestore $Entry.Data; Assert-WONvmlResult ([WOWin32.NVIDIA.Nvml]::SetPowerLimit($d.Handle, [uint32]([double]$Entry.Data.OldW * 1000))) 'Restaurar power limit'; 'Restored' }
function Restore-WOHwEntry_GpuClockOffset {
    param($Entry) $d = Get-WOGpuForRestore $Entry.Data
    $old = [int]$Entry.Data.Old
    $rc = if ($Entry.Data.Domain -eq 'Core') { [WOWin32.NVIDIA.Nvml]::SetCoreOffset($d.Handle, $old) } else { [WOWin32.NVIDIA.Nvml]::SetMemOffset($d.Handle, $old) }
    Assert-WONvmlResult $rc 'Restaurar offset'; 'Restored'
}
function Restore-WOHwEntry_GpuLockedClocks { param($Entry) $d = Get-WOGpuForRestore $Entry.Data; Assert-WONvmlResult ([WOWin32.NVIDIA.Nvml]::ResetClocks($d.Handle)) 'Restaurar clocks'; 'Restored' }
function Restore-WOHwEntry_GpuTempLimit { param($Entry) $d = Get-WOGpuForRestore $Entry.Data; if ($null -ne $Entry.Data.Old) { Assert-WONvmlResult ([WOWin32.NVIDIA.Nvml]::SetTempThreshold($d.Handle, 5, [int]$Entry.Data.Old)) 'Restaurar limite de temperatura' }; 'Restored' }
function Restore-WOHwEntry_GpuFanSpeed { param($Entry) $d = Get-WOGpuForRestore $Entry.Data; Assert-WONvmlResult ([WOWin32.NVIDIA.Nvml]::SetFanDefault($d.Handle, [uint32]$Entry.Data.Fan)) 'Restaurar ventoinha'; 'Restored' }

function Reset-WOGpuDriverDefaults {
    <# Emergência: devolve TODAS as GPUs NVIDIA ao padrão do driver, mesmo sem journal. #>
    param([switch] $DryRun)
    foreach ($d in Get-WOGpuTuningDevices -Refresh | Where-Object { $_.Backend -eq 'NVML' }) {
        $s = Get-WONvmlState -Device $d
        $ops = @(
            @{ T = 'clocks padrão'; A = { [WOWin32.NVIDIA.Nvml]::ResetClocks($d.Handle) } },
            @{ T = 'offset de core = 0'; A = { if ($null -ne $s.CoreOffsetMHz) { [WOWin32.NVIDIA.Nvml]::SetCoreOffset($d.Handle, 0) } else { 0 } } },
            @{ T = 'offset de memória = 0'; A = { if ($null -ne $s.MemOffsetMHz) { [WOWin32.NVIDIA.Nvml]::SetMemOffset($d.Handle, 0) } else { 0 } } },
            @{ T = "power limit padrão ($($s.PowerDefaultW) W)"; A = { if ($s.PowerDefaultW) { [WOWin32.NVIDIA.Nvml]::SetPowerLimit($d.Handle, [uint32]([double]$s.PowerDefaultW * 1000)) } else { 0 } } }
        )
        for ($f = 0; $f -lt [int]$s.FanCount; $f++) { $fan = $f; $ops += @{ T = "ventoinha $fan automática"; A = [scriptblock]::Create("[WOWin32.NVIDIA.Nvml]::SetFanDefault([IntPtr]$($d.Handle.ToInt64()), [uint32]$fan)") } }
        foreach ($o in $ops) {
            if ($DryRun) { Write-WOStatus -Status SIMULATED -Message "$($d.Name): $($o.T)" -NoRecord; continue }
            $rc = & $o.A
            if ($rc -eq 0) { Write-WOStatus -Status SUCCESS -Message "$($d.Name): $($o.T)" } else { Write-WOStatus -Status WARNING -Message "$($d.Name): $($o.T) -> $([WOWin32.NVIDIA.Nvml]::ErrorString($rc))" }
        }
    }
}

# ---------------------------------------------------------------------------
# Sessão de hardware
# ---------------------------------------------------------------------------
function Start-WOHardwareSession {
    param([Parameter(Mandatory)] [string] $Reason)
    if ($global:WO.DryRun) { return $true }
    if (-not (Assert-WOAdmin -Operation 'Ajustes de hardware')) { return $false }
    if (-not (Start-WOBackupSession -Reason $Reason -Category 'Hardware' -SkipRestorePoint -SkipBaseline)) { return $false }
    try {
        $base = [ordered]@{ Time = (Get-Date).ToString('o'); Gpus = @(Get-WOGpuTuningDevices | Where-Object { $_.Backend -eq 'NVML' } | ForEach-Object { Get-WONvmlState -Device $_ }); Cpu = Get-WOCpuPowerState }
        Write-WOJsonFile -Path (Join-Path $global:WO.Session.Path 'baseline\hardware.json') -Object $base
    } catch { Write-WOLog -Level WARNING -Message "Baseline de hardware: $($_.Exception.Message)" }
    return $true
}

# ---------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------
function Select-WOGpuDevice {
    param([string] $Backend)
    $devs = @(Get-WOGpuTuningDevices | Where-Object { -not $Backend -or $_.Backend -eq $Backend })
    if ($devs.Count -eq 0) { return $null }
    if ($devs.Count -eq 1) { return $devs[0] }
    for ($i = 0; $i -lt $devs.Count; $i++) { Write-Host ("  [{0}] {1} ({2})" -f ($i + 1), $devs[$i].Name, $devs[$i].Backend) -ForegroundColor Gray }
    $c = Read-WOInput -Prompt 'GPU:'
    if ($c -match '^\d+$' -and [int]$c -ge 1 -and [int]$c -le $devs.Count) { return $devs[[int]$c - 1] }
    return $null
}

function Invoke-WOHardwareChange {
    <# Envolve uma alteração de GPU: termo de risco, sessão, estado, execução e status. #>
    param([Parameter(Mandatory)] [string] $Description, [Parameter(Mandatory)] [scriptblock] $Action, [switch] $Experimental)
    if (-not (Confirm-WOHardwareRisk)) { Write-WOStatus -Status SKIPPED -Message 'Termo de risco não aceito.' -NoRecord; return }
    if (-not (Start-WOHardwareSession -Reason $Description)) { return }
    try {
        if (-not $global:WO.DryRun) { Set-WOHardwareState -Status $(if ($Experimental) { 'Experimental' } else { 'Applying' }) -Description $Description }
        $r = & $Action
        switch ($r) {
            'Unchanged' { Write-WOStatus -Status SKIPPED -Message "$Description : já estava nesse valor." }
            'Simulated' { Write-WOStatus -Status SIMULATED -Message "$Description : seria aplicado." }
            default {
                Write-WOStatus -Status SUCCESS -Message "$Description : aplicado e validado. Não persiste após reiniciar; reverta pela opção [29]."
                if (-not $Experimental) { Set-WOHardwareState -Status Validated -Description $Description }
            }
        }
    } catch {
        Write-WOStatus -Status ERROR -Message "$Description : $($_.Exception.Message)"
    } finally { if ($global:WO.Session) { Stop-WOBackupSession } }
}

function Show-WOGpuOverclockMenu {
    Write-WOHeader 'GPU Overclock'
    $dev = Select-WOGpuDevice
    if (-not $dev) { Write-WOStatus -Status SKIPPED -Message 'Nenhuma GPU física detectada.' -NoRecord; return }
    Show-WOCapabilityTable -Capabilities @(Get-WOGpuCapabilities -Device $dev)
    if ($dev.Backend -ne 'NVML') {
        Add-WOGpuExternalToolNotes -Device $dev
        Show-WOManualNotes
        return
    }
    while ($true) {
        $s = Get-WONvmlState -Device $dev
        Write-WOSection "Estado atual: $($dev.Name)"
        Write-WOKeyValue 'Power limit' ("{0} W (padrão {1} W, faixa {2}-{3} W)" -f $s.PowerLimitW, $s.PowerDefaultW, $s.PowerMinW, $s.PowerMaxW)
        Write-WOKeyValue 'Offset core / memória' ("{0} / {1} MHz" -f (Format-WOSensor $s.CoreOffsetMHz), (Format-WOSensor $s.MemOffsetMHz))
        Write-WOKeyValue 'Limite de temperatura' ("{0} °C (desaceleração em {1} °C)" -f (Format-WOSensor $s.TempLimitC), (Format-WOSensor $s.SlowdownC))
        Write-WOKeyValue 'Clock máximo (core / memória)' ("{0} / {1} MHz" -f $s.MaxCoreMHz, $s.MaxMemMHz)
        Write-Host ''
        Write-Host '  [1] Core Clock Offset   [2] Memory Clock Offset   [3] Power Limit   [4] Temperature Limit' -ForegroundColor Gray
        Write-Host '  [5] Travar faixa de clock do núcleo   [6] Restaurar padrões do driver   [7] Salvar estado como perfil CUSTOM' -ForegroundColor Gray
        Write-Host '  [8] Instruções: curva V/F e undervolt no MSI Afterburner   [0] Voltar' -ForegroundColor Gray
        $c = Read-WOInput -Prompt 'Escolha:'
        switch ($c) {
            '1' {
                $v = Read-WOInput -Prompt "Offset de core em MHz ($($s.CoreOffsetMin) a $($s.CoreOffsetMax); 0 = padrão):"
                if ($v -match '^-?\d+$') {
                    $exp = ([int]$v -gt 0)
                    if ([int]$v -gt 100 -and -not (Confirm-WOAction -Message "Offset de +$v MHz sem validação. Prefira o scanner [21]. Continuar?" -Strong)) { break }
                    Invoke-WOHardwareChange -Description "Offset de core $v MHz em $($dev.Name)" -Experimental:$exp -Action { Set-WOGpuClockOffset -Device $dev -Domain Core -OffsetMHz ([int]$v) }
                }
            }
            '2' {
                $v = Read-WOInput -Prompt "Offset de memória em MHz ($($s.MemOffsetMin) a $($s.MemOffsetMax); 0 = padrão):"
                if ($v -match '^-?\d+$') {
                    if ([int]$v -gt 500 -and -not (Confirm-WOAction -Message "Offset de memória +$v MHz sem validação (erros de memória podem não gerar artefatos visíveis). Continuar?" -Strong)) { break }
                    Invoke-WOHardwareChange -Description "Offset de memória $v MHz em $($dev.Name)" -Experimental:([int]$v -gt 0) -Action { Set-WOGpuClockOffset -Device $dev -Domain Memory -OffsetMHz ([int]$v) }
                }
            }
            '3' {
                $v = Read-WOInput -Prompt "Power limit em W ($($s.PowerMinW)-$($s.PowerMaxW)) ou em % do padrão (ex.: 80%):"
                $w = if ($v -match '^(\d+)%$') { [math]::Round([double]$s.PowerDefaultW * [int]$Matches[1] / 100, 0) } elseif ($v -match '^\d+([.,]\d+)?$') { [double]($v -replace ',', '.') } else { $null }
                if ($w) { Invoke-WOHardwareChange -Description "Power limit $w W em $($dev.Name)" -Experimental:($w -gt $s.PowerDefaultW) -Action { Set-WOGpuPowerLimit -Device $dev -Watts $w } }
            }
            '4' {
                $v = Read-WOInput -Prompt "Limite de temperatura em °C ($($s.TempLimitMinC)-$($s.TempLimitMaxC)):"
                if ($v -match '^\d+$') { Invoke-WOHardwareChange -Description "Limite de temperatura $v °C em $($dev.Name)" -Action { Set-WOGpuTempLimit -Device $dev -Celsius ([int]$v) } }
            }
            '5' {
                $v = Read-WOInput -Prompt "Clock máximo do núcleo em MHz (até $($s.MaxCoreMHz); R = remover trava):"
                if ($v -match '^[Rr]$') { Invoke-WOHardwareChange -Description "Remover trava de clocks em $($dev.Name)" -Action { Set-WOGpuLockedClocks -Device $dev -Reset } }
                elseif ($v -match '^\d+$') { Invoke-WOHardwareChange -Description "Travar clock máximo em $v MHz em $($dev.Name)" -Action { Set-WOGpuLockedClocks -Device $dev -MinMHz 0 -MaxMHz ([int]$v) } }
            }
            '6' {
                if (Confirm-WOAction -Message 'Restaurar offsets, power limit, clocks e ventoinhas ao padrão do driver?') { if (Start-WOHardwareSession -Reason 'Padrões do driver') { try { Reset-WOGpuDriverDefaults } finally { Stop-WOBackupSession } }; Set-WOHardwareState -Status Stock -Description 'Padrões do driver' }
            }
            '7' { Save-WOCurrentHardwareAsProfile }
            '8' { Add-WOGpuExternalToolNotes -Device $dev; Show-WOManualNotes }
            default { return }
        }
        Wait-WOKey
    }
}

function Add-WOGpuExternalToolNotes {
    param([Parameter(Mandatory)] $Device)
    switch ($Device.Vendor) {
        'NVIDIA' {
            Add-WOManualNote -Area 'GPU - MSI Afterburner' -Text 'Curva V/F (Ctrl+F): escolha um ponto de tensão (ex.: 900-950 mV), arraste-o até o clock desejado, aplique e nivele os pontos à direita (Shift+arrastar). Teste em jogos e em um stress test; reduza 15 MHz se houver travamentos.'
            Add-WOManualNote -Area 'GPU - MSI Afterburner' -Text 'Não habilite "Unlock voltage control/monitoring" para aumentar tensão; o ganho é pequeno e o risco/temperatura aumentam.'
        }
        'AMD' {
            Add-WOManualNote -Area 'GPU - AMD Adrenalin' -Text 'Desempenho > Ajuste > Ajuste manual: GPU Tuning (frequência máx. e tensão em mV para undervolt), VRAM Tuning (frequência máx., timing rápido), Power Tuning (limite de energia +/-%), Fan Tuning (curva). Comece reduzindo a tensão em passos de 10-20 mV e teste.'
            Add-WOManualNote -Area 'GPU - AMD Adrenalin' -Text 'Use "Salvar perfil" no Adrenalin; após travamento, o driver restaura os padrões automaticamente.'
        }
        'Intel' {
            Add-WOManualNote -Area 'GPU - Intel Arc' -Text 'Intel Graphics Software > Desempenho: GPU Performance Boost, Voltage Offset, Power Limit e Temperature Limit. Mantenha ReBAR ativo na BIOS.'
        }
    }
}
