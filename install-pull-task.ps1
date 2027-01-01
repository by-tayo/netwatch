# install-pull-task.ps1
# Creates a Windows scheduled task named NetWatch-Pull that runs pull-sensor.ps1
# hidden every time you sign in to Windows. It stores no passwords.
#
# Plain run:   registers the task only (does not start a second pull).
# -StartNow:   also starts the task now, but only if no pull is already running.

param([switch]$StartNow)

$ErrorActionPreference = 'Stop'
$root     = 'C:\Users\tayo\netwatch'
$pull     = Join-Path $root 'pull-sensor.ps1'
$evePath  = Join-Path $root 'suricata-logs\eve.json'
$taskName = 'NetWatch-Pull'

function Say($msg, $color = 'White') { Write-Host $msg -ForegroundColor $color }

# Counts running pull connections (ssh using the netwatch_sensor key)
function Get-PullCount {
    @(Get-CimInstance Win32_Process -Filter "Name='ssh.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match 'netwatch_sensor' }).Count
}

# ---------- 1. Checks ----------
if (-not (Test-Path $pull)) { Say "pull-sensor.ps1 not found at $pull" Red; return }
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path $psExe)) { Say "Windows PowerShell not found at $psExe" Red; return }
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
Say "Setting up the task for: $me"

# ---------- 2. Replace an older copy of the task, if any ----------
$old = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($old) {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    Say 'Removed the older NetWatch-Pull task so it can be recreated.' Yellow
}

# ---------- 3. Build and register the task ----------
$arg       = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $pull + '"'
$action    = New-ScheduledTaskAction -Execute $psExe -Argument $arg -WorkingDirectory $root
$trigger   = New-ScheduledTaskTrigger -AtLogOn -User $me
$principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
             -StartWhenAvailable -MultipleInstances IgnoreNew `
             -ExecutionTimeLimit (New-TimeSpan -Seconds 0) `
             -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)

try {
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings `
        -Description 'NetWatch: pulls Suricata alerts from the sensor VM over SSH. Runs at sign-in, hidden.' | Out-Null
} catch {
    Say "Could not create the task: $($_.Exception.Message)" Red
    return
}

# ---------- 4. Verify ----------
$t = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if (-not $t) { Say 'The task did not show up after creating it.' Red; return }
Say "Task created: $($t.TaskName) (state: $($t.State)). It will start at your next sign-in." Green

# ---------- 5. Optional: start it now ----------
if ($StartNow) {
    $running = Get-PullCount
    if ($running -gt 0) {
        Say "A pull is already running ($running ssh connection). Not starting a second one." Yellow
        Say 'Close the PULL window and run: Get-Process ssh | Stop-Process -Force   then run this script again with -StartNow.' Yellow
        return
    }
    $before = 0
    if (Test-Path $evePath) { $before = (Get-Item $evePath).Length }
    Start-ScheduledTask -TaskName $taskName
    Say 'Started. Waiting 15 seconds...'
    Start-Sleep -Seconds 15
    $after = 0
    if (Test-Path $evePath) { $after = (Get-Item $evePath).Length }
    $now = Get-PullCount
    Say "ssh pull connections running: $now"
    Say "eve.json bytes: $after"
    if ($now -ge 1 -and $after -gt 0) {
        Say 'The hidden pull is running and eve.json has data.' Green
    } else {
        Say 'The pull did not show up. Check that the sensor VM is running, then tell me what you see.' Yellow
    }
}
