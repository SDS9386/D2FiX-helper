#Requires -PSEdition Desktop
param(
    [string]$OutputDirectory,
    [string]$Version = '2.0.1.0',
    [switch]$SkipRootZipCheck
)
$ErrorActionPreference = 'Stop'

function Resolve-NormalizedVersion {
    param([string]$RawVersion)
    $trimmed = if ($null -eq $RawVersion) { '' } else { $RawVersion.Trim() }
    if ($trimmed -match '^[vV]?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:\.(0|[1-9][0-9]*))?(?:\.(0|[1-9][0-9]*))?$') {
        $rawParts = @(
            $Matches[1],
            $Matches[2],
            $(if ($Matches[3]) { $Matches[3] } else { '0' }),
            $(if ($Matches[4]) { $Matches[4] } else { '0' })
        )
        $parts = New-Object System.Collections.Generic.List[int]
        foreach ($token in $rawParts) {
            $parsed = 0
            if (-not [int]::TryParse($token, [ref]$parsed) -or $parsed -lt 0 -or $parsed -gt 65534) {
                throw "버전 숫자는 0에서 65534 사이여야 합니다: $RawVersion"
            }
            $parts.Add($parsed)
        }
        return ($parts -join '.')
    }
    throw "올바르지 않은 버전 형식입니다: $RawVersion (예: 1.0.4 또는 1.0.4.0)"
}

function Assert-EncodingAndEol {
    param(
        [string]$Path,
        [ValidateSet('Ascii', 'Utf8Bom', 'Utf8NoBom')][string]$EncodingMode,
        [ValidateSet('LF', 'CRLF')][string]$EolMode
    )
    $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
    $fullPath = (Resolve-Path -LiteralPath $Path).Path
    $bytes = [IO.File]::ReadAllBytes($fullPath)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)

    if ($EncodingMode -eq 'Ascii') {
        if ($hasBom) { throw "$Path must not have a UTF-8 BOM." }
        for ($i = 0; $i -lt $bytes.Length; $i++) {
            if ($bytes[$i] -ge 0x80) {
                throw "$Path contains non-ASCII byte 0x$($bytes[$i].ToString('X2')) at offset $i."
            }
        }
        $text = [Text.Encoding]::ASCII.GetString($bytes)
    }
    elseif ($EncodingMode -eq 'Utf8Bom') {
        if (-not $hasBom) { throw "$Path must have a UTF-8 BOM." }
        $payload = New-Object byte[] ($bytes.Length - 3)
        [Array]::Copy($bytes, 3, $payload, 0, $payload.Length)
        $text = $utf8Strict.GetString($payload)
    }
    else {
        if ($hasBom) { throw "$Path must not have a UTF-8 BOM." }
        $text = $utf8Strict.GetString($bytes)
    }

    $crlfCount = ([regex]::Matches($text, "`r`n")).Count
    $loneLfCount = ([regex]::Matches($text, "(?<!`r)`n")).Count
    $loneCrCount = ([regex]::Matches($text, "`r(?!`n)")).Count

    if ($EolMode -eq 'LF') {
        if ($crlfCount -gt 0 -or $loneCrCount -gt 0) {
            throw "$Path must use LF line endings only (CRLF=$crlfCount, loneCR=$loneCrCount)."
        }
    }
    else {
        if ($loneLfCount -gt 0 -or $loneCrCount -gt 0 -or $crlfCount -eq 0) {
            throw "$Path must use CRLF line endings only (CRLF=$crlfCount, loneLF=$loneLfCount, loneCR=$loneCrCount)."
        }
    }

    Write-Host "OK: $Path ($EncodingMode, $EolMode)"
}

