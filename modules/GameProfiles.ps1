#requires -Version 5.1
<#
.SYNOPSIS
    Perfis de hardware (STOCK, ECO, SILENT, GAMING, PERFORMANCE, COMPETITIVE, MAX PERFORMANCE, CUSTOM)
    e Game Profile Engine.

.DESCRIPTION
    Perfis são derivados do PRÓPRIO hardware: percentuais do power limit padrão do firmware e
    resultados de scanners validados nesta máquina (profiles\hardware\scanner-results.json).
    Não há valores universais de overclock. Perfis com overclock só ficam disponíveis com resultados
    validados; perfis CUSTOM com overclock precisam ser validados ([25] > Validar) antes de serem
    aplicados automaticamente pelo Game Profile Engine.

    Game Profile Engine: observa apenas a LISTA DE PROCESSOS (Get-Process) a cada 2 s. Nenhuma
    injeção, leitura de memória, hook ou overlay: compatível com anticheats. Ao fechar o jogo, volta
    ao perfil padrão. Nada é aplicado na inicialização do Windows (não cria tarefas nem serviços).
#>

$global:WOProfileKeys = @('CpuBoostMode', 'CpuMaxFrequencyMHz', 'GpuPowerLimitPercent', 'GpuCoreOffsetMHz', 'GpuMemOffsetMHz', 'GpuLockedMaxMHz', 'GpuTempLimitC', 'GpuFanCurve')
$global:WOGameSuggestions = @(
    @{ Exe = 'cs2.exe'; Game = 'Counter-Strike 2'; Profile = 'COMPETITIVE' },
    @{ Exe = 'VALORANT-Win64-Shipping.exe'; Game = 'Valorant'; Profile = 'COMPETITIVE' },
    @{ Exe = 'Cyberpunk2077.exe'; Game = 'Cyberpunk 2077'; Profile = 'PERFORMANCE' },
    @{ Exe = 'Code.exe'; Game = 'Ambiente de desenvolvimento (VS Code)'; Profile = 'SILENT' }
)

function Get-WOHardwareProfileDir {
    $d = Join-Path (Join-Path $global:WO.Root 'profiles') 'hardware'
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    return $d
}

# ---------------------------------------------------------------------------
# Resultados validados de scanners e flags de perfil
# ---------------------------------------------------------------------------
function Get-WOScannerResults { $r = Read-WOJsonFile -Path (Join-Path (Get-WOHardwareProfileDir) 'scanner-results.json'); if ($r) { return $r } else { return [ordered]@{} } }

function Save-WOScannerResult {
    param($Device, [Parameter(Mandatory)] [string] $Key, [Parameter(Mandatory)] [int] $Value, $Evidence)
    $all = Get-WOScannerResults
    $id = if ($Device) { "$($Device.Uuid)|$Key" } else { "CPU|$Key" }
    $all[$id] = [ordered]@{ Key = $Key; Value = $Value; Device = if ($Device) { $Device.Name } else { (Get-WOHardwareInfo).CPU.Name }; Uuid = if ($Device) { $Device.Uuid } else { $null }
        ValidatedAt = (Get-Date).ToString('o'); Hardware = Get-WOHardwareFingerprint; GainRatio = if ($Evidence) { $Evidence.GainRatio } else { $null } }
    Write-WOJsonFile -Path (Join-Path (Get-WOHardwareProfileDir) 'scanner-results.json') -Object $all
    Write-WOStatus -Status SUCCESS -Message "Resultado validado salvo: $Key = $Value" -NoRecord
}

function Get-WOScannerValue {
    <# Valor validado para ESTE hardware (CPU/GPU idênticos); $null se inexistente. #>
    param($Device, [Parameter(Mandatory)] [string] $Key)
    $id = if ($Device) { "$($Device.Uuid)|$Key" } else { "CPU|$Key" }
    $all = Get-WOScannerResults
    if (-not $all.Contains($id)) { return $null }
    $r = $all[$id]
    $fp = Get-WOHardwareFingerprint
    if ("$($r.Hardware.Cpu)" -ne "$($fp.Cpu)") { return $null }
    if ("$($r.Hardware.Bios)" -ne "$($fp.Bios)") { Write-WOLog -Level WARNING -Message "BIOS mudou desde a validação de $Key; revalide." }
    return [int]$r.Value
}

function Get-WOProfileFlags { $f = Read-WOJsonFile -Path (Join-Path (Get-WOHardwareProfileDir) 'profile-flags.json'); if ($f) { return $f } else { return [ordered]@{} } }

function Set-WOHardwareProfileFlag {
    param([Parameter(Mandatory)] [string] $Name, [switch] $Validated, [switch] $Unstable, [switch] $Clear)
    $flags = Get-WOProfileFlags
    if (-not $flags.Contains($Name) -or $Clear) { $flags[$Name] = [ordered]@{} }
    if ($Validated) { $flags[$Name]['Validated'] = $true; $flags[$Name]['ValidatedAt'] = (Get-Date).ToString('o'); $flags[$Name]['Unstable'] = $false }
    if ($Unstable) { $flags[$Name]['Unstable'] = $true; $flags[$Name]['UnstableAt'] = (Get-Date).ToString('o'); $flags[$Name]['Validated'] = $false }
    Write-WOJsonFile -Path (Join-Path (Get-WOHardwareProfileDir) 'profile-flags.json') -Object $flags
}

