# Proxmox VE on Hyper-V - installer engine (no UI).
# Dot-sourced by ProxmoxInstaller.ps1, both in the UI thread and in the
# background runspace that performs the installation.
# PowerShell 5.1 compatible, ASCII only.

Set-StrictMode -Version 2

# Set by the caller (UI runspace) after dot-sourcing; defaults: console logging only.
$script:PveState = $null
$script:PveLogQueue = $null
$script:PveLogFile = $null

$script:PveIsoBase = 'https://enterprise.proxmox.com/iso/'
$script:PveKeyboards = @('de', 'de-ch', 'dk', 'en-gb', 'en-us', 'es', 'fi', 'fr', 'fr-be', 'fr-ca', 'fr-ch',
    'hu', 'is', 'it', 'jp', 'lt', 'mk', 'nl', 'no', 'pl', 'pt', 'pt-br', 'se', 'si', 'tr')
$script:WinToIana = @{
    'Romance Standard Time' = 'Europe/Paris'; 'W. Europe Standard Time' = 'Europe/Berlin'
    'Central Europe Standard Time' = 'Europe/Budapest'; 'Central European Standard Time' = 'Europe/Warsaw'
    'GMT Standard Time' = 'Europe/London'; 'Greenwich Standard Time' = 'Atlantic/Reykjavik'
    'E. Europe Standard Time' = 'Europe/Chisinau'; 'FLE Standard Time' = 'Europe/Kiev'
    'GTB Standard Time' = 'Europe/Bucharest'; 'Russian Standard Time' = 'Europe/Moscow'
    'Eastern Standard Time' = 'America/New_York'; 'Central Standard Time' = 'America/Chicago'
    'Mountain Standard Time' = 'America/Denver'; 'Pacific Standard Time' = 'America/Los_Angeles'
    'Canada Central Standard Time' = 'America/Regina'; 'Atlantic Standard Time' = 'America/Halifax'
    'Morocco Standard Time' = 'Africa/Casablanca'; 'W. Central Africa Standard Time' = 'Africa/Lagos'
    'Tokyo Standard Time' = 'Asia/Tokyo'; 'China Standard Time' = 'Asia/Shanghai'
    'India Standard Time' = 'Asia/Kolkata'; 'AUS Eastern Standard Time' = 'Australia/Sydney'
    'UTC' = 'UTC'
}

# ---------------------------------------------------------------- helpers

function Write-PveLog {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    if ($script:PveLogQueue) { $script:PveLogQueue.Enqueue($line) } else { Write-Host $line }
    if ($script:PveLogFile) { Add-Content -Path $script:PveLogFile -Value $line -Encoding UTF8 }
}

function Set-PveProgress([int]$Percent, [string]$Status) {
    if ($script:PveState) { $script:PveState.Percent = $Percent; $script:PveState.Status = $Status }
    Write-PveLog "== $Status"
}

function Test-PveCancel { if ($script:PveState -and $script:PveState.Cancel) { throw 'Installation cancelled.' } }

function Get-PveDefaults {
    $tz = 'Europe/Paris'
    try { $id = (Get-TimeZone).Id; if ($script:WinToIana.ContainsKey($id)) { $tz = $script:WinToIana[$id] } } catch {}
    $country = 'fr'
    try { $r = (Get-Culture).Name; if ($r -match '-([A-Za-z]{2})$') { $country = $Matches[1].ToLower() } } catch {}
    $kbd = 'en-us'
    try {
        $lang = (Get-WinUserLanguageList)[0].LanguageTag.ToLower()
        if ($script:PveKeyboards -contains $lang) { $kbd = $lang }
        elseif ($script:PveKeyboards -contains $lang.Split('-')[0]) { $kbd = $lang.Split('-')[0] }
    } catch {}
    $vmRoot = Join-Path $env:PUBLIC 'Documents\Hyper-V'
    try { if (Get-Command Get-VMHost -ErrorAction Stop) { $vmRoot = (Get-VMHost).VirtualMachinePath } } catch {}
    return [ordered]@{
        Mode = 'auto'                     # auto | native
        IsoVersion = ''                   # '' = latest
        IsoPath = ''                      # local ISO (skips download)
        IsoDir = (Join-Path $env:LOCALAPPDATA 'ProxmoxHV\iso')
        EulaAccepted = $false
        Filesystem = 'ext4'               # ext4 | xfs | zfs | btrfs
        DiskGB = 64
        SwapGB = 4
        Country = $country
        Timezone = $tz
        Keyboard = $kbd
        RootPassword = ''
        Email = 'root@localhost'
        Fqdn = 'proxmox.mshome.net'
        NetMode = 'dhcp'                  # dhcp | static
        Cidr = ''; Gateway = ''; Dns = ''
        VMName = 'Proxmox'
        VMPath = $vmRoot
        MemoryGB = 8
        Cpu = [math]::Max(2, [math]::Min(4, [Environment]::ProcessorCount))
        Switch = 'Default Switch'
        SecureBoot = $true
        Nested = $true
        Upgrade = $true
        NoSubscription = $true
    }
}

