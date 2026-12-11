#requires -Version 5.1
<#
.SYNOPSIS
    Base de segurança do motor de hardware: pontes nativas, termo de risco, limites, eventos de
    instabilidade, estado para recuperação, matriz de compatibilidade e classificação de suporte.

.DESCRIPTION
    Classificação usada em todo o motor de hardware:
      FULL SUPPORT            leitura e alteração por interface oficial documentada
      READ ONLY               somente monitoramento
      EXTERNAL TOOL REQUIRED  exige ferramenta externa compatível (Afterburner, Adrenalin, XTU, Ryzen Master, HWiNFO...)
      BIOS REQUIRED           exige configuração na BIOS/UEFI (instruções fornecidas)
      UNSUPPORTED             indisponível para o hardware detectado

    Regras invioláveis: nenhuma alteração de tensão; nenhum driver de terceiros, não assinado ou com
    acesso direto a hardware (ex.: WinRing0); nenhuma tentativa de contornar bloqueios de hardware,
    firmware ou proteções do fabricante; nenhuma proteção térmica/elétrica é desativada.
#>

$global:WONativeDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'native'
$global:WOSupport = @{ Full = 'FULL SUPPORT'; Read = 'READ ONLY'; External = 'EXTERNAL TOOL REQUIRED'; Bios = 'BIOS REQUIRED'; None = 'UNSUPPORTED' }
$global:WOHwRiskAccepted = $false

function Import-WONativeBridge {
    <# Compila (uma vez por processo) uma ponte C# de native\. Retorna $true se o tipo estiver disponível. #>
    param([Parameter(Mandatory)] [ValidateSet('NVML', 'ADL', 'HWiNFO', 'Stress')] [string] $Name)
    $map = @{
        NVML   = @{ File = 'NVIDIA\NvmlBridge.cs'; Type = 'WOWin32.NVIDIA.Nvml'; Refs = @() }
        ADL    = @{ File = 'AMD\AdlBridge.cs'; Type = 'WOWin32.AMD.Adl'; Refs = @() }
        HWiNFO = @{ File = 'Common\HwInfoReader.cs'; Type = 'WOWin32.HWiNFO.SharedMemory'; Refs = @('System.Core') }
        Stress = @{ File = 'Common\StressKernels.cs'; Type = 'WOWin32.Stress.CpuStressRun'; Refs = @() }
    }
    $m = $map[$Name]
    if ($m.Type -as [type]) { return $true }
    $file = Join-Path $global:WONativeDir $m.File
    try {
        $code = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8)
        $p = @{ TypeDefinition = $code; Language = 'CSharp'; ErrorAction = 'Stop' }
        if ($m.Refs.Count) { $p.ReferencedAssemblies = $m.Refs }
        Add-Type @p
        return [bool]($m.Type -as [type])
    } catch {
        Write-WOLog -Level WARNING -Message "Ponte nativa $Name indisponível: $($_.Exception.Message)"
        return $false
    }
}

function Get-WOHardwareLimits {
    $cfg = Read-WOJsonFile -Path (Join-Path $global:WO.ConfigDir 'hardware-limits.json')
    if (-not $cfg) {
        $cfg = [ordered]@{ CpuWarnC = 90; CpuAbortC = 95; GpuWarnC = 83; GpuAbortC = 88; GpuHotspotAbortC = 105; VramAbortC = 100; NvmeAbortC = 75; GpuPowerAbortPercentOfMax = 103; FanMinimumPercent = 30; FanFailsafeTempC = 85; SensorTimeoutSeconds = 5
            Scanner = [ordered]@{ CoreOffsetStepMHz = 15; MemOffsetStepMHz = 50; CoreOffsetCapMHz = 250; MemOffsetCapMHz = 1000; StepTestSeconds = 60; ValidationSeconds = 900; PerformanceToleranceRatio = 0.01; SafetyMarginSteps = 1; UndervoltClockStepMHz = 30; UndervoltMaxPerformanceLossRatio = 0.03 }
            Stress = [ordered]@{ DefaultMinutes = 10; MemoryTestMaxPercentOfAvailable = 70 } }
    }
    return $cfg
}

