param(
    [ValidateSet('Start', 'Stop', 'Status')]
    [string]$Action = 'Status',
    [switch]$Quiet,
    [string]$Distro = 'Immich-WSL-Tools',
    [Parameter(Mandatory = $true)][string]$ServerIp,
    [Parameter(Mandatory = $true)][string]$ServerSshHost,
    [Parameter(Mandatory = $true)][string]$ControlSubnet
)

$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run the matching Immich ML scheduled task to control the service.'
}

$sshPath = (Get-Command ssh.exe -ErrorAction Stop).Source
$hostAlias = $ServerSshHost
$gate = '/usr/local/sbin/immich-local-ml-gate'
$logPath = Join-Path $PSScriptRoot 'ml-control.log'
Start-Transcript -LiteralPath $logPath -Append -Force | Out-Null
Write-Output "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') Action=$Action"

function Invoke-RemoteControl([string]$Command) {
    & $sshPath -o BatchMode=yes -o ConnectTimeout=8 $hostAlias $Command
    if ($LASTEXITCODE -ne 0) { throw 'Immich server control failed' }
}

try {
    switch ($Action) {
        'Start' {
            Start-ScheduledTask -TaskName 'Immich Local ML'
            & wsl.exe --distribution $distro --exec /usr/local/sbin/immich-ml-control start
            if ($LASTEXITCODE -ne 0) { throw 'Local CUDA service could not start' }
            try {
                & (Join-Path $PSScriptRoot 'keep-immich-ml-online.ps1') -Once -Distro $Distro -ServerIp $ServerIp -ServerSshHost $ServerSshHost -ControlSubnet $ControlSubnet
                Invoke-RemoteControl "$gate --start"
            }
            catch {
                & wsl.exe --distribution $distro --exec /usr/local/sbin/immich-ml-control stop
                throw
            }
            Write-Host 'Immich machine learning started on the local GPU.' -ForegroundColor Green
        }
        'Stop' {
            $remoteError = $null
            try { Invoke-RemoteControl "$gate --stop" }
            catch { $remoteError = $_ }
            & wsl.exe --distribution $distro --exec /usr/local/sbin/immich-ml-control stop
            if ($LASTEXITCODE -ne 0) { throw 'Local CUDA service could not stop' }
            if ($remoteError) { throw $remoteError }
            Write-Host 'Immich machine learning stopped. Queues are paused.' -ForegroundColor Green
        }
        'Status' {
            & wsl.exe --distribution $distro --exec /usr/local/sbin/immich-ml-control status
            if ($LASTEXITCODE -ne 0) { throw 'Cannot read local CUDA service status' }
            Invoke-RemoteControl "$gate --status"
        }
    }
}
catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
finally {
    Stop-Transcript | Out-Null
}
