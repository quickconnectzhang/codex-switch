@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul
set "CODEX_SWITCH_SELF=%~f0"
set "CODEX_SWITCH_ARGS=%~1"
set "CODEX_SWITCH_ARG2=%~2"
set "CODEX_SWITCH_KEYFILE=%TEMP%\codex-switch-key-%RANDOM%%RANDOM%.tmp"
set "CODEX_SWITCH_RCFILE=%TEMP%\codex-switch-rc-%RANDOM%%RANDOM%.tmp"
set "CODEX_SWITCH_DBL=0"
if "%~1"=="" (
  rem Detect Explorer double-click; plain cmd /c must not pause.
  echo %cmdcmdline% | findstr /c:"/c \"\"" >nul 2>&1 && set "CODEX_SWITCH_DBL=1"
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; try { $t=[IO.File]::ReadAllText($env:CODEX_SWITCH_SELF,[Text.Encoding]::UTF8); $m='# >>> CODEX_SWITCH_PS1 >>>'; $i=$t.LastIndexOf($m); if ($i -lt 0) { Write-Host 'embedded script missing'; exit 2 }; $sb=[ScriptBlock]::Create($t.Substring($i)); & $sb; exit 0 } catch { Write-Host ('[X] ' + $_.Exception.Message); exit 1 }"
set "RC=%ERRORLEVEL%"
if exist "%CODEX_SWITCH_RCFILE%" (
  set /p RC=<"%CODEX_SWITCH_RCFILE%"
  del /q "%CODEX_SWITCH_RCFILE%" >nul 2>&1
)
if exist "%CODEX_SWITCH_KEYFILE%" (
  for /f "usebackq tokens=1,* delims==" %%A in ("%CODEX_SWITCH_KEYFILE%") do set "%%A=%%B"
  del /q "%CODEX_SWITCH_KEYFILE%" >nul 2>&1
)
if "%CODEX_SWITCH_DBL%"=="1" (
  echo.
  pause
)
endlocal & exit /b %RC%

# >>> CODEX_SWITCH_PS1 >>>
# Codex switch engine: DeepSeek / Qwen (Bailian) / GLM / Kimi <-> OpenAI official. Compatible with Windows PowerShell 5.1.
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$ManagedTop = @('model', 'model_provider', 'preferred_auth_method', 'forced_login_method', 'model_reasoning_effort', 'model_catalog_json')
$DsModels = @('deepseek-flash', 'deepseek-v4-pro')
$CatalogName = 'deepseek-models.json'
$DsSection = 'model_providers.deepseek'

function Get-CodexHome {
    if ($env:CODEX_HOME -and $env:CODEX_HOME.Trim() -ne '') {
        return [Environment]::ExpandEnvironmentVariables($env:CODEX_HOME.Trim().Trim('"'))
    }
    return (Join-Path $env:USERPROFILE '.codex')
}
$CodexHome = Get-CodexHome
$ConfigPath = Join-Path $CodexHome 'config.toml'
$BackupDir = Join-Path $CodexHome 'backups'
$StatePath = Join-Path $CodexHome '.codex-switch-state.json'
$CatalogPath = Join-Path $CodexHome $CatalogName

# ---------------------------------------------------------------- files

function Read-ConfigText {
    param([string]$Path)
    $info = @{ Exists = $false; Text = ''; Bom = $false; NewLine = "`r`n" }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $info }
    $bytes = [IO.File]::ReadAllBytes($Path)
    $info.Exists = $true
    $off = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $info.Bom = $true; $off = 3 }
    $text = [Text.Encoding]::UTF8.GetString($bytes, $off, $bytes.Length - $off)
    $info.Text = $text
    $crlf = ([regex]::Matches($text, "`r`n")).Count
    $lf = ([regex]::Matches($text, "`n")).Count
    if ($lf -gt 0 -and $crlf -eq 0) { $info.NewLine = "`n" }
    return $info
}

function Write-TextAtomic {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $tmp = $Path + '.codex-switch-tmp'
    [IO.File]::WriteAllText($tmp, $Text, $Utf8NoBom)
    if (Test-Path -LiteralPath $Path) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) }
    else { [IO.File]::Move($tmp, $Path) }
}

