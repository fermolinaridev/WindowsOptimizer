#requires -Version 5.1
<#
.SYNOPSIS
    Diagnóstico e otimização de rede com foco em latência e consistência.

.DESCRIPTION
    Diagnóstico: latência, jitter e perda de pacotes (gateway e destinos públicos), resolução DNS,
    configurações TCP/IP, RSS, offloads, QoS, gerenciamento de energia e propriedades avançadas do
    adaptador ativo, além de gargalos prováveis (Wi-Fi fraco, link negociado abaixo da capacidade, VPN).

    Política de alterações: apenas ajustes justificados e reversíveis. NÃO altera MTU, algoritmo de
    Nagle (TcpAckFrequency/TCPNoDelay), NetworkThrottlingIndex, offloads, nem cria limites de QoS
    "de 20%": são recomendações de tutoriais sem efeito ou com efeito negativo nos Windows atuais.
    Adaptadores VPN/virtuais nunca são alterados.
#>

function Invoke-WOPingTest {
    <# Ping ICMP com estatísticas. Jitter = média das diferenças absolutas entre RTTs consecutivos (RFC 3550, simplificado). #>
    param([Parameter(Mandatory)] [string] $Target, [int] $Count = 30, [int] $TimeoutMs = 1000, [int] $IntervalMs = 200)
    $ping = New-Object System.Net.NetworkInformation.Ping
    $rtts = New-Object System.Collections.Generic.List[double]
    $lost = 0
    try {
        for ($i = 0; $i -lt $Count; $i++) {
            try {
                $r = $ping.Send($Target, $TimeoutMs)
                if ($r.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) { $rtts.Add([double]$r.RoundtripTime) } else { $lost++ }
            } catch { $lost++ }
            if ($i -lt $Count - 1) { Start-Sleep -Milliseconds $IntervalMs }
        }
    } finally { $ping.Dispose() }
    return (Get-WOLatencyStats -Target $Target -Samples $rtts.ToArray() -Sent $Count -Lost $lost)
}

function Get-WOLatencyStats {
    param([string] $Target, [double[]] $Samples, [int] $Sent, [int] $Lost)
    $s = @($Samples)
    $jitter = $null
    if ($s.Count -ge 2) {
        $diffs = 0.0
        for ($i = 1; $i -lt $s.Count; $i++) { $diffs += [math]::Abs($s[$i] - $s[$i - 1]) }
        $jitter = [math]::Round($diffs / ($s.Count - 1), 2)
    }
    $stats = if ($s.Count -gt 0) { Get-WOStatistics -Values $s } else { $null }
    return [pscustomobject]@{
        Target      = $Target
        Sent        = $Sent
        Received    = $s.Count
        LossPercent = if ($Sent -gt 0) { [math]::Round($Lost / $Sent * 100, 1) } else { $null }
        AvgMs       = if ($stats) { [math]::Round($stats.Mean, 1) } else { $null }
        MinMs       = if ($stats) { $stats.Min } else { $null }
        MaxMs       = if ($stats) { $stats.Max } else { $null }
        MedianMs    = if ($stats) { [math]::Round($stats.Median, 1) } else { $null }
        JitterMs    = $jitter
    }
}

