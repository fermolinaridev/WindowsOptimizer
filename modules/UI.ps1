#requires -Version 5.1
<#
.SYNOPSIS
    Tela de gerenciamento no console (TUI) com navegação por teclado.

.DESCRIPTION
    Layout (mínimo 80 x 29):
      cabeçalho com selos (ADMIN / SOMENTE LEITURA / SIMULAÇÃO) e relógio;
      painel de status (CPU, GPU, uso de RAM, disco do sistema, plano de energia, estado do hardware);
      opções em duas colunas por categoria, com a selecionada destacada;
      descrição da opção selecionada e barra de atalhos.
    Teclas: setas navegam | Enter abre | números (01-30) selecionam | S alterna o modo simulação |
            R atualiza o status | C muda para o menu clássico | Q ou Esc sai.
    Quando a entrada/saída está redirecionada (scripts e testes), a janela é pequena demais ou o
    usuário pediu (-ClassicMenu / WO_CLASSIC_MENU=1), o menu clássico numerado é usado.
#>

$global:WOTuiBox = @{ TL = [char]0x2554; TR = [char]0x2557; BL = [char]0x255A; BR = [char]0x255D; H = [char]0x2550; V = [char]0x2551
    LT = [char]0x2560; RT = [char]0x2563; TT = [char]0x2566; BT = [char]0x2569; Full = [char]0x2588; Light = [char]0x2591; Ptr = [char]0x25B6; Ell = [char]0x2026
    Up = [char]0x2191; Down = [char]0x2193; Left = [char]0x2190; Right = [char]0x2192 }

function New-WOMenuItem {
    param([Parameter(Mandatory)] [string] $Key, [Parameter(Mandatory)] [string] $Title, [Parameter(Mandatory)] [string] $Group,
        [ValidateSet(1, 2)] [int] $Column = 1, [string] $Help = '', [Parameter(Mandatory)] [scriptblock] $Action, [bool] $Pause = $true)
    return [pscustomobject]@{ Key = $Key; Title = $Title; Group = $Group; Column = $Column; Help = $Help; Action = $Action; Pause = $Pause }
}

