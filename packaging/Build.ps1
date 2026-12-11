#Requires -PSEdition Desktop
param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string]$Version = '2.0.3.0'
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

$normalizedVersion = Resolve-NormalizedVersion -RawVersion $Version
$root = Split-Path $PSScriptRoot
$outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
$out = [IO.Directory]::CreateDirectory($outputPath).FullName
$csc = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
if (-not (Test-Path -LiteralPath $csc -PathType Leaf)) {
    throw "C# 컴파일러(csc.exe)를 찾지 못했습니다: $csc"
}
$iconPath = Join-Path $PSScriptRoot 'app.ico'
if (-not (Test-Path -LiteralPath $iconPath -PathType Leaf)) {
    throw "아이콘 파일(app.ico)을 찾지 못했습니다: $iconPath"
}

$assemblyInfoPath = Join-Path ([IO.Path]::GetTempPath()) ('D2SteamFixHelper.AssemblyInfo.' + [guid]::NewGuid().ToString('N') + '.cs')
try {
    $assemblyInfoContent = @"
using System.Reflection;

[assembly: AssemblyTitle("D2SteamFix 한국어 설치 도우미")]
[assembly: AssemblyProduct("D2SteamFix 한국어 설치 도우미")]
[assembly: AssemblyVersion("$normalizedVersion")]
[assembly: AssemblyFileVersion("$normalizedVersion")]
"@
    [IO.File]::WriteAllText($assemblyInfoPath, $assemblyInfoContent, [Text.UTF8Encoding]::new($true))

    & $csc /nologo /utf8output /warn:4 /warnaserror+ /target:winexe /platform:anycpu /optimize+ `
        /reference:System.Drawing.dll /reference:System.Windows.Forms.dll `
        "/win32icon:$iconPath" `
        "/out:$out\D2SteamFixHelper.exe" `
        "/resource:$root\src\D2SteamFixHelper.ps1,helper" `
        "/resource:$root\src\사용법 (필독).txt,guide" `
        "$PSScriptRoot\Launcher.cs" "$assemblyInfoPath"
    if ($LASTEXITCODE) { throw 'EXE 컴파일 실패' }
}
finally {
    Remove-Item -LiteralPath $assemblyInfoPath -Force -ErrorAction SilentlyContinue
}
