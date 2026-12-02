param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
$out = [IO.Directory]::CreateDirectory($outputPath).FullName
$csc = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
& $csc /nologo /target:winexe /platform:anycpu /optimize+ /reference:System.Windows.Forms.dll "/out:$out\D2SteamFixHelper.exe" "/resource:$root\src\D2SteamFixHelper.ps1,helper" "/resource:$root\src\사용법 (필독).txt,guide" "$PSScriptRoot\Launcher.cs"
if ($LASTEXITCODE) { throw 'EXE 컴파일 실패' }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::Open((Join-Path $out 'D2SteamFix 설치도우미.zip'), 'Create')
try {
    foreach ($name in 'D2SteamFix 설치도우미.bat','D2SteamFixHelper.ps1','사용법 (필독).txt') {
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path "$root\src" $name), "D2SteamFix 설치도우미/$name")
    }
} finally { $zip.Dispose() }