function Test-PvePrereqs {
    $r = [ordered]@{}
    $ed = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion')
    # ProductName is not localized (unlike Win32_OperatingSystem.Caption) but still says
    # "Windows 10" on Windows 11.
    $cap = $ed.ProductName
    if ([int]$ed.CurrentBuild -ge 22000) { $cap = $cap -replace '^Windows 10', 'Windows 11' }
    $r.Edition = "$cap ($($ed.EditionID), build $($ed.CurrentBuild))"
    $r.EditionOk = -not ($ed.EditionID -match 'Core|Home')
    $r.HyperV = [bool](Get-Module -ListAvailable -Name Hyper-V)
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    $r.Admin = $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -or
               $p.IsInRole((New-Object Security.Principal.SecurityIdentifier('S-1-5-32-578')))
    $r.Ssh = Test-Path "$env:WINDIR\System32\OpenSSH\ssh.exe"
    $r.Virtualization = $false
    try { $r.Virtualization = [bool](Get-CimInstance Win32_ComputerSystem).HypervisorPresent } catch {}
    $r.Switches = @()
    if ($r.HyperV -and $r.Admin) { try { $r.Switches = @((Get-VMSwitch).Name) } catch {} }
    $r.Ready = $r.EditionOk -and $r.HyperV -and $r.Admin -and $r.Ssh
    return $r
}

function Get-PveFreeGB([string]$path) {
    try {
        $root = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($path))
        return [math]::Floor((New-Object IO.DriveInfo($root)).AvailableFreeSpace / 1GB)
    } catch { return -1 }
}

# ---------------------------------------------------------------- ISO

function Initialize-PveTls { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 }

function Get-PveIsoList {
    # Official x86_64 ISOs with their SHA256, newest first.
    Initialize-PveTls
    $wc = New-Object Net.WebClient
    $sums = $wc.DownloadString($script:PveIsoBase + 'SHA256SUMS')
    $list = foreach ($l in ($sums -split "`n")) {
        if ($l -match '^([0-9a-f]{64})\s+\*?(proxmox-ve_(\d+)\.(\d+)-(\d+)\.iso)\s*$') {
            [pscustomobject]@{ Name = $Matches[2]; Sha256 = $Matches[1]
                Version = '{0}.{1}-{2}' -f $Matches[3], $Matches[4], $Matches[5]
                Sort = [int]$Matches[3] * 10000 + [int]$Matches[4] * 100 + [int]$Matches[5] }
        }
    }
    return @($list | Sort-Object Sort -Descending)
}

function Get-PveIso {
    param([hashtable]$S)
    if ($S.IsoPath) {
        if (-not (Test-Path $S.IsoPath)) { throw "ISO not found: $($S.IsoPath)" }
        Write-PveLog "Local ISO: $($S.IsoPath)"
        return $S.IsoPath
    }
    $all = Get-PveIsoList
    $iso = if ($S.IsoVersion) { $all | Where-Object Version -eq $S.IsoVersion | Select-Object -First 1 } else { $all[0] }
    if (-not $iso) { throw "Unknown ISO version: $($S.IsoVersion)" }
    New-Item -ItemType Directory -Force -Path $S.IsoDir | Out-Null
    $dest = Join-Path $S.IsoDir $iso.Name
    if (Test-Path $dest) {
        Write-PveLog "ISO already present, verifying: $dest"
        if ((Get-FileHash -Algorithm SHA256 $dest).Hash.ToLower() -eq $iso.Sha256) { return $dest }
        Write-PveLog 'Checksum mismatch, downloading again.' 'WARN'
        Remove-Item -Force $dest
    }
    $url = $script:PveIsoBase + $iso.Name
    Write-PveLog "Downloading $url"
    $part = "$dest.part"
    Initialize-PveTls
    $req = [Net.HttpWebRequest]::Create($url)
    $resp = $req.GetResponse()
    $total = $resp.ContentLength
    $in = $resp.GetResponseStream()
    $out = [IO.File]::Create($part)
    try {
        $buf = New-Object byte[] (1MB); $done = 0L; $last = Get-Date
        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
            $out.Write($buf, 0, $n); $done += $n
            if (((Get-Date) - $last).TotalSeconds -ge 2) {
                $last = Get-Date; Test-PveCancel
                $pct = if ($total -gt 0) { [int](100 * $done / $total) } else { 0 }
                if ($script:PveState) { $script:PveState.SubPercent = $pct }
                if ($script:PveState) { $script:PveState.Status = ('Downloading the ISO: {0} / {1} MB' -f [int]($done / 1MB), [int]($total / 1MB)) }
            }
        }
    } finally { $out.Close(); $in.Close(); $resp.Close() }
    Write-PveLog 'Verifying SHA256...'
    $h = (Get-FileHash -Algorithm SHA256 $part).Hash.ToLower()
    if ($h -ne $iso.Sha256) { Remove-Item -Force $part; throw "SHA256 mismatch for $($iso.Name) ($h)" }
    Move-Item -Force $part $dest
    Write-PveLog "ISO verified: $dest"
    return $dest
}

# ---------------------------------------------------------------- answer file

function ConvertTo-TomlString([string]$s) {
    return '"' + ($s -replace '\\', '\\' -replace '"', '\"') + '"'
}

