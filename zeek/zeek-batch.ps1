# zeek-batch.ps1
# NetWatch + Zeek: run Zeek over every Wi-Fi capture file inside a time window, one after another.
# Each capture file is 30 seconds long and its name holds its start time (local time), for example
#   wifi_00023_20261231152557.pcap  = started 2026-12-31 15:25:57
# Captures that already have a Zeek run are skipped. Zeek runs offline in a container with no network.
# After this finishes, send the new runs to the database with:  .\zeek\add-zeek-pipeline.ps1 -Pending
#
# Lives in the zeek folder. Run it from the netwatch folder:
#   .\zeek\zeek-batch.ps1                                           # the default window below
#   .\zeek\zeek-batch.ps1 -From 20261231152300 -To 20261231153200   # pick a window (yyyyMMddHHmmss)

param(
    [string]$From = '20261231152300',
    [string]$To   = '20261231153200'
)

# Docker writes progress to the error stream, so errors are checked through exit codes, not 'Stop'.
$ErrorActionPreference = 'Continue'
$root = 'C:\Users\tayo\netwatch'

function Say($msg, $color = 'White') { Write-Host $msg -ForegroundColor $color }

if (-not (Test-Path $root)) { Say "Project folder not found: $root" Red; return }
Set-Location $root

if (($From -notmatch '^\d{14}$') -or ($To -notmatch '^\d{14}$')) {
    Say 'From and To must be 14 digits, like 20261231152300 (year, month, day, hour, minute, second).' Red
    return
}

docker info *> $null
if ($LASTEXITCODE -ne 0) { Say 'Docker is not answering. Start Docker Desktop and run this again.' Red; return }

$zeekScript = Join-Path $root 'zeek\zeek.ps1'
if (-not (Test-Path $zeekScript)) { Say 'zeek\zeek.ps1 is not in the project. Install it first.' Red; return }

$pcapDir = Join-Path $root 'pcaps\wifi-ready'
if (-not (Test-Path $pcapDir)) { Say 'There is no pcaps\wifi-ready folder here.' Red; return }

# Find the capture files in the window.
$files = @(Get-ChildItem -Path $pcapDir -Filter 'wifi_*.pcap' -File -ErrorAction SilentlyContinue |
    ForEach-Object {
        if ($_.Name -match '^wifi_\d+_(\d{14})\.pcap$') {
            [pscustomobject]@{ File = $_; Stamp = $Matches[1] }
        }
    } |
    Where-Object { ([int64]$_.Stamp -ge [int64]$From) -and ([int64]$_.Stamp -le [int64]$To) } |
    Sort-Object Stamp)

if ($files.Count -eq 0) {
    Say "No capture files between $From and $To in pcaps\wifi-ready." Yellow
    Say 'They may already have been cleaned up. Tell me and we will pick another window.' Yellow
    return
}
if ($files.Count -gt 40) { Say ("{0} files is more than I expected. Use a narrower window." -f $files.Count) Red; return }
Say ("Capture files in the window: {0}" -f $files.Count) Cyan

# Skip captures that already have a Zeek run.
$existing = @(Get-ChildItem -Path (Join-Path $root 'zeek-logs') -Directory -ErrorAction SilentlyContinue |
    Where-Object { Test-Path (Join-Path $_.FullName 'conn.log') } | ForEach-Object { $_.Name })

$done = 0; $skipped = 0; $failed = 0
foreach ($item in $files) {
    $f = $item.File
    $has = $existing | Where-Object { $_.StartsWith($f.BaseName + '-') } | Select-Object -First 1
    if ($has) { Say ("  skip  {0} (already has a Zeek run)" -f $f.Name) DarkGray; $skipped++; continue }

    $before = @(Get-ChildItem -Path (Join-Path $root 'zeek-logs') -Directory -ErrorAction SilentlyContinue).Count
    & $zeekScript -Pcap $f.FullName *> $null
    $after = @(Get-ChildItem -Path (Join-Path $root 'zeek-logs') -Directory -ErrorAction SilentlyContinue).Count
    if ($after -gt $before) {
        Say ("  ok    {0}" -f $f.Name) Green; $done++
    } else {
        Say ("  FAILED {0}" -f $f.Name) Red; $failed++
    }
}

Say ""
Say ("Done: {0} new Zeek runs, {1} skipped, {2} failed." -f $done, $skipped, $failed) Green
if ($failed -gt 0) { Say 'For a failed file, run  .\zeek\zeek.ps1 -Pcap <full path>  on its own to see the error.' Yellow }
Say 'Next: send them to the database with  .\zeek\add-zeek-pipeline.ps1 -Pending' White
