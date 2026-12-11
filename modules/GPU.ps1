#requires -Version 5.1
<#
.SYNOPSIS
    Otimizações de GPU por fabricante (NVIDIA, AMD, Intel) usando apenas interfaces documentadas.

.DESCRIPTION
    Automatizado (configurações do Windows, documentadas pela Microsoft):
      - Agendamento de GPU acelerado por hardware (HAGS), quando GPU + driver suportam.
      - Otimizações para jogos em janela (flip model / SwapEffectUpgrade) no Windows 11.
      - Gravação em segundo plano do Xbox Game Bar.
      - GPU preferencial por aplicativo (notebooks com gráficos híbridos).
    NÃO automatizado (sem API documentada; vira instrução no relatório):
      - Painel NVIDIA / AMD Adrenalin / Intel Graphics Software (baixa latência, energia, cache de shaders).
    Nunca executa overclock, undervolt, alteração de limites de energia ou limpeza de cache de shaders.
#>

$global:WOGpuPrefKey = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
$global:WOGraphicsDriversKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'

function Test-WOHagsSupported {
    <# Retorna $null se HAGS é suportado, ou o motivo. Requisitos: Win10 2004+, WDDM 2.7+, GPU compatível. #>
    param($hw)
    if ($hw.OS.Build -lt 19041) { return 'Requer Windows 10 versão 2004 (build 19041) ou superior.' }
    $candidates = @($hw.GPUs | Where-Object {
            ($_.Vendor -eq 'NVIDIA' -and $_.Name -match 'GTX 1[06]\d{2}|RTX|Quadro (P|RTX)|RTX A\d') -or
            ($_.Vendor -eq 'AMD' -and $_.Name -match 'RX ?(5[3-7]\d{2}|6\d{3}|7\d{3}|9\d{3})') -or
            ($_.Vendor -eq 'Intel' -and $_.Name -match 'Arc')
        })
    if ($candidates.Count -eq 0) { return 'Nenhuma GPU com suporte conhecido a HAGS (NVIDIA GTX 10+/RTX, AMD RX 5000+, Intel Arc).' }
    $wddmOk = @($candidates | Where-Object { $_.Wddm -ge 2.7 })
    if ($wddmOk.Count -eq 0) { return 'Driver de vídeo abaixo do WDDM 2.7: atualize o driver da GPU.' }
    return $null
}

function Get-WODirectXGlobalSettings {
    $raw = Get-WORegistryValue -Path $global:WOGpuPrefKey -Name 'DirectXUserGlobalSettings'
    $map = [ordered]@{}
    if ($raw) {
        foreach ($pair in ("$raw" -split ';')) {
            if ($pair -match '^\s*([^=]+)=(.*)$') { $map[$Matches[1].Trim()] = $Matches[2].Trim() }
        }
    }
    return $map
}

function ConvertTo-WODirectXSettingsString {
    param([System.Collections.IDictionary] $Map)
    return (($Map.Keys | ForEach-Object { "$_=$($Map[$_])" }) -join ';') + ';'
}

# ---------------------------------------------------------------------------
# Catálogo
# ---------------------------------------------------------------------------
Register-WOOptimization -Id 'gpu.hags' -Module 'GPU' `
    -Title 'Agendamento de GPU acelerado por hardware (HAGS)' `
    -Description 'Define GraphicsDrivers\HwSchMode = 2 quando GPU e driver suportam.' `
    -Justification 'Move o agendamento de trabalho da GPU para o processador de agendamento da própria GPU, reduzindo overhead de CPU e latência. É requisito do DLSS 3 Frame Generation. Requer reinício. Se notar instabilidade, reverta pela opção [14].' `
    -Evidence 'Recomendada' -RequiresReboot $true -Reference 'https://devblogs.microsoft.com/directx/hardware-accelerated-gpu-scheduling/' `
    -Requirement { param($hw) Test-WOHagsSupported $hw } `
    -IsApplied { param($hw) (Get-WORegistryValue -Path $global:WOGraphicsDriversKey -Name 'HwSchMode') -eq 2 } `
    -Apply { param($hw) Set-WORegistryValue -Path $global:WOGraphicsDriversKey -Name 'HwSchMode' -Value 2 -Type DWord | Out-Null }

Register-WOOptimization -Id 'gpu.windowed-optimizations' -Module 'GPU' `
    -Title 'Otimizações para jogos em janela (Windows 11)' `
    -Description 'Ativa SwapEffectUpgradeEnable=1 em DirectXUserGlobalSettings, preservando as demais opções existentes.' `
    -Justification 'Faz jogos DirectX 10/11 em janela/sem borda usarem o modelo de apresentação flip, reduzindo a latência de apresentação e habilitando VRR e Auto HDR nesses modos. Recurso oficial do Windows 11 (Configurações > Tela > Gráficos).' `
    -Evidence 'Comprovada' -Reference 'https://devblogs.microsoft.com/directx/optimizations-for-windowed-games-in-windows-11/' `
    -Requirement { param($hw) if (-not $hw.OS.IsWin11) { 'Disponível apenas no Windows 11.' } } `
    -IsApplied { param($hw) (Get-WODirectXGlobalSettings)['SwapEffectUpgradeEnable'] -eq '1' } `
    -Apply {
        param($hw)
        $map = Get-WODirectXGlobalSettings
        $map['SwapEffectUpgradeEnable'] = '1'
        Set-WORegistryValue -Path $global:WOGpuPrefKey -Name 'DirectXUserGlobalSettings' -Value (ConvertTo-WODirectXSettingsString $map) -Type String | Out-Null
    }

