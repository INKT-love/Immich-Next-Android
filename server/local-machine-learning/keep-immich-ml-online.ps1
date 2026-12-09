param(
    [switch]$Once,
    [string]$Distro = 'Immich-WSL-Tools',
    [Parameter(Mandatory = $true)][string]$ServerIp,
    [Parameter(Mandatory = $true)][string]$ServerSshHost,
    [Parameter(Mandatory = $true)][string]$ControlSubnet,
    [string]$WorkPath = $PSScriptRoot
)

$ErrorActionPreference = 'Stop'

$listenPort = 3003
$wslPath = Join-Path $env:WINDIR 'System32\wsl.exe'
$netshPath = Join-Path $env:WINDIR 'System32\netsh.exe'
$sshPath = (Get-Command ssh.exe -ErrorAction Stop).Source
$statePath = Join-Path $workPath 'portproxy-state.json'
$logPath = Join-Path $workPath 'portproxy-startup.log'
$lastMapping = $null
$lastPublishedHost = $null
$wslKeeper = $null

function Write-Log([string]$Message) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message"
    Add-Content -LiteralPath $logPath -Value $line -Encoding utf8
}

function Get-HostAddress {
    $route = Find-NetRoute -RemoteIPAddress $serverIp |
        Where-Object { $_.IPAddress -and $_.IPAddress -notmatch ':' } |
        Select-Object -First 1
    if (-not $route) {
        throw "No local address has a route to $serverIp"
    }
    return $route.IPAddress
}

function Get-WslAddress {
    $output = & $wslPath --distribution $distro --exec /sbin/ip -4 -o addr show dev eth0 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Cannot read the WSL network address: $output"
    }
    $match = [regex]::Match(($output -join ' '), '\binet\s+(\d{1,3}(?:\.\d{1,3}){3})/')
    if (-not $match.Success) {
        throw "WSL did not report an IPv4 address: $output"
    }
    return $match.Groups[1].Value
}

do {
    try {
        if (-not $wslKeeper -or $wslKeeper.HasExited) {
            $existingKeeper = Get-CimInstance Win32_Process -Filter "Name='wsl.exe'" |
                Where-Object { $_.CommandLine -like '*--distribution $Distro --exec /usr/local/sbin/immich-ml-keepalive*' } |
                Select-Object -First 1
            if ($existingKeeper) {
                $wslKeeper = Get-Process -Id $existingKeeper.ProcessId -ErrorAction SilentlyContinue
            }
            if (-not $wslKeeper -or $wslKeeper.HasExited) {
                $wslKeeper = Start-Process -FilePath $wslPath -ArgumentList @(
                    '--distribution', $distro, '--exec', '/usr/local/sbin/immich-ml-keepalive'
                ) -WindowStyle Hidden -PassThru
            }
            Start-Sleep -Seconds 2
        }
        $null = & $wslPath --distribution $distro --exec /usr/local/sbin/immich-ml-bootstrap 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw 'The WSL Immich ML bootstrap failed'
        }

        $hostAddress = Get-HostAddress
        $wslAddress = Get-WslAddress
        if (-not (Get-NetFirewallRule -DisplayName 'Immich Local ML on LAN' -ErrorAction SilentlyContinue)) {
            New-NetFirewallRule -DisplayName 'Immich Local ML on LAN' -Direction Inbound `
                -Action Allow -Protocol TCP -LocalPort $listenPort -RemoteAddress $serverIp `
                -Profile Any | Out-Null
        }
        if (-not (Get-NetFirewallRule -DisplayName 'Immich Mobile ML Control' -ErrorAction SilentlyContinue)) {
            New-NetFirewallRule -DisplayName 'Immich Mobile ML Control' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 3004 -RemoteAddress $ControlSubnet -Profile Any | Out-Null
        }
        $mapping = "$hostAddress|$wslAddress"
        if ($mapping -ne $lastMapping) {
            if (Test-Path -LiteralPath $statePath) {
                $previous = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
                if ($previous.listenAddress -match '^\d{1,3}(?:\.\d{1,3}){3}$') {
                    & $netshPath interface portproxy delete v4tov4 `
                        listenaddress=$($previous.listenAddress) listenport=$listenPort *> $null
                }
            }
            & $netshPath interface portproxy delete v4tov4 `
                listenaddress=$hostAddress listenport=$listenPort *> $null
            & $netshPath interface portproxy add v4tov4 `
                listenaddress=$hostAddress listenport=$listenPort `
                connectaddress=$wslAddress connectport=$listenPort
            if ($LASTEXITCODE -ne 0) {
                throw 'Windows could not update the WSL port forwarding rule'
            }
            & $netshPath interface portproxy delete v4tov4 listenaddress=$hostAddress listenport=3004 *> $null
            & $netshPath interface portproxy add v4tov4 listenaddress=$hostAddress listenport=3004 connectaddress=$wslAddress connectport=3004
            if ($LASTEXITCODE -ne 0) {
                throw 'Windows could not publish the mobile machine-learning control port'
            }
            @{ listenAddress = $hostAddress; connectAddress = $wslAddress } |
                ConvertTo-Json | Set-Content -LiteralPath $statePath -Encoding utf8
            $lastMapping = $mapping
            Write-Log "Forwarding ${hostAddress}:$listenPort to ${wslAddress}:$listenPort"
        }

        if ($hostAddress -ne $lastPublishedHost) {
            $remoteCommand = "install -d -m 0755 /etc/immich; printf '%s\n' '$hostAddress' > /etc/immich/local-ml-host-ip; chmod 0644 /etc/immich/local-ml-host-ip"
            & $sshPath -o BatchMode=yes -o ConnectTimeout=5 $ServerSshHost $remoteCommand *> $null
            if ($LASTEXITCODE -eq 0) {
                $lastPublishedHost = $hostAddress
                Write-Log "Published the reachable host address $hostAddress to the Immich server"
            }
        }

    }
    catch {
        Write-Log "Startup forwarding check failed: $($_.Exception.Message)"
        $lastMapping = $null
        if ($Once) { throw }
    }
    if (-not $Once) { Start-Sleep -Seconds 30 }
} while (-not $Once)
