# apply-settings.ps1
# Single entry point for the project-isolated setup:
#   1. Materializes the real config files from templates/ (templates/<rel>.example
#      -> <rel>) when the target does not exist yet.
#   2. Reads privacy-settings.conf and writes the values into the per-tool config:
#      .claude/settings.json   <- [Claude] ANTHROPIC_BASE_URL / ANTHROPIC_AUTH_TOKEN / ANTHROPIC_MODEL
#      .codex/config.toml      <- [Codex]  base_url / model
#      start-codex.ps1         <- [Codex]  CODELK_API_KEY
#      start-vs-code.ps1       <- [Codex]  CODELK_API_KEY
#      .env                    <- [Gemini] GOOGLE_GEMINI_BASE_URL / GEMINI_API_KEY / GEMINI_MODEL
#      .gemini/settings.json   <- [Gemini] GEMINI_MODEL (model.name)
#   3. Syncs the /model picker lists (sync-models.ps1): #Models in discretion plus
#      auto-fetch from each tool's own relay. Skip with -SkipModels.
# The templates/ pass also materializes CLAUDE.md / AGENTS.md / GEMINI.md (and the
# per-config-dir copies under .claude/.codex/.gemini) with the no-attribution rules.
# start-claude.ps1 and start-gemini.ps1 have no conf-driven values but are still
# materialized from templates/ so every start-*.ps1 exists after a run.
# Values containing placeholders (sk-xxxx, non-ASCII text, ...) are skipped unless -IncludePlaceholders.
#
# Usage:
#   .\apply-settings.ps1                       materialize templates + apply conf values
#   .\apply-settings.ps1 -Preview              show what would happen, write nothing
#   .\apply-settings.ps1 -ConfPath other.conf  use another conf file
#   .\apply-settings.ps1 -IncludePlaceholders  also write placeholder values
#   .\apply-settings.ps1 -NoBackup             skip writing *.bak before overwrite
#   .\apply-settings.ps1 -SkipModels           do not sync /model picker lists
# NOTE: keep this file ASCII-only (Windows PowerShell 5.1 misreads UTF-8 without BOM)

