[CmdletBinding()]
param()

& (Join-Path $PSScriptRoot 'Install.ps1') -Uninstall
