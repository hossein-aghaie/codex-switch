# Local account management. No HTTP, logout, token refresh or package downloads.
# Dot-source this file; initialization is explicit so core logic can be tested.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-CasHash([string]$Text) {
    $hasher = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($hasher.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)))).Replace('-', '') }
    finally { $hasher.Dispose() }
}

function Set-CasPrivateDirectory([string]$Path) {
    $null = [IO.Directory]::CreateDirectory($Path)
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $security = [Security.AccessControl.DirectorySecurity]::new()
    $security.SetAccessRuleProtection($true, $false)
    $inherit = [Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    foreach ($principal in @($sid, [Security.Principal.SecurityIdentifier]::new('S-1-5-18'))) {
        $security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($principal, 'FullControl', $inherit, 'None', 'Allow'))
    }
    $directory = [IO.DirectoryInfo]::new($Path)
    if ($PSVersionTable.PSVersion.Major -ge 7) { [IO.FileSystemAclExtensions]::SetAccessControl($directory, $security) }
    else { $directory.SetAccessControl($security) }
}

function Get-CasDataVault {
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $base=Join-Path $script:CasDataRoot 'Vaults'
    $shared=Join-Path $base $sid
    Assert-CasPlainPath $shared
    if ([IO.Directory]::Exists($shared) -or ![IO.Directory]::Exists($base)) { return $shared }
    # Pin a single legacy folder by its existing name. No account files are moved.
    $pin=Join-Path $base "$sid.home"
    Assert-CasPlainPath $pin
    if ([IO.File]::Exists($pin)) {
        $key=[IO.File]::ReadAllText($pin)
        if ($key -notmatch '^[A-F0-9]{16}\z' -or ![IO.Directory]::Exists((Join-Path $base "$sid-$key"))) { throw 'CAS|IMPORT|Missing pinned vault' }
        return Join-Path $base "$sid-$key"
    }
    $legacy=@([IO.Directory]::GetDirectories($base,"$sid-*") | Where-Object {
        [IO.Path]::GetFileName($_) -match "^$sid-[A-F0-9]{16}$"
    })
    if (!$legacy.Count) { return $shared }
    $current=(Get-CasHash $script:CasHome.ToLowerInvariant()).Substring(0,16)
    $preferred=Join-Path $base "$sid-$current"
    $populated=@(foreach ($dir in $legacy) {
        Assert-CasPlainPath $dir
        if ([IO.Directory]::GetFiles($dir,'account-*.dpapi').Length -or [IO.File]::Exists((Join-Path $dir 'pending'))) { $dir }
    })
    if ($populated.Count -eq 1) { $preferred=$populated[0] }
    elseif ($populated.Count -gt 1 -and $preferred -notin $populated) { throw 'CAS|MULTIVAULT|Ambiguous legacy vaults' }
    elseif ($preferred -notin $legacy) { return $shared }
    $key=$preferred.Substring($preferred.Length-16)
    if ([IO.File]::Exists((Join-Path $preferred 'pending')) -and $key -ne $current) { throw 'CAS|OTHERHOME|Pending switch' }
    $tmp=$pin+'.'+[guid]::NewGuid().ToString('N')
    [IO.File]::WriteAllText($tmp,$key)
    [IO.File]::Move($tmp,$pin)
    return $preferred
}

function Copy-CasLegacyVault([string]$Source,[string]$Destination) {
    if ([IO.Directory]::Exists($Destination) -or ![IO.Directory]::Exists($Source)) { return }
    $lock=$null
    try {
        $lockPath=Join-Path $Source 'switcher.lock'
        if ([IO.File]::Exists($lockPath)) {
            try { $lock=[IO.File]::Open($lockPath,'Open','Read','None') }
            catch { throw 'CAS|LOCK|Legacy switcher is open.' }
        }
        $stage=$Destination+'.import-'+[guid]::NewGuid().ToString('N')
        Set-CasPrivateDirectory $stage
        foreach ($file in [IO.DirectoryInfo]::new($Source).GetFiles()) {
            if ($file.Name -notmatch '^(account-[1-9]\d*\.dpapi|transaction\.dpapi|pending|auto-close\.txt|close-delay\.txt)$') { continue }
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'CAS|IMPORT|Unexpected link' }
            $copy=Join-Path $stage $file.Name
            [IO.File]::Copy($file.FullName,$copy,$false)
            if ((Get-FileHash -LiteralPath $copy).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) { throw 'CAS|IMPORT|Copy mismatch' }
            if ($file.Name -like 'account-*.dpapi') { $null=Get-CasAccount (Read-CasSecret $copy) }
        }
        [IO.Directory]::Move($stage,$Destination)
    } finally { if ($lock) { $lock.Dispose() } }
}