function New-PveAnswerToml {
    param([hashtable]$S, [string]$SshPublicKey)
    $T = { param($v) ConvertTo-TomlString $v }
    $l = New-Object Collections.Generic.List[string]
    $l.Add('[global]')
    $l.Add('keyboard = ' + (& $T $S.Keyboard))
    $l.Add('country = ' + (& $T $S.Country))
    $l.Add('fqdn = ' + (& $T $S.Fqdn))
    $l.Add('mailto = ' + (& $T $S.Email))
    $l.Add('timezone = ' + (& $T $S.Timezone))
    $l.Add('root-password = ' + (& $T $S.RootPassword))
    if ($SshPublicKey) { $l.Add('root-ssh-keys = [' + (& $T $SshPublicKey.Trim()) + ']') }
    $l.Add('reboot-mode = "power-off"')
    $l.Add('')
    $l.Add('[network]')
    if ($S.NetMode -eq 'static') {
        $l.Add('source = "from-answer"')
        $l.Add('cidr = ' + (& $T $S.Cidr))
        $l.Add('gateway = ' + (& $T $S.Gateway))
        $l.Add('dns = ' + (& $T $S.Dns))
        $l.Add('filter.ID_NET_DRIVER = "hv_netvsc"')
    } else {
        $l.Add('source = "from-dhcp"')
    }
    # NIC name pinned to its MAC address (nic0), as the graphical installer does.
    $l.Add('interface-name-pinning.enabled = true')
    $l.Add('')
    $l.Add('[disk-setup]')
    $l.Add('filesystem = ' + (& $T $S.Filesystem))
    $l.Add('disk-list = ["sda"]')
    switch ($S.Filesystem) {
        { $_ -in 'ext4', 'xfs' } { $l.Add("lvm.hdsize = $($S.DiskGB)"); $l.Add("lvm.swapsize = $($S.SwapGB)") }
        'zfs' { $l.Add('zfs.raid = "raid0"'); $l.Add("zfs.hdsize = $($S.DiskGB)") }
        'btrfs' { $l.Add('btrfs.raid = "raid0"'); $l.Add("btrfs.hdsize = $($S.DiskGB)") }
    }
    return ($l -join "`n") + "`n"
}