function Get-WOMenuItems {
    <# Tabela única de opções: usada pela tela de gerenciamento e pelo menu clássico. #>
    $g1 = 'DIAGNÓSTICO E PERFIS'; $g2 = 'OTIMIZAÇÃO DO WINDOWS'; $g3 = 'RESULTADOS E RESTAURAÇÃO'; $g4 = 'HARDWARE: MONITOR E AJUSTES'; $g5 = 'HARDWARE: PERFIS E TESTES'
    return @(
        (New-WOMenuItem -Key '01' -Group $g1 -Title 'Diagnóstico completo do computador' -Help 'Hardware, métricas medidas, análises de CPU/GPU/RAM/disco/rede/serviços e estado de cada otimização. Nada é alterado.' -Action { Invoke-WOFullDiagnosis }),
        (New-WOMenuItem -Key '02' -Group $g1 -Title 'Otimização automática recomendada' -Help 'Escolhe o perfil adequado ao seu hardware (explica o motivo) e aplica com backup, ponto de restauração e validação.' -Action { Invoke-WOProfile -Name Recommended }),
        (New-WOMenuItem -Key '03' -Group $g1 -Title 'Perfil Gaming' -Help 'Desempenho para jogos mantendo compatibilidade: plano de energia, HAGS, jogos em janela, Widgets e telemetria.' -Action { Invoke-WOProfile -Name Gaming }),
        (New-WOMenuItem -Key '04' -Group $g1 -Title 'Perfil Competitive' -Help 'Gaming + ajustes para consistência de frametime e latência. Itens experimentais pedem confirmação individual.' -Action { Invoke-WOProfile -Name Competitive }),
        (New-WOMenuItem -Key '16' -Group $g1 -Title 'Simular otimizações' -Help 'Mostra cada valor que seria alterado (atual -> novo) sem alterar nada. Dica: a tecla S liga o modo simulação para todas as opções.' -Action { Show-WOSimulationMenu }),
        (New-WOMenuItem -Key '05' -Group $g2 -Title 'Otimização de internet' -Help 'Latência, jitter e perda; TCP/IP, RSS, QoS e gargalos; ajustes com teste antes/depois; benchmark de DNS.' -Action { Show-WONetworkMenu } -Pause $false),
        (New-WOMenuItem -Key '06' -Group $g2 -Title 'CPU e energia' -Help 'Plano de energia, uso de CPU em repouso, fontes de stutter, serviços e ajustes de energia do Windows.' -Action { Show-WOCpuMenu } -Pause $false),
        (New-WOMenuItem -Key '07' -Group $g2 -Title 'GPU (Windows)' -Help 'HAGS, otimizações para jogos em janela, gravação em segundo plano, GPU preferencial por jogo e instruções do driver.' -Action { Show-WOGpuMenu } -Pause $false),
        (New-WOMenuItem -Key '08' -Group $g2 -Title 'Memória RAM' -Help 'Consumo, pressão de memória, paginação, compressão e processos que mais consomem. Sem "limpadores" de RAM.' -Action { Show-WOMemoryAnalysis; Invoke-WOModuleSelection -Module 'Memory' -Title 'Memória' }),
        (New-WOMenuItem -Key '09' -Group $g2 -Title 'Armazenamento' -Help 'Saúde e espaço dos discos, TRIM, otimização agendada e limpeza segura de temporários (nunca caches de shader).' -Action { Show-WOStorageMenu } -Pause $false),
        (New-WOMenuItem -Key '10' -Group $g2 -Title 'Windows Debloat' -Help 'Lista o que foi encontrado antes de remover: apps, sugestões, anúncios, widgets, telemetria, Copilot/Recall e OneDrive.' -Action { Show-WODebloatMenu } -Pause $false),
        (New-WOMenuItem -Key '11' -Group $g2 -Title 'Programas de inicialização' -Help 'Ativa e desativa itens de inicialização pelo mesmo mecanismo do Gerenciador de Tarefas (reversível).' -Action { Show-WOStartupManager } -Pause $false),
        (New-WOMenuItem -Key '12' -Group $g2 -Title 'Otimização personalizada' -Help 'Todas as otimizações com estado atual, detalhes (D<n>), simulação (S) e aplicação (A).' -Action { Invoke-WOModuleSelection -Title 'Otimização personalizada (todas as otimizações)' }),
        (New-WOMenuItem -Key '13' -Group $g3 -Title 'Comparar resultados' -Help 'Snapshots do sistema e capturas PresentMon/CapFrameX: FPS médio, 1%/0,1% lows, frametime e stutter.' -Action { Show-WOCompareMenu } -Pause $false),
        (New-WOMenuItem -Key '14' -Group $g3 -Title 'Restaurar configurações originais' -Help 'Reverte sessões de otimização do Windows (com simulação opcional) ou abre a Restauração do Sistema.' -Action { Show-WORestoreMenu }),
        (New-WOMenuItem -Key '15' -Group $g3 -Title 'Visualizar logs' -Help 'Logs, relatórios e transcrições: exibe no console ou abre no Bloco de Notas.' -Action { Show-WOLogsMenu }),
        (New-WOMenuItem -Key '17' -Group $g4 -Column 2 -Title 'Hardware Monitor (tempo real)' -Help 'Sensores de CPU/GPU/RAM/ventoinhas/FPS com fonte de cada dado (N/A quando não há fonte) e exportação CSV/JSON.' -Action { Start-WOMonitorMenu }),
        (New-WOMenuItem -Key '18' -Group $g4 -Column 2 -Title 'GPU Overclock' -Help 'Capacidades reais da GPU; offsets, power limit, limite de temperatura e clocks onde houver suporte oficial.' -Action { Show-WOGpuOverclockMenu } -Pause $false),
        (New-WOMenuItem -Key '19' -Group $g4 -Column 2 -Title 'CPU Overclock' -Help 'Plataforma, capacidades, boost e frequência máxima pelo Windows e instruções de BIOS/XTU/Ryzen Master.' -Action { Show-WOCpuOverclockMenu } -Pause $false),
        (New-WOMenuItem -Key '20' -Group $g4 -Column 2 -Title 'RAM Tuning' -Help 'Canal, XMP/EXPO, latência, gargalos, WHEA, teste de padrões e Diagnóstico de Memória do Windows.' -Action { Show-WORamTuningMenu } -Pause $false),
        (New-WOMenuItem -Key '23' -Group $g4 -Column 2 -Title 'Fan Control' -Help 'Velocidade fixa e curvas com histerese e failsafe (GPUs NVIDIA); instruções de BIOS para as demais.' -Action { Show-WOFanControlMenu } -Pause $false),
        (New-WOMenuItem -Key '24' -Group $g4 -Column 2 -Title 'Power Limit Control' -Help 'Power limit da GPU (faixa do firmware), boost e frequência da CPU e orientações de PL1/PL2/PPT.' -Action { Show-WOPowerControlMenu } -Pause $false),
        (New-WOMenuItem -Key '29' -Group $g4 -Column 2 -Title 'Restaurar configurações de hardware' -Help 'Reverte todas as sessões de hardware e devolve a GPU aos padrões do driver (mesmo efeito do RestoreHardwareDefaults.bat).' -Action { Show-WOHardwareRestoreMenu }),
        (New-WOMenuItem -Key '30' -Group $g4 -Column 2 -Title 'Relatório de compatibilidade' -Help 'Matriz componente x funcionalidade: FULL SUPPORT, READ ONLY, EXTERNAL TOOL, BIOS REQUIRED ou UNSUPPORTED.' -Action { Show-WOCompatibilityReport }),
        (New-WOMenuItem -Key '21' -Group $g5 -Column 2 -Title 'Automatic Overclock Scanner' -Help 'Busca incremental com teste por passo, watchdog, margem e validação longa. Nunca altera tensão.' -Action { Show-WOAutoOverclockMenu }),
        (New-WOMenuItem -Key '22' -Group $g5 -Column 2 -Title 'Automatic Undervolt Scanner' -Help 'Menos consumo, calor e ruído com no máximo 3% de perda de desempenho medida.' -Action { Show-WOUndervoltMenu }),
        (New-WOMenuItem -Key '25' -Group $g5 -Column 2 -Title 'Perfis de hardware' -Help 'STOCK, ECO, SILENT, GAMING, PERFORMANCE, COMPETITIVE, MAX PERFORMANCE e CUSTOM: aplicar, simular, validar.' -Action { Show-WOHardwareProfilesMenu } -Pause $false),
        (New-WOMenuItem -Key '26' -Group $g5 -Column 2 -Title 'Stress Test' -Help 'CPU e RAM com verificação de erros, testes térmicos e ferramentas externas, com interrupção automática por limites.' -Action { Show-WOStressTestMenu } -Pause $false),
        (New-WOMenuItem -Key '27' -Group $g5 -Column 2 -Title 'Game Profiles' -Help 'Aplica perfis autorizados e validados quando um jogo abre (só lê a lista de processos; compatível com anticheats).' -Action { Show-WOGameProfilesMenu } -Pause $false),
        (New-WOMenuItem -Key '28' -Group $g5 -Column 2 -Title 'Comparar benchmarks' -Help 'Compara dois resultados do mesmo tipo salvos em benchmarks\ (somente valores medidos).' -Action { Show-WOBenchmarkCompareMenu })
    )
}

