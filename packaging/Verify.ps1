#Requires -PSEdition Desktop
param(
    [string]$OutputDirectory,
    [string]$Version
)
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Version.ps1')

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
    param([string]$ExePath, [string]$IconPath)
    # .NET Framework csc는 기본 아이콘 그룹을 ID 32512로 넣는다.
    $group = Get-Win32Resource $ExePath 14 32512
    $count = [HelperWin32Resources]::ExtractIconEx($ExePath, -1, [IntPtr]::Zero, [IntPtr]::Zero, 0)
    if ($count -ne 1) { throw "Expected one EXE icon group in '$ExePath' (ExtractIconEx = $count)." }
    $ico = [IO.File]::ReadAllBytes($IconPath)
    if ($group.Length -ne (6 + 14 * 4) -or [BitConverter]::ToString($group, 0, 6) -cne [BitConverter]::ToString($ico, 0, 6)) {
        throw "Invalid RT_GROUP_ICON header in '$ExePath'."
    }
    for ($i = 0; $i -lt 4; $i++) {
        # ICO의 4바이트 오프셋 대신 그룹에는 2바이트 RT_ICON ID가 온다.
        $source = 6 + 16 * $i
        $entry = 6 + 14 * $i
        if ([BitConverter]::ToString($group, $entry, 12) -cne [BitConverter]::ToString($ico, $source, 12)) {
            throw "RT_GROUP_ICON entry $i differs from app.ico."
        }
        $id = [BitConverter]::ToUInt16($group, $entry + 12)
        $icon = Get-Win32Resource $ExePath 3 $id
        $length = [BitConverter]::ToUInt32($ico, $source + 8)
        $offset = [BitConverter]::ToUInt32($ico, $source + 12)
        $expected = [byte[]]::new($length)
        [Array]::Copy($ico, $offset, $expected, 0, $length)
        if (-not [Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($icon, $expected)) {
            throw "RT_ICON $id differs from app.ico entry $i."
        }
    }
    Write-Host 'OK: RT_GROUP_ICON and RT_ICON bytes match app.ico (16,32,48,256)'
}

function Assert-AppManifestXml {
    param(
        [Parameter(Mandatory)][string]$XmlText,
        [Parameter(Mandatory)][string]$SourceLabel
    )
    $doc = New-Object System.Xml.XmlDocument
    $doc.XmlResolver = $null
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $sr = New-Object System.IO.StringReader($XmlText)
    $reader = [System.Xml.XmlReader]::Create($sr, $settings)
    try {
        $doc.Load($reader)
    }
    finally {
        $reader.Dispose()
        $sr.Dispose()
    }

    $ns = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
    $ns.AddNamespace('asmv1', 'urn:schemas-microsoft-com:asm.v1')
    $ns.AddNamespace('asmv2', 'urn:schemas-microsoft-com:asm.v2')
    $ns.AddNamespace('asmv3', 'urn:schemas-microsoft-com:asm.v3')
    $ns.AddNamespace('compat', 'urn:schemas-microsoft-com:compatibility.v1')
    $ns.AddNamespace('ws05', 'http://schemas.microsoft.com/SMI/2005/WindowsSettings')
    $ns.AddNamespace('ws16', 'http://schemas.microsoft.com/SMI/2016/WindowsSettings')

    $execLevel = $doc.SelectSingleNode('/asmv1:assembly/asmv2:trustInfo/asmv2:security/asmv3:requestedPrivileges/asmv3:requestedExecutionLevel', $ns)
    if ($null -eq $execLevel -or $execLevel.GetAttribute('level') -cne 'asInvoker' -or $execLevel.GetAttribute('uiAccess') -cne 'false') {
        throw "Manifest '$SourceLabel' is missing requestedExecutionLevel level='asInvoker' uiAccess='false'."
    }
    $supportedOs = $doc.SelectSingleNode("/asmv1:assembly/compat:compatibility/compat:application/compat:supportedOS[@Id='{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}']", $ns)
    if ($null -eq $supportedOs) {
        throw "Manifest '$SourceLabel' is missing Windows 10/11 supportedOS {8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}."
    }
    $dpiAwareNodes = $doc.SelectNodes('/asmv1:assembly/asmv3:application/asmv3:windowsSettings/ws05:dpiAware', $ns)
    if ($dpiAwareNodes.Count -ne 1 -or $dpiAwareNodes[0].InnerText.Trim() -cne 'true') {
        throw "Manifest '$SourceLabel' must declare a single dpiAware=true."
    }
    $dpiAwarenessNodes = $doc.SelectNodes('//*[local-name()="dpiAwareness"]', $ns)
    if ($dpiAwarenessNodes.Count -gt 0) {
        throw "Manifest '$SourceLabel' must not override dpiAware=true with dpiAwareness ('$($dpiAwarenessNodes[0].InnerText.Trim())')."
    }
    $longPathAware = $doc.SelectSingleNode('/asmv1:assembly/asmv3:application/asmv3:windowsSettings/ws16:longPathAware', $ns)
    if ($null -eq $longPathAware -or $longPathAware.InnerText.Trim() -cne 'true') {
        throw "Manifest '$SourceLabel' is missing longPathAware=true."
    }
    Write-Host "OK: $SourceLabel (asInvoker, Win10/11 supportedOS, dpiAware=true, longPathAware=true)"
}

