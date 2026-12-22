<#
.SYNOPSIS
    Proxmox VE in Hyper-V, managed "the WSL way".

.DESCRIPTION
    pvehv install   -Image <proxmox-hyperv.vhdx> [-Name Proxmox] [-Path D:\VMs] [-MemoryGB 8] [-Cpu 4] [-Switch "Default Switch"] [-NoSecureBoot]
    pvehv start     [-Name Proxmox]
    pvehv stop      [-Name Proxmox]     clean ACPI shutdown (guests are shut down by PVE first)
    pvehv status    [-Name Proxmox]
    pvehv ui        [-Name Proxmox]     open the web UI
    pvehv password  [-Name Proxmox]     initial root password (published by the VM over KVP)
    pvehv console   [-Name Proxmox]     open the VM console (vmconnect)
    pvehv uninstall [-Name Proxmox]     stop, delete the VM and its disk

    Requires Windows Pro/Enterprise/Education with the Hyper-V role, run from an
    elevated PowerShell (or as a member of "Hyper-V Administrators").
    Ships as PowerShell 5.1 compatible, ASCII only.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, Mandatory = $true)]
    [ValidateSet('install', 'start', 'stop', 'status', 'ui', 'password', 'console', 'uninstall')]
    [string]$Command,
    [string]$Name = 'Proxmox',
    [string]$Image,
    [string]$Path,
    [int]$MemoryGB = 8,
    [int]$Cpu = 4,
    [Alias('Switch')][string]$VMSwitch = 'Default Switch',
    [switch]$NoSecureBoot,
    [int]$TimeoutSec = 600
)

$ErrorActionPreference = 'Stop'

function Fail([string]$msg) { Write-Host "ERROR: $msg" -ForegroundColor Red; exit 1 }
function Info([string]$msg) { Write-Host "==> $msg" -ForegroundColor Cyan }

function Assert-HyperV {
    if (-not (Get-Module -ListAvailable -Name Hyper-V)) {
        $ed = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').EditionID
        if ($ed -match 'Core|Home') {
            Fail "Windows edition '$ed' has no Hyper-V role. Pro, Enterprise or Education is required."
        }
        Fail ("The Hyper-V role is not enabled. From an elevated PowerShell run:`n" +
              "    Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All`n" +
              "then reboot Windows (this also restarts WSL).")
    }
    Import-Module Hyper-V
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    $isAdmin = $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $isHvAdmin = $p.IsInRole((New-Object Security.Principal.SecurityIdentifier('S-1-5-32-578')))
    if (-not ($isAdmin -or $isHvAdmin)) {
        Fail 'Run from an elevated PowerShell, or add your account to the "Hyper-V Administrators" group.'
    }
}

function Get-PveVM {
    $vm = Get-VM -Name $Name -ErrorAction SilentlyContinue
    if (-not $vm) { Fail "No VM named '$Name'. Install it with: pvehv install -Image <file.vhdx>" }
    return $vm
}

function Get-KvpGuestItems([string]$vmName) {
    # Items the guest published (pool 1), e.g. PveInitialRootPassword.
    $items = @{}
    $vmw = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_ComputerSystem -Filter "ElementName='$vmName'"
    if (-not $vmw) { return $items }
    $kvp = Get-CimAssociatedInstance -InputObject $vmw -ResultClassName Msvm_KvpExchangeComponent
    if (-not $kvp -or -not $kvp.GuestExchangeItems) { return $items }
    foreach ($xml in $kvp.GuestExchangeItems) {
        $doc = [xml]$xml
        $n = $doc.INSTANCE.PROPERTY | Where-Object { $_.NAME -eq 'Name' } | ForEach-Object { $_.VALUE }
        $v = $doc.INSTANCE.PROPERTY | Where-Object { $_.NAME -eq 'Data' } | ForEach-Object { $_.VALUE }
        if ($n) { $items[$n] = $v }
    }
    return $items
}

function Get-PveIP([string]$vmName) {
    $a = Get-VMNetworkAdapter -VMName $vmName | Select-Object -First 1
    if ($a -and $a.IPAddresses) {
        return ($a.IPAddresses | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' } | Select-Object -First 1)
    }
    return $null
}

function Test-PveUI([string]$ip) {
    try {
        $c = New-Object Net.Sockets.TcpClient
        $r = $c.BeginConnect($ip, 8006, $null, $null)
        $ok = $r.AsyncWaitHandle.WaitOne(2000) -and $c.Connected
        $c.Close()
        return $ok
    } catch { return $false }
}

function Wait-PveReady([string]$vmName) {
    Info "Waiting for the VM to boot (IP via Hyper-V integration services, then port 8006)..."
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $ip = Get-PveIP $vmName
        if ($ip -and (Test-PveUI $ip)) { return $ip }
        Start-Sleep -Seconds 5
    }
    Fail "Timed out after $TimeoutSec s. Look at the console: pvehv console -Name $vmName"
}

function Show-Access([string]$ip) {
    Write-Host ''
    Write-Host "Proxmox VE web UI : https://${ip}:8006" -ForegroundColor Green
    Write-Host "                    https://$($Name.ToLower()).mshome.net:8006 (Default Switch DNS)"
    Write-Host '  user root, realm "Linux PAM standard authentication"'
    $kvp = Get-KvpGuestItems $Name
    if ($kvp.ContainsKey('PveInitialRootPassword')) {
        Write-Host "  initial root password: $($kvp['PveInitialRootPassword'])  (change it!)" -ForegroundColor Yellow
    } else {
        Write-Host '  initial root password: shown on the VM console (pvehv console)'
    }
}

