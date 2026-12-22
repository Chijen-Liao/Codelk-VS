# sync-models.ps1
# Builds the /model picker lists for Claude Code, Codex and Gemini CLI.
#
# Value source per tool, in priority order:
#   1. Manual list in privacy-settings.conf (#Models section):
#        CLAUDE_MODELS=id[,id=Label][,id=Label...]
#        CODELK_MODELS=...
#        GEMINI_MODELS=...
#   2. Auto: when the list is empty and auto=true (default), query the model
#      list endpoint of THAT tool's own relay (from its own section in the
#      conf: #Claude / #Codex / #Gemini, using that section's key), trying:
#        GET <root>/v1/models     (Authorization: Bearer or x-api-key)
#        GET <root>/v1beta/models (x-goog-api-key)
#      and keep the family matching the tool (claude/gpt/gemini). If the relay
#      only returns one family, the whole list is used.
#   3. Fallback: the tool's default model from conf, so /model shows at least it.
#
# Outputs (under -BaseDir, default = this project directory):
#   .claude/settings.json    -> modelPicker { replaceBuiltInOptions, options[] }
#   .codex/config.toml       -> model_catalog_json = "models.codelk.json"
#   .codex/models.codelk.json-> filtered copy of the Codex built-in catalog
#   .gemini/settings.json    -> experimental.dynamicModelConfiguration + modelConfigs.modelDefinitions
#
# Usage:
#   .\sync-models.ps1                      sync into the project directory
#   .\sync-models.ps1 -Preview             show what would change, write nothing
#   .\sync-models.ps1 -BaseDir C:\home     sync into another directory (global mode)
#   .\sync-models.ps1 -ConfPath other.conf use another conf file
#   .\sync-models.ps1 -NoBackup            skip *.bak
#   .\sync-models.ps1 -IncludePlaceholders also use placeholder keys/urls
# NOTE: keep this file ASCII-only (Windows PowerShell 5.1 misreads UTF-8 without BOM)

[CmdletBinding()]
param(
    [string]$ConfPath,
    [string]$BaseDir,
    [switch]$Preview,
    [switch]$NoBackup,
    [switch]$IncludePlaceholders
)

$ErrorActionPreference = 'Stop'
$script:SyncScriptRoot = $PSScriptRoot
if (-not $BaseDir) { $BaseDir = $PSScriptRoot }
$BaseDir = (Resolve-Path -LiteralPath $BaseDir).Path
if (-not $ConfPath) { $ConfPath = Join-Path $PSScriptRoot 'privacy-settings.conf' }
$script:Preview = [bool]$Preview
$script:NoBackup = [bool]$NoBackup
$script:IncludePlaceholders = [bool]$IncludePlaceholders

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

function Get-ConfValue([string]$sectionName, [string]$key) {
    $sec = $script:sections[$sectionName]
    if ($null -eq $sec -or -not $sec.ContainsKey($key)) { return $null }
    return ([string]$sec[$key]).Trim()
}

function Test-Placeholder([string]$v) {
    if ($v -match '^sk-x+$') { return $true }
    if ($v -match '(?i)xxxx') { return $true }
    if ($v -match '[^\x00-\x7F]') { return $true }
    if ($v -match '(?i)placeholder|your') { return $true }
    return $false
}

function Is-Usable([string]$v) {
    if ($null -eq $v -or $v -eq '') { return $false }
    if ((Test-Placeholder $v) -and (-not $script:IncludePlaceholders)) { return $false }
    return $true
}

# --------------------------------------------------------------- model lists
function Parse-ModelList([string]$text) {
    $out = New-Object System.Collections.ArrayList
    if ($null -eq $text -or $text -eq '') { return $out }
    foreach ($part in ($text -split ',')) {
        $p = $part.Trim()
        if ($p -eq '') { continue }
        $id = $p
        $label = ''
        $eq = $p.IndexOf('=')
        if ($eq -gt 0) {
            $id = $p.Substring(0, $eq).Trim()
            $label = $p.Substring($eq + 1).Trim()
        }
        if ($id -ne '') { [void]$out.Add([pscustomobject]@{ Id = $id; Label = $label }) }
    }
    return $out
}