function Assert-AppManifestFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Manifest file not found: $Path"
    }
    $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
    $xmlText = $utf8Strict.GetString([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Path).Path))
    Assert-AppManifestXml -XmlText $xmlText -SourceLabel $Path
}

function Get-Win32Resource {
    param([string]$ExePath, [int]$Type, [int]$Id)
    if (-not ('HelperWin32Resources' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class HelperWin32Resources {
    private const uint LOAD_LIBRARY_AS_DATAFILE = 0x00000002;
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    public static extern uint ExtractIconEx(string path, int index, IntPtr large, IntPtr small, uint count);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr LoadLibraryEx(string lpFileName, IntPtr hFile, uint dwFlags);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool FreeLibrary(IntPtr hModule);
    [DllImport("kernel32.dll", EntryPoint = "FindResourceW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr FindResource(IntPtr hModule, IntPtr lpName, IntPtr lpType);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr LoadResource(IntPtr hModule, IntPtr hResInfo);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr LockResource(IntPtr hResData);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint SizeofResource(IntPtr hModule, IntPtr hResInfo);

    public static byte[] Read(string exePath, int type, int id) {
        IntPtr hModule = LoadLibraryEx(exePath, IntPtr.Zero, LOAD_LIBRARY_AS_DATAFILE);
        if (hModule == IntPtr.Zero) {
            throw new Win32Exception(Marshal.GetLastWin32Error(), "LoadLibraryEx failed for " + exePath);
        }
        try {
            string label = "Resource type " + type + ", ID " + id + " in " + exePath;
            IntPtr hRes = FindResource(hModule, (IntPtr)id, (IntPtr)type);
            if (hRes == IntPtr.Zero) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), label + " not found");
            }
            uint size = SizeofResource(hModule, hRes);
            if (size == 0) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), label + " is empty");
            }
            IntPtr hData = LoadResource(hModule, hRes);
            if (hData == IntPtr.Zero) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "LoadResource failed for " + label);
            }
            IntPtr pData = LockResource(hData);
            if (pData == IntPtr.Zero) {
                throw new InvalidOperationException("LockResource returned null for " + label);
            }
            byte[] buffer = new byte[size];
            Marshal.Copy(pData, buffer, 0, (int)size);
            return buffer;
        }
        finally {
            FreeLibrary(hModule);
        }
    }
}
"@
    }
    return ,([HelperWin32Resources]::Read($ExePath, $Type, $Id))
}

