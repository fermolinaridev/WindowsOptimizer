#requires -Version 5.1
<#
.SYNOPSIS
    Detecção de hardware e sistema operacional (somente leitura).

.DESCRIPTION
    Coleta SO, CPU (incluindo arquitetura híbrida e múltiplos CCDs via GetSystemCpuSetInformation),
    GPU(s) e versão WDDM, RAM, chassi/bateria/Modern Standby (CallNtPowerInformation),
    armazenamento e rede. O resultado fica em cache em $global:WO.Hardware e é usado pelos
    demais módulos para NÃO aplicar ajustes incompatíveis com o hardware.
#>

function Initialize-WONativeHelpers {
    if ('WOWin32.Native' -as [type]) { return $true }
    $code = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
namespace WOWin32 {
    public static class Native {
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetSystemCpuSetInformation(IntPtr information, uint bufferLength, out uint returnedLength, IntPtr process, uint flags);

        [DllImport("powrprof.dll")]
        private static extern uint CallNtPowerInformation(int informationLevel, IntPtr inputBuffer, uint inputBufferLength, IntPtr outputBuffer, uint outputBufferLength);

        // Retorna [EfficiencyClass, LastLevelCacheIndex, CoreIndex, Group] para cada processador lógico.
        public static int[][] GetCpuSets() {
            uint len = 0;
            GetSystemCpuSetInformation(IntPtr.Zero, 0, out len, IntPtr.Zero, 0);
            if (len == 0) return new int[0][];
            IntPtr buf = Marshal.AllocHGlobal((int)len);
            try {
                if (!GetSystemCpuSetInformation(buf, len, out len, IntPtr.Zero, 0)) return new int[0][];
                List<int[]> list = new List<int[]>();
                int offset = 0;
                while (offset < len) {
                    int size = Marshal.ReadInt32(buf, offset);
                    int type = Marshal.ReadInt32(buf, offset + 4);
                    if (size <= 0) break;
                    if (type == 0) {
                        short group = Marshal.ReadInt16(buf, offset + 12);
                        byte core = Marshal.ReadByte(buf, offset + 15);
                        byte llc = Marshal.ReadByte(buf, offset + 16);
                        byte eff = Marshal.ReadByte(buf, offset + 18);
                        list.Add(new int[] { eff, llc, core, group });
                    }
                    offset += size;
                }
                return list.ToArray();
            } finally { Marshal.FreeHGlobal(buf); }
        }

        // SYSTEM_POWER_CAPABILITIES (76 bytes). Nível 4 = SystemPowerCapabilities.
        public static byte[] GetPowerCapabilities() {
            const int size = 76;
            IntPtr buf = Marshal.AllocHGlobal(size);
            try {
                uint status = CallNtPowerInformation(4, IntPtr.Zero, 0, buf, (uint)size);
                if (status != 0) return null;
                byte[] data = new byte[size];
                Marshal.Copy(buf, data, 0, size);
                return data;
            } finally { Marshal.FreeHGlobal(buf); }
        }
    }
}
'@
    try {
        Add-Type -TypeDefinition $code -Language CSharp -ErrorAction Stop
        return $true
    } catch {
        Write-WOLog -Level WARNING -Message "Não foi possível carregar helpers nativos: $($_.Exception.Message)"
        return $false
    }
}

