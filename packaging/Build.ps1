#Requires -PSEdition Desktop
param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
$out = [IO.Directory]::CreateDirectory($outputPath).FullName
$csc = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
if (-not (Test-Path -LiteralPath $csc -PathType Leaf)) {
    throw "C# 컴파일러(csc.exe)를 찾지 못했습니다: $csc"
}
& $csc /nologo /target:winexe /platform:anycpu /optimize+ /reference:System.Windows.Forms.dll "/out:$out\D2SteamFixHelper.exe" "/resource:$root\src\D2SteamFixHelper.ps1,helper" "/resource:$root\src\사용법 (필독).txt,guide" "$PSScriptRoot\Launcher.cs"
if ($LASTEXITCODE) { throw 'EXE 컴파일 실패' }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zipPath = Join-Path $out 'D2SteamFix 설치도우미.zip'
$zipTemp = Join-Path $out ('D2SteamFix 설치도우미.' + [guid]::NewGuid().ToString('N') + '.zip.tmp')
$zip = $null
try {
    $zip = [IO.Compression.ZipFile]::Open($zipTemp, 'Create')
    try {
        foreach ($name in 'D2SteamFix 설치도우미.bat','D2SteamFixHelper.ps1','사용법 (필독).txt') {
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path "$root\src" $name), "D2SteamFix 설치도우미/$name")
        }
    }
    finally {
        $zip.Dispose()
        $zip = $null
    }
    if (Test-Path -LiteralPath $zipPath -PathType Leaf) {
        [IO.File]::Replace($zipTemp, $zipPath, [System.Management.Automation.Language.NullString]::Value)
    }
    else {
        [IO.File]::Move($zipTemp, $zipPath)
    }
}
catch {
    Remove-Item -LiteralPath $zipTemp -Force -ErrorAction SilentlyContinue
    throw
}