# ---------------------------------------------------------------------------
# Definição dos perfis
# ---------------------------------------------------------------------------
function New-WOHardwareProfile {
    param([string] $Name, [string] $Description, [string] $Kind = 'BuiltIn', [hashtable] $Settings = @{}, [bool] $Available = $true, [string] $Reason = '')
    $s = [ordered]@{}; foreach ($k in $global:WOProfileKeys) { $s[$k] = if ($Settings.ContainsKey($k)) { $Settings[$k] } else { $null } }
    $oc = (([int]$s.GpuCoreOffsetMHz) -gt 0) -or (([int]$s.GpuMemOffsetMHz) -gt 0)
    $flags = Get-WOProfileFlags
    $f = if ($flags.Contains($Name)) { $flags[$Name] } else { @{} }
    $validated = if ($Kind -eq 'BuiltIn') { $true } else { [bool]$f.Validated }
    return [pscustomobject]@{ Name = $Name; Description = $Description; Kind = $Kind; Settings = $s; Available = $Available; Reason = $Reason; HasOverclock = $oc; Validated = $validated; Unstable = [bool]$f.Unstable }
}

function Get-WOHardwareProfiles {
    $nv = @(Get-WOGpuTuningDevices | Where-Object { $_.Backend -eq 'NVML' }) | Select-Object -First 1
    $core = if ($nv) { Get-WOScannerValue -Device $nv -Key 'CoreOffsetMHz' } else { $null }
    $mem = if ($nv) { Get-WOScannerValue -Device $nv -Key 'MemoryOffsetMHz' } else { $null }
    $effLock = if ($nv) { Get-WOScannerValue -Device $nv -Key 'EfficientLockedMaxMHz' } else { $null }
    $effOff = if ($nv) { Get-WOScannerValue -Device $nv -Key 'EfficientCoreOffsetMHz' } else { $null }
    $cpuEff = Get-WOScannerValue -Device $null -Key 'CpuEfficientMaxMHz'
    $lim = Get-WOHardwareLimits
    $hasOc = ($null -ne $core -or $null -ne $mem)
    $list = @(
        (New-WOHardwareProfile -Name 'STOCK' -Description 'Configurações originais do fabricante: reverte todas as alterações de hardware registradas e devolve a GPU aos padrões do driver.'),
        (New-WOHardwareProfile -Name 'ECO' -Description 'Eficiência: boost eficiente, limite de frequência validado (se houver), GPU a 80% do power limit padrão e undervolt validado (se houver).' -Settings @{
                CpuBoostMode = 3; CpuMaxFrequencyMHz = $cpuEff; GpuPowerLimitPercent = $(if ($nv) { 80 } else { $null }); GpuLockedMaxMHz = $effLock; GpuCoreOffsetMHz = $effOff; GpuFanCurve = $(if ($nv) { 'Auto' } else { $null }) }),
        (New-WOHardwareProfile -Name 'SILENT' -Description 'Ruído mínimo respeitando limites térmicos: boost eficiente, GPU a 70% do power limit padrão, curva de ventoinha Silencioso (100% até o limite de segurança).' -Settings @{
                CpuBoostMode = 3; CpuMaxFrequencyMHz = $cpuEff; GpuPowerLimitPercent = $(if ($nv) { 70 } else { $null }); GpuLockedMaxMHz = $effLock; GpuCoreOffsetMHz = $effOff; GpuFanCurve = $(if ($nv) { 'Silencioso' } else { $null }) }),
        (New-WOHardwareProfile -Name 'GAMING' -Description 'Equilíbrio: clocks e limites de fábrica, boost agressivo, sem limite de frequência e ventoinha automática.' -Settings @{
                CpuBoostMode = 2; CpuMaxFrequencyMHz = 0; GpuPowerLimitPercent = $(if ($nv) { 100 } else { $null }); GpuCoreOffsetMHz = $(if ($nv) { 0 } else { $null }); GpuMemOffsetMHz = $(if ($nv) { 0 } else { $null }); GpuLockedMaxMHz = $(if ($nv) { 0 } else { $null }); GpuFanCurve = $(if ($nv) { 'Auto' } else { $null }) }),
        (New-WOHardwareProfile -Name 'PERFORMANCE' -Description 'Desempenho com ajustes validados nesta máquina com margem extra (offsets validados - 1 passo), power limit máximo permitido pelo firmware.' -Settings @{
                CpuBoostMode = 2; CpuMaxFrequencyMHz = 0; GpuPowerLimitPercent = $(if ($nv) { 'Max' } else { $null }); GpuCoreOffsetMHz = $(if ($null -ne $core) { [math]::Max(0, $core - [int]$lim.Scanner.CoreOffsetStepMHz) } elseif ($nv) { 0 } else { $null })
                GpuMemOffsetMHz = $(if ($null -ne $mem) { [math]::Max(0, $mem - [int]$lim.Scanner.MemOffsetStepMHz) } elseif ($nv) { 0 } else { $null }); GpuLockedMaxMHz = $(if ($nv) { 0 } else { $null }); GpuFanCurve = $(if ($nv) { 'Auto' } else { $null }) }),
        (New-WOHardwareProfile -Name 'COMPETITIVE' -Description 'Consistência de frametime e desempenho sustentado: PERFORMANCE + curva de ventoinha Desempenho (evita perda de boost por temperatura).' -Settings @{
                CpuBoostMode = 2; CpuMaxFrequencyMHz = 0; GpuPowerLimitPercent = $(if ($nv) { 'Max' } else { $null }); GpuCoreOffsetMHz = $(if ($null -ne $core) { [math]::Max(0, $core - [int]$lim.Scanner.CoreOffsetStepMHz) } elseif ($nv) { 0 } else { $null })
                GpuMemOffsetMHz = $(if ($null -ne $mem) { [math]::Max(0, $mem - [int]$lim.Scanner.MemOffsetStepMHz) } elseif ($nv) { 0 } else { $null }); GpuLockedMaxMHz = $(if ($nv) { 0 } else { $null }); GpuFanCurve = $(if ($nv) { 'Desempenho' } else { $null }) }),
        (New-WOHardwareProfile -Name 'MAX PERFORMANCE' -Description 'Maior desempenho ENCONTRADO E VALIDADO pelo scanner neste hardware (offsets validados sem margem extra), power limit máximo e curva Desempenho.' -Available $hasOc -Reason $(if (-not $hasOc) { 'Requer resultado validado do Automatic Overclock Scanner [21] (GPU NVIDIA).' } else { '' }) -Settings @{
                CpuBoostMode = 2; CpuMaxFrequencyMHz = 0; GpuPowerLimitPercent = 'Max'; GpuCoreOffsetMHz = $core; GpuMemOffsetMHz = $mem; GpuLockedMaxMHz = 0; GpuFanCurve = 'Desempenho' })
    )
    foreach ($f in Get-ChildItem -LiteralPath (Get-WOHardwareProfileDir) -Filter 'custom_*.json' -ErrorAction SilentlyContinue) {
        try {
            $j = Read-WOJsonFile -Path $f.FullName
            $set = @{}; foreach ($k in $global:WOProfileKeys) { if ($j.Settings.Contains($k)) { $set[$k] = $j.Settings[$k] } }
            $list += New-WOHardwareProfile -Name $j.Name -Description "$($j.Description)" -Kind 'Custom' -Settings $set
        } catch { Write-WOLog -Level WARNING -Message "Perfil inválido ignorado: $($f.Name)" }
    }
    return $list
}

