$ErrorActionPreference = 'Continue'
$name = 'dsh_autoshutdown'

Write-Output '=== 1) 尝试 SYSTEM + HIGHEST ==='
$a1 = @('/Create','/TN',$name,'/TR','shutdown.exe /s /f /t 60','/SC','ONCE','/ST','09:30','/SD','2026/12/10','/RU','SYSTEM','/RL','HIGHEST','/F')
& schtasks.exe @a1 2>&1 | ForEach-Object { Write-Output ("  " + $_) }
$c1 = $LASTEXITCODE
Write-Output ("  exit=" + $c1)

if ($c1 -ne 0) {
    Write-Output '=== 2) 回退：当前用户 ==='
    $me = "$env:USERDOMAIN\$env:USERNAME"
    $a2 = @('/Create','/TN',$name,'/TR','shutdown.exe /s /f /t 60','/SC','ONCE','/ST','09:30','/SD','2026/12/10','/RU',$me,'/F')
    & schtasks.exe @a2 2>&1 | ForEach-Object { Write-Output ("  " + $_) }
    $c2 = $LASTEXITCODE
    Write-Output ("  exit=" + $c2)
}

Write-Output '=== 3) 查询结果 ==='
& schtasks.exe @('/Query','/TN',$name,'/FO','LIST','/V') 2>&1 |
    Select-String -Pattern 'TaskName|Task To Run|Run As User|Scheduled Task State|Start Date|Start Time|Next Run Time|Logon Mode|Run Level|Schedule Type' |
    ForEach-Object { Write-Output ("  " + $_.Line.Trim()) }