function Get-WOOSInfo {
    $cv = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $os = Get-WOCim -ClassName Win32_OperatingSystem
    $build = [int](Get-WORegistryValue -Path $cv -Name 'CurrentBuildNumber')
    $ubr = Get-WORegistryValue -Path $cv -Name 'UBR'
    $display = Get-WORegistryValue -Path $cv -Name 'DisplayVersion'
    if (-not $display) { $display = Get-WORegistryValue -Path $cv -Name 'ReleaseId' }
    $caption = if ($os) { $os.Caption } else { Get-WORegistryValue -Path $cv -Name 'ProductName' }
    $isWin11 = $build -ge 22000
    $selfHost = 'HKLM:\SOFTWARE\Microsoft\WindowsSelfHost\Applicability'
    $branch = Get-WORegistryValue -Path $selfHost -Name 'BranchName'
    $preview = Get-WORegistryValue -Path $selfHost -Name 'EnablePreviewBuilds'
    $isInsider = ((-not [string]::IsNullOrWhiteSpace("$branch")) -and "$branch" -ne 'Retail') -or ($preview -and $preview -ne 0)
    # ProductName no registro ainda diz "Windows 10" em builds do Windows 11.
    if ($isWin11 -and $caption -match 'Windows 10') { $caption = $caption -replace 'Windows 10', 'Windows 11' }
    return [pscustomobject]@{
        Caption        = $caption
        Edition        = Get-WORegistryValue -Path $cv -Name 'EditionID'
        DisplayVersion = $display
        Build          = $build
        UBR            = $ubr
        IsWin11        = $isWin11
        IsInsider      = [bool]$isInsider
        InsiderBranch  = $branch
        IsSupported    = ($build -ge 17763)
        Architecture   = $env:PROCESSOR_ARCHITECTURE
        InstallDate    = if ($os) { $os.InstallDate } else { $null }
        LastBoot       = if ($os) { $os.LastBootUpTime } else { $null }
    }
}