switch ($Command) {
    'install' {
        Assert-HyperV
        if (-not $Image) { Fail '-Image <proxmox-hyperv.vhdx> is required.' }
        if (-not (Test-Path $Image)) { Fail "Image not found: $Image" }
        if (Get-VM -Name $Name -ErrorAction SilentlyContinue) { Fail "A VM named '$Name' already exists." }
        if (-not (Get-VMSwitch -Name $VMSwitch -ErrorAction SilentlyContinue)) {
            Fail "Virtual switch '$VMSwitch' not found. Available: $((Get-VMSwitch).Name -join ', ')"
        }
        if (-not $Path) { $Path = (Get-VMHost).VirtualHardDiskPath }
        $vmDir = Join-Path $Path $Name
        $disk = Join-Path $vmDir "$Name.vhdx"
        if (Test-Path $disk) { Fail "Disk already exists: $disk" }

        $drive = (Get-Item $Path -ErrorAction SilentlyContinue)
        if (-not $drive) { New-Item -ItemType Directory -Path $Path | Out-Null }
        $free = (Get-PSDrive -Name ((Resolve-Path $Path).Drive.Name)).Free
        $need = (Get-Item $Image).Length + 10GB
        if ($free -lt $need) {
            Write-Warning ("Only {0:N0} GB free on the target drive; the image needs {1:N0} GB now and grows with guests." -f ($free / 1GB), ((Get-Item $Image).Length / 1GB))
        }

        Info "Copying disk to $disk"
        New-Item -ItemType Directory -Force -Path $vmDir | Out-Null
        Copy-Item -Path $Image -Destination $disk

        Info "Creating Generation 2 VM '$Name' ($Cpu vCPU, $MemoryGB GB, switch '$VMSwitch')"
        New-VM -Name $Name -Generation 2 -MemoryStartupBytes ($MemoryGB * 1GB) -VHDPath $disk -SwitchName $VMSwitch -Path $Path | Out-Null
        # Nested virtualization (KVM guests inside Proxmox) needs static memory.
        Set-VMMemory -VMName $Name -DynamicMemoryEnabled $false
        Set-VMProcessor -VMName $Name -Count $Cpu -ExposeVirtualizationExtensions $true
        # Guests bridged on vmbr0 use their own MAC addresses.
        Set-VMNetworkAdapter -VMName $Name -MacAddressSpoofing On
        if ($NoSecureBoot) {
            Set-VMFirmware -VMName $Name -EnableSecureBoot Off
        } else {
            # Proxmox boots through shim, signed by the Microsoft UEFI CA (not the Windows CA).
            Set-VMFirmware -VMName $Name -EnableSecureBoot On -SecureBootTemplate MicrosoftUEFICertificateAuthority
        }
        Set-VMFirmware -VMName $Name -FirstBootDevice (Get-VMHardDiskDrive -VMName $Name)
        # Clean shutdown when Windows shuts down; no automatic start, no checkpoints.
        Set-VM -Name $Name -AutomaticStartAction Nothing -AutomaticStopAction ShutDown -CheckpointType Disabled
        Enable-VMIntegrationService -VMName $Name -Name 'Guest Service Interface' -ErrorAction SilentlyContinue

        Info 'Starting'
        Start-VM -Name $Name
        $ip = Wait-PveReady $Name
        Show-Access $ip
    }
    'start' {
        Assert-HyperV
        $vm = Get-PveVM
        if ($vm.State -ne 'Running') { Start-VM -Name $Name }
        Show-Access (Wait-PveReady $Name)
    }
    'stop' {
        Assert-HyperV
        $vm = Get-PveVM
        if ($vm.State -eq 'Running') {
            Info 'Clean shutdown (Proxmox stops its guests first)...'
            Stop-VM -Name $Name   # guest shutdown through the Hyper-V shutdown integration service
        }
        (Get-VM -Name $Name).State
    }
    'status' {
        Assert-HyperV
        $vm = Get-PveVM
        $ip = Get-PveIP $Name
        $ui = if ($ip) { Test-PveUI $ip } else { $false }
        [pscustomobject]@{
            Name = $vm.Name; State = $vm.State; CPU = $vm.ProcessorCount
            MemoryGB = [math]::Round($vm.MemoryStartup / 1GB); IP = $ip; WebUI = $ui
            Uptime = $vm.Uptime
        } | Format-List
    }
    'ui' {
        Assert-HyperV
        $ip = Get-PveIP $Name
        if (-not $ip) { Fail "No IP yet; is the VM running? (pvehv status)" }
        Start-Process "https://${ip}:8006"
    }
    'password' {
        Assert-HyperV
        $kvp = Get-KvpGuestItems $Name
        if ($kvp.ContainsKey('PveInitialRootPassword')) { $kvp['PveInitialRootPassword'] }
        else { Fail 'Not published (yet). It is also shown on the VM console.' }
    }
    'console' {
        Assert-HyperV
        Get-PveVM | Out-Null
        Start-Process vmconnect.exe -ArgumentList 'localhost', $Name
    }
    'uninstall' {
        Assert-HyperV
        $vm = Get-PveVM
        $disks = (Get-VMHardDiskDrive -VMName $Name).Path
        if ($vm.State -eq 'Running') { Info 'Clean shutdown...'; Stop-VM -Name $Name }
        Remove-VM -Name $Name -Force
        foreach ($d in $disks) { Info "Deleting $d"; Remove-Item -Force $d }
        $dir = Split-Path $disks[0] -Parent
        if ((Get-ChildItem $dir -Force | Measure-Object).Count -eq 0) { Remove-Item $dir }
        Info "VM '$Name' removed."
    }
}
