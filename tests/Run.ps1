[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$utilityFolder = Split-Path -LiteralPath $PSScriptRoot
$utility = Join-Path $utilityFolder 'CodexResume.ps1'
$tempParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$fixture = Join-Path $tempParent ('CodexResume-tests-' + [guid]::NewGuid().ToString('N'))
$oldCodexData = $env:CODEX_HOME
$oldProcessPath = $env:Path
$originalLocation = Get-Location
$script:assertions = 0
$utf8 = [Text.UTF8Encoding]::new($false)

function Assert-Equal {
    param($Actual, $Expected, [string]$Test)
    if ($Actual -cne $Expected) { throw "$Test`nExpected: $Expected`nActual: $Actual" }
    $script:assertions++
}

function New-Rollout {
    param([string]$Id, [string]$Cwd, [string]$FileName, [int]$Day, [switch]$DamagedPrefix, [hashtable]$Metadata = @{})
    $timestamp = "2025-01-{0:00}T12:00:00Z" -f $Day
    $path = Join-Path (Join-Path $env:CODEX_HOME 'sessions') $FileName
    $json = @{ type = 'session_meta'; timestamp = $timestamp; payload = (@{ id = $Id; cwd = $Cwd } + $Metadata) } |
        ConvertTo-Json -Compress -Depth 8
    if ($DamagedPrefix) { $json = "{broken`n$json" }
    [IO.File]::WriteAllText($path, $json + "`n", $utf8)
    [IO.File]::SetLastWriteTimeUtc($path, [datetime]::Parse($timestamp).ToUniversalTime())
}

function codex {
    param($Verb, $Id)
    if ($args.Count) { throw 'Unexpected CLI arguments.' }
    "$Verb $Id"
}

function Read-Host {
    [CmdletBinding()]
    param([string]$Prompt)
    $resumeTestAnswer
}

try {
    # The installed copy would otherwise conflict with the temporary installer fixture.
    $env:Path = ($env:Path.Split(';') | Where-Object {
        [Environment]::ExpandEnvironmentVariables($_.Trim().Trim('"')).TrimEnd('\', '/') -ine $utilityFolder
    }) -join ';'
    [void][IO.Directory]::CreateDirectory($fixture)
    $repository = Join-Path $fixture 'Repo With Spaces'
    $subfolder = Join-Path $repository 'sub folder'
    $similar = "$repository-extra"
    $outside = Join-Path $fixture 'Outside'
    $env:CODEX_HOME = Join-Path $fixture 'custom Codex home'
    $rollouts = Join-Path $env:CODEX_HOME 'sessions'
    $archive = Join-Path $env:CODEX_HOME 'archived_sessions'
    foreach ($folder in $subfolder, $similar, $outside, $rollouts, $archive) {
        [void][IO.Directory]::CreateDirectory($folder)
    }
    & git -C $repository init -q
    if ($LASTEXITCODE) { throw 'Could not initialize the temporary Git fixture.' }

    $older = [guid]::NewGuid().ToString()
    $newer = [guid]::NewGuid().ToString()
    $other = [guid]::NewGuid().ToString()
    $unscoped = [guid]::NewGuid().ToString()
    $archived = [guid]::NewGuid().ToString()
    $deleted = [guid]::NewGuid().ToString()
    $missing = [guid]::NewGuid().ToString()
    New-Rollout $older $repository 'older.jsonl' 3
    New-Rollout $older '' 'duplicate.jsonl' 5
    New-Rollout $newer ($subfolder.ToUpperInvariant().Replace('\', '/') + '/') 'newer.jsonl' 1 -DamagedPrefix
    New-Rollout $other $similar 'other.jsonl' 12
    New-Rollout $unscoped $outside 'unscoped.jsonl' 2 -Metadata @{ forked_from_id = $older; thread_source = 'future_feature' }
    New-Rollout $archived $repository 'archived-copy.jsonl' 18
    New-Rollout $deleted $repository 'deleted.jsonl' 20
    $child = [guid]::NewGuid().ToString()
    New-Rollout $child $subfolder 'spawned.jsonl' 27 -Metadata @{
        thread_source = 'subagent'; source = @{ subagent = @{ thread_spawn = @{ parent_thread_id = $newer; depth = 1 } } }
        parent_thread_id = $newer; session_id = $newer
    }
    New-Rollout $child $subfolder 'spawned-incomplete-copy.jsonl' 28
    New-Rollout ([guid]::NewGuid().ToString()) $repository 'legacy-review.jsonl' 26 -Metadata @{ source = @{ subagent = 'review' } }
    New-Rollout ([guid]::NewGuid().ToString()) $repository 'internal.jsonl' 25 -Metadata @{ source = @{ internal = 'guardian' } }
    New-Rollout ([guid]::NewGuid().ToString()) $repository 'attached.jsonl' 24 -Metadata @{ attached_thread = $true; forked_from_id = $older }
    New-Rollout '' $repository 'child-missing-id.jsonl' 29 -Metadata @{ thread_source = 'subagent'; session_id = $newer }
    $parentOnly = [guid]::NewGuid().ToString()
    New-Rollout '' $repository "rollout-2025-01-30T12-00-00-$parentOnly.jsonl" 30 -Metadata @{
        parent_thread_id = $newer; session_id = $newer
    }
    New-Rollout $parentOnly $repository 'parent-only-incomplete-copy.jsonl' 30
    New-Rollout ([guid]::NewGuid().ToString()) $repository 'legacy-string-source.jsonl' 30 -Metadata @{ source = 'subagent_review' }
    [IO.File]::WriteAllText((Join-Path $archive "rollout-2025-01-18T12-00-00-$archived.jsonl"), '')
    [IO.File]::WriteAllText((Join-Path $rollouts 'bad.jsonl'), '{bad')
    $index = Join-Path $env:CODEX_HOME 'session_index.jsonl'
    $indexRows = @(
        '{malformed'
        ('{"id":"' + $older + '","thread_name":"Same title","updated_at":"2025-01-04T12:00:00Z"}')
        ('{"id":"' + $newer + '","thread_name":"Same title","updated_at":"2025-01-10T12:00:00Z"}')
        ('{"id":"' + $newer + '","thread_name":"Stale name","updated_at":"2025-01-08T12:00:00Z"}')
        ('{"id":"' + $missing + '","thread_name":"Orphan index row","updated_at":"2025-01-25T12:00:00Z"}')
        ('{"id":"' + $deleted + '","deleted":true}')
        ('{"id":"' + $unscoped + '","thread_name":null,"updated_at":"invalid"}')
    )
    [IO.File]::WriteAllLines($index, $indexRows, $utf8)

    Set-Location -LiteralPath $repository
    Assert-Equal (& $utility -Last) "resume $newer" 'Repository filtering, activity sorting, and exact GUID launch'
    Set-Location -LiteralPath $subfolder
    Assert-Equal (& $utility -Last) "resume $newer" 'Git root and normalized subdirectory matching'
    Assert-Equal (& $utility -All -Last) "resume $other" 'All directories and similar path prefixes'
    Set-Location -LiteralPath $outside
    Assert-Equal (& $utility -Last) "resume $unscoped" 'Non-Git directory fallback keeps a standalone untitled fork'
    $noMatches = Join-Path $fixture 'No matches'
    [void][IO.Directory]::CreateDirectory($noMatches)
    Set-Location -LiteralPath $noMatches
    $emptyMatch = (& $utility -Last 6>&1) -join "`n"
    Assert-Equal ($emptyMatch -match 'No matching conversations.*[\s\S]*-All') $true 'No project match provides the all-history option'

    Set-Location -LiteralPath $repository
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        $resumeTestAnswer = '2'
        $picker = (& $utility 6>&1) -join "`n"
        Assert-Equal ([regex]::Matches($picker, 'Same title').Count) 2 'Duplicate titles and deduplicated rollout records'
        Assert-Equal ($picker -match "resume $older") $true "Numbered picker distinguishes titles by GUID ($picker)"
        $picker = (& $utility -All 6>&1) -join "`n"
        Assert-Equal ($picker -match ([regex]::Escape($similar))) $true 'All picker displays paths'
        Assert-Equal ($picker -match 'Untitled') $true 'Missing titles have a safe fallback'
        Assert-Equal ($picker -match 'Stale name|Orphan index row') $false 'Stale names and missing rollouts are ignored'
        $resumeTestAnswer = ''
        Assert-Equal ((& $utility -All 6>$null) -join '') '' 'Numbered picker cancels on empty input'
    }

    $helpText = (& $utility -Help) -join "`n"
    Assert-Equal ($helpText -match 'Usage:[\s\S]*-All[\s\S]*-Last[\s\S]*-Help') $true 'Usage text'
    [IO.File]::Move($index, "$index.hidden")
    Assert-Equal (& $utility -Last) "resume $deleted" 'Missing index falls back to rollout timestamps'
    [IO.File]::Move("$index.hidden", $index)
    $data = $env:CODEX_HOME
    $env:CODEX_HOME = Join-Path $fixture 'empty history'
    Assert-Equal ((& $utility -All -Last 6>&1) -join '') 'No local Codex conversations found.' 'Empty history'
    $env:CODEX_HOME = $data

    function Get-Command {
        [CmdletBinding()]
        param([Parameter(Position = 0)]$Name, $CommandType)
        if ($Name -eq 'codex') { return }
        Microsoft.PowerShell.Core\Get-Command @PSBoundParameters
    }
    Assert-Equal (((& $utility -Last 3>&1) -join '') -match 'Codex is unavailable') $true 'Missing Codex command'
    Remove-Item -LiteralPath Function:Get-Command
    function codex { throw 'Simulated broken npm shim' }
    Assert-Equal (((& $utility -Last 3>&1) -join '') -match 'Codex could not start') $true 'Broken Codex command'
    function codex { param($Verb, $Id); "$Verb $Id" }
    $mockCodex = Join-Path $fixture 'mock codex.cmd'
    [IO.File]::WriteAllText($mockCodex, "@echo off`r`nexit /b 23`r`n")
    Set-Alias -Name codex -Value $mockCodex
    Assert-Equal (((& $utility -Last 3>&1) -join '') -match 'code 23') $true 'Nonzero native exit status'
    Assert-Equal $LASTEXITCODE 23 'Last returns the original native exit code'
    Remove-Item -LiteralPath Alias:codex

    $kit = Join-Path $fixture 'Utility with spaces'
    [void][IO.Directory]::CreateDirectory($kit)
    foreach ($filename in 'Install.ps1', 'Uninstall.ps1', 'CodexResume.ps1', 'codex-resume.cmd', 'cr.cmd') {
        Copy-Item -LiteralPath (Join-Path $utilityFolder $filename) -Destination $kit
    }
    $install = Join-Path $kit 'Install.ps1'
    $uninstall = Join-Path $kit 'Uninstall.ps1'
    $marker = Join-Path $kit '.codex-resume-path'
    $initialUserPath = '%USERPROFILE%\Example Bin;;"C:\Example Tools\";'
    $startProcessPath = $env:Path
    $pathTest = [pscustomobject]@{ Value = $initialUserPath; Kind = 'ExpandString'; Writes = 0; FailWrite = $false }
    $pathTest | Add-Member ScriptMethod GetValue {
        param($Name, $Default, $Options)
        if ($Name -ne 'Path' -or $Options -ne 'DoNotExpandEnvironmentNames') { throw 'Unexpected PATH read.' }
        $this.Value
    }
    $pathTest | Add-Member ScriptMethod GetValueKind { $this.Kind }

    function Get-Item {
        param([string]$LiteralPath)
        if ($LiteralPath -cne 'HKCU:\Environment') { throw 'Unexpected registry key.' }
        $pathTest
    }
    function New-ItemProperty {
        param($LiteralPath, $Name, $Value, $PropertyType, [switch]$Force)
        if ($LiteralPath -cne 'HKCU:\Environment' -or $Name -cne 'Path') { throw 'Unexpected registry write.' }
        if ($pathTest.FailWrite) { throw 'Simulated registry write failure.' }
        $pathTest.Value = $Value
        $pathTest.Kind = $PropertyType
        $pathTest.Writes++
    }
    function Add-Type { throw 'Windows notification suppressed in fixture tests.' }

    function codex-resume { 'unrelated primary' }
    $conflict = try { & $install 6>$null; '' } catch { $_.Exception.Message }
    Assert-Equal ($conflict -match 'already in use') $true 'Primary command conflict blocks installation'
    Assert-Equal $pathTest.Writes 0 'Primary conflict keeps user PATH unchanged'
    Assert-Equal $env:Path $startProcessPath 'Primary conflict keeps process PATH unchanged'
    Remove-Item -LiteralPath Function:codex-resume

    $usedDrives = @((Get-PSDrive).Name) + @([IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name.Substring(0, 1) })
    $missingDrive = 90..68 | ForEach-Object { [string][char]$_ } |
        Where-Object { $_ -notin $usedDrives } | Select-Object -First 1
    if (-not $missingDrive) { throw 'No unused drive letter is available for the PATH fixture.' }
    $missingDirectory = Join-Path $fixture 'Missing Commands'
    $invalidEntries = "${missingDrive}:\Stale Tools;$missingDirectory;;   ;C:\Invalid<Path"
    $machinePathBefore = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $userPathBefore = [Environment]::GetEnvironmentVariable('Path', 'User')
    $initialUserPath = "$invalidEntries;$initialUserPath"
    $startProcessPath = "$invalidEntries;$startProcessPath"
    $env:Path = $startProcessPath

    $conflictFolder = Join-Path $fixture 'Existing Commands'
    [void][IO.Directory]::CreateDirectory($conflictFolder)
    $oldPrimary = Join-Path $conflictFolder 'codex-resume.cmd'
    [IO.File]::WriteAllText($oldPrimary, '@echo existing command')
    $pathTest.Value = "$initialUserPath;$conflictFolder"
    $conflict = try { & $install 6>$null; '' } catch { $_.Exception.Message }
    Assert-Equal ($conflict -match 'already in use') $true 'Invalid persisted PATH entries are skipped before finding a valid primary conflict'
    Assert-Equal $env:Path $startProcessPath 'Conflict discovery preserves invalid entries in process PATH'
    Assert-Equal $pathTest.Value "$initialUserPath;$conflictFolder" 'Conflict discovery preserves invalid entries in user PATH'
    Assert-Equal ([IO.File]::ReadAllText($oldPrimary)) '@echo existing command' 'Existing command stays intact'
    [IO.File]::Delete($oldPrimary)
    $pathTest.Value = $initialUserPath

    Set-Alias -Name cr -Value Get-Date
    $registration = (& $install 3>&1 6>&1) -join "`n"
    Assert-Equal ($registration -match 'optional cr') $true 'Optional alias conflict is reported'
    Assert-Equal (Get-Alias cr).Definition 'Get-Date' 'Optional alias stays intact'
    Assert-Equal $pathTest.Value "$initialUserPath;$kit" 'Installation appends and preserves raw user PATH entries'
    Assert-Equal $pathTest.Kind 'ExpandString' 'Expandable PATH type is preserved'
    Assert-Equal $env:Path "$startProcessPath;$kit" 'Appending to the process PATH preserves an existing shortcut alias'
    Assert-Equal ([IO.File]::ReadAllText($marker)) $kit 'New user PATH entry is recorded'
    Remove-Item -LiteralPath Alias:cr

    $env:Path = $startProcessPath
    & $install 6>$null
    Assert-Equal $pathTest.Writes 1 'Repeated installation does not rewrite user PATH'
    Assert-Equal $env:Path "$startProcessPath;$kit" 'Installation updates process PATH by appending the utility'
    & $install 6>$null
    Assert-Equal $env:Path "$startProcessPath;$kit" 'Repeated installation keeps one process entry'

    $unrelated = 'C:\Added After Installation'
    $pathTest.Value += ";$unrelated"
    & $uninstall 6>$null
    Assert-Equal $pathTest.Value "$initialUserPath;$unrelated" 'Uninstall removes only the recorded entry'
    Assert-Equal ([Environment]::GetEnvironmentVariable('Path', 'Machine')) $machinePathBefore 'Stale PATH fixture leaves the real Machine PATH unchanged'
    Assert-Equal ([Environment]::GetEnvironmentVariable('Path', 'User')) $userPathBefore 'Stale PATH fixture leaves the real User PATH unchanged'
    Assert-Equal ([IO.File]::Exists($marker)) $false 'Uninstall clears ownership'
    & $uninstall 6>$null
    Assert-Equal $pathTest.Writes 2 'Repeated uninstall avoids a registry write'

    [IO.File]::WriteAllText((Join-Path $conflictFolder 'cr.cmd'), '@echo existing shortcut')
    $pathTest.Value = "$initialUserPath;$conflictFolder"
    $env:Path = $startProcessPath
    $registration = (& $install 3>&1 6>&1) -join "`n"
    Assert-Equal ($registration -match 'optional cr') $true 'A persisted shortcut conflict allows primary installation'
    Assert-Equal $env:Path $startProcessPath 'A stale process PATH cannot shadow the persisted shortcut'
    Assert-Equal $pathTest.Value "$initialUserPath;$conflictFolder;$kit" 'The persisted shortcut stays earlier in PATH'
    & $uninstall 6>$null

    $equivalent = $kit.ToUpperInvariant() + '\'
    $env:Path = "$startProcessPath;$equivalent"
    $pathTest.Value = "$initialUserPath;`"$equivalent`""
    & $install 6>$null
    Assert-Equal ([IO.File]::Exists($marker)) $false 'Equivalent preexisting entries are never claimed'
    Assert-Equal $env:Path "$startProcessPath;$equivalent" 'Equivalent process entry is deduplicated'
    & $uninstall 6>$null
    Assert-Equal $pathTest.Value "$initialUserPath;`"$equivalent`"" 'Uninstall preserves a preexisting entry'

    $pathTest.Value = $initialUserPath
    $pathTest.FailWrite = $true
    $failure = try { & $install 6>$null; '' } catch { $_.Exception.Message }
    Assert-Equal ($failure -match 'Simulated registry write failure') $true 'Failed install reports the write error'
    Assert-Equal ([IO.File]::Exists($marker)) $false 'Failed write does not leave an ownership record'
    $pathTest.FailWrite = $false
    $env:Path = $startProcessPath

    $cliFolder = Join-Path $fixture 'Mock Codex Bin'
    [void][IO.Directory]::CreateDirectory($cliFolder)
    $mockCli = @'
param($Verb, $Guid)
"resume=$Verb id=$Guid cwd=$((Get-Location).Path) edition=$($PSVersionTable.PSEdition)"
exit 23
'@
    [IO.File]::WriteAllText((Join-Path $cliFolder 'codex.ps1'), $mockCli, $utf8)
    $gitDirectory = Split-Path -LiteralPath (Get-Command git -CommandType Application | Select-Object -First 1).Source
    $pwshDirectory = Split-Path -LiteralPath (Get-Command pwsh.exe -CommandType Application | Select-Object -First 1).Source
    [IO.File]::WriteAllText((Join-Path $subfolder 'pwsh.exe'), 'Untrusted working-directory executable')
    foreach ($launcherFixture in @(
        @{ Name = 'codex-resume.cmd'; Edition = 'Core'; ExtraPath = ";$pwshDirectory"; Args = '-Last'; Id = $newer },
        @{ Name = 'cr.cmd'; Edition = 'Desktop'; ExtraPath = ''; Args = '-All -Last'; Id = $other },
        @{ Name = 'cr.cmd'; Edition = 'Core'; ExtraPath = ";$pwshDirectory"; Args = '-Help'; Id = $null }
    )) {
        $launcher = Join-Path $kit $launcherFixture.Name
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
        $start.Arguments = "/d /c `"`"$launcher`" $($launcherFixture.Args)`""
        $start.WorkingDirectory = $subfolder
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $start.EnvironmentVariables['Path'] = "$cliFolder;$gitDirectory$($launcherFixture.ExtraPath)"
        $child = [Diagnostics.Process]::Start($start)
        try {
            $output = $child.StandardOutput.ReadToEnd()
            $child.WaitForExit()
            if ($launcherFixture.Id) {
                Assert-Equal $child.ExitCode 23 "$($launcherFixture.Name) preserves the Codex exit code"
                $expected = "resume=resume id=$($launcherFixture.Id) cwd=$subfolder edition=$($launcherFixture.Edition)"
                Assert-Equal $output.Contains($expected) $true "$($launcherFixture.Name) forwards arguments from a path with spaces and preserves the working directory and PowerShell choice"
            } else {
                Assert-Equal $child.ExitCode 0 'Launcher help exits successfully'
                Assert-Equal ($output -match 'Usage: codex-resume') $true 'Launcher forwards Help'
            }
        } finally { $child.Dispose() }
    }
    $tokens = $null
    $parseErrors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($utility, [ref]$tokens, [ref]$parseErrors)
    foreach ($definition in $ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] }) {
        . ([scriptblock]::Create($definition.Extent.Text))
    }
    $now = [datetime]::new(2025, 1, 15, 15, 30, 0, [DateTimeKind]::Local)
    Assert-Equal (Format-ResumeAge $now $now) 'Just now' 'Recent activity'
    Assert-Equal (Format-ResumeAge $now.AddMinutes(-5) $now) '5 min ago' 'Minute formatting'
    Assert-Equal (Format-ResumeAge $now.AddHours(-2) $now) '2 hours ago' 'Hour formatting'
    Assert-Equal (Format-ResumeAge $now.AddDays(-1) $now) 'Yesterday' 'Previous calendar day'
    Assert-Equal (Format-ResumeAge $now.AddDays(-3) $now) '3 days ago' 'Day formatting'
    Assert-Equal (Format-ResumeAge $now.AddDays(-10) $now) 'Jan 5' 'Older activity uses an abbreviated date'
    $esc = [char]27
    $ellipsis = [char]0x2026
    Assert-Equal (Limit-ResumeLine 'abcdefgh' 5) "abcd$ellipsis" 'Long titles clip with an ellipsis'
    Assert-Equal (Limit-ResumeLine 'abcdefgh' 5 -KeepEnd) "${ellipsis}efgh" 'Long paths retain their suffix'
    $item = [pscustomobject]@{
        Id = $newer
        Title = "Fix cache ${esc}[2J `n" + ('a' * 80)
        Directory = 'C:\' + ('directory\' * 12) + 'cache-repo'
        Updated = $now.AddMinutes(-5)
    }
    $palette = Get-ResumePalette
    $frame = @(Format-ResumeFrame @($item) 42 0 10 0 80 11 $true 'All local sessions' 'cache' $palette $now)
    $plain = @(Format-ResumeFrame @($item) 42 0 10 0 80 11 $true 'All local sessions' 'cache' @{} $now)
    $narrow = @(Format-ResumeFrame @($item) 1 0 3 0 22 7 $true 'All local sessions' '' @{} $now)
    Assert-Equal ($frame[4].Contains($palette.Selection + $palette.Selected + '> ')) $true 'Selected row has a styled marker'
    Assert-Equal ([regex]::Matches($frame[4], [regex]::Escape($palette.SelectedMatch + 'cache')).Count) 2 'Visible title and path matches are highlighted'
    Assert-Equal (($plain -join '').Contains([string]$esc)) $false 'Plain frame strips controls and emits no styles'
    Assert-Equal ($plain[4] -match 'cache-repo.*5 min ago') $true 'Wide frame shows path and relative activity'
    Assert-Equal ($plain[-1] -match '1 of 1 / 42 total') $true 'Filtered range reports total history'
    Assert-Equal (($narrow -join '') -match 'Directory|Updated|cache-repo') $false 'Narrow layout hides secondary columns'
    Assert-Equal @($narrow | Where-Object { $Host.UI.RawUI.LengthInBufferCells($_) -gt 22 }).Count 0 'Narrow frame cannot wrap'
    Assert-Equal ($narrow[4].StartsWith('> ')) $true 'Narrow plain frame keeps the selection marker'
    $spaced = @(Format-ResumeFrame @($item, $item) 6 0 2 0 80 12 $true 'All local sessions' '' @{} $now)
    Assert-Equal ($spaced[-1] -match '^1-2 of 2 / 6 total') $true 'Paging uses an ASCII hyphen'
    Assert-Equal (($spaced[2] -eq '') -and ($spaced[4] -eq '') -and ($spaced[-2] -eq '')) $true 'Tall frame spaces sections without consuming a conversation row'
    Assert-Equal $palette.Title "${esc}[39m" 'Unselected titles use the terminal foreground'
    Assert-Equal $palette.Path "${esc}[90m" 'Directory paths use muted gray'
    $repoScope = $false
    $scopeRoot = ConvertTo-ResumePath (Get-ResumeRoot $subfolder ([ref]$repoScope))
    Assert-Equal (Get-ResumeScopeLabel $false $scopeRoot $repoScope) 'Current repository  /  Repo With Spaces' 'Repository scope uses the Git root name'
    $repoScope = $false
    $scopeRoot = ConvertTo-ResumePath (Get-ResumeRoot $outside ([ref]$repoScope))
    Assert-Equal (Get-ResumeScopeLabel $false $scopeRoot $repoScope) 'Current directory  /  Outside' 'Non-Git scope uses the current directory name'
    $unicodeRoot = Join-Path $fixture ('Sample ' + [char]0x6f22)
    $unicodeChild = Join-Path $unicodeRoot 'subfolder'
    [void][IO.Directory]::CreateDirectory($unicodeChild)
    & git -C $unicodeRoot init -q
    if ($LASTEXITCODE) { throw 'Could not initialize the Unicode Git fixture.' }
    $originalEncoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(437)
        Assert-Equal (ConvertTo-ResumePath (Get-ResumeRoot $unicodeChild)) ($unicodeRoot + '\') 'Git root stays Unicode on a legacy console code page'
    } finally {
        [Console]::OutputEncoding = $originalEncoding
    }
    $fullPathItem = [pscustomobject]@{ Title = 'Sample'; Directory = 'C:\src\nested\sample'; Updated = $now }
    $wide = @(Format-ResumeFrame @($fullPathItem) 1 0 1 0 100 11 $true 'All local sessions' '' @{} $now)
    Assert-Equal ($wide[4] -match [regex]::Escape($fullPathItem.Directory)) $true 'Directory column includes full paths when they fit'
    "Passed $script:assertions assertions on PowerShell $($PSVersionTable.PSVersion)."
} finally {
    Set-Location -LiteralPath $originalLocation.Path
    $env:CODEX_HOME = $oldCodexData
    $env:Path = $oldProcessPath
    $resolvedFixture = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($resolvedFixture) -eq $tempParent -and
        [IO.Path]::GetFileName($resolvedFixture) -match '^CodexResume-tests-[a-f0-9]{32}$' -and
        [IO.Directory]::Exists($resolvedFixture)) {
        [IO.Directory]::Delete($resolvedFixture, $true)
    }
}
