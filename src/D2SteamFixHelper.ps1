#Requires -Version 5.1
<#
    D2SteamFix 한국어 설치 도우미

    steamfix.exe 자체는 포함하지 않습니다. GitHub 공식 릴리스에서 받은
    공식 바이너리를 그대로 사용하고, 이 도구는 아래 작업만 대신합니다.

      - Steam / Destiny 2 설치 경로 자동 탐지
      - steamfix.exe 가 올바른 위치에 있는지 확인
      - Steam 실행 옵션 문자열 생성 및 자동 기록(localconfig.vdf)
      - 설정 되돌리기

    원본 프로젝트: https://github.com/d2checkpoint-com/D2SteamFix (GPL-2.0)
    이 도우미는 원본 코드를 포함하지 않는 별개의 보조 도구입니다.
#>
[CmdletBinding()]
param(
    [switch]$SelfTest,
    [version]$HelperVersion = '2.0.8',
    [string]$EmbeddedGuide
)

$ErrorActionPreference = 'Stop'
$script:HelperExitCode = 0
$script:Packaged = $PSBoundParameters.ContainsKey('EmbeddedGuide')

# EXE는 빌드 버전을 전달한다. 리비전이 0이면 릴리스 태그처럼 세 자리로 표시한다.
$script:AppVersion = if ($HelperVersion.Revision -eq 0) { $HelperVersion.ToString(3) } else { $HelperVersion.ToString() }
$script:HelperReleasesLatestUrl = 'https://github.com/SDS9386/D2FiX-helper/releases/latest'
$script:AppId       = '1085660'
$script:GameName    = 'Destiny 2'
$script:ExeName     = 'steamfix.exe'
$script:RepoUrl     = 'https://github.com/d2checkpoint-com/D2SteamFix'
# 공식 최신 릴리스 페이지에서 사용자가 직접 받는다.
$script:GuideUrl    = 'https://github.com/d2checkpoint-com/D2SteamFix#installation'
$script:DownloadUrl = 'https://github.com/d2checkpoint-com/D2SteamFix/releases/latest'
# 백업은 %LOCALAPPDATA% 에 둔다. 도우미 폴더 옆에 두면 찾기는 쉽지만,
# 권한 없는 위치에 넣거나 압축을 풀지 않고 실행하면 백업이 실패하거나 사라진다.
# 위치는 3단계의 백업 폴더 버튼 위에 마우스를 올려 확인할 수 있다.
$localRoot = if ($script:Packaged) { [Environment]::GetFolderPath('LocalApplicationData') } else { $env:LOCALAPPDATA }
# 아직 만들지 않은 하위 폴더까지 붙이면 .NET Framework가 상위 8.3 이름을 확장하지 못한다.
$script:StateDir     = Join-Path ([IO.Path]::GetFullPath($localRoot)) 'D2SteamFixHelper'
$script:SettingsPath = Join-Path $script:StateDir 'settings.json'
$script:UsageFile    = [IO.Path]::Combine($PSScriptRoot, '사용법 (필독).txt')
$script:BackupKeep   = 20   # 보관할 백업 개수 (1개당 약 250KB)
$script:WindowTitle  = 'D2SteamFix 한국어 설치 도우미'
$script:MutexName    = 'Local\D2SteamFixHelperKR-SingleInstance'

# ---------------------------------------------------------------------------
# 도우미 버전 비교와 업데이트 확인
# ---------------------------------------------------------------------------

function Compare-HelperVersion {
    param([string]$Current, [string]$Latest)
    if ($Current -cnotmatch '^v?[0-9]+(?:\.[0-9]+)*\z' -or $Latest -cnotmatch '^v?[0-9]+(?:\.[0-9]+)*\z') { return $null }
    $left = $Current.TrimStart('v').Split('.')
    $right = $Latest.TrimStart('v').Split('.')
    for ($i = 0; $i -lt [Math]::Max($left.Count, $right.Count); $i++) {
        # 선행 0을 제거한 숫자는 자릿수와 사전순으로 정수 오버플로 없이 비교할 수 있다.
        $a = ([string]$left[$i]).TrimStart('0')
        $b = ([string]$right[$i]).TrimStart('0')
        if ($a.Length -ne $b.Length) { return $a.Length.CompareTo($b.Length) }
        $cmp = [string]::CompareOrdinal($a, $b)
        if ($cmp) { return [Math]::Sign($cmp) }
    }
    return 0
}

function Get-ReleaseRedirectLocation {
    param($Response)
    if ([int]$Response.StatusCode -in 301,302,303,307,308) {
        $location = $Response.Headers['Location']
        if ($location) {
            $uri = [uri]::new([uri]$script:HelperReleasesLatestUrl, $location)
            if ([string]::IsNullOrEmpty($uri.UserInfo) -and $location.Trim() -notmatch '^(?:[a-z][a-z0-9+.-]*:)?[/\\]{2}[^/\\?#]*@') { return $location }
        }
    }
}

function Get-LatestReleaseVersion {
    param([int]$TimeoutMs = 5000, [hashtable]$Check)
    $result = [pscustomobject]@{ Ok = $false; Tag = ''; Version = ''; Url = ''; Error = '' }
    try {
        $protocol = [Net.ServicePointManager]::SecurityProtocol
        if ($protocol -ne [Net.SecurityProtocolType]::SystemDefault -and -not ($protocol -band [Net.SecurityProtocolType]::Tls12)) {
            [Net.ServicePointManager]::SecurityProtocol = $protocol -bor [Net.SecurityProtocolType]::Tls12
        }
        foreach ($method in 'HEAD','GET') {
            $request = [Net.HttpWebRequest]::Create($script:HelperReleasesLatestUrl)
            $request.AllowAutoRedirect = $false
            $request.Method = $method
            $request.UserAgent = "D2SteamFixHelper/$script:AppVersion"
            $request.Timeout = $TimeoutMs
            # 창을 닫는 시점이 요청 생성 전이거나 HEAD에서 GET으로 전환되는 중일 수 있다.
            if ($null -ne $Check) {
                $Check.Request = $request
                if ($Check.Cancelled) { return $result }
            }
            try { $response = $request.GetResponse() }
            catch [Net.WebException] {
                $errorResponse = $_.Exception.Response
                if ($errorResponse) {
                    try { $status = [int]$errorResponse.StatusCode }
                    finally { $errorResponse.Close() }
                    if ($method -eq 'HEAD' -and $status -in 405,501) { continue }
                }
                throw
            }
            try { $location = Get-ReleaseRedirectLocation $response }
            finally { $response.Close() }
            if ($location) { break }
        }
        if (-not $location) { throw '릴리스 주소를 받지 못했습니다.' }
        $uri = [uri]::new([uri]$script:HelperReleasesLatestUrl, $location)
        if ($uri.Scheme -ne 'https' -or $uri.Host -ne 'github.com' -or -not $uri.IsDefaultPort -or -not [string]::IsNullOrEmpty($uri.UserInfo) -or
            $uri.AbsolutePath -notmatch '^/SDS9386/D2FiX-helper/releases/tag/(v?([0-9]+(?:\.[0-9]+)+))$') {
            throw '공식 릴리스 주소에서 버전을 확인할 수 없습니다.'
        }
        $result.Tag = $Matches[1]
        $result.Version = $Matches[2]
        $result.Url = $uri.GetLeftPart([UriPartial]::Path)
        $result.Ok = $true
    }
    catch { $result.Error = "업데이트를 확인하지 못했습니다. 인터넷 연결을 확인한 뒤 다시 시도하세요. ($($_.Exception.Message))" }
    return $result
}

# ---------------------------------------------------------------------------
# VDF 파서
#
# 앱 ID는 실행 옵션과 무관한 위치에도 등장하므로 블록 구조를 따라 내려간다.
# ---------------------------------------------------------------------------
function Skip-VdfWhitespace {
    param([string]$Text, [hashtable]$Cur, [int]$End)
    while ($Cur.i -lt $End) {
        $c = $Text[$Cur.i]
        if ([char]::IsWhiteSpace($c)) { $Cur.i++; continue }
        if ($c -eq '/' -and ($Cur.i + 1) -lt $End -and $Text[$Cur.i + 1] -eq '/') {
            while ($Cur.i -lt $End -and $Text[$Cur.i] -ne "`n") { $Cur.i++ }
            continue
        }
        break
    }
}

function Read-VdfToken {
    param([string]$Text, [hashtable]$Cur, [int]$End)

    Skip-VdfWhitespace -Text $Text -Cur $Cur -End $End
    if ($Cur.i -ge $End) { return $null }

    $start = $Cur.i
    $c = $Text[$Cur.i]

    if ($c -eq '{' -or $c -eq '}') {
        $Cur.i++
        return @{ Type = [string]$c; Value = [string]$c; Start = $start; End = $Cur.i }
    }

    if ($c -eq '"') {
        $Cur.i++
        $sb = New-Object System.Text.StringBuilder
        while ($Cur.i -lt $End) {
            $ch = $Text[$Cur.i]
            if ($ch -eq '\') {
                $Cur.i++
                if ($Cur.i -lt $End) {
                    $esc = $Text[$Cur.i]
                    switch -CaseSensitive ($esc) {
                        'n' { [void]$sb.Append("`n") }
                        'r' { [void]$sb.Append("`r") }
                        't' { [void]$sb.Append("`t") }
                        default { [void]$sb.Append($esc) }
                    }
                    $Cur.i++
                }
                continue
            }
            if ($ch -eq '"') { $Cur.i++; break }
            [void]$sb.Append($ch)
            $Cur.i++
        }
        return @{ Type = 'str'; Value = $sb.ToString(); Start = $start; End = $Cur.i }
    }

    while ($Cur.i -lt $End -and $Text[$Cur.i] -notmatch '[\s{}"]') { $Cur.i++ }
    return @{ Type = 'str'; Value = $Text.Substring($start, $Cur.i - $start); Start = $start; End = $Cur.i }
}

# 문서 검증과 블록 탐색이 같은 토큰 경계를 사용해야 http:// 같은 값 안의 //를
# 주석으로 오인해 뒤따르는 앱 블록을 건너뛰지 않는다.
$script:VdfTokenPattern = [regex]'\G(?:\s+|//[^\n]*|"(?:[^"\\]|\\[\s\S])*"|[{}]|[^\s{}"]+)'

function Find-VdfBlockEnd {
    param([string]$Text, [int]$Start, [int]$End)

    $depth = 1
    for ($token = $script:VdfTokenPattern.Match($Text, $Start, $End - $Start); $token.Success; $token = $token.NextMatch()) {
        $first = $Text[$token.Index]
        if ($first -eq '{') { $depth++ }
        elseif ($first -eq '}') {
            $depth--
            if ($depth -eq 0) { return $token.Index }
        }
    }
    return $End
}

function Get-VdfEntries {
    param([string]$Text, [int]$Start, [int]$End)

    $entries = @()
    $cur = @{ i = $Start }

    while ($cur.i -lt $End) {
        $keyTok = Read-VdfToken -Text $Text -Cur $cur -End $End
        if ($null -eq $keyTok -or $keyTok.Type -eq '}') { break }
        if ($keyTok.Type -ne 'str') { continue }

        $valTok = Read-VdfToken -Text $Text -Cur $cur -End $End
        if ($null -eq $valTok) { break }

        if ($valTok.Type -eq '{') {
            $contentStart = $valTok.End
            $contentEnd   = Find-VdfBlockEnd -Text $Text -Start $contentStart -End $End
            $entryEnd     = [Math]::Min($contentEnd + 1, $End)
            $cur.i        = $entryEnd
            $entries += @{
                Key          = $keyTok.Value
                Kind         = 'block'
                EntryStart   = $keyTok.Start
                EntryEnd     = $entryEnd
                ContentStart = $contentStart
                ContentEnd   = $contentEnd
            }
        }
        else {
            $entries += @{
                Key        = $keyTok.Value
                Kind       = 'value'
                Value      = $valTok.Value
                EntryStart = $keyTok.Start
                EntryEnd   = $valTok.End
                ValueStart = $valTok.Start
                ValueEnd   = $valTok.End
            }
        }
    }

    return $entries
}

function Find-VdfBlock {
    param([string]$Text, [string[]]$Path, [int]$Start = 0, [int]$End = $Text.Length)

    foreach ($key in $Path) {
        $found = $null
        foreach ($e in (Get-VdfEntries -Text $Text -Start $start -End $end)) {
            if ([string]::Equals($e.Key, $key, 'OrdinalIgnoreCase')) {
                if ($found) { throw "VDF 키 중복: $key" }
                $found = $e
            }
        }
        if ($null -eq $found) { return $null }
        if ($found.Kind -ne 'block') { throw "VDF 블록 형식 오류: $key" }
        $start = $found.ContentStart
        $end   = $found.ContentEnd
    }

    return @{ ContentStart = $start; ContentEnd = $end }
}

function ConvertTo-VdfString {
    param([string]$Value)
    $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace("`t", '\t').Replace("`r", '\r').Replace("`n", '\n')
    return '"' + $escaped + '"'
}

# ---------------------------------------------------------------------------
# Steam / 게임 경로 탐지
# ---------------------------------------------------------------------------