function Initialize-Cas([string]$HomePath, [string]$VaultPath, [string]$DataRoot='') {
    $script:CasHome = [IO.Path]::GetFullPath($HomePath).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $script:CasAuth = Join-Path $script:CasHome 'auth.json'
    $script:CasConfig = Join-Path $script:CasHome 'config.toml'
    $script:CasAutoWarning=$false
    $script:CasDataRoot=if ($DataRoot) { $DataRoot } elseif ($VaultPath) { Join-Path $VaultPath 'Data' } else { Join-Path $PSScriptRoot 'Data' }
    if (-not $VaultPath) {
        $homeHash = (Get-CasHash $script:CasHome.ToLowerInvariant()).Substring(0,16)
        $VaultPath=Get-CasDataVault
        Assert-CasPlainPath $VaultPath
        Copy-CasLegacyVault (Join-Path $env:LOCALAPPDATA "CodexLocalSwitcher\$homeHash") $VaultPath
    }
    $script:CasVault = [IO.Path]::GetFullPath($VaultPath)
    $pendingFile=Join-Path $script:CasVault 'pending'
    Set-CasPrivateDirectory $script:CasVault
    try { $script:CasLock = [IO.File]::Open((Join-Path $script:CasVault 'switcher.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { throw 'CAS|LOCK|Close the older switcher or the other copy of this window.' }
    if ([IO.File]::Exists($pendingFile)) {
        try {
            $current=(Get-CasHash $script:CasHome.ToLowerInvariant()).Substring(0,16)
            $marker=[IO.File]::ReadAllText($pendingFile)
            if ($marker -eq [string][char]1) {
                if ($script:CasVault -match '-([0-9A-F]{16})$' -and $Matches[1] -ne $current) { throw 'CAS|OTHERHOME|Pending switch' }
                Write-CasAtomic $pendingFile ([Text.Encoding]::ASCII.GetBytes($current))
            }
            elseif ($marker -ne $current) { throw 'CAS|OTHERHOME|Pending switch' }
        } catch { Close-Cas; throw }
    }
    $script:CasPump = { }
    $script:CasReport = { param($Message) }
}

function Close-Cas {
    if (Get-Variable CasLock -Scope Script -ErrorAction SilentlyContinue) {
        if ($null -ne $script:CasLock) { $script:CasLock.Dispose(); $script:CasLock = $null }
    }
}

function Write-CasAtomic([string]$Path, [byte[]]$Bytes) {
    $temp = Join-Path ([IO.Path]::GetDirectoryName($Path)) ([IO.Path]::GetRandomFileName())
    try {
        [IO.File]::WriteAllBytes($temp, $Bytes)
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [System.Management.Automation.Language.NullString]::Value) }
        else { [IO.File]::Move($temp, $Path) }
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}

function Protect-CasData([byte[]]$Bytes) {
    return ,([Security.Cryptography.ProtectedData]::Protect($Bytes, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser))
}
function Unprotect-CasData([byte[]]$Bytes) {
    return ,([Security.Cryptography.ProtectedData]::Unprotect($Bytes, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser))
}
function Save-CasSecret([string]$Path, [byte[]]$Bytes) { Write-CasAtomic $Path (Protect-CasData $Bytes) }
function Read-CasSecret([string]$Path) { return ,(Unprotect-CasData ([IO.File]::ReadAllBytes($Path))) }
function Get-CasSlotPath([int]$Slot) {
    if ($Slot -lt 1) { throw 'CAS|SLOT|Choose a positive account number.' }
    return (Join-Path $script:CasVault "account-$Slot.dpapi")
}

function Get-CasSlotNumbers {
    $numbers=@()
    foreach ($file in [IO.Directory]::EnumerateFiles($script:CasVault, 'account-*.dpapi')) {
        $match=[regex]::Match([IO.Path]::GetFileName($file), '^account-([1-9][0-9]*)\.dpapi$')
        if ($match.Success) {
            $number=0
            if ([int]::TryParse($match.Groups[1].Value, [ref]$number)) { $numbers += $number }
        }
    }
    return @($numbers | Sort-Object -Unique)
}

function Get-CasNextSlot {
    $next=1
    foreach ($number in @(Get-CasSlotNumbers)) {
        if ($number -eq $next) { $next++ }
        elseif ($number -gt $next) { break }
    }
    return $next
}

function Read-CasJwt([string]$Token) {
    $parts = $Token.Split('.')
    if ($parts.Length -ne 3) { throw 'CAS|FORMAT|Unsupported sign-in format. Use official ChatGPT sign-in.' }
    $payload = $parts[1].Replace('-', '+').Replace('_', '/')
    while ($payload.Length % 4) { $payload += '=' }
    return ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json)
}

function Get-CasAccount([byte[]]$Bytes) {
    try {
        $obj = [Text.Encoding]::UTF8.GetString($Bytes).TrimStart([char]0xFEFF) | ConvertFrom-Json
        if (-not $obj.PSObject.Properties['tokens']) { throw 'format' }
        foreach ($key in @('id_token', 'access_token', 'refresh_token')) {
            if (-not $obj.tokens.PSObject.Properties[$key] -or [string]::IsNullOrWhiteSpace([string]$obj.tokens.$key)) { throw 'format' }
        }
        $claims = Read-CasJwt ([string]$obj.tokens.id_token)
        if (-not $claims.PSObject.Properties['sub'] -or -not $claims.sub) { throw 'format' }
        $accountId = ''
        if ($obj.tokens.PSObject.Properties['account_id']) { $accountId = [string]$obj.tokens.account_id }
        # Matches the old PowerShell switcher's identity so existing slots import.
        $identity = Get-CasHash ([string]$claims.sub + '|' + $accountId)
        $email = ''
        if ($claims.PSObject.Properties['email']) { $email = [string]$claims.email }
        $email = [regex]::Replace($email, '[\p{Cc}\p{Cf}]', '')
        if ($email.Length -gt 120) { $email = $email.Substring(0,120) }
        if (-not $email) { $email = 'Account ' + $identity.Substring(0,10) }
        return [pscustomobject]@{ Id=$identity; Email=$email }
    } catch { throw 'CAS|FORMAT|No supported ChatGPT login found. Add the account through official sign-in.' }
}

function Read-CasLive {
    if (-not [IO.File]::Exists($script:CasAuth)) { throw 'CAS|NOAUTH|No local login file. Use Add / Sign in for the account.' }
    $bytes = [IO.File]::ReadAllBytes($script:CasAuth)
    $null = Get-CasAccount $bytes
    return ,$bytes
}

function Invoke-CasAutoBackup {
    $script:CasAutoWarning=$false
    try {
        if ([IO.File]::Exists((Join-Path $script:CasVault 'recovery.dpapi'))) {
            $null=Update-CasAccountBackup
        }
    } catch { $script:CasAutoWarning=$true }
}

function Save-CasAccount([int]$Slot, [byte[]]$Bytes, [switch]$DeferBackup) {
    $incoming = Get-CasAccount $Bytes
    $target = Get-CasSlotPath $Slot
    if ([IO.File]::Exists($target)) {
        $old = Get-CasAccount (Read-CasSecret $target)
        if ($old.Id -ne $incoming.Id) { throw 'CAS|DIFFERENT|This row belongs to another account. Add a new account, or sign in to this same account.' }
    }
    foreach ($otherSlot in @(Get-CasSlotNumbers)) {
        if ($otherSlot -eq $Slot) { continue }
        $otherPath = Get-CasSlotPath $otherSlot
        $other = Get-CasAccount (Read-CasSecret $otherPath)
        if ($other.Id -eq $incoming.Id) { throw 'CAS|DUPLICATE|This account is already saved. Select its existing row.' }
    }
    Save-CasSecret $target $Bytes
    if (!$DeferBackup) { Invoke-CasAutoBackup }
    return $incoming
}

function Get-CasStatus {
    $live = $null
    if ([IO.File]::Exists($script:CasAuth)) {
        try { $live = Get-CasAccount (Read-CasLive) } catch { }
    }
    $slots = @()
    foreach ($slot in @(Get-CasSlotNumbers)) {
        $path = Get-CasSlotPath $slot
        $item = [pscustomobject]@{ Slot=$slot; State='empty'; Email=''; Id=''; IsCurrent=$false; Updated='' }
        if ([IO.File]::Exists($path)) {
            try {
                $account = Get-CasAccount (Read-CasSecret $path)
                $item.State='saved'; $item.Email=$account.Email; $item.Id=$account.Id
                $item.Updated=[IO.File]::GetLastWriteTime($path).ToString('yyyy-MM-dd HH:mm')
                $item.IsCurrent=($null -ne $live -and $live.Id -eq $account.Id)
            } catch { $item.State='unreadable' }
        }
        $slots += $item
    }
    return [pscustomobject]@{ Current=$live; Slots=$slots; Pending=[IO.File]::Exists((Join-Path $script:CasVault 'pending')); FileMode=(Test-CasFileMode) }
}

function Get-CasRoot([string]$Text) {
    $match = [regex]::Match($Text, '(?m)^[\t ]*\[')
    if ($match.Success) { return $Text.Substring(0,$match.Index) }
    return $Text
}
function Test-CasFileMode {
    if (-not [IO.File]::Exists($script:CasConfig)) { return $false }
    $root = Get-CasRoot ([IO.File]::ReadAllText($script:CasConfig))
    $entries = [regex]::Matches($root, '(?m)^[\t ]*cli_auth_credentials_store[\t ]*=.*$')
    return ($entries.Count -eq 1 -and $entries[0].Value -match '^\s*cli_auth_credentials_store\s*=\s*["'']file["'']\s*(#.*)?$')
}
function ConvertTo-CasFileConfig([string]$Text) {
    $root = Get-CasRoot $Text
    if ($root.Contains('"""') -or $root.Contains("'''")) { throw 'CAS|CONFIG|Root multiline TOML needs manual review; configuration was not changed.' }
    $entries = [regex]::Matches($root, '(?m)^[\t ]*cli_auth_credentials_store[\t ]*=.*$')
    $mentions = [regex]::Matches($root, '(?m)^[\t ]*[^#\r\n]*cli_auth_credentials_store[^\r\n]*=')
    if ($entries.Count -gt 1 -or $mentions.Count -ne $entries.Count) { throw 'CAS|CONFIG|Duplicate or quoted credential-store keys need manual review; configuration was not changed.' }
    if ($entries.Count -eq 1) {
        $entry=$entries[0]
        return ($Text.Substring(0,$entry.Index) + 'cli_auth_credentials_store = "file"' + $Text.Substring($entry.Index+$entry.Length))
    }
    return ('cli_auth_credentials_store = "file"' + "`r`n" + $Text)
}
function Set-CasFileMode {
    if (Test-CasFileMode) { return }
    $text=''
    if ([IO.File]::Exists($script:CasConfig)) { $text=[IO.File]::ReadAllText($script:CasConfig) }
    $updated=ConvertTo-CasFileConfig $text
    Write-CasAtomic $script:CasConfig ([Text.UTF8Encoding]::new($false).GetBytes($updated))
}

function Find-CasInstallation([scriptblock]$ChooseEntry=$null, [switch]$PromptForEntry) {
    for ($attempt=1; $attempt -le 3; $attempt++) {
        try { return (Resolve-CasInstallation -ChooseEntry $ChooseEntry -PromptForEntry:$PromptForEntry) }
        catch {
            if ($attempt -eq 3 -or $_.Exception.Message -notlike 'CAS|INSTALL_*') { throw }
            Wait-Cas (500*$attempt)
        }
    }
}

function Resolve-CasInstallation([scriptblock]$ChooseEntry=$null, [switch]$PromptForEntry) {
    try {
        $packages=@(Get-AppxPackage -Name 'OpenAI.Codex' -PackageTypeFilter Main -ErrorAction Stop)
        if (!$packages.Count) {
            $packages=@(Get-AppxPackage -PackageTypeFilter Main -ErrorAction Stop | Where-Object { $_.Name -ieq 'OpenAI.Codex' })
        }
    } catch { throw ('CAS|INSTALL_QUERY|'+$_.Exception.HResult) }
    if (!$packages.Count) { throw 'CAS|INSTALL_NONE|0' }
    $valid=@($packages | Where-Object {
        $_.PackageFamilyName -like 'OpenAI.Codex_*' -and $_.InstallLocation -and
        [IO.Directory]::Exists($_.InstallLocation) -and [string]$_.Status -eq 'Ok'
    } | Sort-Object PackageFullName -Unique)
    if (!$valid.Count) { throw 'CAS|INSTALL_PATH|No healthy package' }
    if ($valid.Count -ne 1) { throw ('CAS|INSTALL_MULTI|'+$valid.Count) }
    $pkg=$valid[0]
    $root=[string]$pkg.InstallLocation
    $prefix=[string]$pkg.PackageFamilyName+'!'
    $labels=@{}
    $ids=@()
    try {
        $ids=@(Get-StartApps -ErrorAction Stop | ForEach-Object {
            $id=[string]$_.AppID
            if ($id.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -and $id.Length -gt $prefix.Length) {
                $labels[$id]=if ($_.PSObject.Properties['Name']) { ([string]$_.Name).Trim() } else { '' }
                $id
            }
        } | Sort-Object -Unique)
    } catch { $ids=@(); $labels=@{} }
    if ($ids.Count -ne 1) {
        try {
            [xml]$manifest=Get-AppxPackageManifest -Package $pkg.PackageFullName -ErrorAction Stop
        } catch {
            try { [xml]$manifest=[IO.File]::ReadAllText((Join-Path $root 'AppxManifest.xml')) }
            catch { throw 'CAS|INSTALL_MANIFEST|Unavailable' }
        }
        $options=@($manifest.SelectNodes('//*[local-name()="Applications"]/*[local-name()="Application"]') | ForEach-Object {
            $exe=$_.GetAttribute('Executable')
            $id=$_.GetAttribute('Id')
            if ($id -and $exe -match '(?i)(^|[\\/])(chatgpt|codex)\.exe$' -and $exe -notmatch '(?i)(^|[\\/])resources[\\/]') {
                $full=$prefix+$id
                [pscustomobject]@{Aumid=$full; Id=$id; Exe=$exe; Label=[string]$labels[$full]}
            }
        } | Sort-Object Aumid -Unique)
        if ($options.Count -gt 1) {
            $listed=@($options | Where-Object { $ids -contains $_.Aumid })
            if ($listed.Count) { $options=$listed }
        }
        if ($options.Count -gt 1) {
            $named=@($options | Where-Object { $_.Label -ieq 'Codex' -or $_.Label -ieq 'OpenAI Codex' })
            if ($named.Count -eq 1) { $options=$named }
        }
        # Both registered entries share one binary. Match the complete pair, never sort by launch priority.
        if ($options.Count -eq 2 -and $pkg.PackageFamilyName -ieq 'OpenAI.Codex_2p2nqsd0c76g0') {
            $primary=@($options | Where-Object {
                $_.Id -ieq 'App' -and $_.Label -ieq 'ChatGPT' -and $_.Exe.Replace('\','/') -ieq 'app/ChatGPT.exe'
            })
            $alternate=@($options | Where-Object {
                $_.Id -ieq 'Skydive' -and $_.Label -ieq 'Skydive' -and $_.Exe.Replace('\','/') -ieq 'app/ChatGPT.exe'
            })
            if ($primary.Count -eq 1 -and $alternate.Count -eq 1 -and !$PromptForEntry) {
                $options=$primary
            }
        }
        if ($options.Count -gt 1 -and $ChooseEntry) {
            $choice=& $ChooseEntry $options $pkg.PackageFullName
            $options=@($options | Where-Object { $_.Aumid -eq $choice })
            if ($options.Count -ne 1) { throw 'CAS|CANCELLED|No selection' }
        }
        $ids=@($options | ForEach-Object { $_.Aumid })
    }
    if ($ids.Count -ne 1) { throw ('CAS|INSTALL_ENTRY|'+$ids.Count) }
    $aumid=$ids[0]
    $cli=''
    foreach ($relative in @('app\resources\codex.exe','resources\codex.exe','codex.exe')) {
        $candidate=Join-Path $root $relative
        if ([IO.File]::Exists($candidate)) { $cli=$candidate; break }
    }
    if (-not $cli) {
        $command=Get-Command codex.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { $cli=$command.Source }
    }
    return [pscustomobject]@{ Root=$root; Aumid=$aumid; Cli=$cli }
}

function Test-CasChromeHost([string]$Name, [string]$Path, [string]$PackageRoot) {
    if ($Name -ine 'extension-host' -or !$PackageRoot -or !$Path) { return $false }
    $base=$PackageRoot.Replace('/','\').TrimEnd('\')+'\app\resources\plugins\openai-bundled\plugins\chrome\extension-host\windows\'
    $file=$Path.Replace('/','\')
    foreach ($arch in @('x64','arm64','x86')) {
        if ($file -ieq ($base+$arch+'\extension-host.exe')) { return $true }
    }
    return $false
}

function Test-CasProcess([string]$Name, [string]$Path, [string]$PackageRoot, [string]$Cli) {
    if ($Name -ieq 'codex-windows-sandbox-service') { return $false }
    if (-not $Path) { return $false }
    if (Test-CasChromeHost $Name $Path $PackageRoot) { return $false }
    $underPackage=$Path.StartsWith(($PackageRoot.TrimEnd('\')+'\'), [StringComparison]::OrdinalIgnoreCase)
    $isCli=($Cli -and [string]::Equals($Path,$Cli,[StringComparison]::OrdinalIgnoreCase))
    $extensionCli=($Name -ieq 'codex' -and $Path -match '(?i)\\\.vscode(?:-insiders)?\\extensions\\openai\.chatgpt-[^\\]+\\')
    return ($underPackage -or $isCli -or $extensionCli)
}

function Get-CasProcesses($Installation) {
    $session=[Diagnostics.Process]::GetCurrentProcess().SessionId
    foreach ($process in @(Get-Process -ErrorAction Stop)) {
        # A short-lived unrelated process can exit during enumeration.
        try {
            if ($process.Id -eq $PID -or $process.SessionId -ne $session) { continue }
            $name=[string]$process.ProcessName
        } catch { continue }
        $path=''
        try { $path=[string]$process.Path } catch { }
        if (-not $path) {
            try { if ($process.HasExited) { continue } } catch { }
        }
        if (Test-CasProcess $name $path $Installation.Root $Installation.Cli) { Write-Output $process }
        elseif ($path -and $name -ieq 'codex') {
            throw ('CAS|EXTERNALCLI|Another Codex CLI installation is running, PID='+$process.Id+'. Close its terminal before switching. It will not be terminated automatically.')
        }
        elseif (-not $path -and $name -match '^(?i:codex|chatgpt)$') {
            throw ('CAS|UNKNOWNPROCESS|Cannot inspect '+$name+' PID='+$process.Id+'. Close that app manually; no process will be killed by name alone.')
        }
    }
}

function Wait-Cas([int]$Milliseconds) {
    $deadline=[DateTime]::UtcNow.AddMilliseconds($Milliseconds)
    while ([DateTime]::UtcNow -lt $deadline) { & $script:CasPump; Start-Sleep -Milliseconds 80 }
}

function Get-CasCloseDelay {
    try {
        $raw=[IO.File]::ReadAllText((Join-Path $script:CasVault 'close-delay.txt'))
        if ($raw -cmatch '^(?:[1-9]|[1-5][0-9]|60)$') { return [int]$raw }
    } catch { }
    return 6
}

function Set-CasCloseDelay([ValidateRange(1,60)][int]$Seconds) {
    Write-CasAtomic (Join-Path $script:CasVault 'close-delay.txt') ([Text.Encoding]::ASCII.GetBytes([string]$Seconds))
}

function Get-CasAutoClose {
    try { return ([IO.File]::ReadAllText((Join-Path $script:CasVault 'auto-close.txt')) -ceq 'enabled') }
    catch { return $false }
}

function Set-CasAutoClose([bool]$Enabled) {
    $file=Join-Path $script:CasVault 'auto-close.txt'
    if ($Enabled) { Write-CasAtomic $file ([Text.Encoding]::ASCII.GetBytes('enabled')) }
    else { [IO.File]::Delete($file) }
}

function Test-CasAutoCloseScope($Processes,[string]$Root) {
    if (!$Root -or !$Processes.Count) { return $false }
    $prefix=$Root.TrimEnd('\')+'\'
    foreach ($item in $Processes) {
        try {
            if (!$item.Path -or !$item.Path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { return $false }
        } catch { return $false }
    }
    return $true
}

function Stop-CasDesktop($Installation, [switch]$Force, [ValidateRange(1,60)][int]$CloseDelay=6) {
    # Forced shutdown starts immediately and has its own verification timeout.
    $timeout=if ($Force) { 6 } else { $CloseDelay }
    $deadline=[DateTime]::UtcNow.AddSeconds($timeout)
    $requested=@{}
    $empty=0
    do {
        try { $processes=@(Get-CasProcesses $Installation) }
        catch {
            if ($_.Exception.Message -notlike 'CAS|UNKNOWNPROCESS|*' -or [DateTime]::UtcNow -ge $deadline) { throw }
            $empty=0
            Wait-Cas 250
            continue
        }
        if (!$processes.Count) {
            $empty++
            if ($empty -ge 3) { return }
        } else {
            $empty=0
            foreach ($process in $processes) {
                try {
                    if ($Force) {
                        $key=([string]$process.Id+'-'+$process.StartTime.Ticks)
                        if ($script:CasApproved -contains $key) { $process.Kill() }
                    } elseif (!$requested.ContainsKey($process.Id) -and $process.MainWindowHandle -ne [IntPtr]::Zero) {
                        if ($process.CloseMainWindow()) { $requested[$process.Id]=$true }
                    }
                } catch { }
            }
        }
        Wait-Cas 250
    } while ([DateTime]::UtcNow -lt $deadline)
    $processes=@(Get-CasProcesses $Installation)
    if (!$processes.Count) {
        Wait-Cas 500
        $processes=@(Get-CasProcesses $Installation)
        if (!$processes.Count) { return }
    }
    if ($Force) { throw 'CAS|STILL_OPEN|Close the remaining apps manually.' }
    $script:CasPackageOnly=Test-CasAutoCloseScope $processes $Installation.Root
    $script:CasApproved=@($processes | ForEach-Object { [string]$_.Id+'-'+$_.StartTime.Ticks })
    $names=($processes | ForEach-Object { $_.ProcessName+' PID='+$_.Id }) -join ', '
    throw ('CAS|RUNNING|'+$names)
}

function Start-CasDesktop($Installation) {
    $null=Start-Process -FilePath 'explorer.exe' -ArgumentList ('shell:AppsFolder\'+$Installation.Aumid) -PassThru
}

function Get-CasDesktopProcesses($Installation) {
    $packagePrefix=$Installation.Root.TrimEnd('\')+'\'
    foreach ($process in @(Get-CasProcesses $Installation)) {
        try {
            $name=[string]$process.ProcessName
            $path=[string]$process.Path
            if ($name -match '^(?i:chatgpt|codex)$' -and
                $path.StartsWith($packagePrefix,[StringComparison]::OrdinalIgnoreCase) -and
                (-not $Installation.Cli -or -not [string]::Equals($path,$Installation.Cli,[StringComparison]::OrdinalIgnoreCase))) {
                Write-Output $process
            }
        } catch { }
    }
}

function Wait-CasDesktopReady($Installation) {
    # The packaged process can be alive before its WPF window receives a handle.
    $deadline=[DateTime]::UtcNow.AddSeconds(60)
    $stableSamples=0
    while ([DateTime]::UtcNow -lt $deadline) {
        try { $desktop=@(Get-CasDesktopProcesses $Installation) }
        catch {
            # Windows can briefly deny a path lookup while a packaged app starts.
            if ($_.Exception.Message -notlike 'CAS|UNKNOWNPROCESS|*') { throw }
            $desktop=@()
        }
        foreach ($process in $desktop) {
            try { if ($process.MainWindowHandle -ne [IntPtr]::Zero) { return } } catch { }
        }
        if ($desktop.Count -gt 0) {
            $stableSamples++
            if ($stableSamples -ge 5) { return }
        } else { $stableSamples=0 }
        Wait-Cas 300
    }
    throw 'CAS|LAUNCH|No stable Codex desktop process appeared. Previous local login will be restored.'
}

function Sync-CasLive {
    # A cache left behind by keyring/auto is not authoritative. Preserve it in
    # the transaction, but never overwrite a newly signed-in account with it.
    if (-not (Test-CasFileMode)) { return }
    if (-not [IO.File]::Exists($script:CasAuth)) { return }
    $bytes=Read-CasLive
    $account=Get-CasAccount $bytes
    $matched=$false
    foreach ($slot in @(Get-CasSlotNumbers)) {
        $path=Get-CasSlotPath $slot
        if (-not [IO.File]::Exists($path)) { continue }
        $saved=Get-CasAccount (Read-CasSecret $path)
        if ($saved.Id -eq $account.Id) {
            # A fresh isolated sign-in may be newer than an old active cache.
            if ([IO.File]::GetLastWriteTimeUtc($script:CasAuth) -gt [IO.File]::GetLastWriteTimeUtc($path)) {
                Save-CasSecret $path $bytes
            }
            $matched=$true
        }
    }
    if (-not $matched) {
        $null=Save-CasAccount (Get-CasNextSlot) $bytes -DeferBackup
    }
}

function Backup-CasTransaction {
    $record=@{ AuthExists=[IO.File]::Exists($script:CasAuth); ConfigExists=[IO.File]::Exists($script:CasConfig); Auth=''; Config='' }
    if ($record.AuthExists) { $record.Auth=[Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasAuth)) }
    if ($record.ConfigExists) { $record.Config=[Convert]::ToBase64String([IO.File]::ReadAllBytes($script:CasConfig)) }
    Save-CasSecret (Join-Path $script:CasVault 'transaction.dpapi') ([Text.Encoding]::UTF8.GetBytes(($record | ConvertTo-Json -Compress)))
    $homeKey=(Get-CasHash $script:CasHome.ToLowerInvariant()).Substring(0,16)
    Write-CasAtomic (Join-Path $script:CasVault 'pending') ([Text.Encoding]::ASCII.GetBytes($homeKey))
}

function Restore-CasTransaction {
    $pending=Join-Path $script:CasVault 'pending'
    if (-not [IO.File]::Exists($pending)) { throw 'CAS|RECOVERY|There is no interrupted switch to recover.' }
    $path=Join-Path $script:CasVault 'transaction.dpapi'
    if (-not [IO.File]::Exists($path)) { throw 'CAS|RECOVERY|No desktop-switch recovery snapshot is available yet.' }
    $record=[Text.Encoding]::UTF8.GetString((Read-CasSecret $path)) | ConvertFrom-Json
    # Recovery must remain possible even if the active cache is damaged, but
    # retain a valid newer active refresh token whenever it can be recognized.
    try { Sync-CasLive } catch { }
    foreach ($entry in @(@{ Path=$script:CasAuth; Exists=$record.AuthExists; Data=$record.Auth }, @{ Path=$script:CasConfig; Exists=$record.ConfigExists; Data=$record.Config })) {
        if ($entry.Exists) { Write-CasAtomic $entry.Path ([Convert]::FromBase64String($entry.Data)) }
        elseif ([IO.File]::Exists($entry.Path)) { [IO.File]::Delete($entry.Path) }
    }
    if ([IO.File]::Exists($pending)) { [IO.File]::Delete($pending) }
    try { if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) } } catch { }
}

function Complete-CasPendingWithCurrent {
    $pending=Join-Path $script:CasVault 'pending'
    if (-not [IO.File]::Exists($pending)) { throw 'CAS|RECOVERY|There is no interrupted switch to finish.' }
    if (-not (Test-CasFileMode)) { throw 'CAS|FILEMODE|The current Codex login is not configured to use auth.json.' }
    $current=Get-CasAccount (Read-CasLive)
    $found=$false
    foreach ($slot in @(Get-CasSlotNumbers)) {
        $path=Get-CasSlotPath $slot
        try { $saved=Get-CasAccount (Read-CasSecret $path) } catch { continue }
        if ($saved.Id -eq $current.Id) { $found=$true; break }
    }
    if (-not $found) { throw 'CAS|UNSAVED|The current local login does not match a saved account. Keep the recovery snapshot.' }
    # The user has confirmed this account inside Codex. Do not close Codex or
    # rewrite its live auth/config while it may be refreshing tokens.
    [IO.File]::Delete($pending)
    try { [IO.File]::Delete((Join-Path $script:CasVault 'transaction.dpapi')) } catch { }
    return $current
}

function Invoke-CasSwitch([int]$Slot, $Installation, [switch]$Force, [ValidateRange(1,60)][int]$CloseDelay=6) {
    $path=Get-CasSlotPath $Slot
    if (-not [IO.File]::Exists($path)) { throw 'CAS|EMPTY|Add this account before switching.' }
    $null=Get-CasAccount (Read-CasSecret $path)
    if ([IO.File]::Exists((Join-Path $script:CasVault 'pending'))) { throw 'CAS|PENDING|A previous switch was interrupted. Recover it before switching.' }
    # Parse config BEFORE closing apps or writing credentials.
    $text=''
    if ([IO.File]::Exists($script:CasConfig)) { $text=[IO.File]::ReadAllText($script:CasConfig) }
    $null=ConvertTo-CasFileConfig $text
    & $script:CasReport 'Closing Codex...'
    Stop-CasDesktop $Installation -Force:$Force -CloseDelay $CloseDelay
    # Capture the latest refresh token after the app has stopped writing.
    Sync-CasLive
    $next=Read-CasSecret $path
    $target=Get-CasAccount $next
    $null=[IO.Directory]::CreateDirectory($script:CasHome)
    Backup-CasTransaction
    try {
        Set-CasFileMode
        Write-CasAtomic $script:CasAuth $next
        if ((Get-CasAccount (Read-CasLive)).Id -ne $target.Id) { throw 'CAS|VERIFY|The local account write did not verify.' }
        & $script:CasReport 'Opening Codex with the selected account...'
        Start-CasDesktop $Installation
        Wait-CasDesktopReady $Installation
        Wait-Cas 2500
        if (@(Get-CasDesktopProcesses $Installation).Count -eq 0) { throw 'CAS|LAUNCH|Codex did not stay open. Previous local login will be restored.' }
        $after=Read-CasLive
        if ((Get-CasAccount $after).Id -ne $target.Id) { throw 'CAS|VERIFY|Codex changed the local account unexpectedly.' }
        Save-CasSecret $path $after
        [IO.File]::Delete((Join-Path $script:CasVault 'pending'))
        try { [IO.File]::Delete((Join-Path $script:CasVault 'transaction.dpapi')) } catch { }
    } catch {
        $originalError=$_
        try { Stop-CasDesktop $Installation; Restore-CasTransaction }
        catch { throw 'CAS|ROLLBACK|Switch failed and recovery needs attention. Close Codex and use Restore. The encrypted previous state is preserved.' }
        throw $originalError
    }
    # Never enter rollback for a portable backup failure.
    Invoke-CasAutoBackup
    return $target
}

function Start-CasLoginProcess([string]$Cli, [string]$LoginHome, [string]$ErrorPath, [switch]$DeviceCode) {
    $oldHome=[Environment]::GetEnvironmentVariable('CODEX_HOME','Process')
    $arguments=@('login')
    if ($DeviceCode) { $arguments+= '--device-auth' }
    try {
        [Environment]::SetEnvironmentVariable('CODEX_HOME',$LoginHome,'Process')
        return (Start-Process -FilePath $Cli -ArgumentList $arguments -WorkingDirectory $LoginHome -PassThru -WindowStyle Normal -RedirectStandardError $ErrorPath)
    } finally { [Environment]::SetEnvironmentVariable('CODEX_HOME',$oldHome,'Process') }
}

function Test-CasLoginCallbackDenied([string]$ErrorPath) {
    if (-not [IO.File]::Exists($ErrorPath)) { return $false }
    # Inspect only this known Windows socket error; never display raw CLI output or one-time codes.
    return ([IO.File]::ReadAllText($ErrorPath) -match '(?i)(os error 10013|WSAEACCES|socket in a way forbidden)')
}

function Add-CasLogin([int]$Slot, $Installation, [switch]$DeviceCode) {
    if (-not $Installation.Cli -or -not [IO.File]::Exists($Installation.Cli)) { throw 'CAS|CLI|The official codex.exe was not found in the app. Update the official Codex app; no third-party package will be installed.' }
    $temp=Join-Path $script:CasVault ('login-'+[Guid]::NewGuid().ToString('N'))
    Set-CasPrivateDirectory $temp
    $process=$null
    try {
        [IO.File]::WriteAllText((Join-Path $temp 'config.toml'), 'cli_auth_credentials_store = "file"', [Text.UTF8Encoding]::new($false))
        $errorPath=Join-Path $temp 'login-error.txt'
        $process=Start-CasLoginProcess $Installation.Cli $temp $errorPath -DeviceCode:$DeviceCode
        & $script:CasReport $(if ($DeviceCode) { 'Finish device-code sign-in in the official login window.' } else { 'Finish official sign-in in the browser / login window. Close that login window to cancel.' })
        $deadline=[DateTime]::UtcNow.AddMinutes(10)
        while (-not $process.HasExited) {
            if ([DateTime]::UtcNow -gt $deadline) { try { $process.Kill() } catch { }; throw 'CAS|LOGIN_TIMEOUT|Official sign-in did not finish within ten minutes.' }
            Wait-Cas 150
            $process.Refresh()
        }
        $process.WaitForExit()
        $exitCode=$process.ExitCode
        $process.Dispose(); $process=$null
        if ($exitCode -ne 0) {
            if (-not $DeviceCode -and (Test-CasLoginCallbackDenied $errorPath)) { throw 'CAS|LOGIN_CALLBACK|The browser callback port is unavailable.' }
            $kind=if ($DeviceCode) { 'LOGIN_DEVICE_EXIT' } else { 'LOGIN_EXIT' }
            throw ('CAS|'+$kind+'|'+$exitCode)
        }
        $loginPath=Join-Path $temp 'auth.json'
        if (-not [IO.File]::Exists($loginPath)) { throw 'CAS|LOGIN_NOAUTH|Official sign-in finished without a local auth file.' }
        return (Save-CasAccount $Slot ([IO.File]::ReadAllBytes($loginPath)))
    } finally {
        if ($null -ne $process) { $process.Dispose() }
        # Never log out: removing the temporary local cache does not revoke tokens.
        if ([IO.Directory]::Exists($temp)) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
