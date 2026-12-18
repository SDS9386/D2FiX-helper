# ---------------------------------------------------------------------------
# 자체 검사
# ---------------------------------------------------------------------------

function Invoke-SelfTest {
    $testTempRoot = Get-CanonicalPath ([IO.Path]::GetFullPath($env:TEMP))
    $failures = [Collections.Generic.List[string]]::new()

    function Write-TestFailure {
        param([string]$Name, $Expected, $Actual)
        $detail = "  [FAIL] $Name`n         기대: <$Expected>`n         실제: <$Actual>"
        Write-Host $detail -ForegroundColor Red
        $failures.Add($detail)
    }

    function Test-EmptyString {
        param($Value)
        return ($Value -is [string] -and $Value.Length -eq 0)
    }

    function Assert-Equal {
        param($Expected, $Actual, [string]$Name)
        $equal = if (Test-EmptyString $Expected) { Test-EmptyString $Actual }
                 else { [string]::Equals([string]$Expected, [string]$Actual, [StringComparison]::Ordinal) }
        if ($equal) {
            Write-Host ("  [OK]   {0}" -f $Name) -ForegroundColor Green
            $script:tPass++
        }
        else {
            Write-TestFailure $Name $Expected $Actual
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
            Write-TestFailure $Name 'null' $Actual
        }
    }

    function Assert-Rejected {
        param([scriptblock]$Action, [string]$Name)
        $rejected = $false
        try { & $Action | Out-Null } catch { $rejected = $true }
        Assert-Equal $true $rejected $Name
    }

    # Windows가 상위 폴더 열거로 속성을 조회하는 경우도 있어 폴더와 자식 모두 읽기를 거부한다.
    function Invoke-WithReadDenied {
        param([string]$Dir, [string]$Child, [scriptblock]$Action)
        $acl = [IO.Directory]::GetAccessControl($Dir)
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $rule = [Security.AccessControl.FileSystemAccessRule]::new($sid, 'ReadAttributes,ReadData', 'ContainerInherit,ObjectInherit', 'None', 'Deny')
        $acl.AddAccessRule($rule)
        try {
            [IO.Directory]::SetAccessControl($Dir, $acl)
            $denied = $false
            try { [void][IO.File]::GetAttributes($Child) } catch [UnauthorizedAccessException] { $denied = $true }
            Assert-Equal $true $denied "임시 대상의 속성 읽기 거부 확인: $Child"
            & $Action
        } finally {
            $acl.RemoveAccessRuleSpecific($rule)
            [IO.Directory]::SetAccessControl($Dir, $acl)
        }
        Assert-Equal $true ($null -ne [IO.File]::GetAttributes($Child)) "임시 대상의 권한 복원 확인: $Child"
    }

    if (-not ('Native.SelfTestWindows' -as [type])) {
        Add-Type -Namespace Native -Name SelfTestWindows -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
[DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern uint GetShortPathName(string path, System.Text.StringBuilder buffer, int size);
'@
    }
    function Get-TestShortPath {
        param([string]$Path)
        $buffer = [Text.StringBuilder]::new(1024)
        $length = [Native.SelfTestWindows]::GetShortPathName($Path, $buffer, $buffer.Capacity)
        if (-not $length -or $length -ge $buffer.Capacity) { throw "임시 경로의 짧은 이름 조회 실패: $Path" }
        return $buffer.ToString()
    }

    $script:tPass = 0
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
        Assert-Equal $true ($testWindow.Icon.Width -gt 0) 'WPF 창 로고 생성'
        if ($script:Packaged) {
            Assert-Equal $true ([Environment]::OSVersion.Version.Major -ge 10) 'EXE 매니페스트의 Windows 10 이상 호환성 선언'
            $appData = [Environment]::GetFolderPath('LocalApplicationData')
            Assert-Equal (Join-Path ([IO.DirectoryInfo]::new($appData).FullName) 'D2SteamFixHelper') $script:StateDir 'EXE와 도우미의 상태 폴더 일치'
            $entryAssembly = [Reflection.Assembly]::GetEntryAssembly()
            Assert-Equal 'D2SteamFixHelper' $entryAssembly.GetName().Name '도우미 EXE가 메인 창을 직접 호스팅'
            Assert-Equal $entryAssembly.GetName().Version $HelperVersion '도우미 EXE와 실행 중인 버전 일치'
            if ([Microsoft.Win32.Registry]::GetValue('HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\FileSystem', 'LongPathsEnabled', 0) -eq 1) {
                $longRoot = [IO.Path]::Combine($testTempRoot, 'd2sfh-long-' + [guid]::NewGuid().ToString('N'))
                try {
                    $longGame = [IO.Path]::Combine($longRoot, 'game').PadRight(290 - '\destiny2.exe'.Length, 'a')
                    $longExe = [IO.Path]::Combine($longGame, 'destiny2.exe')
                    Assert-Equal 290 ([IO.Path]::GetFullPath($longExe).Length) 'EXE에서 290자 게임 경로 정규화'
                    [void][IO.Directory]::CreateDirectory($longGame)
                    [IO.File]::WriteAllText($longExe, 'MZ')
                    Assert-Equal $true (Test-GameFilesPresent $longGame) 'EXE에서 290자 경로의 destiny2.exe 탐지'
                } finally {
                    if ([IO.Directory]::Exists($longRoot)) { [IO.Directory]::Delete($longRoot, $true) }
                }
            }
            $reader = [IO.StreamReader]::new($entryAssembly.GetManifestResourceStream('guide'), [Text.Encoding]::UTF8)
            try { $guideText = $reader.ReadToEnd() } finally { $reader.Dispose() }
            Assert-Equal $true (-not [string]::IsNullOrWhiteSpace($guideText) -and
                [string]::Equals($guideText, $script:EmbeddedGuide, 'Ordinal')) '사용법 전체 내용 전달'
            Assert-Equal $true ($testWindow.Icon -is [Windows.Media.Imaging.BitmapFrame]) '실행 파일의 ICO로 창 로고 설정'
            Assert-Equal '16,32,48,256' (($testWindow.Icon.Decoder.Frames.PixelWidth | Sort-Object) -join ',') 'WPF에 내장 로고 해상도 4종 전달'
            Assert-Equal $true ([object]::ReferenceEquals($testWindow.Icon, (New-AppWindowIcon))) '안내 창과 메인 창이 같은 로고 사용'
        } else {
            $appData = [IO.DirectoryInfo]::new($env:LOCALAPPDATA).FullName
            Assert-Equal (Join-Path $appData 'D2SteamFixHelper') $script:StateDir '소스 실행 시 LOCALAPPDATA를 정규화한 상태 폴더 사용'
        }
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
    $tmp = Join-Path $testTempRoot ('d2sfh-selftest-[1]-{0}.vdf' -f ([guid]::NewGuid().ToString('N')))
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
    $escapedLines = $sample -replace '"Playtime"\s+"31"', '"LaunchOptions" "-first\r\n-second"'
    $lines = Get-LaunchOptions -Text $escapedLines
    Assert-Equal $true ([string]::Equals($lines, "-first`r`n-second", 'Ordinal')) '기존 실행 인수의 CRLF 해석'
    $encodedLines = Set-LaunchOptionsText $escapedLines "-first`r`n-second"
    Assert-Equal $true ([string]::Equals($escapedLines, $encodedLines, 'Ordinal')) 'CRLF 실행 인수의 VDF 이스케이프 보존'
    $oddKey = [string][char]0x200C + '//'
    $oddConfig = $sample -replace '"Playtime"\s+"31"', "$oddKey LaunchOptions old"
    Assert-Rejected { Set-LaunchOptionsText $oddConfig 'new' } '주석처럼 보이는 키로 인한 값 누락 감지'
    $oddValid = $sample -replace '"Playtime"\s+"31"', "$oddKey key LaunchOptions old"
    Assert-Equal 'old' (Get-LaunchOptions -Text $oddValid) '주석처럼 보이는 유효한 키 뒤의 설정 읽기'
    Remove-Item -LiteralPath $tmp -Force
    Assert-Equal $false ([IO.File]::Exists($tmp)) '대괄호가 있는 임시 VDF 정리'

    Write-Host "`n== 기존 옵션 병합 / 제거 ==" -ForegroundColor Cyan
    Assert-Equal '"C:\D2\steamfix.exe" %command% -windowed' `
        (Merge-LaunchOptions -Existing '-windowed' -SteamFixPart '"C:\D2\steamfix.exe" %command%') '기존 옵션 뒤에 유지'
    # 경로 변경 시 양쪽 폴더의 복구 파일을 조회하므로 임시 폴더 아래 고유 경로만 사용한다.
    $mergeRoot = Join-Path (Get-TestShortPath $testTempRoot) ('d2sfh-merge-' + [guid]::NewGuid().ToString('N'))
    $oldPart = New-LaunchString (Join-Path $mergeRoot 'Old')
    $newPart = New-LaunchString (Join-Path $mergeRoot 'New')
    Assert-Equal $newPart (Merge-LaunchOptions $oldPart $newPart) '이전 경로 교체'
    $profileArgs = '-Profile "MyProfile"'
    Assert-Equal "$newPart $profileArgs" (Join-LaunchArguments $newPart $profileArgs) '미리보기 인수 대소문자 보존'
    Assert-Equal "$newPart $profileArgs" (Merge-LaunchOptions "$oldPart $profileArgs" $newPart) '경로 변경 시 인수 대소문자 보존'
    Assert-Equal $profileArgs (Remove-SteamFixFromOptions "$newPart $profileArgs") '되돌릴 때 인수 대소문자 보존'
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
    try {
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
        Assert-Equal $false (Test-FolderWritable -Path (Join-Path $fakeRoot '없는폴더\게임')) '없는 경로는 not writable'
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
        & {
            # 마지막 100ms 대기 중 프로세스가 끝남과 동시에 숨긴 테스트 창에 WM_SYSCOMMAND/SC_CLOSE를 게시한다.
            $closeTest = @{ Running = $true; Closed = $false }
            $window = [Windows.Window]::new()
            $window.IsEnabled = $false
            $window.Add_Closed({ $closeTest.Closed = $true })
            $handle = [Windows.Interop.WindowInteropHelper]::new($window).EnsureHandle()
            function Test-SteamRunning { return $closeTest.Running }
            function Start-Process {}
            function Start-Sleep {
                param($Milliseconds)
                $closeTest.Running = $false
                if (-not [Native.SelfTestWindows]::PostMessage($handle, 0x0112, [IntPtr]0xF060, [IntPtr]::Zero)) {
                    throw '테스트 창 닫기 요청 실패'
                }
            }
            try {
                $stopped = Stop-SteamClient $newLib -ShouldCancel { $closeTest.Closed }
                Assert-Equal $true $closeTest.Closed 'Steam 종료 직전 SC_CLOSE를 반환 전에 처리'
                Assert-Equal $false $stopped '마지막 100ms 동안 창을 닫으면 저장 진행 금지'
            } finally { if (-not $closeTest.Closed) { $window.Close() } }
        }
        [IO.File]::WriteAllText((Join-Path $oldLib 'steam.exe'), 'fixture')
        Assert-Equal $oldLib (Select-SteamPath @($oldLib, $newLib)) '유효한 Steam 후보 간 우선순위 보존'
        $acfLock = [IO.File]::Open($acfLockPath, 'Open', 'Read', 'None')
        try {
            $detectedLocked = Get-Destiny2Path -SteamPath $oldLib
            Assert-Equal (Join-Path $newLib 'steamapps\common\Destiny 2') $detectedLocked 'appmanifest 잠금 시 예외 없이 기본 폴더명으로 폴백'
        } finally { $acfLock.Dispose() }

        # 이전 라이브러리에 실행 파일까지 남아 있으면 현재 설치를 가리키는 매니페스트를 우선한다.
        [IO.File]::Delete($acfLockPath)
        [IO.File]::WriteAllText((Join-Path $oldLib 'steamapps\common\Destiny 2\destiny2.exe'), 'old')
        [IO.File]::WriteAllText($newManifest, $acfText)
        Assert-Equal (Join-Path $newLib 'steamapps\common\Destiny 2') (Get-Destiny2Path $oldLib) '이전 게임 사본보다 매니페스트와 실행 파일이 모두 있는 설치 우선'
        $newGame = Join-Path $newLib 'steamapps\common\Destiny 2'
        $oldGame = Join-Path $oldLib 'steamapps\common\Destiny 2'
        $registered = '"libraryfolders" { 0 { path "' + $escOld + '" apps { 999 "1" } } 1 { apps { 1085660 "1" } path "' + $escNew + '" } }'
        [IO.File]::WriteAllText($lfPath, $registered)
        $validAcf = '"AppState" { "appid" "1085660" "installdir" "Destiny 2" }'
        [IO.File]::WriteAllText($acfLockPath, $validAcf)
        [IO.File]::WriteAllText($newManifest, $validAcf)
        Assert-Equal $newGame (Get-Destiny2Path $oldLib) '양쪽에 게임과 ACF가 남으면 apps 등록 설치 우선'
        $oldLock = [IO.File]::Open($acfLockPath, 'Open', 'Read', 'None')
        try {
            $newLock = [IO.File]::Open($newManifest, 'Open', 'Read', 'None')
            try {
                Assert-Equal $newGame (Get-Destiny2Path $oldLib) '양쪽 ACF 잠금 시 apps 등록 설치 우선'
            } finally { $newLock.Dispose() }
        } finally { $oldLock.Dispose() }
        [IO.File]::Delete($acfLockPath)
        [IO.File]::Delete($newManifest)
        Assert-Equal $newGame (Get-Destiny2Path $oldLib) '양쪽 ACF 누락 시 apps 등록 설치 우선'
        [IO.File]::WriteAllText($acfLockPath, $validAcf)
        Assert-Equal $oldGame (Get-Destiny2Path $oldLib) 'apps 등록만 있는 설치보다 유효한 ACF 우선'
        [IO.File]::WriteAllText($newManifest, $validAcf.Replace('1085660','999'))
        Assert-Equal $oldGame (Get-Destiny2Path $oldLib) 'apps 등록만 있고 appid가 다른 ACF는 우선권 없음'
        [IO.File]::WriteAllText($newManifest, $validAcf)
        [IO.File]::WriteAllText($lfPath, $lf)
        [IO.File]::WriteAllText($acfLockPath, $validAcf.Replace('1085660','999'))
        Assert-Equal $newGame (Get-Destiny2Path $oldLib) '이전 라이브러리의 appid 불일치 ACF 무시'
        [IO.File]::WriteAllText($acfLockPath, $validAcf.Replace('}', ' "InstallDir" "Destiny 2" }'))
        Assert-Equal $newGame (Get-Destiny2Path $oldLib) '대소문자만 다른 중복 installdir ACF 무시'
        [IO.File]::WriteAllText($acfLockPath, $validAcf)
        Invoke-WithReadDenied (Join-Path $oldLib 'steamapps\common') $oldGame {
            Assert-Equal $newGame (Get-Destiny2Path $oldLib) '접근이 거부된 이전 게임 폴더 다음 설치 탐지'
        }
        $steamRoot = [IO.Directory]::CreateDirectory((Join-Path $fakeRoot 'primary\steamapps')).Parent.FullName
        [IO.File]::WriteAllText((Join-Path $steamRoot 'steamapps\libraryfolders.vdf'), $lf)
        Invoke-WithReadDenied $oldLib $acfLockPath {
            Assert-Equal $newGame (Get-Destiny2Path $steamRoot) '접근이 거부된 이전 라이브러리 다음 설치 탐지'
        }
        [IO.File]::WriteAllText($lfPath, ('"LibraryFolders" { "TimeNextStatsReport" "1234" "1" ' + (ConvertTo-VdfString $newLib) + ' }'))
        Assert-Equal $newLib @(Get-SteamLibraries -SteamPath $oldLib)[1] '숫자 키에 경로를 저장한 라이브러리도 탐지'
    } finally {
        if ([IO.Directory]::Exists($fakeRoot)) { Remove-Item -LiteralPath $fakeRoot -Recurse -Force }
    }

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
    $hiddenLog = Join-Path $diagGame 'steamfix.log'
    [IO.File]::WriteAllText($hiddenLog, 'HIDDEN-LOG')
    foreach ($path in $blockTarget, $hiddenLog) { [IO.File]::SetAttributes($path, [IO.FileAttributes]::Hidden) }
    try {
        $report = try { Get-DiagnosticReport -GameDir $diagGame -Accounts @() } catch { $_.Exception.Message }
        Assert-Equal $true ($report -match 'steamfix\.exe\s*:\s*있음' -and $report.Contains('HIDDEN-LOG')) '숨김 파일이 있어도 진단 결과와 로그 내용 유지'
    } finally {
        foreach ($path in $blockTarget, $hiddenLog) { [IO.File]::SetAttributes($path, [IO.FileAttributes]::Normal) }
    }
    [IO.File]::Delete($hiddenLog)
    [void][IO.Directory]::CreateDirectory($hiddenLog)
    $report = Get-DiagnosticReport -GameDir $diagGame -Accounts @()
    Assert-Equal $true ($report -match 'steamfix\.log\s*:\s*없음') '같은 이름의 폴더를 로그 파일로 오인하지 않음'

    $avOk = $true
    $avResult = $null
    try { $avResult = Get-InstalledAntivirus } catch { $avOk = $false }
    Assert-Equal $true  $avOk                    '백신 조회가 예외 없이 끝남'
    Assert-Equal $true  ($avResult -is [array])  '항목이 하나여도 배열로 반환'

    Remove-Item -LiteralPath $diagRoot -Recurse -Force -ErrorAction SilentlyContinue

    Write-Host "`n== 백업 정리 ==" -ForegroundColor Cyan
    $bakDir = Join-Path $testTempRoot ('d2sfh-bak-{0}' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    try {
        New-Item -ItemType Directory -Path $bakDir -Force | Out-Null
        # 오래된 것부터 25개를 만든다. 시각을 직접 지정해 순서를 확실히 한다.
        $backupPattern = 'localconfig-123456789-20260101-120000-{0:x32}.vdf.bak'
        for ($n = 1; $n -le 25; $n++) {
            $f = Join-Path $bakDir ($backupPattern -f $n)
            Set-Content -LiteralPath $f -Value "backup $n" -Encoding UTF8
            (Get-Item -LiteralPath $f).LastWriteTime = (Get-Date).AddMinutes(-100 + $n)
        }
        # 사용자가 보관한 사본은 이름이 비슷하고 더 오래되어도 제외한다.
        $personal = Join-Path $bakDir 'localconfig-personal.vdf.bak'
        [IO.File]::WriteAllText($personal, 'manual')
        [IO.File]::SetLastWriteTimeUtc($personal, [datetime]::UtcNow.AddDays(-1))
        Set-Content -LiteralPath (Join-Path $bakDir 'settings.json') -Value '{}' -Encoding UTF8

        $removed = Remove-OldBackup -Dir $bakDir -Keep 20
        $left    = @(Get-ChildItem -LiteralPath $bakDir -Filter 'localconfig-123456789-*.vdf.bak' -File)
        Assert-Equal $true ([IO.File]::Exists($personal)) '비슷한 이름의 개인 백업 보존'
        Assert-Equal 5  $removed      '25개 중 5개 삭제'
        Assert-Equal 20 $left.Count   '20개 보관'
        Assert-Equal $true ($left.Name -contains ($backupPattern -f 25)) '가장 최근 백업 보존'
        Assert-Equal $false ($left.Name -contains ($backupPattern -f 1)) '가장 오래된 백업 삭제'
        Assert-Equal $true (Test-Path -LiteralPath (Join-Path $bakDir 'settings.json')) '백업이 아닌 파일은 건드리지 않음'
        Assert-Equal 0 (Remove-OldBackup -Dir $bakDir -Keep 20) '이미 정리된 폴더는 변화 없음'
    } finally {
        if ([IO.Directory]::Exists($bakDir)) { Remove-Item -LiteralPath $bakDir -Recurse -Force }
    }

    Write-Host "`n== 내려받은 파일 형식 검사 ==" -ForegroundColor Cyan
    $testExe = Join-Path $testTempRoot ('d2sfh-test-{0}.exe' -f ([guid]::NewGuid().ToString('N')))
    Assert-Equal $false (Test-IsExecutable -Path $testExe) '없는 파일은 false'
    try {
        [IO.File]::WriteAllBytes($testExe, [byte[]](0x4D, 0x5A))
        Assert-Equal $true (Test-IsExecutable -Path $testExe) 'MZ 헤더를 실행 파일로 판정'
        [IO.File]::WriteAllText($testExe, '<html>404 Not Found</html>')
        Assert-Equal $false (Test-IsExecutable -Path $testExe) 'HTML 오류 페이지를 걸러냄'
    } finally { [IO.File]::Delete($testExe) }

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

    Remove-Item -LiteralPath $tEmpty, $tNoKey, $tBroken, $tNew, $tCrlf -Force

    Write-Host "`n== 병합 / 제거 추가 경우 ==" -ForegroundColor Cyan
    Assert-Equal "$newPart -windowed" (Merge-LaunchOptions "$oldPart -windowed" $newPart) '경로는 교체하고 사용자 옵션은 유지'
    if ($mergeRoot -notmatch '\s') {
        Assert-Equal $newPart (Merge-LaunchOptions ($oldPart.Replace('"','')) $newPart) '따옴표 없이 저장된 옛 설정도 교체'
    } else {
        Assert-Rejected { Merge-LaunchOptions ($oldPart.Replace('"','')) $newPart } '따옴표가 빠진 공백 경로는 덮어쓰지 않음'
    }
    Assert-Equal $newPart (Merge-LaunchOptions '' $newPart) '기존이 비어 있으면 그대로'
    Assert-Rejected { New-LaunchString 'D:\Game %COMMAND%\Destiny 2' } '게임 경로에 Steam 호출 토큰이 있으면 생성 거부'
    Assert-Equal '"D:\50%\steamfix.exe" %command%' (New-LaunchString 'D:\50%') '일반 퍼센트 기호가 있는 경로는 허용'
    Assert-Equal '-DX12' (Remove-SteamFixFromOptions -Existing 'C:\D2\steamfix.exe %command% -DX12') '따옴표 없는 설정도 제거'
    Assert-Equal ''      (Remove-SteamFixFromOptions -Existing '') '빈 값은 빈 값'

    Write-Host "`n== 계정 목록 (가짜 userdata) ==" -ForegroundColor Cyan
    # MostRecent 키가 없는 Steam 버전이 있어 AutoLogin 도 함께 본다. 그 분기를 못 박는다.
    $accRoot = Join-Path $testTempRoot ('d2sfh-acc[1]-{0}' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    try {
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
        $hiddenAccount = Join-Path $accRoot 'userdata\44444444'
        $attributes = [IO.File]::GetAttributes($hiddenAccount)
        try {
            [IO.File]::SetAttributes($hiddenAccount, ($attributes -bor [IO.FileAttributes]::Hidden))
            Assert-Equal $true (@(Get-SteamAccounts $accRoot).AccountId -contains '44444444') '숨김 userdata 계정 폴더 인식'
        } finally { [IO.File]::SetAttributes($hiddenAccount, $attributes) }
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
        Invoke-WithReadDenied (Join-Path $accRoot 'config') (Join-Path $accRoot 'config\loginusers.vdf') {
            $namesUnavailable = $false
            $unnamed = @(Get-SteamAccounts $accRoot -LoginReadFailed ([ref]$namesUnavailable))
            Assert-Equal $true $namesUnavailable 'Steam config 폴더 접근 거부 보고'
            Assert-Equal 3 $unnamed.Count 'Steam config 폴더 접근 거부 시 계정 목록 유지'
            Assert-Equal 0 @($unnamed | Where-Object { $_.Label -cne "계정 $($_.AccountId)" }).Count '접근이 거부되면 모든 계정을 숫자 ID로 표시'
        }

        [IO.File]::WriteAllText((Join-Path $accRoot 'config\loginusers.vdf'), $loginUsers.TrimEnd().TrimEnd('}'))
        $namesUnavailable = $false
        $partial = @(Get-SteamAccounts $accRoot -LoginReadFailed ([ref]$namesUnavailable))
        Assert-Equal $true $namesUnavailable '기록 중인 불완전한 로그인 정보 감지'
        Assert-Equal 3 $partial.Count '로그인 정보가 불완전해도 사용 가능한 계정 유지'
        Assert-Equal 0 @($partial | Where-Object { $_.IsMostRecent -or $_.Label -ne "계정 $($_.AccountId)" }).Count '불완전한 이름과 로그인 순위를 사용하지 않음'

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
    } finally {
        if ([IO.Directory]::Exists($accRoot)) { Remove-Item -LiteralPath $accRoot -Recurse -Force }
    }

    Write-Host "`n== 경로 표기 복원 ==" -ForegroundColor Cyan
    $caseRoot = Join-Path $testTempRoot ('d2sfh-case-{0}' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    try {
        New-Item -ItemType Directory -Path (Join-Path $caseRoot 'MiXeDcAsE') -Force | Out-Null
        Assert-Equal 'MiXeDcAsE' `
            (Split-Path (Get-CanonicalPath -Path (Join-Path $caseRoot 'MiXeDcAsE').ToLower()) -Leaf) `
            '소문자로 들어온 경로를 디스크 표기로'
        $missingDir = Join-Path $caseRoot '없는\경로'
        Assert-Equal $missingDir (Get-CanonicalPath -Path $missingDir) '없는 경로는 준 대로 돌려줌'
        Assert-Equal 1 (@(Get-SteamLibraries -SteamPath $caseRoot).Count) 'libraryfolders.vdf 가 없으면 Steam 경로만'
    } finally {
        if ([IO.Directory]::Exists($caseRoot)) { Remove-Item -LiteralPath $caseRoot -Recurse -Force }
    }

    Assert-Equal $true ((Test-SteamRunning) -is [bool]) 'Steam 실행 여부는 참/거짓으로 반환'

    Write-Host "`n== 백업 만들기와 설정 저장 ==" -ForegroundColor Cyan
    # 실제 백업 폴더를 건드리지 않도록 저장 위치만 임시로 갈아 끼운다.
    $savedStateDir     = $script:StateDir
    $savedSettingsPath = $script:SettingsPath
    $stateRoot = Join-Path $testTempRoot ('d2sfh-state-{0}' -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    $script:StateDir     = $stateRoot
    $script:SettingsPath = Join-Path $stateRoot 'settings.json'
    try {
        # 복구 파일을 찾고 정리할 때 다른 검사나 사용자의 임시 파일까지 조회하지 않는다.
        $srcVdf = Join-Path $stateRoot 'config\localconfig.vdf'
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($srcVdf))
        [System.IO.File]::WriteAllText($srcVdf, '옛 내용', (New-Object System.Text.UTF8Encoding($false)))
        (Get-Item -LiteralPath $srcVdf).LastWriteTime = (Get-Date).AddDays(-10)

        $saved = Save-LocalConfig -Path $srcVdf -Text '새 내용' -ExpectedText '옛 내용' -AccountId '12345678'
        Assert-Equal $true ((Split-Path $saved.Path -Leaf) -match '^localconfig-12345678-\d{8}-\d{6}-[0-9a-f]{32}\.vdf\.bak$') `
            '백업 이름에 계정과 날짜·시각'
        Assert-Equal '옛 내용' ([System.IO.File]::ReadAllText($saved.Path)) '백업에는 바뀌기 전 내용'
        Assert-Equal 0 ([IO.Directory]::GetFiles([IO.Path]::GetDirectoryName($srcVdf), '*.recovery').Length) '일반 백업 검증 후 .recovery 정리'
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
            $future = Join-Path $stateRoot ($backupPattern -f $n)
            [IO.File]::WriteAllText($future, 'fixture')
            [IO.File]::SetLastWriteTimeUtc($future, [datetime]::UtcNow.AddDays($n))
        }
        $afterRollback = Save-LocalConfig $srcVdf '시계 변경 후' '12345678' '복구잠금후내용'
        Assert-Equal $true ([IO.File]::Exists($afterRollback.Path)) '이전 백업 날짜가 미래여도 방금 저장한 백업 보존'
        Assert-Equal $script:BackupKeep @(Get-ChildItem -LiteralPath $stateRoot -Filter '*.bak').Count '시계 변경 후에도 백업 보관 개수 유지'
        $afterWrite = & {
            function Move-LocalConfigBackup {
                param([string]$SourcePath, [string]$DestinationPath)
                & $realMoveBackup $SourcePath $DestinationPath
                [IO.File]::WriteAllText($srcVdf, '다른 편집기의 최종 변경')
            }
            try { Save-LocalConfig $srcVdf '도우미의 변경' '12345678' '시계 변경 후' }
            catch { $_.Exception }
        }
        Assert-Equal $true ($afterWrite.Message -like '*저장 직후*') '교체 직후 외부 변경을 성공으로 표시하지 않음'
        Assert-Equal '다른 편집기의 최종 변경' ([IO.File]::ReadAllText($srcVdf)) '교체 이후의 외부 변경 보존'
        $recoveryBackup = if ($afterWrite -is [Exception]) { $afterWrite.Data['RecoveryPath'] }
        Assert-Equal $true ($recoveryBackup -clike '*.conflict.bak') '저장 후 충돌 복구본은 일반 백업과 구별'
        Assert-Equal '시계 변경 후' ([IO.File]::ReadAllText($recoveryBackup)) '저장 후 충돌 시 원본 백업 경로 제공'
        Assert-Equal 0 ([IO.Directory]::GetFiles([IO.Path]::GetDirectoryName($srcVdf), '*.recovery').Length) '충돌 복구본 검증 후 .recovery 정리'
        for ($n = 1; $n -le $script:BackupKeep; $n++) {
            $future = Join-Path $stateRoot ($backupPattern -f $n)
            [IO.File]::WriteAllText($future, 'future')
            [IO.File]::SetLastWriteTimeUtc($future, [datetime]::UtcNow.AddDays($n))
        }
        try {
            $script:StateDir = Get-TestShortPath $stateRoot
            $pathFormat = '8.3'
            if ([string]::Equals($script:StateDir, $stateRoot, 'OrdinalIgnoreCase')) {
                # 8.3 이름 생성이 꺼진 볼륨에서도 같은 폴더의 다른 경로 표기를 재현한다.
                $script:StateDir = [IO.Path]::Combine($stateRoot, '.')
                $pathFormat = '점(.) 표기'
            }
            $afterConflict = Save-LocalConfig $srcVdf '다시 저장' '12345678' '다른 편집기의 최종 변경'
            Assert-Equal $true ([IO.File]::Exists($afterConflict.Path)) "$pathFormat 상태 경로와 미래 백업 20개에서도 새 백업 유지"
            Assert-Equal '다른 편집기의 최종 변경' ([IO.File]::ReadAllText($afterConflict.Path)) '짧은 경로로 저장한 백업의 원본 보존'
            Assert-Equal $script:BackupKeep @(Get-ManagedBackups $stateRoot).Count '충돌 복구본과 별도로 일반 백업 20개 유지'
            Assert-Equal '시계 변경 후' ([IO.File]::ReadAllText($recoveryBackup)) '충돌 후 다음 정상 저장의 정리에서도 충돌 복구본 유지'
        } finally { $script:StateDir = $stateRoot }

        & {
            function Remove-OldBackup {
                param($Dir, $Keep, $ProtectedPath)
                [IO.File]::Delete($ProtectedPath)
                return 1
            }
            $lost = try { Save-LocalConfig $srcVdf '사라진 백업' '12345678' '다시 저장' } catch { $_.Exception }
            Assert-Equal $true ($lost -is [Exception] -and $lost.Message.Contains('백업을 찾을 수 없습니다')) '정리 중 백업이 사라지면 성공으로 반환하지 않음'
            Assert-Equal '다시 저장' ([IO.File]::ReadAllText($lost.Data['RecoveryPath'])) '새 백업 소실 시 교체 전 원본 보존'
        }

        # 백업 이름을 확정한 직후 다른 프로세스가 백업을 훼손하거나 잠근 상황을 재현한다.
        & {
            $probe = Join-Path $stateRoot 'config\probe.vdf'
            function Set-BackupFault {
                param($Path)
                switch ($fault) {
                    '0바이트' { [IO.File]::WriteAllBytes($Path, [byte[]]@()) }
                    '동일 길이 변조' { [IO.File]::WriteAllText($Path, '변조', [Text.Encoding]::Unicode) }
                    '읽기 잠금' { $fixture.Lock = [IO.File]::Open($Path, 'Open', 'Read', 'None') }
                }
            }
            function Move-LocalConfigBackup {
                param($SourcePath, $DestinationPath)
                & $realMoveBackup $SourcePath $DestinationPath
                if ($kind -eq '충돌 복구본') {
                    [IO.File]::WriteAllText($probe, '외부 변경')
                    Set-BackupFault $DestinationPath
                }
            }
            function Remove-OldBackup {
                param($Dir, $Keep, $ProtectedPath)
                Set-BackupFault $ProtectedPath
                return 0
            }
            foreach ($kind in '일반 백업', '충돌 복구본') {
                foreach ($fault in '0바이트', '동일 길이 변조', '읽기 잠금') {
                    $fixture = @{ Lock = $null }
                    [IO.File]::WriteAllText($probe, '원본', [Text.Encoding]::Unicode)
                    $originalHash = (Get-FileHash -LiteralPath $probe).Hash
                    $failure = try { Save-LocalConfig $probe '저장' '77' '원본' } catch { $_.Exception }
                    finally { if ($fixture.Lock) { $fixture.Lock.Dispose() } }
                    $path = if ($failure -is [Exception]) { $failure.Data['RecoveryPath'] }
                    Assert-Equal $true ($path -clike '*.recovery' -and $failure.Message.Contains($path)) "$kind $fault 시 .recovery 경로 안내"
                    if ($path -clike '*.recovery') {
                        Assert-Equal $originalHash (Get-FileHash -LiteralPath $path).Hash "$kind $fault 시 교체 전 원본 바이트 보존"
                        [IO.File]::Delete($path)
                    }
                }
            }
        }

        $targetDir = [IO.Directory]::CreateDirectory((Join-Path $stateRoot 'external')).FullName
        $linkedBackup = Join-Path $targetDir ($backupPattern -f 1)
        [IO.File]::WriteAllText($linkedBackup, '보호 대상')
        $junction = Join-Path $stateRoot 'junction'
        [void](New-Item -ItemType Junction -Path $junction -Target ([Management.Automation.WildcardPattern]::Escape($targetDir)) -ErrorAction Stop)
        try {
            $script:StateDir = $junction
            $script:SettingsPath = Join-Path $junction 'settings.json'
            Assert-Rejected { Save-LocalConfig $srcVdf '쓰기 금지' '12345678' '사라진 백업' } '정션에 백업 쓰기 거부'
            Assert-Equal '사라진 백업' ([IO.File]::ReadAllText($srcVdf)) '정션에 백업 거부 시 설정 원본 유지'
            Assert-Rejected { Remove-OldBackup $junction 0 } '정션을 통한 백업 정리 거부'
            Assert-Equal '보호 대상' ([IO.File]::ReadAllText($linkedBackup)) '정션 대상의 기존 백업 보존'
            Assert-Rejected { Save-Settings @{ GameDir = $targetDir } } '정션에 설정 저장 거부'
            $script:StateDir = Join-Path $junction 'nested'
            $script:SettingsPath = Join-Path $script:StateDir 'settings.json'
            Assert-Rejected { Save-Settings @{ GameDir = $targetDir } } '상위 폴더가 정션이면 설정 폴더 생성 전 거부'
            Assert-Equal 1 ([IO.Directory]::GetFileSystemEntries($targetDir).Length) '정션 대상에 새 파일이나 폴더를 남기지 않음'
        } finally {
            $script:StateDir = $stateRoot
            $script:SettingsPath = Join-Path $stateRoot 'settings.json'
            [IO.Directory]::Delete($junction, $false)
        }

        $otherSettings = Join-Path $targetDir 'external.json'
        [IO.File]::WriteAllText($otherSettings, 'Original')
        [void](New-Item -ItemType HardLink -Path $script:SettingsPath -Target ([Management.Automation.WildcardPattern]::Escape($otherSettings)) -ErrorAction Stop)
        Save-Settings @{ GameDir = $targetDir }
        Assert-Equal 'Original' ([IO.File]::ReadAllText($otherSettings)) 'settings.json 하드 링크의 외부 원본 보존'
        Assert-Equal $targetDir (Get-Settings).GameDir '하드 링크를 독립된 설정 파일로 교체'
        $lock = [IO.File]::Open($script:SettingsPath, 'Open', 'Read', 'Read')
        try {
            Assert-Rejected { Save-Settings @{ GameDir = $stateRoot } } '잠긴 설정 파일 교체 실패 보고'
        } finally { $lock.Dispose() }
        Assert-Equal $targetDir (Get-Settings).GameDir '교체에 실패한 설정 파일 원본 유지'
        Assert-Equal 0 ([IO.Directory]::GetFiles($stateRoot, '*.tmp').Length) '설정 임시 파일은 실패 시에도 정리'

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
        $lockedBackup = Join-Path $script:StateDir ($backupPattern -f 1)
        $spareBackup = Join-Path $script:StateDir ($backupPattern -f 2)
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
        $aclWritten = $false
        try {
            # 권한 변경을 저장하지 않는 일부 격리 환경과 실제 진단 오류를 구분한다.
            $prepared = $false
            try {
                Set-Acl -LiteralPath $dll -AclObject $acl -ErrorAction Stop
                $aclWritten = $true
                $rules = [IO.File]::GetAccessControl($dll).GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])
                $prepared = @($rules | Where-Object {
                    $_.IdentityReference -eq $identity -and $_.AccessControlType -eq 'Deny' -and
                    ($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::ExecuteFile)
                }).Count -gt 0
                if (-not $prepared) { throw '설정한 Deny 규칙이 임시 파일에 유지되지 않았습니다.' }
            } catch {
                Write-TestFailure '[검사 환경] 임시 DLL 권한 설정' 'ExecuteFile Deny' $_.Exception.Message
            }
            if ($prepared) {
                Assert-Equal '있음 — Deny 규칙 감지' (Get-OverlayDllAclStatus $dll) '임시 DLL의 Deny ACL 감지'
            }
        } finally {
            if ($aclWritten) {
                try { Set-Acl -LiteralPath $dll -AclObject $originalAcl -ErrorAction Stop }
                catch { Write-TestFailure '[검사 환경] 임시 DLL 권한 복원' '원래 권한' $_.Exception.Message }
            }
        }
        Assert-Equal '있음 — Deny 규칙 없음' (Get-OverlayDllAclStatus $dll) 'Deny ACL 제거 확인'
        $deniedDir = [IO.Directory]::CreateDirectory((Join-Path $checkRoot 'denied')).FullName
        $deniedDll = Join-Path $deniedDir 'GameOverlayRenderer.dll'
        [IO.File]::WriteAllText($deniedDll, 'fixture')
        Invoke-WithReadDenied $deniedDir $deniedDll {
            Assert-Equal '조회 불가(권한 제한 의심)' (Get-OverlayDllAclStatus $deniedDll) '속성 읽기 거부 DLL은 누락이 아닌 조회 불가'
        }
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
            $change = Set-LaunchOptionsText $sample "$oldPart $profileArgs"
            $saved = Save-LocalConfig $config $change '42' $sample
            $expectedFile = Join-Path $checkRoot 'expected.vdf'
            [IO.File]::WriteAllText($expectedFile, $change, $encoding)
            Assert-Equal $original (Get-FileHash -LiteralPath $saved.Path).Hash '백업 전체 바이트 보존'
            Assert-Equal (Get-FileHash -LiteralPath $expectedFile).Hash (Get-FileHash -LiteralPath $config).Hash '원본 인코딩과 BOM 보존'
            Assert-Equal "$oldPart $profileArgs" (Get-LaunchOptions -LocalConfigPath $config) '설정 인코딩과 인수 대소문자 왕복'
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
            $clickTest = @{ Copied = ''; Failures = @(); Steam = $false }
            function Get-SteamPath { return $checkRoot }
            function Get-Settings { return [pscustomobject]@{ GameDir = $newDir } }
            function Get-SteamAccounts { return $testAccount }
            function Test-SteamRunning { return $clickTest.Steam }
            function Get-RunningDestinyFixProcesses { return 'steamfix' }
            function Set-DialogClipboardText { param($Text) $clickTest.Copied = $Text }
            function Stop-SteamClient { throw '검사 중 Steam 종료 금지' }
            function Show-Note { param($Text,$Title,$Icon) }
            function Show-Failure { param($Text,$Detail); throw "$Text $Detail" }
            function Confirm-Action { return $true }
            function Show-WpfDialog {
                param($Window)
                $gameFile = Join-Path $newDir 'destiny2.exe'
                [IO.File]::WriteAllText($gameFile, 'fixture')
                [IO.File]::WriteAllText((Join-Path $oldDir 'steamfix.exe'), 'MZ')
                $priorValue = "$oldPart $profileArgs"
                [IO.File]::WriteAllText($config, (Set-LaunchOptionsText $sample $priorValue))
                try {
                    & $detect
                    Assert-Equal $true ($lblExe.Text -like '*없습니다*') '파일 준비 전 2단계 누락 안내'
                    Assert-Equal 'ID 42  ·  테스트' $cmbAccount.SelectedItem.Tag '닫힌 계정 목록에 ID와 이름 표시'
                    Assert-Equal "$newPart $profileArgs" $txtLaunch.Text '경로 변경 미리보기에 기존 게임 인수 보존'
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
                    Assert-Equal "$newPart $profileArgs" (Get-LaunchOptions $config) '새 경로 적용 후 기존 인수 보존'
                    Assert-Equal 'Collapsed' $lblWarn.Visibility '게임 파일 복원 후 1단계 경고 해제'
                    Assert-Equal '적용됨 — D2SteamFix 실행 옵션 활성' $lblStatus.Text '적용 완료 상태 표시'
                    Assert-Equal $true $btnRemove.IsEnabled '적용한 설정은 되돌리기 허용'
                    Assert-Equal 'Visible' $Window.FindName('ApplyDetails').Visibility '적용 완료 후에도 3단계 되돌리기 바로 표시'
                    $before = @(Get-ChildItem -LiteralPath $script:StateDir -Filter '*.bak').Count
                    $btnApply.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    Assert-Equal $before @(Get-ChildItem -LiteralPath $script:StateDir -Filter '*.bak').Count '같은 경로 재적용 시 백업 추가 없음'
                    [IO.File]::Delete($gameFile)
                    $btnRemove.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    Assert-Equal $profileArgs (Get-LaunchOptions $config) '게임을 옮긴 후에도 되돌리기 허용'
                    Assert-Equal $false $btnRemove.IsEnabled '제거할 내용이 없으면 되돌리기 비활성화'
                    [IO.File]::WriteAllText($gameFile, 'fixture')
                    [IO.File]::WriteAllText($config, (Set-LaunchOptionsText $sample "$newPart %command%"))
                    & $refreshCurrent
                    Assert-Equal $true ($lblStatus.Text -like '실행 옵션 충돌*') '중복 %command%를 적용 완료로 표시하지 않음'
                    Assert-Equal $false ($btnApply.IsEnabled -or $btnCopy.IsEnabled) '별도 실행 호출과 충돌하면 설정과 복사를 비활성화'
                    Assert-Equal '' $txtLaunch.Text '충돌 시 잘못된 병합 값은 표시하지 않음'

                    # 검사와 클릭 사이에 다른 프로그램이 설정이나 복구 파일을 바꾼 경우
                    [IO.File]::WriteAllText($config, (Set-LaunchOptionsText $sample "$newPart -novid"))
                    & $refreshCurrent
                    [IO.File]::WriteAllText($config, (Set-LaunchOptionsText $sample '-windowed'))
                    $btnRemove.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    Assert-Equal $false $btnRemove.IsEnabled '외부에서 이미 제거한 설정은 되돌리기 비활성화'
                    Assert-Equal $false $Window.FindName('Step3').Text.StartsWith('✓') '변경 없는 되돌리기도 완료 표시 해제'
                    Assert-Equal "$newPart -windowed" $txtLaunch.Text '외부 변경 후 되돌릴 내용이 없어도 최신 인수 표시'
                    [IO.File]::WriteAllText($config, (Set-LaunchOptionsText $sample '-dx12'))
                    $btnCopy.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    Assert-Equal "$newPart -dx12" $clickTest.Copied '복사 직전 변경된 인수 반영'
                    Assert-Equal $clickTest.Copied $txtLaunch.Text '클립보드와 미리보기 일치'

                    $marker = Join-Path $newDir 'steamfix.dat.old'
                    [IO.File]::WriteAllText($marker, 'fixture')
                    try {
                        $btnApply.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                        Assert-Equal 'Visible' $Banner.Visibility '클릭 직전 생긴 복구 파일 배너 표시'
                        Assert-Equal $false ($btnApply.IsEnabled -or $btnCopy.IsEnabled -or $btnRemove.IsEnabled) '복구 차단 시 버튼 갱신'
                        Assert-Equal '-dx12' (Get-LaunchOptions $config) '복구 차단 시 원본 인수 유지'
                    } finally { [IO.File]::Delete($marker) }
                    & $refreshCurrent
                    & {
                        function Show-Failure { param($Text,$Detail) $clickTest.Failures += $Text }
                        [IO.File]::WriteAllText($config, (Set-LaunchOptionsText $sample $custom))
                        $btnApply.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                        Assert-Equal '실행 옵션 충돌' $lblStatus.Text '클릭 직전 외부 실행기가 설정되면 충돌 표시'
                        Assert-Equal '' $txtLaunch.Text '설정 충돌 시 이전 미리보기 삭제'
                        [IO.File]::WriteAllText($config, (Set-LaunchOptionsText $sample $newPart))
                        & $refreshCurrent
                        [IO.File]::WriteAllText($config, '"손상된 설정" {')
                        $btnCopy.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                        Assert-Equal 2 $clickTest.Failures.Count '자동 설정 충돌과 수동 복사 읽기 오류 안내'
                        Assert-Equal 'Steam 설정을 읽지 못했습니다' $lblStatus.Text '읽기 실패 후 적용됨 표시 제거'
                        Assert-Equal $false ($btnApply.IsEnabled -or $btnCopy.IsEnabled -or $btnRemove.IsEnabled) '손상된 계정 설정은 변경 불가'
                        Assert-Equal "$newPart -dx12" $clickTest.Copied '읽기 실패 시 이전 클립보드 보존'
                    }

                    [IO.File]::WriteAllText($config, (Set-LaunchOptionsText $sample $newPart))
                    $lockedConfig = [IO.File]::Open($config, 'Open', 'Read', 'None')
                    try {
                        & $refreshCurrent
                        Assert-Equal $false ($btnApply.IsEnabled -or $btnRemove.IsEnabled) '다른 편집기가 잠근 설정은 작업 차단'
                        Assert-Equal $true ($lblStatusSub.Text -like '*다른 프로그램*') 'Steam 종료 상태의 파일 잠금 구분'
                        $clickTest.Steam = $true
                        & $refreshCurrent
                        Assert-Equal $true ($btnApply.IsEnabled -and $btnRemove.IsEnabled) '공유 잠금이면 Steam 종료 후 재시도 버튼 유지'
                        Assert-Equal $false $btnCopy.IsEnabled '잠긴 계정의 인수는 복사 불가'
                    } finally { $lockedConfig.Dispose(); $clickTest.Steam = $false }
                    $currentExe = Join-Path $newDir 'steamfix.exe'
                    [IO.File]::WriteAllText($currentExe, 'bad')
                    try {
                        & $refreshCurrent
                        Assert-Equal $false ($btnApply.IsEnabled -or $btnCopy.IsEnabled) '실행 파일 헤더가 잘못되면 설정과 복사 차단'
                        Assert-Equal $true $btnRemove.IsEnabled '실행 파일 헤더 오류가 있어도 되돌리기 허용'
                    } finally { [IO.File]::WriteAllText($currentExe, 'MZ') }
                    [IO.File]::Delete($currentExe)
                    [void][IO.Directory]::CreateDirectory($currentExe)
                    try {
                        & $refreshCurrent
                        Assert-Equal $true ($lblExe.Text -like '*폴더*') '실행 파일 이름으로 만든 폴더 안내'
                        Assert-Equal $false ($btnApply.IsEnabled -or $btnCopy.IsEnabled) '실행 파일 이름과 같은 폴더가 있으면 설정 차단'
                    } finally {
                        [IO.Directory]::Delete($currentExe, $false)
                        [IO.File]::WriteAllText($currentExe, 'MZ')
                    }
                    $script:GameDir = [IO.Directory]::CreateDirectory((Join-Path $checkRoot 'game %COMMAND%')).FullName
                    [IO.File]::WriteAllText((Join-Path $script:GameDir 'destiny2.exe'), 'fixture')
                    try {
                        & $refreshCurrent
                        Assert-Equal $false ($btnApply.IsEnabled -or $btnCopy.IsEnabled) '호출 토큰이 들어간 경로의 적용과 복사 차단'
                        Assert-Equal '' $txtLaunch.Text '호출 토큰이 중복된 경로는 미리보기에서 제외'
                        Assert-Equal $true $btnRemove.IsEnabled '경로 충돌 시 기존 설정 되돌리기 허용'
                    } finally { $script:GameDir = $newDir }
                    & $refreshCurrent
                    & {
                        function Get-RecoveryFiles { throw '복구 폴더 접근 실패' }
                        $script:Accounts += [pscustomobject]@{ AccountId = '43'; LocalConfig = $config }
                        [void]$cmbAccount.Items.Add('ID 43')
                        $cmbAccount.SelectedIndex = 1
                        Assert-Equal '복구 파일을 확인하지 못했습니다' $lblStatus.Text '계정 전환 중 복구 경로 조회 실패 안내'
                        Assert-Equal '' $txtLaunch.Text '복구 경로 조회 실패 시 이전 계정 미리보기 제거'
                        Assert-Equal $false ($btnApply.IsEnabled -or $btnCopy.IsEnabled -or $btnRemove.IsEnabled) '복구 상태를 알 수 없으면 변경 차단'
                    }
                    & {
                        $script:Accounts = @()
                        $cmbAccount.Items.Clear()
                        $newMarker = Join-Path $newDir 'steamfix.dat'
                        function Show-Note { param($Text,$Title,$Icon) $clickTest.Note = $Text }
                        function Show-Failure { param($Text,$Detail) $clickTest.Note = $Detail }
                        function Confirm-Action {
                            param($Text,$Title)
                            if ($Title -ne '수동 복사') { return $false }
                            switch ($changeDuringDialog) {
                                '복구 파일 생성' { [IO.File]::WriteAllText($newMarker, 'fixture') }
                                '게임 삭제' { [IO.File]::Delete($gameFile) }
                                '실행 파일 손상' { [IO.File]::WriteAllText($currentExe, 'bad') }
                            }
                            return $true
                        }
                        foreach ($changeDuringDialog in '복구 파일 생성','게임 삭제','실행 파일 손상','변경 없음') {
                            & $refreshCurrent
                            $clickTest.Copied = '원래 값'
                            $clickTest.Note = ''
                            try {
                                $btnCopy.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                                if ($changeDuringDialog -eq '변경 없음') {
                                    Assert-Equal "$newPart " $clickTest.Copied '계정 없이 승인하면 앞에 붙일 부분과 공백 복사'
                                } else {
                                    Assert-Equal '원래 값' $clickTest.Copied "계정 없는 수동 복사 확인 중 $changeDuringDialog 시 클립보드 보존"
                                    if ($changeDuringDialog -eq '복구 파일 생성') {
                                        Assert-Equal $true ($clickTest.Note.Contains($newMarker) -and $clickTest.Note.Contains('수동 복사')) '확인 중 생긴 복구 파일의 차단 안내'
                                        Assert-Equal 'Visible' $Banner.Visibility '수동 복사 차단 후 복구 배너 표시'
                                    }
                                }
                            } finally {
                                [IO.File]::Delete($newMarker)
                                [IO.File]::WriteAllText($gameFile, 'fixture')
                                [IO.File]::WriteAllText($currentExe, 'MZ')
                            }
                        }
                    }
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
            try {
                [System.IO.File]::WriteAllText($tmpReal, $mod, (New-Object System.Text.UTF8Encoding($false)))
                Assert-Equal $probe (Get-LaunchOptions -LocalConfigPath $tmpReal) '한글 경로 포함 값 왕복'

                $back = Set-LaunchOptionsText -Text $mod -NewValue (Remove-SteamFixFromOptions -Existing $probe)
                [System.IO.File]::WriteAllText($tmpReal, $back, (New-Object System.Text.UTF8Encoding($false)))
                $backOptions = Get-LaunchOptions -LocalConfigPath $tmpReal
                Assert-Equal '' $backOptions '되돌리면 실행 옵션이 비워짐'
            }
            finally {
                if ([IO.File]::Exists($tmpReal)) { Remove-Item -LiteralPath $tmpReal -Force }
            }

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

    Write-Host ("`n결과: 성공 {0} / 실패 {1}`n" -f $script:tPass, $failures.Count) -ForegroundColor Cyan
    if ($failures.Count) {
        # GUI 실행기는 Write-Host를 표시하지 않는다. 통합 검증에 실패 항목만 전달한다.
        if ($script:Packaged) { throw ($failures -join [Environment]::NewLine) }
        exit 1
    }
}