function Get-WOTuiRows {
    <# Converte os itens em linhas por coluna (cabeçalhos de grupo + itens) e a ordem de navegação. #>
    param([Parameter(Mandatory)] [object[]] $Items)
    $cols = @{ 1 = New-Object System.Collections.ArrayList; 2 = New-Object System.Collections.ArrayList }
    $nav = New-Object System.Collections.ArrayList
    foreach ($c in 1, 2) {
        $last = $null
        foreach ($it in $Items | Where-Object { $_.Column -eq $c }) {
            if ($it.Group -ne $last) { [void]$cols[$c].Add([pscustomobject]@{ Type = 'Group'; Text = $it.Group; Item = $null }); $last = $it.Group }
            [void]$cols[$c].Add([pscustomobject]@{ Type = 'Item'; Text = $it.Title; Item = $it })
        }
    }
    foreach ($c in 1, 2) { foreach ($r in $cols[$c]) { if ($r.Type -eq 'Item') { [void]$nav.Add($r.Item) } } }
    return [pscustomobject]@{ Left = $cols[1].ToArray(); Right = $cols[2].ToArray(); Nav = $nav.ToArray(); Rows = [math]::Max($cols[1].Count, $cols[2].Count) }
}

function Get-WOTuiRequiredHeight { param([Parameter(Mandatory)] $Layout) return ($Layout.Rows + 10) }

