#requires -Version 5.1
<#
.SYNOPSIS
    Windows Debloat inteligente: identifica, apresenta e (mediante confirmação) remove/desativa
    componentes desnecessários, preservando tudo o que é essencial.

.DESCRIPTION
    - Aplicativos: lista curada em config/debloat.json. Uma lista de PROTEÇÃO (config/protected.json)
      é verificada em código antes de qualquer remoção (Store, Xbox, Gaming Services, runtimes VCLibs/
      .NET/UI.Xaml, App Installer, Segurança do Windows, codecs, drivers de áudio/vídeo, impressão...).
    - A remoção padrão é apenas para o usuário atual (reversível: o pacote pode ser registrado de novo
      enquanto existir no sistema, ou reinstalado pela Store). Remover o pacote provisionado (novos
      usuários) exige confirmação explícita adicional, pois não é revertido automaticamente.
    - Sugestões, anúncios, widgets, Copilot, Recall e telemetria usam políticas/configurações
      SUPORTADAS pelo Windows (sem bloquear hosts, sem desativar serviços de atualização/segurança).
#>

function Test-WOProtectedApp {
    param([Parameter(Mandatory)] [string] $Name)
    $p = $global:WO.Config['protected']
    if (-not $p) { return $true }
    foreach ($pattern in @($p.Apps)) { if ($Name -like $pattern) { return $true } }
    return $false
}

function Get-WODebloatCandidates {
    <# Retorna os aplicativos instalados que constam na lista de remoção e NÃO estão protegidos. #>
    $cfg = $global:WO.Config['debloat']
    if (-not $cfg) { Write-WOStatus -Status ERROR -Message 'config/debloat.json ausente.' -NoRecord; return @() }
    $installed = @(Get-AppxPackage -ErrorAction SilentlyContinue)
    $provisioned = @()
    if ($global:WO.IsAdmin) { try { $provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop) } catch { } }
    $result = @()
    $seen = @{}
    foreach ($app in @($cfg.Apps)) {
        foreach ($pkg in @($installed | Where-Object { $_.Name -like $app.Pattern })) {
            if ($seen.ContainsKey($pkg.PackageFullName)) { continue }
            $seen[$pkg.PackageFullName] = $true
            if (Test-WOProtectedApp -Name $pkg.Name) { Write-WOLog -Level WARNING -Message "Pacote $($pkg.Name) casou com a lista de remoção, mas está PROTEGIDO; ignorado."; continue }
            if ($pkg.NonRemovable) { continue }
            $result += [pscustomobject]@{
                Name              = $pkg.Name
                DisplayName       = $app.DisplayName
                Category          = $app.Category
                Description       = $app.Description
                Default           = [bool]$app.Default
                PackageFullName   = $pkg.PackageFullName
                PackageFamilyName = $pkg.PackageFamilyName
                InstallLocation   = $pkg.InstallLocation
                Provisioned       = (@($provisioned | Where-Object { $_.DisplayName -eq $pkg.Name }).Count -gt 0)
            }
        }
    }
    return @($result | Sort-Object Category, DisplayName)
}

