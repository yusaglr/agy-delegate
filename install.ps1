<#
.SYNOPSIS
  Installs the agy-delegate skill for Claude Code and its agents for Antigravity CLI.
.DESCRIPTION
  Copies skill\ to ~\.claude\skills\agy-delegate and agents\ to ~\.gemini\config\agents.
  Files that would change are backed up to ~\.claude\agy-delegate\backup\<time> first. Runs no agy call and uses no quota.
.EXAMPLE
  .\install.ps1 -VaultDir "$env:USERPROFILE\Documents\Notes"
#>
param(
    [string] $VaultDir = ''   # optional private notes folder that must never be opened to Gemini
)
$ErrorActionPreference = 'Stop'
$skillDst = Join-Path $env:USERPROFILE '.claude\skills\agy-delegate'
$agentDst = Join-Path $env:USERPROFILE '.gemini\config\agents'
$base     = Join-Path $env:USERPROFILE '.claude\agy-delegate'
$backup   = Join-Path $base ('backup\' + (Get-Date).ToString('yyyyMMdd-HHmmss'))
if ($VaultDir) {
    if (-not (Test-Path -LiteralPath $VaultDir -PathType Container)) { throw "VaultDir not found: $VaultDir" }
    $VaultDir = (Resolve-Path -LiteralPath $VaultDir).ProviderPath
}

function Copy-Tree([string] $src, [string] $dst, [string] $tag) {
    foreach ($f in Get-ChildItem -LiteralPath $src -Recurse -File) {
        $rel = $f.FullName.Substring($src.Length).TrimStart('\')
        $to = Join-Path $dst $rel
        if (Test-Path -LiteralPath $to) {
            if ((Get-FileHash -LiteralPath $to).Hash -eq (Get-FileHash -LiteralPath $f.FullName).Hash) { continue }
            $b = Join-Path (Join-Path $backup $tag) $rel
            New-Item -ItemType Directory -Force (Split-Path $b) | Out-Null
            Copy-Item -LiteralPath $to -Destination $b
        }
        New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
        Copy-Item -LiteralPath $f.FullName -Destination $to -Force
        "  $tag\$rel"
    }
}

"Installing:"
# The config goes first, so the new wrapper never runs without the vault protection
if ($VaultDir) {
    New-Item -ItemType Directory -Force $base | Out-Null
    $cfgPath = Join-Path $base 'config.json'
    $cfgJson = (@{ vaultDir = $VaultDir } | ConvertTo-Json)
    if ((Test-Path -LiteralPath $cfgPath) -and ([IO.File]::ReadAllText($cfgPath) -ne $cfgJson)) {
        New-Item -ItemType Directory -Force $backup | Out-Null
        Copy-Item -LiteralPath $cfgPath -Destination (Join-Path $backup 'config.json')
    }
    [IO.File]::WriteAllText($cfgPath, $cfgJson, (New-Object Text.UTF8Encoding $false))
    "  config.json (vaultDir = $VaultDir)"
}
Copy-Tree (Join-Path $PSScriptRoot 'skill') $skillDst 'skill'
Copy-Tree (Join-Path $PSScriptRoot 'agents') $agentDst 'agents'
if (Test-Path -LiteralPath $backup) { "Previous files backed up to: $backup" }
if (-not (Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue)) { Write-Warning 'git.exe not found on PATH. Install Git for Windows before running agy-doctor.ps1 or agy-delegate.ps1.' }
if (-not (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe'))) { Write-Warning 'agy.exe not found. Install Antigravity CLI and sign in first: https://antigravity.google' }
""
"Next, verify the sandbox (5 cheap Gemini calls). No job starts before this passes:"
"  powershell -ExecutionPolicy Bypass -File `"$skillDst\agy-doctor.ps1`" -Live"
