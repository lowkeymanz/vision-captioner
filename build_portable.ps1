param(
    [string]$OutputDir = "dist",
    [switch]$KeepStaging
)

$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $Root

$RuntimePy = Join-Path $Root "runtime\python.exe"
$RuntimePyW = Join-Path $Root "runtime\pythonw.exe"
$VenvSite = Join-Path $Root "venv\Lib\site-packages"
$SevenZip = "C:\Program Files\7-Zip\7z.exe"

if (-not (Test-Path $RuntimePy)) { throw "runtime\python.exe not found." }
if (-not (Test-Path $RuntimePyW)) { throw "runtime\pythonw.exe not found." }
if (-not (Test-Path $VenvSite)) { throw "venv\Lib\site-packages not found." }
if (-not (Test-Path $SevenZip)) { throw "7-Zip not found: $SevenZip" }

$DistDir = Join-Path $Root $OutputDir
$StagingParent = Join-Path $DistDir "_staging"
$Stage = Join-Path $StagingParent "VisionCaptioner"

if (Test-Path $StagingParent) { Remove-Item $StagingParent -Recurse -Force }
New-Item -ItemType Directory -Path $Stage -Force | Out-Null

Write-Host "Copying files to staging..."
$xd = @(".git", "tests", "dist", "__pycache__", ".vscode", ".idea")
$xf = @("settings.json", "model_cache.json", "*.pyc", "*.log", "*.tmp", "*.bak",
        "update.bat", "update.sh", ".gitignore", ".gitattributes", "build_portable.ps1",
        "run.bat", "pending.json")

$rcArgs = @($Root, $Stage, "/E", "/NFL", "/NDL", "/NJH", "/NJS", "/NP", "/R:2", "/W:1")
foreach ($d in $xd) { $rcArgs += @("/XD", $d) }
foreach ($f in $xf) { $rcArgs += @("/XF", $f) }
robocopy @rcArgs | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE" }

# Never ship local state.
foreach ($name in @("settings.json", "model_cache.json")) {
    $p = Join-Path $Stage $name
    if (Test-Path $p) { Remove-Item $p -Force }
}

Write-Host "Validating relocated runtime..."
$env:PYTHONPATH = Join-Path $Stage "venv\Lib\site-packages"
$env:PYTHONHOME = ""
Push-Location $Stage
try {
    & $RuntimePy -c "import sys, torch, PySide6, cv2, transformers; assert torch.version.cuda == '12.6', torch.version.cuda; print('IMPORT_OK', sys.version.split()[0], torch.__version__)"
    if ($LASTEXITCODE -ne 0) { throw "runtime import test failed" }
    & $RuntimePy -c "import main; print('MAIN_IMPORT_OK')"
    if ($LASTEXITCODE -ne 0) { throw "main.py import test failed" }
    & $RuntimePy launcher.py --selftest
    if ($LASTEXITCODE -ne 0) { throw "launcher selftest failed" }
} finally {
    Pop-Location
}

if (Test-Path (Join-Path $Stage "settings.json")) { throw "settings.json leaked into package" }
$pending = Join-Path $Stage "i18n\pending.json"
if (Test-Path $pending) { Remove-Item $pending -Force }

New-Item -ItemType Directory -Path $DistDir -Force | Out-Null
$stamp = Get-Date -Format "yyyyMMdd"
$archive = Join-Path $DistDir "VisionCaptioner-Portable-Win64-$stamp.7z"
if (Test-Path $archive) { Remove-Item $archive -Force }

Write-Host "Compressing to $archive ..."
Push-Location $StagingParent
try {
    & $SevenZip a -t7z -mx=3 -mmt=on $archive "VisionCaptioner" | Out-Null
    $code = $LASTEXITCODE
} finally {
    Pop-Location
}
if ($code -ne 0 -and $code -ne 1) { throw "7-Zip failed with exit code $code" }

Write-Host "Testing archive integrity..."
& $SevenZip t $archive -bso0 -bsp0 | Out-Null
if ($LASTEXITCODE -ne 0) { throw "7-Zip integrity test failed" }

if (-not $KeepStaging) { Remove-Item $StagingParent -Recurse -Force }

$sizeGB = [math]::Round((Get-Item $archive).Length / 1GB, 2)
Write-Host "DONE: $archive ($sizeGB GB)"
