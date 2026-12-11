#requires -Version 5.1
<#
.SYNOPSIS
    Núcleo do Windows Gaming Optimizer: estado global, log, console, configuração,
    catálogo de otimizações e primitivas de alteração com backup/validação.

.NOTES
    Todas as alterações no sistema DEVEM passar pelas primitivas Set-WO* deste arquivo.
    Cada primitiva:
      1. lê o valor atual;
      2. não faz nada se o valor já for o desejado (idempotência);
      3. em modo simulação apenas descreve o que faria;
      4. grava o valor original no journal da sessão ANTES de alterar;
      5. aplica e valida lendo o valor de volta.
#>

# ---------------------------------------------------------------------------
# Estado global
# ---------------------------------------------------------------------------
function Initialize-WOEnvironment {
    param(
        [Parameter(Mandatory)] [string] $Root,
        [switch] $DryRun,
        [switch] $NonInteractive,
        # Somente para a suíte de testes: sem ponto de restauração/baseline e sem exigir admin.
        [switch] $TestMode
    )

    $global:WO = @{
        TestMode       = [bool]$TestMode
        Version        = '1.1.0'
        Root           = $Root
        ModulesDir     = Join-Path $Root 'modules'
        ConfigDir      = Join-Path $Root 'config'
        BackupDir      = Join-Path $Root 'backups'
        LogDir         = Join-Path $Root 'logs'
        SnapshotDir    = Join-Path (Join-Path $Root 'logs') 'snapshots'
        LogFile        = $null
        DryRun         = [bool]$DryRun
        NonInteractive = [bool]$NonInteractive
        IsAdmin        = (Test-WOAdmin)
        Session        = $null
        Hardware       = $null
        Config         = @{}
        Catalog        = [ordered]@{}
        Results        = New-Object System.Collections.ArrayList
        ManualNotes    = New-Object System.Collections.ArrayList
        RebootRequired = $false
    }

    foreach ($dir in @($global:WO.BackupDir, $global:WO.LogDir, $global:WO.SnapshotDir)) {
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    }

    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $global:WO.LogFile = Join-Path $global:WO.LogDir "WindowsOptimizer_$stamp.log"
    Write-WOLog -Level INFO -Message "Windows Gaming Optimizer $($global:WO.Version) iniciado. Admin=$($global:WO.IsAdmin) DryRun=$($global:WO.DryRun) PS=$($PSVersionTable.PSVersion)"

    Import-WOConfig
}

function Test-WOAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

# ---------------------------------------------------------------------------
# Configuração (JSON em config/)
# ---------------------------------------------------------------------------
function ConvertTo-WOHashtable {
    param([Parameter(ValueFromPipeline)] $InputObject)
    process {
        if ($null -eq $InputObject) { return $null }
        if ($InputObject -is [System.Collections.IDictionary]) { return $InputObject }
        if ($InputObject -is [string] -or $InputObject.GetType().IsValueType) { return $InputObject }
        if ($InputObject -is [System.Collections.IEnumerable]) {
            $list = @()
            foreach ($item in $InputObject) { $list += , (ConvertTo-WOHashtable $item) }
            return , $list
        }
        if ($InputObject -is [psobject]) {
            $hash = [ordered]@{}
            foreach ($prop in $InputObject.PSObject.Properties) { $hash[$prop.Name] = ConvertTo-WOHashtable $prop.Value }
            return $hash
        }
        return $InputObject
    }
}

