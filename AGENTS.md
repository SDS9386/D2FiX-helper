# 도우미 개발 안내

## 개발 환경

- Windows PowerShell 5.1에서 저장소 루트를 기준으로 작업한다. 파일 인코딩과 줄바꿈은 `.editorconfig`에 맞춘다. BAT에는 ASCII 문자만 쓴다.
- 화면과 설정 로직은 `src/D2SteamFixHelper.ps1`, 자체 검사는 `src/SelfTest.ps1`, EXE 호스트는 `packaging/Launcher.cs`에 있다. 자세한 구조는 [개발 문서](src/개발.md)를 참고한다.
- 버전은 본체의 `$HelperVersion` 기본값 한 곳에서 지정한다. 공개 태그와 EXE 버전은 이 값과 일치해야 한다.

## 변경 후 확인

저장소 루트에서 다음 명령으로 소스와 배포할 EXE를 함께 검증한다.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\packaging\Verify.ps1 -OutputDirectory .\dist
git diff --check
```

- 통합 검증은 임시 데이터만 사용한다. 실제 Steam 설정·계정·백업을 테스트 데이터로 쓰지 않는다. 임시 파일의 권한 설정에 실패하면 권한 변경을 지원하는 Windows 환경에서 재검증한다.
- 버그를 고칠 때는 재현 사례를 자체 검사에 추가한다. 실행 옵션 저장과 복구를 수정할 때는 기존 인수 보존, 충돌 시 원본 보관, 변경이 없을 때 쓰기 생략을 확인한다.
- UI를 변경하면 메인 창과 사용법 창을 확인한다. README 미리보기에는 가상 계정과 경로를 사용한다.
- 배포 파일은 검증이 끝난 `D2SteamFixHelper.exe` 하나다. 소스 실행용 BAT와 원본 `steamfix.exe`는 포함하지 않는다.
