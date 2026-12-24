#Requires -Version 5.1
function Initialize-CasArchive {
    if (-not ('CasArchive' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'CasArchive.cs') }
}

function Assert-CasOffline {
    if (Test-Path -LiteralPath (Join-Path $script:CasVault 'pending')) { throw 'CAS_PENDING' }
    $session=[Diagnostics.Process]::GetCurrentProcess().SessionId
    if (@(Get-Process -Name codex,ChatGPT -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session }).Count) {
        throw 'CAS_OPEN'
    }
}

function Assert-CasPlainPath([string]$Path) {
    if ($Path -notmatch '^[A-Za-z]:\\' -or $Path.Substring(2).Contains(':')) { throw 'CAS_LOCATION' }
    for ($p=$Path; $p; $p=[IO.Path]::GetDirectoryName($p)) {
        if (([IO.Directory]::Exists($p) -or [IO.File]::Exists($p)) -and
            ([IO.File]::GetAttributes($p) -band [IO.FileAttributes]::ReparsePoint)) { throw 'CAS_LOCATION' }
    }
}

function Test-CasChatFile([string]$Name) {
    if ($Name -match '^(session_index\.jsonl|history\.jsonl|\.codex-global-state\.json|(\.codex-global-state|state_\d+|thread_history_\d+|turn_metadata_\d+)\.sqlite(-wal)?)$') { return $true }
    if ($Name -notmatch '^(sessions|archived_sessions|attachments|generated_images)\\' -or $Name -match '[/:*?"<>|\x00-\x1f]') { return $false }
    foreach ($part in $Name.Split('\')) {
        if (!$part -or $part -match '[. ]$|^(con|prn|aux|nul|com\d|lpt\d)(\.|$)') { return $false }
    }
    return $true
}

function Get-CasChatFiles([string]$Dir) {
    foreach ($entry in [IO.DirectoryInfo]::new($Dir).EnumerateFileSystemInfos()) {
        $name=$entry.FullName.Substring($script:CasHome.Length+1)
        if ($entry -is [IO.DirectoryInfo]) {
            if ($name -notmatch '^(sessions|archived_sessions|attachments|generated_images)(\\|$)') { continue }
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'CAS_LOCATION' }
            Get-CasChatFiles $entry.FullName
        } elseif (Test-CasChatFile $name) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'CAS_LOCATION' }
            $entry
        }
    }
}

