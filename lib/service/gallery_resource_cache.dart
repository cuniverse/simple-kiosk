import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'app_logger.dart';
import 'runtime_paths.dart';

class _CachedResource {
  final Uint8List bytes;
  final DateTime checkedAt;
  final String? etag;
  final String? lastModified;

  const _CachedResource(
      this.bytes, this.checkedAt, this.etag, this.lastModified);
}

/// 화면보호기용 이미지와 게시판 응답을 버전 폴더 밖에 보관한다.
/// 같은 URL의 동시 요청은 합치고, 실패 시 기존 파일을 유지한다.
class GalleryResourceCache extends ChangeNotifier {
  static final shared = GalleryResourceCache();
  static const imageMaxAge = Duration(days: 7);
  static const _retryDelay = Duration(minutes: 5);
  static const _requestTimeout = Duration(seconds: 30);
  static const _retention = Duration(days: 30);
  static const _headers = {'User-Agent': 'SimpleKiosk/1.0 gallery-screen'};

  final Directory? _directory;
  final bool _persistent;
  final http.Client _client;
  final bool _ownsClient;
  final DateTime Function() _now;
  final _pending = <String, Future<Uint8List>>{};
  final _memory = <String, _CachedResource>{};
  final _failures = <String, (DateTime, Object)>{};
  final int? maxDiskBytes;
  Future<void> _pruneQueue = Future<void>.value();
  Future<void>? _clearing;
  int _generation = 0;

  int get generation => _generation;

  GalleryResourceCache({
    Directory? directory,
    bool persistent = true,
    http.Client? client,
    DateTime Function()? now,
    this.maxDiskBytes,
  })  : _directory = directory,
        _persistent = persistent,
        _client = client ?? http.Client(),
        _ownsClient = client == null,
        _now = now ?? DateTime.now,
        assert(maxDiskBytes == null || maxDiskBytes > 0);

  Directory? get _root {
    if (!_persistent) return null;
    if (_directory != null) return _directory;
    final path = RuntimePaths.child('cache/signage');
    return path == null ? null : Directory(path);
  }

  Future<Uint8List> read(
    Uri uri, {
    Duration maxAge = imageMaxAge,
    int? maxBytes,
  }) {
    final clearing = _clearing;
    if (clearing != null) {
      return clearing
          .then((_) => read(uri, maxAge: maxAge, maxBytes: maxBytes));
    }
    if (!uri.hasAuthority || !const {'http', 'https'}.contains(uri.scheme)) {
      return Future.error(ArgumentError('HTTP(S) resource required'));
    }
    final key = uri.toString();
    final pending = _pending[key];
    if (pending != null) return pending;
    late final Future<Uint8List> operation;
    operation = _read(uri, maxAge, maxBytes).whenComplete(() {
      if (identical(_pending[key], operation)) _pending.remove(key);
    });
    _pending[key] = operation;
    return operation;
  }

