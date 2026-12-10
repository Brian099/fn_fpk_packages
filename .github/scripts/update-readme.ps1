# Update root README.md apps list before push.
# Usage: pwsh -File .github/scripts/update-readme.ps1
$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$Repo = "Brian099/fn_fpk_packages"
$StartMarker = "<!-- APPS_LIST_START -->"
$EndMarker = "<!-- APPS_LIST_END -->"

function Get-IniValue {
    param([string]$Path, [string]$Key)
    $raw = Get-Content -LiteralPath $Path -Encoding UTF8 | Where-Object { $_ -match "^\s*$([regex]::Escape($Key))\s*=\s*(.*)$" } | Select-Object -First 1
    if (-not $raw) { return $null }
    if ($raw -notmatch "^\s*$([regex]::Escape($Key))\s*=\s*(.*)$") { return $null }
    $v = $Matches[1].Trim()
    $v = $v -replace '^"{1,3}', '' -replace '"{1,3}$', ''
    return $v
}

# Load sizes/desc from fnpack.json catalog as fallback.
$catalog = @{}
$fnpackPath = Join-Path $RepoRoot "fnpack.json"
if (Test-Path $fnpackPath) {
    $json = Get-Content -LiteralPath $fnpackPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($prop in $json.apps.PSObject.Properties) {
        $app = $prop.Value
        $size = $null
        $desc = $app.desc
        if ($app.releases) {
            $rel = $app.releases.PSObject.Properties | Sort-Object { if ($_.Name -match '^[0-9]+(\.[0-9]+)*$') { [version]$_.Name } else { [version]'0.0' } } -Descending | Select-Object -First 1
            if ($rel -and $rel.Value.packages) {
                $pkg = $rel.Value.packages.PSObject.Properties | Select-Object -First 1
                if ($pkg -and $pkg.Value.size) { $size = [long]$pkg.Value.size }
            }
        }
        $catalog[$prop.Name] = @{ size = $size; desc = $desc }
    }
}

$rows = @()
foreach ($dir in (Get-ChildItem -LiteralPath $RepoRoot -Directory -Filter "fn-*" | Sort-Object Name)) {
    if (Test-Path (Join-Path $dir.FullName "norelease")) { continue }

    $manifest = Join-Path $dir.FullName "manifest"
    if (-not (Test-Path $manifest)) {
        $sub = Get-ChildItem -LiteralPath $dir.FullName -Directory | Where-Object { Test-Path (Join-Path $_.FullName "manifest") } | Select-Object -First 1
        if ($sub) { $manifest = Join-Path $sub.FullName "manifest" } else { continue }
    }

    $appname = Get-IniValue $manifest "appname"
    $version = Get-IniValue $manifest "version"
    $desc = Get-IniValue $manifest "desc"
    $platform = Get-IniValue $manifest "platform"
    if (-not $appname) { continue }
    if (-not $platform) { $platform = "x86" }

    $iconRel = "$($dir.Name)/ICON.PNG"
    if (-not (Test-Path (Join-Path $dir.FullName "ICON.PNG"))) {
        $sub2 = Get-ChildItem -LiteralPath $dir.FullName -Directory | Where-Object { Test-Path (Join-Path $_.FullName "ICON.PNG") } | Select-Object -First 1
        if ($sub2) { $iconRel = "$($dir.Name)/$($sub2.Name)/ICON.PNG" }
    }

    # Size: local fpk -> fnpack.json -> '-'
    $fpk = Get-ChildItem -LiteralPath $dir.FullName -Recurse -Filter "*.fpk" -ErrorAction SilentlyContinue | Select-Object -First 1
    $size = $null
    if ($fpk) { $size = "{0:N2} MB" -f ($fpk.Length / 1MB) }
    elseif ($catalog.ContainsKey($appname) -and $catalog[$appname].size) {
        $size = "{0:N2} MB" -f ($catalog[$appname].size / 1MB)
    }
    if (-not $size) { $size = "-" }

    # Desc: prefer manifest, but resolve ${...} placeholders from catalog.
    if ([string]::IsNullOrEmpty($desc) -or $desc -match '\$\{') {
        if ($catalog.ContainsKey($appname) -and $catalog[$appname].desc) { $desc = $catalog[$appname].desc }
    }
    if (-not $desc) { $desc = "" }

    $iconUrl = "https://github.com/$Repo/raw/main/$iconRel"
    $descClean = ($desc -replace '<img[^>]*>', '') -replace '"', ''
    $rows += "| <img src=`"$iconUrl`" width=`"48`" height=`"48`"> | $appname | v$version | $platform | $size | $descClean |"
}

$table = (@("| 图标 | 应用名称 | 版本 | 平台 | 大小 | 描述 |", "| :---: | :--- | :--- | :--- | :--- | :--- |") + $rows) -join "`n"

$readmePath = Join-Path $RepoRoot "README.md"
$content = Get-Content -LiteralPath $readmePath -Raw -Encoding UTF8

if ($content -notmatch "(?s)$([regex]::Escape($StartMarker)).*?$([regex]::Escape($EndMarker))") {
    Write-Error "README markers not found"
}

$inner = $Matches[0]
$badge = ""
if ($inner -match "(?m)^!\[[^\]]*\]\([^)]*shields\.io[^)]*\)\s*$") {
    $badge = $Matches[0].TrimEnd()
}

$newInner = $StartMarker + "`n" + $table + "`n" + $badge + "`n" + $EndMarker
$newContent = $content -replace "(?s)$([regex]::Escape($StartMarker)).*?$([regex]::Escape($EndMarker))", $newInner

[System.IO.File]::WriteAllText($readmePath, $newContent, (New-Object System.Text.UTF8Encoding($true)))
Write-Host "README.md updated: $($rows.Count) apps"
