#requires -Version 5.1
<#
.SYNOPSIS
    Casos de teste NÃO destrutivos do motor de hardware. Nenhum overclock, undervolt, alteração de
    ventoinha ou carga real é aplicado: a lógica é testada com amostras/backends simulados, kernels
    rodam por frações de segundo e alterações usam simulação (DryRun) ou a chave de teste em HKCU.
#>

function New-WOMockSample {
    param($CpuTemp = 60, $GpuTemp = 65, $GpuPower = 200, $GpuLimit = 250, $Hotspot = $null, $Vram = $null)
    return [pscustomobject]@{
        Cpu = [pscustomobject]@{ TempC = $CpuTemp; Limited = $false; PerfLimitPct = 100; LimitFlags = 0 }
        Gpus = @([pscustomobject]@{ Name = 'GPU de teste'; TempC = $GpuTemp; HotspotC = $Hotspot; VramTempC = $Vram; PowerW = $GpuPower; PowerLimitW = $GpuLimit; ThermalThrottle = $false; PowerThrottle = $false })
    }
}

function Get-WOHardwareTestCases {
    $cases = New-Object System.Collections.ArrayList
    $add = { param($g, $n, $t) [void]$cases.Add(@{ Group = $g; Name = $n; Test = $t }) }

    & $add 'Hardware: segurança' 'Arquivos do motor de hardware existem' {
        foreach ($p in 'RestoreHardwareDefaults.bat', 'modules\HardwareMonitor.ps1', 'modules\GPUOverclock.ps1', 'modules\CPUOverclock.ps1', 'modules\RAMTuning.ps1', 'modules\Undervolt.ps1',
            'modules\FanControl.ps1', 'modules\PowerControl.ps1', 'modules\AutoTuning.ps1', 'modules\StressTest.ps1', 'modules\GameProfiles.ps1', 'modules\HardwareSafety.ps1',
            'modules\Watchdog.ps1', 'native\NVIDIA\NvmlBridge.cs', 'native\AMD\AdlBridge.cs', 'native\Common\HwInfoReader.cs', 'native\Common\StressKernels.cs', 'native\Intel\README.md',
            'config\hardware-limits.json', 'config\stress-tools.json') {
            Assert-True (Test-Path -LiteralPath (Join-Path $global:WOTestProjectRoot $p)) "Ausente: $p"
        }
        foreach ($d in 'profiles', 'benchmarks', 'native\NVIDIA', 'native\AMD', 'native\Intel') { Assert-True (Test-Path -LiteralPath (Join-Path $global:WOTestProjectRoot $d) -PathType Container) "Pasta ausente: $d" }
    }
    & $add 'Hardware: segurança' 'Pontes nativas não acessam hardware diretamente, não instalam drivers e não alteram tensão' {
        $forbidden = 'DeviceIoControl', '\\\\.\\', '\\.\', 'WinRing0', 'InpOut', 'RwDrv', 'PhysicalMemory', 'ReadMsr', 'WriteMsr', 'Rdmsr', 'Wrmsr', 'SetVoltage', 'VoltageOffsetSet', 'CreateService', 'OpenSCManager'
        foreach ($f in Get-ChildItem -Path (Join-Path $global:WOTestProjectRoot 'native') -Recurse -Filter *.cs) {
            $code = (Get-Content -LiteralPath $f.FullName | Where-Object { $_ -notmatch '^\s*//' }) -join "`n"
            foreach ($w in $forbidden) { Assert-False ($code.Contains($w)) "Termo proibido '$w' em $($f.Name)" }
        }
        $tokensText = foreach ($f in Get-ChildItem -Path (Join-Path $global:WOTestProjectRoot 'modules') -Filter *.ps1) {
            $tok = $null; $err = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tok, [ref]$err)
            ($tok | Where-Object { $_.Kind -ne 'Comment' } | ForEach-Object { $_.Text }) -join ' '
        }
        foreach ($w in 'WinRing0', 'InpOut', 'sc.exe create', 'New-Service', 'pnputil', 'bcdedit') { Assert-False (($tokensText -join ' ') -match [regex]::Escape($w)) "Termo proibido '$w' nos módulos" }
    }
    & $add 'Hardware: segurança' 'Pontes nativas compilam e degradam com segurança sem o driver correspondente' {
        foreach ($b in 'NVML', 'ADL', 'HWiNFO', 'Stress') { Assert-True (Import-WONativeBridge -Name $b) "Ponte $b não compilou" }
        $null = [WOWin32.NVIDIA.Nvml]::Init()   # sem GPU NVIDIA: retorna $false, sem exceção
        if ([WOWin32.AMD.Adl]::IsAvailable()) { $null = [WOWin32.AMD.Adl]::GetAdapters() }
        $null = [WOWin32.HWiNFO.SharedMemory]::IsAvailable()
        $null = @(Get-WOGpuTuningDevices -Refresh)
    }
    & $add 'Hardware: segurança' 'Matriz de compatibilidade usa somente as 5 classificações' {
        $caps = @(Get-WOHardwareCompatibility)
        Assert-True ($caps.Count -ge 10) 'Matriz muito pequena'
        foreach ($c in $caps) { Assert-True ($c.Support -in 'FULL SUPPORT', 'READ ONLY', 'EXTERNAL TOOL REQUIRED', 'BIOS REQUIRED', 'UNSUPPORTED') "Classificação inválida: $($c.Support)" }
    }
    & $add 'Hardware: segurança' 'Ajustes de CPU em simulação não alteram o plano de energia' {
        $before = Get-WOCpuPowerState
        $prev = $global:WO.DryRun; $global:WO.DryRun = $true
        try {
            Assert-True ((Set-WOCpuBoostMode -Mode 3) -in 'Simulated', 'Unchanged') 'Boost'
            Assert-True ((Set-WOCpuMaxFrequency -MHz 2000) -in 'Simulated', 'Unchanged') 'Frequência'
        } finally { $global:WO.DryRun = $prev }
        $after = Get-WOCpuPowerState
        Assert-Equal $before.BoostModeAC $after.BoostModeAC 'Boost inalterado'
        Assert-Equal $before.MaxFrequencyAC $after.MaxFrequencyAC 'Frequência inalterada'
        Assert-Throws { Set-WOCpuMaxFrequency -MHz 300 } 'Deveria recusar frequência baixa demais'
    }

    & $add 'Hardware: watchdog' 'Watchdog interrompe por temperatura, energia e sensor ausente; aceita amostra normal' {
        $l = Get-WOHardwareLimits
        Assert-True (Test-WOWatchdogSample -Sample (New-WOMockSample) -Limits $l).Ok 'Normal'
        Assert-True (Test-WOWatchdogSample -Sample (New-WOMockSample -CpuTemp ([double]$l.CpuAbortC)) -Limits $l).Abort 'CPU no limite'
        Assert-True (Test-WOWatchdogSample -Sample (New-WOMockSample -GpuTemp ([double]$l.GpuAbortC + 1)) -Limits $l).Abort 'GPU acima'
        Assert-True (Test-WOWatchdogSample -Sample (New-WOMockSample -Hotspot ([double]$l.GpuHotspotAbortC)) -Limits $l).Abort 'Hotspot'
        Assert-True (Test-WOWatchdogSample -Sample (New-WOMockSample -GpuPower 300 -GpuLimit 250) -Limits $l).Abort 'Energia acima do limite'
        $warn = Test-WOWatchdogSample -Sample (New-WOMockSample -CpuTemp ([double]$l.CpuWarnC)) -Limits $l
        Assert-True ($warn.Ok -and $warn.Messages.Count -ge 1) 'Aviso sem abortar'
        $miss = Test-WOWatchdogSample -Sample (New-WOMockSample -CpuTemp $null) -Limits $l -RequiredSensors @('CpuTemp')
        Assert-True ($miss.Abort -and ($miss.Reasons -contains 'Missing:CpuTemp')) 'Sensor obrigatório ausente'
    }
    & $add 'Hardware: watchdog' 'Leitura de eventos de instabilidade e amostra de sensores não falham (somente leitura)' {
        $null = @(Get-WOStabilityEvents -Since (Get-Date).AddDays(-2))
        $s = Get-WOSensorSample
        Assert-True ($null -ne $s.Cpu) 'Amostra de CPU'
        foreach ($p in 'UsagePct', 'EffectiveMHz', 'TempC', 'PowerW') { Assert-True ($null -eq $s.Cpu.$p -or $s.Cpu.$p -is [ValueType]) "CPU.$p deve ser número ou N/A" }
        $flat = ConvertTo-WOFlatSample -Sample $s
        Assert-True ($flat.PSObject.Properties.Name -contains 'CpuTempC') 'Exportação achatada'
    }

    & $add 'Hardware: ventoinhas' 'Curvas: validação, interpolação, histerese e failsafe' {
        foreach ($c in Get-WOBuiltInFanCurves) { Assert-Equal 0 @(Test-WOFanCurve -Curve $c).Count "Curva embutida '$($c.Name)' inválida" }
        $bad1 = [pscustomobject]@{ Name = 'x'; HysteresisC = 3; Points = @(@{ TempC = 40; Percent = 60 }, @{ TempC = 60; Percent = 50 }, @{ TempC = 80; Percent = 100 }) }
        $bad2 = [pscustomobject]@{ Name = 'x'; HysteresisC = 3; Points = @(@{ TempC = 40; Percent = 10 }, @{ TempC = 80; Percent = 100 }) }
        $bad3 = [pscustomobject]@{ Name = 'x'; HysteresisC = 3; Points = @(@{ TempC = 40; Percent = 30 }, @{ TempC = 95; Percent = 100 }) }
        foreach ($b in $bad1, $bad2, $bad3) { Assert-True (@(Test-WOFanCurve -Curve $b).Count -gt 0) 'Curva inválida aceita' }
        $c = [pscustomobject]@{ Name = 't'; HysteresisC = 4; Points = @(@{ TempC = 40; Percent = 30 }, @{ TempC = 60; Percent = 50 }, @{ TempC = 80; Percent = 100 }) }
        Assert-Equal 30 (Get-WOFanCurvePercent -Curve $c -TempC 20)
        Assert-Equal 40 (Get-WOFanCurvePercent -Curve $c -TempC 50)
        Assert-Equal 100 (Get-WOFanCurvePercent -Curve $c -TempC 95)
        Assert-Equal 50 (Get-WOFanCurveTarget -Curve $c -TempC 58 -CurrentPercent 50) 'Histerese segura a rotação ao esfriar pouco'
        Assert-Equal 40 (Get-WOFanCurveTarget -Curve $c -TempC 46 -CurrentPercent 50) 'Reduz após cair além da histerese'
        Assert-Equal 100 (Get-WOFanCurveTarget -Curve $c -TempC 86 -CurrentPercent 30 -FailsafeC 85) 'Failsafe'
    }

    & $add 'Hardware: scanner' 'Decisão por passo: aceitar, rejeitar (instável/regressão/perda) e abortar (limite/sensor)' {
        Assert-Equal 'Accept' (Get-WOTuningDecision -Result @{ Stable = $true; Score = 101 } -LastGoodScore 100)
        Assert-Equal 'Reject' (Get-WOTuningDecision -Result @{ Stable = $false; Score = 110 } -LastGoodScore 100)
        Assert-Equal 'Reject' (Get-WOTuningDecision -Result @{ Stable = $true; Score = 97 } -LastGoodScore 100 -Tolerance 0.01) 'Regressão de desempenho'
        Assert-Equal 'Abort' (Get-WOTuningDecision -Result @{ Stable = $false; AbortKind = 'Limit' } -LastGoodScore 100)
        Assert-Equal 'Abort' (Get-WOTuningDecision -Result @{ Stable = $false; AbortKind = 'Sensor' } -LastGoodScore 100)
        Assert-Equal 'Accept' (Get-WOTuningDecision -Result @{ Stable = $true; Score = 98 } -LastGoodScore 99 -BaselineScore 100 -Direction Down -MaxLossRatio 0.03)
        Assert-Equal 'Reject' (Get-WOTuningDecision -Result @{ Stable = $true; Score = 96 } -LastGoodScore 99 -BaselineScore 100 -Direction Down -MaxLossRatio 0.03) 'Perda acima de 3%'
    }
    & $add 'Hardware: scanner' 'Busca incremental (backend simulado): para na instabilidade, aplica margem, valida e reverte' {
        $global:WOTestApplied = New-Object System.Collections.ArrayList
        $apply = { param($v) [void]$global:WOTestApplied.Add([int]$v) }
        $measure = { param($v, $sec) if ([int]$v -ge 60) { @{ Stable = $false; Score = $null; Reason = 'travamento simulado' } } else { @{ Stable = $true; Score = 100 + [int]$v / 15; MaxTempC = 70 } } }
        $r = Invoke-WOIncrementalSearch -Name 't' -Start 0 -Step 15 -Limit 150 -ApplyValue $apply -Measure $measure -StepSeconds 1 -ValidationSeconds 1 -MarginSteps 1 -Quiet
        Assert-True $r.Validated 'Deveria validar'
        Assert-Equal 30 $r.Final 'Último aprovado (45) menos 1 passo de margem'
        Assert-Equal 30 $global:WOTestApplied[$global:WOTestApplied.Count - 1] 'Valor final aplicado'
        Assert-True ($global:WOTestApplied -contains 60) 'Passo instável foi testado'
        Assert-Near ((102 - 100) / 100) $r.GainRatio 0.0001 'Ganho medido (não estimado)'
        # Limite térmico: interrompe imediatamente e volta ao valor ORIGINAL, sem validar nada
        $global:WOTestApplied.Clear()
        $hot = { param($v, $sec) if ([int]$v -ge 30) { @{ Stable = $false; AbortKind = 'Limit'; Reason = 'GPU a 90 °C' } } else { @{ Stable = $true; Score = 100 } } }
        $r2 = Invoke-WOIncrementalSearch -Name 't' -Start 0 -Step 15 -Limit 150 -ApplyValue $apply -Measure $hot -StepSeconds 1 -ValidationSeconds 1 -MarginSteps 1 -Quiet
        Assert-Equal 'Aborted' $r2.Status
        Assert-False ($global:WOTestApplied | Where-Object { $_ -gt 30 }) 'Nunca passa do ponto que atingiu o limite'
        Assert-Equal 0 $global:WOTestApplied[$global:WOTestApplied.Count - 1] 'Termina no valor seguro'
        # Linha de base instável: cancela sem alterar nada além do valor inicial
        $r3 = Invoke-WOIncrementalSearch -Name 't' -Start 0 -Step 15 -Limit 150 -ApplyValue $apply -Measure { param($v, $s) @{ Stable = $false; Reason = 'x' } } -StepSeconds 1 -ValidationSeconds 1 -Quiet
        Assert-Equal 'BaselineFailed' $r3.Status
        # Undervolt (direção Down) com perda máxima de 3%
        $uv = { param($v, $sec) @{ Stable = $true; Score = 100 - (2000 - [int]$v) / 100; MaxTempC = 60 } }
        $r4 = Invoke-WOIncrementalSearch -Name 'uv' -Start 2000 -Step 100 -Limit 1200 -Direction Down -MaxLossRatio 0.03 -ApplyValue $apply -Measure $uv -StepSeconds 1 -ValidationSeconds 1 -MarginSteps 0 -Quiet
        Assert-Equal 1700 $r4.Final 'Menor limite com perda <= 3%'
    }

    & $add 'Hardware: RAM' 'Canal, CL do part number e análise de XMP/EXPO e dual channel' {
        Assert-Equal 'B' (Get-WORamChannel -BankLabel 'P0 CHANNEL B' -DeviceLocator 'DIMM 0')
        Assert-Equal 'A' (Get-WORamChannel -BankLabel 'BANK 0' -DeviceLocator 'ChannelA-DIMM0')
        Assert-Equal 'B' (Get-WORamChannel -BankLabel '' -DeviceLocator 'DIMM_B1')
        Assert-True ($null -eq (Get-WORamChannel -BankLabel 'BANK 0' -DeviceLocator 'DIMM 0')) 'Sem canal'
        Assert-Equal 16 (Get-WORamCasFromPartNumber 'F4-3200C16D-16GVK').CL
        Assert-Equal 16 (Get-WORamCasFromPartNumber 'CMK16GX4M2B3200C16').CL
        Assert-Equal 16 (Get-WORamCasFromPartNumber 'KF432C16BB/8').CL
        Assert-Equal 36 (Get-WORamCasFromPartNumber 'KF560C36BBE-16').CL
        Assert-True ($null -eq (Get-WORamCasFromPartNumber 'NMSO416E82-3200E')) 'Part number sem padrão conhecido'
        $mk = { param($ch, $mv, $pn) [pscustomobject]@{ Channel = $ch; Type = 'DDR4'; ConfiguredMTs = 3200; RatedMTs = 3200; ConfiguredVoltageMv = $mv; PartNumber = $pn; CapacityGB = 8; NominalCL = 16 } }
        $single = Get-WORamAnalysis -Modules @((& $mk 'B' 1200 'X'))
        Assert-True ($single.Mode -like 'Single*') 'Single channel'
        Assert-True ($single.XmpExpo -like '*INATIVO*') 'JEDEC 1,20 V'
        $dual = Get-WORamAnalysis -Modules @((& $mk 'A' 1350 'X'), (& $mk 'B' 1350 'X'))
        Assert-True ($dual.Mode -like 'Dual*') 'Dual channel'
        Assert-True ($dual.XmpExpo -like '*ATIVO*' -and $dual.XmpExpo -notlike '*INATIVO*') 'XMP ativo'
        Assert-Near 10 $dual.FirstWordNs 0.01 'CL16 a 3200 = 10 ns'
    }

    & $add 'Hardware: perfis' 'Perfis embutidos, validação de configurações, autorização automática e importação' {
        $names = @(Get-WOHardwareProfiles | ForEach-Object { $_.Name })
        foreach ($n in 'STOCK', 'ECO', 'SILENT', 'GAMING', 'PERFORMANCE', 'COMPETITIVE', 'MAX PERFORMANCE') { Assert-True ($names -contains $n) "Perfil $n ausente" }
        Assert-False (Get-WOHardwareProfile -Name 'MAX PERFORMANCE').Available 'MAX PERFORMANCE exige resultado validado'
        Assert-Equal 0 @(Test-WOProfileSettings -Settings @{ CpuBoostMode = 3; GpuPowerLimitPercent = 'Max'; GpuFanCurve = 'Auto' }).Count
        Assert-True (@(Test-WOProfileSettings -Settings @{ Voltage = 1.4 }).Count -gt 0) 'Chave desconhecida (tensão) recusada'
        Assert-True (@(Test-WOProfileSettings -Settings @{ CpuBoostMode = 9 }).Count -gt 0) 'Faixa inválida'
        $ok = [pscustomobject]@{ Available = $true; Unstable = $false; HasOverclock = $true; Validated = $true }
        Assert-True ($null -eq (Test-WOGameProfileAllowed -Entry @{ Authorized = $true } -HwProfile $ok)) 'Autorizado e validado'
        Assert-True ([bool](Test-WOGameProfileAllowed -Entry @{ Authorized = $false } -HwProfile $ok)) 'Não autorizado'
        Assert-True ([bool](Test-WOGameProfileAllowed -Entry @{ Authorized = $true } -HwProfile ([pscustomobject]@{ Available = $true; Unstable = $false; HasOverclock = $true; Validated = $false }))) 'OC não validado'
        Assert-True ([bool](Test-WOGameProfileAllowed -Entry @{ Authorized = $true } -HwProfile ([pscustomobject]@{ Available = $true; Unstable = $true; HasOverclock = $false; Validated = $true }))) 'Instável'
        $cfg = @{ Games = @(@{ Exe = 'cs2.exe'; Profile = 'COMPETITIVE'; Authorized = $true }) }
        Assert-Equal 'cs2.exe' (Find-WORunningGame -Config $cfg -Running @('explorer', 'cs2')).Exe
        Assert-True ($null -eq (Find-WORunningGame -Config $cfg -Running @('explorer'))) 'Jogo fechado'
        $file = Join-Path $global:WO.Root 'perfil_export.json'
        Export-WOHardwareProfile -Name 'ECO' -Path $file
        $n = Import-WOHardwareProfile -Path $file
        $imp = Get-WOHardwareProfile -Name $n
        Assert-True ($imp -and $imp.Kind -eq 'Custom' -and -not $imp.Validated) 'Importado como CUSTOM não validado'
        [IO.File]::WriteAllText($file, '{"Format":"outro"}')
        Assert-Throws { Import-WOHardwareProfile -Path $file } 'Arquivo inválido recusado'
    }
    & $add 'Hardware: perfis' 'Recuperação após reinício: estado experimental pendente é tratado sem aplicar nada' {
        Set-WOHardwareState -Status Experimental -Description 'teste de recuperação'
        $s = Get-WOHardwareState; $s['Pid'] = 999999; $s['Time'] = (Get-Date).AddDays(-30).ToString('o')
        Write-WOJsonFile -Path (Get-WOHardwareStatePath) -Object $s
        Test-WOHardwareRecovery *> $null   # não interativo: a confirmação é negada
        Assert-Equal 'Stock' (Get-WOHardwareState).Status 'Estado marcado como tratado'
    }
    & $add 'Hardware: perfis' 'Rollback de hardware usa o ponto de extensão Restore-WOHwEntry_<Tipo>' {
        $global:WOTestRestored = $false
        function global:Restore-WOHwEntry_TestHw { param($Entry) $global:WOTestRestored = ($Entry.Data.Value -eq 42); 'Restored' }
        Assert-True (Start-WOBackupSession -Reason 'teste hw' -Category Hardware -SkipRestorePoint -SkipBaseline) 'Sessão'
        $path = $global:WO.Session.Path
        $e = Add-WOJournalEntry -Type 'TestHw' -Data @{ Value = 42; Label = 'teste' }
        Complete-WOJournalEntry -Entry $e
        Stop-WOBackupSession
        Assert-True (@(Get-WOHardwareSessions | Where-Object { $_.Path -eq $path }).Count -eq 1) 'Sessão categorizada como Hardware'
        Restore-WOSession -SessionPath $path
        Assert-True $global:WOTestRestored 'Reversão específica chamada'
        Remove-Item function:\Restore-WOHwEntry_TestHw -ErrorAction SilentlyContinue
    }

    & $add 'Hardware: testes de carga' 'Kernels verificados: CPU e RAM sem erros em execução curta' {
        $c = [WOWin32.Stress.CpuStressRun]::RunFor(1, 250)
        Assert-True ($c[0] -gt 0) 'Operações executadas'
        Assert-Equal 0 $c[1] 'Sem erros de cálculo'
        $m = [WOWin32.Stress.MemoryTestRun]::RunSync(8, 1)
        Assert-Equal 0 $m[0] 'Sem erros de memória'
        Assert-Equal (4 * 8MB) $m[1] '4 padrões x 8 MB verificados'
    }
    & $add 'Hardware: testes de carga' 'Ferramentas externas: configuração válida e resolução de caminhos sem executar nada' {
        $t = @(Get-WOExternalTools)
        foreach ($n in 'PresentMon', 'FurMark', 'OCCT', 'Prime95', 'Cinebench', 'Superposition', 'CapFrameX') { Assert-True (@($t | Where-Object { $_.Name -eq $n }).Count -eq 1) "Ferramenta $n ausente" }
        foreach ($x in $t) { Assert-True ($null -eq $x.Path -or (Test-Path -LiteralPath $x.Path)) "Caminho resolvido inexistente: $($x.Path)" }
        Assert-Throws { Set-WOExternalToolPath -Name 'FurMark' -Path 'C:\nao\existe.exe' } 'Caminho inválido recusado'
    }

    & $add 'Interface' 'Tabela de opções: 30 opções únicas (01-30) com descrição e ações que existem' {
        $items = @(Get-WOMenuItems)
        Assert-Equal 30 $items.Count 'Quantidade de opções'
        Assert-Equal (1..30 | ForEach-Object { '{0:D2}' -f $_ }) @($items | ForEach-Object { $_.Key } | Sort-Object) 'Chaves 01-30 sem lacunas nem duplicatas'
        $mainText = [IO.File]::ReadAllText((Join-Path $global:WOTestProjectRoot 'Main.ps1'))
        foreach ($it in $items) {
            Assert-True ($it.Help.Length -ge 20) "Opção $($it.Key) sem descrição"
            $cmds = $it.Action.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ }
            foreach ($c in $cmds) { Assert-True ((Get-Command $c -ErrorAction SilentlyContinue) -or $mainText -match "function $([regex]::Escape($c)) \{") "Opção $($it.Key) chama '$c', que não existe" }
        }
    }
    & $add 'Interface' 'Layout da tela cabe em 120x30, navegação lateral e ajuste de texto' {
        $layout = Get-WOTuiRows -Items @(Get-WOMenuItems)
        Assert-Equal 30 $layout.Nav.Count 'Ordem de navegação'
        Assert-True ((Get-WOTuiRequiredHeight $layout) -le 30) "Altura necessária $(Get-WOTuiRequiredHeight $layout) > 30"
        $first = $layout.Nav | Where-Object { $_.Key -eq '01' }
        Assert-Equal '17' (Find-WOTuiNeighbor -Layout $layout -Selected $first).Key 'Seta para a direita a partir de 01'
        Assert-Equal '01' (Find-WOTuiNeighbor -Layout $layout -Selected ($layout.Nav | Where-Object { $_.Key -eq '17' })).Key 'Seta para a esquerda a partir de 17'
        Assert-Equal 'abc   ' (Get-WOFitText 'abc' 6)
        Assert-Equal 6 (Get-WOFitText 'abcdefghij' 6).Length 'Texto longo truncado na largura'
        Assert-True ((Get-WOFitText 'abcdefghij' 6).EndsWith([string][char]0x2026)) 'Reticências'
    }
    & $add 'Interface' 'Sem console interativo a tela recua para o menu clássico' {
        Assert-False (Test-WOTuiSupported -Layout (Get-WOTuiRows -Items @(Get-WOMenuItems))) 'Testes rodam com saída redirecionada e não interativos'
    }

    return $cases
}