function Get-WOCpuInfo {
    $p = @(Get-WOCim -ClassName Win32_Processor)
    $first = $p | Select-Object -First 1
    $name = if ($first) { ($first.Name -replace '\s+', ' ').Trim() } else { $env:PROCESSOR_IDENTIFIER }
    $vendor = if ($name -match 'Intel') { 'Intel' } elseif ($name -match 'AMD|Ryzen|Threadripper|EPYC') { 'AMD' } elseif ($name -match 'Snapdragon|Qualcomm') { 'Qualcomm' } else { 'Other' }

    $effClasses = 0; $llcCount = 0; $source = 'heurística'
    if (Initialize-WONativeHelpers) {
        try {
            $sets = [WOWin32.Native]::GetCpuSets()
            if ($sets.Length -gt 0) {
                $effClasses = @($sets | ForEach-Object { $_[0] } | Sort-Object -Unique).Count
                $llcCount = @($sets | ForEach-Object { "$($_[3])-$($_[1])" } | Sort-Object -Unique).Count
                $source = 'GetSystemCpuSetInformation'
            }
        } catch { Write-WOLog -Level DEBUG -Message "CpuSets: $($_.Exception.Message)" }
    }
    $isHybrid = if ($effClasses -gt 0) { $effClasses -gt 1 } else { $name -match 'Core\(TM\) i\d-1[2-4]\d{3}|Core\(TM\) Ultra|Core Ultra' }
    $isX3D = $name -match 'X3D'
    # Ryzen X3D com dois CCDs (ex.: 7900X3D/7950X3D/9900X3D/9950X3D): o agendamento depende do
    # driver AMD 3D V-Cache Performance Optimizer + Game Mode + plano Equilibrado.
    $dualCcdX3D = $isX3D -and ($llcCount -gt 1 -or $name -match '(79[05]0|99[05]0)X3D')

    return [pscustomobject]@{
        Name           = $name
        Vendor         = $vendor
        Sockets        = $p.Count
        Cores          = ($p | Measure-Object -Property NumberOfCores -Sum).Sum
        Threads        = ($p | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum
        MaxClockMHz    = if ($first) { $first.MaxClockSpeed } else { $null }
        IsHybrid       = [bool]$isHybrid
        EfficiencyClasses = $effClasses
        CacheDomains   = $llcCount
        IsX3D          = [bool]$isX3D
        IsDualCcdX3D   = [bool]$dualCcdX3D
        TopologySource = $source
        VirtualizationFirmware = if ($first) { $first.VirtualizationFirmwareEnabled } else { $null }
    }
}

function Get-WOWddmVersion {
    <# Deduz a versão WDDM a partir do primeiro campo da versão do driver (convenção da Microsoft: 27=2.7, 30=3.0, 31=3.1, 32=3.2...). #>
    param([string] $DriverVersion)
    if ($DriverVersion -notmatch '^(\d+)\.') { return $null }
    $major = [int]$Matches[1]
    if ($major -ge 30 -and $major -lt 40) { return [decimal]('3.' + ($major - 30)) }
    if ($major -ge 20 -and $major -lt 30) { return [decimal]('2.' + ($major - 20)) }
    return $null
}

function Get-WOGpuInfo {
    $classKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    $regInfo = @()
    try {
        foreach ($k in Get-ChildItem -LiteralPath $classKey -ErrorAction Stop | Where-Object { $_.PSChildName -match '^\d{4}$' }) {
            $regInfo += [pscustomobject]@{
                Desc = $k.GetValue('DriverDesc')
                Mem  = $k.GetValue('HardwareInformation.qwMemorySize')
                Mem2 = $k.GetValue('HardwareInformation.MemorySize')
            }
        }
    } catch { }

    $list = @()
    foreach ($vc in @(Get-WOCim -ClassName Win32_VideoController)) {
        $pnp = "$($vc.PNPDeviceID)"
        $vendor = if ($pnp -match 'VEN_10DE') { 'NVIDIA' } elseif ($pnp -match 'VEN_1002|VEN_1022') { 'AMD' } elseif ($pnp -match 'VEN_8086') { 'Intel' }
        elseif ($vc.Name -match 'Microsoft Basic|Basic Display') { 'Microsoft' } else { 'Other' }
        $vram = $null
        $r = $regInfo | Where-Object { $_.Desc -eq $vc.Name } | Select-Object -First 1
        if ($r) {
            if ($r.Mem) { $vram = [math]::Round([double]$r.Mem / 1GB, 1) }
            elseif ($r.Mem2 -is [int] -or $r.Mem2 -is [long]) { $vram = [math]::Round([double]([uint32]$r.Mem2) / 1GB, 1) }
        }
        if (-not $vram -and $vc.AdapterRAM) { $vram = [math]::Round([double]([uint32]$vc.AdapterRAM) / 1GB, 1) }
        # Adaptadores sem ID PCI (ROOT\, SWD\...) são virtuais: espelhamento de tela, acesso remoto, etc.
        $isVirtual = ($pnp -notmatch '^PCI\\')
        $integrated = switch ($vendor) {
            'NVIDIA' { $false }
            'Intel' { -not ($vc.Name -match 'Arc\s?(\(TM\))?\s[AB]\d{3}') }
            'AMD' { $vc.Name -match 'Radeon\s?(\(TM\))?\s?Graphics$|Radeon\s?(\(TM\))?\s?Vega|Vega \d+ Graphics|Radeon\s?(\(TM\))?\s?\d{3}M\b|Radeon\s?(\(TM\))?\s?[78]\d0M' }
            default { $true }
        }
        if ($isVirtual) { $vendor = if ($vendor -in 'NVIDIA', 'AMD', 'Intel') { $vendor } else { 'Virtual' } }
        $driverDate = $null
        if ($vc.DriverDate) { try { $driverDate = [datetime]$vc.DriverDate } catch { } }
        $list += [pscustomobject]@{
            Name          = $vc.Name
            Vendor        = $vendor
            PnpId         = $pnp
            DriverVersion = $vc.DriverVersion
            DriverDate    = $driverDate
            DriverAgeDays = if ($driverDate) { [int]((Get-Date) - $driverDate).TotalDays } else { $null }
            Wddm          = Get-WOWddmVersion -DriverVersion $vc.DriverVersion
            VramGB        = $vram
            IsIntegrated  = [bool]$integrated
            IsVirtual     = [bool]$isVirtual
            RefreshRate   = $vc.CurrentRefreshRate
            Resolution    = if ($vc.CurrentHorizontalResolution) { "$($vc.CurrentHorizontalResolution)x$($vc.CurrentVerticalResolution)" } else { $null }
            Status        = $vc.Status
        }
    }
    return $list
}

function Get-WOMemoryInfo {
    $cs = Get-WOCim -ClassName Win32_ComputerSystem
    $mods = @(Get-WOCim -ClassName Win32_PhysicalMemory)
    $modules = @($mods | ForEach-Object {
            [pscustomobject]@{
                Slot            = $_.DeviceLocator
                CapacityGB      = [math]::Round([double]$_.Capacity / 1GB, 1)
                RatedSpeed      = $_.Speed
                ConfiguredSpeed = $_.ConfiguredClockSpeed
                Type            = switch ([int]$_.SMBIOSMemoryType) { 26 { 'DDR4' } 34 { 'DDR5' } 24 { 'DDR3' } 30 { 'LPDDR4' } 35 { 'LPDDR5' } default { "Tipo $($_.SMBIOSMemoryType)" } }
                Manufacturer    = "$($_.Manufacturer)".Trim()
                PartNumber      = "$($_.PartNumber)".Trim()
            } })
    $type = ($modules | Select-Object -First 1).Type
    $configured = ($modules | Measure-Object -Property ConfiguredSpeed -Minimum).Minimum
    # Velocidades padrão JEDEC típicas: abaixo/igual a elas é possível que XMP/EXPO esteja desativado.
    $jedecCeiling = switch ($type) { 'DDR4' { 2666 } 'DDR5' { 4800 } default { 0 } }
    return [pscustomobject]@{
        TotalGB          = if ($cs) { [math]::Round([double]$cs.TotalPhysicalMemory / 1GB, 1) } else { $null }
        Modules          = $modules
        ModuleCount      = $modules.Count
        Type             = $type
        ConfiguredSpeed  = $configured
        PossiblyJedecOnly = ($jedecCeiling -gt 0 -and $configured -and $configured -le $jedecCeiling)
    }
}

function Get-WOChassisInfo {
    $enclosure = Get-WOCim -ClassName Win32_SystemEnclosure
    $types = @($enclosure | ForEach-Object { $_.ChassisTypes } | Where-Object { $_ })
    $laptopTypes = 8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32
    $battery = @(Get-WOCim -ClassName Win32_Battery)
    $caps = $null
    if (Initialize-WONativeHelpers) { try { $caps = [WOWin32.Native]::GetPowerCapabilities() } catch { } }
    $aoac = $false; $lid = $false; $batteriesPresent = $false
    if ($caps) { $lid = [bool]$caps[2]; $aoac = [bool]$caps[20]; $batteriesPresent = [bool]$caps[30] }
    $onAC = $true
    # BatteryStatus: 1 = descarregando; 2 = na tomada; 3 = carga completa; 6-9 = carregando.
    if ($battery.Count -gt 0) { $onAC = (@($battery | Where-Object { @(2, 3, 6, 7, 8, 9) -contains [int]$_.BatteryStatus }).Count -gt 0) }
    $isLaptop = (@($types | Where-Object { $laptopTypes -contains [int]$_ }).Count -gt 0) -or $lid -or ($battery.Count -gt 0 -and $batteriesPresent)
    $cs = Get-WOCim -ClassName Win32_ComputerSystem
    return [pscustomobject]@{
        ChassisTypes  = $types
        IsLaptop      = [bool]$isLaptop
        HasBattery    = ($battery.Count -gt 0 -or $batteriesPresent)
        OnAC          = [bool]$onAC
        ModernStandby = [bool]$aoac
        LidPresent    = [bool]$lid
        Manufacturer  = if ($cs) { $cs.Manufacturer } else { $null }
        Model         = if ($cs) { $cs.Model } else { $null }
        IsVirtualMachine = ($cs -and ("$($cs.Model) $($cs.Manufacturer)" -match 'Virtual|VMware|VirtualBox|QEMU|KVM|Hyper-V|Xen'))
    }
}

function Get-WODiskInfo {
    $systemDiskNumber = $null
    try { $systemDiskNumber = (Get-Partition -DriveLetter ($env:SystemDrive.TrimEnd(':')) -ErrorAction Stop | Get-Disk -ErrorAction Stop).Number } catch { }
    $list = @()
    try {
        foreach ($d in Get-PhysicalDisk -ErrorAction Stop) {
            $media = "$($d.MediaType)"
            if ($media -eq 'Unspecified' -or -not $media) {
                if ("$($d.BusType)" -eq 'NVMe') { $media = 'SSD' }
                elseif ($d.SpindleSpeed -eq 0) { $media = 'SSD' }
                elseif ($d.SpindleSpeed -gt 0) { $media = 'HDD' }
            }
            $isExternal = ("$($d.BusType)" -in 'USB', 'SD', 'MMC')
            $kind = if ("$($d.BusType)" -eq 'NVMe') { 'NVMe' } elseif ($isExternal) { "Removível/externo ($($d.BusType))" } elseif ($media -eq 'SSD') { 'SSD SATA' } elseif ($media -eq 'HDD') { 'HDD' } else { 'Desconhecido' }
            $list += [pscustomobject]@{
                Number       = [int]$d.DeviceId
                FriendlyName = $d.FriendlyName
                MediaType    = $media
                Kind         = $kind
                BusType      = "$($d.BusType)"
                SizeGB       = [math]::Round([double]$d.Size / 1GB, 0)
                Health       = "$($d.HealthStatus)"
                Operational  = "$($d.OperationalStatus)"
                IsExternal   = $isExternal
                IsSystem     = ($null -ne $systemDiskNumber -and [int]$d.DeviceId -eq [int]$systemDiskNumber)
            }
        }
    } catch {
        Write-WOLog -Level WARNING -Message "Get-PhysicalDisk falhou: $($_.Exception.Message)"
        foreach ($d in @(Get-WOCim -ClassName Win32_DiskDrive)) {
            $list += [pscustomobject]@{ Number = $d.Index; FriendlyName = $d.Model; MediaType = "$($d.MediaType)"; Kind = 'Desconhecido'; BusType = $d.InterfaceType; SizeGB = [math]::Round([double]$d.Size / 1GB, 0); Health = $d.Status; Operational = $d.Status; IsExternal = ("$($d.InterfaceType)" -eq 'USB'); IsSystem = $false }
        }
    }
    return $list
}

function Get-WONetworkAdapterType {
    param($Adapter)
    $desc = "$($Adapter.InterfaceDescription) $($Adapter.Name)"
    if ($desc -match 'TAP-|WireGuard|Wintun|OpenVPN|VPN|Tunnel|NordLynx|ZeroTier|Tailscale|Fortinet|Cisco AnyConnect|PANGP|Radmin|Hamachi') { return 'VPN' }
    if ($Adapter.Virtual -or $desc -match 'Hyper-V|vEthernet|VirtualBox|VMware|Loopback') { return 'Virtual' }
    if ("$($Adapter.PhysicalMediaType)" -match '802\.11' -or "$($Adapter.NdisPhysicalMedium)" -eq '9' -or $desc -match 'Wi-?Fi|Wireless|WLAN|802\.11') { return 'WiFi' }
    if ("$($Adapter.MediaType)" -eq '802.3') { return 'Ethernet' }
    return 'Outro'
}

function Get-WONetworkInfo {
    $adapters = @()
    $active = $null
    try {
        $all = @(Get-NetAdapter -ErrorAction Stop)
        foreach ($a in $all) {
            $adapters += [pscustomobject]@{
                Name = $a.Name; Description = $a.InterfaceDescription; IfIndex = $a.ifIndex; Status = "$($a.Status)"
                Type = Get-WONetworkAdapterType -Adapter $a; LinkSpeed = $a.LinkSpeed; MacAddress = $a.MacAddress
                DriverVersion = $a.DriverVersion; DriverDate = $a.DriverDate
            }
        }
        $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object { $_.RouteMetric + (Get-NetIPInterface -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).InterfaceMetric })
        foreach ($r in $routes) {
            $cand = $adapters | Where-Object { $_.IfIndex -eq $r.ifIndex -and $_.Status -eq 'Up' } | Select-Object -First 1
            if ($cand) {
                $active = $cand | Select-Object *, @{ n = 'Gateway'; e = { $r.NextHop } }
                break
            }
        }
    } catch { Write-WOLog -Level WARNING -Message "Falha ao enumerar adaptadores: $($_.Exception.Message)" }
    $vpnUp = @($adapters | Where-Object { $_.Type -eq 'VPN' -and $_.Status -eq 'Up' })
    $ipv6 = $false
    if ($active) { try { $ipv6 = @(Get-NetIPAddress -InterfaceIndex $active.IfIndex -AddressFamily IPv6 -ErrorAction Stop | Where-Object { $_.PrefixOrigin -ne 'WellKnown' -and $_.IPAddress -notlike 'fe80*' }).Count -gt 0 } catch { } }
    return [pscustomobject]@{ Adapters = $adapters; Active = $active; VpnActive = ($vpnUp.Count -gt 0); VpnAdapters = $vpnUp; HasGlobalIPv6 = $ipv6 }
}