function Get-RootUrl([string]$baseUrl) {
    if (-not $baseUrl) { return '' }
    $u = $baseUrl.Trim().TrimEnd('/')
    if ($u -match '(?i)/v1$') { $u = $u.Substring(0, $u.Length - 3) }
    return $u
}

function Extract-Ids($resp) {
    $ids = New-Object System.Collections.ArrayList
    if ($null -eq $resp) { return $ids }
    if ($null -ne $resp.PSObject.Properties['data'] -and $null -ne $resp.data) {
        foreach ($m in @($resp.data)) {
            if ($null -ne $m.PSObject.Properties['id'] -and $m.id) { [void]$ids.Add([string]$m.id) }
        }
    }
    if ($ids.Count -eq 0 -and $null -ne $resp.PSObject.Properties['models'] -and $null -ne $resp.models) {
        foreach ($m in @($resp.models)) {
            $n = ''
            if ($null -ne $m.PSObject.Properties['name']) { $n = [string]$m.name }
            if ($n -ne '') { [void]$ids.Add(($n -replace '^models/', '')) }
        }
    }
    return $ids
}

function Invoke-JsonGet([string]$url, [hashtable]$headers) {
    try {
        return Invoke-RestMethod -Uri $url -Headers $headers -Method Get -TimeoutSec 8 -ErrorAction Stop
    } catch {
        return $null
    }
}

function Get-RemoteModelIds([string]$baseUrl, [string]$apiKey) {
    $ids = New-Object System.Collections.ArrayList
    if (-not (Is-Usable $baseUrl) -or -not (Is-Usable $apiKey)) { return $ids }
    $root = Get-RootUrl $baseUrl
    if (-not $root) { return $ids }
    $seen = @{}
    $reqs = @(
        @{ Url = "$root/v1/models";     Headers = @{ Authorization = "Bearer $apiKey" } },
        @{ Url = "$root/v1/models";     Headers = @{ 'x-api-key' = $apiKey; 'anthropic-version' = '2023-06-01' } },
        @{ Url = "$root/v1beta/models"; Headers = @{ 'x-goog-api-key' = $apiKey } }
    )
    foreach ($r in $reqs) {
        $resp = Invoke-JsonGet $r.Url $r.Headers
        foreach ($id in (Extract-Ids $resp)) {
            if (-not $seen.ContainsKey($id)) { $seen[$id] = $true; [void]$ids.Add($id) }
        }
    }
    return $ids
}

function Select-FamilyModels($allIds, [string]$tool, [string]$defaultId) {
    $patterns = @{
        claude = '(?i)(claude|opus|sonnet|haiku|fable)'
        codex  = '(?i)(^gpt-|^o[0-9]|codex)'
        gemini = '(?i)(gemini|gemma|learnlm)'
    }
    $res = New-Object System.Collections.ArrayList
    $seen = @{}
    $matched = @($allIds | Where-Object { $_ -match $patterns[$tool] })
    $use = $matched
    if ($matched.Count -eq 0) { $use = @($allIds) }
    if ($defaultId -and (Is-Usable $defaultId)) {
        if (-not $seen.ContainsKey($defaultId)) { $seen[$defaultId] = $true; [void]$res.Add($defaultId) }
    }
    foreach ($id in $use) {
        if (-not $seen.ContainsKey($id)) { $seen[$id] = $true; [void]$res.Add($id) }
    }
    $out = New-Object System.Collections.ArrayList
    foreach ($id in $res) { [void]$out.Add([pscustomobject]@{ Id = $id; Label = '' }) }
    return $out
}

function Resolve-ModelEntries([string]$tool, [string]$listKey, [string]$baseUrl, [string]$apiKey, [string]$defaultId) {
    $manualRaw = Get-ConfValue 'models' $listKey
    $manual = Parse-ModelList $manualRaw
    if ($manual.Count -gt 0) {
        return [pscustomobject]@{ Source = 'manual'; Entries = $manual }
    }
    if ($script:auto) {
        $ids = Get-RemoteModelIds $baseUrl $apiKey
        if ($ids.Count -gt 0) {
            $sel = Select-FamilyModels $ids $tool $defaultId
            if ($sel.Count -gt 0) {
                return [pscustomobject]@{ Source = 'auto'; Entries = $sel }
            }
        }
    }
    if ($defaultId -and (Is-Usable $defaultId)) {
        $one = New-Object System.Collections.ArrayList
        [void]$one.Add([pscustomobject]@{ Id = $defaultId; Label = '' })
        return [pscustomobject]@{ Source = 'default'; Entries = $one }
    }
    $empty = New-Object System.Collections.ArrayList
    return [pscustomobject]@{ Source = 'none'; Entries = $empty }
}