function Assert-EmbeddedIcon {
    param([string]$ExePath)
    if (-not ('HelperIconResources' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class HelperIconResources {
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    public static extern uint ExtractIconEx(string path, int index, IntPtr large, IntPtr small, uint count);
}
"@
    }
    $count = [HelperIconResources]::ExtractIconEx($ExePath, -1, [IntPtr]::Zero, [IntPtr]::Zero, 0)
    if ($count -lt 1 -or $count -eq [uint32]::MaxValue) { throw "No embedded EXE icon in '$ExePath' (ExtractIconEx = $count)." }
    Write-Host "OK: $ExePath ExtractIconEx = $count"
}

function Assert-AppIcon {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Icon file not found: $Path"
    }
    $fullPath = (Resolve-Path -LiteralPath $Path).Path
    $bytes = [IO.File]::ReadAllBytes($fullPath)
    if ($bytes.Length -lt 70) {
        throw "Icon file is too small ($($bytes.Length) bytes): $Path"
    }
    $reserved = [BitConverter]::ToUInt16($bytes, 0)
    $type = [BitConverter]::ToUInt16($bytes, 2)
    $count = [BitConverter]::ToUInt16($bytes, 4)
    if ($reserved -ne 0 -or $type -ne 1 -or $count -ne 4) {
        throw "Invalid ICO header in '$Path' (reserved=$reserved, type=$type, count=$count; expected 0, 1, 4)."
    }

    Add-Type -AssemblyName System.Drawing
    $sizes = New-Object System.Collections.Generic.List[int]
    for ($i = 0; $i -lt $count; $i++) {
        $off = 6 + (16 * $i)
        $w = if ($bytes[$off] -eq 0) { 256 } else { [int]$bytes[$off] }
        $h = if ($bytes[$off + 1] -eq 0) { 256 } else { [int]$bytes[$off + 1] }
        $bpp = [BitConverter]::ToUInt16($bytes, $off + 6)
        $imgLen = [BitConverter]::ToUInt32($bytes, $off + 8)
        $imgOff = [BitConverter]::ToUInt32($bytes, $off + 12)
        if ($w -ne $h) {
            throw "ICO entry $i is not square (${w}x${h}) in '$Path'."
        }
        if ($bpp -ne 32) {
            throw "ICO entry $i expected 32-bit ARGB, got $bpp-bit in '$Path'."
        }
        if ($imgLen -lt 8 -or ([long]$imgOff + [long]$imgLen) -gt $bytes.Length) {
            throw "ICO entry $i has out-of-range payload (offset=$imgOff, length=$imgLen, file=$($bytes.Length))."
        }
        $isPng = ($bytes[$imgOff] -eq 0x89 -and $bytes[$imgOff + 1] -eq 0x50 -and $bytes[$imgOff + 2] -eq 0x4E -and $bytes[$imgOff + 3] -eq 0x47 -and
                  $bytes[$imgOff + 4] -eq 0x0D -and $bytes[$imgOff + 5] -eq 0x0A -and $bytes[$imgOff + 6] -eq 0x1A -and $bytes[$imgOff + 7] -eq 0x0A)
        if (-not $isPng) {
            throw "ICO entry $i (${w}x${h}) is not PNG-encoded in '$Path'."
        }
        $pngBytes = New-Object byte[] ([int]$imgLen)
        [Array]::Copy($bytes, [int]$imgOff, $pngBytes, 0, [int]$imgLen)
        $ms = New-Object System.IO.MemoryStream(, $pngBytes)
        $bmp = $null
        try {
            $bmp = New-Object System.Drawing.Bitmap($ms)
            if ($bmp.Width -ne $w -or $bmp.Height -ne $h) {
                throw "ICO entry $i decoded PNG dimensions ($($bmp.Width)x$($bmp.Height)) do not match directory entry (${w}x${h}) in '$Path'."
            }
            if ($bmp.PixelFormat -ne [System.Drawing.Imaging.PixelFormat]::Format32bppArgb) {
                throw "ICO entry $i (${w}x${h}) expected PixelFormat Format32bppArgb, got $($bmp.PixelFormat) in '$Path'."
            }
            $cornerAlpha = $bmp.GetPixel(0, 0).A
            if ($cornerAlpha -ne 0) {
                throw "ICO entry $i (${w}x${h}) expected transparent corner alpha 0 at (0,0), got $cornerAlpha in '$Path'."
            }
        }
        finally {
            if ($null -ne $bmp) { $bmp.Dispose() }
            $ms.Dispose()
        }
        $sizes.Add($w)
    }

    $sortedSizes = ($sizes | Sort-Object) -join ','
    if ($sortedSizes -ne '16,32,48,256') {
        throw "ICO expected resolutions 16,32,48,256; found '$sortedSizes' in '$Path'."
    }

    $icon = New-Object System.Drawing.Icon($fullPath)
    try {
        if ($icon.Width -le 0 -or $icon.Height -le 0) {
            throw "System.Drawing.Icon loaded with invalid dimensions ($($icon.Width)x$($icon.Height)) from '$Path'."
        }
    }
    finally {
        $icon.Dispose()
    }
    Write-Host "OK: $Path (ICO header 0/1/4, decoded 32bpp ARGB PNGs $sortedSizes with alpha=0, System.Drawing.Icon loaded)"
}

