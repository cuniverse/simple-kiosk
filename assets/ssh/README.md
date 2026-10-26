# 원격 WEB 관리자 SSH 키

원격 WEB 관리자 reverse forwarding 전용 개인 키를 다음 이름으로 배치합니다.

```text
assets/ssh/web-admin-tunnel-key
assets/ssh/web-admin-tunnel-key.pub
```

`pubspec.yaml`에 이 폴더가 Flutter asset으로 등록되어 있으므로 키를 추가한 뒤 Windows
패키지를 빌드하면 ZIP과 설치 프로그램에 자동 포함됩니다. 키가 없는 개발 빌드에서는
원격 연결 기능이 켜져 있어도 `SSH 접속 키가 포함되지 않음` 상태로 대기합니다.

현재 개발 트리에는 원격 WEB 관리자 reverse forwarding 전용으로 생성한 RSA-3072
키가 포함되어 있습니다. 개인키는 프로그램의 SSH 클라이언트가 사용하고 공개키는 GW의
`tunnel` 계정 `authorized_keys`에 등록합니다.

수동 고정 ID가 중복되면 같은 SSH 세션에서 `signage-reset-socket <ID>`를 실행하여 해당
`/run/signage/<ID>.sock`을 제거한 뒤 다시 포워딩하여 기존 연결을 덮어씁니다. GW에는
전용 ForceCommand를 설치해야 합니다. 적용 방법은
[`deploy/web-admin-ssh/README.md`](../../deploy/web-admin-ssh/README.md)를 참고하세요.
명령 실행이 금지되거나 권한이 부족하면 앱에 실패
원인을 표시하고 같은 ID로 재시도합니다. 자동 배정에서는 소켓 제거 명령을 실행하지
않습니다. 자동 배정의 중복 탐색을 보존하려면 서버 전체의 `StreamLocalBindUnlink`를
켜지 마세요.