# 레지스트리의 SteamPath 는 전부 소문자로 들어 있다. 동작에는 문제가 없지만
# 화면과 실행 옵션에 그대로 노출되므로 디스크의 실제 표기로 맞춘다.
function Get-CanonicalPath {
    param([string]$Path)
    try {
        $dir   = New-Object System.IO.DirectoryInfo((Get-Item -LiteralPath $Path -ErrorAction Stop).FullName)
        $parts = @()
        while ($dir.Parent) {
            $real = @($dir.Parent.GetFileSystemInfos($dir.Name)) | Select-Object -First 1
            if ($real) { $parts = @($real.Name) + $parts } else { $parts = @($dir.Name) + $parts }
            $dir = $dir.Parent
        }
        return [IO.Path]::Combine($dir.FullName, ($parts -join '\'))
    }
    catch { return $Path }
}

function Select-SteamPath {
    param([string[]]$Candidates)
    foreach ($dir in $Candidates) {
        try {
            if ($dir -and (Test-Path -LiteralPath (Join-Path $dir 'steam.exe' -ErrorAction Stop) -PathType Leaf -ErrorAction Stop)) {
                return (Get-CanonicalPath $dir)
            }
        } catch { continue }
    }
}

function Get-SteamPath {
    $candidates = @()
    foreach ($key in @('HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
        $props = $null
        try { $props = Get-ItemProperty -Path $key -ErrorAction Stop } catch { continue }
        foreach ($name in @('SteamPath', 'InstallPath')) {
            if (-not $props.PSObject.Properties[$name]) { continue }
            $value = [string]$props.$name
            if (-not $value) { continue }
            $value = $value -replace '/', '\'
            $candidates += $value
        }
    }
    foreach ($root in @([Environment]::GetFolderPath('ProgramFilesX86'), $env:ProgramFiles)) {
        if ($root) { $candidates += Join-Path $root 'Steam' }
    }
    return (Select-SteamPath $candidates)
}

function Get-SafeDirectoryName {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    try {
        $dir = [IO.Path]::GetDirectoryName($Path)
        if ([string]::IsNullOrWhiteSpace($dir)) { return $null }
        return $dir
    }
    catch { return $null }
}

function Get-SteamLibraries {
    param([string]$SteamPath, [Collections.Generic.HashSet[string]]$Registered)

    $libs = New-Object System.Collections.Generic.List[string]
    $seen = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    $addLib = {
        param([string]$Path, [bool]$HasGame)
        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        $canon = Get-CanonicalPath -Path $Path
        try { $key = [IO.Path]::GetFullPath($canon).TrimEnd('\', '/') } catch { $key = $canon.TrimEnd('\', '/') }
        if (-not $seen.ContainsKey($key)) {
            $seen.Add($key, $canon)
            $libs.Add($canon)
        }
        # 기본 Steam 폴더는 VDF를 읽기 전에 이미 목록에 들어 있다.
        if ($HasGame -and $null -ne $Registered) { [void]$Registered.Add($seen[$key]) }
    }
    & $addLib $SteamPath

    try {
        $vdf = Join-Path $SteamPath 'steamapps\libraryfolders.vdf'
        $text = [IO.File]::ReadAllText($vdf)
        $root = Find-VdfBlock -Text $text -Path @('libraryfolders')
        if ($root) {
            foreach ($entry in (Get-VdfEntries $text $root.ContentStart $root.ContentEnd)) {
                try {
                    $hasGame = $false
                    $path = $null
                    if ($entry.Kind -eq 'value' -and $entry.Key -match '^[0-9]+$') {
                        # 이전 형식은 번호에 경로를 직접 저장한다.
                        $path = $entry.Value
                    } elseif ($entry.Kind -eq 'block') {
                        foreach ($child in (Get-VdfEntries $text $entry.ContentStart $entry.ContentEnd)) {
                            if ($child.Kind -eq 'value' -and [string]::Equals($child.Key, 'path', 'OrdinalIgnoreCase')) {
                                $path = $child.Value
                            } elseif ($null -ne $Registered -and $child.Kind -eq 'block' -and [string]::Equals($child.Key, 'apps', 'OrdinalIgnoreCase')) {
                                foreach ($app in (Get-VdfEntries $text $child.ContentStart $child.ContentEnd)) {
                                    if ([string]::Equals($app.Key, $script:AppId, 'Ordinal')) { $hasGame = $true; break }
                                }
                            }
                        }
                    }
                    if ($path -match '^(?:[A-Z]:[\\/]|[\\/]{2})' -and [IO.Directory]::Exists($path)) { & $addLib $path $hasGame }
                } catch { continue } # 분리되거나 접근할 수 없는 라이브러리만 건너뛴다.
            }
        }
    } catch { }

    return $libs.ToArray()
}

function Get-Destiny2InstallDir {
    param([string]$Library)
    try {
        $acf = Join-Path $Library ('steamapps\appmanifest_{0}.acf' -f $script:AppId)
        $text = [IO.File]::ReadAllText($acf)
        Assert-VdfDocument $text
        $state = Find-VdfBlock -Text $text -Path @('AppState')
        if (-not $state) { return }
        $installDir = $null
        $hasAppId = $false
        foreach ($entry in (Get-VdfEntries $text $state.ContentStart $state.ContentEnd)) {
            if ([string]::Equals($entry.Key, 'appid', 'OrdinalIgnoreCase')) {
                if ($hasAppId -or $entry.Kind -ne 'value' -or -not [string]::Equals($entry.Value, $script:AppId, 'Ordinal')) { return }
                $hasAppId = $true
            } elseif ([string]::Equals($entry.Key, 'installdir', 'OrdinalIgnoreCase')) {
                if ($null -ne $installDir -or $entry.Kind -ne 'value') { return }
                $installDir = $entry.Value
            }
        }
        return $installDir
    } catch { return }
}

# 게임을 다른 라이브러리로 옮기면 예전 자리에 빈 "Destiny 2" 폴더나 매니페스트가
# 남아 있는 경우가 있다. 폴더가 있다는 것만으로 게임이 거기 있다고 단정하면 엉뚱한
# 경로를 잡고, 그 경로로 실행 옵션을 기록하면 Steam 이 없는 파일을 실행하려다 실패한다.
# (그 경우 steamfix 는 시작조차 못 하므로 로그도 남지 않는다)
# 그래서 destiny2.exe 가 실제로 들어 있는 폴더를 우선한다.
function Get-Destiny2Path {
    param([string]$SteamPath)

    $withGame    = $null
    $registeredGame = $null
    $folderOnly  = @()

    $registered = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $withManifest = $null
    foreach ($lib in (Get-SteamLibraries -SteamPath $SteamPath -Registered $registered)) {
        $installDir = Get-Destiny2InstallDir $lib
        # 매니페스트가 없어도 기본 폴더명으로 한 번 더 확인한다.
        try {
            $common = [IO.Path]::GetFullPath((Join-Path $lib 'steamapps\common'))
            $defaultDir = Join-Path $common $script:GameName
        } catch { continue }
        $candidates = @()
        try {
            if (-not [string]::IsNullOrWhiteSpace($installDir) -and -not [IO.Path]::IsPathRooted($installDir)) {
                $commonTrim = $common.TrimEnd('\', '/')
                $candidate = [IO.Path]::GetFullPath([IO.Path]::Combine($commonTrim, $installDir)).TrimEnd('\', '/')
                if ($candidate.StartsWith($commonTrim + '\', 'OrdinalIgnoreCase')) {
                    # 이전 위치에 ACF와 게임이 모두 남았다면 apps에도 등록된 설치를 우선한다.
                    if (Test-GameFilesPresent $candidate) {
                        if (-not $registered.Count -or $registered.Contains($lib)) { return (Get-CanonicalPath $candidate) }
                        if (-not $withManifest) { $withManifest = $candidate }
                        continue
                    }
                    $candidates += $candidate
                }
            }
        } catch { }
        if ($candidates -notcontains $defaultDir) { $candidates += $defaultDir }
        foreach ($full in $candidates) {
            try {
                if (-not (Test-Path -LiteralPath $full -PathType Container -ErrorAction Stop)) { continue }
                if (Test-GameFilesPresent $full) {
                    if (-not $withGame) { $withGame = $full }
                    if (-not $registeredGame -and $registered.Contains($lib)) { $registeredGame = $full }
                }
                else { $folderOnly += $full }
            } catch { continue }
        }
    }

    if ($withManifest) { return (Get-CanonicalPath $withManifest) }
    if ($registeredGame) { return (Get-CanonicalPath $registeredGame) }
    if ($withGame) { return (Get-CanonicalPath $withGame) }
    if ($folderOnly.Count -gt 0) { return (Get-CanonicalPath -Path $folderOnly[0]) }
    return $null
}

# 잡아낸 폴더에 게임 본체가 없으면 사용자에게 알려야 한다. 그대로 설정하면
# 게임이 실행되지 않는다.
function Test-GameFilesPresent {
    param([string]$GameDir)
    if (-not $GameDir) { return $false }
    try { return [IO.File]::Exists([IO.Path]::Combine($GameDir, 'destiny2.exe')) }
    catch { return $false }
}

# steamfix 는 자기 옆에 steamfix.log 와 steamfix.dat 를 만든다. 그 폴더에 쓰기 권한이
# 없으면 로그 초기화 단계에서 바로 죽는다(원본 종료 코드 11). 로그를 못 만든 상태라
# 원인을 알려줄 로그도 남지 않아 "프로세스 실패"만 보인다.
# 다른 드라이브에 직접 만든 Steam 라이브러리는 권한이 다를 수 있어 미리 확인한다.
function Test-FolderWritable {
    param([string]$Path)

    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $false }
    $probe = Join-Path $Path ('.d2sfh-write-' + [guid]::NewGuid().ToString('N'))
    try { $stream = [IO.File]::Open($probe, [IO.FileMode]::CreateNew, 'Write', 'None') }
    catch { return $false }
    try { $stream.Dispose() } finally {
        try { [IO.File]::Delete($probe) } catch { Write-Warning "쓰기 검사 파일 정리 실패: $probe" }
    }
    return $true
}

function Get-SteamAccounts {
    param([string]$SteamPath, [ref]$LoginReadFailed)
    if ($LoginReadFailed) { $LoginReadFailed.Value = $false }

    $accounts = @()
    $userdata = Join-Path $SteamPath 'userdata'
    if (-not (Test-Path -LiteralPath $userdata -PathType Container)) { return $accounts }

    $names      = @{}
    $ranks      = @{}
    $timestamps = @{}

    try {
        $loginUsers = Join-Path $SteamPath 'config\loginusers.vdf'
        if (Test-Path -LiteralPath $loginUsers -PathType Leaf -ErrorAction Stop) {
            $text = [IO.File]::ReadAllText($loginUsers)
            Assert-VdfDocument $text
            $users = Find-VdfBlock -Text $text -Path @('users')
            if (-not $users) { throw '로그인 계정 목록을 읽지 못했습니다.' }
            foreach ($entry in (Get-VdfEntries -Text $text -Start $users.ContentStart -End $users.ContentEnd)) {
                if ($entry.Kind -ne 'block') { continue }
                [long]$sid64 = 0
                if (-not [long]::TryParse($entry.Key, [ref]$sid64)) { continue }
                $accountId = [string]($sid64 - 76561197960265728)

                # Steam 버전에 따라 MostRecent 를 아예 쓰지 않는다. 실제로 확인한 최신
                # 클라이언트의 loginusers.vdf 에는 AutoLogin 만 있었다.
                # MostRecent "1" 을 AutoLogin "1" 보다 우선하고, 동률이면 더 최근 Timestamp 를 택한다.
                $persona = $null; $account = $null; $rank = 0; [long]$ts = 0
                foreach ($child in (Get-VdfEntries -Text $text -Start $entry.ContentStart -End $entry.ContentEnd)) {
                    if ($child.Kind -ne 'value') { continue }
                    if ([string]::Equals($child.Key, 'PersonaName', 'OrdinalIgnoreCase')) { $persona = $child.Value }
                    if ([string]::Equals($child.Key, 'AccountName', 'OrdinalIgnoreCase')) { $account = $child.Value }
                    if ([string]::Equals($child.Key, 'MostRecent', 'OrdinalIgnoreCase') -and $child.Value -eq '1') {
                        if ($rank -lt 2) { $rank = 2 }
                    }
                    if ([string]::Equals($child.Key, 'AutoLogin', 'OrdinalIgnoreCase') -and $child.Value -eq '1') {
                        if ($rank -lt 1) { $rank = 1 }
                    }
                    if ([string]::Equals($child.Key, 'Timestamp', 'OrdinalIgnoreCase')) {
                        [long]$parsedTs = 0
                        if ([long]::TryParse($child.Value, [ref]$parsedTs)) { $ts = $parsedTs }
                    }
                }

                $label = $persona
                if (-not $label) { $label = $account }
                if ($label) { $names[$accountId] = $label }
                $ranks[$accountId]      = $rank
                $timestamps[$accountId] = $ts
            }
        }
    } catch {
        if ($LoginReadFailed) { $LoginReadFailed.Value = $true }
        $names.Clear()
        $ranks.Clear()
        $timestamps.Clear()
    }

    $mostRecent = $null
    $bestRank   = 0
    $bestTs     = [long]::MinValue

    foreach ($dir in (Get-ChildItem -LiteralPath $userdata -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($dir.Name -eq '0' -or $dir.Name -notmatch '^[0-9]+$') { continue }
        $localConfig = Join-Path $dir.FullName 'config\localconfig.vdf'
        try {
            # PowerShell 5.1에서 대괄호가 있는 경로는 파일이 없어도 Get-Item이 예외 없이 끝날 수 있다.
            $configFile = [IO.FileInfo]::new($localConfig)
            if (-not $configFile.Exists) { continue }
            $lastWrite = $configFile.LastWriteTime
        } catch { continue }

        $label = $names[$dir.Name]
        if (-not $label) { $label = "계정 $($dir.Name)" }

        $rank = if ($ranks.ContainsKey($dir.Name)) { [int]$ranks[$dir.Name] } else { 0 }
        $ts   = if ($timestamps.ContainsKey($dir.Name)) { [long]$timestamps[$dir.Name] } else { [long]0 }
        if ($rank -gt $bestRank -or ($rank -gt 0 -and $rank -eq $bestRank -and $ts -gt $bestTs)) {
            $bestRank   = $rank
            $bestTs     = $ts
            $mostRecent = $dir.Name
        }

        $accounts += [pscustomobject]@{
            AccountId    = $dir.Name
            Label        = $label
            LocalConfig  = $localConfig
            IsMostRecent = $false
            LastWrite    = $lastWrite
        }
    }

    foreach ($acc in $accounts) {
        if ($acc.AccountId -eq $mostRecent) { $acc.IsMostRecent = $true }
    }

    return ($accounts | Sort-Object -Property @{ Expression = 'IsMostRecent'; Descending = $true }, @{ Expression = 'LastWrite'; Descending = $true })
}

# ---------------------------------------------------------------------------
# 실행 옵션 읽기 / 쓰기
# ---------------------------------------------------------------------------

function New-LaunchString {
    param([string]$GameDir)
    if ($GameDir -match '%command%') { throw '게임 경로에 Steam 실행 토큰 %command%가 포함되어 있습니다.' }
    '"' + [IO.Path]::Combine($GameDir, $script:ExeName) + '" %command%'
}

# 실행 옵션에 적힌 실행 파일 경로만 뽑아낸다.
# 따옴표가 빠진 채 저장돼 있으면 공백 앞까지만 잡히는데, 그게 바로 스팀이
# 실행하려다 실패하는 경로다. 따라서 "잘못 뽑히는 것"이 아니라 실제 동작을 재현하는 것이다.
function Get-LaunchOptionExePath {
    param([string]$Options)

    if (-not $Options) { return $null }

    $quoted = [regex]::Match($Options, '^\s*"([^"]+)"')
    if ($quoted.Success) { return $quoted.Groups[1].Value }

    $bare = [regex]::Match($Options, '^\s*(\S+)')
    if ($bare.Success) { return $bare.Groups[1].Value }

    return $null
}

function Get-LaunchEntry {
    param([string]$Text, $Block)
    $entries = @(Get-VdfEntries $Text $Block.ContentStart $Block.ContentEnd |
        Where-Object { [string]::Equals($_.Key, 'LaunchOptions', 'OrdinalIgnoreCase') })
    if ($entries.Count -gt 1) { throw 'VDF 키 중복: LaunchOptions' }
    if ($entries.Count -and $entries[0].Kind -ne 'value') { throw 'LaunchOptions 값 형식 오류' }
    if ($entries.Count) { return $entries[0] }
}

function Get-LaunchOptions {
    param([string]$LocalConfigPath, [string]$Text)

    if (-not $PSBoundParameters.ContainsKey('Text')) { $Text = (Read-LocalConfig $LocalConfigPath).Text }
    try { Assert-VdfDocument $Text } catch { return $null }
    $apps = Find-VdfBlock -Text $text -Path @('UserLocalConfigStore', 'Software', 'Valve', 'Steam', 'apps')
    if (-not $apps) { return $null }

    $block = Find-VdfBlock $Text @($script:AppId) $apps.ContentStart $apps.ContentEnd
    if ($block) {
        $entry = Get-LaunchEntry $Text $block
        if ($entry) { return $entry.Value }
    }

    return ''
}

# 편집할 앱 이외의 블록도 포함해 키/값의 짝, 따옴표, 중괄호를 확인한다.
function Assert-VdfDocument {
    param([string]$Text)
    $depth = 0
    $wantKey = $true
    $offset = 0
    for ($token = $script:VdfTokenPattern.Match($Text); $token.Success; $token = $token.NextMatch()) {
        $offset += $token.Length
        $first = $token.Value[0]
        if ([char]::IsWhiteSpace($first) -or $token.Value.StartsWith('//', 'Ordinal')) { continue }
        if ($first -eq '{') {
            if ($wantKey) { throw 'VDF 블록 앞에 키가 없습니다.' }
            $depth++
            $wantKey = $true
        } elseif ($first -eq '}') {
            if (-not $wantKey -or $depth -eq 0) { throw 'VDF 키/값 또는 중괄호가 맞지 않습니다.' }
            $depth--
        } else {
            $wantKey = -not $wantKey
        }
    }
    if ($offset -ne $Text.Length -or $depth -ne 0 -or -not $wantKey) {
        throw 'VDF 구조 또는 따옴표가 손상되었습니다. 원본 파일을 확인해 주세요.'
    }
}

function Read-LocalConfig {
    param([string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $head = [BitConverter]::ToString($bytes, 0, [Math]::Min(4, $bytes.Length))
    $offset = 0
    if ($head -like 'FF-FE-00-00*' -or $head -like '00-00-FE-FF*') { throw 'UTF-32 VDF는 지원하지 않습니다.' }
    if ($head -like 'FF-FE*' -or $head -like 'FE-FF*') {
        $encoding = [Text.UnicodeEncoding]::new(($bytes[0] -eq 0xFE), $true, $true)
        $offset = 2
    } else {
        $bom = $head -like 'EF-BB-BF*'
        $encoding = [Text.UTF8Encoding]::new($bom, $true)
        if ($bom) { $offset = 3 }
    }
    $value = $encoding.GetString($bytes, $offset, $bytes.Length - $offset)
    if ($value.Contains([char]0)) { throw '지원하지 않는 VDF 인코딩 또는 NUL 문자입니다.' }
    return [pscustomobject]@{ Text = $value; Encoding = $encoding; Bytes = $bytes }
}

function Set-LaunchOptionsText {
    param([string]$Text, [string]$NewValue)
    Assert-VdfDocument $Text

    $apps = Find-VdfBlock -Text $Text -Path @('UserLocalConfigStore', 'Software', 'Valve', 'Steam', 'apps')
    if (-not $apps) { throw 'localconfig.vdf 안에서 apps 섹션을 찾지 못했습니다. Steam을 한 번 실행한 뒤 다시 시도해 주세요.' }

    $appBlock = Find-VdfBlock $Text @($script:AppId) $apps.ContentStart $apps.ContentEnd

    $encoded = ConvertTo-VdfString -Value $NewValue
    $newline = if ($Text.Contains("`n") -and -not $Text.Contains("`r`n")) { "`n" } else { "`r`n" }

    if ($null -eq $appBlock) {
        $insert = $newline + ("`t" * 5) + '"' + $script:AppId + '"' +
                  $newline + ("`t" * 5) + '{' +
                  $newline + ("`t" * 6) + '"LaunchOptions"' + "`t`t" + $encoded +
                  $newline + ("`t" * 5) + '}'
        return $Text.Insert($apps.ContentStart, $insert)
    }

    $launchEntry = Get-LaunchEntry $Text $appBlock

    if ($launchEntry) {
        return $Text.Substring(0, $launchEntry.ValueStart) + $encoded + $Text.Substring($launchEntry.ValueEnd)
    }

    $insert = $newline + ("`t" * 6) + '"LaunchOptions"' + "`t`t" + $encoded
    return $Text.Insert($appBlock.ContentStart, $insert)
}

# 도우미가 기록하는 선두 실행 파일과 독립된 %command%만 래퍼로 인정한다.
function Get-SteamFixWrapper {
    param([string]$Options)
    $match = [regex]::Match($Options, '^\s*(?:"(?<exe>[^"]+)"|(?<exe>[^\s"]+))\s+%command%(?:\s|$)', 'IgnoreCase')
    if (-not $match.Success) { return }
    $exe = $match.Groups['exe'].Value
    if ($exe -notmatch '^(?:[A-Z]:[\\/]|[\\/]{2})' -or
        -not [string]::Equals(($exe -split '[\\/]')[-1], $script:ExeName, 'OrdinalIgnoreCase')) { return }
    return [pscustomobject]@{ Exe = $exe; Arguments = $Options.Substring($match.Length) }
}

function Get-ApplyRecoveryAction {
    param([string]$Existing, [string]$TargetExe)
    $wrapper = Get-SteamFixWrapper $Existing
    if ($wrapper) {
        try {
            if (-not [string]::Equals([IO.Path]::GetFullPath($wrapper.Exe), [IO.Path]::GetFullPath($TargetExe), 'OrdinalIgnoreCase')) { return '경로 변경' }
        } catch { return '경로 변경' }
    }
    return '설정 적용'
}

function Merge-LaunchOptions {
    param([string]$Existing, [string]$SteamFixPart)
    $wrapper = Get-SteamFixWrapper $Existing
    $arguments = $Existing
    if ($wrapper) {
        $arguments = $wrapper.Arguments
        $targetWrapper = Get-SteamFixWrapper $SteamFixPart
        $target = if ($targetWrapper) { $targetWrapper.Exe } else { $null }
        if ((Get-ApplyRecoveryAction $Existing $target) -eq '경로 변경') {
            $markers = @(Get-RecoveryFiles -Options $Existing -GameDir (Get-SafeDirectoryName $target))
            if ($markers.Count) {
                throw (Get-RecoveryBlockMessage -RecoveryFiles $markers -Action '경로 변경')
            }
        }
    }
    return Join-LaunchArguments $SteamFixPart $arguments
}

function Join-LaunchArguments {
    param([string]$SteamFixPart, [string]$Arguments)
    if ($Arguments -match '%command%') { throw '기존 실행 옵션에 별도의 %command% 호출이 있어 자동으로 병합할 수 없습니다. Steam 속성에서 기존 호출을 확인하세요.' }
    if ($Arguments.Length) { return $SteamFixPart + ' ' + $Arguments }
    return $SteamFixPart
}

function Remove-SteamFixFromOptions {
    param([string]$Existing)
    $wrapper = Get-SteamFixWrapper $Existing
    if (-not $wrapper) { return $Existing }
    if (Get-SteamFixWrapper $wrapper.Arguments) {
        throw 'steamfix.exe 호출이 여러 개 있습니다. Steam 속성에서 각 실행 경로와 복구 파일을 먼저 확인해 주세요.'
    }
    return $wrapper.Arguments
}

# 실행 후에도 폴더가 정션으로 바뀔 수 있으므로 파일 작업 직전에 상위 경로부터 검사한다.
function Assert-SafeStatePath {
    param([string]$Path)
    $parts = [Collections.Generic.Stack[string]]::new()
    for ($part = [IO.DirectoryInfo]::new($Path); $part; $part = $part.Parent) {
        $parts.Push($part.FullName)
    }
    foreach ($name in $parts) {
        try { $attributes = [IO.File]::GetAttributes($name) }
        catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { return }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "재분석 지점(심볼릭 링크/정션)은 도우미 저장 경로로 사용할 수 없습니다: $name"
        }
    }
}

function Initialize-StateDirectory {
    Assert-SafeStatePath $script:StateDir
    [void][IO.Directory]::CreateDirectory($script:StateDir)
    Assert-SafeStatePath $script:StateDir
}

function Remove-StateTempFile {
    param([string]$Path)
    try {
        Assert-SafeStatePath $Path
        [IO.File]::Delete($Path)
    } catch { Write-Warning "임시 파일 정리 실패: $Path" }
}

# 직접 보관한 사본이나 예전 형식은 자동으로 정리하지 않는다.
function Get-ManagedBackups {
    param([string]$Dir)
    Get-ChildItem -LiteralPath $Dir -Filter 'localconfig-*.vdf.bak' -File -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Name -cmatch '^localconfig-[0-9]+-[0-9]{8}-[0-9]{6}-[0-9a-f]{32}\.vdf\.bak\z' -and
            -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)
        }
}

function Remove-OldBackup {
    param([string]$Dir, [int]$Keep = 20, [string]$ProtectedPath)

    Assert-SafeStatePath $Dir
    if (-not (Test-Path -LiteralPath $Dir)) { return 0 }
    # 시스템 시계가 과거로 조정됐어도 방금 만든 백업을 가장 먼저 보관한다.
    # 같은 폴더도 8.3 경로와 긴 경로로 다르게 표시될 수 있다.
    $protectedName = [IO.Path]::GetFileName($ProtectedPath)
    $files = @(Get-ManagedBackups -Dir $Dir |
               Sort-Object { [string]::Equals($_.Name, $protectedName, 'OrdinalIgnoreCase') }, LastWriteTimeUtc -Descending)
    $old = @($files | Select-Object -Skip $Keep)
    $removed = 0
    foreach ($f in $old) {
        Assert-SafeStatePath $f.FullName
        try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $removed++ } catch { }
    }
    return $removed
}

function Move-LocalConfigBackup {
    param([string]$SourcePath, [string]$DestinationPath)
    Assert-SafeStatePath $SourcePath
    Assert-SafeStatePath $DestinationPath
    [IO.File]::Move($SourcePath, $DestinationPath)
}

# 백업을 읽는 동안부터 교체 직전 원본을 지울 때까지 백업의 수정과 삭제를 막는다.
function Remove-VerifiedRecovery {
    param([string]$BackupPath, [string]$DisplacedPath, [byte[]]$OriginalBytes)
    Assert-SafeStatePath $BackupPath
    if (-not [IO.File]::Exists($BackupPath)) { throw '변경 전 백업을 찾을 수 없습니다.' }
    $reader = [IO.BinaryReader]::new([IO.File]::Open($BackupPath, 'Open', 'Read', [IO.FileShare]::Read))
    try {
        $bytesEqual = [Collections.StructuralComparisons]::StructuralEqualityComparer
        if ($reader.BaseStream.Length -ne $OriginalBytes.Length -or
            -not $bytesEqual.Equals($OriginalBytes, $reader.ReadBytes($OriginalBytes.Length))) {
            throw '변경 전 백업이 원본과 일치하지 않습니다.'
        }
        # 백업이 확인된 뒤 .recovery 자체가 잠긴 경우에는 저장 성공을 유지한다.
        try { [IO.File]::Delete($DisplacedPath) } catch { }
    } finally { $reader.Dispose() }
}

function Save-LocalConfig {
    param([string]$Path, [string]$Text, [ValidatePattern('^[0-9]+$')][string]$AccountId,
          [Parameter(Mandatory)][string]$ExpectedText, [byte[]]$ExpectedBytes)

    $Path = [IO.Path]::GetFullPath($Path)
    $dir = [IO.Path]::GetDirectoryName($Path)
    $id = [guid]::NewGuid().ToString('N')
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backupBase = Join-Path $script:StateDir "localconfig-$AccountId-$stamp-$id"
    $backup = "$backupBase.vdf.bak"
    $recovery = "$backupBase.conflict.bak"
    $temp = Join-Path $dir ("localconfig-$id.tmp")
    # 교체와 동시에 그 순간의 원본을 같은 볼륨에 보관한다.
    $displaced = Join-Path $dir ("localconfig-$AccountId-$id.recovery")
    $pending = "$backupBase.pending"
    $pendingCreated = $false
    $guard = [IO.File]::Open($Path, 'Open', 'Read', ([IO.FileShare]::Read -bor [IO.FileShare]::Delete))
    try {
        $original = Read-LocalConfig $Path
        $bytesEqual = [Collections.StructuralComparisons]::StructuralEqualityComparer
        if (-not [string]::Equals($original.Text, $ExpectedText, 'Ordinal') -or
            ($null -ne $ExpectedBytes -and -not $bytesEqual.Equals($original.Bytes, $ExpectedBytes))) {
            throw '확인 후 Steam 설정이 변경되었습니다. 다시 시도해 주세요.'
        }
        if ([string]::Equals($original.Text, $Text, 'Ordinal')) {
            return [pscustomobject]@{ Changed = $false; Path = $null; Removed = 0 }
        }

        # 보관 폴더 쓰기가 실패하면 원본을 교체하기 전에 중단한다.
        Initialize-StateDirectory
        $stream = [IO.File]::Open($pending, 'CreateNew', 'Write', 'None')
        $pendingCreated = $true
        try { $stream.Write($original.Bytes, 0, $original.Bytes.Length) }
        finally { $stream.Dispose() }
        [IO.File]::WriteAllText($temp, $Text, $original.Encoding)
        try {
            [IO.File]::Replace($temp, $Path, $displaced)
            $guard.Dispose()
            $guard = $null
            if (-not $bytesEqual.Equals($original.Bytes, [IO.File]::ReadAllBytes($displaced))) {
                throw '저장 순간에 다른 편집기의 변경과 충돌했습니다.'
            }
            # 저장 결과를 확인하기 전에는 자동 정리 대상 이름으로 바꾸지 않는다.
            Move-LocalConfigBackup -SourcePath $pending -DestinationPath $recovery
            $pendingCreated = $false
            if (-not [IO.File]::Exists($recovery)) { throw '변경 전 백업을 찾을 수 없습니다.' }
        } catch {
            if ([IO.File]::Exists($displaced)) {
                $conflict = [IO.IOException]::new(("{0}{1}교체 직전 파일을 보존했습니다: {2}{1}현재 설정과 이 파일을 비교해 필요한 변경을 복구하세요." -f $_.Exception.Message, [Environment]::NewLine, $displaced))
                $conflict.Data['RecoveryPath'] = $displaced
                throw $conflict
            }
            throw
        }
    }
    finally {
        if ($guard) { $guard.Dispose() }
        Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
        if ($pendingCreated) { Remove-StateTempFile $pending }
    }

    # 원자적 교체 직후에도 Steam이나 외부 편집기가 다시 쓸 수 있다. 재시도하면 그 변경이 사라진다.
    try {
        $current = Read-LocalConfig $Path
        if (-not [string]::Equals($current.Text, $Text, 'Ordinal') -or
            $current.Encoding.CodePage -ne $original.Encoding.CodePage -or
            $current.Encoding.GetPreamble().Length -ne $original.Encoding.GetPreamble().Length) {
            throw '다른 프로그램이 파일을 변경했습니다.'
        }
        Assert-SafeStatePath $recovery
        Assert-SafeStatePath $backup
        [IO.File]::Move($recovery, $backup)
        $recovery = $null
        $removed = Remove-OldBackup -Dir $script:StateDir -Keep $script:BackupKeep -ProtectedPath $backup
        Remove-VerifiedRecovery $backup $displaced $original.Bytes
    } catch {
        # 일반 백업 확정 전 충돌이면 .conflict.bak도 같은 기준으로 확인한다.
        if ($recovery) {
            try { Remove-VerifiedRecovery $recovery $displaced $original.Bytes }
            catch { $recovery = $null }
        }
        if (-not $recovery) { $recovery = $displaced }
        $errorMessage = "저장 직후 설정을 확인하지 못했습니다. $($_.Exception.Message)`n현재 파일을 다시 덮어쓰지 않았습니다. 변경 전 백업과 비교해 주세요.`n$recovery"
        $conflict = [IO.IOException]::new($errorMessage, $_.Exception)
        $conflict.Data['RecoveryPath'] = $recovery
        throw $conflict
    }
    return [pscustomobject]@{ Changed = $true; Path = $backup; Removed = $removed }
}

# 브라우저가 오류 페이지를 steamfix.exe 라는 이름으로 저장해 버리는 경우가 있다.
# PE 실행 파일은 반드시 'MZ' 로 시작하므로 그것만 확인한다.
function Test-IsExecutable {
    param([string]$Path)
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            $head = New-Object byte[] 2
            $read = $stream.Read($head, 0, 2)
            return ($read -eq 2 -and $head[0] -eq 0x4D -and $head[1] -eq 0x5A)
        }
        finally { $stream.Dispose() }
    }
    catch { return $false }
}

# 문제가 생긴 PC 를 직접 볼 수 없을 때, 원인을 가르는 항목을 한 번에 모아준다.
# 화면 캡처보다 정확하고, 주고받는 횟수를 줄인다.
function Get-OverlayDllAclStatus {
    param([string]$Path)
    try {
        if ([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::Directory) { return '없음' }
        $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
        if (@($acl.Access | Where-Object AccessControlType -eq Deny).Count) { return '있음 — Deny 규칙 감지' }
        return '있음 — Deny 규칙 없음'
    } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { return '없음' }
    catch { return '조회 불가(권한 제한 의심)' }
}

function Get-LogTailSummary {
    param([string]$Path)
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding UTF8 -Tail 10 -Force -ErrorAction Stop)) {
        $line
        if ($line -match '\bfinal exit status:\s*(\d+)\b') {
            $code = 0
            if ([int]::TryParse($Matches[1], [ref]$code) -and $code -ne 0) {
                Get-ExitCodeNote $code
                $hint = Get-ExitCodeHint $code
                if ($hint) { $hint }
            }
        }
    }
}

function Get-DiagnosticReport {
    param([string]$SteamPath, [string]$GameDir, $Accounts, [string]$SelectedAccountId, [ref]$FileCheckDir)
    if ($FileCheckDir) { $FileCheckDir.Value = $GameDir }

    $out = New-Object System.Collections.Generic.List[string]
    $add = { param([string]$line) $out.Add($line) }

    & $add '=== D2SteamFix 설치 도우미 진단 정보 ==='
    & $add ('작성 시각 : {0}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    & $add ('Windows   : {0}' -f [System.Environment]::OSVersion.Version)
    & $add ('PowerShell: {0}' -f $PSVersionTable.PSVersion)
    & $add ''

    & $add '[백신]'
    $avList = Get-InstalledAntivirus
    if ($avList.Count -gt 0) {
        foreach ($av in $avList) { & $add ('  {0} (실시간 감시 {1})' -f $av.Name, $(if ($av.RealTime) { '켜짐' } else { '꺼짐' })) }
    }
    else { & $add '  조회하지 못함' }
    & $add ''

    & $add '[Steam]'
    if ($SteamPath) {
        & $add ('설치 폴더 : {0}' -f $SteamPath)
        foreach ($name in @('GameOverlayRenderer.dll','GameOverlayRenderer64.dll')) {
            & $add ('{0} : {1}' -f $name, (Get-OverlayDllAclStatus (Join-Path $SteamPath $name)))
        }
        & $add '라이브러리:'
        foreach ($lib in (Get-SteamLibraries -SteamPath $SteamPath)) { & $add ('  - {0}' -f $lib) }
    }
    else { & $add '설치 폴더 : 찾지 못함' }
    & $add ''

    & $add '[게임 폴더]'
    if ($GameDir) {
        & $add ('경로          : {0}' -f $GameDir)
        & $add ('destiny2.exe  : {0}' -f $(if (Test-GameFilesPresent -GameDir $GameDir) { '있음' } else { '없음  <-- 빈 폴더를 잡았을 수 있음' }))
        & $add ('쓰기 권한     : {0}' -f $(if (Test-FolderWritable -Path $GameDir) { '있음' } else { '없음 (로그 생성 권한 확인 필요)' }))

        $exe = Join-Path $GameDir $script:ExeName
        $fi = [IO.FileInfo]::new($exe)
        if ($fi.Exists) {
            & $add ('steamfix.exe  : 있음 ({0:N0} bytes, {1}, 실행파일={2})' -f $fi.Length, $fi.LastWriteTime, (Test-IsExecutable -Path $exe))
            & $add ('  다운로드 출처 표시: {0}' -f $(if (Test-DownloadMarker -Path $exe) { '있음 (실행 차단 여부는 알 수 없음)' } else { '없음' }))
        }
        else { & $add 'steamfix.exe  : 없음  <-- 게임 폴더에 넣어야 함' }

        $log = Join-Path $GameDir 'steamfix.log'
        $lf = [IO.FileInfo]::new($log)
        if ($lf.Exists) {
            & $add ('steamfix.log  : 있음 ({0:N0} bytes, {1})' -f $lf.Length, $lf.LastWriteTime)
        }
        else { & $add 'steamfix.log  : 없음' }

        $markers = @(Get-RecoveryFiles -GameDir $GameDir)
        if ($markers.Count) { foreach ($marker in $markers) { & $add "복구 파일 (삭제 금지): $marker" } }
        else { & $add 'steamfix.dat 및 복구 파일: 없음' }
    }
    else { & $add '경로          : 찾지 못함' }
    & $add ''

    & $add '[실행 옵션]'
    $accountLogFound = $false
    foreach ($acc in @($Accounts)) {
        if (-not $acc) { continue }
        $opt = $null
        try { $opt = Get-LaunchOptions -LocalConfigPath $acc.LocalConfig } catch { $opt = $null }
        & $add ('계정 {0} ({1})' -f $acc.AccountId, $acc.Label)
        if ($null -eq $opt)      { & $add '  읽기 실패' }
        elseif ($opt -eq '')     { & $add '  (비어 있음)' }
        else {
            & $add ('  원문        : {0}' -f $opt)
            $state = Get-ConfiguredSteamFix $opt
            if ($state) {
                $stateDir = Get-SafeDirectoryName $state.Exe
                if ($FileCheckDir -and $acc.AccountId -eq $SelectedAccountId -and $stateDir) {
                    $FileCheckDir.Value = $stateDir
                }
                & $add ('  계정 실행 파일: {0}' -f $state.Exe)
                foreach ($marker in (Get-RecoveryFiles -Options $opt)) { & $add "  계정 복구 파일 (삭제 금지): $marker" }
                & $add ('  파일 확인: {0}' -f $state.Message)
                & $add ('  계정 로그: {0} ({1})' -f $(if ($state.LogPath) { $state.LogPath } else { '(경로 확인 불가)' }), $(if ($state.HasLog) { '있음' } else { '없음' }))
                if ($state.HasLog) {
                    $accountLogFound = $true
                    & $add '  [계정 로그 마지막 10줄]'
                    try { foreach ($line in (Get-LogTailSummary $state.LogPath)) { & $add $line } }
                    catch { & $add '  (읽기 실패)' }
                }
            } elseif ($opt -match '%command%') {
                & $add ('  별도 실행 호출의 선두 항목: {0}' -f (Get-LaunchOptionExePath $opt))
            }
        }
    }
    & $add ''

    # 로그가 있으면 마지막 부분이 가장 중요한 단서다.
    if ($GameDir -and -not $accountLogFound) {
        $log = Join-Path $GameDir 'steamfix.log'
        if ([IO.File]::Exists($log)) {
            & $add '[탐지한 게임 폴더의 steamfix.log 마지막 10줄]'
            try {
                foreach ($line in (Get-LogTailSummary $log)) { & $add $line }
            }
            catch { & $add '(읽기 실패)' }
        }
    }

    & $add ''
    & $add '[실행 중 프로세스]'
    $running = @(Get-RunningDestinyFixProcesses)
    if (Test-SteamRunning) { $running += 'steam' }
    foreach ($name in @('steam','destiny2','destiny2launcher','steamfix')) {
        & $add ('{0}: {1}' -f $name, $(if ($running -contains $name) { '실행 중' } else { '종료됨' }))
    }
    return ($out -join [Environment]::NewLine)
}

# Zone.Identifier는 다운로드 출처를 나타낸다. 실행 차단 여부는 별도로 확인해야 한다.
function Test-DownloadMarker {
    param([string]$Path)

    if (-not $Path) { return $false }
    try {
        $zone = Get-Item -LiteralPath $Path -Stream 'Zone.Identifier' -Force -ErrorAction Stop
        return ($null -ne $zone)
    }
    catch { return $false }
}

# 어떤 백신이 깔려 있는지 알면 안내를 그 백신에 맞출 수 있다.
# 국내 백신은 윈도우 자체 백신과 대응 방법이 완전히 다르다.
function Get-InstalledAntivirus {
    $list = @()
    try {
        foreach ($av in (Get-CimInstance -Namespace 'root\SecurityCenter2' -ClassName AntiVirusProduct -ErrorAction Stop)) {
            $realtime = (($av.productState -band 0x1000) -ne 0)
            $list += [pscustomobject]@{ Name = $av.displayName; RealTime = $realtime }
        }
    }
    catch { }
    # 항목이 하나면 PowerShell 이 배열을 풀어버려서 호출부가 헷갈린다. 배열로 고정한다.
    return ,@($list)
}

# 원본 docs/EXIT_CODES.md 에 적힌 종료 코드의 뜻(2026-08-18 확인).
# 숫자만 보여 주면 백신이 막은 것인지, 게임이 이미 켜져 있는 것인지 구분할 수 없다.
$script:ExitCodeNotes = @{
    '0'  = '정상 종료'
    '10' = '올바르지 않은 실행 인자'
    '11' = '기록 파일을 만들지 못함'
    '12' = 'Destiny 2 · 스팀 앱 ID · 권한 확인 실패'
    '13' = '다른 SteamFix 나 Destiny 2 가 이미 실행 중'
    '14' = '스팀 설치나 렌더러 DLL 을 찾지 못함'
    '15' = '오버레이 렌더러가 이미 로드되어 있음'
    '16' = '렌더러 권한 보호 · 복구 실패'
    '17' = '데스티니 런처를 시작하지 못함'
    '19' = '예기치 않은 내부 오류'
}

# 사용자가 바로 손쓸 수 있는 코드에만 다음에 할 일을 붙인다.
$script:ExitCodeHints = @{
    '13' = '게임과 다른 SteamFix 를 모두 끄고 다시 눌러 주세요.'
    '14' = '스팀이 제대로 설치되어 있는지, 게임 폴더가 맞는지 확인해 주세요.'
    '16' = '스팀을 완전히 종료한 뒤 다시 시도해 주세요.'
    '17' = '스팀을 다시 실행한 뒤 시도해 주세요.'
}

function Get-ExitCodeNote {
    param($Code)
    if ($null -eq $Code) { return '종료 코드 없음' }
    $key  = [string][int]$Code
    $note = $script:ExitCodeNotes[$key]
    if (-not $note) { $note = '원본 문서에 적혀 있지 않은 코드' }
    return ('종료 코드 {0} — {1}' -f $key, $note)
}

function Get-ExitCodeHint {
    param($Code)
    if ($null -eq $Code) { return $null }
    return $script:ExitCodeHints[([string][int]$Code)]
}

# 파일이 존재하며 첫 두 바이트가 MZ인지 확인한다.
# v1.1.0부터 직접 실행은 복구 모드다. 진단에서 실행하거나 강제 종료하지 않는다.
function Test-SteamFixFile {
    param([string]$GameDir)
    $result = [pscustomobject]@{ Checked = $false; Blocked = $null; Note = $null; File = $null; IsDirectory = $false }
    if (-not $GameDir) { return $result }
    $result.Checked = $true
    $exe = [IO.Path]::Combine($GameDir, $script:ExeName)
    $result.File = [IO.FileInfo]::new($exe)
    if ([IO.Directory]::Exists($exe)) {
        $result.IsDirectory = $true
        $result.Blocked = 'steamfix.exe가 폴더입니다. 게임 폴더에 실행 파일을 직접 넣어 주세요.'
    }
    elseif (-not $result.File.Exists) {
        $result.Blocked = 'steamfix.exe 가 없습니다. 최신 공식 릴리스에서 받아 주세요.'
    }
    elseif (-not (Test-IsExecutable -Path $exe)) {
        $result.Blocked = '실행 파일 헤더를 읽을 수 없거나 MZ 형식이 아닙니다. 파일을 다시 확인해 주세요.'
    }
    else {
        $result.Note = '파일 헤더 확인 완료. 실행 가능 여부와 백신 차단 여부는 확인하지 않았습니다.'
    }
    return $result
}

# 선택한 계정의 실행 옵션에 지정된 파일과 같은 위치의 로그를 확인한다.
function Get-ConfiguredSteamFix {
    param([string]$Options)
    $wrapper = Get-SteamFixWrapper $Options
    if (-not $wrapper) { return }
    $dir = Get-SafeDirectoryName $wrapper.Exe
    $log = if ($dir) { [IO.Path]::Combine($dir, 'steamfix.log') } else { $null }
    $exists = try { [IO.File]::Exists($wrapper.Exe) } catch { $false }
    $header = $exists -and (Test-IsExecutable $wrapper.Exe)
    $message = if (-not $dir) { '실행 파일 경로가 올바르지 않습니다.' }
               elseif (-not $exists) { '실행 파일을 찾을 수 없습니다.' }
               elseif (-not $header) { 'MZ 헤더를 확인할 수 없습니다.' }
               else { 'MZ 헤더 확인' }
    $hasLog = if ($log) { try { [IO.File]::Exists($log) } catch { $false } } else { $false }
    return [pscustomobject]@{ Exe = $wrapper.Exe; Arguments = $wrapper.Arguments; ValidHeader = $header; Message = $message
        LogPath = $log; HasLog = $hasLog }
}

# 설정 경로와 현재 탐지 경로를 모두 확인한다. 복구 파일은 읽기만 한다.
function Get-RecoveryFiles {
    param([string]$GameDir, [string]$Options)
    $dirs = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $addDir = {
        param([string]$Dir)
        if ([string]::IsNullOrWhiteSpace($Dir)) { return }
        try { $full = [IO.Path]::GetFullPath($Dir) } catch { return }
        if ($seen.Add($full.TrimEnd('\', '/'))) { $dirs.Add($full) }
    }
    if ($GameDir) { & $addDir $GameDir }
    $wrapper = Get-SteamFixWrapper $Options
    if ($wrapper) {
        $exeDir = Get-SafeDirectoryName $wrapper.Exe
        if ($exeDir) { & $addDir $exeDir }
    }
    foreach ($dir in $dirs) {
        foreach ($name in @('steamfix.dat', 'steamfix.dat.tmp', 'steamfix.dat.old')) {
            $path = [IO.Path]::Combine($dir, $name)
            if (Test-Path -LiteralPath $path) { $path }
        }
    }
}

function Get-RunningDestinyFixProcesses {
    $names = New-Object System.Collections.Generic.List[string]
    $seen  = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($procName in @('destiny2', 'destiny2launcher', 'steamfix')) {
        if (@(Get-Process -Name $procName -ErrorAction SilentlyContinue).Count -gt 0) {
            if ($seen.Add($procName)) { $names.Add($procName) }
        }
    }
    return $names.ToArray()
}

function Get-RecoveryBlockMessage {
    param(
        [Parameter(Mandatory)][string[]]$RecoveryFiles,
        [string[]]$RunningProcesses,
        [ValidateSet('설정 제거','경로 변경','설정 적용','수동 복사')][string]$Action = '설정 제거'
    )
    if (-not $PSBoundParameters.ContainsKey('RunningProcesses')) {
        $RunningProcesses = @(Get-RunningDestinyFixProcesses)
    }
    $running = @($RunningProcesses | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $fileList = $RecoveryFiles -join "`n"

    if ($running.Count -gt 0) {
        $procList = $running -join ', '
        return ("권한 복구 파일이 남아 있어 작업을 멈췄습니다 ($Action).`n`n" +
            $fileList + "`n`n" +
            "현재 실행 중인 관련 프로세스: $procList`n`n" +
            "Destiny 2 를 정상 종료한 뒤 steamfix.exe 가 권한을 복구하고 steamfix.dat 를 정리할 때까지 몇 초 기다린 다음 다시 시도하세요.`n" +
            "복구 파일(steamfix.dat 등)을 직접 삭제하지 마세요.")
    }

    return ("권한 복구 파일이 남아 있어 작업을 멈췄습니다 ($Action).`n`n" +
        $fileList + "`n`n" +
        "현재 Destiny 2 및 steamfix.exe 가 실행 중이 아닙니다.`n" +
        "파일 탐색기에서 위 복구 파일이 있는 폴더로 이동해 steamfix.exe 를 직접 열어 복구가 끝날 때까지 기다린 뒤 다시 시도하세요.`n" +
        "(Win+R 등 다른 작업 폴더에서 실행하면 steamfix.log 권한 오류로 실패할 수 있으므로 반드시 해당 폴더에서 직접 여세요.)`n" +
        "복구는 Steam과 게임을 종료하고 오버레이 파일을 다시 받습니다. 창 내용을 확인한 뒤 진행하세요.`n" +
        "복구 파일(steamfix.dat 등)을 직접 삭제하지 마세요.")
}

function Test-SteamLockException {
    param([Exception]$Exception)
    $ex = $Exception
    while ($ex -is [System.Management.Automation.MethodInvocationException] -and $ex.InnerException) {
        $ex = $ex.InnerException
    }
    if ($null -eq $ex -or -not ($ex -is [System.IO.IOException])) { return $false }
    # ERROR_SHARING_VIOLATION (0x80070020) / ERROR_LOCK_VIOLATION (0x80070021)
    return ($ex.HResult -eq -2147024864 -or $ex.HResult -eq -2147024863)
}

function Test-SteamRunning {
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    return (@(Get-Process -Name 'steam' -ErrorAction SilentlyContinue | Where-Object SessionId -eq $session).Count -gt 0)
}

function Stop-SteamClient {
    param([string]$SteamPath, [scriptblock]$ShouldCancel)

    if ($ShouldCancel -and (& $ShouldCancel)) { return $false }
    if ([string]::IsNullOrWhiteSpace($SteamPath)) { return $false }
    $exe = Join-Path $SteamPath 'steam.exe'
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { return $false }
    if (Test-SteamRunning) {
        try { Start-Process -FilePath $exe -ArgumentList '-shutdown' | Out-Null }
        catch { return $false }
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $timedOut = $timer.Elapsed.TotalSeconds -ge 20
        $stopped = -not (Test-SteamRunning)
        # 마지막 대기 중에 게시된 창 닫기 요청도 종료 성공/시간 초과를 반환하기 전에 처리한다.
        [void][Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Windows.Threading.DispatcherPriority]::Background, [Action]{})
        if ($ShouldCancel -and (& $ShouldCancel)) { return $false }
        if ($stopped -or $timedOut) { return $stopped }
        Start-Sleep -Milliseconds 100
    }
}

function Get-Settings {
    try {
        Assert-SafeStatePath $script:SettingsPath
        if (-not [IO.File]::Exists($script:SettingsPath)) { return $null }
        $settings = [IO.File]::ReadAllText($script:SettingsPath) | ConvertFrom-Json
        if ($settings -isnot [pscustomobject] -or $settings.GameDir -isnot [string] -or
            $settings.GameDir -notmatch '^(?:[a-z]:[\\/]|[\\/]{2})' -or
            $settings.GameDir.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) { return $null }
        $settings.GameDir = [IO.Path]::GetFullPath($settings.GameDir)
        return $settings
    } catch { return $null }
}

function Save-Settings {
    param($Settings)
    $json = ($Settings | ConvertTo-Json) + [Environment]::NewLine
    Initialize-StateDirectory
    $temp = Join-Path $script:StateDir ('settings-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $stream = [IO.File]::Open($temp, 'CreateNew', 'Write', 'None')
    try {
        try {
            $writer = [IO.StreamWriter]::new($stream, [Text.Encoding]::UTF8)
            try { $writer.Write($json) } finally { $writer.Dispose() }
        } finally { $stream.Dispose() }
        # 직접 덮어쓰면 settings.json과 하드 링크로 연결된 외부 파일도 바뀐다.
        Assert-SafeStatePath $temp
        Assert-SafeStatePath $script:SettingsPath
        if ([IO.File]::Exists($script:SettingsPath)) {
            [IO.File]::Replace($temp, $script:SettingsPath, [Management.Automation.Language.NullString]::Value)
        } else {
            [IO.File]::Move($temp, $script:SettingsPath)
        }
    } catch {
        Remove-StateTempFile $temp
        throw
    }
}

# ---------------------------------------------------------------------------
# GUI
# ---------------------------------------------------------------------------

# 배치 파일이 powershell 을 띄우면 콘솔 창이 같이 뜬다. GUI 도구에서는 눈에
# 거슬리므로 창을 만들자마자 숨긴다. 배치 쪽에서 -WindowStyle Hidden 도 주지만
# 환경에 따라 먹지 않는 경우가 있어 여기서 한 번 더 확실히 처리한다.
function Hide-ConsoleWindow {
    if ($script:Packaged) { return }
    try {
        if (-not ('Native.ConsoleWindow' -as [type])) {
            Add-Type -Namespace Native -Name ConsoleWindow -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
'@ -ErrorAction Stop
        }
        $handle = [Native.ConsoleWindow]::GetConsoleWindow()
        if ($handle -ne [IntPtr]::Zero) { [void][Native.ConsoleWindow]::ShowWindow($handle, 0) }  # SW_HIDE
    }
    catch { }   # 숨기지 못해도 도구 자체는 정상 동작한다
}

# 두 번째 실행이 들어오면 새 창을 띄우지 않고 이미 떠 있는 창을 앞으로 가져온다.
# 창이 두 개 뜨면 양쪽이 같은 localconfig.vdf 를 건드릴 수 있어 위험하다.
function Show-ExistingWindow {
    param([string]$Title)

    try {
        if (-not ('Native.WindowFinder' -as [type])) {
            Add-Type -Namespace Native -Name WindowFinder -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr p);
public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
[DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr h);
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint id);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int n);
'@ -ErrorAction Stop
        }

        $script:FoundWindow = [IntPtr]::Zero
        $hosts = @('D2SteamFixHelper', 'powershell', 'pwsh', 'powershell_ise', [Diagnostics.Process]::GetCurrentProcess().ProcessName)
        $callback = [Native.WindowFinder+EnumWindowsProc] {
            param($handle, $lparam)
            if ([Native.WindowFinder]::IsWindowVisible($handle)) {
                $len = [Native.WindowFinder]::GetWindowTextLength($handle)
                if ($len -gt 0) {
                    $sb = New-Object System.Text.StringBuilder ($len + 1)
                    [void][Native.WindowFinder]::GetWindowText($handle, $sb, $sb.Capacity)
                    if ($sb.ToString() -eq $Title) {
                        [uint32]$ownerId = 0
                        [void][Native.WindowFinder]::GetWindowThreadProcessId($handle, [ref]$ownerId)
                        $ownerProcess = Get-Process -Id $ownerId -ErrorAction SilentlyContinue
                        if ($ownerProcess.ProcessName -in $hosts) {
                            $script:FoundWindow = $handle
                            return $false
                        }
                    }
                }
            }
            return $true
        }
        [void][Native.WindowFinder]::EnumWindows($callback, [IntPtr]::Zero)

        if ($script:FoundWindow -ne [IntPtr]::Zero) {
            if ([Native.WindowFinder]::IsIconic($script:FoundWindow)) {
                [void][Native.WindowFinder]::ShowWindow($script:FoundWindow, 9)   # SW_RESTORE
            }
            return [Native.WindowFinder]::SetForegroundWindow($script:FoundWindow)
        }
    }
    catch { }

    return $false
}

# ---------------------------------------------------------------------------
function Initialize-Wpf {
    Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
}

function New-AppWindowIcon {
    if ($script:WindowIcon) { return $script:WindowIcon }
    $stream = $null
    try {
        if ($script:Packaged) {
            $stream = [Reflection.Assembly]::GetEntryAssembly().GetManifestResourceStream('appIcon')
        } elseif ($PSScriptRoot) {
            $file = [IO.Path]::Combine($PSScriptRoot, '..\packaging\app.ico')
            if ([IO.File]::Exists($file)) { $stream = [IO.File]::OpenRead($file) }
        }
        if ($stream) {
            $decoder = [Windows.Media.Imaging.IconBitmapDecoder]::new($stream, 'PreservePixelFormat', 'OnLoad')
            # 원본 프레임을 유지하면 WPF가 창과 작업 표시줄에 맞는 크기를 선택한다.
            $script:WindowIcon = $decoder.Frames | Sort-Object PixelWidth -Descending | Select-Object -First 1
            $script:WindowIcon.Freeze()
            return $script:WindowIcon
        }
    } catch { $script:WindowIcon = $null }
    finally { if ($stream) { $stream.Dispose() } }

    # 아이콘 파일을 함께 복사하지 않은 소스 실행도 지원한다.
    $group = [Windows.Media.DrawingGroup]::new()
    $context = $group.Open()
    try {
        foreach ($layer in @(
            @('#273347','M16,0 L30,8 30,24 16,32 2,24 2,8 Z'),
            @('#131A25','M16,2 L28,9 28,23 16,30 4,23 4,9 Z'),
            @('#D9B15F','M16,4 L26,16 16,28 6,16 Z'),
            @('#131A25','M16,9 L22,16 16,23 10,16 Z'),
            @('#5EC8E5','M16,12 L19,16 16,20 13,16 Z')
        )) {
            $context.DrawGeometry([Windows.Media.Brush]$layer[0], $null, [Windows.Media.Geometry]::Parse($layer[1]))
        }
    }
    finally { $context.Close() }
    $image = [Windows.Media.DrawingImage]::new($group)
    $image.Freeze()
    $script:WindowIcon = $image
    return $image
}

function Get-ThemeResources {
@'
<Window.Resources>
  <Style TargetType="Window"><Setter Property="FontFamily" Value="Malgun Gothic"/></Style>
  <Style TargetType="Button">
    <Setter Property="Foreground" Value="#EEF3FA"/><Setter Property="Background" Value="#1B2636"/>
    <Setter Property="BorderBrush" Value="#36475D"/><Setter Property="Padding" Value="11,6"/><Setter Property="Margin" Value="0,2,6,2"/>
    <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
      <Border Name="Frame" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" Padding="{TemplateBinding Padding}" CornerRadius="4">
        <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="True"/>
      </Border><ControlTemplate.Triggers>
        <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Frame" Property="BorderBrush" Value="#5EC8E5"/></Trigger>
        <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Frame" Property="BorderBrush" Value="#EEF3FA"/></Trigger>
        <Trigger Property="IsPressed" Value="True"><Setter TargetName="Frame" Property="Opacity" Value="0.7"/></Trigger>
        <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Frame" Property="Opacity" Value="0.45"/></Trigger>
      </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
  </Style>
  <Style x:Key="Link" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
    <Setter Property="Foreground" Value="#5EC8E5"/><Setter Property="Background" Value="Transparent"/><Setter Property="BorderBrush" Value="Transparent"/><Setter Property="Padding" Value="1,3"/>
  </Style>
  <Style TargetType="TextBox"><Setter Property="Foreground" Value="#B7D7F0"/><Setter Property="Background" Value="#0D1118"/>
    <Setter Property="BorderBrush" Value="#273347"/><Setter Property="FontFamily" Value="Consolas, Malgun Gothic"/><Setter Property="Padding" Value="7,5"/>
    <Setter Property="IsReadOnly" Value="True"/></Style>
  <Style TargetType="ScrollBar"><Setter Property="Width" Value="10"/><Setter Property="Template"><Setter.Value>
    <ControlTemplate TargetType="ScrollBar"><Grid Background="#101620"><Track Name="PART_Track" Orientation="{TemplateBinding Orientation}" IsDirectionReversed="True">
      <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0"/></Track.DecreaseRepeatButton>
      <Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType="Thumb"><Border Background="#44536A" Margin="2" CornerRadius="3"/></ControlTemplate></Thumb.Template></Thumb></Track.Thumb>
      <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0"/></Track.IncreaseRepeatButton>
    </Track></Grid></ControlTemplate>
  </Setter.Value></Setter></Style>
  <Style TargetType="ComboBoxItem"><Setter Property="Foreground" Value="#EEF3FA"/><Setter Property="Background" Value="#131A25"/>
    <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
      <Border Name="Item" Background="{TemplateBinding Background}" Padding="8,6"><ContentPresenter/></Border>
      <ControlTemplate.Triggers><Trigger Property="IsSelected" Value="True"><Setter TargetName="Item" Property="Background" Value="#334053"/></Trigger>
      <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="Item" Property="Background" Value="#273347"/></Trigger></ControlTemplate.Triggers>
    </ControlTemplate></Setter.Value></Setter></Style>
  <Style TargetType="ComboBox"><Setter Property="Foreground" Value="#EEF3FA"/><Setter Property="Template"><Setter.Value>
    <ControlTemplate TargetType="ComboBox"><Grid Name="ComboRoot"><ToggleButton Name="DropToggle" ClickMode="Press" BorderBrush="#34465D" Focusable="False" IsChecked="{Binding IsDropDownOpen, RelativeSource={RelativeSource TemplatedParent}, Mode=TwoWay}">
      <ToggleButton.Template><ControlTemplate TargetType="ToggleButton"><Border Name="Box" Background="#101620" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="2"/>
      <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="#5EC8E5"/></Trigger></ControlTemplate.Triggers></ControlTemplate></ToggleButton.Template>
    </ToggleButton><TextBlock Name="SelectedAccount" Text="{Binding SelectedItem.Tag, RelativeSource={RelativeSource TemplatedParent}, TargetNullValue=계정 선택, FallbackValue=계정 선택}"
                              Margin="8,5,24,5" IsHitTestVisible="False" TextTrimming="CharacterEllipsis"/>
    <Path Data="M0,0 L8,0 4,4 Z" Fill="#5EC8E5" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,8,0" IsHitTestVisible="False"/>
    <Popup Name="PART_Popup" IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False">
      <Border Background="#131A25" BorderBrush="#34465D" BorderThickness="1" MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
        <ScrollViewer MaxHeight="240"><ItemsPresenter/></ScrollViewer>
      </Border></Popup>
      <Border Name="KeyboardFocus" BorderThickness="1" CornerRadius="2" IsHitTestVisible="False"/>
    </Grid><ControlTemplate.Triggers>
      <Trigger Property="IsEnabled" Value="False"><Setter TargetName="ComboRoot" Property="Opacity" Value="0.45"/></Trigger>
      <Trigger Property="IsKeyboardFocusWithin" Value="True"><Setter TargetName="KeyboardFocus" Property="BorderBrush" Value="#EEF3FA"/></Trigger>
    </ControlTemplate.Triggers></ControlTemplate>
  </Setter.Value></Setter></Style>
  <Style TargetType="Expander"><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Expander">
    <StackPanel><ToggleButton IsChecked="{Binding IsExpanded, RelativeSource={RelativeSource TemplatedParent}, Mode=TwoWay}" HorizontalAlignment="Left" Content="{TemplateBinding Header}" Foreground="#9AA7BD">
      <ToggleButton.Template><ControlTemplate TargetType="ToggleButton"><Border Name="Focus" BorderThickness="1" BorderBrush="Transparent" Padding="2,4"><DockPanel>
        <TextBlock Name="Arrow" Text="▸" Margin="0,0,5,0" Foreground="#5EC8E5"/><ContentPresenter/></DockPanel></Border><ControlTemplate.Triggers>
        <Trigger Property="IsChecked" Value="True"><Setter TargetName="Arrow" Property="Text" Value="▾"/></Trigger>
        <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Focus" Property="BorderBrush" Value="#5EC8E5"/></Trigger>
      </ControlTemplate.Triggers></ControlTemplate></ToggleButton.Template></ToggleButton>
      <ContentPresenter Name="DrawerBody" Visibility="Collapsed"/></StackPanel>
    <ControlTemplate.Triggers><Trigger Property="IsExpanded" Value="True"><Setter TargetName="DrawerBody" Property="Visibility" Value="Visible"/></Trigger></ControlTemplate.Triggers>
  </ControlTemplate></Setter.Value></Setter></Style>
  <Style x:Key="Card" TargetType="Border"><Setter Property="Background" Value="#131A25"/><Setter Property="BorderBrush" Value="#273347"/>
    <Setter Property="BorderThickness" Value="1"/><Setter Property="Padding" Value="14,10"/><Setter Property="Margin" Value="0,0,0,8"/><Setter Property="CornerRadius" Value="6"/></Style>
  <Style x:Key="Summary" TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/><Setter Property="VerticalAlignment" Value="Center"/>
    <Setter Property="Foreground" Value="#ADBDD1"/></Style>
  <Style x:Key="StepTitle" TargetType="TextBlock" BasedOn="{StaticResource Summary}">
    <Setter Property="Foreground" Value="#EEF3FA"/><Setter Property="FontSize" Value="15"/><Setter Property="FontWeight" Value="SemiBold"/>
  </Style>
  <Style x:Key="StepNumber" TargetType="TextBlock">
    <Setter Property="FontFamily" Value="Consolas"/><Setter Property="FontSize" Value="17"/><Setter Property="FontWeight" Value="Bold"/>
    <Setter Property="Foreground" Value="#9AA7BD"/><Setter Property="Margin" Value="0,6,14,0"/><Setter Property="VerticalAlignment" Value="Top"/>
  </Style>
</Window.Resources>
'@
}

function Get-MainWindowXaml {
@"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    Title="$script:WindowTitle" Width="800" SizeToContent="Height" Background="#0D1118" Foreground="#EEF3FA"
    FontFamily="Malgun Gothic" FontSize="13" UseLayoutRounding="True" TextOptions.TextFormattingMode="Display">
$(Get-ThemeResources)
<ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"><StackPanel>
  <Border Height="3"><Border.Background><LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
    <GradientStop Color="#D9B15F" Offset="0"/><GradientStop Color="#5EC8E5" Offset="0.6"/><GradientStop Color="#273347" Offset="1"/>
  </LinearGradientBrush></Border.Background></Border>
  <StackPanel Margin="18,15,18,10">
    <DockPanel Margin="0,0,0,14">
      <StackPanel Name="Brand" Orientation="Horizontal" VerticalAlignment="Center">
        <Image Name="Emblem" Width="40" Height="40" Margin="0,0,10,0"/>
        <StackPanel>
          <StackPanel Orientation="Horizontal">
            <TextBlock Text="D2SteamFix 도우미" FontSize="21" FontWeight="SemiBold"/>
            <Border Background="#2B2930" CornerRadius="3" Margin="8,0" Padding="6,2" VerticalAlignment="Center">
              <TextBlock Text="v$script:AppVersion" Foreground="#F1CC80" FontSize="11" FontFamily="Consolas"/>
            </Border>
          </StackPanel>
          <TextBlock Text="Destiny 2  /  Steam 실행 옵션" Foreground="#A7B6CC" FontSize="12" Margin="0,2,0,0"/>
        </StackPanel>
      </StackPanel>
      <WrapPanel Name="Toolbar" HorizontalAlignment="Right" VerticalAlignment="Center">
        <Button Name="btnRefresh" Content="다시 검사" ToolTip="설치 상태 다시 검사 (F5)"/>
        <Button Name="btnUpdate" Content="업데이트 확인"/>
        <Button Name="btnHelp" Content="사용법" ToolTip="사용법 보기 (F1)"/>
        <Button Name="btnDiag" Content="작동 안 될 때" Margin="0,2"/>
      </WrapPanel>
    </DockPanel>
    <Border Name="pnlStatus" Style="{StaticResource Card}" Padding="16,12">
      <DockPanel>
        <StackPanel Name="AccountPanel" DockPanel.Dock="Right" Width="228" Margin="16,0,0,0" VerticalAlignment="Center">
          <TextBlock Name="AccountLabel" Text="Steam 계정" FontSize="12" Foreground="#BECCE0" Margin="0,0,0,5"/>
          <ComboBox Name="cmbAccount" AutomationProperties.Name="설정을 적용할 Steam 계정"
                    ToolTip="{Binding SelectedItem.Content, RelativeSource={RelativeSource Self}}" MinHeight="30"/>
        </StackPanel>
        <TextBlock Name="Diamond" Text="◆" FontSize="18" Foreground="#D9B15F" VerticalAlignment="Center" Margin="0,0,12,0"/>
        <StackPanel VerticalAlignment="Center">
          <TextBlock Name="lblStatus" FontSize="17" FontWeight="SemiBold" TextWrapping="Wrap" AutomationProperties.LiveSetting="Polite"/>
          <TextBlock Name="lblStatusSub" Style="{StaticResource Summary}" Margin="0,5,0,0" MaxHeight="60" TextTrimming="CharacterEllipsis"
                     ToolTip="{Binding Text, RelativeSource={RelativeSource Self}}"/>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border Name="Banner" Style="{StaticResource Card}" Visibility="Collapsed">
      <StackPanel><TextBlock Name="BannerText" TextWrapping="Wrap" Margin="0,0,0,6"/><WrapPanel Name="BannerActions"/></StackPanel>
    </Border>
    <Border Name="UpdateBar" Style="{StaticResource Card}" BorderBrush="#5EC8E5" Visibility="Collapsed">
      <DockPanel>
        <WrapPanel DockPanel.Dock="Right"><Button Name="btnRelease" Content="릴리스 페이지 열기"/><Button Name="btnDismiss" Content="닫기"/></WrapPanel>
        <TextBlock Name="UpdateText" Style="{StaticResource Summary}" Foreground="#5EC8E5"/>
      </DockPanel>
    </Border>
    <Border Name="Card1" Style="{StaticResource Card}">
      <DockPanel>
        <TextBlock Name="Number1" Text="01" Style="{StaticResource StepNumber}"/>
        <StackPanel>
          <DockPanel>
            <Button DockPanel.Dock="Right" Name="btnPick" Content="게임 폴더 직접 지정" Margin="6,2,0,2"/>
            <TextBlock Name="Step1" Text="게임 설치 위치" Style="{StaticResource StepTitle}"/>
          </DockPanel>
          <TextBlock Name="lblGame" Style="{StaticResource Summary}" FontFamily="Consolas, Malgun Gothic" Margin="0,2,0,2"/>
          <TextBlock Name="lblSteam" Style="{StaticResource Summary}" FontFamily="Consolas, Malgun Gothic"/>
          <TextBlock Name="lblWarn" Foreground="#F1CC80" TextWrapping="Wrap" Margin="0,4,0,0"/>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border Name="Card2" Style="{StaticResource Card}">
      <DockPanel>
        <TextBlock Name="Number2" Text="02" Style="{StaticResource StepNumber}"/>
        <StackPanel>
          <DockPanel>
            <WrapPanel Name="FileTools" DockPanel.Dock="Right">
              <Button Name="btnOpenFolder" Content="게임 폴더 열기"/>
              <Button Name="btnDefender" Content="백신에 잡힐 때" Margin="0,2"/>
            </WrapPanel>
            <TextBlock Name="Step2" Text="steamfix.exe 준비" Style="{StaticResource StepTitle}"/>
          </DockPanel>
          <TextBlock Name="lblExe" Style="{StaticResource Summary}" Margin="0,2,0,2"/>
          <WrapPanel Name="DownloadActions" Margin="0,6,0,0">
            <Button Name="btnDownload" Content="다운로드 안내 열기"/><Button Name="btnCopyUrl" Content="다운로드 주소 복사"/>
          </WrapPanel>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border Name="Card3" Style="{StaticResource Card}">
      <DockPanel>
        <TextBlock Name="Number3" Text="03" Style="{StaticResource StepNumber}"/>
        <StackPanel>
          <TextBlock Name="Step3" Text="Steam 실행 옵션" Style="{StaticResource StepTitle}" Margin="0,4,0,7"/>
          <StackPanel Name="ApplyDetails">
            <TextBox Name="txtLaunch" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" MaxHeight="85"
                     Margin="0,2,0,8" Padding="9,7" AutomationProperties.Name="실행 옵션 미리보기"/>
            <DockPanel>
              <Button DockPanel.Dock="Right" Name="btnRemove" Content="설정 되돌리기" VerticalAlignment="Center" Foreground="#FFA8A5" Background="#251E29" BorderBrush="#553640" Margin="0,2"/>
              <WrapPanel><Button Name="btnApply" Content="자동으로 설정하기" FontWeight="SemiBold"/>
                <Button Name="btnCopy" Content="복사해서 직접 넣기"/></WrapPanel>
            </DockPanel>
            <DockPanel Margin="0,6,0,0">
              <Button Name="btnBackupDir" DockPanel.Dock="Right" Content="백업 폴더 열기 →" Style="{StaticResource Link}" Margin="6,0,0,0"/>
              <TextBlock Name="lblBackupPath" Style="{StaticResource Summary}" FontSize="12"/>
            </DockPanel>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>
    <Expander Name="LogDrawer" Foreground="#ADBDD1" Header="작업 로그 보기 (0줄)" IsExpanded="False">
      <TextBox Name="txtLog" AutomationProperties.Name="작업 로그" Height="120" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"/>
    </Expander>
    <DockPanel Margin="0,6,0,0">
      <TextBlock DockPanel.Dock="Right" Text="만든이 · SDS" Foreground="#9AA7BD" FontSize="12" VerticalAlignment="Center"/>
      <Button Name="lblFooter" HorizontalAlignment="Left" Style="{StaticResource Link}" FontSize="12" Content="원본 D2SteamFix (GPL-2.0)  ↗" ToolTip="$script:RepoUrl"/>
    </DockPanel>
  </StackPanel>
</StackPanel></ScrollViewer></Window>
"@
}

function Get-HelperDialogXaml {
@"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
 Background="#0D1118" Foreground="#EEF3FA" FontFamily="Malgun Gothic" WindowStartupLocation="CenterScreen" SizeToContent="Height" Width="540">
$(Get-ThemeResources)
<Grid Margin="16"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
<StackPanel>
<TextBlock Name="Heading" FontWeight="SemiBold" FontSize="18" TextWrapping="Wrap" Margin="0,0,0,10"/>
<TextBlock Name="PrivacyHint" Visibility="Collapsed" TextWrapping="Wrap" Foreground="#D9B15F" Margin="0,0,0,10"
 Text="공유 전 계정 이름·ID, 경로, 실행 인수와 로그의 개인 정보를 지우세요. 이 창의 사본만 수정됩니다."/>
</StackPanel>
<TextBox Grid.Row="1" Name="BodyBox" TextWrapping="Wrap" FontFamily="Malgun Gothic" VerticalScrollBarVisibility="Auto"
 IsReadOnly="True" AutomationProperties.LabeledBy="{Binding ElementName=Heading}"/>
<TextBlock Grid.Row="2" Name="Feedback" TextWrapping="Wrap" Margin="0,5"/>
<WrapPanel Grid.Row="3" HorizontalAlignment="Right"><Button Name="Check" Content="파일 확인" Visibility="Collapsed"/>
<Button Name="Copy" Visibility="Collapsed"/><Button Name="Accept" Content="계속" Visibility="Collapsed"/>
<Button Name="CloseDialog" Content="닫기" IsCancel="True"/></WrapPanel></Grid></Window>
"@
}

function Show-WpfDialog {
    param([Windows.Window]$Window)
    return $Window.ShowDialog()
}

function Set-DialogClipboardText {
    param([string]$Text)
    [Windows.Clipboard]::SetText($Text)
}

function Show-HelperDialog {
    param($Owner, [string]$Title, [string]$Body, [string]$Tone = '#5EC8E5',
          [string]$CopyLabel, [string]$CopyText, [switch]$Confirm, [switch]$Diagnostic, [string]$GameDir)
    $dialog = [Windows.Markup.XamlReader]::Parse((Get-HelperDialogXaml))
    $dialog.Title = $Title
    $dialog.Icon = New-AppWindowIcon
    $dialog.MaxHeight = [Windows.SystemParameters]::WorkArea.Height - 24
    if (-not $Diagnostic -and $Body.Length -gt 500) {
        $dialog.Width = 690
        $dialog.MaxHeight = [Math]::Min(680.0, $dialog.MaxHeight)
    }
    $dialog.MaxWidth = [Windows.SystemParameters]::WorkArea.Width - 16
    $dialog.MinWidth = [Math]::Min(320.0, $dialog.MaxWidth)
    if ($Owner -and $Owner.IsVisible) { $dialog.Owner = $Owner; $dialog.WindowStartupLocation = 'CenterOwner' }
    $heading = $dialog.FindName('Heading')
    $heading.Text = "◆  $Title"
    $heading.Foreground = $Tone
    $bodyBox = $dialog.FindName('BodyBox')
    $bodyBox.Text = $Body
    $feedback = $dialog.FindName('Feedback')
    $close = $dialog.FindName('CloseDialog')
    $close.Add_Click({ $dialog.Close() })
    if ($Confirm) {
        $accept = $dialog.FindName('Accept')
        $accept.Visibility = 'Visible'
        $accept.Background = '#D9B15F'
        $accept.Foreground = '#0D1118'
        $accept.Add_Click({ $dialog.DialogResult = $true })
        $close.Content = '취소'
    }
    else {
        $close.Background = '#D9B15F'
        $close.Foreground = '#0D1118'
    }
    if ($CopyLabel) {
        $copy = $dialog.FindName('Copy')
        $copy.Visibility = 'Visible'
        $copy.Content = $CopyLabel
        $copy.Add_Click({
            try {
                $value = if ($Diagnostic) { $bodyBox.Text } else { $CopyText }
                if ([string]::IsNullOrWhiteSpace($value)) {
                    $feedback.Foreground = '#D9B15F'
                    $feedback.Text = '복사할 내용이 없습니다.'
                    return
                }
                Set-DialogClipboardText $value
                $feedback.Foreground = '#3DD598'
                $feedback.Text = '복사했습니다.'
            } catch { $feedback.Foreground = '#EF5350'; $feedback.Text = '복사하지 못했습니다. 글자를 직접 선택해 복사하세요.' }
        })
    }
    if ($Diagnostic) {
        $dialog.SizeToContent = 'Manual'
        $dialog.MinWidth = [Math]::Min(420.0, $dialog.MaxWidth)
        $dialog.MinHeight = [Math]::Min(380.0, $dialog.MaxHeight)
        $dialog.Width = 740
        $dialog.Height = 560
        $bodyBox.FontFamily = 'Consolas, Malgun Gothic'
        $bodyBox.IsReadOnly = $false
        $bodyBox.AcceptsReturn = $true
        $bodyBox.Add_TextChanged({ $feedback.Text = '' })
        $dialog.FindName('PrivacyHint').Visibility = 'Visible'
        $check = $dialog.FindName('Check')
        $check.Visibility = 'Visible'
        if ($GameDir) { $check.ToolTip = $GameDir }
        $check.Add_Click({
            try {
                $res = Test-SteamFixFile -GameDir $GameDir
                $note = if ($res.Blocked) { $res.Blocked } elseif ($res.Checked) { $res.Note } else { '게임 폴더를 먼저 지정해 주세요.' }
                # 사용자가 지운 경로를 복사할 내용에 다시 넣지 않는다.
                $bodyBox.AppendText([Environment]::NewLine + "[파일 확인] $note")
                $bodyBox.ScrollToEnd()
                $feedback.Foreground = if ($res.Checked -and -not $res.Blocked) { '#3DD598' } else { '#EF5350' }
                $feedback.Text = $note
            } catch { $feedback.Foreground = '#EF5350'; $feedback.Text = "확인 실패: $($_.Exception.Message)" }
        })
    }
    return ((Show-WpfDialog $dialog) -eq $true)
}

function Show-Note {
    param([string]$Text, [string]$Title = '알림', [string]$Icon = 'Information')
    $tone = if ($Icon -eq 'Warning') { '#D9B15F' } else { '#5EC8E5' }
    [void](Show-HelperDialog -Owner $form -Title $Title -Body $Text -Tone $tone)
}

function Confirm-Action {
    param([string]$Text, [string]$Title, [string]$Icon = 'Question')
    return Show-HelperDialog -Owner $form -Title $Title -Body $Text -Tone '#D9B15F' -Confirm
}

function Show-Failure {
    param([string]$Text, [string]$Detail, [string]$Title = '오류')
    $body = ($Text,$Detail -ne '') -join [Environment]::NewLine
    [void](Show-HelperDialog -Owner $form -Title $Title -Body $body -Tone '#EF5350' -CopyLabel '오류 복사' -CopyText $body)
}

function Show-TextDialog {
    param($Owner, [string]$Title, [string]$Body, [string]$CopyLabel, [string]$CopyText)
    [void](Show-HelperDialog -Owner $Owner -Title $Title -Body $Body -CopyLabel $CopyLabel -CopyText $CopyText)
}

function Show-DiagnosticWindow {
    param([string]$Report, $Owner, [string]$GameDir)
    [void](Show-HelperDialog -Owner $Owner -Title '작동 안 될 때 — 진단 정보' -Body $Report -CopyLabel '전체 복사' -Diagnostic -GameDir $GameDir)
}

function Show-MainWindow {
    Initialize-Wpf
    $script:SelectedAccountId = $null
    $okColor = '#3DD598'
    $badColor = '#EF5350'
    $offFore = '#D9B15F'
    $okBack = '#132421'
    $badBack = '#291A21'
    $offBack = '#161F2D'
    $form = [Windows.Markup.XamlReader]::Parse((Get-MainWindowXaml))
    $form.Icon = New-AppWindowIcon
    $area = [Windows.SystemParameters]::WorkArea
    $form.MaxHeight = $area.Height - 24
    $form.MaxWidth = $area.Width
    $form.MinWidth = [Math]::Min(440.0, $form.MaxWidth)
    $form.FindName('Emblem').Source = $form.Icon
    foreach ($name in 'lblGame','lblSteam','lblExe','lblWarn','lblStatus','lblStatusSub','pnlStatus','cmbAccount',
        'txtLaunch','txtLog','lblBackupPath','lblFooter','btnRefresh','btnUpdate','btnHelp','btnDiag','btnPick',
        'btnOpenFolder','btnDefender','btnDownload','btnCopyUrl','btnApply','btnCopy','btnRemove','btnBackupDir',
        'Banner','BannerText','BannerActions','UpdateBar','UpdateText','LogDrawer','DownloadActions') {
        Set-Variable -Name $name -Value ($form.FindName($name))
    }
    $lblBackupPath.Text = "변경 전 자동 백업 · 최근 $($script:BackupKeep)개 보관"
    $lblBackupPath.ToolTip = $script:StateDir
    $btnBackupDir.ToolTip = $script:StateDir
    $LogDrawer.Add_Expanded({ $txtLog.ScrollToEnd() })
    $ui = @{ RecoveryFile = ''; Release = ''; LogLines = 0 }
    $ui.WindowClosed = $false
    $ui.UpdateCheckRunning = $false
    $form.Add_Closed({ $ui.WindowClosed = $true })
    $btnHelp.Add_Click({
        $body = $script:EmbeddedGuide
        if (-not $script:Packaged) {
            try { $body = [IO.File]::ReadAllText($script:UsageFile) }
            catch { $body = "사용법 파일을 열 수 없습니다. 파일 위치: $script:UsageFile" }
        }
        Show-TextDialog -Owner $form -Title '사용법 보기' -Body $body
    })
    $updateTimer = [Windows.Threading.DispatcherTimer]::new()
    $updateTimer.Interval = [TimeSpan]::FromMilliseconds(50)
    $finishUpdate = {
        $updateTimer.Stop()
        try {
            $result = $ui.Worker.EndInvoke($ui.Pending) | Select-Object -First 1
            if ($ui.WindowClosed) { return }
            if (-not $result) { throw '업데이트 확인 결과를 받지 못했습니다. 다시 시도해 주세요.' }
            if (-not $result.Ok) { Show-Note $result.Error -Title '업데이트 확인' -Icon Warning; return }
            $cmp = Compare-HelperVersion $script:AppVersion $result.Version
            if ($null -ne $cmp -and $cmp -lt 0) {
                $ui.Release = $result.Url
                $UpdateText.Text = "새 버전 v$($result.Version) 출시 (현재 v$script:AppVersion)"
                $UpdateBar.Visibility = 'Visible'
            } else {
                if ($null -eq $cmp) { Show-Note '릴리스 버전 형식을 확인할 수 없습니다.' -Title '업데이트 확인' -Icon Warning }
                else { Show-Note '사용 중인 버전이 최신입니다.' -Title '업데이트 확인' }
            }
        } catch {
            if (-not $ui.WindowClosed) { Show-Note $_.Exception.Message -Title '업데이트 확인' -Icon Warning }
        } finally {
            $ui.Worker.Dispose()
            $ui.Worker = $null
            $ui.Pending = $null
            $ui.Check = $null
            $ui.UpdateCheckRunning = $false
            if (-not $ui.WindowClosed) {
                $btnUpdate.Content = '업데이트 확인'
                $btnUpdate.IsEnabled = $true
            }
        }
    }
    $updateTimer.Add_Tick({ if ($ui.Pending.IsCompleted) { & $finishUpdate } })
    $btnUpdate.Add_Click({
        if ($ui.UpdateCheckRunning -or $ui.WindowClosed) { return }
        $ui.UpdateCheckRunning = $true
        $UpdateBar.Visibility = 'Collapsed'
        $ui.Release = ''
        $btnUpdate.IsEnabled = $false
        $btnUpdate.Content = '확인 중...'
        try {
            $ui.Check = [hashtable]::Synchronized(@{ Cancelled = $false; Request = $null })
            $ui.Worker = [PowerShell]::Create()
            [void]$ui.Worker.AddScript({
                param($url, $version, $redirectFunction, $releaseFunction, $check)
                $script:HelperReleasesLatestUrl = $url
                $script:AppVersion = $version
                Set-Item Function:Get-ReleaseRedirectLocation ([scriptblock]::Create($redirectFunction))
                Set-Item Function:Get-LatestReleaseVersion ([scriptblock]::Create($releaseFunction))
                Get-LatestReleaseVersion -Check $check
            }).AddArgument($script:HelperReleasesLatestUrl).AddArgument($script:AppVersion).AddArgument(
                ${function:Get-ReleaseRedirectLocation}.ToString()).AddArgument(${function:Get-LatestReleaseVersion}.ToString()).AddArgument($ui.Check)
            $ui.Pending = $ui.Worker.BeginInvoke()
            $updateTimer.Start()
        } catch {
            if ($ui.Worker) { $ui.Worker.Dispose(); $ui.Worker = $null }
            $ui.Check = $null
            $ui.UpdateCheckRunning = $false
            $btnUpdate.Content = '업데이트 확인'
            $btnUpdate.IsEnabled = $true
            Show-Note $_.Exception.Message -Title '업데이트 확인' -Icon Warning
        }
    })
    $form.FindName('btnDismiss').Add_Click({ $UpdateBar.Visibility = 'Collapsed' })
    $openTarget = {
        param([string]$Target, [switch]$Folder, [switch]$Create)
        try {
            if ($Create) { Initialize-StateDirectory }
            if ($Folder) {
                Start-Process (Join-Path ([Environment]::GetFolderPath('Windows')) 'explorer.exe') -ArgumentList ('"{0}"' -f $Target) -ErrorAction Stop
            } else { Start-Process $Target -ErrorAction Stop }
            return $true
        } catch {
            & $writeLog ("열기 실패: {0} ({1})" -f $Target, $_.Exception.Message)
            Show-Failure -Text "다음 주소 또는 경로를 열지 못했습니다.`n$Target" -Detail $_.Exception.Message
            return $false
        }
    }
    $form.FindName('btnRelease').Add_Click({ if ($ui.Release) { [void](& $openTarget $ui.Release) } })
    $writeLog = {
        param([string]$Message)
        $ui.LogLines += ($Message -split '\r?\n').Count
        $LogDrawer.Header = "작업 로그 보기 ($($ui.LogLines)줄)"
        $txtLog.AppendText(('[{0}] {1}{2}' -f (Get-Date -Format 'HH:mm:ss'), $Message, [Environment]::NewLine))
        $txtLog.ScrollToEnd()
    }

    $getSelectedAccount = {
        if ($cmbAccount.SelectedIndex -lt 0) { return $null }
        if (-not $script:Accounts) { return $null }
        return @($script:Accounts)[$cmbAccount.SelectedIndex]
    }

    $setStatus = {
        param([string]$Title, [string]$Sub, $Fore, $Back)
        $pnlStatus.Background    = $Back
        $pnlStatus.BorderBrush   = $Fore
        $lblStatus.Text         = $Title
        $lblStatus.Foreground    = $Fore
        $lblStatusSub.Text      = $Sub
        $form.FindName('Diamond').Foreground = $Fore
        $lblStatusSub.Foreground = '#BFCDDE'
    }

    # 설정을 쓰기 전에 Steam 을 반드시 닫아야 한다. 켜져 있으면 Steam 이 종료할 때
    # localconfig.vdf 를 자기 기억대로 다시 써서 방금 넣은 값이 사라진다.
    # 계속 진행해도 되면 $true, 사용자가 취소했거나 종료에 실패하면 $false.
    $ensureSteamClosed = {
        if (-not (Test-SteamRunning)) { return $true }

        $ask = "Steam이 실행 중입니다.`n`n" +
               "Steam이 켜져 있으면 종료할 때 설정 파일을 다시 덮어써서 변경이 사라집니다.`n" +
               "지금 Steam을 종료할까요?"
        if (-not (Confirm-Action -Text $ask -Title 'Steam 종료 필요')) {
            & $writeLog '취소했습니다. Steam을 직접 종료한 뒤 다시 시도해 주세요.'
            return $false
        }

        $form.Cursor = [Windows.Input.Cursors]::Wait
        try {
            $form.IsEnabled = $false
            $stopped = Stop-SteamClient -SteamPath $script:SteamPath -ShouldCancel { $ui.WindowClosed }
            if ($ui.WindowClosed) { return $false }
        }
        finally {
            $form.IsEnabled = $true
            $form.Cursor = [Windows.Input.Cursors]::Arrow
        }
        if (-not $stopped) {
            Show-Note 'Steam이 종료되지 않았습니다. 직접 종료한 뒤 다시 시도해 주세요.' -Icon 'Warning'
            return $false
        }
        & $writeLog 'Steam을 종료했습니다.'
        return $true
    }

    $selectInExplorer = {
        param([string]$File)
        try { Start-Process (Join-Path ([Environment]::GetFolderPath('Windows')) 'explorer.exe') -ArgumentList ('/select,"{0}"' -f $File) }
        catch { Show-Failure -Text '탐색기를 열지 못했습니다.' -Detail $_.Exception.Message }
    }
    $checkRecovery = {
        param([string]$Action, $Options)
        # 클릭 직전에 읽은 옵션과 복구 파일을 화면과 작업 판단에 함께 사용한다.
        $files = $null
        & $refreshCurrent -Options $Options -DetectedFiles ([ref]$files)
        if ($null -eq $files) { return $true }
        if (-not $files.Count) { return $false }
        $running = @(Get-RunningDestinyFixProcesses)
        $message = Get-RecoveryBlockMessage -RecoveryFiles $files -RunningProcesses $running -Action $Action
        foreach ($file in $files) { & $writeLog "[$Action 중단] 복구 파일: $file" }
        if ($running.Count) { Show-Note $message -Title '권한 복구 먼저 필요' -Icon 'Warning' }
        elseif (Confirm-Action -Text ($message + "`n`n첫 복구 파일이 있는 폴더를 열까요?") -Title '권한 복구 먼저 필요' -Icon 'Warning') {
            $exe = Join-Path ([IO.Path]::GetDirectoryName($files[0])) $script:ExeName
            if (Test-Path -LiteralPath $exe -PathType Leaf) { & $selectInExplorer $exe }
            else { & $selectInExplorer $files[0] }
        }
        return $true
    }
    $showConflict = {
        param($Exception)
        $path = $Exception.Data['RecoveryPath']
        if ($path) {
            & $writeLog "[충돌 복구 파일] $path"
            if (Confirm-Action -Text "$path`n`n충돌 파일이 있는 폴더를 열까요?" -Title '설정 파일 충돌') { & $selectInExplorer $path }
        }
    }
    $addBannerAction = {
        param([string]$Label, $Target)
        $action = [Windows.Controls.Button]::new()
        $action.Content = $Label
        $action.Tag = $Target
        $action.Add_Click({
            param($sender, $eventArgs)
            if ($sender.Tag -eq 'Recovery') {
                $file = $ui.RecoveryFile
                if ($file) {
                    $exe = Join-Path ([IO.Path]::GetDirectoryName($file)) $script:ExeName
                    if (Test-Path -LiteralPath $exe -PathType Leaf) { & $selectInExplorer $exe }
                    else { & $selectInExplorer $file }
                }
            } else {
                $sender.Tag.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            }
        })
        [void]$BannerActions.Children.Add($action)
    }

    $refreshCurrent = {
        param($Options, [ref]$DetectedFiles)
        if ($ui.WindowClosed) { return }
        $acc = & $getSelectedAccount
        $current = $Options
        # 자동 작업은 Steam이 파일을 잠근 경우에만 종료 후 재시도할 수 있다.
        $locked = $PSBoundParameters.ContainsKey('Options') -and $null -eq $current
        if ($acc -and -not $PSBoundParameters.ContainsKey('Options')) {
            try { $current = Get-LaunchOptions -LocalConfigPath $acc.LocalConfig }
            catch { $locked = Test-SteamLockException $_.Exception }
        }
        $retryAfterSteamExit = $locked -and (Test-SteamRunning)
        # 조회 실패를 파일 없음으로 처리하면 계정 전환 뒤 이전 미리보기로 작업할 수 있다.
        $recoveryError = $null
        try {
            $files = @(Get-RecoveryFiles -GameDir $script:GameDir -Options $current)
            if ($DetectedFiles) { $DetectedFiles.Value = $files }
        } catch {
            $files = @()
            $recoveryError = $_.Exception.Message
            & $writeLog "복구 파일 확인 실패: $recoveryError"
        }
        $gamePresent = Test-GameFilesPresent $script:GameDir
        $pathConflict = $gamePresent -and $script:GameDir -match '%command%'
        $pathsReady = $script:SteamPath -and $gamePresent -and -not $pathConflict
        $exeCheck = Test-SteamFixFile $script:GameDir
        $exeReady = $exeCheck.Checked -and -not $exeCheck.Blocked
        # 계정 전환이나 적용 중 파일이 바뀌어도 설명과 체크 표시가 같은 검사 결과를 사용한다.
        $lblExe.Foreground = if ($exeReady -or -not $gamePresent) { '#B7C6D9' } else { $offFore }
        $lblExe.Text = if ($exeReady) {
            $size = [math]::Round($exeCheck.File.Length / 1KB, 1)
            $marker = if (Test-DownloadMarker -Path $exeCheck.File.FullName) { ', 다운로드 출처 표시 있음' } else { '' }
            'steamfix.exe 확인됨 ({0} KB{1})' -f $size, $marker
        } elseif ($exeCheck.Checked) { $exeCheck.Blocked }
        else { 'steamfix.exe 준비 전에 게임 폴더를 확인해 주세요.' }

        $state = Get-ConfiguredSteamFix $current
        $pathChanged = $state -and $gamePresent -and
            (Get-ApplyRecoveryAction $current ([IO.Path]::Combine($script:GameDir, $script:ExeName))) -eq '경로 변경'
        $arguments = if ($state) { $state.Arguments } else { $current }
        $otherCommand = $arguments -match '%command%'
        $recoveryBlocked = $files.Count -or $null -ne $recoveryError
        $applied = $pathsReady -and $exeReady -and $state.ValidHeader -and -not $pathChanged -and -not $otherCommand -and -not $recoveryBlocked
        # 미리보기와 저장이 같은 인수를 사용한다. 실제 클릭 시에는 설정을 다시 읽는다.
        $invalidExe = $exeCheck.IsDirectory -or ($exeCheck.Blocked -and $exeCheck.File.Exists)
        $canMerge = $gamePresent -and -not $pathConflict -and -not $invalidExe -and -not $otherCommand -and -not $recoveryBlocked
        $btnApply.IsEnabled = $canMerge -and $acc -and ($null -ne $current -or $retryAfterSteamExit)
        $btnCopy.IsEnabled = $canMerge -and ($null -ne $current -or -not $script:Accounts.Count)
        $btnRemove.IsEnabled = $acc -and -not $recoveryBlocked -and ($state -or $retryAfterSteamExit)
        $btnOpenFolder.IsEnabled = [bool]$script:GameDir
        $cmbAccount.IsEnabled = $cmbAccount.Items.Count -gt 0
        $txtLaunch.Text = if ($btnCopy.IsEnabled) { Join-LaunchArguments (New-LaunchString $script:GameDir) $arguments } else { '' }
        $txtLaunch.Visibility = if ($txtLaunch.Text) { 'Visible' } else { 'Collapsed' }
        $txtLaunch.ToolTip = if ($acc) { '기존 인수를 포함한 실행 옵션 미리보기' } else { '계정 설정을 읽을 수 없어 앞에 붙일 부분만 표시합니다.' }
        $steps = @('게임 설치 위치','steamfix.exe 준비','Steam 실행 옵션')
        $done = @($pathsReady,$exeReady,$applied)
        $primary = @($btnPick,$btnDownload,$btnApply)
        $active = [array]::IndexOf($done,$false)
        if ($recoveryBlocked -or ($gamePresent -and -not $script:SteamPath) -or
            ($active -eq 2 -and (-not $btnApply.IsEnabled -or $null -eq $current))) { $active = -1 }
        for ($i = 0; $i -lt 3; $i++) {
            $n = $i + 1
            $card = $form.FindName("Card$n")
            $title = $form.FindName("Step$n")
            $title.Text = if ($done[$i]) { "✓  $($steps[$i])" } else { $steps[$i] }
            $form.FindName("Number$n").Foreground = if ($done[$i]) { $okColor } elseif ($active -eq $i) { $offFore } else { '#9AA7BD' }
            $card.Background = if ($active -eq $i) { '#182231' } else { '#131A25' }
            $card.BorderBrush = if ($active -eq $i) { '#D9B15F' } else { '#273347' }
            $primary[$i].Background = if ($active -eq $i) { '#D9B15F' } else { '#1B2636' }
            $primary[$i].Foreground = if ($active -eq $i) { '#0D1118' } else { '#EEF3FA' }
        }
        $lblGame.Foreground = if ($gamePresent) { '#B7C6D9' } else { $offFore }
        $lblSteam.Visibility = if ($pathsReady) { 'Collapsed' } else { 'Visible' }
        $lblWarn.Text = if ($script:GameDir -and -not $gamePresent) {
            $hint = '이 폴더에 destiny2.exe가 없습니다. [게임 폴더 직접 지정]에서 실제 설치 위치를 선택하세요.'
            if ($ui.AutoGame) { $hint += " 발견한 게임 폴더: $($ui.AutoGame)" }
            $hint
        } elseif ($ui.WriteWarning) { '이 폴더에 쓰기 권한이 없습니다. steamfix.log를 만들 수 있는지 확인하세요.' }
        else { '' }
        $lblWarn.Visibility = if ($lblWarn.Text) { 'Visible' } else { 'Collapsed' }
        $DownloadActions.Visibility = if ($exeReady) { 'Collapsed' } else { 'Visible' }
        $btnApply.Content = if ($applied) { '설정 다시 확인/적용' }
                            elseif ($pathChanged -and -not $otherCommand) { '새 경로로 설정하기' }
                            else { '자동으로 설정하기' }
        $BannerActions.Children.Clear()
        $ui.RecoveryFile = ''
        $Banner.Visibility = 'Visible'
        $Banner.BorderBrush = '#D9B15F'
        if ($null -ne $recoveryError) {
            $BannerText.Text = '게임 폴더와 실행 옵션에 지정된 폴더에 접근할 수 있는지 확인한 뒤 다시 검사하세요.'
            & $addBannerAction '다시 검사' $btnRefresh
            & $setStatus '복구 파일을 확인하지 못했습니다' $recoveryError $badColor $badBack
            return
        }
        if ($files.Count) {
            $ui.RecoveryFile = $files[0]
            $running = @(Get-RunningDestinyFixProcesses)
            if ($running.Count) {
                $BannerText.Text = "$($running -join ', ') 실행 중입니다. 게임을 정상 종료한 뒤 몇 초 기다렸다가 다시 검사하세요."
                & $setStatus '게임/steamfix 실행 중 — steamfix.dat 감지' ($files -join ', ') $offFore $offBack
            } else {
                $Banner.BorderBrush = '#EF5350'
                $BannerText.Text = '파일 탐색기에서 복구 파일이 있는 폴더를 열고 steamfix.exe를 직접 실행하세요. 복구가 끝나면 다시 검사하세요.'
                & $addBannerAction '복구 폴더 열기 (steamfix.exe 선택)' 'Recovery'
                & $setStatus '권한 복구 필요 — steamfix.dat 잔류 감지 (삭제 금지)' ($files -join ', ') $badColor $badBack
            }
            & $addBannerAction '상태 진단 보기' $btnDiag
            & $addBannerAction '다시 검사' $btnRefresh
            return
        }
        $Banner.Visibility = 'Collapsed'
        if ($pathConflict) {
            & $setStatus '1단계 필요 — 게임 경로 확인' '폴더 이름에 %command%가 들어 있습니다. 다른 게임 설치 경로를 지정하세요.' $offFore $offBack
            return
        }
        if (-not $pathsReady) {
            $hint = if (-not $script:SteamPath) { 'Steam 설치를 확인한 다음 다시 검사하세요.' } else { 'destiny2.exe가 있는 게임 폴더를 지정하세요.' }
            & $setStatus '1단계 필요 — 설치 경로 확인' $hint $offFore $offBack
            return
        }
        if ($script:GameDir -and -not $exeReady) {
            & $setStatus '2단계 필요 — steamfix.exe 준비' '공식 파일을 게임 폴더에 넣고 다시 검사하세요.' $offFore $offBack
            return
        }
        if (-not $acc) {
            if ($script:Accounts.Count -gt 0) {
                & $setStatus 'Steam 계정을 선택해 주세요' '목록에서 계정을 선택하면 현재 설정을 확인할 수 있습니다.' $offFore $offBack
                return
            }
            & $setStatus 'Steam 계정을 찾지 못했습니다' 'Steam에 로그인한 다음 다시 검사하세요.' $offFore $offBack
            return
        }

        if ($null -eq $current) {
            $hint = if ($retryAfterSteamExit) { 'Steam을 완전히 종료한 뒤 다시 검사하세요.' }
                    elseif ($locked) { '설정 파일을 사용 중인 다른 프로그램을 닫은 뒤 다시 검사하세요.' }
                    else { '선택한 계정의 localconfig.vdf를 확인한 뒤 다시 검사하세요.' }
            & $setStatus 'Steam 설정을 읽지 못했습니다' $hint $offFore $offBack
            return
        }

        if ($otherCommand) {
            & $setStatus '실행 옵션 충돌' 'Steam 속성에서 기존 %command% 호출을 확인하세요.' $offFore $offBack
        } elseif ($pathChanged) {
            & $setStatus '게임 폴더와 실행 경로가 다릅니다' ("이전 경로: " + $state.Exe) $offFore $offBack
        } elseif ($state -and -not $state.ValidHeader) {
            & $setStatus ('● 설정 확인 필요 — ' + $state.Message) $state.Exe $badColor $badBack
        } elseif ($state) {
            $logStatus = if ($state.HasLog) { '로그 있음' } else { '로그 없음' }
            & $setStatus '적용됨 — D2SteamFix 실행 옵션 활성' "게임 폴더와 실행 경로 일치 · $logStatus" $okColor $okBack
        } elseif ($current) {
            & $setStatus '실행 옵션을 설정할 준비가 됐습니다' '기존 게임 인수를 유지합니다. 3단계에서 내용을 확인하세요.' $offFore $offBack
        } else {
            & $setStatus '실행 옵션을 설정할 준비가 됐습니다' 'Steam 계정을 확인하고 3단계에서 설정하세요.' $offFore $offBack
        }
    }

    $detect = {
        $ui.Detecting = $true
        try {
            $script:SteamPath = $null
            $script:GameDir   = $null
            $script:Accounts  = @()
            $cmbAccount.Items.Clear()
            $txtLaunch.Clear()
            $lblWarn.Text = ''
            foreach ($label in @($lblSteam,$lblGame,$lblExe)) {
                $label.Text = '확인 중...'
                $label.Foreground = $offFore
            }
            & $setStatus '○ 검사 중' '' $offFore $offBack

            $script:SteamPath = Get-SteamPath
            if ($script:SteamPath) {
                $lblSteam.Text = ('Steam 설치 폴더 : {0}' -f $script:SteamPath)
                $lblSteam.Foreground = $okColor
            }
            else {
                $lblSteam.Text = 'Steam 설치 폴더 : 찾지 못했습니다. Steam이 설치되어 있는지 확인해 주세요.'
                $lblSteam.Foreground = $badColor
            }

            $settings = Get-Settings
            $manual = $false
            $ui.AutoGame = $null
            if ($settings -and [IO.Directory]::Exists($settings.GameDir)) {
                $script:GameDir = $settings.GameDir
                $manual = $true
                if ($script:SteamPath -and -not (Test-GameFilesPresent $script:GameDir)) {
                    $auto = Get-Destiny2Path $script:SteamPath
                    if ($auto -and (Test-GameFilesPresent $auto)) {
                        $ui.AutoGame = $auto
                        & $writeLog "직접 지정한 폴더에 게임이 없습니다. 자동 탐지 후보: $auto"
                    }
                }
            }
            elseif ($script:SteamPath) {
                $script:GameDir = Get-Destiny2Path -SteamPath $script:SteamPath
                if ($settings -and $script:GameDir) { & $writeLog "수동 지정 경로를 사용할 수 없어 자동 탐지했습니다: $script:GameDir" }
            }

            if ($script:GameDir) {
                $lblGame.Text = $script:GameDir
                if ($manual) { $lblGame.Text += ' (직접 지정)' }
            }
            else {
                $lblGame.Text = 'Destiny 2 설치 폴더를 찾지 못했습니다.'
            }

            # 게임이 실행되지 않는 두 가지 원인을 미리 잡아낸다.
            $ui.WriteWarning = $false
            if ($script:GameDir -and -not (Test-GameFilesPresent -GameDir $script:GameDir)) {
                & $writeLog '주의: 찾은 폴더에 destiny2.exe 가 없습니다. 게임을 다른 라이브러리로 옮긴 흔적일 수 있습니다.'
                & $writeLog '실행 옵션을 설정하기 전에 게임 위치를 확인하세요. [게임 폴더 직접 지정]으로 실제 위치를 알려주세요.'
            }
            elseif ($script:GameDir -and -not (Test-FolderWritable -Path $script:GameDir)) {
                $ui.WriteWarning = $true
                & $writeLog '주의: 게임 폴더에 쓰기 권한이 없습니다.'
                & $writeLog 'steamfix 는 자기 옆에 steamfix.log 를 만들어야 하는데, 실패하면 시작하자마자 종료됩니다.'
                & $writeLog '폴더 속성 - 보안에서 사용자 계정에 "쓰기" 권한을 주면 해결됩니다.'
            }

            $cmbAccount.Items.Clear()
            if ($script:SteamPath) {
                $namesUnavailable = $false
                $script:Accounts = @(Get-SteamAccounts -SteamPath $script:SteamPath -LoginReadFailed ([ref]$namesUnavailable))
                if ($namesUnavailable) { & $writeLog '계정 이름을 읽을 수 없어 숫자 ID로 표시합니다. 나중에 다시 검사할 수 있습니다.' }
                $selectedIndex = -1
                # Destiny 2 는 무료라 어느 계정에나 블록이 있어 구분에 쓸 수 없다.
                # 마지막 사용 날짜가 실제로 쓰는 계정을 가장 잘 알려준다.
                foreach ($acc in $script:Accounts) {
                    if ($acc.AccountId -eq $script:SelectedAccountId) { $selectedIndex = $cmbAccount.Items.Count }
                    $suffix = ''
                    if ($acc.IsMostRecent) { $suffix = '  ← 최근 로그인 계정' }
                    $label = if ($acc.Label -eq "계정 $($acc.AccountId)") { '이름 확인 불가' } else { $acc.Label }
                    $item = [Windows.Controls.ComboBoxItem]::new()
                    $item.Tag = 'ID {0}  ·  {1}' -f $acc.AccountId, $label
                    $item.Content = '{0}  ·  최근 사용 {1}{2}' -f $item.Tag, $acc.LastWrite.ToString('yyyy-MM-dd'), $suffix
                    [void]$cmbAccount.Items.Add($item)
                }
                if ($cmbAccount.Items.Count -gt 0) {
                    if (-not $script:SelectedAccountId) { $selectedIndex = 0 }
                    $cmbAccount.SelectedIndex = $selectedIndex
                    if ($selectedIndex -ge 0) { $script:SelectedAccountId = $script:Accounts[$selectedIndex].AccountId }
                    if ($selectedIndex -lt 0) { & $writeLog '선택했던 계정을 찾지 못했습니다. 사용할 계정을 다시 선택하세요.' }
                }
            }

            & $refreshCurrent
            & $writeLog '검사를 마쳤습니다.'
        }
        catch {
            $lblSteam.Text = 'Steam 설치 폴더 : 확인 실패'
            $lblGame.Text = 'Destiny 2 폴더 : 확인 실패'
            $lblExe.Text = 'steamfix.exe : 확인 실패'
            foreach ($label in @($lblSteam,$lblGame,$lblExe)) { $label.Foreground = $badColor }
            $lblWarn.Text = ''
            & $writeLog ('검사 오류: {0}' -f $_.Exception.Message)
            $script:SteamPath = $null
            $script:Accounts = @()
            $script:GameDir = $null
            $cmbAccount.Items.Clear()
            $txtLaunch.Clear()
            $Banner.Visibility = 'Collapsed'
            $BannerActions.Children.Clear()
            $ui.RecoveryFile = ''
            $lblSteam.Visibility = 'Visible'
            $lblWarn.Visibility = 'Collapsed'
            $DownloadActions.Visibility = 'Visible'
            foreach ($control in $btnApply,$btnCopy,$btnRemove,$btnOpenFolder,$cmbAccount) { $control.IsEnabled = $false }
            $txtLaunch.Visibility = 'Collapsed'
            $btnApply.Content = '자동으로 설정하기'
            foreach ($n in 1..3) {
                $form.FindName("Card$n").Background = '#131A25'
                $form.FindName("Card$n").BorderBrush = '#273347'
                $form.FindName("Number$n").Foreground = '#9AA7BD'
                $label = $form.FindName("Step$n")
                $label.Text = $label.Text.TrimStart('✓',' ')
            }
            foreach ($button in $btnPick,$btnDownload,$btnApply) {
                $button.Background = '#1B2636'
                $button.Foreground = '#EEF3FA'
            }
            & $setStatus '검사 실패' $_.Exception.Message $badColor $badBack
            Show-Failure -Text '설치 상태를 확인하지 못했습니다.' -Detail $_.Exception.Message
        }
        finally { $ui.Detecting = $false }
    }

    $btnRefresh.Add_Click({ & $detect })
    $form.Add_PreviewKeyDown({
        param($sender,$eventArgs)
        if ($eventArgs.KeyboardDevice.Modifiers -ne [Windows.Input.ModifierKeys]::None -or -not $form.IsEnabled) { return }
        $button = switch ($eventArgs.Key) {
            'F5' { $btnRefresh }
            'F1' { $btnHelp }
        }
        if ($button) {
            $eventArgs.Handled = $true
            if (-not $eventArgs.IsRepeat) {
                $button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            }
        }
    })

    $cmbAccount.Add_SelectionChanged({
        if ($ui.Detecting) { return }
        $selected = & $getSelectedAccount
        if ($selected) { $script:SelectedAccountId = $selected.AccountId }
        & $refreshCurrent
    })

    $btnDiag.Add_Click({
        try {
            $selected = & $getSelectedAccount
            $fileDir = $null
            $report = Get-DiagnosticReport -SteamPath $script:SteamPath -GameDir $script:GameDir -Accounts $script:Accounts `
                -SelectedAccountId $selected.AccountId -FileCheckDir ([ref]$fileDir)
            & $writeLog ('진단 정보를 만들었습니다. ({0}자)' -f $report.Length)
            Show-DiagnosticWindow -Report $report -Owner $form -GameDir $fileDir
        }
        catch {
            & $writeLog ('진단 정보 생성 실패: {0}' -f $_.Exception.Message)
            Show-Failure -Text '진단 정보를 만들지 못했습니다.' -Detail $_.Exception.Message
        }
    })

    $btnPick.Add_Click({
        $chosen = $null
        Add-Type -AssemblyName System.Windows.Forms
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        try {
            $dlg.Description = 'Destiny 2 가 설치된 폴더를 선택해 주세요 (destiny2.exe 가 있는 폴더)'
            if ($script:GameDir) { $dlg.SelectedPath = $script:GameDir }
            elseif ($script:SteamPath) { $dlg.SelectedPath = $script:SteamPath }
            $nativeOwner = [Windows.Forms.NativeWindow]::new()
            $nativeOwner.AssignHandle([Windows.Interop.WindowInteropHelper]::new($form).Handle)
            try {
                if ($dlg.ShowDialog($nativeOwner) -ne [Windows.Forms.DialogResult]::OK) { return }
            } finally { $nativeOwner.ReleaseHandle() }
            $chosen = $dlg.SelectedPath
        }
        finally {
            $dlg.Dispose()
        }

        if (-not (Test-GameFilesPresent $chosen)) {
            $ask = "선택한 폴더에 destiny2.exe 가 없습니다.`n`n$chosen`n`n그래도 이 폴더를 사용할까요?"
            if (-not (Confirm-Action -Text $ask -Title '폴더 확인' -Icon 'Warning')) { return }
        }

        try {
            $settings = Get-Settings
            if (-not $settings) { $settings = [pscustomobject]@{ GameDir = $chosen } }
            else { $settings | Add-Member -NotePropertyName GameDir -NotePropertyValue $chosen -Force }
            Save-Settings -Settings $settings
        }
        catch {
            & $writeLog ('폴더 설정 저장 실패: {0}' -f $_.Exception.Message)
            Show-Failure -Text '선택한 게임 폴더를 저장하지 못했습니다.' -Detail $_.Exception.Message
            return
        }

        & $writeLog ('게임 폴더를 직접 지정했습니다: {0}' -f $chosen)
        & $detect
    })

    $btnDownload.Add_Click({
        if (-not (& $openTarget $script:GuideUrl)) { return }
        & $writeLog '브라우저에서 설치 안내(README)를 열었습니다.'
        & $writeLog ('배포 주소: {0}' -f $script:DownloadUrl)
        Show-Note ("열린 설치 안내의 최신 릴리스 링크를 누르세요.`n" +
            "릴리스 페이지의 Assets에서 steamfix.exe 를 받으세요.`n`n" +
            "최신 릴리스:`n$($script:DownloadUrl)`n`n" +
            "받은 파일은 [게임 폴더 열기]로 열리는 폴더에 넣어 주세요.") -Title '내려받는 방법'
    })

    $btnCopyUrl.Add_Click({
        try {
            [Windows.Clipboard]::SetText($script:DownloadUrl)
            & $writeLog ('최신 릴리스 주소 복사: {0}' -f $script:DownloadUrl)
            Show-Note "주소를 복사했습니다.`n브라우저에서 열고 Assets의 steamfix.exe 를 받으세요.`n`n$($script:DownloadUrl)" -Title '주소 복사됨'
        }
        catch {
            & $writeLog ('주소 복사 실패: {0}' -f $_.Exception.Message)
            Show-Failure -Text '주소를 클립보드에 복사하지 못했습니다.' -Detail $_.Exception.Message
        }
    })

    $btnDefender.Add_Click({
        $products = @(foreach ($av in (Get-InstalledAntivirus)) { $av.Name })
        $summary = if ($products.Count) { $products -join ', ' } else { '조회하지 못함' }
        $command = 'Update-MpSignature'
        $body = "설치된 백신: $summary`n`n" +
            "Windows 보안의 보호 기록에서 탐지 이름과 파일 경로를 확인하세요. Defender 보안 인텔리전스를 업데이트하려면 PowerShell에서 다음 명령을 실행하세요.`n`n" +
            "$command`n`n다른 백신을 사용하면 해당 제품에서 정의 파일을 업데이트하고 차단 기록을 확인하세요. 오탐이 의심되면 탐지 이름과 파일을 백신 제조사에 제출해 확인받으세요."
        Show-TextDialog -Owner $form -Title '백신에 잡힐 때' -Body $body -CopyLabel 'Defender 명령 복사' -CopyText $command
    })

    $btnOpenFolder.Add_Click({
        if (-not $script:GameDir) {
            Show-Note '게임 폴더를 먼저 확인해 주세요.'
            return
        }
        if (-not (& $openTarget $script:GameDir -Folder)) { return }
        & $writeLog '게임 폴더를 열었습니다. 받은 steamfix.exe 를 이 폴더에 넣어 주세요.'
    })

    $openBackupDir = {
        if (-not (& $openTarget $script:StateDir -Folder -Create)) { return }
        $count = @(Get-ManagedBackups -Dir $script:StateDir).Count
        & $writeLog ('백업 폴더: {0} (자동 백업 {1}개)' -f $script:StateDir, $count)
    }

    $btnBackupDir.Add_Click({ & $openBackupDir })

    $requireGame = {
        if ($script:GameDir -match '%command%') {
            & $refreshCurrent
            Show-Note '게임 경로에 %command%가 들어 있어 실행 옵션을 만들 수 없습니다. 다른 설치 경로를 지정하세요.' -Icon 'Warning'
            return $false
        }
        if (Test-GameFilesPresent $script:GameDir) { return $true }
        & $refreshCurrent
        Show-Note 'destiny2.exe를 찾을 수 없습니다. [다시 검사]를 누르거나 게임 폴더를 직접 지정해 주세요.' -Icon 'Warning'
        return $false
    }

    $btnCopy.Add_Click({
        if (-not (& $requireGame)) { return }
        try {
            $exePath = [IO.Path]::Combine($script:GameDir, $script:ExeName)
            $hadExe = Test-Path -LiteralPath $exePath
            if ($hadExe -and -not (Test-IsExecutable $exePath)) {
                throw 'steamfix.exe의 MZ 헤더를 확인할 수 없습니다. 파일을 다시 받아 주세요.'
            }
            $acc = & $getSelectedAccount
            if (-not $acc) {
                if ($script:Accounts.Count -gt 0) { throw '수동 복사에 사용할 계정을 선택해 주세요.' }
                if (& $checkRecovery '수동 복사' '') { return }
                $question = "계정 설정을 읽을 수 없어 앞에 넣을 부분만 복사합니다. Steam의 기존 실행 옵션을 확인하세요." +
                    [Environment]::NewLine + "빈 칸 또는 일반 게임 인수만 있으면 기존 내용을 유지하고 맨 앞에 붙여넣으세요. %command%나 기존 실행 파일 호출이 있으면 붙여넣지 마세요. 복사할까요?"
                if (-not (Confirm-Action -Text $question -Title '수동 복사')) { return }
                if (-not (& $requireGame)) { return }
                if (& $checkRecovery '수동 복사' '') { return }
                if (($hadExe -or (Test-Path -LiteralPath $exePath)) -and -not (Test-IsExecutable $exePath)) {
                    throw 'steamfix.exe가 변경됐거나 MZ 헤더를 확인할 수 없습니다. 파일을 확인한 뒤 다시 시도하세요.'
                }
                Set-DialogClipboardText ((New-LaunchString $script:GameDir) + ' ')
                return
            }
            $text = (Read-LocalConfig $acc.LocalConfig).Text
            $existing = Get-LaunchOptions -Text $text
            if ($null -eq $existing) { throw 'Steam 계정의 실행 옵션을 읽을 수 없습니다.' }
            if (& $checkRecovery '수동 복사' $existing) { return }
            $copy = Merge-LaunchOptions -Existing $existing -SteamFixPart (New-LaunchString $script:GameDir)
            Set-DialogClipboardText $copy
        } catch {
            & $refreshCurrent
            Show-Failure -Text '실행 옵션을 복사하지 않았습니다.' -Detail $_.Exception.Message
            return
        }
        & $writeLog '실행 옵션을 클립보드에 복사했습니다.'
        Show-Note ("복사했습니다. 아래 순서로 붙여넣어 주세요.`n`n" +
            "1. Steam 라이브러리에서 Destiny 2 를 우클릭`n" +
            "2. [속성] → [일반] 탭`n" +
            "3. Steam에 보이는 값이 아래 기존 값과 같을 때만 붙여넣기`n" +
            "4. 창을 닫으면 저장됩니다. 수동 변경은 백업되지 않습니다.`n`n기존 값: <$existing>`n복사한 값: $copy") -Title '붙여넣는 방법'
    })

    $btnApply.Add_Click({
        $acc = & $getSelectedAccount
        if (-not $acc) {
            Show-Note '설정할 Steam 계정을 선택해 주세요.' -Icon 'Warning'
            return
        }
        if (-not (& $requireGame)) { return }

        $exePath = [IO.Path]::Combine($script:GameDir, $script:ExeName)
        $missing = -not [IO.File]::Exists($exePath)
        if ((-not $missing -or [IO.Directory]::Exists($exePath)) -and -not (Test-IsExecutable $exePath)) {
            & $refreshCurrent
            Show-Note 'steamfix.exe의 MZ 헤더를 확인할 수 없습니다. 파일을 다시 받은 뒤 적용하세요.' -Icon 'Warning'
            return
        }
        $part = New-LaunchString $script:GameDir
        # Steam이 파일을 잠근 경우에는 종료 절차를 거쳐 다시 읽는다.
        $existing = $null
        try {
            $existing = Get-LaunchOptions -LocalConfigPath $acc.LocalConfig
            if ($null -eq $existing) { throw 'Steam 계정의 실행 옵션을 읽을 수 없습니다.' }
        } catch {
            if (-not ((Test-SteamLockException $_.Exception) -and (Test-SteamRunning))) {
                & $writeLog ('오류: {0}' -f $_.Exception.Message)
                & $refreshCurrent
                Show-Failure -Text '설정을 읽지 못했습니다.' -Detail $_.Exception.Message
                return
            }
        }
        if (& $checkRecovery (Get-ApplyRecoveryAction $existing $exePath) $existing) { return }
        try {
            if ($null -ne $existing -and [string]::Equals((Merge-LaunchOptions $existing $part), $existing, 'Ordinal')) {
                Show-Note '이미 같은 실행 옵션이 설정되어 있습니다.' -Title '변경 없음'
                return
            }
        } catch {
            & $refreshCurrent
            Show-Failure -Text '설정을 확인하지 못했습니다.' -Detail $_.Exception.Message
            return
        }
        if ($missing) {
            $ask = "게임 폴더에 steamfix.exe 가 아직 없습니다.`n실행 옵션만 먼저 설정할까요?`n`n(나중에 파일을 넣으면 그대로 동작합니다)"
            if (-not (Confirm-Action -Text $ask -Title '확인' -Icon 'Warning')) { return }
        }

        if (-not (& $ensureSteamClosed)) { return }

        try {
            $snapshot = Read-LocalConfig $acc.LocalConfig
            $text = $snapshot.Text
            $existing = Get-LaunchOptions -Text $text
            if ($null -eq $existing) { throw 'localconfig.vdf 구조를 읽지 못했습니다.' }
            $action = Get-ApplyRecoveryAction $existing $exePath
            if (& $checkRecovery $action $existing) { return }

            $newValue = Merge-LaunchOptions -Existing $existing -SteamFixPart $part

            if ($existing -and ($action -eq '경로 변경' -or -not (Get-SteamFixWrapper $existing))) {
                $ask = "이미 실행 옵션이 설정되어 있습니다.`n`n변경 전:`n$existing`n`n변경 후:`n$newValue`n`n이대로 진행할까요?"
                if (-not (Confirm-Action -Text $ask -Title '기존 실행 옵션 확인')) { & $writeLog '취소했습니다.'; return }
                if (& $checkRecovery $action $existing) { return }
            }

            if ([string]::Equals($existing, $newValue, 'Ordinal')) {
                Show-Note '이미 같은 실행 옵션이 설정되어 있습니다.' -Title '변경 없음'
                return
            }
            if (-not (& $requireGame)) { return }
            if ((-not $missing -or (Test-Path -LiteralPath $exePath)) -and -not (Test-IsExecutable $exePath)) {
                & $refreshCurrent
                Show-Note 'steamfix.exe가 변경됐거나 MZ 헤더를 확인할 수 없습니다. 파일을 확인한 뒤 다시 시도하세요.' -Icon 'Warning'
                return
            }
            $updated = Set-LaunchOptionsText -Text $text -NewValue $newValue
            if (Test-SteamRunning) { throw 'Steam이 다시 실행되어 저장을 중단했습니다. Steam을 종료한 뒤 다시 시도하세요.' }
            if ($ui.WindowClosed) { return }
            $saved   = Save-LocalConfig -Path $acc.LocalConfig -Text $updated -ExpectedText $text -ExpectedBytes $snapshot.Bytes -AccountId $acc.AccountId

            & $writeLog ('설정 완료: {0}' -f $newValue)
            & $writeLog ('백업 저장: {0}' -f $saved.Path)
            if ($saved.Removed -gt 0) { & $writeLog ('오래된 백업 {0}개 정리 (최근 {1}개 보관)' -f $saved.Removed, $script:BackupKeep) }
            & $refreshCurrent

            $probe = Test-SteamFixFile -GameDir $script:GameDir
            if ($probe.Blocked) {
                & $writeLog ('파일 확인: {0}' -f $probe.Blocked)
                Show-Note ("실행 옵션은 저장했습니다.`n`n" + $probe.Blocked) -Title '파일 확인 필요' -Icon 'Warning'
            }
            else {
                Show-Note "설정이 끝났습니다.`n`nSteam을 다시 실행하고 Destiny 2 를 시작하세요.`n실행 가능 여부와 백신 차단 여부는 검사하지 않았습니다.`n`n※ Steam 오버레이 관련 기능(Steam Input, 알림, 게임 녹화, 원격 플레이)은 동작하지 않게 됩니다." -Title '완료'
            }
        }
        catch {
            & $writeLog ('오류: {0}' -f $_.Exception.Message)
            & $refreshCurrent
            Show-Failure -Text '설정에 실패했습니다.' -Detail $_.Exception.Message
            & $showConflict $_.Exception
        }
    })

    $btnRemove.Add_Click({
        $acc = & $getSelectedAccount
        if (-not $acc) {
            Show-Note '되돌릴 Steam 계정을 찾지 못했습니다.' -Icon 'Warning'
            return
        }

        # 되돌릴 것이 없으면 Steam을 끄기 전에 먼저 알려준다.
        # 괜히 Steam부터 종료시켜 놓고 "바꿀 게 없다"고 하면 헛수고가 된다.
        $existing = $null
        $steamLocked = $false
        try {
            $existing = Get-LaunchOptions -LocalConfigPath $acc.LocalConfig
            if ($null -eq $existing) { throw 'Steam 계정의 실행 옵션을 읽을 수 없습니다.' }
        }
        catch {
            if ((Test-SteamLockException $_.Exception) -and (Test-SteamRunning)) {
                $steamLocked = $true
            }
            else {
                & $writeLog ('오류: {0}' -f $_.Exception.Message)
                & $refreshCurrent
                Show-Failure -Text '설정을 읽지 못했습니다.' -Detail $_.Exception.Message
                return
            }
        }

        if (& $checkRecovery '설정 제거' $existing) { return }

        if (-not $steamLocked) {
            if (-not $existing) {
                & $writeLog '되돌릴 설정이 없습니다.'
                Show-Note "이 계정에는 실행 옵션이 설정되어 있지 않습니다.`n되돌릴 것이 없습니다." -Title '변경 없음'
                return
            }

            try { $newValue = Remove-SteamFixFromOptions -Existing $existing }
            catch {
                Show-Failure -Text '설정을 변경하지 않았습니다.' -Detail $_.Exception.Message
                return
            }
            if ($newValue -eq $existing) {
                & $writeLog 'steamfix 설정이 없어 변경하지 않았습니다.'
                Show-Note "이 계정의 실행 옵션에는 D2SteamFix 설정이 없습니다.`n아무것도 바꾸지 않았습니다.`n`n현재 실행 옵션:`n$existing" -Title '변경 없음'
                return
            }
        }

        if (-not (& $ensureSteamClosed)) { return }

        try {
            # Steam 은 종료하면서 localconfig.vdf 를 다시 쓴다. 위에서 읽어둔 값은
            # 이미 낡았을 수 있으므로, 실제로 고치기 직전에 다시 읽는다.
            $snapshot = Read-LocalConfig $acc.LocalConfig
            $text = $snapshot.Text
            $existing = Get-LaunchOptions -Text $text
            if ($null -eq $existing) { throw 'Steam 계정의 실행 옵션을 읽을 수 없습니다.' }
            if (& $checkRecovery '설정 제거' $existing) { return }

            $newValue = Remove-SteamFixFromOptions -Existing $existing
            if ($newValue -eq $existing) {
                & $writeLog 'steamfix 설정이 없어 변경하지 않았습니다.'
                Show-Note "되돌릴 D2SteamFix 설정이 없습니다.`n아무것도 바꾸지 않았습니다." -Title '변경 없음'
                return
            }

            $updated = Set-LaunchOptionsText -Text $text -NewValue $newValue
            if (Test-SteamRunning) { throw 'Steam이 다시 실행되어 저장을 중단했습니다. Steam을 종료한 뒤 다시 시도하세요.' }
            if ($ui.WindowClosed) { return }
            $saved   = Save-LocalConfig -Path $acc.LocalConfig -Text $updated -ExpectedText $text -ExpectedBytes $snapshot.Bytes -AccountId $acc.AccountId

            & $writeLog ('되돌리기 완료. 남은 실행 옵션: <{0}>' -f $newValue)
            & $writeLog ('백업 저장: {0}' -f $saved.Path)
            if ($saved.Removed -gt 0) { & $writeLog ('오래된 백업 {0}개 정리 (최근 {1}개 보관)' -f $saved.Removed, $script:BackupKeep) }
            & $refreshCurrent

            $remain = "남은 실행 옵션 없이 깨끗하게 비웠습니다."
            if ($newValue) { $remain = "원래 쓰시던 실행 옵션은 그대로 두었습니다:`n$newValue" }

            Show-Note ("되돌리기가 끝났습니다.`n`n$remain`n`n" +
                "Steam을 다시 실행하면 Destiny 2 는 D2SteamFix 없이 시작됩니다.`n" +
                "Steam 오버레이 권한의 복구 여부는 확인하지 않았습니다.`n오버레이가 동작하지 않으면 최신 steamfix.exe 를 직접 열어 복구 안내를 확인하세요.") -Title '완료'
        }
        catch {
            & $writeLog ('오류: {0}' -f $_.Exception.Message)
            & $refreshCurrent
            Show-Failure -Text '되돌리기에 실패했습니다.' -Detail $_.Exception.Message
            & $showConflict $_.Exception
        }
    })

    $lblFooter.Add_Click({ [void](& $openTarget $script:RepoUrl) })

    $form.Add_ContentRendered({
        if ($ui.DetectScheduled) { return }
        $ui.DetectScheduled = $true
        [void]$form.Dispatcher.BeginInvoke([Action]{
            if ($ui.WindowClosed) { return }
            & $writeLog 'Steam과 Destiny 2 설치 상태를 확인합니다.'
            & $detect
        }, [Windows.Threading.DispatcherPriority]::Background)
        $form.UpdateLayout()
        $form.Left = $area.Left + ($area.Width - $form.ActualWidth) / 2
        $form.Top = $area.Top + ($area.Height - $form.ActualHeight) / 2
    })
    $form.Add_SizeChanged({
        $compact = $form.ActualWidth -lt 740
        [Windows.Controls.DockPanel]::SetDock($form.FindName('Brand'), $(if ($compact) { 'Top' } else { 'Left' }))
        $tools = $form.FindName('Toolbar')
        $tools.HorizontalAlignment = if ($compact) { 'Left' } else { 'Right' }
        $tools.Margin = if ($compact) { '0,8,0,0' } else { '0' }
        $narrow = $form.ActualWidth -lt 590
        $panel = $form.FindName('AccountPanel')
        [Windows.Controls.DockPanel]::SetDock($panel, $(if ($narrow) { 'Bottom' } else { 'Right' }))
        $panel.Width = if ($narrow) { [double]::NaN } else { 228 }
        $panel.Margin = if ($narrow) { '0,10,0,0' } else { '16,0,0,0' }
        [Windows.Controls.DockPanel]::SetDock($form.FindName('FileTools'), $(if ($narrow) { 'Bottom' } else { 'Right' }))
        if ($form.IsLoaded -and $form.Top -ge $area.Top -and $form.Top -lt $area.Bottom -and
            $form.Top + $form.ActualHeight -gt $area.Bottom) {
            $form.Top = [Math]::Max($area.Top, $area.Bottom - $form.ActualHeight)
        }
    })
    try { [void](Show-WpfDialog $form) }
    finally {
        $ui.WindowClosed = $true
        if ($ui.UpdateCheckRunning) {
            $ui.Check.Cancelled = $true
            $request = $ui.Check.Request
            if ($request) { $request.Abort() }
            & $finishUpdate
        }
    }
}

# ---------------------------------------------------------------------------

if ($SelfTest) {
    # EXE에서는 실행기가 내장 검사 함수를 같은 런스페이스에 미리 등록한다.
    if (-not $script:Packaged) { . (Join-Path $PSScriptRoot 'SelfTest.ps1') }
    $script:HelperExitCode = 1
    Invoke-SelfTest
    $script:HelperExitCode = 0
    return
}

# 중복 실행 방지. 이름 있는 뮤텍스를 먼저 잡아 보고, 이미 잡혀 있으면 두 번째 인스턴스다.
$createdNew = $false
$script:InstanceMutex = $null
try {
    $script:InstanceMutex = New-Object System.Threading.Mutex($true, $script:MutexName, [ref]$createdNew)
}
catch [System.UnauthorizedAccessException] {
    $createdNew = $false
}

if (-not $createdNew) {
    if ($script:InstanceMutex) {
        $script:InstanceMutex.Dispose()
        $script:InstanceMutex = $null
    }
    Hide-ConsoleWindow
    if (-not (Show-ExistingWindow -Title $script:WindowTitle)) {
        # 창을 찾지 못한 경우에만 알린다. 찾았으면 앞으로 띄우는 것으로 충분하다.
        $message = '도우미가 이미 실행 중입니다. 작업 표시줄에서 기존 창을 선택해 주세요.'
        try {
            Initialize-Wpf
            Show-Note $message -Title '중복 실행'
        }
        catch {
            Add-Type -AssemblyName System.Windows.Forms
            [void][Windows.Forms.MessageBox]::Show($message, '중복 실행', 'OK', 'Information')
        }
    }
    return
}

try {
    Hide-ConsoleWindow
    if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
        throw '도우미 창은 STA 스레드에서 열 수 있습니다. Windows PowerShell을 -STA 옵션으로 다시 실행하세요.'
    }
    Show-MainWindow
}
catch {
    # 콘솔을 숨긴 뒤라 오류 메시지가 갈 곳이 없다. 창으로 띄운다.
    $detail = $_.Exception.Message
    try {
        Initialize-Wpf
        Show-Failure -Text '도우미를 시작하지 못했습니다.' -Detail $detail
    }
    catch {
        Add-Type -AssemblyName System.Windows.Forms
        [void][Windows.Forms.MessageBox]::Show(("도우미를 시작하지 못했습니다." + [Environment]::NewLine + $detail), '오류', 'OK', 'Error')
    }
    $script:HelperExitCode = 1
    exit 1
}
finally {
    if ($script:InstanceMutex) {
        try { [void]$script:InstanceMutex.ReleaseMutex() } catch { }
        $script:InstanceMutex.Dispose()
    }
}