function Test-WOTuiSupported {
    param([Parameter(Mandatory)] $Layout)
    if ($global:WO.NonInteractive -or $global:WO.ClassicMenu -or $env:WO_CLASSIC_MENU -eq '1') { return $false }
    try {
        if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { return $false }
        if ([Console]::WindowWidth -lt 80 -or [Console]::WindowHeight -lt (Get-WOTuiRequiredHeight $Layout)) { return $false }
    } catch { return $false }
    return ($Host.Name -eq 'ConsoleHost')
}

function Get-WOTuiStatus {
    $s = [ordered]@{ RamPct = $null; RamText = 'N/A'; DiskText = 'N/A'; Plan = 'N/A'; HwState = 'Stock'; Uptime = '' }
    $os = Get-WOCim -ClassName Win32_OperatingSystem
    if ($os) {
        $total = [double]$os.TotalVisibleMemorySize; $free = [double]$os.FreePhysicalMemory
        $s.RamPct = [int][math]::Round(($total - $free) / $total * 100)
        $s.RamText = ('{0:N1}/{1:N1} GB' -f (($total - $free) / 1MB), ($total / 1MB))
        if ($os.LastBootUpTime) { $up = (Get-Date) - $os.LastBootUpTime; $s.Uptime = ('{0}d {1}h' -f $up.Days, $up.Hours) }
    }
    try {
        $d = Get-PSDrive -Name ($env:SystemDrive.TrimEnd(':')) -ErrorAction Stop
        $s.DiskText = ('{0} {1:N0}% livre' -f $env:SystemDrive, ($d.Free / ($d.Free + $d.Used) * 100))
    } catch { }
    try {
        $active = Get-WOActivePowerScheme
        $plan = Get-WOPowerSchemes | Where-Object { $_.Guid -eq $active } | Select-Object -First 1
        if ($plan) { $s.Plan = $plan.Name }
    } catch { }
    try { $st = Get-WOHardwareState; if ($st) { $s.HwState = "$($st.Status)" } } catch { }
    return [pscustomobject]$s
}

function Get-WOFitText {
    param([string] $Text, [int] $Width)
    if ($Width -le 0) { return '' }
    if ($Text.Length -gt $Width) { return $Text.Substring(0, [math]::Max(0, $Width - 1)) + $global:WOTuiBox.Ell }
    return $Text.PadRight($Width)
}

function Write-WOTuiSegments {
    <# Escreve uma linha emoldurada: ║ + segmentos à esquerda + espaço + segmentos à direita + ║ #>
    param([object[]] $Left = @(), [object[]] $Right = @(), [int] $Inner, [switch] $Last)
    $b = $global:WOTuiBox
    Write-Host $b.V -NoNewline -ForegroundColor DarkCyan
    $used = 0
    $all = @($Left)
    $rightLen = (@($Right) | ForEach-Object { $_.T.Length } | Measure-Object -Sum).Sum
    foreach ($s in $all) {
        $t = $s.T
        $room = $Inner - $used - $rightLen
        if ($room -le 0) { break }
        if ($t.Length -gt $room) { $t = Get-WOFitText $t $room }
        if ($s.B) { Write-Host $t -NoNewline -ForegroundColor $s.F -BackgroundColor $s.B } else { Write-Host $t -NoNewline -ForegroundColor $s.F }
        $used += $t.Length
    }
    $gap = $Inner - $used - $rightLen
    if ($gap -gt 0) { Write-Host (' ' * $gap) -NoNewline }
    foreach ($s in @($Right)) { if ($s.B) { Write-Host $s.T -NoNewline -ForegroundColor $s.F -BackgroundColor $s.B } else { Write-Host $s.T -NoNewline -ForegroundColor $s.F } }
    if ($Last) { Write-Host $b.V -NoNewline -ForegroundColor DarkCyan } else { Write-Host $b.V -ForegroundColor DarkCyan }
}

function Write-WOTuiBorder {
    param([char] $Left, [char] $Right, [int] $Inner, [int] $SplitAt = -1, [char] $SplitChar = ' ', [switch] $NoNewline)
    $line = New-Object System.Text.StringBuilder
    [void]$line.Append($Left)
    for ($i = 0; $i -lt $Inner; $i++) { [void]$line.Append($(if ($i -eq $SplitAt) { $SplitChar } else { $global:WOTuiBox.H })) }
    [void]$line.Append($Right)
    Write-Host $line.ToString() -NoNewline:$NoNewline -ForegroundColor DarkCyan
}