function Get-WOSecurityInfo {
    <# Recursos que devem ser PRESERVADOS (apenas relatados). #>
    $dg = Get-WOCim -ClassName Win32_DeviceGuard -Namespace 'root/Microsoft/Windows/DeviceGuard'
    $vbs = $null; $hvci = $null
    if ($dg) {
        $vbs = switch ([int]$dg.VirtualizationBasedSecurityStatus) { 0 { 'Desativado' } 1 { 'Habilitado (não em execução)' } 2 { 'Em execução' } default { '?' } }
        $hvci = (@($dg.SecurityServicesRunning) -contains 2)
    }
    $anti = @()
    $p = $global:WO.Config['protected']
    $patterns = if ($p) { @($p.AntiCheatServices) } else { @('vgc', 'vgk', 'EasyAntiCheat*', 'BEService', 'FACEIT*') }
    foreach ($svc in @(Get-Service -ErrorAction SilentlyContinue)) {
        foreach ($pat in $patterns) { if ($svc.Name -like $pat) { $anti += $svc.Name; break } }
    }
    $hyperV = $null; $wsl = $null
    $hyperV = (Get-WOServiceStartType -Name 'vmcompute') -ne $null
    $wsl = ((Get-WOServiceStartType -Name 'WslService') -ne $null) -or ((Get-WOServiceStartType -Name 'LxssManager') -ne $null)
    $defender = $null
    try { $mp = Get-MpComputerStatus -ErrorAction Stop; $defender = [bool]$mp.RealTimeProtectionEnabled } catch { }
    return [pscustomobject]@{ VBS = $vbs; HVCI = $hvci; AntiCheat = $anti; HyperVPresent = $hyperV; WslPresent = $wsl; DefenderRealtime = $defender }
}

