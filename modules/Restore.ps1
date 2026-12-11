#requires -Version 5.1
<#
.SYNOPSIS
    Rollback das alterações registradas no journal de cada sessão de backup.

.DESCRIPTION
    As entradas são revertidas em ordem inversa. Cada entrada revertida é marcada
    (Restored = true) e o journal é salvo imediatamente, tornando o rollback idempotente:
    executá-lo novamente não repete reversões já concluídas.
#>

function Restore-WOJournalEntry {
    <# Reverte UMA entrada. Retorna 'Restored', 'Manual' (requer ação do usuário) ou lança exceção. #>
    param([Parameter(Mandatory)] $Entry)
    $d = $Entry.Data
    switch ($Entry.Type) {
        'Registry' {
            if ($d.Existed) {
                if (-not (Test-Path -LiteralPath $d.Path)) { New-Item -Path $d.Path -Force | Out-Null }
                $val = ConvertTo-WORegistryTypedValue -Value $d.OldValue -Kind $d.OldKind
                New-ItemProperty -LiteralPath $d.Path -Name $d.Name -Value $val -PropertyType $d.OldKind -Force -ErrorAction Stop | Out-Null
            } else {
                if (Test-Path -LiteralPath $d.Path) {
                    Remove-ItemProperty -LiteralPath $d.Path -Name $d.Name -ErrorAction SilentlyContinue
                    if (-not $d.KeyExisted) {
                        $key = Get-Item -LiteralPath $d.Path -ErrorAction SilentlyContinue
                        if ($key -and $key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0) { Remove-Item -LiteralPath $d.Path -ErrorAction SilentlyContinue }
                    }
                }
            }
            return 'Restored'
        }
        'Service' {
            if ($d.OldStartType -in 'Boot', 'System') { return 'Restored' }
            $scType = @{ Automatic = 'auto'; AutomaticDelayed = 'delayed-auto'; Manual = 'demand'; Disabled = 'disabled' }[$d.OldStartType]
            if (-not $scType) { throw "Tipo de inicialização original desconhecido: $($d.OldStartType)" }
            $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\sc.exe" -Arguments @('config', $d.Name, 'start=', $scType)
            if ($r.ExitCode -ne 0) { throw "sc.exe: $($r.Text)" }
            return 'Restored'
        }
        'ScheduledTask' {
            if ($d.OldEnabled) { Enable-ScheduledTask -TaskPath $d.TaskPath -TaskName $d.TaskName -ErrorAction Stop | Out-Null }
            else { Disable-ScheduledTask -TaskPath $d.TaskPath -TaskName $d.TaskName -ErrorAction Stop | Out-Null }
            return 'Restored'
        }
        'PowerSetting' {
            if (-not (Get-WOPowerSchemes | Where-Object { $_.Guid -eq "$($d.Scheme)".ToLower() })) { return 'Restored' }  # plano já removido
            $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/setacvalueindex', $d.Scheme, $d.Sub, $d.Setting, "$($d.OldAC)")
            if ($r.ExitCode -ne 0) { throw "powercfg: $($r.Text)" }
            if ((Get-WOActivePowerScheme) -eq "$($d.Scheme)".ToLower()) { [void](Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/setactive', $d.Scheme)) }
            return 'Restored'
        }
        'PowerSchemeActive' {
            if ($d.OldGuid) {
                $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/setactive', $d.OldGuid)
                if ($r.ExitCode -ne 0) { throw "powercfg: $($r.Text)" }
            }
            return 'Restored'
        }
        'PowerSchemeCreated' {
            if ((Get-WOActivePowerScheme) -eq "$($d.Guid)".ToLower()) {
                [void](Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/setactive', '381b4222-f694-41f0-9685-ff5bb260df2e'))
            }
            if (Get-WOPowerSchemes | Where-Object { $_.Guid -eq "$($d.Guid)".ToLower() }) {
                $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\powercfg.exe" -Arguments @('/delete', $d.Guid)
                if ($r.ExitCode -ne 0) { throw "powercfg: $($r.Text)" }
            }
            return 'Restored'
        }
        'DnsServers' {
            $idx = [int]$d.InterfaceIndex
            if (-not (Get-NetAdapter -InterfaceIndex $idx -ErrorAction SilentlyContinue)) {
                $a = Get-NetAdapter -Name $d.InterfaceAlias -ErrorAction Stop; $idx = $a.ifIndex
            }
            Set-DnsClientServerAddress -InterfaceIndex $idx -ResetServerAddresses -ErrorAction Stop
            $static = @()
            if ($d.V4WasStatic) { $static += @($d.OldV4) }
            if ($d.V6WasStatic) { $static += @($d.OldV6) }
            $static = @($static | Where-Object { $_ })
            if ($static.Count -gt 0) { Set-DnsClientServerAddress -InterfaceIndex $idx -ServerAddresses $static -ErrorAction Stop }
            return 'Restored'
        }
        'NetAdapterAdvanced' {
            Set-NetAdapterAdvancedProperty -Name $d.Adapter -RegistryKeyword $d.Keyword -RegistryValue $d.OldValue -ErrorAction Stop
            return 'Restored'
        }
        'NetAdapterPower' {
            Set-NetAdapterPowerManagement -Name $d.Adapter -AllowComputerToTurnOffDevice $d.OldValue -ErrorAction Stop
            return 'Restored'
        }
        'TcpAutoTuning' {
            $lvl = "$($d.OldValue)".ToLower()
            if ($lvl -notin 'disabled', 'highlyrestricted', 'restricted', 'normal', 'experimental') { throw "Nível original desconhecido: $lvl" }
            $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\netsh.exe" -Arguments @('int', 'tcp', 'set', 'global', "autotuninglevel=$lvl")
            if ($r.ExitCode -ne 0) { throw "netsh: $($r.Text)" }
            return 'Restored'
        }
        'GlobalRss' {
            Set-NetOffloadGlobalSetting -ReceiveSideScaling $d.OldValue -ErrorAction Stop
            return 'Restored'
        }
        'MemoryCompression' {
            if ($d.OldValue) { Enable-MMAgent -MemoryCompression -ErrorAction Stop } else { Disable-MMAgent -MemoryCompression -ErrorAction Stop }
            return 'Restored'
        }
        'Pagefile' {
            $cs = Get-CimInstance -ClassName Win32_ComputerSystem
            Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $false } -ErrorAction Stop
            Get-CimInstance -ClassName Win32_PageFileSetting -ErrorAction SilentlyContinue | Remove-CimInstance -ErrorAction SilentlyContinue
            foreach ($pf in @($d.OldSettings)) {
                if (-not $pf) { continue }
                New-CimInstance -ClassName Win32_PageFileSetting -Property @{ Name = $pf.Name; InitialSize = [uint32]$pf.InitialSize; MaximumSize = [uint32]$pf.MaximumSize } -ErrorAction Stop | Out-Null
            }
            $global:WO.RebootRequired = $true
            return 'Restored'
        }
        'Trim' {
            if ($d.OldEnabled -eq $false) {
                $r = Invoke-WONative -FilePath "$env:SystemRoot\System32\fsutil.exe" -Arguments @('behavior', 'set', 'DisableDeleteNotify', 'NTFS', '1')
                if ($r.ExitCode -ne 0) { throw "fsutil: $($r.Text)" }
            }
            return 'Restored'
        }
        'AppxRemoved' {
            $manifest = $null
            foreach ($candidate in @($d.InstallLocation)) {
                if ($candidate -and (Test-Path -LiteralPath (Join-Path $candidate 'AppxManifest.xml'))) { $manifest = Join-Path $candidate 'AppxManifest.xml' }
            }
            if (-not $manifest) {
                $other = Get-AppxPackage -AllUsers -Name $d.Name -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($other -and (Test-Path -LiteralPath (Join-Path $other.InstallLocation 'AppxManifest.xml'))) { $manifest = Join-Path $other.InstallLocation 'AppxManifest.xml' }
            }
            if ($manifest) {
                Add-AppxPackage -Register $manifest -DisableDevelopmentMode -ErrorAction Stop
                return 'Restored'
            }
            Add-WOManualNote -Area 'Restauração' -Text "Reinstale '$($d.Name)' pela Microsoft Store: ms-windows-store://pdp/?PFN=$($d.PackageFamilyName)"
            return 'Manual'
        }
        'AppxDeprovisioned' {
            Add-WOManualNote -Area 'Restauração' -Text "O pacote provisionado '$($d.Name)' foi removido da imagem. Novos usuários não o receberão automaticamente; reinstale pela Microsoft Store se necessário."
            return 'Manual'
        }
        'OneDriveUninstalled' {
            $setup = @("$env:SystemRoot\System32\OneDriveSetup.exe", "$env:SystemRoot\SysWOW64\OneDriveSetup.exe") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
            if ($setup) {
                Start-Process -FilePath $setup -Wait
                return 'Restored'
            }
            Add-WOManualNote -Area 'Restauração' -Text 'Reinstale o OneDrive com: winget install --id Microsoft.OneDrive  (ou baixe em onedrive.com/download).'
            return 'Manual'
        }
        'FileCleanup' {
            Add-WOManualNote -Area 'Restauração' -Text "Limpeza de arquivos temporários ($($d.Summary)) não é reversível (arquivos descartáveis)."
            return 'Manual'
        }
        default {
            # Ponto de extensão: módulos de hardware definem Restore-WOHwEntry_<Tipo>.
            $fn = "Restore-WOHwEntry_$($Entry.Type)"
            if (Get-Command -Name $fn -CommandType Function -ErrorAction SilentlyContinue) { return (& $fn -Entry $Entry) }
            throw "Tipo de entrada desconhecido: $($Entry.Type)"
        }
    }
}

function Restore-WOSession {
    param([Parameter(Mandatory)] [string] $SessionPath, [switch] $DryRun)
    $journalFile = Join-Path $SessionPath 'journal.json'
    $journal = Read-WOJsonFile -Path $journalFile
    if (-not $journal) { Write-WOStatus -Status ERROR -Message "Journal não encontrado em $SessionPath"; return }
    $entries = @($journal.Entries)
    $todo = @($entries | Where-Object { -not $_.Restored } | Sort-Object { [int]$_.Seq } -Descending)
    Write-WOSection "Restaurando sessão $(Split-Path $SessionPath -Leaf) ($($todo.Count) alteração(ões) a reverter)"
    if ($todo.Count -eq 0) { Write-WOStatus -Status SKIPPED -Message 'Nada a reverter: todas as alterações desta sessão já foram restauradas.'; return }

    $i = 0
    foreach ($e in $todo) {
        $i++
        $desc = Get-WOJournalEntryDescription -Entry $e
        Write-Progress -Activity 'Restaurando configurações' -Status "[$i/$($todo.Count)] $desc" -PercentComplete ([int](($i - 1) * 100 / $todo.Count))
        if ($DryRun) { Write-WOStatus -Status SIMULATED -Message "Reverteria: $desc"; continue }
        try {
            $r = Restore-WOJournalEntry -Entry $e
            if ($r -eq 'Manual') {
                Write-WOStatus -Status WARNING -Message "$desc : requer ação manual (veja o relatório)."
            } else {
                Write-WOStatus -Status SUCCESS -Message "Revertido: $desc"
            }
            $e['Restored'] = $true
            $e['RestoredAt'] = (Get-Date).ToString('o')
            $e['RestoreResult'] = $r
            Write-WOJsonFile -Path $journalFile -Object $journal
        } catch {
            Write-WOStatus -Status ERROR -Message "Falha ao reverter $desc : $($_.Exception.Message)"
        }
    }
    Write-Progress -Activity 'Restaurando configurações' -Completed
}

function Get-WOJournalEntryDescription {
    param([Parameter(Mandatory)] $Entry)
    $d = $Entry.Data
    switch ($Entry.Type) {
        'Registry' { "registro $($d.Path)\$($d.Name)" }
        'Service' { "serviço $($d.Name) -> $($d.OldStartType)" }
        'ScheduledTask' { "tarefa $($d.TaskPath)$($d.TaskName)" }
        'PowerSetting' { "energia: $($d.Label) -> $($d.OldAC)" }
        'PowerSchemeActive' { "plano de energia ativo -> $($d.OldGuid)" }
        'PowerSchemeCreated' { "remover plano '$($d.Name)'" }
        'DnsServers' { "DNS de '$($d.InterfaceAlias)'" }
        'NetAdapterAdvanced' { "adaptador '$($d.Adapter)' $($d.DisplayName) -> $($d.OldValue)" }
        'NetAdapterPower' { "economia de energia do adaptador '$($d.Adapter)'" }
        'TcpAutoTuning' { "TCP auto-tuning -> $($d.OldValue)" }
        'GlobalRss' { "RSS global -> $($d.OldValue)" }
        'MemoryCompression' { "compressão de memória -> $($d.OldValue)" }
        'Pagefile' { 'arquivo de paginação' }
        'Trim' { 'TRIM' }
        'AppxRemoved' { "aplicativo $($d.Name)" }
        'AppxDeprovisioned' { "pacote provisionado $($d.Name)" }
        'OneDriveUninstalled' { 'OneDrive' }
        'FileCleanup' { "limpeza de arquivos ($($d.Summary))" }
        default { if ($d -and $d.Label) { "$($d.Label)" } else { $Entry.Type } }
    }
}

function Show-WORestoreMenu {
    Write-WOHeader 'Restaurar configurações originais'
    $sessions = @(Get-WOBackupSessions)
    if ($sessions.Count -eq 0) {
        Write-WOStatus -Status SKIPPED -Message 'Nenhuma sessão de backup encontrada.' -NoRecord
        return
    }
    $i = 0
    foreach ($s in $sessions) {
        $i++
        $color = if ($s.Pending -gt 0) { 'White' } else { 'DarkGray' }
        Write-Host ('  [{0,2}] {1}  {2,-32} alterações: {3,3}  pendentes de reversão: {4,3}  ponto de restauração: {5}' -f $i, $s.Id, $s.Reason, $s.Changes, $s.Pending, $s.RestorePoint) -ForegroundColor $color
    }
    Write-Host ''
    Write-Host '  [ T] Reverter TODAS as sessões (da mais recente para a mais antiga)' -ForegroundColor Gray
    Write-Host '  [ P] Abrir a Restauração do Sistema do Windows (pontos de restauração)' -ForegroundColor Gray
    Write-Host '  [ 0] Voltar' -ForegroundColor Gray
    $choice = Read-WOInput -Prompt 'Escolha:'
    if ($choice -eq '0' -or $choice -eq '') { return }
    if ($choice -match '^[Pp]$') { Start-Process -FilePath "$env:SystemRoot\System32\rstrui.exe"; return }
    if (-not (Assert-WOAdmin -Operation 'A restauração')) { return }
    $targets = @()
    if ($choice -match '^[Tt]$') { $targets = @($sessions | Where-Object { $_.Pending -gt 0 }) }
    elseif ($choice -match '^\d+$' -and [int]$choice -ge 1 -and [int]$choice -le $sessions.Count) { $targets = @($sessions[[int]$choice - 1]) }
    else { Write-WOStatus -Status WARNING -Message 'Opção inválida.' -NoRecord; return }
    if ($targets.Count -eq 0) { Write-WOStatus -Status SKIPPED -Message 'Nada a reverter.' -NoRecord; return }

    $simulate = Confirm-WOAction -Message 'Deseja apenas SIMULAR a restauração primeiro?'
    if ($simulate) { foreach ($t in $targets) { Restore-WOSession -SessionPath $t.Path -DryRun }; if (-not (Confirm-WOAction -Message 'Executar a restauração real agora?')) { return } }
    elseif (-not (Confirm-WOAction -Message "Reverter $($targets.Count) sessão(ões)?")) { return }
    foreach ($t in $targets) { Restore-WOSession -SessionPath $t.Path }
    Show-WOManualNotes
    Write-Host ''
    Write-Host '  Recomenda-se reiniciar o computador após a restauração.' -ForegroundColor Yellow
}
