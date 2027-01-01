# Run on each Windows host by windows-ready.py: prints READY or WAIT: <reason>
if ((Get-ItemProperty 'HKLM:\SYSTEM\Setup').SystemSetupInProgress -ne 0) { 'WAIT: Windows setup'; exit 0 }
$names = 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName'
$new = (Get-ItemProperty "$names\ComputerName").ComputerName
$active = (Get-ItemProperty "$names\ActiveComputerName").ComputerName
if ($new -ne $active) { "WAIT: reboot pending for rename $active -> $new"; exit 0 }
$svc = Get-Service cloudbase-init -ErrorAction SilentlyContinue
if (-not $svc -or $svc.StartType -eq 'Disabled') { 'READY: no cloudbase-init'; exit 0 }
if ($svc.Status -ne 'Stopped') { "WAIT: cloudbase-init $($svc.Status)"; exit 0 }
# Stopped can also mean not started yet: require a log entry since boot, or 5 minutes of uptime
$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
$log = Get-ChildItem 'C:\Program Files*\Cloudbase Solutions\Cloudbase-Init\log\*.log' -ErrorAction SilentlyContinue |
  Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (($log -and $log.LastWriteTime -gt $boot) -or ((Get-Date) - $boot).TotalSeconds -gt 300) { 'READY'; exit 0 }
'WAIT: cloudbase-init has not run since boot'
