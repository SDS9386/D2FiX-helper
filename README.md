# D2SteamFix 한국어 설치 도우미

Windows에서 Destiny 2에 D2SteamFix를 적용할 때 사용하는 한국어 도우미입니다. 게임 폴더를 찾고, 선택한 Steam 계정의 실행 옵션을 백업한 뒤 설정합니다. 게임에 적용되는 원본 도구(`steamfix.exe`)는 별도로 받습니다. [원본 D2SteamFix 릴리스](https://github.com/d2checkpoint-com/D2SteamFix/releases/latest)

## 받아서 실행하기

| 배포본 | 실행 방법 |
| --- | --- |
| [EXE 다운로드](https://github.com/SDS9386/D2FiX-helper/releases/latest/download/D2SteamFixHelper.exe) | `D2SteamFixHelper.exe`를 두 번 누릅니다. 내장 사용법은 `D2SteamFixHelper.exe -Guide`로 열 수 있습니다. |
| [BAT 포함 ZIP 다운로드](https://github.com/SDS9386/D2FiX-helper/releases/latest/download/D2SteamFix.zip) | 압축을 모두 풀고 폴더 안의 `D2SteamFix 설치도우미.bat`를 두 번 누릅니다. 같은 폴더에 사용법과 PowerShell 스크립트가 들어 있습니다. |

EXE는 코드 서명이 없어 Windows에서 ‘알 수 없는 게시자’ 또는 SmartScreen의 ‘Windows의 PC 보호’ 경고가 표시될 수 있습니다. 두 배포본의 SHA-256 값은 릴리스 설명에서 확인할 수 있습니다. [최신 릴리스](https://github.com/SDS9386/D2FiX-helper/releases/latest)

## 도우미 창에서 하는 일

**1단계 · 설치 상태 확인** — Steam 폴더, Destiny 2 폴더, `steamfix.exe` 가 제자리에 있는지
찾아서 보여줍니다. 게임을 다른 드라이브로 옮겼거나 폴더를 못 찾으면 직접 지정할 수 있습니다.

**2단계 · `steamfix.exe` 준비** — **이 도우미는 `steamfix.exe` 를 포함하지 않습니다.**
제작자가 배포하는 공식 파일을 그대로 쓰도록 안내만 합니다. `다운로드 안내 열기` 를 누르면
받는 곳이 열리고, `게임 폴더 열기` 로 넣을 위치를 바로 열 수 있습니다.

**3단계 · 실행 옵션 설정** — 계정을 고르고 `자동으로 설정하기` 를 누르면 기록합니다. 이때
다음 작업을 합니다.

- 고치기 전에 `localconfig.vdf` 를 **백업**합니다 (최근 20개 보관, 위치는 창에 표시되고 눌러서 열립니다)
- Steam 이 켜져 있으면 먼저 종료를 제안합니다 (켜진 채로 고치면 Steam 이 나중에 덮어써서 설정이 사라집니다)
- 설정을 끝낸 뒤 `steamfix.exe`의 존재와 MZ 헤더를 확인합니다. 파일을 실행하지 않으며,
  실행 가능 여부나 백신 차단 여부를 판정하지 않습니다.

되돌리려면 `설정 되돌리기` 를 누르면 됩니다. 직접 넣던 다른 실행 옵션이 있었다면 그건 남겨 둡니다.

---

## 게임이 안 켜질 때

도우미의 `작동 안 될 때`에서 실행 옵션과 게임 폴더를 확인하세요. 게임 실행을 시도한 뒤에는 `steamfix.log`와 사용 중인 백신의 차단 기록을 함께 살펴보세요. `파일 확인`은 파일의 존재와 헤더를 검사합니다. 원본 `steamfix.exe`를 직접 열면 복구 절차가 시작될 수 있습니다.

백신이 파일을 차단했다면 다운로드 출처와 탐지 기록을 확인하세요. 진단 정보를 공유할 때는 계정 이름과 로컬 경로를 먼저 검토하세요. [도우미 사용법](src/사용법%20(필독).txt)

## `steamfix.exe` 는 어디서 받나

원본의 [최신 GitHub 릴리스](https://github.com/d2checkpoint-com/D2SteamFix/releases/latest)에서
**Assets → steamfix.exe**를 받습니다. 도우미의 다운로드 버튼도 이 배포 방식으로 안내합니다.

---

## 알아두실 것

- 실행 옵션으로 `steamfix.exe` 를 거치게 되므로, **Steam 오버레이 관련 기능은 동작하지
  않습니다** (Steam Input, 게임 중 알림, 게임 녹화, 원격 플레이). 프레임 페이싱과 맞바꾸는
  부분입니다.
- 이 도우미는 **[D2SteamFix](https://github.com/d2checkpoint-com/D2SteamFix)(GPL-2.0) 의 코드를
  포함하지 않는 별개의 보조 도구**입니다. 원본을 고쳐 배포하는 것이 아니라, 공식 배포본을
  그대로 쓰도록 설정만 대신합니다. 프레임 개선 자체는 원본 제작자의 성과입니다.
- 고치는 파일은 Steam 의 `localconfig.vdf` 하나뿐이고, 그 안에서도 Destiny 2 의 실행 옵션
  항목만 건드립니다. 다른 게임 설정이나 계정 정보는 그대로 둡니다.

- 이 도우미 자체는 **[MIT 라이선스](LICENSE)** 입니다. 자유롭게 쓰고 고치고 다시 나눠 주셔도
  됩니다. 다만 원본 D2SteamFix 는 별개 프로젝트이고 GPL-2.0 이니, 그쪽 파일을 다룰 때는 그
  조건을 따르셔야 합니다.

## 이 저장소 안에는

| 경로 | 내용 |
| --- | --- |
| [src/](src) | PowerShell 도우미, BAT 실행 파일, 사용법 |
| [packaging/](packaging) | EXE 실행기 소스와 EXE·ZIP 빌드 스크립트 |
| [개발 메모](src/개발.md) | 빌드 방법, 자체 검사, VDF 파서 설명 |

## 권한 복구와 설정 제거 (원본 v1.1.0 기준)

게임을 정상 종료한 뒤 설정을 되돌리세요. 도우미는 탐지한 게임 폴더와
실행 옵션에 적힌 폴더에서 steamfix.dat 및 .tmp/.old 복구 파일을 확인합니다.
실행 옵션이 비어 있어도 확인을 진행합니다.
파일이 남아 있으면 복구 방법을 안내하고 실행 옵션 제거를 멈춥니다. 복구 파일은 직접 삭제하지 마세요.
게임을 종료해도 남아 있다면 최신 steamfix.exe 를 직접 열어 복구 창을 확인하세요.
승인하면 Steam과 게임을 종료하고 오버레이 파일을 다시 받으며, 필요시 Windows
권한 승인을 요청합니다. 복구 검증이 끝난 후 다시 도우미에서 설정을 되돌리세요.
도우미는 복구를 자동 실행하거나 복구 프로세스를 강제 종료하지 않습니다.

설정 되돌리기는 Steam 실행 옵션만 제거합니다. 오버레이 권한 복구 여부는
확인하지 않으며, 오버레이 문제가 계속되면 원본의 복구 안내를 확인하세요.

만든이 · SDS
