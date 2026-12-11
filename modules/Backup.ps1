#requires -Version 5.1
<#
.SYNOPSIS
    Sessões de backup, journal de alterações e ponto de restauração.

.DESCRIPTION
    Cada execução que altera o sistema cria backups\<yyyyMMdd_HHmmss>\ contendo:
      session.json   - metadados da sessão
      journal.json   - cada alteração com o valor ORIGINAL (gravado antes de alterar)
      baseline\      - fotografia do estado anterior: energia (.pow), serviços, rede,
                       aplicativos instalados, inicialização e exportação .reg das chaves tocadas
    O journal é salvo a cada alteração, então mesmo uma execução interrompida pode ser revertida.
#>

function Start-WOBackupSession {
    param([string] $Reason = 'Otimização', [switch] $SkipRestorePoint, [switch] $SkipBaseline, [ValidateSet('Windows', 'Hardware')] [string] $Category = 'Windows')
    if ($global:WO.Session) { return $true }
    try {
        $id = Get-Date -Format 'yyyyMMdd_HHmmss'
        $path = Join-Path $global:WO.BackupDir $id
        $n = 1
        while (Test-Path -LiteralPath $path) { $path = Join-Path $global:WO.BackupDir "$id-$n"; $n++ }
        New-Item -ItemType Directory -Path $path -Force -ErrorAction Stop | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $path 'baseline') -Force -ErrorAction Stop | Out-Null

        $hw = $global:WO.Hardware
        $session = @{
            Id          = (Split-Path $path -Leaf)
            Path        = $path
            JournalFile = Join-Path $path 'journal.json'
            Reason      = $Reason
            Started     = (Get-Date).ToString('o')
            Entries     = New-Object System.Collections.ArrayList
            RestorePoint = $null
        }
        $global:WO.Session = $session
        Save-WOJournal
        Save-WOSessionInfo -Extra @{ Computer = $env:COMPUTERNAME; User = $env:USERNAME; OS = if ($hw) { "$($hw.OS.Caption) $($hw.OS.Build).$($hw.OS.UBR)" } else { '' }; ToolVersion = $global:WO.Version; Category = $Category }
        Write-WOStatus -Status INFO -Message "Sessão de backup criada: $path"

        if ($global:WO.TestMode) { return $true }
        if (-not $SkipBaseline) { Save-WOBaseline -Path (Join-Path $path 'baseline') }

        if (-not $SkipRestorePoint) {
            $rp = New-WORestorePoint -Description "WindowsOptimizer $($session.Id) - $Reason"
            $session.RestorePoint = $rp
            Save-WOSessionInfo
            if (-not $rp.Created) {
                Write-WOStatus -Status WARNING -Message "Ponto de restauração não criado: $($rp.Message)"
                Write-Host '  O backup individual (journal + baseline) continua disponível para rollback.' -ForegroundColor Gray
                if (-not (Confirm-WOAction -Message 'Continuar SEM ponto de restauração?')) {
                    Write-WOStatus -Status SKIPPED -Message 'Operação cancelada: usuário optou por não continuar sem ponto de restauração.'
                    $global:WO.Session = $null
                    return $false
                }
            }
        }
        return $true
    } catch {
        Write-WOStatus -Status ERROR -Message "Falha ao criar a sessão de backup: $($_.Exception.Message)"
        $global:WO.Session = $null
        return $false
    }
}

function Stop-WOBackupSession {
    if (-not $global:WO.Session) { return }
    try {
        Save-WOSessionInfo -Extra @{ Ended = (Get-Date).ToString('o'); ChangeCount = $global:WO.Session.Entries.Count }
        Save-WOJournal
        Write-WOLog -Level INFO -Message "Sessão $($global:WO.Session.Id) encerrada com $($global:WO.Session.Entries.Count) alteração(ões)."
    } catch { Write-WOLog -Level ERROR -Message "Falha ao finalizar sessão: $($_.Exception.Message)" }
    $global:WO.Session = $null
}

function Save-WOSessionInfo {
    param([hashtable] $Extra = @{})
    $s = $global:WO.Session
    if (-not $s) { return }
    $file = Join-Path $s.Path 'session.json'
    $info = Read-WOJsonFile -Path $file
    if (-not $info) { $info = [ordered]@{} }
    $info['Id'] = $s.Id; $info['Reason'] = $s.Reason; $info['Started'] = $s.Started
    $info['RestorePoint'] = $s.RestorePoint
    foreach ($k in $Extra.Keys) { $info[$k] = $Extra[$k] }
    Write-WOJsonFile -Path $file -Object $info
}

function Save-WOJournal {
    $s = $global:WO.Session
    if (-not $s) { return }
    Write-WOJsonFile -Path $s.JournalFile -Object @{ SessionId = $s.Id; Entries = @($s.Entries) }
}

