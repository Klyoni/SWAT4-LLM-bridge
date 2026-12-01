param([string]$GameRoot, [switch]$SkipPython)
$ErrorActionPreference = 'Stop'

if (!$GameRoot) { $GameRoot = Read-Host 'Path to your SWAT 4 installation (contains ContentExpansion)' }
$GameRoot = (Resolve-Path -LiteralPath ($GameRoot.Trim('"'))).Path
$sourceSystem = Join-Path $GameRoot 'ContentExpansion\System'
$lab = Join-Path $PSScriptRoot 'Optiwand-Lab'
$package = Join-Path $PSScriptRoot 'Package'
$stockFiles = @('Swat4X.exe', 'Swat4XDedicatedServer.exe', 'Startup.ini', 'UCC.exe', 'Packages.md5')
foreach ($file in $stockFiles) {
    if (!(Test-Path -LiteralPath (Join-Path $sourceSystem $file))) { throw "Required game file missing: $file" }
}
$dependencies = Get-Content (Join-Path $package 'dependencies.json') -Raw | ConvertFrom-Json
foreach ($entry in $dependencies.PSObject.Properties) {
    $dep = Join-Path $package $entry.Name
    if (!(Test-Path -LiteralPath $dep) -or (Get-FileHash -LiteralPath $dep).Hash -ne $entry.Value) {
        throw "Bundled $($entry.Name) is missing or has the wrong checksum. Extract a fresh archive."
    }
}
if (Get-Process Swat4X,Swat4XDedicatedServer -ErrorAction SilentlyContinue) {
    throw 'Close SWAT 4 and its dedicated server before installing.'
}
if (!$SkipPython) {
    $venv = Join-Path $PSScriptRoot '.venv'
    py -3 -m venv $venv
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the Python environment.' }
    & (Join-Path $venv 'Scripts\python.exe') -m pip install -r (Join-Path $PSScriptRoot 'Bridge\requirements.txt')
    if ($LASTEXITCODE -ne 0) { throw 'Could not install the bridge dependencies.' }
}
foreach ($folder in 'ContentExpansion', 'Content') {
    robocopy (Join-Path $GameRoot $folder) (Join-Path $lab $folder) /E /XJ /XF LAN-Probe.ini /R:0 /W:0 /NFL /NDL /NJH /NJS /NP
    if ($LASTEXITCODE -ge 8) { throw "Could not copy $folder. Check free space and permissions." }
}
$system = Join-Path $lab 'ContentExpansion\System'
$modFiles = @('SwatAI_LLM.u', 'LAN-Probe.ini') + @($dependencies.PSObject.Properties.Name)
foreach ($file in $modFiles + @('Packages.md5','Packages.txt')) {
    $destination = Join-Path $system $file
    if (Test-Path -LiteralPath $destination) { (Get-Item -LiteralPath $destination).IsReadOnly = $false }
}
foreach ($file in $modFiles) {
    Copy-Item -LiteralPath (Join-Path $package $file) -Destination $system -Force
}
Get-ChildItem -LiteralPath $system -File -Filter *.ini | ForEach-Object { $_.IsReadOnly = $false }
Push-Location $system
try {
    cmd.exe /d /c 'UCC.exe mastermd5 -a SwatAI_LLM.u' | Select-Object -Last 5
    if ($LASTEXITCODE -ne 0 -or !(Select-String -LiteralPath 'UCC.log' -Pattern 'Success - 0 error' -Quiet)) {
        throw 'Could not register the mod package in the local checksum database.'
    }
} finally { Pop-Location }
Write-Host 'Installation complete. Open Bionic, enable the local model API and run Start.bat.'
