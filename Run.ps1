param([ValidateRange(0,86400)][int]$DurationSeconds = 0)

$ErrorActionPreference = 'Stop'
$system = Join-Path $PSScriptRoot 'Optiwand-Lab\ContentExpansion\System'
$runDir = Join-Path $PSScriptRoot ('Match-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
$profile = Join-Path $system 'LAN-Probe.ini'
$serverLog = Join-Path $runDir 'Server.log'
$clientLog = Join-Path $runDir 'Client.log'
if (Get-Process Swat4X,Swat4XDedicatedServer -ErrorAction SilentlyContinue) {
    throw 'A SWAT 4 client or server is already running.'
}

$bridgeSource = Join-Path $PSScriptRoot 'Bridge'
$python = Join-Path $PSScriptRoot '.venv\Scripts\python.exe'
$bridge = $null
$bridgeWorkerId = $null

$server = $null
$client = $null
$modeConfigBytes = $null
$modeConfig = Join-Path $system 'SwatGame.ini'
try {
    foreach ($file in @($profile, $python, (Join-Path $system 'Swat4X.exe'), (Join-Path $system 'Swat4XDedicatedServer.exe'))) {
        if (!(Test-Path -LiteralPath $file -PathType Leaf)) {
            throw "Installation incomplete. Run Install.bat again. Missing file: $file"
        }
    }
    if ((Get-Item -LiteralPath $profile).IsReadOnly) {
        throw 'The shared LAN-Probe.ini must be writable.'
    }
    if (Get-NetTCPConnection -LocalPort 8000 -State Listen -ErrorAction SilentlyContinue) {
        throw 'Port 8000 is busy. Close the other local bridge before starting the mod.'
    }
    New-Item -ItemType Directory -Path $runDir | Out-Null
    $priorMode = $env:SWAT_LAN_MODE
    $priorLogDir = $env:SWAT_LAN_LOG_DIR
    $priorSystem = $env:SWAT_LAN_SYSTEM
    try {
        $env:SWAT_LAN_MODE = 'VIP'
        $env:SWAT_LAN_LOG_DIR = $runDir
        $env:SWAT_LAN_SYSTEM = $system
        $bridge = Start-Process $python -WorkingDirectory $bridgeSource -WindowStyle Hidden -PassThru -ArgumentList @(
            '-m', 'uvicorn', 'main:app', '--host', '127.0.0.1', '--port', '8000'
        ) -RedirectStandardOutput (Join-Path $runDir 'Bridge.log') -RedirectStandardError (Join-Path $runDir 'Bridge-errors.log')
    } finally {
        $env:SWAT_LAN_MODE = $priorMode
        $env:SWAT_LAN_LOG_DIR = $priorLogDir
        $env:SWAT_LAN_SYSTEM = $priorSystem
    }
    $health = $null
    for ($i = 0; $i -lt 12 -and !$bridge.HasExited; $i++) {
        try { $health = Invoke-RestMethod 'http://127.0.0.1:8000/health' -TimeoutSec 2 } catch {}
        if ($health.lan_sessions_enabled) {
            $bridgeWorkerId = (Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort 8000 -State Listen).OwningProcess
            break
        }
        Start-Sleep -Seconds 1
    }
    if (!$health.lan_sessions_enabled -or $health.selected_model -ne 'google/gemma-4-12b-qat') {
        throw "The match bridge could not reach Gemma. Check Bionic and $runDir."
    }
    Write-Output "Match logs: $runDir"
    Write-Output 'Live Gemma monitor: http://127.0.0.1:8000/lan-monitor'
    # Dedicated startup reloads the map with the base probe class.
    $modeConfigBytes = [IO.File]::ReadAllBytes($modeConfig)
    [IO.File]::AppendAllText($modeConfig, "`r`n[SwatAI_LLM.LLMLANProbeGameInfo]`r`nbVIPTest=True`r`nbObserverTest=True`r`n")
    $server = Start-Process (Join-Path $system 'Swat4XDedicatedServer.exe') -WorkingDirectory $system -PassThru -ArgumentList @(
        'MP-Foodwall?LAN=1?game=SwatAI_LLM.LLMLANObserverGameInfo',
        '-multihome=127.0.0.1', '-port=14580', '-forcelogflush', '-log',
        "ini=`"$profile`"", "-abslog=`"$serverLog`""
    )
    for ($i = 0; $i -lt 18 -and !$server.HasExited; $i++) {
        if (Get-NetUDPEndpoint -LocalPort 14580 -OwningProcess $server.Id -ErrorAction SilentlyContinue) { break }
        Start-Sleep -Seconds 1
    }
    if ($server.HasExited) { throw "Server exited during startup ($($server.ExitCode))." }
    $client = Start-Process (Join-Path $system 'Swat4X.exe') -WorkingDirectory $system -PassThru -ArgumentList @(
        '127.0.0.1:14580', "ini=`"$profile`"", "-abslog=`"$clientLog`""
    )
    Write-Output 'VIP Escort starts once the bots are ready.'
    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    while (!$server.HasExited -and !$client.HasExited -and ($DurationSeconds -eq 0 -or $elapsed.Elapsed.TotalSeconds -lt $DurationSeconds)) {
        if ((Test-Path $serverLog) -and (Select-String -LiteralPath $serverLog -Pattern 'Critical:' -Quiet -ErrorAction SilentlyContinue)) { break }
        if ((Test-Path $clientLog) -and (Select-String -LiteralPath $clientLog -Pattern 'FAILCONFIG|INVALID PACKAGE|Critical:' -Quiet)) { break }
        Start-Sleep -Seconds 1
    }
} finally {
    if ($null -ne $modeConfigBytes) {
        [IO.File]::WriteAllBytes($modeConfig, $modeConfigBytes)
    }
    foreach ($app in @($client, $server)) {
        if ($null -eq $app -or $app.HasExited) { continue }
        $null = $app.CloseMainWindow()
        if (!$app.WaitForExit(6000)) {
            if ($app -eq $server) { Write-Warning "Server left running for manual shutdown (PID $($app.Id))."; continue }
            Stop-Process -Id $app.Id
            $null = $app.WaitForExit(5000)
        }
    }
    if ($bridgeWorkerId -and $bridgeWorkerId -ne $bridge.Id) {
        $worker = Get-Process -Id $bridgeWorkerId -ErrorAction SilentlyContinue
        if ($worker) {
            Stop-Process -InputObject $worker
            $null = $worker.WaitForExit(5000)
        }
    }
    if ($bridge -and !$bridge.HasExited) {
        Stop-Process -Id $bridge.Id
        $null = $bridge.WaitForExit(5000)
    }
    foreach ($log in @($serverLog, $clientLog)) {
        if (Test-Path -LiteralPath $log) {
            Write-Output $log
            Get-Content -LiteralPath $log -Tail 15 -ErrorAction SilentlyContinue
        }
    }
}