Register-WOOptimization -Id 'gpu.game-dvr-background' -Module 'GPU' `
    -Title 'Gravação contínua em segundo plano (Xbox Game Bar) desativada' `
    -Description 'Define GameDVR\HistoricalCaptureEnabled = 0. Só altera se estiver ativada. Capturas manuais continuam funcionando.' `
    -Justification 'A gravação contínua ("Gravar o que aconteceu") mantém o codificador de vídeo da GPU e escrita em disco ativos durante todo o jogo, consumindo recursos e podendo causar stutter.' `
    -Evidence 'Comprovada' `
    -IsApplied { param($hw) (Get-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' -Name 'HistoricalCaptureEnabled') -ne 1 } `
    -Apply { param($hw) Set-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' -Name 'HistoricalCaptureEnabled' -Value 0 -Type DWord | Out-Null }

Register-WOOptimization -Id 'gpu.game-dvr-capture-off' -Module 'GPU' `
    -Title 'Captura do Xbox Game Bar desativada (mantém a Game Bar)' `
    -Description 'Define AppCaptureEnabled = 0 e GameConfigStore\GameDVR_Enabled = 0. A Game Bar, o Modo de Jogo e os serviços Xbox são preservados.' `
    -Justification 'Remove os ganchos de captura do Game DVR no processo do jogo. Útil apenas se você não usa a Game Bar para gravar/capturar (use OBS, NVIDIA App ou Adrenalin se precisar). Ganho medido tende a ser pequeno; meça antes e depois.' `
    -Evidence 'Experimental' `
    -IsApplied {
        param($hw)
        ((Get-WORegistryValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled') -eq 0) -and
        ((Get-WORegistryValue 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled') -eq 0)
    } `
    -Apply {
        param($hw)
        Set-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' -Name 'AppCaptureEnabled' -Value 0 -Type DWord | Out-Null
        Set-WORegistryValue -Path 'HKCU:\System\GameConfigStore' -Name 'GameDVR_Enabled' -Value 0 -Type DWord | Out-Null
    }

# ---------------------------------------------------------------------------
# Preferência de GPU por aplicativo
# ---------------------------------------------------------------------------
function Get-WOGpuPreferences {
    $list = @()
    if (-not (Test-Path -LiteralPath $global:WOGpuPrefKey)) { return $list }
    $item = Get-Item -LiteralPath $global:WOGpuPrefKey
    foreach ($name in $item.GetValueNames()) {
        if ($name -eq 'DirectXUserGlobalSettings') { continue }
        $val = "$($item.GetValue($name))"
        $pref = if ($val -match 'GpuPreference=(\d)') { switch ($Matches[1]) { '0' { 'Deixar o Windows decidir' } '1' { 'Economia de energia' } '2' { 'Alto desempenho' } default { $Matches[1] } } } else { $val }
        $list += [pscustomobject]@{ Application = $name; Preference = $pref; Raw = $val }
    }
    return $list
}

function Set-WOAppGpuPreference {
    <# Define GPU de alto desempenho para um executável (mesmo mecanismo de Configurações > Tela > Gráficos). #>
    param([Parameter(Mandatory)] [string] $ExePath)
    if (-not (Test-Path -LiteralPath $ExePath -PathType Leaf) -or $ExePath -notmatch '\.exe$') { Write-WOStatus -Status ERROR -Message "Executável inválido: $ExePath"; return }
    if (-not $global:WO.DryRun) {
        if (-not (Start-WOBackupSession -Reason "GPU preferencial: $(Split-Path $ExePath -Leaf)")) { return }
    }
    try {
        $current = Get-WORegistryValue -Path $global:WOGpuPrefKey -Name $ExePath
        $map = [ordered]@{}
        if ($current) { foreach ($pair in ("$current" -split ';')) { if ($pair -match '^([^=]+)=(.*)$') { $map[$Matches[1]] = $Matches[2] } } }
        $map['GpuPreference'] = '2'
        $r = Set-WORegistryValue -Path $global:WOGpuPrefKey -Name $ExePath -Value (ConvertTo-WODirectXSettingsString $map) -Type String
        if ($r -eq 'Unchanged') { Write-WOStatus -Status SKIPPED -Message 'Preferência já definida como Alto desempenho.' }
        elseif ($r -eq 'Simulated') { Write-WOStatus -Status SIMULATED -Message "GPU de alto desempenho seria definida para $ExePath" }
        else { Write-WOStatus -Status SUCCESS -Message "GPU de alto desempenho definida para $ExePath (reinicie o jogo)." }
    } catch {
        Write-WOStatus -Status ERROR -Message "Falha ao definir preferência de GPU: $($_.Exception.Message)"
    } finally { if ($global:WO.Session) { Stop-WOBackupSession } }
}

# ---------------------------------------------------------------------------
# Análise
# ---------------------------------------------------------------------------
function Get-WOShaderCacheInfo {
    <# Tamanho dos caches de shaders. SOMENTE leitura: limpar força recompilação e causa stutter. #>
    $paths = [ordered]@{
        'DirectX (D3DSCache)' = Join-Path $env:LOCALAPPDATA 'D3DSCache'
        'NVIDIA DXCache'      = Join-Path $env:LOCALAPPDATA 'NVIDIA\DXCache'
        'NVIDIA GLCache'      = Join-Path $env:LOCALAPPDATA 'NVIDIA\GLCache'
        'NVIDIA (LocalLow)'   = Join-Path $env:USERPROFILE 'AppData\LocalLow\NVIDIA\PerDriverVersion\DXCache'
        'AMD DxCache'         = Join-Path $env:LOCALAPPDATA 'AMD\DxCache'
        'AMD DxcCache'        = Join-Path $env:LOCALAPPDATA 'AMD\DxcCache'
        'AMD VkCache'         = Join-Path $env:LOCALAPPDATA 'AMD\VkCache'
        'Intel ShaderCache'   = Join-Path $env:USERPROFILE 'AppData\LocalLow\Intel\ShaderCache'
    }
    $result = @()
    foreach ($k in $paths.Keys) {
        $p = $paths[$k]
        if (Test-Path -LiteralPath $p) {
            $size = (Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
            $result += [pscustomobject]@{ Name = $k; Path = $p; Bytes = [double]$size }
        }
    }
    return $result
}

function Get-WONvidiaSmiInfo {
    $smi = @("$env:SystemRoot\System32\nvidia-smi.exe", "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $smi) { return $null }
    $r = Invoke-WONative -FilePath $smi -Arguments @('--query-gpu=name,driver_version,pstate,power.draw,power.limit,clocks.gr,clocks.max.gr,temperature.gpu,pcie.link.gen.current,pcie.link.gen.max,pcie.link.width.current,pcie.link.width.max', '--format=csv,noheader')
    if ($r.ExitCode -ne 0) { return $null }
    $rows = @()
    foreach ($line in $r.Output) {
        $f = $line -split ',\s*'
        if ($f.Count -ge 12) {
            $rows += [pscustomobject]@{ Name = $f[0]; Driver = $f[1]; PState = $f[2]; Power = $f[3]; PowerLimit = $f[4]; Clock = $f[5]; MaxClock = $f[6]; TempC = $f[7]; PcieGen = "$($f[8])/$($f[9])"; PcieWidth = "x$($f[10])/x$($f[11])" }
        }
    }
    return $rows
}

function Add-WOGpuVendorNotes {
    param($hw)
    foreach ($g in @($hw.GPUs | Where-Object { -not $_.IsVirtual })) {
        if ($null -ne $g.DriverAgeDays -and $g.DriverAgeDays -gt 180 -and $g.Vendor -in 'NVIDIA', 'AMD', 'Intel') {
            Add-WOManualNote -Area "GPU $($g.Vendor)" -Text "Driver de '$($g.Name)' tem $($g.DriverAgeDays) dias. Atualize pelo site/app oficial do fabricante (a ferramenta não baixa drivers)."
        }
        if ($g.Vendor -eq 'Microsoft') { Add-WOManualNote -Area 'GPU' -Text "'$($g.Name)' usa o driver básico da Microsoft: instale o driver oficial do fabricante." }
    }
    if ($hw.GpuVendors -contains 'NVIDIA') {
        Add-WOManualNote -Area 'GPU NVIDIA' -Text 'Use NVIDIA Reflex no jogo quando disponível ("Ativado"; "+Boost" apenas se GPU-bound). Sem Reflex: Painel de Controle NVIDIA > Modo de baixa latência = Ativado.'
        Add-WOManualNote -Area 'GPU NVIDIA' -Text 'Modo de gerenciamento de energia: mantenha "Normal" globalmente; use "Preferir desempenho máximo" apenas no perfil do jogo se houver quedas de clock.'
        Add-WOManualNote -Area 'GPU NVIDIA' -Text 'Tamanho do cache de shader: "Padrão do driver" ou maior (10 GB/Ilimitado) se houver espaço. Não apague o cache: isso causa recompilação e stutter.'
        Add-WOManualNote -Area 'GPU NVIDIA' -Text 'G-SYNC: ative G-SYNC + V-Sync no painel e limite o FPS ~3% abaixo da taxa de atualização (o Reflex já faz isso automaticamente).'
        Add-WOManualNote -Area 'GPU NVIDIA' -Text 'Desative "Instant Replay" no NVIDIA App/GeForce Experience se não usar.'
    }
    if ($hw.GpuVendors -contains 'AMD') {
        Add-WOManualNote -Area 'GPU AMD' -Text 'Adrenalin: ative Radeon Anti-Lag (Anti-Lag 2 nos jogos que suportam). Desative Radeon Chill e Enhanced Sync se notar stutter em jogos competitivos.'
        Add-WOManualNote -Area 'GPU AMD' -Text 'Adrenalin > Gravação: desative "Instant Replay" e "Gravar área de trabalho" se não usar.'
        Add-WOManualNote -Area 'GPU AMD' -Text 'FreeSync: ative no monitor e no Adrenalin e limite o FPS (FRTC/Chill fixo) alguns quadros abaixo da taxa de atualização.'
        Add-WOManualNote -Area 'GPU AMD' -Text 'Cache de shader: mantenha "Otimizado pela AMD". Use "Redefinir cache" somente para corrigir problemas.'
    }
    if ($hw.GpuVendors -contains 'Intel' -and @($hw.GPUs | Where-Object { $_.Vendor -eq 'Intel' -and -not $_.IsIntegrated }).Count -gt 0) {
        Add-WOManualNote -Area 'GPU Intel Arc' -Text 'Ative Resizable BAR (ReBAR) e Above 4G Decoding na BIOS: é praticamente obrigatório para o desempenho das Intel Arc.'
        Add-WOManualNote -Area 'GPU Intel Arc' -Text 'Intel Graphics Software: ative o modo de baixa latência e use XeLL/XeSS nos jogos compatíveis.'
    }
    if ($hw.HybridGraphics) {
        Add-WOManualNote -Area 'GPU (notebook híbrido)' -Text 'Garanta que o jogo use a GPU dedicada: opção [07] > definir GPU preferencial, e, se existir, ative o MUX switch/"modo dGPU" no software do fabricante.'
    }
    Add-WOManualNote -Area 'GPU' -Text 'Resizable BAR / Smart Access Memory: verifique na BIOS e no painel do driver (benefício varia por jogo; obrigatório para Intel Arc).'
}

function Show-WOGpuAnalysis {
    $hw = Get-WOHardwareInfo
    Write-WOHeader 'Análise de GPU'
    foreach ($g in @($hw.GPUs | Where-Object { -not $_.IsVirtual })) {
        Write-WOSection "$($g.Vendor): $($g.Name)"
        Write-WOKeyValue 'Tipo' $(if ($g.IsIntegrated) { 'Integrada' } else { 'Dedicada' })
        Write-WOKeyValue 'VRAM' "$($g.VramGB) GB"
        Write-WOKeyValue 'Driver' ("{0} ({1:yyyy-MM-dd}, {2} dias)" -f $g.DriverVersion, $g.DriverDate, $g.DriverAgeDays) -Color $(if ($g.DriverAgeDays -gt 180) { 'Yellow' } else { 'Gray' })
        Write-WOKeyValue 'WDDM' $g.Wddm
        Write-WOKeyValue 'Modo de vídeo' ("{0} @ {1} Hz" -f $g.Resolution, $g.RefreshRate)
    }
    $smi = Get-WONvidiaSmiInfo
    if ($smi) {
        Write-WOSection 'nvidia-smi (leitura)'
        foreach ($s in $smi) {
            Write-WOKeyValue 'P-State / Clock' ("{0} / {1} (máx {2})" -f $s.PState, $s.Clock, $s.MaxClock)
            Write-WOKeyValue 'Energia / limite' ("{0} / {1}" -f $s.Power, $s.PowerLimit)
            Write-WOKeyValue 'Temperatura' "$($s.TempC) °C"
            Write-WOKeyValue 'PCIe (atual/máx)' ("Gen {0}  largura {1}" -f $s.PcieGen, $s.PcieWidth)
            Write-Host '  (Em repouso, o link PCIe reduz geração/largura para economizar energia; isso é normal.)' -ForegroundColor DarkGray
        }
    }

    Write-WOSection 'Configurações do Windows'
    $hags = Get-WORegistryValue -Path $global:WOGraphicsDriversKey -Name 'HwSchMode'
    $hagsReason = Test-WOHagsSupported $hw
    Write-WOKeyValue 'HAGS' $(if ($hagsReason) { "não suportado ($hagsReason)" } elseif ($hags -eq 2) { 'ativado' } elseif ($hags -eq 1) { 'desativado' } else { 'padrão do driver' })
    $dx = Get-WODirectXGlobalSettings
    Write-WOKeyValue 'Otimizações p/ jogos em janela' $(if (-not $hw.OS.IsWin11) { 'n/d (Windows 10)' } elseif ($dx['SwapEffectUpgradeEnable'] -eq '1') { 'ativadas' } else { 'padrão/desativadas' })
    Write-WOKeyValue 'VRR do Windows' $(if ($dx['VRROptimizeEnable'] -eq '0') { 'desativado' } else { 'padrão' })
    $hist = Get-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' -Name 'HistoricalCaptureEnabled'
    Write-WOKeyValue 'Gravação em segundo plano' $(if ($hist -eq 1) { 'ATIVADA (consome GPU/disco)' } else { 'desativada' }) -Color $(if ($hist -eq 1) { 'Yellow' } else { 'Green' })
    $cap = Get-WORegistryValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' -Name 'AppCaptureEnabled'
    Write-WOKeyValue 'Captura da Game Bar' $(if ($cap -eq 0) { 'desativada' } else { 'ativada' })

    Write-WOSection 'Software de gravação/overlay em execução'
    $recorders = @{ 'NVIDIA Share' = 'NVIDIA Share/Overlay (Instant Replay)'; 'nvsphelper64' = 'NVIDIA ShadowPlay helper'; 'AMDRSServ' = 'AMD Adrenalin (ReLive)'; 'RadeonSoftware' = 'AMD Adrenalin'; 'obs64' = 'OBS Studio'; 'GameBar' = 'Xbox Game Bar'; 'Discord' = 'Discord (overlay)'; 'MSIAfterburner' = 'MSI Afterburner'; 'RTSS' = 'RivaTuner Statistics Server' }
    $running = @(Get-Process -ErrorAction SilentlyContinue | Select-Object -ExpandProperty ProcessName -Unique)
    $any = $false
    foreach ($k in $recorders.Keys) { if ($running -contains $k) { Write-Host "  - $($recorders[$k])" -ForegroundColor Gray; $any = $true } }
    if (-not $any) { Write-Host '  Nenhum detectado.' -ForegroundColor DarkGray }

    Write-WOSection 'Cache de shaders (preservado - não é limpo)'
    foreach ($c in Get-WOShaderCacheInfo) { Write-WOKeyValue $c.Name (Format-WOBytes $c.Bytes) }

    Write-WOSection 'GPU preferencial por aplicativo'
    $prefs = @(Get-WOGpuPreferences)
    if ($prefs.Count -eq 0) { Write-Host '  Nenhuma preferência definida (o Windows decide).' -ForegroundColor DarkGray }
    foreach ($p in $prefs) { Write-Host ("  {0,-22} {1}" -f $p.Preference, $p.Application) -ForegroundColor Gray }

    Add-WOGpuVendorNotes $hw
    Show-WOManualNotes
}
