# Codex Resume for PowerShell

Browse local Codex CLI conversations across your accounts and resume a selected conversation by GUID. The utility uses whichever `codex` command PowerShell currently resolves, with your existing authentication and Codex's authorization checks.

## Install

Run the installer once from PowerShell.

```powershell
& "$env:USERPROFILE\.codex-tools\Install.ps1"
```

The installer appends the utility directory to your Windows user PATH and updates the current PowerShell process when possible. Newly opened terminals can use the same launchers from PowerShell or Command Prompt. Keep the launchers, the script, and the installer together in the installed directory.

An existing `codex-resume` command blocks installation. If `cr` is already in use, use `codex-resume`. Existing command locations retain their PATH precedence. The installer needs only your Windows account's permissions.

The launchers keep the working directory and use PowerShell 7 when found, with Windows PowerShell 5.1 as the fallback. The child PowerShell uses its normal execution policy and resolves Codex using the inherited environment. Invoke `CodexResume.ps1` directly if you rely on a `codex` alias or function defined in the current PowerShell session.

## Use

| Command | Action |
| --- | --- |
| `cr` | Pick a conversation for the current Git repository. Outside Git, use the current directory. |
| `cr -All` | Pick from all discovered local conversations, with directory paths. |
| `cr -Last` | Resume the most recently active conversation for the current scope. |
| `cr -All -Last` | Resume the most recently active local conversation across directories. |
| `cr -Help` | Display usage. |

The same options work with `codex-resume` and with the script directly, for example `& "$env:USERPROFILE\.codex-tools\CodexResume.ps1" -All`.

Type part of a title or path to search, use the arrow keys or Page Up and Page Down to move, and press Enter to resume or Escape to cancel. In hosts without interactive console support, enter a conversation number, use `n` or `p` to page, or press Enter at an empty prompt to cancel. If the current scope has no matches, the interactive command offers to show all local conversations. With `-Last`, it prints the command to view all conversations and exits.

The picker shows relative activity, the visible result range, and highlighted search matches. Narrow terminals give conversation titles priority. Set `NO_COLOR` to a nonempty value for an unstyled picker.

## Discovery and limits

- Reads rollout metadata from `sessions` under `CODEX_HOME` or `%USERPROFILE%\.codex`. It checks the first 16 records of each rollout for metadata and streams the optional `session_index.jsonl` for names and update times. It uses file modification times when those are newer than recorded activity.
- A rollout in `archived_sessions` or an explicit archive or deletion marker in the file metadata excludes the conversation. Index entries without matching active rollout files are skipped. Conversations and status held only in SQLite or remotely are outside the discovery scope.
- Repository matching uses case-insensitive normalized directory paths. Conversations with no usable working directory are visible under `-All`. Moved repositories, junction targets and linked worktrees are matched by the recorded paths. If Git is unavailable, matching uses the current directory.
- The picker reads local metadata. Starting a selected conversation is handled by `codex resume <GUID>`, which can reject the conversation under the current account or workspace.

## Uninstall

Run the uninstaller from PowerShell.

```powershell
& "$env:USERPROFILE\.codex-tools\Uninstall.ps1"
```

The uninstaller uses the local `.codex-resume-path` record to remove the user PATH entry this installation added. It preserves preexisting entries, including equivalent spellings, and leaves current processes alone. Open a new terminal to pick up the change.

## Test

Run from the utility directory. Tests use temporary session and launcher fixtures, Git, and mocks for the user PATH and Codex.

```powershell
pwsh -NoProfile -File .\tests\Run.ps1
powershell.exe -NoProfile -File .\tests\Run.ps1
```