function Get-WOTuiCell {
    <# Segmentos de uma célula da coluna (cabeçalho de grupo, item normal ou item selecionado). #>
    param($Row, [int] $Width, $Selected)
    if (-not $Row) { return @(@{ T = (' ' * $Width); F = 'Gray' }) }
    if ($Row.Type -eq 'Group') {
        $color = if ($Row.Text -match 'HARDWARE|TESTES|AJUSTES') { 'DarkYellow' } else { 'Cyan' }
        return @(@{ T = (Get-WOFitText (" $($Row.Text)") $Width); F = $color })
    }
    $text = " {0}  {1}" -f $Row.Item.Key, $Row.Item.Title
    if ($Selected -and $Row.Item.Key -eq $Selected.Key) {
        return @(@{ T = (Get-WOFitText ("$($global:WOTuiBox.Ptr)$text") $Width); F = 'White'; B = 'DarkCyan' })
    }
    return @(@{ T = '  '; F = 'Gray' }, @{ T = $Row.Item.Key; F = 'DarkGray' }, @{ T = (Get-WOFitText ("  $($Row.Item.Title)") ($Width - 4)); F = 'Gray' })
}

function Show-WOTuiScreen {
    param([Parameter(Mandatory)] $Layout, [Parameter(Mandatory)] $Selected, [Parameter(Mandatory)] $Status)
    $b = $global:WOTuiBox
    $W = [math]::Min([Console]::WindowWidth - 1, 120)
    $inner = $W - 2
    $leftW = [int][math]::Floor(($inner - 1) / 2); $rightW = $inner - 1 - $leftW
    $helpLines = if ([Console]::WindowHeight -ge (Get-WOTuiRequiredHeight $Layout) + 1) { 2 } else { 1 }
    $hw = $global:WO.Hardware
    $os = if ($hw) { "$($hw.OS.Caption -replace '^Microsoft ', '') build $($hw.OS.Build)" } else { '' }
    [Console]::SetCursorPosition(0, [Console]::WindowTop)

    Write-WOTuiBorder -Left $b.TL -Right $b.TR -Inner $inner
    $badges = @()
    if ($global:WO.IsAdmin) { $badges += @{ T = ' ADMIN '; F = 'Black'; B = 'DarkGreen' } } else { $badges += @{ T = ' SOMENTE LEITURA '; F = 'Black'; B = 'DarkYellow' } }
    $badges += @{ T = ' '; F = 'Gray' }
    if ($global:WO.DryRun) { $badges += @{ T = ' SIMULAÇÃO '; F = 'White'; B = 'DarkMagenta' }; $badges += @{ T = ' '; F = 'Gray' } }
    $badges += @{ T = (Get-Date -Format 'HH:mm') + ' '; F = 'DarkGray' }
    Write-WOTuiSegments -Inner $inner -Left @(@{ T = ' WINDOWS GAMING OPTIMIZER '; F = 'White' }, @{ T = "v$($global:WO.Version)"; F = 'DarkGray' }, @{ T = "   $os"; F = 'DarkGray' }) -Right $badges

    $cpu = if ($hw) { $hw.CPU.Name } else { '?' }
    $gpu = if ($hw) { (@($hw.GPUs | Where-Object { -not $_.IsVirtual } | ForEach-Object { $_.Name }) -join ' + ') } else { '?' }
    Write-WOTuiSegments -Inner $inner -Left @(@{ T = ' CPU '; F = 'DarkGray' }, @{ T = (Get-WOFitText $cpu ([math]::Max(10, $leftW - 5))); F = 'Gray' }, @{ T = ' GPU '; F = 'DarkGray' }, @{ T = $gpu; F = 'Gray' })

    $barLen = 12
    $ramSegs = @(@{ T = ' RAM '; F = 'DarkGray' })
    if ($null -ne $Status.RamPct) {
        $fill = [int][math]::Round($Status.RamPct / 100 * $barLen)
        $barColor = if ($Status.RamPct -ge 90) { 'Red' } elseif ($Status.RamPct -ge 75) { 'Yellow' } else { 'Green' }
        $ramSegs += @{ T = ("$($b.Full)" * $fill); F = $barColor }, @{ T = ("$($b.Light)" * ($barLen - $fill)); F = 'DarkGray' }, @{ T = (" {0,3}% {1}" -f $Status.RamPct, $Status.RamText); F = 'Gray' }
    } else { $ramSegs += @{ T = 'N/A'; F = 'Gray' } }
    $hwColor = switch ($Status.HwState) { 'Experimental' { 'Yellow' } 'Testing' { 'Yellow' } 'Applying' { 'Yellow' } default { 'Gray' } }
    $ramSegs += @{ T = '  | '; F = 'DarkGray' }, @{ T = $Status.DiskText; F = 'Gray' }, @{ T = '  | Energia: '; F = 'DarkGray' }, @{ T = $Status.Plan; F = 'Gray' }, @{ T = '  | Hardware: '; F = 'DarkGray' }, @{ T = $Status.HwState; F = $hwColor }
    Write-WOTuiSegments -Inner $inner -Left $ramSegs

    Write-WOTuiBorder -Left $b.LT -Right $b.RT -Inner $inner -SplitAt $leftW -SplitChar $b.TT
    for ($r = 0; $r -lt $Layout.Rows; $r++) {
        $lr = if ($r -lt $Layout.Left.Count) { $Layout.Left[$r] } else { $null }
        $rr = if ($r -lt $Layout.Right.Count) { $Layout.Right[$r] } else { $null }
        Write-Host $b.V -NoNewline -ForegroundColor DarkCyan
        foreach ($s in (Get-WOTuiCell -Row $lr -Width $leftW -Selected $Selected)) { if ($s.B) { Write-Host $s.T -NoNewline -ForegroundColor $s.F -BackgroundColor $s.B } else { Write-Host $s.T -NoNewline -ForegroundColor $s.F } }
        Write-Host $b.V -NoNewline -ForegroundColor DarkCyan
        foreach ($s in (Get-WOTuiCell -Row $rr -Width $rightW -Selected $Selected)) { if ($s.B) { Write-Host $s.T -NoNewline -ForegroundColor $s.F -BackgroundColor $s.B } else { Write-Host $s.T -NoNewline -ForegroundColor $s.F } }
        Write-Host $b.V -ForegroundColor DarkCyan
    }
    Write-WOTuiBorder -Left $b.LT -Right $b.RT -Inner $inner -SplitAt $leftW -SplitChar $b.BT

    # Descrição da opção selecionada (quebra em até 2 linhas)
    $help = " $($Selected.Key)  $($Selected.Title): $($Selected.Help)"
    $lines = @()
    $width = $inner - 1
    $rest = $help
    for ($i = 0; $i -lt $helpLines; $i++) {
        if ($rest.Length -le $width -or $i -eq $helpLines - 1) { $lines += $rest; break }
        $cut = $rest.LastIndexOf(' ', $width); if ($cut -lt 10) { $cut = $width }
        $lines += $rest.Substring(0, $cut); $rest = ' ' + $rest.Substring($cut).TrimStart()
    }
    while ($lines.Count -lt $helpLines) { $lines += '' }
    $first = $true
    foreach ($ln in $lines) { Write-WOTuiSegments -Inner $inner -Left @(@{ T = $ln; F = $(if ($first) { 'White' } else { 'Gray' }) }); $first = $false }

    Write-WOTuiBorder -Left $b.LT -Right $b.RT -Inner $inner
    $k = { param($key, $label) @(@{ T = " $key"; F = 'Cyan' }, @{ T = " $label "; F = 'DarkGray' }) }
    $footer = @() + (& $k "$($b.Up)$($b.Down)$($b.Left)$($b.Right)" 'navegar') + (& $k 'Enter' 'abrir') + (& $k '01-30' 'atalho') + (& $k 'S' $(if ($global:WO.DryRun) { 'sair da simulação' } else { 'simulação' })) + (& $k 'R' 'atualizar') + (& $k 'C' 'menu clássico') + (& $k 'Q' 'sair')
    Write-WOTuiSegments -Inner $inner -Left $footer
    Write-WOTuiBorder -Left $b.BL -Right $b.BR -Inner $inner -NoNewline
}

