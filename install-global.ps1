# install-global.ps1
# Installs the settings from privacy-settings.conf as per-user GLOBAL defaults:
#   %USERPROFILE%\.claude\settings.json  <- [Claude] ANTHROPIC_BASE_URL / ANTHROPIC_AUTH_TOKEN / ANTHROPIC_MODEL
#   %USERPROFILE%\.codex\config.toml     <- [Codex]  model / base_url
#   User environment variable CODELK_API_KEY <- [Codex] CODELK_API_KEY (User scope)
#   %USERPROFILE%\.gemini\settings.json  <- [Gemini] GEMINI_MODEL (model.name)
#   %USERPROFILE%\.gemini\.env           <- [Gemini] GOOGLE_GEMINI_BASE_URL / GEMINI_API_KEY / GEMINI_MODEL
#   %USERPROFILE%\.codex\AGENTS.md       <- no-attribution rules (single global governance source)
#   %USERPROFILE%\.claude\CLAUDE.md      <- thin discovery wrapper over AGENTS.md
#   %USERPROFILE%\.gemini\GEMINI.md      <- thin discovery wrapper over AGENTS.md
# (the wrappers reuse the root templates, rewired to ../.codex\AGENTS.md)
# Plus the /model picker lists via sync-models.ps1 (same #Models rules as the
# project mode). Skip with -SkipModels.
#
# Unlike the project-isolated setup (start-*.ps1), these settings apply to every
# terminal and VS Code window on this Windows account. Existing files are merged
# (only the listed fields are touched) and backed up first. A manifest in
# %USERPROFILE%\.codelk-vs-global records what was created/backed up so that
# -Uninstall can restore the previous state.
#
# Usage:
#   .\install-global.ps1                      install / update global user settings
#   .\install-global.ps1 -Preview             show what would change, write nothing
#   .\install-global.ps1 -Uninstall           restore files and env var from the manifest
#   .\install-global.ps1 -Uninstall -Preview  show what uninstall would do
#   .\install-global.ps1 -Uninstall -Force    restore even if the value was changed after install
#   .\install-global.ps1 -TargetHome C:\x     install into another folder (for testing)
#   .\install-global.ps1 -SkipEnvVar          do not touch the User environment variable
#   .\install-global.ps1 -NoBackup            skip manifest backups (uninstall cannot restore files)
#   .\install-global.ps1 -IncludePlaceholders also write placeholder values
#   .\install-global.ps1 -SkipModels          do not sync /model picker lists
# NOTE: keep this file ASCII-only (Windows PowerShell 5.1 misreads UTF-8 without BOM)