function Get-WOHardwareProfile { param([Parameter(Mandatory)] [string] $Name) return (Get-WOHardwareProfiles | Where-Object { $_.Name -eq $Name } | Select-Object -First 1) }

function Test-WOProfileSettings {
    <# Valida tipos/faixas de um conjunto de configurações (usado na importação e em perfis CUSTOM). #>
    param([Parameter(Mandatory)] $Settings)
    $p = @()
    foreach ($k in $Settings.Keys) { if ($global:WOProfileKeys -notcontains $k) { $p += "Chave desconhecida: $k" } }
    $s = $Settings
    if ($null -ne $s.CpuBoostMode -and ([int]$s.CpuBoostMode -lt 0 -or [int]$s.CpuBoostMode -gt 6)) { $p += 'CpuBoostMode deve estar entre 0 e 6.' }
    if ($null -ne $s.CpuMaxFrequencyMHz -and ([int]$s.CpuMaxFrequencyMHz -ne 0 -and ([int]$s.CpuMaxFrequencyMHz -lt 800 -or [int]$s.CpuMaxFrequencyMHz -gt 10000))) { $p += 'CpuMaxFrequencyMHz deve ser 0 ou entre 800 e 10000.' }
    if ($null -ne $s.GpuPowerLimitPercent -and "$($s.GpuPowerLimitPercent)" -ne 'Max' -and ([int]$s.GpuPowerLimitPercent -lt 30 -or [int]$s.GpuPowerLimitPercent -gt 150)) { $p += 'GpuPowerLimitPercent deve ser Max ou entre 30 e 150 (sempre limitado à faixa do firmware).' }
    foreach ($k in 'GpuCoreOffsetMHz', 'GpuMemOffsetMHz') { if ($null -ne $s[$k] -and ([int]$s[$k] -lt -1000 -or [int]$s[$k] -gt 3000)) { $p += "$k fora de uma faixa plausível." } }
    if ($null -ne $s.GpuLockedMaxMHz -and ([int]$s.GpuLockedMaxMHz -lt 0 -or [int]$s.GpuLockedMaxMHz -gt 5000)) { $p += 'GpuLockedMaxMHz inválido.' }
    if ($null -ne $s.GpuFanCurve -and $s.GpuFanCurve -ne 'Auto' -and -not (Get-WOFanCurves | Where-Object { $_.Name -eq $s.GpuFanCurve })) { $p += "Curva de ventoinha '$($s.GpuFanCurve)' não existe." }
    return $p
}