function New-WOCapability {
    param(
        [Parameter(Mandatory)] [string] $Component, [string] $Device = '', [Parameter(Mandatory)] [string] $Feature,
        [Parameter(Mandatory)] [ValidateSet('FULL SUPPORT', 'READ ONLY', 'EXTERNAL TOOL REQUIRED', 'BIOS REQUIRED', 'UNSUPPORTED')] [string] $Support,
        [string] $Interface = '', [string] $Detail = ''
    )
    return [pscustomobject]@{ Component = $Component; Device = $Device; Feature = $Feature; Support = $Support; Interface = $Interface; Detail = $Detail }
}

function Get-WOSupportColor {
    param([string] $Support)
    switch ($Support) { 'FULL SUPPORT' { 'Green' } 'READ ONLY' { 'Cyan' } 'EXTERNAL TOOL REQUIRED' { 'Yellow' } 'BIOS REQUIRED' { 'DarkYellow' } default { 'DarkGray' } }
}

function Show-WOCapabilityTable {
    param([Parameter(Mandatory)] [object[]] $Capabilities)
    foreach ($g in ($Capabilities | Group-Object Component)) {
        Write-WOSection $g.Name
        foreach ($c in $g.Group) {
            Write-Host ('  {0,-46} ' -f $c.Feature) -NoNewline -ForegroundColor Gray
            Write-Host ('{0,-23}' -f $c.Support) -NoNewline -ForegroundColor (Get-WOSupportColor $c.Support)
            Write-Host (' {0}' -f $c.Interface) -ForegroundColor DarkGray
            if ($c.Detail) { Write-Host ('{0,50}{1}' -f '', $c.Detail) -ForegroundColor DarkGray }
        }
    }
}

# ---------------------------------------------------------------------------
# Termo de risco
# ---------------------------------------------------------------------------
function Confirm-WOHardwareRisk {
    <# Exibido antes de qualquer overclock/undervolt/teste de carga. Aceite vale apenas para esta execução. #>
    if ($global:WOHwRiskAccepted) { return $true }
    if ($global:WO.DryRun) { return $true }
    Write-Host ''
    Write-Host '  ======================== AVISO IMPORTANTE ========================' -ForegroundColor Yellow
    Write-Host '  Overclock, undervolt e testes de estresse podem causar travamentos,' -ForegroundColor Yellow
    Write-Host '  reinicializações, corrupção ou PERDA DE DADOS, e podem afetar a GARANTIA' -ForegroundColor Yellow
    Write-Host '  conforme a política do fabricante. Salve seu trabalho antes de continuar.' -ForegroundColor Yellow
    Write-Host '  Esta ferramenta: nunca altera tensão; não desativa proteções térmicas ou' -ForegroundColor Gray
    Write-Host '  elétricas; respeita os limites do driver; monitora sensores e reverte' -ForegroundColor Gray
    Write-Host '  automaticamente ao detectar instabilidade, quando tecnicamente possível.' -ForegroundColor Gray
    Write-Host '  ===================================================================' -ForegroundColor Yellow
    if ($global:WO.NonInteractive) { return $false }
    $a = Read-WOInput -Prompt 'Digite ACEITO para continuar:'
    $global:WOHwRiskAccepted = ($a -ceq 'ACEITO')
    Write-WOLog -Level INFO -Message "Termo de risco de hardware: $(if ($global:WOHwRiskAccepted) { 'aceito' } else { 'recusado' })"
    return $global:WOHwRiskAccepted
}

