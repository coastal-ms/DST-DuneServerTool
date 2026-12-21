# Routes for Web Interface links (File Browser, Director).

Register-DuneRoute -Method GET -Path '/api/links' -Handler {
    param($Req, $Res)
    $nextGen = Get-DuneSelectedNextGenWorld -Request $Req
    if ($nextGen) {
        try {
            $status = Get-DuneNextGenPreviewStatus -ExpectedWorld $nextGen
            $localTools = Test-DuneLocalOnlyRequest -Request $Req
            $fileBrowser = @{available=$localTools;url=$null;reason=$null}
            $director = @{available=($localTools -and [bool]$status.directorRunning);url=$null;reason=$null}
            if ($localTools) {
                $fileBrowser.nextGenTool = 'fileBrowser'
                $director.nextGenTool = 'director'
                if (-not $director.available) { $director.reason = 'Start the battlegroup to open Director.' }
            } else {
                $fileBrowser.reason = 'Open File Browser from DST on the host.'
                $director.reason = 'Open Director from DST on the host.'
            }
            Write-DuneJson -Response $Res -Body @{
                vmRunning=$true; bgRunning=[bool]$status.worldRunning
                fileBrowser=$fileBrowser
                director=$director
            }
        } catch { Write-DuneError -Response $Res -Status 503 -Message $_.Exception.Message }
        return
    }
    try {
        $force = $false
        if ($Req.QueryString['force']) {
            $force = ($Req.QueryString['force'] -eq '1' -or $Req.QueryString['force'] -eq 'true')
        }
        $links = Get-DuneLinks -Force:$force
        Write-DuneJson -Response $Res -Body $links
    } catch {
        Write-DuneError -Response $Res -Status 500 -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method POST -Path '/api/links/nextgen/{tool}' -LocalOnly -Handler {
    param($req, $res, $routeParams)
    $world = Get-DuneSelectedNextGenWorld $req
    $tool = [string]$routeParams.tool
    if (-not $world -or $tool -cnotin @('fileBrowser','director')) {
        Write-DuneError -Response $res -Status 400 -Message 'Select a NextGen web interface.'
        return
    }
    try {
        $guest = Invoke-DuneNextGenRequest -ExpectedWorld $world -Action status
        if ($guest.lanHosted) {
            $route = @(Find-NetRoute -RemoteIPAddress $guest.endpoint -ErrorAction Stop)
            $direct = $route | Where-Object { $_.DestinationPrefix -and $_.NextHop -eq '0.0.0.0' } | Select-Object -First 1
            $hostAdapter = $route | Where-Object {
                $direct -and $_.InterfaceIndex -eq $direct.InterfaceIndex -and
                (Test-DuneNextGenLanAddress $_.IPAddress)
            } | Select-Object -First 1
            if (-not $hostAdapter) { throw 'Windows has no direct LAN IPv4 route to the paired NextGen guest.' }
        } else {
            $adapterName = 'vEthernet (' + $guest.switchName + ')'
            $hostAdapter = Get-NetIPAddress -InterfaceAlias $adapterName -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { Test-DuneNextGenLocalSubnet -Endpoint $guest.endpoint -LocalAddresses @($_) } |
                Sort-Object PrefixLength -Descending | Select-Object -First 1
            if (-not $hostAdapter) { throw 'Windows has no IPv4 address on the saved NextGen switch that can reach the guest.' }
        }
        $link = Invoke-DuneNextGenRequest -ExpectedWorld $world -Action web-link -Payload @{tool=$tool;client=$hostAdapter.IPAddress}
        $url = $null
        if (-not [uri]::TryCreate([string]$link.url,[UriKind]::Absolute,[ref]$url) -or
            $url.Scheme -ne 'http' -or $url.Host -cne $guest.endpoint -or $url.Port -le 1024 -or
            $url.AbsolutePath -cnotmatch '^/_dst/open/[A-Za-z0-9_-]{43}$' -or $url.UserInfo -or $url.Query -or $url.Fragment) {
            throw 'The NextGen guest returned an invalid web link.'
        }
        Write-DuneJson -Response $res -Body @{url=$url.AbsoluteUri}
    } catch { Write-DuneError -Response $res -Status 503 -Message $_.Exception.Message }
}