function Add-WOJournalEntry {
    <# Registra a alteração ANTES de executá-la (Status=Pending) e persiste imediatamente. #>
    param([Parameter(Mandatory)] [string] $Type, [Parameter(Mandatory)] [hashtable] $Data)
    Assert-WOSessionActive
    $entry = [ordered]@{
        Seq      = $global:WO.Session.Entries.Count + 1
        Time     = (Get-Date).ToString('o')
        Type     = $Type
        Status   = 'Pending'
        Restored = $false
        Data     = $Data
    }
    [void]$global:WO.Session.Entries.Add($entry)
    Save-WOJournal
    if ($Type -eq 'Registry') { Export-WORegistryKeyBackup -Path $Data.Path }
    return $entry
}

function Complete-WOJournalEntry {
    param([Parameter(Mandatory)] $Entry)
    $Entry['Status'] = 'Applied'
    Save-WOJournal
}

function Export-WORegistryKeyBackup {
    <# Exporta (uma vez por sessão) a chave tocada em formato .reg como segunda camada de segurança. #>
    param([Parameter(Mandatory)] [string] $Path)
    try {
        if (-not (Test-Path -LiteralPath $Path)) { return }
        $native = $Path -replace '^HKLM:\\', 'HKEY_LOCAL_MACHINE\' -replace '^HKCU:\\', 'HKEY_CURRENT_USER\'
        $dir = Join-Path $global:WO.Session.Path 'baseline\registry'
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $safe = ($native -replace '[\\/:*?"<>| ]', '_')
        if ($safe.Length -gt 150) { $safe = $safe.Substring($safe.Length - 150) }
        $file = Join-Path $dir "$safe.reg"
        if (Test-Path -LiteralPath $file) { return }
        [void](Invoke-WONative -FilePath "$env:SystemRoot\System32\reg.exe" -Arguments @('export', $native, $file, '/y'))
    } catch { Write-WOLog -Level DEBUG -Message "Export .reg falhou para $Path : $($_.Exception.Message)" }
}