# ---------------------------------------------------------------------------
# Aplicação
# ---------------------------------------------------------------------------
function Invoke-WOHardwareProfile {
    param([Parameter(Mandatory)] [string] $Name, [switch] $Automatic, [switch] $Quiet)
    $p = Get-WOHardwareProfile -Name $Name
    if (-not $p) { Write-WOStatus -Status ERROR -Message "Perfil '$Name' não encontrado."; return $false }
    if ($p.Name -eq 'STOCK') { Restore-WOHardwareDefaults -DryRun:$global:WO.DryRun; return $true }
    if (-not $p.Available) { Write-WOStatus -Status SKIPPED -Message "$($p.Name): $($p.Reason)"; return $false }
    if ($p.Unstable) {
        if ($Automatic) { Write-WOStatus -Status SKIPPED -Message "$($p.Name) foi marcado como INSTÁVEL; não é aplicado automaticamente."; return $false }
        if (-not (Confirm-WOAction -Message "$($p.Name) foi marcado como instável após uma falha. Aplicar mesmo assim?" -Strong)) { return $false }
    }
    if ($p.HasOverclock -and -not $p.Validated) {
        if ($Automatic) { Write-WOStatus -Status SKIPPED -Message "$($p.Name) contém overclock não validado; não é aplicado automaticamente."; return $false }
        if (-not (Confirm-WOAction -Message "$($p.Name) contém overclock NÃO validado. Aplicar manualmente?" -Strong)) { return $false }
    }
    if ($p.HasOverclock -and -not $Automatic -and -not (Confirm-WOHardwareRisk)) { return $false }
    if (-not (Start-WOHardwareSession -Reason "Perfil de hardware $($p.Name)")) { return $false }
    $ok = $true
    try {
        if (-not $global:WO.DryRun) { Set-WOHardwareState -Status $(if ($p.HasOverclock -and -not $p.Validated) { 'Experimental' } else { 'Applying' }) -Description "Perfil $($p.Name)" -ProfileName $p.Name }
        $s = $p.Settings
        $step = {
            param([string] $What, [scriptblock] $Do)
            try {
                $r = & $Do
                $st = switch ($r) { 'Simulated' { 'SIMULATED' } 'Unchanged' { 'SKIPPED' } default { 'SUCCESS' } }
                if (-not $Quiet -or $st -ne 'SKIPPED') { Write-WOStatus -Status $st -Message "$($p.Name): $What" -Id "hwprofile:$($p.Name)" }
            } catch { $script:hwProfileOk = $false; Write-WOStatus -Status ERROR -Message "$($p.Name): $What - $($_.Exception.Message)" -Id "hwprofile:$($p.Name)" }
        }
        $script:hwProfileOk = $true
        if ($null -ne $s.CpuBoostMode) { & $step "boost da CPU = $($global:WOBoostModes[[int]$s.CpuBoostMode])" { Set-WOCpuBoostMode -Mode ([int]$s.CpuBoostMode) } }
        if ($null -ne $s.CpuMaxFrequencyMHz) { & $step "frequência máx. da CPU = $(if ([int]$s.CpuMaxFrequencyMHz) { "$($s.CpuMaxFrequencyMHz) MHz" } else { 'sem limite' })" { Set-WOCpuMaxFrequency -MHz ([int]$s.CpuMaxFrequencyMHz) } }
        foreach ($d in Get-WOGpuTuningDevices) {
            if ($d.Backend -ne 'NVML') {
                if ((@($s.GpuPowerLimitPercent, $s.GpuCoreOffsetMHz, $s.GpuMemOffsetMHz) | Where-Object { $null -ne $_ }).Count -and -not $d.IsIntegrated) { Write-WOStatus -Status SKIPPED -Message "$($d.Name): ajustes de GPU = EXTERNAL TOOL REQUIRED (software do fabricante)." -NoRecord }
                continue
            }
            $g = Get-WONvmlState -Device $d
            if ($null -ne $s.GpuPowerLimitPercent -and $g.PowerDefaultW) {
                $w = if ("$($s.GpuPowerLimitPercent)" -eq 'Max') { [double]$g.PowerMaxW } else { [math]::Round([double]$g.PowerDefaultW * [int]$s.GpuPowerLimitPercent / 100, 0) }
                $w = [math]::Min([double]$g.PowerMaxW, [math]::Max([double]$g.PowerMinW, $w))
                & $step "power limit da GPU = $w W" { Set-WOGpuPowerLimit -Device $d -Watts $w }
            }
            if ($null -ne $s.GpuLockedMaxMHz) {
                if ([int]$s.GpuLockedMaxMHz -gt 0) { & $step "clock máx. da GPU = $($s.GpuLockedMaxMHz) MHz" { Set-WOGpuLockedClocks -Device $d -MinMHz 0 -MaxMHz ([int]$s.GpuLockedMaxMHz) } }
                else { & $step 'clocks da GPU padrão' { Set-WOGpuLockedClocks -Device $d -Reset } }
            }
            if ($null -ne $s.GpuCoreOffsetMHz -and $null -ne $g.CoreOffsetMax) { & $step "offset de core = $($s.GpuCoreOffsetMHz) MHz" { Set-WOGpuClockOffset -Device $d -Domain Core -OffsetMHz ([int]$s.GpuCoreOffsetMHz) } }
            if ($null -ne $s.GpuMemOffsetMHz -and $null -ne $g.MemOffsetMax) { & $step "offset de memória = $($s.GpuMemOffsetMHz) MHz" { Set-WOGpuClockOffset -Device $d -Domain Memory -OffsetMHz ([int]$s.GpuMemOffsetMHz) } }
            if ($null -ne $s.GpuTempLimitC -and $null -ne $g.TempLimitMaxC) { & $step "limite de temperatura = $($s.GpuTempLimitC) °C" { Set-WOGpuTempLimit -Device $d -Celsius ([int]$s.GpuTempLimitC) } }
            if ($s.GpuFanCurve -eq 'Auto' -and $g.FanCount -gt 0) { & $step 'ventoinha automática' { $r = 'Unchanged'; for ($f = 0; $f -lt $g.FanCount; $f++) { $r = Set-WOGpuFanSpeed -Device $d -Fan $f -Default }; $r } }
            elseif ($s.GpuFanCurve -and $s.GpuFanCurve -ne 'Auto' -and -not $Quiet) { Write-WOStatus -Status INFO -Message "Curva '$($s.GpuFanCurve)': ativa no Game Profile Engine [27] ou em [23] (precisa de um processo em execução)." -NoRecord }
        }
        $ok = $script:hwProfileOk
        if (-not $global:WO.DryRun) { Set-WOHardwareState -Status $(if ($p.HasOverclock -and -not $p.Validated) { 'Experimental' } else { 'Validated' }) -Description "Perfil $($p.Name)" -ProfileName $p.Name }
    } finally { if ($global:WO.Session) { Stop-WOBackupSession } }
    return $ok
}

