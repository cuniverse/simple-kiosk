# 수동 고정 ID 덮어쓰기를 위한 GW 설정

앱은 수동 ID의 stream-local 포워딩이 거절될 때만 같은 SSH 세션에서
`signage-reset-socket <ID>`를 실행한 뒤 동일한 소켓으로 포워딩을 다시 요청합니다.
자동 배정에서는 이 명령을 실행하지 않습니다.

## 서버 재설치 후 전체 복구

Ubuntu/Debian에서 `provision-gateway.sh`와 같은 폴더에 이 디렉터리의 설정 파일들을
복사하고, 앱의 `assets/ssh/web-admin-tunnel-key.pub` 공개키를 함께 올립니다.
개인키는 서버로 복사하지 않습니다. root로 다음 명령을 실행합니다.

```sh
sh provision-gateway.sh /복사한/경로/web-admin-tunnel-key.pub
```

Nginx, `tunnel` 계정, SSH 공개키 인증, 수동 ID 덮어쓰기 명령과 HTTP 중계를 구성합니다.
`/run/signage`는 `tunnel:www-data`, 권한 `0750`으로 생성하며
`/etc/tmpfiles.d/signage.conf`로 재부팅 후에도 자동 생성됩니다.
도메인 `*.signage.cuniverse.net`의 A 레코드는 GW 주소를 가리켜야 합니다.
HTTP 80번을 그대로 사용하며 앱 업데이트나 HTTPS 인증서 발급은 필요하지 않습니다.
알 수 없는 호스트는 404를 반환하고 `http://GW주소/healthz`로 서버 상태를 확인할 수 있습니다.

기존 SSH/Nginx 설정은 `/var/backups/simple-kiosk-gateway/<시각>/`에 백업합니다.
이 복구 스크립트는 사이니지 SSH·HTTP 중계를 구성합니다. 별도의 GitHub 이슈 중계는
`deploy/github-issue-relay`의 설정 및 GitHub App 인증정보를 복원해야 합니다.

## 기존 서버에 수동 ID 덮어쓰기 추가

기존 GW 구성의 `tunnel` 계정은 `MaxSessions 0`으로 명령 채널을 거절합니다.
이를 `MaxSessions 1`로 바꾸고 아래 전용 `ForceCommand`로 명령을 제한해야 합니다.
helper는 ID를 검증하고 `/run/signage/<ID>.sock`만 제거합니다. 일반 파일,
심볼릭 링크, 다른 명령은 거절합니다. helper와 SSH 설정은 root 소유로 설치합니다.

```sh
install -d -o root -g root -m 0755 /usr/local/libexec
install -o root -g root -m 0755 signage-reset-socket /usr/local/libexec/signage-reset-socket
cp -p /etc/ssh/sshd_config.d/signage.conf /etc/ssh/sshd_config.d/signage.conf.before-fixed-id
install -o root -g root -m 0644 sshd-signage.conf /etc/ssh/sshd_config.d/signage.conf
sshd -t
systemctl reload ssh
```

설정 예시는 기존 GW의 `Match User tunnel` 설정에 `MaxSessions 1`과
`ForceCommand`만 적용한 것입니다. 서버 설정을 바꾸기 전 기존 내용과 비교하세요.
`StreamLocalBindUnlink no`를 유지하여 자동 배정이 다른 장치의 주소를 인계하지 않게 합니다.
설정 검증이 실패하면 기존 파일을 복구하고 reload하지 않습니다.

앱의 통합 테스트는 별도의 SSH 연결로 시험용 ID의 최초 접속, 자동 배정 충돌,
수동 덮어쓰기, 재연결 시 덮어쓰기와 임의 명령 거절을 확인합니다. 일반 테스트에서는 실행하지 않습니다.

```sh
flutter test test/web_admin_ssh_tunnel_integration_test.dart --dart-define=RUN_SIGNAGE_TUNNEL_INTEGRATION=true
```

통합 테스트는 매번 새로운 `codex-test-<시간>` ID를 사용하고 종료 시 해당 소켓만 정리합니다.

helper의 소켓 제거, 입력 검증, 일반 파일·심볼릭 링크 보존 테스트는 POSIX 환경에서
`python3 test/signage_reset_socket_test.py`로 실행합니다. 임시 폴더 안에서만 동작합니다.

2026-10-26 GW 재설치 후 SSH 공개키·HTTP 중계·소켓 덮어쓰기 설정을 복구했습니다.
통합 테스트와 실제 Windows 릴리즈 앱의 원격 관리자 인증·상태 조회·정상 종료 검증을 완료했습니다.
재설치 후 적용 전 설정 백업은
`/var/backups/simple-kiosk-gateway/20261026T030502Z-2676/`에 보관되어 있습니다.

복구하려면 `signage.conf.before-fixed-id`를 원래 설정 경로로 복사하고 `sshd -t`를
통과한 뒤 SSH 서비스를 reload합니다. 전체 복구 전 상태로 되돌릴 때는 위 백업 폴더의
`ssh/`와 (기존에 Nginx가 있었으면) `nginx/`에서 필요한 설정을 복원합니다.
helper 파일이 남아 있어도 기존 설정에서는 실행되지 않습니다.
