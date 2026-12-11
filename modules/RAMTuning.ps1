#requires -Version 5.1
<#
.SYNOPSIS
    RAM Tuning Engine: diagnóstico avançado, testes de estabilidade e avaliação de erros.

.DESCRIPTION
    Leitura via SMBIOS (Win32_PhysicalMemory): frequência nominal e configurada, tensão configurada
    (indicador de XMP/EXPO), canal (BankLabel/DeviceLocator), fabricante e part number.
    Timings detalhados exigem leitura do SPD via SMBus (driver de kernel): NÃO implementado por
    segurança; a latência CAS nominal do kit é deduzida do part number quando o padrão do fabricante
    é conhecido (sempre rotulada como "nominal do kit").
    Frequência, tensão e timings só são alterados na BIOS (instruções fornecidas).
#>

function Get-WORamChannel {
    param([string] $BankLabel, [string] $DeviceLocator)
    $t = "$BankLabel $DeviceLocator"
    if ($t -match 'CHANNEL\s*([A-H])\b') { return $Matches[1].ToUpper() }
    if ($t -match 'Channel([A-H])') { return $Matches[1].ToUpper() }
    if ($t -match 'DIMM[_ ]?([A-H])\d') { return $Matches[1].ToUpper() }
    if ($t -match '\b([A-H])[12]\b') { return $Matches[1].ToUpper() }
    return $null
}

function Get-WORamCasFromPartNumber {
    <# CL nominal do kit a partir do part number (padrões públicos dos fabricantes). $null se desconhecido. #>
    param([string] $PartNumber)
    $p = "$PartNumber".Trim().ToUpper()
    $patterns = @(
        @{ R = '^F[45]-\d{4}C(\d{2})'; V = 'G.Skill' },               # F4-3200C16D-16GVK / F5-6000J3038...
        @{ R = '^F5-\d{4}[A-Z](\d{2})'; V = 'G.Skill' },              # F5-6000J3038F16G -> 30
        @{ R = '^CM[A-Z0-9]+X[45]M\d[A-Z]\d{4}C(\d{2})'; V = 'Corsair' }, # CMK16GX4M2B3200C16
        @{ R = '^CM[A-Z0-9]+X5M\d[A-Z]\d{4}C(\d{2})'; V = 'Corsair' },
        @{ R = '^KF\d{3,4}C(\d{2})'; V = 'Kingston Fury' },            # KF432C16BB/8, KF560C36BBE
        @{ R = '^HX\d{3,4}C(\d{2})'; V = 'Kingston HyperX' },          # HX432C16FB3/8
        @{ R = '^BL\d+G\d{2}C(\d{2})'; V = 'Crucial Ballistix' },      # BL8G32C16U4B
        @{ R = '^TF[A-Z0-9]*\d{4}C(\d{2})'; V = 'TeamGroup' }          # TF3D416G3200HC16F -> HC16
    )
    foreach ($x in $patterns) { if ($p -match $x.R) { return [pscustomobject]@{ CL = [int]$Matches[1]; Source = "part number ($($x.V))" } } }
    if ($p -match 'HC(\d{2})') { return [pscustomobject]@{ CL = [int]$Matches[1]; Source = 'part number (sufixo HC)' } }
    return $null
}

function Get-WORamDetails {
    $mods = @(Get-WOCim -ClassName Win32_PhysicalMemory)
    $list = @()
    foreach ($m in $mods) {
        $type = switch ([int]$m.SMBIOSMemoryType) { 26 { 'DDR4' } 34 { 'DDR5' } 24 { 'DDR3' } 30 { 'LPDDR4' } 35 { 'LPDDR5' } default { "SMBIOS $($m.SMBIOSMemoryType)" } }
        $cas = Get-WORamCasFromPartNumber -PartNumber $m.PartNumber
        $list += [pscustomobject]@{
            Slot = $m.DeviceLocator; Bank = $m.BankLabel; Channel = Get-WORamChannel -BankLabel $m.BankLabel -DeviceLocator $m.DeviceLocator
            CapacityGB = [math]::Round([double]$m.Capacity / 1GB, 1); Type = $type; RatedMTs = $m.Speed; ConfiguredMTs = $m.ConfiguredClockSpeed
            ConfiguredVoltageMv = $m.ConfiguredVoltage; MinVoltageMv = $m.MinVoltage; MaxVoltageMv = $m.MaxVoltage
            Manufacturer = "$($m.Manufacturer)".Trim(); PartNumber = "$($m.PartNumber)".Trim(); FormFactor = $m.FormFactor
            NominalCL = if ($cas) { $cas.CL } else { $null }; CLSource = if ($cas) { $cas.Source } else { $null }
        }
    }
    return $list
}