function Assert-EmbeddedManifest {
    param([string]$ExePath)
    $bytes = Get-Win32Resource $ExePath 24 1
    $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
    $offset = if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { 3 } else { 0 }
    $xmlText = $utf8Strict.GetString($bytes, $offset, $bytes.Length - $offset)
    Assert-AppManifestXml -XmlText $xmlText -SourceLabel "$ExePath (RT_MANIFEST)"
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

function Assert-BuildDirectory {
    param([string]$Path, [switch]$AllowEmpty)
    if ($AllowEmpty -and -not (Test-Path -LiteralPath $Path)) { return }
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { throw "빌드 폴더가 아닙니다. $Path" }
    $items = @(Get-ChildItem -LiteralPath $Path -Force)
    if ($AllowEmpty -and $items.Count -eq 0) { return }
    if ($items.Count -ne 1 -or $items[0].PSIsContainer -or $items[0].Name -cne 'D2SteamFixHelper.exe') {
        throw "빌드 폴더에는 D2SteamFixHelper.exe만 있어야 합니다. $Path ($($items.Name -join ', '))"
    }
}

function Invoke-ExeSelfTest {
    param([string]$ExePath)
    $process = [Diagnostics.Process]::new()
    try {
        $process.StartInfo.FileName = $ExePath
        $process.StartInfo.Arguments = '-SelfTest'
        $process.StartInfo.UseShellExecute = $false
        $process.StartInfo.CreateNoWindow = $true
        $process.StartInfo.RedirectStandardError = $true
        $process.StartInfo.StandardErrorEncoding = [Text.Encoding]::UTF8
        [void]$process.Start()
        $detail = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) {
            throw "D2SteamFixHelper.exe -SelfTest failed with exit code $($process.ExitCode)`n$detail"
        }
        Write-Host 'OK: D2SteamFixHelper.exe -SelfTest exited 0'
    } finally { $process.Dispose() }
}

$root = Split-Path $PSScriptRoot
$normalizedVersion = if ($PSBoundParameters.ContainsKey('Version')) {
    Resolve-NormalizedVersion -RawVersion $Version
} else {
    Resolve-NormalizedVersion
}
if ($normalizedVersion -eq '0.0.0.0') { throw 'EXE 검증 버전은 0.0.0.0보다 커야 합니다.' }
$ownBuildDir = [string]::IsNullOrWhiteSpace($OutputDirectory)
$buildDir = if ($ownBuildDir) {
    Join-Path ([IO.Path]::GetTempPath()) ('d2steamfix-verify-build-' + [guid]::NewGuid().ToString('N'))
}
elseif ([IO.Path]::IsPathRooted($OutputDirectory)) { [IO.Path]::GetFullPath($OutputDirectory) }
else { [IO.Path]::GetFullPath([IO.Path]::Combine($root, $OutputDirectory)) }
$batRoot = Join-Path ([IO.Path]::GetTempPath()) ('d2steamfix-verify-bat-' + [guid]::NewGuid().ToString('N'))

