# create-writer.ps1  -  creates the netwatch_writer database user for the consumer
# and saves its password in .env. Run it from a saved file, not by pasting.

$ErrorActionPreference = 'Stop'
Set-Location -Path $PSScriptRoot

$envFile = Join-Path $PSScriptRoot '.env'
if (-not (Test-Path $envFile)) {
    Write-Host "Stopped: .env was not found in $PSScriptRoot"
    exit 1
}

$envText = Get-Content -Raw -Path $envFile
if ($envText -match '(?m)^NETWATCH_WRITER_PASSWORD=') {
    Write-Host "Nothing to do: .env already has NETWATCH_WRITER_PASSWORD."
    exit 0
}

$running = docker ps --filter "name=netwatch_postgres" --filter "status=running" --format "{{.Names}}"
if ($running -ne 'netwatch_postgres') {
    Write-Host "Stopped: the netwatch_postgres container is not running. Run: docker compose up -d postgres"
    exit 1
}

function Read-PlainPassword([string]$prompt) {
    $secure = Read-Host -Prompt $prompt -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

$pw1 = Read-PlainPassword "Choose a password for netwatch_writer (letters and numbers only, 12 or more)"
$pw2 = Read-PlainPassword "Type it again to confirm"

if ($pw1 -ne $pw2) {
    Write-Host "Stopped: the two passwords did not match. Nothing was changed."
    exit 1
}
if ($pw1 -notmatch '^[A-Za-z0-9]{12,}$') {
    Write-Host "Stopped: use letters and numbers only, at least 12 characters. Nothing was changed."
    exit 1
}

$sql = @'
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'netwatch_writer') THEN
    CREATE ROLE netwatch_writer LOGIN PASSWORD '__PW__';
  ELSE
    ALTER ROLE netwatch_writer LOGIN PASSWORD '__PW__';
  END IF;
END
$$;
GRANT CONNECT ON DATABASE netwatch TO netwatch_writer;
GRANT USAGE ON SCHEMA public TO netwatch_writer;
GRANT INSERT ON TABLE alerts TO netwatch_writer;
GRANT USAGE ON SEQUENCE alerts_id_seq TO netwatch_writer;
'@
$sql = $sql.Replace('__PW__', $pw1)

$sql | docker exec -i netwatch_postgres psql -U netwatchuser -d netwatch -v ON_ERROR_STOP=1 -q
if ($LASTEXITCODE -ne 0) {
    Write-Host "Stopped: Postgres refused the commands (see the message above). .env was not changed."
    exit 1
}

$prefix = ""
if ($envText.Length -gt 0 -and -not $envText.EndsWith("`n")) { $prefix = "`r`n" }
$line = $prefix + "NETWATCH_WRITER_PASSWORD=" + $pw1 + "`r`n"
[System.IO.File]::AppendAllText($envFile, $line, (New-Object System.Text.UTF8Encoding($false)))

$pw1 = $null; $pw2 = $null; $sql = $null
Write-Host "Done. netwatch_writer created and its password saved to .env."