function Invoke-WONetworkDiagnostics {
    <# Executa os testes de conectividade e retorna os resultados (também usados no antes/depois). #>
    param([int] $Count = 0, [switch] $Quiet)
    if ($Count -le 0) { $Count = [int](Get-WOSetting -Name 'PingCount' -Default 30) }
    $net = (Get-WOHardwareInfo).Network
    $targets = @()
    if ($net.Active -and $net.Active.Gateway -and $net.Active.Gateway -ne '0.0.0.0') { $targets += [pscustomobject]@{ Label = 'Gateway (rede local)'; Host = $net.Active.Gateway } }
    foreach ($t in @(Get-WOSetting -Name 'PingTargets' -Default @(@{ Label = 'Cloudflare'; Host = '1.1.1.1' }, @{ Label = 'Google'; Host = '8.8.8.8' }))) {
        $targets += [pscustomobject]@{ Label = $t.Label; Host = $t.Host }
    }
    $results = @()
    $i = 0
    foreach ($t in $targets) {
        $i++
        Write-Progress -Activity 'Diagnóstico de rede' -Status "Ping $($t.Label) ($($t.Host)) - $Count pacotes" -PercentComplete ([int](($i - 1) * 100 / ($targets.Count + 1)))
        $r = Invoke-WOPingTest -Target $t.Host -Count $Count
        $r | Add-Member -NotePropertyName Label -NotePropertyValue $t.Label
        $results += $r
    }
    Write-Progress -Activity 'Diagnóstico de rede' -Status 'Resolução DNS' -PercentComplete 90
    $dnsTimes = @()
    foreach ($name in @(Get-WOSetting -Name 'DnsTestDomains' -Default @('www.microsoft.com')) | Select-Object -First 4) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $ok = $true
        try { Resolve-DnsName -Name $name -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop | Out-Null } catch { $ok = $false }
        $sw.Stop()
        $dnsTimes += [pscustomobject]@{ Name = $name; Ms = [math]::Round($sw.Elapsed.TotalMilliseconds, 1); Ok = $ok }
    }
    Write-Progress -Activity 'Diagnóstico de rede' -Completed
    $diag = [pscustomobject]@{ Time = (Get-Date).ToString('o'); Adapter = if ($net.Active) { $net.Active.Name } else { $null }; Ping = $results; Dns = $dnsTimes }
    if (-not $Quiet) { Show-WONetworkDiagnostics -Diagnostics $diag }
    return $diag
}

function Show-WONetworkDiagnostics {
    param([Parameter(Mandatory)] $Diagnostics)
    Write-WOSection "Latência, jitter e perda ($($Diagnostics.Adapter))"
    Write-Host ('  {0,-24} {1,-16} {2,8} {3,8} {4,8} {5,8} {6,8}' -f 'Destino', 'Host', 'Média', 'Mín', 'Máx', 'Jitter', 'Perda') -ForegroundColor DarkGray
    foreach ($r in $Diagnostics.Ping) {
        $color = if ($r.LossPercent -gt 1 -or $r.JitterMs -gt 10) { 'Yellow' } else { 'Gray' }
        if ($r.Received -eq 0) { $color = 'Red' }
        Write-Host ('  {0,-24} {1,-16} {2,6} ms {3,5} ms {4,5} ms {5,5} ms {6,6}%' -f $r.Label, $r.Target, $r.AvgMs, $r.MinMs, $r.MaxMs, $r.JitterMs, $r.LossPercent) -ForegroundColor $color
    }
    Write-WOSection 'Resolução DNS (servidor atual, sem cache local)'
    foreach ($d in $Diagnostics.Dns) { Write-Host ('  {0,-30} {1,8} ms  {2}' -f $d.Name, $d.Ms, $(if ($d.Ok) { 'ok' } else { 'FALHOU' })) -ForegroundColor $(if ($d.Ok) { 'Gray' } else { 'Red' }) }
}

function Compare-WONetworkDiagnostics {
    param([Parameter(Mandatory)] $Before, [Parameter(Mandatory)] $After)
    Write-WOSection 'Comparação de rede: antes x depois (valores medidos)'
    Write-Host ('  {0,-24} {1,18} {2,18} {3,16}' -f 'Destino', 'Média (antes/dep.)', 'Jitter (antes/dep.)', 'Perda (antes/dep.)') -ForegroundColor DarkGray
    foreach ($b in $Before.Ping) {
        $a = $After.Ping | Where-Object { $_.Target -eq $b.Target } | Select-Object -First 1
        if (-not $a) { continue }
        Write-Host ('  {0,-24} {1,7} / {2,-7} ms {3,7} / {4,-7} ms {5,6} / {6,-6} %' -f $b.Label, $b.AvgMs, $a.AvgMs, $b.JitterMs, $a.JitterMs, $b.LossPercent, $a.LossPercent) -ForegroundColor Gray
    }
    Write-Host '  Variações pequenas são normais entre medições; repita o teste para confirmar tendências.' -ForegroundColor DarkGray
}

