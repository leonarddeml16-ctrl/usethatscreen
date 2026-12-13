# Adds common Android tablet and phone resolutions to Virtual Display Driver's vdd_settings.xml.
param(
    [string]$SettingsPath = "C:\VirtualDisplayDriver\vdd_settings.xml"
)

$ErrorActionPreference = 'Stop'

[xml]$doc = Get-Content -LiteralPath $SettingsPath -Raw -Encoding UTF8
$resNode = $doc.SelectSingleNode('/vdd_settings/resolutions')
if ($null -eq $resNode) {
    throw "The driver configuration has no resolutions section: $SettingsPath"
}

$maxModes = 90
$globalRates = $doc.SelectNodes('/vdd_settings/global/g_refresh_rate')
$globalRateValues = @($globalRates | ForEach-Object { [int]$_.InnerText })
$hasGlobal60 = $globalRateValues -contains 60
$hasGlobal30 = $globalRateValues -contains 30
$baseRate = if ($hasGlobal60) { '30' } else { '60' }
$needsRepair = $resNode.SelectNodes('resolution/refresh_rate').Count +
    $resNode.SelectNodes('resolution').Count * $globalRates.Count -gt $maxModes

# Common Android tablet & phone native resolutions (width, height) in both orientations.
$desired = @(
    @(2000, 1200), @(1200, 2000), # Samsung Galaxy Tab S6 Lite, etc.
    @(2200, 1440), @(1440, 2200), # TCL NXTPAPER 11 Plus, etc.
    @(2340, 1080), @(1080, 2340), # Common Android phones
    @(2400, 1080), @(1080, 2400), # Common Android phones
    @(2560, 1600), @(1600, 2560), # Galaxy Tab S7/S8/S9, Xiaomi Pad 5, etc.
    @(2800, 1752), @(1752, 2800), # Galaxy Tab S7+/S8+/S9+
    @(2880, 1800), @(1800, 2880), # Xiaomi Pad 6, etc.
    @(2960, 1848), @(1848, 2960)  # Galaxy Tab S8/S9 Ultra
)

$existing = @{}
foreach ($r in $resNode.resolution) {
    if ($r.width -and $r.height) {
        $existing["$($r.width)x$($r.height)"] = $r
    }
}

$changed = $false
foreach ($pair in $desired) {
    $w = $pair[0]
    $h = $pair[1]
    $key = "${w}x${h}"
    if (-not $existing.ContainsKey($key)) {
        $el = $doc.CreateElement("resolution")
        $ew = $doc.CreateElement("width")
        $ew.InnerText = "$w"
        $eh = $doc.CreateElement("height")
        $eh.InnerText = "$h"
        [void]$el.AppendChild($ew)
        [void]$el.AppendChild($eh)
        if (-not ($hasGlobal60 -and $hasGlobal30)) {
            $er = $doc.CreateElement("refresh_rate")
            $er.InnerText = $baseRate
            [void]$el.AppendChild($er)
        }
        [void]$resNode.AppendChild($el)
        $changed = $true
    } elseif ($needsRepair -and $hasGlobal60) {
        # A global 60 Hz mode covers an Android size with a single local 60 Hz entry.
        $resolution = $existing[$key]
        $localRates = $resolution.SelectNodes('refresh_rate')
        if ($localRates.Count -eq 1 -and $localRates[0].InnerText -eq '60') {
            if ($hasGlobal30) {
                [void]$resolution.RemoveChild($localRates[0])
            } else {
                $localRates[0].InnerText = $baseRate
            }
            $changed = $true
        }
    }
}

# VDD applies each global refresh rate to every size, in addition to local entries.
$resolutionCount = $resNode.SelectNodes('resolution').Count
$modeCount = $resNode.SelectNodes('resolution/refresh_rate').Count + $resolutionCount * $globalRates.Count
foreach ($rate in ($globalRates | Sort-Object { [int]$_.InnerText } -Descending)) {
    if ($modeCount -le $maxModes -or [int]$rate.InnerText -le 120) {
        break
    }
    [void]$rate.ParentNode.RemoveChild($rate)
    $modeCount -= $resolutionCount
    $changed = $true
}

if ($modeCount -gt $maxModes) {
    throw "The driver configuration would have $modeCount modes, exceeding the $maxModes mode budget: $SettingsPath"
}

if ($changed) {
    $settings = New-Object System.Xml.XmlWriterSettings
    $settings.Indent = $true
    $settings.IndentChars = "    "
    $settings.Encoding = New-Object System.Text.UTF8Encoding($false)
    $tempPath = "$SettingsPath.$([Guid]::NewGuid()).tmp"
    try {
        $writer = [System.Xml.XmlWriter]::Create($tempPath, $settings)
        try {
            $doc.Save($writer)
        } finally {
            $writer.Dispose()
        }
        [System.IO.File]::Replace($tempPath, $SettingsPath, [NullString]::Value)
    } finally {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath
        }
    }
}
