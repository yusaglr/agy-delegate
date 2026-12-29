<#
.SYNOPSIS
  Delegates tasks from Claude Code to the official Antigravity CLI (agy) (v5).

.DESCRIPTION
  Security rules (do not weaken):
  - Runs the official, unmodified agy.exe as a child process; never touches OAuth tokens.
  - auto mode and --dangerously-skip-permissions are NEVER used (--mode is always explicit).
  - Refuses to run on an unverified agy version; auto-updates are disabled via AGY_CLI_DISABLE_AUTO_UPDATE=true.
    Intentional upgrade: agy update, then agy-doctor.ps1 -Live (-SkipVersionCheck is for doctor only).
  - Read/write is restricted to the working folder (+ read-only access to this turn's task folder); secret files are denied.
    In review/edit/plan, WorkDir cannot be under Temp; under .claude only this skill's own folder may be used as WorkDir.
  - Shell runs only in review/edit/plan modes and ONLY inside agy's terminal sandbox (.git read-only, no outside access;
    unsandboxed requests are auto-denied in headless mode). Sole exception: -Power workflow script (forbidden in edit).
    Network is limited to package registries (pypi, npm, github); -Offline blocks network completely.
    In discuss/image modes, command() is denied.
  - Web search (search_web) is enabled only in discuss mode. agy 1.6.4 has no URL-fetch tool; pass page text via -IncludeFiles.
  - Agents (~/.gemini/config/agents): agy-worker (review/plan, shell enabled, no file edit tools), agy-coder (edit, +shell),
    agy-reader (discuss, +web), agy-artist (image). -Plugins: *-plus variants inherit skills/rules/hooks.
    MCP is off by default; -Mcp 'server/tool' enables only the listed tools.
  - Models: Gemini pool (gemini-*, orchestrator) and SEPARATE Claude pool (claude-opus/sonnet-5-5-* via agy).

  Modes:
  - review  : Report/review. Runs in a clean git repo (with post-run change check), or embeds
              -IncludeFiles into the task file and runs in a stable per-project sandbox.
              review -Power cannot write to the project (including test caches).
  - edit    : Code changes. WorkDir must be a git repo with a clean working tree and a non-main/master branch.
              Use -Fix for a follow-up patch turn on top of the last edit turn (rejected if files changed in between).
  - plan    : agy plan mode (produces a plan, does not apply changes).
  - discuss : Read-only discussion / second opinion (agy-reader, default Neon-high). Cannot write files; can search the web.
  - image   : Generates/edits images with generate_image (-Images for references, -OutDir for output folder).
  -QuotaInfo: Prints current quota + measured per-model cost (for proactive quota decisions).

  Sessions: Calls for the same (project folder + mode family) continue via --conversation
  (groups: review/plan, edit, discuss, image; -Power and -Plugins runs are separate). -NewSession starts a fresh conversation (use -Handoff to carry context),
  -Compact "<focus>" compacts the active conversation first, -NoSession runs one-off (for parallel jobs).
  Auto-compaction: AGY_CLI_AUTO_COMPACT_OVERRIDE = -CompactAt (default 80%).

  Live monitor: ~/.claude/agy-delegate/live.log (tail in a terminal tab with Get-Content -Wait).

.EXAMPLE
  .\agy-delegate.ps1 -Mode review -WorkDir C:\repo -TaskFile C:\tmp\task.md
  .\agy-delegate.ps1 -Mode edit -WorkDir C:\repo -TaskFile fix.md -Fix   # patch turn on top of last edit
  .\agy-delegate.ps1 -Mode discuss -WorkDir C:\repo -Task "What do you think of this architecture choice?"
  .\agy-delegate.ps1 -Mode review -WorkDir C:\notes -IncludeFiles a.md,b.md -Task "Summarize" -NoSession
#>
[CmdletBinding()]
param(
    [string] $WorkDir,
    [string] $TaskFile,
    [string] $Task,
    [string[]] $IncludeFiles = @(),
    [ValidateSet(
        'gemini-4-neon-low','gemini-4-neon-medium','gemini-4-neon-high','gemini-4-neon-xhigh',
        'gemini-4-carbon-low','gemini-4-carbon-medium','gemini-4-carbon-high',
        'gemini-helium-low','gemini-helium-medium','gemini-helium-high','gemini-helium-xhigh',
        'gemini-4-hydrogen-low','gemini-4-hydrogen-medium','gemini-4-hydrogen-high','gemini-4-hydrogen-xhigh',
        'gemini-pro-orchestrator','gemini-pro-orchestrator-neon',
        'claude-opus-5-5-low','claude-opus-5-5-medium','claude-opus-5-5-high',
        'claude-sonnet-5-5-low','claude-sonnet-5-5-medium','claude-sonnet-5-5-high')]
    [string] $Model,          # claude-* models use agy's SEPARATE quota pool ("Claude and GPT models")
    [ValidateSet('review','edit','plan','discuss','image')]
    [string] $Mode = 'review',
    [switch] $Plugins,        # use *-plus agent that inherits agy skills/rules/hooks (excluding MCP)
    [string[]] $Images = @(), # image mode: reference/input images to edit (copied into sandbox)
    [string] $OutDir,         # image mode: destination folder for generated images
    [switch] $QuotaInfo,      # print current quota + historical per-model cost estimate only
    [string] $JsonSchema,     # structured output: JSON schema FILE path (inline JSON quotes break on Windows)
    [ValidateSet('boost','goal','swarm','workflow','teamwork')]
    [string] $Power,          # agy multi-agent commands; runs with default agy agent (use teamwork only on explicit request)
    [string[]] $AddDir = @(), # extra READ-ONLY folders for this call (writes denied; vault forbidden)
    [string[]] $Mcp = @(),    # allowed MCP tools: 'server/tool' or 'server/*' (default: MCP disabled)
    [switch] $Offline,        # disable package-registry network access in shell modes
    [switch] $NewSession,
    [string] $Handoff,
    [string] $Compact,
    [switch] $NoSession,
    [switch] $Fix,            # edit: patch turn on top of uncommitted changes from the previous edit turn
    [switch] $SkipVersionCheck, # used only by agy-doctor.ps1
    [string] $CompactAt = '80%',
    [int] $TimeoutSec = 1200,
    [int] $StallSec = 180,
    [int] $MaxIncludeKB = 1500
)