[CmdletBinding()]
param(
    [string]$ConfPath,
    [switch]$Preview,
    [switch]$Uninstall,
    [switch]$IncludePlaceholders,
    [switch]$NoBackup,
    [switch]$SkipEnvVar,
    [switch]$Force,
    [switch]$SkipModels,
    [string]$TargetHome
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

if (-not $TargetHome) { $TargetHome = $env:USERPROFILE }
$TargetHome = $TargetHome.TrimEnd('\', '/')
if (-not (Test-Path -LiteralPath $TargetHome)) { throw "Target home not found: $TargetHome" }

$script:manifestDir = Join-Path $TargetHome '.codelk-vs-global'
$script:manifestPath = Join-Path $script:manifestDir 'manifest.json'
$script:manifestFiles = @()
$script:manifestEnv = @()
$script:manifestInstalledAt = $null

# ============================================================ shared helpers
function Format-Rel([string]$full) {
    if ($full.StartsWith($TargetHome, [StringComparison]::OrdinalIgnoreCase)) {
        return '~' + $full.Substring($TargetHome.Length)
    }
    return $full
}

function Mask([string]$v, [bool]$secret) {
    if ($null -eq $v -or $v -eq '') { return '(empty)' }
    if (-not $secret) { return $v }
    if ($v.Length -le 8) { return '********' }
    return $v.Substring(0, 4) + '...' + $v.Substring($v.Length - 4)
}

$script:results = New-Object System.Collections.ArrayList
function Add-Result([string]$status, [string]$file, [string]$key, [string]$detail) {
    [void]$script:results.Add([pscustomobject]@{ Status = $status; File = $file; Key = $key; Detail = $detail })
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

# ------------------------------------------------------------------- conf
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

# ------------------------------------------------------------- file states
$script:files = @{}

function Get-TextFile([string]$path, [string]$templatePath) {
    if ($script:files.ContainsKey($path)) { return $script:files[$path] }
    $exists = Test-Path -LiteralPath $path
    $src = $path
    $created = $false
    if (-not $exists) {
        $created = $true
        if ($templatePath -and (Test-Path -LiteralPath $templatePath)) { $src = $templatePath }
        else { $src = $null }
    }
    $bom = $false
    $text = ''
    if ($null -ne $src) {
        $raw = [IO.File]::ReadAllBytes($src)
        if ($raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF) {
            $bom = $true
            $text = [Text.Encoding]::UTF8.GetString($raw, 3, $raw.Length - 3)
        } else {
            $text = [Text.Encoding]::UTF8.GetString($raw, 0, $raw.Length)
        }
    }
    $st = [pscustomobject]@{
        Path = $path; Text = $text; Original = $text; Bom = $bom
        Existed = $exists; Created = $created; Changed = $false
    }
    $script:files[$path] = $st
    return $st
}

function Write-StateFile($st) {
    $dir = Split-Path $st.Path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $enc = New-Object System.Text.UTF8Encoding($st.Bom)
    [IO.File]::WriteAllText($st.Path, $st.Text, $enc)
}

function Remove-DiscoveryWrapperBlock([string]$text) {
    $start = '<!-- CODELK-VS: discovery-wrapper:start -->'
    $end = '<!-- CODELK-VS: discovery-wrapper:end -->'
    $i = $text.IndexOf($start)
    $j = $text.IndexOf($end)
    if ($i -lt 0 -or $j -lt $i) { return $text }
    $before = $text.Substring(0, $i).TrimEnd("`r", "`n")
    $after = $text.Substring($j + $end.Length).TrimStart("`r", "`n")
    if ($before -eq '') { return $after }
    if ($after -eq '') { return $before + "`n" }
    return $before + "`n`n" + $after
}

function Remove-NoAttributionBlock([string]$text) {
    $start = '<!-- CODELK-VS: no-attribution:start -->'
    $end = '<!-- CODELK-VS: no-attribution:end -->'
    $i = $text.IndexOf($start)
    $j = $text.IndexOf($end)
    if ($i -lt 0 -or $j -lt $i) { return $text }
    $before = $text.Substring(0, $i).TrimEnd("`r", "`n")
    $after = $text.Substring($j + $end.Length).TrimStart("`r", "`n")
    if ($before -eq '') { return $after }
    if ($after -eq '') { return $before + "`n" }
    return $before + "`n`n" + $after
}

function Test-InstructionFile([string]$path) {
    return ($path -match '(?i)\\(\.claude\\CLAUDE\.md|\.codex\\AGENTS\.md|\.gemini\\GEMINI\.md)$')
}

# ------------------------------------------------------------- JSON helpers
function Get-JsonProp($obj, [string]$name) {
    if ($null -eq $obj) { return $null }
    $p = $obj.PSObject.Properties[$name]
    if ($null -eq $p) { return $null }
    return $p.Value
}

function Set-JsonPath($rootObj, [string[]]$path, $value, [ref]$old) {
    $cur = $rootObj
    for ($i = 0; $i -lt $path.Length - 1; $i++) {
        $name = $path[$i]
        $p = $cur.PSObject.Properties[$name]
        if ($null -eq $p -or $null -eq $p.Value -or ($p.Value -isnot [pscustomobject])) {
            $child = [pscustomobject]@{}
            $cur | Add-Member -NotePropertyName $name -NotePropertyValue $child -Force
            $cur = $child
        } else {
            $cur = $p.Value
        }
    }
    $last = $path[$path.Length - 1]
    $p = $cur.PSObject.Properties[$last]
    if ($null -ne $p -and $null -ne $p.Value) { $old.Value = [string]$p.Value }
    else { $old.Value = '' }
    $cur | Add-Member -NotePropertyName $last -NotePropertyValue $value -Force
}

function Remove-JsonPath($rootObj, [string[]]$path) {
    $cur = $rootObj
    for ($i = 0; $i -lt $path.Length - 1; $i++) {
        $p = $cur.PSObject.Properties[$path[$i]]
        if ($null -eq $p -or $null -eq $p.Value) { return }
        $cur = $p.Value
    }
    $last = $path[$path.Length - 1]
    if ($null -ne $cur.PSObject.Properties[$last]) { $cur.PSObject.Properties.Remove($last) }
}

function Read-JsonObject($st, [string]$rel) {
    if ($st.Text.Trim() -eq '') { return [pscustomobject]@{} }
    try { $obj = $st.Text | ConvertFrom-Json }
    catch { Add-Result 'ERROR' $rel '(json)' 'existing file is not valid JSON; left untouched'; return $null }
    if ($null -eq $obj) { return [pscustomobject]@{} }
    return $obj
}

# ================================================================ installers
function Install-Claude([string]$homeDir) {
    $target = Join-Path $homeDir '.claude\settings.json'
    $rel = Format-Rel $target
    $st = Get-TextFile $target (Join-Path $root 'templates\.claude\settings.json.example')
    $obj = Read-JsonObject $st $rel
    if ($null -eq $obj) { return }

    $keys = @(
        @{ Key = 'ANTHROPIC_BASE_URL';   Secret = $false },
        @{ Key = 'ANTHROPIC_AUTH_TOKEN'; Secret = $true  },
        @{ Key = 'ANTHROPIC_MODEL';      Secret = $false }
    )
    $anyValue = $false
    $anyChange = $false
    foreach ($k in $keys) {
        $rv = Resolve-Value 'claude' $k.Key
        if (-not $rv.Ok) {
            Add-Result 'SKIP' $rel $k.Key $rv.Reason
            if ($st.Created) {
                $before = ($obj | ConvertTo-Json -Depth 20 -Compress)
                Remove-JsonPath $obj @('env', $k.Key)
                if (($obj | ConvertTo-Json -Depth 20 -Compress) -ne $before) { $anyChange = $true }
            }
            continue
        }
        $old = ''
        Set-JsonPath $obj @('env', $k.Key) $rv.Value ([ref]$old)
        $anyValue = $true
        if ($old -ceq $rv.Value) {
            Add-Result 'OK' $rel $k.Key 'unchanged'
        } else {
            $status = 'UPDATE'
            if ($st.Created) { $status = 'CREATE' }
            Add-Result $status $rel $k.Key ((Mask $old $k.Secret) + ' -> ' + (Mask $rv.Value $k.Secret))
            $anyChange = $true
        }
    }
    if ($st.Created -and (-not $anyValue)) {
        Add-Result 'SKIP' $rel '(file)' 'no usable values in conf; file not created'
        return
    }

    # Disable Claude Code attribution (Co-Authored-By / session URL trailers).
    $attr = Get-JsonProp $obj 'attribution'
    $attrOk = ($null -ne $attr -and
        [string](Get-JsonProp $attr 'commit') -ceq '' -and
        [string](Get-JsonProp $attr 'pr') -ceq '' -and
        (Get-JsonProp $attr 'sessionUrl') -eq $false)
    if (-not $attrOk) {
        $newAttr = [pscustomobject]@{ commit = ''; pr = ''; sessionUrl = $false }
        $obj | Add-Member -NotePropertyName 'attribution' -NotePropertyValue $newAttr -Force
        Add-Result $(if ($st.Created) { 'CREATE' } else { 'UPDATE' }) $rel 'attribution' 'disabled (commit/pr empty, sessionUrl false)'
        $anyChange = $true
    } else {
        Add-Result 'OK' $rel 'attribution' 'unchanged (disabled)'
    }

    if ($st.Created -and $anyValue) { $anyChange = $true }
    if ($anyChange) {
        $st.Text = ($obj | ConvertTo-Json -Depth 20) + "`n"
        $st.Changed = $true
    }
}

# --------------------------------------------------------------- TOML helpers
function Split-TomlLines([string]$text) {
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
    return [pscustomobject]@{ Lines = $lines; Nl = $nl; Trailing = $trailing }
}

function Join-TomlLines($doc) {
    $out = ($doc.Lines -join $doc.Nl)
    if ($doc.Trailing) { $out += $doc.Nl }
    return $out
}

# Returns @{ Start = header index; End = index of next section header (or line count) } or $null
function Find-TomlSection($doc, [string]$header) {
    $esc = [regex]::Escape($header)
    $re = '^[ \t]*' + $esc + '[ \t]*$'
    $start = -1
    for ($i = 0; $i -lt $doc.Lines.Count; $i++) {
        if ($doc.Lines[$i] -match $re) { $start = $i; break }
    }
    if ($start -lt 0) { return $null }
    $end = $doc.Lines.Count
    for ($i = $start + 1; $i -lt $doc.Lines.Count; $i++) {
        if ($doc.Lines[$i] -match '^[ \t]*\[') { $end = $i; break }
    }
    return [pscustomobject]@{ Start = $start; End = $end }
}

# Replace the quoted value of a key inside a line range [from, to). Returns old value or $null.
function Set-TomlQuotedInRange($doc, [int]$from, [int]$to, [string]$key, [string]$value) {
    $re = '^([ \t]*' + [regex]::Escape($key) + '[ \t]*=[ \t]*")([^"]*)(")'
    for ($i = $from; $i -lt $to; $i++) {
        $m = ([regex]$re).Match($doc.Lines[$i])
        if ($m.Success) {
            $old = $m.Groups[2].Value
            if ($old -cne $value) {
                $doc.Lines[$i] = $m.Groups[1].Value + $value + $m.Groups[3].Value + $doc.Lines[$i].Substring($m.Index + $m.Length)
            }
            return [pscustomobject]@{ Found = $true; Old = $old; Changed = ($old -cne $value) }
        }
    }
    return [pscustomobject]@{ Found = $false; Old = ''; Changed = $false }
}

function Add-TomlLine($doc, [int]$index, [string]$line) {
    $list = New-Object System.Collections.ArrayList
    foreach ($l in $doc.Lines) { [void]$list.Add($l) }
    $list.Insert($index, $line)
    $doc.Lines = @($list)
}

function Install-Codex([string]$homeDir) {
    $target = Join-Path $homeDir '.codex\config.toml'
    $rel = Format-Rel $target
    $st = Get-TextFile $target (Join-Path $root 'templates\.codex\config.toml.example')

    $rvModel = Resolve-Value 'codex' 'model'
    $rvUrl = Resolve-Value 'codex' 'base_url'
    $anyValue = $false
    if (-not $rvModel.Ok) { Add-Result 'SKIP' $rel 'model' $rvModel.Reason } else { $anyValue = $true }
    if (-not $rvUrl.Ok) { Add-Result 'SKIP' $rel 'base_url' $rvUrl.Reason } else { $anyValue = $true }
    if (-not $anyValue) {
        if ($st.Created) { Add-Result 'SKIP' $rel '(file)' 'no usable values in conf; file not created' }
        return
    }

    $doc = Split-TomlLines $st.Text
    $changed = $false
    $status = 'UPDATE'
    if ($st.Created) { $status = 'CREATE' }
    $providerId = 'codelk'
    $providerHeader = "[model_providers.$providerId]"

    # 1. top-level model
    if ($rvModel.Ok) {
        $firstSection = $doc.Lines.Count
        for ($i = 0; $i -lt $doc.Lines.Count; $i++) {
            if ($doc.Lines[$i] -match '^[ \t]*\[') { $firstSection = $i; break }
        }
        $val = $rvModel.Value.Replace('\', '\\').Replace('"', '\"')
        $r = Set-TomlQuotedInRange $doc 0 $firstSection 'model' $val
        if ($r.Found) {
            if ($r.Changed) {
                $changed = $true
                Add-Result $status $rel 'model' ((Mask $r.Old $false) + ' -> ' + (Mask $rvModel.Value $false))
            } else {
                Add-Result 'OK' $rel 'model' 'unchanged'
            }
        } else {
            Add-TomlLine $doc 0 ('model = "' + $val + '"')
            $changed = $true
            Add-Result $status $rel 'model' ('(added) -> ' + (Mask $rvModel.Value $false))
        }
    }

    # 2. top-level model_provider -> ensure it points at the provider we configure below,
    #    otherwise Codex fails with "Model provider `x` not found".
    $firstSection = $doc.Lines.Count
    for ($i = 0; $i -lt $doc.Lines.Count; $i++) {
        if ($doc.Lines[$i] -match '^[ \t]*\[') { $firstSection = $i; break }
    }
    $rProv = Set-TomlQuotedInRange $doc 0 $firstSection 'model_provider' $providerId
    if ($rProv.Found) {
        if ($rProv.Changed) {
            $changed = $true
            Add-Result $status $rel 'model_provider' (($rProv.Old) + ' -> ' + $providerId)
        } else {
            Add-Result 'OK' $rel 'model_provider' 'unchanged'
        }
    } else {
        $insertAt = 0
        for ($i = 0; $i -lt $firstSection; $i++) {
            if ($doc.Lines[$i] -match '^[ \t]*model[ \t]*=') { $insertAt = $i + 1; break }
        }
        Add-TomlLine $doc $insertAt ('model_provider = "' + $providerId + '"')
        $changed = $true
        Add-Result $status $rel 'model_provider' ('(added) -> ' + $providerId)
    }

    # 3. [model_providers.<id>] section: ensure it exists and base_url / env_key / wire_api are right
    $sec = Find-TomlSection $doc $providerHeader
    if ($null -eq $sec) {
        $lines = @($doc.Lines)
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -ne '') {
            $lines += ''
        }
        $lines += $providerHeader
        $lines += 'name = "Codelk Gateway"'
        if ($rvUrl.Ok) {
            $url = $rvUrl.Value.Replace('\', '\\').Replace('"', '\"')
            $lines += ('base_url = "' + $url + '"')
            Add-Result $status $rel ($providerHeader + '.base_url') ('(added) -> ' + (Mask $rvUrl.Value $false))
        }
        $lines += 'env_key = "CODELK_API_KEY"'
        $lines += 'wire_api = "responses"'
        $doc.Lines = $lines
        $changed = $true
    } else {
        if ($rvUrl.Ok) {
            $url = $rvUrl.Value.Replace('\', '\\').Replace('"', '\"')
            $rUrl = Set-TomlQuotedInRange $doc ($sec.Start + 1) $sec.End 'base_url' $url
            if ($rUrl.Found) {
                if ($rUrl.Changed) {
                    $changed = $true
                    Add-Result $status $rel ($providerHeader + '.base_url') ((Mask $rUrl.Old $false) + ' -> ' + (Mask $rvUrl.Value $false))
                } else {
                    Add-Result 'OK' $rel ($providerHeader + '.base_url') 'unchanged'
                }
            } else {
                Add-TomlLine $doc ($sec.Start + 1) ('base_url = "' + $url + '"')
                $changed = $true
                Add-Result $status $rel ($providerHeader + '.base_url') ('(added) -> ' + (Mask $rvUrl.Value $false))
                $sec = Find-TomlSection $doc $providerHeader
            }
        }
        $rEnv = Set-TomlQuotedInRange $doc ($sec.Start + 1) $sec.End 'env_key' 'CODELK_API_KEY'
        if (-not $rEnv.Found) {
            Add-TomlLine $doc ($sec.Start + 1) 'env_key = "CODELK_API_KEY"'
            $changed = $true
            Add-Result $status $rel ($providerHeader + '.env_key') '(added) -> CODELK_API_KEY'
        } elseif ($rEnv.Changed) {
            $changed = $true
            Add-Result $status $rel ($providerHeader + '.env_key') ($rEnv.Old + ' -> CODELK_API_KEY')
        }
    }

    if ($st.Created) { $changed = $true }
    if ($changed) {
        $st.Text = Join-TomlLines $doc
        if (-not $st.Text.EndsWith("`n")) { $st.Text += "`n" }
        $st.Changed = $true
    }
}

function Install-GeminiSettings([string]$homeDir) {
    $target = Join-Path $homeDir '.gemini\settings.json'
    $rel = Format-Rel $target
    $st = Get-TextFile $target (Join-Path $root 'templates\.gemini\settings.json.example')
    $obj = Read-JsonObject $st $rel
    if ($null -eq $obj) { return }

    $rv = Resolve-Value 'gemini' 'GEMINI_MODEL'
    if (-not $rv.Ok) {
        Add-Result 'SKIP' $rel 'model.name' $rv.Reason
        if ($st.Created) { Add-Result 'SKIP' $rel '(file)' 'no usable values in conf; file not created' }
        return
    }
    $old = ''
    Set-JsonPath $obj @('model', 'name') $rv.Value ([ref]$old)
    if ($old -ceq $rv.Value) {
        Add-Result 'OK' $rel 'model.name' 'unchanged'
        if ($st.Created) {
            $st.Text = ($obj | ConvertTo-Json -Depth 20) + "`n"
            $st.Changed = $true
            Add-Result 'CREATE' $rel '(file)' 'from template'
        }
        return
    }
    $status = 'UPDATE'
    if ($st.Created) { $status = 'CREATE' }
    Add-Result $status $rel 'model.name' ((Mask $old $false) + ' -> ' + (Mask $rv.Value $false))
    $st.Text = ($obj | ConvertTo-Json -Depth 20) + "`n"
    $st.Changed = $true
}

function Set-DotEnvKey($st, [string]$rel, [string]$confKey, [switch]$IsSecret) {
    $pattern = '(?m)^(' + [regex]::Escape($confKey) + '=)([^\r\n]*)(\r?)$'
    $rv = Resolve-Value 'gemini' $confKey
    if (-not $rv.Ok) {
        Add-Result 'SKIP' $rel $confKey $rv.Reason
        return $false
    }
    $r = Set-Value -Text $st.Text -Pattern $pattern -Value $rv.Value
    if (-not $r.Found) {
        $nl = "`n"
        if ($st.Text.Contains("`r`n")) { $nl = "`r`n" }
        $lead = ''
        if ($st.Text.Length -gt 0 -and -not $st.Text.EndsWith("`n")) { $lead = $nl }
        $st.Text = $st.Text + $lead + $confKey + '=' + $rv.Value + $nl
        $st.Changed = $true
        Add-Result 'APPEND' $rel $confKey ((Mask '' $IsSecret) + ' -> ' + (Mask $rv.Value $IsSecret))
        return $true
    }
    if (-not $r.Changed) {
        Add-Result 'OK' $rel $confKey 'unchanged'
        return $true
    }
    $st.Text = $r.Text
    $st.Changed = $true
    $status = 'UPDATE'
    if ($st.Created) { $status = 'CREATE' }
    Add-Result $status $rel $confKey ((Mask $r.Old $IsSecret) + ' -> ' + (Mask $rv.Value $IsSecret))
    return $true
}

function Install-GeminiEnv([string]$homeDir) {
    $target = Join-Path $homeDir '.gemini\.env'
    $rel = Format-Rel $target
    $st = Get-TextFile $target (Join-Path $root 'templates\.env.example')

    $anyValue = $false
    if (Set-DotEnvKey $st $rel 'GOOGLE_GEMINI_BASE_URL') { $anyValue = $true }
    if (Set-DotEnvKey $st $rel 'GEMINI_API_KEY' -IsSecret) { $anyValue = $true }
    if (Set-DotEnvKey $st $rel 'GEMINI_MODEL') { $anyValue = $true }

    if ($st.Created -and (-not $anyValue)) {
        Add-Result 'SKIP' $rel '(file)' 'no usable values in conf; file not created'
        return
    }
    if ($st.Created) {
        # clear template placeholders for keys that were skipped in the conf
        $anyChange = $false
        foreach ($confKey in @('GOOGLE_GEMINI_BASE_URL', 'GEMINI_API_KEY', 'GEMINI_MODEL')) {
            $rv = Resolve-Value 'gemini' $confKey
            if (-not $rv.Ok) {
                $pattern = '(?m)^(' + [regex]::Escape($confKey) + '=)([^\r\n]*)(\r?)$'
                $r0 = Set-Value -Text $st.Text -Pattern $pattern -Value ''
                if ($r0.Found -and $r0.Changed) { $st.Text = $r0.Text; $anyChange = $true }
            }
        }
        if ($anyChange -or $st.Text -ne $st.Original) { $st.Changed = $true }
    }
}

# Merge the marked no-attribution block from a template into an instruction file
# (CLAUDE.md / AGENTS.md / GEMINI.md). Existing content is preserved; the block is
# replaced in place when the markers are already present, otherwise appended.
function Install-InstructionFile([string]$homeDir, [string]$relPath, [string]$templateRel) {
    $target = Join-Path $homeDir $relPath
    $rel = Format-Rel $target
    $tplPath = Join-Path $root $templateRel
    if (-not (Test-Path -LiteralPath $tplPath)) {
        Add-Result 'SKIP' $rel '(file)' ('template missing: ' + $templateRel)
        return
    }
    $start = '<!-- CODELK-VS: no-attribution:start -->'
    $end = '<!-- CODELK-VS: no-attribution:end -->'
    $tplText = [IO.File]::ReadAllText($tplPath, [Text.Encoding]::UTF8)
    $i0 = $tplText.IndexOf($start)
    $j0 = $tplText.IndexOf($end)
    if ($i0 -lt 0 -or $j0 -lt $i0) {
        Add-Result 'SKIP' $rel '(file)' 'marker block missing in template'
        return
    }
    $block = $tplText.Substring($i0, $j0 + $end.Length - $i0)

    $st = Get-TextFile $target $null
    $nl = "`n"
    if ($st.Text.Contains("`r`n")) { $nl = "`r`n" }
    $blockNorm = (($block -replace "`r`n", "`n") -replace "`n", $nl)

    if ($st.Existed) {
        $i = $st.Text.IndexOf($start)
        $j = $st.Text.IndexOf($end)
        if ($i -ge 0 -and $j -gt $i) {
            $newText = $st.Text.Substring(0, $i) + $blockNorm + $st.Text.Substring($j + $end.Length)
        } else {
            $lead = $nl
            if ($st.Text.Length -gt 0 -and -not $st.Text.EndsWith("`n")) { $lead = $nl + $nl }
            elseif ($st.Text.Length -eq 0) { $lead = '' }
            $newText = $st.Text + $lead + $blockNorm + $nl
        }
    } else {
        $newText = $blockNorm + "`n"
    }

    if ($st.Existed -and $newText -ceq $st.Text) {
        Add-Result 'OK' $rel '(file)' 'unchanged'
        return
    }
    $st.Text = $newText
    $st.Changed = $true
    $status = 'UPDATE'
    if ($st.Created) { $status = 'CREATE' }
    Add-Result $status $rel '(file)' 'no-attribution rules'
}

# Install a thin discovery wrapper (e.g. .claude\CLAUDE.md -> ../.codex/AGENTS.md).
# The root wrapper template references AGENTS.md; targetRef rewrites that pointer
# so global wrappers point at the single global governance source (.codex\AGENTS.md).
# Existing user content is preserved; a wrapper block (discovery-wrapper markers)
# is replaced in place, and a legacy file that only holds our old no-attribution
# block is replaced by the wrapper.
function Install-WrapperFile([string]$homeDir, [string]$relPath, [string]$templateRel, [string]$targetRef) {
    $target = Join-Path $homeDir $relPath
    $rel = Format-Rel $target
    $tplPath = Join-Path $root $templateRel
    if (-not (Test-Path -LiteralPath $tplPath)) {
        Add-Result 'SKIP' $rel '(file)' ('template missing: ' + $templateRel)
        return
    }
    $tplText = [IO.File]::ReadAllText($tplPath, [Text.Encoding]::UTF8)
    $wrapper = $tplText.Replace('AGENTS.md', $targetRef)

    $st = Get-TextFile $target $null
    $nl = "`n"
    if ($st.Text.Contains("`r`n")) { $nl = "`r`n" }
    $wrapperNorm = (($wrapper -replace "`r`n", "`n") -replace "`n", $nl)
    $oldStart = '<!-- CODELK-VS: no-attribution:start -->'
    $wStart = '<!-- CODELK-VS: discovery-wrapper:start -->'
    $wEnd = '<!-- CODELK-VS: discovery-wrapper:end -->'

    if ($st.Existed) {
        if ($st.Text -ceq $wrapperNorm) {
            Add-Result 'OK' $rel '(file)' 'unchanged'
            return
        }
        $i = $st.Text.IndexOf($wStart)
        $j = $st.Text.IndexOf($wEnd)
        if ($i -ge 0 -and $j -gt $i) {
            $newText = $st.Text.Substring(0, $i) + $wrapperNorm.TrimEnd("`r", "`n") + $st.Text.Substring($j + $wEnd.Length)
        } else {
            $withoutBlock = Remove-NoAttributionBlock $st.Text
            $hasBlock = $st.Text.Contains($oldStart)
            $onlyBlock = ($hasBlock -and $withoutBlock.Trim() -eq '')
            if ($onlyBlock -or $st.Text.Trim() -eq '') {
                $newText = $wrapperNorm
            } else {
                $base = $withoutBlock.TrimEnd("`r", "`n")
                if ($base -eq '') { $newText = $wrapperNorm }
                else { $newText = $base + $nl + $nl + $wrapperNorm }
            }
        }
    } else {
        $newText = $wrapperNorm
    }

    if ($st.Existed -and $newText -ceq $st.Text) {
        Add-Result 'OK' $rel '(file)' 'unchanged'
        return
    }
    $st.Text = $newText
    $st.Changed = $true
    $status = 'UPDATE'
    if ($st.Created) { $status = 'CREATE' }
    Add-Result $status $rel '(file)' ('thin wrapper -> ' + $targetRef)
}

# ================================================================== manifest
function Get-StringHash([string]$value) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($value)
        return (([BitConverter]::ToString($sha.ComputeHash($bytes))) -replace '-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Get-FileHashHex([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return '' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [IO.File]::ReadAllBytes($path)
        return (([BitConverter]::ToString($sha.ComputeHash($bytes))) -replace '-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Load-Manifest {
    $script:manifestFiles = @()
    $script:manifestEnv = @()
    if (Test-Path -LiteralPath $script:manifestPath) {
        try {
            $m = [IO.File]::ReadAllText($script:manifestPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($null -ne $m) {
                if ($null -ne $m.files) { $script:manifestFiles = @($m.files) }
                if ($null -ne $m.env) { $script:manifestEnv = @($m.env) }
                if ($null -ne $m.installedAt) { $script:manifestInstalledAt = [string]$m.installedAt }
            }
        } catch {
            throw "Manifest is corrupt: $($script:manifestPath). Fix or delete it before continuing."
        }
    }
    if (-not $script:manifestInstalledAt) { $script:manifestInstalledAt = (Get-Date).ToString('o') }
}

function Backup-File([string]$path) {
    $backupDir = Join-Path $script:manifestDir 'backup'
    if (-not (Test-Path -LiteralPath $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
    $leaf = Split-Path $path -Leaf
    $candidate = "$leaf.bak"
    $n = 0
    while (Test-Path -LiteralPath (Join-Path $backupDir $candidate)) {
        $n++
        $candidate = "$leaf.$n.bak"
    }
    Copy-Item -LiteralPath $path -Destination (Join-Path $backupDir $candidate) -Force
    return $candidate
}

function Track-File([string]$path, [bool]$existed) {
    $existing = $script:manifestFiles | Where-Object { $_.path -eq $path }
    if ($existing) { return }
    $backup = ''
    if ($existed -and (-not $NoBackup)) { $backup = Backup-File $path }
    $script:manifestFiles += [pscustomobject]@{ path = $path; existed = [bool]$existed; backup = $backup; installedHash = '' }
}

function Track-Env([string]$name) {
    $existing = $script:manifestEnv | Where-Object { $_.name -eq $name }
    if ($existing) { return }
    $prev = [Environment]::GetEnvironmentVariable($name, 'User')
    $existed = ($null -ne $prev)
    if (-not $existed) { $prev = '' }
    $script:manifestEnv += [pscustomobject]@{ name = $name; existed = $existed; value = [string]$prev; installedHash = '' }
}

function Set-ManifestFileInstalled([string]$path, [string]$hash) {
    $entry = $script:manifestFiles | Where-Object { $_.path -eq $path }
    if ($entry) { $entry | Add-Member -NotePropertyName installedHash -NotePropertyValue $hash -Force }
}

function Set-ManifestEnvInstalled([string]$name, [string]$hash) {
    $entry = $script:manifestEnv | Where-Object { $_.name -eq $name }
    if ($entry) { $entry | Add-Member -NotePropertyName installedHash -NotePropertyValue $hash -Force }
}

function Save-Manifest {
    if (-not (Test-Path -LiteralPath $script:manifestDir)) {
        New-Item -ItemType Directory -Path $script:manifestDir -Force | Out-Null
    }
    $m = [pscustomobject]@{
        installedAt = $script:manifestInstalledAt
        files       = @($script:manifestFiles)
        env         = @($script:manifestEnv)
    }
    $json = ($m | ConvertTo-Json -Depth 10) + "`n"
    [IO.File]::WriteAllText($script:manifestPath, $json, (New-Object System.Text.UTF8Encoding($false)))
}

# ================================================================= uninstall
function Invoke-Uninstall {
    if (-not (Test-Path -LiteralPath $script:manifestPath)) {
        Write-Host "No manifest found at $($script:manifestPath) - nothing to uninstall." -ForegroundColor Yellow
        return
    }
    Load-Manifest
    Write-Host "Manifest: $($script:manifestPath) (installed $($script:manifestInstalledAt))" -ForegroundColor Cyan
    $skipped = 0

    foreach ($e in $script:manifestEnv) {
        $name = [string]$e.name
        $cur = [Environment]::GetEnvironmentVariable($name, 'User')
        $curStr = ''
        if ($null -ne $cur) { $curStr = [string]$cur }

        # protect values changed after install (only when the manifest recorded what we wrote)
        $installedHash = ''
        if ($null -ne $e.PSObject.Properties['installedHash'] -and $e.installedHash) { $installedHash = [string]$e.installedHash }
        if (-not $Force -and $installedHash -ne '' -and (Get-StringHash $curStr) -ne $installedHash) {
            Write-Host ("WARN         {0} was changed after install (now {1}); left as is. Use -Force to restore anyway." -f $name, (Mask $curStr $true)) -ForegroundColor Yellow
            $skipped++
            continue
        }

        $tag = 'REMOVE ENV'
        $detail = $name
        if ($e.existed) {
            $tag = 'RESTORE ENV'
            $detail = $name + ' = ' + (Mask ([string]$e.value) $true)
        }
        Write-Host ("{0,-12} {1} {2}" -f $tag, $detail, $(if ($Preview) { '(preview)' } else { '' }))
        if (-not $Preview) {
            if ($e.existed) { [Environment]::SetEnvironmentVariable($name, [string]$e.value, 'User') }
            else { [Environment]::SetEnvironmentVariable($name, $null, 'User') }
        }
    }

    foreach ($f in $script:manifestFiles) {
        $path = [string]$f.path
        $rel = Format-Rel $path
        $installedHash = ''
        if ($null -ne $f.PSObject.Properties['installedHash'] -and $f.installedHash) { $installedHash = [string]$f.installedHash }
        $curHash = Get-FileHashHex $path
        $modified = ($curHash -ne '' -and $installedHash -ne '' -and $curHash -ne $installedHash)
        if (-not $Force -and $modified) {
            Write-Host ("WARN         {0} was changed after install; left as is. Use -Force to restore/delete anyway." -f $rel) -ForegroundColor Yellow
            $skipped++
            continue
        }

        if ($f.existed) {
            if ($f.backup) {
                $src = Join-Path (Join-Path $script:manifestDir 'backup') ([string]$f.backup)
                if (Test-Path -LiteralPath $src) {
                    Write-Host ("{0,-12} {1} {2}" -f 'RESTORE', $rel, $(if ($Preview) { '(preview)' } else { '' }))
                    if (-not $Preview) { Copy-Item -LiteralPath $src -Destination $path -Force }
                } else {
                    Write-Host ("WARN         backup missing for {0}; left as is" -f $rel) -ForegroundColor Yellow
                    $skipped++
                }
            } else {
                Write-Host ("WARN         no backup recorded for {0}; left as is" -f $rel) -ForegroundColor Yellow
                $skipped++
            }
        } else {
            if (Test-Path -LiteralPath $path) {
                $handled = $false
                if (Test-InstructionFile $path) {
                    # instruction file created by install: keep any user additions and
                    # remove only our marker blocks instead of deleting the whole file
                    $raw = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
                    if ($raw.Contains('<!-- CODELK-VS: discovery-wrapper:start -->') -or $raw.Contains('<!-- CODELK-VS: no-attribution:start -->')) {
                        $rest = Remove-DiscoveryWrapperBlock $raw
                        $rest = Remove-NoAttributionBlock $rest
                        $rest = $rest.TrimEnd("`r", "`n")
                        if ($rest.Trim() -eq '') {
                            Write-Host ("{0,-12} {1} {2}" -f 'DELETE', $rel, $(if ($Preview) { '(preview)' } else { '' }))
                            if (-not $Preview) { Remove-Item -LiteralPath $path -Force }
                        } else {
                            Write-Host ("{0,-12} {1} {2}" -f 'KEEP', $rel, $(if ($Preview) { '(preview) user content kept; codelk block removed' } else { 'user content kept; codelk block removed' }))
                            if (-not $Preview) { [IO.File]::WriteAllText($path, ($rest + "`n"), (New-Object System.Text.UTF8Encoding($false))) }
                        }
                        $handled = $true
                    }
                }
                if (-not $handled) {
                    Write-Host ("{0,-12} {1} {2}" -f 'DELETE', $rel, $(if ($Preview) { '(preview)' } else { '' }))
                    if (-not $Preview) { Remove-Item -LiteralPath $path -Force }
                }
            } else {
                Write-Host ("{0,-12} {1} {2}" -f 'DELETE', $rel, '(already absent)')
            }
        }
    }

    if ($Preview) {
        Write-Host "Preview only - nothing changed." -ForegroundColor Cyan
        return
    }
    if ($skipped -gt 0) {
        Write-Host ("Uninstall incomplete: {0} item(s) kept. Manifest kept at {1}; re-run with -Force to override." -f $skipped, $script:manifestPath) -ForegroundColor Yellow
        return
    }
    Remove-Item -LiteralPath $script:manifestDir -Recurse -Force
    Write-Host "Uninstall done. Restart VS Code and terminals to pick up the change." -ForegroundColor Cyan
}

# ===================================================================== main
if ($Uninstall) {
    Invoke-Uninstall
    return
}

if (-not $ConfPath) { $ConfPath = Join-Path $root 'privacy-settings.conf' }
if (-not (Test-Path -LiteralPath $ConfPath)) {
    $leaf = Split-Path $ConfPath -Leaf
    $ex = $null
    foreach ($cand in @((Join-Path $root ("templates\$leaf.example")), "$ConfPath.example")) {
        if (Test-Path -LiteralPath $cand) { $ex = $cand; break }
    }
    if ((-not $Preview) -and $ex) {
        Copy-Item -LiteralPath $ex -Destination $ConfPath
        Write-Host "Created $ConfPath from $ex" -ForegroundColor Yellow
        Write-Host "Fill in your values, then re-run this script." -ForegroundColor Yellow
        return
    }
    throw "Conf file not found: $ConfPath"
}
$script:sections = Read-Conf $ConfPath
Load-Manifest

Install-Claude $TargetHome
Install-Codex $TargetHome
Install-GeminiSettings $TargetHome
Install-GeminiEnv $TargetHome
Install-InstructionFile $TargetHome '.codex\AGENTS.md'  'templates\AGENTS.md.example'
Install-WrapperFile $TargetHome '.claude\CLAUDE.md' 'templates\CLAUDE.md.example' '../.codex/AGENTS.md'
Install-WrapperFile $TargetHome '.gemini\GEMINI.md' 'templates\GEMINI.md.example' '../.codex/AGENTS.md'

# Codex key -> user environment variable (User scope)
$rvKey = Resolve-Value 'codex' 'CODELK_API_KEY'
$curUser = [Environment]::GetEnvironmentVariable('CODELK_API_KEY', 'User')
$envChange = $null
if ($SkipEnvVar) {
    Add-Result 'SKIP' '(user env)' 'CODELK_API_KEY' 'skipped (-SkipEnvVar)'
} elseif (-not $rvKey.Ok) {
    Add-Result 'SKIP' '(user env)' 'CODELK_API_KEY' $rvKey.Reason
} elseif ($null -ne $curUser -and $curUser -ceq $rvKey.Value) {
    Add-Result 'OK' '(user env)' 'CODELK_API_KEY' 'unchanged'
} else {
    $status = 'UPDATE'
    if ($null -eq $curUser -or $curUser -eq '') { $status = 'SET' }
    Add-Result $status '(user env)' 'CODELK_API_KEY' ((Mask ([string]$curUser) $true) + ' -> ' + (Mask $rvKey.Value $true))
    $envChange = $rvKey.Value
}

# ------------------------------------------------------------------- report
foreach ($r in $script:results) {
    $color = 'Gray'
    if ($r.Status -in @('UPDATE', 'APPEND', 'CREATE', 'SET')) { $color = 'Green' }
    elseif ($r.Status -in @('SKIP', 'ERROR', 'WARN')) { $color = 'Yellow' }
    Write-Host ("{0,-7} {1,-26} {2,-22} {3}" -f $r.Status, $r.File, $r.Key, $r.Detail) -ForegroundColor $color
}

# -------------------------------------------------------------------- write
$written = 0
if ($Preview) {
    foreach ($st in ($script:files.Values | Where-Object { $_.Changed })) {
        Write-Host ("[preview] would write {0}" -f (Format-Rel $st.Path)) -ForegroundColor Cyan
        if (-not $st.Existed) { Write-Host ("          [preview] would create {0}" -f (Format-Rel $st.Path)) -ForegroundColor Cyan }
        elseif (-not $NoBackup) { Write-Host "          [preview] would back up existing file" -ForegroundColor Cyan }
    }
    if ($null -ne $envChange) {
        Write-Host "[preview] would set User environment variable CODELK_API_KEY = $(Mask $envChange $true)" -ForegroundColor Cyan
    }
    if (-not $SkipModels) {
        $sync = Join-Path $root 'sync-models.ps1'
        if (Test-Path -LiteralPath $sync) {
            Write-Host ""
            Write-Host "--- model lists ---" -ForegroundColor Cyan
            $syncArgs = @{ ConfPath = $ConfPath; BaseDir = $TargetHome; Preview = $true }
            if ($IncludePlaceholders) { $syncArgs['IncludePlaceholders'] = $true }
            & $sync @syncArgs
        }
    }
    Write-Host "Preview only - nothing written." -ForegroundColor Cyan
    return
}

$manifestDirty = $false
if ($null -ne $envChange) {
    Track-Env 'CODELK_API_KEY'
    [Environment]::SetEnvironmentVariable('CODELK_API_KEY', $envChange, 'User')
    Set-ManifestEnvInstalled 'CODELK_API_KEY' (Get-StringHash $envChange)
    Write-Host "set User environment variable CODELK_API_KEY = $(Mask $envChange $true)" -ForegroundColor Green
    $manifestDirty = $true
}

foreach ($st in ($script:files.Values | Sort-Object Path)) {
    if (-not $st.Changed) { continue }
    Track-File $st.Path $st.Existed
    Write-StateFile $st
    Set-ManifestFileInstalled $st.Path (Get-FileHashHex $st.Path)
    Write-Host ("wrote {0}" -f (Format-Rel $st.Path)) -ForegroundColor Green
    $written++
    $manifestDirty = $true
}

# model lists (sync-models.ps1 writes into the same TargetHome)
if (-not $SkipModels) {
    $sync = Join-Path $root 'sync-models.ps1'
    if (Test-Path -LiteralPath $sync) {
        Write-Host ""
        Write-Host "--- model lists ---" -ForegroundColor Cyan
        # track sync targets BEFORE the sync runs, so backups hold the
        # pre-install state even when the main install left the file untouched
        foreach ($t in @('.claude\settings.json', '.codex\config.toml', '.codex\models.codelk.json', '.gemini\settings.json')) {
            $tp = Join-Path $TargetHome $t
            Track-File $tp (Test-Path -LiteralPath $tp)
        }
        $syncArgs = @{ ConfPath = $ConfPath; BaseDir = $TargetHome; NoBackup = $true }
        if ($IncludePlaceholders) { $syncArgs['IncludePlaceholders'] = $true }
        & $sync @syncArgs

        # refresh hashes recorded before the sync modified the files
        foreach ($mf in $script:manifestFiles) {
            if (Test-Path -LiteralPath ([string]$mf.path)) {
                Set-ManifestFileInstalled ([string]$mf.path) (Get-FileHashHex ([string]$mf.path))
            }
        }
        $manifestDirty = $true
    }
}

if ($manifestDirty) { Save-Manifest }

Write-Host ("Done. {0} file(s) updated." -f $written) -ForegroundColor Cyan
Write-Host "Restart VS Code (and open a new terminal) so extensions inherit the User environment variable." -ForegroundColor Cyan