function Assert-ZipArchive {
    param(
        [string]$ZipPath,
        [string]$SrcDir,
        [string]$Label
    )
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    $fullZipPath = (Resolve-Path -LiteralPath $ZipPath).Path
    $bytes = [IO.File]::ReadAllBytes($fullZipPath)

    $eocdOffset = -1
    $minOffset = [Math]::Max(0, $bytes.Length - 65557)
    for ($i = $bytes.Length - 22; $i -ge $minOffset; $i--) {
        if ($bytes[$i] -eq 0x50 -and $bytes[$i + 1] -eq 0x4B -and $bytes[$i + 2] -eq 0x05 -and $bytes[$i + 3] -eq 0x06) {
            $commentLen = [BitConverter]::ToUInt16($bytes, $i + 20)
            if ($i + 22 + $commentLen -eq $bytes.Length) {
                $eocdOffset = $i
                break
            }
        }
    }
    if ($eocdOffset -lt 0) { throw "[$Label] Valid ZIP EOCD record not found." }

    $entryCount = [BitConverter]::ToUInt16($bytes, $eocdOffset + 10)
    $cdOffset = [BitConverter]::ToUInt32($bytes, $eocdOffset + 16)
    if ($entryCount -ne 3) {
        throw "[$Label] Expected exactly 3 ZIP entries in EOCD, found $entryCount."
    }

    $cursor = [int]$cdOffset
    for ($idx = 0; $idx -lt $entryCount; $idx++) {
        if ($bytes[$cursor] -ne 0x50 -or $bytes[$cursor + 1] -ne 0x4B -or $bytes[$cursor + 2] -ne 0x01 -or $bytes[$cursor + 3] -ne 0x02) {
            throw "[$Label] Invalid Central Directory Header signature at offset $cursor."
        }
        $cdFlags = [BitConverter]::ToUInt16($bytes, $cursor + 8)
        $nameLen = [BitConverter]::ToUInt16($bytes, $cursor + 28)
        $extraLen = [BitConverter]::ToUInt16($bytes, $cursor + 30)
        $commentLen = [BitConverter]::ToUInt16($bytes, $cursor + 32)
        $lfhOffset = [int][BitConverter]::ToUInt32($bytes, $cursor + 42)
        $entryName = [Text.Encoding]::UTF8.GetString($bytes, $cursor + 46, $nameLen)

        if (($cdFlags -band 0x0800) -eq 0) {
            throw "[$Label] Central Directory Header missing UTF-8 flag (0x0800) for '$entryName' (flags=0x$($cdFlags.ToString('X4')))."
        }
        if ($bytes[$lfhOffset] -ne 0x50 -or $bytes[$lfhOffset + 1] -ne 0x4B -or $bytes[$lfhOffset + 2] -ne 0x03 -or $bytes[$lfhOffset + 3] -ne 0x04) {
            throw "[$Label] Invalid Local File Header signature at offset $lfhOffset for '$entryName'."
        }
        $lfhFlags = [BitConverter]::ToUInt16($bytes, $lfhOffset + 6)
        if (($lfhFlags -band 0x0800) -eq 0) {
            throw "[$Label] Local File Header missing UTF-8 flag (0x0800) for '$entryName' (flags=0x$($lfhFlags.ToString('X4')))."
        }
        $cursor += 46 + $nameLen + $extraLen + $commentLen
    }

    $expectedNames = @(
        'D2SteamFix 설치도우미.bat',
        'D2SteamFixHelper.ps1',
        '사용법 (필독).txt'
    )
    $sha = [Security.Cryptography.SHA256]::Create()
    $zip = [IO.Compression.ZipFile]::OpenRead($fullZipPath)
    try {
        if ($zip.Entries.Count -ne 3) {
            throw "[$Label] Expected 3 entries in ZipArchive, found $($zip.Entries.Count)."
        }
        foreach ($name in $expectedNames) {
            $fullEntryName = "D2SteamFix 설치도우미/$name"
            $entry = $zip.GetEntry($fullEntryName)
            if ($null -eq $entry) {
                throw "[$Label] Missing expected ZIP entry: $fullEntryName"
            }
            $stream = $entry.Open()
            try {
                $entryHash = ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '')
            }
            finally {
                $stream.Dispose()
            }
            $srcHash = (Get-FileHash -LiteralPath (Join-Path $SrcDir $name) -Algorithm SHA256).Hash
            if ($entryHash -ne $srcHash) {
                throw "[$Label] SHA-256 mismatch for '$fullEntryName': zip=$entryHash vs src=$srcHash"
            }
        }
    }
    finally {
        $zip.Dispose()
        $sha.Dispose()
    }
    Write-Host "OK: [$Label] 3 entries, all LFH/CDH 0x0800, inner SHA-256 matched."
}