function Get-WORamAnalysis {
    param([object[]] $Modules = @(Get-WORamDetails))
    $hw = Get-WOHardwareInfo
    $findings = @()
    $channels = @($Modules | Where-Object { $_.Channel } | Select-Object -ExpandProperty Channel -Unique)
    $mode = if ($Modules.Count -le 1) { 'Single Channel' } elseif ($channels.Count -ge 2) { 'Dual Channel (ou superior)' } elseif ($channels.Count -eq 1) { 'Single Channel (módulos no mesmo canal)' } else { 'Indeterminado (BankLabel sem canal)' }
    if ($mode -like 'Single*') { $findings += 'Memória em canal único: reduz largura de banda (até ~50%), afetando FPS mínimos e principalmente gráficos integrados.' }
    $type = ($Modules | Select-Object -First 1).Type
    $cfg = ($Modules | Measure-Object -Property ConfiguredMTs -Minimum).Minimum
    $volt = ($Modules | Measure-Object -Property ConfiguredVoltageMv -Maximum).Maximum
    $xmp = 'Indeterminado'
    if ($type -eq 'DDR4' -and $volt) { $xmp = if ($volt -gt 1200) { 'Provavelmente ATIVO (tensão acima de 1,20 V JEDEC)' } else { 'Provavelmente INATIVO (1,20 V JEDEC)' } }
    if ($type -eq 'DDR5' -and $volt) { $xmp = if ($volt -gt 1100) { 'Provavelmente ATIVO (tensão acima de 1,10 V JEDEC)' } else { 'Provavelmente INATIVO (1,10 V JEDEC)' } }
    if ($xmp -like '*INATIVO*' -and -not $hw.Chassis.IsLaptop) { $findings += "Perfil XMP/EXPO aparentemente desativado: memória a $cfg MT/s. Se o kit for de velocidade maior, ative-o na BIOS." }
    if (@($Modules | Select-Object -ExpandProperty PartNumber -Unique).Count -gt 1) { $findings += 'Módulos com part numbers diferentes (kits misturados): podem não atingir a velocidade nominal ou ficar instáveis.' }
    if (@($Modules | Where-Object { $_.ConfiguredMTs -lt $_.RatedMTs }).Count) { $findings += 'Algum módulo opera abaixo da velocidade máxima reportada pelo SPD.' }
    $total = ($Modules | Measure-Object -Property CapacityGB -Sum).Sum
    if ($total -lt 16) { $findings += "Capacidade total de $total GB: abaixo do recomendado para jogos atuais (16 GB)." }
    $cl = ($Modules | Where-Object { $_.NominalCL } | Select-Object -First 1).NominalCL
    $latency = if ($cl -and $cfg) { [math]::Round($cl * 2000 / $cfg, 2) } else { $null }
    if ($latency -and $latency -gt 12) { $findings += "Latência absoluta nominal de $latency ns (CL$cl a $cfg MT/s): acima da média para jogos (~10 ns)." }
    return [pscustomobject]@{ Mode = $mode; Channels = $channels; Type = $type; ConfiguredMTs = $cfg; VoltageMv = $volt; XmpExpo = $xmp; NominalCL = $cl; FirstWordNs = $latency; TotalGB = $total; Findings = $findings }
}

function Get-WORamCapabilities {
    param($Hardware = (Get-WOHardwareInfo))
    $c = 'RAM'; $caps = @()
    $caps += New-WOCapability $c '' 'Frequência, capacidade, canal, tensão' -Support 'READ ONLY' -Interface 'SMBIOS (Win32_PhysicalMemory)'
    $caps += New-WOCapability $c '' 'Latência CAS / timings' -Support 'EXTERNAL TOOL REQUIRED' -Interface 'CPU-Z / HWiNFO (resumo do sistema)' -Detail 'Leitura do SPD exige acesso SMBus por driver; CL nominal deduzido do part number quando possível.'
    $caps += New-WOCapability $c '' 'XMP / EXPO (ativar)' -Support $(if ($Hardware.Chassis.IsLaptop) { 'UNSUPPORTED' } else { 'BIOS REQUIRED' }) -Interface 'BIOS' -Detail $(if ($Hardware.Chassis.IsLaptop) { 'Notebooks geralmente não expõem perfis XMP/EXPO.' } else { 'Detecção indireta pela tensão configurada.' })
    $caps += New-WOCapability $c '' 'Frequência / timings / tensão (ajuste)' -Support $(if ($Hardware.Chassis.IsLaptop) { 'UNSUPPORTED' } else { 'BIOS REQUIRED' }) -Interface 'BIOS'
    $caps += New-WOCapability $c '' 'Teste de estabilidade (padrões, modo usuário)' -Support 'FULL SUPPORT' -Interface 'Kernel C# verificado (StressKernels)'
    $caps += New-WOCapability $c '' 'Diagnóstico de Memória do Windows' -Support 'FULL SUPPORT' -Interface 'mdsched.exe (requer reinício)'
    $caps += New-WOCapability $c '' 'Avaliação de erros (WHEA / diagnóstico)' -Support 'READ ONLY' -Interface 'Logs de eventos do Windows'
    return $caps
}

