# wifi-live.ps1
# Records the laptop's Wi-Fi traffic into 30-second capture files and hands each finished file
# to the Suricata container (docker-compose.wifi.yml). Run it in its own window and leave it open.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\wifi-live.ps1 -Interface 5 -Minutes 30
#
# It stops by itself after -Minutes, when eve.json in suricata-logs-wifi gets too big, or on Ctrl+C.
# The capture files contain your real traffic. They stay in pcaps\ and must never be uploaded.

param(
    [int]$Interface = 5,
    [int]$Minutes   = 30,
    [int]$MaxEveMB  = 150
)

$ErrorActionPreference = 'Stop'
$Host.UI.RawUI.WindowTitle = 'WIFI CAPTURE - leave open'

$root  = 'C:\Users\tayo\netwatch'
$cap   = Join-Path $root 'pcaps\wifi'
$ready = Join-Path $root 'pcaps\wifi-ready'
$logs  = Join-Path $root 'suricata-logs-wifi'
$eve   = Join-Path $logs 'eve.json'

function Say($msg, $color = 'White') { Write-Host $msg -ForegroundColor $color }

if ($Minutes -lt 1)   { $Minutes = 1 }
if ($Minutes -gt 120) { $Minutes = 120 }

# ---------- checks ----------
$dumpcap = 'C:\Program Files\Wireshark\dumpcap.exe'
if (-not (Test-Path $dumpcap)) { $dumpcap = 'C:\Program Files (x86)\Wireshark\dumpcap.exe' }
if (-not (Test-Path $dumpcap)) { Say 'dumpcap.exe not found.' Red; return }

$line = @(& $dumpcap -D | Where-Object { $_ -match "^$Interface\." }) | Select-Object -First 1
if (-not $line) { Say "Interface $Interface does not exist. Run: & '$dumpcap' -D" Red; return }
if ($line -notmatch 'Wi-Fi') { Say "Interface $Interface is not the Wi-Fi adapter ($($line -replace '\{[^}]*\}', '{...}')). Stopping." Red; return }

if (Get-Process -Name dumpcap -ErrorAction SilentlyContinue) {
    Say 'A dumpcap capture is already running. Close it first.' Yellow
    return
}

foreach ($d in @($cap, $ready, $logs)) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null; Say "Created $d" }
}

# ---------- start the capture ----------
$capArgs = @('-i', "$Interface", '-F', 'pcap', '-b', 'duration:30', '-w', (Join-Path $cap 'wifi.pcap'), '-q')
$p = Start-Process -FilePath $dumpcap -ArgumentList $capArgs -WindowStyle Hidden -PassThru
Start-Sleep -Seconds 3
if ($p.HasExited) { Say 'dumpcap stopped right away. Is the window running as Administrator?' Red; return }
Say "Capturing Wi-Fi (interface $Interface) for up to $Minutes minutes. Ctrl+C stops it." Green

function Move-Finished {
    # Every capture file except the newest one is finished, so hand it over.
    $files = @(Get-ChildItem -Path $cap -Filter '*.pcap' | Sort-Object LastWriteTime)
    $n = 0
    if ($files.Count -gt 1) {
        foreach ($f in $files[0..($files.Count - 2)]) {
            # a file can still be locked for a moment while dumpcap closes it; try again next round
            try { Move-Item -Path $f.FullName -Destination $ready -Force -ErrorAction Stop; $n++ }
            catch { }
        }
    }
    return $n
}

$handed = 0
$end = (Get-Date).AddMinutes($Minutes)
$lastShown = Get-Date
try {
    while ((Get-Date) -lt $end) {
        if ($p.HasExited) { Say 'dumpcap stopped unexpectedly.' Red; break }
        $handed += Move-Finished

        # delete handed-over files older than 20 minutes (Suricata finished with them long ago)
        Get-ChildItem -Path $ready -Filter '*.pcap' -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt (Get-Date).AddMinutes(-20) } |
            Remove-Item -Force -ErrorAction SilentlyContinue

        $eveMB = 0
        if (Test-Path $eve) { $eveMB = [math]::Round((Get-Item $eve).Length / 1MB, 1) }
        if ($eveMB -gt $MaxEveMB) { Say "eve.json is $eveMB MB, over the $MaxEveMB MB limit. Stopping." Yellow; break }

        if (((Get-Date) - $lastShown).TotalSeconds -ge 20) {
            $lastShown = Get-Date
            Say ("{0}  files handed over: {1}   eve.json: {2} MB" -f (Get-Date -Format 'HH:mm:ss'), $handed, $eveMB)
        }
        Start-Sleep -Seconds 5
    }
}
finally {
    if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 1
    # the last file is closed now, hand it over too
    $left = @(Get-ChildItem -Path $cap -Filter '*.pcap' -ErrorAction SilentlyContinue)
    foreach ($f in $left) { try { Move-Item -Path $f.FullName -Destination $ready -Force -ErrorAction Stop; $handed++ } catch { } }
    Say "Capture stopped. Files handed over in total: $handed" Yellow
}
