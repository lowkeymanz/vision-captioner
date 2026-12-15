param(
    [string]$OutputDir = "dist",
    [switch]$KeepStaging,
    [switch]$SkipArchiveTest
)

# Windows 便携版打包脚本（在原版基础上适配本机现状）
# 适配点：
#   1) venv/models 体积 24GB，C 盘余量不足 → 用目录联接挂进暂存区，7z 会跟随采集
#   2) 排除 .workbuddy（工作记录）与 logs（运行日志）
#   3) 归档时剔除 venv\Scripts（uv trampoline，内嵌开发机路径）与 venv\pyvenv.cfg
#   4) 清理时必须先断开联接，否则递归删除会穿透到真实 venv/models
#   5) 增加 GGUF 双文件存在性与 mmproj 配对校验、暂存区开发机路径扫描

$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $Root

$RuntimePy  = Join-Path $Root "runtime\python.exe"
$RuntimePyW = Join-Path $Root "runtime\pythonw.exe"
$VenvSite   = Join-Path $Root "venv\Lib\site-packages"
$ModelsDir  = Join-Path $Root "models"
$SevenZip   = "C:\Program Files\7-Zip\7z.exe"

if (-not (Test-Path $RuntimePy))  { throw "runtime\python.exe not found." }
if (-not (Test-Path $RuntimePyW)) { throw "runtime\pythonw.exe not found." }
if (-not (Test-Path $VenvSite))   { throw "venv\Lib\site-packages not found." }
if (-not (Test-Path $ModelsDir))  { throw "models not found." }
if (-not (Test-Path $SevenZip))   { throw "7-Zip not found: $SevenZip" }

$DistDir       = Join-Path $Root $OutputDir
$StagingParent = Join-Path $DistDir "_staging"
$Stage         = Join-Path $StagingParent "VisionCaptioner"

if (Test-Path $StagingParent) { Remove-Item $StagingParent -Recurse -Force }
New-Item -ItemType Directory -Path $Stage -Force | Out-Null

Write-Host "[1/5] Copying code + runtime to staging (venv/models by junction)..."
$xd = @(".git", "tests", "dist", "__pycache__", ".vscode", ".idea", ".workbuddy",
        "logs", "venv", "models")
$xf = @("settings.json", "model_cache.json", "*.pyc", "*.log", "*.tmp", "*.bak",
        "update.bat", "update.sh", ".gitignore", ".gitattributes", "build_portable.ps1",
        "run.bat", "pending.json")

$rcArgs = @($Root, $Stage, "/E", "/NFL", "/NDL", "/NJH", "/NJS", "/NP", "/R:2", "/W:1")
foreach ($d in $xd) { $rcArgs += @("/XD", $d) }
foreach ($f in $xf) { $rcArgs += @("/XF", $f) }
robocopy @rcArgs | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE" }

if (Test-Path (Join-Path $Stage "runtime\Lib\EXTERNALLY-MANAGED")) {
    throw "runtime\Lib\EXTERNALLY-MANAGED leaked into package"
}

Write-Host "[2/5] Linking venv and models..."
New-Item -ItemType Junction -Path (Join-Path $Stage "venv")   -Target (Join-Path $Root "venv")   | Out-Null
New-Item -ItemType Junction -Path (Join-Path $Stage "models") -Target (Join-Path $Root "models") | Out-Null

foreach ($name in @("settings.json", "model_cache.json")) {
    $p = Join-Path $Stage $name
    if (Test-Path $p) { Remove-Item $p -Force }
}

Write-Host "[3/5] Validating relocated runtime..."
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

    # GGUF：主模型 + mmproj 必须同时在包内，且能配对
    & $RuntimePy -c "import glob,os,backend; main=[f for f in glob.glob('models/*.gguf') if 'mmproj' not in os.path.basename(f).lower()]; mm=[f for f in glob.glob('models/*.gguf') if 'mmproj' in os.path.basename(f).lower()]; assert main, 'no main gguf'; assert mm, 'no mmproj gguf'; print('GGUF_OK', os.path.basename(main[0]), os.path.basename(mm[0]), 'HAS_LLAMA=%s' % backend.HAS_LLAMA)"
    if ($LASTEXITCODE -ne 0) { throw "gguf check failed" }

    # 两个继承模型必须在包内
    & $RuntimePy -c "import os; a='models/Qwen3-VL-4B-Instruct'; b='models/sam3'; assert os.path.isdir(a), 'missing '+a; assert os.path.isdir(b), 'missing '+b; print('INHERITED_OK', sorted(os.listdir(a))[:2])"
    if ($LASTEXITCODE -ne 0) { throw "inherited models missing" }
} finally {
    Pop-Location
    $env:PYTHONPATH = ""
}

if (Test-Path (Join-Path $Stage "settings.json")) { throw "settings.json leaked into package" }
if (Test-Path (Join-Path $Stage ".workbuddy"))    { throw ".workbuddy leaked into package" }
$pending = Join-Path $Stage "i18n\pending.json"
if (Test-Path $pending) { Remove-Item $pending -Force }

# 暂存区文本文件里的开发机路径扫描
$hits = Get-ChildItem $Stage -Recurse -File -Include *.py,*.bat,*.json,*.cfg,*.txt,*.ps1 -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\venv\\' } |
        Select-String -Pattern 'C:\\Users\\|C:/Users/' -List
if ($hits) { $hits | ForEach-Object { Write-Host "  DEV-PATH: $($_.Path):$($_.LineNumber)" } }
else { Write-Host "  dev-path scan: clean" }

Write-Host "[4/5] Compressing..."
New-Item -ItemType Directory -Path $DistDir -Force | Out-Null
$stamp = Get-Date -Format "yyyyMMdd"
$archive = Join-Path $DistDir "VisionCaptioner-Portable-Win64-$stamp.7z"
if (Test-Path $archive) { Remove-Item $archive -Force }

Push-Location $StagingParent
try {
    & $SevenZip a -t7z -mx=3 -mmt=on $archive "VisionCaptioner" `
        "-x!VisionCaptioner\venv\Scripts\*" `
        "-x!VisionCaptioner\venv\pyvenv.cfg" | Out-Null
    $code = $LASTEXITCODE
} finally {
    Pop-Location
}
if ($code -ne 0 -and $code -ne 1) { throw "7-Zip failed with exit code $code" }

if (-not $SkipArchiveTest) {
    Write-Host "[5/5] Testing archive integrity..."
    & $SevenZip t $archive -bso0 -bsp0 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "7-Zip integrity test failed" }
}

# 清理：先断联接（只删重解析点，不穿透），再删暂存
if (-not $KeepStaging) {
    foreach ($j in @("venv", "models")) {
        $jp = Join-Path $Stage $j
        if (Test-Path $jp) { [System.IO.Directory]::Delete($jp, $false) }
    }
    Remove-Item $StagingParent -Recurse -Force
}

$sizeGB = [math]::Round((Get-Item $archive).Length / 1GB, 2)
Write-Host "DONE: $archive ($sizeGB GB)"
