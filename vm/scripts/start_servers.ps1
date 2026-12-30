# ============================
# Start HomeCloud Services
# ============================
# Attaches the media drive and starts the WSL VM. Docker inside it starts with the VM
# and brings every container back up. The scheduled task from ..\wsl\setup_windows.ps1
# runs this when the PC starts. Safe to run by hand at any time.

param(
    [string]$Distro = "homecloud-vm",
    [string]$LogFile = ""
)

. "$PSScriptRoot\common.ps1"
# Go by exit codes. A caller's "Stop" would turn Docker's stderr into a fatal error.
$ErrorActionPreference = "Continue"
if ($LogFile) {
    New-Item -ItemType Directory -Force -Path (Split-Path $LogFile) | Out-Null
    Start-Transcript -Path $LogFile | Out-Null
}

function Stop-WithError {
    param([string]$Text)
    Write-Output $Text
    if ($LogFile) { Stop-Transcript | Out-Null }
    exit 1
}

# ------------------------------------------------------------------------------
# WSL
# ------------------------------------------------------------------------------
# Brings a new Linux kernel. Updating stops every VM and lets go of the media drive, so it comes
# before both, and at most once a month. Without internet, or if it takes too long, the VM starts as it is
Update-Wsl $Distro

# ------------------------------------------------------------------------------
# Media drive
# ------------------------------------------------------------------------------
# A USB drive can take a while to appear after the PC starts
$drive = Split-Path -Qualifier $MediaImage
foreach ($attempt in 1..60) {
    if (Test-Path "$drive\") { break }
    if ($attempt -eq 1) { Write-Output "Waiting for the $drive drive..." }
    Start-Sleep -Seconds 2
}
if (-not (Test-Path "$drive\")) { Stop-WithError "The $drive drive is not connected. Nothing was started." }

if (-not (Test-Path $MediaImage)) { Stop-WithError "$MediaImage is missing. On a new PC, run wsl\bootstrap.ps1." }
if (-not (Mount-Media $Distro)) { Stop-WithError "$MediaImage could not be attached. Nothing was started." }

# ------------------------------------------------------------------------------
# VM
# ------------------------------------------------------------------------------
Write-Output "Starting $Distro..."
# One long-lived process holds the VM open. .wslconfig already turns off the idle
# shutdown; this covers a WSL update changing that default.
& wsl.exe -d $Distro --exec /usr/bin/pgrep -fx "sleep infinity" | Out-Null
if ($LASTEXITCODE -ne 0) {
    Start-Process -FilePath "wsl.exe" -WindowStyle Hidden `
        -ArgumentList "-d", $Distro, "--exec", "sleep", "infinity"
}

# Does nothing when Docker already runs. If the VM came up before the drive did, Docker
# gave up, and this is what brings it back.
$ready = $false
foreach ($attempt in 1..30) {
    & wsl.exe -d $Distro -u root --exec /usr/bin/systemctl start docker 2>$null
    & wsl.exe -d $Distro --exec /usr/bin/docker info *> $null
    if ($LASTEXITCODE -eq 0) { $ready = $true; break }
    & wsl.exe -d $Distro -u root --exec /usr/bin/systemctl reset-failed docker.service docker.socket 2>$null
    Start-Sleep -Seconds 2
}
if (-not $ready) {
    Stop-WithError "Docker did not answer. Check with: wsl -d $Distro -- systemctl status docker mnt-media.mount"
}
& wsl.exe -d $Distro --exec /usr/bin/docker ps --format "table {{.Names}}\t{{.Status}}"

Write-Output ""
Write-Output "Emby:   http://localhost:8096"
Write-Output "Immich: http://localhost:2283"
if ($LogFile) { Stop-Transcript | Out-Null }
exit 0