function Backup-Config {
    if (-not (Test-Path -LiteralPath $BackupDir)) { New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $ext = if (Test-Path -LiteralPath $ConfigPath -PathType Leaf) { 'bak' } else { 'absent' }
    $n = 0
    do {
        $stampKey = if ($n -eq 0) { $stamp } else { "$stamp-$n" }
        $taken = (Test-Path -LiteralPath (Join-Path $BackupDir "config.toml.$stampKey.bak")) -or (Test-Path -LiteralPath (Join-Path $BackupDir "config.toml.$stampKey.absent"))
        if ($taken) { $n++ }
    } while ($taken)
    $dest = Join-Path $BackupDir "config.toml.$stampKey.$ext"
    if ($ext -eq 'bak') { Copy-Item -LiteralPath $ConfigPath -Destination $dest }
    else { [IO.File]::WriteAllText($dest, "config.toml did not exist before this change.`r`n", $Utf8NoBom) }
    return $dest
}

function Get-Backups {
    if (-not (Test-Path -LiteralPath $BackupDir)) { return @() }
    $items = @(Get-ChildItem -LiteralPath $BackupDir -File | Where-Object { $_.Name -match '^config\.toml\.\d{8}_\d{6}(-\d+)?\.(bak|absent)$' })
    $keyed = foreach ($f in $items) {
        $null = $f.Name -match '^config\.toml\.(\d{8}_\d{6})(?:-(\d+))?\.'
        [pscustomobject]@{ File = $f; Stamp = $matches[1]; Seq = $(if ($matches[2]) { [int]$matches[2] } else { 0 }) }
    }
    return @($keyed | Sort-Object Stamp, Seq, @{ Expression = { $_.File.LastWriteTimeUtc } }, @{ Expression = { $_.File.Name } } | ForEach-Object { $_.File })
}

# ---------------------------------------------------------------- saved previous values

function Read-State {
    if (-not (Test-Path -LiteralPath $StatePath -PathType Leaf)) { return $null }
    try {
        $obj = [IO.File]::ReadAllText($StatePath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        $h = @{}
        foreach ($p in $obj.PSObject.Properties) { $h[$p.Name] = $p.Value }
        if ($h['saved']) { return $h }
    } catch { }
    return $null
}

function Write-State {
    param($State)
    if ($null -eq $State) {
        if (Test-Path -LiteralPath $StatePath) { Remove-Item -LiteralPath $StatePath -Force }
        return
    }
    $o = [ordered]@{ saved = $true }
    foreach ($k in @('model', 'model_reasoning_effort', 'model_catalog_json', 'model_provider')) {
        $v = $State['prev_' + $k]
        if ($null -eq $v) { $o['prev_' + $k] = $null } else { $o['prev_' + $k] = [string]$v }
    }
    Write-TextAtomic $StatePath (($o | ConvertTo-Json -Compress) + "`n")
}

# ---------------------------------------------------------------- TOML scanning

function New-ScanState { return @{ Ml = ''; Depth = 0 } }

function Update-ScanState {
    param([string]$Line, $St)
    $i = 0; $n = $Line.Length
    while ($i -lt $n) {
        $c = $Line[$i]
        $three = $Line.Substring($i, [Math]::Min(3, $n - $i))
        if ($St.Ml -eq 'b') {
            if ($c -eq '\') { $i += 2; continue }
            if ($three -eq '"""') { $St.Ml = ''; $i += 3; continue }
            $i++; continue
        }
        if ($St.Ml -eq 'l') {
            if ($three -eq "'''") { $St.Ml = ''; $i += 3; continue }
            $i++; continue
        }
        if ($c -eq '#') { break }
        if ($three -eq '"""') { $St.Ml = 'b'; $i += 3; continue }
        if ($three -eq "'''") { $St.Ml = 'l'; $i += 3; continue }
        if ($c -eq '"') {
            $i++
            while ($i -lt $n) {
                if ($Line[$i] -eq '\') { $i += 2; continue }
                if ($Line[$i] -eq '"') { $i++; break }
                $i++
            }
            continue
        }
        if ($c -eq "'") {
            $i++
            while ($i -lt $n -and $Line[$i] -ne "'") { $i++ }
            $i++; continue
        }
        if ($c -eq '[' -or $c -eq '{') { $St.Depth++ }
        elseif ($c -eq ']' -or $c -eq '}') { if ($St.Depth -gt 0) { $St.Depth-- } }
        $i++
    }
}

function Split-KeyPath {
    # split a dotted key / header path into unquoted parts; returns $null if malformed
    param([string]$S)
    $parts = New-Object System.Collections.Generic.List[string]
    $cur = New-Object System.Text.StringBuilder
    $i = 0; $n = $S.Length
    $expectPart = $true
    while ($i -lt $n) {
        $c = $S[$i]
        if ($c -eq ' ' -or $c -eq "`t") { $i++; continue }
        if ($c -eq '.') {
            if ($expectPart) { return $null }
            $parts.Add($cur.ToString()); [void]$cur.Clear(); $expectPart = $true; $i++; continue
        }
        if (-not $expectPart) { return $null }
        if ($c -eq '"') {
            $i++
            while ($i -lt $n -and $S[$i] -ne '"') {
                if ($S[$i] -eq '\' -and $i + 1 -lt $n) { [void]$cur.Append($S[$i + 1]); $i += 2; continue }
                [void]$cur.Append($S[$i]); $i++
            }
            if ($i -ge $n) { return $null }
            $i++
        } elseif ($c -eq "'") {
            $i++
            while ($i -lt $n -and $S[$i] -ne "'") { [void]$cur.Append($S[$i]); $i++ }
            if ($i -ge $n) { return $null }
            $i++
        } else {
            $start = $i
            while ($i -lt $n -and $S[$i] -match '[A-Za-z0-9_-]') { $i++ }
            if ($i -eq $start) { return $null }
            [void]$cur.Append($S.Substring($start, $i - $start))
        }
        $expectPart = $false
    }
    if ($expectPart) { return $null }
    $parts.Add($cur.ToString())
    return ,$parts.ToArray()
}

function Find-TopEquals {
    param([string]$Line)
    $i = 0; $n = $Line.Length
    while ($i -lt $n) {
        $c = $Line[$i]
        if ($c -eq '=') { return $i }
        if ($c -eq '"') {
            $i++
            while ($i -lt $n -and $Line[$i] -ne '"') { if ($Line[$i] -eq '\') { $i++ }; $i++ }
        } elseif ($c -eq "'") {
            $i++
            while ($i -lt $n -and $Line[$i] -ne "'") { $i++ }
        }
        $i++
    }
    return -1
}

function Get-HeaderInfo {
    param([string]$Line)
    $t = $Line.Trim()
    if (-not $t.StartsWith('[')) { return $null }
    $arr = $t.StartsWith('[[')
    $s = if ($arr) { $t.Substring(2) } else { $t.Substring(1) }
    # find closing bracket outside quotes
    $i = 0; $n = $s.Length; $close = -1
    while ($i -lt $n) {
        $c = $s[$i]
        if ($c -eq '"') { $i++; while ($i -lt $n -and $s[$i] -ne '"') { if ($s[$i] -eq '\') { $i++ }; $i++ } }
        elseif ($c -eq "'") { $i++; while ($i -lt $n -and $s[$i] -ne "'") { $i++ } }
        elseif ($c -eq ']') { $close = $i; break }
        $i++
    }
    if ($close -lt 0) { return $null }
    $inner = $s.Substring(0, $close)
    $after = $s.Substring($close + 1).Trim()
    if ($arr) { if (-not $after.StartsWith(']')) { return $null }; $after = $after.Substring(1).Trim() }
    if ($after -ne '' -and -not $after.StartsWith('#')) { return $null }
    $parts = Split-KeyPath $inner
    if ($null -eq $parts) { return $null }
    return @{ Parts = $parts; Array = $arr; Path = ($parts -join '.') }
}

function Get-RawValue {
    param([string[]]$Block)
    $first = $Block[0]
    $eq = Find-TopEquals $first
    if ($eq -lt 0) { return '' }
    $v = $first.Substring($eq + 1)
    if ($Block.Count -gt 1) { $v = $v + "`n" + (($Block[1..($Block.Count - 1)]) -join "`n") }
    $v = $v.Trim()
    if ($Block.Count -eq 1) {
        # strip trailing comment outside quotes
        $q = ''
        for ($j = 0; $j -lt $v.Length; $j++) {
            $c = $v[$j]
            if ($q -eq '') {
                if ($c -eq '"' -or $c -eq "'") { $q = $c }
                elseif ($c -eq '#') { $v = $v.Substring(0, $j).Trim(); break }
            } elseif ($q -eq '"') {
                if ($c -eq '\') { $j++ } elseif ($c -eq '"') { $q = '' }
            } else { if ($c -eq "'") { $q = '' } }
        }
    }
    return $v
}

function ConvertTo-PlainString {
    param([string]$Raw)
    if ($Raw.Length -ge 2 -and $Raw.StartsWith('"') -and $Raw.EndsWith('"') -and -not $Raw.StartsWith('"""')) {
        $s = $Raw.Substring(1, $Raw.Length - 2)
        return [regex]::Replace($s, '\\(.)', { param($m) switch ($m.Groups[1].Value) { 'n' { "`n" } 't' { "`t" } default { $m.Groups[1].Value } } })
    }
    if ($Raw.Length -ge 2 -and $Raw.StartsWith("'") -and $Raw.EndsWith("'") -and -not $Raw.StartsWith("'''")) { return $Raw.Substring(1, $Raw.Length - 2) }
    return $Raw
}

function Format-TomlString {
    param([string]$Value)
    $s = $Value -replace '\\', '\\' -replace '"', '\"'
    return '"' + $s + '"'
}

function Split-Lines {
    param([string]$Text)
    if ($null -eq $Text -or $Text -eq '') { return ,@() }
    $t = $Text -replace "`r`n", "`n" -replace "`r", "`n"
    $t = $t.TrimEnd("`n")
    if ($t -eq '') { return ,@() }
    return ,@($t -split "`n")
}

# Records: one logical statement each.
#  Kind: header | kv | text
#  Section: table path containing this record ('' = root)
#  KeyParts: for kv
function Read-TomlRecords {
    param([string[]]$Lines)
    $records = New-Object System.Collections.Generic.List[object]
    $st = New-ScanState
    $section = ''
    $i = 0
    while ($i -lt $Lines.Count) {
        $start = $i
        $line = $Lines[$i]
        $kind = 'text'; $hdr = $null; $kp = $null
        $structural = ($st.Ml -eq '' -and $st.Depth -eq 0)
        if ($structural) {
            $t = $line.Trim()
            if ($t.StartsWith('[')) {
                $hdr = Get-HeaderInfo $line
                if ($hdr) { $kind = 'header' }
            } elseif ($t -ne '' -and -not $t.StartsWith('#')) {
                $eq = Find-TopEquals $line
                if ($eq -gt 0) {
                    $kp = Split-KeyPath $line.Substring(0, $eq)
                    if ($null -ne $kp) { $kind = 'kv' }
                }
            }
        }
        Update-ScanState $line $st
        $i++
        if ($kind -eq 'kv') {
            while ($i -lt $Lines.Count -and ($st.Ml -ne '' -or $st.Depth -gt 0)) { Update-ScanState $Lines[$i] $st; $i++ }
        }
        $block = @($Lines[$start..($i - 1)])
        $recSection = $section
        if ($kind -eq 'header') {
            $section = $hdr.Path
            if ($hdr.Array) { $section = $section + '[]' }
        }
        $records.Add([pscustomobject]@{ Kind = $kind; Lines = $block; Section = $recSection; Header = $hdr; KeyParts = $kp })
    }
    return ,$records
}

function Get-SimpleKey {
    param($Rec)
    if ($Rec.Kind -ne 'kv') { return $null }
    if ($Rec.KeyParts.Count -ne 1) { return $null }
    return $Rec.KeyParts[0]
}

function Test-InDsTable {
    param($Rec)
    return ($Rec.Kind -ne 'header' -and $Rec.Section -eq $DsSection)
}

function Test-IsDsHeader {
    param($Rec)
    return ($Rec.Kind -eq 'header' -and -not $Rec.Header.Array -and $Rec.Header.Path -eq $DsSection)
}

function Get-RootValues {
    param($Records)
    $h = @{}
    foreach ($r in $Records) {
        $k = Get-SimpleKey $r
        if ($k -and $r.Section -eq '' -and -not $h.ContainsKey($k)) { $h[$k] = ConvertTo-PlainString (Get-RawValue $r.Lines) }
    }
    return $h
}

function Get-Mode {
    param($Top)
    $prov = if ($Top.ContainsKey('model_provider')) { [string]$Top['model_provider'] } else { '' }
    if ($prov -eq 'deepseek') {
        $m = if ($Top.ContainsKey('model')) { [string]$Top['model'] } else { '' }
        if ($m -eq 'deepseek-v4-pro') { return 'ds-pro' }
        if ($m -eq 'deepseek-flash') { return 'ds-flash' }
        return 'ds-other'
    }
    if ($prov -ne '' -and $prov -ne 'openai') { return 'other:' + $prov }
    $pref = if ($Top.ContainsKey('preferred_auth_method')) { [string]$Top['preferred_auth_method'] } else { '' }
    $forced = if ($Top.ContainsKey('forced_login_method')) { [string]$Top['forced_login_method'] } else { '' }
    if ($pref -eq 'apikey' -or $forced -eq 'api') { return 'official-api' }
    return 'official'
}

function Test-IsOurCatalog {
    param([string]$Value)
    if ($null -eq $Value) { return $false }
    $v = ($Value -replace '\\', '/').TrimEnd('/')
    return ($v.EndsWith('/' + $CatalogName) -or $v -eq $CatalogName)
}

# ---------------------------------------------------------------- validation

function Test-ConfigText {
    param([string]$Text)
    $errors = New-Object System.Collections.Generic.List[string]
    $records = Read-TomlRecords (Split-Lines $Text)
    $rootKeys = @{}
    $tables = @{}
    $keysIn = @{}
    $dsHeaders = 0
    $seenHeader = $false
    $definedByValue = @{}
    foreach ($r in $records) {
        if ($r.Kind -eq 'header') {
            $seenHeader = $true
            $p = $r.Header.Path
            if ($r.Header.Array) { $tables[$p + '[]'] = $true; continue }
            if ($tables.ContainsKey($p)) { $errors.Add("重复的表 [$p]") }
            $tables[$p] = $true
            if ($p -eq $DsSection) { $dsHeaders++ }
            if ($definedByValue.ContainsKey($p)) { $errors.Add("[$p] 与已有的值定义冲突") }
            continue
        }
        if ($r.Kind -ne 'kv') { continue }
        $full = @()
        if ($r.Section -ne '') { $full += ($r.Section -replace '\[\]$', '') }
        $full += $r.KeyParts
        $fk = $full -join '.'
        $scope = $r.Section
        $id = $scope + '|' + ($r.KeyParts -join '.')
        if ($keysIn.ContainsKey($id)) { $errors.Add("重复的键 $fk") } else { $keysIn[$id] = $true }
        $definedByValue[$fk] = $true
        if ($r.Section -eq '') {
            if ($seenHeader -and $r.KeyParts.Count -eq 1 -and $ManagedTop -contains $r.KeyParts[0]) {
                $errors.Add("顶层键 $($r.KeyParts[0]) 出现在 [table] 之后")
            }
            if ($r.KeyParts[0] -eq 'model_providers') { $errors.Add("顶层以值方式定义了 model_providers，会与 [model_providers.*] 冲突") }
        }
    }
    if ($dsHeaders -gt 1) { $errors.Add('重复的 [model_providers.deepseek] 段') }
    return ,$errors
}

function Test-RootConflict {
    param($Records)
    foreach ($r in $Records) {
        if ($r.Kind -eq 'kv' -and $r.Section -eq '' -and $r.KeyParts[0] -eq 'model_providers') { return $true }
        if ($r.Kind -eq 'header' -and $r.Header.Path -eq 'model_providers' -and -not $r.Header.Array) {
            # [model_providers] parent table is fine
        }
    }
    return $false
}

# ---------------------------------------------------------------- catalog

function Expand-Catalog {
    $b64 = @'
H4sIAAAAAAAC/+1925Ij15Xd+3xFRlER7FIAaFIiOTPVshzNm9QzbLLNy0gKNQOVQB6gkpXIhPJS1RgGHfoIvzjCfvWH6Uu819r7
XBJANSlKGst26kHsqsrMc9v3yzrf/kOWXeyawlXdxVX2e/kpy77l/8vvu2rYym8vCuf2nXO3802VdzcXM//3fes2rl3eu1XXrG9d
j09s8qpz4Ylu2O+btl/euXbVdGV/kCf6dogPFG6TD9X4gYuquY+D5Pt9dVju8359s+ybplr2h73DU5vWuU3T7uKjMpFl5/L2+Mne
verjU2W9H/qlrDmvyr50cd386+hZPL3Lt+7Cfv76eGHdkn9fFq7Py2rZtOW2rPPqeJXyQ73O+7Kpl/umKtdY5bdxDOw/59ncurpL
R6/KXdnLn95+S/5nv/7udBL7vM2rylW67LX8uzuZAv7iB1rLf/nDsqmrQ9yanRxFuZQF1TyRTiaMx+9+Fh8ZOrdsXbdv6s51S9lB
d3LoZb2uBvl2d1vKRJZDhx0q607ms8YenJJJPvSNfPWudPecluykDN+WnG09VFV4ct3UOKHlfVkXQiXYmXf+6d1/fC8uIX+1/N6H
3GbjZCp37ujR5d61a1m8vPLP745nt252+3zdL3lGS38uR3Pb7Zc34BDZs5/LgcVda13eNXVZb5fdsNvl7WEJys3xiQv3SkYtdzKs
EM4JY5y8iVfqpnbJo2W3r/LDss53PN0PhV2/ALt+PGbXwnXrttz3dqqf5L3r+mzTyhaUrs147OU6E+KQ4TKeQ3Zf9jcZaTwj3yxe
N8PK3TnQ/sVNuU3GNTJ1xfGjY9aLDKEnJK8cC4Nzy/g4l0UEitQJVzJ+L0sK412ED3w3+74BR5M/N+JHr/o2z/BYHCAr3F4Glm9k
IIPKvcr2bbOq3K77c8YW6n3t0M/zV+Vu2J0dt79x2U3eFjjUM2OfirAbV0UZqT/J3Hd5XcSzuyu7clVWXjCXXSJId2UtlCEvVeWR
wHhr8fZ77yzeOkcCZb3M9+WxdMrvRHzmOtCyHl4ds9aw37b5qTTYt6WIXM7t7TgtCpCd6yB3urGkTaXQsndyUDkF2MXvmiHLW5d9
IC+/mmV5reyQrfLOFVlTZ7968eX8vUXG5+qCmy2isM26G7wm/JjdN+1tJzLCzfjEoRna7JtmlZVd1jdCFZUssGllPKVR+cIuG4Tj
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
YHwRlI+RibTfEx1Qyaf8JnUBCMsbM7HB9yuV62WrfnR1iCpkFvc0kEYEO2PuWeV8EkbghNTcuMo+DCAh7DeLRJJrC5euj+p+7K3t
NNzL3JU3BvTdebI7D8+y07geMClS81Q7QvzOPVfD9jGDxaj6Ss8s1pjGM0+7DAx1w2w88K42K6QHGYoI1WxFfXsTXKBRN0PQSMyN
beRr0H6LEdBzCg0aAscj+FAgjkbsjqV5NoAPHYO2pg9tZDoiEg6vf2oPTAGkkfnYOcDYi5BnMhDUEzToFEd4GQFXeXAA2j0DXp2A
ZT8EzM0SeghE4e1j+NXwnWOQYkXVHn0PpvQxCPSEujqhrk6oqxPq6oS6OqGuTqirE+rqhLo6oa5OqKsT6uqEujqhrk6oqxPq6oS6
OqGuTqirE+rqhLo6oa5OqKsT6uqEujqhrk6oqxPq6oS6OqGuTqirE+rqhLo6oa5OqKsT6uqEujqhrk6oqxPq6oS6OqGuTqirE+rq
hLo6oa5OqKsT6uqEujqhrk6oqxPq6oS6OqGuTqirE+rqhLo6oa5OqKsT6uqEujqhrk6oqxPq6oS6OqGuTqirE+rqhLo6oa5OqKsT
6uqEujqhrk6oqxPq6oS6OqGuTqirE+rqhLo6oa5OqKt/O9TVi1rE4xI1s0sAgMhIxQVgHmRxZx5B8fBSm6SWPg518rjFQShylxTn
x6Cj5583Nn34jX9IwFa/DQCo8hZwTAthzc652/ndO+DcuEBlhOW9W3UNq3lOJmDtOkv0QqPJ7vAQEGv6wIWY1nEQWubLPYwucvyy
P+wdnvJdNfFRmUgK+hqehBq8SDYF3VO7psj1yIEeG4Fo+az9eAZTttxhCzVku/SV1yfLliXWajkv94gvH0ZAuxfAvuC8CKyUwvSy
E1b+9PZb8r8TDNwwC5/u02UyQ3K8sfyLDTSCtWWSaUkk2iWjvE2Nudz9LO6QMNPS1/p0S8T1H6QsZecfQospgRP8YwlTvS1PZ2iG
y/JeTHKhBOzGO//07j++F5eQv1p+70MBt+7o0aU4Waj1l1f++d3x7KyWe8lzWfqzOJrbbr+8ybsb7NnP5ZDirh3DBB+WauThyRS9
+OKE+E/exCt1U7vk0bIT2+FATYu/fig8+QV48t/emb9IeTKJjOK55+xNg4BjHxpkF1KFOP1yjewQq95xHIvXzQt4GSDzi5tye3Nx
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
'@
    $bytes = [Convert]::FromBase64String(($b64 -replace '\s', ''))
    $ms = New-Object IO.MemoryStream(, $bytes)
    $gz = New-Object IO.Compression.GzipStream($ms, [IO.Compression.CompressionMode]::Decompress)
    $out = New-Object IO.MemoryStream
    $gz.CopyTo($out)
    $gz.Close()
    return ,$out.ToArray()
}

# ---------------------------------------------------------------- provider registry
# Third-party providers supported by this script. All of them speak the OpenAI
# Responses API natively, which is the only wire_api Codex >= 0.94 accepts.
$ProviderOrder = @('deepseek', 'qwen', 'glm', 'kimi')
$Providers = [ordered]@{
    'deepseek' = @{
        Id = 'deepseek'; Label = 'DeepSeek'; EnvKey = 'DEEPSEEK_API_KEY'; AltEnvKeys = @()
        BaseUrl = 'https://api.deepseek.com/'; ModelsUrl = 'https://api.deepseek.com/models'
        BaseUrlEnv = @(); WireApi = 'responses'; Catalog = 'deepseek-models.json'
        DefaultModel = 'deepseek-flash'; Effort = 'high'; KeyPrefix = 'sk-'
        Defaults = @(
            @{ Id = 'deepseek-flash'; Name = 'DeepSeek-Flash'; Ctx = 1048576 }
            @{ Id = 'deepseek-v4-pro'; Name = 'DeepSeek-V4-Pro'; Ctx = 1048576 }
        )
        Keep = '^deepseek'
    }
    'qwen' = @{
        Id = 'qwen'; Label = '千问 / 阿里百炼 (Qwen)'; EnvKey = 'DASHSCOPE_API_KEY'; AltEnvKeys = @()
        BaseUrl = 'https://dashscope.aliyuncs.com/compatible-mode/v1'
        ModelsUrl = 'https://dashscope.aliyuncs.com/compatible-mode/v1/models'
        BaseUrlEnv = @('DASHSCOPE_BASE_URL', 'QWEN_BASE_URL'); WireApi = 'responses'; Catalog = 'qwen-models.json'
        DefaultModel = 'qwen4-max'; Effort = 'high'; KeyPrefix = 'sk-'
        Defaults = @(
            @{ Id = 'qwen4-max'; Name = 'qwen4-max'; Ctx = 0 }
            @{ Id = 'qwen3.8-max'; Name = 'qwen3.8-max'; Ctx = 0 }
            @{ Id = 'qwen3.8-flash'; Name = 'qwen3.8-flash'; Ctx = 0 }
            @{ Id = 'qwen3.7-plus'; Name = 'qwen3.7-plus'; Ctx = 0 }
            @{ Id = 'qwen3.7-flash'; Name = 'qwen3.7-flash'; Ctx = 0 }
        )
        Keep = ''
    }
    'glm' = @{
        Id = 'glm'; Label = '智谱 GLM'; EnvKey = 'ZHIPU_API_KEY'; AltEnvKeys = @('ZAI_API_KEY', 'GLM_API_KEY')
        BaseUrl = 'https://open.bigmodel.cn/api/v1'; ModelsUrl = 'https://open.bigmodel.cn/api/v1/models'
        BaseUrlEnv = @(); WireApi = 'responses'; Catalog = 'glm-models.json'
        DefaultModel = 'glm-5.4'; Effort = 'max'; KeyPrefix = ''
        Defaults = @(
            @{ Id = 'glm-5.4'; Name = 'glm-5.4'; Ctx = 1048576 }
            @{ Id = 'glm-5-turbo'; Name = 'glm-5-turbo'; Ctx = 204800 }
        )
        Keep = '^glm'
    }
    'kimi' = @{
        Id = 'kimi'; Label = '月之暗面 Kimi'; EnvKey = 'MOONSHOT_API_KEY'; AltEnvKeys = @('KIMI_API_KEY')
        BaseUrl = 'https://api.moonshot.cn/v1'; ModelsUrl = 'https://api.moonshot.cn/v1/models'
        BaseUrlEnv = @(); WireApi = 'responses'; Catalog = 'kimi-models.json'
        DefaultModel = 'kimi-k3.1-pro'; Effort = 'high'; KeyPrefix = 'sk-'
        Defaults = @(
            @{ Id = 'kimi-k3.1-pro'; Name = 'kimi-k3.1-pro'; Ctx = 1048576 }
            @{ Id = 'kimi-k3.1-pro-highspeed'; Name = 'kimi-k3.1-pro-highspeed'; Ctx = 1048576 }
            @{ Id = 'kimi-k3'; Name = 'kimi-k3'; Ctx = 1048576 }
        )
        Keep = '^(kimi|moonshot)'
    }
}
$NonChatPattern = '(embedding|embed|rerank|tts|asr|speech|voice|audio|realtime|image|video|ocr|wanx|wan[0-9]|cogview|cogvideo|livetranslate|captioner|moderation)'

function Get-Provider { param([string]$Id) if ($Id -and $Providers.Contains($Id)) { return $Providers[$Id] } return $null }
function Test-IsThirdParty { param([string]$Id) return ($Id -and $Providers.Contains($Id)) }
function Get-ProviderCatalogPath { param($P) return (Join-Path $CodexHome $P.Catalog) }

function Get-ProviderBaseUrl {
    param($P)
    foreach ($n in $P.BaseUrlEnv) {
        $v = Get-KeyValue $n
        if ($v -and $v.Trim() -ne '') { return $v.Trim().Trim('"').TrimEnd('/') }
    }
    return $P.BaseUrl
}
function Get-ProviderModelsUrl {
    param($P)
    $b = Get-ProviderBaseUrl $P
    if ($b -eq $P.BaseUrl) { return $P.ModelsUrl }
    return ($b.TrimEnd('/') + '/models')
}

function Get-ProviderFileToken {
    param($P)
    $info = Read-ConfigText $ConfigPath
    if (-not $info.Exists) { return $null }
    $sec = 'model_providers.' + $P.Id
    foreach ($r in (Read-TomlRecords (Split-Lines $info.Text))) {
        if ($r.Kind -eq 'kv' -and $r.Section -eq $sec -and (Get-SimpleKey $r) -eq 'experimental_bearer_token') {
            $v = ConvertTo-PlainString (Get-RawValue $r.Lines)
            if ($v) { return $v }
        }
    }
    return $null
}

# returns @{ Value; Name } : the key and the env var name it was found in (Name $null = config token)
function Get-ProviderKeyInfo {
    param($P)
    foreach ($n in (@($P.EnvKey) + @($P.AltEnvKeys))) {
        $v = Get-KeyValue $n
        if ($v) { return @{ Value = $v; Name = $n } }
    }
    $tok = Get-ProviderFileToken $P
    if ($tok) { return @{ Value = $tok; Name = $null } }
    return @{ Value = $null; Name = $null }
}

function Get-AllKeyEnvNames {
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($id in $ProviderOrder) {
        $p = $Providers[$id]
        foreach ($n in (@($p.EnvKey) + @($p.AltEnvKeys))) { if (-not $names.Contains($n)) { $names.Add($n) } }
    }
    $names.Add('OPENAI_API_KEY')
    return ,$names.ToArray()
}

# ---------------------------------------------------------------- catalog

function Get-ProtoCatalog {
    $baseJson = [Text.Encoding]::UTF8.GetString((Expand-Catalog))
    return ($baseJson | ConvertFrom-Json)
}

function Get-CatalogSlugs {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
    try {
        $c = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json
        return @($c.models | ForEach-Object { [string]$_.slug })
    } catch { return @() }
}

function Write-CatalogIfChanged {
    param([string]$Path, [string]$Json)
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $old = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
        if ($old -eq $Json) { return $false }
    }
    if (-not (Test-Path -LiteralPath $CodexHome)) { New-Item -ItemType Directory -Path $CodexHome -Force | Out-Null }
    Write-TextAtomic $Path $Json
    return $true
}

function Copy-ProtoEntry {
    param($Proto)
    return (($Proto | ConvertTo-Json -Depth 30) | ConvertFrom-Json)
}

function New-BuiltinCatalogJson {
    param($P, $Proto)
    $list = New-Object System.Collections.Generic.List[object]
    $idx = 1
    foreach ($d in $P.Defaults) {
        $e = Copy-ProtoEntry $Proto
        $e.slug = [string]$d.Id
        $e.display_name = [string]$d.Name
        $e.description = "$($P.Label) model: $($d.Id)"
        $e.visibility = 'list'
        $e.supported_in_api = $true
        $e.priority = $idx
        if ([int64]$d.Ctx -gt 0) {
            $e.context_window = [int64]$d.Ctx
            if ($null -ne $e.PSObject.Properties['max_context_window']) { $e.max_context_window = [int64]$d.Ctx }
        }
        if ($P.Effort) { $e.default_reasoning_level = [string]$P.Effort }
        $list.Add($e)
        $idx++
    }
    return (([PSCustomObject]@{ models = @($list.ToArray()) } | ConvertTo-Json -Depth 30) + [char]13 + [char]10)
}

function Test-KeepModel {
    param($P, [string]$Id)
    $l = $Id.ToLowerInvariant()
    if ($l -match $NonChatPattern) { return $false }
    if ($P.Keep -and $l -notmatch $P.Keep) { return $false }
    return $true
}

function Get-ApiModelList {
    param($Payload)
    if ($null -eq $Payload) { return @() }
    if ($Payload -is [array]) { return @($Payload) }
    foreach ($n in @('data', 'models')) {
        if ($null -ne $Payload.PSObject.Properties[$n] -and $Payload.$n) { return @($Payload.$n) }
    }
    if ($null -ne $Payload.PSObject.Properties['output'] -and $Payload.output) {
        foreach ($n in @('models', 'data')) {
            if ($null -ne $Payload.output.PSObject.Properties[$n] -and $Payload.output.$n) { return @($Payload.output.$n) }
        }
    }
    return @()
}

function Get-ResponseText {
    param($Resp)
    $c = $Resp.Content
    if ($c -is [byte[]]) { return [Text.Encoding]::UTF8.GetString($c) }
    if ($c -is [IO.Stream]) {
        $ms = New-Object IO.MemoryStream
        $c.Position = 0
        $c.CopyTo($ms)
        return [Text.Encoding]::UTF8.GetString($ms.ToArray())
    }
    return [string]$c
}

# Sync <provider>-models.json from GET <models url>. On failure keep an existing
# catalog as-is, otherwise write the built-in default list.
function Sync-ProviderCatalog {
    param($P, [switch]$VerboseFail)
    if (-not (Test-Path -LiteralPath $CodexHome)) { New-Item -ItemType Directory -Path $CodexHome -Force | Out-Null }
    $path = Get-ProviderCatalogPath $P
    $baseCat = Get-ProtoCatalog
    $bySlug = @{}
    $proto = $null
    foreach ($bm in $baseCat.models) {
        if (-not $proto) { $proto = $bm }
        $bySlug[[string]$bm.slug] = $bm
    }
    $existing = @(Get-CatalogSlugs $path)
    $writeFallback = {
        if ($existing.Count -gt 0) { return @{ Synced = $false; Slugs = $existing; Wrote = $false; Path = $path; Kept = $true } }
        if ($P.Id -eq 'deepseek') {
            [IO.File]::WriteAllBytes($path, (Expand-Catalog))
            return @{ Synced = $false; Slugs = @($baseCat.models | ForEach-Object { [string]$_.slug }); Wrote = $true; Path = $path; Kept = $false }
        }
        $w = Write-CatalogIfChanged $path (New-BuiltinCatalogJson $P $proto)
        return @{ Synced = $false; Slugs = @($P.Defaults | ForEach-Object { [string]$_.Id }); Wrote = $w; Path = $path; Kept = $false }
    }
    $ki = Get-ProviderKeyInfo $P
    $key = $ki.Value
    if (-not $key) {
        $res = & $writeFallback
        $src = if ($res.Kept) { '已有' } else { '内置' }
        if ($VerboseFail -or $res.Wrote) { Write-Host "[!] 未检测到 $($P.EnvKey)，$($P.Label) 使用${src}模型列表（设置 Key 后可自动同步最新模型）。" -ForegroundColor Yellow }
        return $res
    }
    $url = Get-ProviderModelsUrl $P
    try {
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
        $resp = Invoke-WebRequest -Uri $url -Headers @{ Authorization = "Bearer $key" } -UseBasicParsing -TimeoutSec 10
        $payload = (Get-ResponseText $resp) | ConvertFrom-Json
        if ($null -ne $payload.PSObject.Properties['success'] -and $payload.success -eq $false) {
            throw ("API 返回错误: " + [string]$payload.msg)
        }
        $apiModels = @(Get-ApiModelList $payload)
        if ($apiModels.Count -eq 0) { throw 'API 返回的模型列表为空' }
        $newModels = New-Object System.Collections.Generic.List[object]
        $slugs = New-Object System.Collections.Generic.List[string]
        $seen = @{}
        $idx = 1
        $ordered = @($apiModels | Where-Object { [string]$_.id -eq $P.DefaultModel }) + @($apiModels | Where-Object { [string]$_.id -ne $P.DefaultModel })
        foreach ($am in $ordered) {
            if ($null -eq $am) { continue }
            $id = ''
            if ($am -is [string]) { $id = $am }
            else {
                if ($null -ne $am.PSObject.Properties['id']) { $id = [string]$am.id }
                if (-not $id -and $null -ne $am.PSObject.Properties['model']) { $id = [string]$am.model }
            }
            if (-not $id -or $seen.ContainsKey($id)) { continue }
            if (-not (Test-KeepModel $P $id)) { continue }
            $seen[$id] = $true
            $known = $bySlug.ContainsKey($id)
            $tpl = if ($known) { $bySlug[$id] } else { $proto }
            $entry = Copy-ProtoEntry $tpl
            $entry.slug = $id
            $nm = $null
            if (-not ($am -is [string]) -and $null -ne $am.PSObject.Properties['name'] -and $am.name) { $nm = [string]$am.name }
            if ($nm) { $entry.display_name = $nm } elseif (-not $known) { $entry.display_name = $id }
            if (-not $known) { $entry.description = "$($P.Label) model: $id" }
            $entry.visibility = 'list'
            $entry.supported_in_api = $true
            $entry.priority = $idx
            $ctx = $null
            if (-not ($am -is [string])) {
                if ($null -ne $am.PSObject.Properties['context_window'] -and $am.context_window) { $ctx = $am.context_window }
                elseif ($null -ne $am.PSObject.Properties['context_length'] -and $am.context_length) { $ctx = $am.context_length }
            }
            if ($ctx) {
                try {
                    $entry.context_window = [int64]$ctx
                    if ($null -ne $entry.PSObject.Properties['max_context_window']) { $entry.max_context_window = [int64]$ctx }
                } catch { }
            }
            if (-not ($am -is [string]) -and $null -ne $am.PSObject.Properties['input_modalities'] -and $am.input_modalities) { $entry.input_modalities = @($am.input_modalities) }
            if (-not ($am -is [string]) -and $null -ne $am.PSObject.Properties['effort'] -and $am.effort -and $am.effort.supported_levels) {
                $descMap = @{}
                if ($tpl.supported_reasoning_levels) {
                    foreach ($rl in $tpl.supported_reasoning_levels) { $descMap[[string]$rl.effort] = [string]$rl.description }
                }
                $rlist = @()
                foreach ($lv in @($am.effort.supported_levels)) {
                    $lvs = [string]$lv
                    $dsc = if ($descMap.ContainsKey($lvs)) { $descMap[$lvs] } else { "Reasoning effort: $lvs" }
                    $rlist += [PSCustomObject]@{ effort = $lvs; description = $dsc }
                }
                if ($rlist.Count -gt 0) { $entry.supported_reasoning_levels = $rlist }
                if ($am.effort.default_level) { $entry.default_reasoning_level = [string]$am.effort.default_level }
            }
            $newModels.Add($entry)
            $slugs.Add($id)
            $idx++
        }
        if ($newModels.Count -eq 0) { throw '没有解析到可用的对话模型' }
        $outJson = (([PSCustomObject]@{ models = @($newModels.ToArray()) } | ConvertTo-Json -Depth 30) + [char]13 + [char]10)
        [void](Write-CatalogIfChanged $path $outJson)
        Write-Host ("[OK] 已从 {0} 同步最新 {1} 模型 ({2} 个): {3}" -f $url, $P.Label, $slugs.Count, ($slugs -join ', ')) -ForegroundColor Green
        return @{ Synced = $true; Slugs = @($slugs); Wrote = $true; Path = $path; Kept = $false }
    } catch {
        $msg = $_.Exception.Message
        $res = & $writeFallback
        $src = if ($res.Kept) { '已有' } else { '内置' }
        Write-Host "[!] $($P.Label) 模型列表同步失败 ($msg)，已回退使用${src}模型目录。" -ForegroundColor Yellow
        return $res
    }
}

function Restart-CodexDesktop {
    $exe = $null
    try { $exe = (Get-Process -Name 'ChatGPT' -ErrorAction SilentlyContinue | Select-Object -First 1).Path } catch { }
    $pkg = $null
    try { $pkg = Get-AppxPackage -Name '*OpenAI*' -ErrorAction SilentlyContinue | Select-Object -First 1 } catch { }
    $running = @(Get-Process -Name 'ChatGPT','codex','codex-computer-use-swift' -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        Write-Host "正在结束旧进程 ($($running.Count) 个)..."
        $running | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
    foreach ($n in (Get-AllKeyEnvNames)) {
        $v = [Environment]::GetEnvironmentVariable($n, 'User')
        if ($v) { [Environment]::SetEnvironmentVariable($n, $v, 'Process') }
    }
    if ($pkg) {
        try {
            $manifest = Get-AppxPackageManifest $pkg
            $appId = ($manifest.Package.Applications.Application | Select-Object -First 1).Id
            Start-Process explorer.exe -ArgumentList "shell:AppsFolder\$($pkg.PackageFamilyName)!$appId"
            Write-Host "[OK] 已重新拉起 Codex / ChatGPT 桌面端 ($($pkg.PackageFamilyName))。" -ForegroundColor Green
            return 0
        } catch { }
    }
    if ($exe -and (Test-Path -LiteralPath $exe)) {
        Start-Process -FilePath $exe
        Write-Host "[OK] 已重新拉起 Codex / ChatGPT 桌面端 ($exe)。" -ForegroundColor Green
        return 0
    }
    Write-Host '[!] 未找到 Codex / ChatGPT 桌面端安装路径，请手动重新打开应用。' -ForegroundColor Yellow
    return 1
}

function Prompt-RestartCodex {
    if (-not (Test-Interactive)) { return }
    $ans = Read-Host '是否现在一键重启 Codex / ChatGPT 桌面端使配置立即生效? [Y/n]'
    if ($null -eq $ans) { return }
    $ans = $ans.Trim().ToLowerInvariant()
    if ($ans -eq '' -or $ans -eq 'y' -or $ans -eq 'yes') {
        [void](Restart-CodexDesktop)
    }
}

# ---------------------------------------------------------------- transform

function Get-ProviderWanted {
    param($P)
    $ki = Get-ProviderKeyInfo $P
    $envName = if ($ki.Name) { $ki.Name } else { $P.EnvKey }
    return [ordered]@{
        'name'                 = (Format-TomlString $P.Id)
        'base_url'             = (Format-TomlString (Get-ProviderBaseUrl $P))
        'wire_api'             = (Format-TomlString $P.WireApi)
        'env_key'              = (Format-TomlString $envName)
        'requires_openai_auth' = 'false'
    }
}

function Test-IsOurCatalog {
    param([string]$Value)
    if ($null -eq $Value) { return $false }
    $v = ($Value -replace '\\', '/').TrimEnd('/')
    foreach ($id in $ProviderOrder) {
        $cn = $Providers[$id].Catalog
        if ($v.EndsWith('/' + $cn) -or $v -eq $cn) { return $true }
    }
    return $false
}

function Get-KnownThirdPartyModels {
    $set = @{}
    foreach ($id in $ProviderOrder) {
        $p = $Providers[$id]
        foreach ($d in $p.Defaults) { $set[[string]$d.Id] = $true }
        foreach ($s in (Get-CatalogSlugs (Get-ProviderCatalogPath $p))) { $set[$s] = $true }
    }
    return $set
}

# Target: deepseek | deepseek-pro | qwen | glm | kimi | official | official-api
function Build-Config {
    param([string]$Text, [string]$Target)
    $records = Read-TomlRecords (Split-Lines $Text)
    if (Test-RootConflict $records) {
        throw "config.toml 以值的方式定义了 model_providers（例如 model_providers = {...} 或 model_providers.deepseek = {...}），无法安全加入 [model_providers.*]，请先手动调整。原文件未改动。"
    }
    $top = Get-RootValues $records
    $curProv = if ($top.ContainsKey('model_provider')) { [string]$top['model_provider'] } else { '' }
    $curMode = Get-Mode $top
    $curIsThird = Test-IsThirdParty $curProv
    $targetProv = if ($Target -eq 'deepseek-pro') { 'deepseek' } else { $Target }
    $toThird = Test-IsThirdParty $targetProv
    $state = Read-State
    $notes = New-Object System.Collections.Generic.List[string]

    $desired = [ordered]@{}
    $newState = $state

    if ($toThird) {
        $P = Get-Provider $targetProv
        if (-not $curIsThird) {
            $newState = @{ saved = $true }
            foreach ($k in @('model', 'model_reasoning_effort', 'model_catalog_json', 'model_provider')) {
                if ($top.ContainsKey($k)) { $newState['prev_' + $k] = [string]$top[$k] } else { $newState['prev_' + $k] = $null }
            }
        }
        $slug = $P.DefaultModel
        if ($Target -eq 'deepseek-pro') { $slug = 'deepseek-v4-pro' }
        elseif ($curProv -eq $P.Id -and $top.ContainsKey('model') -and [string]$top['model'] -ne '') {
            # re-running the same provider keeps a model the user picked in Codex
            $slug = [string]$top['model']
        }
        $desired['model'] = Format-TomlString $slug
        $desired['model_provider'] = Format-TomlString $P.Id
        if ($top.ContainsKey('preferred_auth_method')) { $desired['preferred_auth_method'] = $null }
        if ($top.ContainsKey('forced_login_method')) { $desired['forced_login_method'] = $null }
        $desired['model_reasoning_effort'] = Format-TomlString $P.Effort
        $desired['model_catalog_json'] = Format-TomlString ((Get-ProviderCatalogPath $P) -replace '\\', '/')
        if ($top.ContainsKey('profile')) { $notes.Add('顶层存在 profile，它可能覆盖 model / model_provider，如切换未生效请检查。') }
        if ($top.ContainsKey('openai_base_url')) { $notes.Add('顶层存在 openai_base_url（只影响官方 openai provider，已保留）。') }
        if ($curProv -ne '' -and $curProv -ne 'openai' -and -not $curIsThird) {
            $notes.Add("原来的 model_provider = $curProv 不是本脚本管理的渠道，其配置段已保留，切回官方时会恢复。")
        }
    } else {
        $known = Get-KnownThirdPartyModels
        $canRestore = ($curIsThird -and $null -ne $state)
        if ($curIsThird) {
            $curP = Get-Provider $curProv
            foreach ($k in @('model', 'model_reasoning_effort', 'model_catalog_json')) {
                if ($canRestore) {
                    $pv = $state['prev_' + $k]
                    if ($null -ne $pv -and [string]$pv -ne '') { $desired[$k] = Format-TomlString ([string]$pv) }
                    elseif ($top.ContainsKey($k)) {
                        $cv = [string]$top[$k]
                        if (($k -eq 'model' -and $known.ContainsKey($cv)) -or
                            ($k -eq 'model_catalog_json' -and (Test-IsOurCatalog $cv)) -or
                            ($k -eq 'model_reasoning_effort' -and ($cv -eq 'high' -or $cv -eq $curP.Effort))) { $desired[$k] = $null }
                    }
                } elseif ($top.ContainsKey($k)) {
                    $cv = [string]$top[$k]
                    if ($k -eq 'model' -and $known.ContainsKey($cv)) { $desired[$k] = $null }
                    if ($k -eq 'model_catalog_json' -and (Test-IsOurCatalog $cv)) { $desired[$k] = $null }
                    if ($k -eq 'model_reasoning_effort' -and $cv -eq $curP.Effort -and $curP.Effort -ne 'high') { $desired[$k] = $null }
                }
            }
            $pp = if ($canRestore) { $state['prev_model_provider'] } else { $null }
            if ($pp -and -not (Test-IsThirdParty ([string]$pp))) { $desired['model_provider'] = Format-TomlString ([string]$pp) }
            else { $desired['model_provider'] = $null }
        }
        if ($Target -eq 'official') {
            if ($top.ContainsKey('preferred_auth_method')) { $desired['preferred_auth_method'] = $null }
            if ($top.ContainsKey('forced_login_method')) { $desired['forced_login_method'] = $null }
        } else {
            if ($top.ContainsKey('preferred_auth_method')) { $desired['preferred_auth_method'] = $null }
            $desired['forced_login_method'] = '"api"'
        }
        if (-not $curIsThird -and $top.ContainsKey('model') -and $known.ContainsKey([string]$top['model']) -and $top.ContainsKey('model_catalog_json') -and (Test-IsOurCatalog ([string]$top['model_catalog_json']))) {
            $desired['model'] = $null
        }
        $newState = $null
    }

    # ---- classify records
    $rootRecs = New-Object System.Collections.Generic.List[object]
    $bodyRecs = New-Object System.Collections.Generic.List[object]
    $provRecs = New-Object System.Collections.Generic.List[object]
    $seenHeader = $false
    $provInsertIndex = -1
    $sec = if ($toThird) { 'model_providers.' + $targetProv } else { '' }
    foreach ($r in $records) {
        $isHdr = ($sec -ne '' -and $r.Kind -eq 'header' -and -not $r.Header.Array -and $r.Header.Path -eq $sec)
        $isIn = ($sec -ne '' -and $r.Kind -ne 'header' -and $r.Section -eq $sec)
        if ($isHdr -or $isIn) {
            $seenHeader = $true
            if ($provInsertIndex -lt 0) { $provInsertIndex = $bodyRecs.Count }
            $provRecs.Add($r); continue
        }
        if ($r.Kind -eq 'header') { $seenHeader = $true; $bodyRecs.Add($r); continue }
        if (-not $seenHeader) { $rootRecs.Add($r) } else { $bodyRecs.Add($r) }
    }

    # ---- root
    $rootLines = New-Object System.Collections.Generic.List[string]
    $placed = @{}
    $lastRootKeyEnd = -1
    foreach ($r in $rootRecs) {
        $k = Get-SimpleKey $r
        if ($k -and $desired.Contains($k)) {
            if ($placed.ContainsKey($k)) { continue }
            $placed[$k] = $true
            if ($null -ne $desired[$k]) {
                $rootLines.Add("$k = $($desired[$k])")
                $lastRootKeyEnd = $rootLines.Count
            }
            continue
        }
        foreach ($l in $r.Lines) { $rootLines.Add($l) }
        if ($r.Kind -eq 'kv') { $lastRootKeyEnd = $rootLines.Count }
    }
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($k in $desired.Keys) {
        if (-not $placed.ContainsKey($k) -and $null -ne $desired[$k]) { $missing.Add("$k = $($desired[$k])") }
    }
    if ($missing.Count -gt 0) {
        $at = $lastRootKeyEnd
        if ($at -lt 0) {
            $at = 0
            while ($at -lt $rootLines.Count -and ($rootLines[$at].Trim() -eq '' -or $rootLines[$at].Trim().StartsWith('#'))) { $at++ }
        }
        $rootLines.InsertRange($at, $missing)
    }
    while ($rootLines.Count -gt 0 -and $rootLines[$rootLines.Count - 1].Trim() -eq '') { $rootLines.RemoveAt($rootLines.Count - 1) }

    # ---- target provider table
    $provLines = New-Object System.Collections.Generic.List[string]
    $provExists = $provRecs.Count -gt 0
    if ($toThird) {
        $wanted = Get-ProviderWanted (Get-Provider $targetProv)
        $headerWritten = $false
        foreach ($r in $provRecs) {
            if ($r.Kind -eq 'header') {
                if (-not $headerWritten) {
                    foreach ($l in $r.Lines) { $provLines.Add($l) }
                    $headerWritten = $true
                    foreach ($pk in $wanted.Keys) { $provLines.Add("$pk = $($wanted[$pk])") }
                }
                continue
            }
            $k = Get-SimpleKey $r
            if ($k -and $wanted.Contains($k)) { continue }
            if ($r.Kind -eq 'text') {
                $nonEmpty = @($r.Lines | Where-Object { $_.Trim() -ne '' })
                foreach ($l in $nonEmpty) { $provLines.Add($l) }
                continue
            }
            foreach ($l in $r.Lines) { $provLines.Add($l) }
        }
        if (-not $headerWritten) {
            $provLines.Add("[model_providers.$targetProv]")
            foreach ($pk in $wanted.Keys) { $provLines.Add("$pk = $($wanted[$pk])") }
        }
    }

    # ---- assemble
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($l in $rootLines) { $out.Add($l) }
    $bodyCount = $bodyRecs.Count
    $provPlaced = $false
    if ($provLines.Count -gt 0 -and -not $provExists) { $provInsertIndex = $bodyCount }
    for ($bi = 0; $bi -le $bodyCount; $bi++) {
        if ($provLines.Count -gt 0 -and -not $provPlaced -and $bi -eq $provInsertIndex) {
            if ($out.Count -gt 0 -and $out[$out.Count - 1].Trim() -ne '') { $out.Add('') }
            foreach ($l in $provLines) { $out.Add($l) }
            $provPlaced = $true
        }
        if ($bi -eq $bodyCount) { break }
        $r = $bodyRecs[$bi]
        if ($bi -eq 0 -and $out.Count -gt 0 -and $out[$out.Count - 1].Trim() -ne '' -and $r.Lines[0].Trim() -ne '') { $out.Add('') }
        foreach ($l in $r.Lines) { $out.Add($l) }
    }
    while ($out.Count -gt 0 -and $out[$out.Count - 1].Trim() -eq '') { $out.RemoveAt($out.Count - 1) }
    $nl = [string][char]13 + [char]10
    $text = ''
    if ($out.Count -gt 0) { $text = ($out -join $nl) + $nl }
    return @{ Text = $text; State = $newState; FromMode = $curMode; Notes = $notes; Provider = $(if ($toThird) { $targetProv } else { '' }) }
}

# ---------------------------------------------------------------- keys

function Get-KeyValue {
    param([string]$Name)
    foreach ($scope in @('Process', 'User', 'Machine')) {
        $v = [Environment]::GetEnvironmentVariable($Name, $scope)
        if ($v) { return $v }
    }
    return $null
}

function Save-ProviderKey {
    param($P, [string]$Key)
    if ($null -eq $Key) { $Key = '' }
    $Key = $Key.Trim().Trim('"').Trim("'")
    if ($Key -eq '') { Write-Host '[!] Key 为空，未保存。' -ForegroundColor Yellow; return $false }
    if ($Key -notmatch '^[A-Za-z0-9_\-\.]+$') { Write-Host '[X] Key 含有非法字符（空格、引号等），未保存。' -ForegroundColor Red; return $false }
    if ($P.KeyPrefix -and -not $Key.StartsWith($P.KeyPrefix)) { Write-Host "[!] 注意：$($P.Label) 的 API Key 通常以 $($P.KeyPrefix) 开头，请确认没有粘贴错。" -ForegroundColor Yellow }
    $name = $P.EnvKey
    [Environment]::SetEnvironmentVariable($name, $Key, 'Process')
    if ($env:CODEX_SWITCH_SKIP_USERENV -ne '1') {
        [Environment]::SetEnvironmentVariable($name, $Key, 'User')
    }
    if ($env:CODEX_SWITCH_KEYFILE) { [IO.File]::WriteAllText($env:CODEX_SWITCH_KEYFILE, "$name=$Key", $Utf8NoBom) }
    Write-Host "[OK] $name 已保存到当前会话和当前用户环境变量。" -ForegroundColor Green
    Write-Host '     新打开的终端 / 应用会读到新值；已经打开的 ChatGPT 桌面端需要完全退出后重新打开。'
    return $true
}

function Read-SecretLine {
    param([string]$Prompt)
    if ([Console]::IsInputRedirected) { return [Console]::In.ReadLine() }
    $sec = Read-Host $Prompt -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

function Test-Interactive {
    return (-not [Console]::IsInputRedirected) -and ($env:CODEX_SWITCH_NONINTERACTIVE -ne '1')
}

# ---------------------------------------------------------------- actions

function Get-CurrentProviderId {
    $info = Read-ConfigText $ConfigPath
    if (-not $info.Exists) { return '' }
    $top = Get-RootValues (Read-TomlRecords (Split-Lines $info.Text))
    if ($top.ContainsKey('model_provider')) { return [string]$top['model_provider'] }
    return ''
}

function Get-ModeName {
    param([string]$Mode)
    if ($Mode -eq 'official') { return 'OpenAI 官方默认 (ChatGPT 登录)' }
    if ($Mode -eq 'official-api') { return 'OpenAI 官方 API Key 模式 (OPENAI_API_KEY)' }
    if ($Mode -eq 'deepseek-pro') { return 'DeepSeek (deepseek-v4-pro)' }
    if ($Mode.StartsWith('ds')) { return 'DeepSeek' }
    if ($Providers.Contains($Mode)) { return $Providers[$Mode].Label }
    if ($Mode.StartsWith('other:')) { return ('其他自定义 provider: ' + $Mode.Substring(6)) }
    return $Mode
}

function Invoke-Switch {
    param([string]$Target)
    $info = Read-ConfigText $ConfigPath
    $built = Build-Config $info.Text $Target
    $errs = Test-ConfigText $built.Text
    if ($errs.Count -gt 0) {
        Write-Host '[X] 生成的配置未通过校验，已放弃写入（原文件未改动）：' -ForegroundColor Red
        foreach ($e in $errs) { Write-Host "    - $e" }
        return 3
    }
    $newText = $built.Text
    $LF = [string][char]10
    $CRLF = [string][char]13 + [char]10
    if ($info.Exists -and $info.NewLine -eq $LF) { $newText = $newText -replace $CRLF, $LF }
    if (-not (Test-Path -LiteralPath $CodexHome)) { New-Item -ItemType Directory -Path $CodexHome -Force | Out-Null }
    $bak = Backup-Config
    $provId = $built.Provider
    if ($provId) {
        $P = Get-Provider $provId
        $ki = Get-ProviderKeyInfo $P
        if (-not $ki.Value) {
            Write-Host "[!] 尚未检测到 $($P.EnvKey)。" -ForegroundColor Yellow
            if (Test-Interactive) {
                $k = Read-SecretLine "    现在输入 $($P.Label) API Key 并保存（输入不显示，直接回车跳过；稍后也可用菜单 [2] 设置）"
                if ($k -and $k.Trim() -ne '') { [void](Save-ProviderKey $P $k) }
                else { Write-Host "    已跳过。之后可在菜单选 [2] 或运行 codex-switch.bat setkey $($P.Id) 设置。" }
            } else {
                Write-Host "    请运行 codex-switch.bat setkey $($P.Id) 设置，否则 Codex 无法调用 $($P.Label)。"
            }
        } elseif (-not $ki.Name) {
            Write-Host "[i] $($P.Label) 使用配置文件 [model_providers.$($P.Id)] 中的 experimental_bearer_token。"
        }
        $syncRes = Sync-ProviderCatalog $P
        if (-not $syncRes.Synced -and $syncRes.Wrote) { Write-Host "[OK] 已写入内置 $($P.Label) 模型目录: $($syncRes.Path)" -ForegroundColor Green }
        # if the chosen model is not in the catalog, fall back to the default / first listed model
        $slugs = @(Get-CatalogSlugs (Get-ProviderCatalogPath $P))
        if ($slugs.Count -gt 0 -and $Target -ne 'deepseek-pro') {
            $m = [regex]::Match($newText, '(?m)^model\s*=\s*"([^"]*)"')
            if ($m.Success -and ($slugs -notcontains $m.Groups[1].Value)) {
                $pick = if ($slugs -contains $P.DefaultModel) { $P.DefaultModel } else { $slugs[0] }
                $newText = $newText.Substring(0, $m.Index) + 'model = ' + (Format-TomlString $pick) + $newText.Substring($m.Index + $m.Length)
                Write-Host "[!] 模型 $($m.Groups[1].Value) 不在 $($P.Catalog) 中，已改用 $pick。" -ForegroundColor Yellow
            }
        }
    }
    Write-TextAtomic $ConfigPath $newText
    Write-State $built.State
    $shown = if ($provId) { $provId } else { $Target }
    Write-Host "[OK] 已切换到 $(Get-ModeName $shown)" -ForegroundColor Green
    if ($provId) {
        $mm = [regex]::Match($newText, '(?m)^model\s*=\s*"([^"]*)"')
        if ($mm.Success) { Write-Host "     当前模型: $($mm.Groups[1].Value)（可在 Codex 中用 /model 或桌面端下拉框切换该渠道的其他模型）" }
    }
    Write-Host "     配置文件: $ConfigPath"
    Write-Host "     修改前备份: $bak"
    foreach ($nline in $built.Notes) { Write-Host "[!] $nline" -ForegroundColor Yellow }
    if ($Target -eq 'official-api' -and -not (Get-KeyValue 'OPENAI_API_KEY')) {
        Write-Host '[!] 尚未检测到 OPENAI_API_KEY 环境变量，官方 API Key 模式需要它。' -ForegroundColor Yellow
    }
    if (Test-Interactive) {
        Prompt-RestartCodex
    } else {
        Write-Host '     提示: 重启 Codex / ChatGPT 桌面端后生效（可运行 codex-switch.bat restart 一键重启）。'
    }
    return 0
}

function Select-ProviderInteractive {
    param([string]$Prompt)
    Write-Host $Prompt
    $i = 1
    foreach ($id in $ProviderOrder) { Write-Host "  [$i] $($Providers[$id].Label)  ($($Providers[$id].EnvKey))"; $i++ }
    $c = Read-Host '请选择渠道 (1-4，直接回车取消)'
    if ($null -eq $c) { return $null }
    $c = $c.Trim().ToLowerInvariant()
    if ($c -match '^[1-4]$') { return $Providers[$ProviderOrder[[int]$c - 1]] }
    $r = Resolve-ProviderAlias $c
    if ($r) { return (Get-Provider $r) }
    return $null
}

function Invoke-SetKey {
    param([string]$ProvId)
    $P = $null
    if ($ProvId) {
        $alias = Resolve-ProviderAlias $ProvId
        if ($alias) { $P = Get-Provider $alias }
        if (-not $P) { Write-Host "[X] 未知渠道: $ProvId（可用: deepseek | qwen | glm | kimi）" -ForegroundColor Red; return 2 }
    } elseif (Test-Interactive) {
        $P = Select-ProviderInteractive '要设置哪个渠道的 API Key？'
        if (-not $P) { Write-Host '已取消。'; return 1 }
    } else {
        $cur = Get-CurrentProviderId
        if (Test-IsThirdParty $cur) { $P = Get-Provider $cur } else { $P = Get-Provider 'deepseek' }
    }
    $k = Read-SecretLine "请输入 $($P.Label) API Key（输入时不显示）"
    if (Save-ProviderKey $P $k) { return 0 }
    return 1
}

function Show-Status {
    $info = Read-ConfigText $ConfigPath
    Write-Host '================ Codex 当前配置状态 ================'
    $src = if ($env:CODEX_HOME) { '(来自 CODEX_HOME)' } else { '(默认)' }
    Write-Host "CODEX_HOME   : $CodexHome $src"
    if ($info.Exists) {
        Write-Host "config.toml  : $ConfigPath"
        $records = Read-TomlRecords (Split-Lines $info.Text)
        $top = Get-RootValues $records
        $mode = Get-Mode $top
        Write-Host "当前模式     : $(Get-ModeName $mode)"
        foreach ($k in $ManagedTop) {
            $v = if ($top.ContainsKey($k)) { [string]$top[$k] } else { '(未设置)' }
            Write-Host ('  {0,-24} = {1}' -f $k, $v)
        }
        $errs = Test-ConfigText $info.Text
        if ($errs.Count -eq 0) { Write-Host '结构校验     : 通过' }
        else { Write-Host '结构校验     : 发现问题' -ForegroundColor Yellow; foreach ($e in $errs) { Write-Host "    - $e" } }
        if ($top.ContainsKey('profile')) { Write-Host '[!] 顶层存在 profile，可能覆盖 model / model_provider。' -ForegroundColor Yellow }
    } else {
        Write-Host "config.toml  : $ConfigPath (不存在)"
        Write-Host '当前模式     : OpenAI 官方默认 (尚无配置文件)'
    }
    Write-Host '渠道模型目录 :'
    foreach ($id in $ProviderOrder) {
        $p = $Providers[$id]
        $cp = Get-ProviderCatalogPath $p
        $sl = @(Get-CatalogSlugs $cp)
        if ($sl.Count -gt 0) { Write-Host ("    {0,-9} {1} ({2} 个: {3})" -f $p.Id, $cp, $sl.Count, ($sl -join ', ')) }
        else { Write-Host ("    {0,-9} {1} (不存在)" -f $p.Id, $cp) }
    }
    foreach ($n in (Get-AllKeyEnvNames)) {
        $p = [bool][Environment]::GetEnvironmentVariable($n, 'Process')
        $u = [bool][Environment]::GetEnvironmentVariable($n, 'User')
        $m = [bool][Environment]::GetEnvironmentVariable($n, 'Machine')
        $s = if ($p -or $u -or $m) { '已设置' } else { '未设置' }
        $yn = { param($b) if ($b) { '有' } else { '无' } }
        Write-Host ('{0,-17}: {1} (当前进程: {2}, 用户: {3}, 系统: {4})' -f $n, $s, (& $yn $p), (& $yn $u), (& $yn $m))
    }
    $b = @(Get-Backups)
    Write-Host "备份目录     : $BackupDir (共 $($b.Count) 个)"
    foreach ($f in @($b | Select-Object -Last 5)) { Write-Host "    $($f.Name)" }
    Write-Host '===================================================='
    return 0
}

function Invoke-Restore {
    $b = @(Get-Backups)
    if ($b.Count -eq 0) { Write-Host "[!] 没有找到备份 ($BackupDir)，无法恢复。" -ForegroundColor Yellow; return 1 }
    $latest = $b[$b.Count - 1]
    if (-not (Test-Path -LiteralPath $CodexHome)) { New-Item -ItemType Directory -Path $CodexHome -Force | Out-Null }
    $safety = $null
    if (Test-Path -LiteralPath $ConfigPath -PathType Leaf) {
        $safety = Join-Path $BackupDir ('prerestore-' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.bak')
        $n = 1
        while (Test-Path -LiteralPath $safety) { $safety = Join-Path $BackupDir ('prerestore-' + (Get-Date -Format 'yyyyMMdd_HHmmss') + "-$n.bak"); $n++ }
        Copy-Item -LiteralPath $ConfigPath -Destination $safety
    }
    if ($latest.Name.EndsWith('.absent')) {
        if (Test-Path -LiteralPath $ConfigPath) { Remove-Item -LiteralPath $ConfigPath -Force }
        Write-Host '[OK] 最近一次修改前 config.toml 不存在，已删除当前 config.toml（恢复为不存在）。' -ForegroundColor Green
    } else {
        Copy-Item -LiteralPath $latest.FullName -Destination $ConfigPath -Force
        Write-Host "[OK] 已从最近备份恢复 config.toml: $($latest.Name)" -ForegroundColor Green
    }
    Remove-Item -LiteralPath $latest.FullName -Force
    if ($safety) { Write-Host "     恢复前的版本另存为: $safety" }
    $info = Read-ConfigText $ConfigPath
    if ($info.Exists) {
        $prov = Get-CurrentProviderId
        if (-not (Test-IsThirdParty $prov)) { Write-State $null }
    } else { Write-State $null }
    return 0
}

function Invoke-Test {
    $info = Read-ConfigText $ConfigPath
    $top = @{}
    if ($info.Exists) { $top = Get-RootValues (Read-TomlRecords (Split-Lines $info.Text)) }
    $mode = Get-Mode $top
    $prov = if ($top.ContainsKey('model_provider')) { [string]$top['model_provider'] } else { '' }
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    $key = $null
    if (Test-IsThirdParty $prov) {
        $P = Get-Provider $prov
        $url = Get-ProviderModelsUrl $P; $who = $P.Label
        $ki = Get-ProviderKeyInfo $P
        $key = $ki.Value
        if ($key -and -not $ki.Name) { Write-Host "使用配置文件中的 experimental_bearer_token 进行测试。" }
    } elseif ($mode -eq 'official-api') {
        $url = 'https://api.openai.com/v1/models'; $who = 'OpenAI API'
        $key = Get-KeyValue 'OPENAI_API_KEY'
    } elseif ($mode.StartsWith('other:')) {
        Write-Host "[!] 当前使用自定义 provider '$($mode.Substring(6))'，本脚本不测试它。" -ForegroundColor Yellow
        return 1
    } else {
        $auth = Join-Path $CodexHome 'auth.json'
        Write-Host '当前为 OpenAI 官方默认 (ChatGPT 登录) 模式，登录凭据无法用 API Key 方式检测。'
        if (Test-Path -LiteralPath $auth) { Write-Host "[OK] 找到登录凭据文件 $auth（内容不显示）。请直接运行 codex 验证。" -ForegroundColor Green; return 0 }
        Write-Host "[!] 未找到 $auth，可能尚未登录 ChatGPT。请运行 codex 并选择登录。" -ForegroundColor Yellow
        return 1
    }
    Write-Host "测试 $who 连通性: GET $url"
    if (-not $key) { Write-Host '[X] 未找到对应的 API Key，无法做鉴权测试。' -ForegroundColor Red; return 1 }
    try {
        $resp = Invoke-WebRequest -Uri $url -Headers @{ Authorization = "Bearer $key" } -UseBasicParsing -TimeoutSec 20
        try {
            $payload = (Get-ResponseText $resp) | ConvertFrom-Json
            if ($null -ne $payload.PSObject.Properties['success'] -and $payload.success -eq $false) {
                Write-Host "[X] 服务端返回错误: $($payload.msg)（通常是 API Key 无效）" -ForegroundColor Red
                return 1
            }
        } catch { }
        Write-Host "[OK] HTTP $([int]$resp.StatusCode)：鉴权成功，$who 可用。" -ForegroundColor Green
        return 0
    } catch {
        $code = $null
        try { $code = [int]$_.Exception.Response.StatusCode } catch { }
        if ($code -eq 401 -or $code -eq 403) { Write-Host "[X] HTTP $code：鉴权失败，API Key 无效或无权限。" -ForegroundColor Red }
        elseif ($code) { Write-Host "[X] HTTP $code：请求失败。" -ForegroundColor Red }
        else { $msg = $_.Exception.Message; Write-Host "[X] 网络请求失败: $msg" -ForegroundColor Red }
        return 1
    }
}

function Invoke-SyncModels {
    $cur = Get-CurrentProviderId
    $targets = @()
    if (Test-IsThirdParty $cur) { $targets = @($cur) }
    else {
        Write-Host '当前不是第三方渠道，将尝试刷新所有已设置 Key 的渠道模型列表。'
        foreach ($id in $ProviderOrder) { if ((Get-ProviderKeyInfo (Get-Provider $id)).Value) { $targets += $id } }
        if ($targets.Count -eq 0) { Write-Host '[!] 没有任何第三方渠道设置了 API Key。' -ForegroundColor Yellow; return 1 }
    }
    $ok = $false
    foreach ($id in $targets) {
        $res = Sync-ProviderCatalog (Get-Provider $id) -VerboseFail
        if ($res.Synced) { $ok = $true }
    }
    if ($ok) { Prompt-RestartCodex; return 0 }
    return 1
}

function Get-CurrentModeSummary {
    $info = Read-ConfigText $ConfigPath
    if (-not $info.Exists) { return 'OpenAI 官方 - ChatGPT 订阅账号登录 (尚无配置文件)' }
    try {
        $top = Get-RootValues (Read-TomlRecords (Split-Lines $info.Text))
        $mode = Get-Mode $top
        $label = Get-ModeName $mode
        if ($top.ContainsKey('model') -and [string]$top['model'] -ne '' -and -not $label.Contains([string]$top['model'])) {
            return "$label ($($top['model']))"
        }
        return $label
    } catch {
        return '(读取配置失败)'
    }
}

function Show-Menu {
    $curSummary = Get-CurrentModeSummary
    Write-Host ''
    Write-Host '================ Codex 多渠道模型切换工具 ================'
    Write-Host "当前模式: $curSummary" -ForegroundColor Cyan
    Write-Host '  [1] 刷新当前渠道模型列表 (同步官网 /models)'
    Write-Host '  [2] 设置 / 更新 API Key'
    Write-Host '  [3] 切换渠道 / 模型   (DeepSeek / 千问 / GLM / Kimi / OpenAI 官方)'
    Write-Host '  [4] 查看当前配置状态'
    Write-Host '  [5] 测试当前配置连通性'
    Write-Host '  [6] 从最近一次备份恢复 config.toml'
    Write-Host '  [7] 一键重启 Codex / ChatGPT 桌面端'
    Write-Host '  [0] 退出'
    Write-Host '=========================================================='
    Write-Host "配置文件: $ConfigPath"
}

function Invoke-SwitchMenu {
    while ($true) {
        Write-Host ''
        Write-Host '---------------- 选择要切换的渠道 ----------------'
        Write-Host '  [1] DeepSeek            (deepseek-flash 等，自动同步 /models)'
        Write-Host '  [2] 千问 / 阿里百炼     (qwen4-max 等，自动同步 /models)'
        Write-Host '  [3] 智谱 GLM            (glm-5.4 等，自动同步 /models)'
        Write-Host '  [4] 月之暗面 Kimi       (kimi-k3.1-pro 等，自动同步 /models)'
        Write-Host '  [5] OpenAI 官方         (ChatGPT 订阅账号登录，无需 API Key)'
        Write-Host '  [6] OpenAI 官方 API Key (使用 OPENAI_API_KEY 按量计费)'
        Write-Host '  [0] 返回主菜单'
        Write-Host '--------------------------------------------------'
        $sub = Read-Host '请选择渠道'
        if ($null -eq $sub) { return 0 }
        $sub = $sub.Trim().ToLowerInvariant()
        if ($sub -eq '0' -or $sub -eq '' -or $sub -eq 'q' -or $sub -eq 'b') { return 0 }
        switch ($sub) {
            '1' { return (Invoke-Switch 'deepseek') }
            'ds' { return (Invoke-Switch 'deepseek') }
            'deepseek' { return (Invoke-Switch 'deepseek') }
            '2' { return (Invoke-Switch 'qwen') }
            'qwen' { return (Invoke-Switch 'qwen') }
            '3' { return (Invoke-Switch 'glm') }
            'glm' { return (Invoke-Switch 'glm') }
            '4' { return (Invoke-Switch 'kimi') }
            'kimi' { return (Invoke-Switch 'kimi') }
            '5' { return (Invoke-Switch 'official') }
            'official' { return (Invoke-Switch 'official') }
            '6' { return (Invoke-Switch 'official-api') }
            'official-api' { return (Invoke-Switch 'official-api') }
            default { Write-Host '[!] 无效选择，请输入 0-6。' -ForegroundColor Yellow }
        }
    }
}

function Invoke-Action {
    param([string]$Action, [string]$Arg2)
    switch ($Action) {
        'switch-menu' { return (Invoke-SwitchMenu) }
        'deepseek' { return (Invoke-Switch 'deepseek') }
        'deepseek-pro' { return (Invoke-Switch 'deepseek-pro') }
        'qwen' { return (Invoke-Switch 'qwen') }
        'glm' { return (Invoke-Switch 'glm') }
        'kimi' { return (Invoke-Switch 'kimi') }
        'official' { return (Invoke-Switch 'official') }
        'official-api' { return (Invoke-Switch 'official-api') }
        'sync' { return (Invoke-SyncModels) }
        'status' { return (Show-Status) }
        'restore' { return (Invoke-Restore) }
        'setkey' { return (Invoke-SetKey $Arg2) }
        'test' { return (Invoke-Test) }
        'restart' { return (Restart-CodexDesktop) }
    }
    return 2
}

function Resolve-ProviderAlias {
    param([string]$A)
    if ($null -eq $A -or $A.Trim() -eq '') { return $null }
    switch ($A.Trim().ToLowerInvariant()) {
        'deepseek' { return 'deepseek' }
        'ds' { return 'deepseek' }
        'ds-flash' { return 'deepseek' }
        'flash' { return 'deepseek' }
        'qwen' { return 'qwen' }
        'bailian' { return 'qwen' }
        'dashscope' { return 'qwen' }
        'aliyun' { return 'qwen' }
        'glm' { return 'glm' }
        'zhipu' { return 'glm' }
        'bigmodel' { return 'glm' }
        'zai' { return 'glm' }
        'kimi' { return 'kimi' }
        'moonshot' { return 'kimi' }
    }
    return $null
}

function Resolve-Arg {
    param([string]$A)
    switch ($A.Trim().ToLowerInvariant()) {
        'ds' { return 'deepseek' }
        'ds-flash' { return 'deepseek' }
        'flash' { return 'deepseek' }
        'deepseek' { return 'deepseek' }
        'ds-pro' { return 'deepseek-pro' }
        'pro' { return 'deepseek-pro' }
        'deepseek-pro' { return 'deepseek-pro' }
        'qwen' { return 'qwen' }
        'bailian' { return 'qwen' }
        'dashscope' { return 'qwen' }
        'glm' { return 'glm' }
        'zhipu' { return 'glm' }
        'bigmodel' { return 'glm' }
        'kimi' { return 'kimi' }
        'moonshot' { return 'kimi' }
        'official' { return 'official' }
        'openai' { return 'official' }
        'official-api' { return 'official-api' }
        'sync' { return 'sync' }
        'refresh' { return 'sync' }
        'models' { return 'sync' }
        'status' { return 'status' }
        'restore' { return 'restore' }
        'setkey' { return 'setkey' }
        'test' { return 'test' }
        'restart' { return 'restart' }
        '1' { return 'sync' }
        '2' { return 'setkey' }
        '3' { return 'switch-menu' }
        '4' { return 'status' }
        '5' { return 'test' }
        '6' { return 'restore' }
        '7' { return 'restart' }
        '0' { return 'exit' }
    }
    return $null
}

$Usage = 'ds | ds-pro | qwen | glm | kimi | official | official-api | sync | setkey [deepseek|qwen|glm|kimi] | status | test | restore | restart'

$rc = 0
try {
    $arg = ''
    if ($env:CODEX_SWITCH_ARGS) { $arg = $env:CODEX_SWITCH_ARGS.Trim().Trim('"') }
    $arg2 = ''
    if ($env:CODEX_SWITCH_ARG2) { $arg2 = $env:CODEX_SWITCH_ARG2.Trim().Trim('"') }
    if ($arg -ne '') {
        if (@('/?', '-h', '--help', 'help') -contains $arg.ToLowerInvariant()) {
            Show-Menu
            Write-Host "命令行: codex-switch.bat [$Usage]"
        } else {
            $act = Resolve-Arg $arg
            if ($null -eq $act -or $act -eq 'exit') {
                Write-Host "[X] 未知参数: $arg" -ForegroundColor Red
                Write-Host "可用参数: $Usage"
                $rc = 2
            } else {
                $rc = Invoke-Action $act $arg2
            }
        }
    } else {
        while ($true) {
            Show-Menu
            $choice = Read-Host '请选择'
            if ($null -eq $choice) { break }
            $choice = $choice.Trim()
            if ($choice -eq '0') { break }
            if ($choice -eq '') { continue }
            $act = Resolve-Arg $choice
            if ($null -eq $act -or $act -eq 'exit') { Write-Host '[!] 无效选择，请输入 0-7。' -ForegroundColor Yellow; continue }
            try { $null = Invoke-Action $act '' } catch { Write-Host "[X] 出错: $($_.Exception.Message)" -ForegroundColor Red }
        }
    }
} catch {
    Write-Host "[X] 出错: $($_.Exception.Message)" -ForegroundColor Red
    $rc = 1
}
exit $rc
