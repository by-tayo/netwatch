# Replace <SENSOR_IP> with the address of your sensor VM before running this script.
# create-sensor-vm.ps1
# Creates the Hyper-V VM that will run Suricata for NetWatch, on the LabNAT switch.
# Run it from an ADMINISTRATOR PowerShell window:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\create-sensor-vm.ps1

$ErrorActionPreference = 'Stop'

$vmName     = 'netwatch-sensor'
$switchName = 'LabNAT'
$isoPath    = Join-Path $env:USERPROFILE 'Downloads\ubuntu-24.04.5-live-server-amd64.iso'
$ramBytes   = 2GB
$cpuCount   = 2
$diskBytes  = 20GB

# ---- checks: stop before changing anything ----
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "Stopped: open PowerShell as Administrator and run this again. Nothing was changed."
    exit 1
}
if (-not (Test-Path $isoPath -PathType Leaf)) {
    Write-Host "Stopped: the Ubuntu ISO was not found at $isoPath. Nothing was changed."
    exit 1
}
if (Get-VM -Name $vmName -ErrorAction SilentlyContinue) {
    Write-Host "Stopped: a VM named $vmName already exists. Nothing was changed."
    exit 1
}
if (-not (Get-VMSwitch -Name $switchName -ErrorAction SilentlyContinue)) {
    Write-Host "Stopped: there is no virtual switch named $switchName. Nothing was changed."
    exit 1
}

$vhdFolder = (Get-VMHost).VirtualHardDiskPath
$vhdPath   = Join-Path $vhdFolder "$vmName.vhdx"
if (Test-Path $vhdPath) {
    Write-Host "Stopped: a disk file already exists at $vhdPath. Nothing was changed."
    exit 1
}

$driveLetter = (Split-Path -Qualifier $vhdFolder).TrimEnd(':')
$freeGB = [math]::Round((Get-PSDrive -Name $driveLetter).Free / 1GB, 1)
if ($freeGB -lt 30) {
    Write-Host "Stopped: only $freeGB GB free on drive $driveLetter, and about 30 GB is needed. Nothing was changed."
    exit 1
}

# ---- warn (but do not stop) if the planned address already answers ----
if (Test-Connection -ComputerName <SENSOR_IP> -Count 1 -Quiet) {
    Write-Host "Warning: something already answers at <SENSOR_IP>. Pick a different address when installing Ubuntu."
}

# ---- build the VM ----
New-VM -Name $vmName -Generation 2 -MemoryStartupBytes $ramBytes -NewVHDPath $vhdPath -NewVHDSizeBytes $diskBytes -SwitchName $switchName | Out-Null
Set-VMProcessor -VMName $vmName -Count $cpuCount
Set-VMMemory -VMName $vmName -DynamicMemoryEnabled $false
Set-VM -Name $vmName -AutomaticCheckpointsEnabled $false
Set-VMFirmware -VMName $vmName -SecureBootTemplate 'MicrosoftUEFICertificateAuthority'
Add-VMDvdDrive -VMName $vmName -Path $isoPath
$dvd = Get-VMDvdDrive -VMName $vmName
Set-VMFirmware -VMName $vmName -FirstBootDevice $dvd

Start-VM -Name $vmName

Get-VM -Name $vmName | Select-Object Name, State, ProcessorCount, @{n='RAM_GB';e={[math]::Round($_.MemoryStartup/1GB,1)}}

if (Get-Command vmconnect.exe -ErrorAction SilentlyContinue) {
    Start-Process vmconnect.exe -ArgumentList 'localhost', $vmName
    Write-Host "Done. The VM console window should open. If it does not, open Hyper-V Manager and double-click $vmName."
} else {
    Write-Host "Done. Open Hyper-V Manager and double-click $vmName to see its screen."
}
