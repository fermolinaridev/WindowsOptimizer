#requires -Version 5.1
<#
.SYNOPSIS
    Análise de armazenamento, TRIM, otimização agendada e limpeza segura de arquivos temporários.

.DESCRIPTION
    - Detecta NVMe, SSD SATA e HDD; saúde e contadores de confiabilidade (quando disponíveis).
    - TRIM e a tarefa "Otimizar unidades" são garantidos (o Windows faz ReTrim em SSD e
      desfragmentação apenas em HDD). Nunca desfragmenta SSD.
    - Limpeza: SOMENTE arquivos temporários antigos de locais descartáveis. Nunca toca em pastas
      pessoais, Lixeira, Downloads, nem em caches de shaders (que causariam stutter ao reconstruir).
#>

function Get-WOCleanupTargets {
    $days = [int](Get-WOSetting -Name 'TempFileAgeDays' -Default 2)
    return @(
        [pscustomobject]@{ Name = 'Temporários do usuário'; Path = $env:TEMP; AgeDays = $days },
        [pscustomobject]@{ Name = 'Temporários do Windows'; Path = (Join-Path $env:SystemRoot 'Temp'); AgeDays = $days },
        [pscustomobject]@{ Name = 'Relatórios de erro arquivados (WER)'; Path = (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportArchive'); AgeDays = 0 },
        [pscustomobject]@{ Name = 'Relatórios de erro na fila (WER)'; Path = (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportQueue'); AgeDays = 0 },
        [pscustomobject]@{ Name = 'Cache de miniaturas do Explorer (recriado automaticamente)'; Path = (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Explorer'); AgeDays = 0; Filter = 'thumbcache_*.db' }
    )
}

function Test-WOCleanupPathSafe {
    <# Barreira final: recusa qualquer caminho fora das áreas temporárias conhecidas ou dentro de caches de shaders. #>
    param([Parameter(Mandatory)] [string] $Path)
    $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    $blocked = @('D3DSCache', 'DXCache', 'GLCache', 'DxcCache', 'VkCache', 'ShaderCache', 'NVIDIA', '\AMD\')
    foreach ($b in $blocked) { if ($full -like "*$b*") { return $false } }
    $allowedRoots = @(
        [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\'),
        [IO.Path]::GetFullPath((Join-Path $env:SystemRoot 'Temp')).TrimEnd('\'),
        [IO.Path]::GetFullPath((Join-Path $env:ProgramData 'Microsoft\Windows\WER')).TrimEnd('\'),
        [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Explorer')).TrimEnd('\')
    )
    foreach ($root in $allowedRoots) { if ($full -eq $root -or $full.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase)) { return $true } }
    return $false
}

function Get-WOCleanupEstimate {
    $result = @()
    foreach ($t in Get-WOCleanupTargets) {
        if (-not $t.Path -or -not (Test-Path -LiteralPath $t.Path)) { continue }
        if (-not (Test-WOCleanupPathSafe -Path $t.Path)) { continue }
        $limit = (Get-Date).AddDays(-$t.AgeDays)
        $gciParams = @{ LiteralPath = $t.Path; File = $true; Force = $true; ErrorAction = 'SilentlyContinue' }
        if ($t.PSObject.Properties['Filter'] -and $t.Filter) { $gciParams.Filter = $t.Filter } else { $gciParams.Recurse = $true }
        $files = @(Get-ChildItem @gciParams | Where-Object { $_.LastWriteTime -lt $limit })
        $bytes = ($files | Measure-Object -Property Length -Sum).Sum
        $result += [pscustomobject]@{ Target = $t; Files = $files; Count = $files.Count; Bytes = [double]$bytes }
    }
    return $result
}

function Invoke-WOTempCleanup {
    $estimate = @(Get-WOCleanupEstimate)
    $total = ($estimate | Measure-Object -Property Bytes -Sum).Sum
    if ($global:WO.DryRun) {
        foreach ($e in $estimate) { Write-WOSimulation ("Limparia {0}: {1} arquivo(s), {2}" -f $e.Target.Name, $e.Count, (Format-WOBytes $e.Bytes)) }
        return
    }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'FileCleanup' -Data @{ Summary = ("{0} em {1} local(is)" -f (Format-WOBytes $total), $estimate.Count); Targets = @($estimate | ForEach-Object { "$($_.Target.Path) ($($_.Count) arquivos)" }) }
    $freed = 0.0; $skipped = 0
    foreach ($e in $estimate) {
        foreach ($f in $e.Files) {
            if (-not (Test-WOCleanupPathSafe -Path $f.FullName)) { $skipped++; continue }
            try { $len = $f.Length; Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $freed += $len } catch { $skipped++ }
        }
        # Remove pastas vazias deixadas para trás (apenas dentro das áreas temporárias)
        if (-not ($e.Target.PSObject.Properties['Filter'] -and $e.Target.Filter)) {
            Get-ChildItem -LiteralPath $e.Target.Path -Directory -Recurse -Force -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Length } -Descending | ForEach-Object {
                if ((Test-WOCleanupPathSafe -Path $_.FullName) -and -not (Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
            }
        }
    }
    # Cache de Otimização de Entrega (cmdlet oficial)
    if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) {
        try { Delete-DeliveryOptimizationCache -Force -ErrorAction Stop | Out-Null; Write-WOLog -Level INFO -Message 'Cache de Otimização de Entrega limpo.' } catch { }
    }
    $entry.Data['FreedBytes'] = $freed; $entry.Data['SkippedFiles'] = $skipped
    Complete-WOJournalEntry -Entry $entry
    Write-WOStatus -Status INFO -Message ("Liberado: {0}. Arquivos em uso ignorados: {1}." -f (Format-WOBytes $freed), $skipped)
}

# ---------------------------------------------------------------------------
# Catálogo
# ---------------------------------------------------------------------------
Register-WOOptimization -Id 'storage.trim' -Module 'Storage' `
    -Title 'TRIM habilitado para SSDs' `
    -Description 'Garante DisableDeleteNotify = 0 (NTFS). Só altera se estiver desabilitado.' `
    -Justification 'Sem TRIM o SSD não sabe quais blocos estão livres, degradando a velocidade de escrita e a vida útil ao longo do tempo.' `
    -Evidence 'Comprovada' -Reference 'https://learn.microsoft.com/windows-server/administration/windows-commands/fsutil-behavior' `
    -Requirement { param($hw) if (-not $hw.HasSSD) { 'Nenhum SSD detectado.' } } `
    -IsApplied { param($hw) (Get-WOTrimState) -eq $true } `
    -Apply { param($hw) Set-WOTrimEnabled | Out-Null }

Register-WOOptimization -Id 'storage.scheduled-optimize' -Module 'Storage' `
    -Title 'Otimização agendada de unidades ativa' `
    -Description 'Garante que a tarefa \Microsoft\Windows\Defrag\ScheduledDefrag esteja habilitada.' `
    -Justification 'A tarefa do Windows executa ReTrim em SSDs e desfragmentação somente em HDDs, de acordo com o tipo de mídia. Desativá-la (dica comum) prejudica ambos.' `
    -Evidence 'Comprovada' -Reference 'https://learn.microsoft.com/powershell/module/storage/optimize-volume' `
    -IsApplied {
        param($hw)
        $t = Get-ScheduledTask -TaskPath '\Microsoft\Windows\Defrag\' -TaskName 'ScheduledDefrag' -ErrorAction SilentlyContinue
        return ($null -eq $t -or $t.State -ne 'Disabled')
    } `
    -Apply { param($hw) Set-WOScheduledTaskEnabled -TaskPath '\Microsoft\Windows\Defrag\' -TaskName 'ScheduledDefrag' -Enabled $true | Out-Null }

Register-WOOptimization -Id 'storage.cleanup-temp' -Module 'Storage' `
    -Title 'Limpeza segura de arquivos temporários' `
    -Description 'Remove temporários com mais de N dias (%TEMP%, Windows\Temp), relatórios de erro arquivados, cache de miniaturas e o cache de Otimização de Entrega. Arquivos em uso são ignorados.' `
    -Justification 'Recupera espaço sem tocar em arquivos pessoais nem em caches de shaders. Espaço livre insuficiente no disco do sistema prejudica atualizações e o desempenho de SSDs.' `
    -Evidence 'Comprovada' -Reversible 'Nao' `
    -IsApplied { param($hw) (((Get-WOCleanupEstimate) | Measure-Object -Property Bytes -Sum).Sum) -lt 20MB } `
    -Apply { param($hw) Invoke-WOTempCleanup }

# ---------------------------------------------------------------------------
# Análise e manutenção sob demanda
# ---------------------------------------------------------------------------
function Show-WOStorageAnalysis {
    $hw = Get-WOHardwareInfo
    Write-WOHeader 'Análise de armazenamento'
    foreach ($d in $hw.Disks) {
        Write-WOSection ("Disco {0}: {1}{2}" -f $d.Number, $d.FriendlyName, $(if ($d.IsSystem) { ' (sistema)' } else { '' }))
        Write-WOKeyValue 'Tipo' ("{0} ({1})" -f $d.Kind, $d.BusType)
        Write-WOKeyValue 'Capacidade' "$($d.SizeGB) GB"
        Write-WOKeyValue 'Saúde / estado' ("{0} / {1}" -f $d.Health, $d.Operational) -Color $(if ($d.Health -ne 'Healthy' -and $d.Health) { 'Yellow' } else { 'Green' })
        try {
            $rc = Get-PhysicalDisk | Where-Object { [int]$_.DeviceId -eq $d.Number } | Get-StorageReliabilityCounter -ErrorAction Stop
            if ($rc) {
                if ($rc.Temperature) { Write-WOKeyValue 'Temperatura' "$($rc.Temperature) °C" -Color $(if ($rc.Temperature -ge 70) { 'Yellow' } else { 'Gray' }) }
                if ($null -ne $rc.Wear) { Write-WOKeyValue 'Desgaste (Wear)' "$($rc.Wear)%" -Color $(if ($rc.Wear -ge 80) { 'Yellow' } else { 'Gray' }) }
                if ($rc.ReadErrorsUncorrected) { Write-WOKeyValue 'Erros de leitura não corrigidos' $rc.ReadErrorsUncorrected -Color Yellow }
                if ($rc.PowerOnHours) { Write-WOKeyValue 'Horas ligado' $rc.PowerOnHours }
            }
        } catch { Write-Host '  (Contadores de confiabilidade indisponíveis: requer administrador ou não suportado pelo disco)' -ForegroundColor DarkGray }
        if ($d.Health -and $d.Health -ne 'Healthy') { Add-WOManualNote -Area 'Armazenamento' -Text "Disco '$($d.FriendlyName)' reporta saúde '$($d.Health)': faça backup dos seus dados e verifique com a ferramenta do fabricante." }
    }

    Write-WOSection 'Volumes'
    foreach ($v in Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' -and $_.Size -gt 0 } | Sort-Object DriveLetter) {
        $pct = [math]::Round($v.SizeRemaining / $v.Size * 100, 1)
        $color = if ($pct -lt 10) { 'Red' } elseif ($pct -lt 15) { 'Yellow' } else { 'Green' }
        Write-WOKeyValue ("{0}: {1}" -f $v.DriveLetter, $v.FileSystemLabel) ("{0} livres de {1} ({2}%) - {3}" -f (Format-WOBytes $v.SizeRemaining), (Format-WOBytes $v.Size), $pct, $v.FileSystem) -Color $color
        if ($pct -lt 15) { Add-WOManualNote -Area 'Armazenamento' -Text "Unidade $($v.DriveLetter): com $pct% livre. Mantenha ao menos 15% livre (SSDs perdem desempenho de escrita e o Windows Update precisa de espaço)." }
    }

    Write-WOSection 'TRIM e otimização'
    $trim = Get-WOTrimState
    Write-WOKeyValue 'TRIM (NTFS)' $(if ($null -eq $trim) { 'indeterminado' } elseif ($trim) { 'habilitado' } else { 'DESABILITADO' }) -Color $(if ($trim -eq $false) { 'Red' } else { 'Green' })
    $task = Get-ScheduledTask -TaskPath '\Microsoft\Windows\Defrag\' -TaskName 'ScheduledDefrag' -ErrorAction SilentlyContinue
    if ($task) {
        $info = Get-ScheduledTaskInfo -InputObject $task -ErrorAction SilentlyContinue
        Write-WOKeyValue 'Otimização agendada' ("{0} (última execução: {1})" -f $task.State, $(if ($info) { $info.LastRunTime } else { '?' })) -Color $(if ($task.State -eq 'Disabled') { 'Yellow' } else { 'Green' })
    }
    $hiber = Join-Path $env:SystemDrive 'hiberfil.sys'
    try { $h = Get-Item -LiteralPath $hiber -Force -ErrorAction Stop; Write-WOKeyValue 'hiberfil.sys' (Format-WOBytes $h.Length) } catch { }

    Write-WOSection 'Arquivos temporários elegíveis para limpeza'
    $est = @(Get-WOCleanupEstimate)
    foreach ($e in $est) { Write-WOKeyValue $e.Target.Name ("{0} arquivo(s), {1}" -f $e.Count, (Format-WOBytes $e.Bytes)) }
    Write-WOKeyValue 'Total estimado' (Format-WOBytes (($est | Measure-Object -Property Bytes -Sum).Sum)) -Color Cyan
    Write-Host '  Caches de shaders NÃO são incluídos (veja [07] GPU para os tamanhos).' -ForegroundColor DarkGray
    Show-WOManualNotes
}

function Invoke-WOVolumeMaintenance {
    <# ReTrim em SSDs / análise (e desfragmentação opcional) em HDDs, com confirmação. #>
    $hw = Get-WOHardwareInfo
    if (-not (Assert-WOAdmin -Operation 'Manutenção de volumes')) { return }
    $map = @{}
    foreach ($p in Get-Partition -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter }) { $map["$($p.DriveLetter)"] = $p.DiskNumber }
    foreach ($letter in ($map.Keys | Sort-Object)) {
        $disk = $hw.Disks | Where-Object { $_.Number -eq $map[$letter] } | Select-Object -First 1
        if (-not $disk) { continue }
        if ($disk.MediaType -eq 'SSD') {
            if ($global:WO.DryRun) { Write-WOSimulation "Optimize-Volume -DriveLetter $letter -ReTrim"; continue }
            if (Confirm-WOAction -Message "Executar ReTrim em ${letter}: ($($disk.Kind))?") {
                try { Optimize-Volume -DriveLetter $letter -ReTrim -ErrorAction Stop; Write-WOStatus -Status SUCCESS -Message "ReTrim concluído em ${letter}:" }
                catch { Write-WOStatus -Status ERROR -Message "ReTrim em ${letter}: $($_.Exception.Message)" }
            }
        } elseif ($disk.MediaType -eq 'HDD') {
            try {
                Write-Host "  Analisando fragmentação de ${letter}: (HDD)..." -ForegroundColor DarkGray
                Optimize-Volume -DriveLetter $letter -Analyze -Verbose 4>&1 | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray }
                if ($global:WO.DryRun) { Write-WOSimulation "Optimize-Volume -DriveLetter $letter -Defrag"; continue }
                if (Confirm-WOAction -Message "Desfragmentar ${letter}: (HDD; pode levar bastante tempo)?") {
                    Optimize-Volume -DriveLetter $letter -Defrag -ErrorAction Stop
                    Write-WOStatus -Status SUCCESS -Message "Desfragmentação concluída em ${letter}:"
                }
            } catch { Write-WOStatus -Status ERROR -Message "Otimização de ${letter}: $($_.Exception.Message)" }
        } else {
            Write-WOStatus -Status SKIPPED -Message "${letter}: tipo de mídia desconhecido; nenhuma ação manual executada (a tarefa agendada do Windows decide)."
        }
    }
}
