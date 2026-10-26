import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_kiosk/service/web_admin_ssh_tunnel_controller.dart';

// 운영 ID에 접근하지 않고, 매 실행마다 별도의 시험용 ID만 사용한다.
// flutter test test/web_admin_ssh_tunnel_integration_test.dart \
//   --dart-define=RUN_SIGNAGE_TUNNEL_INTEGRATION=true
void main() {
  test(
    'GW replaces a fixed ID and routes its URL to each new SSH connection',
    () async {
      final id = 'codex-test-${DateTime.now().microsecondsSinceEpoch}';
      final path = '${WebAdminSshTunnelController.socketDirectory}/$id.sock';
      final clients = <SSHClient>[];
      final subscriptions = <StreamSubscription<SSHForwardChannel>>[];
      var created = false;
      var passed = false;
      var stage = '최초 SSH 접속';

      Future<SSHClient> connect() async {
        final socket = await SSHSocket.connect(
          WebAdminSshTunnelController.host,
          WebAdminSshTunnelController.port,
          timeout: const Duration(seconds: 12),
        );
        final client = SSHClient(
          socket,
          username: WebAdminSshTunnelController.username,
          identities: SSHKeyPair.fromPem(
            await File(WebAdminSshTunnelController.privateKeyAsset)
                .readAsString(),
          ),
          handshakeTimeout: const Duration(seconds: 12),
          authTimeout: const Duration(seconds: 12),
        );
        clients.add(client);
        await client.authenticated.timeout(const Duration(seconds: 15));
        return client;
      }

      void serve(SSHRemoteUnixForward forward, String body) {
        subscriptions.add(forward.connections.listen((channel) {
          channel.stream.listen((_) {});
          channel.sink.add(utf8.encode(
            'HTTP/1.1 200 OK\r\n'
            'Content-Length: ${utf8.encode(body).length}\r\n'
            'Connection: close\r\n\r\n$body',
          ));
          unawaited(channel.sink.close());
        }));
      }

      Future<String> readRemote() async {
        final http = HttpClient()
          ..connectionTimeout = const Duration(seconds: 8)
          ..findProxy = (_) => 'DIRECT';
        try {
          final request = await http.getUrl(
            Uri.parse(
                'http://$id.${WebAdminSshTunnelController.domainSuffix}/'),
          );
          final response = await request.close().timeout(
                const Duration(seconds: 8),
              );
          expect(response.statusCode, HttpStatus.ok);
          return await utf8.decoder
              .bind(response)
              .join()
              .timeout(const Duration(seconds: 8));
        } finally {
          http.close(force: true);
        }
      }

      try {
        final original = await connect();
        final first = await original
            .forwardRemoteUnix(path)
            .timeout(const Duration(seconds: 12));
        expect(first, isNotNull, reason: '시험용 ID가 이미 사용 중이면 교체하지 않습니다.');
        created = true;
        serve(first!, 'original');
        stage = '최초 외부 URL 접속';
        expect(await readRemote(), 'original');

        stage = '전용 명령 제한 확인';
        for (final command in ['id', 'signage-reset-socket ../other']) {
          final restricted = await connect();
          final denied = await restricted
              .runWithResult(command)
              .timeout(const Duration(seconds: 12));
          expect(denied.exitCode, 1, reason: '전용 소켓 제거 이외의 명령은 거절해야 합니다.');
          await restricted.close();
        }
        stage = '자동 배정 충돌';
        final replacement = await connect();
        expect(
          await WebAdminSshTunnelController.forwardForId(
            replacement,
            id,
            fixed: false,
            isCurrent: () => true,
          ),
          isNull,
          reason: '자동 배정은 사용 중인 시험용 ID를 교체하면 안 됩니다.',
        );
        expect(await readRemote(), 'original');

        for (final body in ['replacement', 'reconnected']) {
          stage = '$body 수동 ID 덮어쓰기';
          final client = body == 'replacement' ? replacement : await connect();
          final forward = await WebAdminSshTunnelController.forwardForId(
            client,
            id,
            fixed: true,
            isCurrent: () => true,
          );
          expect(forward, isNotNull);
          serve(forward!, body);
          expect(await readRemote(), body);
        }
        passed = true;
      } catch (error, stackTrace) {
        Error.throwWithStackTrace(
            StateError('GW 통합 테스트 ($stage): $error'), stackTrace);
      } finally {
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
        // 먼저 교체 세션을 닫고, 여전히 열린 원래 세션으로 시험용 소켓만 정리한다.
        for (final client in clients.skip(1).toList().reversed) {
          await client.close();
        }
        if (created && clients.isNotEmpty && !clients.first.isClosed) {
          try {
            final cleanup = await clients.first
                .runWithResult(
                  'signage-reset-socket $id',
                )
                .timeout(const Duration(seconds: 12));
            expect(cleanup.exitCode, 0, reason: '시험용 소켓 정리 실패');
          } catch (error) {
            if (passed) rethrow;
            stderr.writeln('시험용 ID $id 정리 명령 실패: $error');
          } finally {
            await clients.first.close();
          }
        } else if (clients.isNotEmpty) {
          await clients.first.close();
        }
      }
    },
    skip: !const bool.fromEnvironment('RUN_SIGNAGE_TUNNEL_INTEGRATION'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
