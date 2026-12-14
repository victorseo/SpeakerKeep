# SpeakerKeep

Edifier M90 등 15분 무음 시 자동으로 전원이 꺼지는 스피커의 절전을 방지하기 위한 macOS 메뉴 막대 유틸리티 앱입니다.

## 주요 기능

- **비가청 유지음 자동 재생**: 기본 10분마다 20 kHz 초고주파(2초, 페이드 인/아웃 적용)를 출력해 스피커의 자동 전원 종료를 방지합니다.
- **시작 시 유지음**: 앱이 켜지면 유지음을 한 번 바로 출력합니다. 켜지기 전에 스피커가 얼마나 무음이었는지 알 수 없기 때문입니다. 다른 앱이 이미 소리를 내고 있거나 대상 장치가 없으면 건너뜁니다.
- **다른 앱 / 웹 오디오 출력 감지**: CoreAudio(`kAudioHardwarePropertyProcessObjectList`, `kAudioProcessPropertyIsRunningOutput`, `kAudioDevicePropertyDeviceIsRunningSomewhere`)로 다른 앱이나 브라우저의 소리 재생을 감지합니다.
  - 출력 장치가 실제로 동작할 때만 재생으로 봅니다. 음소거 영상처럼 스트림만 열고 장치를 돌리지 않는 경우는 무시하고 로그에 `무음 스트림 무시`로 남깁니다.
  - 다른 앱이 소리를 재생 중이면 유지음을 출력하지 않고 대기합니다.
  - 무음 카운트다운 도중 다른 앱이 소리를 재생하면 타이머를 즉시 리셋합니다.
  - 모든 음성 출력이 멈춘 시점부터 설정된 시간을 다시 카운트합니다.
- **모니터링 대상 출력 장치 지정**: `시스템 기본 출력 장치 (자동)` 또는 특정 오디오 출력 장치(예: `EDIFIER M90`)를 지정해 감시 및 출력할 수 있습니다.
- **유연한 사운드 및 주기 설정**:
  - 대기 주기: 분/초 단위 자유 설정 및 프리셋(1분, 5분, 10분, 12분). 스피커 대기 시간(15분)보다 여유를 두세요
  - 사운드 파형: `20 kHz 초고주파`, `19 kHz 초고주파`, `18 Hz 초저주파 (블루투스 권장)`, `초미세 화이트 노이즈`, `직접 주파수 지정`
  - 재생 길이(`0.5~5.0초`) 및 출력 레벨(`-60 ~ -6 dBFS`) 조절
- **활동 로그 & 로그인 시 자동 실행**: 최근 감지/출력 로그 확인(파일 `~/Library/Logs/SpeakerKeep/activity.log` 에도 기록. 장치 연결 끊김, 재연결, 타이머 지연 포함) 및 `SMAppService` 기반 자동 실행 지원

## 요구 사항

- macOS 14.0 (Sonoma) 이상
- Swift 6.0 이상 (Xcode 또는 Command Line Tools)

## 빌드 및 실행

```bash
# 단위 테스트 실행 (Command Line Tools 환경 예시)
swift test --disable-sandbox \
  -Xswiftc -F/Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -F/Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/usr/lib

# .app 번들 빌드 (dist/SpeakerKeep.app 생성)
./scripts/build_app.sh
```

빌드된 `dist/SpeakerKeep.app`을 `/Applications` 폴더로 복사해 실행하세요.
