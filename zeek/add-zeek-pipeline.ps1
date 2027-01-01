# add-zeek-pipeline.ps1
# NetWatch + Zeek: send Zeek's connection and DNS logs through Kafka into Postgres.
#   - a consumer container (zeek-consumer) that writes the zeek_conn and zeek_dns tables
#   - a one-shot loader container (zeek-loader) that sends one Zeek run into Kafka
# It copies the files you downloaded (when they are newer), builds the two small images, starts the
# consumer, runs the loader, and shows the row counts. Your alerts and the Wi-Fi feed are not touched.
#
# Lives in the zeek folder. Run it from the netwatch folder:
#   .\zeek\add-zeek-pipeline.ps1                    # sends the newest Zeek run
#   .\zeek\add-zeek-pipeline.ps1 -Pending           # sends every Zeek run not sent before
#   .\zeek\add-zeek-pipeline.ps1 -Run "<folder>"    # sends one named run under zeek-logs
# Each run that is sent gets a small ".loaded" marker file in its folder. Sending a run twice is harmless:
# the database drops rows it already has.

param(
    [string]$Run = '',
    [switch]$Pending
)

# Docker writes progress to the error stream, so errors are checked through exit codes, not 'Stop'.
$ErrorActionPreference = 'Continue'
$root = 'C:\Users\tayo\netwatch'
$dl   = Join-Path $env:USERPROFILE 'Downloads'

function Say($msg, $color = 'White') { Write-Host $msg -ForegroundColor $color }

if (-not (Test-Path $root)) { Say "Project folder not found: $root" Red; return }
Set-Location $root

# ---------- 1. Are the downloaded files here? ----------
# The first time, all three must be in Downloads. Later, files already in the project are enough.
$need = @(
    @{ Name = 'zeek-consume.py';         Dest = 'zeek-consumer\consume.py' },
    @{ Name = 'zeek-ship.py';            Dest = 'zeek-loader\ship.py' },
    @{ Name = 'docker-compose.zeek.yml'; Dest = 'docker-compose.zeek.yml' }
)
foreach ($n in $need) {
    $inDl = Test-Path (Join-Path $dl $n.Name)
    $here = Test-Path (Join-Path $root $n.Dest)
    if (-not $inDl -and -not $here) {
        Say ("Missing: {0}. Download it from the chat and run this again." -f $n.Name) Red
        return
    }
}

# ---------- 2. Is everything we need running and ready? ----------
docker info *> $null
if ($LASTEXITCODE -ne 0) { Say 'Docker is not answering. Start Docker Desktop and run this again.' Red; return }
foreach ($c in @('netwatch_postgres', 'netwatch_kafka')) {
    $up = docker ps --filter "name=$c" --filter 'status=running' --format '{{.Names}}'
    if ($up -ne $c) { Say "$c is not running. Run: docker compose up -d postgres kafka  (then run this again)" Red; return }
}
if (-not (Test-Path (Join-Path $root '.env')) -or -not (Select-String -Path (Join-Path $root '.env') -Pattern '^NETWATCH_WRITER_PASSWORD=' -Quiet)) {
    Say '.env has no NETWATCH_WRITER_PASSWORD. Run create-writer.ps1 first.' Red; return
}
$tables = docker exec netwatch_postgres psql -U netwatchuser -d netwatch -tA -c "select to_regclass('zeek_conn') is not null and to_regclass('zeek_dns') is not null;"
if (($tables | Out-String).Trim() -ne 't') { Say 'The Zeek tables are missing. Run .\zeek\add-zeek-db.ps1 first.' Red; return }

# Pick the Zeek run(s) to send.
$runs = @(Get-ChildItem -Path (Join-Path $root 'zeek-logs') -Directory -ErrorAction SilentlyContinue |
    Where-Object { Test-Path (Join-Path $_.FullName 'conn.log') } |
    Sort-Object LastWriteTime -Descending)
if ($runs.Count -eq 0) { Say 'No Zeek run with a conn.log found under .\zeek-logs. Run .\zeek\zeek.ps1 first.' Red; return }

if ($Run -ne '') {
    $picks = @($runs | Where-Object { $_.Name -eq $Run } | Select-Object -First 1)
    if ($picks.Count -eq 0) { Say "No Zeek run named '$Run' under .\zeek-logs." Red; return }
} elseif ($Pending) {
    $picks = @($runs | Where-Object { -not (Test-Path (Join-Path $_.FullName '.loaded')) } | Sort-Object Name)
    if ($picks.Count -eq 0) { Say 'Nothing pending: every Zeek run has already been sent.' Green; return }
    if ($picks.Count -gt 60) { Say ("{0} runs are pending, which is more than I expected. Send them in smaller groups with -Run." -f $picks.Count) Red; return }
} else {
    $picks = @($runs | Select-Object -First 1)
}
Say ("Checks passed. Zeek runs to send: {0}" -f $picks.Count) Green