function Get-WOActiveAdapterAdvanced {
    param([Parameter(Mandatory)] [string] $AdapterName)
    return @(Get-NetAdapterAdvancedProperty -Name $AdapterName -ErrorAction SilentlyContinue | Select-Object DisplayName, DisplayValue, RegistryKeyword, RegistryValue, ValidRegistryValues)
}

function Test-WOPhysicalActiveAdapter {
    <# $null se o adaptador ativo é físico e pode ser ajustado; caso contrário, o motivo. #>
    param($hw, [string[]] $Types = @('Ethernet', 'WiFi'))
    $a = $hw.Network.Active
    if (-not $a) { return 'Nenhum adaptador ativo com rota padrão.' }
    if ($a.Type -in 'VPN', 'Virtual') { return "Adaptador ativo é $($a.Type): não é alterado para preservar a compatibilidade." }
    if ($Types -notcontains $a.Type) { return "Adaptador ativo é $($a.Type); este ajuste se aplica a: $($Types -join ', ')." }
    return $null
}

$global:WOEeeKeywords = @('*EEE', 'EEELinkAdvertisement', 'AdvancedEEE', 'EnableGreenEthernet', 'GreenEthernet', '*GreenEthernet')

function Get-WOEeeProperties {
    param([string] $AdapterName)
    return @(Get-NetAdapterAdvancedProperty -Name $AdapterName -ErrorAction SilentlyContinue | Where-Object { $global:WOEeeKeywords -contains $_.RegistryKeyword -and (@($_.ValidRegistryValues) -contains '0') })
}

# ---------------------------------------------------------------------------
# Catálogo
# ---------------------------------------------------------------------------
Register-WOOptimization -Id 'net.autotuning-normal' -Module 'Network' `
    -Title 'TCP Receive Window Auto-Tuning = Normal (padrão)' `
    -Description 'Restaura o auto-ajuste da janela de recepção TCP para "Normal" somente se outro valor tiver sido configurado.' `
    -Justification 'Desativar ou restringir o auto-tuning (dica comum de tutoriais) limita a vazão em conexões rápidas e não reduz a latência de jogos, que usam majoritariamente UDP.' `
    -Evidence 'Comprovada' -Reference 'https://learn.microsoft.com/troubleshoot/windows-client/networking/tcp-ip-performance-known-issues' `
    -Requirement { param($hw) if (-not (Get-Command Get-NetTCPSetting -ErrorAction SilentlyContinue)) { 'Cmdlets NetTCPIP indisponíveis.' } } `
    -IsApplied { param($hw) "$((Get-NetTCPSetting -SettingName Internet -ErrorAction Stop).AutoTuningLevelLocal)" -eq 'Normal' } `
    -Apply { param($hw) Set-WOTcpAutoTuning -Level Normal | Out-Null }

Register-WOOptimization -Id 'net.rss-enable' -Module 'Network' `
    -Title 'Receive Side Scaling (RSS) habilitado' `
    -Description 'Garante RSS habilitado globalmente e no adaptador ativo (quando suportado). Só altera se estiver desabilitado.' `
    -Justification 'O RSS distribui o processamento de pacotes recebidos entre vários núcleos, evitando que um único núcleo (frequentemente o mesmo usado pelo jogo) concentre as interrupções de rede.' `
    -Evidence 'Comprovada' -Reference 'https://learn.microsoft.com/windows-hardware/drivers/network/introduction-to-receive-side-scaling' `
    -Requirement {
        param($hw)
        $r = Test-WOPhysicalActiveAdapter $hw
        if ($r) { return $r }
        if ($hw.CPU.Threads -lt 2) { return 'CPU com apenas 1 thread.' }
        if (-not (Get-NetAdapterAdvancedProperty -Name $hw.Network.Active.Name -RegistryKeyword '*RSS' -ErrorAction SilentlyContinue)) { return 'Adaptador ativo não expõe RSS.' }
        return $null
    } `
    -IsApplied {
        param($hw)
        $g = "$((Get-NetOffloadGlobalSetting -ErrorAction Stop).ReceiveSideScaling)" -eq 'Enabled'
        $a = "$(@((Get-NetAdapterAdvancedProperty -Name $hw.Network.Active.Name -RegistryKeyword '*RSS' -ErrorAction Stop).RegistryValue)[0])" -eq '1'
        return ($g -and $a)
    } `
    -Apply {
        param($hw)
        Set-WOGlobalRss -State Enabled | Out-Null
        Set-WONetAdapterAdvanced -AdapterName $hw.Network.Active.Name -RegistryKeyword '*RSS' -RegistryValue '1' | Out-Null
    }