function Save-WOCurrentHardwareAsProfile {
    $name = Read-WOInput -Prompt 'Nome do perfil CUSTOM:'
    if (-not $name -or $name -in 'STOCK', 'ECO', 'SILENT', 'GAMING', 'PERFORMANCE', 'COMPETITIVE', 'MAX PERFORMANCE') { Write-WOStatus -Status ERROR -Message 'Nome inválido ou reservado.' -NoRecord; return }
    $cpu = Get-WOCpuPowerState
    $set = [ordered]@{ CpuBoostMode = $cpu.BoostModeAC; CpuMaxFrequencyMHz = $cpu.MaxFrequencyAC }
    $nv = Get-WOGpuTuningDevices | Where-Object { $_.Backend -eq 'NVML' } | Select-Object -First 1
    if ($nv) {
        $g = Get-WONvmlState -Device $nv
        $set.GpuPowerLimitPercent = [int][math]::Round([double]$g.PowerLimitW / [double]$g.PowerDefaultW * 100)
        $set.GpuCoreOffsetMHz = $g.CoreOffsetMHz; $set.GpuMemOffsetMHz = $g.MemOffsetMHz
    }
    $path = Join-Path (Get-WOHardwareProfileDir) ("custom_{0}.json" -f ($name -replace '[^\w\-]', '_'))
    Write-WOJsonFile -Path $path -Object ([ordered]@{ Name = $name; Description = "Salvo em $(Get-Date -Format 'yyyy-MM-dd HH:mm')"; Settings = $set; Hardware = Get-WOHardwareFingerprint })
    Set-WOHardwareProfileFlag -Name $name -Clear
    Write-WOStatus -Status SUCCESS -Message "Perfil '$name' salvo (não validado). Valide em [25] antes de usá-lo no Game Profile Engine." -NoRecord
}

function Export-WOHardwareProfile {
    param([Parameter(Mandatory)] [string] $Name, [Parameter(Mandatory)] [string] $Path)
    $p = Get-WOHardwareProfile -Name $Name
    if (-not $p) { throw "Perfil '$Name' não encontrado." }
    Write-WOJsonFile -Path $Path -Object ([ordered]@{ Format = 'WindowsOptimizer.HardwareProfile/1'; Name = $p.Name; Description = $p.Description; Settings = $p.Settings; Hardware = Get-WOHardwareFingerprint; ExportedAt = (Get-Date).ToString('o') })
}

function Import-WOHardwareProfile {
    <# Importa como CUSTOM NÃO validado; recusa chaves/valores inválidos. #>
    param([Parameter(Mandatory)] [string] $Path)
    $j = Read-WOJsonFile -Path $Path
    if (-not $j -or $j.Format -ne 'WindowsOptimizer.HardwareProfile/1' -or -not $j.Settings) { throw 'Arquivo não é um perfil de hardware válido.' }
    $problems = @(Test-WOProfileSettings -Settings $j.Settings)
    if ($problems.Count) { throw ($problems -join ' ') }
    $name = "$($j.Name)"; if ($name -in 'STOCK', 'ECO', 'SILENT', 'GAMING', 'PERFORMANCE', 'COMPETITIVE', 'MAX PERFORMANCE') { $name = "$name (importado)" }
    $fp = Get-WOHardwareFingerprint
    $note = if ("$($j.Hardware.Cpu)" -ne "$($fp.Cpu)" -or (@($j.Hardware.Gpus) -join ';') -ne (@($fp.Gpus) -join ';')) { 'IMPORTADO DE OUTRO HARDWARE: valores de overclock precisam ser revalidados.' } else { 'Importado.' }
    Write-WOJsonFile -Path (Join-Path (Get-WOHardwareProfileDir) ("custom_{0}.json" -f ($name -replace '[^\w\-]', '_'))) -Object ([ordered]@{ Name = $name; Description = "$note $($j.Description)"; Settings = $j.Settings; Hardware = $j.Hardware })
    Set-WOHardwareProfileFlag -Name $name -Clear
    return $name
}