Assert-BuildDirectory -Path $buildDir -AllowEmpty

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
    Assert-EncodingAndEol -Path (Join-Path $root 'src\SelfTest.ps1') -EncodingMode Utf8Bom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root 'packaging\Launcher.cs') -EncodingMode Utf8Bom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root 'packaging\Build.ps1') -EncodingMode Utf8Bom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root 'packaging\Verify.ps1') -EncodingMode Utf8Bom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root 'packaging\Version.ps1') -EncodingMode Utf8Bom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root 'packaging\app.manifest') -EncodingMode Utf8NoBom -EolMode LF
    Assert-AppManifestFile -Path (Join-Path $root 'packaging\app.manifest')
    Assert-EncodingAndEol -Path (Join-Path $root 'src\사용법 (필독).txt') -EncodingMode Utf8Bom -EolMode CRLF
    Assert-EncodingAndEol -Path (Join-Path $root 'src\개발.md') -EncodingMode Utf8NoBom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root 'README.md') -EncodingMode Utf8NoBom -EolMode LF
    foreach ($file in 'AGENTS.md', '.editorconfig') {
        $path = Join-Path $root $file
        if (Test-Path -LiteralPath $path) { Assert-EncodingAndEol -Path $path -EncodingMode Utf8NoBom -EolMode LF }
    }
    Assert-EncodingAndEol -Path (Join-Path $root '.github\workflows\ci.yml') -EncodingMode Utf8NoBom -EolMode LF
    Assert-EncodingAndEol -Path (Join-Path $root '.github\workflows\release.yml') -EncodingMode Utf8NoBom -EolMode LF
    Assert-AppIcon -Path (Join-Path $root 'packaging\app.ico')

    Write-Host '=== 3. Build.ps1 x2 idempotency and EXE verification ==='
    $buildScript = Join-Path $root 'packaging\Build.ps1'
    $versionArgs = @()
    if ($PSBoundParameters.ContainsKey('Version')) { $versionArgs = @('-Version', $normalizedVersion) }
    foreach ($run in 1..2) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $buildScript -OutputDirectory $buildDir @versionArgs
        if ($LASTEXITCODE -ne 0) { throw "Build.ps1 run $run failed with exit code $LASTEXITCODE" }
        Assert-BuildDirectory -Path $buildDir
        Write-Host "OK: Build $run produced only D2SteamFixHelper.exe"
    }

    $exePath = Join-Path $buildDir 'D2SteamFixHelper.exe'
    $verInfo = [Diagnostics.FileVersionInfo]::GetVersionInfo($exePath)
    if ($verInfo.FileVersion -ne $normalizedVersion) {
        throw "Unexpected FileVersion on built EXE: expected '$normalizedVersion', got '$($verInfo.FileVersion)'."
    }
    Write-Host "OK: D2SteamFixHelper.exe FileVersion = $($verInfo.FileVersion)"
    $assemblyVersion = [Reflection.AssemblyName]::GetAssemblyName($exePath).Version
    if ($assemblyVersion -ne [version]$normalizedVersion) {
        throw "Unexpected AssemblyVersion on built EXE: expected '$normalizedVersion', got '$assemblyVersion'."
    }
    Write-Host "OK: D2SteamFixHelper.exe AssemblyVersion = $assemblyVersion"

    # 테스트한 소스와 EXE에 들어가는 파일이 바이트 단위로 같은지 확인한다.
    $assembly = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($exePath))
    $framework = $assembly.GetCustomAttributes([Runtime.Versioning.TargetFrameworkAttribute], $false)
    if ($framework.Count -ne 1 -or $framework[0].FrameworkName -cne '.NETFramework,Version=v4.6.2') {
        throw 'Expected TargetFrameworkAttribute for .NET Framework 4.6.2.'
    }
    Write-Host "OK: TargetFramework = $($framework[0].FrameworkName)"
    if ($assembly.GetReferencedAssemblies().Name -notcontains 'System.Management.Automation') {
        throw 'Windows PowerShell in-process host reference missing.'
    }
    $resources = @{
        helper   = 'src\D2SteamFixHelper.ps1'
        selfTest = 'src\SelfTest.ps1'
        guide    = 'src\사용법 (필독).txt'
        appIcon  = 'packaging\app.ico'
    }
    foreach ($name in $resources.Keys) {
        $stream = $assembly.GetManifestResourceStream($name)
        if (-not $stream) { throw "Embedded resource missing: $name" }
        try {
            $hash = (Get-FileHash -LiteralPath (Join-Path $root $resources[$name])).Hash
            if ((Get-FileHash -InputStream $stream).Hash -ne $hash) { throw "Embedded resource mismatch: $name" }
        } finally { $stream.Dispose() }
    }
    Write-Host 'OK: In-process host and all four embedded resources verified'

    Add-Type -AssemblyName System.Drawing
    Assert-EmbeddedIcon $exePath (Join-Path $root 'packaging\app.ico')
    Assert-EmbeddedManifest $exePath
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

    Invoke-ExeSelfTest $exePath

    $pInvalid = Start-Process -FilePath $exePath -ArgumentList '-InvalidFlag' -Wait -PassThru -WindowStyle Hidden
    if ($pInvalid.ExitCode -ne 2) {
        throw "D2SteamFixHelper.exe -InvalidFlag expected exit code 2, got $($pInvalid.ExitCode)"
    }
    Write-Host 'OK: D2SteamFixHelper.exe -InvalidFlag exited 2'

    Write-Host '=== 4. BAT launcher cmd.exe regression test ==='
    $srcBat = Join-Path $root 'src\D2SteamFix 설치도우미.bat'
    $stubScript = @(
        'param()'
        '$marker = Join-Path $PSScriptRoot ''marker.txt'''
        '$details = $PSScriptRoot, [Threading.Thread]::CurrentThread.GetApartmentState(), [Environment]::Is64BitProcess'
        '[IO.File]::WriteAllLines("$marker.tmp", [string[]]$details, [Text.UTF8Encoding]::new($false))'
        '[IO.File]::Move("$marker.tmp", $marker)'
    ) -join "`n"

    $wowCmd = Join-Path $env:SystemRoot 'SysWOW64\cmd.exe'
    $launchers = @($env:ComSpec)
    if ([IO.File]::Exists($wowCmd)) { $launchers += $wowCmd }
    $batTests = foreach ($cmd in $launchers) {
        foreach ($subDir in 'normal', '한글 공백 %TEMP% !', '경로, [1]') {
            [pscustomobject]@{ Cmd = $cmd; Folder = $subDir }
        }
    }
    foreach ($test in $batTests) {
        $subDir = Join-Path (Split-Path (Split-Path $test.Cmd) -Leaf) $test.Folder
        $testDir = Join-Path $batRoot $subDir
        [void][IO.Directory]::CreateDirectory($testDir)
        Copy-Item -LiteralPath $srcBat -Destination (Join-Path $testDir 'D2SteamFix 설치도우미.bat')
        [IO.File]::WriteAllText((Join-Path $testDir 'D2SteamFixHelper.ps1'), $stubScript, [Text.UTF8Encoding]::new($true))

        # Windows PowerShell 5.1의 Start-Process는 작업 경로의 대괄호를 와일드카드로 해석한다.
        $start = [Diagnostics.ProcessStartInfo]::new($test.Cmd, '/d /c call "D2SteamFix 설치도우미.bat"')
        $start.WorkingDirectory = $testDir
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $proc = [Diagnostics.Process]::Start($start)
        try {
            $proc.WaitForExit()
            if ($proc.ExitCode -ne 0) {
                throw "BAT exited with code $($proc.ExitCode) in '$subDir'."
            }
        } finally { $proc.Dispose() }

        $markerPath = Join-Path $testDir 'marker.txt'
        $deadline = [DateTime]::UtcNow.AddSeconds(20)
        while (-not (Test-Path -LiteralPath $markerPath -PathType Leaf) -and [DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 100
        }
        if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) {
            throw "Marker file was not created by BAT launch in '$subDir'."
        }

        $recorded = [IO.File]::ReadAllLines($markerPath, [Text.Encoding]::UTF8)
        if ($recorded.Count -ne 3 -or $recorded[0] -ne $testDir -or $recorded[1] -cne 'STA' -or $recorded[2] -cne 'True') {
            throw "BAT expected '$testDir', STA, 64-bit=True. Got '$($recorded -join ', ')'."
        }
        Write-Host "OK: BAT launched 64-bit STA PowerShell in '$subDir'"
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