function Remove-WOAppxPackage {
    <# Remove um pacote do usuário atual (e opcionalmente o provisionado), com journal e validação. #>
    param([Parameter(Mandatory)] $Candidate, [switch] $Deprovision)
    if (Test-WOProtectedApp -Name $Candidate.Name) { throw "Pacote protegido: $($Candidate.Name)" }
    if ($global:WO.DryRun) {
        Write-WOSimulation "Remover $($Candidate.Name) do usuário atual$(if ($Deprovision -and $Candidate.Provisioned) { ' e da imagem (provisionado)' })"
        return 'Simulated'
    }
    Assert-WOSessionActive
    if (Get-AppxPackage -Name $Candidate.Name -ErrorAction SilentlyContinue) {
        $entry = Add-WOJournalEntry -Type 'AppxRemoved' -Data @{
            Name = $Candidate.Name; PackageFullName = $Candidate.PackageFullName; PackageFamilyName = $Candidate.PackageFamilyName
            InstallLocation = $Candidate.InstallLocation; StoreLink = "ms-windows-store://pdp/?PFN=$($Candidate.PackageFamilyName)"
        }
        Remove-AppxPackage -Package $Candidate.PackageFullName -ErrorAction Stop
        if (Get-AppxPackage -Name $Candidate.Name -ErrorAction SilentlyContinue | Where-Object { $_.PackageFullName -eq $Candidate.PackageFullName }) { throw 'Validação falhou: o pacote continua instalado.' }
        Complete-WOJournalEntry -Entry $entry
    }
    if ($Deprovision) {
        $prov = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -eq $Candidate.Name }
        foreach ($p in @($prov)) {
            $e2 = Add-WOJournalEntry -Type 'AppxDeprovisioned' -Data @{ Name = $Candidate.Name; PackageName = $p.PackageName }
            Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -ErrorAction Stop | Out-Null
            Complete-WOJournalEntry -Entry $e2
        }
    }
    return 'Changed'
}

function Invoke-WOAppDebloat {
    Write-WOHeader 'Debloat: aplicativos pré-instalados'
    $candidates = @(Get-WODebloatCandidates)
    if ($candidates.Count -eq 0) { Write-WOStatus -Status SUCCESS -Message 'Nenhum aplicativo da lista de remoção está instalado.' -NoRecord; return }
    Write-Host "  Encontrados $($candidates.Count) aplicativo(s) removível(is). Nada foi removido ainda." -ForegroundColor White
    Write-Host '  Protegidos e nunca listados: Microsoft Store, Xbox, Gaming Services, runtimes, App Installer, Segurança do Windows, codecs, drivers.' -ForegroundColor DarkGray
    $items = @($candidates | ForEach-Object {
            [pscustomobject]@{
                Label    = ('{0,-14} {1,-36} {2}' -f "[$($_.Category)]", $_.DisplayName, $_.Name)
                Selected = $_.Default
                Disabled = $false
                Note     = $_.Description
                Detail   = @("Pacote: $($_.PackageFullName)", "Família: $($_.PackageFamilyName)", "Provisionado para novos usuários: $($_.Provisioned)", "Reinstalação: ms-windows-store://pdp/?PFN=$($_.PackageFamilyName)")
                Candidate = $_
            } })
    $action = Show-WOChecklist -Items $items -Title 'Aplicativos encontrados (pré-selecionados = recomendados)'
    if ($action -eq 'Cancel') { return }
    $selected = @($items | Where-Object { $_.Selected })
    if ($selected.Count -eq 0) { Write-WOStatus -Status SKIPPED -Message 'Nenhum aplicativo selecionado.' -NoRecord; return }

    $previous = $global:WO.DryRun
    if ($action -eq 'Simulate') { $global:WO.DryRun = $true }
    try {
        $deprovision = $false
        if (-not $global:WO.DryRun) {
            if (-not (Assert-WOAdmin -Operation 'Remover aplicativos')) { return }
            Write-Host ''
            Write-Host '  Serão removidos para o usuário atual:' -ForegroundColor White
            foreach ($s in $selected) { Write-Host "   - $($s.Candidate.DisplayName) ($($s.Candidate.Name))" -ForegroundColor Gray }
            Write-Host '  Reversibilidade: PARCIAL. A restauração re-registra o pacote se ele ainda existir no sistema;' -ForegroundColor Yellow
            Write-Host '  caso contrário, reinstale pela Microsoft Store (o link fica no relatório).' -ForegroundColor Yellow
            if (-not (Confirm-WOAction -Message "Remover $($selected.Count) aplicativo(s)?" -Strong)) { Write-WOStatus -Status SKIPPED -Message 'Remoção cancelada.' -NoRecord; return }
            if (@($selected | Where-Object { $_.Candidate.Provisioned }).Count -gt 0) {
                $deprovision = Confirm-WOAction -Message 'Remover também os pacotes PROVISIONADOS (novos usuários não os receberão)? Isso NÃO é revertido automaticamente.' -Strong
            }
            if (-not (Start-WOBackupSession -Reason 'Debloat de aplicativos')) { return }
        }
        $i = 0
        foreach ($s in $selected) {
            $i++
            Write-Progress -Activity 'Removendo aplicativos' -Status "[$i/$($selected.Count)] $($s.Candidate.DisplayName)" -PercentComplete ([int](($i - 1) * 100 / $selected.Count))
            try {
                $r = Remove-WOAppxPackage -Candidate $s.Candidate -Deprovision:$deprovision
                if ($r -eq 'Simulated') { Write-WOStatus -Status SIMULATED -Message "$($s.Candidate.DisplayName) seria removido." -Id "appx:$($s.Candidate.Name)" }
                else { Write-WOStatus -Status SUCCESS -Message "$($s.Candidate.DisplayName) removido e validado." -Id "appx:$($s.Candidate.Name)" }
            } catch {
                Write-WOStatus -Status ERROR -Message "$($s.Candidate.DisplayName): $($_.Exception.Message)" -Id "appx:$($s.Candidate.Name)"
            }
        }
        Write-Progress -Activity 'Removendo aplicativos' -Completed
        $report = Write-WOReport -Title 'Debloat de aplicativos'
        if ($report) { Write-Host "  Relatório: $report" -ForegroundColor DarkGray }
    } finally {
        $global:WO.DryRun = $previous
        if ($global:WO.Session) { Stop-WOBackupSession }
    }
}