function Invoke-WOProfileValidation {
    <# Aplica o perfil e roda carga supervisionada; se estável, marca como validado. #>
    param([Parameter(Mandatory)] [string] $Name, [int] $Minutes = 10)
    if (-not (Confirm-WOHardwareRisk)) { return }
    if (-not (Invoke-WOHardwareProfile -Name $Name)) { return }
    Set-WOHardwareState -Status Testing -Description "Validação do perfil $Name" -ProfileName $Name
    $gpuTool = Get-WOExternalTools | Where-Object { $_.Type -eq 'GPU' -and $_.Automated -and $_.Path } | Select-Object -First 1
    $nv = Get-WOGpuTuningDevices | Where-Object { $_.Backend -eq 'NVML' } | Select-Object -First 1
    $stable = $true
    $cpu = Measure-WOCpuPerformance -Seconds ([int]($Minutes * 60 / 2)) -Activity "Validação $Name (CPU)"
    if (-not $cpu.Stable) { $stable = $false; Write-WOStatus -Status ERROR -Message "CPU: $($cpu.Reason)" }
    if ($stable -and $nv -and $gpuTool) {
        $g = Measure-WOGpuPerformance -Device $nv -Tool $gpuTool -Seconds ([int]($Minutes * 60 / 2))
        if (-not $g.Stable) { $stable = $false; Write-WOStatus -Status ERROR -Message "GPU: $($g.Reason)" }
    } elseif ($nv -and -not $gpuTool) { Write-WOStatus -Status WARNING -Message 'Sem carga de GPU automatizável: somente a CPU foi validada.' }
    if ($stable) { Set-WOHardwareProfileFlag -Name $Name -Validated; Set-WOHardwareState -Status Validated -Description "Perfil $Name validado" -ProfileName $Name; Write-WOStatus -Status SUCCESS -Message "Perfil $Name validado (validação curta; continue observando em uso real)." }
    else { Set-WOHardwareProfileFlag -Name $Name -Unstable; Write-WOStatus -Status WARNING -Message "Perfil $Name marcado como INSTÁVEL. Restaurando padrões..."; Restore-WOHardwareDefaults }
}

function Show-WOHardwareProfilesMenu {
    while ($true) {
        Write-WOHeader 'Perfis de hardware'
        $profiles = @(Get-WOHardwareProfiles)
        $state = Get-WOHardwareState
        if ($state) { Write-Host ("  Estado atual: {0} - {1}" -f $state.Status, $state.Description) -ForegroundColor DarkGray }
        for ($i = 0; $i -lt $profiles.Count; $i++) {
            $p = $profiles[$i]
            $tag = @(); if (-not $p.Available) { $tag += 'indisponível' }; if ($p.HasOverclock) { $tag += 'overclock' }; if ($p.Kind -eq 'Custom') { $tag += $(if ($p.Validated) { 'validado' } else { 'não validado' }) }; if ($p.Unstable) { $tag += 'INSTÁVEL' }
            Write-Host ("  [{0,2}] {1,-16} {2}" -f ($i + 1), $p.Name, $(if ($tag) { '(' + ($tag -join ', ') + ')' } else { '' })) -ForegroundColor $(if ($p.Available) { 'White' } else { 'DarkGray' })
            Write-Host ("        {0}" -f $(if ($p.Available) { $p.Description } else { $p.Reason })) -ForegroundColor DarkGray
        }
        Write-Host ''
        Write-Host '  A<n> aplicar | S<n> simular | D<n> detalhes | V<n> validar (teste supervisionado) | E<n> exportar | I importar | N novo CUSTOM do estado atual | 0 voltar' -ForegroundColor DarkGray
        $c = Read-WOInput -Prompt 'Comando:'
        if ($c -eq '0' -or $c -eq '') { return }
        if ($c -match '^[Ii]$') { $path = (Read-WOInput -Prompt 'Arquivo .json:').Trim('"'); try { $n = Import-WOHardwareProfile -Path $path; Write-WOStatus -Status SUCCESS -Message "Importado como '$n' (não validado)." -NoRecord } catch { Write-WOStatus -Status ERROR -Message $_.Exception.Message -NoRecord }; Wait-WOKey; continue }
        if ($c -match '^[Nn]$') { Save-WOCurrentHardwareAsProfile; Wait-WOKey; continue }
        if ($c -notmatch '^([AaSsDdVvEe])\s*(\d+)$' -or [int]$Matches[2] -lt 1 -or [int]$Matches[2] -gt $profiles.Count) { continue }
        $op = $Matches[1].ToUpper(); $p = $profiles[[int]$Matches[2] - 1]
        switch ($op) {
            'A' { [void](Invoke-WOHardwareProfile -Name $p.Name) }
            'S' { $prev = $global:WO.DryRun; $global:WO.DryRun = $true; try { [void](Invoke-WOHardwareProfile -Name $p.Name) } finally { $global:WO.DryRun = $prev } }
            'D' { foreach ($k in $p.Settings.Keys) { Write-WOKeyValue $k $(if ($null -eq $p.Settings[$k]) { 'não altera' } else { $p.Settings[$k] }) } }
            'V' { Invoke-WOProfileValidation -Name $p.Name -Minutes (Read-WOMinutes -Default 10) }
            'E' { $dest = Join-Path (Get-WOHardwareProfileDir) ("export_{0}.json" -f ($p.Name -replace '[^\w\-]', '_')); Export-WOHardwareProfile -Name $p.Name -Path $dest; Write-WOStatus -Status SUCCESS -Message "Exportado: $dest" -NoRecord }
        }
        Wait-WOKey
    }
}

