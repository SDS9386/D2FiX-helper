#Requires -PSEdition Desktop
param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string]$Version
)
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Version.ps1')
$normalizedVersion = if ($PSBoundParameters.ContainsKey('Version')) {
    Resolve-NormalizedVersion -RawVersion $Version
} else {
    Resolve-NormalizedVersion
}

$root = Split-Path $PSScriptRoot
# PowerShell 5.1의 경로 해석기가 현재 폴더의 대괄호를 패턴으로 처리하지 않도록 한다.
$outputPath = if ([IO.Path]::IsPathRooted($OutputDirectory)) { $OutputDirectory }
              else { [IO.Path]::Combine($root, $OutputDirectory) }
$out = [IO.Directory]::CreateDirectory($outputPath).FullName
$csc = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
$automation = [System.Management.Automation.PowerShell].Assembly.Location
if (-not (Test-Path -LiteralPath $csc -PathType Leaf)) {
    throw "C# 컴파일러(csc.exe)를 찾지 못했습니다: $csc"
}
$iconPath = Join-Path $PSScriptRoot 'app.ico'
if (-not (Test-Path -LiteralPath $iconPath -PathType Leaf)) {
    throw "아이콘 파일(app.ico)을 찾지 못했습니다: $iconPath"
}
$manifestPath = Join-Path $PSScriptRoot 'app.manifest'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    throw "매니페스트 파일(app.manifest)을 찾지 못했습니다: $manifestPath"
}

$assemblyInfoPath = Join-Path ([IO.Path]::GetTempPath()) ('D2SteamFixHelper.AssemblyInfo.' + [guid]::NewGuid().ToString('N') + '.cs')
# csc가 경로의 쉼표를 /resource 구분자로 해석하므로 리소스만 저장소 기준 상대 경로로 넘긴다.
Push-Location -LiteralPath $root
try {
    $assemblyInfoContent = @"
using System.Reflection;

[assembly: AssemblyTitle("D2SteamFix 한국어 설치 도우미")]
[assembly: AssemblyProduct("D2SteamFix 한국어 설치 도우미")]
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.6.2")]
[assembly: AssemblyVersion("$normalizedVersion")]
[assembly: AssemblyFileVersion("$normalizedVersion")]
"@
    [IO.File]::WriteAllText($assemblyInfoPath, $assemblyInfoContent, [Text.UTF8Encoding]::new($true))

    & $csc /nologo /utf8output /warn:4 /warnaserror+ /target:winexe /platform:anycpu /optimize+ `
        /reference:System.Drawing.dll /reference:System.Windows.Forms.dll "/reference:$automation" `
        "/win32icon:$iconPath" `
        "/win32manifest:$manifestPath" `
        "/resource:packaging\app.ico,appIcon" `
        "/out:$out\D2SteamFixHelper.exe" `
        "/resource:src\D2SteamFixHelper.ps1,helper" `
        "/resource:src\SelfTest.ps1,selfTest" `
        "/resource:src\사용법 (필독).txt,guide" `
        "$PSScriptRoot\Launcher.cs" "$assemblyInfoPath"
    if ($LASTEXITCODE) {
        throw "EXE 컴파일에 실패했습니다. 출력 파일이 사용 중이면 도우미와 사용법 창을 닫고 다시 빌드하세요. $out"
    }
}
finally {
    Pop-Location
    Remove-Item -LiteralPath $assemblyInfoPath -Force -ErrorAction SilentlyContinue
}
