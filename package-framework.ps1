# Package the portable project framework (no secrets, no runtime data)
# Usage:
#   .\package-framework.ps1              -> dist\Codelk-VS-framework-<version>.zip
#   .\package-framework.ps1 -OutFile out.zip
#   .\package-framework.ps1 -KeepFolder   -> also keep the staged folder
# NOTE: keep this file ASCII-only (Windows PowerShell 5.1 misreads UTF-8 without BOM)

[CmdletBinding()]
param(
    [string]$OutFile,
    [switch]$KeepFolder
)

$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot

# --- framework version: single source is the tracked VERSION file ---
$versionFile = Join-Path $root 'VERSION'
if (-not (Test-Path $versionFile)) {
    Write-Error "Missing VERSION file at $versionFile. Create it (e.g. '0.1.0') before packaging."
}
$version = (Get-Content $versionFile -Raw).Trim()
if (-not $version) {
    Write-Error "VERSION file is empty: $versionFile"
}
if ($version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$') {
    Write-Error "VERSION must be semver (MAJOR.MINOR.PATCH[-prerelease]): '$version'"
}

# Source commit of the framework checkout being packaged (may be absent outside git)
$sourceCommit = ''
$sourceDirty = $false
try {
    $sourceCommit = (& git -C $root rev-parse HEAD 2>$null).Trim()
    if ($sourceCommit) {
        $dirty = & git -C $root status --porcelain 2>$null
        $sourceDirty = [bool]($dirty | Where-Object { $_ -match '^( M|\?\?|A |M )' -and $_ -notmatch '^\?\?\s+dist/' })
    }
} catch { $sourceCommit = ''; $sourceDirty = $false }

$distDir = Join-Path $root 'dist'
if (-not $OutFile) { $OutFile = Join-Path $distDir "Codelk-VS-framework-$version.zip" }
$stageName = "Codelk-VS-framework-$version"
$stage = Join-Path $distDir $stageName

if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Path $stage -Force | Out-Null
New-Item -ItemType Directory -Path (Split-Path $OutFile -Parent) -Force | Out-Null

# --- whitelist: only these are part of the framework ---
$files = @(
    'README.md',
    'VERSION',
    'package-framework.ps1',
    'apply-settings.ps1',
    'install-global.ps1',
    'sync-models.ps1',
    '.gitignore'
)
if (Test-Path (Join-Path $root '.codelk\.gitkeep')) {
    $files += '.codelk\.gitkeep'
}
if (Test-Path (Join-Path $root 'docs')) {
    $files += (Get-ChildItem (Join-Path $root 'docs') -Recurse -File -Filter '*.md' |
            ForEach-Object { $_.FullName.Substring($root.Length).TrimStart('\', '/') })
}
$files += (Get-ChildItem (Join-Path $root 'templates') -Recurse -File -Filter '*.example' |
        ForEach-Object { $_.FullName.Substring($root.Length).TrimStart('\', '/') })

foreach ($rel in $files) {
    $src = Join-Path $root $rel
    if (-not (Test-Path $src)) { Write-Warning "missing: $rel"; continue }
    $dst = Join-Path $stage $rel
    New-Item -ItemType Directory -Path (Split-Path $dst -Parent) -Force | Out-Null
    Copy-Item $src $dst -Force
}

# --- framework manifest: lets a downstream project record which framework it seeded from ---
$manifest = [ordered]@{
    framework    = 'Codelk-VS'
    version      = $version
    sourceCommit = $sourceCommit
    sourceDirty  = $sourceDirty
    packagedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}
$manifestJson = ($manifest | ConvertTo-Json) -replace "`r`n", "`n"
[IO.File]::WriteAllText((Join-Path $stage 'framework.json'), $manifestJson + "`n", (New-Object System.Text.UTF8Encoding($false)))
$files += 'framework.json'

# --- sanity check: refuse to package anything that looks like a secret ---
$forbidden = Get-ChildItem $stage -Recurse -File | Where-Object {
    $_.Name -in @('.env', '.claude.json') -or
    $_.Name -match '\.(sqlite|sqlite-wal|sqlite-shm|bak|log)$' -or
    ($_.Name -like 'start-*.ps1')
}
if ($forbidden) {
    Write-Error ("Refusing to package secret/runtime files:`n" + (($forbidden | ForEach-Object { $_.FullName }) -join "`n"))
}

if (Test-Path $OutFile) { Remove-Item $OutFile -Force }
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $OutFile -Force

if (-not $KeepFolder) {
    # Compress-Archive may briefly hold file handles; retry a few times
    for ($i = 0; $i -lt 5; $i++) {
        try { Remove-Item $stage -Recurse -Force -ErrorAction Stop; break }
        catch { Start-Sleep -Milliseconds 300 }
    }
    if (Test-Path $stage) { Write-Warning "staged folder kept (in use): $stage" }
}

$size = [math]::Round((Get-Item $OutFile).Length / 1KB, 1)
Write-Host "Packaged: $OutFile ($size KB)" -ForegroundColor Green
Write-Host "Version: $version (framework.json: sourceCommit=$sourceCommit)" -ForegroundColor Cyan
Write-Host "Included:" -ForegroundColor Cyan
Write-Host "  .gitignore, VERSION, framework.json, apply-settings.ps1, install-global.ps1, package-framework.ps1, sync-models.ps1"
Write-Host "  README.md, docs\*.md"
Write-Host "  templates\*.example (privacy-settings.conf, .env, start-*.ps1, .claude, .gemini, .codex, CLAUDE/AGENTS/GEMINI.md)"
