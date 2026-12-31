# Replace <SENSOR_IP> with the address of your sensor VM before running this script.
# pull-sensor.ps1 - streams alerts from the netwatch-sensor VM into suricata-logs\eve.json
$dir = $PSScriptRoot; if (-not $dir) { $dir = (Get-Location).Path }
$key = Join-Path $env:USERPROFILE '.ssh\netwatch_sensor'
$out = Join-Path $dir 'suricata-logs\eve.json'
$sensor = 'bytayo@<SENSOR_IP>'
if (-not (Test-Path $key)) { Write-Host "Key not found: $key"; return }
if (-not (Test-Path (Split-Path $out))) { Write-Host "Folder not found: $(Split-Path $out)"; return }
if (($key -match '\s') -or ($out -match '\s')) { Write-Host "A path contains spaces - this script needs paths without spaces."; return }
Write-Host "Pulling alerts from $sensor into $out  (Ctrl+C to stop)"
while ($true) {
    cmd /c "ssh -T -i $key -o IdentitiesOnly=yes -o BatchMode=yes -o ServerAliveInterval=15 -o ConnectTimeout=10 $sensor > $out"
    Write-Host ("{0}  connection ended, retrying in 5 s" -f (Get-Date -Format s))
    Start-Sleep -Seconds 5
}