function Read-WOJsonFile {
    param([Parameter(Mandatory)] [string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return ConvertTo-WOHashtable ($raw | ConvertFrom-Json)
}

function Write-WOJsonFile {
    param([Parameter(Mandatory)] [string] $Path, [Parameter(Mandatory)] $Object)
    $json = $Object | ConvertTo-Json -Depth 12
    $tmp = "$Path.tmp"
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Import-WOConfig {
    foreach ($name in @('settings', 'profiles', 'debloat', 'protected')) {
        $path = Join-Path $global:WO.ConfigDir "$name.json"
        try {
            $global:WO.Config[$name] = Read-WOJsonFile -Path $path
            if ($null -eq $global:WO.Config[$name]) { Write-WOLog -Level WARNING -Message "Configuração ausente ou vazia: $path" }
        } catch {
            $global:WO.Config[$name] = $null
            Write-WOLog -Level ERROR -Message "Falha ao ler $path : $($_.Exception.Message)"
        }
    }
}

function Get-WOSetting {
    param([Parameter(Mandatory)] [string] $Name, $Default = $null)
    $s = $global:WO.Config['settings']
    if ($s -and $s.Contains($Name)) { return $s[$Name] }
    return $Default
}

# ---------------------------------------------------------------------------
# Log e console
# ---------------------------------------------------------------------------
function Write-WOLog {
    param(
        [ValidateSet('INFO', 'SUCCESS', 'SKIPPED', 'WARNING', 'ERROR', 'SIMULATED', 'DEBUG')] [string] $Level = 'INFO',
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Message
    )
    if (-not $global:WO -or -not $global:WO.LogFile) { return }
    $line = '{0} [{1,-9}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try {
        [System.IO.File]::AppendAllText($global:WO.LogFile, $line + [Environment]::NewLine, [System.Text.Encoding]::UTF8)
    } catch { }
}

function Write-WOStatus {
    <#
        Exibe e registra um estado padronizado: SUCCESS, SKIPPED, WARNING, ERROR
        (e INFO/SIMULATED como informativos).
    #>
    param(
        [Parameter(Mandatory)] [ValidateSet('SUCCESS', 'SKIPPED', 'WARNING', 'ERROR', 'INFO', 'SIMULATED')] [string] $Status,
        [Parameter(Mandatory)] [string] $Message,
        [string] $Id = '',
        [switch] $NoRecord
    )
    $colors = @{ SUCCESS = 'Green'; SKIPPED = 'DarkGray'; WARNING = 'Yellow'; ERROR = 'Red'; INFO = 'Cyan'; SIMULATED = 'Magenta' }
    Write-Host ('  [{0,-9}] ' -f $Status) -ForegroundColor $colors[$Status] -NoNewline
    Write-Host $Message
    Write-WOLog -Level $Status -Message $(if ($Id) { "[$Id] $Message" } else { $Message })
    if (-not $NoRecord -and $Status -ne 'INFO' -and $global:WO) {
        [void]$global:WO.Results.Add([pscustomobject]@{ Time = Get-Date; Id = $Id; Status = $Status; Message = $Message })
    }
}

function Write-WOHeader {
    param([Parameter(Mandatory)] [string] $Title)
    $line = '=' * 72
    Write-Host ''
    Write-Host $line -ForegroundColor DarkCyan
    Write-Host ("  $Title") -ForegroundColor White
    Write-Host $line -ForegroundColor DarkCyan
    Write-WOLog -Level INFO -Message "=== $Title ==="
}

function Write-WOSection {
    param([Parameter(Mandatory)] [string] $Title)
    Write-Host ''
    Write-Host ("-- $Title " + ('-' * [Math]::Max(3, 68 - $Title.Length))) -ForegroundColor DarkCyan
}

function Write-WOKeyValue {
    param([Parameter(Mandatory)] [string] $Key, [AllowNull()] $Value, [string] $Color = 'Gray')
    $v = if ($null -eq $Value -or "$Value" -eq '') { '-' } else { "$Value" }
    Write-Host ('  {0,-34}: ' -f $Key) -NoNewline -ForegroundColor DarkGray
    Write-Host $v -ForegroundColor $Color
}

function Add-WOManualNote {
    <# Registra uma instrução manual para o relatório final (itens que não podem ser automatizados com segurança). #>
    param([Parameter(Mandatory)] [string] $Area, [Parameter(Mandatory)] [string] $Text)
    if (-not $global:WO) { return }
    $exists = $global:WO.ManualNotes | Where-Object { $_.Area -eq $Area -and $_.Text -eq $Text }
    if (-not $exists) { [void]$global:WO.ManualNotes.Add([pscustomobject]@{ Area = $Area; Text = $Text }) }
}

function Format-WOBytes {
    param([double] $Bytes)
    if ($Bytes -ge 1TB) { return '{0:N2} TB' -f ($Bytes / 1TB) }
    if ($Bytes -ge 1GB) { return '{0:N2} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N1} MB' -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return '{0:N0} KB' -f ($Bytes / 1KB) }
    return '{0:N0} B' -f $Bytes
}

# ---------------------------------------------------------------------------
# Interação
# ---------------------------------------------------------------------------
function Read-WOInput {
    param([Parameter(Mandatory)] [string] $Prompt)
    if ($global:WO -and $global:WO.NonInteractive) { return '' }
    Write-Host "  $Prompt " -ForegroundColor White -NoNewline
    return (Read-Host).Trim()
}

function Confirm-WOAction {
    <#
        Pede confirmação. -Strong exige digitar SIM (usado para operações irreversíveis
        ou de impacto significativo). Em modo não interativo a resposta é sempre NÃO.
    #>
    param([Parameter(Mandatory)] [string] $Message, [switch] $Strong)
    if ($global:WO -and $global:WO.NonInteractive) {
        Write-WOLog -Level INFO -Message "Confirmação negada automaticamente (não interativo): $Message"
        return $false
    }
    Write-Host ''
    if ($Strong) {
        Write-Host "  ATENÇÃO: $Message" -ForegroundColor Yellow
        $answer = Read-WOInput -Prompt 'Digite SIM (em maiúsculas) para confirmar, ou ENTER para cancelar:'
        $ok = ($answer -ceq 'SIM')
    } else {
        $answer = Read-WOInput -Prompt "$Message [s/N]:"
        $ok = ($answer -match '^(s|sim|y|yes)$')
    }
    Write-WOLog -Level INFO -Message ("Confirmação '{0}': {1}" -f $Message, $(if ($ok) { 'SIM' } else { 'NÃO' }))
    return $ok
}

function Wait-WOKey {
    if ($global:WO -and $global:WO.NonInteractive) { return }
    Write-Host ''
    [void](Read-WOInput -Prompt 'Pressione ENTER para continuar...')
}

function Assert-WOAdmin {
    param([string] $Operation = 'Esta operação')
    if ($global:WO.DryRun -or $global:WO.TestMode) { return $true }
    if (-not $global:WO.IsAdmin) {
        Write-WOStatus -Status ERROR -Message "$Operation requer privilégios de administrador. Execute pelo WindowsOptimizer.bat."
        return $false
    }
    return $true
}

# ---------------------------------------------------------------------------
# Utilitários
# ---------------------------------------------------------------------------
function Invoke-WONative {
    <# Executa um executável nativo capturando saída e código de retorno, sem lançar exceção. #>
    param([Parameter(Mandatory)] [string] $FilePath, [string[]] $Arguments = @())
    $output = & $FilePath @Arguments 2>&1 | ForEach-Object { "$_" }
    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = @($output); Text = ($output -join [Environment]::NewLine) }
}

function Get-WOCim {
    <# Get-CimInstance tolerante a falhas (retorna $null em vez de lançar). #>
    param([Parameter(Mandatory)] [string] $ClassName, [string] $Namespace = 'root/cimv2', [string] $Filter)
    try {
        $p = @{ ClassName = $ClassName; Namespace = $Namespace; ErrorAction = 'Stop' }
        if ($Filter) { $p.Filter = $Filter }
        return Get-CimInstance @p
    } catch {
        # Não emite nada: @(Get-WOCim ...) fica vazio (e não com um elemento $null) quando a classe não existe.
        Write-WOLog -Level DEBUG -Message "CIM $Namespace/$ClassName indisponível: $($_.Exception.Message)"
        return
    }
}

function Get-WORegistryValue {
    <# Lê um valor do registro. Retorna $null se a chave ou o valor não existirem. #>
    param([Parameter(Mandatory)] [string] $Path, [Parameter(Mandatory)] [string] $Name)
    try {
        $item = Get-Item -LiteralPath $Path -ErrorAction Stop
        if ($item.GetValueNames() -notcontains $Name) { return $null }
        $v = $item.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
        # Vírgula unária: impede que o pipeline "desenrole" byte[]/string[] em object[].
        if ($v -is [array]) { return , $v }
        return $v
    } catch { return $null }
}

function ConvertTo-WORegistryTypedValue {
    <# Normaliza um valor para o tipo do registro (inclusive valores vindos do JSON do journal). #>
    param($Value, [string] $Kind)
    switch ($Kind) {
        'DWord' {
            $n = [int64]$Value
            if ($n -gt [int32]::MaxValue) { $n = $n - 4294967296 }   # 0xFFFFFFFF é lido de volta como -1
            return [int32]$n
        }
        'QWord' { return [int64]$Value }
        'Binary' {
            if ($Value -is [string]) { return , [Convert]::FromBase64String($Value) }
            return , ([byte[]]@($Value | ForEach-Object { [byte]$_ }))
        }
        'MultiString' { return , ([string[]]@($Value)) }
        default { return "$Value" }
    }
}

function Test-WOValueEqual {
    param($A, $B)
    if ($null -eq $A -and $null -eq $B) { return $true }
    if ($null -eq $A -or $null -eq $B) { return $false }
    if ($A -is [array] -or $B -is [array]) {
        $a1 = @($A); $b1 = @($B)
        if ($a1.Count -ne $b1.Count) { return $false }
        for ($i = 0; $i -lt $a1.Count; $i++) { if ("$($a1[$i])" -ne "$($b1[$i])") { return $false } }
        return $true
    }
    return ("$A" -eq "$B")
}

function Get-WOStatistics {
    <# Estatísticas básicas de uma série numérica (média, mediana, desvio, percentis). #>
    param([double[]] $Values)
    $v = @($Values | Where-Object { $null -ne $_ } | Sort-Object)
    if ($v.Count -eq 0) { return $null }
    $sum = 0.0; foreach ($x in $v) { $sum += $x }
    $mean = $sum / $v.Count
    $sq = 0.0; foreach ($x in $v) { $sq += ($x - $mean) * ($x - $mean) }
    $std = if ($v.Count -gt 1) { [Math]::Sqrt($sq / ($v.Count - 1)) } else { 0.0 }
    return [pscustomobject]@{
        Count  = $v.Count
        Min    = $v[0]
        Max    = $v[$v.Count - 1]
        Mean   = $mean
        Median = (Get-WOPercentile -SortedValues $v -Percentile 50)
        StdDev = $std
        P99    = (Get-WOPercentile -SortedValues $v -Percentile 99)
        P999   = (Get-WOPercentile -SortedValues $v -Percentile 99.9)
    }
}

function Get-WOPercentile {
    <# Percentil por interpolação linear sobre valores já ordenados. #>
    param([double[]] $SortedValues, [double] $Percentile)
    $n = $SortedValues.Count
    if ($n -eq 0) { return $null }
    if ($n -eq 1) { return $SortedValues[0] }
    $rank = ($Percentile / 100.0) * ($n - 1)
    $lo = [Math]::Floor($rank); $hi = [Math]::Ceiling($rank)
    if ($lo -eq $hi) { return $SortedValues[[int]$lo] }
    return $SortedValues[[int]$lo] + ($rank - $lo) * ($SortedValues[[int]$hi] - $SortedValues[[int]$lo])
}

# ---------------------------------------------------------------------------
# Catálogo de otimizações
# ---------------------------------------------------------------------------
function Register-WOOptimization {
    <#
    .SYNOPSIS
        Registra uma otimização no catálogo.
    .PARAMETER Evidence
        Comprovada   = documentada pela Microsoft/fabricante e com efeito mensurável.
        Recomendada  = baseada em documentação oficial, efeito depende do cenário.
        Experimental = ganho não garantido; aplicada só quando escolhida explicitamente.
    .PARAMETER Reversible
        Total, Parcial ou Nao. Itens Parcial/Nao exigem confirmação explícita.
    .PARAMETER Requirement
        Scriptblock(param($hw)) que retorna $null quando aplicável, ou o motivo de não ser aplicável.
    .PARAMETER IsApplied
        Scriptblock(param($hw)) que retorna $true quando o estado desejado já está presente.
        Usado para idempotência e para validar após aplicar.
    .PARAMETER Apply
        Scriptblock(param($hw)) que usa SOMENTE as primitivas Set-WO*/Remove-WO*.
    #>
    param(
        [Parameter(Mandatory)] [string] $Id,
        [Parameter(Mandatory)] [string] $Module,
        [Parameter(Mandatory)] [string] $Title,
        [Parameter(Mandatory)] [string] $Description,
        [Parameter(Mandatory)] [string] $Justification,
        [Parameter(Mandatory)] [ValidateSet('Comprovada', 'Recomendada', 'Experimental')] [string] $Evidence,
        [ValidateSet('Total', 'Parcial', 'Nao')] [string] $Reversible = 'Total',
        [ValidateSet('Baixo', 'Medio', 'Alto')] [string] $Risk = 'Baixo',
        [bool] $RequiresReboot = $false,
        [bool] $RequiresConfirmation = $false,
        [string[]] $DependsOn = @(),
        [string] $Reference = '',
        [scriptblock] $Requirement = { $null },
        [Parameter(Mandatory)] [scriptblock] $IsApplied,
        [Parameter(Mandatory)] [scriptblock] $Apply
    )
    if (-not $global:WO) { throw 'Initialize-WOEnvironment não foi executado.' }
    $global:WO.Catalog[$Id] = [pscustomobject]@{
        Id = $Id; Module = $Module; Title = $Title; Description = $Description
        Justification = $Justification; Evidence = $Evidence; Reversible = $Reversible; Risk = $Risk
        RequiresReboot = $RequiresReboot; RequiresConfirmation = ($RequiresConfirmation -or $Reversible -ne 'Total' -or $Evidence -eq 'Experimental')
        DependsOn = $DependsOn; Reference = $Reference
        Requirement = $Requirement; IsApplied = $IsApplied; Apply = $Apply
    }
}

function Get-WOOptimization {
    param([string[]] $Id, [string] $Module)
    $all = @($global:WO.Catalog.Values)
    if ($Module) { $all = @($all | Where-Object { $_.Module -eq $Module }) }
    # Mantém a ordem de registro do catálogo (ex.: plano de energia antes dos ajustes do plano).
    if ($Id) { $all = @($all | Where-Object { $Id -contains $_.Id }) }
    return $all
}

function Get-WOOptimizationState {
    <# Avalia aplicabilidade e estado atual de uma otimização sem alterar nada. #>
    param([Parameter(Mandatory)] $Definition, $Hardware = $global:WO.Hardware)
    $reason = $null; $applied = $false; $err = $null
    try { $reason = & $Definition.Requirement $Hardware } catch { $reason = "Erro na verificação de requisitos: $($_.Exception.Message)" }
    if (-not $reason) {
        try { $applied = [bool](& $Definition.IsApplied $Hardware) }
        catch {
            # Se o estado atual não pode ser lido, não aplicamos "às cegas".
            $err = $_.Exception.Message
            $reason = "Não foi possível verificar o estado atual: $err"
        }
    }
    $state = if ($reason) { 'NaoAplicavel' } elseif ($applied) { 'JaAplicada' } else { 'Pendente' }
    return [pscustomobject]@{ Definition = $Definition; State = $state; Reason = $reason; Error = $err }
}

function Get-WOEvidenceColor {
    param([string] $Evidence)
    switch ($Evidence) { 'Comprovada' { 'Green' } 'Recomendada' { 'Cyan' } default { 'Yellow' } }
}

function Show-WOOptimizationPlan {
    param([Parameter(Mandatory)] [object[]] $States)
    $i = 0
    foreach ($s in $States) {
        $i++
        $d = $s.Definition
        $stateText = switch ($s.State) { 'Pendente' { 'PENDENTE' } 'JaAplicada' { 'JA APLICADA' } default { 'N/A' } }
        $stateColor = switch ($s.State) { 'Pendente' { 'White' } 'JaAplicada' { 'DarkGreen' } default { 'DarkGray' } }
        Write-Host ('  {0,3}. ' -f $i) -NoNewline -ForegroundColor DarkGray
        Write-Host ('{0,-12}' -f $stateText) -NoNewline -ForegroundColor $stateColor
        Write-Host ('{0,-13}' -f $d.Evidence) -NoNewline -ForegroundColor (Get-EvidenceColorSafe $d.Evidence)
        Write-Host $d.Title
        $flags = @()
        if ($d.Reversible -ne 'Total') { $flags += "reversível: $($d.Reversible)" }
        if ($d.RequiresReboot) { $flags += 'requer reinício' }
        if ($d.Risk -ne 'Baixo') { $flags += "risco: $($d.Risk)" }
        if ($flags) { Write-Host ('{0,30}({1})' -f '', ($flags -join ', ')) -ForegroundColor DarkYellow }
        if ($s.State -eq 'NaoAplicavel' -and $s.Reason) { Write-Host ('{0,30}motivo: {1}' -f '', $s.Reason) -ForegroundColor DarkGray }
    }
}

function Get-EvidenceColorSafe { param([string] $Evidence) return (Get-WOEvidenceColor $Evidence) }

function Invoke-WOOptimizations {
    <#
    .SYNOPSIS
        Motor de execução: avalia, apresenta o plano, solicita confirmações, cria backup
        (sessão + ponto de restauração), aplica em ordem de dependência, valida e resume.
    #>
    param(
        [Parameter(Mandatory)] [string[]] $Ids,
        [string] $Label = 'Otimização',
        [switch] $DryRun,
        [switch] $SkipPlanConfirmation
    )

    $previousDryRun = $global:WO.DryRun
    if ($DryRun) { $global:WO.DryRun = $true }
    $hw = Get-WOHardwareInfo
    try {
        $defs = @(Get-WOOptimization -Id $Ids)
        $missing = @($Ids | Where-Object { -not $global:WO.Catalog.Contains($_) })
        foreach ($m in $missing) { Write-WOStatus -Status WARNING -Message "Otimização desconhecida ignorada: $m" -Id $m }
        if ($defs.Count -eq 0) { Write-WOStatus -Status SKIPPED -Message 'Nenhuma otimização selecionada.'; return }

        $defs = @(Sort-WOByDependency -Definitions $defs)
        Write-WOHeader "$Label$(if ($global:WO.DryRun) { ' (SIMULAÇÃO - nenhuma alteração será feita)' })"
        Write-Host '  Avaliando estado atual...' -ForegroundColor DarkGray
        $states = @($defs | ForEach-Object { Get-WOOptimizationState -Definition $_ -Hardware $hw })
        Show-WOOptimizationPlan -States $states

        $pending = @($states | Where-Object { $_.State -eq 'Pendente' })
        foreach ($s in $states | Where-Object { $_.State -eq 'JaAplicada' }) {
            Write-WOLog -Level SKIPPED -Message "[$($s.Definition.Id)] já aplicada"
        }
        if ($pending.Count -eq 0) {
            Write-Host ''
            Write-WOStatus -Status SKIPPED -Message 'Nada a fazer: todas as otimizações aplicáveis já estão no estado desejado.'
            return
        }

        Write-Host ''
        Write-Host ("  {0} pendente(s), {1} já aplicada(s), {2} não aplicável(is)." -f $pending.Count,
            @($states | Where-Object { $_.State -eq 'JaAplicada' }).Count,
            @($states | Where-Object { $_.State -eq 'NaoAplicavel' }).Count) -ForegroundColor White

        if (-not $global:WO.DryRun) {
            if (-not (Assert-WOAdmin -Operation 'Aplicar otimizações')) { return }
            if (-not $SkipPlanConfirmation) {
                if (-not (Confirm-WOAction -Message "Aplicar as $($pending.Count) otimização(ões) pendente(s)?")) {
                    Write-WOStatus -Status SKIPPED -Message 'Operação cancelada pelo usuário.'
                    return
                }
            }
        }

        # Confirmações individuais para itens não totalmente reversíveis ou sensíveis
        $approved = New-Object System.Collections.ArrayList
        foreach ($s in $pending) {
            $d = $s.Definition
            if ($d.RequiresConfirmation -and -not $global:WO.DryRun) {
                Write-Host ''
                Write-Host "  >> $($d.Title)" -ForegroundColor White
                Write-Host "     $($d.Description)" -ForegroundColor Gray
                Write-Host "     Justificativa: $($d.Justification)" -ForegroundColor DarkGray
                $msg = if ($d.Reversible -eq 'Nao') { "'$($d.Title)' NÃO é reversível automaticamente. Deseja continuar?" }
                elseif ($d.Reversible -eq 'Parcial') { "'$($d.Title)' é apenas PARCIALMENTE reversível. Deseja continuar?" }
                else { "Aplicar '$($d.Title)'?" }
                $strong = ($d.Reversible -ne 'Total')
                if (Confirm-WOAction -Message $msg -Strong:$strong) { [void]$approved.Add($s) }
                else { Write-WOStatus -Status SKIPPED -Message "$($d.Title): não confirmado pelo usuário." -Id $d.Id }
            } else {
                [void]$approved.Add($s)
            }
        }
        if ($approved.Count -eq 0) { Write-WOStatus -Status SKIPPED -Message 'Nenhuma otimização confirmada.'; return }

        if (-not $global:WO.DryRun) {
            if (-not (Start-WOBackupSession -Reason $Label)) {
                Write-WOStatus -Status ERROR -Message 'Backup não pôde ser preparado. Nenhuma alteração foi feita.'
                return
            }
        }

        $failed = @{}
        $counter = 0
        $summary = @{ SUCCESS = 0; WARNING = 0; ERROR = 0; SKIPPED = 0; SIMULATED = 0 }
        Write-WOSection 'Execução'
        foreach ($s in $approved) {
            $counter++
            $d = $s.Definition
            $pct = [int](($counter - 1) * 100 / $approved.Count)
            Write-Progress -Activity $Label -Status "[$counter/$($approved.Count)] $($d.Title)" -PercentComplete $pct
            Write-Host ("  [{0}/{1}] {2}" -f $counter, $approved.Count, $d.Title) -ForegroundColor White

            $blocked = @($d.DependsOn | Where-Object { $failed.ContainsKey($_) })
            if ($blocked.Count -gt 0) {
                Write-WOStatus -Status SKIPPED -Message "$($d.Title): dependência falhou ($($blocked -join ', ')). Não aplicada por segurança." -Id $d.Id
                $failed[$d.Id] = $true; $summary.SKIPPED++
                continue
            }

            try {
                Write-WOLog -Level INFO -Message "Aplicando [$($d.Id)] $($d.Title)"
                & $d.Apply $hw | Out-Null
                if ($global:WO.DryRun) {
                    Write-WOStatus -Status SIMULATED -Message "$($d.Title): seria aplicada." -Id $d.Id
                    $summary.SIMULATED++
                    continue
                }
                $ok = $false
                try { $ok = [bool](& $d.IsApplied $hw) } catch { $ok = $false }
                if ($ok) {
                    Write-WOStatus -Status SUCCESS -Message "$($d.Title): aplicada e validada." -Id $d.Id
                    $summary.SUCCESS++
                } elseif ($d.RequiresReboot) {
                    Write-WOStatus -Status WARNING -Message "$($d.Title): aplicada; a validação final depende de reinício." -Id $d.Id
                    $summary.WARNING++
                } else {
                    Write-WOStatus -Status WARNING -Message "$($d.Title): executada, mas a validação não confirmou o estado esperado." -Id $d.Id
                    $summary.WARNING++
                }
                if ($d.RequiresReboot) { $global:WO.RebootRequired = $true }
            } catch {
                $failed[$d.Id] = $true
                $summary.ERROR++
                Write-WOStatus -Status ERROR -Message "$($d.Title): $($_.Exception.Message)" -Id $d.Id
                Write-WOLog -Level ERROR -Message ($_.ScriptStackTrace | Out-String)
            }
        }
        Write-Progress -Activity $Label -Completed

        Write-WOSection 'Resumo'
        if ($global:WO.DryRun) {
            Write-Host ("  SIMULATED: {0}  SKIPPED: {1}" -f $summary.SIMULATED, $summary.SKIPPED) -ForegroundColor Magenta
            Write-Host '  Nenhuma alteração foi feita no sistema.' -ForegroundColor Magenta
        } else {
            Write-Host ("  SUCCESS: {0}  WARNING: {1}  ERROR: {2}  SKIPPED: {3}" -f $summary.SUCCESS, $summary.WARNING, $summary.ERROR, $summary.SKIPPED) -ForegroundColor White
            if ($global:WO.Session) { Write-Host "  Backup da sessão: $($global:WO.Session.Path)" -ForegroundColor DarkGray }
            if ($global:WO.RebootRequired) { Write-Host '  Algumas alterações só terão efeito após reiniciar o computador.' -ForegroundColor Yellow }
        }
        $report = Write-WOReport -Title $Label
        if ($report) { Write-Host "  Relatório: $report" -ForegroundColor DarkGray }
    } finally {
        $global:WO.DryRun = $previousDryRun
        if ($global:WO.Session) { Stop-WOBackupSession }
    }
}

function Sort-WOByDependency {
    param([object[]] $Definitions)
    $byId = @{}; foreach ($d in $Definitions) { $byId[$d.Id] = $d }
    $visited = @{}; $result = New-Object System.Collections.ArrayList
    $visit = $null
    $visit = {
        param($d)
        if ($visited.ContainsKey($d.Id)) { return }
        $visited[$d.Id] = $true
        foreach ($dep in $d.DependsOn) { if ($byId.ContainsKey($dep)) { & $visit $byId[$dep] } }
        [void]$result.Add($d)
    }
    foreach ($d in $Definitions) { & $visit $d }
    return $result.ToArray()
}

function Write-WOReport {
    <# Gera um relatório Markdown com os resultados e as instruções manuais acumuladas. #>
    param([string] $Title = 'Relatório')
    try {
        $path = Join-Path $global:WO.LogDir ("Relatorio_{0}.md" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.AppendLine("# $Title")
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine("- Data: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
        [void]$sb.AppendLine("- Simulação: $($global:WO.DryRun)")
        if ($global:WO.Session) { [void]$sb.AppendLine("- Sessão de backup: ``$($global:WO.Session.Path)``") }
        if ($global:WO.Hardware) {
            $h = $global:WO.Hardware
            [void]$sb.AppendLine("- Sistema: $($h.OS.Caption) build $($h.OS.Build).$($h.OS.UBR)")
            [void]$sb.AppendLine("- CPU: $($h.CPU.Name)")
            [void]$sb.AppendLine("- GPU: $((@($h.GPUs) | ForEach-Object { $_.Name }) -join '; ')")
        }
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('## Resultados')
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('| Estado | Id | Mensagem |')
        [void]$sb.AppendLine('|---|---|---|')
        foreach ($r in $global:WO.Results) { [void]$sb.AppendLine("| $($r.Status) | $($r.Id) | $($r.Message -replace '\|', '/') |") }
        if ($global:WO.ManualNotes.Count -gt 0) {
            [void]$sb.AppendLine('')
            [void]$sb.AppendLine('## Ações manuais recomendadas')
            [void]$sb.AppendLine('')
            [void]$sb.AppendLine('Itens que não podem ser automatizados com segurança por métodos documentados:')
            [void]$sb.AppendLine('')
            foreach ($g in ($global:WO.ManualNotes | Group-Object Area)) {
                [void]$sb.AppendLine("### $($g.Name)")
                foreach ($n in $g.Group) { [void]$sb.AppendLine("- $($n.Text)") }
                [void]$sb.AppendLine('')
            }
        }
        if ($global:WO.RebootRequired) { [void]$sb.AppendLine(''); [void]$sb.AppendLine('**Reinicie o computador para concluir algumas alterações.**') }
        [System.IO.File]::WriteAllText($path, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))
        return $path
    } catch {
        Write-WOLog -Level ERROR -Message "Falha ao gerar relatório: $($_.Exception.Message)"
        return $null
    }
}

function Show-WOManualNotes {
    <# Mostra apenas as instruções ainda não exibidas (todas continuam no relatório final). #>
    if (-not $global:WO.ContainsKey('NotesShown')) { $global:WO.NotesShown = 0 }
    if ($global:WO.NotesShown -gt $global:WO.ManualNotes.Count) { $global:WO.NotesShown = 0 }
    $new = @($global:WO.ManualNotes | Select-Object -Skip $global:WO.NotesShown)
    if ($new.Count -eq 0) { return }
    $global:WO.NotesShown = $global:WO.ManualNotes.Count
    Write-WOSection 'Ações manuais recomendadas'
    foreach ($g in ($new | Group-Object Area)) {
        Write-Host "  [$($g.Name)]" -ForegroundColor Cyan
        foreach ($n in $g.Group) { Write-Host "   - $($n.Text)" -ForegroundColor Gray }
    }
}

# ---------------------------------------------------------------------------
# Primitivas de alteração (com journal e validação)
# ---------------------------------------------------------------------------
function Write-WOSimulation {
    param([Parameter(Mandatory)] [string] $Message)
    Write-Host "      [SIMULAÇÃO] $Message" -ForegroundColor Magenta
    Write-WOLog -Level SIMULATED -Message $Message
}

function Assert-WOSessionActive {
    if (-not $global:WO.Session) { throw 'Nenhuma sessão de backup ativa: alteração bloqueada por segurança.' }
}

function Set-WORegistryValue {
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [AllowEmptyString()] $Value,
        [ValidateSet('DWord', 'QWord', 'String', 'ExpandString', 'MultiString', 'Binary')] [string] $Type = 'DWord'
    )
    $Value = ConvertTo-WORegistryTypedValue -Value $Value -Kind $Type
    $keyExists = Test-Path -LiteralPath $Path
    $current = $null; $currentKind = $null; $valueExists = $false
    if ($keyExists) {
        $item = Get-Item -LiteralPath $Path
        if ($item.GetValueNames() -contains $Name) {
            $valueExists = $true
            $current = $item.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
            $currentKind = $item.GetValueKind($Name).ToString()
        }
    }
    if ($valueExists -and $currentKind -eq $Type -and (Test-WOValueEqual $current $Value)) {
        Write-WOLog -Level DEBUG -Message "Registro já no estado desejado: $Path\$Name"
        return 'Unchanged'
    }
    $display = if ($Value -is [array]) { ($Value -join ',') } else { "$Value" }
    if ($global:WO.DryRun) {
        Write-WOSimulation "Registro $Path\$Name = $display ($Type)  [atual: $(if ($valueExists) { "$current" } else { 'inexistente' })]"
        return 'Simulated'
    }
    Assert-WOSessionActive
    # byte[] é gravado no journal como lista de inteiros (serialização JSON estável).
    $oldForJournal = if ($current -is [byte[]]) { @($current | ForEach-Object { [int]$_ }) } else { $current }
    $newForJournal = if ($Value -is [byte[]]) { @($Value | ForEach-Object { [int]$_ }) } else { $Value }
    $entry = Add-WOJournalEntry -Type 'Registry' -Data @{
        Path = $Path; Name = $Name; KeyExisted = $keyExists; Existed = $valueExists
        OldValue = $oldForJournal; OldKind = $currentKind; NewValue = $newForJournal; NewKind = $Type
    }
    if (-not $keyExists) { New-Item -Path $Path -Force -ErrorAction Stop | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
    $check = Get-WORegistryValue -Path $Path -Name $Name
    if (-not (Test-WOValueEqual $check $Value)) { throw "Validação falhou para $Path\$Name (lido: $check)" }
    Complete-WOJournalEntry -Entry $entry
    Write-WOLog -Level INFO -Message "Registro definido: $Path\$Name = $display"
    return 'Changed'
}

function Test-WORegistrySet {
    <# $true se TODOS os itens @{Path;Name;Value} já estão com o valor desejado. #>
    param([Parameter(Mandatory)] [object[]] $Items)
    foreach ($i in $Items) {
        $cur = Get-WORegistryValue -Path $i.Path -Name $i.Name
        if ($null -eq $cur -or "$cur" -ne "$($i.Value)") { return $false }
    }
    return $true
}

function Set-WORegistrySet {
    param([Parameter(Mandatory)] [object[]] $Items)
    foreach ($i in $Items) {
        $type = if ($i.Type) { $i.Type } else { 'DWord' }
        Set-WORegistryValue -Path $i.Path -Name $i.Name -Value $i.Value -Type $type | Out-Null
    }
}

function Show-WOChecklist {
    <#
    .SYNOPSIS
        Lista de seleção interativa. Itens: objetos com Label, Selected (bool), Detail (opcional),
        Disabled (bool, opcional) e Note (opcional). Retorna 'Apply', 'Simulate' ou 'Cancel'.
        A propriedade Selected dos itens é alterada no próprio objeto.
    #>
    param([Parameter(Mandatory)] [object[]] $Items, [string] $Title = 'Seleção')
    while ($true) {
        Write-WOSection $Title
        for ($i = 0; $i -lt $Items.Count; $i++) {
            $it = $Items[$i]
            $mark = if ($it.Disabled) { '[-]' } elseif ($it.Selected) { '[x]' } else { '[ ]' }
            $color = if ($it.Disabled) { 'DarkGray' } elseif ($it.Selected) { 'White' } else { 'Gray' }
            Write-Host ('  {0,3}. {1} {2}' -f ($i + 1), $mark, $it.Label) -ForegroundColor $color
            if ($it.PSObject.Properties['Note'] -and $it.Note) { Write-Host ('{0,12}{1}' -f '', $it.Note) -ForegroundColor DarkGray }
        }
        Write-Host ''
        Write-Host '  Números (ex.: 1,3,5-7) alternam a seleção | T = todos | N = nenhum | D<n> = detalhes' -ForegroundColor DarkGray
        Write-Host '  S = simular selecionados | A = aplicar selecionados | 0 = voltar' -ForegroundColor DarkGray
        $in = Read-WOInput -Prompt 'Comando:'
        switch -Regex ($in) {
            '^0$|^$' { return 'Cancel' }
            '^[Tt]$' { foreach ($it in $Items) { if (-not $it.Disabled) { $it.Selected = $true } }; continue }
            '^[Nn]$' { foreach ($it in $Items) { $it.Selected = $false }; continue }
            '^[Ss]$' { return 'Simulate' }
            '^[Aa]$' { return 'Apply' }
            '^[Dd]\s*(\d+)$' {
                $n = [int]$Matches[1]
                if ($n -ge 1 -and $n -le $Items.Count -and $Items[$n - 1].PSObject.Properties['Detail']) {
                    Write-Host ''
                    foreach ($line in @($Items[$n - 1].Detail)) { Write-Host "  $line" -ForegroundColor Gray }
                    Wait-WOKey
                }
                continue
            }
            '^[\d,\-\s]+$' {
                foreach ($n in (ConvertFrom-WONumberList -Text $in -Max $Items.Count)) {
                    $it = $Items[$n - 1]
                    if (-not $it.Disabled) { $it.Selected = -not $it.Selected }
                }
                continue
            }
            default { Write-Host '  Comando inválido.' -ForegroundColor Yellow }
        }
    }
}

function ConvertFrom-WONumberList {
    <# Converte "1,3,5-7" em 1,3,5,6,7 (limitado a 1..Max). #>
    param([string] $Text, [int] $Max)
    $out = New-Object System.Collections.Generic.List[int]
    foreach ($part in ($Text -split ',')) {
        $p = $part.Trim()
        if ($p -match '^(\d+)\s*-\s*(\d+)$') {
            $a = [int]$Matches[1]; $b = [int]$Matches[2]
            if ($a -gt $b) { $t = $a; $a = $b; $b = $t }
            for ($n = $a; $n -le $b; $n++) { if ($n -ge 1 -and $n -le $Max -and -not $out.Contains($n)) { $out.Add($n) } }
        } elseif ($p -match '^\d+$') {
            $n = [int]$p
            if ($n -ge 1 -and $n -le $Max -and -not $out.Contains($n)) { $out.Add($n) }
        }
    }
    return $out.ToArray()
}

function Remove-WORegistryValue {
    param([Parameter(Mandatory)] [string] $Path, [Parameter(Mandatory)] [string] $Name)
    if (-not (Test-Path -LiteralPath $Path)) { return 'Unchanged' }
    $item = Get-Item -LiteralPath $Path
    if ($item.GetValueNames() -notcontains $Name) { return 'Unchanged' }
    $old = $item.GetValue($Name, $null, 'DoNotExpandEnvironmentNames'); $kind = $item.GetValueKind($Name).ToString()
    if ($old -is [byte[]]) { $old = @($old | ForEach-Object { [int]$_ }) }
    if ($global:WO.DryRun) { Write-WOSimulation "Remover valor $Path\$Name (atual: $old)"; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'Registry' -Data @{ Path = $Path; Name = $Name; KeyExisted = $true; Existed = $true; OldValue = $old; OldKind = $kind; NewValue = $null; NewKind = $null }
    Remove-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

function Get-WOServiceStartType {
    <# Lê o tipo de inicialização diretamente do registro (inclui 'AutomaticDelayed'). #>
    param([Parameter(Mandatory)] [string] $Name)
    $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    $start = Get-WORegistryValue -Path $key -Name 'Start'
    if ($null -eq $start) { return $null }
    $delayed = Get-WORegistryValue -Path $key -Name 'DelayedAutostart'
    switch ([int]$start) {
        0 { 'Boot' } 1 { 'System' }
        2 { if ($delayed -eq 1) { 'AutomaticDelayed' } else { 'Automatic' } }
        3 { 'Manual' } 4 { 'Disabled' } default { "$start" }
    }
}

function Test-WOProtectedService {
    param([Parameter(Mandatory)] [string] $Name)
    $p = $global:WO.Config['protected']
    if (-not $p) { return $true }  # sem lista de proteção, tudo é tratado como protegido
    foreach ($pattern in @($p.Services) + @($p.AntiCheatServices)) {
        if ($Name -like $pattern) { return $true }
    }
    return $false
}

function Set-WOServiceStartType {
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [ValidateSet('Automatic', 'AutomaticDelayed', 'Manual', 'Disabled')] [string] $StartType,
        [switch] $AllowProtected
    )
    if (-not $AllowProtected -and (Test-WOProtectedService -Name $Name)) { throw "Serviço '$Name' está na lista de proteção e não será alterado." }
    $current = Get-WOServiceStartType -Name $Name
    if ($null -eq $current) { throw "Serviço '$Name' não encontrado." }
    if ($current -eq $StartType) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation "Serviço $Name : $current -> $StartType"; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'Service' -Data @{ Name = $Name; OldStartType = $current; NewStartType = $StartType }
    $scType = @{ Automatic = 'auto'; AutomaticDelayed = 'delayed-auto'; Manual = 'demand'; Disabled = 'disabled' }[$StartType]
    $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\sc.exe" -Arguments @('config', $Name, 'start=', $scType)
    if ($r.ExitCode -ne 0) { throw "sc.exe falhou ($($r.ExitCode)): $($r.Text)" }
    $after = Get-WOServiceStartType -Name $Name
    if ($after -ne $StartType) { throw "Validação falhou: serviço $Name está como $after" }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

function Set-WOScheduledTaskEnabled {
    param([Parameter(Mandatory)] [string] $TaskPath, [Parameter(Mandatory)] [string] $TaskName, [Parameter(Mandatory)] [bool] $Enabled)
    $task = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $task) { return 'NotFound' }
    $isEnabled = ($task.State -ne 'Disabled')
    if ($isEnabled -eq $Enabled) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation "Tarefa $TaskPath$TaskName : $(if ($Enabled) { 'habilitar' } else { 'desabilitar' })"; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'ScheduledTask' -Data @{ TaskPath = $TaskPath; TaskName = $TaskName; OldEnabled = $isEnabled; NewEnabled = $Enabled }
    if ($Enabled) { Enable-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop | Out-Null }
    else { Disable-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop | Out-Null }
    $after = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName
    if (($after.State -ne 'Disabled') -ne $Enabled) { throw "Validação falhou para a tarefa $TaskPath$TaskName" }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

# --- Energia ---------------------------------------------------------------
function Get-WOActivePowerScheme {
    $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/getactivescheme')
    if ($r.Text -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') { return $Matches[1].ToLower() }
    return $null
}

function Get-WOPowerSchemes {
    <# Lista planos (GUID e nome) a partir de 'powercfg /list' (independente de idioma: usa regex de GUID). #>
    $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/list')
    $list = @()
    foreach ($line in $r.Output) {
        if ($line -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s+\((.+?)\)(\s*\*)?') {
            $list += [pscustomobject]@{ Guid = $Matches[1].ToLower(); Name = $Matches[2]; Active = [bool]$Matches[3] }
        }
    }
    return $list
}

function Get-WOPowerSettingValue {
    <# Retorna @{AC;DC} de uma configuração de energia (lê os dois últimos valores hexadecimais de /query). #>
    param([Parameter(Mandatory)] [string] $SchemeGuid, [Parameter(Mandatory)] [string] $SubGuid, [Parameter(Mandatory)] [string] $SettingGuid)
    # /qh inclui configurações ocultas (ex.: core parking, modo de boost); somente leitura.
    $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/qh', $SchemeGuid, $SubGuid, $SettingGuid)
    if ($r.ExitCode -ne 0) { return $null }
    $hex = [regex]::Matches($r.Text, ':\s*(0x[0-9a-fA-F]+)\s*$', 'Multiline') | ForEach-Object { $_.Groups[1].Value }
    $hex = @($hex)
    if ($hex.Count -lt 2) { return $null }
    return [pscustomobject]@{ AC = [Convert]::ToInt64($hex[$hex.Count - 2], 16); DC = [Convert]::ToInt64($hex[$hex.Count - 1], 16) }
}

function Set-WOPowerSettingAC {
    <# Altera apenas o valor em tomada (AC) de uma configuração de energia do plano informado. #>
    param([Parameter(Mandatory)] [string] $SchemeGuid, [Parameter(Mandatory)] [string] $SubGuid, [Parameter(Mandatory)] [string] $SettingGuid, [Parameter(Mandatory)] [int64] $Value, [string] $Label = '')
    $cur = Get-WOPowerSettingValue -SchemeGuid $SchemeGuid -SubGuid $SubGuid -SettingGuid $SettingGuid
    if ($null -eq $cur) {
        if ($global:WO.DryRun -and $SchemeGuid -like 'dryrun*') { Write-WOSimulation "Energia ($Label) AC = $Value no plano a ser criado"; return 'Simulated' }
        throw "Configuração de energia não disponível neste sistema: $Label ($SettingGuid)"
    }
    if ($cur.AC -eq $Value) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation "Energia ($Label) AC: $($cur.AC) -> $Value"; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'PowerSetting' -Data @{ Scheme = $SchemeGuid; Sub = $SubGuid; Setting = $SettingGuid; OldAC = $cur.AC; NewAC = $Value; Label = $Label }
    $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/setacvalueindex', $SchemeGuid, $SubGuid, $SettingGuid, "$Value")
    if ($r.ExitCode -ne 0) { throw "powercfg falhou: $($r.Text)" }
    if ((Get-WOActivePowerScheme) -eq $SchemeGuid.ToLower()) { [void](Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/setactive', $SchemeGuid)) }
    $after = Get-WOPowerSettingValue -SchemeGuid $SchemeGuid -SubGuid $SubGuid -SettingGuid $SettingGuid
    if ($after.AC -ne $Value) { throw "Validação falhou para a configuração de energia $Label" }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

function New-WOPowerScheme {
    <# Duplica um plano base com novo nome. Retorna o GUID do plano criado. #>
    param([Parameter(Mandatory)] [string] $BaseGuid, [Parameter(Mandatory)] [string] $Name)
    $existing = Get-WOPowerSchemes | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
    if ($existing) { return $existing.Guid }
    if ($global:WO.DryRun) { Write-WOSimulation "Criar plano de energia '$Name' a partir de $BaseGuid"; return 'dryrun-new-scheme' }
    Assert-WOSessionActive
    $newGuid = [guid]::NewGuid().ToString()
    $entry = Add-WOJournalEntry -Type 'PowerSchemeCreated' -Data @{ Guid = $newGuid; Name = $Name; Base = $BaseGuid }
    $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/duplicatescheme', $BaseGuid, $newGuid)
    if ($r.ExitCode -ne 0) { throw "Falha ao duplicar o plano de energia: $($r.Text)" }
    [void](Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/changename', $newGuid, $Name, 'Plano criado pelo Windows Gaming Optimizer (reversivel).'))
    if (-not (Get-WOPowerSchemes | Where-Object { $_.Guid -eq $newGuid })) { throw 'Validação falhou: plano criado não encontrado.' }
    Complete-WOJournalEntry -Entry $entry
    return $newGuid
}

function Set-WOActivePowerScheme {
    param([Parameter(Mandatory)] [string] $Guid)
    $current = Get-WOActivePowerScheme
    if ($current -eq $Guid.ToLower()) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation "Ativar plano de energia $Guid (atual: $current)"; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'PowerSchemeActive' -Data @{ OldGuid = $current; NewGuid = $Guid }
    $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/setactive', $Guid)
    if ($r.ExitCode -ne 0) { throw "Falha ao ativar o plano: $($r.Text)" }
    if ((Get-WOActivePowerScheme) -ne $Guid.ToLower()) { throw 'Validação falhou: plano não ficou ativo.' }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

# --- Rede ------------------------------------------------------------------
function Set-WODnsServers {
    param([Parameter(Mandatory)] [int] $InterfaceIndex, [Parameter(Mandatory)] [string[]] $Servers)
    $v4 = @((Get-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop).ServerAddresses)
    $v6 = @((Get-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv6 -ErrorAction SilentlyContinue).ServerAddresses)
    $wanted4 = @($Servers | Where-Object { $_ -notmatch ':' })
    if ((Test-WOValueEqual $v4 $wanted4)) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation "DNS da interface $InterfaceIndex : $($v4 -join ', ') -> $($Servers -join ', ')"; return 'Simulated' }
    Assert-WOSessionActive
    $adapter = Get-NetAdapter -InterfaceIndex $InterfaceIndex -ErrorAction Stop
    $static = Get-WORegistryValue -Path "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($adapter.InterfaceGuid)" -Name 'NameServer'
    $static6 = Get-WORegistryValue -Path "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters\Interfaces\$($adapter.InterfaceGuid)" -Name 'NameServer'
    $entry = Add-WOJournalEntry -Type 'DnsServers' -Data @{
        InterfaceIndex = $InterfaceIndex; InterfaceAlias = $adapter.Name; OldV4 = $v4; OldV6 = $v6
        V4WasStatic = -not [string]::IsNullOrWhiteSpace($static); V6WasStatic = -not [string]::IsNullOrWhiteSpace($static6); NewServers = $Servers
    }
    Set-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -ServerAddresses $Servers -ErrorAction Stop
    $after = @((Get-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4).ServerAddresses)
    if (-not (Test-WOValueEqual $after $wanted4)) { throw 'Validação falhou: servidores DNS não foram aplicados.' }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

function Set-WONetAdapterAdvanced {
    param([Parameter(Mandatory)] [string] $AdapterName, [Parameter(Mandatory)] [string] $RegistryKeyword, [Parameter(Mandatory)] [string] $RegistryValue)
    $prop = Get-NetAdapterAdvancedProperty -Name $AdapterName -RegistryKeyword $RegistryKeyword -ErrorAction SilentlyContinue
    if (-not $prop) { return 'NotSupported' }
    $cur = "$(@($prop.RegistryValue)[0])"
    if ($cur -eq $RegistryValue) { return 'Unchanged' }
    if ($prop.ValidRegistryValues -and (@($prop.ValidRegistryValues) -notcontains $RegistryValue)) { throw "Valor $RegistryValue não é válido para $RegistryKeyword neste adaptador." }
    if ($global:WO.DryRun) { Write-WOSimulation "Adaptador '$AdapterName' $RegistryKeyword ($($prop.DisplayName)): $cur -> $RegistryValue"; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'NetAdapterAdvanced' -Data @{ Adapter = $AdapterName; Keyword = $RegistryKeyword; OldValue = $cur; NewValue = $RegistryValue; DisplayName = $prop.DisplayName }
    Set-NetAdapterAdvancedProperty -Name $AdapterName -RegistryKeyword $RegistryKeyword -RegistryValue $RegistryValue -NoRestart:$false -ErrorAction Stop
    $after = "$(@((Get-NetAdapterAdvancedProperty -Name $AdapterName -RegistryKeyword $RegistryKeyword).RegistryValue)[0])"
    if ($after -ne $RegistryValue) { throw "Validação falhou: $RegistryKeyword = $after" }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

function Set-WONetAdapterPowerSaving {
    <# Controla "Permitir que o computador desligue este dispositivo para economizar energia". #>
    param([Parameter(Mandatory)] [string] $AdapterName, [Parameter(Mandatory)] [ValidateSet('Enabled', 'Disabled')] [string] $AllowTurnOff)
    $pm = Get-NetAdapterPowerManagement -Name $AdapterName -ErrorAction SilentlyContinue
    if (-not $pm) { return 'NotSupported' }
    $cur = "$($pm.AllowComputerToTurnOffDevice)"
    if ($cur -eq $AllowTurnOff) { return 'Unchanged' }
    if ($cur -eq 'Unsupported') { return 'NotSupported' }
    if ($global:WO.DryRun) { Write-WOSimulation "Adaptador '$AdapterName' AllowComputerToTurnOffDevice: $cur -> $AllowTurnOff"; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'NetAdapterPower' -Data @{ Adapter = $AdapterName; OldValue = $cur; NewValue = $AllowTurnOff }
    Set-NetAdapterPowerManagement -Name $AdapterName -AllowComputerToTurnOffDevice $AllowTurnOff -ErrorAction Stop
    $after = "$((Get-NetAdapterPowerManagement -Name $AdapterName).AllowComputerToTurnOffDevice)"
    if ($after -ne $AllowTurnOff) { throw "Validação falhou: AllowComputerToTurnOffDevice = $after" }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

function Set-WOTcpAutoTuning {
    param([Parameter(Mandatory)] [ValidateSet('Normal')] [string] $Level)
    $cur = "$((Get-NetTCPSetting -SettingName Internet -ErrorAction SilentlyContinue).AutoTuningLevelLocal)"
    if ($cur -eq $Level) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation "TCP AutoTuningLevel: $cur -> $Level"; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'TcpAutoTuning' -Data @{ OldValue = $cur; NewValue = $Level }
    $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\netsh.exe" -Arguments @('int', 'tcp', 'set', 'global', "autotuninglevel=$($Level.ToLower())")
    if ($r.ExitCode -ne 0) { throw "netsh falhou: $($r.Text)" }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

function Set-WOGlobalRss {
    param([Parameter(Mandatory)] [ValidateSet('Enabled', 'Disabled')] [string] $State)
    $cur = "$((Get-NetOffloadGlobalSetting -ErrorAction Stop).ReceiveSideScaling)"
    if ($cur -eq $State) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation "RSS global: $cur -> $State"; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'GlobalRss' -Data @{ OldValue = $cur; NewValue = $State }
    Set-NetOffloadGlobalSetting -ReceiveSideScaling $State -ErrorAction Stop
    if ("$((Get-NetOffloadGlobalSetting).ReceiveSideScaling)" -ne $State) { throw 'Validação falhou: RSS global.' }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

# --- Memória / armazenamento ----------------------------------------------
function Set-WOMemoryCompression {
    param([Parameter(Mandatory)] [bool] $Enabled)
    $cur = [bool](Get-MMAgent -ErrorAction Stop).MemoryCompression
    if ($cur -eq $Enabled) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation "Compressão de memória: $cur -> $Enabled"; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'MemoryCompression' -Data @{ OldValue = $cur; NewValue = $Enabled }
    if ($Enabled) { Enable-MMAgent -MemoryCompression -ErrorAction Stop } else { Disable-MMAgent -MemoryCompression -ErrorAction Stop }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

function Set-WOPagefileSystemManaged {
    <# Restaura o arquivo de paginação gerenciado pelo sistema (padrão recomendado pela Microsoft). #>
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
    if ($cs.AutomaticManagedPagefile) { return 'Unchanged' }
    $settings = @(Get-CimInstance -ClassName Win32_PageFileSetting -ErrorAction SilentlyContinue | ForEach-Object {
            @{ Name = $_.Name; InitialSize = $_.InitialSize; MaximumSize = $_.MaximumSize } })
    if ($global:WO.DryRun) { Write-WOSimulation "Arquivo de paginação: definir como gerenciado pelo sistema (atual: $(if ($settings) { ($settings | ForEach-Object { "$($_.Name) $($_.InitialSize)-$($_.MaximumSize) MB" }) -join '; ' } else { 'desativado' }))"; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'Pagefile' -Data @{ OldAutomatic = $false; OldSettings = $settings }
    Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $true } -ErrorAction Stop
    if (-not (Get-CimInstance -ClassName Win32_ComputerSystem).AutomaticManagedPagefile) { throw 'Validação falhou: paginação não ficou gerenciada pelo sistema.' }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

function Get-WOTrimState {
    <# Retorna $true se TRIM está habilitado para NTFS (DisableDeleteNotify = 0). #>
    $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\fsutil.exe" -Arguments @('behavior', 'query', 'DisableDeleteNotify')
    if ($r.Text -match 'NTFS\s+DisableDeleteNotify\s*=\s*(\d)') { return ($Matches[1] -eq '0') }
    if ($r.Text -match 'DisableDeleteNotify\s*=\s*(\d)') { return ($Matches[1] -eq '0') }
    return $null
}

function Set-WOTrimEnabled {
    $cur = Get-WOTrimState
    if ($cur -eq $true) { return 'Unchanged' }
    if ($global:WO.DryRun) { Write-WOSimulation 'Habilitar TRIM (fsutil behavior set DisableDeleteNotify NTFS 0)'; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'Trim' -Data @{ OldEnabled = $cur }
    $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\fsutil.exe" -Arguments @('behavior', 'set', 'DisableDeleteNotify', 'NTFS', '0')
    if ($r.ExitCode -ne 0) { throw "fsutil falhou: $($r.Text)" }
    if ((Get-WOTrimState) -ne $true) { throw 'Validação falhou: TRIM continua desabilitado.' }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}
