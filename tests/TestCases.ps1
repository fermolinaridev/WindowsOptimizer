#requires -Version 5.1
<#
.SYNOPSIS
    Casos de teste compartilhados pelo runner próprio (Run-Tests.ps1) e pelo Pester (WindowsOptimizer.Tests.ps1).
    Cada caso: @{ Group; Name; Test = { ... } }. Uma exceção = falha.
#>

function New-WOMockHardware {
    param([hashtable] $CPU = @{}, [hashtable] $Chassis = @{}, [object[]] $GPUs = $null, [hashtable] $OS = @{}, [bool] $HasHDD = $false, [bool] $HasSSD = $true)
    # Atenção: variáveis do PowerShell não diferenciam maiúsculas ($cpu == $CPU), por isso nomes distintos.
    $mockCpu = @{ Name = 'Test CPU'; Vendor = 'AMD'; Threads = 16; Cores = 8; IsHybrid = $false; IsX3D = $false; IsDualCcdX3D = $false }
    foreach ($k in @($CPU.Keys)) { $mockCpu[$k] = $CPU[$k] }
    $mockChassis = @{ IsLaptop = $false; ModernStandby = $false; IsVirtualMachine = $false; OnAC = $true }
    foreach ($k in @($Chassis.Keys)) { $mockChassis[$k] = $Chassis[$k] }
    $mockOs = @{ Build = 22631; IsWin11 = $true; IsInsider = $false; Edition = 'Professional' }
    foreach ($k in @($OS.Keys)) { $mockOs[$k] = $OS[$k] }
    if ($null -eq $GPUs) { $GPUs = @([pscustomobject]@{ Name = 'NVIDIA GeForce RTX 3060'; Vendor = 'NVIDIA'; Wddm = [decimal]3.1; IsIntegrated = $false; IsVirtual = $false }) }
    return [pscustomobject]@{ CPU = [pscustomobject]$mockCpu; Chassis = [pscustomobject]$mockChassis; OS = [pscustomobject]$mockOs; GPUs = $GPUs; HasHDD = $HasHDD; HasSSD = $HasSSD }
}

