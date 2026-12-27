# Adds the glasses camera to a Telegram-iOS checkout: copies overlay/ into it, then applies patches/*.edits.
#
#   pwsh scripts/apply.ps1 -Source /path/to/Telegram-iOS
#
# Every text to find must occur exactly once. If Telegram's code has changed, this stops before writing anything.
param(
    [Parameter(Mandatory = $true)] [string] $Source,
    # Defaults to the patches for Telegram, together with the files in overlay/.
    [string] $Patches
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$sourceRoot = (Resolve-Path -LiteralPath $Source).Path

function Get-Occurrences([string] $text, [string] $part) {
    $count = 0
    $index = $text.IndexOf($part, [StringComparison]::Ordinal)
    while ($index -ge 0) {
        $count++
        $index = $text.IndexOf($part, $index + 1, [StringComparison]::Ordinal)
    }
    return $count
}

# Path -> new content. Written only once every edit has been found.
$results = [ordered]@{}
$problems = New-Object System.Collections.Generic.List[string]
$editCount = 0

$patchFolder = if ($Patches) { $Patches } else { Join-Path $root 'patches' }
foreach ($patch in Get-ChildItem -LiteralPath $patchFolder -Filter '*.edits' | Sort-Object Name) {
    $file = $null
    $mode = $null
    $find = New-Object System.Collections.Generic.List[string]
    $replace = New-Object System.Collections.Generic.List[string]
    $lineNumber = 0

    foreach ($line in ([IO.File]::ReadAllText($patch.FullName) -replace "`r`n", "`n").Split("`n")) {
        $lineNumber++
        $isMarker = $line -cmatch '^=== (FILE|FIND|REPLACE|END)( .+)?$'
        if (-not $isMarker) {
            if ($mode -eq 'FIND') { $find.Add($line) }
            if ($mode -eq 'REPLACE') { $replace.Add($line) }
            continue
        }
        $marker = $Matches[1]

        if ($mode -eq 'REPLACE' -and ($marker -eq 'FIND' -or $marker -eq 'END')) {
            $findText = $find -join "`n"
            $count = Get-Occurrences $results[$file] $findText
            if ($count -eq 1) {
                $index = $results[$file].IndexOf($findText, [StringComparison]::Ordinal)
                $results[$file] = $results[$file].Substring(0, $index) + ($replace -join "`n") + $results[$file].Substring($index + $findText.Length)
                $editCount++
            } else {
                $problems.Add("$($patch.Name), edit ending at line $($lineNumber): found $count times in $file, expected 1:`n    $($find[0].Trim())")
            }
        }

        if ($marker -eq 'FILE') {
            $file = $Matches[2].Trim()
            $path = Join-Path $sourceRoot $file
            if (-not (Test-Path -LiteralPath $path)) {
                throw "$($patch.Name): $file does not exist in $sourceRoot"
            }
            if (-not $results.Contains($file)) {
                $results[$file] = [IO.File]::ReadAllText($path)
            }
        }
        if ($marker -eq 'FIND') {
            $find.Clear()
            $replace.Clear()
        }
        $mode = $marker
    }
    if ($mode -ne 'END') {
        throw "$($patch.Name): missing === END"
    }
}

if ($problems.Count -gt 0) {
    $problems | ForEach-Object { Write-Host $_ }
    throw "$($problems.Count) edits do not fit this version of the source. Nothing was changed."
}

$encoding = New-Object System.Text.UTF8Encoding($false)
foreach ($file in $results.Keys) {
    [IO.File]::WriteAllText((Join-Path $sourceRoot $file), $results[$file], $encoding)
}
Write-Host "Applied $editCount edits to $($results.Count) files."

if (-not $Patches) {
    Copy-Item -Path (Join-Path (Join-Path $root 'overlay') '*') -Destination $sourceRoot -Recurse -Force
    Write-Host 'Copied the glasses module.'
}
