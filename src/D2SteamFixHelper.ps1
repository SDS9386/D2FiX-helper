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
    [version]$HelperVersion = '2.0.4'
)

$ErrorActionPreference = 'Stop'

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
# 위치는 3단계 아래에 그대로 표시하고 눌러서 열 수 있게 해 두었다.
$script:StateDir     = Join-Path $env:LOCALAPPDATA 'D2SteamFixHelper'
$script:SettingsPath = Join-Path $script:StateDir 'settings.json'
$script:UsageFile    = [IO.Path]::Combine($PSScriptRoot, '사용법 (필독).txt')
$script:BackupKeep   = 20   # 보관할 백업 개수 (1개당 약 250KB)
$script:WindowTitle  = 'D2SteamFix 한국어 설치 도우미'
$script:MutexName    = 'Local\D2SteamFixHelperKR-SingleInstance'

# ---------------------------------------------------------------------------
# VDF 파서
#
# localconfig.vdf 안에는 앱 ID와 같은 문자열이 실행 옵션과 무관한 위치에도
# 등장한다. 단순 문자열 검색으로는 엉뚱한 곳을 고치게 되므로 블록 구조를
# 실제로 따라 내려간다.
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
    $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace("`t", '\t').Replace("`n", '\n')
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
    param([string]$SteamPath)

    $libs = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $addLib = {
        param([string]$Path)
        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        $canon = Get-CanonicalPath -Path $Path
        try { $key = [IO.Path]::GetFullPath($canon).TrimEnd('\', '/') } catch { $key = $canon.TrimEnd('\', '/') }
        if ($seen.Add($key)) { $libs.Add($canon) }
    }
    & $addLib $SteamPath

    $vdf = Join-Path $SteamPath 'steamapps\libraryfolders.vdf'
    if (Test-Path -LiteralPath $vdf -PathType Leaf) {
        try {
            $text = [System.IO.File]::ReadAllText($vdf)
            $root = Find-VdfBlock -Text $text -Path @('libraryfolders')
            if ($root) {
                foreach ($entry in (Get-VdfEntries -Text $text -Start $root.ContentStart -End $root.ContentEnd)) {
                    if ($entry.Kind -ne 'block') { continue }
                    foreach ($child in (Get-VdfEntries -Text $text -Start $entry.ContentStart -End $entry.ContentEnd)) {
                        if ($child.Kind -eq 'value' -and [string]::Equals($child.Key, 'path', 'OrdinalIgnoreCase')) {
                            # 분리된 드라이브나 잘못된 항목 하나 때문에 뒤의 라이브러리까지 놓치지 않는다.
                            if ([IO.Directory]::Exists($child.Value)) { & $addLib $child.Value }
                        }
                    }
                }
            }
        }
        catch { }
    }

    return $libs.ToArray()
}

# 게임을 다른 라이브러리로 옮기면 예전 자리에 빈 "Destiny 2" 폴더나 매니페스트가
# 남아 있는 경우가 있다. 폴더가 있다는 것만으로 게임이 거기 있다고 단정하면 엉뚱한
# 경로를 잡고, 그 경로로 실행 옵션을 기록하면 Steam 이 없는 파일을 실행하려다 실패한다.
# (그 경우 steamfix 는 시작조차 못 하므로 로그도 남지 않는다)
# 그래서 destiny2.exe 가 실제로 들어 있는 폴더를 우선한다.
function Get-Destiny2Path {
    param([string]$SteamPath)

    $withGame    = @()
    $folderOnly  = @()

    foreach ($lib in (Get-SteamLibraries -SteamPath $SteamPath)) {
        $installDir = $null

        $acf = Join-Path $lib ('steamapps\appmanifest_{0}.acf' -f $script:AppId)
        if (Test-Path -LiteralPath $acf -PathType Leaf) {
            try {
                $text  = [System.IO.File]::ReadAllText($acf)
                $state = Find-VdfBlock -Text $text -Path @('AppState')
                if ($state) {
                    foreach ($e in (Get-VdfEntries -Text $text -Start $state.ContentStart -End $state.ContentEnd)) {
                        if ($e.Kind -eq 'value' -and [string]::Equals($e.Key, 'installdir', 'OrdinalIgnoreCase')) { $installDir = $e.Value }
                    }
                }
            }
            catch { }
        }
        # 매니페스트가 없어도 기본 폴더명으로 한 번 더 확인한다.
        $common = [IO.Path]::GetFullPath((Join-Path $lib 'steamapps\common'))
        $defaultDir = Join-Path $common $script:GameName
        $candidates = @()
        try {
            if (-not [string]::IsNullOrWhiteSpace($installDir) -and -not [IO.Path]::IsPathRooted($installDir)) {
                $commonTrim = $common.TrimEnd('\', '/')
                $candidate = [IO.Path]::GetFullPath([IO.Path]::Combine($commonTrim, $installDir)).TrimEnd('\', '/')
                if ($candidate.StartsWith($commonTrim + '\', 'OrdinalIgnoreCase')) { $candidates += $candidate }
            }
        } catch { }
        if ($candidates -notcontains $defaultDir) { $candidates += $defaultDir }
        foreach ($full in $candidates) {
            if (-not (Test-Path -LiteralPath $full -PathType Container)) { continue }
            if (Test-GameFilesPresent $full) { $withGame += $full }
            else { $folderOnly += $full }
        }
    }

    if ($withGame.Count   -gt 0) { return (Get-CanonicalPath -Path $withGame[0]) }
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

    $loginUsers = Join-Path $SteamPath 'config\loginusers.vdf'
    if (Test-Path -LiteralPath $loginUsers -PathType Leaf) {
        $users = $null
        try {
            $text = [IO.File]::ReadAllText($loginUsers)
            $users = Find-VdfBlock -Text $text -Path @('users')
        } catch {
            if ($LoginReadFailed) { $LoginReadFailed.Value = $true }
        }
        if ($users) {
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
    }

    $mostRecent = $null
    $bestRank   = 0
    $bestTs     = [long]::MinValue

    foreach ($dir in (Get-ChildItem -LiteralPath $userdata -Directory -ErrorAction SilentlyContinue)) {
        if ($dir.Name -eq '0' -or $dir.Name -notmatch '^[0-9]+$') { continue }
        $localConfig = Join-Path $dir.FullName 'config\localconfig.vdf'
        try {
            $configFile = Get-Item -LiteralPath $localConfig -Force -ErrorAction Stop
            if ($configFile.PSIsContainer) { continue }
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
        if ([char]::IsWhiteSpace($first) -or $token.Value.StartsWith('//')) { continue }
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

# 백업은 그냥 두면 한없이 쌓인다. 한 개가 250KB 쯤 되므로 최근 것만 남긴다.
function Remove-OldBackup {
    param([string]$Dir, [int]$Keep = 20, [string]$ProtectedPath)

    if (-not (Test-Path -LiteralPath $Dir)) { return 0 }
    # 시스템 시계가 과거로 조정됐어도 방금 만든 백업을 가장 먼저 보관한다.
    $files = @(Get-ChildItem -LiteralPath $Dir -Filter 'localconfig-*.vdf.bak' -File -ErrorAction SilentlyContinue |
               Sort-Object { [string]::Equals($_.FullName, $ProtectedPath, 'OrdinalIgnoreCase') }, LastWriteTimeUtc -Descending)
    $old = @($files | Select-Object -Skip $Keep)
    $removed = 0
    foreach ($f in $old) {
        try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $removed++ } catch { }
    }
    return $removed
}

function Move-LocalConfigBackup {
    param([string]$SourcePath, [string]$DestinationPath)
    [IO.File]::Move($SourcePath, $DestinationPath)
}

function Save-LocalConfig {
    param([string]$Path, [string]$Text, [ValidatePattern('^[0-9]+$')][string]$AccountId,
          [Parameter(Mandatory)][string]$ExpectedText, [byte[]]$ExpectedBytes)

    $Path = [IO.Path]::GetFullPath($Path)
    $dir = [IO.Path]::GetDirectoryName($Path)
    $id = [guid]::NewGuid().ToString('N')
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = Join-Path $script:StateDir ("localconfig-$AccountId-$stamp-$id.vdf.bak")
    $temp = Join-Path $dir ("localconfig-$id.tmp")
    # 교체와 동시에 그 순간의 원본을 같은 볼륨에 보관한다.
    $displaced = Join-Path $dir ("localconfig-$AccountId-$id.recovery")
    $pending = "$backup.pending"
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
        [void][IO.Directory]::CreateDirectory($script:StateDir)
        [IO.File]::WriteAllBytes($pending, $original.Bytes)
        [IO.File]::WriteAllText($temp, $Text, $original.Encoding)
        try {
            [IO.File]::Replace($temp, $Path, $displaced)
            $guard.Dispose()
            $guard = $null
            if (-not $bytesEqual.Equals($original.Bytes, [IO.File]::ReadAllBytes($displaced))) {
                throw '저장 순간에 다른 편집기의 변경과 충돌했습니다.'
            }
            Move-LocalConfigBackup -SourcePath $pending -DestinationPath $backup
        } catch {
            if ([IO.File]::Exists($displaced)) {
                $conflict = [IO.IOException]::new(("{0}{1}교체 직전 파일을 보존했습니다: {2}{1}현재 설정과 이 파일을 비교해 필요한 변경을 복구하세요." -f $_.Exception.Message, [Environment]::NewLine, $displaced))
                $conflict.Data['RecoveryPath'] = $displaced
                throw $conflict
            }
            throw
        }
        try { [IO.File]::Delete($displaced) } catch { }
    }
    finally {
        if ($guard) { $guard.Dispose() }
        Remove-Item -LiteralPath $temp, $pending -Force -ErrorAction SilentlyContinue
    }

    $removed = Remove-OldBackup -Dir $script:StateDir -Keep $script:BackupKeep -ProtectedPath $backup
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
        if (-not [IO.File]::Exists($Path)) { return '없음' }
        $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
        if (@($acl.Access | Where-Object AccessControlType -eq Deny).Count) { return '있음 — Deny 규칙 감지' }
        return '있음 — Deny 규칙 없음'
    } catch [System.Management.Automation.ItemNotFoundException] { return '없음' }
    catch { return '조회 불가(권한 제한 의심)' }
}

function Get-LogTailSummary {
    param([string]$Path)
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding UTF8 -Tail 10 -ErrorAction Stop)) {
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
        if (Test-Path -LiteralPath $exe) {
            $fi = Get-Item -LiteralPath $exe
            & $add ('steamfix.exe  : 있음 ({0:N0} bytes, {1}, 실행파일={2})' -f $fi.Length, $fi.LastWriteTime, (Test-IsExecutable -Path $exe))
            & $add ('  다운로드 출처 표시: {0}' -f $(if (Test-DownloadMarker -Path $exe) { '있음 (실행 차단 여부는 알 수 없음)' } else { '없음' }))
        }
        else { & $add 'steamfix.exe  : 없음  <-- 게임 폴더에 넣어야 함' }

        $log = Join-Path $GameDir 'steamfix.log'
        if (Test-Path -LiteralPath $log) {
            $lf = Get-Item -LiteralPath $log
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
        if (Test-Path -LiteralPath $log) {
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
        $zone = Get-Item -LiteralPath $Path -Stream 'Zone.Identifier' -ErrorAction Stop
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
    $result = [pscustomobject]@{ Checked = $false; Blocked = $null; Note = $null; File = $null }
    if (-not $GameDir) { return $result }
    $result.Checked = $true
    $exe = [IO.Path]::Combine($GameDir, $script:ExeName)
    $result.File = [IO.FileInfo]::new($exe)
    if (-not $result.File.Exists) {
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
    while ($timer.Elapsed.TotalSeconds -lt 20) {
        if (-not (Test-SteamRunning)) { return $true }
        [void][Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Windows.Threading.DispatcherPriority]::Background, [Action]{})
        if ($ShouldCancel -and (& $ShouldCancel)) { return $false }
        Start-Sleep -Milliseconds 100
    }
    return (-not (Test-SteamRunning))
}

function Get-Settings {
    if (-not [IO.File]::Exists($script:SettingsPath)) { return $null }
    try {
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
    [void][IO.Directory]::CreateDirectory($script:StateDir)
    $Settings | ConvertTo-Json | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
}

# ---------------------------------------------------------------------------
# 자체 검사
# ---------------------------------------------------------------------------

function Invoke-SelfTest {
    $testTempRoot = [IO.Path]::GetFullPath($env:TEMP)
    function Test-EmptyString {
        param($Value)
        return ($Value -is [string] -and $Value.Length -eq 0)
    }

    function Assert-Equal {
        param($Expected, $Actual, [string]$Name)
        $equal = if (Test-EmptyString $Expected) { Test-EmptyString $Actual } else { [string]$Expected -eq [string]$Actual }
        if ($equal) {
            Write-Host ("  [OK]   {0}" -f $Name) -ForegroundColor Green
            $script:tPass++
        }
        else {
            Write-Host ("  [FAIL] {0}" -f $Name) -ForegroundColor Red
            Write-Host ("         기대: <{0}>" -f $Expected)
            Write-Host ("         실제: <{0}>" -f $Actual)
            $script:tFail++
        }
    }

    # 판독 불가와 빈 옵션을 구분한다.
    function Assert-Null {
        param($Actual, [string]$Name)
        if ($null -eq $Actual) {
            Write-Host ("  [OK]   {0}" -f $Name) -ForegroundColor Green
            $script:tPass++
        }
        else {
            Write-Host ("  [FAIL] {0}" -f $Name) -ForegroundColor Red
            Write-Host  "         기대: <null>"
            Write-Host ("         실제: <{0}>" -f $Actual)
            $script:tFail++
        }
    }

    function Assert-Rejected {
        param([scriptblock]$Action, [string]$Name)
        $rejected = $false
        try { & $Action | Out-Null } catch { $rejected = $true }
        Assert-Equal $true $rejected $Name
    }

    $script:tPass = 0
    $script:tFail = 0
    Assert-Equal 0 (Compare-HelperVersion $script:AppVersion $HelperVersion.ToString()) "실행 버전과 업데이트 비교 버전 일치 ($script:AppVersion)"
    foreach ($case in @(
        @('1.0.5','2.0.0',-1), @('v2.0.0','2.0.0',0), @('2.0.0','2.0.1',-1),
        @('2.0.2','2.0.10',-1), @('2.1.0','2.0.9',1), @('2.000','2',0)
    )) {
        Assert-Equal $case[2] (Compare-HelperVersion $case[0] $case[1]) "버전 비교 $($case[0]) / $($case[1])"
    }
    Assert-Null (Compare-HelperVersion '2.x' '2.0.0') '잘못된 현재 버전 거부'
    Assert-Null (Compare-HelperVersion '2.0' 'v2..0') '잘못된 최신 버전 거부'
    foreach ($status in 301,302,303,307,308,200,201,304,404) {
        $response = [pscustomobject]@{ StatusCode = $status; Headers = @{ Location = '/releases/tag/v2.1.0' } }
        $location = Get-ReleaseRedirectLocation $response
        if ($status -in 200,201,304,404) { Assert-Null $location "HTTP $status 응답의 Location 무시" }
        else { Assert-Equal $response.Headers.Location $location "HTTP $status 릴리스 리다이렉트 허용" }
    }
    $response = [pscustomobject]@{ StatusCode = 302; Headers = @{ Location = 'https://user@github.com/SDS9386/D2FiX-helper/releases/tag/v2.1.0' } }
    Assert-Null (Get-ReleaseRedirectLocation $response) '사용자 정보가 있는 릴리스 주소 거부'
    $response.Headers.Location = 'https://@github.com/SDS9386/D2FiX-helper/releases/tag/v2.1.0'
    Assert-Null (Get-ReleaseRedirectLocation $response) '빈 사용자 정보가 있는 릴리스 주소 거부'
    $previousProtocol = [Net.ServicePointManager]::SecurityProtocol
    $previousUrl = $script:HelperReleasesLatestUrl
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::SystemDefault
        $script:HelperReleasesLatestUrl = 'invalid'
        [void](Get-LatestReleaseVersion)
        Assert-Equal 'SystemDefault' ([Net.ServicePointManager]::SecurityProtocol) '시스템 기본 TLS 정책 보존'
    } finally {
        [Net.ServicePointManager]::SecurityProtocol = $previousProtocol
        $script:HelperReleasesLatestUrl = $previousUrl
    }
    Initialize-Wpf
    Assert-Equal 'STA' ([Threading.Thread]::CurrentThread.GetApartmentState()) 'WPF STA 스레드'
    $testWindow = [Windows.Markup.XamlReader]::Parse((Get-MainWindowXaml))
    try {
        foreach ($controlName in 'cmbAccount','btnUpdate','btnApply','btnRemove','Card1','Card2','Card3','Banner','UpdateBar','LogDrawer','txtLaunch') {
            Assert-Equal $true ($null -ne $testWindow.FindName($controlName)) "WPF XAML 컨트롤 $controlName"
        }
        $testWindow.Icon = New-AppWindowIcon
        Assert-Equal $true ($testWindow.Icon.Width -gt 0) 'WPF 벡터 엠블럼 생성'
        $testWindow.Content.Measure([Windows.Size]::new(740, 700))
        $testWindow.Content.Arrange([Windows.Rect]::new(0, 0, 740, 700))
        $testCombo = $testWindow.FindName('cmbAccount')
        [void]$testCombo.ApplyTemplate()
        Assert-Equal $true ($testCombo.Template.FindName('PART_Popup',$testCombo) -is [Windows.Controls.Primitives.Popup]) '다크 계정 목록 템플릿'
        Assert-Equal 'Press' ($testCombo.Template.FindName('DropToggle',$testCombo).ClickMode) '계정 선택기는 누르는 즉시 열림'
        $testCombo.IsEnabled = $false
        Assert-Equal 0.45 ($testCombo.Template.FindName('ComboRoot',$testCombo).Opacity) '비활성 계정 선택기 밝기'
        $focusTrigger = $testCombo.Template.Triggers | Where-Object { $_.Property.Name -eq 'IsKeyboardFocusWithin' -and $_.Value }
        $focusSetter = $focusTrigger.Setters | Where-Object { $_.Property.Name -eq 'BorderBrush' -and $_.TargetName -eq 'KeyboardFocus' }
        Assert-Equal '#FFEEF3FA' ([string]$focusSetter.Value) '키보드 포커스 시 밝은 테두리'
    } finally { $testWindow.Close() }

    # 모달 표시와 외부 조회만 대체한 뒤, 실제 메인 창의 상태 갱신 및 클릭 처리기를 실행한다.
    & {
        $fixture = @{ Game = $false; Recovery = $false; Notices = @() }
        function Test-GameFilesPresent { return $fixture.Game }
        function Test-SteamFixFile { return [pscustomobject]@{ Checked = $true; Blocked = 'steamfix.exe 없음' } }
        function Get-RecoveryFiles { if ($fixture.Recovery) { 'C:\fixture\steamfix.dat' } }
        function Get-RunningDestinyFixProcesses {}
        function Get-LatestReleaseVersion {
            $nextVersion = '{0}.0.0' -f (([version]$script:AppVersion).Major + 1)
            return [pscustomobject]@{ Ok = $true; Version = $nextVersion; Url = 'https://example.invalid' }
        }
        function Wait-UpdateCheck {
            $watch = [Diagnostics.Stopwatch]::StartNew()
            while ($ui.UpdateCheckRunning -and $watch.Elapsed.TotalSeconds -lt 10) {
                [void]$form.Dispatcher.Invoke([Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action]{})
                Start-Sleep -Milliseconds 10
            }
        }
        function Show-Note { param($Text,$Title,$Icon); $fixture.Notices += $Text }
        function Show-WpfDialog {
            param($Window)
            $script:SteamPath = 'C:\fixture\Steam'
            $script:GameDir = 'C:\fixture\Game'
            try {
                & $refreshCurrent
                Assert-Equal '1단계 필요 — 설치 경로 확인' $lblStatus.Text '빈 게임 폴더는 경로 확인 우선'
                Assert-Equal $false $btnCopy.IsEnabled '빈 게임 폴더에서는 수동 복사 비활성화'
                $fixture.Game = $true
                $steam = $script:SteamPath
                $script:SteamPath = $null
                & $refreshCurrent
                Assert-Equal '1단계 필요 — 설치 경로 확인' $lblStatus.Text 'Steam 미탐지 시 경로 확인 우선'
                $fixture.Recovery = $true
                & $refreshCurrent
                Assert-Equal $true ($lblStatus.Text -like '권한 복구 필요*') '복구 차단은 경로 확인보다 우선'
                Assert-Equal $false ($btnApply.IsEnabled -or $btnCopy.IsEnabled -or $btnRemove.IsEnabled) '복구 중에는 실행 옵션 작업 비활성화'
                $fixture.Recovery = $false
                $script:SteamPath = $steam
                & $refreshCurrent
                Assert-Equal $true ($lblStatus.Text -like '2단계 필요*') '경로 확인 후 실행 파일 준비 안내'
                Assert-Equal $true $btnCopy.IsEnabled '계정을 못 찾으면 수동 복사 안내는 유지'
                Assert-Equal $false $btnApply.IsEnabled '계정 없이 자동 설정 비활성화'
                $click = [Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent)
                $btnUpdate.RaiseEvent($click)
                Wait-UpdateCheck
                Assert-Equal 'Visible' $UpdateBar.Visibility '신규 릴리스 배너 표시'
                Assert-Equal $true ($UpdateText.Text.Contains("(현재 v$script:AppVersion)")) '신규 릴리스 배너에 실행 중인 버전 표시'
                function Get-LatestReleaseVersion { return [pscustomobject]@{ Ok = $false; Error = '연결 실패' } }
                $btnUpdate.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                Wait-UpdateCheck
                Assert-Equal 'Collapsed' $UpdateBar.Visibility '재확인 실패 시 이전 업데이트 배너 숨김'
                Assert-Equal '' $ui.Release '재확인 실패 시 이전 링크 제거'
                Assert-Equal '연결 실패' $fixture.Notices[-1] '업데이트 실패 원인 표시'
                Assert-Equal $true $btnUpdate.IsEnabled '업데이트 실패 후 재시도 허용'
                function Get-LatestReleaseVersion { return [pscustomobject]@{ Ok = $true; Version = 'v2.x' } }
                $btnUpdate.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                Wait-UpdateCheck
                Assert-Equal 'Collapsed' $UpdateBar.Visibility '비교 불가 버전은 업데이트 배너 숨김'
                Assert-Equal '릴리스 버전 형식을 확인할 수 없습니다.' $fixture.Notices[-1] '비교 불가 버전 안내'
                function Get-LatestReleaseVersion {
                    param($Check)
                    $timer = [Diagnostics.Stopwatch]::StartNew()
                    while (-not $Check.Cancelled -and $timer.Elapsed.TotalSeconds -lt 3) { Start-Sleep -Milliseconds 10 }
                    $Check.SawCancel = $Check.Cancelled
                }
                $btnUpdate.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                $fixture.Check = $ui.Check
            }
            finally { $Window.Close() }
        }
        $priorSteam = $script:SteamPath
        $priorGame = $script:GameDir
        $priorAccount = $script:SelectedAccountId
        try {
            Show-MainWindow
            Assert-Equal $true $fixture.Check.SawCancel '창을 닫으면 진행 중인 업데이트 확인 취소'
            Assert-Equal 2 $fixture.Notices.Count '창을 닫은 뒤 추가 알림 없음'
        }
        finally {
            $script:SteamPath = $priorSteam
            $script:GameDir = $priorGame
            $script:SelectedAccountId = $priorAccount
        }
    }
    Assert-Equal $false (Test-EmptyString $null) '판독 실패는 빈 문자열 단정에서 거부'
    Assert-Equal $true (Test-EmptyString '') '길이가 0인 실제 문자열만 빈 옵션으로 인정'

    Write-Host "`n== VDF 문자열 이스케이프 ==" -ForegroundColor Cyan
    Assert-Equal '"\"C:\\Games\\steamfix.exe\" %command%"' `
        (ConvertTo-VdfString -Value '"C:\Games\steamfix.exe" %command%') '경로와 따옴표 이스케이프'
    Assert-Equal '"a\tb\nc"' `
        (ConvertTo-VdfString -Value ("a`tb`nc")) '탭과 줄바꿈 이스케이프'
    Assert-Equal '"C:\\new\\test"' `
        (ConvertTo-VdfString -Value 'C:\new\test') '역슬래시 뒤 n/t 경로 이스케이프'

    Write-Host "`n== 구조 파서 (미끼 앱 ID 포함) ==" -ForegroundColor Cyan
    # 실제 localconfig.vdf 와 동일하게, apps 섹션보다 앞에 같은 앱 ID가
    # 스칼라 값으로 등장하는 상황을 재현한다.
    $testDialog = [Windows.Markup.XamlReader]::Parse((Get-HelperDialogXaml))
    try {
        $closeButton = $testDialog.FindName('CloseDialog')
        $available = [Windows.Size]::new(540, 600)
        $testDialog.Content.Measure($available)
        $testDialog.Content.Arrange([Windows.Rect]::new(0, 0, 540, 600))
        Assert-Equal $true ($testDialog.SizeToContent -eq 'Height' -and $closeButton.ActualHeight -gt 0) '안내 창은 96 DPI 논리 단위로 컨트롤 배치'
        $height = $closeButton.DesiredSize.Height
        $closeButton.FontSize *= 2
        $closeButton.Measure($available)
        Assert-Equal $true ($closeButton.DesiredSize.Height -gt $height) '안내 창 닫기 버튼이 글꼴 크기에 맞춰 조정됨'
    } finally { $testDialog.Close() }

    # 실제 창과 클립보드를 사용하지 않고 진단 편집 및 오류 복사 동작을 확인한다.
    & {
        $dialogTest = @{ Copied = ''; Directory = 'C:\fixture\private' }
        function Set-DialogClipboardText { param($Text) $dialogTest.Copied = $Text }
        function Test-SteamFixFile { [pscustomobject]@{ Checked = $true; Note = '검사 완료' } }
        function Show-WpfDialog {
            param($Window)
            try {
                $box = $Window.FindName('BodyBox')
                $hint = $Window.FindName('PrivacyHint')
                $copyButton = $Window.FindName('Copy')
                if ($Window.Title -eq '오류') {
                    Assert-Equal $true $box.IsReadOnly '오류 설명은 읽기 전용'
                    Assert-Equal '오류 복사' $copyButton.Content '오류 복사 버튼 표시'
                } else {
                    Assert-Equal $false $box.IsReadOnly '진단 정보 사본은 직접 편집 가능'
                    $box.Text = '편집한 내용'
                    $Window.FindName('Check').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    Assert-Equal $false $box.Text.Contains($dialogTest.Directory) '파일 확인 시 지운 경로를 진단 사본에 다시 넣지 않음'
                    $Window.Content.Measure([Windows.Size]::new(400, 320))
                    $Window.Content.Arrange([Windows.Rect]::new(0, 0, 400, 320))
                    Assert-Equal $true ($box.ActualHeight -gt 0 -and $copyButton.ActualHeight -gt 0) '작은 진단 창에서도 본문과 복사 버튼 표시'
                }
                $copyButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                if (-not $box.IsReadOnly) {
                    Assert-Equal 'Visible' $hint.Visibility '파일 확인 및 복사 후에도 개인정보 안내 유지'
                }
            } finally { $Window.Close() }
        }
        Show-DiagnosticWindow -Report $dialogTest.Directory -GameDir $dialogTest.Directory
        Assert-Equal ('편집한 내용' + [Environment]::NewLine + '[파일 확인] 검사 완료') $dialogTest.Copied '편집한 진단 사본 복사'
        Show-Failure -Text '실패' -Detail '상세 정보'
        Assert-Equal ('실패' + [Environment]::NewLine + '상세 정보') $dialogTest.Copied '오류 설명과 상세 정보 함께 복사'
    }

    $sample = @"
"UserLocalConfigStore"
{
	"Stats"
	{
		"1085660"		"deadbeef1085660"
	}
	"Software"
	{
		"Valve"
		{
			"Steam"
			{
				"apps"
				{
					"1623730"
					{
						"LaunchOptions"		"-DX12"
					}
					"1085660"
					{
						"Playtime"		"31"
					}
				}
			}
		}
	}
}
"@

    $apps = Find-VdfBlock -Text $sample -Path @('UserLocalConfigStore', 'Software', 'Valve', 'Steam', 'apps')
    Assert-Equal $true ($null -ne $apps) 'apps 섹션 탐색'

    $appKeys = @()
    foreach ($e in (Get-VdfEntries -Text $sample -Start $apps.ContentStart -End $apps.ContentEnd)) {
        if ($e.Kind -eq 'block') { $appKeys += $e.Key }
    }
    Assert-Equal '1623730,1085660' ($appKeys -join ',') 'apps 하위 블록만 열거'

    $urlSample = 'UserLocalConfigStore { Software { Valve { Steam { apps { // }' + [Environment]::NewLine +
                 '1 { Url http://host } 1085660 { LaunchOptions "-old" } } } } } }'
    Assert-Equal '-old' (Get-LaunchOptions -Text $urlSample) '주석과 따옴표 없는 URL 뒤의 앱 설정 읽기'
    Assert-Equal ($urlSample.Replace('-old', '-new')) (Set-LaunchOptionsText $urlSample '-new') 'URL 뒤의 기존 앱을 중복 삽입 없이 수정'

    # 문화권별 문자열 비교가 무시할 수 있는 문자도 별도 키나 파일 이름의 일부다.
    $similarKeys = 'UserLocalConfigStore { Software { Valve { Steam { apps { 108' + [char]0x200C +
                   '5660 {} 1085660 { Launch' + [char]0x200C + 'Options "-keep" launchoptions "-old" } } } } } }'
    $editedKeys = Set-LaunchOptionsText $similarKeys '-new'
    Assert-Equal $true ([string]::Equals($editedKeys, $similarKeys.Replace('-old','-new'), 'Ordinal')) '비슷한 앱 ID와 실행 옵션 키를 원문 그대로 보존'

    Write-Host "`n== 실행 옵션 기록 ==" -ForegroundColor Cyan
    $launch = New-LaunchString -GameDir 'C:\Program Files (x86)\Steam\steamapps\common\Destiny 2'
    Assert-Equal '"C:\Program Files (x86)\Steam\steamapps\common\Destiny 2\steamfix.exe" %command%' $launch '실행 옵션 문자열 생성'

    $updated = Set-LaunchOptionsText -Text $sample -NewValue $launch
    Assert-Equal $true ($updated -match '"LaunchOptions"\s+"\\"C:\\\\Program Files') '신규 LaunchOptions 삽입'
    Assert-Equal $true ($updated -match '"deadbeef1085660"') '미끼 스칼라 값 보존'
    Assert-Equal $true ($updated -match '"LaunchOptions"\s+"-DX12"') '다른 게임 실행 옵션 보존'

    # 삽입한 결과를 다시 파싱해서 왕복 검증
    $tmp = Join-Path $testTempRoot ('d2sfh-selftest-{0}.vdf' -f ([guid]::NewGuid().ToString('N')))
    [System.IO.File]::WriteAllText($tmp, $updated, (New-Object System.Text.UTF8Encoding($false)))
    Assert-Equal $launch (Get-LaunchOptions -LocalConfigPath $tmp) '기록 후 다시 읽기(왕복)'

    # 같은 파일에 두 번 적용해도 중복되지 않아야 한다
    $twice = Set-LaunchOptionsText -Text $updated -NewValue $launch
    [System.IO.File]::WriteAllText($tmp, $twice, (New-Object System.Text.UTF8Encoding($false)))
    Assert-Equal $launch (Get-LaunchOptions -LocalConfigPath $tmp) '두 번 적용해도 값 유지'
    Assert-Equal 2 ([regex]::Matches($twice, '"LaunchOptions"').Count) 'LaunchOptions 키 중복 없음'

    # \t, \n, C:\new\test 왕복 검증
    foreach ($pair in @(
        @{ Val = ("opt`t1`n2"); Label = 'VDF 탭·줄바꿈 왕복' },
        @{ Val = 'C:\new\test'; Label = 'VDF C:\new\test 왕복' }
    )) {
        $vdfRound = Set-LaunchOptionsText -Text $sample -NewValue $pair.Val
        [System.IO.File]::WriteAllText($tmp, $vdfRound, (New-Object System.Text.UTF8Encoding($false)))
        Assert-Equal $pair.Val (Get-LaunchOptions -LocalConfigPath $tmp) $pair.Label
    }
    $upperEscVdf = $sample -replace '"Playtime"\s+"31"', '"LaunchOptions"		"\N\T"'
    [System.IO.File]::WriteAllText($tmp, $upperEscVdf, (New-Object System.Text.UTF8Encoding($false)))
    Assert-Equal 'NT' (Get-LaunchOptions -LocalConfigPath $tmp) '대문자 \N/\T 는 리터럴 유지'
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue

    Write-Host "`n== 기존 옵션 병합 / 제거 ==" -ForegroundColor Cyan
    Assert-Equal '"C:\D2\steamfix.exe" %command% -windowed' `
        (Merge-LaunchOptions -Existing '-windowed' -SteamFixPart '"C:\D2\steamfix.exe" %command%') '기존 옵션 뒤에 유지'
    Assert-Equal '"C:\New\steamfix.exe" %command%' `
        (Merge-LaunchOptions -Existing '"C:\Old\steamfix.exe" %command%' -SteamFixPart '"C:\New\steamfix.exe" %command%') '이전 경로 교체'
    Assert-Equal '-windowed' `
        (Remove-SteamFixFromOptions -Existing '"C:\D2\steamfix.exe" %command% -windowed') '제거 후 사용자 옵션 유지'
    Assert-Equal '' `
        (Remove-SteamFixFromOptions -Existing '"C:\D2\steamfix.exe" %command%') '전체 제거'
    Assert-Equal '-DX12' `
        (Remove-SteamFixFromOptions -Existing '-DX12') 'steamfix 없으면 그대로 둠'
    $otherExe = '"C:\D2\steamfix' + [char]0x200C + '.exe" %command% -dx12'
    Assert-Equal $otherExe (Remove-SteamFixFromOptions $otherExe) '파일 이름이 비슷한 다른 실행기 보존'
    Assert-Rejected { Remove-SteamFixFromOptions "$launch $launch -novid" } '중복 실행 경로를 일부만 제거하고 완료로 처리하지 않음'
    $otherDir = 'C:\D2' + [char]0x200C + '\steamfix.exe'
    Assert-Equal '경로 변경' (Get-ApplyRecoveryAction '"C:\D2\steamfix.exe" %command%' $otherDir) '이름이 비슷한 다른 게임 폴더 구분'

    Write-Host "`n== 게임 폴더 탐지 (라이브러리를 옮긴 경우) ==" -ForegroundColor Cyan
    # 게임을 다른 라이브러리로 옮기면 예전 자리에 빈 폴더와 매니페스트가 남을 수 있다.
    # 폴더 존재만 보면 그 빈 폴더를 잡아 실행 옵션이 엉뚱한 곳을 가리키게 된다.
    $fakeRoot = Join-Path $testTempRoot ('d2sfh-move-{0}' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    $oldLib   = Join-Path $fakeRoot 'Steam'
    $newLib   = Join-Path $fakeRoot 'New[1]Drive'
    New-Item -ItemType Directory -Path (Join-Path $oldLib 'steamapps\common\Destiny 2') -Force | Out-Null   # 빈 껍데기
    New-Item -ItemType Directory -Path (Join-Path $newLib 'steamapps\common\Destiny 2') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $newLib 'steamapps\common\Destiny 2\destiny2.exe') -Value 'MZ' -Encoding Ascii

    $escOld = $oldLib -replace '\\', '\\'
    $escNew = $newLib -replace '\\', '\\'
    $lf = '"libraryfolders"' + "`r`n{`r`n" +
          "`t`"0`"`r`n`t{`r`n`t`t`"path`"`t`t`"$escOld`"`r`n`t}`r`n" +
          "`t`"1`"`r`n`t{`r`n`t`t`"path`"`t`t`"$escNew`"`r`n`t}`r`n}"
    [System.IO.File]::WriteAllText((Join-Path $oldLib 'steamapps\libraryfolders.vdf'), $lf, (New-Object System.Text.UTF8Encoding($false)))
    # 옛 라이브러리에만 매니페스트가 남아 있는 상황
    $acfText = '"AppState"' + "`r`n{`r`n`t`"installdir`"`t`t`"Destiny 2`"`r`n}"
    [System.IO.File]::WriteAllText((Join-Path $oldLib 'steamapps\appmanifest_1085660.acf'), $acfText, (New-Object System.Text.UTF8Encoding($false)))

    $detected = Get-Destiny2Path -SteamPath $oldLib
    Assert-Equal (Join-Path $newLib 'steamapps\common\Destiny 2') $detected '빈 껍데기 대신 게임이 실제로 있는 폴더를 고름'
    Assert-Equal $true  (Test-GameFilesPresent -GameDir (Join-Path $newLib 'steamapps\common\Destiny 2')) '게임 있는 폴더는 present'
    Assert-Equal $false (Test-GameFilesPresent -GameDir (Join-Path $oldLib 'steamapps\common\Destiny 2')) '빈 껍데기는 absent'
    Assert-Equal $false (Test-GameFilesPresent -GameDir '') '경로가 없으면 absent'

    # steamfix 는 자기 옆에 로그를 만들지 못하면 시작하자마자 죽는다(종료 코드 11).
    Assert-Equal $true  (Test-FolderWritable -Path (Join-Path $newLib 'steamapps\common\Destiny 2')) '쓸 수 있는 폴더는 writable'
    Assert-Equal $false (Test-FolderWritable -Path 'Z:\없는드라이브\게임') '없는 경로는 not writable'
    Assert-Equal $false (Test-FolderWritable -Path '') '빈 경로는 not writable'
    Assert-Equal 0 (@(Get-ChildItem -LiteralPath (Join-Path $newLib 'steamapps\common\Destiny 2') -Force -Filter '.d2sfh-write-*').Count) '쓰기 검사 파일을 남기지 않음'

    # 대소문자·끝 슬래시가 다른 중복 라이브러리 제거 및 파일 잠금 시 폴백
    $escOldLower = ($oldLib.ToLower() + '\') -replace '\\', '\\'
    $lfDup = '"libraryfolders"' + "`r`n{`r`n" +
             "`t`"0`"`r`n`t{`r`n`t`t`"path`"`t`t`"$escOldLower`"`r`n`t}`r`n" +
             "`t`"1`"`r`n`t{`r`n`t`t`"path`"`t`t`"$escNew`"`r`n`t}`r`n}"
    $lfPath = Join-Path $oldLib 'steamapps\libraryfolders.vdf'
    [System.IO.File]::WriteAllText($lfPath, $lfDup, (New-Object System.Text.UTF8Encoding($false)))
    Assert-Equal 2 (@(Get-SteamLibraries -SteamPath $oldLib).Count) '대소문자·끝 슬래시가 다른 라이브러리 중복 제거'
    [IO.File]::WriteAllText($lfPath, $lfDup.Replace($escOldLower, 'C:\\bad|path'))
    Assert-Equal $newLib @(Get-SteamLibraries -SteamPath $oldLib)[1] '잘못된 항목 뒤의 정상 라이브러리 탐지'
    [IO.File]::WriteAllText($lfPath, $lfDup)

    $lfLock = [IO.File]::Open($lfPath, 'Open', 'Read', 'None')
    try {
        $lockedLibs = @(Get-SteamLibraries -SteamPath $oldLib)
        Assert-Equal 1 $lockedLibs.Count 'libraryfolders.vdf 잠금 시 기본 Steam 경로로 폴백'
    } finally { $lfLock.Dispose() }

    $acfLockPath = Join-Path $oldLib 'steamapps\appmanifest_1085660.acf'
    $outside = [IO.Directory]::CreateDirectory((Join-Path $newLib 'steamapps\outside')).FullName
    [IO.File]::WriteAllText((Join-Path $outside 'destiny2.exe'), 'fixture')
    $newManifest = Join-Path $newLib 'steamapps\appmanifest_1085660.acf'
    [IO.File]::WriteAllText($newManifest, '"AppState" { "installdir" "previous-name" }')
    Assert-Equal (Join-Path $newLib 'steamapps\common\Destiny 2') (Get-Destiny2Path $newLib) '매니페스트 경로가 사라져도 같은 라이브러리의 게임 탐지'
    foreach ($unsafe in @('..\outside', $outside, '.\', './', 'foo\..\', '   ')) {
        [IO.File]::WriteAllText($newManifest, ('"AppState" { "installdir" ' + (ConvertTo-VdfString $unsafe) + ' }'))
        Assert-Equal (Join-Path $newLib 'steamapps\common\Destiny 2') (Get-Destiny2Path $newLib) "범위 밖 installdir 기본 경로 복구: $unsafe"
    }
    [IO.File]::WriteAllText((Join-Path $newLib 'steam.exe'), 'fixture')
    Assert-Equal $newLib (Select-SteamPath @('', $oldLib, $newLib)) '실행 파일 없는 과거 Steam 경로 건너뛰기'
    Assert-Equal $newLib (Select-SteamPath @('C:\bad|path', $newLib)) '잘못된 문자가 있는 Steam 후보에서 다음 설치로 전환'
    & {
        function Test-Path { throw '취소 후 경로 조회' }
        Assert-Equal $false (Stop-SteamClient 'C:\fixture' -ShouldCancel { $true }) '창 닫기 요청 시 Steam 종료 즉시 중단'
    }
    Assert-Equal $false (Stop-SteamClient '   ') '종료 요청에 Steam 경로가 없으면 바로 실패'
    [IO.File]::WriteAllText((Join-Path $oldLib 'steam.exe'), 'fixture')
    Assert-Equal $oldLib (Select-SteamPath @($oldLib, $newLib)) '유효한 Steam 후보 간 우선순위 보존'
    $acfLock = [IO.File]::Open($acfLockPath, 'Open', 'Read', 'None')
    try {
        $detectedLocked = Get-Destiny2Path -SteamPath $oldLib
        Assert-Equal (Join-Path $newLib 'steamapps\common\Destiny 2') $detectedLocked 'appmanifest 잠금 시 예외 없이 기본 폴더명으로 폴백'
    } finally { $acfLock.Dispose() }

    Remove-Item -LiteralPath $fakeRoot -Recurse -Force -ErrorAction SilentlyContinue

    Write-Host "`n== 실행 옵션에서 실행 파일 경로 뽑기 ==" -ForegroundColor Cyan
    Assert-Equal 'C:\Games\Destiny 2\steamfix.exe' `
        (Get-LaunchOptionExePath -Options '"C:\Games\Destiny 2\steamfix.exe" %command%') '따옴표로 감싼 경로'
    # 따옴표가 빠지면 스팀은 공백 앞까지를 실행 파일로 본다. 그래서 실패한다.
    Assert-Equal 'C:\Games\Destiny' `
        (Get-LaunchOptionExePath -Options 'C:\Games\Destiny 2\steamfix.exe %command%') '따옴표 없으면 공백에서 잘림(실제 실패 재현)'
    Assert-Equal 'D:\D2\steamfix.exe' `
        (Get-LaunchOptionExePath -Options '   "D:\D2\steamfix.exe"  %command% -DX12') '앞쪽 공백과 뒤 인자 무시'
    Assert-Null (Get-LaunchOptionExePath -Options '') '빈 옵션은 null'
    Assert-Null (Get-LaunchOptionExePath -Options $null) 'null 옵션은 null'

    Write-Host "`n== 진단 정보 생성 ==" -ForegroundColor Cyan
    $diagRoot = Join-Path $testTempRoot ('d2sfh-diag-{0}' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    $diagGame = Join-Path $diagRoot 'steamapps\common\Destiny 2'
    New-Item -ItemType Directory -Path (Join-Path $diagRoot 'steamapps') -Force | Out-Null
    New-Item -ItemType Directory -Path $diagGame -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $diagGame 'destiny2.exe') -Value 'MZ' -Encoding Ascii

    $report = Get-DiagnosticReport -SteamPath $diagRoot -GameDir $diagGame -Accounts @()
    Assert-Equal $true ($report -match '진단 정보')            '머리말 포함'
    Assert-Equal $true ($report -match 'destiny2\.exe\s*:\s*있음') '게임 파일 있음으로 보고'
    Assert-Equal $true ($report -match '쓰기 권한\s*:\s*있음')  '쓰기 권한 있음으로 보고'
    Assert-Equal $true ($report -match 'steamfix\.exe\s*:\s*없음') 'steamfix 없음으로 보고'
    Assert-Equal $true ($report -match 'steamfix\.log\s*:\s*없음') '로그 없음으로 보고'
    Assert-Equal $false ($report -match '비밀번호|password')     '민감한 항목 없음'

    # 인터넷에서 받은 파일 표시(Zone.Identifier) 감지와 해제
    $blockTarget = Join-Path $diagGame 'steamfix.exe'
    Set-Content -LiteralPath $blockTarget -Value 'MZ' -Encoding Ascii
    Assert-Equal $false (Test-DownloadMarker -Path $blockTarget) '출처 표시 없음'
    Set-Content -LiteralPath $blockTarget -Stream 'Zone.Identifier' -Value "[ZoneTransfer]`r`nZoneId=3" -Encoding Ascii
    Assert-Equal $true  (Test-DownloadMarker -Path $blockTarget) '다운로드 출처 표시 확인'
    Remove-Item -LiteralPath $blockTarget -Stream 'Zone.Identifier'
    Assert-Equal $true  ([IO.File]::Exists($blockTarget)) '임시 출처 표시 제거 후 본 파일 보존'
    Assert-Equal $false (Test-DownloadMarker -Path $blockTarget) '제거 후 표시 없음'
    Assert-Equal $false (Test-DownloadMarker -Path (Join-Path $diagGame '없는파일.exe')) '없는 파일은 차단 아님'

    $avOk = $true
    $avResult = $null
    try { $avResult = Get-InstalledAntivirus } catch { $avOk = $false }
    Assert-Equal $true  $avOk                    '백신 조회가 예외 없이 끝남'
    Assert-Equal $true  ($avResult -is [array])  '항목이 하나여도 배열로 반환'

    Remove-Item -LiteralPath $diagRoot -Recurse -Force -ErrorAction SilentlyContinue

    Write-Host "`n== 백업 정리 ==" -ForegroundColor Cyan
    $bakDir = Join-Path $testTempRoot ('d2sfh-bak-{0}' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    New-Item -ItemType Directory -Path $bakDir -Force | Out-Null
    # 오래된 것부터 25개를 만든다. 시각을 직접 지정해 순서를 확실히 한다.
    for ($n = 1; $n -le 25; $n++) {
        $f = Join-Path $bakDir ('localconfig-123456789-{0:D2}.vdf.bak' -f $n)
        Set-Content -LiteralPath $f -Value "backup $n" -Encoding UTF8
        (Get-Item -LiteralPath $f).LastWriteTime = (Get-Date).AddMinutes(-100 + $n)
    }
    # 정리 대상이 아닌 파일도 하나 섞어둔다
    Set-Content -LiteralPath (Join-Path $bakDir 'settings.json') -Value '{}' -Encoding UTF8

    $removed = Remove-OldBackup -Dir $bakDir -Keep 20
    $left    = @(Get-ChildItem -LiteralPath $bakDir -Filter 'localconfig-*.vdf.bak' -File)
    Assert-Equal 5  $removed      '25개 중 5개 삭제'
    Assert-Equal 20 $left.Count   '20개 보관'
    Assert-Equal $true ($left.Name -contains 'localconfig-123456789-25.vdf.bak') '가장 최근 백업 보존'
    Assert-Equal $false ($left.Name -contains 'localconfig-123456789-01.vdf.bak') '가장 오래된 백업 삭제'
    Assert-Equal $true (Test-Path -LiteralPath (Join-Path $bakDir 'settings.json')) '백업이 아닌 파일은 건드리지 않음'
    Assert-Equal 0 (Remove-OldBackup -Dir $bakDir -Keep 20) '이미 정리된 폴더는 변화 없음'
    Remove-Item -LiteralPath $bakDir -Recurse -Force -ErrorAction SilentlyContinue

    Write-Host "`n== 내려받은 파일 형식 검사 ==" -ForegroundColor Cyan
    Assert-Equal $true (Test-IsExecutable -Path (Join-Path $env:WINDIR 'notepad.exe')) '실행 파일을 실행 파일로 판정'
    $notExe = Join-Path $testTempRoot ('d2sfh-notexe-{0}.exe' -f ([guid]::NewGuid().ToString('N')))
    Set-Content -LiteralPath $notExe -Value '<html>404 Not Found</html>' -Encoding UTF8
    Assert-Equal $false (Test-IsExecutable -Path $notExe) 'HTML 오류 페이지를 걸러냄'
    Remove-Item $notExe -Force -ErrorAction SilentlyContinue
    Assert-Equal $false (Test-IsExecutable -Path 'C:\존재하지\않는\경로.exe') '없는 파일은 false'

    Write-Host "`n== 파서 경계 ==" -ForegroundColor Cyan
    Assert-Null (Find-VdfBlock -Text $sample -Path @('UserLocalConfigStore', 'Software', '없는키')) '없는 경로는 null'
    Assert-Null (Find-VdfBlock -Text '' -Path @('UserLocalConfigStore')) '빈 텍스트는 null'
    Assert-Equal '"\\"' (ConvertTo-VdfString -Value '\') '역슬래시 한 개'
    Assert-Equal '"\""' (ConvertTo-VdfString -Value '"') '따옴표 한 개'
    Assert-Equal '""'   (ConvertTo-VdfString -Value '') '빈 값'

    # 하위 블록을 토큰 단위로 훑으면 손자 키를 형제로 착각한다. 짝이 맞는 닫는 괄호까지
    # 건너뛰어야 한다(속도 때문에 고친 적이 있는 부분이라 검사로 못 박아 둔다).
    $nested = @"
"root"
{
    "a"
    {
        "inner"
        {
            "deep"      "1"
        }
        "x"     "2"
    }
    "b"     "3"
    "c"
    {
    }
}
"@
    $rootBlk = Find-VdfBlock -Text $nested -Path @('root')
    $kinds = @()
    foreach ($e in (Get-VdfEntries -Text $nested -Start $rootBlk.ContentStart -End $rootBlk.ContentEnd)) {
        $kinds += ('{0}:{1}' -f $e.Key, $e.Kind)
    }
    Assert-Equal 'a:block,b:value,c:block' ($kinds -join ',') '손자 키를 형제로 세지 않음'
    $innerBlk = Find-VdfBlock -Text $nested -Path @('root', 'a', 'inner')
    Assert-Equal '1' (@(Get-VdfEntries -Text $nested -Start $innerBlk.ContentStart -End $innerBlk.ContentEnd)[0].Value) '세 단계 아래 값 읽기'
    $emptyBlk = Find-VdfBlock -Text $nested -Path @('root', 'c')
    Assert-Equal 0 (@(Get-VdfEntries -Text $nested -Start $emptyBlk.ContentStart -End $emptyBlk.ContentEnd).Count) '빈 블록은 항목 없음'

    Write-Host "`n== 실행 옵션 읽기: 빈 값과 읽기 실패를 구분 ==" -ForegroundColor Cyan
    # 호출부는 $null 을 '구조를 읽지 못했다'는 오류로 다루고 '' 는 정상으로 본다.
    # 이 둘이 섞이면 정상 파일을 오류로 알리거나 그 반대가 된다.
    $writeTmp = {
        param([string]$Content)
        $p = Join-Path $testTempRoot ('d2sfh-t-{0}.vdf' -f ([guid]::NewGuid().ToString('N')))
        [System.IO.File]::WriteAllText($p, $Content, (New-Object System.Text.UTF8Encoding($false)))
        return $p
    }
    $emptyApps = @"
"UserLocalConfigStore"
{
    "Software"
    {
        "Valve"
        {
            "Steam"
            {
                "apps"
                {
                }
            }
        }
    }
}
"@
    $tEmpty  = & $writeTmp $emptyApps
    $tNoKey  = & $writeTmp $sample
    $tBroken = & $writeTmp '"UserLocalConfigStore"'
    Assert-Equal '' (Get-LaunchOptions -LocalConfigPath $tEmpty) '앱 블록이 없으면 빈 문자열'
    Assert-Equal '' (Get-LaunchOptions -LocalConfigPath $tNoKey) 'LaunchOptions 키가 없으면 빈 문자열'
    Assert-Null     (Get-LaunchOptions -LocalConfigPath $tBroken) '구조를 못 읽으면 null'

    Write-Host "`n== 실행 옵션 쓰기: 앱 블록 신설과 줄바꿈 ==" -ForegroundColor Cyan
    $probeOpt = '"D:\D2\steamfix.exe" %command%'
    $newBlock = Set-LaunchOptionsText -Text $emptyApps -NewValue $probeOpt
    $tNew     = & $writeTmp $newBlock
    Assert-Equal $probeOpt (Get-LaunchOptions -LocalConfigPath $tNew) '앱 블록을 새로 만들어 기록'
    Assert-Equal 1 ([regex]::Matches($newBlock, '"1085660"').Count) '앱 블록을 한 번만 만듦'

    # 실제 파일은 CRLF 다. 오프셋 계산이 줄바꿈 길이에 흔들리지 않아야 한다.
    $crlfText = Set-LaunchOptionsText -Text ($sample -replace "`n", "`r`n") -NewValue $probeOpt
    $tCrlf    = & $writeTmp $crlfText
    Assert-Equal $probeOpt (Get-LaunchOptions -LocalConfigPath $tCrlf) 'CRLF 파일에서도 왕복'
    Assert-Equal $false ($crlfText -match '(?<!\r)\n') 'CRLF 문서에 LF를 섞지 않음'
    foreach ($source in @($sample, $emptyApps)) {
        $lfText = Set-LaunchOptionsText -Text ($source.Replace("`r`n", "`n") + "`n") -NewValue $probeOpt
        Assert-Equal $false ($lfText.Contains("`r")) 'LF 문서에 앱이나 실행 옵션을 추가할 때 LF 유지'
    }

    $threwNoApps = $false
    try { [void](Set-LaunchOptionsText -Text "`"UserLocalConfigStore`"`n{`n}" -NewValue $probeOpt) }
    catch { $threwNoApps = $true }
    Assert-Equal $true $threwNoApps 'apps 섹션이 없으면 예외로 알림'

    foreach ($p in @($tEmpty, $tNoKey, $tBroken, $tNew, $tCrlf)) { Remove-Item $p -Force -ErrorAction SilentlyContinue }

    Write-Host "`n== 병합 / 제거 추가 경우 ==" -ForegroundColor Cyan
    Assert-Equal '"C:\New\steamfix.exe" %command% -windowed' `
        (Merge-LaunchOptions -Existing '"C:\Old\steamfix.exe" %command% -windowed' `
                             -SteamFixPart '"C:\New\steamfix.exe" %command%') '경로는 교체하고 사용자 옵션은 유지'
    Assert-Equal '"C:\New\steamfix.exe" %command%' `
        (Merge-LaunchOptions -Existing 'C:\Old\steamfix.exe %command%' `
                             -SteamFixPart '"C:\New\steamfix.exe" %command%') '따옴표 없이 저장된 옛 설정도 교체'
    Assert-Equal '"C:\New\steamfix.exe" %command%' `
        (Merge-LaunchOptions -Existing '' -SteamFixPart '"C:\New\steamfix.exe" %command%') '기존이 비어 있으면 그대로'
    Assert-Equal '-DX12' (Remove-SteamFixFromOptions -Existing 'C:\D2\steamfix.exe %command% -DX12') '따옴표 없는 설정도 제거'
    Assert-Equal ''      (Remove-SteamFixFromOptions -Existing '') '빈 값은 빈 값'

    Write-Host "`n== 계정 목록 (가짜 userdata) ==" -ForegroundColor Cyan
    # MostRecent 키가 없는 Steam 버전이 있어 AutoLogin 도 함께 본다. 그 분기를 못 박는다.
    $accRoot = Join-Path $testTempRoot ('d2sfh-acc-{0}' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    foreach ($id in @('11111111', '22222222', '44444444', '0')) {
        New-Item -ItemType Directory -Path (Join-Path $accRoot "userdata\$id\config") -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $accRoot "userdata\$id\config\localconfig.vdf") -Value '"UserLocalConfigStore"' -Encoding UTF8
    }
    New-Item -ItemType Directory -Path (Join-Path $accRoot 'userdata\33333333') -Force | Out-Null   # config 폴더 없음
    New-Item -ItemType Directory -Path (Join-Path $accRoot 'config') -Force | Out-Null
    $loginUsers = @"
"users"
{
    "76561197971376839"
    {
        "AccountName"       "old_account"
    }
    "76561197982487950"
    {
        "PersonaName"       "가디언"
        "AutoLogin"     "1"
    }
}
"@
    [System.IO.File]::WriteAllText((Join-Path $accRoot 'config\loginusers.vdf'), $loginUsers,
                                   (New-Object System.Text.UTF8Encoding($false)))

    $hiddenConfig = Join-Path $accRoot 'userdata\44444444\config\localconfig.vdf'
    $attributes = [IO.File]::GetAttributes($hiddenConfig)
    try {
        [IO.File]::SetAttributes($hiddenConfig, ($attributes -bor [IO.FileAttributes]::Hidden))
        $accList = @(Get-SteamAccounts -SteamPath $accRoot)
    } finally { [IO.File]::SetAttributes($hiddenConfig, $attributes) }
    Assert-Equal $true ($accList.LocalConfig -contains $hiddenConfig) '읽을 수 있는 숨김 localconfig 계정 인식'
    Assert-Equal 3 $accList.Count '계정 0 번과 config 없는 폴더는 제외'
    Assert-Equal '22222222' $accList[0].AccountId 'AutoLogin 계정을 맨 앞에'
    Assert-Equal '가디언'   $accList[0].Label     'PersonaName 을 이름으로'
    Assert-Equal 'old_account' (($accList | Where-Object { $_.AccountId -eq '11111111' }).Label) `
        'PersonaName 이 없으면 AccountName'
    Assert-Equal '계정 44444444' (($accList | Where-Object { $_.AccountId -eq '44444444' }).Label) `
        'loginusers 에 없으면 계정 번호로 표시'
    Assert-Equal 0 (@(Get-SteamAccounts -SteamPath (Join-Path $accRoot 'userdata\33333333')).Count) `
        'userdata 가 없는 경로는 빈 목록'
    $metaLock = [IO.File]::Open((Join-Path $accRoot 'config\loginusers.vdf'), 'Open', 'Read', 'None')
    try {
        $namesUnavailable = $false
        $unnamed = @(Get-SteamAccounts $accRoot -LoginReadFailed ([ref]$namesUnavailable))
        Assert-Equal $true $namesUnavailable '계정 메타데이터 잠금 보고'
        Assert-Equal 3 $unnamed.Count '계정 메타데이터 잠금 시 계정 목록 유지'
        Assert-Equal ('계정 ' + $unnamed[0].AccountId) $unnamed[0].Label '계정 이름 대신 숫자 ID 표시'
    } finally { $metaLock.Dispose() }

    # MostRecent "1" 이 뒤에 나오는 AutoLogin "1" 보다 우선해야 한다
    $loginPriority = @"
"users"
{
    "76561197971376839"
    {
        "PersonaName"       "최근계정"
        "MostRecent"        "1"
        "Timestamp"         "1700000100"
    }
    "76561197982487950"
    {
        "PersonaName"       "자동로그인"
        "AutoLogin"         "1"
        "Timestamp"         "1700000200"
    }
}
"@
    [System.IO.File]::WriteAllText((Join-Path $accRoot 'config\loginusers.vdf'), $loginPriority,
                                   (New-Object System.Text.UTF8Encoding($false)))
    $prioList = @(Get-SteamAccounts -SteamPath $accRoot)
    Assert-Equal '11111111' $prioList[0].AccountId 'MostRecent "1" 이 뒤의 AutoLogin "1" 보다 우선'
    Assert-Equal $true $prioList[0].IsMostRecent 'MostRecent 계정 IsMostRecent 참'

    # 같은 AutoLogin 등급이면 Timestamp 가 더 큰 계정을 우선
    $loginTie = @"
"users"
{
    "76561197971376839"
    {
        "PersonaName"       "더최근"
        "AutoLogin"         "1"
        "Timestamp"         "1700000300"
    }
    "76561197982487950"
    {
        "PersonaName"       "더이전"
        "AutoLogin"         "1"
        "Timestamp"         "1700000100"
    }
}
"@
    [System.IO.File]::WriteAllText((Join-Path $accRoot 'config\loginusers.vdf'), $loginTie,
                                   (New-Object System.Text.UTF8Encoding($false)))
    $tieList = @(Get-SteamAccounts -SteamPath $accRoot)
    Assert-Equal '11111111' $tieList[0].AccountId '동률 시 더 높은 Timestamp 계정이 우선'

    # 사용할 수 없는 계정(config/localconfig.vdf 없음)의 MostRecent "1" 이 유효 계정의 AutoLogin "1" 을 가리지 않아야 한다
    (Get-Item -LiteralPath (Join-Path $accRoot 'userdata\22222222\config\localconfig.vdf')).LastWriteTime = (Get-Date).AddMinutes(-10)
    (Get-Item -LiteralPath (Join-Path $accRoot 'userdata\44444444\config\localconfig.vdf')).LastWriteTime = (Get-Date).AddMinutes(10)
    $loginMissingWinner = @"
"users"
{
    "76561197993599061"
    {
        "PersonaName"       "없는계정"
        "MostRecent"        "1"
        "Timestamp"         "1700000999"
    }
    "76561197982487950"
    {
        "PersonaName"       "유효자동로그인"
        "AutoLogin"         "1"
        "Timestamp"         "1700000100"
    }
    "76561198004710172"
    {
        "PersonaName"       "표시없음계정"
    }
}
"@
    [System.IO.File]::WriteAllText((Join-Path $accRoot 'config\loginusers.vdf'), $loginMissingWinner,
                                   (New-Object System.Text.UTF8Encoding($false)))
    $availList = @(Get-SteamAccounts -SteamPath $accRoot)
    Assert-Equal '22222222' $availList[0].AccountId '미존재 계정의 MostRecent "1" 을 제외하고 유효한 AutoLogin "1" 계정을 맨 앞에'
    Assert-Equal $true $availList[0].IsMostRecent '유효한 AutoLogin "1" 계정이 IsMostRecent 참'

    Remove-Item -LiteralPath $accRoot -Recurse -Force -ErrorAction SilentlyContinue

    Write-Host "`n== 경로 표기 복원 ==" -ForegroundColor Cyan
    $caseRoot = Join-Path $testTempRoot ('d2sfh-case-{0}' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    New-Item -ItemType Directory -Path (Join-Path $caseRoot 'MiXeDcAsE') -Force | Out-Null
    Assert-Equal 'MiXeDcAsE' `
        (Split-Path (Get-CanonicalPath -Path (Join-Path $caseRoot 'MiXeDcAsE').ToLower()) -Leaf) `
        '소문자로 들어온 경로를 디스크 표기로'
    Assert-Equal 'Z:\없는\경로' (Get-CanonicalPath -Path 'Z:\없는\경로') '없는 경로는 준 대로 돌려줌'
    Assert-Equal 1 (@(Get-SteamLibraries -SteamPath $caseRoot).Count) 'libraryfolders.vdf 가 없으면 Steam 경로만'
    Remove-Item -LiteralPath $caseRoot -Recurse -Force -ErrorAction SilentlyContinue

    Assert-Equal $true ((Test-SteamRunning) -is [bool]) 'Steam 실행 여부는 참/거짓으로 반환'

    Write-Host "`n== 백업 만들기와 설정 저장 ==" -ForegroundColor Cyan
    # 실제 백업 폴더를 건드리지 않도록 저장 위치만 임시로 갈아 끼운다.
    $savedStateDir     = $script:StateDir
    $savedSettingsPath = $script:SettingsPath
    $stateRoot = Join-Path $testTempRoot ('d2sfh-state-{0}' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    $script:StateDir     = $stateRoot
    $script:SettingsPath = Join-Path $stateRoot 'settings.json'
    try {
        $srcVdf = Join-Path $testTempRoot ('d2sfh-src-{0}.vdf' -f ([guid]::NewGuid().ToString('N')))
        [System.IO.File]::WriteAllText($srcVdf, '옛 내용', (New-Object System.Text.UTF8Encoding($false)))
        (Get-Item -LiteralPath $srcVdf).LastWriteTime = (Get-Date).AddDays(-10)

        $saved = Save-LocalConfig -Path $srcVdf -Text '새 내용' -ExpectedText '옛 내용' -AccountId '12345678'
        Assert-Equal $true ((Split-Path $saved.Path -Leaf) -match '^localconfig-12345678-\d{8}-\d{6}-[0-9a-f]{32}\.vdf\.bak$') `
            '백업 이름에 계정과 날짜·시각'
        Assert-Equal '옛 내용' ([System.IO.File]::ReadAllText($saved.Path)) '백업에는 바뀌기 전 내용'
        Assert-Equal '새 내용' ([System.IO.File]::ReadAllText($srcVdf)) '원본에는 새 내용'
        # Copy-Item 은 원본의 옛 시각까지 복사한다. 그대로 두면 정리가 새 백업을 먼저 지운다.
        Assert-Equal $true ((Get-Item -LiteralPath $saved.Path).LastWriteTime -gt (Get-Date).AddMinutes(-5)) `
            '백업 시각을 지금으로 다시 찍음'
        $head = [System.IO.File]::ReadAllBytes($srcVdf)[0..2]
        Assert-Equal $false (($head[0] -eq 0xEF) -and ($head[1] -eq 0xBB) -and ($head[2] -eq 0xBF)) `
            '기록한 파일에 BOM 을 붙이지 않음'
        Assert-Equal 0 $saved.Removed '백업이 적으면 지우지 않음'
        $conflict = $false
        try { Save-LocalConfig $srcVdf '다른 내용' '12345678' '옛 내용' } catch { $conflict = $true }
        Assert-Equal $true $conflict '이전 내용이 달라지면 저장 중단'
        Assert-Equal '새 내용' ([IO.File]::ReadAllText($srcVdf)) '충돌 시 원본 보존'
        $next = Save-LocalConfig $srcVdf '다음 내용' '12345678' '새 내용'
        Assert-Equal $false ($saved.Path -eq $next.Path) '연속 저장 시 백업 분리'
        $normalBackups = @(Get-ChildItem -LiteralPath $stateRoot -Filter '*.bak').Count
        $noChangeStamp = [IO.File]::GetLastWriteTimeUtc($srcVdf)
        foreach ($attempt in 1..20) { $unchanged = Save-LocalConfig $srcVdf '다음 내용' '12345678' '다음 내용' }
        Assert-Equal $false $unchanged.Changed '동일 내용 20회 재저장 생략'
        Assert-Equal $noChangeStamp.Ticks ([IO.File]::GetLastWriteTimeUtc($srcVdf).Ticks) '동일 내용 재적용 시 수정 시각 보존'
        Assert-Equal $normalBackups @(Get-ChildItem -LiteralPath $stateRoot -Filter '*.bak').Count '동일 내용 재적용 시 기존 백업 보존'

        $locked = [IO.File]::Open($srcVdf, 'Open', 'Read', 'Read')
        try {
            $failed = 0
            foreach ($attempt in 1..22) {
                try { Save-LocalConfig $srcVdf '변경 시도' '12345678' '다음 내용' } catch { $failed++ }
            }
        } finally { $locked.Dispose() }
        Assert-Equal 22 $failed '교체 잠금 시 모든 저장 실패'
        Assert-Equal $normalBackups @(Get-ChildItem -LiteralPath $stateRoot -Filter '*.bak').Count '저장 실패로 백업 수가 늘어나지 않음'
        Assert-Equal '옛 내용' ([IO.File]::ReadAllText($saved.Path)) '반복 실패 시 정상 백업 보호'

        $otherPath = Join-Path $stateRoot 'editor.vdf'
        [IO.File]::WriteAllText($otherPath, '동시 편집', [Text.Encoding]::Unicode)
        $otherHash = (Get-FileHash -LiteralPath $otherPath).Hash
        # 검사용 스냅샷을 읽은 직후 두 번째 편집기가 경로를 교체하도록 순서를 고정한다.
        $realReader = (Get-Command Read-LocalConfig).ScriptBlock
        $message = & {
            function Read-LocalConfig {
                param([string]$Path)
                $snapshot = & $realReader $Path
                [IO.File]::Replace($otherPath, $Path, [System.Management.Automation.Language.NullString]::Value)
                return $snapshot
            }
            try { Save-LocalConfig $srcVdf '도우미 내용' '12345678' '다음 내용' } catch { $_.Exception.Message }
        }
        $recovery = @(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($srcVdf)) -Filter 'localconfig-12345678-*.recovery' |
            Where-Object { $message -like '*충돌*' -and $message.Contains($_.FullName) })
        Assert-Equal 1 $recovery.Count '동시 교체 감지 및 실제 복구 경로 안내'
        if ($recovery.Count -eq 1) {
            Assert-Equal $otherHash (Get-FileHash -LiteralPath $recovery[0].FullName).Hash '다른 편집기 바이트와 BOM 보존'
            [IO.File]::Delete($recovery[0].FullName)
        }
        Assert-Equal '도우미 내용' ([IO.File]::ReadAllText($srcVdf)) '충돌 후 자동 재교체 없음'

        # 백업 확정 후 .recovery 파일에 FileShare.Read 잠금이 걸려 있어도 거짓 실패를 내지 않아야 한다.
        $realMoveBackup = (Get-Command Move-LocalConfigBackup).ScriptBlock
        $script:testRecoveryLock = $null
        $script:testRecoveryPath = $null
        try {
            $lockedSave = & {
                function Move-LocalConfigBackup {
                    param([string]$SourcePath, [string]$DestinationPath)
                    & $realMoveBackup $SourcePath $DestinationPath
                    $cand = @(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($srcVdf)) -Filter 'localconfig-12345678-*.recovery' | Select-Object -First 1)
                    if ($cand.Count -eq 1) {
                        $script:testRecoveryPath = $cand[0].FullName
                        $script:testRecoveryLock = [IO.File]::Open($cand[0].FullName, 'Open', 'Read', 'Read')
                    }
                }
                Save-LocalConfig -Path $srcVdf -Text '복구잠금후내용' -ExpectedText '도우미 내용' -AccountId '12345678'
            }
            Assert-Equal $true ($null -ne $script:testRecoveryLock) '.recovery 파일에 FileShare.Read 잠금 생성 확인'
            Assert-Equal $true $lockedSave.Changed '.recovery 삭제 잠금에도 커밋 성공으로 반환'
            Assert-Equal '복구잠금후내용' ([IO.File]::ReadAllText($srcVdf)) '.recovery 삭제 잠금 시에도 본 파일 커밋 유지'
            Assert-Equal $true ([IO.File]::Exists($lockedSave.Path)) '.recovery 삭제 잠금 시에도 백업 확정 유지'
        }
        finally {
            if ($script:testRecoveryLock) { $script:testRecoveryLock.Dispose(); $script:testRecoveryLock = $null }
            if ($script:testRecoveryPath) { Remove-Item -LiteralPath $script:testRecoveryPath -Force -ErrorAction SilentlyContinue; $script:testRecoveryPath = $null }
        }
        for ($n = 1; $n -le $script:BackupKeep; $n++) {
            $future = Join-Path $stateRoot "localconfig-future-$n.vdf.bak"
            [IO.File]::WriteAllText($future, 'fixture')
            [IO.File]::SetLastWriteTimeUtc($future, [datetime]::UtcNow.AddDays($n))
        }
        $afterRollback = Save-LocalConfig $srcVdf '시계 변경 후' '12345678' '복구잠금후내용'
        Assert-Equal $true ([IO.File]::Exists($afterRollback.Path)) '이전 백업 날짜가 미래여도 방금 저장한 백업 보존'
        Assert-Equal $script:BackupKeep @(Get-ChildItem -LiteralPath $stateRoot -Filter '*.bak').Count '시계 변경 후에도 백업 보관 개수 유지'
        Remove-Item $srcVdf -Force -ErrorAction SilentlyContinue

        Save-Settings ([pscustomobject]@{ GameDir = 'D:\내 게임\Destiny 2' })
        Assert-Equal 'D:\내 게임\Destiny 2' (Get-Settings).GameDir '설정 저장 후 다시 읽기'
        foreach ($invalidPath in @('..\game', 'C:\bad|path', 123, @('C:\game'))) {
            Save-Settings ([pscustomobject]@{ GameDir = $invalidPath })
            Assert-Null (Get-Settings) '잘못된 수동 경로는 무시하고 자동 탐지 허용'
        }
        Set-Content -LiteralPath $script:SettingsPath -Value '{ 망가진' -Encoding UTF8
        Assert-Null (Get-Settings) '깨진 설정 파일은 null (예외 아님)'
        Remove-Item -LiteralPath $script:SettingsPath -Force -ErrorAction SilentlyContinue
        Assert-Null (Get-Settings) '설정 파일이 없으면 null'
    }
    finally {
        $script:StateDir     = $savedStateDir
        $script:SettingsPath = $savedSettingsPath
        Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    Write-Host "`n== 종료 코드 해설 ==" -ForegroundColor Cyan
    Assert-Equal '종료 코드 10 — 올바르지 않은 실행 인자' (Get-ExitCodeNote -Code 10) '코드 10 (잘못된 실행 인자)'
    Assert-Equal '종료 코드 13 — 다른 SteamFix 나 Destiny 2 가 이미 실행 중' (Get-ExitCodeNote -Code 13) '코드 13'
    Assert-Equal '종료 코드 없음' (Get-ExitCodeNote -Code $null) '코드가 없을 때'
    Assert-Equal $true ((Get-ExitCodeNote -Code 99) -match '적혀 있지 않은') '문서에 없는 코드도 문장으로'
    Assert-Null (Get-ExitCodeHint -Code 10) '정상 코드에는 조치 안내 없음'
    Assert-Equal $true ((Get-ExitCodeHint -Code 13) -match '끄고') '코드 13 에는 조치 안내'
    # 원본 docs/EXIT_CODES.md 의 9개(18 은 문서에 없음)가 빠지지 않았는지 본다.
    foreach ($code in @(10, 11, 12, 13, 14, 15, 16, 17, 19)) {
        Assert-Equal $false ((Get-ExitCodeNote -Code $code) -match '적혀 있지 않은') ('코드 {0} 해설 있음' -f $code)
    }

    Write-Host "`n== 실행하지 않는 파일 확인 및 복구 상태 ==" -ForegroundColor Cyan
    $applyRoot = Join-Path $testTempRoot ('d2sfh-apply-{0}' -f [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $applyRoot -Force | Out-Null
    try {
        Assert-Equal $false (Test-SteamFixFile -GameDir '').Checked '경로가 없으면 확인하지 않음'
        Assert-Equal $true ((Test-SteamFixFile -GameDir $applyRoot).Blocked -match '없습니다') '파일 누락 안내'
        # MZ뿐인 파일도 실행하지 않고 헤더만 검사한다. 실행 검증으로 오인하지 않는다.
        $testExe = Join-Path $applyRoot 'steamfix.exe'
        [IO.File]::WriteAllText($testExe, 'MZ')
        Assert-Null (Test-SteamFixFile -GameDir $applyRoot).Blocked '헤더 검사 중 파일을 실행하지 않음'
        Assert-Equal $true ((Test-SteamFixFile -GameDir $applyRoot).Note -match '확인하지 않았습니다') '검사 한계 안내'
        [IO.File]::WriteAllText($testExe, 'invalid')
        Assert-Equal $true ((Test-SteamFixFile -GameDir $applyRoot).Blocked -match 'MZ') '잘못된 헤더 안내'
        Assert-Equal 0 @(Get-RecoveryFiles -GameDir $applyRoot).Count '복구 파일 없음'
        foreach ($name in @('steamfix.dat', 'steamfix.dat.tmp', 'steamfix.dat.old')) {
            [IO.File]::WriteAllText((Join-Path $applyRoot $name), 'backup')
        }
        $options = '"' + $testExe + '" %command%'
        Assert-Equal 3 @(Get-RecoveryFiles -Options $options).Count '실행 옵션의 실제 폴더 확인'
        Assert-Equal 3 @(Get-RecoveryFiles -GameDir $applyRoot -Options $options).Count '같은 폴더는 중복하지 않음'
        $lowerOptions = '"' + (Join-Path $applyRoot.ToLower() 'steamfix.exe') + '" %command%'
        Assert-Equal 3 @(Get-RecoveryFiles -GameDir $applyRoot -Options $lowerOptions).Count '대소문자만 다른 같은 폴더는 중복하지 않음'
        Assert-Equal 3 @(Get-RecoveryFiles -GameDir $applyRoot -Options 'other.exe').Count '탐지 폴더도 확인'
        Assert-Equal 3 @(Get-RecoveryFiles -GameDir $applyRoot -Options $null).Count '실행 옵션을 못 읽어도 탐지 폴더의 복구 파일 확인'
        Assert-Equal 'backup' ([IO.File]::ReadAllText((Join-Path $applyRoot 'steamfix.dat'))) '복구 파일 보존'

        # Steam 잠금 예외 판별: 공유/잠금 위반 HRESULT(0x80070020, 0x80070021)만 참, 그 외 IOException 은 거짓이어야 한다.
        Assert-Equal $true  (Test-SteamLockException (New-Object System.IO.IOException('lock', -2147024863))) 'ERROR_LOCK_VIOLATION(0x80070021) 은 Steam 잠금'
        Assert-Equal $false (Test-SteamLockException (New-Object System.IO.IOException('other'))) '일반 IOException 은 Steam 잠금으로 오판하지 않음'
        Assert-Equal $false (Test-SteamLockException ([System.IO.FileNotFoundException]::new('missing'))) 'FileNotFoundException 은 잠금으로 오판하지 않음'
        Assert-Equal $false (Test-SteamLockException ([System.IO.DirectoryNotFoundException]::new('missing dir'))) 'DirectoryNotFoundException 은 잠금으로 오판하지 않음'
        Assert-Equal $false (Test-SteamLockException ([System.IO.PathTooLongException]::new('too long'))) 'PathTooLongException 은 잠금으로 오판하지 않음'
        $lockProbeFile = Join-Path $applyRoot 'lockprobe.vdf'
        [IO.File]::WriteAllText($lockProbeFile, 'probe')
        $lockStream = [IO.File]::Open($lockProbeFile, 'Open', 'Read', 'None')
        try {
            $caughtLockEx = $null
            try { [void][IO.File]::ReadAllBytes($lockProbeFile) } catch { $caughtLockEx = $_.Exception }
            Assert-Equal $true (Test-SteamLockException $caughtLockEx) '실제 공유 위반(0x80070020, MethodInvocationException 래핑)은 잠금으로 판별'
        }
        finally { $lockStream.Dispose() }
        $caughtMissingEx = $null
        try { [void][IO.File]::ReadAllBytes((Join-Path $applyRoot 'does-not-exist.vdf')) } catch { $caughtMissingEx = $_.Exception }
        Assert-Equal $false (Test-SteamLockException $caughtMissingEx) '실제 누락 파일(MethodInvocationException 래핑)은 잠금으로 오판하지 않음'

        # 잘못된 경로가 실행 옵션에 있어도 예외나 현재 작업 폴더(CWD) 오탐 없이 처리되고 되돌릴 수 있어야 한다.
        [IO.File]::WriteAllText((Join-Path $applyRoot 'steamfix.log'), 'cwd-log')
        Push-Location -LiteralPath $applyRoot
        try {
            foreach ($badOpt in @('\\steamfix.exe %command%', '"C:\bad|dir\steamfix.exe" %command%')) {
                $badState = Get-ConfiguredSteamFix $badOpt
                Assert-Equal $true ($null -ne $badState) ('잘못된 경로 래퍼 인식: ' + $badOpt)
                Assert-Null $badState.LogPath ('잘못된 경로는 CWD 로그를 참조하지 않음: ' + $badOpt)
                Assert-Equal $false $badState.HasLog ('잘못된 경로 HasLog 거짓: ' + $badOpt)
                Assert-Equal 0 @(Get-RecoveryFiles -Options $badOpt).Count ('잘못된 경로는 CWD 복구 파일을 오탐하지 않음: ' + $badOpt)
                Assert-Equal '-novid' (Remove-SteamFixFromOptions ($badOpt + ' -novid')) ('잘못된 경로도 되돌리기 가능: ' + $badOpt)
            }
        }
        finally { Pop-Location }

        # 복구 차단 안내 문구: 실행 중 프로세스 유무에 따라 안내가 달라져야 한다.
        $msgRunning = Get-RecoveryBlockMessage -RecoveryFiles @((Join-Path $applyRoot 'steamfix.dat')) -RunningProcesses @('destiny2', 'steamfix')
        Assert-Equal $true ($msgRunning -match 'destiny2' -and $msgRunning -match 'steamfix') '실행 중 복구 안내에 프로세스 이름 표시'
        Assert-Equal $true ($msgRunning -match '정상 종료' -and $msgRunning -match '직접 삭제하지 마세요') '실행 중 복구 안내에 정상 종료 지침 포함'
        Assert-Equal $false ($msgRunning -match 'Win\+R') '실행 중 복구 안내에는 미실행 전용 탐색기 안내를 섞지 않음'

        $msgStopped = Get-RecoveryBlockMessage -RecoveryFiles @((Join-Path $applyRoot 'steamfix.dat')) -RunningProcesses @()
        Assert-Equal $true ($msgStopped -match '파일 탐색기' -and $msgStopped -match 'Win\+R' -and $msgStopped -match 'steamfix\.log') '미실행 복구 안내에 탐색기 직접 실행 및 Win+R 주의 포함'
        Assert-Equal $true ($msgStopped -match '직접 삭제하지 마세요') '미실행 복구 안내에도 삭제 금지 포함'
    }
    finally { Remove-Item -LiteralPath $applyRoot -Recurse -Force }

    $checkRoot = Join-Path $testTempRoot ('d2sfh-regression-' + [guid]::NewGuid().ToString('N'))
    $previousState = $script:StateDir
    try {
        $script:StateDir = [IO.Directory]::CreateDirectory((Join-Path $checkRoot 'state[1]')).FullName
        $oldDir = [IO.Directory]::CreateDirectory((Join-Path $checkRoot 'old[1]')).FullName
        $newDir = [IO.Directory]::CreateDirectory((Join-Path $checkRoot 'new[2]')).FullName
        $oldPart = New-LaunchString $oldDir
        $newPart = New-LaunchString $newDir
        foreach ($contents in @('"1085660" { "LaunchOptions" "a" "launchoptions" "b" }',
                '"1085660" {} "1085660" {}')) {
            $dup = '"UserLocalConfigStore" { "Software" { "Valve" { "Steam" { "apps" { ' + $contents + ' } } } } }'
            Assert-Rejected { Get-LaunchOptions -Text $dup } '중복 키가 있는 계정 읽기와 수동 복사 거부'
            Assert-Rejected { Set-LaunchOptionsText $dup 'new' } '중복 키가 있는 계정 편집 거부'
        }
        $lockedBackup = Join-Path $script:StateDir 'localconfig-locked.vdf.bak'
        $spareBackup = Join-Path $script:StateDir 'localconfig-spare.vdf.bak'
        [IO.File]::WriteAllText($spareBackup, 'fixture')
        $lock = [IO.File]::Open($lockedBackup, 'CreateNew', 'Write', 'None')
        try {
            Assert-Equal 1 (Remove-OldBackup $script:StateDir 0) '잠긴 백업은 삭제 집계에서 제외'
            Assert-Equal $true ([IO.File]::Exists($lockedBackup)) '잠긴 백업 보존'
        } finally { $lock.Dispose() }
        $dll = Join-Path $checkRoot 'GameOverlayRenderer.dll'
        Assert-Equal '없음' (Get-OverlayDllAclStatus (Join-Path $oldDir 'missing.dll')) '대괄호 폴더의 누락 DLL은 없음'
        Assert-Equal '없음' (Get-OverlayDllAclStatus $oldDir) '디렉터리는 DLL 파일에서 제외'
        [IO.File]::WriteAllText($dll, 'fixture')
        $originalAcl = Get-Acl -LiteralPath $dll
        $acl = Get-Acl -LiteralPath $dll
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $deny = [Security.AccessControl.FileSystemAccessRule]::new($identity,'ExecuteFile','Deny')
        $acl.AddAccessRule($deny)
        try {
            Set-Acl -LiteralPath $dll -AclObject $acl -ErrorAction Stop
            Assert-Equal '있음 — Deny 규칙 감지' (Get-OverlayDllAclStatus $dll) '임시 DLL의 Deny ACL 감지'
        } finally { Set-Acl -LiteralPath $dll -AclObject $originalAcl -ErrorAction Stop }
        Assert-Equal '있음 — Deny 규칙 없음' (Get-OverlayDllAclStatus $dll) 'Deny ACL 제거 확인'
        [IO.File]::SetAttributes($dll, [IO.FileAttributes]::Hidden)
        Assert-Equal '있음 — Deny 규칙 없음' (Get-OverlayDllAclStatus $dll) '숨김 DLL도 ACL 조회'
        $custom = '"C:\Tools\capture.exe" %command% -novid'
        Assert-Rejected { Merge-LaunchOptions $custom $newPart } '외부 명령 호출은 병합 거부'
        Assert-Equal $custom (Remove-SteamFixFromOptions $custom) '외부 명령 호출은 되돌려도 보존'
        foreach ($flags in @('--profile "C:\Tools\mysteamfix.exe"', '-label "steamfix.exe" -fps 60', '  -novid   ')) {
            Assert-Equal $flags (Remove-SteamFixFromOptions $flags) '실행 파일과 닮은 인수 및 공백 보존'
            $merged = Merge-LaunchOptions $flags $newPart
            Assert-Equal $flags (Remove-SteamFixFromOptions $merged) '병합한 뒤 인수 원문 복원'
            Assert-Equal $merged (Merge-LaunchOptions $merged $newPart) '반복 적용 시 인수 중복 없음'
        }
        foreach ($name in 'steamfix.dat','steamfix.dat.tmp','steamfix.dat.old') {
            $marker = Join-Path $oldDir $name
            [IO.File]::WriteAllText($marker, '복구')
            Assert-Rejected { Merge-LaunchOptions $oldPart $newPart } '이전 폴더 복구 파일이 있으면 경로 변경 거부'
            [IO.File]::Delete($marker)
        }
        Assert-Equal $newPart (Merge-LaunchOptions $oldPart $newPart) '복구 파일이 없으면 경로 변경'
        foreach ($invalid in @($sample.TrimEnd().TrimEnd('}'), ($sample + ' }'), ($sample + ' "key"'), ($sample + ' "key" "unfinished'), ($sample + ' "key" { "x" }'))) {
            Assert-Rejected { Set-LaunchOptionsText $invalid $newPart } '다른 블록까지 손상된 VDF 쓰기 거부'
        }
        $config = Join-Path $oldDir 'localconfig.vdf'
        foreach ($encoding in @([Text.UTF8Encoding]::new($false,$true), [Text.UTF8Encoding]::new($true,$true),
                                [Text.UnicodeEncoding]::new($false,$true,$true), [Text.UnicodeEncoding]::new($true,$true,$true))) {
            [IO.File]::WriteAllText($config, $sample, $encoding)
            $original = (Get-FileHash -LiteralPath $config).Hash
            $change = Set-LaunchOptionsText $sample $oldPart
            $saved = Save-LocalConfig $config $change '42' $sample
            $expectedFile = Join-Path $checkRoot 'expected.vdf'
            [IO.File]::WriteAllText($expectedFile, $change, $encoding)
            Assert-Equal $original (Get-FileHash -LiteralPath $saved.Path).Hash '백업 전체 바이트 보존'
            Assert-Equal (Get-FileHash -LiteralPath $expectedFile).Hash (Get-FileHash -LiteralPath $config).Hash '원본 인코딩과 BOM 보존'
            Assert-Equal $oldPart (Get-LaunchOptions -LocalConfigPath $config) '설정 인코딩 왕복'
        }
        foreach ($badBytes in @([byte[]](0xC3,0x28), [byte[]](0xFF,0xFE,0x00,0xD8), [byte[]](65,0,66,0))) {
            [IO.File]::WriteAllBytes($config, $badBytes)
            $original = (Get-FileHash -LiteralPath $config).Hash
            Assert-Rejected { Read-LocalConfig $config } '깨진 문자 또는 NUL 포함 파일 읽기 거부'
            Assert-Rejected { Save-LocalConfig $config 'changed' '42' 'original' } '잘못된 인코딩으로 저장 거부'
            Assert-Equal $original (Get-FileHash -LiteralPath $config).Hash '거부 시 원본 바이트 보존'
        }
        # 실제 WPF 클릭 처리기와 임시 VDF로 경로 변경, 재적용, 되돌리기를 연속 검사한다.
        & {
            $testAccount = [pscustomobject]@{ AccountId = '42'; Label = '테스트'; LocalConfig = $config; LastWrite = Get-Date }
            function Get-SteamPath { return $checkRoot }
            function Get-Settings { return [pscustomobject]@{ GameDir = $newDir } }
            function Get-SteamAccounts { return $testAccount }
            function Test-SteamRunning { return $false }
            function Stop-SteamClient { throw '검사 중 Steam 종료 금지' }
            function Show-Note { param($Text,$Title,$Icon) }
            function Show-Failure { param($Text,$Detail); throw "$Text $Detail" }
            function Confirm-Action { return $true }
            function Show-WpfDialog {
                param($Window)
                $gameFile = Join-Path $newDir 'destiny2.exe'
                [IO.File]::WriteAllText($gameFile, 'fixture')
                [IO.File]::WriteAllText((Join-Path $oldDir 'steamfix.exe'), 'MZ')
                $priorValue = "$oldPart -novid"
                [IO.File]::WriteAllText($config, (Set-LaunchOptionsText $sample $priorValue))
                try {
                    & $detect
                    Assert-Equal $true ($lblExe.Text -like '*없습니다*') '파일 준비 전 2단계 누락 안내'
                    Assert-Equal 'ID 42  ·  테스트' $cmbAccount.SelectedItem.Tag '닫힌 계정 목록에 ID와 이름 표시'
                    Assert-Equal "$newPart -novid" $txtLaunch.Text '경로 변경 미리보기에 기존 게임 인수 보존'
                    Assert-Equal 'Wrap' $txtLaunch.TextWrapping '긴 실행 옵션 미리보기 줄바꿈'
                    [IO.File]::WriteAllText((Join-Path $newDir 'steamfix.exe'), 'MZ')
                    & $refreshCurrent
                    Assert-Equal $true ($lblExe.Text -like '*확인됨*') '파일 추가 후 2단계 설명도 갱신'
                    Assert-Equal $true ($lblStatus.Text -like '*실행 경로가 다릅니다*') '이전 폴더에 실행 파일이 남아 있어도 경로 변경 안내'
                    Assert-Equal $false $Window.FindName('Step3').Text.StartsWith('✓') '이전 경로는 3단계 완료 표시 제외'
                    [IO.File]::Delete($gameFile)
                    $btnApply.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    Assert-Equal $priorValue (Get-LaunchOptions $config) '적용 직전 게임 파일이 사라지면 원본 유지'
                    Assert-Equal '' $txtLaunch.Text '게임이 없는 폴더의 실행 경로를 제안하지 않음'
                    Assert-Equal 'Visible' $lblWarn.Visibility '게임 파일이 사라지면 1단계 경고 표시'
                    [IO.File]::WriteAllText($gameFile, 'fixture')
                    $btnApply.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    Assert-Equal "$newPart -novid" (Get-LaunchOptions $config) '새 경로 적용 후 기존 인수 보존'
                    Assert-Equal 'Collapsed' $lblWarn.Visibility '게임 파일 복원 후 1단계 경고 해제'
                    Assert-Equal '적용됨 — D2SteamFix 실행 옵션 활성' $lblStatus.Text '적용 완료 상태 표시'
                    Assert-Equal $true $btnRemove.IsEnabled '적용한 설정은 되돌리기 허용'
                    Assert-Equal 'Visible' $Window.FindName('ApplyDetails').Visibility '적용 완료 후에도 3단계 되돌리기 바로 표시'
                    $before = @(Get-ChildItem -LiteralPath $script:StateDir -Filter '*.bak').Count
                    $btnApply.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    Assert-Equal $before @(Get-ChildItem -LiteralPath $script:StateDir -Filter '*.bak').Count '같은 경로 재적용 시 백업 추가 없음'
                    [IO.File]::Delete($gameFile)
                    $btnRemove.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    Assert-Equal '-novid' (Get-LaunchOptions $config) '게임을 옮긴 후에도 되돌리기 허용'
                    Assert-Equal $false $btnRemove.IsEnabled '제거할 내용이 없으면 되돌리기 비활성화'
                    [IO.File]::WriteAllText($gameFile, 'fixture')
                    [IO.File]::WriteAllText($config, (Set-LaunchOptionsText $sample "$newPart %command%"))
                    & $refreshCurrent
                    Assert-Equal $true ($lblStatus.Text -like '실행 옵션 충돌*') '중복 %command%를 적용 완료로 표시하지 않음'
                    Assert-Equal $false ($btnApply.IsEnabled -or $btnCopy.IsEnabled) '별도 실행 호출과 충돌하면 설정과 복사를 비활성화'
                    Assert-Equal '' $txtLaunch.Text '충돌 시 잘못된 병합 값은 표시하지 않음'
                } finally { $Window.Close() }
            }
            $priorSteam, $priorGame, $priorAccount = $script:SteamPath, $script:GameDir, $script:SelectedAccountId
            $priorAccounts = $script:Accounts
            try { Show-MainWindow }
            finally {
                $script:SteamPath, $script:GameDir, $script:SelectedAccountId = $priorSteam, $priorGame, $priorAccount
                $script:Accounts = $priorAccounts
            }
        }
        [IO.File]::WriteAllText((Join-Path $oldDir 'steamfix.exe'), 'bad')
        [IO.File]::WriteAllText((Join-Path $newDir 'steamfix.log'), 'NEW-LOG')
        $state = Get-ConfiguredSteamFix $oldPart
        Assert-Equal $false $state.ValidHeader '계정이 가리키는 실행 파일의 헤더 확인'
        Assert-Equal $false $state.HasLog '별도 게임 폴더의 로그로 상태를 판단하지 않음'
        [IO.File]::WriteAllText((Join-Path $oldDir 'steamfix.log'), "OLD-LOG`r`nfinal exit status: 13")
        $tmpMarker = Join-Path $newDir 'steamfix.dat.tmp'
        $oldMarker = Join-Path $oldDir 'steamfix.dat.old'
        foreach ($marker in @($tmpMarker,$oldMarker)) { [IO.File]::WriteAllText($marker,'fixture') }
        $targetExe = Join-Path $newDir 'steamfix.exe'
        Assert-Equal '설정 적용' (Get-ApplyRecoveryAction '' $targetExe) '최초 적용의 복구 안내 작업명'
        Assert-Equal '설정 적용' (Get-ApplyRecoveryAction $newPart $targetExe.ToUpperInvariant()) '기존 경로에 적용할 때의 복구 안내 작업명'
        Assert-Equal '경로 변경' (Get-ApplyRecoveryAction $oldPart $targetExe) '이전 경로에서 변경할 때의 복구 안내 작업명'
        foreach ($action in @('설정 제거','경로 변경','설정 적용','수동 복사')) {
            $msg = Get-RecoveryBlockMessage -RecoveryFiles @($oldMarker) -RunningProcesses @() -Action $action
            Assert-Equal $true ($msg.Contains($action) -and $msg.Contains($oldMarker)) "작업별 복구 안내: $action"
        }
        [IO.File]::WriteAllText($config, (Set-LaunchOptionsText $sample $oldPart))
        $account = [pscustomobject]@{ AccountId = '42'; Label = '테스트'; LocalConfig = $config }
        $fileDir = $null
        $report = Get-DiagnosticReport -GameDir $newDir -Accounts @($account) -SelectedAccountId '42' -FileCheckDir ([ref]$fileDir)
        Assert-Equal $oldDir $fileDir '정상 계정은 설정된 폴더를 진단창 파일 확인에 사용'
        Assert-Equal $true ($report.Contains($tmpMarker) -and $report.Contains($oldMarker)) '진단에 탐지 및 계정 경로의 복구 파일 모두 표시'
        Assert-Equal $true ($report.Contains('[실행 중 프로세스]') -and $report.Contains('destiny2launcher:')) '진단에 관련 프로세스 상태 표시'
        Assert-Equal $true ($report.Contains((Get-ExitCodeNote 13)) -and $report.Contains((Get-ExitCodeHint 13))) '로그의 종료 코드 해설과 대응 방법 표시'
        Assert-Equal $true $report.Contains('OLD-LOG') '계정이 사용하는 로그 내용 표시'
        Assert-Equal $false $report.Contains('NEW-LOG') '다른 폴더 로그 내용을 계정 로그로 표시하지 않음'
        Assert-Equal $true $report.Contains('MZ 헤더를 확인할 수 없습니다') '진단에 실제 설정 경로의 헤더 결과 포함'
        foreach ($bytes in @([byte[]](0xC3,0x28), [byte[]](65,0,66,0))) {
            [IO.File]::WriteAllBytes($config, $bytes)
            $report = Get-DiagnosticReport -GameDir $newDir -Accounts @($account) -SelectedAccountId '42' -FileCheckDir ([ref]$fileDir)
            Assert-Equal $true $report.Contains('읽기 실패') 'VDF 디코딩 실패를 진단 보고서에 표시'
            Assert-Equal $newDir $fileDir 'VDF 디코딩 실패 시 탐지한 게임 폴더 사용'
        }
    } finally {
        $script:StateDir = $previousState
        Remove-Item -LiteralPath $checkRoot -Recurse -Force
    }

    Write-Host "`n== 실제 설치 환경 (읽기 전용) ==" -ForegroundColor Cyan
    $steam = if ($env:D2STEAMFIX_SELFTEST_FIXTURES_ONLY -ne '1') { Get-SteamPath }
    if ($steam) {
        Write-Host ("  Steam 경로     : {0}" -f $steam)
        $game = Get-Destiny2Path -SteamPath $steam
        if ($game) { Write-Host ("  Destiny 2 경로 : {0}" -f $game) }
        else { Write-Host "  Destiny 2 미설치 (도우미는 수동 지정으로 대응)" -ForegroundColor Yellow }
        $accounts = @(Get-SteamAccounts -SteamPath $steam)
        foreach ($acc in $accounts) {
            $current = Get-LaunchOptions -LocalConfigPath $acc.LocalConfig
            Write-Host ("  계정 {0,-12} {1,-20} 현재 실행 옵션: <{2}>" -f $acc.AccountId, $acc.Label, $current)
        }

        if ($accounts.Count -gt 0) {
            Write-Host "`n== 실제 localconfig.vdf 사본으로 쓰기 검증 ==" -ForegroundColor Cyan
            # 원본은 절대 건드리지 않는다. 임시 사본에만 기록해 본다.
            $source = $accounts[0].LocalConfig
            $orig   = [System.IO.File]::ReadAllText($source)
            $probe  = '"D:\게임 폴더\Destiny 2\steamfix.exe" %command%'
            $mod    = Set-LaunchOptionsText -Text $orig -NewValue $probe

            $appsPath = @('UserLocalConfigStore', 'Software', 'Valve', 'Steam', 'apps')
            $apps = Find-VdfBlock $orig $appsPath
            $app = Find-VdfBlock $orig @($script:AppId) $apps.ContentStart $apps.ContentEnd
            $entry = if ($app) { Get-LaunchEntry $orig $app }
            if ($entry) {
                $updatedApp = Find-VdfBlock $mod ($appsPath + $script:AppId)
                $updatedEntry = Get-LaunchEntry $mod $updatedApp
                $prefixUnchanged = [string]::Equals($orig.Substring(0, $entry.ValueStart), $mod.Substring(0, $updatedEntry.ValueStart), 'Ordinal')
                $suffixUnchanged = [string]::Equals($orig.Substring($entry.ValueEnd), $mod.Substring($updatedEntry.ValueEnd), 'Ordinal')
                Assert-Equal $true ($prefixUnchanged -and $suffixUnchanged) '옵션 값 앞뒤의 원문 전체 보존'
            }
            else {
                $offset = if ($app) { $app.ContentStart } else { $apps.ContentStart }
                $insertLength = $mod.Length - $orig.Length
                $intact = $insertLength -gt 0 -and [string]::Equals($orig, $mod.Remove($offset, $insertLength), 'Ordinal')
                Assert-Equal $true $intact '앱 또는 옵션 삽입 구간 밖의 원문 전체 보존'
            }

            $tmpReal = Join-Path $testTempRoot ('d2sfh-real-{0}.vdf' -f ([guid]::NewGuid().ToString('N')))
            [System.IO.File]::WriteAllText($tmpReal, $mod, (New-Object System.Text.UTF8Encoding($false)))
            Assert-Equal $probe (Get-LaunchOptions -LocalConfigPath $tmpReal) '한글 경로 포함 값 왕복'

            # 되돌리기까지 하면 원문과 완전히 같아져야 한다
            $back = Set-LaunchOptionsText -Text $mod -NewValue (Remove-SteamFixFromOptions -Existing $probe)
            [System.IO.File]::WriteAllText($tmpReal, $back, (New-Object System.Text.UTF8Encoding($false)))
            $backOptions = Get-LaunchOptions -LocalConfigPath $tmpReal
            Assert-Equal '' $backOptions '되돌리면 실행 옵션이 비워짐'
            Remove-Item $tmpReal -Force -ErrorAction SilentlyContinue

            # Steam 이 켜져 있으면 검사 도중에도 이 파일을 다시 쓴다. 내용만 견주면
            # Steam 이 쓴 것까지 우리 잘못으로 잡히므로(실제로 그렇게 실패한 적이 있다),
            # 파일이 바뀐 경우에는 '우리 검사용 값이 들어가지 않았는지'로 확인한다.
            $sourceNow = [System.IO.File]::ReadAllText($source)
            if ([string]::Equals($sourceNow, $orig, 'Ordinal')) {
                Assert-Equal $orig $sourceNow '원본 파일은 그대로 유지'
            }
            else {
                Write-Host '  (검사 중 Steam 이 localconfig.vdf 를 다시 썼습니다. 내용 비교 대신 값 확인으로 넘어갑니다)' -ForegroundColor Yellow
                $sourceOptions = try { Get-LaunchOptions -Text $sourceNow } catch { $null }
                Assert-Equal $true ($null -ne $sourceOptions) '변경된 원본 VDF 실행 옵션 판독'
                if ($null -ne $sourceOptions) {
                    Assert-Equal $false ([string]::Equals($sourceOptions, $probe, 'Ordinal')) '원본에 검사용 값이 들어가지 않음'
                }
            }
        }
    }
    else {
        Write-Host "  실제 설치 환경 검사 생략" -ForegroundColor Yellow
    }

    Write-Host ("`n결과: 성공 {0} / 실패 {1}`n" -f $script:tPass, $script:tFail) -ForegroundColor Cyan
    if ($script:tFail -gt 0) { exit 1 }
}

# ---------------------------------------------------------------------------
# GUI
# ---------------------------------------------------------------------------

# 배치 파일이 powershell 을 띄우면 콘솔 창이 같이 뜬다. GUI 도구에서는 눈에
# 거슬리므로 창을 만들자마자 숨긴다. 배치 쪽에서 -WindowStyle Hidden 도 주지만
# 환경에 따라 먹지 않는 경우가 있어 여기서 한 번 더 확실히 처리한다.
function Hide-ConsoleWindow {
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
                        if ($ownerProcess.ProcessName -in @('powershell','pwsh','powershell_ise')) {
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
        try { $body = [IO.File]::ReadAllText($script:UsageFile) }
        catch { $body = "사용법 파일을 열 수 없습니다. 파일 위치: $script:UsageFile" }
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
            if ($Create) { [void][IO.Directory]::CreateDirectory($Target) }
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
        param([string]$Action, [string]$Options)
        $files = @(Get-RecoveryFiles -GameDir $script:GameDir -Options $Options)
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
        $acc = & $getSelectedAccount
        $current = $null
        if ($acc) {
            try { $current = Get-LaunchOptions -LocalConfigPath $acc.LocalConfig } catch { $current = $null }
        }
        $files = @(Get-RecoveryFiles -GameDir $script:GameDir -Options $current)
        $gamePresent = Test-GameFilesPresent $script:GameDir
        $pathsReady = $script:SteamPath -and $gamePresent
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
        $applied = $pathsReady -and $exeReady -and $state.ValidHeader -and -not $pathChanged -and -not $otherCommand
        # 미리보기와 저장이 같은 인수를 사용한다. 실제 클릭 시에는 설정을 다시 읽는다.
        $canMerge = $gamePresent -and -not $otherCommand -and -not $files.Count
        $btnApply.IsEnabled = $canMerge -and $acc
        $btnCopy.IsEnabled = $canMerge -and ($null -ne $current -or -not $script:Accounts.Count)
        $btnRemove.IsEnabled = $acc -and -not $files.Count -and ($state -or $null -eq $current)
        $btnOpenFolder.IsEnabled = [bool]$script:GameDir
        $cmbAccount.IsEnabled = $cmbAccount.Items.Count -gt 0
        $txtLaunch.Text = if ($btnCopy.IsEnabled) { Join-LaunchArguments (New-LaunchString $script:GameDir) $arguments } else { '' }
        $txtLaunch.Visibility = if ($txtLaunch.Text) { 'Visible' } else { 'Collapsed' }
        $txtLaunch.ToolTip = if ($acc) { '기존 인수를 포함한 실행 옵션 미리보기' } else { '계정 설정을 읽을 수 없어 앞에 붙일 부분만 표시합니다.' }
        $steps = @('게임 설치 위치','steamfix.exe 준비','Steam 실행 옵션')
        $done = @($pathsReady,$exeReady,$applied)
        $primary = @($btnPick,$btnDownload,$btnApply)
        $active = [array]::IndexOf($done,$false)
        if ($files.Count -or ($gamePresent -and -not $script:SteamPath) -or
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
            & $setStatus 'Steam 설정을 읽지 못했습니다' 'Steam을 완전히 종료한 뒤 다시 검사하세요.' $offFore $offBack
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
        $count = @(Get-ChildItem -LiteralPath $script:StateDir -Filter 'localconfig-*.vdf.bak' -File -ErrorAction SilentlyContinue).Count
        & $writeLog ('백업 폴더: {0} (현재 {1}개)' -f $script:StateDir, $count)
    }

    $btnBackupDir.Add_Click({ & $openBackupDir })

    $requireGame = {
        if (Test-GameFilesPresent $script:GameDir) { return $true }
        & $refreshCurrent
        Show-Note 'destiny2.exe를 찾을 수 없습니다. [다시 검사]를 누르거나 게임 폴더를 직접 지정해 주세요.' -Icon 'Warning'
        return $false
    }

    $btnCopy.Add_Click({
        if (-not (& $requireGame)) { return }
        try {
            $exePath = [IO.Path]::Combine($script:GameDir, $script:ExeName)
            if ((Test-Path -LiteralPath $exePath) -and -not (Test-IsExecutable $exePath)) {
                throw 'steamfix.exe의 MZ 헤더를 확인할 수 없습니다. 파일을 다시 받아 주세요.'
            }
            $acc = & $getSelectedAccount
            if (-not $acc) {
                if ($script:Accounts.Count -gt 0) { throw '수동 복사에 사용할 계정을 선택해 주세요.' }
                if (& $checkRecovery '수동 복사' '') { return }
                $prefix = (New-LaunchString $script:GameDir) + ' '
                $question = "계정 설정을 읽을 수 없어 앞에 넣을 부분만 복사합니다. Steam의 기존 실행 옵션을 확인하세요." +
                    [Environment]::NewLine + "빈 칸 또는 일반 게임 인수만 있으면 기존 내용을 유지하고 맨 앞에 붙여넣으세요. %command%나 기존 실행 파일 호출이 있으면 붙여넣지 마세요. 복사할까요?"
                if (Confirm-Action -Text $question -Title '수동 복사') { [Windows.Clipboard]::SetText($prefix) }
                return
            }
            $text = (Read-LocalConfig $acc.LocalConfig).Text
            $existing = Get-LaunchOptions -Text $text
            if ($null -eq $existing) { throw 'Steam 계정의 실행 옵션을 읽을 수 없습니다.' }
            if (& $checkRecovery '수동 복사' $existing) { return }
            $copy = Merge-LaunchOptions -Existing $existing -SteamFixPart (New-LaunchString $script:GameDir)
            [Windows.Clipboard]::SetText($copy)
        } catch {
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
                Show-Failure -Text '설정을 읽지 못했습니다.' -Detail $_.Exception.Message
                return
            }
        }
        if (& $checkRecovery (Get-ApplyRecoveryAction $existing $exePath) $existing) { return }
        try {
            if ($null -ne $existing -and [string]::Equals((Merge-LaunchOptions $existing $part), $existing, 'Ordinal')) {
                & $refreshCurrent
                Show-Note '이미 같은 실행 옵션이 설정되어 있습니다.' -Title '변경 없음'
                return
            }
        } catch {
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
                & $refreshCurrent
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

if ($SelfTest) { Invoke-SelfTest; return }   # 자체 검사는 콘솔 출력이 필요하므로 숨기지 않는다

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
    exit 1
}
finally {
    if ($script:InstanceMutex) {
        try { [void]$script:InstanceMutex.ReleaseMutex() } catch { }
        $script:InstanceMutex.Dispose()
    }
}
