# ============================
# Stop HomeCloud Services
# ============================
# Stops every container and the WSL VM, and lets go of the media drive, so the drive can
# be unplugged. Start again with start_servers.ps1.
#
# "wsl --shutdown" stops every WSL distro, not only this one. The media disk image stays
# attached, and D: busy, until it does.

param(
    [string]$Distro = "homecloud-vm"
)

. "$PSScriptRoot\common.ps1"
$ErrorActionPreference = "Continue"

$running = (& wsl.exe --list --running --quiet) | ForEach-Object { $_.Trim() }
if ($running -contains $Distro) {
    Write-Output "Stopping the containers..."
    & wsl.exe -d $Distro -u root --exec /usr/bin/systemctl stop docker.socket docker.service
    if ($LASTEXITCODE -ne 0) { Write-Output "Docker did not stop cleanly. Nothing else was touched."; exit 1 }
    & wsl.exe -d $Distro -u root --exec /usr/bin/sync
}
Write-Output "Stopping WSL..."
& wsl.exe --shutdown

Write-Output ""
Write-Output "Stopped. To unplug the drive, use 'Safely Remove Hardware' in the taskbar first."
Write-Output "If Windows says it is in use, quit the programs that use D:, such as Steam."
exit 0