# ---------- 3. Put the files in place ----------
foreach ($d in @('zeek-consumer', 'zeek-loader')) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null }
}
foreach ($n in $need) {
    $src = Join-Path $dl $n.Name
    if (Test-Path $src) { Copy-Item $src (Join-Path $root $n.Dest) -Force -ErrorAction Stop }
}

$consumerDockerfile = @'
FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1
WORKDIR /app

RUN pip install --no-cache-dir confluent-kafka "psycopg[binary]" \
 && useradd --system --uid 10004 zeekconsumer

COPY consume.py /app/consume.py
USER zeekconsumer

CMD ["python", "/app/consume.py"]
'@
Set-Content -Path 'zeek-consumer\Dockerfile' -Value $consumerDockerfile -Encoding ASCII -ErrorAction Stop

$loaderDockerfile = @'
FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1
WORKDIR /app

RUN pip install --no-cache-dir confluent-kafka \
 && useradd --system --uid 10005 zeekloader

COPY ship.py /app/ship.py
USER zeekloader

CMD ["python", "/app/ship.py"]
'@
Set-Content -Path 'zeek-loader\Dockerfile' -Value $loaderDockerfile -Encoding ASCII -ErrorAction Stop
Say 'Files in place.' Green

# ---------- 4. Check the compose files ----------
$env:ZEEK_RUN_NAME = $picks[0].Name
$env:ZEEK_SOURCE   = $picks[0].Name
$dc = @('compose', '-f', 'docker-compose.yml', '-f', 'docker-compose.zeek.yml', '--profile', 'zeek')
docker @dc config --quiet
if ($LASTEXITCODE -ne 0) { Say 'The compose files do not merge. Nothing was started. Paste the message above.' Red; return }

# ---------- 5. Build and start the consumer ----------
Say 'Building the two small images (the first time takes a minute or two)...' Cyan
$buildOut = docker @dc build zeek-consumer zeek-loader 2>&1
if ($LASTEXITCODE -ne 0) { $buildOut | ForEach-Object { "$_" }; Say 'The build failed. Paste the message above.' Red; return }

Say 'Starting the Zeek consumer...' Cyan
$upOut = docker @dc up -d zeek-consumer 2>&1
if ($LASTEXITCODE -ne 0) { $upOut | ForEach-Object { "$_" }; Say 'The consumer did not start. Paste the message above.' Red; return }
Start-Sleep -Seconds 8

# ---------- 6. Send each Zeek run into Kafka ----------
$sent = 0
foreach ($p in $picks) {
    $env:ZEEK_RUN_NAME = $p.Name
    $env:ZEEK_SOURCE   = $p.Name
    Say ("Sending {0} ..." -f $p.Name) Cyan
    $out = docker @dc run --rm zeek-loader 2>&1
    $code = $LASTEXITCODE
    $lines = @($out | ForEach-Object { "$_" })
    if ($code -ne 0) {
        $lines | ForEach-Object { Write-Host $_ }
        Say 'The loader reported a problem. Paste the message above.' Red
        return
    }
    $lines | Where-Object { $_ -match '^(Queued|Sent|No .* in this run)' } | ForEach-Object { Write-Host ("  " + $_) }
    Set-Content -Path (Join-Path $p.FullName '.loaded') -Value (Get-Date -Format s) -Encoding ASCII
    $sent++
}
Say ("Sent {0} run(s)." -f $sent) Green

Say 'Waiting 20 seconds for the consumer to store them...' Cyan
Start-Sleep -Seconds 20

# ---------- 7. Show what happened ----------
Say '--- consumer (last lines):' Cyan
docker @dc logs --tail 3 zeek-consumer 2>&1 | Where-Object { "$_" -notmatch '^WARN' } | ForEach-Object { Write-Host $_ }
Say '--- rows now in the Zeek tables:' Cyan
docker exec netwatch_postgres psql -U netwatchuser -d netwatch -c "select 'zeek_conn' as table_name, count(*) as rows, min(event_time) as oldest, max(event_time) as newest from zeek_conn union all select 'zeek_dns', count(*), min(event_time), max(event_time) from zeek_dns;"

Say 'Done. Tell me in words: roughly how many rows are in zeek_conn and zeek_dns, and whether the consumer showed any "bad" or error lines.' Green
Say 'When you are finished, stop the consumer with:' White
Say '  docker compose -f docker-compose.yml -f docker-compose.zeek.yml --profile zeek stop zeek-consumer' White