# ---------------------------------------------------------------------------
# Eventos de instabilidade (somente leitura)
# ---------------------------------------------------------------------------
function Get-WOStabilityEvents {
    <# Eventos que indicam instabilidade de hardware/driver desde -Since. #>
    param([datetime] $Since = (Get-Date).AddHours(-24), [int] $Max = 200)
    $queries = @(
        @{ Category = 'WHEA (erro de hardware)'; Filter = @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger' } },
        @{ Category = 'Driver de vídeo reiniciado (TDR)'; Filter = @{ LogName = 'System'; ProviderName = 'Display'; Id = 4101 } },
        @{ Category = 'Driver NVIDIA (Xid)'; Filter = @{ LogName = 'System'; ProviderName = 'nvlddmkm' } },
        @{ Category = 'Driver AMD'; Filter = @{ LogName = 'System'; ProviderName = 'amdkmdag' } },
        @{ Category = 'Driver AMD'; Filter = @{ LogName = 'System'; ProviderName = 'amdwddmg' } },
        @{ Category = 'Reinicialização inesperada (Kernel-Power 41)'; Filter = @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41 } },
        @{ Category = 'Desligamento inesperado (6008)'; Filter = @{ LogName = 'System'; ProviderName = 'EventLog'; Id = 6008 } },
        @{ Category = 'Falha de aplicativo'; Filter = @{ LogName = 'Application'; ProviderName = 'Application Error'; Id = 1000 } },
        @{ Category = 'Travamento de GPU (LiveKernelEvent)'; Filter = @{ LogName = 'Application'; ProviderName = 'Windows Error Reporting'; Id = 1001 }; Match = 'LiveKernelEvent' }
    )
    $out = @()
    foreach ($q in $queries) {
        $f = @{} + $q.Filter
        $f.StartTime = $Since
        try {
            $events = @(Get-WinEvent -FilterHashtable $f -MaxEvents $Max -ErrorAction Stop)
            foreach ($e in $events) {
                $msg = "$($e.Message)"
                if ($q.Match -and $msg -notmatch $q.Match) { continue }
                $first = ($msg -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
                $out += [pscustomobject]@{ Time = $e.TimeCreated; Category = $q.Category; Provider = $e.ProviderName; Id = $e.Id; Level = $e.LevelDisplayName; Message = "$first" }
            }
        } catch { }   # nenhum evento ou provedor inexistente
    }
    return @($out | Sort-Object Time -Descending)
}

function Show-WOStabilityEvents {
    param([datetime] $Since = (Get-Date).AddDays(-7))
    Write-WOSection "Eventos de instabilidade desde $($Since.ToString('yyyy-MM-dd HH:mm'))"
    $ev = @(Get-WOStabilityEvents -Since $Since)
    if ($ev.Count -eq 0) { Write-WOStatus -Status SUCCESS -Message 'Nenhum evento de instabilidade encontrado.' -NoRecord; return $ev }
    foreach ($g in ($ev | Group-Object Category)) {
        Write-Host ("  {0}: {1} evento(s), último em {2}" -f $g.Name, $g.Count, ($g.Group | Select-Object -First 1).Time) -ForegroundColor Yellow
        foreach ($e in ($g.Group | Select-Object -First 2)) { Write-Host ("     {0}" -f $(if ($e.Message.Length -gt 110) { $e.Message.Substring(0, 107) + '...' } else { $e.Message })) -ForegroundColor DarkGray }
    }
    return $ev
}

# ---------------------------------------------------------------------------
# Estado de hardware e recuperação após reinício inesperado
# ---------------------------------------------------------------------------
function Get-WOHardwareStatePath { return (Join-Path (Join-Path $global:WO.Root 'profiles') '.hardware-state.json') }

function Set-WOHardwareState {
    <# Registra o estado ANTES de aplicar algo experimental (persistido em disco imediatamente). #>
    param([Parameter(Mandatory)] [ValidateSet('Stock', 'Applying', 'Testing', 'Validated', 'Experimental')] [string] $Status, [string] $Description = '', [string] $ProfileName = '')
    $dir = Split-Path (Get-WOHardwareStatePath) -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $state = [ordered]@{ Status = $Status; Description = $Description; Profile = $ProfileName; Time = (Get-Date).ToString('o'); Pid = $PID
        Session = if ($global:WO.Session) { $global:WO.Session.Path } else { $null } }
    Write-WOJsonFile -Path (Get-WOHardwareStatePath) -Object $state
}

function Get-WOHardwareState { return (Read-WOJsonFile -Path (Get-WOHardwareStatePath)) }

function Test-WOHardwareRecovery {
    <#
        Chamado na inicialização. Se o último estado era Applying/Testing/Experimental e houve reinício
        desde então, informa (com eventos Kernel-Power/WHEA) e oferece restaurar. Nada é aplicado sozinho.
    #>
    $state = Get-WOHardwareState
    if (-not $state -or $state.Status -in 'Stock', 'Validated') { return }
    $since = [datetime]$state.Time
    $boot = $null
    try { $boot = (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime } catch { }
    $rebooted = ($boot -and $boot -gt $since)
    $alive = $false
    if (-not $rebooted -and $state.Pid) { $alive = [bool](Get-Process -Id ([int]$state.Pid) -ErrorAction SilentlyContinue) }
    if ($alive -and [int]$state.Pid -ne $PID) { return }   # outra instância ainda em execução
    Write-WOHeader 'Recuperação de hardware'
    Write-WOStatus -Status WARNING -Message ("A última operação de hardware ('{0}', estado {1}) não foi concluída{2}." -f $state.Description, $state.Status, $(if ($rebooted) { ' e o computador foi reiniciado depois dela' } else { '' })) -NoRecord
    $ev = @(Get-WOStabilityEvents -Since $since | Where-Object { $_.Category -match 'Kernel-Power|inesperado|WHEA|TDR|Xid|LiveKernel' })
    foreach ($e in ($ev | Select-Object -First 5)) { Write-Host ("  {0:yyyy-MM-dd HH:mm}  {1}" -f $e.Time, $e.Category) -ForegroundColor Yellow }
    if ($rebooted) { Write-Host '  Ajustes de GPU via driver (offsets, limites, clocks travados, ventoinha manual) não persistem após reiniciar.' -ForegroundColor Gray }
    if ($state.Profile) { Set-WOHardwareProfileFlag -Name $state.Profile -Unstable }
    if (Confirm-WOAction -Message 'Restaurar agora as configurações de hardware originais registradas?') { Restore-WOHardwareDefaults }
    else { Set-WOHardwareState -Status Stock -Description 'Recuperação dispensada pelo usuário' }
}

# ---------------------------------------------------------------------------
# Restauração de hardware
# ---------------------------------------------------------------------------
function Get-WOHardwareSessions {
    return @(Get-WOBackupSessions | Where-Object { (Read-WOJsonFile -Path (Join-Path $_.Path 'session.json')).Category -eq 'Hardware' })
}

function Restore-WOHardwareDefaults {
    <#
        Modo de emergência: reverte todas as sessões de hardware (mais recente primeiro) e, além disso,
        redefine para o padrão do driver tudo o que for suportado (mesmo sem journal).
    #>
    param([switch] $DryRun)
    Write-WOHeader 'Restaurar configurações de hardware'
    if (-not $DryRun -and -not $global:WO.IsAdmin -and -not $global:WO.TestMode) { Write-WOStatus -Status ERROR -Message 'Requer administrador.'; return }
    foreach ($s in Get-WOHardwareSessions | Where-Object { $_.Pending -gt 0 }) { Restore-WOSession -SessionPath $s.Path -DryRun:$DryRun }
    if (Get-Command Reset-WOGpuDriverDefaults -ErrorAction SilentlyContinue) { Reset-WOGpuDriverDefaults -DryRun:$DryRun }
    if (-not $DryRun) { Set-WOHardwareState -Status Stock -Description 'Restauração de hardware' }
    Show-WOManualNotes
    Write-Host '  Configurações feitas pela BIOS ou por ferramentas externas (Afterburner, Adrenalin, XTU, Ryzen Master)' -ForegroundColor DarkGray
    Write-Host '  devem ser restauradas nelas (perfil padrão / "Load Optimized Defaults" na BIOS).' -ForegroundColor DarkGray
}

# ---------------------------------------------------------------------------
# Inventário avançado de plataforma
# ---------------------------------------------------------------------------
function Get-WOPlatformInfo {
    $bios = Get-WOCim -ClassName Win32_BIOS
    $board = Get-WOCim -ClassName Win32_BaseBoard
    $product = "$($board.Product)"
    # Chipset deduzido do nome da placa (Z790, B650E, X670...) ou do controlador LPC/eSPI da Intel.
    $chipset = $null
    if ($product -match '\b([ZBHXQWA]\d{3}[A-Z]?)\b') { $chipset = $Matches[1] }
    if (-not $chipset) {
        $lpc = Get-WOCim -ClassName Win32_PnPEntity -Filter "Name LIKE '%LPC%' OR Name LIKE '%eSPI%'"
        $n = (@($lpc) | Select-Object -First 1).Name
        if ($n -match '\b([ZBHXQWA]\d{3}[A-Z]?)\b') { $chipset = $Matches[1] }
    }
    return [pscustomobject]@{
        BoardManufacturer = "$($board.Manufacturer)".Trim(); BoardProduct = $product.Trim(); BoardVersion = "$($board.Version)".Trim()
        Chipset = $chipset; ChipsetSource = if ($chipset) { 'deduzido do nome da placa/controlador' } else { 'não identificado' }
        BiosVersion = "$($bios.SMBIOSBIOSVersion)".Trim(); BiosDate = $bios.ReleaseDate; BiosVendor = "$($bios.Manufacturer)".Trim()
    }
}

function Get-WOHardwareCompatibility {
    <# Matriz dinâmica de compatibilidade (componente x funcionalidade x suporte). #>
    $hw = Get-WOHardwareInfo
    $caps = @()
    $caps += @(Get-WOCpuCapabilities -Hardware $hw)
    foreach ($g in Get-WOGpuTuningDevices) { $caps += @(Get-WOGpuCapabilities -Device $g) }
    $caps += @(Get-WORamCapabilities -Hardware $hw)
    $caps += @(Get-WOFanCapabilities -Hardware $hw)
    $caps += @(Get-WOSensorCapabilities -Hardware $hw)
    return $caps
}

function Show-WOCompatibilityReport {
    Write-WOHeader 'Relatório de compatibilidade de hardware'
    $hw = Get-WOHardwareInfo
    $plat = Get-WOPlatformInfo
    Write-WOKeyValue 'Placa-mãe' ("{0} {1}" -f $plat.BoardManufacturer, $plat.BoardProduct)
    Write-WOKeyValue 'Chipset' ("{0} ({1})" -f $plat.Chipset, $plat.ChipsetSource)
    Write-WOKeyValue 'BIOS' ("{0} {1:yyyy-MM-dd} {2}" -f $plat.BiosVersion, $plat.BiosDate, $(if ($plat.BiosVendor) { "($($plat.BiosVendor))" } else { '' }))
    Write-WOKeyValue 'CPU' $hw.CPU.Name
    $caps = @(Get-WOHardwareCompatibility)
    Show-WOCapabilityTable -Capabilities $caps
    Write-WOSection 'Resumo'
    foreach ($g in ($caps | Group-Object Support | Sort-Object Name)) { Write-Host ('  {0,-24} {1}' -f $g.Name, $g.Count) -ForegroundColor (Get-WOSupportColor $g.Name) }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $json = Join-Path $global:WO.LogDir "Compatibilidade_$stamp.json"
    Write-WOJsonFile -Path $json -Object ([ordered]@{ Time = (Get-Date).ToString('o'); Platform = $plat; Cpu = $hw.CPU.Name; Gpus = @($hw.GPUs | ForEach-Object { $_.Name }); Capabilities = $caps })
    $md = Join-Path $global:WO.LogDir "Compatibilidade_$stamp.md"
    $lines = @("# Compatibilidade de hardware", '', "- Data: $(Get-Date -Format 'yyyy-MM-dd HH:mm')", "- Placa: $($plat.BoardManufacturer) $($plat.BoardProduct) | BIOS $($plat.BiosVersion)", "- CPU: $($hw.CPU.Name)", '', '| Componente | Funcionalidade | Suporte | Interface | Detalhe |', '|---|---|---|---|---|')
    foreach ($c in $caps) { $lines += "| $($c.Component) | $($c.Feature) | $($c.Support) | $($c.Interface) | $($c.Detail -replace '\|', '/') |" }
    [IO.File]::WriteAllLines($md, $lines, (New-Object Text.UTF8Encoding($true)))
    Write-Host ''
    Write-Host "  Relatório: $md" -ForegroundColor DarkGray
    Write-Host "  Dados:     $json" -ForegroundColor DarkGray
}
