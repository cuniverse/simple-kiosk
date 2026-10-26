import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_kiosk/service/web_admin_ssh_tunnel_controller.dart';

class _Forward implements SSHRemoteUnixForward {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements SSHClient {
  final paths = <String>[];
  final commands = <String>[];
  late Future<SSHRemoteUnixForward?> Function(String path) forward;
  Future<SSHRunResult> Function()? runCommand;

  @override
  Future<SSHRemoteUnixForward?> forwardRemoteUnix(String path) async {
    paths.add(path);
    return forward(path);
  }

  @override
  Future<SSHRunResult> runWithResult(
    String command, {
    bool runInPty = false,
    bool stdout = true,
    bool stderr = true,
    Map<String, String>? environment,
  }) async {
    commands.add(command);
    if (runCommand == null) return _result(0);
    return runCommand!();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

SSHRunResult _result(int? exitCode, {String error = ''}) => SSHRunResult(
      output: Uint8List(0),
      stdout: Uint8List(0),
      stderr: Uint8List.fromList(utf8.encode(error)),
      exitCode: exitCode,
      exitSignal: null,
    );

Future<SSHRemoteUnixForward?> _assign(
  _Client client, {
  String id = 'church-lobby',
  bool fixed = true,
  bool Function()? isCurrent,
  Duration timeout = const Duration(seconds: 1),
}) =>
    WebAdminSshTunnelController.forwardForId(
      client,
      id,
      fixed: fixed,
      isCurrent: isCurrent ?? () => true,
      timeout: timeout,
    );

void main() {
  test('fixed ID succeeds without removing an available socket', () async {
    final forward = _Forward();
    final client = _Client()..forward = (_) async => forward;
    expect(await _assign(client), same(forward));
    expect(client.paths, ['/run/signage/church-lobby.sock']);
    expect(client.commands, isEmpty);
  });

  test('fixed ID replaces only its socket and reuses the exact ID', () async {
    final forward = _Forward();
    final client = _Client();
    client.forward = (_) async => client.paths.length.isOdd ? null : forward;
    for (var connection = 0; connection < 2; connection++) {
      expect(await _assign(client), same(forward));
    }
    expect(client.paths, List.filled(4, '/run/signage/church-lobby.sock'));
    expect(client.commands, hasLength(2));
    expect(client.commands.toSet(), hasLength(1));
    expect(client.commands.first, 'signage-reset-socket church-lobby');
  });

  test('automatic allocation leaves occupied sockets untouched', () async {
    final forward = _Forward();
    final client = _Client();
    client.forward = (_) async => client.paths.length == 1 ? null : forward;
    String? assignedId;
    for (final id in WebAdminSshTunnelController.candidateIds('ysignage7')) {
      if (await _assign(client, id: id, fixed: false) != null) {
        assignedId = id;
        break;
      }
    }
    expect(assignedId, 'ysignage1');
    expect(client.paths,
        ['/run/signage/ysignage7.sock', '/run/signage/ysignage1.sock']);
    expect(client.commands, isEmpty);
  });

  test('permission errors and missing exit status prevent rebinding', () async {
    for (final exitCode in [1, null]) {
      final client = _Client();
      client.forward = (_) async => null;
      client.runCommand =
          () async => _result(exitCode, error: 'Permission denied');
      await expectLater(
        _assign(client),
        throwsA(isA<StateError>()
            .having((e) => e.message, 'reason', contains('Permission denied'))),
      );
      expect(client.paths, hasLength(1));
      expect(client.commands, hasLength(1));
    }
  });

  test('SSH command rejection propagates without another ID attempt', () async {
    final client = _Client();
    client.forward = (_) async => null;
    client.runCommand = () async => throw StateError('exec request failed');
    await expectLater(_assign(client), throwsStateError);
    expect(client.paths, hasLength(1));
  });

  test('cleanup timeout prevents rebinding', () async {
    final client = _Client();
    client.forward = (_) async => null;
    client.runCommand = () => Completer<SSHRunResult>().future;
    await expectLater(
      _assign(client, timeout: const Duration(milliseconds: 5)),
      throwsA(isA<TimeoutException>()),
    );
    expect(client.paths, hasLength(1));
    expect(client.commands, hasLength(1));
  });

  test('forwarding timeout does not remove an unconfirmed socket', () async {
    final client = _Client()
      ..forward = (_) => Completer<SSHRemoteUnixForward?>().future;
    await expectLater(
      _assign(client, timeout: const Duration(milliseconds: 5)),
      throwsA(isA<TimeoutException>()),
    );
    expect(client.commands, isEmpty);
  });

  test('a refused replacement never falls back to numbered IDs', () async {
    final client = _Client()..forward = (_) async => null;
    expect(await _assign(client), isNull);
    expect(client.paths, List.filled(2, '/run/signage/church-lobby.sock'));
    expect(client.commands, hasLength(1));
  });

  test('obsolete allocation cannot remove a socket or rebind', () async {
    var current = true;
    final firstRequest = Completer<SSHRemoteUnixForward?>();
    final client = _Client()..forward = (_) => firstRequest.future;
    final assignment = _assign(client, isCurrent: () => current);
    current = false;
    firstRequest.complete(null);
    expect(await assignment, isNull);
    expect(client.commands, isEmpty);

    current = true;
    final cleanup = Completer<SSHRunResult>();
    client.forward = (_) async => null;
    client.runCommand = () {
      current = false;
      return cleanup.future;
    };
    final replacement = _assign(client, isCurrent: () => current);
    cleanup.complete(_result(0));
    expect(await replacement, isNull);
    expect(client.paths, hasLength(2));
    expect(client.commands, hasLength(1));
  });

  test('invalid paths are rejected before any SSH request', () async {
    final client = _Client()..forward = (_) async => null;
    for (final id in ['', '../other', "a';rm -rf /;#", 'CHURCH', ' church ']) {
      await expectLater(_assign(client, id: id), throwsFormatException);
    }
    expect(client.paths, isEmpty);
    expect(client.commands, isEmpty);
  });

  test('63-character and previously numbered IDs are never rewritten',
      () async {
    for (final id in ['building-7-1', List.filled(63, 'a').join()]) {
      final client = _Client()..forward = (_) async => null;
      await _assign(client, id: id);
      expect(client.paths, List.filled(2, '/run/signage/$id.sock'));
      expect(client.commands.single, 'signage-reset-socket $id');
    }
  });

  test('reconnect status exposes the failure reason', () {
    final controller = WebAdminSshTunnelController();
    addTearDown(controller.dispose);
    controller
      ..status = WebAdminSshTunnelStatus.reconnecting
      ..lastError = 'Permission denied';
    expect(controller.statusText, contains('Permission denied'));
    expect(controller.forwardingStateText, contains('Permission denied'));
  });
}
