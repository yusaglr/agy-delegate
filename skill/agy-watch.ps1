# agy-delegate live monitor: tails live.log (Ctrl+C to exit)
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
$log = Join-Path $env:USERPROFILE '.claude\agy-delegate\live.log'
if (-not (Test-Path $log)) { New-Item -ItemType File -Force $log | Out-Null }
$Host.UI.RawUI.WindowTitle = 'agy watch'
Write-Host "agy watch: $log" -ForegroundColor Cyan
Get-Content -Path $log -Wait -Tail 40 -Encoding UTF8
