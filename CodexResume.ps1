[CmdletBinding()]
param(
    [switch]$All,
    [switch]$Last,
    [switch]$Help
)

Set-StrictMode -Off

function ConvertTo-ResumePath {
    param([string]$Path)
    if ($Path -notmatch '^(?:[a-z]:[\\/]|[\\/]{2})') { return }
    try { [IO.Path]::GetFullPath($Path.Replace('/', '\')).TrimEnd('\') + '\' }
    catch { return }
}

function Get-ResumeRoot {
    param([string]$Directory, [ref]$IsRepository)
    $git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($git) {
        $gitProcess = $null
        try {
            $start = [Diagnostics.ProcessStartInfo]::new()
            $start.FileName = $git.Source
            $start.WorkingDirectory = $Directory
            $start.Arguments = 'rev-parse --show-toplevel'
            $start.UseShellExecute = $false
            $start.CreateNoWindow = $true
            $start.RedirectStandardOutput = $true
            $start.RedirectStandardError = $true
            $start.StandardOutputEncoding = [Text.Encoding]::UTF8
            $gitProcess = [Diagnostics.Process]::Start($start)
            $gitError = $gitProcess.StandardError.ReadToEndAsync()
            $gitRoot = $gitProcess.StandardOutput.ReadToEnd().TrimEnd("`r", "`n")
            $gitProcess.WaitForExit()
            $null = $gitError.GetAwaiter().GetResult()
            if ($gitProcess.ExitCode -eq 0 -and $gitRoot) {
                if ($IsRepository) { $IsRepository.Value = $true }
                return $gitRoot
            }
        } catch {
            Write-Verbose 'Git root lookup failed. Using the current directory.'
        } finally {
            if ($gitProcess) { $gitProcess.Dispose() }
        }
    }
    $Directory
}

function ConvertTo-ResumeId {
    param([string]$Value)
    $id = [guid]::Empty
    if ([guid]::TryParseExact($Value, 'D', [ref]$id) -and $id -ne [guid]::Empty) {
        $id.ToString()
    }
}

function ConvertTo-ResumeDate {
    param($Value)
    if ($Value -is [datetimeoffset]) { return $Value.UtcDateTime }
    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    $date = [datetimeoffset]::MinValue
    if ([datetimeoffset]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$date)) {
        return $date.UtcDateTime
    }
    [datetime]::MinValue
}

function ConvertTo-ResumeJson {
    param([string]$Line)
    try { ConvertFrom-Json -InputObject $Line -ErrorAction Stop }
    catch { return }
}

function Read-ResumeMetadata {
    param([IO.FileInfo]$File)
    try {
        $stream = $File.Open([IO.FileMode]::Open, [IO.FileAccess]::Read,
            ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $reader = New-Object IO.StreamReader($stream)
            for ($lineNumber = 0; $lineNumber -lt 16 -and -not $reader.EndOfStream; $lineNumber++) {
                $line = $reader.ReadLine()
                if ($line -match '"type"\s*:\s*"session_meta"') {
                    $record = ConvertTo-ResumeJson $line
                    if ($record.type -eq 'session_meta' -and $record.payload) { return $record }
                }
            }
        } finally {
            if ($reader) { $reader.Dispose() }
            $stream.Dispose()
        }
    } catch {
        Write-Verbose 'A rollout disappeared or could not be read.'
    }
}

function Get-ResumeRolloutId {
    param([IO.FileInfo]$File)
    if ($File.BaseName -match '^rollout-.*-([a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})$') {
        ConvertTo-ResumeId $Matches[1]
    }
}

function Test-ResumeChild {
    param($Metadata)
    $source = $Metadata.source
    ($source -is [string] -and $source -match '^(?:subagent(?:_review|_compact|_memory_consolidation|_thread_spawn_[a-f0-9-]{36}_d\d+)?|internal(?:_guardian|_memory_consolidation)?)$') -or
        ($source -is [pscustomobject] -and ($source.PSObject.Properties['subagent'] -or $source.PSObject.Properties['internal'])) -or
        ($Metadata.thread_source -is [string] -and $Metadata.thread_source -in 'subagent', 'guardian_review', 'memory_consolidation') -or
        ($Metadata.attached_thread -is [bool] -and $Metadata.attached_thread) -or
        [bool](ConvertTo-ResumeId $Metadata.parent_thread_id)
}

function Get-ResumeSessions {
    param([string]$Directory)
    $archived = @{}
    Get-ChildItem -LiteralPath (Join-Path $Directory 'archived_sessions') -Filter '*.jsonl' -File -Recurse -ErrorAction SilentlyContinue |
        ForEach-Object {
            $id = Get-ResumeRolloutId $_
            if (-not $id) { $id = ConvertTo-ResumeId (Read-ResumeMetadata $_).payload.id }
            if ($id) { $archived[$id] = $true }
        }

    $sessions = @{}
    Get-ChildItem -LiteralPath (Join-Path $Directory 'sessions') -Filter '*.jsonl' -File -Recurse -ErrorAction SilentlyContinue |
        ForEach-Object {
            $file = $_
            $record = Read-ResumeMetadata $file
            $meta = $record.payload
            $id = ConvertTo-ResumeId $meta.id
            if (Test-ResumeChild $meta) {
                # A child's session_id may identify the root. Only exclude the child's own ID.
                if (-not $id) { $id = Get-ResumeRolloutId $file }
                if ($id) { $archived[$id] = $true }
                return
            }
            if (-not $id) { $id = ConvertTo-ResumeId $meta.session_id }
            if (-not $id) { $id = Get-ResumeRolloutId $file }
            if (-not $id) { return }
            if ($meta.archived -eq $true -or $meta.deleted -eq $true -or $meta.archived_at -or $meta.deleted_at) {
                $archived[$id] = $true
                return
            }
            $activity = $file.LastWriteTimeUtc
            foreach ($value in $record.timestamp, $meta.timestamp) {
                $date = ConvertTo-ResumeDate $value
                if ($date -gt $activity) { $activity = $date }
            }
            $cwd = ConvertTo-ResumePath $meta.cwd
            $previous = $sessions[$id]
            if (-not $previous) {
                $sessions[$id] = [pscustomobject]@{
                    Id = $id
                    Title = $null
                    TitleDate = [datetime]::MinValue
                    Directory = $cwd
                    Updated = $activity
                    DirectoryDate = $activity
                }
                $previous = $sessions[$id]
            }
            if ($cwd -and (-not $previous.Directory -or $activity -gt $previous.DirectoryDate)) {
                $previous.Directory = $cwd
                $previous.DirectoryDate = $activity
            }
            if ($activity -gt $previous.Updated) { $previous.Updated = $activity }
            if ($meta.title -is [string] -and $meta.title.Trim() -and $activity -ge $previous.TitleDate) {
                $previous.Title = $meta.title
                $previous.TitleDate = $activity
            }
        }

    $index = Join-Path $Directory 'session_index.jsonl'
    Get-Content -LiteralPath $index -Encoding UTF8 -ErrorAction SilentlyContinue | ForEach-Object {
        $entry = ConvertTo-ResumeJson $_
        $id = ConvertTo-ResumeId $entry.id
        if (-not $id -or -not $sessions.ContainsKey($id)) { return }
        if ($entry.archived -eq $true -or $entry.deleted -eq $true -or $entry.archived_at -or $entry.deleted_at) {
            $archived[$id] = $true
            return
        }
        $session = $sessions[$id]
        $activity = ConvertTo-ResumeDate $entry.updated_at
        if ($activity -gt $session.Updated) { $session.Updated = $activity }
        if (-not $session.Directory) { $session.Directory = ConvertTo-ResumePath $entry.cwd }
        $title = $entry.thread_name
        if ($title -is [string] -and $title.Trim() -and (-not $session.Title -or $activity -ge $session.TitleDate)) {
            $session.Title = $title
            $session.TitleDate = $activity
        }
    }

    $sessions.Values | Where-Object { -not $archived.ContainsKey($_.Id) } | ForEach-Object {
        if ($_.Title) { $_.Title = ConvertTo-ResumeText $_.Title }
        if (-not $_.Title) { $_.Title = "Untitled ($($_.Id.Substring(0, 8)))" }
        $_
    } | Sort-Object -Property @{ Expression = 'Updated'; Descending = $true }, Id
}

function ConvertTo-ResumeText {
    param([string]$Value)
    ($Value -replace '[\p{Cc}\u061C\u200E\u200F\u2028-\u202E\u2066-\u2069]', ' ').Trim()
}

function Format-ResumeAge {
    param([datetime]$Updated, [datetime]$Now = [datetime]::Now)
    $local = $Updated.ToLocalTime()
    $elapsed = $Now.ToUniversalTime() - $Updated.ToUniversalTime()
    if ($elapsed.TotalMinutes -lt 1) { return 'Just now' }
    if ($elapsed.TotalHours -lt 1) { return ('{0} min ago' -f [Math]::Floor($elapsed.TotalMinutes)) }
    $days = ($Now.Date - $local.Date).Days
    if ($days -eq 0) {
        if ($elapsed.TotalHours -lt 2) { return '1 hour ago' }
        return ('{0} hours ago' -f [Math]::Floor($elapsed.TotalHours))
    }
    if ($days -eq 1) { return 'Yesterday' }
    if ($days -lt 7) { return "$days days ago" }
    if ($local.Year -eq $Now.Year) { return $local.ToString('MMM d', [Globalization.CultureInfo]::InvariantCulture) }
    $local.ToString('MMM d yyyy', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-ResumeTitle {
    param($Session)
    $title = ConvertTo-ResumeText $Session.Title
    if (-not $title -or ($Session.Id -and $title -ceq "Untitled ($($Session.Id.Substring(0, 8)))")) { return 'Untitled' }
    $title
}

function Get-ResumeDisplayPath {
    param($Session)
    $directory = ConvertTo-ResumeText $Session.Directory
    if ($directory) { return $directory }
    'Unknown directory'
}

function Get-ResumeScopeLabel {
    param([bool]$ShowPath, [string]$Root, [bool]$IsRepository)
    $scope = if ($ShowPath) { 'All local sessions' }
             elseif ($IsRepository) { 'Current repository' }
             else { 'Current directory' }
    if ($Root) {
        $name = [IO.Path]::GetFileName($Root.TrimEnd('\'))
        if (-not $name) { $name = $Root }
        $scope += '  /  ' + (ConvertTo-ResumeText $name)
    }
    $scope
}

function Limit-ResumeLine {
    param([string]$Line, [int]$Width, [switch]$KeepEnd)
    if ($Width -le 0) { return '' }
    $rawUI = $Host.UI.RawUI
    if ($rawUI.LengthInBufferCells($Line) -le $Width) { return $Line }
    $ellipsis = [string][char]0x2026
    $budget = $Width - $rawUI.LengthInBufferCells($ellipsis)
    if ($budget -le 0) { return $ellipsis }
    $elements = [Globalization.StringInfo]::ParseCombiningCharacters($Line)
    for ($count = [Math]::Min($budget, $elements.Length - 1); $count -gt 0; $count--) {
        $part = if ($KeepEnd) { $Line.Substring($elements[$elements.Length - $count]) } else { $Line.Substring(0, $elements[$count]) }
        if ($rawUI.LengthInBufferCells($part) -le $budget) {
            if ($KeepEnd) { return $ellipsis + $part }
            return $part + $ellipsis
        }
    }
    $ellipsis
}

function Get-ResumePalette {
    $esc = [char]27
    @{
        Reset = "$esc[0m"; Header = "$esc[1;39m"; Title = "$esc[39m"; Path = "$esc[90m"
        Muted = "$esc[39m"; Match = "$esc[1;4;33m"; Key = "$esc[1;39m"
        Selected = "$esc[1;96m"; SelectedPath = "$esc[22;38;5;250m"; SelectedMuted = "$esc[22;97m"
        SelectedMatch = "$esc[1;4;93m"; Selection = "$esc[48;5;238m"
        Error = "$esc[31m"
    }
}

function Test-ResumeConsole {
    $Host.Name -eq 'ConsoleHost' -and $Host.UI.SupportsVirtualTerminal -and
        -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected
}

function Write-ResumeFailure {
    param([string]$Message)
    if (-not $env:NO_COLOR -and (Test-ResumeConsole)) {
        $palette = Get-ResumePalette
        $Message = $palette.Error + $Message + $palette.Reset
    }
    Write-Warning $Message
}

function Format-ResumeCell {
    param([string]$Text, [int]$Width, [string]$Style, [string]$Query,
        [string]$MatchStyle, [string]$Reset, [switch]$KeepEnd)
    $clipped = Limit-ResumeLine $Text $Width -KeepEnd:$KeepEnd
    $padding = ' ' * [Math]::Max(0, $Width - $Host.UI.RawUI.LengthInBufferCells($clipped))
    if (-not $Style) { return $clipped + $padding }
    if ($Query) {
        $clipped = [regex]::Replace($clipped, [regex]::Escape($Query), {
            param($match)
            $MatchStyle + $match.Value + $Reset + $Style
        }, [Text.RegularExpressions.RegexOptions]'IgnoreCase,CultureInvariant')
    }
    $Style + $clipped + $padding + $Reset
}

function Format-ResumeFrame {
    param([array]$Results, [int]$Total, [int]$First, [int]$Visible, [int]$Selected, [int]$Width,
        [int]$Height, [bool]$ShowPath, [string]$Scope, [string]$Query, [hashtable]$Palette,
        [datetime]$Now = [datetime]::Now)
    $ageWidth = if ($Width -ge 40) { 15 } else { 0 }
    $pathWidth = if ($ShowPath -and $Width -ge 66) { [int][Math]::Floor($Width * 0.34) } else { 0 }
    $titleWidth = $Width - 2 - $ageWidth - $pathWidth
    $end = [Math]::Min($First + $Visible, $Results.Count)
    if ($Height -ge 4) { $Palette.Header + (Limit-ResumeLine 'Codex Resume' $Width) + $Palette.Reset }
    if ($Height -ge 7) { $Palette.Muted + (Limit-ResumeLine $Scope $Width) + $Palette.Reset }
    $spaced = $Height -ge 12
    if ($spaced) { '' }
    $search = ConvertTo-ResumeText $Query
    if (-not $Query) { $search = 'type to filter' }
    if ($Width -lt 11) { (Limit-ResumeLine ('/ ' + $search) $Width -KeepEnd) }
    else {
        $Palette.Key + 'Search  ' + $Palette.Reset +
            $Palette.Muted + (Limit-ResumeLine $search ($Width - 8) -KeepEnd) + $Palette.Reset
    }
    if ($spaced) { '' }
    if ($Height -ge 6) {
        $heading = '  ' + (Format-ResumeCell 'Conversation' $titleWidth '')
        if ($pathWidth) { $heading += Format-ResumeCell '  Directory' $pathWidth '' }
        if ($ageWidth) { $heading += Format-ResumeCell '  Updated' $ageWidth '' }
        $Palette.Key + $heading + $Palette.Reset
    }
    if (-not $Results.Count) { $Palette.Muted + (Limit-ResumeLine '  No matches' $Width) + $Palette.Reset }
    for ($i = $First; $i -lt $end; $i++) {
        $item = $Results[$i]
        $indicator = '  '
        $base = ''
        $titleStyle = $Palette.Title
        $pathStyle = $Palette.Path
        $ageStyle = $Palette.Muted
        $matchStyle = $Palette.Match
        if ($i -eq $Selected) {
            $indicator = '> '
            $base = $Palette.Selection
            $titleStyle = $Palette.Selected
            $pathStyle = $Palette.SelectedPath
            $ageStyle = $Palette.SelectedMuted
            $matchStyle = $Palette.SelectedMatch
        }
        $line = $base + $titleStyle + $indicator + $Palette.Reset
        $line += Format-ResumeCell (Get-ResumeTitle $item) $titleWidth ($base + $titleStyle) $Query $matchStyle ($Palette.Reset)
        if ($pathWidth) {
            $path = Get-ResumeDisplayPath $item
            $line += $base + '  ' + (Format-ResumeCell $path ($pathWidth - 2) ($base + $pathStyle) ($Query.Replace('/', '\')) $matchStyle ($Palette.Reset) -KeepEnd)
        }
        if ($ageWidth) {
            $line += Format-ResumeCell ('  ' + (Format-ResumeAge $item.Updated $Now)) $ageWidth ($base + $ageStyle) '' '' ($Palette.Reset)
        }
        $line
    }
    if ($Height -ge 4) {
        if ($spaced) { '' }
        $range = '0 matches'
        if ($Results.Count) {
            $start = $First + 1
            $range = "$start of $($Results.Count)"
            if ($end -gt $start) { $range = "$start-$end of $($Results.Count)" }
        }
        if ($Results.Count -ne $Total) { $range += " / $Total total" }
        $footer = 'Up/Down move   PgUp/PgDn page   Enter resume   Esc cancel'
        if ($range.Length + $footer.Length + 3 -gt $Width) { $footer = 'Up/Down   Enter   Esc' }
        if ($range.Length + $footer.Length + 3 -le $Width) {
            $keys = [regex]::Replace($footer, 'Up/Down|PgUp/PgDn|Enter|Esc', {
                param($match)
                $Palette.Key + $match.Value + $Palette.Reset + $Palette.Muted
            })
            $Palette.Muted + $range + '   ' + $keys + $Palette.Reset
        } else { $Palette.Muted + (Limit-ResumeLine $range $Width) + $Palette.Reset }
    }
}

function Select-ResumeConsole {
    param([array]$Sessions, [bool]$ShowPath, [string]$Scope)
    $escape = [char]27
    $palette = @{}
    if (-not $env:NO_COLOR) { $palette = Get-ResumePalette }
    $query = ''
    $matchesFound = $Sessions
    $selected = 0
    $first = 0
    $lastWidth = 0
    $lastHeight = 0
    $redraw = $true
    $searching = $false
    $originalCursor = $null
    try { $originalCursor = [Console]::CursorVisible } catch {}
    try {
        [Console]::Write("${escape}[?1049h")
        if ($null -ne $originalCursor) { [Console]::CursorVisible = $false }
        while ($true) {
            $width = [Math]::Max(3, [Console]::WindowWidth - 1)
            $height = [Math]::Max(2, [Console]::WindowHeight)
            $resized = $width -ne $lastWidth -or $height -ne $lastHeight
            if ($resized -or ($redraw -and -not [Console]::KeyAvailable)) {
                $lastWidth = $width
                $lastHeight = $height
                $spaced = $height -ge 12
                $searchRow = 1 + [int]($height -ge 4) + [int]($height -ge 7) + [int]$spaced
                $reserved = $searchRow + [int]($height -ge 4) + [int]($height -ge 6) + 2 * [int]$spaced
                $visible = $height - $reserved
                $first = [Math]::Max(0, [Math]::Min($first, $matchesFound.Count - $visible))
                if ($selected -lt $first) { $first = $selected }
                if ($selected -ge $first + $visible) { $first = $selected - $visible + 1 }
                $lines = @(Format-ResumeFrame $matchesFound $Sessions.Count $first $visible $selected $width $height $ShowPath $Scope $query $palette)
                $frame = "${escape}[H" + ($lines -join "${escape}[K`r`n") + "${escape}[K${escape}[J"
                if ($searching) {
                    $searchLine = $lines[$searchRow - 1] -replace "${escape}\[[\d;]*m", ''
                    $column = 1 + $Host.UI.RawUI.LengthInBufferCells($searchLine)
                    if (-not $query) { $column = if ($width -lt 11) { 3 } else { 9 } }
                    $frame += "${escape}[${searchRow};${column}H"
                }
                [Console]::Write($frame)
                if ($null -ne $originalCursor -and [Console]::CursorVisible -ne $searching) {
                    [Console]::CursorVisible = $searching
                }
                $redraw = $false
            }
            if (-not [Console]::KeyAvailable) { Start-Sleep -Milliseconds 50; continue }

            $key = [Console]::ReadKey($true)
            $previousSelection = $selected
            $previousQuery = $query
            $previousFocus = $searching
            switch ($key.Key) {
                Escape { return }
                Enter { if ($matchesFound.Count) { return $matchesFound[$selected] } }
                UpArrow { $searching = $false; $selected = [Math]::Max(0, $selected - 1) }
                DownArrow { $searching = $false; $selected = [Math]::Max(0, [Math]::Min($matchesFound.Count - 1, $selected + 1)) }
                PageUp { $searching = $false; $selected = [Math]::Max(0, $selected - $visible) }
                PageDown { $searching = $false; $selected = [Math]::Max(0, [Math]::Min($matchesFound.Count - 1, $selected + $visible)) }
                Backspace {
                    $searching = $true
                    if ($query.Length) {
                        $length = $query.Length - 1
                        if ($length -gt 0 -and [char]::IsSurrogatePair($query, $length - 1)) { $length-- }
                        $query = $query.Substring(0, $length)
                    }
                }
                default { if (-not [char]::IsControl($key.KeyChar)) { $searching = $true; $query += $key.KeyChar } }
            }
            if ($query -cne $previousQuery) {
                $matchesFound = @($Sessions | Where-Object {
                    $_.Title.IndexOf($query, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                    ([string]$_.Directory).IndexOf($query.Replace('/', '\'), [StringComparison]::OrdinalIgnoreCase) -ge 0
                })
                $selected = $first = 0
            }
            $redraw = $redraw -or $query -cne $previousQuery -or $selected -ne $previousSelection -or $searching -ne $previousFocus
        }
    } finally {
        try { [Console]::Write("${escape}[0m${escape}[?1049l") }
        finally { if ($null -ne $originalCursor) { [Console]::CursorVisible = $originalCursor } }
    }
}

function Select-ResumeNumber {
    param([array]$Sessions, [bool]$ShowPath, [string]$Scope)
    $pageSize = 15
    $first = 0
    Write-Host 'Codex Resume'
    Write-Host $Scope
    while ($true) {
        $end = [Math]::Min($first + $pageSize, $Sessions.Count)
        $now = [datetime]::Now
        Write-Host ('{0}-{1} of {2}' -f ($first + 1), $end, $Sessions.Count)
        for ($i = $first; $i -lt $end; $i++) {
            $session = $Sessions[$i]
            $label = '{0,4}. {1}  ({2})' -f ($i + 1), (Get-ResumeTitle $session), (Format-ResumeAge $session.Updated $now)
            if ($ShowPath) { $label += '  |  ' + (Get-ResumeDisplayPath $session) }
            Write-Host $label
        }
        try { $choice = Read-Host "Conversation number (n/p for next/previous page, Enter to cancel)" -ErrorAction Stop }
        catch { Write-Warning 'This host could not read a selection. Run codex-resume in a terminal or use -Last.'; return }
        if (-not $choice) { return }
        if ($choice -eq 'n' -and $end -lt $Sessions.Count) { $first = $end }
        if ($choice -eq 'p') { $first = [Math]::Max(0, $first - $pageSize) }
        $number = 0
        if ([int]::TryParse($choice, [ref]$number) -and $number -ge 1 -and $number -le $Sessions.Count) {
            return $Sessions[$number - 1]
        }
    }
}

if ($Help) {
    @'
Usage: codex-resume [-All] [-Last] [-Help]
       cr           [-All] [-Last] [-Help]

  No flags  Pick a conversation for the current Git repository or directory.
  -All      Include all local conversations and display their directories.
  -Last     Resume the newest match directly. Combine with -All for any directory.
  -Help     Show this help.

Type to search by title or path. Use Up/Down or Page Up/Page Down, then
Enter to resume or Esc to cancel. A numbered picker is used in other hosts.
'@
    return
}

$codexData = $env:CODEX_HOME
if ([string]::IsNullOrWhiteSpace($codexData)) {
    $codexData = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.codex'
}
try { $codexData = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($codexData) }
catch { Write-Warning 'CODEX_HOME could not be resolved.'; return }

$sessions = @(Get-ResumeSessions $codexData)
if (-not $sessions.Count) { Write-Host 'No local Codex conversations found.'; return }

$candidates = $sessions
$isRepository = $false
if (-not $All) {
    $directory = (Get-Location).ProviderPath
    $root = $null
    if ((Get-Location).Provider.Name -eq 'FileSystem') { $root = ConvertTo-ResumePath (Get-ResumeRoot $directory ([ref]$isRepository)) }
    $candidates = @($sessions | Where-Object {
        $root -and $_.Directory -and $_.Directory.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)
    })
    if (-not $candidates.Count) {
        Write-Host 'No matching conversations for the current repository or directory.'
        if ($Last -or [Console]::IsInputRedirected) {
            Write-Host 'Run codex-resume -All to view all local conversations.'
            return
        }
        try { $showAll = Read-Host 'Show all local conversations? [y/N]' -ErrorAction Stop }
        catch { Write-Host 'Run codex-resume -All to view all local conversations.'; return }
        if ($showAll -notin 'y', 'yes') { return }
        $candidates = $sessions
        $All = $true
    }
}

if (-not $Last) {
    if (-not $root -and (Get-Location).Provider.Name -eq 'FileSystem') {
        $root = ConvertTo-ResumePath (Get-ResumeRoot (Get-Location).ProviderPath ([ref]$isRepository))
    }
    $scope = Get-ResumeScopeLabel $All $root $isRepository
    $useConsole = Test-ResumeConsole
}
$exitCode = 0
while ($true) {
    $selectedSession = $null
    if ($Last) {
        $selectedSession = $candidates[0]
    } else {
        if ($useConsole) {
            try { $selectedSession = Select-ResumeConsole $candidates $All $scope }
            catch { $useConsole = $false }
        }
        if (-not $useConsole) { $selectedSession = Select-ResumeNumber $candidates $All $scope }
    }
    if (-not $selectedSession) { exit $exitCode }

    $command = Get-Command codex -ErrorAction SilentlyContinue
    if (-not $command) { Write-ResumeFailure 'Codex is unavailable. Get-Command codex did not find a command.'; exit 1 }
    $exitCode = 0
    $previousErrorPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Stop'
        $PSNativeCommandUseErrorActionPreference = $false
        & $command resume $selectedSession.Id
        if (-not $?) {
            $exitCode = $global:LASTEXITCODE
            if (-not $exitCode) { $exitCode = 1 }
            Write-ResumeFailure "Codex exited with code $exitCode."
        }
    } catch {
        Write-ResumeFailure 'Codex could not start or complete the resume command. Check the resolved installation with codex --version.'
        $exitCode = 1
    } finally {
        $ErrorActionPreference = $previousErrorPreference
    }
    if (-not $exitCode) { exit 0 }
    if ($Last -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { exit $exitCode }
    try { $retry = Read-Host 'Return to the conversation picker? [y/N]' -ErrorAction Stop }
    catch { exit $exitCode }
    if ($retry -notin 'y', 'yes') { exit $exitCode }
}