function Invoke-WORamPatternTest {
    <# Teste de padrões supervisionado pelo watchdog. Tamanho limitado a % da RAM disponível. #>
    param([int] $SizeMB, [int] $Passes = 2, [int] $MaxMinutes = 30)
    if (-not (Import-WONativeBridge -Name Stress)) { Write-WOStatus -Status ERROR -Message 'Kernel de teste indisponível.'; return $null }
    $limits = Get-WOHardwareLimits
    $availMB = [double](Get-WOCim -ClassName Win32_OperatingSystem).FreePhysicalMemory / 1KB
    $maxMB = [int]($availMB * [double]$limits.Stress.MemoryTestMaxPercentOfAvailable / 100)
    if ($SizeMB -le 0 -or $SizeMB -gt $maxMB) { $SizeMB = $maxMB }
    if ($SizeMB -lt 16) { Write-WOStatus -Status ERROR -Message 'Memória livre insuficiente para o teste.'; return $null }
    Write-WOStatus -Status INFO -Message ("Testando {0} MB em {1} passo(s) (limite: {2}% da RAM livre)." -f $SizeMB, $Passes, $limits.Stress.MemoryTestMaxPercentOfAvailable) -NoRecord
    $run = New-Object WOWin32.Stress.MemoryTestRun
    $run.Start($SizeMB, $Passes)
    $res = Watch-WOWorkload -Activity 'Teste de RAM' -DurationSec ($MaxMinutes * 60) -Workload @{
        IsRunning = { $run.Running }; Stop = { $run.Stop() }; Errors = { $run.Errors }
        Status = { "{0} | verificado {1}" -f $run.Phase, (Format-WOBytes $run.BytesVerified) }
    }
    $out = [ordered]@{ Type = 'RamPatternTest'; Time = (Get-Date).ToString('o'); SizeMB = $SizeMB; PassesRequested = $Passes; PassesDone = $run.PassesDone; Errors = $run.Errors; BytesVerified = $run.BytesVerified; Aborted = $res.Aborted; Reason = $res.Reason; DurationSec = $res.DurationSec; LastError = $run.LastError }
    if ($run.LastError) { Write-WOStatus -Status ERROR -Message $run.LastError }
    elseif ($run.Errors -gt 0) { Write-WOStatus -Status ERROR -Message "$($run.Errors) erro(s) de memória detectado(s): a configuração atual da RAM NÃO é estável (verifique XMP/EXPO, tensões e timings na BIOS)." }
    elseif ($res.Aborted) { Write-WOStatus -Status WARNING -Message "Teste interrompido: $($res.Reason)" }
    else { Write-WOStatus -Status SUCCESS -Message ("Nenhum erro em {0} passo(s) ({1} verificados). Um teste curto não garante estabilidade definitiva." -f $run.PassesDone, (Format-WOBytes $run.BytesVerified)) }
    Save-WOBenchmarkResult -Result $out | Out-Null
    return [pscustomobject]$out
}