# ---------------------------------------------------------------------------
# Game Profile Engine
# ---------------------------------------------------------------------------
function Get-WOGameProfilesPath { return (Join-Path (Join-Path $global:WO.Root 'profiles') 'game-profiles.json') }

function Get-WOGameProfiles {
    $g = Read-WOJsonFile -Path (Get-WOGameProfilesPath)
    if (-not $g) { $g = [ordered]@{ DefaultProfile = 'STOCK'; Games = @() } }
    return $g
}

function Save-WOGameProfiles { param([Parameter(Mandatory)] $Config) $d = Split-Path (Get-WOGameProfilesPath) -Parent; if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }; Write-WOJsonFile -Path (Get-WOGameProfilesPath) -Object $Config }

function Test-WOGameProfileAllowed {
    <# Regra única de autorização automática: autorizado pelo usuário, perfil existente, disponível, não instável e, se tiver overclock, validado. #>
    param([Parameter(Mandatory)] $Entry, $HwProfile)
    if (-not $Entry.Authorized) { return 'não autorizado' }
    if (-not $HwProfile) { return 'perfil inexistente' }
    if (-not $HwProfile.Available) { return 'perfil indisponível' }
    if ($HwProfile.Unstable) { return 'perfil marcado como instável' }
    if ($HwProfile.HasOverclock -and -not $HwProfile.Validated) { return 'overclock não validado' }
    return $null
}

function Find-WORunningGame {
    param([Parameter(Mandatory)] $Config, [string[]] $Running)
    foreach ($g in @($Config.Games)) {
        $n = [IO.Path]::GetFileNameWithoutExtension("$($g.Exe)")
        if ($Running -contains $n) { return $g }
    }
    return $null
}

function Start-WOGameProfileWatcher {
    param([switch] $DryRun, [int] $IntervalSec = 2, [int] $DurationSec = 0)
    $cfg = Get-WOGameProfiles
    if (@($cfg.Games).Count -eq 0) { Write-WOStatus -Status SKIPPED -Message 'Nenhum jogo associado.' -NoRecord; return }
    $prev = $global:WO.DryRun
    if ($DryRun) { $global:WO.DryRun = $true }
    $limits = Get-WOHardwareLimits
    $active = $null; $activeProfile = $null; $fanCurve = $null; $fanDev = $null; $fanCurrent = -1
    $start = Get-Date; $lastWatch = Get-Date
    Write-Host '  Monitor de jogos ativo (somente lista de processos; sem injeção). Q = sair e voltar ao perfil padrão.' -ForegroundColor Cyan
    try {
        while ($true) {
            $running = @(Get-Process -ErrorAction SilentlyContinue | Select-Object -ExpandProperty ProcessName)
            $game = Find-WORunningGame -Config $cfg -Running $running
            if ($game -and (-not $active -or $active.Exe -ne $game.Exe)) {
                $p = Get-WOHardwareProfile -Name $game.Profile
                $why = Test-WOGameProfileAllowed -Entry $game -HwProfile $p
                if ($why) { Write-WOStatus -Status SKIPPED -Message "$($game.Exe) detectado, perfil $($game.Profile) não aplicado: $why." }
                else {
                    Write-WOStatus -Status INFO -Message "$($game.Exe) iniciado: aplicando $($p.Name)."
                    if (Invoke-WOHardwareProfile -Name $p.Name -Automatic -Quiet) { $activeProfile = $p }
                    $fanCurve = if ($p.Settings.GpuFanCurve -and $p.Settings.GpuFanCurve -ne 'Auto') { Get-WOFanCurves | Where-Object { $_.Name -eq $p.Settings.GpuFanCurve } | Select-Object -First 1 } else { $null }
                    $fanDev = if ($fanCurve) { Get-WOGpuTuningDevices | Where-Object { $_.Backend -eq 'NVML' } | Select-Object -First 1 } else { $null }
                }
                $active = $game
            } elseif (-not $game -and $active) {
                Write-WOStatus -Status INFO -Message "$($active.Exe) fechado: voltando ao perfil $($cfg.DefaultProfile)."
                if ($fanDev -and -not $global:WO.DryRun) { for ($f = 0; $f -lt [int](Get-WONvmlState -Device $fanDev).FanCount; $f++) { [void][WOWin32.NVIDIA.Nvml]::SetFanDefault($fanDev.Handle, [uint32]$f) } }
                [void](Invoke-WOHardwareProfile -Name $cfg.DefaultProfile -Automatic -Quiet)
                $active = $null; $activeProfile = $null; $fanCurve = $null; $fanDev = $null; $fanCurrent = -1
            }
            if ($fanCurve -and $fanDev -and -not $global:WO.DryRun) {
                $t = [uint32]0
                if ([WOWin32.NVIDIA.Nvml]::Temperature($fanDev.Handle, [ref]$t) -eq 0) {
                    $target = Get-WOFanCurveTarget -Curve $fanCurve -TempC $t -CurrentPercent $fanCurrent -FailsafeC $limits.FanFailsafeTempC
                    if ($target -ne $fanCurrent) { for ($f = 0; $f -lt [int](Get-WONvmlState -Device $fanDev).FanCount; $f++) { [void][WOWin32.NVIDIA.Nvml]::SetFanSpeed($fanDev.Handle, [uint32]$f, [uint32]$target) }; $fanCurrent = $target }
                } else { for ($f = 0; $f -lt [int](Get-WONvmlState -Device $fanDev).FanCount; $f++) { [void][WOWin32.NVIDIA.Nvml]::SetFanDefault($fanDev.Handle, [uint32]$f) }; $fanCurve = $null; Write-WOStatus -Status WARNING -Message 'Sensor da GPU indisponível: ventoinha devolvida ao driver.' }
            }
            if ($activeProfile -and ((Get-Date) - $lastWatch).TotalSeconds -ge 5) {
                $lastWatch = Get-Date
                $chk = Test-WOWatchdogSample -Sample (Get-WOSensorSample) -Limits $limits
                if ($chk.Abort) {
                    Write-WOStatus -Status ERROR -Message "Watchdog: $($chk.Messages -join '; '). Restauração de emergência."
                    Set-WOHardwareProfileFlag -Name $activeProfile.Name -Unstable
                    Restore-WOHardwareDefaults
                    break
                }
            }
            if ($DurationSec -gt 0 -and ((Get-Date) - $start).TotalSeconds -ge $DurationSec) { break }
            $deadline = (Get-Date).AddSeconds($IntervalSec); $quit = $false
            while ((Get-Date) -lt $deadline) { try { if ([Console]::KeyAvailable -and ([Console]::ReadKey($true)).Key -in 'Q', 'Escape') { $quit = $true; break } } catch { }; Start-Sleep -Milliseconds 100 }
            if ($quit) { break }
        }
    } finally {
        if ($active) {
            if ($fanDev -and -not $global:WO.DryRun) { for ($f = 0; $f -lt [int](Get-WONvmlState -Device $fanDev).FanCount; $f++) { [void][WOWin32.NVIDIA.Nvml]::SetFanDefault($fanDev.Handle, [uint32]$f) } }
            [void](Invoke-WOHardwareProfile -Name $cfg.DefaultProfile -Automatic -Quiet)
        }
        $global:WO.DryRun = $prev
        Write-Host ''
        Write-WOStatus -Status INFO -Message 'Monitor de jogos encerrado.' -NoRecord
    }
}

