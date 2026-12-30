# Shared by the scripts here and in ..\wsl. Load it with: . "$PSScriptRoot\common.ps1"

$env:WSL_UTF8 = "1"   # wsl.exe prints UTF-16 otherwise, which breaks text matching

# The scheduled task that starts the VM with the PC
$HomeCloudTask = "HomeCloud"
# The Linux disk image that holds the media. WSL shows it as /mnt/wsl/<name>.
$MediaImage = "D:\homecloud\media.vhdx"
$MediaName = "media"
# Ports that devices on the home network can reach without Tailscale, such as a TV.
# Run ..\wsl\setup_windows.ps1 after changing this.
$LanPorts = @(8096)   # Emby
$LanRule = "HomeCloud on the home network"

function Test-Elevated {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-Elevated {
    # Runs a script again as administrator, after Windows asks you, and shows what it
    # printed. Returns its exit code.
    param([string]$Script, [string]$Arguments = "")
    $log = Join-Path $env:TEMP ("homecloud-" + [guid]::NewGuid().ToString("N") + ".log")
    $inner = "& '$Script' $Arguments *>&1 | Out-File -LiteralPath '$log' -Encoding utf8; exit `$LASTEXITCODE"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($inner))
    try {
        $process = Start-Process -FilePath "powershell.exe" -Verb RunAs -WindowStyle Hidden -Wait -PassThru `
            -ArgumentList "-NoProfile", "-ExecutionPolicy", "Bypass", "-EncodedCommand", $encoded -ErrorAction Stop
    } catch {
        Write-Host "Administrator rights were not given: $($_.Exception.Message)"
        return 1
    }
    if (Test-Path $log) { Get-Content $log | Out-Host; Remove-Item $log }
    return $process.ExitCode
}

function Test-MediaAttached {
    # Looks only when the distro already runs. Asking would otherwise start it, and it has
    # to start after the image is attached, or it comes up without its media.
    param([string]$Distro)
    $running = (& wsl.exe --list --running --quiet) | ForEach-Object { $_.Trim() }
    if ($running -notcontains $Distro) { return $false }
    & wsl.exe -d $Distro --exec /usr/bin/mountpoint -q "/mnt/wsl/$MediaName"
    return ($LASTEXITCODE -eq 0)
}

function Connect-MediaImage {
    # Needs administrator rights. WSL forgets the image at every "wsl --shutdown".
    & wsl.exe --mount --vhd $MediaImage --name $MediaName --type ext4 --options noatime | Out-Host
    return ($LASTEXITCODE -eq 0)
}

function Mount-Media {
    # Attaches the image if it is not there yet. Returns whether it is now. Only an
    # administrator may attach it, so without those rights it asks the scheduled task to.
    param([string]$Distro)
    if (Test-MediaAttached $Distro) { return $true }
    if (Test-Elevated) {
        Write-Host "Attaching $MediaImage..."
        if (Connect-MediaImage) { return $true }
        # It also fails if WSL already has the image. Starting the VM shows which.
        & wsl.exe -d $Distro --exec /usr/bin/true
        return (Test-MediaAttached $Distro)
    }
    Write-Host "Asking the $HomeCloudTask task to attach $MediaImage..."
    try { Start-ScheduledTask -TaskName $HomeCloudTask -ErrorAction Stop } catch {
        Write-Host "There is no $HomeCloudTask task. Run wsl\setup_windows.ps1 first."
        return $false
    }
    foreach ($attempt in 1..30) {
        Start-Sleep -Seconds 2
        if (Test-MediaAttached $Distro) { return $true }
    }
    return $false
}

function Update-Wsl {
    # Never stops the start of the VM: a problem here is only written to the log
    param([string]$Distro, [int]$TimeoutSeconds = 300)
    $stamp = Join-Path $env:ProgramData "homecloud\wsl-updated"
    if (-not (Test-Elevated)) { return }
    if ((Test-Path $stamp) -and (Get-Item $stamp).LastWriteTime -gt (Get-Date).AddDays(-28)) { return }
    $running = (& wsl.exe --list --running --quiet) | ForEach-Object { $_.Trim() }
    if ($running -contains $Distro) { return }
    Write-Host "Looking for a new version of WSL..."
    try {
        $process = Start-Process -FilePath "wsl.exe" -ArgumentList "--update", "--web-download" -WindowStyle Hidden -PassThru
        # Without this line, ExitCode stays empty
        $null = $process.Handle
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            $process.Kill()
            Write-Host "Updating WSL took too long. It tries again at the next start."
            return
        }
        if ($process.ExitCode -ne 0) {
            Write-Host "Updating WSL failed with code $($process.ExitCode). It tries again at the next start."
            return
        }
        New-Item -ItemType Directory -Force -Path (Split-Path $stamp) | Out-Null
        Set-Content -Path $stamp -Value (Get-Date -Format o)
    } catch {
        Write-Host "Updating WSL failed: $($_.Exception.Message)"
    }
}