function Find-WOTuiNeighbor {
    <# Item da outra coluna na linha mais próxima (setas esquerda/direita). #>
    param([Parameter(Mandatory)] $Layout, [Parameter(Mandatory)] $Selected)
    $fromLeft = $Selected.Column -eq 1
    $src = if ($fromLeft) { $Layout.Left } else { $Layout.Right }
    $dst = if ($fromLeft) { $Layout.Right } else { $Layout.Left }
    $row = 0; for ($i = 0; $i -lt $src.Count; $i++) { if ($src[$i].Item -and $src[$i].Item.Key -eq $Selected.Key) { $row = $i; break } }
    $best = $null; $dist = [int]::MaxValue
    for ($i = 0; $i -lt $dst.Count; $i++) { if ($dst[$i].Type -eq 'Item' -and [math]::Abs($i - $row) -lt $dist) { $dist = [math]::Abs($i - $row); $best = $dst[$i].Item } }
    if ($best) { return $best } else { return $Selected }
}

function Start-WOTuiMenu {
    <# Laço da tela. Retorna 'Exit' ou 'Classic'. #>
    param([Parameter(Mandatory)] [object[]] $Items, [Parameter(Mandatory)] [scriptblock] $Invoke)
    $layout = Get-WOTuiRows -Items $Items
    $nav = @($layout.Nav)
    $sel = 0
    $status = Get-WOTuiStatus
    $digits = ''; $digitTime = Get-Date
    $minute = (Get-Date).Minute
    $oldTitle = $Host.UI.RawUI.WindowTitle
    try { $Host.UI.RawUI.WindowTitle = "Windows Gaming Optimizer v$($global:WO.Version)" } catch { }
    try {
        [Console]::CursorVisible = $false
        Clear-Host
        $redraw = $true
        while ($true) {
            if ($redraw) {
                if ([Console]::WindowWidth -lt 80 -or [Console]::WindowHeight -lt (Get-WOTuiRequiredHeight $layout)) {
                    Clear-Host
                    Write-Host ("  Janela pequena demais ({0}x{1}). Aumente para pelo menos 80x{2} ou pressione C para o menu clássico." -f [Console]::WindowWidth, [Console]::WindowHeight, (Get-WOTuiRequiredHeight $layout)) -ForegroundColor Yellow
                } else { Show-WOTuiScreen -Layout $layout -Selected $nav[$sel] -Status $status }
                $redraw = $false
            }
            if (-not [Console]::KeyAvailable) {
                Start-Sleep -Milliseconds 40
                if ($digits -and ((Get-Date) - $digitTime).TotalMilliseconds -gt 900) { $digits = '' }
                if ((Get-Date).Minute -ne $minute) { $minute = (Get-Date).Minute; $redraw = $true }
                continue
            }
            $key = [Console]::ReadKey($true)
            $redraw = $true
            switch ($key.Key) {
                'UpArrow' { $sel = ($sel - 1 + $nav.Count) % $nav.Count; continue }
                'DownArrow' { $sel = ($sel + 1) % $nav.Count; continue }
                { $_ -in 'LeftArrow', 'RightArrow' } { $n = Find-WOTuiNeighbor -Layout $layout -Selected $nav[$sel]; $sel = [array]::IndexOf($nav, $n); continue }
                'Home' { $sel = 0; continue }
                'End' { $sel = $nav.Count - 1; continue }
                'Escape' { return 'Exit' }
                'Enter' {
                    [Console]::CursorVisible = $true
                    Clear-Host
                    & $Invoke $nav[$sel]
                    [Console]::CursorVisible = $false
                    $status = Get-WOTuiStatus
                    Clear-Host
                    continue
                }
            }
            $ch = "$($key.KeyChar)".ToUpper()
            if ($ch -eq 'Q') { return 'Exit' }
            if ($ch -eq 'C') { return 'Classic' }
            if ($ch -eq 'R') { $status = Get-WOTuiStatus; Clear-Host; continue }
            if ($ch -eq 'S') { $global:WO.DryRun = -not $global:WO.DryRun; Write-WOLog -Level INFO -Message "Modo simulação: $($global:WO.DryRun)"; continue }
            if ($ch -match '^\d$') {
                if (((Get-Date) - $digitTime).TotalMilliseconds -gt 900 -or $digits.Length -ge 2) { $digits = '' }
                $digits += $ch; $digitTime = Get-Date
                $target = $nav | Where-Object { $_.Key -eq $digits.PadLeft(2, '0') } | Select-Object -First 1
                if ($target) { $sel = [array]::IndexOf($nav, $target) }
            }
        }
    } finally {
        [Console]::CursorVisible = $true
        try { $Host.UI.RawUI.WindowTitle = $oldTitle } catch { }
        Clear-Host
    }
}
