# Executable offline core tests; all accounts are synthetic, no Codex is touched.
# On non-Windows only the OS encryption/ACL boundary is mocked. On Windows,
# real DPAPI and private-directory ACLs are exercised as well.
#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:OS -eq 'Windows_NT') { Add-Type -AssemblyName System.Security }
. (Join-Path $PSScriptRoot 'Core.ps1')
$script:Passed=0
function Assert-Test([bool]$Condition,[string]$Name) {
    if (-not $Condition) { throw ('FAILED: '+$Name) }
    $script:Passed++; Write-Host ('PASS  '+$Name) -ForegroundColor Green
}
function Assert-Throws([scriptblock]$Action,[string]$Code,[string]$Name) {
    $caught=$false
    try { & $Action } catch { $caught=($_.Exception.Message -like ('CAS|'+$Code+'|*')) }
    Assert-Test $caught $Name
}
function New-TestAuth([string]$Who,[string]$Refresh='refresh-1') {
    $claims=@{ sub=$Who; email=($Who+'@example.test') } | ConvertTo-Json -Compress
    $part=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($claims)).TrimEnd('=').Replace('+','-').Replace('/','_')
    $json=@{tokens=@{id_token=('header.'+$part+'.signature');access_token='synthetic-access';refresh_token=$Refresh;account_id=('workspace-'+$Who)}} | ConvertTo-Json -Depth 4 -Compress
    return ,([Text.Encoding]::UTF8.GetBytes($json))
}
if ($env:OS -ne 'Windows_NT') {
    Write-Host 'Linux: DPAPI/ACL boundary mocked. Files, account logic, transactions and process classification use the real core.'
    function Set-CasPrivateDirectory([string]$Path) { $null=[IO.Directory]::CreateDirectory($Path) }
    function Protect-CasData([byte[]]$Bytes) { return ,([Text.Encoding]::UTF8.GetBytes(('TEST:'+ [Convert]::ToBase64String($Bytes)))) }
    function Unprotect-CasData([byte[]]$Bytes) {
        $value=[Text.Encoding]::UTF8.GetString($Bytes)
        if (-not $value.StartsWith('TEST:')) { throw 'Not a test envelope' }
        return ,([Convert]::FromBase64String($value.Substring(5)))
    }
}
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('cas-tests-'+[Guid]::NewGuid().ToString('N'))
$testHome=Join-Path $testRoot 'home'
$vault=Join-Path $testRoot 'vault'
$null=[IO.Directory]::CreateDirectory($testHome)
try {
    Initialize-Cas $testHome $vault
    if ($env:OS -eq 'Windows_NT') {
        . (Join-Path $PSScriptRoot 'Backup.ps1')
        & {
            function Assert-CasOffline { }
            $oldLocal=$env:LOCALAPPDATA
            try {
                $env:LOCALAPPDATA=$testRoot
                $sourceHome=Join-Path $testRoot 'source'
                $script:OriginalHome=$script:CasHome
                $script:OriginalVault=$script:CasVault
                $script:CasHome=$sourceHome
                $script:CasVault=Join-Path $testRoot 'source-vault'
                $script:CasAuth=Join-Path $sourceHome 'auth.json'
                $script:CasConfig=Join-Path $sourceHome 'config.toml'
                $null=[IO.Directory]::CreateDirectory($script:CasVault)
                $null=[IO.Directory]::CreateDirectory((Join-Path $sourceHome 'sessions\year'))
                $null=Save-CasAccount 2 (New-TestAuth 'test' 'old')
                $null=Save-CasAccount 4 (New-TestAuth 'second')
                [IO.File]::WriteAllText($script:CasConfig,'cli_auth_credentials_store = "file"')
                [IO.File]::WriteAllBytes($script:CasAuth,(New-TestAuth 'test' 'latest'))
                [IO.File]::SetLastWriteTimeUtc((Get-CasSlotPath 2),[datetime]::UtcNow.AddMinutes(-2))
                $rel='sessions\year\sample.jsonl'
                $chat=Join-Path $sourceHome $rel
                [IO.File]::WriteAllText($chat,('sample transcript'*35000))
                $file=Join-Path $testRoot 'demo.casbackup'
                $pass='abc12'
                $rejected=$false
                try { $null=New-CasPortableBackup $file 'abcd' } catch { $rejected=$_.Exception.Message -eq 'CAS_PASSWORD' }
                Assert-Test ($rejected -and !(Test-Path $file)) 'Reject four characters before writing a backup'
                $target=Join-Path $testRoot 'new-home'
                $summary=New-CasPortableBackup $file $pass
                Assert-Test ($summary.Accounts -eq 2 -and $summary.Files -eq 1) 'Export only saved accounts and chat data'
                $rejected=$false
                try { Restore-CasPortableBackup $file 'wrong' $target } catch { $rejected=$true }
                Assert-Test ($rejected -and !(Test-Path $target)) 'Wrong password creates no destination'
                $originalVault=$script:CasVault
                $script:CasVault=Join-Path $testRoot 'fresh-user'
                Set-CasPrivateDirectory $script:CasVault
                $result=Restore-CasPortableBackup $file $pass $target
                $restored=Get-CasSlotPath 2
                Assert-Test (Test-Path (Join-Path $script:CasVault 'recovery.dpapi')) 'Full restore preserves automatic backup setup under the new Windows identity'
                Assert-Test ($result.Accounts -eq 2 -and [Text.Encoding]::UTF8.GetString((Read-CasSecret $restored)).Contains('latest')) 'Reprotect latest session for the new home'
                Assert-Test ((Get-FileHash $chat).Hash -eq (Get-FileHash (Join-Path $target $rel)).Hash -and !(Test-Path (Join-Path $target 'auth.json'))) 'Restore multi-block transcript without active credentials'
                $script:CasVault=$originalVault
                Assert-Test ([Text.Encoding]::UTF8.GetString((Read-CasSecret (Get-CasSlotPath 2))).Contains('old')) 'Backup leaves source vault intact'
                $custom=Get-CasChatDestination $testRoot
                $null=[IO.Directory]::CreateDirectory($custom)
                $existing=Join-Path $custom 'auth.json'
                [IO.File]::WriteAllText($existing,'do not replace')
                $savedHash=(Get-FileHash (Get-CasSlotPath 2)).Hash
                $chats=Restore-CasPortableBackup $file $pass $custom
                Assert-Test ($chats.Preserved -and !$chats.Accounts -and (Get-FileHash (Get-CasSlotPath 2)).Hash -eq $savedHash -and (Test-Path (Join-Path $custom $rel)) -and [IO.File]::ReadAllText($existing) -eq 'do not replace') 'Restore chats after accounts without replacing slots or active login'
                $profileBefore=$env:USERPROFILE
                try {
                    $env:USERPROFILE=$testRoot
                    $default=Get-CasChatDestination
                    $null=Restore-CasPortableBackup $file $pass $default -ChatsOnly
                    Assert-Test (Test-Path (Join-Path $testRoot ".codex\$rel")) 'Default restore uses the Windows profile'
                } finally { $env:USERPROFILE=$profileBefore }
                $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
                $legacy=Join-Path $script:CasDataRoot ('Vaults\'+$sid+'-'+(Get-CasHash $sourceHome.ToLowerInvariant()).Substring(0,16))
                Copy-CasLegacyVault $originalVault $legacy
                $firstVault=Get-CasDataVault
                $script:CasHome=$custom
                Assert-Test ($firstVault -eq $legacy -and (Get-CasDataVault) -eq $legacy) 'Account vault stays pinned when chat location changes'
                $script:CasHome=$sourceHome
                $migrated=Join-Path $testRoot 'migrated'
                Copy-CasLegacyVault $script:CasVault $migrated
                $oldSlot=Get-CasSlotPath 2
                $copied=Join-Path $migrated 'account-2.dpapi'
                Assert-Test ((Get-FileHash $oldSlot).Hash -eq (Get-FileHash $copied).Hash) 'Copy legacy encrypted files without changing bytes'
                Save-CasSecret $copied (New-TestAuth 'test' 'changed')
                Copy-CasLegacyVault $script:CasVault $migrated
                Assert-Test ([Text.Encoding]::UTF8.GetString((Read-CasSecret $copied)).Contains('changed')) 'Never reimport stale legacy slots'
                $auto=Update-CasAccountBackup -NewPassword $pass
                Assert-Test ((Get-CasRecovery).Password -ceq $pass) 'Recover protected backup setting without a prompt'
                $blocked=$false
                try { Restore-CasAccountBackup $auto $pass } catch { $blocked=$_.Exception.Message -eq 'CAS_OCCUPIED' }
                Assert-Test $blocked 'Account-only recovery refuses occupied slots'
                $sourceVault=$script:CasVault
                $script:CasVault=Join-Path $testRoot 'clean-vault'
                Set-CasPrivateDirectory $script:CasVault
                $liveHash=(Get-FileHash $script:CasAuth).Hash
                Assert-Test ((Restore-CasAccountBackup $auto $pass) -eq 2 -and ((Get-CasSlotNumbers) -join ',') -eq '2,4') 'Restore account-only backup into empty vault with original slots'
                Assert-Test ((Get-FileHash $script:CasAuth).Hash -eq $liveHash -and (Get-CasRecovery).Password -ceq $pass) 'Restore remembers password and leaves active login intact'
                $script:CasVault=$sourceVault
                $rejected=$false
                try { Restore-CasPortableBackup $file $pass $target } catch { $rejected=$_.Exception.Message -eq 'CAS_HISTORY' }
                Assert-Test ($rejected -and (Test-Path $restored) -and (Get-FileHash $chat).Hash -eq (Get-FileHash (Join-Path $target $rel)).Hash) 'Never replace an existing chat history'
                $copy=Restore-CasPortableBackup $file $pass ($target+'-chats') -ChatsOnly
                Assert-Test ($copy.Accounts -eq 0 -and $copy.Files -eq 1) 'Chats-only restore skips account material'
                $bad=[IO.File]::ReadAllBytes($file)
                $bad[70]=$bad[70] -bxor 1
                [IO.File]::WriteAllBytes($file+'.bad',$bad)
                $rejected=$false
                try { Restore-CasPortableBackup ($file+'.bad') $pass ($target+'-bad') } catch { $rejected=$true }
                Assert-Test ($rejected -and !(Test-Path ($target+'-bad'))) 'Reject modified ciphertext'
                Assert-Test (!(Test-CasChatFile 'sessions\..\auth.json') -and !(Test-CasChatFile 'sessions\a:stream')) 'Reject traversal and alternate streams'
            } finally {
                $env:LOCALAPPDATA=$oldLocal
                $script:CasHome=$script:OriginalHome
                $script:CasVault=$script:OriginalVault
                $script:CasAuth=Join-Path $script:CasHome 'auth.json'
                $script:CasConfig=Join-Path $script:CasHome 'config.toml'
            }
        }
    }
    Assert-Test ((Get-CasCloseDelay) -eq 6) 'Delay defaults to six seconds'
    foreach ($seconds in @(1,3,60)) {
        Set-CasCloseDelay $seconds
        Assert-Test ((Get-CasCloseDelay) -eq $seconds) 'Persist selected delay'
    }
    [IO.File]::WriteAllText((Join-Path $script:CasVault 'close-delay.txt'),'61')
    Assert-Test ((Get-CasCloseDelay) -eq 6) 'Invalid delay falls back to default'
    Assert-Test (-not (Get-CasAutoClose)) 'Auto close defaults off'
    Set-CasAutoClose $true
    Assert-Test (Get-CasAutoClose) 'Persist auto close'
    Set-CasAutoClose $false
    Assert-Test (-not (Get-CasAutoClose)) 'Disable auto close'
    $inside=[pscustomobject]@{Path='C:\Apps\Codex\app\ChatGPT.exe'}
    $outside=[pscustomobject]@{Path='C:\Apps\CodexOther\codex.exe'}
    Assert-Test (Test-CasAutoCloseScope @($inside) 'C:\Apps\Codex') 'Allow same package'
    Assert-Test (-not (Test-CasAutoCloseScope @($inside,$outside) 'C:\Apps\Codex')) 'Mixed paths still require confirmation'
    $a=New-TestAuth 'alice'
    $b=New-TestAuth 'bob'
    $freshA=New-TestAuth 'alice' 'refresh-NEW'
    Assert-Test ((Get-CasAccount $a).Email -eq 'alice@example.test') 'Decode identity without exposing credentials'
    Assert-Test ((Get-CasAccount $a).Id -eq (Get-CasAccount $freshA).Id) 'Identity survives token refresh'
    Assert-Throws { Get-CasAccount ([Text.Encoding]::UTF8.GetBytes('{broken')) } 'FORMAT' 'Malformed auth is rejected'
    Assert-Test (@((Get-CasStatus).Slots).Count -eq 0 -and (Get-CasNextSlot) -eq 1) 'Empty account list starts at first slot'
    $null=Save-CasAccount 1 $a
    $stored=[IO.File]::ReadAllBytes((Get-CasSlotPath 1))
    Assert-Test ([Text.Encoding]::UTF8.GetString($stored) -notlike '*alice@example.test*') 'Saved envelope has no plaintext email'
    Assert-Test ((Get-CasAccount (Read-CasSecret (Get-CasSlotPath 1))).Email -eq 'alice@example.test') 'Saved account round trip'
    Assert-Throws { Save-CasAccount 2 $a } 'DUPLICATE' 'Duplicate account blocked'
    Assert-Throws { Save-CasAccount 1 $b } 'DIFFERENT' 'Different identity cannot replace a filled slot'
    $null=Save-CasAccount 2 $b
    Assert-Test ((Get-CasStatus).Slots[1].Email -eq 'bob@example.test') 'Second account displayed'
    $legacyOne=[IO.File]::ReadAllBytes((Get-CasSlotPath 1))
    $legacyTwo=[IO.File]::ReadAllBytes((Get-CasSlotPath 2))
    Assert-Test ((Get-CasNextSlot) -eq 3) 'Next account number follows the two existing profiles'
    $null=Save-CasAccount (Get-CasNextSlot) (New-TestAuth 'carol')
    $null=Save-CasAccount (Get-CasNextSlot) (New-TestAuth 'dana')
    Assert-Test (@((Get-CasStatus).Slots).Count -eq 4 -and (Get-CasStatus).Slots[3].Email -eq 'dana@example.test') 'Four accounts enumerate without a fixed limit'
    Assert-Test ([Convert]::ToBase64String([IO.File]::ReadAllBytes((Get-CasSlotPath 1))) -eq [Convert]::ToBase64String($legacyOne) -and [Convert]::ToBase64String([IO.File]::ReadAllBytes((Get-CasSlotPath 2))) -eq [Convert]::ToBase64String($legacyTwo)) 'Adding accounts leaves both legacy profile files byte-for-byte intact'
    Assert-Throws { Save-CasAccount 5 (New-TestAuth 'carol') } 'DUPLICATE' 'Duplicate account blocked across all saved profiles'
    foreach ($source in @('', "model = 'x'`n", "# comment`n[profiles.dev]`nmodel = 'x'`n")) {
        $result=ConvertTo-CasFileConfig $source
        Assert-Test ($result.EndsWith($source) -and $result.StartsWith('cli_auth_credentials_store = "file"')) 'Root file setting inserted without changing other text'
    }
    $source="cli_auth_credentials_store = 'keyring' # comment`nmodel = 'x'`n[foo]`na=1`n"
    Assert-Test ((ConvertTo-CasFileConfig $source) -eq "cli_auth_credentials_store = `"file`"`nmodel = 'x'`n[foo]`na=1`n") 'Replace only root credential-store entry'
    Assert-Throws { ConvertTo-CasFileConfig "cli_auth_credentials_store='file'`ncli_auth_credentials_store='auto'" } 'CONFIG' 'Duplicate config keys fail before mutation'
    Assert-Throws { ConvertTo-CasFileConfig 'description = """hello"""' } 'CONFIG' 'Complex multiline root config left intact'
    Assert-Throws { ConvertTo-CasFileConfig '"cli_auth_credentials_store" = "auto"' } 'CONFIG' 'Quoted config key left intact'
    Set-CasFileMode
    Assert-Test (Test-CasFileMode) 'Generated config recognized as file mode'
    Write-CasAtomic $script:CasAuth $a
    Assert-Test ((Get-CasStatus).Slots[0].IsCurrent) 'Current local account matched to card'
    $null=Save-CasAccount 1 $freshA
    [IO.File]::SetLastWriteTimeUtc($script:CasAuth,[DateTime]::UtcNow.AddMinutes(-2))
    Sync-CasLive
    Assert-Test ([Text.Encoding]::UTF8.GetString((Read-CasSecret (Get-CasSlotPath 1))) -like '*refresh-NEW*') 'Old live cache cannot overwrite a newer sign-in'
    Write-CasAtomic $script:CasAuth (New-TestAuth 'alice' 'refresh-LATEST')
    [IO.File]::SetLastWriteTimeUtc($script:CasAuth,[DateTime]::UtcNow.AddMinutes(1))
    Sync-CasLive
    Assert-Test ([Text.Encoding]::UTF8.GetString((Read-CasSecret (Get-CasSlotPath 1))) -like '*refresh-LATEST*') 'New live refresh token saved before switching'
    Write-CasAtomic $script:CasAuth (New-TestAuth 'eve')
    Sync-CasLive
    Assert-Test ((Get-CasNextSlot) -eq 6 -and (Get-CasStatus).Slots[4].Email -eq 'eve@example.test') 'Unknown live login is preserved as a new account'
    Write-CasAtomic $script:CasAuth (New-TestAuth 'alice' 'refresh-LATEST')
    $pkg='C:\Program Files\WindowsApps\OpenAI.Codex_1'
    Assert-Test (Test-CasProcess 'ChatGPT' ($pkg+'\app\ChatGPT.exe') $pkg '') 'Packaged integrated desktop detected by path'
    Assert-Test (-not (Test-CasProcess 'ChatGPT' 'C:\Other\ChatGPT.exe' $pkg '')) 'Unrelated ChatGPT app excluded'
    Assert-Test (-not (Test-CasProcess 'codex-windows-sandbox-service' ($pkg+'\app\resources\codex-windows-sandbox-service.exe') $pkg '')) 'Persistent sandbox service excluded'
    Assert-Test (-not (Test-CasProcess 'ChatGPT' '' $pkg '')) 'Unreadable path is never authorized for termination'
    Assert-Test (Test-CasProcess 'codex' 'C:\Users\A\.vscode\extensions\openai.chatgpt-1\bin\codex.exe' $pkg '') 'VS Code Codex child detected without blocking all VS Code'
    $hostPath=$pkg+'\app\resources\plugins\openai-bundled\plugins\chrome\extension-host\windows\x64\extension-host.exe'
    Assert-Test (Test-CasChromeHost 'extension-host' $hostPath $pkg) 'Identify registered Chrome host'
    Assert-Test (-not (Test-CasProcess 'extension-host' $hostPath $pkg '')) 'Chrome bridge does not block switching or receive kill requests'
    Assert-Test (Test-CasProcess 'extension-host' ($pkg+'\other\extension-host.exe') $pkg '') 'No name-only exemption'
    Assert-Test (-not (Test-CasChromeHost 'extension-host' $hostPath ($pkg+'2'))) 'Check exact package root'
    Assert-Test (Test-CasProcess 'codex' ($pkg+'\app\resources\codex.exe') $pkg '') 'Bundled CLI remains monitored'
    $configBefore=[Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasConfig))
    $authBefore=[Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasAuth))
    Backup-CasTransaction
    Write-CasAtomic $script:CasAuth $b
    Write-CasAtomic $script:CasConfig ([Text.Encoding]::UTF8.GetBytes('different config'))
    Restore-CasTransaction
    Assert-Test ([Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasAuth)) -eq $authBefore) 'Recovery restores exact previous auth bytes'
    Assert-Test ([Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasConfig)) -eq $configBefore) 'Recovery restores exact previous config bytes'
    Assert-Test (-not (Get-CasStatus).Pending) 'Recovery clears interrupted-transaction marker'
    Assert-Throws { Restore-CasTransaction } 'RECOVERY' 'A completed switch cannot be restored accidentally'
    Assert-Throws { Complete-CasPendingWithCurrent } 'RECOVERY' 'Current account cannot be confirmed without an interrupted switch'
    $firstSaved=[Convert]::ToBase64String([IO.File]::ReadAllBytes((Get-CasSlotPath 1)))
    $secondSaved=[Convert]::ToBase64String([IO.File]::ReadAllBytes((Get-CasSlotPath 2)))
    Backup-CasTransaction
    Write-CasAtomic $script:CasAuth $b
    $currentBefore=[Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasAuth))
    $kept=Complete-CasPendingWithCurrent
    Assert-Test ($kept.Email -eq 'bob@example.test' -and -not (Get-CasStatus).Pending) 'Confirmed current account clears interrupted marker'
    Assert-Test ([Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasAuth)) -eq $currentBefore -and [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasConfig)) -eq $configBefore) 'Keeping current account never rewrites live auth or config'
    Assert-Test ([Convert]::ToBase64String([IO.File]::ReadAllBytes((Get-CasSlotPath 1))) -eq $firstSaved -and [Convert]::ToBase64String([IO.File]::ReadAllBytes((Get-CasSlotPath 2))) -eq $secondSaved) 'Keeping current account leaves both saved profiles untouched'
    Assert-Test (-not [IO.File]::Exists((Join-Path $script:CasVault 'transaction.dpapi'))) 'Confirmed current account discards obsolete rollback snapshot'
    Backup-CasTransaction
    Write-CasAtomic $script:CasAuth (New-TestAuth 'mallory')
    Assert-Throws { Complete-CasPendingWithCurrent } 'UNSAVED' 'Unknown current account cannot dismiss recovery'
    Assert-Test ((Get-CasStatus).Pending) 'Unsafe confirmation preserves recovery marker'
    Write-CasAtomic $script:CasAuth $b
    Restore-CasTransaction
    Backup-CasTransaction
    Write-CasAtomic $script:CasConfig ([Text.Encoding]::UTF8.GetBytes('cli_auth_credentials_store = "keyring"'))
    Assert-Throws { Complete-CasPendingWithCurrent } 'FILEMODE' 'Keyring mode cannot confirm local auth file'
    Restore-CasTransaction
    Assert-Test (Test-CasFileMode) 'Recovery restores file mode after unsafe confirmation'
    & {
        function Wait-Cas($Milliseconds) {}
        $sample=[pscustomobject]@{Name='OpenAI.Codex';PackageFamilyName='OpenAI.Codex_test';PackageFullName='sample';InstallLocation=$testHome;Status='Ok'}
        $script:queries=0
        function Get-AppxPackage($Name,$PackageTypeFilter,$ErrorAction) {
            $script:queries++
            if ($script:queries -gt 2) { $sample }
        }
        function Get-StartApps($ErrorAction) {
            1..2 | ForEach-Object { [pscustomobject]@{AppID='OpenAI.Codex_test!Desktop'} }
        }
        $result=Find-CasInstallation
        Assert-Test ($result.Aumid -eq 'OpenAI.Codex_test!Desktop' -and $script:queries -eq 3) 'Retry empty results and deduplicate Start entries'
        & {
            function Get-StartApps($ErrorAction) {
                [pscustomobject]@{AppID='OpenAI.Codex_test!A';Name='ChatGPT'}
                [pscustomobject]@{AppID='OpenAI.Codex_test!B';Name='Codex'}
            }
            function Get-AppxPackageManifest($Package,$ErrorAction) {
                return [xml]'<Package><Applications><Application Id="A" Executable="app\ChatGPT.exe"/><Application Id="B" Executable="app\Codex.exe"/></Applications></Package>'
            }
            Assert-Test ((Resolve-CasInstallation).Aumid -eq 'OpenAI.Codex_test!B') 'Prefer exact Codex label among two valid apps'
            function Get-StartApps($ErrorAction) {
                [pscustomobject]@{AppID='OpenAI.Codex_test!A';Name='Codex'}
                [pscustomobject]@{AppID='OpenAI.Codex_test!B';Name='Codex'}
            }
            Assert-Throws { Resolve-CasInstallation } 'INSTALL_ENTRY' 'Do not guess between identical names'
            Assert-Test ((Find-CasInstallation -ChooseEntry { param($choices) $choices[1].Aumid }).Aumid -eq 'OpenAI.Codex_test!B') 'Accept explicit selection'
            Assert-Throws { Resolve-CasInstallation -ChooseEntry { 'Other!App' } } 'CANCELLED' 'Reject unlisted choice'
            Assert-Throws { Resolve-CasInstallation -ChooseEntry { } } 'CANCELLED' 'Cancel safely'
        }
        & {
            $fixture=$sample.PSObject.Copy()
            $fixture.PackageFamilyName='OpenAI.Codex_2p2nqsd0c76g0'
            function Get-AppxPackage($Name,$PackageTypeFilter,$ErrorAction) { $fixture }
            function Get-StartApps($ErrorAction) {
                [pscustomobject]@{AppID='OpenAI.Codex_2p2nqsd0c76g0!Skydive';Name='Skydive'}
                [pscustomobject]@{AppID='OpenAI.Codex_2p2nqsd0c76g0!App';Name='ChatGPT'}
            }
            function Get-AppxPackageManifest($Package,$ErrorAction) {
                return [xml]'<Package><Applications><Application Id="Skydive" Executable="app/ChatGPT.exe"/><Application Id="App" Executable="app/ChatGPT.exe"/><Application Id="CodexChromeNativeHost" Executable="app\resources\plugins\extension-host.exe"/><Application Id="CodexCoreCommandRunner" Executable="app/resources/codex-command-runner.exe"/></Applications></Package>'
            }
            Assert-Test ((Find-CasInstallation).Aumid -eq 'OpenAI.Codex_2p2nqsd0c76g0!App') 'Shared ChatGPT binary selects App even when Skydive appears first'
            Assert-Test ((Find-CasInstallation -PromptForEntry -ChooseEntry { param($choices) ($choices | Where-Object { $_.Id -eq 'Skydive' }).Aumid }).Aumid -eq 'OpenAI.Codex_2p2nqsd0c76g0!Skydive') 'Manual choice overrides shared binary default'
            function Get-StartApps($ErrorAction) {
                [pscustomobject]@{AppID='OpenAI.Codex_2p2nqsd0c76g0!App';Name='ChatGPT'}
                [pscustomobject]@{AppID='OpenAI.Codex_2p2nqsd0c76g0!Skydive';Name='Unknown'}
            }
            Assert-Throws { Resolve-CasInstallation } 'INSTALL_ENTRY' 'Changed labels require review'
        }
        function Get-StartApps($ErrorAction) { throw 'Unavailable' }
        function Get-AppxPackageManifest($Package,$ErrorAction) {
            return [xml]'<Package><Applications><Application Id="Other"/><Application Id="Main" Executable="app\Codex.exe"/></Applications></Package>'
        }
        Assert-Test ((Resolve-CasInstallation).Aumid -eq 'OpenAI.Codex_test!Main') 'Use manifest when Start fails'
        function Get-AppxPackage($Name,$PackageTypeFilter,$ErrorAction) { $sample; $second }
        $second=$sample.PSObject.Copy()
        $second.PackageFullName='second'
        Assert-Throws { Resolve-CasInstallation } 'INSTALL_MULTI' 'Reject multiple healthy packages'
        $second.Status='Disabled'
        Assert-Test ((Resolve-CasInstallation).Root -eq $testHome) 'Ignore unhealthy duplicate'
        function Get-AppxPackage($Name,$PackageTypeFilter,$ErrorAction) { }
        Assert-Throws { Resolve-CasInstallation } 'INSTALL_NONE' 'Report absent registration'
        function Get-AppxPackage($Name,$PackageTypeFilter,$ErrorAction) { throw 'Unavailable' }
        Assert-Throws { Resolve-CasInstallation } 'INSTALL_QUERY' 'Distinguish query failure'
        $script:pollCount=0
        $fake=[pscustomobject]@{Id=77;MainWindowHandle=[IntPtr]::new(1);Closed=$false}
        $fake | Add-Member -MemberType ScriptMethod -Name CloseMainWindow -Value { $this.Closed=$true; return $true }
        function Get-CasProcesses($Installation) {
            $script:pollCount++
            if ($script:pollCount -eq 2) { $fake }
        }
        Stop-CasDesktop $result
        Assert-Test ($fake.Closed -and $script:pollCount -eq 5) 'Recheck after an empty process scan'
    }
    # Exercise the real shutdown loop against synthetic process objects only.
    & {
        $install=[pscustomobject]@{Root='C:\Apps\Codex'}
        $target=[pscustomobject]@{
            Id=77; StartTime=[datetime]'2025-01-01'; ProcessName='ChatGPT'
            Path='C:\Apps\Codex\app\ChatGPT.exe'; MainWindowHandle=[IntPtr]::new(1)
            Kills=0; Requests=0
        }
        $target | Add-Member ScriptMethod CloseMainWindow { $this.Requests++; return $true }
        $target | Add-Member ScriptMethod Kill { $this.Kills++ }
        function Get-CasProcesses($Installation) { $target }
        Assert-Throws { Stop-CasDesktop $install -CloseDelay 1 } 'RUNNING' 'Normal timeout requires a force decision'
        Assert-Test ($target.Requests -eq 1 -and $target.Kills -eq 0 -and $script:CasPackageOnly) 'Normal close never kills a stuck process'
        $replacement=$target.PSObject.Copy()
        $replacement.StartTime=$target.StartTime.AddSeconds(1)
        $newProcess=$target.PSObject.Copy()
        $newProcess.Id=78
        $script:pollCount=0
        function Get-CasProcesses($Installation) {
            $script:pollCount++
            if ($script:pollCount -eq 1) { $target }
            if ($script:pollCount -eq 2) { $replacement; $newProcess }
        }
        Stop-CasDesktop $install -Force
        Assert-Test ($target.Kills -eq 1) 'Force stops the previously approved instance'
        Assert-Test ($replacement.Kills -eq 0 -and $newProcess.Kills -eq 0) 'Force skips reused PIDs and newly started processes'
        Assert-Test ($script:pollCount -eq 5) 'Force waits for stable exit after replacement processes leave'
        function Get-CasProcesses($Installation) { $replacement }
        Assert-Throws { Stop-CasDesktop $install -Force } 'STILL_OPEN' 'An unapproved survivor blocks switching'
        Assert-Test ($replacement.Kills -eq 0) 'Timeout does not extend approval to a replacement'
        $script:CasApproved=@()
        $script:CasPackageOnly=$false
    }
    # Mock only OS app lifecycle. Switching uses real files and transactions.
    $script:FakeRunning=$false
    $script:FakeLaunch='success'
    $script:FakePolls=0
    $script:FakeStopCalls=0
    function Stop-CasDesktop($Installation,[switch]$Force,[int]$CloseDelay=6) { $script:FakeStopCalls++; $script:FakeRunning=$false }
    function Start-CasDesktop($Installation) {
        if ($script:FakeLaunch -eq 'fail') { throw 'CAS|LAUNCH|Synthetic launch failure' }
        $script:FakeRunning=$true
        $script:FakePolls=0
        if ($script:FakeLaunch -eq 'wrong-account') { Write-CasAtomic $script:CasAuth (New-TestAuth 'eve') }
    }
    function Get-CasProcesses($Installation) {
        if ($script:FakeRunning) {
            $script:FakePolls++
            if ($script:FakeLaunch -eq 'cli-only') {
                [pscustomobject]@{Id=124;ProcessName='codex';Path=$Installation.Cli;MainWindowHandle=[IntPtr]::Zero}
                return
            }
            if ($script:FakeLaunch -eq 'delayed-process' -and $script:FakePolls -le 3) { return }
            if ($script:FakeLaunch -eq 'delayed-path' -and $script:FakePolls -le 3) { throw 'CAS|UNKNOWNPROCESS|Synthetic startup path delay' }
            $handle=if ($script:FakeLaunch -in @('delayed-process','delayed-window','delayed-path')) { [IntPtr]::Zero } else { [IntPtr]::new(1) }
            [pscustomobject]@{Id=123;ProcessName='ChatGPT';Path=($Installation.Root+'\app\ChatGPT.exe');MainWindowHandle=$handle}
        }
    }
    function Wait-Cas([int]$Milliseconds) { }
    $fakeInstall=[pscustomobject]@{Root='fake';Aumid='fake!App';Cli=(Join-Path $testRoot 'fake.exe')}
    [IO.File]::WriteAllBytes($fakeInstall.Cli,[byte[]]@(1))
    $script:FakeLaunch='cli-only'; $script:FakeRunning=$true
    Assert-Test (@(Get-CasDesktopProcesses $fakeInstall).Count -eq 0) 'CLI process cannot satisfy desktop readiness'
    $script:FakeLaunch='success'; $script:FakeRunning=$false
    if ($env:OS -eq 'Windows_NT') {
        $latest=Update-CasAccountBackup -NewPassword 'switch-test-synthetic'
        Save-CasSecret (Get-CasSlotPath 2) (New-TestAuth 'bob' 'changed-session')
    }
    $selected=Invoke-CasSwitch 2 $fakeInstall
    if ($env:OS -eq 'Windows_NT') {
        $previous=Join-Path (Split-Path $latest) 'previous.casbackup'
        Assert-Test (!$script:CasAutoWarning -and (Test-Path $previous)) 'Switch automatically rotates the verified account backup'
        [CasArchive]::Read($latest,'switch-test-synthetic',$null,{})
        [CasArchive]::Read($previous,'switch-test-synthetic',$null,{})
        $lastHash=(Get-FileHash $latest).Hash
        $previousHash=(Get-FileHash $previous).Hash
        $null=Invoke-CasSwitch 4 $fakeInstall
        Assert-Test (!$script:CasAutoWarning -and (Get-FileHash $latest).Hash -eq $lastHash -and (Get-FileHash $previous).Hash -eq $previousHash) 'Switch without session changes preserves both archive versions'
        & {
            function Update-CasAccountBackup { throw 'Simulated disk failure' }
            $done=Invoke-CasSwitch 2 $fakeInstall
            Assert-Test ($script:CasAutoWarning -and $done.Id -eq $selected.Id -and !(Get-CasStatus).Pending -and (Get-FileHash $latest).Hash -eq $lastHash) 'Backup failure preserves committed switch and previous backup'
        }
    }
    Assert-Test ($selected.Email -eq 'bob@example.test' -and (Get-CasAccount (Read-CasLive)).Id -eq (Get-CasAccount $b).Id) 'Full switch commits selected local identity'
    Assert-Test (-not (Get-CasStatus).Pending) 'Successful switch clears pending marker'
    Assert-Test (-not [IO.File]::Exists((Join-Path $script:CasVault 'transaction.dpapi'))) 'Successful switch discards stale recovery snapshot'
    $selected=Invoke-CasSwitch 4 $fakeInstall
    Assert-Test ($selected.Email -eq 'dana@example.test' -and (Get-CasStatus).Slots[3].IsCurrent) 'A fourth account can be selected and activated'
    $null=Invoke-CasSwitch 2 $fakeInstall
    Assert-Test ((Get-CasAccount (Read-CasLive)).Email -eq 'bob@example.test') 'Switching back from fourth account keeps second profile usable'
    foreach ($slowLaunch in @('delayed-window','delayed-process','delayed-path')) {
        $script:FakeLaunch=$slowLaunch
        $script:FakeStopCalls=0
        $selected=Invoke-CasSwitch 2 $fakeInstall
        Assert-Test ($selected.Email -eq 'bob@example.test' -and -not (Get-CasStatus).Pending -and $script:FakePolls -ge 5 -and $script:FakeStopCalls -eq 1) ('Late desktop startup succeeds without rollback: '+$slowLaunch)
    }
    $script:FakeLaunch='fail'
    Assert-Throws { Invoke-CasSwitch 1 $fakeInstall } 'LAUNCH' 'Launch failure reported'
    Assert-Test ((Get-CasAccount (Read-CasLive)).Email -eq 'bob@example.test') 'Launch failure automatically rolls back auth'
    $script:FakeLaunch='wrong-account'
    Assert-Throws { Invoke-CasSwitch 1 $fakeInstall } 'VERIFY' 'Unexpected post-launch identity rejected'
    Assert-Test ((Get-CasAccount (Read-CasLive)).Email -eq 'bob@example.test') 'Identity verification failure rolls back'
    Backup-CasTransaction
    Assert-Throws { Invoke-CasSwitch 1 $fakeInstall } 'PENDING' 'Interrupted transaction must recover before a new switch'
    Restore-CasTransaction
    # Isolated login should never rewrite the active home.
    $beforeLogin=[Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasAuth))
    $script:FakeLoginResult='success'
    $script:FakeLoginCalls=0
    function Start-CasLoginProcess([string]$Cli,[string]$LoginHome,[string]$ErrorPath,[switch]$DeviceCode) {
        Assert-Test ($LoginHome -ne $script:CasHome -and $LoginHome.StartsWith($script:CasVault)) 'Sign-in uses isolated private home'
        $script:FakeLoginCalls++
        if ($script:FakeLoginResult -eq 'callback' -and -not $DeviceCode) { [IO.File]::WriteAllText($ErrorPath,'Error logging in: socket access forbidden (os error 10013)') }
        if ($script:FakeLoginResult -eq 'success' -or ($script:FakeLoginResult -eq 'callback' -and $DeviceCode)) { Write-CasAtomic (Join-Path $LoginHome 'auth.json') (New-TestAuth 'alice' 'fresh-isolated') }
        if ($script:FakeLoginResult -eq 'new') { Write-CasAtomic (Join-Path $LoginHome 'auth.json') (New-TestAuth 'frank' 'new-sign-in') }
        $exitCode=if ($script:FakeLoginResult -eq 'exit' -or ($script:FakeLoginResult -eq 'callback' -and -not $DeviceCode)) { 2 } else { 0 }
        $p=[pscustomobject]@{HasExited=$true;ExitCode=$exitCode}
        $p | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { }
        $p | Add-Member -MemberType ScriptMethod -Name Dispose -Value { }
        return $p
    }
    if ($env:OS -eq 'Windows_NT') {
        $script:FakeLoginResult='new'
        $beforeAdd=(Get-FileHash $latest).Hash
        $newSlot=Get-CasNextSlot
        $null=Add-CasLogin $newSlot $fakeInstall
        $afterAdd=(Get-FileHash $latest).Hash
        Assert-Test (!$script:CasAutoWarning -and $afterAdd -ne $beforeAdd -and (Get-FileHash $previous).Hash -eq $beforeAdd) 'New sign-in rotates account backup before any switch'
        $script:FakeLoginResult='success'
    }
    $signedIn=Add-CasLogin 1 $fakeInstall
    if ($env:OS -eq 'Windows_NT') {
        $afterLogin=(Get-FileHash $latest).Hash
        Assert-Test (!$script:CasAutoWarning -and $afterLogin -ne $afterAdd -and (Get-FileHash $previous).Hash -eq $afterAdd) 'Reauthentication refreshes backup and preserves last version'
        $expected=@{}
        foreach ($slot in @(Get-CasSlotNumbers)) { $expected[$slot]=Read-CasSecret (Get-CasSlotPath $slot) }
        Assert-Test (Test-CasAccountSnapshot $latest 'switch-test-synthetic' $expected {}) 'Archive contains every saved session including new and renewed logins'
    }
    Assert-Test ($signedIn.Email -eq 'alice@example.test') 'Isolated official-login result saved into correct slot'
    Assert-Test ([Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasAuth)) -eq $beforeLogin) 'Adding account leaves active auth unchanged'
    Assert-Test (@(Get-ChildItem -LiteralPath $script:CasVault -Directory -Filter 'login-*').Count -eq 0) 'Temporary sign-in credentials cleaned up'
    $script:FakeLoginResult='callback'; $script:FakeLoginCalls=0
    Assert-Throws { Add-CasLogin (Get-CasNextSlot) $fakeInstall } 'LOGIN_CALLBACK' 'Blocked browser callback is explained without changing login method'
    Assert-Test ($script:FakeLoginCalls -eq 1) 'Browser failure never starts device-code sign-in without user selection'
    $script:FakeLoginCalls=0
    $null=Add-CasLogin 1 $fakeInstall -DeviceCode
    Assert-Test ($script:FakeLoginCalls -eq 1) 'Explicit device-code sign-in uses the selected method'
    $savedBefore=[Convert]::ToBase64String([IO.File]::ReadAllBytes((Get-CasSlotPath 2)))
    $script:FakeLoginResult='exit'
    Assert-Throws { Add-CasLogin (Get-CasNextSlot) $fakeInstall } 'LOGIN_EXIT' 'Failed official sign-in reports its exit code'
    $script:FakeLoginResult='missing'
    Assert-Throws { Add-CasLogin (Get-CasNextSlot) $fakeInstall } 'LOGIN_NOAUTH' 'Successful CLI exit without auth is reported separately'
    Assert-Test ([Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasAuth)) -eq $beforeLogin -and [Convert]::ToBase64String([IO.File]::ReadAllBytes((Get-CasSlotPath 2))) -eq $savedBefore) 'Failed sign-in leaves live and saved accounts unchanged'
    Assert-Test (@(Get-ChildItem -LiteralPath $script:CasVault -Directory -Filter 'login-*').Count -eq 0) 'Failed sign-in cleans up isolated temporary homes'
    if ($env:OS -eq 'Windows_NT') {
        Assert-Test ((Get-FileHash $latest).Hash -eq $afterLogin -and (Get-FileHash $previous).Hash -eq $afterAdd) 'Failed and identical logins leave both archives unchanged'
    }
    Write-Host ''
    Write-Host ("All $script:Passed checks passed. No real account or desktop app was used.") -ForegroundColor Cyan
    if ($env:OS -eq 'Windows_NT') { Write-Host 'Windows DPAPI and private folder permissions were exercised.' }
} finally {
    Close-Cas
    if ([IO.Directory]::Exists($testRoot)) { Remove-Item -LiteralPath $testRoot -Recurse -Force }
}