Register-WOOptimization -Id 'net.adapter-power-saving' -Module 'Network' `
    -Title 'Ethernet: impedir que o Windows desligue o adaptador para economizar energia' `
    -Description 'Desmarca "Permitir que o computador desligue este dispositivo" no adaptador Ethernet ativo.' `
    -Justification 'Evita que o adaptador seja desligado/religado pelo gerenciamento de energia, causa de quedas momentâneas e picos de latência após ociosidade. Não aplicado em Wi-Fi (impacto na bateria de notebooks).' `
    -Evidence 'Recomendada' `
    -Requirement { param($hw) Test-WOPhysicalActiveAdapter $hw -Types @('Ethernet') } `
    -IsApplied {
        param($hw)
        $pm = Get-NetAdapterPowerManagement -Name $hw.Network.Active.Name -ErrorAction Stop
        return ("$($pm.AllowComputerToTurnOffDevice)" -in 'Disabled', 'Unsupported')
    } `
    -Apply { param($hw) Set-WONetAdapterPowerSaving -AdapterName $hw.Network.Active.Name -AllowTurnOff Disabled | Out-Null }

Register-WOOptimization -Id 'net.eee-off' -Module 'Network' `
    -Title 'Ethernet: Energy Efficient Ethernet (802.3az) desativado' `
    -Description 'Desativa EEE/Green Ethernet no adaptador Ethernet ativo quando o driver expõe a opção. O adaptador reinicia (queda de 2-5 s).' `
    -Justification 'O EEE coloca o link em repouso de baixo consumo entre rajadas de tráfego; o despertar adiciona latência (microssegundos) e alguns switches/roteadores apresentam quedas de link com EEE. Benefício pequeno, mas mensurável em consistência.' `
    -Evidence 'Recomendada' -RequiresConfirmation $true `
    -Requirement {
        param($hw)
        $r = Test-WOPhysicalActiveAdapter $hw -Types @('Ethernet')
        if ($r) { return $r }
        if ((Get-WOEeeProperties -AdapterName $hw.Network.Active.Name).Count -eq 0) { return 'O driver do adaptador não expõe configuração de EEE.' }
        return $null
    } `
    -IsApplied { param($hw) @(Get-WOEeeProperties -AdapterName $hw.Network.Active.Name | Where-Object { "$(@($_.RegistryValue)[0])" -ne '0' }).Count -eq 0 } `
    -Apply {
        param($hw)
        foreach ($p in Get-WOEeeProperties -AdapterName $hw.Network.Active.Name) {
            Set-WONetAdapterAdvanced -AdapterName $hw.Network.Active.Name -RegistryKeyword $p.RegistryKeyword -RegistryValue '0' | Out-Null
        }
    }