# ----------------------------------------------------------------- file helpers
function Format-Rel([string]$full) {
    if ($full.StartsWith($BaseDir, [StringComparison]::OrdinalIgnoreCase)) {
        $r = $full.Substring($BaseDir.Length).TrimStart('\', '/')
        if ($r -ne '') { return $r }
    }
    return $full
}

function Read-JsonFile([string]$path) {
    $existed = Test-Path -LiteralPath $path
    $obj = [pscustomobject]@{}
    $text = ''
    if ($existed) {
        $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
        if ($text.Trim() -ne '') {
            try { $obj = $text | ConvertFrom-Json } catch { throw "Not valid JSON: $path" }
            if ($null -eq $obj) { $obj = [pscustomobject]@{} }
        }
    }
    return [pscustomobject]@{ Existed = $existed; Object = $obj; Text = $text }
}

function Get-OrAdd-Object($parent, [string]$name) {
    $p = $parent.PSObject.Properties[$name]
    if ($null -ne $p -and $null -ne $p.Value -and ($p.Value -is [pscustomobject])) { return $p.Value }
    $child = [pscustomobject]@{}
    $parent | Add-Member -NotePropertyName $name -NotePropertyValue $child -Force
    return $child
}

function Set-Prop($obj, [string]$name, $value) {
    $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value -Force
}

function Save-IfChanged([string]$path, [string]$oldNormalized, $newObject) {
    $rel = Format-Rel $path
    $existed = Test-Path -LiteralPath $path
    $newText = ($newObject | ConvertTo-Json -Depth 30) + "`n"
    if ($existed -and $oldNormalized -eq $newText) {
        Write-Host ("{0,-7} {1,-26} {2}" -f 'OK', $rel, 'unchanged') -ForegroundColor Gray
        return $false
    }
    if ($script:Preview) {
        Write-Host ("{0,-7} {1,-26} {2}" -f 'UPDATE', $rel, 'would write') -ForegroundColor Green
        return $true
    }
    if ($existed -and (-not $script:NoBackup)) {
        Copy-Item -LiteralPath $path -Destination "$path.bak" -Force
    }
    $dir = Split-Path $path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($path, $newText, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host ("{0,-7} {1,-26} {2}" -f 'UPDATE', $rel, 'written') -ForegroundColor Green
    return $true
}

# ------------------------------------------------------------------- Claude
function Update-ClaudeList([string]$baseDir, $entries, [string]$source, [string]$replaceRaw) {
    $path = Join-Path $baseDir '.claude\settings.json'
    $f = Read-JsonFile $path
    $oldNorm = (($f.Object | ConvertTo-Json -Depth 30) + "`n")
    $obj = $f.Object

    $mp = Get-OrAdd-Object $obj 'modelPicker'
    $replace = $true
    if ($null -ne $replaceRaw -and $replaceRaw -ne '') { $replace = ($replaceRaw -notmatch '(?i)^(false|0|no)$') }
    Set-Prop $mp 'replaceBuiltInOptions' ([bool]$replace)

    $opts = New-Object System.Collections.ArrayList
    foreach ($e in $entries) {
        $o = [ordered]@{ model = $e.Id }
        if ($e.Label) { $o['label'] = $e.Label }
        [void]$opts.Add([pscustomobject]$o)
    }
    Set-Prop $mp 'options' @($opts.ToArray())

    $changed = Save-IfChanged $path $oldNorm $obj
    $rel = Format-Rel $path
    Write-Host ("{0,-7} {1,-26} {2,-22} {3}" -f 'LIST', $rel, 'modelPicker', ("{0} model(s) ({1})" -f $entries.Count, $source)) -ForegroundColor Cyan
    return $changed
}

# -------------------------------------------------------------------- Codex
function Get-CodexCatalogPool([string]$baseDir) {
    $pool = @{}
    $cachePath = Join-Path $baseDir '.codex\models_cache.json'
    if (Test-Path -LiteralPath $cachePath) {
        try {
            $j = [IO.File]::ReadAllText($cachePath, [Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($null -ne $j -and $null -ne $j.models) {
                foreach ($m in @($j.models)) { $pool[[string]$m.slug] = $m }
            }
        } catch { }
    }
    return $pool
}

function Get-CodexBuiltinCatalogPool {
    $pool = @{}
    $codexCmd = Get-Command codex -ErrorAction SilentlyContinue
    if (-not $codexCmd) { return $pool }
    $tmp = Join-Path $env:TEMP ("codelk-catalog-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $outFile = Join-Path $tmp 'catalog.json'
    $errFile = Join-Path $tmp 'stderr.txt'
    $oldHome = $env:CODEX_HOME
    $oldEap = $ErrorActionPreference
    try {
        $env:CODEX_HOME = $tmp
        # Native stderr must not become a terminating error in PS 5.1
        $ErrorActionPreference = 'Continue'
        $p = Start-Process -FilePath $codexCmd.Source -ArgumentList @('debug', 'models') -NoNewWindow -PassThru -Wait -RedirectStandardOutput $outFile -RedirectStandardError $errFile
        if ($p.ExitCode -eq 0 -and (Test-Path -LiteralPath $outFile)) {
            $out = [IO.File]::ReadAllText($outFile, [Text.Encoding]::UTF8)
            if ($out) {
                try {
                    $j = $out | ConvertFrom-Json
                    if ($null -ne $j -and $null -ne $j.models) {
                        foreach ($m in @($j.models)) { $pool[[string]$m.slug] = $m }
                    }
                } catch { }
            }
        }
    } finally {
        $ErrorActionPreference = $oldEap
        if ($null -eq $oldHome) { Remove-Item Env:\CODEX_HOME -ErrorAction SilentlyContinue }
        else { $env:CODEX_HOME = $oldHome }
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
    return $pool
}

function New-CatalogEntry($pool, [string]$id, [string]$label) {
    if ($pool.ContainsKey($id)) {
        $copy = $pool[$id] | ConvertTo-Json -Depth 30 | ConvertFrom-Json
        if ($label) { Set-Prop $copy 'display_name' $label }
        return $copy
    }
    $tpl = $null
    $prefix = ''
    if ($id.Length -ge 4) { $prefix = $id.Substring(0, 4).ToLowerInvariant() }
    foreach ($k in $pool.Keys) {
        if ($prefix -ne '' -and $k.ToLowerInvariant().StartsWith($prefix)) { $tpl = $pool[$k]; break }
    }
    if ($null -eq $tpl -and $pool.Count -gt 0) {
        $firstKey = @($pool.Keys)[0]
        $tpl = $pool[$firstKey]
    }
    if ($null -eq $tpl) { return $null }
    $copy = $tpl | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    Set-Prop $copy 'slug' $id
    if ($label) { Set-Prop $copy 'display_name' $label } else { Set-Prop $copy 'display_name' $id }
    return $copy
}

function Update-TomlTopLevelValue([string]$text, [string]$key, [string]$value) {
    $nl = "`n"
    if ($text.Contains("`r`n")) { $nl = "`r`n" }
    $trailing = $text.EndsWith("`n")
    $lines = @()
    if ($text -ne '') {
        $lines = @($text -split "`r?`n")
        if ($trailing -and $lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') {
            $lines = @($lines[0..($lines.Count - 2)])
        }
    }
    $firstSec = $lines.Count
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^[ \t]*\[') { $firstSec = $i; break }
    }
    $re = '^([ \t]*' + [regex]::Escape($key) + '[ \t]*=[ \t]*")([^"]*)(")'
    for ($i = 0; $i -lt $firstSec; $i++) {
        $m = ([regex]$re).Match($lines[$i])
        if ($m.Success) {
            if ($m.Groups[2].Value -cne $value) {
                $lines[$i] = $m.Groups[1].Value + $value + $m.Groups[3].Value + $lines[$i].Substring($m.Index + $m.Length)
            }
            $out = ($lines -join $nl)
            if ($trailing) { $out += $nl }
            return $out
        }
    }
    $insertAt = $firstSec
    for ($i = 0; $i -lt $firstSec; $i++) {
        if ($lines[$i] -match '^[ \t]*model_provider[ \t]*=') { $insertAt = $i + 1; break }
    }
    $list = New-Object System.Collections.ArrayList
    foreach ($l in $lines) { [void]$list.Add($l) }
    $list.Insert($insertAt, ($key + ' = "' + $value + '"'))
    $out = (@($list) -join $nl)
    if ($trailing) { $out += $nl }
    return $out
}

function Update-CodexList([string]$baseDir, $entries, [string]$source) {
    if ($entries.Count -eq 0) {
        Write-Host ("{0,-7} {1,-26} {2}" -f 'SKIP', '.codex', 'no models to write') -ForegroundColor Yellow
        return $false
    }
    $pool = Get-CodexCatalogPool $baseDir
    $missing = @()
    foreach ($e in $entries) { if (-not $pool.ContainsKey($e.Id)) { $missing += $e.Id } }
    if ($missing.Count -gt 0) {
        $builtin = Get-CodexBuiltinCatalogPool
        foreach ($k in $builtin.Keys) { if (-not $pool.ContainsKey($k)) { $pool[$k] = $builtin[$k] } }
    }

    $catalogEntries = New-Object System.Collections.ArrayList
    foreach ($e in $entries) {
        $ce = New-CatalogEntry $pool $e.Id $e.Label
        if ($null -ne $ce) { [void]$catalogEntries.Add($ce) }
    }
    if ($catalogEntries.Count -eq 0) {
        Write-Host ("{0,-7} {1,-26} {2}" -f 'SKIP', '.codex', 'no catalog template available') -ForegroundColor Yellow
        return $false
    }

    $catalogPath = Join-Path $baseDir '.codex\models.codelk.json'
    $catalogObj = [pscustomobject]@{ models = @($catalogEntries.ToArray()) }
    $oldNorm = ''
    if (Test-Path -LiteralPath $catalogPath) {
        try { $oldNorm = (([IO.File]::ReadAllText($catalogPath, [Text.Encoding]::UTF8) | ConvertFrom-Json) | ConvertTo-Json -Depth 30) + "`n" } catch { $oldNorm = '' }
    }
    $changed = Save-IfChanged $catalogPath $oldNorm $catalogObj
    Write-Host ("{0,-7} {1,-26} {2,-22} {3}" -f 'LIST', '.codex\models.codelk.json', 'models', ("{0} model(s) ({1})" -f $catalogEntries.Count, $source)) -ForegroundColor Cyan

    # point config.toml at the catalog file (relative to CODEX_HOME)
    $cfgPath = Join-Path $baseDir '.codex\config.toml'
    if (Test-Path -LiteralPath $cfgPath) {
        $cfgText = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8)
        $newCfg = Update-TomlTopLevelValue $cfgText 'model_catalog_json' 'models.codelk.json'
        if ($newCfg -ceq $cfgText) {
            Write-Host ("{0,-7} {1,-26} {2,-22} {3}" -f 'OK', '.codex\config.toml', 'model_catalog_json', 'unchanged') -ForegroundColor Gray
        } else {
            if ($script:Preview) {
                Write-Host ("{0,-7} {1,-26} {2,-22} {3}" -f 'UPDATE', '.codex\config.toml', 'model_catalog_json', 'would write') -ForegroundColor Green
            } else {
                if (-not $script:NoBackup) { Copy-Item -LiteralPath $cfgPath -Destination "$cfgPath.bak" -Force }
                [IO.File]::WriteAllText($cfgPath, $newCfg, (New-Object System.Text.UTF8Encoding($false)))
                Write-Host ("{0,-7} {1,-26} {2,-22} {3}" -f 'UPDATE', '.codex\config.toml', 'model_catalog_json', 'written') -ForegroundColor Green
            }
            $changed = $true
        }
    } else {
        Write-Host ("{0,-7} {1,-26} {2}" -f 'SKIP', '.codex\config.toml', 'file not found') -ForegroundColor Yellow
    }
    return $changed
}

# ------------------------------------------------------------------- Gemini
function Get-GeminiTier([string]$id) {
    if ($id -match '(?i)flash-lite') { return 'flash-lite' }
    if ($id -match '(?i)flash') { return 'flash' }
    if ($id -match '(?i)pro') { return 'pro' }
    return 'custom'
}

function Get-GeminiFamily([string]$id) {
    if ($id -match '^(gemini-\d+(?:\.\d+)?)') { return $Matches[1] }
    if ($id -match '^(gemma-\d+(?:\.\d+)?)') { return $Matches[1] }
    return 'custom'
}

function Update-GeminiList([string]$baseDir, $entries, [string]$source) {
    $path = Join-Path $baseDir '.gemini\settings.json'
    $f = Read-JsonFile $path
    $oldNorm = (($f.Object | ConvertTo-Json -Depth 30) + "`n")
    $obj = $f.Object

    $exp = Get-OrAdd-Object $obj 'experimental'
    Set-Prop $exp 'dynamicModelConfiguration' $true

    $mc = Get-OrAdd-Object $obj 'modelConfigs'
    $defs = Get-OrAdd-Object $mc 'modelDefinitions'
    foreach ($e in $entries) {
        $label = $e.Id
        if ($e.Label) { $label = $e.Label }
        $def = [ordered]@{
            displayName         = $label
            tier                = (Get-GeminiTier $e.Id)
            family              = (Get-GeminiFamily $e.Id)
            isPreview           = $false
            isVisible           = $true
            dialogDescription   = 'Listed from relay model list'
        }
        Set-Prop $defs $e.Id ([pscustomobject]$def)
    }

    $changed = Save-IfChanged $path $oldNorm $obj
    $rel = Format-Rel $path
    Write-Host ("{0,-7} {1,-26} {2,-22} {3}" -f 'LIST', $rel, 'modelConfigs', ("{0} model(s) ({1})" -f $entries.Count, $source)) -ForegroundColor Cyan
    return $changed
}

# ===================================================================== main
if (-not (Test-Path -LiteralPath $ConfPath)) { throw "Conf file not found: $ConfPath" }
$script:sections = Read-Conf $ConfPath

$script:auto = $true
$autoRaw = Get-ConfValue 'models' 'auto'
if ($null -ne $autoRaw -and $autoRaw -ne '') { $script:auto = ($autoRaw -notmatch '(?i)^(false|0|no)$') }
$replaceBuiltinRaw = Get-ConfValue 'models' 'replaceBuiltInOptions'

$changedAny = $false

# Claude
$claude = Resolve-ModelEntries 'claude' 'CLAUDE_MODELS' (Get-ConfValue 'claude' 'ANTHROPIC_BASE_URL') (Get-ConfValue 'claude' 'ANTHROPIC_AUTH_TOKEN') (Get-ConfValue 'claude' 'ANTHROPIC_MODEL')
if ($claude.Entries.Count -gt 0) {
    if (Update-ClaudeList $BaseDir $claude.Entries $claude.Source $replaceBuiltinRaw) { $changedAny = $true }
} else {
    Write-Host ("{0,-7} {1,-26} {2}" -f 'SKIP', '.claude\settings.json', 'no models available') -ForegroundColor Yellow
}

# Codex
$codex = Resolve-ModelEntries 'codex' 'CODELK_MODELS' (Get-ConfValue 'codex' 'base_url') (Get-ConfValue 'codex' 'CODELK_API_KEY') (Get-ConfValue 'codex' 'model')
if ($codex.Entries.Count -gt 0) {
    if (Update-CodexList $BaseDir $codex.Entries $codex.Source) { $changedAny = $true }
} else {
    Write-Host ("{0,-7} {1,-26} {2}" -f 'SKIP', '.codex', 'no models available') -ForegroundColor Yellow
}

# Gemini
$gemini = Resolve-ModelEntries 'gemini' 'GEMINI_MODELS' (Get-ConfValue 'gemini' 'GOOGLE_GEMINI_BASE_URL') (Get-ConfValue 'gemini' 'GEMINI_API_KEY') (Get-ConfValue 'gemini' 'GEMINI_MODEL')
if ($gemini.Entries.Count -gt 0) {
    if (Update-GeminiList $BaseDir $gemini.Entries $gemini.Source) { $changedAny = $true }
} else {
    Write-Host ("{0,-7} {1,-26} {2}" -f 'SKIP', '.gemini\settings.json', 'no models available') -ForegroundColor Yellow
}

if ($script:Preview) {
    Write-Host "Preview only - nothing written." -ForegroundColor Cyan
} else {
    if ($changedAny) { Write-Host "Model lists synced." -ForegroundColor Cyan }
    else { Write-Host "Model lists already up to date." -ForegroundColor Cyan }
}
