param(
    [string]$Target = '192.168.31.153',
    [int]$StartPort = 1024,
    [int]$EndPort = 65535,
    [int]$TimeoutMs = 400,
    [int]$Batch = 800
)

$ErrorActionPreference = 'SilentlyContinue'
$open = New-Object System.Collections.ArrayList

function Test-PortAsync {
    param($ip, $port, $timeout)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect($ip, $port, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne($timeout, $false)) {
            try { $client.EndConnect($iar) } catch { return $false }
            if ($client.Connected) { return $true }
        }
        return $false
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

Write-Output "scanning $Target ports $StartPort-$EndPort ..."
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$ports = $StartPort..$EndPort
for ($i = 0; $i -lt $ports.Count; $i += $Batch) {
    $slice = $ports[$i..([Math]::Min($i + $Batch - 1, $ports.Count - 1))]
    $results = $slice | ForEach-Object -ThrottleLimit 400 -Parallel {
        $ip = $using:Target
        $t = $using:TimeoutMs
        $c = New-Object System.Net.Sockets.TcpClient
        try {
            $iar = $c.BeginConnect($ip, $_, $null, $null)
            if ($iar.AsyncWaitHandle.WaitOne($t, $false)) {
                try { $c.EndConnect($iar) } catch { return }
                if ($c.Connected) { $_ }
            }
        } catch { } finally { $c.Close() }
    }
    foreach ($r in $results) { if ($r) { [void]$open.Add($r); Write-Output ("  OPEN " + $r) } }
}
$sw.Stop()
Write-Output ("done in " + [math]::Round($sw.Elapsed.TotalSeconds,1) + "s, open ports: " + $open.Count)
if ($open.Count -gt 0) { Write-Output ("OPEN_LIST=" + (($open | Sort-Object) -join ',')) }