# ---------------------------------------------------------------------------
# OneDrive
# ---------------------------------------------------------------------------
function Get-WOOneDriveInfo {
    $paths = @("$env:LOCALAPPDATA\Microsoft\OneDrive\OneDrive.exe", "$env:ProgramFiles\Microsoft OneDrive\OneDrive.exe", "${env:ProgramFiles(x86)}\Microsoft OneDrive\OneDrive.exe")
    $exe = $paths | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    $usf = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
    $redirected = @()
    foreach ($n in 'Desktop', 'Personal', 'My Pictures', 'My Music', 'My Video') {
        $v = Get-WORegistryValue -Path $usf -Name $n
        if ("$v" -match 'OneDrive') { $redirected += "$n -> $v" }
    }
    $uninstall = Get-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\OneDriveSetup.exe' -Name 'UninstallString'
    if (-not $uninstall) { $uninstall = Get-WORegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\OneDriveSetup.exe' -Name 'UninstallString' }
    return [pscustomobject]@{ Installed = [bool]$exe; Exe = $exe; KnownFolderRedirects = $redirected; UninstallString = $uninstall }
}

function Uninstall-WOOneDrive {
    $info = Get-WOOneDriveInfo
    if (-not $info.Installed) { return 'Unchanged' }
    if ($info.KnownFolderRedirects.Count -gt 0) { throw "Pastas redirecionadas para o OneDrive ($($info.KnownFolderRedirects -join '; ')). Desative o 'Backup de pastas' no OneDrive antes de desinstalar." }
    if ($global:WO.DryRun) { Write-WOSimulation 'Desinstalar o OneDrive (os arquivos locais da pasta OneDrive são mantidos)'; return 'Simulated' }
    Assert-WOSessionActive
    $entry = Add-WOJournalEntry -Type 'OneDriveUninstalled' -Data @{ Exe = $info.Exe; UninstallString = $info.UninstallString }
    Get-Process -Name OneDrive -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    if ($info.UninstallString -and $info.UninstallString -match '^\s*"?([^"]+?\.exe)"?\s*(.*)$') {
        $file = $Matches[1]; $argList = $Matches[2]
        if ($argList -notmatch '/uninstall') { $argList = "$argList /uninstall" }
        $p = Start-Process -FilePath $file -ArgumentList $argList.Trim() -Wait -PassThru -ErrorAction Stop
    } else {
        $setup = @("$env:SystemRoot\System32\OneDriveSetup.exe", "$env:SystemRoot\SysWOW64\OneDriveSetup.exe") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if (-not $setup) { throw 'Desinstalador do OneDrive não encontrado.' }
        $p = Start-Process -FilePath $setup -ArgumentList '/uninstall' -Wait -PassThru -ErrorAction Stop
    }
    Start-Sleep -Seconds 2
    if ((Get-WOOneDriveInfo).Installed) { throw "Validação falhou: OneDrive ainda instalado (código $($p.ExitCode))." }
    Complete-WOJournalEntry -Entry $entry
    return 'Changed'
}

# ---------------------------------------------------------------------------
# Catálogo (configurações suportadas pelo Windows)
# ---------------------------------------------------------------------------
$global:WODebloatSets = @{
    Suggestions = @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SilentInstalledAppsEnabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SystemPaneSuggestionsEnabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SoftLandingEnabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SubscribedContent-338388Enabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SubscribedContent-338389Enabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SubscribedContent-338393Enabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SubscribedContent-353694Enabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SubscribedContent-353696Enabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SubscribedContent-310093Enabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement'; Name = 'ScoobeSystemSettingEnabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'Start_IrisRecommendations'; Value = 0 }
    )
    Ads = @(
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo'; Name = 'Enabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy'; Name = 'TailoredExperiencesWithDiagnosticDataEnabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'ShowSyncProviderNotifications'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'RotatingLockScreenOverlayEnabled'; Value = 0 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SubscribedContent-338387Enabled'; Value = 0 }
    )
    Feedback = @(
        @{ Path = 'HKCU:\Software\Microsoft\Siuf\Rules'; Name = 'NumberOfSIUFInPeriod'; Value = 0 },
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection'; Name = 'DoNotShowFeedbackNotifications'; Value = 1 }
    )
    Activity = @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'PublishUserActivities'; Value = 0 },
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'UploadUserActivities'; Value = 0 }
    )
    WebSearch = @(
        @{ Path = 'HKCU:\Software\Policies\Microsoft\Windows\Explorer'; Name = 'DisableSearchBoxSuggestions'; Value = 1 }
    )
    Copilot = @(
        @{ Path = 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot'; Name = 'TurnOffWindowsCopilot'; Value = 1 },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'ShowCopilotButton'; Value = 0 }
    )
    Recall = @(
        @{ Path = 'HKCU:\Software\Policies\Microsoft\Windows\WindowsAI'; Name = 'DisableAIDataAnalysis'; Value = 1 },
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI'; Name = 'DisableAIDataAnalysis'; Value = 1 },
        @{ Path = 'HKCU:\Software\Policies\Microsoft\Windows\WindowsAI'; Name = 'DisableClickToDo'; Value = 1 }
    )
    AiApps = @(
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint'; Name = 'DisableCocreator'; Value = 1 },
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint'; Name = 'DisableGenerativeFill'; Value = 1 },
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint'; Name = 'DisableImageCreator'; Value = 1 },
        @{ Path = 'HKLM:\SOFTWARE\Policies\WindowsNotepad'; Name = 'DisableAIFeatures'; Value = 1 }
    )
}