function Test-CasAccountSnapshot([string]$Archive,[string]$Password,[hashtable]$Accounts,[scriptblock]$Pulse) {
    $comparison=@{Same=$true}
    [CasArchive]::Read($Archive,$Password,{
        param($reader)
        $null=$reader.ReadString()
        $count=$reader.ReadInt32()
        if ($count -lt 1 -or $count -gt 10000) { throw 'CAS_INVALID' }
        $seen=@{}
        for ($i=0;$i -lt $count;$i++) {
            $slot=$reader.ReadInt32()
            $size=$reader.ReadInt32()
            if ($slot -lt 1 -or $seen.ContainsKey($slot) -or $size -le 0 -or $size -gt 16777216) { throw 'CAS_INVALID' }
            $seen[$slot]=$true
            $stored=$reader.ReadBytes($size)
            if (!$Accounts.ContainsKey($slot) -or ![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($stored,$Accounts[$slot])) {
                $comparison.Same=$false
            }
        }
        if ($reader.ReadInt32() -ne 0 -or $reader.ReadInt32() -ne 30901) { throw 'CAS_INVALID' }
        if ($count -ne $Accounts.Count) { $comparison.Same=$false }
    },$Pulse)
    return $comparison.Same
}

function New-CasPortableBackup([string]$Path,[string]$Password,[switch]$ChatsOnly,[scriptblock]$Pulse={},[switch]$AccountsOnly,[string]$CompareWith='') {
    Initialize-CasArchive
    if (!$AccountsOnly) { Assert-CasOffline }
    if (Test-Path -LiteralPath (Join-Path $script:CasVault 'pending')) { throw 'CAS_PENDING' }
    if ($Password.Length -lt 5) { throw 'CAS_PASSWORD' }
    $Path=[IO.Path]::GetFullPath($Path)
    Assert-CasPlainPath $Path
    if (!$AccountsOnly) {
        foreach ($root in @($script:CasHome,$script:CasVault,$PSScriptRoot)) {
            if ($Path.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'CAS_LOCATION' }
        }
    }
    if (Test-Path -LiteralPath $Path) { throw 'CAS_EXISTS' }
    $files=@()
    if (!$AccountsOnly -and [IO.Directory]::Exists($script:CasHome)) {
        Assert-CasPlainPath $script:CasHome
        $files=@(Get-CasChatFiles $script:CasHome)
    }
    $accounts=@{}
    if (!$ChatsOnly) {
        $live=$null
        if ((Test-CasFileMode) -and [IO.File]::Exists($script:CasAuth)) {
            $live=Read-CasLive
            $identity=(Get-CasAccount $live).Id
        }
        foreach ($slot in @(Get-CasSlotNumbers)) {
            $source=Get-CasSlotPath $slot
            $bytes=Read-CasSecret $source
            $saved=Get-CasAccount $bytes
            if ($live -and $saved.Id -eq $identity -and [IO.File]::GetLastWriteTimeUtc($script:CasAuth) -gt [IO.File]::GetLastWriteTimeUtc($source)) { $bytes=$live }
            $accounts[$slot]=$bytes
        }
    }
    if (!$files.Count -and !$accounts.Count) { throw 'CAS_EMPTY' }
    if ($AccountsOnly -and $CompareWith -and [IO.File]::Exists($CompareWith)) {
        Assert-CasPlainPath $CompareWith
        if (Test-CasAccountSnapshot $CompareWith $Password $accounts $Pulse) {
            return [pscustomobject]@{Accounts=$accounts.Count; Files=0; Unchanged=$true}
        }
    }
    $partial=$Path+'.'+[guid]::NewGuid().ToString('N')+'.partial'
    [CasArchive]::Write($partial,$Password,{
        param($writer)
        $writer.Write([string]$script:CasHome)
        $writer.Write([int]$accounts.Count)
        foreach ($slot in $accounts.Keys) {
            $writer.Write([int]$slot)
            $writer.Write([int]$accounts[$slot].Length)
            $writer.Write([byte[]]$accounts[$slot])
        }
        $writer.Write([int]$files.Count)
        foreach ($file in $files) {
            $writer.Write($file.FullName.Substring($script:CasHome.Length+1))
            $writer.Write([long]$file.Length)
            $inputFile=$file.Open([IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
            try { [CasArchive]::Copy($inputFile,$writer.BaseStream,$file.Length,$Pulse) }
            finally { $inputFile.Dispose() }
        }
        $writer.Write([int]30901)
    },$Pulse)
    if (!$AccountsOnly) { Assert-CasOffline }
    $snapshot=@{}
    foreach ($file in $files) { $snapshot[$file.FullName]=$file }
    if (!$AccountsOnly -and [IO.Directory]::Exists($script:CasHome)) {
        foreach ($now in @(Get-CasChatFiles $script:CasHome)) {
            $before=$snapshot[$now.FullName]
            if (!$before -or $before.Length -ne $now.Length -or $before.LastWriteTimeUtc -ne $now.LastWriteTimeUtc) { throw 'CAS_CHANGED' }
            $snapshot.Remove($now.FullName)
        }
    }
    if ($snapshot.Count) { throw 'CAS_CHANGED' }
    [CasArchive]::Read($partial,$Password,$null,$Pulse)
    [IO.File]::Move($partial,$Path)
    return [pscustomobject]@{Accounts=$accounts.Count; Files=$files.Count; Unchanged=$false}
}

function Get-CasRecovery {
    $file=Join-Path $script:CasVault 'recovery.dpapi'
    if (![IO.File]::Exists($file)) { return }
    $record=[Text.Encoding]::UTF8.GetString((Read-CasSecret $file)) | ConvertFrom-Json
    if ($record.Id -notmatch '^[a-f0-9]{32}$' -or $record.Password.Length -lt 5) { throw 'CAS_INVALID' }
    return $record
}

function Update-CasAccountBackup([string]$NewPassword='') {
    if ($NewPassword) {
        $record=@{Id=[guid]::NewGuid().ToString('N'); Password=$NewPassword}
    } else { $record=Get-CasRecovery }
    if (!$record) { throw 'CAS_PASSWORD' }
    $folder=Join-Path $script:CasDataRoot ('Backups\'+$record.Id)
    Assert-CasPlainPath $folder
    $null=[IO.Directory]::CreateDirectory($folder)
    $latest=Join-Path $folder 'accounts.casbackup'
    $previous=Join-Path $folder 'previous.casbackup'
    $temp=Join-Path $folder ([guid]::NewGuid().ToString('N')+'.casbackup')
    $snapshot=New-CasPortableBackup $temp $record.Password -AccountsOnly -Pulse $script:CasPump -CompareWith $latest
    if ($snapshot.Unchanged) { return $latest }
    if ([IO.File]::Exists($latest)) {
        Assert-CasPlainPath $latest
        Assert-CasPlainPath $previous
        [IO.File]::Replace($temp,$latest,$previous)
    } else { [IO.File]::Move($temp,$latest) }
    if ($NewPassword) {
        Save-CasSecret (Join-Path $script:CasVault 'recovery.dpapi') ([Text.Encoding]::UTF8.GetBytes(($record | ConvertTo-Json -Compress)))
    }
    return $latest
}

function Restore-CasAccountBackup([string]$Path,[string]$Password) {
    Initialize-CasArchive
    if ((Test-Path -LiteralPath (Join-Path $script:CasVault 'pending')) -or @(Get-CasSlotNumbers).Count) { throw 'CAS_OCCUPIED' }
    $records=@{}
    $seen=@{}
    [CasArchive]::Read($Path,$Password,{
        param($reader)
        $null=$reader.ReadString()
        $total=$reader.ReadInt32()
        if ($total -lt 1 -or $total -gt 10000) { throw 'CAS_INVALID' }
        for ($i=0;$i -lt $total;$i++) {
            $slot=$reader.ReadInt32()
            $size=$reader.ReadInt32()
            if ($slot -lt 1 -or $records.ContainsKey($slot) -or $size -le 0 -or $size -gt 16777216) { throw 'CAS_INVALID' }
            $bytes=$reader.ReadBytes($size)
            $id=(Get-CasAccount $bytes).Id
            if ($seen.ContainsKey($id)) { throw 'CAS_INVALID' }
            $seen[$id]=$true
            $records[$slot]=Protect-CasData $bytes
        }
        if ($reader.ReadInt32() -ne 0 -or $reader.ReadInt32() -ne 30901) { throw 'CAS_NOT_ACCOUNTS' }
    },$script:CasPump)
    Import-CasBackupRecords $records $Password
    return $records.Count
}

function Import-CasBackupRecords([hashtable]$Records,[string]$Password) {
    $stage=Join-Path $script:CasVault ('import-'+[guid]::NewGuid().ToString('N'))
    Set-CasPrivateDirectory $stage
    foreach ($slot in $records.Keys) {
        [IO.File]::WriteAllBytes((Join-Path $stage "$slot.dpapi"),$records[$slot])
    }
    if (@(Get-CasSlotNumbers).Count) { throw 'CAS_OCCUPIED' }
    $added=@()
    try {
        foreach ($slot in $records.Keys) {
            [IO.File]::Move((Join-Path $stage "$slot.dpapi"),(Get-CasSlotPath $slot))
            $added+=$slot
        }
    } catch {
        foreach ($slot in $added) { [IO.File]::Move((Get-CasSlotPath $slot),(Join-Path $stage "$slot.dpapi")) }
        throw
    }
    try { $null=Update-CasAccountBackup -NewPassword $Password }
    catch { throw 'CAS_IMPORTED' }
}

function Get-CasChatDestination([string]$Parent='') {
    if ($Parent) { return Join-Path $Parent 'CodexData' }
    return Join-Path $env:USERPROFILE '.codex'
}

function Assert-CasChatDestination([string]$Destination) {
    if (![IO.Directory]::Exists($Destination)) { return }
    # A fresh install can already have auth.json, config and other unrelated files.
    # Never mix two histories or merge SQLite databases and their sidecars.
    Assert-CasPlainPath $Destination
    foreach ($item in [IO.DirectoryInfo]::new($Destination).GetFileSystemInfos()) {
        if ((Test-CasChatFile $item.Name) -or $item.Name -match '^(sessions|archived_sessions|attachments|generated_images)$|\.sqlite-(shm|journal)$') { throw 'CAS_HISTORY' }
    }
}

function Publish-CasChats([string]$Stage,[string]$Destination) {
    Assert-CasChatDestination $Destination
    if (![IO.Directory]::Exists($Destination)) {
        [IO.Directory]::Move($Stage,$Destination)
        return
    }
    $entries=[IO.DirectoryInfo]::new($Stage).GetFileSystemInfos()
    foreach ($item in $entries) {
        if (Test-Path -LiteralPath (Join-Path $Destination $item.Name)) { throw 'CAS_HISTORY' }
    }
    $done=@()
    try {
        foreach ($item in $entries) {
            $item.MoveTo((Join-Path $Destination $item.Name))
            $done+=$item
        }
    } catch {
        foreach ($item in $done) { $item.MoveTo((Join-Path $Stage $item.Name)) }
        throw
    }
}

function Restore-CasPortableBackup([string]$Path,[string]$Password,[string]$Destination,[switch]$ChatsOnly,[scriptblock]$Pulse={}) {
    Initialize-CasArchive
    Assert-CasOffline
    $dest=[IO.Path]::GetFullPath($Destination).TrimEnd('\')
    Assert-CasPlainPath $dest
    if (![IO.Directory]::Exists([IO.Path]::GetDirectoryName($dest)) -or [IO.File]::Exists($dest)) { throw 'CAS_EXISTS' }
    foreach ($root in @($script:CasHome,$script:CasVault,$PSScriptRoot)) {
        if ($dest.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase) -or ($dest -ieq $root -and $root -ine $script:CasHome)) { throw 'CAS_LOCATION' }
    }
    Assert-CasChatDestination $dest
    $occupied=@(Get-CasSlotNumbers).Count -gt 0
    $records=@{}
    $suffix='.restoring-'+[guid]::NewGuid().ToString('N')
    $stage=$dest+$suffix
    $counts=[pscustomobject]@{Accounts=0; Files=0; Home=$dest; Preserved=$occupied}
    [CasArchive]::Read($Path,$Password,{
        param($reader)
        $old=$reader.ReadString()
        if ($old -notmatch '^[A-Za-z]:\\' -or $old.Contains([char]0)) { throw 'CAS_INVALID' }
        $total=$reader.ReadInt32()
        if ($total -lt 0 -or $total -gt 10000) { throw 'CAS_INVALID' }
        $identities=@{}
        for ($i=0;$i -lt $total;$i++) {
            $number=$reader.ReadInt32()
            $size=$reader.ReadInt32()
            if ($number -lt 1 -or $size -le 0 -or $size -gt 16777216) { throw 'CAS_INVALID' }
            $data=$reader.ReadBytes($size)
            if ($ChatsOnly -or $occupied) { continue }
            $account=Get-CasAccount $data
            if ($identities.ContainsKey($account.Id)) { throw 'CAS_INVALID' }
            $identities[$account.Id]=$true
            if ($records.ContainsKey($number)) { throw 'CAS_INVALID' }
            $records[$number]=Protect-CasData $data
            $counts.Accounts++
        }
        $n=$reader.ReadInt32()
        if ($n -lt 0 -or $n -gt 2000000) { throw 'CAS_INVALID' }
        if (!$n) { throw 'CAS_EMPTY' }
        Set-CasPrivateDirectory $stage
        for ($i=0;$i -lt $n;$i++) {
            $name=$reader.ReadString()
            if (!(Test-CasChatFile $name)) { throw 'CAS_INVALID' }
            $out=[IO.Path]::GetFullPath((Join-Path $stage $name))
            if (!$out.StartsWith($stage+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'CAS_INVALID' }
            $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($out))
            $stream=[IO.File]::Open($out,'CreateNew','Write','None')
            try { [CasArchive]::Copy($reader.BaseStream,$stream,$reader.ReadInt64(),$Pulse) }
            finally { $stream.Dispose() }
            $counts.Files++
        }
        if ($reader.ReadInt32() -ne 30901) { throw 'CAS_INVALID' }
        if ($old -ine $dest) {
            foreach ($db in [IO.Directory]::GetFiles($stage,'state_*.sqlite')) {
                [CasArchive]::Rebase($db,$old,$dest)
            }
        }
    },$Pulse)
    Assert-CasOffline
    Publish-CasChats $stage $dest
    if ($counts.Accounts) {
        try { Import-CasBackupRecords $records $Password }
        catch [System.Management.Automation.RuntimeException] {
            if ($_.Exception.Message -eq 'CAS_IMPORTED') { throw }
            throw 'CAS_PARTIAL'
        }
        catch { throw 'CAS_PARTIAL' }
    }
    return $counts
}
