# zeek.ps1
# NetWatch + Zeek: run Zeek once over a saved capture file (offline) and look at the logs it writes.
# Nothing else in NetWatch is touched. Zeek runs in a throwaway container with NO network access.
#
# Lives in the zeek folder of the project. Usage (from C:\Users\tayo\netwatch):
#   .\zeek\zeek.ps1                       # uses the newest capture file under .\pcaps
#   .\zeek\zeek.ps1 -Pcap "C:\path\to\file.pcap"   # or pick one yourself

param(
    [string]$Pcap  = "",
    # Zeek 9.0.2, pinned by digest so every run uses exactly the same build
    [string]$Image = "zeek/zeek@sha256:3e411089767bdcb3c5e6c07c1326d8bbad95a7a5515c7fc345ca48373ca66366"
)

# Continue (not Stop) so a failed docker command does not throw; every step below checks for itself.
$ErrorActionPreference = "Continue"

function Fail([string]$Message) {
    Write-Host ""
    Write-Host "STOPPED: $Message" -ForegroundColor Red
    return
}

# 0. Work from the folder this script lives in.
if ([string]::IsNullOrEmpty($PSScriptRoot)) {
    Fail "Run this as a saved file from the netwatch folder, not pasted into the console."
    return
}
# This script lives in the zeek folder; the project root (the folder with docker-compose.yml) is one level up.
# It also works if it is placed directly in the project root.
$root = $PSScriptRoot
if (-not (Test-Path (Join-Path $root "docker-compose.yml"))) { $root = Split-Path -Parent $PSScriptRoot }
if (-not (Test-Path (Join-Path $root "docker-compose.yml"))) {
    Fail "Could not find the netwatch project folder (the one with docker-compose.yml)."
    return
}
Set-Location -Path $root
Write-Host "Folder: $root"

# 1. Docker must be running.
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Fail "The docker command was not found. Start Docker Desktop and open a new PowerShell window."
    return
}
$null = docker info 2>&1
if ($LASTEXITCODE -ne 0) {
    Fail "Docker is not running. Start Docker Desktop, wait until it says it is running, then run this again."
    return
}
Write-Host "Docker: running" -ForegroundColor Green

# 2. Pick the capture file.
if ($Pcap -ne "") {
    if (-not (Test-Path -LiteralPath $Pcap -PathType Leaf)) {
        Fail "That file does not exist: $Pcap"
        return
    }
    $pcapFile = Get-Item -LiteralPath $Pcap
} else {
    $pcapRoot = Join-Path $root "pcaps"
    if (-not (Test-Path -LiteralPath $pcapRoot -PathType Container)) {
        Fail "There is no 'pcaps' folder here. Run again with -Pcap and the full path to a .pcap or .pcapng file."
        return
    }
    # Skip the live Wi-Fi hand-off folders (files there are in use and get deleted) and tiny files.
    $found = Get-ChildItem -LiteralPath $pcapRoot -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object {
            ($_.Extension -in ".pcap", ".pcapng") -and
            ($_.FullName -notmatch '\\wifi[^\\]*\\') -and
            ($_.Length -gt 10KB)
        } |
        Sort-Object LastWriteTime -Descending
    if (-not $found) {
        Fail "No capture files (.pcap or .pcapng, over 10 KB) found under .\pcaps. Run again with -Pcap and a full path."
        return
    }
    Write-Host ""
    Write-Host "Capture files found (newest first, showing up to 5):"
    $found | Select-Object -First 5 | ForEach-Object {
        Write-Host ("  {0}  {1,8:N0} KB  {2}" -f $_.LastWriteTime.ToString("yyyy-MM-dd HH:mm"), ($_.Length / 1KB), $_.FullName.Substring($root.Length + 1))
    }
    $pcapFile = $found | Select-Object -First 1
}
Write-Host ""
Write-Host ("Using: {0}  ({1:N0} KB)" -f $pcapFile.FullName, ($pcapFile.Length / 1KB)) -ForegroundColor Cyan

# 3. Make a new output folder for this run.
$stamp  = Get-Date -Format "yyyyMMdd-HHmmss"
$outDir = Join-Path $root ("zeek-logs\{0}-{1}" -f $pcapFile.BaseName, $stamp)
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
if (-not (Test-Path -LiteralPath $outDir -PathType Container)) {
    Fail "Could not create the output folder: $outDir"
    return
}

# 4. Show which Zeek version the image contains (also downloads the image the first time).
Write-Host ""
Write-Host "Checking the Zeek image..."
$null = docker image inspect $Image 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "Downloading the Zeek image (this can take a few minutes)..."
    docker pull $Image
    if ($LASTEXITCODE -ne 0) {
        Fail "Could not download image '$Image'. Check your internet connection and that Docker Desktop is signed in and running."
        return
    }
}
$version = docker run --rm --network none $Image zeek --version 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host ($version | Out-String)
    Fail "Could not run Zeek from image '$Image'. Send me the message above."
    return
}
Write-Host ("Zeek version: {0}" -f ($version | Out-String).Trim()) -ForegroundColor Green

# 5. Run Zeek over the capture. -C ignores checksum errors (common in captures taken on the same machine).
#    The capture folder is mounted read-only, there is no network, and logs are written as JSON.
Write-Host ""
Write-Host "Running Zeek over the capture..."
$dockerArgs = @(
    "run", "--rm",
    "--network", "none",
    "-v", ("{0}:/pcap:ro" -f $pcapFile.DirectoryName),
    "-v", ("{0}:/logs" -f $outDir),
    "-w", "/logs",
    $Image,
    "zeek", "-C", "-r", ("/pcap/{0}" -f $pcapFile.Name), "LogAscii::use_json=T"
)
& docker @dockerArgs
if ($LASTEXITCODE -ne 0) {
    Fail "Zeek exited with an error (code $LASTEXITCODE). Send me the lines above."
    return
}

# 6. Summarise what it wrote.
$logs = Get-ChildItem -LiteralPath $outDir -Filter "*.log" -File -ErrorAction SilentlyContinue | Sort-Object Name
if (-not $logs) {
    Fail "Zeek ran but wrote no log files. The capture may be empty or damaged."
    return
}
Write-Host ""
Write-Host "Logs written to: $outDir" -ForegroundColor Green
foreach ($log in $logs) {
    $lines = 0
    foreach ($null_ in [System.IO.File]::ReadLines($log.FullName)) { $lines++ }
    Write-Host ("  {0,-22} {1,8:N0} lines" -f $log.Name, $lines)
}

foreach ($want in "conn.log", "dns.log") {
    if (-not (Test-Path -LiteralPath (Join-Path $outDir $want))) {
        Write-Host ("Note: {0} was not created. That can be normal if the capture has none of that traffic." -f $want) -ForegroundColor Yellow
    }
}

Write-Host ""
Write-Host "These logs list the sites and addresses in the capture. Keep them on this laptop; never upload zeek-logs." -ForegroundColor Yellow
Write-Host "Done. Tell me in words: the Zeek version, which logs appeared, and roughly how many lines conn.log has."