$root = Split-Path $PSScriptRoot
$normalizedVersion = Resolve-NormalizedVersion -RawVersion $Version
$ownBuildDir = [string]::IsNullOrWhiteSpace($OutputDirectory)
$buildDir = if ($ownBuildDir) {
    Join-Path ([IO.Path]::GetTempPath()) ('d2steamfix-verify-build-' + [guid]::NewGuid().ToString('N'))
}
else {
    $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
}
$batRoot = Join-Path ([IO.Path]::GetTempPath()) ('d2steamfix-verify-bat-' + [guid]::NewGuid().ToString('N'))

$prevFixturesOnly = $env:D2STEAMFIX_SELFTEST_FIXTURES_ONLY
try {
    $env:D2STEAMFIX_SELFTEST_FIXTURES_ONLY = '1'

    Write-Host '=== 1. SelfTest (fixtures only) ==='
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'src\D2SteamFixHelper.ps1') -SelfTest
    if ($LASTEXITCODE -ne 0) {
        throw "SelfTest failed with exit code $LASTEXITCODE"
    }

    Write-Host '=== 2. Encoding and EOL checks ==='
    Assert-EncodingAndEol -Path (Join-Path $root 'src\D2SteamFix 설치도우미.bat') -EncodingMode Ascii -EolMode CRLF
    Assert-EncodingAndEol -Path (Join-Path $root 'src\D2SteamFixHelper.ps1') -EncodingMode Utf8Bom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root 'packaging\Launcher.cs') -EncodingMode Utf8Bom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root 'packaging\Build.ps1') -EncodingMode Utf8Bom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root 'packaging\Verify.ps1') -EncodingMode Utf8Bom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root 'src\사용법 (필독).txt') -EncodingMode Utf8Bom -EolMode CRLF
    Assert-EncodingAndEol -Path (Join-Path $root 'src\개발.md') -EncodingMode Utf8NoBom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root 'README.md') -EncodingMode Utf8NoBom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root '.github\workflows\ci.yml') -EncodingMode Utf8NoBom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root '.github\workflows\release.yml') -EncodingMode Utf8NoBom -EolMode LF
    Assert-AppIcon -Path (Join-Path $root 'packaging\app.ico')

    Write-Host '=== 3. Build.ps1 x2 idempotency and EXE verification ==='
    $buildScript = Join-Path $root 'packaging\Build.ps1'
    & powershell -NoProfile -ExecutionPolicy Bypass -File $buildScript -OutputDirectory $buildDir -Version $normalizedVersion
    if ($LASTEXITCODE -ne 0) { throw "First Build.ps1 run failed with exit code $LASTEXITCODE" }
    $builtZipPath = Join-Path $buildDir 'D2SteamFix 설치도우미.zip'
    $hash1 = (Get-FileHash -LiteralPath $builtZipPath -Algorithm SHA256).Hash

    & powershell -NoProfile -ExecutionPolicy Bypass -File $buildScript -OutputDirectory $buildDir -Version $normalizedVersion
    if ($LASTEXITCODE -ne 0) { throw "Second Build.ps1 run failed with exit code $LASTEXITCODE" }
    $hash2 = (Get-FileHash -LiteralPath $builtZipPath -Algorithm SHA256).Hash
    if ($hash1 -ne $hash2) {
        throw "Build.ps1 is not deterministic across consecutive runs: $hash1 vs $hash2"
    }
    Write-Host "OK: Build.ps1 idempotent ZIP SHA-256 = $hash1"

    $exePath = Join-Path $buildDir 'D2SteamFixHelper.exe'
    $verInfo = [Diagnostics.FileVersionInfo]::GetVersionInfo($exePath)
    if ([string]::IsNullOrWhiteSpace($verInfo.FileVersion) -or $verInfo.FileVersion -eq '0.0.0.0' -or $verInfo.FileVersion -ne $normalizedVersion) {
        throw "Unexpected FileVersion on built EXE: expected '$normalizedVersion', got '$($verInfo.FileVersion)'."
    }
    Write-Host "OK: D2SteamFixHelper.exe FileVersion = $($verInfo.FileVersion)"

    Add-Type -AssemblyName System.Drawing
    Assert-EmbeddedIcon $exePath
    $associatedIcon = [System.Drawing.Icon]::ExtractAssociatedIcon($exePath)
    if ($null -eq $associatedIcon) {
        throw "ExtractAssociatedIcon returned null for '$exePath'."
    }
    try {
        if ($associatedIcon.Width -le 0 -or $associatedIcon.Height -le 0) {
            throw "Extracted EXE icon has invalid dimensions ($($associatedIcon.Width)x$($associatedIcon.Height))."
        }
        Write-Host "OK: D2SteamFixHelper.exe associated icon extracted ($($associatedIcon.Width)x$($associatedIcon.Height))"
    }
    finally {
        $associatedIcon.Dispose()
    }

    $pSelf = Start-Process -FilePath $exePath -ArgumentList '-SelfTest' -Wait -PassThru
    if ($pSelf.ExitCode -ne 0) {
        throw "D2SteamFixHelper.exe -SelfTest failed with exit code $($pSelf.ExitCode)"
    }
    Write-Host 'OK: D2SteamFixHelper.exe -SelfTest exited 0'

    $pInvalid = Start-Process -FilePath $exePath -ArgumentList '-InvalidFlag' -Wait -PassThru
    if ($pInvalid.ExitCode -ne 2) {
        throw "D2SteamFixHelper.exe -InvalidFlag expected exit code 2, got $($pInvalid.ExitCode)"
    }
    Write-Host 'OK: D2SteamFixHelper.exe -InvalidFlag exited 2'

    Write-Host '=== 4. ZIP structure and SHA-256 verification ==='
    $srcDir = Join-Path $root 'src'
    Assert-ZipArchive -ZipPath $builtZipPath -SrcDir $srcDir -Label 'Built ZIP'

    if (-not $SkipRootZipCheck) {
        $repoZipPath = Join-Path $root 'D2SteamFix 설치도우미.zip'
        Assert-ZipArchive -ZipPath $repoZipPath -SrcDir $srcDir -Label 'Root ZIP'
        $repoZipHash = (Get-FileHash -LiteralPath $repoZipPath -Algorithm SHA256).Hash
        if ($repoZipHash -ne $hash1) {
            throw "Root ZIP SHA-256 ($repoZipHash) does not match deterministic Build.ps1 ZIP SHA-256 ($hash1)."
        }
        Write-Host "OK: Root ZIP SHA-256 matches deterministic Build.ps1 output ($repoZipHash)"
    }
    else {
        Write-Host 'SKIP: Root ZIP comparison skipped (-SkipRootZipCheck).'
    }

    Write-Host '=== 5. BAT launcher cmd.exe regression test ==='
    $srcBat = Join-Path $srcDir 'D2SteamFix 설치도우미.bat'
    $stubScript = @(
        'param()'
        '$marker = Join-Path $PSScriptRoot ''marker.txt'''
        '[IO.File]::WriteAllText($marker, $PSScriptRoot, [Text.UTF8Encoding]::new($false))'
    ) -join "`n"

    foreach ($subDir in @('normal', '한글 공백 %TEMP% !')) {
        $testDir = Join-Path $batRoot $subDir
        [void][IO.Directory]::CreateDirectory($testDir)
        Copy-Item -LiteralPath $srcBat -Destination (Join-Path $testDir 'D2SteamFix 설치도우미.bat')
        [IO.File]::WriteAllText((Join-Path $testDir 'D2SteamFixHelper.ps1'), $stubScript, [Text.UTF8Encoding]::new($true))

        $proc = Start-Process -FilePath $env:ComSpec -WorkingDirectory $testDir -ArgumentList @('/d', '/c', 'call "D2SteamFix 설치도우미.bat"') -PassThru -Wait -NoNewWindow
        if ($proc.ExitCode -ne 0) {
            throw "BAT exited with code $($proc.ExitCode) in '$subDir'."
        }

        $markerPath = Join-Path $testDir 'marker.txt'
        $deadline = [DateTime]::UtcNow.AddSeconds(20)
        while (-not (Test-Path -LiteralPath $markerPath -PathType Leaf) -and [DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 100
        }
        if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) {
            throw "Marker file was not created by BAT launch in '$subDir'."
        }

        $recorded = ([IO.File]::ReadAllText($markerPath, [Text.Encoding]::UTF8)).Trim()
        if ($recorded -ne $testDir) {
            throw "Marker path mismatch in '$subDir': expected '$testDir', got '$recorded'."
        }
        Write-Host "OK: BAT launched stub script successfully in '$subDir'"
    }
}
finally {
    if ($null -eq $prevFixturesOnly) {
        Remove-Item Env:D2STEAMFIX_SELFTEST_FIXTURES_ONLY -ErrorAction SilentlyContinue
    }
    else {
        $env:D2STEAMFIX_SELFTEST_FIXTURES_ONLY = $prevFixturesOnly
    }
    Remove-Item -LiteralPath $batRoot -Recurse -Force -ErrorAction SilentlyContinue
    if ($ownBuildDir) {
        Remove-Item -LiteralPath $buildDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