function Show-WOGameProfilesMenu {
    while ($true) {
        Write-WOHeader 'Game Profiles'
        $cfg = Get-WOGameProfiles
        Write-WOKeyValue 'Perfil padrão (sem jogo)' $cfg.DefaultProfile
        $i = 0
        foreach ($g in @($cfg.Games)) {
            $i++
            $p = Get-WOHardwareProfile -Name $g.Profile
            $why = Test-WOGameProfileAllowed -Entry $g -HwProfile $p
            Write-Host ("  [{0}] {1,-34} -> {2,-16} {3}" -f $i, $g.Exe, $g.Profile, $(if ($why) { "(não será aplicado: $why)" } else { '(autorizado)' })) -ForegroundColor $(if ($why) { 'DarkYellow' } else { 'Gray' })
        }
        if ($i -eq 0) {
            Write-Host '  Nenhum jogo associado. Sugestões:' -ForegroundColor DarkGray
            foreach ($s in $global:WOGameSuggestions) { Write-Host ("    {0,-32} {1,-30} -> {2}" -f $s.Exe, $s.Game, $s.Profile) -ForegroundColor DarkGray }
        }
        Write-Host ''
        Write-Host '  [1] Associar jogo   [2] Remover associação   [3] Perfil padrão   [4] Iniciar monitor de jogos   [5] Simular monitor   [0] Voltar' -ForegroundColor Gray
        switch (Read-WOInput -Prompt 'Escolha:') {
            '1' {
                $exe = Read-WOInput -Prompt 'Executável do jogo (ex.: cs2.exe):'
                $names = @(Get-WOHardwareProfiles | ForEach-Object { $_.Name })
                $prof = Read-WOInput -Prompt "Perfil ($($names -join ', ')):"
                if ($exe -match '\.exe$' -and $names -contains $prof) {
                    $auth = Confirm-WOAction -Message "Autorizar a aplicação AUTOMÁTICA de '$prof' quando $exe iniciar?"
                    $cfg.Games = @(@($cfg.Games) | Where-Object { $_.Exe -ne $exe }) + @([ordered]@{ Exe = $exe; Profile = $prof; Authorized = $auth })
                    Save-WOGameProfiles -Config $cfg
                    Write-WOStatus -Status SUCCESS -Message "$exe -> $prof$(if (-not $auth) { ' (não autorizado: apenas registrado)' })" -NoRecord
                } else { Write-WOStatus -Status ERROR -Message 'Executável ou perfil inválido.' -NoRecord }
            }
            '2' { $n = Read-WOInput -Prompt 'Número:'; if ($n -match '^\d+$' -and [int]$n -ge 1 -and [int]$n -le @($cfg.Games).Count) { $cfg.Games = @(@($cfg.Games)[[int]$n - 1] | ForEach-Object { $x = $_; @($cfg.Games) | Where-Object { $_ -ne $x } }); Save-WOGameProfiles -Config $cfg } }
            '3' { $prof = Read-WOInput -Prompt 'Perfil padrão (STOCK recomendado):'; if (Get-WOHardwareProfile -Name $prof) { $cfg.DefaultProfile = $prof; Save-WOGameProfiles -Config $cfg } }
            '4' { Start-WOGameProfileWatcher }
            '5' { Start-WOGameProfileWatcher -DryRun }
            default { return }
        }
        Wait-WOKey
    }
}
