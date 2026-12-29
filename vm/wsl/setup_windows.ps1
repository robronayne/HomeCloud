<#
.SYNOPSIS
    Sets up everything on the Windows side that needs administrator rights.

.DESCRIPTION
    bootstrap.ps1 runs this when any of it is missing. Windows asks for administrator
    rights once. Safe to run again at any time.

    1. Creates the Linux disk image that holds the media, and attaches it to WSL. An
       image that exists is only attached, and never formatted again.
    2. Lets the home network reach the ports in $LanPorts, for devices without Tailscale.
       WSL answers only on this PC itself, so Windows passes them on.
    3. Adds the scheduled task that attaches the image and starts the VM with the PC,
       before anyone signs in. It runs as you, since WSL belongs to your Windows account,
       and stores no password. It logs to %LOCALAPPDATA%\HomeCloud\start.log.

    Names, paths and ports are in ..\scripts\common.ps1.

.PARAMETER MaximumGB
    How large the image may grow. It starts at about 24 GB. Used only when creating it.

.PARAMETER Remove
    Takes away the task and the home network access. The image is left alone.
#>
[CmdletBinding()]
param(
    [string]$Distro = "homecloud-vm",
    [int]$MaximumGB = 18432,
    [switch]$Remove
)

$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) "scripts"
. (Join-Path $scripts "common.ps1")

if (-not (Test-Elevated)) {
    $arguments = "-Distro $Distro -MaximumGB $MaximumGB" + $(if ($Remove) { " -Remove" } else { "" })
    exit (Invoke-Elevated -Script $PSCommandPath -Arguments $arguments)
}
# Go by exit codes. "Stop" would turn what WSL prints to stderr into a fatal error.
$ErrorActionPreference = "Continue"

function Get-DiskName { (& wsl.exe -d $Distro --exec /usr/bin/lsblk -dno NAME) | ForEach-Object { $_.Trim() } }

function New-MediaImage {
    # Returns whether there is now an image with a file system and the media folders
    New-Item -ItemType Directory -Force -Path (Split-Path $MediaImage) | Out-Null
    $commands = Join-Path $env:TEMP "homecloud-diskpart.txt"
    "create vdisk file=`"$MediaImage`" maximum=$($MaximumGB * 1024) type=expandable" |
        Out-File $commands -Encoding ascii
    & diskpart.exe /s $commands | Out-Host
    $code = $LASTEXITCODE
    Remove-Item $commands
    if ($code -ne 0 -or -not (Test-Path $MediaImage)) { Write-Host "Could not create $MediaImage"; return $false }

    # The new disk is the one that was not there before
    $before = Get-DiskName
    & wsl.exe --mount --vhd $MediaImage --bare | Out-Host
    if ($LASTEXITCODE -ne 0) { Write-Host "WSL could not attach $MediaImage"; return $false }
    Start-Sleep -Seconds 2
    $added = @(Get-DiskName | Where-Object { $before -notcontains $_ })
    if ($added.Count -ne 1) {
        & wsl.exe --unmount "\\?\$MediaImage" | Out-Host
        Write-Host "Expected one new disk and found $($added.Count): $($added -join ', '). Nothing was formatted."
        return $false
    }
    $device = "/dev/$($added[0])"

    # blkid returns 2 only when the disk is blank
    & wsl.exe -d $Distro -u root --exec /usr/sbin/blkid -p $device | Out-Host
    if ($LASTEXITCODE -ne 2) { Write-Host "$device is not blank. Nothing was formatted."; return $false }
    # Few, large files, so one inode per MB. -G keeps the bookkeeping together: spread
    # out, as it is by default, it makes a new image grow to 290 GB with nothing in it.
    & wsl.exe -d $Distro -u root --exec /usr/sbin/mkfs.ext4 -q -L homecloud-media -i 1048576 -m 0 -G 256 $device | Out-Host
    if ($LASTEXITCODE -ne 0) { Write-Host "Could not format $device"; return $false }
    & wsl.exe --unmount "\\?\$MediaImage" | Out-Host
    if (-not (Connect-MediaImage)) { return $false }

    # Ansible never makes these. If one is missing, it is the wrong disk, and Docker must
    # not start. Keep them in step with media_required_dirs in ..\ansible\group_vars\all.yaml.
    $root = "/mnt/wsl/$MediaName"
    & wsl.exe -d $Distro -u root --exec /usr/bin/mkdir -p "$root/movies" "$root/tv" "$root/downloads" "$root/books" "$root/immich/upload"
    & wsl.exe -d $Distro -u root --exec /usr/bin/chown -R 1000:1000 $root
    return ($LASTEXITCODE -eq 0)
}

function Remove-LanAccess {
    Get-NetFirewallRule -DisplayName $LanRule -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    foreach ($line in (& netsh.exe interface portproxy show v4tov6)) {
        if ($line -match '^0\.0\.0\.0\s+(\d+)\s+::1\s') {
            & netsh.exe interface portproxy delete v4tov6 listenaddress=0.0.0.0 listenport=$($Matches[1]) | Out-Null
        }
    }
}

if ($Remove) {
    Remove-LanAccess
    Unregister-ScheduledTask -TaskName $HomeCloudTask -Confirm:$false -ErrorAction SilentlyContinue
    Write-Output "Removed the $HomeCloudTask task and the home network access. $MediaImage is untouched."
    exit 0
}

# ------------------------------------------------------------------------------
# 1. Media disk
# ------------------------------------------------------------------------------
if (Test-Path $MediaImage) {
    if (-not (Mount-Media $Distro)) { Write-Output "WSL could not attach $MediaImage."; exit 1 }
} elseif (-not (New-MediaImage)) { exit 1 }
Write-Output "The media disk is attached."

# ------------------------------------------------------------------------------
# 2. Home network
# ------------------------------------------------------------------------------
# To ::1, not 127.0.0.1. With the VM down, 127.0.0.1 would lead back to this same rule and
# Windows would forward to itself without end.
Remove-LanAccess
foreach ($port in $LanPorts) {
    & netsh.exe interface portproxy add v4tov6 listenaddress=0.0.0.0 listenport=$port connectaddress=::1 connectport=$port | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Output "Could not forward port $port."; exit 1 }
}
if ($LanPorts.Count) {
    # Home Wi-Fi is often marked as a public network, so any profile, but only devices on
    # the same network
    New-NetFirewallRule -DisplayName $LanRule -Direction Inbound -Action Allow -Protocol TCP `
        -LocalPort $LanPorts -RemoteAddress LocalSubnet -Profile Any | Out-Null
    if (-not $?) { Write-Output "Could not add the firewall rule."; exit 1 }
    Write-Output "The home network can reach port $($LanPorts -join ', ')."
}

# ------------------------------------------------------------------------------
# 3. Start with the PC
# ------------------------------------------------------------------------------
$user = "$env:USERDOMAIN\$env:USERNAME"
$log = Join-Path $env:LOCALAPPDATA "HomeCloud\start.log"
$start = Join-Path $scripts "start_servers.ps1"
$action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$start`" -LogFile `"$log`""
# At sign-in as well, in case the drive was not there when the PC started
$triggers = @(
    (New-ScheduledTaskTrigger -AtStartup),
    (New-ScheduledTaskTrigger -AtLogOn -User $user)
)
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType S4U -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $HomeCloudTask -Action $action -Trigger $triggers -Principal $principal `
    -Settings $settings -Description "Starts the HomeCloud WSL VM and attaches its media disk" -Force | Out-Null
if (-not $?) { Write-Output "Could not add the $HomeCloudTask task."; exit 1 }
Write-Output "The VM starts with the PC. Its log: $log"
exit 0
