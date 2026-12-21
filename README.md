# SpeakerKeep

Edifier M90 등 15분 무음 시 자동으로 전원이 꺼지는 스피커의 절전을 방지하기 위한 macOS 메뉴 막대 유틸리티 앱입니다.

## 주요 기능

- **비가청 유지음 자동 재생**: 기본 10분마다 20 kHz 초고주파(2초, 페이드 인/아웃 적용)를 출력해 스피커의 자동 전원 종료를 방지합니다.
- **시작 시 유지음**: 앱이 켜지면 유지음을 한 번 바로 출력합니다. 켜지기 전에 스피커가 얼마나 무음이었는지 알 수 없기 때문입니다. 대상 장치가 없으면 건너뜁니다.
- **고정 간격 유지음**: 유지음은 다른 앱 재생과 상관없이 정해진 간격마다 출력합니다. 앱이 출력 장치를 돌리면서 무음만 내보내도 macOS 는 재생 중으로 알려 주기 때문에, 재생 감지로 타이머를 리셋하면 스피커가 실제 소리를 받지 못한 채 대기에 들어갈 수 있습니다. 유지음은 들리지 않으므로 음악과 겹쳐도 문제가 없습니다.
- **다른 앱 / 웹 오디오 출력 기록**: CoreAudio(`kAudioHardwarePropertyProcessObjectList`, `kAudioProcessPropertyIsRunningOutput`, `kAudioDevicePropertyDeviceIsRunningSomewhere`)로 다른 앱이나 브라우저의 재생을 감지해 로그에만 남깁니다(`재생 감지 (앱) — 타이머 유지`).
  - Slack, Claude 처럼 helper 프로세스로 소리를 내는 앱은 본 앱 이름으로 남깁니다.
  - 출력 장치가 실제로 동작할 때만 재생으로 봅니다. 음소거 영상처럼 스트림만 열고 장치를 돌리지 않는 경우는 무시하고 로그에 `무음 스트림 무시`로 남깁니다.
- **볼륨 단계 조절 (VolumeStep 통합)**: 키보드 볼륨 키(올림, 내림, 음소거)를 가로채 원하는 단계(기본 2%, 0.5~25%)로 시스템 기본 출력 장치의 볼륨을 바꿉니다. 메뉴의 `볼륨` 탭에서 단계, 현재 볼륨, 음소거를 조절하고, 키를 누르면 화면 가운데 아래에 볼륨이 잠깐 표시됩니다.
  - 볼륨 키를 쓰려면 `시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용`에서 SpeakerKeep 을 허용해야 합니다. 앱을 새로 빌드하면 허용을 다시 해야 할 수 있습니다.
  - `볼륨` 탭의 스위치로 볼륨 키 가로채기를 끄면 macOS 기본 동작으로 돌아갑니다. 별도 VolumeStep 앱과 동시에 켜지 마세요.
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
