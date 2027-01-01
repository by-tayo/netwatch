# import-dashboard.ps1
# Moves a dashboard file (default netwatch-dashboard.json) into C:\Users\tayo\netwatch\grafana and imports it into Grafana.
# For the live traffic dashboard run:  .\import-dashboard.ps1 -File netwatch-traffic-dashboard.json
# The Grafana admin password is read from your local .env file and is never printed.
# Grafana must be running at http://127.0.0.1:3000.

param([string]$File = 'netwatch-dashboard.json')

$ErrorActionPreference = 'Stop'
$root     = 'C:\Users\tayo\netwatch'
$gfDir    = Join-Path $root 'grafana'
$target   = Join-Path $gfDir $File
$envFile  = Join-Path $root '.env'
$base     = 'http://127.0.0.1:3000'

function Say($msg, $color = 'White') { Write-Host $msg -ForegroundColor $color }

# ---------- 1. Put the dashboard file in the right folder ----------
if (-not (Test-Path $root)) { Say "Project folder not found: $root" Red; return }
if (-not (Test-Path $gfDir)) { New-Item -ItemType Directory -Path $gfDir | Out-Null; Say "Created $gfDir" }

$dlFile = Get-ChildItem -Path (Join-Path $env:USERPROFILE 'Downloads') -Filter ([IO.Path]::GetFileNameWithoutExtension($File) + '*.json') -ErrorAction SilentlyContinue |
          Sort-Object LastWriteTime -Descending | Select-Object -First 1
$inPlace = $null
if (Test-Path $target) { $inPlace = Get-Item $target }

if ($dlFile -and ((-not $inPlace) -or ($dlFile.LastWriteTime -gt $inPlace.LastWriteTime))) {
    Move-Item -Path $dlFile.FullName -Destination $target -Force
    Say "Moved the newer $($dlFile.Name) from Downloads to $target" Green
} elseif ($inPlace) {
    Say "Using the file already in place: $target" Green
} else {
    Say "Could not find $File in Downloads or in the grafana folder." Red
    return
}

# ---------- 2. Check the file is valid JSON ----------
$json = Get-Content -Path $target -Raw -Encoding UTF8
try { $null = $json | ConvertFrom-Json } catch { Say 'The dashboard file is not valid JSON. Download it again.' Red; return }

# ---------- 3. Is Grafana up? ----------
try {
    $h = Invoke-RestMethod -Uri "$base/api/health" -TimeoutSec 10
    Say "Grafana is up (version $($h.version))." Green
} catch {
    Say 'Grafana is not answering on 127.0.0.1:3000. Start it with: docker compose up -d grafana' Red
    return
}

# ---------- 4. Read the admin login from .env (never printed) ----------
if (-not (Test-Path $envFile)) { Say '.env not found. Import the file by hand in the browser instead.' Yellow; return }
$envLines = Get-Content -Path $envFile
function Get-EnvValue($name) {
    foreach ($line in $envLines) {
        if ($line -match "^\s*$name\s*=\s*(.*)$") {
            return $Matches[1].Trim().Trim('"').Trim("'")
        }
    }
    return $null
}
$user = Get-EnvValue 'GF_SECURITY_ADMIN_USER'
if (-not $user) { $user = 'admin' }
$pass = Get-EnvValue 'GF_SECURITY_ADMIN_PASSWORD'
if (-not $pass) { Say 'GF_SECURITY_ADMIN_PASSWORD is not in .env. Import by hand in the browser instead.' Yellow; return }

$pair    = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${user}:${pass}"))
$headers = @{ Authorization = "Basic $pair" }

# ---------- 5. Find the Postgres data source ----------
try {
    $all = Invoke-RestMethod -Uri "$base/api/datasources" -Headers $headers -TimeoutSec 15
} catch {
    $code = $null
    if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
    if ($code -eq 401) {
        Say 'Grafana rejected the login from .env (401). The admin password was probably changed inside Grafana after the first start.' Yellow
        Say 'Import by hand: sign in at http://127.0.0.1:3000, Dashboards > New > Import, upload the file in the grafana folder.' Yellow
    } else {
        Say "Could not list data sources: $($_.Exception.Message)" Red
    }
    return
}

$pg = @($all | Where-Object { $_.type -in @('grafana-postgresql-datasource', 'postgres') })
if ($pg.Count -eq 0) {
    Say 'Grafana has no PostgreSQL data source yet. Tell me and we will add it first.' Yellow
    return
}
$pick = $null
if ($pg.Count -eq 1) { $pick = $pg[0] }
else {
    $pick = $pg | Where-Object { $_.user -eq 'grafana_reader' } | Select-Object -First 1
    if (-not $pick) {
        Say 'More than one PostgreSQL data source exists and none uses grafana_reader. Names found:' Yellow
        $pg | ForEach-Object { Say "  $($_.name)  (user: $($_.user))" }
        return
    }
}
Say "Using data source: $($pick.name) (user: $($pick.user), type: $($pick.type))" Green
if ($pick.user -and $pick.user -ne 'grafana_reader') {
    Say "Note: this data source connects as '$($pick.user)', not grafana_reader." Yellow
}

# ---------- 6. Import ----------
$dashText = $json.Replace('grafana-postgresql-datasource', $pick.type)
$inputs   = '[{"name":"DS_NETWATCH","type":"datasource","pluginId":"' + $pick.type + '","value":"' + $pick.uid + '"}]'
$body     = '{"dashboard":' + $dashText + ',"overwrite":true,"inputs":' + $inputs + ',"folderId":0}'
$bytes    = [Text.Encoding]::UTF8.GetBytes($body)

try {
    $res = Invoke-RestMethod -Uri "$base/api/dashboards/import" -Method Post -Headers $headers `
           -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec 30
    Say 'Dashboard imported.' Green
    Say "Open it: $base$($res.importedUrl)" Cyan
} catch {
    Say "Import failed: $($_.Exception.Message)" Red
    if ($_.ErrorDetails -and $_.ErrorDetails.Message) { Say $_.ErrorDetails.Message Yellow }
    return
}
