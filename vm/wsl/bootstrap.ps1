<#
.SYNOPSIS
    Builds the HomeCloud WSL VM from nothing, or brings an existing one up to date.

.DESCRIPTION
    Does the few steps that have to happen on Windows, then hands over to Ansible
    inside the VM. Safe to run again at any time. Run it as yourself, not as
    administrator: Windows asks once, in step 4, the first time.

    1. Writes %UserProfile%\.wslconfig from wslconfig (memory, CPU, no idle shutdown)
    2. Installs the distro if it is missing
    3. Creates the Linux user and installs Ansible (seed.sh)
    4. Creates the media disk, opens the home network ports, and starts the VM with the
       PC (setup_windows.ps1), if any of that is missing
    5. Runs the playbook in ..\ansible
    6. Starts whatever is not running yet

.EXAMPLE
    .\bootstrap.ps1
    .\bootstrap.ps1 -AnsibleArgs '--tags', 'stacks'
    .\bootstrap.ps1 -AnsibleArgs '--tags', 'stacks', '-e', 'stacks_pull=true'
#>
[CmdletBinding()]
param(
    [string]$Distro = "homecloud-vm",
    [string]$Image = "Ubuntu-24.04",
    [string]$User = "homecloud",
    [string[]]$AnsibleArgs = @()
)

$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) "scripts"
. (Join-Path $scripts "common.ps1")
$ErrorActionPreference = "Stop"

function ConvertTo-WslPath {
    param([string]$Path)
    $full = (Resolve-Path $Path).Path
    "/mnt/" + $full.Substring(0, 1).ToLower() + ($full.Substring(2) -replace '\\', '/')
}

function Invoke-InDistro {
    # --exec skips the Linux shell, so paths with spaces arrive in one piece
    param([string]$AsUser, [string[]]$Command)
    # Windows PowerShell turns anything a program prints to stderr into an error when
    # the output is redirected. Ansible prints its warnings there, so go by exit code.
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    & wsl.exe -d $Distro -u $AsUser --exec @Command
    $ErrorActionPreference = $previous
    if ($LASTEXITCODE -ne 0) {
        throw "Failed inside ${Distro}: $($Command -join ' ')"
    }
}

function Restart-DistroIfNeeded {
    # /etc/wsl.conf is only read when the distro starts
    & wsl.exe -d $Distro -u root --exec /usr/bin/test -f /var/lib/homecloud/wsl-restart-needed
    if ($LASTEXITCODE -eq 0) {
        Write-Output "Restarting $Distro to apply /etc/wsl.conf..."
        & wsl.exe -d $Distro -u root --exec /usr/bin/rm -f /var/lib/homecloud/wsl-restart-needed
        & wsl.exe --terminate $Distro | Out-Null
        Start-Sleep -Seconds 3
        Invoke-InDistro root @("/usr/bin/true")
    }
}

function Test-WindowsSetup {
    # Whether setup_windows.ps1 has done everything common.ps1 asks for
    if (-not (Test-Path $MediaImage)) { return $false }
    if (-not (Get-ScheduledTask -TaskName $HomeCloudTask -ErrorAction SilentlyContinue)) { return $false }
    $open = @(& netsh.exe interface portproxy show v4tov6 |
        ForEach-Object { if ($_ -match '^0\.0\.0\.0\s+(\d+)\s+::1\s') { [int]$Matches[1] } })
    if (Compare-Object @($LanPorts) $open) { return $false }
    if ($LanPorts.Count -and -not (Get-NetFirewallRule -DisplayName $LanRule -ErrorAction SilentlyContinue)) { return $false }
    return $true
}

$wslDir = ConvertTo-WslPath $PSScriptRoot

# ------------------------------------------------------------------------------
# 1. VM size
# ------------------------------------------------------------------------------
$source = Join-Path $PSScriptRoot "wslconfig"
$target = Join-Path $env:USERPROFILE ".wslconfig"
# The VM gets what Windows does not need: 6 GB on this PC as it is, more once it has more.
# See "Size of the VM" in ..\README.md.
$pcMemory = [math]::Round((Get-CimInstance Win32_OperatingSystem).TotalVisibleMemorySize / 1MB)
$vmMemory = if ($pcMemory -ge 30) { $pcMemory - 9 } else { [math]::Max(4, $pcMemory - 6) }
$wanted = (Get-Content $source -Raw) -replace '(?m)^memory=\d+GB', "memory=${vmMemory}GB"
$current = if (Test-Path $target) { Get-Content $target -Raw } else { "" }
if ($wanted -ne $current) {
    if ($current) {
        $backup = "$target.bak-" + (Get-Date -Format "yyyyMMdd-HHmmss")
        Copy-Item $target $backup
        Write-Output "Saved the old .wslconfig as $backup"
    }
    Set-Content $target $wanted -NoNewline -Encoding ASCII
    Write-Warning ".wslconfig changed. It applies after 'wsl --shutdown', which stops every WSL distro."
}

# ------------------------------------------------------------------------------
# 2. Distro
# ------------------------------------------------------------------------------
$installed = (& wsl.exe --list --quiet) | ForEach-Object { $_.Trim() }
if ($installed -notcontains $Distro) {
    Write-Output "Installing $Image as $Distro..."
    & wsl.exe --install $Image --name $Distro --no-launch
    if ($LASTEXITCODE -ne 0) { throw "Could not install $Image" }
}

# ------------------------------------------------------------------------------
# 3. User and Ansible
# ------------------------------------------------------------------------------
Invoke-InDistro root @("/bin/bash", "$wslDir/seed.sh", $User)
Restart-DistroIfNeeded

# ------------------------------------------------------------------------------
# 4. Media disk, home network, start with the PC
# ------------------------------------------------------------------------------
if (Test-WindowsSetup) {
    if (-not (Mount-Media $Distro)) { throw "$MediaImage could not be attached" }
} else {
    Write-Output "Windows will ask for administrator rights..."
    & (Join-Path $PSScriptRoot "setup_windows.ps1") -Distro $Distro
    if ($LASTEXITCODE -ne 0) { throw "setup_windows.ps1 did not finish" }
}

# ------------------------------------------------------------------------------
# 5. Everything inside the VM
# ------------------------------------------------------------------------------
Invoke-InDistro $User (@("/bin/bash", "$wslDir/run_playbook.sh") + $AnsibleArgs)
Restart-DistroIfNeeded

# ------------------------------------------------------------------------------
# 6. Start
# ------------------------------------------------------------------------------
& (Join-Path $scripts "start_servers.ps1") -Distro $Distro
if ($LASTEXITCODE -ne 0) { throw "start_servers.ps1 did not finish" }

Write-Output ""
Write-Output "Done. Open a shell in the VM with: wsl -d $Distro"
exit 0
