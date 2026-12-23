#Requires -Version 5.1
. (Join-Path $PSScriptRoot 'Core.ps1')
$script:CasPump={}
Write-Host 'Codex Switch - read-only diagnostics (no login or account data)'
Write-Host "PowerShell $($PSVersionTable.PSVersion)  64-bit=$([Environment]::Is64BitProcess)"
try {
    $items=@(Get-AppxPackage -ErrorAction Stop | Where-Object { $_.Name -match 'Codex|^OpenAI\.' })
    Write-Host "Related packages: $($items.Count)"
    foreach ($item in $items) {
        Write-Host "$($item.Name) $($item.Version) status=$($item.Status) folder=$([IO.Directory]::Exists($item.InstallLocation))"
    }
} catch { Write-Host "Package query error $($_.Exception.HResult)" }
try {
    $entries=@(Get-StartApps -ErrorAction Stop | Where-Object { $_.AppID -like 'OpenAI.Codex_*!*' })
    Write-Host "Start entries: $($entries.Count)"
    Write-Host "Distinct entries: $(@($entries | Select-Object -ExpandProperty AppID -Unique).Count)"
    foreach ($entry in $entries) { Write-Host "Start: $($entry.Name) | $($entry.AppID)" }
    foreach ($pkg in @($items | Where-Object { $_.Name -eq 'OpenAI.Codex' })) {
        [xml]$doc=Get-AppxPackageManifest -Package $pkg.PackageFullName -ErrorAction Stop
        foreach ($app in $doc.SelectNodes('//*[local-name()="Applications"]/*[local-name()="Application"]')) {
            Write-Host "Manifest: $($app.GetAttribute('Id')) | $($app.GetAttribute('Executable'))"
        }
    }
} catch { Write-Host "Start query error $($_.Exception.HResult)" }
try {
    $installation=Find-CasInstallation
    Write-Host "Discovery OK. Selected=$($installation.Aumid) CLI present=$([bool]$installation.Cli)"
    foreach ($bridge in @(Get-Process -Name 'extension-host' -ErrorAction SilentlyContinue)) {
        try {
            if (Test-CasChromeHost $bridge.ProcessName $bridge.Path $installation.Root) {
                Write-Host "Chrome host excluded from shutdown PID=$($bridge.Id)"
            }
        } catch { }
    }
    $running=@(Get-CasProcesses $installation)
    Write-Host "Recognized processes: $($running.Count)"
    foreach ($proc in $running) {
        Write-Host "$($proc.ProcessName) PID=$($proc.Id) window=$($proc.MainWindowHandle -ne [IntPtr]::Zero)"
    }
} catch {
    if ($_.Exception.Message -like 'CAS|*') { Write-Host $_.Exception.Message }
    else { Write-Host "Unexpected error $($_.Exception.GetType().Name) $($_.Exception.HResult) line $($_.InvocationInfo.ScriptLineNumber)" }
}