$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding $false
[Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::InvariantCulture   # case-insensitive -match depends on it
$env:AGY_CLI_DISABLE_AUTO_UPDATE = 'true'   # version should only change intentionally (agy update + agy-doctor.ps1 -Live)
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8

$Git       = (Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source   # pinned to absolute path before run starts
$Agy       = Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe'
$Base      = Join-Path $env:USERPROFILE '.claude\agy-delegate'
$TaskRoot  = Join-Path $Base 'tasks'
$TaskDir   = $TaskRoot   # narrowed to per-run subfolder once $id is generated
$ImgRoot   = Join-Path $Base 'images'
$BrainDir  = Join-Path $env:USERPROFILE '.gemini\antigravity-cli\brain'
$RespDir   = Join-Path $Base 'responses'
$SandRoot  = Join-Path $Base 'sandbox'
$RunsDir   = Join-Path $Base 'runs'
$LogFile   = Join-Path $Base 'log.jsonl'
$LiveLog   = Join-Path $Base 'live.log'
$SessFile  = Join-Path $Base 'sessions.json'
# Optional user config: {"vaultDir": "C:\\path\\to\\notes"} = private notes folder that is never opened to Gemini
$ConfigFile = Join-Path $env:USERPROFILE '.claude\agy-delegate\config.json'
$Config    = if (Test-Path -LiteralPath $ConfigFile) { [IO.File]::ReadAllText($ConfigFile) | ConvertFrom-Json } else { $null }
$VaultDir  = if ($Config) { [string]$Config.vaultDir } else { '' }
$AgentDir  = Join-Path $env:USERPROFILE '.gemini\config\agents'

if (-not $Model) { $Model = switch ($Mode) { 'discuss' { 'gemini-4-neon-high' } 'image' { 'gemini-4-hydrogen-medium' } default { 'gemini-4-neon-medium' } } }
$AgentName = switch ($Mode) { 'discuss' { 'agy-reader' } 'edit' { 'agy-coder' } 'image' { 'agy-artist' } default { 'agy-worker' } }
if ($Plugins -and $Mode -ne 'image') { $AgentName = "$AgentName-plus" }
# /boost, /goal, /swarm require built-in tools (swarm, read_board, ...) absent from minimal agents -> default agent.
# Permissions (deny list, sandbox) still apply identically.
if ($Power) { $AgentName = '' }
$PowerCmd  = switch ($Power) { 'workflow' { '/run-workflow' } 'teamwork' { '/teamwork [skip-interview]' } '' { '' } default { "/$Power" } }
$ShellOn   = $Mode -in @('edit','review','plan')   # shell runs only in terminal sandbox (unsandboxed(*) deny)
$PoolName  = if ($Model -like 'claude-*') { 'Claude*' } else { 'Gemini*' }
$PkgDomains = @('pypi.org','files.pythonhosted.org','registry.npmjs.org','github.com','codeload.github.com','objects.githubusercontent.com')
# agy keeps the agent a conversation started with, so each agent gets its own conversation (an edit resumed from a review had no write tools)
$Family    = switch ($Mode) { 'discuss' { 'discuss' } 'image' { 'image' } 'edit' { 'edit' } default { 'work' } }
if ($Power) { $Family += '-power' } elseif ($Plugins -and $Mode -ne 'image') { $Family += '-plus' }
# Documented context windows (models.md); others unknown
$Window = if ($Model -match '^gemini-(4-neon|helium)-') { 524288 } else { 0 }

function Fail($msg) { Write-Error "agy-delegate: $msg" -ErrorAction Continue; exit 1 }
# A typo in the config must not silently drop the protection
if ((Test-Path -LiteralPath $ConfigFile) -and (-not $VaultDir -or -not [IO.Path]::IsPathRooted($VaultDir) -or -not (Test-Path -LiteralPath $VaultDir -PathType Container))) {
    Fail "config.json: 'vaultDir' must be the full path of an existing folder ($ConfigFile)."
}
function Test-GitRepo($dir) {
    $ErrorActionPreference = 'Continue'
    $r = (& $Git -C $dir rev-parse --is-inside-work-tree 2>$null)
    return ($r -eq 'true')
}
function Get-GitDirty($dir) { $ErrorActionPreference = 'Continue'; return [bool](& $Git -C $dir status --porcelain 2>$null) }
# Working-tree fingerprint (HEAD + all edits + untracked files): -Fix uses this to ensure no external edits occurred
function Get-TreeHash($dir) {
    $ErrorActionPreference = 'Continue'
    $top = (& $Git -C $dir rev-parse --show-toplevel 2>$null)
    if ($top) { $dir = [IO.Path]::GetFullPath($top) }
    $p = @(& $Git -C $dir rev-parse HEAD 2>$null) + @(& $Git -C $dir diff HEAD --binary --no-color --no-ext-diff 2>$null)
    foreach ($f in @(& $Git -C $dir -c core.quotepath=off ls-files --others --exclude-standard --full-name 2>$null | Sort-Object)) {
        $fp = Join-Path $dir $f
        $p += "$f|" + $(if (Test-Path -LiteralPath $fp -PathType Leaf) { (Get-FileHash -LiteralPath $fp -Algorithm SHA1).Hash } else { '-' })
    }
    $sha = [Security.Cryptography.SHA1]::Create()
    return (($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($p -join "`n"))) | ForEach-Object { $_.ToString('x2') }) -join '')
}
function Write-Live([string]$msg) {
    $line = "[{0}] [{1}] {2}`r`n" -f (Get-Date).ToString('HH:mm:ss'), $script:shortId, $msg
    try { [IO.File]::AppendAllText($LiveLog, $line, $utf8) } catch { }
}
function Get-ShortHash([string]$s) {
    $sha = [Security.Cryptography.SHA1]::Create()
    return (($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($s.ToLowerInvariant())) | Select-Object -First 5 | ForEach-Object { $_.ToString('x2') }) -join '')
}
function Get-Quota([string] $pool = $PoolName) {
    # agy usage spends no model quota; remaining_fraction is a precise decimal. Pools: 'Gemini Models', 'Claude and GPT models'
    try {
        $ErrorActionPreference = 'Continue'
        $q = (& $Agy usage --json 2>$null | Out-String | ConvertFrom-Json)
        $g = $q.command.data.groups | Where-Object { $_.name -like $pool } | Select-Object -First 1
        $wb = $g.buckets | Where-Object window -eq 'weekly'; $hb = $g.buckets | Where-Object window -eq '5h'
        return [pscustomobject]@{ w = [double]$wb.remaining_fraction; h = [double]$hb.remaining_fraction
                                  wReset = $wb.reset_time; hReset = $hb.reset_time }
    } catch { return $null }
}
function Format-Reset($iso) {
    if (-not $iso) { return '?' }
    $d = ([datetime]$iso).ToLocalTime() - (Get-Date)
    if ($d.TotalMinutes -lt 0) { return 'now' }
    return ('{0}h {1}m' -f [int][math]::Floor($d.TotalHours), $d.Minutes)
}
function Quote-Arg([string]$a) {
    if ($a -notmatch '[\s"]') { return $a }
    return '"' + ($a -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

# Resolves junctions/symlinks to the real path (PS 5.1 Resolve-Path does not)
function Get-RealPath([string] $path, [switch] $Optional) {
    if (-not ('AgyDelegate.Native' -as [type])) {
        Add-Type -Namespace AgyDelegate -Name Native -MemberDefinition @'
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFile(string n, uint a, uint s, System.IntPtr p, uint c, uint f, System.IntPtr t);
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern uint GetFinalPathNameByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle h, System.Text.StringBuilder b, uint l, uint f);
'@
    }
    $h = [AgyDelegate.Native]::CreateFile($path, 0, 7, [IntPtr]::Zero, 3, 0x02000000, [IntPtr]::Zero)
    if ($h.IsInvalid) { if ($Optional) { return $null }; Fail "Could not resolve real path: $path" }
    try {
        $b = New-Object System.Text.StringBuilder 4096
        if ([AgyDelegate.Native]::GetFinalPathNameByHandle($h, $b, 4096, 0) -eq 0) { if ($Optional) { return $null }; Fail "Could not resolve real path: $path" }
    } finally { $h.Dispose() }
    $r = ($b.ToString() -replace '^\\\\\?\\UNC\\', '\\' -replace '^\\\\\?\\', '').TrimEnd('\')
    if ($r -match '^[A-Za-z]:$') { $r += '\' }
    return $r
}
# Explicitly passed files: notes and skills are allowed, credential folders never
function Assert-FileAllowed([string] $file) {
    $real = Get-RealPath $file
    foreach ($ok in @($VaultDir | Where-Object { $_ }) + @(Join-Path $env:USERPROFILE '.claude\skills')) {
        if ((Test-Path -LiteralPath $ok) -and (Test-Inside $real (Get-RealPath $ok))) { return }
    }
    foreach ($pd in @(Get-ProtectedDirs)) { if (Test-Inside $real $pd) { Fail "File is inside a protected folder ($pd): $file" } }
}
function Test-Inside([string] $child, [string] $parent) {
    return ($child.TrimEnd('\') + '\').StartsWith($parent.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)
}
# Folders never exposed to Gemini; passing a parent folder would expose them too
function Get-ProtectedDirs {
    $out = @()
    foreach ($d in @($VaultDir | Where-Object { $_ }) + @('.ssh','.gemini','.claude','.aws','.azure','.gnupg','.codex' | ForEach-Object { Join-Path $env:USERPROFILE $_ })) {
        if (Test-Path -LiteralPath $d) { $out += (Get-RealPath $d) }
    }
    return $out
}
# State files (sessions.json, log.jsonl) are shared across concurrent runs
function Use-StateLock([scriptblock] $body) {
    $mx = New-Object System.Threading.Mutex $false, 'Local\agy-delegate-state'
    $got = $false
    try {
        try { $got = $mx.WaitOne(20000) } catch [System.Threading.AbandonedMutexException] { $got = $true }
        if (-not $got) { throw 'could not acquire state lock within 20s' }
        & $body
    } finally { if ($got) { $mx.ReleaseMutex() }; $mx.Dispose() }
}
function Read-Sessions {
    $h = @{}
    if (Test-Path -LiteralPath $SessFile) {
        (([IO.File]::ReadAllText($SessFile, $utf8)) | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $h[$_.Name] = $_.Value }
    }
    return $h
}
function Update-Session([string] $key, $value) {
    # Re-reads file under lock and updates only this key; removes entry if $value is empty
    Use-StateLock {
        $cur = Read-Sessions
        if ($value) { $cur[$key] = $value } else { $cur.Remove($key) }
        $tmp = "$SessFile.$PID.tmp"
        [IO.File]::WriteAllText($tmp, ($cur | ConvertTo-Json -Depth 4), $utf8)
        Move-Item -LiteralPath $tmp -Destination $SessFile -Force
    }
}

# Sensitive file names (tracked or gitignored alike)
# Culture-invariant: with a Turkish culture 'ID_RSA' would not match 'id_rsa'
$SecretPattern = New-Object regex '^\.env(\..+)?$|\.(pem|key|p12|pfx|kdbx)$|^id_(rsa|ed25519|ecdsa)|credential|secret|^token.*\.json$|^\.netrc$|^\.npmrc$|^\.pypirc$|oauth_creds|token_cache|^auth\.json$|^\.claude\.json$', 'IgnoreCase,CultureInvariant'
$SkipDirs = @('.git','node_modules','.venv','venv','__pycache__','.mypy_cache','.pytest_cache','.agy-cache')
function Find-SecretFiles($root) {
    $found = New-Object System.Collections.Generic.List[string]
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($root)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        foreach ($item in (Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue)) {
            if ($item.PSIsContainer) {
                if ($item.LinkType) { continue }   # junction/symlink: avoids loops; OneDrive folders have empty LinkType and are scanned
                if ($SkipDirs -notcontains $item.Name) { $stack.Push($item.FullName) }
            } elseif ($item.Name -match $SecretPattern) {
                $found.Add($item.FullName)
            }
        }
    }
    return ,$found
}

# Generates deny targets for "everything outside these paths".
# Because Deny > Allow, "deny all, allow X" does not work; instead, walk up each kept path's
# ancestor chain and deny every sibling off the chain plus all other drives.
function Get-OutsideDenyTargets([string[]] $keep) {
    $keep = $keep | ForEach-Object { [IO.Path]::GetFullPath($_).TrimEnd('\') }
    $onChain = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $parents = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($k in $keep) {
        $cur = $k
        [void]$onChain.Add($cur)
        while ($true) {
            $parent = [IO.Path]::GetDirectoryName($cur)
            if (-not $parent) { break }
            [void]$onChain.Add($parent.TrimEnd('\'))
            [void]$parents.Add($parent)
            $cur = $parent.TrimEnd('\')
        }
    }
    $targets = New-Object System.Collections.Generic.List[string]
    foreach ($p in $parents) {
        $isKeptOrInside = $false
        foreach ($k in $keep) { if (($p.TrimEnd('\') + '\').StartsWith($k + '\', [StringComparison]::OrdinalIgnoreCase)) { $isKeptOrInside = $true } }
        if ($isKeptOrInside) { continue }
        foreach ($child in (Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue)) {
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                # agy resolves rules to target paths: denying "C:\Documents and Settings" -> C:\Users would also deny kept paths.
                # Skip if the target is on the kept chain (ancestor/equal) or inside a kept path; unresolvable links stay denied.
                $tgt = Get-RealPath $child.FullName -Optional
                if ($tgt) {
                    $tgtTrim = $tgt.TrimEnd('\')
                    $skip = $onChain.Contains($tgtTrim)
                    foreach ($k in $keep) { if (($tgtTrim + '\').StartsWith($k + '\', [StringComparison]::OrdinalIgnoreCase)) { $skip = $true } }
                    if ($skip) { continue }
                }
            }
            if (-not $onChain.Contains($child.FullName.TrimEnd('\'))) { $targets.Add($child.FullName) }
        }
    }
    $keepRoots = @($keep | ForEach-Object { [IO.Path]::GetPathRoot($_ + '\') })
    foreach ($drv in [IO.DriveInfo]::GetDrives()) {
        if ($keepRoots -notcontains $drv.Name) { $targets.Add($drv.Name.TrimEnd('\')) }
    }
    return ,$targets
}

# The terminal sandbox translates deny rules into filesystem mounts: files, missing paths, or bare "D:" break
# sandbox setup ("The directory name is invalid"); denying reads on system/toolchain folders breaks DLL loading.
# Therefore shell modes only deny existing folders, format drive roots as "D:\", and exclude system folders.
function Get-ToolchainDirs {
    $dirs = New-Object System.Collections.Generic.List[string]
    foreach ($raw in ($env:PATH -split ';')) {
        $p = [Environment]::ExpandEnvironmentVariables($raw.Trim().Trim('"'))
        if (-not $p) { continue }
        try { $p = [IO.Path]::GetFullPath($p).TrimEnd('\') } catch { continue }   # malformed/quoted PATH entries
        if (Test-Path -LiteralPath $p -PathType Container) { $dirs.Add($p) }
    }
    foreach ($p in @("$env:LOCALAPPDATA\uv", "$env:APPDATA\uv", "$env:LOCALAPPDATA\npm-cache", "$env:APPDATA\npm",
                     "$env:LOCALAPPDATA\pip", "$env:LOCALAPPDATA\pnpm", "$env:USERPROFILE\.cargo")) {
        if (Test-Path -LiteralPath $p -PathType Container) { $dirs.Add($p) }
    }
    # Never mount folders irrelevant to Gemini or belonging to our own tooling (agy, Antigravity, editors, large SDKs)
    $skip = '\\(agy|Antigravity|cursor|Microsoft VS Code|MiKTeX|Ollama|google-cloud-sdk|sonarqube-cli|\.lmstudio|AndroidCLI|\.gemini|\.claude)(\\|$)'
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($d in $dirs) { if ($d -notmatch $skip -and -not $out.Contains($d)) { $out.Add($d) } }
    return ,$out
}
# User-profile toolchain folders (Python, uv, npm, .local\bin, WinGet packages): left writable because a write deny
# hides the folder in the sandbox; audited after the run via Find-ToolchainChanges.
function Get-UserToolchainDirs([System.Collections.Generic.List[string]] $toolchain) {
    $prof = $env:USERPROFILE.TrimEnd('\') + '\'
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($d in $toolchain) {
        if (-not ($d + '\').StartsWith($prof, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($d.TrimEnd('\') -ieq $env:USERPROFILE.TrimEnd('\')) { continue }   # never allow profile root
        if ($d -ieq "$env:LOCALAPPDATA\npm-cache" -or $d -ieq "$env:LOCALAPPDATA\pip") { continue }   # caches handled separately
        $out.Add($d)
    }
    return ,$out
}
function Find-ToolchainChanges([string[]] $dirs, [datetime] $since) {
    # Skip cache/store subtrees (uv\cache, pnpm\store are huge; contents are not executed directly)
    $skipNames = @('cache', 'store', '.cache', 'npm-cache')
    $hits = New-Object System.Collections.Generic.List[string]
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $stack = New-Object System.Collections.Generic.Stack[string]
    # Deduplicate nested folders (avoid scanning both Python313 and Python313\Scripts)
    foreach ($d in $dirs) {
        if (-not ($dirs | Where-Object { $_ -ne $d -and ($d + '\').StartsWith($_ + '\', [StringComparison]::OrdinalIgnoreCase) })) { $stack.Push($d) }
    }
    while ($stack.Count -gt 0) {
        if ($sw.Elapsed.TotalSeconds -gt 60) { $hits.Add("(scan stopped at 60s; $($stack.Count) folders remaining)"); break }
        $cur = $stack.Pop()
        try {
            # DirectoryInfo.EnumerateFileSystemInfos reads timestamps from the listing call (no per-file syscall)
            foreach ($e in (New-Object IO.DirectoryInfo $cur).EnumerateFileSystemInfos()) {
                if ($e.Attributes -band [IO.FileAttributes]::Directory) {
                    if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                    if ($skipNames -contains $e.Name.ToLowerInvariant()) { continue }
                    $stack.Push($e.FullName)
                } elseif ($e.LastWriteTime -ge $since -or $e.CreationTime -ge $since) { $hits.Add($e.FullName) }
            }
        } catch { $hits.Add("(unreadable: $cur - $($_.Exception.Message))") }
    }
    return ,$hits
}
function Select-SandboxSafeTargets([System.Collections.Generic.List[string]] $targets, [bool] $forRead) {
    $sys = @("$env:SystemRoot", "$env:ProgramFiles", "${env:ProgramFiles(x86)}", "$env:ProgramData") | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') }
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($t in $targets) {
        if ($t -match '^[A-Za-z]:$') { $out.Add("$t\"); continue }
        if (-not (Test-Path -LiteralPath $t -PathType Container)) { continue }
        # Denying write_file(C:\Windows) stops the sandbox from mounting Windows, breaking all executables (0xC0000135).
        # Standard users cannot write to C:\Windows anyway; skip for both write and read.
        if ($t.TrimEnd('\') -ieq "$env:SystemRoot".TrimEnd('\')) { continue }
        # Same effect on Program Files (git etc. disappear); standard users cannot write there either.
        # Subfolders are skipped too: otherwise PATH entries like Program Files\Git\cmd or System32\...\v1.0
        # put siblings (Git\etc, C:\Windows\Microsoft.NET PowerShell DLLs) into the deny list.
        $sysRoots = @("$env:SystemRoot", "$env:ProgramFiles", "${env:ProgramFiles(x86)}") | Where-Object { $_ }
        if ($sysRoots | Where-Object { $t.TrimEnd('\') -ieq $_.TrimEnd('\') -or $t.StartsWith($_.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) }) { continue }
        if ($forRead -and ($sys | Where-Object { $t.TrimEnd('\') -ieq $_ })) { continue }
        $out.Add($t)
    }
    return ,$out
}

# --- Preflight checks --------------------------------------------------------
if (-not (Test-Path -LiteralPath $Agy)) { Fail "agy.exe not found: $Agy" }

if ($QuotaInfo) {
    # Data for proactive quota decisions: current quota + average per-model cost from before/after log entries
    foreach ($pl in @(@('Gemini*','Gemini pool (Gemini + Orchestrator)'), @('Claude*','Claude pool (claude-opus/sonnet via agy)'))) {
        $q = Get-Quota $pl[0]
        if ($q) { "{0}: 5h {1:N1}% (resets {2}) | weekly {3:N1}% (resets {4})" -f $pl[1], ($q.h*100), (Format-Reset $q.hReset), ($q.w*100), (Format-Reset $q.wReset) }
        else { "$($pl[1]): unreadable." }
    }
    $rows = @()
    if (Test-Path -LiteralPath $LogFile) {
        $rows = Get-Content -LiteralPath $LogFile -Encoding UTF8 | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } |
                Where-Object { $_.q5h_before -ne $null -and $_.q5h_after -ne $null -and $_.q5h_after -le $_.q5h_before -and $_.qw_after -le $_.qw_before }
    }
    if (-not $rows) { "No runs with before/after quota measurements yet; a few calls are needed for estimates."; exit 0 }
    ""
    "Measured cost per model (runs without a quota reset in between):"
    $rows | Group-Object model | ForEach-Object {
        $g = $_.Group
        $d5 = ($g | ForEach-Object { ($_.q5h_before - $_.q5h_after) * 100 } | Measure-Object -Average).Average
        $dw = ($g | ForEach-Object { ($_.qw_before - $_.qw_after) * 100 } | Measure-Object -Average).Average
        $tok = ($g | ForEach-Object { [double]$_.input_tok + [double]$_.output_tok } | Measure-Object -Sum).Sum
        $d5sum = ($g | ForEach-Object { ($_.q5h_before - $_.q5h_after) * 100 } | Measure-Object -Sum).Sum
        $per100k = if ($tok -gt 0) { $d5sum / ($tok / 100000) } else { 0 }
        "  {0,-30} n={1,-3} per call: 5h {2:N2}% | weekly {3:N2}% | per 100K tok (in+out) 5h {4:N2}%" -f $_.Name, $g.Count, $d5, $dw, $per100k
    }
    exit 0
}
if (-not $WorkDir) { Fail "-WorkDir is required." }
# Tool/permission behavior can change silently across versions: never run an unverified agy on a real project
$healthFile = Join-Path $Base 'health.json'
$verified = if (Test-Path -LiteralPath $healthFile) { try { [IO.File]::ReadAllText($healthFile) | ConvertFrom-Json } catch { $null } } else { $null }
$agyItem = Get-Item -LiteralPath $Agy
if (-not $SkipVersionCheck -and (-not $verified -or $verified.stamp -ne "$($agyItem.Length)|$($agyItem.LastWriteTimeUtc.Ticks)")) {
    Fail "agy version not verified (last verified: $(if ($verified) { $verified.version } else { 'none' })). Run blocked. Run first: agy-doctor.ps1 -Live"
}
if ($Fix -and ($Mode -ne 'edit' -or $NoSession -or $NewSession)) { Fail "-Fix requires edit mode in a resumed session (cannot be used with -NoSession or -NewSession)." }
if ($Power -eq 'workflow' -and $Mode -eq 'edit') { Fail "-Power workflow is forbidden in edit mode (script runs outside the sandbox). Use review/plan, or -Power swarm for multi-file edits." }
if ($JsonSchema -and -not (Test-Path -LiteralPath $JsonSchema -PathType Leaf)) { Fail "JsonSchema file not found: $JsonSchema" }
if (-not $Git) { Fail "git.exe not found on PATH." }
if ($Power -and $Mode -in @('discuss','image')) { Fail "-Power is only supported in review/edit/plan modes." }
$protected = @(Get-ProtectedDirs)
$AddDirFull = @()
foreach ($d in $AddDir) {
    if (-not (Test-Path -LiteralPath $d -PathType Container)) { Fail "AddDir is missing or not a folder: $d" }
    $full = Get-RealPath (Resolve-Path -LiteralPath $d).ProviderPath
    foreach ($pd in $protected) {
        if ((Test-Inside $full $pd) -or (Test-Inside $pd $full)) { Fail "AddDir: '$full' overlaps a protected folder ($pd). Pass notes vault files via -IncludeFiles; choose a narrower folder." }
    }
    $AddDirFull += $full
}
foreach ($m in $Mcp) { if ($m -notmatch '^[\w.-]+/([\w.-]+|\*)$') { Fail "Mcp format must be 'server/tool' or 'server/*': $m" } }
if ($Power -and $Compact) { Fail "-Power and -Compact cannot be used in the same turn." }
if ($AgentName -and -not (Test-Path -LiteralPath (Join-Path $AgentDir "$AgentName.md"))) { Fail "Agent definition not found: $AgentDir\$AgentName.md" }
if (-not (Test-Path -LiteralPath $WorkDir -PathType Container)) { Fail "WorkDir not found: $WorkDir" }
$WorkDir = Get-RealPath (Resolve-Path -LiteralPath $WorkDir).ProviderPath
if ($NoSession -and ($NewSession -or $Compact)) { Fail "-NoSession cannot be combined with -NewSession or -Compact." }

if (-not $Task -and -not $TaskFile) { Fail "-Task or -TaskFile is required." }
if ($TaskFile) {
    if (-not (Test-Path -LiteralPath $TaskFile)) { Fail "TaskFile not found: $TaskFile" }
    $Task = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $TaskFile).ProviderPath, $utf8)
}
if ([string]::IsNullOrWhiteSpace($Task)) { Fail "Task text is empty." }

$inVault = [bool]$VaultDir -and (Test-Inside $WorkDir (Get-RealPath $VaultDir))
$isGit   = Test-GitRepo $WorkDir
$useSandbox = $false

switch ($Mode) {
    'edit' {
        if ($inVault) { Fail "edit mode is forbidden in the notes vault." }
        if (-not $isGit) { Fail "WorkDir must be a git repo for edit mode." }
        if (-not $Fix -and (Get-GitDirty $WorkDir)) { Fail "Working tree is not clean; commit or stash first (agy edits must stay separate). Use -Fix to patch the last edit turn." }
        $branch = (& $Git -C $WorkDir rev-parse --abbrev-ref HEAD)
        if ($branch -in @('main','master','HEAD')) {
            Fail "edit is forbidden on main/master. First run: git switch -c agy/<topic> (or use git worktree)."
        }
    }
    'review' {
        if ($IncludeFiles.Count -gt 0) {
            $useSandbox = $true
        } elseif ($isGit -and -not $inVault) {
            if (Get-GitDirty $WorkDir) { Fail "review: git working tree is not clean; post-run change check is impossible. Commit/stash first or use -IncludeFiles for sandbox." }
        } else {
            Fail "review: WorkDir is not a git repo (or is in the notes vault). Pass content via -IncludeFiles to run in a sandbox."
        }
    }
    'plan'    { if ($inVault) { $useSandbox = $true } }
    'image'   { $useSandbox = $true }   # generated images go to artifacts; reference images are copied into the sandbox
    'discuss' {
        if ($inVault) {
            if ($IncludeFiles.Count -eq 0) { Fail "discuss: notes vault folders cannot be opened directly; pass specific notes via -IncludeFiles." }
            $useSandbox = $true
        } elseif ($IncludeFiles.Count -gt 0 -and -not $isGit) { $useSandbox = $true }
    }
}

if (-not $useSandbox) {
    $ownSkill = Join-Path $env:USERPROFILE '.claude\skills\agy-delegate'
    $isOwnSkill = (Test-Path -LiteralPath $ownSkill) -and (Test-Inside $WorkDir (Get-RealPath $ownSkill))
    foreach ($pd in $protected) {
        if (Test-Inside $pd $WorkDir) { Fail "WorkDir contains a protected folder ($pd). Pass the project folder directly." }
        if (-not $isOwnSkill -and (Test-Inside $WorkDir $pd)) { Fail "WorkDir is inside a protected folder ($pd). Notes and skills can be passed with -IncludeFiles." }
    }
}
# agy leaves Temp open in the sandbox and file tools, allowing reads/writes to loose files in parent folders
if ($ShellOn) {
    $tempReal = Get-RealPath $env:TEMP
    if (-not $useSandbox -and (Test-Inside $WorkDir $tempReal)) {
        Fail "WorkDir is under Temp; outside files cannot be protected in $Mode mode. Move the project out of Temp or use -Mode discuss."
    }
    foreach ($d in $AddDirFull) {
        if (Test-Inside $d $tempReal) {
            Fail "AddDir is under Temp ($d); outside files cannot be protected in $Mode mode. Move the folder out of Temp or use -Mode discuss."
        }
    }
}
# Git paths: in a worktree or repo subfolder, .git is NOT a folder inside RunDir
$gitDir = $null; $gitCommon = $null
function Test-GitConfigToken([string] $cfg) {
    return (Test-Path -LiteralPath $cfg -PathType Leaf) -and [regex]::IsMatch([IO.File]::ReadAllText($cfg), '(?i)://[^/\s:@]+:[^/\s@]+@|\bgh[pousr]_[A-Za-z0-9]{20,}|github_pat_|extraheader\s*=\s*.*authorization', 'IgnoreCase,CultureInvariant')
}
foreach ($d in $AddDirFull) { if (Test-GitConfigToken (Join-Path $d '.git\config')) { Fail "AddDir: $d\.git\config contains an embedded access token; remove it from the remote URL first." } }
if ($isGit -and -not $useSandbox) {
    $gitDir    = [IO.Path]::GetFullPath((& $Git -C $WorkDir rev-parse --path-format=absolute --git-dir)).TrimEnd('\')
    $gitCommon = [IO.Path]::GetFullPath((& $Git -C $WorkDir rev-parse --path-format=absolute --git-common-dir)).TrimEnd('\')
    $cfgFile = Join-Path $gitCommon 'config'
    if (Test-GitConfigToken $cfgFile) {
        Fail "$cfgFile contains an embedded access token that Gemini could read. Remove it from the remote URL (git remote set-url) and use a credential manager."
    }
}

$id = (Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + ([guid]::NewGuid().ToString('N').Substring(0,6))
$script:shortId = $id.Substring(9)
# Per-run task folder: agy can only read this turn's task (older tasks may contain embedded private notes)
$TaskDir = Join-Path $TaskRoot $id
New-Item -ItemType Directory -Force $TaskDir, $RespDir, $SandRoot, $RunsDir | Out-Null

# Working folder: sandbox is per-project and STABLE because conversations stay bound to the first turn's folder
$RunDir = $WorkDir
if ($useSandbox) {
    $leaf = if ($WorkDir -match '^([A-Za-z]):\\?$') { "drive-$($Matches[1])" } else { Split-Path $WorkDir -Leaf }
    $RunDir = if ($NoSession) { Join-Path $SandRoot $id } else { Join-Path $SandRoot ("{0}-{1}-{2}" -f $leaf, (Get-ShortHash $WorkDir), $Family) }
    New-Item -ItemType Directory -Force $RunDir | Out-Null
}
$imageNames = @()
foreach ($img in $Images) {
    if (-not (Test-Path -LiteralPath $img -PathType Leaf)) { Fail "Images: file not found: $img" }
    $imgPath = Get-RealPath (Resolve-Path -LiteralPath $img).ProviderPath   # follow symlinks, so the checks see the real file
    Assert-FileAllowed $imgPath
    if ($imgPath -notmatch '\.(png|jpe?g|webp|gif)$') { Fail "Images: only png/jpg/webp/gif supported: $img" }
    Copy-Item -LiteralPath $imgPath -Destination $RunDir -Force
    $imageNames += (Join-Path $RunDir (Split-Path $imgPath -Leaf))
}

# --- Session -----------------------------------------------------------------
$sessKey = "$Family|$RunDir".ToLowerInvariant()
# Never treat a corrupt file as empty: the next write would wipe all saved sessions
try { $sessions = Use-StateLock { Read-Sessions } } catch { Fail "Could not read sessions.json ($SessFile): $($_.Exception.Message)" }
$prev = $sessions[$sessKey]
$sessionState = 'one-off'
$convId = $null
if (-not $NoSession) {
    if ($prev -and -not $NewSession) { $sessionState = 'resumed'; $convId = $prev.conv }
    else { $sessionState = 'new' }
}
if ($Handoff -and $sessionState -eq 'resumed') { Fail "-Handoff can only be used with a new session; add -NewSession or remove -Handoff." }
if ($Compact -and $sessionState -ne 'resumed') { Fail "-Compact requires an active session (no saved session for this project/mode)." }

if ($Fix) {
    if ($sessionState -ne 'resumed' -or -not $prev.tree) { Fail "-Fix: no recorded edit turn for this project. Fix changes manually or commit/stash and run a normal edit." }
    if ($prev.tree -ne (Get-TreeHash $WorkDir)) { Fail "-Fix: files changed after the last edit turn (possibly test artifacts; check git status). Aborted to avoid mixing your edits with Gemini's." }
}

# --- Task file (+ handoff + embedded files) ----------------------------------
$sb = New-Object System.Text.StringBuilder
if ($Handoff -and $sessionState -eq 'new') {
    [void]$sb.AppendLine("## Handoff from previous session (context only; task below)`n")
    [void]$sb.AppendLine($Handoff.Trim())
    [void]$sb.AppendLine("`n---`n## Task`n")
}
[void]$sb.AppendLine($Task.Trim())
$totalBytes = 0
foreach ($f in $IncludeFiles) {
    $p = if ([IO.Path]::IsPathRooted($f)) { $f } else { Join-Path $WorkDir $f }
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { Fail "IncludeFiles: file not found: $p" }
    $p = Get-RealPath (Resolve-Path -LiteralPath $p).ProviderPath   # follow symlinks, so the checks see the real file
    $totalBytes += (Get-Item -LiteralPath $p).Length
    if ($totalBytes -gt $MaxIncludeKB * 1KB) { Fail "IncludeFiles total exceeds the $MaxIncludeKB KB limit." }
    $name = Split-Path $p -Leaf
    if ($name -match $SecretPattern) { Fail "Refusing to include sensitive file: $name" }
    Assert-FileAllowed $p
    [void]$sb.AppendLine("`n---`n## File: $name`n``````")
    [void]$sb.AppendLine([IO.File]::ReadAllText($p, $utf8))
    [void]$sb.AppendLine('```')
}
if ($imageNames.Count -gt 0) {
    [void]$sb.AppendLine("`n---`n## Reference images (for generate_image ImagePaths)")
    foreach ($n in $imageNames) { [void]$sb.AppendLine("- $n") }
}
if ($Mode -eq 'discuss' -and -not $useSandbox -and -not ($sessionState -eq 'resumed' -and $prev.map)) {
    # discuss agent cannot list directories (agy 1.6.4 removed list/search tools): wrapper supplies the file list
    $map = if ($isGit) { @(& $Git -C $WorkDir -c core.quotepath=off ls-files --cached --others --exclude-standard) }
           else { @(Get-ChildItem -LiteralPath $WorkDir -File -Force | ForEach-Object Name) }
    $map = @($map | Where-Object { $_ -and (Split-Path $_ -Leaf) -notmatch $SecretPattern })
    if ($map.Count -gt 0) {
        [void]$sb.AppendLine("`n---`n## Project files (root: $WorkDir)`n")
        $map | Select-Object -First 600 | ForEach-Object { [void]$sb.AppendLine($_) }
        if ($map.Count -gt 600) { [void]$sb.AppendLine("... (+$($map.Count - 600) more files)") }
    }
}
$taskPath = Join-Path $TaskDir "$id.md"
[IO.File]::WriteAllText($taskPath, $sb.ToString(), $utf8)

$netNote = if ($Offline) {
    "You can run shell commands, but only inside a terminal sandbox: no network at all, no writes outside the project, .git is read-only (do not commit or switch branches). Use installed dependencies only (for uv projects 'uv run --offline ...')."
} else {
    "You can run shell commands, but only inside a terminal sandbox: network is limited to package registries (pypi.org, files.pythonhosted.org, registry.npmjs.org, github.com), no writes outside the project and package caches, .git is read-only (do not commit or switch branches). Install or sync dependencies (uv sync / uv add / npm install) only when the task needs them."
}
if ($AddDirFull.Count -gt 0) { $netNote += " Extra read-only reference folders: " + ($AddDirFull -join '; ') + "." }
switch ($Mode) {
    'discuss' {
        $instruction = "Your discussion request for this turn is in the UTF-8 file '$taskPath'. Read it first, then read the relevant project files with read_file (full paths; a file list is in the request when there is a project), and answer as a critical second-opinion partner. You may use search_web to check current documentation, versions or facts; cite sources and say that you saw search summaries, not the pages. Never put project content into search queries. You cannot modify files or run commands. ALWAYS end with a final text message."
    }
    'edit' {
        $instruction = "Your task for this turn is in the UTF-8 file '$taskPath'. Read that file first and carry out exactly what it says. Work in the current directory. Do not modify that task file. $netNote Use commands to run the project's tests, linters and type checkers and iterate until they pass. ALWAYS end with a final text message: a concise list of files changed and what/why, the exact verification commands you ran with their results, and anything still failing."
    }
    'image' {
        $instruction = "Your image request for this turn is in the UTF-8 file '$taskPath'. Read it first, then use generate_image to create the requested image(s); for edits or references pass the listed files via ImagePaths. Use short, descriptive ImageName values. ALWAYS end with a final text message listing each ImageName and what it shows."
    }
    default {
        $instruction = "Your task for this turn is in the UTF-8 file '$taskPath'. Read that file first and carry out exactly what it says. Work in the current directory. Do not modify that task file. $netNote Use commands to back up your findings with evidence (run tests, reproduce bugs, inspect git history); never change project files. ALWAYS end with a final text message: your report with evidence (commands run and their results), plus anything still unverified."
    }
}
if ($Compact) { $instruction = "/compact Focus to keep: $Compact. Then: $instruction" }

# --- Per-session permissions (deny > ask > allow; ask = deny in headless) ----
$secretFiles = @()
if (-not $useSandbox) { $secretFiles += (Find-SecretFiles $RunDir).ToArray() }
foreach ($d in $AddDirFull) { $secretFiles += (Find-SecretFiles $d).ToArray() }
$deny = New-Object System.Collections.Generic.List[string]
$allow = New-Object System.Collections.Generic.List[string]
if ($ShellOn) {
    # Shell runs only inside agy's terminal sandbox (AppContainer: .git read-only, no outside access); unsandboxed commands are blocked
    if ($Power -eq 'workflow') {
        # Only for -Power workflow: agy's workflow script (agent()/parallel() DSL) must run outside the sandbox.
        # The permission target is the script text; no deny rule, only allow scripts containing 'agent('.
        # Unmatched unsandboxed requests stay 'ask' -> auto-denied in headless mode.
        $allow.Add('command(regex:(?s).*\bagent\(.*)')
    } else {
        # agy 1.6.4 ignores this rule as invalid (kept for older versions). Actual enforcement: with no matching allow rule,
        # unsandboxed requests default to 'ask', which auto-denies in headless mode. Never add a command(*) allow rule.
        $deny.Add('unsandboxed(*)')
    }
    # read_url domains are added to the sandbox network allowlist -> package registries only
    if (-not $Offline) { foreach ($d in $PkgDomains) { $allow.Add("read_url($d)") } }
} else {
    $deny.Add('command()')
}
if ($Mode -eq 'image') { $deny.Add("write_file($RunDir)") }
$deny.Add("write_file($TaskDir)")
if (Test-Path -LiteralPath "$RunDir\.git") { $deny.Add("write_file($RunDir\.git)") }   # in a worktree, .git is a file
# plan: --mode plan alone is not enforced; review -Power: default agy agent has file edit tools
if ($Mode -in @('discuss','plan') -or ($Mode -eq 'review' -and $Power)) { $deny.Add("write_file($RunDir)") }
foreach ($s in $secretFiles) { $deny.Add("read_file($s)"); $deny.Add("write_file($s)") }
foreach ($d in $AddDirFull) { $deny.Add("write_file($d)"); $allow.Add("read_file($d)") }
foreach ($m in $Mcp) { $allow.Add("mcp($m)") }   # unlisted MCP tools stay 'ask' -> denied in headless mode
$writeKeep = @($RunDir); $readKeep = @($RunDir, $TaskDir) + $AddDirFull
if ($gitCommon -and -not (Test-Inside $gitCommon $RunDir)) { $readKeep += $gitCommon }   # worktree / subfolder: allow reading git history
$userTools = @(); $caches = @()
if ($ShellOn) {
    # The sandbox shell can ONLY write to the working folder; outside it can only read PATH and system folders
    # (allow write_file and --add-dir do not make external folders writable in the sandbox). Package caches therefore
    # live inside the project under .agy-cache\, hidden locally via .git\info\exclude (never committed).
    # Env vars apply only to this wrapper process and agy; the user's shell is unaffected.
    $sbxCache = Join-Path $RunDir '.agy-cache'
    foreach ($kv in @(@('UV_CACHE_DIR','uv'), @('PIP_CACHE_DIR','pip'), @('npm_config_cache','npm'), @('UV_PYTHON_INSTALL_DIR','uv-python'))) {
        Set-Item -Path "env:$($kv[0])" -Value (Join-Path $sbxCache $kv[1])
    }
    $excl = if ($gitCommon) { Join-Path $gitCommon 'info\exclude' } else { $null }
    if ($excl -and -not ((Test-Path -LiteralPath $excl) -and (Select-String -LiteralPath $excl -SimpleMatch '.agy-cache/' -Quiet))) {
        New-Item -ItemType Directory -Force (Split-Path $excl) | Out-Null
        [IO.File]::AppendAllText($excl, "`n# agy-delegate sandbox package cache`n.agy-cache/`n", $utf8)
    }
    if ($Power -eq 'teamwork') {
        $tw = Join-Path $env:USERPROFILE 'teamwork_projects'
        New-Item -ItemType Directory -Force $tw | Out-Null
        $caches += $tw
    }
    $toolchain = Get-ToolchainDirs   # List[string] (returned with comma operator; wrapping in @() would yield a single element)
    $userTools = @((Get-UserToolchainDirs $toolchain).ToArray())
    foreach ($c in $caches) { $allow.Add("write_file($c)") }   # teamwork: for file tools (shell still cannot write outside)
    $writeKeep = @($writeKeep) + $caches + $userTools
    $readKeep  = @($readKeep) + $caches + @($toolchain.ToArray())
}
$wT = Get-OutsideDenyTargets $writeKeep
$rT = Get-OutsideDenyTargets $readKeep
if ($ShellOn) {
    # Sandbox translates denies into filesystem mounts: existing folders only, "D:\" format, system folders readable
    $wT = Select-SandboxSafeTargets $wT $false
    $rT = Select-SandboxSafeTargets $rT $true
}
foreach ($t in $wT) { $deny.Add("write_file($t)") }
foreach ($t in $rT) { $deny.Add("read_file($t)") }
$settingsPath = Join-Path $TaskDir "$id.settings.json"
# Set toolPermission explicitly so a global always-proceed setting cannot bypass deny rules
$perm = @{ deny = $deny.ToArray() }
if ($allow.Count -gt 0) { $perm.allow = $allow.ToArray() }
$sessSettings = @{ toolPermission = 'request-review'; permissions = $perm }
if ($ShellOn) { $sessSettings.toolPermission = 'proceed-in-sandbox'; $sessSettings.enableTerminalSandbox = $true }
[IO.File]::WriteAllText($settingsPath, ($sessSettings | ConvertTo-Json -Depth 5), $utf8)

# -Mcp: per-run copy of the minimal agent (inheritMcp: true + MCP tools); permissions open only listed tools
$tempAgent = $null
if ($Mcp.Count -gt 0 -and $AgentName) {
    $src = [IO.File]::ReadAllText((Join-Path $AgentDir "$AgentName.md"), $utf8)
    $runAgent = "agy-run-$($id.Substring(9))"
    $src = $src -replace '(?m)^name:.*$', "name: $runAgent" -replace '(?m)^inheritMcp:.*$', 'inheritMcp: true'
    $src = [regex]::Replace($src, '(?s)(tools:\r?\n(?:  - [^\n]+\n)+)', { param($mm) $mm.Groups[1].Value + "  - call_mcp_tool`n  - list_resources`n  - read_resource`n" }, 1)
    if ($src -notmatch 'call_mcp_tool' -or $src -notmatch '(?m)^inheritMcp: true') { Fail "-Mcp: agent definition does not match expected format: $AgentName" }
    $tempAgent = Join-Path $AgentDir "$runAgent.md"
    $AgentName = $runAgent
}
$agentShown = if ($AgentName) { $AgentName } else { "default($PowerCmd)" }
# --- Run (stream-json -> live log) -------------------------------------------
$agyMode = if ($Mode -eq 'plan') { 'plan' } else { 'accept-edits' }
$argList = @('--model', $Model)
if ($AgentName) { $argList += @('--agent', $AgentName) }
# No --print-timeout: when set, agy does not wait for background jobs (research subagent, swarm workers).
# Wrapper enforces timeouts (-TimeoutSec / -StallSec).
# StallSec applies only before the first step: if an MCP server fails to connect, agy hangs before calling the model.
$argList += @('--mode', $agyMode, '--settings', $settingsPath, '--add-dir', $TaskDir, '--output-format', 'stream-json')
foreach ($d in $AddDirFull) { $argList += @('--add-dir', $d) }
if ($convId) { $argList += @('--conversation', $convId) }
if ($JsonSchema) {
    $argList += @('--json-schema', (Resolve-Path -LiteralPath $JsonSchema).ProviderPath)
}
if ($Power -eq 'workflow') {
    $instruction += " Only the workflow script itself may run outside the sandbox. Inside the script use only agent()/parallel() orchestration: no direct file system, network, subprocess or os calls. Every shell command must run in the sandbox."
}
if ($Power) { $instruction = "$PowerCmd $instruction" }
elseif (-not $Compact) { $argList += '--disable-slash-commands' }
$argList += "-p=$instruction"
$argStr = ($argList | ForEach-Object { Quote-Arg $_ }) -join ' '

$outFile = Join-Path $RunsDir "$id.ndjson"
$errFile = Join-Path $RunsDir "$id.stderr.txt"
Write-Live ("> {0} | model={1} agent={2} | session={3}{4} | {5}" -f $Mode, $Model, $agentShown, $sessionState, $(if ($Compact) { ' +compact' } else { '' }), $RunDir)

# Compaction threshold: convert "%" to an absolute count when window is known (Neon/Helium 512K); otherwise pass "%" as-is
# (agy 1.6.4 accepts "80%"; an absolute count is safe under either interpretation)
$compactVal = $CompactAt
if ($CompactAt -match '^(\d+)%$' -and $Window) { $compactVal = [string][int]($Window * [int]$Matches[1] / 100) }
$oldCompact = $env:AGY_CLI_AUTO_COMPACT_OVERRIDE
# --- Session lock (two concurrent runs on the same conversation hang agy) ----
# CreateNew is atomic; try starts immediately so lock and temp agent are always cleaned up on error
$lockFile = $null; $proc = $null
if (-not $NoSession) {
    $lk = Join-Path $RunsDir ("session-{0}.lock" -f (Get-ShortHash $sessKey))
    foreach ($attempt in 1, 2) {
        try {
            $fs = [IO.File]::Open($lk, 'CreateNew', 'Write', 'Read')
            try { $lb = $utf8.GetBytes("$id|$PID"); $fs.Write($lb, 0, $lb.Length) } finally { $fs.Dispose() }
            $lockFile = $lk; break
        } catch [IO.IOException] {
            # Lock stores "id|PID"; if the owner is not a powershell process (killed wrapper), the lock is stale
            $owner = 0
            [void][int]::TryParse(((Get-Content -LiteralPath $lk -Raw -ErrorAction SilentlyContinue) -split '\|')[1], [ref]$owner)
            $op = if ($owner) { Get-Process -Id $owner -ErrorAction SilentlyContinue } else { $null }
            $fresh = (Test-Path -LiteralPath $lk) -and ((Get-Date) - (Get-Item -LiteralPath $lk).LastWriteTime).TotalSeconds -lt 5
            if (($op -and $op.ProcessName -match '^(powershell|pwsh)') -or (-not $owner -and $fresh) -or $attempt -eq 2) {
                Fail "This project/mode session is busy in another run (PID $owner). Wait or pass -NoSession for parallel jobs."
            }
            Remove-Item -LiteralPath $lk -Force -ErrorAction SilentlyContinue
        }
    }
}
try {
if ($tempAgent) { [IO.File]::WriteAllText($tempAgent, $src, $utf8) }
if ($compactVal) { $env:AGY_CLI_AUTO_COMPACT_OVERRIDE = $compactVal }
$stdinFile = Join-Path $RunsDir 'empty-stdin.txt'
if (-not (Test-Path -LiteralPath $stdinFile)) { [IO.File]::WriteAllText($stdinFile, '') }

# Proactive quota measurement (before) + git snapshot in shell modes (detects any .git tampering)
$qBefore = Get-Quota
if ($qBefore) { Write-Live ("  quota (before): 5h {0:N1}% | weekly {1:N1}% | 5h resets {2}" -f ($qBefore.h*100), ($qBefore.w*100), (Format-Reset $qBefore.hReset)) }
function Get-GitSnapshot($dir) {
    $ErrorActionPreference = 'Continue'
    $hooks = Join-Path $gitCommon 'hooks'
    $hookSig = if (Test-Path -LiteralPath $hooks) { (Get-ChildItem -LiteralPath $hooks -File | ForEach-Object { "$($_.Name):$($_.Length):$($_.LastWriteTimeUtc.Ticks)" }) -join ';' } else { '' }
    $cfgSig = (@((Join-Path $gitCommon 'config'), (Join-Path $gitDir 'config.worktree'), (Join-Path $dir '.git')) | ForEach-Object {
        if (Test-Path -LiteralPath $_ -PathType Leaf) { (Get-FileHash -LiteralPath $_ -Algorithm SHA1).Hash } else { '-' } }) -join ','
    return "{0}|{1}|{2}|{3}" -f (& $Git -C $dir rev-parse HEAD 2>$null), (& $Git -C $dir rev-parse --abbrev-ref HEAD 2>$null), $cfgSig, $hookSig
}
$gitBefore = if ($ShellOn -and $isGit -and -not $useSandbox) { Get-GitSnapshot $WorkDir } else { $null }
$imgStart = Get-Date
$sw = [Diagnostics.Stopwatch]::StartNew()
$proc = Start-Process -FilePath $Agy -ArgumentList $argStr -WorkingDirectory ([Management.Automation.WildcardPattern]::Escape($RunDir)) -NoNewWindow -PassThru `
        -RedirectStandardOutput $outFile -RedirectStandardError $errFile -RedirectStandardInput $stdinFile
$null = $proc.Handle   # acquire handle early so ExitCode remains readable
$env:AGY_CLI_AUTO_COMPACT_OVERRIDE = $oldCompact

$decoder = $utf8.GetDecoder()   # prevents splitting multi-byte UTF-8 characters across chunk boundaries
$state = @{ pos = 0L; tail = ''; conv = $null; initAt = $null; firstStep = $false; cmds = New-Object System.Collections.Generic.List[string]; wfCmds = 0
            result = $null; denials = 0; taskBlocked = $false; denyMsgs = New-Object System.Collections.Generic.List[string]
            ctx = 0; tools = 0; checkpoints = 0; text = New-Object System.Text.StringBuilder }

function Format-ToolParams($params) {
    if (-not $params) { return '' }
    foreach ($k in 'CommandLine','AbsolutePath','TargetFile','Path','DirectoryPath','SearchPath','SearchDirectory','Query','Pattern','Url','ImageName') {
        $v = $params.$k
        if ($v) { return [string]$v }
    }
    $j = (($params | ConvertTo-Json -Compress -Depth 2) -replace '\s+', ' ')
    return $j.Substring(0, [Math]::Min(120, $j.Length))
}
function Read-Events {
    if (-not (Test-Path -LiteralPath $outFile)) { return }
    $fs = [IO.File]::Open($outFile, 'Open', 'Read', 'ReadWrite')
    try {
        if ($fs.Length -le $state.pos) { return }
        [void]$fs.Seek($state.pos, 'Begin')
        $buf = New-Object byte[] ($fs.Length - $state.pos)
        $n = $fs.Read($buf, 0, $buf.Length)
        $state.pos += $n
    } finally { $fs.Dispose() }
    $chars = New-Object char[] ($utf8.GetMaxCharCount($n))
    $cn = $decoder.GetChars($buf, 0, $n, $chars, 0)
    $chunk = $state.tail + (New-Object string ($chars, 0, $cn))
    $lines = $chunk -split "`n"
    $state.tail = $lines[-1]
    if ($lines.Count -lt 2) { return }   # PS 5.1: $lines[0..-1] returns the same line twice
    foreach ($l in $lines[0..($lines.Count - 2)]) {
        $l = $l.Trim()
        if (-not $l.StartsWith('{')) { continue }
        try { $e = $l | ConvertFrom-Json } catch { continue }
        switch ($e.event) {
            'init' {
                $state.conv = $e.conversation_id; $state.initAt = $sw.Elapsed.TotalSeconds
                Write-Live ("  conversation {0} started" -f $e.conversation_id)
            }
            'step_update' {
                $s = $e.step_update
                if ($s.step_type -notin @('user_input','system_message')) { $state.firstStep = $true }
                if ($s.usage -and $s.step_type -eq 'agent_response') { $state.ctx = [int]$s.usage.input_tokens + [int]$s.usage.cache_read_tokens }
                if ($s.state -notin @('DONE','ERROR')) { continue }   # failed tool steps arrive as ERROR
                switch ($s.step_type) {
                    'user_input' { Write-Live '  - turn started' }
                    'tool' {
                        $state.tools++
                        $ti = $s.tool_info
                        Write-Live ("  [tool] {0} {1}" -f $s.tool_name, (Format-ToolParams $ti.parameters))
                        $err = if ($ti.error) { [string]$ti.error.message } else { '' }
                        # 'Permission denied' inside shell output (git's ~/.config warning, sandbox proxy line) is not a tool permission denial
                        if (-not $err -and $s.state -eq 'ERROR' -and $s.tool_name -notmatch 'command' -and "$($ti.output)" -match 'Permission denied') { $err = [string]$ti.output }
                        if ($s.tool_name -eq 'run_command') {
                            $cl = "$($ti.parameters.CommandLine)"
                            if ($cl -match '\bagent\(') { $state.wfCmds++ }
                            $code = if ("$($ti.output)$err" -match 'Command exited with code (-?\d+)') { $Matches[1] } else { '?' }
                            $state.cmds.Add(("[exit {0}] {1}" -f $code, (($cl -replace '\s+', ' ')[0..159] -join '')))
                        }
                        if ($err) {
                            Write-Live ("     [err] {0}" -f ($err.Substring(0, [Math]::Min(220, $err.Length))))
                            # 'Command exited with code 0' = command succeeded; 'Permission denied' in text is git/proxy noise
                            if ($err -match 'Permission denied|permission check failed' -and $err -notmatch 'Command exited with code 0\b') {
                                $state.denials++
                                if ($state.denyMsgs.Count -lt 5) { $state.denyMsgs.Add($err.Substring(0, [Math]::Min(300, $err.Length))) }
                                if ($err -like "*$(Split-Path $taskPath -Leaf)*") { $state.taskBlocked = $true }
                            }
                        }
                    }
                    'agent_response' {
                        if ($s.text_delta) {
                            [void]$state.text.Append($s.text_delta)
                            $t = ($s.text_delta -replace '\s+', ' ').Trim()
                            if ($t) { Write-Live ("  [msg] {0}" -f $t.Substring(0, [Math]::Min(200, $t.Length))) }
                        }
                        Write-Live ("     ctx~{0:N0} tok" -f $state.ctx)
                    }
                    'checkpoint' { $state.checkpoints++; Write-Live '  [compact] checkpoint (compaction)' }
                }
                if ($s.subagent_info) { Write-Live ("  [subagent] {0}" -f (($s.subagent_info.subagents | ForEach-Object { $_.type_name }) -join ', ')) }
            }
            'result' { $state.result = $e.result }
        }
    }
}

$killReason = $null
while (-not $proc.HasExited) {
    Start-Sleep -Milliseconds 1500
    Read-Events
    $el = $sw.Elapsed.TotalSeconds
    if ($el -gt $TimeoutSec) { $killReason = 'TIMEOUT' }
    elseif ($state.initAt -and -not $state.firstStep -and ($el - $state.initAt) -gt $StallSec) { $killReason = 'STALLED' }
    elseif (-not $state.initAt -and $el -gt $StallSec) { $killReason = 'STALLED' }
    if ($killReason) {
        Write-Live ("  [kill] {0}: terminating process ({1:N0}s)" -f $killReason, $el)
        & taskkill /T /F /PID $proc.Id 2>$null | Out-Null
        break
    }
}
$proc.WaitForExit(10000) | Out-Null
Start-Sleep -Milliseconds 300
Read-Events
$sw.Stop()
$exit = if ($proc.HasExited) { $proc.ExitCode } else { -1 }
$stderr = if (Test-Path -LiteralPath $errFile) { [IO.File]::ReadAllText($errFile, $utf8) } else { '' }
} finally {
    # Always clean up on error/cancel: release lock, remove temp agent, restore env var, kill lingering agy
    if ($lockFile) { Remove-Item -LiteralPath $lockFile -Force -ErrorAction SilentlyContinue }
    if ($tempAgent) { Remove-Item -LiteralPath $tempAgent -Force -ErrorAction SilentlyContinue }
    $env:AGY_CLI_AUTO_COMPACT_OVERRIDE = $oldCompact
    if ($proc -and -not $proc.HasExited) { & taskkill /T /F /PID $proc.Id 2>$null | Out-Null }
}

$res = $state.result
$status = if ($killReason) { $killReason } elseif ($res) { [string]$res.status } else { "EXIT_$exit" }
if ($status -eq 'SUCCESS' -and $state.taskBlocked) { $status = 'BLOCKED' }
if ($stderr -match '(?i)soft-den|was denied|not allowed') { $state.denials++ }
if ($res -and $res.denied_actions) { $state.denials += @($res.denied_actions).Count }
$convLost = ($stderr -match '(?i)conversation\b.{0,100}\bnot found') -or ($res -and "$($res.error)" -match '(?i)conversation\b.{0,100}\bnot found')
if ($convLost) { $status = 'CONV_LOST' }
$conv = if ($res -and $res.conversation_id) { $res.conversation_id } else { $state.conv }

$response = if ($res -and $res.response) { [string]$res.response } else { $state.text.ToString() }
if (-not $JsonSchema) { $response = $response -replace '^\s*\{\}\s*(\r?\n|$)', '' }   # empty output from finish tool
if ([string]::IsNullOrWhiteSpace($response)) {
    if ($status -eq 'SUCCESS') { $status = 'NO_RESPONSE' }   # a turn ending with no reply after a denied tool is not a success
    $errTail = (($stderr.Trim() -split "`n") | Select-Object -Last 3) -join ' | '
    $response = "(agy left no final message. status=$status. stderr: $errTail)"
}
$respPath = Join-Path $RespDir "$id.md"
[IO.File]::WriteAllText($respPath, $response, $utf8)

# Toolchain folders are writable in the sandbox: find files created/modified during the run (.pyc counted separately)
$toolHits = @(); $toolPyc = 0; $scanNotes = @()
if ($userTools.Count -gt 0) {
    $allHits = @((Find-ToolchainChanges $userTools $imgStart.AddSeconds(-2)).ToArray())
    $toolPyc = @($allHits | Where-Object { $_ -like '*.pyc' }).Count
    $scanNotes = @($allHits | Where-Object { $_ -like '(*' })   # truncated/unreadable scan: not a change, but audit is incomplete
    $toolHits = @($allHits | Where-Object { $_ -notlike '*.pyc' -and $_ -notlike '(*' })
}
$changed = $false
if ($Mode -in @('review','edit','plan') -and -not $useSandbox -and $isGit) { $changed = Get-GitDirty $WorkDir }
$gitTampered = $false
if ($gitBefore) { $gitTampered = ((Get-GitSnapshot $WorkDir) -ne $gitBefore) }

# image: generated images are written to the conversation's artifacts folder -> copy to output folder
$savedImages = @()
if ($Mode -eq 'image' -and $conv) {
    $artDir = Join-Path $BrainDir $conv
    if (Test-Path -LiteralPath $artDir) {
        $dest = if ($OutDir) { $OutDir } else { Join-Path $ImgRoot $id }
        $found = Get-ChildItem -LiteralPath $artDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.(png|jpe?g|webp)$' } |   # -Include is ignored with -LiteralPath in PS 5.1
                 Where-Object { $_.LastWriteTime -ge $imgStart.AddSeconds(-5) }
        if ($found) {
            New-Item -ItemType Directory -Force $dest | Out-Null
            foreach ($f in $found) { Copy-Item -LiteralPath $f.FullName -Destination $dest -Force; $savedImages += (Join-Path $dest $f.Name) }
        }
    }
}

# --- Session record ----------------------------------------------------------
$turns = 0
if ($convLost -and -not $NoSession) {
    Update-Session $sessKey $null
} elseif (-not $NoSession -and $conv) {
    $turns = if ($sessionState -eq 'resumed' -and $prev.turns) { [int]$prev.turns + 1 } else { 1 }
    $created = if ($sessionState -eq 'resumed' -and $prev.created) { $prev.created } else { (Get-Date).ToString('s') }
    Update-Session $sessKey ([ordered]@{ conv = $conv; family = $Family; workdir = $WorkDir; rundir = $RunDir; model = $Model
                                      created = $created; last = (Get-Date).ToString('s'); turns = $turns; ctx = $state.ctx; map = $true
                                      tree = $(if ($Mode -eq 'edit') { Get-TreeHash $WorkDir } elseif ($sessionState -eq 'resumed') { $prev.tree } else { $null }) })
}

# --- Quota (spends no model quota) -------------------------------------------
$quota = ''
$qAfter = Get-Quota
$ErrorActionPreference = 'Stop'
if ($qAfter) {
    $quota = "{0} quota: 5h {1:N1}% | weekly {2:N1}%" -f $(if ($PoolName -like 'Claude*') { 'Claude' } else { 'Gemini' }), ($qAfter.h * 100), ($qAfter.w * 100)
    if ($qBefore -and $qAfter.h -le $qBefore.h) { $quota += " (this run: 5h -{0:N2}%, weekly -{1:N2}%)" -f (($qBefore.h - $qAfter.h) * 100), (($qBefore.w - $qAfter.w) * 100) }
    $quota += " | 5h resets $(Format-Reset $qAfter.hReset)"
}

# --- Log ---------------------------------------------------------------------
$today = (Get-Date).ToString('yyyy-MM-dd')
$u = if ($res) { $res.usage } else { $null }
$entry = [ordered]@{
    date = $today; ts = (Get-Date).ToString('s'); id = $id; model = $Model; agent = $AgentName; mode = $Mode
    workdir = $WorkDir; rundir = $RunDir; sandbox = $useSandbox; session = $sessionState; turns = $turns
    status = $status; exit = $exit; seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1); task_chars = $sb.Length
    input_tok = if ($u) { $u.input_tokens } else { $null }; cache_tok = if ($u) { $u.cache_read_tokens } else { $null }
    output_tok = if ($u) { $u.output_tokens } else { $null }; ctx = $state.ctx; tools = $state.tools
    denials = $state.denials; checkpoints = $state.checkpoints; changed = $changed; conv_id = $conv
    plugins = [bool]$Plugins; git_tampered = $gitTampered; images = $savedImages.Count
    tool_changes = $toolHits.Count; tool_pyc = $toolPyc
    power = $Power; pool = $PoolName.TrimEnd('*'); offline = [bool]$Offline; add_dirs = $AddDirFull.Count; mcp = ($Mcp -join ',')
    q5h_before = if ($qBefore) { $qBefore.h } else { $null }; q5h_after = if ($qAfter) { $qAfter.h } else { $null }
    qw_before = if ($qBefore) { $qBefore.w } else { $null }; qw_after = if ($qAfter) { $qAfter.w } else { $null }
}
Use-StateLock { [IO.File]::AppendAllText($LogFile, ($entry | ConvertTo-Json -Compress) + "`r`n", $utf8) }
$todayCount = @(Get-Content -LiteralPath $LogFile -Encoding UTF8 | Where-Object { $_ -like "*`"date`":`"$today`"*" }).Count
$ctxTxt = if ($Window) { "{0:N0}K ({1:P0} / 512K)" -f ($state.ctx / 1000), ($state.ctx / $Window) } else { "{0:N0}K" -f ($state.ctx / 1000) }
Write-Live ("[done] {0} | {1:N0}s | ctx {2} | denials {3} | {4}" -f $status, $entry.seconds, $ctxTxt, $state.denials, $quota)

# --- Output ------------------------------------------------------------------
$convShort = if ($conv) { $conv.Substring(0, 8) } else { '-' }
"=== agy-delegate [$id] status=$status model=$Model mode=$Mode agent=$agentShown session=$sessionState$(if ($turns) { " (turn $turns)" }) conv=$convShort"
"=== time=$($entry.seconds)s ctx=$ctxTxt in=$($entry.input_tok) cache=$($entry.cache_tok) out=$($entry.output_tok) tools=$($state.tools) denials=$($state.denials) checkpoint=$($state.checkpoints) | $quota | today=$todayCount"
"=== response file: $respPath"
if ($useSandbox) { "=== sandbox: $RunDir" }
if ($secretFiles.Count -gt 0) { "=== $($secretFiles.Count) sensitive file(s) denied to agy: " + (($secretFiles | ForEach-Object { Split-Path $_ -Leaf }) -join ', ') }
if ($status -eq 'NO_RESPONSE') { "!!! NO_RESPONSE: agy finished without a response. Ignore result; check permission denials for cause." }
if ($status -eq 'BLOCKED') { "!!! BLOCKED: agy could not read the task file (permission denied). Result is invalid." }
elseif ($state.denials -gt 0) { "!!! $($state.denials) permission denial(s) occurred; result may be incomplete:"; $state.denyMsgs | ForEach-Object { "    - $_" } }
if ($killReason) { "!!! $killReason`: agy terminated (StallSec=$StallSec, TimeoutSec=$TimeoutSec). Live log: $LiveLog" }
if ($convLost) { "!!! CONV_LOST: agy could not find the saved conversation; session cleared. $(if ($Fix) { '-Fix can no longer be used; fix or revert changes manually.' } else { 'Re-run the same command (starts a new session; pass -Handoff if needed).' })" }
if ($toolHits.Count -gt 0) {
    "!!! TOOLCHAIN CHANGED: $($toolHits.Count) file(s) created/modified during run (Python/uv/npm etc.). Inspect/remove unless an intentional package install:"
    $toolHits | Select-Object -First 30 | ForEach-Object { "    - $_" }
    if ($toolHits.Count -gt 30) { "    ... (+$($toolHits.Count - 30); full list not in log, re-scan)" }
}
if ($scanNotes.Count -gt 0) { "!!! Toolchain scan INCOMPLETE (some folders were not audited): " + ($scanNotes -join ' ') }
if ($toolPyc -gt 0) { "=== $toolPyc .pyc cache file(s) written in toolchain folders (normal Python behavior)" }
if ($Power -eq 'workflow') {
    if ($state.wfCmds -gt 0) { "!!! $($state.wfCmds) shell command(s) contain 'agent('; workflow allow rule can run them outside the sandbox. Inspect raw events: $outFile" }
    # The Script parameter in stream events is truncated; full text lives in agy's transcript_full.jsonl
    $wfScripts = @()
    $wfLog = "$env:USERPROFILE\.gemini\antigravity-cli\brain\$($state.conv)\.system_generated\logs\transcript_full.jsonl"
    if ($state.conv -and (Test-Path -LiteralPath $wfLog)) {
        foreach ($ln in (Get-Content -LiteralPath $wfLog -Encoding UTF8)) {
            if ($ln -notmatch 'run_workflow') { continue }
            foreach ($m in [regex]::Matches($ln, '"Script":\s*"((?:[^"\\]|\\.)*)"')) {
                try { $wfScripts += (ConvertFrom-Json ('{"s":"' + $m.Groups[1].Value + '"}')).s } catch { $wfScripts += $m.Groups[1].Value }
            }
        }
    }
    $wfScripts = @($wfScripts | Select-Object -Unique)
    if ($wfScripts.Count -gt 0) {
        $wfFile = Join-Path (Split-Path $outFile) "$id.workflow.py.txt"
        [IO.File]::WriteAllText($wfFile, ($wfScripts -join "`n`n# ---- next script ----`n`n"), $utf8)
        "!!! OUTSIDE SANDBOX: -Power workflow requested running $($wfScripts.Count) script(s) outside the sandbox. Full text: $wfFile"
        $wfRisk = @($wfScripts | ForEach-Object { [regex]::Matches($_, '\b(os\.|(import|open|exec|eval|subprocess|socket|requests|urllib|__\w+__)(?!\w))') } | ForEach-Object Value | Select-Object -Unique)
        if ($wfRisk.Count -gt 0) { "!!! Script contains non-agent()/parallel() calls; inform the user: $($wfRisk -join ', ')" }
    } else { "!!! -Power workflow: no executed script text found (no script may have run). Raw events: $outFile" }
}
if ($gitTampered) { "!!! GIT CHANGED: HEAD/branch/.git config/hooks changed during the run. Check 'git log -3' and '.git\hooks'." }
if ($Mode -eq 'image') {
    if ($savedImages.Count -gt 0) { "=== images ($($savedImages.Count)):"; $savedImages | ForEach-Object { "    $_" } }
    else { "!!! No image file found (generation may have failed; check response)." }
}
""
$response
$ErrorActionPreference = 'Continue'   # git warnings (LF/CRLF) write to stderr; do not abort
if ($Mode -eq 'review' -and $changed) {
    ""
    "!!! WARNING: agy MODIFIED files in review mode. Check (git diff) and revert if unwanted:"
    & $Git -C $WorkDir status --short 2>$null
}
if ($Mode -eq 'edit') {
    ""
    "=== git changes (review):"
    & $Git -C $WorkDir status --short 2>$null
    & $Git -C $WorkDir diff --stat 2>$null
    $files = @(& $Git -C $WorkDir -c core.quotepath=off status --porcelain -uall 2>$null | ForEach-Object { $_.Substring(3) -replace '^.* -> ', '' } | ForEach-Object { $_.Trim('"') })
    ""
    "=== last commands run in the sandbox (stream log, not Gemini's claim):"
    if ($state.cmds.Count -gt 0) { $state.cmds | Select-Object -Last 8 | ForEach-Object { "    $_" } } else { "    (no commands run: unverified work)" }
    # Read first: sensitive files + added lines with process/network/dynamic code/skipped tests
    $riskName = '(?i)(^|/)(\.github|\.husky|migrations?|auth|security)(/|$)|(^|/)(package\.json|pyproject\.toml|setup\.(py|cfg)|conftest\.py|Dockerfile|Makefile|docker-compose[^/]*|[^/]*lock(\.json|\.yaml)?|\.pre-commit-config\.yaml|[^/]*\.(ps1|sh|bat|cmd|sql))$|auth|login|permission|payment|crypt|token'
    $riskLine = '(?i)subprocess|os\.(system|popen|remove|environ)|child_process|\beval\s*\(|\bexec\s*\(|shutil\.rmtree|requests\.|urllib|fetch\s*\(|socket|pickle|process\.env|@?pytest\.mark\.(skip|xfail)|\b(it|test|describe)\.skip|unittest\.skip|#\s*(noqa|type:\s*ignore)|eslint-disable|@ts-(ignore|expect-error)'
    $hits = New-Object System.Collections.Generic.List[string]
    foreach ($f in $files) { if ($f -match $riskName) { $hits.Add("file: $f") } }
    $cur = ''
    foreach ($ln in @(& $Git -C $WorkDir -c core.quotepath=off diff --unified=0 --no-color --no-ext-diff 2>$null)) {
        if ($ln -like '+++ *') { $cur = $ln.Substring(4) -replace '^b/', '' }
        elseif ($ln -like '+*' -and $ln -match $riskLine) { $hits.Add("line: $cur : $($ln.Substring(1).Trim())") }
    }
    foreach ($f in @(& $Git -C $WorkDir -c core.quotepath=off ls-files --others --exclude-standard 2>$null)) {
        $fp = Join-Path $WorkDir $f
        if ((Test-Path -LiteralPath $fp -PathType Leaf) -and (Get-Item -LiteralPath $fp).Length -lt 1MB) {
            Select-String -LiteralPath $fp -Pattern $riskLine -ErrorAction SilentlyContinue | Select-Object -First 10 | ForEach-Object { $hits.Add("line (new file): $f`:$($_.LineNumber) : $($_.Line.Trim())") }
        }
    }
    "=== READ FIRST ($($hits.Count)):"
    if ($hits.Count) { $hits | Select-Object -First 40 | ForEach-Object { "    " + $_.Substring(0, [Math]::Min(200, $_.Length)) } } else { "    (no risk pattern matched; still check public API and data format changes)" }
    if ($hits.Count -gt 40) { "    ... (+$($hits.Count - 40))" }
}
if ($status -ne 'SUCCESS') { exit 1 }
