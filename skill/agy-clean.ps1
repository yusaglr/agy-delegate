<#
.SYNOPSIS
  Lists old agy-delegate artifacts; deletes only when -Apply is passed.
.DESCRIPTION
  Scope: run-ID-prefixed items older than -Days under tasks, runs, responses, and sandbox,
  plus the old tail of live.log. Untouched: sessions.json, log.jsonl (quota metrics), images, per-project sandboxes.
#>
param([int] $Days = 14, [switch] $Apply)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object Text.UTF8Encoding $false
[Console]::OutputEncoding = $utf8
if ($Days -lt 1) { throw '-Days must be at least 1 (to avoid deleting running jobs).' }
$Base = Join-Path $env:USERPROFILE '.claude\agy-delegate'
$cut = (Get-Date).Date.AddDays(-$Days)
$total = 0; $n = 0
foreach ($d in 'tasks', 'runs', 'responses', 'sandbox') {
    $dir = Join-Path $Base $d
    if (-not (Test-Path $dir)) { continue }
    # Date is parsed from the run ID; non-ID names (per-project sandboxes, locks) do not match
    $old = @(Get-ChildItem -LiteralPath $dir -Force | Where-Object {
        $dt = [datetime]::MinValue
        $_.Name -match '^(\d{8})-\d{6}-[0-9a-f]{6}' -and
        [datetime]::TryParseExact($Matches[1], 'yyyyMMdd', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$dt) -and
        $dt -lt $cut -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) })
    $size = 0; foreach ($o in $old) { $size += (Get-ChildItem -LiteralPath $o.FullName -Recurse -File -Force | Measure-Object Length -Sum).Sum }
    "{0,-10} {1,4} items  {2,7:N2} MB{3}" -f $d, $old.Count, ($size / 1MB), $(if ($old.Count) { $nm = @($old.Name | Sort-Object); "  ($($nm[0].Substring(0,8)) - $($nm[-1].Substring(0,8)))" })
    $total += $size; $n += $old.Count
    if ($Apply) { foreach ($o in $old) { Remove-Item -LiteralPath $o.FullName -Recurse -Force } }
}
$live = Join-Path $Base 'live.log'
if ((Test-Path $live) -and (Get-Item $live).Length -gt 1MB) {
    "live.log   will be trimmed to last 2000 lines ($([math]::Round((Get-Item $live).Length / 1MB, 1)) MB)"
    if ($Apply) { $keep = [IO.File]::ReadAllLines($live, $utf8) | Select-Object -Last 2000; [IO.File]::WriteAllLines($live, [string[]]$keep, $utf8) }
}
"{0}: {1} items, {2:N2} MB (before {3})" -f $(if ($Apply) { 'Deleted' } else { 'Would delete (dry run; pass -Apply)' }), $n, ($total / 1MB), $cut.ToString('yyyy-MM-dd')