function Save-WOBaseline {
    <# Fotografia do estado anterior. Falhas aqui são registradas, mas não impedem o journal. #>
    param([Parameter(Mandatory)] [string] $Path)
    $steps = [ordered]@{
        'energia' = {
            $active = Get-WOActivePowerScheme
            Write-WOJsonFile -Path (Join-Path $Path 'power.json') -Object @{ Active = $active; Schemes = @(Get-WOPowerSchemes) }
            if ($active) { [void](Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/export', (Join-Path $Path 'power_active.pow'), $active)) }
        }
        'serviços' = {
            $rows = foreach ($k in Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services' -ErrorAction SilentlyContinue) {
                $start = $k.GetValue('Start')
                if ($null -ne $start -and $null -ne $k.GetValue('ImagePath')) {
                    [pscustomobject]@{ Name = $k.PSChildName; Start = $start; DelayedAutostart = $k.GetValue('DelayedAutostart') }
                }
            }
            $rows | Export-Csv -LiteralPath (Join-Path $Path 'services.csv') -NoTypeInformation -Encoding UTF8
        }
        'rede' = {
            $net = @{
                Adapters = @(Get-NetAdapter -ErrorAction SilentlyContinue | Select-Object Name, InterfaceDescription, ifIndex, Status, LinkSpeed, MacAddress)
                Dns      = @(Get-DnsClientServerAddress -ErrorAction SilentlyContinue | Select-Object InterfaceAlias, InterfaceIndex, AddressFamily, ServerAddresses)
                Tcp      = @(Get-NetTCPSetting -ErrorAction SilentlyContinue | Select-Object SettingName, AutoTuningLevelLocal, CongestionProvider, EcnCapability, ScalingHeuristics)
                Offload  = (Get-NetOffloadGlobalSetting -ErrorAction SilentlyContinue | Select-Object ReceiveSideScaling, ReceiveSegmentCoalescing, Chimney, TaskOffload)
                Advanced = @(Get-NetAdapterAdvancedProperty -ErrorAction SilentlyContinue | Select-Object Name, DisplayName, RegistryKeyword, RegistryValue)
                Power    = @(Get-NetAdapterPowerManagement -ErrorAction SilentlyContinue | Select-Object Name, AllowComputerToTurnOffDevice)
            }
            Write-WOJsonFile -Path (Join-Path $Path 'network.json') -Object $net
            (Invoke-WONative -FilePath "$env:SystemRoot\System32\ipconfig.exe" -Arguments @('/all')).Text | Out-File -LiteralPath (Join-Path $Path 'ipconfig.txt') -Encoding UTF8
        }
        'aplicativos' = {
            @(Get-AppxPackage -ErrorAction SilentlyContinue | Select-Object Name, PackageFullName, PackageFamilyName, Version, NonRemovable, SignatureKind) |
                Export-Csv -LiteralPath (Join-Path $Path 'appx_current_user.csv') -NoTypeInformation -Encoding UTF8
        }
        'inicialização' = {
            if (Get-Command Get-WOStartupItems -ErrorAction SilentlyContinue) {
                Write-WOJsonFile -Path (Join-Path $Path 'startup.json') -Object @(Get-WOStartupItems | Select-Object Name, Location, Command, Enabled, Scope)
            }
        }
        'tarefas agendadas' = {
            @(Get-ScheduledTask -ErrorAction SilentlyContinue | Select-Object TaskPath, TaskName, State) |
                Export-Csv -LiteralPath (Join-Path $Path 'scheduled_tasks.csv') -NoTypeInformation -Encoding UTF8
        }
    }
    foreach ($name in $steps.Keys) {
        try { & $steps[$name]; Write-WOLog -Level INFO -Message "Baseline salvo: $name" }
        catch { Write-WOStatus -Status WARNING -Message "Baseline de $name não pôde ser salvo: $($_.Exception.Message)" -NoRecord }
    }
    Write-WOStatus -Status INFO -Message 'Configurações originais (energia, serviços, rede, aplicativos, inicialização, tarefas) salvas.'
}

function New-WORestorePoint {
    <#
        Tenta criar um ponto de restauração e VERIFICA se ele realmente existe.
        O Windows limita a criação a um ponto a cada 24h (SystemRestorePointCreationFrequency);
        o limite é suspenso temporariamente (valor documentado pela Microsoft) e restaurado em seguida.
    #>
    param([Parameter(Mandatory)] [string] $Description)
    $result = [pscustomobject]@{ Created = $false; Sequence = $null; Message = '' }
    if (-not $global:WO.IsAdmin) { $result.Message = 'requer administrador'; return $result }
    $srKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
    $hadFreq = $false; $oldFreq = $null
    $attempt = {
        $before = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue)
        Write-Host '  Criando ponto de restauração (pode levar alguns minutos)...' -ForegroundColor DarkGray
        try {
            Checkpoint-Computer -Description $Description -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop -WarningAction SilentlyContinue
        } catch { $result.Message = $_.Exception.Message }
        $after = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue)
        $rp = $after | Where-Object { $_.Description -eq $Description } | Sort-Object SequenceNumber -Descending | Select-Object -First 1
        if ($rp) {
            $result.Created = $true; $result.Sequence = $rp.SequenceNumber
            $result.Message = "criado (nº $($rp.SequenceNumber))"
        } elseif ($after.Count -gt $before.Count) {
            $result.Created = $true; $result.Message = 'criado (verificado pela contagem)'
        } elseif (-not $result.Message) {
            $result.Message = 'o Windows não registrou o ponto de restauração'
        }
    }
    try {
        $oldFreq = Get-WORegistryValue -Path $srKey -Name 'SystemRestorePointCreationFrequency'
        $hadFreq = ($null -ne $oldFreq)
        New-ItemProperty -LiteralPath $srKey -Name 'SystemRestorePointCreationFrequency' -Value 0 -PropertyType DWord -Force -ErrorAction Stop | Out-Null

        . $attempt
        if (-not $result.Created) {
            # Causa mais comum: Proteção do Sistema desativada na unidade do sistema.
            Write-WOStatus -Status WARNING -Message "Ponto de restauração não criado ($($result.Message)). A Proteção do Sistema pode estar desativada em $env:SystemDrive." -NoRecord
            if (Confirm-WOAction -Message "Ativar a Proteção do Sistema em $env:SystemDrive (reserva espaço em disco para pontos de restauração) e tentar novamente?") {
                Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop
                Write-WOStatus -Status SUCCESS -Message "Proteção do Sistema ativada em $env:SystemDrive." -NoRecord
                $result.Message = ''
                . $attempt
            }
        }
        if ($result.Created) { Write-WOStatus -Status SUCCESS -Message "Ponto de restauração $($result.Message) e verificado." }
    } catch {
        $result.Message = $_.Exception.Message
    } finally {
        try {
            if ($hadFreq) { New-ItemProperty -LiteralPath $srKey -Name 'SystemRestorePointCreationFrequency' -Value $oldFreq -PropertyType DWord -Force | Out-Null }
            else { Remove-ItemProperty -LiteralPath $srKey -Name 'SystemRestorePointCreationFrequency' -ErrorAction SilentlyContinue }
        } catch { }
    }
    return $result
}

function Get-WOBackupSessions {
    <# Lista sessões existentes com contagem de alterações e de itens ainda não revertidos. #>
    $list = @()
    if (-not (Test-Path -LiteralPath $global:WO.BackupDir)) { return $list }
    foreach ($dir in Get-ChildItem -LiteralPath $global:WO.BackupDir -Directory | Sort-Object Name -Descending) {
        $info = Read-WOJsonFile -Path (Join-Path $dir.FullName 'session.json')
        $journal = Read-WOJsonFile -Path (Join-Path $dir.FullName 'journal.json')
        if (-not $info -and -not $journal) { continue }
        $entries = if ($journal -and $journal.Entries) { @($journal.Entries) } else { @() }
        $list += [pscustomobject]@{
            Id         = $dir.Name
            Path       = $dir.FullName
            Reason     = if ($info) { $info.Reason } else { '' }
            Started    = if ($info) { $info.Started } else { '' }
            Changes    = $entries.Count
            Pending    = @($entries | Where-Object { -not $_.Restored }).Count
            RestorePoint = if ($info -and $info.RestorePoint) { $info.RestorePoint.Message } else { '' }
        }
    }
    return $list
}
