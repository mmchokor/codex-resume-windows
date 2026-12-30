# Codex Resume for Windows

A lightweight PowerShell picker for finding and resuming locally stored Codex CLI conversations across your own accounts. Browse the current Git repository or all local sessions, search by title or directory, and launch the selected session by its exact GUID.

This is an unofficial, independent utility. OpenAI does not affiliate with or endorse this project. Codex still enforces authentication and authorization for every resume request.

```text
Codex Resume
All local sessions  /  sample-app

Search  type to filter

  Conversation                  Directory                  Updated
> Review checkout validation    C:\Projects\sample-app     Just now
  Update cache tests            C:\Projects\example-api    5 min ago
  Draft setup guide             C:\Projects\sample-app     Yesterday

1-3 of 3   Up/Down move   PgUp/PgDn page   Enter resume   Esc cancel
```

## Requirements

- Windows with PowerShell 7 or Windows PowerShell 5.1.
- A working Codex CLI installation accessible as `codex`.
- Git to clone the project and enable repository-aware filtering. Without Git, filtering uses the current directory.

## Install

```powershell
git clone https://github.com/mmchokor/codex-resume-windows.git
Set-Location .\codex-resume-windows
.\Install.ps1
```

The installer appends the checkout directory to your Windows user PATH when needed. It checks for existing commands, keeps their precedence, and requires no administrator privileges. Keep the checkout in place while installed. The launchers prefer PowerShell 7 and fall back to Windows PowerShell 5.1.

## Use

| Shortcut | Full command | Action |
| --- | --- | --- |
| `cr` | `codex-resume` | Pick a conversation from the current Git repository, including its subdirectories. Outside Git, use the current directory tree. |
| `cr -All` | `codex-resume -All` | Browse all local sessions, with directory paths when space permits. |
| `cr -Last` | `codex-resume -Last` | Resume the newest session in the current scope. Add `-All` to use all local history. |
| `cr -Help` | `codex-resume -Help` | Show usage. |

Type to filter by title or path. Use **Up/Down** to move, **Page Up/Page Down** to page, **Enter** to resume, and **Esc** to cancel. The responsive picker shows relative activity and the visible result range. Set `NO_COLOR` to a nonempty value for unstyled output. Hosts without interactive console support use a numbered list with `n` and `p` for paging and an empty prompt to cancel.

## Discovery and privacy

The picker reads rollout headers and the optional session index under `CODEX_HOME` or `%USERPROFILE%\.codex`. It skips known archived or deleted sessions, spawned subagents, and internal or attached threads identified by rollout metadata. Untitled standalone sessions remain visible. It sorts by recorded activity and file modification time and passes the selected GUID to `codex resume <GUID>`.

If Codex returns an error in an interactive terminal, you can choose to reopen the picker. The utility only resumes a conversation you select. `-Last` and redirected invocations return the failure status directly.

The utility does not edit Codex files, access credential files, or send session metadata to a service. The picker displays local titles and paths. Treat terminal captures accordingly. Codex runs with its own authentication state and may reject a conversation under the active account or workspace.

Remote or SQLite-only history is outside the discovery scope. Repository matching uses recorded paths, so moved repositories, junctions, and linked worktrees may appear under different paths. The utility depends on the current Codex storage formats and may need updates when those formats change.

## Uninstall and troubleshoot

Run `.\Uninstall.ps1` from the checkout, then start a new terminal. Keep the ignored `.codex-resume-path` record until uninstall completes. It identifies the user PATH entry the installer added. Entries that were already present are preserved.

- **Command missing after installation.** Open a fresh terminal and run `Get-Command codex-resume -All`. You can also use `.\CodexResume.ps1` directly from the checkout.
- **Command conflict.** Inspect `Get-Command codex-resume,cr -All`. A primary-name conflict stops installation. If only `cr` conflicts, use `codex-resume`.
- **Codex missing or failing.** Run `Get-Command codex -All` and `codex --version`. The launchers resolve Codex in a fresh PowerShell process. Run `.\CodexResume.ps1` directly if you use a shell-local Codex function or alias.
- **Execution policy blocks a script.** The utility respects the active Windows PowerShell policy. Use an execution method approved for your environment.

## Tests

Run from the checkout. The suite uses synthetic sessions and mocked Codex and user PATH operations. It needs Git and both PowerShell editions to exercise launcher fallback.

```powershell
pwsh -NoProfile -File .\tests\Run.ps1
powershell.exe -NoProfile -File .\tests\Run.ps1
```

## License

[MIT](LICENSE).