[CmdletBinding()]
param(
    [string]$ConfPath,
    [switch]$Preview,
    [switch]$IncludePlaceholders,
    [switch]$NoBackup,
    [switch]$SkipModels
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$templateDir = Join-Path $root 'templates'
if (-not $ConfPath) { $ConfPath = Join-Path $root 'privacy-settings.conf' }

# ---------------------------------------------------------------- conf parsing
function Read-Conf([string]$path) {
    $secs = @{}
    $cur = ''
    foreach ($raw in [IO.File]::ReadAllLines($path, [Text.Encoding]::UTF8)) {
        $line = $raw.Trim()
        if ($line -eq '') { continue }
        if ($line.StartsWith('#')) {
            $name = $line.TrimStart('#').Trim()
            if ($name -ne '' -and $name -notmatch '\s') {
                $cur = $name.ToLowerInvariant()
                $secs[$cur] = @{}
            }
            continue
        }
        $eq = $line.IndexOf('=')
        if ($eq -lt 1 -or $cur -eq '') { continue }
        $secs[$cur][$line.Substring(0, $eq).Trim()] = $line.Substring($eq + 1).Trim()
    }
    return $secs
}

function Test-Placeholder([string]$v) {
    if ($v -match '^sk-x+$') { return $true }
    if ($v -match '(?i)xxxx') { return $true }
    if ($v -match '[^\x00-\x7F]') { return $true }
    if ($v -match '(?i)placeholder|your') { return $true }
    return $false
}

function Mask([string]$v, [bool]$secret) {
    if (-not $secret) { return $v }
    if ($null -eq $v -or $v.Length -le 8) { return '********' }
    return $v.Substring(0, 4) + '...' + $v.Substring($v.Length - 4)
}

if (-not (Test-Path -LiteralPath $ConfPath)) {
    $ex = $null
    foreach ($cand in @((Join-Path $templateDir ((Split-Path $ConfPath -Leaf) + '.example')), "$ConfPath.example")) {
        if (Test-Path -LiteralPath $cand) { $ex = $cand; break }
    }
    if ((-not $Preview) -and $ex) {
        Copy-Item -LiteralPath $ex -Destination $ConfPath
        Write-Host "Created $ConfPath from $ex" -ForegroundColor Yellow
        Write-Host "Fill in your values, then re-run this script." -ForegroundColor Yellow
        return
    } else {
        throw "Conf file not found: $ConfPath"
    }
}
$script:sections = Read-Conf $ConfPath

# ------------------------------------------------------------ file state cache
$script:state = @{}
$script:results = New-Object System.Collections.ArrayList

function Read-StateFile([string]$file) {
    $raw = [IO.File]::ReadAllBytes($file)
    $bom = ($raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF)
    $start = 0
    if ($bom) { $start = 3 }
    $text = [Text.Encoding]::UTF8.GetString($raw, $start, $raw.Length - $start)
    return [pscustomobject]@{ Text = $text; Bom = $bom }
}

function Get-State([string]$rel) {
    $full = Join-Path $root $rel
    if ($script:state.ContainsKey($full)) { return $script:state[$full] }
    $exists = Test-Path -LiteralPath $full
    $src = $full
    $created = $false
    if (-not $exists) {
        $ex = Join-Path $templateDir ($rel + '.example')
        if (Test-Path -LiteralPath $ex) { $src = $ex; $created = $true }
        else {
            $script:state[$full] = [pscustomobject]@{ Text = $null; Bom = $false; Exists = $false; Created = $false; Original = $null }
            return $script:state[$full]
        }
    }
    $f = Read-StateFile $src
    $script:state[$full] = [pscustomobject]@{ Text = $f.Text; Bom = $f.Bom; Exists = $exists; Created = $created; Original = $f.Text }
    return $script:state[$full]
}

function Resolve-Value([string]$section, [string]$key) {
    $sec = $script:sections[$section]
    if ($null -eq $sec -or -not $sec.ContainsKey($key)) {
        return [pscustomobject]@{ Ok = $false; Value = ''; Reason = 'not set in conf' }
    }
    $v = ([string]$sec[$key]).Trim()
    if ($v -eq '') { return [pscustomobject]@{ Ok = $false; Value = ''; Reason = 'empty in conf' } }
    if ((Test-Placeholder $v) -and (-not $IncludePlaceholders)) {
        return [pscustomobject]@{ Ok = $false; Value = $v; Reason = 'placeholder skipped' }
    }
    return [pscustomobject]@{ Ok = $true; Value = $v; Reason = '' }
}

# Replace group 2 (the old value) inside a 3-group regex: (prefix)(old)(suffix)
function Set-Value {
    param([string]$Text, [string]$Pattern, [string]$Value)
    $m = ([regex]$Pattern).Match($Text)
    if (-not $m.Success) { return [pscustomobject]@{ Found = $false; Changed = $false; Old = ''; Text = $Text } }
    $old = $m.Groups[2].Value
    if ($old -ceq $Value) { return [pscustomobject]@{ Found = $true; Changed = $false; Old = $old; Text = $Text } }
    $newText = $Text.Substring(0, $m.Index) + $m.Groups[1].Value + $Value + $m.Groups[3].Value + $Text.Substring($m.Index + $m.Length)
    return [pscustomobject]@{ Found = $true; Changed = $true; Old = $old; Text = $newText }
}

function Add-Result([string]$status, [string]$file, [string]$key, [string]$detail) {
    [void]$script:results.Add([pscustomobject]@{ Status = $status; File = $file; Key = $key; Detail = $detail })
}

function Apply-Change {
    param(
        [string]$Rel, [string]$Section, [string]$ConfKey, [string]$Label,
        [string]$Pattern, [switch]$IsSecret, [string]$AppendLine
    )
    $st = Get-State $Rel
    $rv = Resolve-Value $Section $ConfKey
    if (-not $rv.Ok) { Add-Result 'SKIP' $Rel $Label $rv.Reason; return }
    if ($null -eq $st.Text) { Add-Result 'SKIP' $Rel $Label 'target file not found'; return }

    $value = $rv.Value
    if ($Rel -match '\.(json|toml)$') { $value = $value.Replace('\', '\\').Replace('"', '\"') }
    elseif ($Rel -match '\.ps1$') { $value = $value.Replace('"', '`"') }

    $r = Set-Value -Text $st.Text -Pattern $Pattern -Value $value
    if (-not $r.Found) {
        if ($AppendLine) {
            $nl = "`n"
            if ($st.Text.Contains("`r`n")) { $nl = "`r`n" }
            $lead = ''
            if ($st.Text.Length -gt 0 -and -not $st.Text.EndsWith("`n")) { $lead = $nl }
            $st.Text = $st.Text + $lead + $AppendLine + $value + $nl
            Add-Result 'APPEND' $Rel $Label ('=' + (Mask $rv.Value $IsSecret))
        } else {
            Add-Result 'SKIP' $Rel $Label 'anchor not found in file'
        }
        return
    }
    if (-not $r.Changed) { Add-Result 'OK' $Rel $Label 'unchanged'; return }
    $st.Text = $r.Text
    $detail = (Mask $r.Old $IsSecret) + ' -> ' + (Mask $rv.Value $IsSecret)
    Add-Result 'UPDATE' $Rel $Label $detail
}

# ------------------------------------------------------------------- profiles
# ------------------------------------------------------------------ materialize
# templates/<rel>.example -> <rel> for every template. Existing target files are
# never overwritten, so local edits and real keys survive re-runs.
if (Test-Path -LiteralPath $templateDir) {
    $tplFiles = Get-ChildItem -LiteralPath $templateDir -Recurse -File -Filter '*.example'
    foreach ($tf in $tplFiles) {
        $relTpl = $tf.FullName.Substring($templateDir.Length).TrimStart('\', '/')
        $rel = $relTpl -replace '\.example$', ''
        $full = Join-Path $root $rel
        if (Test-Path -LiteralPath $full) { continue }
        $f = Read-StateFile $tf.FullName
        $script:state[$full] = [pscustomobject]@{ Text = $f.Text; Bom = $f.Bom; Exists = $false; Created = $true; Original = $f.Text }
        Add-Result 'CREATE' $rel '(file)' 'from templates'
    }
}

$patJson = '("{0}"\s*:\s*")([^"]*)(")'

# Claude Code -> .claude/settings.json
Apply-Change '.claude/settings.json' 'claude' 'ANTHROPIC_BASE_URL'   'ANTHROPIC_BASE_URL'   ($patJson -f 'ANTHROPIC_BASE_URL')
Apply-Change '.claude/settings.json' 'claude' 'ANTHROPIC_AUTH_TOKEN' 'ANTHROPIC_AUTH_TOKEN' ($patJson -f 'ANTHROPIC_AUTH_TOKEN') -IsSecret
Apply-Change '.claude/settings.json' 'claude' 'ANTHROPIC_MODEL'      'ANTHROPIC_MODEL'      ($patJson -f 'ANTHROPIC_MODEL')

# Codex -> .codex/config.toml
Apply-Change '.codex/config.toml' 'codex' 'model'    'model'    '(?m)^([ \t]*model[ \t]*=[ \t]*")([^"]*)(")'
Apply-Change '.codex/config.toml' 'codex' 'base_url' 'base_url' '(?m)^([ \t]*base_url[ \t]*=[ \t]*")([^"]*)(")'

# Codex key -> start-codex.ps1 and start-vs-code.ps1
$patEnvKey = '(?m)^([ \t]*\$env:CODELK_API_KEY[ \t]*=[ \t]*")([^"]*)(")'
Apply-Change 'start-codex.ps1'   'codex' 'CODELK_API_KEY' 'CODELK_API_KEY' $patEnvKey -IsSecret
Apply-Change 'start-vs-code.ps1' 'codex' 'CODELK_API_KEY' 'CODELK_API_KEY' $patEnvKey -IsSecret

# Gemini -> .env
$patDotEnv = '(?m)^({0}=)([^\r\n]*)(\r?)$'
Apply-Change '.env' 'gemini' 'GOOGLE_GEMINI_BASE_URL' 'GOOGLE_GEMINI_BASE_URL' ($patDotEnv -f 'GOOGLE_GEMINI_BASE_URL') -AppendLine 'GOOGLE_GEMINI_BASE_URL='
Apply-Change '.env' 'gemini' 'GEMINI_API_KEY'         'GEMINI_API_KEY'         ($patDotEnv -f 'GEMINI_API_KEY')         -IsSecret -AppendLine 'GEMINI_API_KEY='
Apply-Change '.env' 'gemini' 'GEMINI_MODEL'           'GEMINI_MODEL'           ($patDotEnv -f 'GEMINI_MODEL')           -AppendLine 'GEMINI_MODEL='

# Gemini model also goes to .gemini/settings.json (model.name)
Apply-Change '.gemini/settings.json' 'gemini' 'GEMINI_MODEL' 'model.name' '(?s)("model"\s*:\s*\{[^}]*?"name"\s*:\s*")([^"]*)(")'

# start-claude.ps1 / start-gemini.ps1 have no conf-driven values; they are
# materialized by the templates/ pass above.

# ---------------------------------------------------------------------- report
foreach ($r in $script:results) {
    $color = 'Gray'
    if ($r.Status -eq 'UPDATE' -or $r.Status -eq 'APPEND' -or $r.Status -eq 'CREATE') { $color = 'Green' }
    elseif ($r.Status -eq 'SKIP') { $color = 'Yellow' }
    Write-Host ("{0,-7} {1,-24} {2,-24} {3}" -f $r.Status, $r.File, $r.Key, $r.Detail) -ForegroundColor $color
}

# ----------------------------------------------------------------------- write
$written = 0
foreach ($full in ($script:state.Keys | Sort-Object)) {
    $st = $script:state[$full]
    if ($null -eq $st.Text) { continue }
    $changed = $st.Created -or ($st.Text -ne $st.Original)
    if (-not $changed) { continue }
    $rel = $full.Substring($root.Length).TrimStart('\', '/')
    if ($Preview) {
        Write-Host ("[preview] would write {0}" -f $rel) -ForegroundColor Cyan
        continue
    }
    if ((-not $NoBackup) -and $st.Exists) {
        Copy-Item -LiteralPath $full -Destination "$full.bak" -Force
    }
    $dir = Split-Path $full -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $enc = New-Object System.Text.UTF8Encoding($st.Bom)
    [IO.File]::WriteAllText($full, $st.Text, $enc)
    Write-Host ("wrote {0}" -f $rel) -ForegroundColor Green
    $written++
}

if ($Preview) {
    Write-Host "Preview only - nothing written." -ForegroundColor Cyan
} else {
    Write-Host ("Done. {0} file(s) updated." -f $written) -ForegroundColor Cyan
}

# ---------------------------------------------------------------- model lists
if (-not $SkipModels) {
    $sync = Join-Path $root 'sync-models.ps1'
    if (Test-Path -LiteralPath $sync) {
        $syncArgs = @{ ConfPath = $ConfPath; BaseDir = $root }
        if ($Preview) { $syncArgs['Preview'] = $true }
        if ($NoBackup) { $syncArgs['NoBackup'] = $true }
        if ($IncludePlaceholders) { $syncArgs['IncludePlaceholders'] = $true }
        Write-Host ""
        Write-Host "--- model lists ---" -ForegroundColor Cyan
        & $sync @syncArgs
    }
}