function Get-WOMemoryDiagnosticResults {
    $out = @()
    try {
        foreach ($e in Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-MemoryDiagnostics-Results' } -MaxEvents 10 -ErrorAction Stop) {
            $out += [pscustomobject]@{ Time = $e.TimeCreated; Id = $e.Id; Message = (($e.Message -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First 2) -join ' ' }
        }
    } catch { }
    return $out
}

function Show-WORamTuningMenu {
    Write-WOHeader 'RAM Tuning'
    $mods = @(Get-WORamDetails)
    foreach ($m in $mods) {
        Write-WOSection "$($m.Slot) ($($m.Bank))"
        Write-WOKeyValue 'Capacidade / tipo' ("{0} GB {1}" -f $m.CapacityGB, $m.Type)
        Write-WOKeyValue 'Canal' $(if ($m.Channel) { $m.Channel } else { 'não informado pelo SMBIOS' })
        Write-WOKeyValue 'Velocidade nominal / efetiva' ("{0} / {1} MT/s" -f $m.RatedMTs, $m.ConfiguredMTs)
        Write-WOKeyValue 'Tensão configurada (mín/máx)' ("{0} mV ({1}/{2})" -f (Format-WOSensor $m.ConfiguredVoltageMv), $m.MinVoltageMv, $m.MaxVoltageMv)
        Write-WOKeyValue 'Fabricante / part number' ("{0} / {1}" -f $m.Manufacturer, $m.PartNumber)
        Write-WOKeyValue 'CL nominal do kit' $(if ($m.NominalCL) { "CL$($m.NominalCL) ($($m.CLSource))" } else { 'N/A (use CPU-Z/HWiNFO para timings reais)' })
    }
    $a = Get-WORamAnalysis -Modules $mods
    Write-WOSection 'Análise'
    Write-WOKeyValue 'Modo de canal' $a.Mode -Color $(if ($a.Mode -like 'Single*') { 'Yellow' } else { 'Green' })
    Write-WOKeyValue 'XMP / EXPO' $a.XmpExpo
    Write-WOKeyValue 'Latência do 1º acesso (nominal)' $(if ($a.FirstWordNs) { "$($a.FirstWordNs) ns" } else { 'N/A' })
    foreach ($f in $a.Findings) { Write-WOStatus -Status WARNING -Message $f -NoRecord }
    $whea = @(Get-WOStabilityEvents -Since (Get-Date).AddDays(-30) | Where-Object { $_.Category -like 'WHEA*' })
    Write-WOKeyValue 'Eventos WHEA (30 dias)' $whea.Count -Color $(if ($whea.Count) { 'Yellow' } else { 'Green' })
    $diag = @(Get-WOMemoryDiagnosticResults)
    Write-WOKeyValue 'Último Diagnóstico de Memória' $(if ($diag) { "$($diag[0].Time): $($diag[0].Message)" } else { 'nenhum registro' })
    Add-WORamBiosNotes -Analysis $a
    Show-WOManualNotes
    while ($true) {
        Write-Host ''
        Write-Host '  [1] Teste de padrões (modo usuário, com watchdog)   [2] Agendar Diagnóstico de Memória do Windows (reinício)' -ForegroundColor Gray
        Write-Host '  [0] Voltar' -ForegroundColor Gray
        switch (Read-WOInput -Prompt 'Escolha:') {
            '1' {
                if (-not (Confirm-WOHardwareRisk)) { break }
                $s = Read-WOInput -Prompt 'Tamanho em MB (ENTER = máximo seguro):'
                $p = Read-WOInput -Prompt 'Passos (ENTER = 2):'
                [void](Invoke-WORamPatternTest -SizeMB $(if ($s -match '^\d+$') { [int]$s } else { 0 }) -Passes $(if ($p -match '^\d+$') { [int]$p } else { 2 }))
            }
            '2' { if (Confirm-WOAction -Message 'Abrir o Diagnóstico de Memória do Windows (você escolherá reiniciar agora ou na próxima inicialização)?') { Start-Process -FilePath "$env:SystemRoot\System32\mdsched.exe" } }
            default { return }
        }
        Wait-WOKey
    }
}

function Add-WORamBiosNotes {
    param($Analysis)
    $hw = Get-WOHardwareInfo
    if ($hw.Chassis.IsLaptop) { Add-WOManualNote -Area 'RAM (notebook)' -Text 'Notebooks normalmente não permitem ajustar frequência/timings da RAM. Se houver slot livre, um segundo módulo idêntico ativa dual channel.'; return }
    if ($hw.CPU.Vendor -eq 'AMD') {
        Add-WOManualNote -Area 'BIOS - RAM AMD' -Text 'Ative EXPO (DDR5) ou DOCP/A-XMP (DDR4). AM5: 6000 MT/s com FCLK 2000 MHz e UCLK=MEMCLK (1:1) é o ponto ideal; AM4: 3600 MT/s com FCLK 1800 MHz (1:1).'
        Add-WOManualNote -Area 'BIOS - RAM AMD' -Text 'AM5: com "Memory Context Restore" ativado o boot fica mais rápido; se houver instabilidade, desative-o antes de mexer em tensões.'
    } else {
        Add-WOManualNote -Area 'BIOS - RAM Intel' -Text 'Ative XMP (Extreme Memory Profile) / "Ai Overclock Tuner = XMP I". DDR4: prefira Gear 1. DDR5 em 12ª-14ª geração: Gear 2 é o padrão.'
    }
    Add-WOManualNote -Area 'BIOS - RAM' -Text 'Após ativar XMP/EXPO, rode [20] > teste de padrões e um teste longo (TestMem5/MemTest86). Se houver erros, volte ao perfil JEDEC ou reduza um degrau de frequência.'
    if ($Analysis -and $Analysis.Mode -like 'Single*') { Add-WOManualNote -Area 'RAM' -Text 'Para dual channel, use dois módulos idênticos nos slots indicados no manual (geralmente A2 e B2).' }
}