Register-WOOptimization -Id 'net.interrupt-moderation-off' -Module 'Network' `
    -Title 'Ethernet: Interrupt Moderation desativado' `
    -Description 'Desativa a moderação de interrupções do adaptador Ethernet ativo. O adaptador reinicia.' `
    -Justification 'Sem moderação, cada pacote gera uma interrupção imediata (latência de microssegundos menor), ao custo de mais interrupções/DPC na CPU. Pode PIORAR frametimes em CPUs com poucos núcleos. Aplique somente se medir melhora.' `
    -Evidence 'Experimental' -Risk 'Medio' `
    -Requirement {
        param($hw)
        $r = Test-WOPhysicalActiveAdapter $hw -Types @('Ethernet')
        if ($r) { return $r }
        if ($hw.CPU.Threads -lt 8) { return 'CPU com menos de 8 threads: o aumento de interrupções tende a prejudicar.' }
        if (-not (Get-NetAdapterAdvancedProperty -Name $hw.Network.Active.Name -RegistryKeyword '*InterruptModeration' -ErrorAction SilentlyContinue)) { return 'O driver não expõe Interrupt Moderation.' }
        return $null
    } `
    -IsApplied { param($hw) "$(@((Get-NetAdapterAdvancedProperty -Name $hw.Network.Active.Name -RegistryKeyword '*InterruptModeration' -ErrorAction Stop).RegistryValue)[0])" -eq '0' } `
    -Apply { param($hw) Set-WONetAdapterAdvanced -AdapterName $hw.Network.Active.Name -RegistryKeyword '*InterruptModeration' -RegistryValue '0' | Out-Null }

# ---------------------------------------------------------------------------
# Análise
# ---------------------------------------------------------------------------
function Show-WONetworkAnalysis {
    $hw = Get-WOHardwareInfo
    Write-WOHeader 'Análise de rede'
    $a = $hw.Network.Active
    if (-not $a) { Write-WOStatus -Status ERROR -Message 'Nenhum adaptador com rota padrão: sem conectividade com a internet.' -NoRecord; return }
    Write-WOKeyValue 'Adaptador ativo' ("{0} ({1})" -f $a.Name, $a.Type)
    Write-WOKeyValue 'Descrição' $a.Description
    Write-WOKeyValue 'Driver' ("{0} ({1})" -f $a.DriverVersion, $a.DriverDate)
    Write-WOKeyValue 'Velocidade do link' $a.LinkSpeed
    Write-WOKeyValue 'IPv6 global' $hw.Network.HasGlobalIPv6

    $bottlenecks = @()
    if ($a.Type -eq 'Ethernet' -and "$($a.LinkSpeed)" -match '^(10|100) Mbps') {
        $bottlenecks += "Link Ethernet negociado em $($a.LinkSpeed): verifique o cabo (Cat5e ou superior), a porta do roteador e se o adaptador suporta 1 Gbps."
    }
    if ($a.Type -eq 'WiFi') {
        $wlan = (Invoke-WONative -FilePath "$env:SystemRoot\System32\netsh.exe" -Arguments @('wlan', 'show', 'interfaces')).Text
        $signal = if ($wlan -match '(\d{1,3})%') { [int]$Matches[1] } else { $null }
        $band = if ($wlan -match '(2[.,]4|5|6)\s*GHz') { "$($Matches[1]) GHz" } else { $null }
        $radio = if ($wlan -match '802\.11(\w+)') { "802.11$($Matches[1])" } else { $null }
        Write-WOKeyValue 'Wi-Fi (sinal / banda / padrão)' ("{0}% / {1} / {2}" -f $signal, $band, $radio)
        if ($signal -and $signal -lt 60) { $bottlenecks += "Sinal Wi-Fi em $signal%: aproxime-se do roteador ou use cabo. Wi-Fi fraco gera jitter e perda." }
        if ($band -match '^2') { $bottlenecks += 'Conectado em 2,4 GHz: prefira 5/6 GHz (menos interferência e latência mais estável).' }
        Add-WOManualNote -Area 'Rede' -Text 'Para jogos competitivos, prefira Ethernet: Wi-Fi tem jitter e retransmissões inerentes ao meio compartilhado.'
    }
    if ($hw.Network.VpnActive) { $bottlenecks += "VPN ativa ($(($hw.Network.VpnAdapters | ForEach-Object { $_.Name }) -join ', ')): adiciona latência e pode alterar a rota até o servidor do jogo." }

    Write-WOSection 'TCP/IP'
    try {
        $t = Get-NetTCPSetting -SettingName Internet -ErrorAction Stop
        Write-WOKeyValue 'Auto-tuning da janela' $t.AutoTuningLevelLocal -Color $(if ("$($t.AutoTuningLevelLocal)" -ne 'Normal') { 'Yellow' } else { 'Green' })
        Write-WOKeyValue 'Controle de congestionamento' $t.CongestionProvider
        Write-WOKeyValue 'ECN' $t.EcnCapability
        Write-WOKeyValue 'Heurísticas de escala' $t.ScalingHeuristics
        if ("$($t.AutoTuningLevelLocal)" -ne 'Normal') { $bottlenecks += "Auto-tuning TCP em '$($t.AutoTuningLevelLocal)': limita a vazão (recomendado: Normal)." }
    } catch { Write-Host '  Configurações TCP indisponíveis.' -ForegroundColor DarkGray }
    try {
        $o = Get-NetOffloadGlobalSetting -ErrorAction Stop
        Write-WOKeyValue 'RSS global' $o.ReceiveSideScaling -Color $(if ("$($o.ReceiveSideScaling)" -ne 'Enabled') { 'Yellow' } else { 'Green' })
        Write-WOKeyValue 'RSC global' $o.ReceiveSegmentCoalescing
    } catch { }

    Write-WOSection 'DNS'
    $dns = @((Get-DnsClientServerAddress -InterfaceIndex $a.IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
    $dns6 = @((Get-DnsClientServerAddress -InterfaceIndex $a.IfIndex -AddressFamily IPv6 -ErrorAction SilentlyContinue).ServerAddresses)
    Write-WOKeyValue 'Servidores IPv4' ($dns -join ', ')
    Write-WOKeyValue 'Servidores IPv6' ($dns6 -join ', ')

    Write-WOSection 'Energia e propriedades avançadas do adaptador'
    $pm = Get-NetAdapterPowerManagement -Name $a.Name -ErrorAction SilentlyContinue
    if ($pm) { Write-WOKeyValue 'Permitir desligar p/ economizar' $pm.AllowComputerToTurnOffDevice }
    $interesting = '\*EEE|EEE|GreenEthernet|\*InterruptModeration|\*RSS$|\*NumRssQueues|\*FlowControl|\*SpeedDuplex|\*JumboPacket|\*LsoV2IPv4|\*PMARPOffload|\*WakeOnMagicPacket|RoamAggressiveness|\*PriorityVLANTag|MIMOPowerSaveMode|ThroughputBoosterEnabled'
    foreach ($p in Get-WOActiveAdapterAdvanced -AdapterName $a.Name | Where-Object { $_.RegistryKeyword -match $interesting }) {
        Write-WOKeyValue $p.DisplayName ("{0}  [{1}={2}]" -f $p.DisplayValue, $p.RegistryKeyword, (@($p.RegistryValue) -join ','))
    }
    $speed = Get-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword '*SpeedDuplex' -ErrorAction SilentlyContinue
    if ($speed -and "$(@($speed.RegistryValue)[0])" -ne '0') { $bottlenecks += "Velocidade/duplex fixado manualmente ('$($speed.DisplayValue)'): prefira 'Negociação automática', salvo orientação do provedor." }
    $jumbo = Get-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword '*JumboPacket' -ErrorAction SilentlyContinue
    if ($jumbo -and [int]"$(@($jumbo.RegistryValue)[0])" -gt 1514) { $bottlenecks += "Jumbo frames ativados ($($jumbo.DisplayValue)): não trazem benefício para internet/jogos e podem causar fragmentação. Considere desativar manualmente." }

    Write-WOSection 'QoS'
    $qos = @(Get-NetQosPolicy -ErrorAction SilentlyContinue)
    Write-WOKeyValue 'Políticas QoS locais' $(if ($qos.Count) { ($qos | ForEach-Object { $_.Name }) -join ', ' } else { 'nenhuma' })
    $nbe = Get-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched' -Name 'NonBestEffortLimit'
    if ($null -ne $nbe) { Write-WOKeyValue 'Psched NonBestEffortLimit' "$nbe% (este valor só afeta tráfego marcado com prioridade; não 'libera banda')" -Color DarkGray }
    Write-Host '  QoS do Windows só prioriza tráfego que sai do PC. Para priorizar jogos na rede doméstica, use QoS/SQM' -ForegroundColor DarkGray
    Write-Host '  (ex.: Smart Queue Management/CAKE) no roteador: é o que de fato combate o bufferbloat.' -ForegroundColor DarkGray

    Write-WOSection 'Possíveis gargalos'
    if ($bottlenecks.Count -eq 0) { Write-WOStatus -Status SUCCESS -Message 'Nenhum gargalo evidente na configuração local.' -NoRecord }
    foreach ($b in $bottlenecks) { Write-WOStatus -Status WARNING -Message $b -NoRecord; Add-WOManualNote -Area 'Rede' -Text $b }
}

function Invoke-WODnsBenchmark {
    <# Mede o tempo de resolução de cada servidor candidato (consulta direta, sem cache local). #>
    param([int] $Rounds = 2)
    $hw = Get-WOHardwareInfo
    $a = $hw.Network.Active
    $current = if ($a) { @((Get-DnsClientServerAddress -InterfaceIndex $a.IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses) } else { @() }
    $candidates = @()
    foreach ($c in $current) { $candidates += [pscustomobject]@{ Name = "Atual ($c)"; Primary = $c; Provider = $null } }
    foreach ($p in @(Get-WOSetting -Name 'DnsProviders' -Default @())) { $candidates += [pscustomobject]@{ Name = $p.Name; Primary = $p.IPv4[0]; Provider = $p } }
    $domains = @(Get-WOSetting -Name 'DnsTestDomains' -Default @('www.microsoft.com', 'www.google.com'))
    $results = @()
    $i = 0
    foreach ($c in $candidates) {
        $i++
        Write-Progress -Activity 'Benchmark de DNS' -Status $c.Name -PercentComplete ([int](($i - 1) * 100 / $candidates.Count))
        $times = @(); $fail = 0
        for ($r = 0; $r -lt $Rounds; $r++) {
            foreach ($d in $domains) {
                $sw = [Diagnostics.Stopwatch]::StartNew()
                try { Resolve-DnsName -Name $d -Server $c.Primary -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop | Out-Null; $sw.Stop(); $times += $sw.Elapsed.TotalMilliseconds }
                catch { $sw.Stop(); $fail++ }
            }
        }
        $st = Get-WOStatistics -Values $times
        $results += [pscustomobject]@{ Name = $c.Name; Server = $c.Primary; Provider = $c.Provider; MedianMs = if ($st) { [math]::Round($st.Median, 1) } else { $null }; AvgMs = if ($st) { [math]::Round($st.Mean, 1) } else { $null }; Failures = $fail; Queries = $Rounds * $domains.Count }
    }
    Write-Progress -Activity 'Benchmark de DNS' -Completed
    return @($results | Sort-Object @{ e = { if ($_.Failures -gt 0) { 1 } else { 0 } } }, @{ e = { if ($null -eq $_.MedianMs) { [double]::MaxValue } else { $_.MedianMs } } })
}

function Invoke-WODnsSelection {
    $hw = Get-WOHardwareInfo
    $a = $hw.Network.Active
    $reason = Test-WOPhysicalActiveAdapter $hw
    if ($reason) { Write-WOStatus -Status SKIPPED -Message "DNS não alterado: $reason" -NoRecord; return }
    if ($hw.Network.VpnActive) { Write-WOStatus -Status WARNING -Message 'VPN ativa: a VPN normalmente define o próprio DNS. Desconecte-a para testar/alterar o DNS do adaptador físico.' -NoRecord }
    $cs = Get-WOCim -ClassName Win32_ComputerSystem
    if ($cs -and $cs.PartOfDomain) { Write-WOStatus -Status SKIPPED -Message 'Computador em domínio corporativo: o DNS é gerenciado pela organização e não será alterado.' -NoRecord; return }

    Write-WOSection 'Benchmark de DNS (mediana do tempo de resolução; menor é melhor)'
    $res = Invoke-WODnsBenchmark
    $i = 0
    foreach ($r in $res) {
        $i++
        Write-Host ('  [{0}] {1,-28} {2,-16} mediana {3,7} ms  média {4,7} ms  falhas {5}/{6}' -f $i, $r.Name, $r.Server, $r.MedianMs, $r.AvgMs, $r.Failures, $r.Queries) -ForegroundColor $(if ($r.Failures -gt 0) { 'Yellow' } else { 'Gray' })
    }
    Write-Host '  Observação: o DNS afeta o tempo para INICIAR conexões, não o ping dentro da partida.' -ForegroundColor DarkGray
    $choice = Read-WOInput -Prompt 'Número do servidor para aplicar (ENTER mantém o atual):'
    if (-not ($choice -match '^\d+$') -or [int]$choice -lt 1 -or [int]$choice -gt $res.Count) { Write-WOStatus -Status SKIPPED -Message 'DNS mantido.' -NoRecord; return }
    $sel = $res[[int]$choice - 1]
    if (-not $sel.Provider) { Write-WOStatus -Status SKIPPED -Message 'O servidor escolhido já é o atual.' -NoRecord; return }
    $servers = @($sel.Provider.IPv4)
    if ($hw.Network.HasGlobalIPv6 -and $sel.Provider.IPv6) { $servers += @($sel.Provider.IPv6) }
    if (-not $global:WO.DryRun) {
        if (-not (Assert-WOAdmin -Operation 'Alterar DNS')) { return }
        if (-not (Confirm-WOAction -Message "Definir DNS de '$($a.Name)' para $($sel.Name) ($($servers -join ', '))?")) { return }
        if (-not (Start-WOBackupSession -Reason "DNS: $($sel.Name)")) { return }
    }
    try {
        $r = Set-WODnsServers -InterfaceIndex $a.IfIndex -Servers $servers
        if ($r -eq 'Changed') {
            Clear-DnsClientCache -ErrorAction SilentlyContinue
            Write-WOStatus -Status SUCCESS -Message "DNS alterado para $($sel.Name) e cache DNS limpo. Reversível pela opção [14]." -Id 'net.dns'
        } elseif ($r -eq 'Simulated') { Write-WOStatus -Status SIMULATED -Message "DNS seria alterado para $($sel.Name)." -Id 'net.dns' }
        else { Write-WOStatus -Status SKIPPED -Message 'DNS já configurado.' -Id 'net.dns' }
    } catch { Write-WOStatus -Status ERROR -Message "Falha ao alterar DNS: $($_.Exception.Message)" -Id 'net.dns' }
    finally { if ($global:WO.Session) { Stop-WOBackupSession } }
}

function Clear-WODnsCache {
    if ($global:WO.DryRun) { Write-WOSimulation 'Clear-DnsClientCache'; return }
    try { Clear-DnsClientCache -ErrorAction Stop; Write-WOStatus -Status SUCCESS -Message 'Cache DNS do Windows limpo.' }
    catch { Write-WOStatus -Status ERROR -Message "Falha ao limpar o cache DNS: $($_.Exception.Message)" }
}