function Get-WOTestCases {
    $cases = New-Object System.Collections.ArrayList
    $add = { param($g, $n, $t) [void]$cases.Add(@{ Group = $g; Name = $n; Test = $t }) }

    # ------------------------------------------------------------------ Estrutura
    & $add 'Estrutura' 'Todos os scripts PowerShell passam na análise sintática' {
        $files = Get-ChildItem -Path $global:WOTestProjectRoot -Recurse -Filter *.ps1 -File | Where-Object { $_.FullName -notmatch '\\\.git\\' }
        Assert-True ($files.Count -ge 13) 'Quantidade mínima de scripts'
        foreach ($f in $files) {
            $tokens = $null; $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
            Assert-True ($errors.Count -eq 0) "Erros de sintaxe em $($f.Name): $($errors | ForEach-Object { $_.Message })"
        }
    }
    & $add 'Estrutura' 'Scripts .ps1 estão em UTF-8 com BOM (acentos corretos no PowerShell 5.1)' {
        foreach ($f in Get-ChildItem -Path $global:WOTestProjectRoot -Recurse -Filter *.ps1 -File | Where-Object { $_.FullName -notmatch '\\\.git\\' }) {
            $b = [IO.File]::ReadAllBytes($f.FullName)
            Assert-True ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) "$($f.Name) sem BOM UTF-8"
        }
    }
    & $add 'Estrutura' 'Arquivos obrigatórios do projeto existem' {
        foreach ($p in 'WindowsOptimizer.bat', 'Main.ps1', 'README.md', 'modules\Hardware.ps1', 'modules\Performance.ps1', 'modules\Network.ps1', 'modules\Debloat.ps1',
            'modules\GPU.ps1', 'modules\Memory.ps1', 'modules\Storage.ps1', 'modules\Services.ps1', 'modules\Backup.ps1', 'modules\Restore.ps1', 'modules\Benchmark.ps1',
            'config\profiles.json', 'config\settings.json', 'config\debloat.json', 'config\protected.json') {
            Assert-True (Test-Path -LiteralPath (Join-Path $global:WOTestProjectRoot $p)) "Ausente: $p"
        }
        foreach ($d in 'config', 'backups', 'logs', 'tests') { Assert-True (Test-Path -LiteralPath (Join-Path $global:WOTestProjectRoot $d) -PathType Container) "Pasta ausente: $d" }
    }
    & $add 'Estrutura' 'Arquivos JSON de configuração são válidos' {
        foreach ($f in Get-ChildItem -Path (Join-Path $global:WOTestProjectRoot 'config') -Filter *.json) {
            $null = [IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json
        }
        foreach ($k in 'settings', 'profiles', 'debloat', 'protected') { Assert-True ($null -ne $global:WO.Config[$k]) "Config $k não carregada" }
    }

    # ------------------------------------------------------------------ Segurança do código
    & $add 'Segurança' 'Nenhum comando proibido no código (boot, mitigações, Defender, downloads, tweaks placebo)' {
        $forbidden = 'bcdedit', 'Set-MpPreference', 'DisableAntiSpyware', 'DisableRealtimeMonitoring', 'FeatureSettingsOverride', 'Set-ExecutionPolicy',
            'Invoke-WebRequest', 'Invoke-RestMethod', 'DownloadString', 'DownloadFile', 'Start-BitsTransfer', 'Invoke-Expression', 'useplatformclock',
            'disabledynamictick', 'NetworkThrottlingIndex', 'SystemResponsiveness', 'TcpAckFrequency', 'TCPNoDelay', 'Win32PrioritySeparation',
            'EmptyStandbyList', 'Disable-WindowsOptionalFeature', 'Remove-WindowsCapability', 'DisablePagingExecutive', 'LargeSystemCache', 'GlobalTimerResolutionRequests'
        $files = @(Get-ChildItem -Path (Join-Path $global:WOTestProjectRoot 'modules') -Filter *.ps1) + @(Get-Item (Join-Path $global:WOTestProjectRoot 'Main.ps1'))
        foreach ($f in $files) {
            $tokens = $null; $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
            $code = ($tokens | Where-Object { $_.Kind -ne 'Comment' } | ForEach-Object { $_.Text }) -join ' '
            foreach ($word in $forbidden) { Assert-False ($code -match [regex]::Escape($word)) "Termo proibido '$word' em $($f.Name)" }
        }
    }
    & $add 'Segurança' 'Alterações diretas de registro/serviços/tarefas só existem nas primitivas (Core/Restore/Backup)' {
        $direct = 'Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'Set-Service', 'Disable-ScheduledTask', 'Stop-Service'
        foreach ($f in Get-ChildItem -Path (Join-Path $global:WOTestProjectRoot 'modules') -Filter *.ps1 | Where-Object { $_.Name -notin 'Core.ps1', 'Restore.ps1', 'Backup.ps1' }) {
            $tokens = $null; $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
            $cmds = @($tokens | Where-Object { $_.TokenFlags -band [System.Management.Automation.Language.TokenFlags]::CommandName } | ForEach-Object { $_.Text })
            foreach ($d in $direct) { Assert-False ($cmds -contains $d) "$d usado diretamente em $($f.Name)" }
        }
    }
    & $add 'Segurança' 'Aplicativos essenciais estão protegidos e nenhum item de debloat casa com a lista de proteção' {
        foreach ($app in 'Microsoft.WindowsStore', 'Microsoft.StorePurchaseApp', 'Microsoft.GamingApp', 'Microsoft.GamingServices', 'Microsoft.XboxIdentityProvider',
            'Microsoft.XboxGamingOverlay', 'Microsoft.Xbox.TCUI', 'Microsoft.VCLibs.140.00', 'Microsoft.VCLibs.140.00.UWPDesktop', 'Microsoft.UI.Xaml.2.8',
            'Microsoft.NET.Native.Framework.2.2', 'Microsoft.DesktopAppInstaller', 'Microsoft.SecHealthUI', 'Microsoft.WindowsAppRuntime.1.5',
            'Microsoft.HEVCVideoExtension', 'RealtekSemiconductorCorp.RealtekAudioControl', 'NVIDIACorp.NVIDIAControlPanel') {
            Assert-True (Test-WOProtectedApp -Name $app) "$app deveria estar protegido"
        }
        foreach ($entry in $global:WO.Config['debloat'].Apps) {
            foreach ($pat in $global:WO.Config['protected'].Apps) {
                Assert-False ($entry.Pattern -like $pat) "Padrão de debloat '$($entry.Pattern)' casa com proteção '$pat'"
            }
            foreach ($critical in 'Microsoft.WindowsStore', 'Microsoft.GamingApp', 'Microsoft.GamingServices', 'Microsoft.XboxIdentityProvider', 'Microsoft.VCLibs.140.00', 'Microsoft.DesktopAppInstaller', 'Microsoft.SecHealthUI') {
                Assert-False ($critical -like $entry.Pattern) "Padrão '$($entry.Pattern)' removeria $critical"
            }
        }
    }
    & $add 'Segurança' 'Serviços críticos e anticheats estão protegidos e a primitiva recusa alterá-los' {
        foreach ($svc in 'wuauserv', 'UsoSvc', 'WaaSMedicSvc', 'WinDefend', 'SecurityHealthService', 'mpssvc', 'BFE', 'Spooler', 'bthserv', 'Audiosrv', 'AudioEndpointBuilder',
            'XblAuthManager', 'XboxGipSvc', 'GamingServices', 'LxssManager', 'WslService', 'vmcompute', 'HvHost', 'vgc', 'vgk', 'EasyAntiCheat', 'EasyAntiCheat_EOS', 'BEService', 'FACEIT') {
            Assert-True (Test-WOProtectedService -Name $svc) "$svc deveria estar protegido"
        }
        $prev = $global:WO.DryRun; $global:WO.DryRun = $true
        try { Assert-Throws { Set-WOServiceStartType -Name 'wuauserv' -StartType Disabled } 'Deveria recusar serviço protegido' }
        finally { $global:WO.DryRun = $prev }
    }

    # ------------------------------------------------------------------ Catálogo e perfis
    & $add 'Catálogo' 'Catálogo carregado com metadados completos' {
        $all = @(Get-WOOptimization)
        Assert-True ($all.Count -ge 30) "Catálogo com $($all.Count) itens"
        foreach ($d in $all) {
            foreach ($p in 'Id', 'Module', 'Title', 'Description', 'Justification', 'Evidence', 'Reversible') { Assert-True ([bool]$d.$p) "$($d.Id): campo $p vazio" }
            Assert-True ($d.Evidence -in 'Comprovada', 'Recomendada', 'Experimental') "$($d.Id): evidência inválida"
            if ($d.Evidence -eq 'Experimental' -or $d.Reversible -ne 'Total') { Assert-True $d.RequiresConfirmation "$($d.Id) deveria exigir confirmação" }
        }
    }
    & $add 'Catálogo' 'Perfis referenciam apenas otimizações existentes e são cumulativos' {
        $p = $global:WO.Config['profiles']
        foreach ($name in 'Balanced', 'Gaming', 'Competitive') {
            foreach ($id in $p[$name].Optimizations) { Assert-True ($global:WO.Catalog.Contains($id)) "Perfil $name referencia id inexistente: $id" }
        }
        foreach ($id in $p['Balanced'].Optimizations) { Assert-True ($p['Gaming'].Optimizations -contains $id) "Gaming deveria conter $id" }
        foreach ($id in $p['Gaming'].Optimizations) { Assert-True ($p['Competitive'].Optimizations -contains $id) "Competitive deveria conter $id" }
    }
    & $add 'Catálogo' 'Perfis não incluem itens irreversíveis e Balanced/Gaming não incluem experimentais' {
        $p = $global:WO.Config['profiles']
        foreach ($name in 'Balanced', 'Gaming', 'Competitive') {
            foreach ($id in $p[$name].Optimizations) {
                $d = $global:WO.Catalog[$id]
                Assert-True ($d.Reversible -eq 'Total') "Perfil $name inclui item não totalmente reversível: $id"
                if ($name -ne 'Competitive') { Assert-True ($d.Evidence -ne 'Experimental') "Perfil $name inclui item experimental: $id" }
            }
        }
    }

    # ------------------------------------------------------------------ Regras de hardware
    & $add 'Hardware' 'Plano de energia: desktop elegível; notebook, Modern Standby, VM e X3D de dois CCDs não' {
        Assert-True ($null -eq (Test-WODesktopPlanEligible (New-WOMockHardware))) 'Desktop deveria ser elegível'
        Assert-True ([bool](Test-WODesktopPlanEligible (New-WOMockHardware -Chassis @{ IsLaptop = $true }))) 'Notebook não'
        Assert-True ([bool](Test-WODesktopPlanEligible (New-WOMockHardware -Chassis @{ ModernStandby = $true }))) 'Modern Standby não'
        Assert-True ([bool](Test-WODesktopPlanEligible (New-WOMockHardware -Chassis @{ IsVirtualMachine = $true }))) 'VM não'
        Assert-True ([bool](Test-WODesktopPlanEligible (New-WOMockHardware -CPU @{ IsX3D = $true; IsDualCcdX3D = $true }))) 'X3D dual-CCD não'
        Assert-True ($null -eq (Test-WODesktopPlanEligible (New-WOMockHardware -CPU @{ IsX3D = $true; IsDualCcdX3D = $false }))) 'X3D de um CCD é elegível'
    }
    & $add 'Hardware' 'Core parking nunca é aplicado em CPU híbrida, X3D ou notebook' {
        $req = $global:WO.Catalog['power.core-parking-ac'].Requirement
        Assert-True ([bool](& $req (New-WOMockHardware -CPU @{ IsHybrid = $true }))) 'Híbrida'
        Assert-True ([bool](& $req (New-WOMockHardware -CPU @{ IsX3D = $true }))) 'X3D'
        Assert-True ([bool](& $req (New-WOMockHardware -Chassis @{ IsLaptop = $true }))) 'Notebook'
        Assert-True ($null -eq (& $req (New-WOMockHardware))) 'Desktop homogêneo é elegível'
    }
    & $add 'Hardware' 'HAGS: requisitos de GPU, WDDM e build' {
        $rtx = [pscustomobject]@{ Name = 'NVIDIA GeForce RTX 4070'; Vendor = 'NVIDIA'; Wddm = [decimal]3.2; IsIntegrated = $false; IsVirtual = $false }
        $old = [pscustomobject]@{ Name = 'NVIDIA GeForce GT 730'; Vendor = 'NVIDIA'; Wddm = [decimal]2.7; IsIntegrated = $false; IsVirtual = $false }
        $rx = [pscustomobject]@{ Name = 'AMD Radeon RX 6700 XT'; Vendor = 'AMD'; Wddm = [decimal]2.6; IsIntegrated = $false; IsVirtual = $false }
        $igpu = [pscustomobject]@{ Name = 'AMD Radeon (TM) Graphics'; Vendor = 'AMD'; Wddm = [decimal]3.1; IsIntegrated = $true; IsVirtual = $false }
        Assert-True ($null -eq (Test-WOHagsSupported (New-WOMockHardware -GPUs @($rtx)))) 'RTX 4070 suportada'
        Assert-True ([bool](Test-WOHagsSupported (New-WOMockHardware -GPUs @($old)))) 'GT 730 não suportada'
        Assert-True ([bool](Test-WOHagsSupported (New-WOMockHardware -GPUs @($rx)))) 'Driver WDDM 2.6 não suportado'
        Assert-True ([bool](Test-WOHagsSupported (New-WOMockHardware -GPUs @($igpu)))) 'iGPU Vega não suportada'
        Assert-True ([bool](Test-WOHagsSupported (New-WOMockHardware -GPUs @($rtx) -OS @{ Build = 18363 }))) 'Build antiga não suportada'
    }
    & $add 'Hardware' 'Versão WDDM deduzida da versão do driver' {
        Assert-Equal '3.2' "$(Get-WOWddmVersion '32.0.15.6094')".Replace(',', '.')
        Assert-Equal '3.1' "$(Get-WOWddmVersion '31.0.12042.4')".Replace(',', '.')
        Assert-Equal '2.7' "$(Get-WOWddmVersion '27.21.14.5671')".Replace(',', '.')
        Assert-True ($null -eq (Get-WOWddmVersion '11.28.49.440')) 'Driver virtual sem WDDM'
    }
    & $add 'Hardware' 'Telemetria não é reduzida em Windows Insider; nível depende da edição' {
        $req = $global:WO.Catalog['debloat.telemetry'].Requirement
        Assert-True ([bool](& $req (New-WOMockHardware -OS @{ IsInsider = $true }))) 'Insider deve bloquear'
        $tHome = @(Get-WOTelemetrySet (New-WOMockHardware -OS @{ Edition = 'Core' }))[0].Value
        $pro = @(Get-WOTelemetrySet (New-WOMockHardware -OS @{ Edition = 'Professional' }))[0].Value
        $ent = @(Get-WOTelemetrySet (New-WOMockHardware -OS @{ Edition = 'Enterprise' }))[0].Value
        Assert-Equal 1 $tHome 'Home'
        Assert-Equal 1 $pro 'Pro'
        Assert-Equal 0 $ent 'Enterprise'
    }
    & $add 'Hardware' 'Detecção real de hardware (somente leitura) retorna dados coerentes' {
        $hw = Get-WOHardwareInfo -Refresh
        Assert-True ($hw.OS.Build -gt 10000) 'Build'
        Assert-True ([bool]$hw.CPU.Name) 'Nome da CPU'
        Assert-True ($hw.CPU.Threads -ge 1) 'Threads'
        Assert-True ($hw.Memory.TotalGB -gt 0) 'RAM'
        Assert-True ($null -ne $hw.Chassis) 'Chassi'
    }

    # ------------------------------------------------------------------ Primitivas, backup e restauração
    & $add 'Backup' 'Simulação (DryRun) não altera o registro e não exige sessão' {
        $prev = $global:WO.DryRun; $global:WO.DryRun = $true
        try {
            $r = Set-WORegistryValue -Path "$global:WOTestKey\DryRun" -Name 'Value' -Value 1 -Type DWord
            Assert-Equal 'Simulated' $r
            Assert-False (Test-Path -LiteralPath "$global:WOTestKey\DryRun") 'Chave não deveria existir'
        } finally { $global:WO.DryRun = $prev }
    }
    & $add 'Backup' 'Alteração real sem sessão de backup é bloqueada' {
        Assert-Throws { Set-WORegistryValue -Path "$global:WOTestKey\NoSession" -Name 'Value' -Value 1 -Type DWord } 'Deveria exigir sessão'
        Assert-False (Test-Path -LiteralPath "$global:WOTestKey\NoSession") 'Nada deveria ter sido criado'
    }
    & $add 'Backup' 'Journal + rollback restauram valores originais (DWord, String, Binary, valor novo e chave nova)' {
        $k = "$global:WOTestKey\Roundtrip"
        New-Item -Path $k -Force | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'ExistingDword' -Value 5 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'ExistingString' -Value 'original' -PropertyType String -Force | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'ExistingBinary' -Value ([byte[]](2, 0, 0, 0)) -PropertyType Binary -Force | Out-Null
        Assert-True (Start-WOBackupSession -Reason 'teste') 'Sessão'
        $session = $global:WO.Session.Path
        try {
            Assert-Equal 'Changed' (Set-WORegistryValue -Path $k -Name 'ExistingDword' -Value 0 -Type DWord)
            Assert-Equal 'Changed' (Set-WORegistryValue -Path $k -Name 'ExistingString' -Value 'novo' -Type String)
            Assert-Equal 'Changed' (Set-WORegistryValue -Path $k -Name 'ExistingBinary' -Value ([byte[]](3, 0, 0, 0)) -Type Binary)
            Assert-Equal 'Changed' (Set-WORegistryValue -Path $k -Name 'NewValue' -Value 4294967295 -Type DWord)
            Assert-Equal 'Changed' (Set-WORegistryValue -Path "$k\NewKey" -Name 'X' -Value 1 -Type DWord)
            Assert-Equal 'Unchanged' (Set-WORegistryValue -Path $k -Name 'ExistingDword' -Value 0 -Type DWord) 'Idempotência'
            Assert-Equal 5 $global:WO.Session.Entries.Count 'Entradas no journal'
        } finally { Stop-WOBackupSession }
        Restore-WOSession -SessionPath $session
        Assert-Equal 5 (Get-WORegistryValue $k 'ExistingDword')
        Assert-Equal 'original' (Get-WORegistryValue $k 'ExistingString')
        Assert-Equal @(2, 0, 0, 0) (Get-WORegistryValue $k 'ExistingBinary')
        Assert-True ($null -eq (Get-WORegistryValue $k 'NewValue')) 'Valor novo deveria ser removido'
        Assert-False (Test-Path -LiteralPath "$k\NewKey") 'Chave nova deveria ser removida'
        $j = Read-WOJsonFile -Path (Join-Path $session 'journal.json')
        Assert-Equal 0 @($j.Entries | Where-Object { -not $_.Restored }).Count 'Todas marcadas como restauradas'
        Restore-WOSession -SessionPath $session   # idempotente: nada a reverter
        Assert-Equal 5 (Get-WORegistryValue $k 'ExistingDword')
    }
    & $add 'Backup' 'Motor: aplica, valida, é idempotente e bloqueia dependentes de itens que falharam' {
        $k = "$global:WOTestKey\Engine"
        Register-WOOptimization -Id 'test.ok' -Module 'Test' -Title 'Teste OK' -Description 'd' -Justification 'j' -Evidence 'Comprovada' `
            -IsApplied { param($hw) (Get-WORegistryValue "$global:WOTestKey\Engine" 'Ok') -eq 1 } `
            -Apply { param($hw) Set-WORegistryValue -Path "$global:WOTestKey\Engine" -Name 'Ok' -Value 1 -Type DWord | Out-Null }
        Register-WOOptimization -Id 'test.fail' -Module 'Test' -Title 'Teste falha' -Description 'd' -Justification 'j' -Evidence 'Comprovada' `
            -IsApplied { param($hw) $false } -Apply { param($hw) throw 'falha simulada' }
        Register-WOOptimization -Id 'test.dep' -Module 'Test' -Title 'Teste dependente' -Description 'd' -Justification 'j' -Evidence 'Comprovada' -DependsOn @('test.fail') `
            -IsApplied { param($hw) (Get-WORegistryValue "$global:WOTestKey\Engine" 'Dep') -eq 1 } `
            -Apply { param($hw) Set-WORegistryValue -Path "$global:WOTestKey\Engine" -Name 'Dep' -Value 1 -Type DWord | Out-Null }
        try {
            # Simulação primeiro: nada muda
            Invoke-WOOptimizations -Ids 'test.ok' -Label 'teste' -DryRun -SkipPlanConfirmation | Out-Null
            Assert-True ($null -eq (Get-WORegistryValue $k 'Ok')) 'Simulação não deve alterar'
            $global:WO.Results.Clear()
            Invoke-WOOptimizations -Ids 'test.ok', 'test.fail', 'test.dep' -Label 'teste' -SkipPlanConfirmation | Out-Null
            Assert-Equal 1 (Get-WORegistryValue $k 'Ok') 'test.ok aplicado'
            Assert-True ($null -eq (Get-WORegistryValue $k 'Dep')) 'Dependente não deveria ser aplicado'
            Assert-Equal 'SUCCESS' (@($global:WO.Results | Where-Object { $_.Id -eq 'test.ok' })[0].Status)
            Assert-Equal 'ERROR' (@($global:WO.Results | Where-Object { $_.Id -eq 'test.fail' })[0].Status)
            Assert-Equal 'SKIPPED' (@($global:WO.Results | Where-Object { $_.Id -eq 'test.dep' })[0].Status)
            $global:WO.Results.Clear()
            Invoke-WOOptimizations -Ids 'test.ok' -Label 'teste' -SkipPlanConfirmation | Out-Null
            Assert-Equal 0 @($global:WO.Results | Where-Object { $_.Status -eq 'SUCCESS' }).Count 'Segunda execução não deveria reaplicar'
            $sessions = @(Get-WOBackupSessions | Where-Object { $_.Changes -gt 0 })
            Assert-True ($sessions.Count -ge 1) 'Sessão com alterações registrada'
            foreach ($s in $sessions) { Restore-WOSession -SessionPath $s.Path }
            Assert-True ($null -eq (Get-WORegistryValue $k 'Ok')) 'Rollback do motor'
        } finally {
            foreach ($id in 'test.ok', 'test.fail', 'test.dep') { $global:WO.Catalog.Remove($id) }
        }
    }
    & $add 'Backup' 'Conversão de tipos do registro na restauração' {
        Assert-Equal -1 (ConvertTo-WORegistryTypedValue -Value 4294967295 -Kind 'DWord')
        Assert-Equal 7 (ConvertTo-WORegistryTypedValue -Value 7 -Kind 'DWord')
        $b = ConvertTo-WORegistryTypedValue -Value @(1, 2, 255) -Kind 'Binary'
        Assert-True ($b -is [byte[]] -and $b.Length -eq 3 -and $b[2] -eq 255) 'Binary'
    }
    & $add 'Backup' 'Estado de inicialização (StartupApproved) é interpretado como o Gerenciador de Tarefas' {
        $k = "$global:WOTestKey\StartupApproved"
        New-Item -Path $k -Force | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'On' -Value ([byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) -PropertyType Binary -Force | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'Off' -Value ([byte[]](3, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8)) -PropertyType Binary -Force | Out-Null
        Assert-True (Get-WOStartupApprovedState -ApprovedKey $k -Name 'On') 'On'
        Assert-False (Get-WOStartupApprovedState -ApprovedKey $k -Name 'Off') 'Off'
        Assert-True (Get-WOStartupApprovedState -ApprovedKey $k -Name 'Missing') 'Sem valor = habilitado'
    }

    # ------------------------------------------------------------------ Utilitários
    & $add 'Utilitários' 'Lista de números com intervalos' {
        Assert-Equal @(1, 3, 5, 6, 7) (ConvertFrom-WONumberList -Text '1,3,5-7,99' -Max 10)
        Assert-Equal @(2, 3, 4) (ConvertFrom-WONumberList -Text '4-2' -Max 10)
    }
    & $add 'Utilitários' 'Mescla de DirectXUserGlobalSettings preserva opções existentes' {
        $m = [ordered]@{ VRROptimizeEnable = '0' }
        $m['SwapEffectUpgradeEnable'] = '1'
        Assert-Equal 'VRROptimizeEnable=0;SwapEffectUpgradeEnable=1;' (ConvertTo-WODirectXSettingsString $m)
    }
    & $add 'Utilitários' 'Limpeza só aceita áreas temporárias e nunca caches de shader ou pastas pessoais' {
        Assert-True (Test-WOCleanupPathSafe -Path (Join-Path $env:TEMP 'arquivo.tmp')) 'TEMP permitido'
        Assert-False (Test-WOCleanupPathSafe -Path (Join-Path $env:USERPROFILE 'Documents\x.txt')) 'Documentos bloqueado'
        Assert-False (Test-WOCleanupPathSafe -Path (Join-Path $env:TEMP '..\..\Documents\x.txt')) 'Travessia bloqueada'
        Assert-False (Test-WOCleanupPathSafe -Path (Join-Path $env:LOCALAPPDATA 'D3DSCache\x')) 'D3DSCache bloqueado'
        Assert-False (Test-WOCleanupPathSafe -Path (Join-Path $env:TEMP 'NVIDIA\DXCache\x')) 'Cache NVIDIA bloqueado'
    }
    & $add 'Utilitários' 'Estatísticas de latência: jitter e perda' {
        $s = Get-WOLatencyStats -Target 'x' -Samples @(10, 12, 10, 14) -Sent 5 -Lost 1
        Assert-Near 2.67 $s.JitterMs 0.01 'Jitter'
        Assert-Near 20 $s.LossPercent 0.001 'Perda'
        Assert-Near 11.5 $s.AvgMs 0.001 'Média'
        $z = Get-WOLatencyStats -Target 'x' -Samples @() -Sent 3 -Lost 3
        Assert-Near 100 $z.LossPercent 0.001 'Perda total'
    }
    & $add 'Utilitários' 'Percentis por interpolação linear' {
        Assert-Near 50.5 (Get-WOPercentile -SortedValues (1..100 | ForEach-Object { [double]$_ }) -Percentile 50) 0.001
        Assert-Near 99.01 (Get-WOPercentile -SortedValues (1..100 | ForEach-Object { [double]$_ }) -Percentile 99) 0.001
    }

    # ------------------------------------------------------------------ Benchmark
    & $add 'Benchmark' 'Métricas de frametime: FPS médio, 1%/0,1% lows e stutter' {
        $flat = [double[]](1..1000 | ForEach-Object { 10.0 })
        $m = Get-WOFrametimeMetrics -FrameTimes $flat -StutterFactor 2.5
        Assert-Near 100 $m.AvgFps 0.01 'FPS médio constante'
        Assert-Near 100 $m.Low1Fps 0.01 '1% low constante'
        Assert-Equal 0 $m.StutterCount
        $ft = New-Object System.Collections.Generic.List[double]
        for ($i = 0; $i -lt 990; $i++) { $ft.Add(10.0) }
        for ($i = 0; $i -lt 10; $i++) { $ft.Add(50.0) }
        $m2 = Get-WOFrametimeMetrics -FrameTimes $ft.ToArray() -StutterFactor 2.5
        Assert-Near (1000 / 10.4) $m2.AvgFps 0.01 'FPS médio com picos'
        Assert-Near 20 $m2.Low1Fps 0.01 '1% low = média dos 10 piores (50 ms)'
        Assert-Near 20 $m2.Low01Fps 0.01 '0,1% low'
        Assert-Equal 10 $m2.StutterCount 'Stutters'
        Assert-Near 50 $m2.FrametimeMaxMs 0.001 'Máximo'
        Assert-True ($null -eq (Get-WOFrametimeMetrics -FrameTimes @(1.0, 2.0))) 'Poucos quadros'
    }
    & $add 'Benchmark' 'Importa PresentMon 1.x (vários processos), PresentMon 2.x (GPUBusy) e CapFrameX JSON' {
        $dir = Join-Path $global:WO.Root 'captures'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $pm1 = Join-Path $dir 'pm1.csv'
        $lines = @('Application,ProcessID,SwapChainAddress,Runtime,SyncInterval,PresentFlags,Dropped,TimeInSeconds,MsBetweenPresents,MsBetweenDisplayChange')
        for ($i = 0; $i -lt 200; $i++) { $lines += "game.exe,100,0x1,DXGI,0,0,0,$($i * 0.016),16.667,16.667" }
        for ($i = 0; $i -lt 20; $i++) { $lines += "dwm.exe,200,0x2,DXGI,1,0,0,$($i * 0.016),33.3,33.3" }
        [IO.File]::WriteAllLines($pm1, $lines)
        $c1 = Import-WOFrametimeCapture -Path $pm1
        Assert-Equal 'game.exe' $c1.Application 'Processo com mais quadros'
        Assert-Equal 200 $c1.FrameTimes.Count
        $pm2 = Join-Path $dir 'pm2.csv'
        $lines = @('Application,ProcessID,SwapChainAddress,PresentRuntime,FrameTime,CPUBusy,GPUBusy,DisplayLatency')
        for ($i = 0; $i -lt 300; $i++) { $lines += "game.exe,100,0x1,DXGI,10.0,4.0,9.6,20.0" }
        [IO.File]::WriteAllLines($pm2, $lines)
        $c2 = Import-WOFrametimeCapture -Path $pm2
        $m2 = Get-WOFrametimeMetrics -FrameTimes $c2.FrameTimes -GpuBusy $c2.GpuBusy
        Assert-Equal 'GPU-bound' $m2.Bound 'Classificação GPU-bound'
        $lines = @('Application,ProcessID,SwapChainAddress,PresentRuntime,FrameTime,CPUBusy,GPUBusy,DisplayLatency')
        for ($i = 0; $i -lt 300; $i++) { $lines += "game.exe,100,0x1,DXGI,10.0,9.5,5.0,20.0" }
        [IO.File]::WriteAllLines($pm2, $lines)
        $m3 = Get-WOFrametimeMetrics -FrameTimes (Import-WOFrametimeCapture -Path $pm2).FrameTimes -GpuBusy (Import-WOFrametimeCapture -Path $pm2).GpuBusy
        Assert-Equal 'CPU/sistema-bound' $m3.Bound 'Classificação CPU-bound'
        $cfx = Join-Path $dir 'cfx.json'
        $obj = @{ Info = @{ ProcessName = 'game.exe' }; Runs = @(@{ CaptureData = @{ MsBetweenPresents = @(1..50 | ForEach-Object { 8.0 }) } }) }
        [IO.File]::WriteAllText($cfx, ($obj | ConvertTo-Json -Depth 6))
        $c3 = Import-WOFrametimeCapture -Path $cfx
        Assert-Equal 50 $c3.FrameTimes.Count 'CapFrameX'
        Assert-Near 125 (Get-WOFrametimeMetrics -FrameTimes $c3.FrameTimes).AvgFps 0.01 'FPS CapFrameX'
    }

    return $cases
}
