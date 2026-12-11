#requires -Version 5.1
<#
.SYNOPSIS
    Programas de inicialização e análise de serviços.

.DESCRIPTION
    Inicialização: usa o MESMO mecanismo do Gerenciador de Tarefas (chaves StartupApproved e
    estado das StartupTasks de apps da Store). Nada é apagado: a entrada original permanece e
    pode ser reativada a qualquer momento (opção [11] ou rollback [14]).

    Serviços: análise de consumo (CPU médio desde o início do processo e memória), separação
    Microsoft x terceiros e alteração OPCIONAL de serviços de terceiros para "Manual" (nunca
    "Desativado"), com lista de proteção (anticheat, drivers de áudio/vídeo, Xbox, segurança...).
    Nenhum serviço do Windows é desativado por esta ferramenta.
#>

$global:WOStartupSources = @(
    @{ Scope = 'Usuário'; Kind = 'Run'; Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
    @{ Scope = 'Máquina'; Kind = 'Run'; Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
    @{ Scope = 'Máquina (32 bits)'; Kind = 'Run'; Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' },
    @{ Scope = 'Usuário'; Kind = 'Folder'; Path = [Environment]::GetFolderPath('Startup'); Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' },
    @{ Scope = 'Todos os usuários'; Kind = 'Folder'; Path = [Environment]::GetFolderPath('CommonStartup'); Approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
)
$global:WOAppTaskRoot = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
$global:WOCompanyCache = @{}

function Get-WOExecutablePath {
    <# Extrai o caminho do executável de uma linha de comando. #>
    param([string] $Command)
    if (-not $Command) { return $null }
    $cmd = [Environment]::ExpandEnvironmentVariables($Command.Trim())
    if ($cmd -match '^"([^"]+)"') { return $Matches[1] }
    if ($cmd -match '^(.+?\.(exe|com|bat|cmd))(\s|$)') { return $Matches[1] }
    return ($cmd -split '\s+')[0]
}

function Get-WOFileCompany {
    param([string] $Path)
    if (-not $Path) { return $null }
    if ($global:WOCompanyCache.ContainsKey($Path)) { return $global:WOCompanyCache[$Path] }
    $company = $null
    try { if (Test-Path -LiteralPath $Path -PathType Leaf) { $company = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path).CompanyName } } catch { }
    $global:WOCompanyCache[$Path] = $company
    return $company
}

function Test-WOProtectedStartupItem {
    param([string] $Name, [string] $Command)
    $p = $global:WO.Config['protected']
    if (-not $p) { return $true }
    foreach ($pattern in @($p.StartupItems)) { if ($Name -like $pattern -or "$Command" -like "*$($pattern.Trim('*'))*") { return $true } }
    return $false
}

function Get-WOStartupApprovedState {
    <# $true = habilitado. Sem valor em StartupApproved o item é considerado habilitado. Bit 0 do 1º byte = desativado. #>
    param([string] $ApprovedKey, [string] $Name)
    $raw = Get-WORegistryValue -Path $ApprovedKey -Name $Name
    if ($null -eq $raw) { return $true }
    $bytes = @($raw)
    if ($bytes.Count -eq 0) { return $true }
    return (([int]$bytes[0] -band 1) -eq 0)
}

function Get-WOStartupItems {
    $items = @()
    $shell = $null
    foreach ($src in $global:WOStartupSources) {
        if (-not $src.Path) { continue }
        if ($src.Kind -eq 'Run') {
            if (-not (Test-Path -LiteralPath $src.Path)) { continue }
            $key = Get-Item -LiteralPath $src.Path
            foreach ($name in $key.GetValueNames()) {
                if ([string]::IsNullOrEmpty($name)) { continue }
                $cmd = "$($key.GetValue($name))"
                $exe = Get-WOExecutablePath $cmd
                $items += [pscustomobject]@{
                    Name = $name; Command = $cmd; Executable = $exe; Publisher = Get-WOFileCompany $exe
                    Scope = $src.Scope; Kind = 'Run'; Location = $src.Path; ApprovedKey = $src.Approved
                    Enabled = Get-WOStartupApprovedState -ApprovedKey $src.Approved -Name $name
                    Protected = Test-WOProtectedStartupItem -Name $name -Command $cmd
                }
            }
        } else {
            if (-not (Test-Path -LiteralPath $src.Path)) { continue }
            foreach ($f in Get-ChildItem -LiteralPath $src.Path -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' }) {
                $target = $f.FullName
                if ($f.Extension -eq '.lnk') {
                    try { if (-not $shell) { $shell = New-Object -ComObject WScript.Shell }; $target = $shell.CreateShortcut($f.FullName).TargetPath } catch { }
                }
                $items += [pscustomobject]@{
                    Name = $f.Name; Command = $target; Executable = $target; Publisher = Get-WOFileCompany $target
                    Scope = $src.Scope; Kind = 'Folder'; Location = $src.Path; ApprovedKey = $src.Approved
                    Enabled = Get-WOStartupApprovedState -ApprovedKey $src.Approved -Name $f.Name
                    Protected = Test-WOProtectedStartupItem -Name $f.Name -Command $target
                }
            }
        }
    }
    # Tarefas de inicialização de apps empacotados (Store/MSIX)
    if (Test-Path -LiteralPath $global:WOAppTaskRoot) {
        foreach ($pkg in Get-ChildItem -LiteralPath $global:WOAppTaskRoot -ErrorAction SilentlyContinue) {
            foreach ($task in Get-ChildItem -LiteralPath $pkg.PSPath -ErrorAction SilentlyContinue) {
                $state = $task.GetValue('State')
                if ($null -eq $state) { continue }
                $pkgName = ($pkg.PSChildName -split '_')[0]
                $items += [pscustomobject]@{
                    Name = "$pkgName ($($task.PSChildName))"; Command = $pkg.PSChildName; Executable = $null; Publisher = 'App da Store'
                    Scope = 'Usuário'; Kind = 'AppTask'; Location = ($task.Name -replace '^HKEY_CURRENT_USER', 'HKCU:'); ApprovedKey = $null
                    Enabled = ([int]$state -in 2, 4); PolicyManaged = ([int]$state -in 3, 4)
                    Protected = Test-WOProtectedStartupItem -Name $pkgName -Command $pkg.PSChildName
                }
            }
        }
    }
    return $items
}

function Set-WOStartupItemEnabled {
    param([Parameter(Mandatory)] $Item, [Parameter(Mandatory)] [bool] $Enabled)
    if ($Item.Protected -and -not $Enabled) { throw "'$($Item.Name)' está protegido (segurança, áudio, Bluetooth, touchpad ou armazenamento)." }
    if ($Item.Enabled -eq $Enabled) { return 'Unchanged' }
    if ($Item.Kind -eq 'AppTask') {
        if ($Item.PSObject.Properties['PolicyManaged'] -and $Item.PolicyManaged) { throw 'Item controlado por política; não alterado.' }
        return (Set-WORegistryValue -Path $Item.Location -Name 'State' -Value $(if ($Enabled) { 2 } else { 1 }) -Type DWord)
    }
    if ($Item.ApprovedKey -like 'HKLM:*' -and -not $global:WO.IsAdmin -and -not $global:WO.DryRun) { throw 'Itens da máquina exigem administrador.' }
    [byte[]]$bytes = if ($Enabled) { , 2 + (, 0 * 11) } else { , 3 + (, 0 * 3) + [BitConverter]::GetBytes((Get-Date).ToFileTime()) }
    return (Set-WORegistryValue -Path $Item.ApprovedKey -Name $Item.Name -Value $bytes -Type Binary)
}

function Show-WOStartupManager {
    while ($true) {
        Write-WOHeader 'Programas de inicialização'
        $items = @(Get-WOStartupItems | Sort-Object @{ e = { -not $_.Enabled } }, Name)
        if ($items.Count -eq 0) { Write-WOStatus -Status SUCCESS -Message 'Nenhum programa de inicialização encontrado.' -NoRecord; return }
        $i = 0
        Write-Host ('  {0,3}  {1,-10} {2,-40} {3,-18} {4}' -f '#', 'Estado', 'Nome', 'Escopo', 'Editor') -ForegroundColor DarkGray
        foreach ($it in $items) {
            $i++
            $state = if ($it.Enabled) { 'ATIVO' } else { 'desativado' }
            $color = if ($it.Protected) { 'DarkCyan' } elseif ($it.Enabled) { 'White' } else { 'DarkGray' }
            $name = if ($it.Name.Length -gt 40) { $it.Name.Substring(0, 37) + '...' } else { $it.Name }
            Write-Host ('  {0,3}  {1,-10} {2,-40} {3,-18} {4}{5}' -f $i, $state, $name, $it.Scope, $it.Publisher, $(if ($it.Protected) { '  [protegido]' } else { '' })) -ForegroundColor $color
        }
        Write-Host ''
        Write-Host ("  Ativos: {0} de {1}. Itens desativados continuam instalados e podem ser reativados." -f @($items | Where-Object { $_.Enabled }).Count, $items.Count) -ForegroundColor DarkGray
        Write-Host '  Comandos: D 1,3,5 = desativar | E 2 = ativar | S D 1,3 = simular | I 4 = detalhes | 0 = voltar' -ForegroundColor DarkGray
        $in = Read-WOInput -Prompt 'Comando:'
        if ($in -eq '0' -or $in -eq '') { return }
        if ($in -match '^[Ii]\s*(\d+)$') {
            $n = [int]$Matches[1]
            if ($n -ge 1 -and $n -le $items.Count) { $items[$n - 1] | Format-List Name, Command, Executable, Publisher, Scope, Kind, Location, Enabled, Protected | Out-String | Write-Host }
            Wait-WOKey; continue
        }
        if ($in -notmatch '^(?<sim>[Ss]\s+)?(?<op>[DdEe])\s*(?<nums>[\d,\-\s]+)$') { Write-Host '  Comando inválido.' -ForegroundColor Yellow; continue }
        $simulate = [bool]$Matches['sim']
        $enable = ($Matches['op'] -match '[Ee]')
        $targets = @(ConvertFrom-WONumberList -Text $Matches['nums'] -Max $items.Count | ForEach-Object { $items[$_ - 1] })
        if ($targets.Count -eq 0) { continue }

        $previous = $global:WO.DryRun
        if ($simulate) { $global:WO.DryRun = $true }
        try {
            if (-not $global:WO.DryRun) {
                $verb = if ($enable) { 'ativar' } else { 'desativar' }
                if (-not (Confirm-WOAction -Message "Deseja $verb $($targets.Count) item(ns): $(($targets | ForEach-Object { $_.Name }) -join ', ')?")) { continue }
                if (-not (Start-WOBackupSession -Reason "Inicialização: $verb $($targets.Count) item(ns)" -SkipRestorePoint:(-not $global:WO.IsAdmin))) { continue }
            }
            foreach ($t in $targets) {
                try {
                    $r = Set-WOStartupItemEnabled -Item $t -Enabled $enable
                    switch ($r) {
                        'Unchanged' { Write-WOStatus -Status SKIPPED -Message "$($t.Name): já estava no estado desejado." -Id "startup:$($t.Name)" }
                        'Simulated' { Write-WOStatus -Status SIMULATED -Message "$($t.Name): seria $(if ($enable) { 'ativado' } else { 'desativado' })." -Id "startup:$($t.Name)" }
                        default { Write-WOStatus -Status SUCCESS -Message "$($t.Name): $(if ($enable) { 'ativado' } else { 'desativado' }) (efeito no próximo logon)." -Id "startup:$($t.Name)" }
                    }
                } catch { Write-WOStatus -Status ERROR -Message "$($t.Name): $($_.Exception.Message)" -Id "startup:$($t.Name)" }
            }
        } finally {
            $global:WO.DryRun = $previous
            if ($global:WO.Session) { Stop-WOBackupSession }
        }
        Wait-WOKey
    }
}

# ---------------------------------------------------------------------------
# Serviços
# ---------------------------------------------------------------------------
function Get-WOServiceInventory {
    $cores = [Environment]::ProcessorCount
    $procs = @{}
    foreach ($p in Get-Process -ErrorAction SilentlyContinue) { $procs[$p.Id] = $p }
    $now = Get-Date
    $list = @()
    foreach ($s in @(Get-WOCim -ClassName Win32_Service)) {
        $exe = Get-WOExecutablePath $s.PathName
        $company = Get-WOFileCompany $exe
        $isMs = ($company -match 'Microsoft') -or ("$exe" -match '\\Windows\\(System32|SysWOW64)\\svchost\.exe$')
        $cpu = $null; $mem = $null; $shared = $false
        if ($s.ProcessId -and $procs.ContainsKey([int]$s.ProcessId)) {
            $p = $procs[[int]$s.ProcessId]
            try {
                $elapsed = ($now - $p.StartTime).TotalSeconds
                if ($elapsed -gt 0) { $cpu = [math]::Round($p.TotalProcessorTime.TotalSeconds / $elapsed / $cores * 100, 2) }
            } catch { }
            $mem = [math]::Round($p.WorkingSet64 / 1MB, 0)
            $shared = ($p.ProcessName -eq 'svchost')
        }
        $list += [pscustomobject]@{
            Name = $s.Name; DisplayName = $s.DisplayName; State = $s.State; StartMode = $s.StartMode
            Executable = $exe; Company = $company; IsMicrosoft = [bool]$isMs; ProcessId = $s.ProcessId
            AvgCpuPercent = $cpu; WorkingSetMB = $mem; SharedProcess = $shared
            Protected = Test-WOProtectedService -Name $s.Name
        }
    }
    return $list
}

function Show-WOServicesAnalysis {
    Write-WOHeader 'Análise de serviços'
    Write-Host '  Coletando serviços e processos...' -ForegroundColor DarkGray
    $inv = @(Get-WOServiceInventory)
    $running = @($inv | Where-Object { $_.State -eq 'Running' })
    Write-WOKeyValue 'Serviços instalados' $inv.Count
    Write-WOKeyValue 'Em execução' $running.Count
    Write-WOKeyValue 'Inicialização automática' @($inv | Where-Object { $_.StartMode -eq 'Auto' }).Count
    Write-WOKeyValue 'De terceiros em execução' @($running | Where-Object { -not $_.IsMicrosoft }).Count

    Write-WOSection 'Serviços com maior consumo (processo próprio; média de CPU desde o início do processo)'
    Write-Host ('  {0,-38} {1,8} {2,9}  {3}' -f 'Serviço', 'CPU méd.', 'Memória', 'Editor') -ForegroundColor DarkGray
    $heavy = @($running | Where-Object { -not $_.SharedProcess -and $null -ne $_.WorkingSetMB } | Sort-Object @{ e = { $_.AvgCpuPercent } } , WorkingSetMB -Descending | Select-Object -First 12)
    foreach ($s in $heavy) {
        $color = if ($s.AvgCpuPercent -gt 1 -or $s.WorkingSetMB -gt 300) { 'Yellow' } else { 'Gray' }
        $cpuText = if ($null -eq $s.AvgCpuPercent) { 'n/d' } else { '{0}%' -f $s.AvgCpuPercent }
        Write-Host ('  {0,-38} {1,8} {2,6} MB  {3}' -f $s.Name, $cpuText, $s.WorkingSetMB, $s.Company) -ForegroundColor $color
    }
    Write-Host '  (Serviços em svchost compartilhado não são listados individualmente: o consumo é do grupo.' -ForegroundColor DarkGray
    Write-Host '   "n/d": o tempo de CPU de processos do sistema só pode ser lido como administrador.)' -ForegroundColor DarkGray

    Write-WOSection 'Serviços de terceiros com inicialização automática'
    $third = @($inv | Where-Object { -not $_.IsMicrosoft -and $_.StartMode -eq 'Auto' } | Sort-Object Name)
    if ($third.Count -eq 0) { Write-Host '  Nenhum.' -ForegroundColor DarkGray }
    foreach ($s in $third) {
        Write-Host ('  {0,-34} {1,-9} {2}{3}' -f $s.Name, $s.State, $s.Company, $(if ($s.Protected) { '  [protegido]' } else { '' })) -ForegroundColor $(if ($s.Protected) { 'DarkCyan' } else { 'Gray' })
    }
    Write-Host ''
    Write-Host '  Serviços do Windows não são alterados por esta ferramenta. Para serviços de terceiros, use a opção' -ForegroundColor DarkGray
    Write-Host '  "Definir serviços de terceiros como Manual" (reversível) no menu de CPU e energia.' -ForegroundColor DarkGray
}

function Invoke-WOThirdPartyServiceTuning {
    $inv = @(Get-WOServiceInventory | Where-Object { -not $_.IsMicrosoft -and $_.StartMode -eq 'Auto' -and -not $_.Protected } | Sort-Object Name)
    if ($inv.Count -eq 0) { Write-WOStatus -Status SKIPPED -Message 'Nenhum serviço de terceiros elegível (não protegido e automático).' -NoRecord; return }
    Write-Host '  "Manual" permite que o programa inicie o serviço quando precisar. Alguns aplicativos (ex.: software de' -ForegroundColor Yellow
    Write-Host '  periféricos/RGB) podem deixar de funcionar até serem abertos; reverta pela opção [14] se necessário.' -ForegroundColor Yellow
    $items = @($inv | ForEach-Object { [pscustomobject]@{ Label = ('{0,-34} {1,-8} {2}' -f $_.Name, $_.State, $_.Company); Selected = $false; Disabled = $false; Note = $_.DisplayName; Service = $_ } })
    $action = Show-WOChecklist -Items $items -Title 'Serviços de terceiros com inicialização automática'
    if ($action -eq 'Cancel') { return }
    $sel = @($items | Where-Object { $_.Selected })
    if ($sel.Count -eq 0) { return }
    $previous = $global:WO.DryRun
    if ($action -eq 'Simulate') { $global:WO.DryRun = $true }
    try {
        if (-not $global:WO.DryRun) {
            if (-not (Assert-WOAdmin -Operation 'Alterar serviços')) { return }
            if (-not (Confirm-WOAction -Message "Definir $($sel.Count) serviço(s) como Manual?")) { return }
            if (-not (Start-WOBackupSession -Reason "Serviços de terceiros -> Manual ($($sel.Count))")) { return }
        }
        foreach ($s in $sel) {
            try {
                $r = Set-WOServiceStartType -Name $s.Service.Name -StartType Manual
                if ($r -eq 'Simulated') { Write-WOStatus -Status SIMULATED -Message "$($s.Service.Name) seria definido como Manual." -Id "svc:$($s.Service.Name)" }
                elseif ($r -eq 'Unchanged') { Write-WOStatus -Status SKIPPED -Message "$($s.Service.Name) já é Manual." -Id "svc:$($s.Service.Name)" }
                else { Write-WOStatus -Status SUCCESS -Message "$($s.Service.Name) definido como Manual e validado." -Id "svc:$($s.Service.Name)" }
            } catch { Write-WOStatus -Status ERROR -Message "$($s.Service.Name): $($_.Exception.Message)" -Id "svc:$($s.Service.Name)" }
        }
    } finally {
        $global:WO.DryRun = $previous
        if ($global:WO.Session) { Stop-WOBackupSession }
    }
}
