BeforeAll {
    . "$PSScriptRoot/_TestHelpers.ps1"
    Import-DstLib 'NextGenProvision.ps1'

    function Invoke-WithDuneLock { param($Name, $TimeoutSec, $Script) & $Script }
    function Get-DuneNextGenProfilePath { Join-Path $TestDrive 'profile.json' }
    function Get-DuneNextGenPairingKey {
        param([switch]$Create)
        if (!$Create) { throw 'Setup did not request a managed key' }
        @{publicKey='fixture-public-key'}
    }
    function Get-VM { [CmdletBinding()] param([guid]$Id) }
    function Start-VM { [CmdletBinding()] param($VM) }
    function Get-VMNetworkAdapter { [CmdletBinding()] param($VM) }
    function Get-VMDvdDrive { [CmdletBinding()] param($VM) }
    function Get-DuneNextGenGuestAddresses { param($Adapters, [switch]$ForVerifiedProvision) }
}

Describe 'The background NextGen installer' {
    It 'accepts the original hexadecimal host ID regardless of its length (<Width>)' -ForEach @(
        @{ Width=1 }, @{ Width=15 }, @{ Width=16 }, @{ Width=120 }
    ) {
        $hostId = 'a' * $Width
        $worldId = "sh-$hostId-abcdef"
        $claims = @{HostId=$hostId;TokenIndex=3} | ConvertTo-Json -Compress
        $header = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($claims)).TrimEnd('=').Replace('+','-').Replace('/','_')
        $path = Join-Path $TestDrive 'world.dump'
        [IO.File]::WriteAllText($path, 'PGDMPfixture')
        $move = @{backupPath=$path;worldId=$worldId;tokenIndex=3;name='Test world';region='Europe';sourceOffline=$true}
        Mock Get-DuneNextGenProvisionState {
            @{phase='ready';local=$false;lanHost='hyperv.test';pairing=@{worldId=$worldId}}
        }
        $setup = @{HostName='hyperv.test';Token="fixture.$header.signature";AppRoot=$TestDrive;Move=$move}
        (Start-DuneNextGenProvision @setup).pairing.worldId | Should -BeExactly $worldId
        $move.worldId = "sh-b$hostId-abcdef"
        { Start-DuneNextGenProvision @setup } | Should -Throw '*original battlegroup and hosting slot*'
    }

    It 'receives the managed key and verifies files in a fresh runspace' {
        $appRoot = Join-Path $TestDrive 'app'
        $lib = New-Item -ItemType Directory -Path (Join-Path $appRoot 'server/lib') -Force
        Copy-Item -LiteralPath (Join-Path (Get-DstRepoRoot) 'app/server/lib/NextGenProvision.ps1') -Destination $lib.FullName
        $fixture = @'
function Get-DuneNextGenProfilePath { Join-Path (Split-Path -Parent $script:AppDir) 'profile.json' }
function Invoke-DuneNextGenProvision {
    param($State, $Token, $AppRoot, $Key)
    if ($Key.publicKey -cne 'fixture-public-key') { throw 'The worker did not receive the managed key' }
    $file = Join-Path $AppRoot 'input.txt'
    [IO.File]::WriteAllText($file, 'abc')
    if ((Get-DuneNextGenProvisionFileHash -Path $file) -cne 'BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD') {
        throw 'The worker did not verify SHA-256'
    }
    $State.phase = 'ready'
    Set-DuneNextGenProvisionState $State
}
'@
        Set-Content -LiteralPath (Join-Path $lib.FullName 'TestWorker.ps1') -Value $fixture -Encoding ASCII
        try {
            $start = Start-DuneNextGenProvision -HostName 'hyperv.test' -Token 'fixture.header.signature' -AppRoot $appRoot
            $start.phase | Should -Be 'starting'
            $worker = [AppDomain]::CurrentDomain.GetData('DuneNextGenProvisionWorker')
            $worker.handle.AsyncWaitHandle.WaitOne([TimeSpan]::FromSeconds(10)) | Should -BeTrue
            $null = $worker.ps.EndInvoke($worker.handle)
            $state = Get-DuneNextGenProvisionState
            if ($state.phase -eq 'error') { throw $state.error }
            $state.phase | Should -Be 'ready'
        } finally {
            if ($worker) { $worker.ps.Dispose() }
            [AppDomain]::CurrentDomain.SetData('DuneNextGenProvisionWorker', $null)
        }
    }

    It 'resumes the exact local VM and pairs it without remote credentials' {
        $id='00000000000000000000000000000001'
        $vmId=[guid]'3593d0a9-3814-443d-8169-c1c64245eace'
        $state=@{id=$id;local=$true;vmId=[string]$vmId;hostKey='fixture-key';phase='error'}
        Mock New-PSSession { throw 'Local installation must not open a remote session' }
        Mock Get-VM {
            [pscustomobject]@{Id='3593d0a9-3814-443d-8169-c1c64245eace'
                Notes='DST NextGen setup 00000000000000000000000000000001';State='Off'}
        }
        Mock Start-VM {}
        Mock Get-VMNetworkAdapter { [pscustomobject]@{SwitchName='Default Switch'} }
        Mock Get-VMDvdDrive {}
        Mock Get-DuneNextGenGuestAddresses { '172.27.188.26' }
        Mock Invoke-DuneNextGenBootstrapSsh {
            if ($Probe) { return $true }
            @{endpoint='172.27.188.26';worldId='sh-0123456789abcdef-abcdef'}
        }

        Invoke-DuneNextGenProvision -State $state -Token 'fixture.header.signature' -AppRoot $TestDrive -Key @{}

        Should -Invoke New-PSSession -Times 0 -Exactly
        Should -Invoke Start-VM -Times 1 -Exactly -ParameterFilter { $VM.Id -eq $vmId }
        Should -Invoke Get-DuneNextGenGuestAddresses -Times 1 -Exactly -ParameterFilter { $ForVerifiedProvision }
        $saved=Get-DuneNextGenProvisionState
        $saved.local | Should -BeTrue
        $saved.phase | Should -Be 'ready'
        $saved.pairing.endpoint | Should -Be '172.27.188.26'
    }
}
