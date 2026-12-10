$ErrorActionPreference = 'Stop'
$s = Get-ScheduledTask -TaskName 'dsh_autoshutdown'
$s.Settings.DisallowStartIfOnBatteries = $false
$s.Settings.StopIfGoingOnBatteries = $false
$s.Settings.StartWhenAvailable = $true
Set-ScheduledTask -TaskName 'dsh_autoshutdown' -Settings $s.Settings | Out-Null
$t = Get-ScheduledTask -TaskName 'dsh_autoshutdown'
$t.Settings | Select-Object DisallowStartIfOnBatteries, StopIfGoingOnBatteries, StartWhenAvailable | Format-List
$i = Get-ScheduledTaskInfo -TaskName 'dsh_autoshutdown'
"NextRunTime: " + $i.NextRunTime
