# Native server compatibility is generated locally from the owner's game files.
# A version label alone is not enough: grants require the accepted executable
# and all three generated compatibility files on the exact player's map.
function Get-DuneRegisTankSupport {
    param([string]$Ip, [long]$ActorId = 0, [string]$World)
    if ($World) {
        if ($ActorId -gt 0) {
            $lookup = Invoke-DuneWorldListQuery -World $World -MaxRows 1 -TimeoutSec 10 -Sql "
                SELECT a.partition_id::text AS partition_id FROM dune.player_state ps JOIN dune.actors a ON a.id=ps.player_pawn_id
                WHERE ps.player_pawn_id=${ActorId}::bigint AND ps.online_status::text='Online';"
            $rows = @(ConvertTo-DuneRowMaps -Result $lookup)
            if (-not $lookup.ok -or $rows.Count -ne 1 -or $rows[0]['partition_id'] -ne '1') {
                return @{enabled=$false;message='Log into Hagga before granting a Tank.'}
            }
        }
        return Invoke-DuneNextGenRequest -ExpectedWorld $World -Action regis-support
    }
    $target = Resolve-DuneRetailServerSettingsTarget -Ip $Ip
    if (-not $target.available) { return @{ enabled = $false; message = 'Server is unavailable.' } }
    $map = 'HaggaBasin'
    if ($ActorId -gt 0) {
        $lookup = Invoke-DuneSqlQuery -Ip $Ip -ReadOnly $true -MaxRows 1 -TimeoutSec 10 -Sql "SELECT a.map FROM dune.player_state ps JOIN dune.actors a ON a.id=ps.player_pawn_id WHERE ps.player_pawn_id=${ActorId}::bigint AND ps.online_status::text='Online';"
        if (-not $lookup.ok) { return @{ enabled = $false; message = 'Could not verify the online player.' } }
        $rows = ConvertTo-DuneRowMaps -Result $lookup
        if ($rows.Count -ne 1) { return @{ enabled = $false; message = 'Log into Hagga before granting a Tank.' } }
        $map = [string]$rows[0]['map']
    }
    if ($map -ne 'HaggaBasin') { return @{ enabled = $false; message = 'Regis Tanks are currently supported on Hagga.' } }
    if ($target.namespace -cnotmatch '^[a-z0-9-]+$') { throw 'Invalid battlegroup namespace.' }
    $raw = (Invoke-V6Ssh -Ip $Ip -Cmd "sudo kubectl -n '$($target.namespace)' get pods -o json" -TimeoutSec 15) -join "`n"
    $pods = $raw | ConvertFrom-Json
    $games = @($pods.items | Where-Object { $_.metadata.name -cmatch '-sg-survival-[0-9]+-pod-[0-9]+$' -and $_.status.phase -eq 'Running' })
    if ($games.Count -eq 0) { return @{ enabled = $false; message = 'Regis Tank grants require a ready Hagga server.' } }
    # Multiple sietches can host Hagga simultaneously. Validate every running
    # instance, so the existing player-owned spawn path never uses an unchecked
    # instance and a legitimate second sietch does not disable all grants.
    foreach ($pod in $games) {
        if (-not @($pod.status.conditions | Where-Object { $_.type -eq 'Ready' -and $_.status -eq 'True' }).Count) { return @{ enabled = $false; message = 'Hagga is not ready.' } }
        $binary = '/home/dune/server/DuneSandbox/Binaries/Linux/DuneSandboxServer-Linux-Shipping'
        $overlay = '/home/dune/server/DuneSandbox/Content/Paks/pakchunk999-DSTRegisTank-2147284-LinuxServer_P'
        $expected = @{
            $binary = '240b4bb378a93b70134fa685fc467bc2ae94fd40d81da2feea0f987758bc9126'
            "$overlay.pak" = '75e7144577253917f6da7312ef5e585b12fb728226a22b0938323751a6b555cd'
            "$overlay.ucas" = '13011a68170df5a9320782691768b0b0bd568610bc682ec1979e979de534c01e'
            "$overlay.utoc" = '12781c923dcace79204bfecaf0ff4ea49c41ec6a07e68fe81fd3feb96767ced5'
        }
        $quoted = @($expected.Keys | Sort-Object | ForEach-Object { "'$_'" }) -join ' '
        $hashes = Invoke-V6Ssh -Ip $Ip -Cmd "sudo kubectl -n '$($target.namespace)' exec '$($pod.metadata.name)' -- sha256sum $quoted" -TimeoutSec 30
        $matched = @{}
        $supportedBinaries = @{
            '240b4bb378a93b70134fa685fc467bc2ae94fd40d81da2feea0f987758bc9126' = '2147284'
            '3e8966850e911826f4e5339dea5b3830a71e037acc9b0ed400bc9f0e21e6e318' = '2156652'
            'e10c49bd69e3ae8e3eccce3049326d04c4c0e750f767587749429a95ae7f574b' = '2160922'
            'ec9da025ccb45ce4ec50b3f24efbbe4eeda320ffd028d364f4ebb6eaac54c444' = '2162777'
            '1f08ba91a33dbc05e78027e19b0bff48d01f86aa9252b891c4ec5bffca62b23f' = '2168446'
            '84d72e22418684530e7a57d8107224e7b7ee5510667957833d7484e2c0e3abaf' = '2173753'
            '67bc7bf984ad40b74ede13223ca582112c377ccbcbacd0fee9ca92db78127aa6' = '2177228'
            '6c2d241843333f075fec911bb37549c9adfacd439ea12aef63b5b5d1f466811f' = '2180427'
            'bda17be1121f79e97eeafcaad1b92f77ec25224c6457b18b187491554853d42a' = '2181988'
            'f36351b227662f0ecb2b74ae535d6e5ab23d445ec2c859882d2d86aba885495e' = '2194562'
            '6413ffdc595f16a64c7df620edef4f1ab8944fd7a9790341919dcacb7bc893a0' = '2196818'
            '96c2e495419441ba91e9a242f226d87cb56bbaf68720fa67580bfe381095f25c' = '2201293'
            '4954f3f9a9d98c940f03e2aa4a1e3b3825e8ab07554703fb9554c1f8e438dc4e' = '2205802'
            'fd36f7006d8e2452b739f79205eddc89cf94ea95bcbf8df680bbe4829969da56' = '2207598'
        }
        $build = ''
        foreach ($line in $hashes) {
            if ("$line" -notmatch '^([a-f0-9]{64})\s+(.+)$') { continue }
            $digest = $matches[1]; $path = $matches[2]
            if ($path -ceq $binary -and $supportedBinaries.ContainsKey($digest)) { $matched[$path] = $true; $build = $supportedBinaries[$digest] }
            elseif ($path -cne $binary -and $expected.ContainsKey($path) -and $expected[$path] -ceq $digest) { $matched[$path] = $true }
        }
        if ($matched.Count -ne $expected.Count) { return @{ enabled = $false; message = 'Regis Tank compatibility is not enabled for this server build.' } }
    }
    return @{ enabled = $true; build = $build; map = $map; message = 'Regis Tank compatibility is enabled.' }
}

function Invoke-DuneRegisTankGrant {
    param([string]$Ip, [long]$ActorId, [string]$TemplateName, [string]$World)
    if ($ActorId -le 0 -or $TemplateName -cnotin @('T6_CombatDart','T6_CombatFire')) { throw 'Select an online player and a Regis Tank variant.' }
    return Invoke-DuneVehicleSpawnLive -Ip $Ip -World $World -ActorId $ActorId -VehicleId 'Tank' -ActorClass '/Game/Dune/Systems/Vehicles/Blueprints/GroundVehicles/BP_Tank_CHOAM.BP_Tank_CHOAM_C' -TemplateName $TemplateName -Persistent $true
}