function Get-WOHardwareInfo {
    <# Retorna (e mantém em cache) o inventário completo. Use -Refresh para recoletar. #>
    param([switch] $Refresh)
    if ($global:WO.Hardware -and -not $Refresh) { return $global:WO.Hardware }
    Write-Host '  Detectando hardware e sistema...' -ForegroundColor DarkGray
    $os = Get-WOOSInfo
    $cpu = Get-WOCpuInfo
    $gpus = @(Get-WOGpuInfo)
    $mem = Get-WOMemoryInfo
    $chassis = Get-WOChassisInfo
    $disks = @(Get-WODiskInfo)
    $net = Get-WONetworkInfo
    $sec = Get-WOSecurityInfo
    $physical = @($gpus | Where-Object { -not $_.IsVirtual })
    $discrete = @($physical | Where-Object { -not $_.IsIntegrated -and $_.Vendor -in 'NVIDIA', 'AMD', 'Intel' })
    $primary = if ($discrete.Count -gt 0) { $discrete[0] } else { $physical | Where-Object { $_.Vendor -ne 'Microsoft' } | Select-Object -First 1 }
    $internalDisks = @($disks | Where-Object { -not $_.IsExternal })
    $hw = [pscustomobject]@{
        CollectedAt     = Get-Date
        OS              = $os
        CPU             = $cpu
        GPUs            = $gpus
        PrimaryGpu      = $primary
        GpuVendors      = @($physical | ForEach-Object { $_.Vendor } | Sort-Object -Unique)
        HybridGraphics  = ($discrete.Count -gt 0 -and @($physical | Where-Object { $_.IsIntegrated -and $_.Vendor -in 'NVIDIA', 'AMD', 'Intel' }).Count -gt 0)
        Memory          = $mem
        Chassis         = $chassis
        Disks           = $disks
        HasHDD          = (@($internalDisks | Where-Object { $_.MediaType -eq 'HDD' }).Count -gt 0)
        HasSSD          = (@($internalDisks | Where-Object { $_.MediaType -eq 'SSD' }).Count -gt 0)
        Network         = $net
        Security        = $sec
    }
    $global:WO.Hardware = $hw
    Write-WOLog -Level INFO -Message ("Hardware: OS={0} build {1}; CPU={2} (híbrida={3}, X3D={4}, cache domains={5}); GPU={6}; RAM={7} GB; Laptop={8}; ModernStandby={9}" -f `
            $os.Caption, $os.Build, $cpu.Name, $cpu.IsHybrid, $cpu.IsX3D, $cpu.CacheDomains, (($gpus | ForEach-Object { $_.Name }) -join '; '), $mem.TotalGB, $chassis.IsLaptop, $chassis.ModernStandby)
    return $hw
}

function Show-WOHardwareSummary {
    param($Hardware = (Get-WOHardwareInfo))
    $h = $Hardware
    Write-WOSection 'Sistema operacional'
    Write-WOKeyValue 'Sistema' $h.OS.Caption
    Write-WOKeyValue 'Versão / Build' ("{0} / {1}.{2}" -f $h.OS.DisplayVersion, $h.OS.Build, $h.OS.UBR)
    Write-WOKeyValue 'Edição' $h.OS.Edition
    if ($h.OS.IsInsider) { Write-WOKeyValue 'Windows Insider' "Sim ($($h.OS.InsiderBranch)): telemetria não será reduzida" -Color Yellow }
    if (-not $h.OS.IsSupported) { Write-WOStatus -Status WARNING -Message 'Build anterior ao Windows 10 1809: várias verificações podem não estar disponíveis.' -NoRecord }

    Write-WOSection 'Processador'
    Write-WOKeyValue 'Modelo' $h.CPU.Name
    Write-WOKeyValue 'Núcleos / Threads' ("{0} / {1}" -f $h.CPU.Cores, $h.CPU.Threads)
    Write-WOKeyValue 'Arquitetura híbrida (P/E)' $(if ($h.CPU.IsHybrid) { "Sim ($($h.CPU.EfficiencyClasses) classes)" } else { 'Não' })
    Write-WOKeyValue 'Domínios de cache L3' $h.CPU.CacheDomains
    if ($h.CPU.IsX3D) { Write-WOKeyValue '3D V-Cache' $(if ($h.CPU.IsDualCcdX3D) { 'Sim (dois CCDs: preservar plano Equilibrado + Game Mode)' } else { 'Sim (um CCD)' }) -Color Yellow }

    Write-WOSection 'Placa(s) de vídeo'
    foreach ($g in $h.GPUs) {
        if ($g.IsVirtual) { Write-WOKeyValue 'Adaptador virtual' ("{0} (ignorado nas otimizações)" -f $g.Name) -Color DarkGray; continue }
        $wddm = if ($g.Wddm) { "WDDM $($g.Wddm)" } else { 'WDDM ?' }
        $age = if ($null -ne $g.DriverAgeDays) { "$($g.DriverAgeDays) dias" } else { '?' }
        Write-WOKeyValue $g.Vendor ("{0} | {1} GB | driver {2} ({3}) | {4} | {5}" -f $g.Name, $g.VramGB, $g.DriverVersion, $age, $wddm, $(if ($g.IsIntegrated) { 'integrada' } else { 'dedicada' }))
    }
    if ($h.HybridGraphics) { Write-WOKeyValue 'Gráficos híbridos' 'Sim (iGPU + dGPU): verifique a GPU preferencial por jogo' -Color Yellow }

    Write-WOSection 'Memória'
    Write-WOKeyValue 'Total' ("{0} GB {1}" -f $h.Memory.TotalGB, $h.Memory.Type)
    Write-WOKeyValue 'Módulos' $h.Memory.ModuleCount
    Write-WOKeyValue 'Velocidade configurada' ("{0} MT/s" -f $h.Memory.ConfiguredSpeed)

    Write-WOSection 'Plataforma'
    Write-WOKeyValue 'Fabricante / Modelo' ("{0} {1}" -f $h.Chassis.Manufacturer, $h.Chassis.Model)
    Write-WOKeyValue 'Notebook' $h.Chassis.IsLaptop
    Write-WOKeyValue 'Na tomada' $h.Chassis.OnAC
    Write-WOKeyValue 'Modern Standby (S0)' $h.Chassis.ModernStandby
    if ($h.Chassis.IsVirtualMachine) { Write-WOKeyValue 'Máquina virtual' 'Sim (otimizações de hardware serão limitadas)' -Color Yellow }

    Write-WOSection 'Armazenamento'
    foreach ($d in $h.Disks) {
        Write-WOKeyValue ("Disco {0}{1}" -f $d.Number, $(if ($d.IsSystem) { ' (sistema)' } else { '' })) ("{0} | {1} | {2} GB | saúde: {3}" -f $d.FriendlyName, $d.Kind, $d.SizeGB, $d.Health)
    }

    Write-WOSection 'Rede'
    if ($h.Network.Active) {
        $a = $h.Network.Active
        Write-WOKeyValue 'Adaptador ativo' ("{0} ({1})" -f $a.Name, $a.Type)
        Write-WOKeyValue 'Descrição' $a.Description
        Write-WOKeyValue 'Velocidade do link' $a.LinkSpeed
        Write-WOKeyValue 'Gateway' $a.Gateway
    } else { Write-WOKeyValue 'Adaptador ativo' 'Nenhum com rota padrão' -Color Yellow }
    if ($h.Network.VpnActive) { Write-WOKeyValue 'VPN ativa' (($h.Network.VpnAdapters | ForEach-Object { $_.Name }) -join ', ') -Color Yellow }
    Write-WOKeyValue 'IPv6 global' $h.Network.HasGlobalIPv6

    Write-WOSection 'Segurança e compatibilidade (preservados)'
    Write-WOKeyValue 'VBS / HVCI' ("{0} / {1}" -f $h.Security.VBS, $h.Security.HVCI)
    Write-WOKeyValue 'Defender (tempo real)' $h.Security.DefenderRealtime
    Write-WOKeyValue 'Hyper-V / WSL' ("{0} / {1}" -f $h.Security.HyperVPresent, $h.Security.WslPresent)
    Write-WOKeyValue 'Anticheats detectados' $(if ($h.Security.AntiCheat) { $h.Security.AntiCheat -join ', ' } else { 'nenhum' })
}