  Future<Uint8List> _read(Uri uri, Duration maxAge, int? maxBytes) async {
    final key = uri.toString();
    final cached = await _load(key);
    if (cached != null && _now().difference(cached.checkedAt) < maxAge) {
      return cached.bytes;
    }
    final failure = _failures[key];
    if (failure != null && _now().difference(failure.$1) < _retryDelay) {
      if (cached != null) return cached.bytes;
      throw failure.$2;
    }
    final abort = Completer<void>();
    try {
      final request =
          http.AbortableRequest('GET', uri, abortTrigger: abort.future)
            ..headers.addAll(_headers);
      if (cached?.etag case final etag?) {
        request.headers['If-None-Match'] = etag;
      }
      if (cached?.lastModified case final modified?) {
        request.headers['If-Modified-Since'] = modified;
      }
      final response = await (() async {
        final response = await _client.send(request);
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.stream) {
          if (maxBytes != null && bytes.length + chunk.length > maxBytes) {
            throw StateError('Screen saver resource exceeds $maxBytes bytes');
          }
          bytes.add(chunk);
        }
        return (response, bytes.takeBytes());
      })()
          .timeout(_requestTimeout);
      final headers = response.$1.headers;
      final status = response.$1.statusCode;
      final Uint8List bytes;
      if (status == HttpStatus.notModified && cached != null) {
        bytes = cached.bytes;
      } else if (status == HttpStatus.ok && response.$2.isNotEmpty) {
        bytes = response.$2;
      } else {
        throw http.ClientException(
            'HTTP $status (empty or invalid response)', uri);
      }
      final updated = _CachedResource(
          bytes,
          _now(),
          headers['etag'] ?? cached?.etag,
          headers['last-modified'] ?? cached?.lastModified);
      // A replacement without validators must not retain the old validators.
      final entry = status == HttpStatus.notModified
          ? updated
          : _CachedResource(
              bytes, _now(), headers['etag'], headers['last-modified']);
      await _save(key, entry);
      _failures.remove(key);
      return bytes;
    } catch (error) {
      _failures[key] = (_now(), error);
      AppLogger.warning(
          LogCategory.app,
          'Screen saver download failed; retry deferred for 5 minutes: '
          '${uri.origin}${uri.path} ($error)');
      if (cached != null) return cached.bytes;
      rethrow;
    } finally {
      if (!abort.isCompleted) abort.complete();
    }
  }

  String _hash(String key) => sha256.convert(utf8.encode(key)).toString();

  Future<_CachedResource?> _load(String key) async {
    if (_memory.containsKey(key)) return _memory[key];
    final root = _root;
    if (root == null) return _memory[key];
    try {
      final hash = _hash(key);
      final metadata =
          jsonDecode(await File('${root.path}/$hash.json').readAsString())
              as Map<String, dynamic>;
      final file = File('${root.path}/$hash.body');
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty ||
          metadata['sha256'] != sha256.convert(bytes).toString()) {
        return null;
      }
      final now = _now();
      if (now.difference(await file.lastModified()) >
          const Duration(hours: 1)) {
        await file.setLastModified(now);
      }
      return _CachedResource(
          bytes,
          DateTime.parse(metadata['checkedAt'] as String),
          metadata['etag'] as String?,
          metadata['lastModified'] as String?);
    } catch (_) {
      return null;
    }
  }

  Future<void> _save(String key, _CachedResource entry) async {
    final root = _root;
    if (root == null) {
      _remember(key, entry);
      return;
    }
    try {
      await root.create(recursive: true);
      final hash = _hash(key);
      final temporary = File('${root.path}/$hash.tmp');
      await temporary.writeAsBytes(entry.bytes, flush: true);
      await temporary.rename('${root.path}/$hash.body');
      await RuntimePaths.atomicWrite(
          '${root.path}/$hash.json',
          jsonEncode({
            'checkedAt': entry.checkedAt.toUtc().toIso8601String(),
            'etag': entry.etag,
            'lastModified': entry.lastModified,
            'sha256': sha256.convert(entry.bytes).toString(),
          }));
      _memory.remove(key);
      await _prune(root);
    } catch (error) {
      // A full/unwritable cache must not stop playback of a successful download.
      AppLogger.warning(
          LogCategory.app, 'Screen saver cache write failed: $error');
      _remember(key, entry);
    }
  }

  void _remember(String key, _CachedResource entry) {
    _memory[key] = entry;
    while (_memory.length > 100 ||
        _memory.values.fold<int>(0, (sum, item) => sum + item.bytes.length) >
            32 * 1024 * 1024) {
      _memory.remove(_memory.keys.first);
    }
  }

  Future<void> _prune(Directory root) {
    final operation = _pruneQueue.then((_) => _pruneNow(root));
    _pruneQueue = operation.catchError((_) {});
    return operation;
  }

  Future<void> _pruneNow(Directory root) async {
    final now = _now();
    final files = <(File, FileStat)>[];
    await for (final file in root.list()) {
      if (file is File && RegExp(r'[a-f0-9]{64}\.body$').hasMatch(file.path)) {
        files.add((file, await file.stat()));
      }
    }
    files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    var total = files.fold<int>(0, (sum, item) => sum + item.$2.size);
    for (final (file, stat) in files) {
      final hash = file.uri.pathSegments.last.split('.').first;
      if ((maxDiskBytes != null && total > maxDiskBytes!) ||
          now.difference(stat.modified) > _retention) {
        await file.delete();
        final metadata = File('${root.path}/$hash.json');
        if (await metadata.exists()) await metadata.delete();
        total -= stat.size;
      }
    }
  }

  void close() {
    if (_ownsClient) _client.close();
  }

  /// Wait for old writes and hold new reads until deletion finishes, so an
  /// in-flight download cannot silently restore the cache after a reset.
  Future<void> clear() {
    final clearing = _clearing;
    if (clearing != null) return clearing;
    late final Future<void> operation;
    operation = _clearNow().whenComplete(() {
      _clearing = null;
      _generation++;
      notifyListeners();
    });
    _clearing = operation;
    return operation;
  }

  Future<void> _clearNow() async {
    await Future.wait(_pending.values.map((pending) =>
        pending.then<void>((_) {}, onError: (Object _, StackTrace __) {})));
    await _pruneQueue;
    _memory.clear();
    _failures.clear();
    final root = _root;
    if (root == null || !await root.exists()) return;
    final ownedFile =
        RegExp(r'^[a-f0-9]{64}\.(body|json|tmp)(\.tmp-\d+-\d+-\d+)?$');
    await for (final file in root.list(followLinks: false)) {
      if (file is File && ownedFile.hasMatch(file.uri.pathSegments.last)) {
        await file.delete();
      }
    }
  }

  Future<void> rejectImage(Uri uri, Object error, {int? generation}) async {
    if (_clearing != null ||
        (generation != null && generation != _generation)) {
      return;
    }
    final key = uri.toString();
    _memory.remove(key);
    _failures[key] = (_now(), error);
    final root = _root;
    if (root == null) return;
    for (final extension in ['body', 'json']) {
      try {
        final file = File('${root.path}/${_hash(key)}.$extension');
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }
}
