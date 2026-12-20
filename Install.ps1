[CmdletBinding()]
param([switch]$Uninstall)

$ErrorActionPreference = 'Stop'
$userEnvironment = 'HKCU:\Environment'
$ownershipFile = Join-Path $PSScriptRoot '.codex-resume-path'
$utf8 = [Text.UTF8Encoding]::new($false)
$raw = [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames

function ConvertTo-PathEntry {
    param([string]$Value)
    $expanded = [Environment]::ExpandEnvironmentVariables($Value.Trim().Trim('"'))
    if ($expanded -notmatch '^(?:[a-z]:[\\/]|[\\/]{2})') { return }
    try { [IO.Path]::GetFullPath($expanded.Replace('/', '\')).TrimEnd('\') }
    catch { return }
}

function Test-PathEntry {
    param([string]$Value)
    foreach ($entry in $Value.Split(';')) {
        if ([string]::Equals((ConvertTo-PathEntry $entry), $utilityEntry, [StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    $false
}

function Find-CommandConflict {
    param([string]$Name)
    $launcher = Join-Path $utilityEntry "$Name.cmd"
    foreach ($command in (Get-Command $Name -All -ErrorAction SilentlyContinue)) {
        if ($command.CommandType -ne 'Application' -or (ConvertTo-PathEntry $command.Source) -ne $launcher) {
            return $command.CommandType.ToString()
        }
    }

    # The current process can have an older PATH than a newly opened shell.
    $extensions = @('.ps1') + ($env:PATHEXT -split ';' | Where-Object { $_ })
    foreach ($entry in ($persistedPath -split ';')) {
        $directory = ConvertTo-PathEntry $entry
        if (-not $directory) { continue }
        foreach ($extension in $extensions) {
            # Persisted PATH can name drives PowerShell cannot resolve.
            $candidate = "$directory\$Name$extension"
            if ($candidate -ne $launcher -and [IO.File]::Exists($candidate)) { return $candidate }
        }
    }
}

function Set-ResumeUserPath {
    param([AllowEmptyString()][string]$Value)
    if ($userKey.GetValue('Path', $null, $raw) -cne $originalPath) {
        throw 'The user PATH changed during installation. Run the command again.'
    }
    $kind = if ($null -eq $originalPath) { 'ExpandString' } else { $userKey.GetValueKind('Path') }
    New-ItemProperty -LiteralPath $userEnvironment -Name Path -Value $Value -PropertyType $kind -Force | Out-Null
}

function Send-EnvironmentChange {
    try {
        if (-not ('CodexResumeEnvironment' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CodexResumeEnvironment {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr SendMessageTimeout(IntPtr window, uint message, IntPtr wParam,
        string lParam, uint flags, uint timeout, out IntPtr result);
}
'@
        }
        $result = [IntPtr]::Zero
        [void][CodexResumeEnvironment]::SendMessageTimeout([IntPtr]0xffff, 0x001a, [IntPtr]::Zero,
            'Environment', 2, 250, [ref]$result)
    } catch {
        Write-Verbose 'Windows did not receive the environment-change notification.'
    }
}

if ($PSScriptRoot.Contains(';') -or [Environment]::ExpandEnvironmentVariables($PSScriptRoot) -cne $PSScriptRoot) {
    throw 'The utility directory cannot be represented as a literal Windows PATH entry.'
}
$utilityEntry = ConvertTo-PathEntry $PSScriptRoot
if (-not $utilityEntry) { throw 'The utility directory could not be resolved.' }

$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$mutex = [Threading.Mutex]::new($false, "Local\CodexResume-Path-$sid")
$locked = $false
$userKey = $null
try {
    try { $locked = $mutex.WaitOne(10000) }
    catch [Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) { throw 'Another CodexResume installer is running. Try again shortly.' }

    $userKey = Get-Item -LiteralPath $userEnvironment
    $originalPath = $userKey.GetValue('Path', $null, $raw)
    if ($null -ne $originalPath -and $originalPath -isnot [string]) { throw 'The user PATH is not stored as a string.' }
    $userPath = [string]$originalPath
    $ownedEntry = $null
    if ([IO.File]::Exists($ownershipFile)) {
        $ownedEntry = [IO.File]::ReadAllText($ownershipFile, $utf8)
        if ($ownedEntry -ine $utilityEntry) { throw 'The installation record does not match this utility directory.' }
    }

    if ($Uninstall) {
        if (-not $ownedEntry) { Write-Host 'No user PATH entry is owned by CodexResume.'; return }
        $entries = [Collections.Generic.List[string]]::new()
        $entries.AddRange($userPath.Split(';'))
        $index = $entries.IndexOf($ownedEntry)
        if ($index -ge 0) {
            $entries.RemoveAt($index)
            Set-ResumeUserPath ($entries -join ';')
            Send-EnvironmentChange
            Write-Host 'Removed the CodexResume user PATH entry. Open a new terminal to pick up the change.'
        } else {
            Write-Host 'The recorded CodexResume entry is already absent from user PATH.'
        }
        [IO.File]::Delete($ownershipFile)
        return
    }

    foreach ($filename in 'CodexResume.ps1', 'codex-resume.cmd', 'cr.cmd') {
        if (-not [IO.File]::Exists((Join-Path $PSScriptRoot $filename))) { throw "Missing utility file: $filename" }
    }
    $machinePath = [string][Environment]::GetEnvironmentVariable('Path', 'Machine')
    $persistedPath = "$machinePath;$userPath"
    $primaryConflict = Find-CommandConflict 'codex-resume'
    $shortcutConflict = Find-CommandConflict 'cr'
    if ($primaryConflict) { throw "Cannot install codex-resume. That command name is already in use ($primaryConflict)." }
    if ($shortcutConflict) {
        Write-Warning "The optional cr shortcut conflicts with an existing command ($shortcutConflict). Use codex-resume."
    }

    if (-not (Test-PathEntry $persistedPath)) {
        $updatedPath = if ($userPath.Length) { "$userPath;$utilityEntry" } else { $utilityEntry }
        if (-not $ownedEntry) { [IO.File]::WriteAllText($ownershipFile, $utilityEntry, $utf8) }
        try { Set-ResumeUserPath $updatedPath }
        catch {
            if (-not $ownedEntry) { [IO.File]::Delete($ownershipFile) }
            throw
        }
        Send-EnvironmentChange
        Write-Host 'Added CodexResume to the user PATH.'
    } else {
        Write-Host 'The utility directory is already on the Windows PATH.'
    }
    if (-not (Test-PathEntry $env:Path)) {
        if ($shortcutConflict -and -not (Get-Command cr -ErrorAction SilentlyContinue)) {
            Write-Host 'Use a new terminal so the existing cr command retains precedence.'
        } else {
            $env:Path = if ($env:Path) { "$env:Path;$utilityEntry" } else { $utilityEntry }
        }
    }
} finally {
    if ($userKey -is [Microsoft.Win32.RegistryKey]) { $userKey.Dispose() }
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