function Test-PveSettings {
    param([hashtable]$S)
    $e = New-Object Collections.Generic.List[string]
    if ($S.Mode -eq 'auto') {
        if (-not $S.EulaAccepted) { $e.Add('The license agreement must be accepted.') }
        if ($S.RootPassword.Length -lt 8) { $e.Add('Root password: at least 8 characters.') }
        if ($S.Email -notmatch '^[^@\s]+@[^@\s]+$') { $e.Add('Invalid email address.') }
        if ($S.Fqdn -notmatch '^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)+$') {
            $e.Add('Invalid FQDN (e.g. proxmox.mshome.net).')
        }
        if ($script:PveKeyboards -notcontains $S.Keyboard) { $e.Add("Unknown keyboard layout: $($S.Keyboard)") }
        if ($S.Country -notmatch '^[a-z]{2}$') { $e.Add('Country: two-letter code (e.g. us).') }
        if ($S.Timezone -notmatch '^[A-Za-z_]+(/[A-Za-z0-9_+-]+)*$') { $e.Add('Invalid time zone (e.g. Europe/Paris).') }
        if ($S.NetMode -eq 'static') {
            if ($S.Cidr -notmatch '^\d{1,3}(\.\d{1,3}){3}/\d{1,2}$') { $e.Add('Invalid IP/CIDR (e.g. 192.168.1.50/24).') }
            if ($S.Gateway -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { $e.Add('Invalid gateway.') }
            if ($S.Dns -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { $e.Add('Invalid DNS server.') }
        }
    }
    if ($S.DiskGB -lt 16) { $e.Add('Disk: at least 16 GB.') }
    if ($S.MemoryGB -lt 2) { $e.Add('Memory: at least 2 GB.') }
    if ($S.VMName -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,62}$') { $e.Add('Invalid VM name.') }
    return , $e
}

# ---------------------------------------------------------------- Hyper-V

function Get-PveVmCim([string]$name) {
    $vm = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_ComputerSystem -Filter "ElementName='$name'"
    if (-not $vm) { throw "VM not found: $name" }
    return $vm
}

function Send-PveKey {
    # Virtual-key codes: 0x0D Enter, 0x23 End, 0x26 Up.
    param([string]$VMName, [int[]]$Keys, [int]$DelayMs = 400)
    $kbd = Get-CimAssociatedInstance -InputObject (Get-PveVmCim $VMName) -ResultClassName Msvm_Keyboard
    foreach ($k in $Keys) {
        Invoke-CimMethod -InputObject $kbd -MethodName TypeKey -Arguments @{ keyCode = [uint32]$k } | Out-Null
        Start-Sleep -Milliseconds $DelayMs
    }
}

# US-layout set-1 scancodes. TypeText/TypeKey translate through the *host* keyboard
# layout (AZERTY gives garbage in the guest); raw scancodes are layout-independent and
# match the installer shell, which uses the US keymap.
$script:PveScan = New-Object System.Collections.Hashtable ([StringComparer]::Ordinal)
& {
    $rows = @(
        @(0x02, '1!'), @(0x03, '2@'), @(0x04, '3#'), @(0x05, '4$'), @(0x06, '5%'), @(0x07, '6^'), @(0x08, '7&'),
        @(0x09, '8*'), @(0x0A, '9('), @(0x0B, '0)'), @(0x0C, '-_'), @(0x0D, '=+'), @(0x1A, '[{'), @(0x1B, ']}'),
        @(0x27, ';:'), @(0x28, "'" + '"'), @(0x29, '`~'), @(0x2B, '\|'), @(0x33, ',<'), @(0x34, '.>'), @(0x35, '/?'))
    foreach ($r in $rows) { $script:PveScan[[string]$r[1][0]] = @($r[0], $false); $script:PveScan[[string]$r[1][1]] = @($r[0], $true) }
    $letters = @{ q = 0x10; w = 0x11; e = 0x12; r = 0x13; t = 0x14; y = 0x15; u = 0x16; i = 0x17; o = 0x18; p = 0x19
        a = 0x1E; s = 0x1F; d = 0x20; f = 0x21; g = 0x22; h = 0x23; j = 0x24; k = 0x25; l = 0x26
        z = 0x2C; x = 0x2D; c = 0x2E; v = 0x2F; b = 0x30; n = 0x31; m = 0x32 }
    foreach ($kv in $letters.GetEnumerator()) {
        $script:PveScan[$kv.Key] = @($kv.Value, $false)
        $script:PveScan[$kv.Key.ToUpper()] = @($kv.Value, $true)
    }
    $script:PveScan[' '] = @(0x39, $false)
    $script:PveScan["`n"] = @(0x1C, $false)
}

function ConvertTo-PveScancodes([string]$Text) {
    $out = New-Object System.Collections.Generic.List[byte]
    foreach ($ch in $Text.ToCharArray()) {
        $c = [string]$ch
        $e = $script:PveScan[$c]
        if (-not $e) { throw "Character not supported by the keyboard input: '$c'" }
        if ($e[1]) { $out.Add(0x2A) }
        $out.Add([byte]$e[0]); $out.Add([byte]($e[0] -bor 0x80))
        if ($e[1]) { $out.Add(0xAA) }
    }
    return ,$out.ToArray()
}

function Send-PveText {
    param([string]$VMName, [string]$Text, [int]$DelayMs = 30)
    $kbd = Get-CimAssociatedInstance -InputObject (Get-PveVmCim $VMName) -ResultClassName Msvm_Keyboard
    foreach ($ch in $Text.ToCharArray()) {
        $codes = ConvertTo-PveScancodes ([string]$ch)
        Invoke-CimMethod -InputObject $kbd -MethodName TypeScancodes -Arguments @{ scancodes = [byte[]]$codes } | Out-Null
        Start-Sleep -Milliseconds $DelayMs
    }
}

function Remove-PveVM {
    # Removes a VM made by this installer: turn off, wait for the worker to release its
    # disks, unregister, then delete its disks, folder and work dir (answer disk, SSH key).
    param([string]$VMName)
    $vm = Get-VM -Name $VMName -ErrorAction SilentlyContinue
    $files = @()
    if ($vm) {
        $files = @(Get-VMHardDiskDrive -VM $vm | ForEach-Object Path)
        if ($vm.State -ne 'Off') { Write-PveLog "Turning off VM '$VMName'"; Stop-VM -VM $vm -TurnOff -Force }
        for ($i = 0; $i -lt 60 -and (Get-VM -Name $VMName).State -ne 'Off'; $i++) { Start-Sleep -Seconds 1 }
        Get-VMDvdDrive -VM $vm | Remove-VMDvdDrive -ErrorAction SilentlyContinue
        Remove-VM -VM $vm -Force
        Write-PveLog "VM '$VMName' removed from Hyper-V"
        # Only the per-VM folder created by New-PveVM (<VMPath>\<VMName>, holding the VHDX):
        # never the shared Hyper-V folder.
        foreach ($d in @($files | Where-Object { $_ } | ForEach-Object { Split-Path $_ -Parent } | Select-Object -Unique)) {
            if ((Split-Path $d -Leaf) -eq $VMName) { $files += $d }
        }
    } else { Write-PveLog "No VM named '$VMName' in Hyper-V" 'WARN' }
    $files += Join-Path $env:LOCALAPPDATA "ProxmoxHV\$VMName"
    foreach ($f in $files | Where-Object { $_ } | Select-Object -Unique) {
        if (-not (Test-Path $f)) { continue }
        $ok = $false
        for ($i = 0; $i -lt 30 -and -not $ok; $i++) {
            try { Remove-Item -LiteralPath $f -Recurse -Force -ErrorAction Stop; $ok = $true }
            catch { Start-Sleep -Seconds 1 }
        }
        if ($ok) { Write-PveLog "Deleted: $f" } else { Write-PveLog "Could not delete (file locked?): $f" 'WARN' }
    }
}

function New-PveVM {
    param([hashtable]$S, [string]$IsoPath, [string]$AnswerVhd)
    $dir = Join-Path $S.VMPath $S.VMName
    $vhdx = Join-Path $dir "$($S.VMName).vhdx"
    if (Get-VM -Name $S.VMName -ErrorAction SilentlyContinue) { throw "A VM named '$($S.VMName)' already exists. To delete it: Install-Proxmox.exe -Remove $($S.VMName)" }
    if (Test-Path $vhdx) { throw "The disk already exists: $vhdx" }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null

    Write-PveLog "System disk: $vhdx ($($S.DiskGB) GB, dynamic)"
    New-VHD -Path $vhdx -SizeBytes ([int64]$S.DiskGB * 1GB) -Dynamic | Out-Null

    Write-PveLog "Generation 2 VM '$($S.VMName)': $($S.Cpu) vCPU, $($S.MemoryGB) GB, switch '$($S.Switch)'"
    New-VM -Name $S.VMName -Generation 2 -MemoryStartupBytes ([int64]$S.MemoryGB * 1GB) -Path $S.VMPath `
        -VHDPath $vhdx -SwitchName $S.Switch | Out-Null
    Set-VMMemory -VMName $S.VMName -DynamicMemoryEnabled $false
    Set-VMProcessor -VMName $S.VMName -Count $S.Cpu -ExposeVirtualizationExtensions ([bool]$S.Nested)
    Set-VMNetworkAdapter -VMName $S.VMName -MacAddressSpoofing On
    if ($S.SecureBoot) {
        Set-VMFirmware -VMName $S.VMName -EnableSecureBoot On -SecureBootTemplate MicrosoftUEFICertificateAuthority
    } else {
        Set-VMFirmware -VMName $S.VMName -EnableSecureBoot Off
    }
    Set-VM -Name $S.VMName -AutomaticStartAction Nothing -AutomaticStopAction ShutDown -CheckpointType Disabled
    Enable-VMIntegrationService -VMName $S.VMName -Name 'Guest Service Interface' -ErrorAction SilentlyContinue

    # LUN0 system disk (-> sda), LUN1 answer disk (-> sdb), then the DVD.
    if ($AnswerVhd) { Add-VMHardDiskDrive -VMName $S.VMName -ControllerType SCSI -ControllerNumber 0 -ControllerLocation 1 -Path $AnswerVhd }
    Add-VMDvdDrive -VMName $S.VMName -ControllerNumber 0 -ControllerLocation 2 -Path $IsoPath
    # Disk first: empty at first boot, so the firmware falls through to the DVD;
    # once installed, the VM boots Proxmox and never the installer again.
    $hd = Get-VMHardDiskDrive -VMName $S.VMName -ControllerLocation 0
    $dvd = Get-VMDvdDrive -VMName $S.VMName
    $net = Get-VMNetworkAdapter -VMName $S.VMName
    Set-VMFirmware -VMName $S.VMName -BootOrder $hd, $dvd, $net
    return $vhdx
}

function Wait-PveVMOff([string]$VMName, [int]$TimeoutMin) {
    $deadline = (Get-Date).AddMinutes($TimeoutMin)
    while ((Get-Date) -lt $deadline) {
        Test-PveCancel
        if ((Get-VM -Name $VMName).State -eq 'Off') { return $true }
        Start-Sleep -Seconds 5
    }
    return $false
}

function Invoke-PveAutoInstall {
    # Drives the stock ISO: GRUB "Advanced Options" > "Install Proxmox VE (Automated)",
    # then the debug shell the installer opens because the ISO carries no
    # auto-installer-mode.toml: fetch answer.toml from the PROXMOX-AIS partition.
    param([hashtable]$S, [string]$Vhdx)
    $vm = $S.VMName
    Start-VM -Name $vm
    Write-PveLog 'VM started, waiting for the ISO boot menu...'
    Start-Sleep -Seconds 25
    Write-PveLog 'Menu: Advanced Options > Install Proxmox VE (Automated)'
    Send-PveKey $vm @(0x23, 0x0D)          # End, Enter  -> Advanced Options
    Start-Sleep -Seconds 2
    Send-PveKey $vm @(0x23, 0x26, 0x26, 0x26, 0x0D)   # End, Up x3, Enter -> Automated

    $cmd = 'proxmox-fetch-answer partition proxmox-ais >/run/automatic-installer-answers'
    $size0 = (Get-Item $Vhdx).Length
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        $wait = if ($attempt -eq 1) { 90 } else { 60 }
        Write-PveLog "Waiting for the installer shell ($wait s)..."
        for ($i = 0; $i -lt $wait; $i += 5) { Test-PveCancel; Start-Sleep -Seconds 5 }
        Write-PveLog "Typing (attempt $attempt): $cmd ; exit"
        Send-PveText $vm $cmd; Send-PveKey $vm @(0x0D)
        Start-Sleep -Seconds 2
        Send-PveText $vm 'exit'; Send-PveKey $vm @(0x0D)
        # The installation writes the target disk: the VHDX grows.
        for ($i = 0; $i -lt 120; $i += 5) {
            Test-PveCancel; Start-Sleep -Seconds 5
            if ((Get-Item $Vhdx).Length -gt $size0 + 256MB) { Write-PveLog 'Installing (the disk is filling up).'; return }
            if ((Get-VM -Name $vm).State -eq 'Off') { throw 'The VM stopped before the installation started.' }
        }
        Write-PveLog 'No disk activity: typing again.' 'WARN'
    }
    throw 'The unattended installation did not start. Open the VM console to see the error.'
}

function Get-PveVMAddress {
    # IPv4 of the VM: Hyper-V KVP (once hyperv-daemons runs), else ARP by MAC
    # (sweeping the switch subnet if needed), else DNS.
    param([hashtable]$S)
    $a = Get-VMNetworkAdapter -VMName $S.VMName | Select-Object -First 1
    $ip = $a.IPAddresses | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' } | Select-Object -First 1
    if ($ip) { return $ip }
    if ($S.NetMode -eq 'static') { return ($S.Cidr -split '/')[0] }
    $mac = ($a.MacAddress -replace '(..)(?!$)', '$1-').ToUpper()
    $n = Get-NetNeighbor -LinkLayerAddress $mac -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.State -ne 'Unreachable' } | Select-Object -First 1
    if ($n) { return $n.IPAddress }
    # Sweep the host side subnet of the switch to populate the ARP cache.
    $alias = "vEthernet ($($S.Switch))"
    $hostIp = Get-NetIPAddress -InterfaceAlias $alias -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hostIp -and $hostIp.PrefixLength -ge 16) {
        $b = ([Net.IPAddress]::Parse($hostIp.IPAddress)).GetAddressBytes(); [Array]::Reverse($b)
        $base = [BitConverter]::ToUInt32($b, 0) -band ([uint32]::MaxValue -shl (32 - $hostIp.PrefixLength))
        $count = [math]::Pow(2, 32 - $hostIp.PrefixLength) - 2
        $tasks = for ($i = 1; $i -le $count; $i++) {
            $x = [BitConverter]::GetBytes([uint32]($base + $i)); [Array]::Reverse($x)
            (New-Object Net.NetworkInformation.Ping).SendPingAsync((New-Object Net.IPAddress(, $x)), 300)
        }
        try { [Threading.Tasks.Task]::WaitAll($tasks, 5000) | Out-Null } catch {}
        $n = Get-NetNeighbor -LinkLayerAddress $mac -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.State -ne 'Unreachable' } | Select-Object -First 1
        if ($n) { return $n.IPAddress }
    }
    try { return (Resolve-DnsName -Name $S.Fqdn -Type A -ErrorAction Stop | Select-Object -First 1).IPAddress } catch {}
    return $null
}

function Wait-PvePort([string]$Ip, [int]$Port, [int]$TimeoutSec) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        Test-PveCancel
        try {
            $c = New-Object Net.Sockets.TcpClient
            $r = $c.BeginConnect($Ip, $Port, $null, $null)
            if ($r.AsyncWaitHandle.WaitOne(2000) -and $c.Connected) { $c.Close(); return $true }
            $c.Close()
        } catch {}
        Start-Sleep -Seconds 3
    }
    return $false
}

function Wait-PveVMReachable([hashtable]$S, [int]$Port, [int]$TimeoutSec) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        Test-PveCancel
        $ip = Get-PveVMAddress $S
        if ($ip -and (Wait-PvePort $ip $Port 10)) { return $ip }
        Start-Sleep -Seconds 5
    }
    return $null
}

# ---------------------------------------------------------------- SSH

function Get-PveSshArgs([string]$Key, [string]$Ip, [int]$Port = 22) {
    # -n: never read stdin (a caller without a console would otherwise block ssh).
    return @('-n', '-i', $Key, '-p', "$Port", '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL',
             '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15', '-o', 'LogLevel=ERROR', "root@$Ip")
}

function New-PveSshKey([string]$Dir) {
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    $key = Join-Path $Dir 'id_ed25519'
    if (-not (Test-Path $key)) {
        & "$env:WINDIR\System32\OpenSSH\ssh-keygen.exe" -q -t ed25519 -N '""' -C 'pvehv-installer' -f $key | Out-Null
        if (-not (Test-Path $key)) { & "$env:WINDIR\System32\OpenSSH\ssh-keygen.exe" -q -t ed25519 -N '' -C 'pvehv-installer' -f $key | Out-Null }
    }
    # OpenSSH for Windows refuses keys readable by others.
    & icacls.exe $key /inheritance:r /grant:r "$($env:USERNAME):(R)" "SYSTEM:(F)" "*S-1-5-32-544:(F)" | Out-Null
    return $key
}

# Runs a native command and logs stdout+stderr line by line. PowerShell 5.1 turns
# stderr lines into ErrorRecords, which become terminating under 'Stop': relax it locally.
function Invoke-PveNative {
    param([string]$Exe, [string[]]$Arguments)
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try {
        & $Exe @Arguments 2>&1 | ForEach-Object {
            $line = if ($_ -is [Management.Automation.ErrorRecord]) { $_.Exception.Message } else { [string]$_ }
            Write-PveLog ("  | " + $line)
        }
        return $LASTEXITCODE
    } finally { $ErrorActionPreference = $old }
}

function Invoke-PveSsh {
    param([string]$Key, [string]$Ip, [string]$Command, [int]$Port = 22)
    $ssh = "$env:WINDIR\System32\OpenSSH\ssh.exe"
    $a = (Get-PveSshArgs $Key $Ip $Port) + @($Command)
    return (Invoke-PveNative $ssh $a)
}

# Installs the installer's public key in root's authorized_keys using the root password,
# for a VM installed without it (native mode). The password goes to ssh.exe through
# SSH_ASKPASS (OpenSSH for Windows 8.4+): an environment variable read by a tiny helper,
# never written to disk nor shown on a command line.
function Install-PveSshKeyWithPassword {
    param([string]$Key, [string]$Ip, [string]$Password, [int]$Port = 22)
    $helper = Join-Path (Split-Path $Key -Parent) 'askpass.cmd'
    # UTF-8 bytes straight to stdout: the console code page (cp850...) would garble accents.
    $ps = 'powershell.exe -NoProfile -NonInteractive -Command "$b=[Text.Encoding]::UTF8.GetBytes($env:PVEHV_ASKPASS); $o=[Console]::OpenStandardOutput(); $o.Write($b,0,$b.Length)"'
    [IO.File]::WriteAllText($helper, "@echo off`r`n$ps`r`n", (New-Object Text.UTF8Encoding($false)))
    $pub = (Get-Content "$Key.pub" -Raw).Trim()
    $cmd = "umask 077; mkdir -p /root/.ssh; grep -qxF '$pub' /root/.ssh/authorized_keys 2>/dev/null || echo '$pub' >> /root/.ssh/authorized_keys"
    $a = @('-n', '-p', "$Port", '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL', '-o', 'ConnectTimeout=15',
           '-o', 'LogLevel=ERROR', '-o', 'PubkeyAuthentication=no', '-o', 'PreferredAuthentications=keyboard-interactive,password',
           '-o', 'NumberOfPasswordPrompts=1', "root@$Ip", $cmd)
    $saved = @{}
    foreach ($n in 'PVEHV_ASKPASS', 'SSH_ASKPASS', 'SSH_ASKPASS_REQUIRE', 'DISPLAY') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
    try {
        $env:PVEHV_ASKPASS = $Password; $env:SSH_ASKPASS = $helper; $env:SSH_ASKPASS_REQUIRE = 'force'
        if (-not $env:DISPLAY) { $env:DISPLAY = 'localhost:0' }
        return (Invoke-PveNative "$env:WINDIR\System32\OpenSSH\ssh.exe" $a)
    } finally {
        foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
        Remove-Item -Force $helper -ErrorAction SilentlyContinue
    }
}

# First line of a remote command's output (no logging).
function Get-PveSshOutput([string]$Key, [string]$Ip, [string]$Command, [int]$Port = 22) {
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try {
        $a = (Get-PveSshArgs $Key $Ip $Port) + @($Command)
        $o = & "$env:WINDIR\System32\OpenSSH\ssh.exe" @a 2>$null | Select-Object -First 1
        return [string]$o
    } finally { $ErrorActionPreference = $old }
}

# Asks the wizard (UI thread) for the root password: the UI timer sees PveState.Prompt,
# shows a dialog and answers in PveState.Password / PveState.Skip. $null without a UI.
function Request-PvePassword([string]$Message) {
    if (-not $script:PveState -or -not $script:PveState.ContainsKey('Prompt')) { return $null }
    $script:PveState.Password = $null; $script:PveState.Skip = $false; $script:PveState.Prompt = $Message
    while ($script:PveState.Prompt) { Test-PveCancel; Start-Sleep -Milliseconds 300 }
    if ($script:PveState.Skip) { return $null }
    $p = $script:PveState.Password; $script:PveState.Password = $null
    return $p
}

function Invoke-PvePostInstall {
    param([hashtable]$S, [string]$Key, [string]$Ip, [string]$GuestDir, [int]$Port = 22)
    $scp = "$env:WINDIR\System32\OpenSSH\scp.exe"
    Write-PveLog "Copying the post-install scripts to $Ip"
    if ((Invoke-PveSsh $Key $Ip 'rm -rf /root/pvehv && mkdir -p /root/pvehv' $Port) -ne 0) { throw 'SSH: connection failed.' }
    $a = @('-i', $Key, '-P', "$Port", '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=NUL', '-o', 'BatchMode=yes',
           '-o', 'LogLevel=ERROR', '-r', $GuestDir, "root@${Ip}:/root/pvehv/")
    $rc = Invoke-PveNative $scp $a
    if ($rc -ne 0) { throw 'SCP: copy failed.' }
    $leaf = Split-Path $GuestDir -Leaf
    $net = if ($S.NetMode -eq 'dhcp') { 'dhcp' } else { 'keep' }
    $opts = "--network $net --upgrade $(if ($S.Upgrade) {'yes'} else {'no'}) --no-subscription $(if ($S.NoSubscription) {'yes'} else {'no'})"
    Write-PveLog "Post-install: postinstall.sh $opts"
    $rc = Invoke-PveSsh $Key $Ip "sed -i 's/\r$//' /root/pvehv/$leaf/* && bash /root/pvehv/$leaf/postinstall.sh $opts" $Port
    if ($rc -ne 0) { throw "The post-install failed (code $rc), see the log." }
}

# ---------------------------------------------------------------- main flows

function Install-PveAuto {
    param([hashtable]$S, [string]$InstallerDir)
    $work = Join-Path $env:LOCALAPPDATA "ProxmoxHV\$($S.VMName)"
    New-Item -ItemType Directory -Force -Path $work | Out-Null

    Set-PveProgress 5 'Official Proxmox VE ISO'
    $iso = Get-PveIso $S
    Test-PveCancel

    Set-PveProgress 15 'Answer file and PROXMOX-AIS disk'
    $key = New-PveSshKey $work
    $toml = New-PveAnswerToml $S (Get-Content "$key.pub" -Raw)
    $answerVhd = Join-Path $work 'answer.vhd'
    . (Join-Path $InstallerDir 'lib\AnswerDisk.ps1')
    New-AnswerVhd -Path $answerVhd -Files @{ 'answer.toml' = [Text.Encoding]::UTF8.GetBytes($toml) }

    Set-PveProgress 20 'Creating the Hyper-V VM'
    $vhdx = New-PveVM $S $iso $answerVhd

    Set-PveProgress 25 'Unattended Proxmox VE installation (10 to 20 min)'
    Invoke-PveAutoInstall $S $vhdx
    if (-not (Wait-PveVMOff $S.VMName 60)) { throw 'The installation did not finish within 60 min.' }
    Write-PveLog 'Installation done, VM turned off.'

    Set-PveProgress 60 'Removing the ISO and the answer disk'
    Get-VMHardDiskDrive -VMName $S.VMName -ControllerLocation 1 | Remove-VMHardDiskDrive
    Set-VMDvdDrive -VMName $S.VMName -Path $null
    Remove-Item -Force $answerVhd   # contains the root password

    Set-PveProgress 65 'First boot of Proxmox VE'
    Start-VM -Name $S.VMName
    $ip = Wait-PveVMReachable $S 22 600
    if (-not $ip) { throw 'VM IP address not found (see the VM console).' }
    Write-PveLog "VM reachable: $ip"

    Complete-PveSetup $S $key $ip $InstallerDir 70
}

# Post-install, reboot, wait for the web UI. Shared by the automatic mode and -Configure.
function Complete-PveSetup {
    param([hashtable]$S, [string]$Key, [string]$Ip, [string]$InstallerDir, [int]$StartPercent)
    $name = Get-PveSshOutput $Key $Ip 'hostname'
    Set-PveProgress $StartPercent 'Configuring for Hyper-V (repositories, integration, network)'
    Invoke-PvePostInstall $S $Key $Ip (Join-Path $InstallerDir 'guest')

    Set-PveProgress 90 'Rebooting'
    Invoke-PveSsh $Key $Ip 'systemctl reboot' | Out-Null
    Start-Sleep -Seconds 15
    $ip = Wait-PveVMReachable $S 8006 600
    if (-not $ip) { throw 'Web UI unreachable after the reboot.' }

    Set-PveProgress 100 'Done'
    $url = "https://${ip}:8006"
    Write-PveLog "Web UI: $url (root / Linux PAM)"
    if ($S.NetMode -eq 'dhcp' -and $name) { Write-PveLog "Stable name: https://$name.mshome.net:8006 (Default Switch DNS)" }
    if ($script:PveState) { $script:PveState.Url = $url }
    return $url
}

# Configures for Hyper-V a Proxmox VE VM installed without this tool's key (native mode):
# the root password (asked through $AskPassword) only installs the key, then the
# automatic mode's post-install runs over SSH.
function Invoke-PveConfigure {
    param([hashtable]$S, [string]$InstallerDir, [scriptblock]$AskPassword, [int]$StartPercent = 5)
    $vm = Get-VM -Name $S.VMName -ErrorAction SilentlyContinue
    if (-not $vm) { throw "No VM named '$($S.VMName)'." }
    if ($vm.State -ne 'Running') { Write-PveLog "Starting VM '$($S.VMName)'"; Start-VM -Name $S.VMName }
    $work = Join-Path $env:LOCALAPPDATA "ProxmoxHV\$($S.VMName)"
    $key = New-PveSshKey $work

    Set-PveProgress $StartPercent 'Looking for the VM on the network'
    $ip = Wait-PveVMReachable $S 22 300
    if (-not $ip) { throw 'VM IP address not found, or SSH closed (see the VM console).' }
    Write-PveLog "VM reachable: $ip"

    if ((Get-PveSshOutput $key $ip 'echo ok') -ne 'ok') {
        Set-PveProgress ($StartPercent + 5) 'Installing the SSH key (root password)'
        $msg = "Proxmox VE root password ($ip):"
        for ($try = 1; $try -le 3; $try++) {
            $pw = & $AskPassword $msg
            if (-not $pw) {
                Write-PveLog "Hyper-V configuration skipped. To run it later: Install-Proxmox.exe -Configure $($S.VMName)" 'WARN'
                Set-PveProgress 100 'Done (without Hyper-V configuration)'
                return $null
            }
            Install-PveSshKeyWithPassword $key $ip $pw | Out-Null
            $pw = $null
            if ((Get-PveSshOutput $key $ip 'echo ok') -eq 'ok') { break }
            Write-PveLog 'Password rejected.' 'WARN'
            $msg = "Password rejected. Proxmox VE root password ($ip):"
            if ($try -eq 3) { throw 'Root password rejected three times.' }
        }
    }
    Write-PveLog 'SSH key login works.'

    # Network: the installer turns the DHCP lease into a static address. On the Default
    # Switch (random subnet, changes on Windows restarts) that address must go back to
    # DHCP; on any other switch a static address is presumed intentional and kept.
    $vmbr0 = Get-PveSshOutput $key $ip "grep -m1 -E '^iface vmbr0 inet' /etc/network/interfaces"
    $switch = (Get-VMNetworkAdapter -VMName $S.VMName | Select-Object -First 1).SwitchName
    $sw = Get-VMSwitch -Name $switch -ErrorAction SilentlyContinue | Select-Object -First 1
    $isDefault = ($switch -eq 'Default Switch') -or ($sw -and $sw.Id -eq 'c08cb7b8-9b3c-408e-8e30-5e16a3aeb444')
    if ($vmbr0 -match 'inet static' -and -not $isDefault) {
        $S.NetMode = 'keep'
        Write-PveLog "Static address kept: the VM is on switch '$switch', not on the Default Switch."
    } else {
        $S.NetMode = 'dhcp'
        if ($vmbr0 -match 'inet static') { Write-PveLog 'Default Switch: vmbr0 goes back to DHCP (the address frozen by the installer would not survive a Windows restart).' }
    }
    return (Complete-PveSetup $S $key $ip $InstallerDir ([math]::Max(20, $StartPercent + 10)))
}

function Install-PveNative {
    param([hashtable]$S, [string]$InstallerDir)
    Set-PveProgress 5 'Official Proxmox VE ISO'
    $iso = Get-PveIso $S
    Set-PveProgress 10 'Creating the Hyper-V VM'
    New-PveVM $S $iso $null | Out-Null
    Set-PveProgress 15 'Booting on the ISO'
    Start-VM -Name $S.VMName
    Start-Process vmconnect.exe -ArgumentList 'localhost', $S.VMName
    Write-PveLog 'Official Proxmox installer opened in the VM console.'
    Write-PveLog 'Tips for the Proxmox installer:'
    Write-PveLog '  - keyboard: choose the layout before typing the password (otherwise it is typed in US QWERTY);'
    Write-PveLog '  - target disk: /dev/sda; the VM then reboots on its own from the disk.'

    # Without a UI (-Unattended), stop here: -Configure can be run later.
    if (-not ($script:PveState -and $script:PveState.ContainsKey('Prompt'))) {
        Write-PveLog "After the install: Install-Proxmox.exe -Configure $($S.VMName) (Hyper-V integration, DHCP network)."
        Set-PveProgress 100 'Done'
        return
    }
    Set-PveProgress 20 'Installing in the VM console (waiting for the end)'
    $ip = Wait-PveVMReachable $S 8006 (4 * 3600)
    if (-not $ip) { throw "The installation did not finish within 4 h." }
    Write-PveLog "Proxmox VE installed: https://${ip}:8006"
    if ($script:PveState) { $script:PveState.Url = "https://${ip}:8006" }
    Write-PveLog "The official installer froze the DHCP address as a static IP: it stops working when the Default Switch changes subnet."
    $ask = { param($m) Request-PvePassword $m }
    Invoke-PveConfigure $S $InstallerDir $ask 60 | Out-Null
}