function Get-WOTelemetrySet {
    param($hw)
    # 0 (Segurança) só é respeitado em Enterprise/Education/Server; nas demais edições o mínimo suportado é 1 (Obrigatório).
    $level = if ("$($hw.OS.Edition)" -match 'Enterprise|Education|Server') { 0 } else { 1 }
    return @(@{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection'; Name = 'AllowTelemetry'; Value = $level })
}

function Get-WOWidgetsSet {
    param($hw)
    if ($hw.OS.IsWin11) { return @(@{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh'; Name = 'AllowNewsAndInterests'; Value = 0 }) }
    return @(@{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds'; Name = 'EnableFeeds'; Value = 0 })
}

function Get-WODebloatTasks {
    $cfg = $global:WO.Config['debloat']
    $found = @()
    foreach ($t in @($cfg.ScheduledTasks)) {
        $task = Get-ScheduledTask -TaskPath $t.Path -TaskName $t.Name -ErrorAction SilentlyContinue
        if ($task) { $found += [pscustomobject]@{ Path = $t.Path; Name = $t.Name; State = "$($task.State)"; Description = $t.Description; Group = $t.Group } }
    }
    return $found
}

function Set-WODebloatTasksDisabled {
    param([string] $Group)
    $tasks = @(Get-WODebloatTasks | Where-Object { $_.Group -eq $Group -and $_.State -ne 'Disabled' })
    $errors = @()
    foreach ($t in $tasks) {
        try { Set-WOScheduledTaskEnabled -TaskPath $t.Path -TaskName $t.Name -Enabled $false | Out-Null }
        catch { $errors += "$($t.Path)$($t.Name): $($_.Exception.Message)" }
    }
    if ($errors.Count -gt 0 -and $errors.Count -eq $tasks.Count) { throw ($errors -join ' | ') }
    foreach ($e in $errors) { Write-WOStatus -Status WARNING -Message "Tarefa não alterada: $e" }
}

Register-WOOptimization -Id 'debloat.suggestions' -Module 'Debloat' `
    -Title 'Sugestões, dicas e instalação silenciosa de apps promocionais desativadas' `
    -Description 'Desativa sugestões no Iniciar/Configurações, dicas, "Vamos terminar de configurar", recomendações do Iniciar e a instalação automática de apps promocionais.' `
    -Justification 'Interrompe downloads e instalações em segundo plano (ContentDeliveryManager) e notificações promocionais que podem surgir durante o jogo. Configurações por usuário, totalmente reversíveis.' `
    -Evidence 'Comprovada' `
    -IsApplied { param($hw) Test-WORegistrySet $global:WODebloatSets.Suggestions } `
    -Apply { param($hw) Set-WORegistrySet $global:WODebloatSets.Suggestions }

Register-WOOptimization -Id 'debloat.ads' -Module 'Debloat' `
    -Title 'Publicidade do sistema desativada' `
    -Description 'ID de publicidade, experiências personalizadas, anúncios no Explorador (provedores de sincronização) e curiosidades/anúncios na tela de bloqueio.' `
    -Justification 'Remove publicidade direcionada e anúncios exibidos pelo próprio Windows, usando as mesmas opções da página Privacidade e Segurança.' `
    -Evidence 'Comprovada' `
    -IsApplied { param($hw) Test-WORegistrySet $global:WODebloatSets.Ads } `
    -Apply { param($hw) Set-WORegistrySet $global:WODebloatSets.Ads }

Register-WOOptimization -Id 'debloat.web-search' -Module 'Debloat' `
    -Title 'Resultados da web (Bing) na pesquisa do Iniciar desativados' `
    -Description 'Política DisableSearchBoxSuggestions: a pesquisa do Iniciar passa a mostrar apenas resultados locais.' `
    -Justification 'Evita consultas de rede a cada digitação no Iniciar e torna a busca local mais rápida.' `
    -Evidence 'Comprovada' -Reference 'https://learn.microsoft.com/windows/client-management/mdm/policy-csp-search' `
    -Requirement { param($hw) if ($hw.OS.Build -lt 19041) { 'Requer Windows 10 2004 ou superior.' } } `
    -IsApplied { param($hw) Test-WORegistrySet $global:WODebloatSets.WebSearch } `
    -Apply { param($hw) Set-WORegistrySet $global:WODebloatSets.WebSearch }

Register-WOOptimization -Id 'debloat.widgets' -Module 'Debloat' `
    -Title 'Widgets / Notícias e Interesses desativados' `
    -Description 'Política oficial (Windows 11: AllowNewsAndInterests = 0; Windows 10: EnableFeeds = 0).' `
    -Justification 'O painel de Widgets mantém processos WebView (Widgets.exe/msedgewebview2) carregando notícias em segundo plano, consumindo RAM e rede.' `
    -Evidence 'Comprovada' -Reference 'https://learn.microsoft.com/windows/client-management/mdm/policy-csp-newsandinterests' `
    -IsApplied { param($hw) Test-WORegistrySet (Get-WOWidgetsSet $hw) } `
    -Apply { param($hw) Set-WORegistrySet (Get-WOWidgetsSet $hw) }

Register-WOOptimization -Id 'debloat.telemetry' -Module 'Debloat' `
    -Title 'Telemetria no nível mínimo suportado pela edição' `
    -Description 'Política AllowTelemetry = 1 (Obrigatório) em Home/Pro, ou 0 em Enterprise/Education. Desativa notificações de feedback. Serviços não são desativados.' `
    -Justification 'Reduz a coleta de dados opcionais usando somente o mecanismo suportado. O Windows Update, o Defender e a ativação continuam funcionando. As Configurações exibirão "gerenciado pela organização".' `
    -Evidence 'Comprovada' -Reference 'https://learn.microsoft.com/windows/privacy/configure-windows-diagnostic-data-in-your-organization' `
    -Requirement { param($hw) if ($hw.OS.IsInsider) { 'Windows Insider exige dados de diagnóstico opcionais para receber builds; não alterado.' } } `
    -IsApplied { param($hw) Test-WORegistrySet (@(Get-WOTelemetrySet $hw) + $global:WODebloatSets.Feedback) } `
    -Apply { param($hw) Set-WORegistrySet (@(Get-WOTelemetrySet $hw) + $global:WODebloatSets.Feedback) }

Register-WOOptimization -Id 'debloat.activity-history' -Module 'Debloat' `
    -Title 'Histórico de atividades desativado' `
    -Description 'Políticas PublishUserActivities = 0 e UploadUserActivities = 0.' `
    -Justification 'Interrompe o registro e o envio do histórico de atividades (Linha do Tempo), recurso sem uso no Windows atual.' `
    -Evidence 'Comprovada' `
    -IsApplied { param($hw) Test-WORegistrySet $global:WODebloatSets.Activity } `
    -Apply { param($hw) Set-WORegistrySet $global:WODebloatSets.Activity }

Register-WOOptimization -Id 'debloat.copilot' -Module 'Debloat' `
    -Title 'Copilot do Windows desativado (política) e botão ocultado' `
    -Description 'Política TurnOffWindowsCopilot e ocultação do botão na barra de tarefas. O aplicativo Copilot pode ser removido na lista de aplicativos.' `
    -Justification 'Para quem não usa o Copilot: remove o ponto de entrada e o processo associado. Reversível.' `
    -Evidence 'Comprovada' -RequiresConfirmation $true `
    -Requirement { param($hw) if (-not $hw.OS.IsWin11 -and $hw.OS.Build -lt 19045) { 'Copilot não disponível nesta versão.' } } `
    -IsApplied { param($hw) Test-WORegistrySet $global:WODebloatSets.Copilot } `
    -Apply { param($hw) Set-WORegistrySet $global:WODebloatSets.Copilot }

Register-WOOptimization -Id 'debloat.recall' -Module 'Debloat' `
    -Title 'Recall (instantâneos) e Click to Do desativados' `
    -Description 'Políticas DisableAIDataAnalysis e DisableClickToDo. Não remove o componente (reversível).' `
    -Justification 'Recall captura a tela periodicamente (CPU/NPU e disco). Para quem não usa, desativar evita esse trabalho em segundo plano.' `
    -Evidence 'Comprovada' -RequiresConfirmation $true -Reference 'https://learn.microsoft.com/windows/client-management/manage-recall' `
    -Requirement { param($hw) if ($hw.OS.Build -lt 26100) { 'Recall existe apenas no Windows 11 24H2 ou superior.' } } `
    -IsApplied { param($hw) Test-WORegistrySet $global:WODebloatSets.Recall } `
    -Apply { param($hw) Set-WORegistrySet $global:WODebloatSets.Recall }

Register-WOOptimization -Id 'debloat.ai-apps' -Module 'Debloat' `
    -Title 'Recursos de IA do Paint e Bloco de Notas desativados' `
    -Description 'Políticas do Paint (Cocreator, Preenchimento generativo, Image Creator) e do Bloco de Notas (recursos de IA).' `
    -Justification 'Remove recursos de IA baseados em nuvem para quem não os utiliza. Os aplicativos continuam funcionando.' `
    -Evidence 'Recomendada' -RequiresConfirmation $true `
    -Requirement { param($hw) if (-not $hw.OS.IsWin11) { 'Apenas Windows 11.' } } `
    -IsApplied { param($hw) Test-WORegistrySet $global:WODebloatSets.AiApps } `
    -Apply { param($hw) Set-WORegistrySet $global:WODebloatSets.AiApps }

Register-WOOptimization -Id 'debloat.telemetry-tasks' -Module 'Debloat' `
    -Title 'Tarefas agendadas de telemetria/CEIP desativadas' `
    -Description 'Desativa apenas tarefas de coleta (Programa de Aperfeiçoamento, coletor de diagnóstico de disco, feedback). Lista em config/debloat.json.' `
    -Justification 'Essas tarefas executam coletas periódicas que podem coincidir com a sessão de jogo. Nenhuma delas é necessária para atualização, segurança ou funcionamento do sistema.' `
    -Evidence 'Recomendada' `
    -Requirement { param($hw) if (@(Get-WODebloatTasks | Where-Object { $_.Group -eq 'Telemetry' }).Count -eq 0) { 'Nenhuma das tarefas listadas existe neste sistema.' } } `
    -IsApplied { param($hw) @(Get-WODebloatTasks | Where-Object { $_.Group -eq 'Telemetry' -and $_.State -ne 'Disabled' }).Count -eq 0 } `
    -Apply { param($hw) Set-WODebloatTasksDisabled -Group 'Telemetry' }

Register-WOOptimization -Id 'debloat.compat-appraiser' -Module 'Debloat' `
    -Title 'Avaliador de Compatibilidade (CompatTelRunner) desativado' `
    -Description 'Desativa a tarefa "Microsoft Compatibility Appraiser".' `
    -Justification 'O CompatTelRunner.exe é uma causa conhecida de picos de CPU/disco em segundo plano. Efeito colateral: a avaliação de elegibilidade para atualizações de recursos (ex.: 23H2 -> 24H2) pode atrasar. Atualizações de segurança não são afetadas.' `
    -Evidence 'Experimental' `
    -Requirement { param($hw) if (@(Get-WODebloatTasks | Where-Object { $_.Group -eq 'Appraiser' }).Count -eq 0) { 'Tarefa não encontrada.' } } `
    -IsApplied { param($hw) @(Get-WODebloatTasks | Where-Object { $_.Group -eq 'Appraiser' -and $_.State -ne 'Disabled' }).Count -eq 0 } `
    -Apply { param($hw) Set-WODebloatTasksDisabled -Group 'Appraiser' }

Register-WOOptimization -Id 'debloat.onedrive-autostart' -Module 'Debloat' `
    -Title 'OneDrive não inicia com o Windows' `
    -Description 'Desativa a entrada de inicialização do OneDrive (mesmo mecanismo do Gerenciador de Tarefas). O OneDrive continua instalado.' `
    -Justification 'Evita sincronização e uso de disco/rede em segundo plano durante jogos para quem não depende da sincronização contínua.' `
    -Evidence 'Comprovada' -RequiresConfirmation $true `
    -Requirement {
        param($hw)
        if (-not (Get-WOOneDriveInfo).Installed) { return 'OneDrive não instalado.' }
        if (-not (Get-WOStartupItems | Where-Object { $_.Name -like 'OneDrive*' })) { return 'OneDrive não está configurado para iniciar com o Windows.' }
        return $null
    } `
    -IsApplied { param($hw) @(Get-WOStartupItems | Where-Object { $_.Name -like 'OneDrive*' -and $_.Enabled }).Count -eq 0 } `
    -Apply { param($hw) foreach ($i in @(Get-WOStartupItems | Where-Object { $_.Name -like 'OneDrive*' -and $_.Enabled })) { Set-WOStartupItemEnabled -Item $i -Enabled $false | Out-Null } }

Register-WOOptimization -Id 'debloat.onedrive-uninstall' -Module 'Debloat' `
    -Title 'Desinstalar o OneDrive' `
    -Description 'Executa o desinstalador oficial do OneDrive. Os arquivos já baixados na pasta OneDrive permanecem no disco; arquivos "somente online" deixam de estar acessíveis localmente.' `
    -Justification 'Para quem não usa o OneDrive. Bloqueado automaticamente se as pastas Área de Trabalho/Documentos/Imagens estiverem redirecionadas para o OneDrive.' `
    -Evidence 'Comprovada' -Reversible 'Parcial' -Risk 'Medio' `
    -Requirement {
        param($hw)
        $i = Get-WOOneDriveInfo
        if (-not $i.Installed) { return 'OneDrive não instalado.' }
        if ($i.KnownFolderRedirects.Count -gt 0) { return "Pastas pessoais redirecionadas para o OneDrive ($($i.KnownFolderRedirects.Count)); desative o Backup de pastas primeiro." }
        return $null
    } `
    -IsApplied { param($hw) -not (Get-WOOneDriveInfo).Installed } `
    -Apply { param($hw) Uninstall-WOOneDrive | Out-Null }

function Show-WODebloatMenu {
    while ($true) {
        Write-WOHeader 'Windows Debloat'
        Write-Host '  [1] Aplicativos pré-instalados (listar, escolher e remover)' -ForegroundColor Gray
        Write-Host '  [2] Sugestões, publicidade, widgets, telemetria, Copilot/Recall e tarefas' -ForegroundColor Gray
        Write-Host '  [3] OneDrive (inicialização / desinstalação)' -ForegroundColor Gray
        Write-Host '  [4] Somente listar o que foi encontrado (nenhuma alteração)' -ForegroundColor Gray
        Write-Host '  [0] Voltar' -ForegroundColor Gray
        switch (Read-WOInput -Prompt 'Escolha:') {
            '1' { Invoke-WOAppDebloat; Wait-WOKey }
            '2' { Invoke-WOModuleSelection -Module 'Debloat' -Title 'Debloat: configurações do sistema' -Exclude @('debloat.onedrive-autostart', 'debloat.onedrive-uninstall'); Wait-WOKey }
            '3' { Invoke-WOModuleSelection -Ids @('debloat.onedrive-autostart', 'debloat.onedrive-uninstall') -Title 'OneDrive'; Wait-WOKey }
            '4' { Show-WODebloatInventory; Wait-WOKey }
            '0' { return }
            '' { return }
            default { Write-Host '  Opção inválida.' -ForegroundColor Yellow }
        }
    }
}

function Show-WODebloatInventory {
    $hw = Get-WOHardwareInfo
    Write-WOHeader 'Inventário de debloat (somente leitura)'
    Write-WOSection 'Aplicativos removíveis instalados'
    $c = @(Get-WODebloatCandidates)
    if ($c.Count -eq 0) { Write-Host '  Nenhum.' -ForegroundColor DarkGray }
    foreach ($a in $c) { Write-Host ('  {0,-14} {1,-36} {2}{3}' -f "[$($a.Category)]", $a.DisplayName, $a.Name, $(if ($a.Default) { '' } else { '  (opcional)' })) -ForegroundColor Gray }
    Write-WOSection 'Tarefas agendadas avaliadas'
    foreach ($t in Get-WODebloatTasks) { Write-Host ('  {0,-10} {1}{2}' -f $t.State, $t.Path, $t.Name) -ForegroundColor Gray }
    Write-WOSection 'OneDrive'
    $o = Get-WOOneDriveInfo
    Write-WOKeyValue 'Instalado' $o.Installed
    Write-WOKeyValue 'Pastas redirecionadas' $(if ($o.KnownFolderRedirects) { $o.KnownFolderRedirects -join '; ' } else { 'nenhuma' })
    Write-WOSection 'Configurações'
    $states = @(Get-WOOptimization -Module 'Debloat' | ForEach-Object { Get-WOOptimizationState -Definition $_ -Hardware $hw })
    Show-WOOptimizationPlan -States $states
}
