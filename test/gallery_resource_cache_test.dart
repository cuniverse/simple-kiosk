import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:simple_kiosk/model/idle_config.dart';
import 'package:simple_kiosk/service/gallery_feed_loader.dart';
import 'package:simple_kiosk/service/gallery_resource_cache.dart';
import 'package:simple_kiosk/widget/cached_idle_image.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  final uri = Uri.parse('https://example.com/image.jpg');
  var now = DateTime(2026, 10, 26);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('gallery-cache-test-');
    now = DateTime(2026, 10, 26);
  });
  tearDown(() async {
    PaintingBinding.instance.imageCache.clear();
    await directory.delete(recursive: true);
  });

  test('disk cache survives a new cache instance and memory eviction',
      () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('image bytes', 200);
    });
    for (var restart = 0; restart < 2; restart++) {
      final cache = GalleryResourceCache(
          directory: directory, client: client, now: () => now);
      expect(utf8.decode(await cache.read(uri)), 'image bytes');
      cache.close();
    }
    expect(requests, 1);
  });

  test('100 simultaneous requests share one download', () async {
    var requests = 0;
    final ready = Completer<http.Response>();
    final cache = GalleryResourceCache(
        directory: directory,
        client: MockClient((_) {
          requests++;
          return ready.future;
        }));
    final readers = List.generate(100, (_) => cache.read(uri));
    ready.complete(http.Response('one download', 200));
    final results = await Future.wait(readers);
    expect(requests, 1);
    expect(
        results.every((bytes) => utf8.decode(bytes) == 'one download'), isTrue);
  });

  test('reset removes cache files and validators but preserves other files',
      () async {
    var requests = 0;
    final cache = GalleryResourceCache(
        directory: directory,
        client: MockClient((request) async {
          requests++;
          expect(request.headers['if-none-match'], isNull);
          return http.Response('image $requests', 200,
              headers: {'etag': '"v$requests"'});
        }));
    final unrelated = File('${directory.path}/keep.txt');
    await unrelated.writeAsString('keep');
    await cache.read(uri);
    final previousKey = CachedIdleImageProvider(uri.toString(), cache: cache);
    await cache.clear();
    expect(await directory.list().toList(), [isA<File>()]);
    expect(await unrelated.readAsString(), 'keep');
    expect(CachedIdleImageProvider(uri.toString(), cache: cache),
        isNot(previousKey));
    expect(utf8.decode(await cache.read(uri)), 'image 2');
    expect(requests, 2);
  });

  test('reset waits for active writes and gates new requests until deletion',
      () async {
    var requests = 0;
    final firstResponse = Completer<http.Response>();
    final started = Completer<void>();
    final events = <String>[];
    final cache = GalleryResourceCache(
        directory: directory,
        client: MockClient((_) async {
          requests++;
          events.add('request $requests');
          if (requests == 1) {
            started.complete();
            return firstResponse.future;
          }
          return http.Response('fresh', 200);
        }));
    cache.addListener(() => events.add('cleared'));
    final original = cache.read(uri);
    await started.future;
    final clearing = cache.clear();
    expect(identical(cache.clear(), clearing), isTrue);
    final next = cache.read(uri);
    await Future<void>.delayed(Duration.zero);
    expect(requests, 1);
    firstResponse.complete(http.Response('old', 200));
    expect(utf8.decode(await original), 'old');
    await clearing;
    expect(utf8.decode(await next), 'fresh');
    expect(utf8.decode(await cache.read(uri)), 'fresh');
    expect(events, ['request 1', 'cleared', 'request 2']);
  });

  test('reset removes memory fallback and failed-request backoff', () async {
    var requests = 0;
    final cache = GalleryResourceCache(
        persistent: false,
        client: MockClient((_) async {
          requests++;
          return requests == 1
              ? http.Response('failed', 403)
              : http.Response('fresh $requests', 200);
        }));
    await expectLater(cache.read(uri), throwsA(isA<http.ClientException>()));
    await cache.clear();
    expect(utf8.decode(await cache.read(uri)), 'fresh 2');
    await cache.clear();
    expect(utf8.decode(await cache.read(uri)), 'fresh 3');
    expect(requests, 3);
  });

  test('a late decode failure from before reset cannot remove fresh bytes',
      () async {
    var requests = 0;
    final cache = GalleryResourceCache(
        directory: directory,
        client:
            MockClient((_) async => http.Response('image ${++requests}', 200)));
    final oldGeneration = cache.generation;
    await cache.read(uri);
    await cache.clear();
    await cache.read(uri);
    await cache.rejectImage(uri, StateError('old decode failed'),
        generation: oldGeneration);
    expect(utf8.decode(await cache.read(uri)), 'image 2');
    expect(requests, 2);
  });

  testWidgets('a displayed image reloads after a reset without restarting',
      (tester) async {
    var requests = 0;
    final png = await tester
        .runAsync(() => File('assets/icons/languages/kr.png').readAsBytes());
    final cache = GalleryResourceCache(
        persistent: false,
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(png!, 200);
        }));
    await tester.pumpWidget(
        MaterialApp(home: CachedIdleImage(url: uri.toString(), cache: cache)));
    await cache.read(uri);
    await tester.pump();
    expect(requests, 1);
    final oldKey = tester.widget<Image>(find.byType(Image)).image;
    await cache.clear();
    await tester.pump();
    final newKey = tester.widget<Image>(find.byType(Image)).image;
    expect(newKey, isNot(oldKey));
    await cache.read(uri);
    await tester.pump();
    expect(requests, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  }, timeout: const Timeout(Duration(seconds: 15)));

  test('expired responses use ETag and Last-Modified and reuse 304 bytes',
      () async {
    var requests = 0;
    final cache = GalleryResourceCache(
        directory: directory,
        now: () => now,
        client: MockClient((request) async {
          requests++;
          if (requests == 1) {
            return http.Response('cached body', 200, headers: {
              'etag': '"v1"',
              'last-modified': 'Sun, 25 Oct 2026 00:00:00 GMT'
            });
          }
          expect(request.headers['if-none-match'], '"v1"');
          expect(request.headers['if-modified-since'],
              'Sun, 25 Oct 2026 00:00:00 GMT');
          return http.Response('', 304);
        }));
    await cache.read(uri, maxAge: const Duration(minutes: 5));
    now = now.add(const Duration(minutes: 6));
    expect(
        utf8.decode(await cache.read(uri, maxAge: const Duration(minutes: 5))),
        'cached body');
    await cache.read(uri, maxAge: const Duration(minutes: 5));
    expect(requests, 2);
  });

  test('replacement 200 persists new bytes and drops obsolete validators',
      () async {
    var requests = 0;
    final cache = GalleryResourceCache(
        directory: directory,
        now: () => now,
        client: MockClient((request) async {
          requests++;
          if (requests == 1) {
            return http.Response('old', 200, headers: {'etag': '"old"'});
          }
          if (requests == 3) expect(request.headers['if-none-match'], isNull);
          return http.Response('new', 200);
        }));
    await cache.read(uri);
    now = now.add(const Duration(days: 8));
    expect(utf8.decode(await cache.read(uri)), 'new');
    now = now.add(const Duration(days: 8));
    await cache.read(uri);
    expect(requests, 3);
  });

  test('offline/403 refresh keeps a good disk copy and backs off retries',
      () async {
    var requests = 0;
    final cache = GalleryResourceCache(
        directory: directory,
        now: () => now,
        client: MockClient((_) async {
          requests++;
          return requests == 1
              ? http.Response('good', 200)
              : http.Response('denied', 403);
        }));
    await cache.read(uri);
    now = now.add(const Duration(days: 8));
    for (var attempt = 0; attempt < 20; attempt++) {
      expect(utf8.decode(await cache.read(uri)), 'good');
    }
    expect(requests, 2);
    now = now.add(const Duration(minutes: 6));
    await cache.read(uri);
    expect(requests, 3);
  });

  test('failed and oversized downloads are not cached or requested each slide',
      () async {
    var requests = 0;
    final cache = GalleryResourceCache(
        directory: directory,
        now: () => now,
        client: MockClient((_) async {
          requests++;
          return http.Response('too large', 200);
        }));
    for (var attempt = 0; attempt < 5; attempt++) {
      await expectLater(cache.read(uri, maxBytes: 3), throwsStateError);
    }
    expect(requests, 1);
    expect(await directory.list().toList(), isEmpty);
  });

  test('a partially written/corrupt body is downloaded again', () async {
    var requests = 0;
    final cache = GalleryResourceCache(
        directory: directory,
        now: () => now,
        client: MockClient((_) async {
          requests++;
          return http.Response('valid', 200);
        }));
    await cache.read(uri);
    final body = (await directory.list().toList())
        .whereType<File>()
        .singleWhere((file) => file.path.endsWith('.body'));
    await body.writeAsString('corrupt');
    expect(utf8.decode(await cache.read(uri)), 'valid');
    expect(requests, 2);
  });

  test('re-entering a gallery reuses both listing and post HTML', () async {
    var requests = 0;
    final cache = GalleryResourceCache(
        directory: directory,
        now: () => now,
        client: MockClient((request) async {
          requests++;
          return http.Response(
              request.url.path == '/board'
                  ? '<div class="card"><a class="bo_tit" href="/post/1">Post</a></div>'
                  : '<div id="bo_v_con"><img src="/image.jpg"></div>',
              200);
        }));
    for (var entry = 0; entry < 10; entry++) {
      final loader = GalleryFeedLoader(cache: cache);
      final items = await loader.load(
          const GalleryConfig(url: 'https://example.com/board', maxPosts: 1));
      expect(items.single.imageUrl, 'https://example.com/image.jpg');
      loader.close();
    }
    expect(requests, 2);
  });

  test('original image dimensions survive caching and memory eviction',
      () async {
    var requests = 0;
    final png = await File('assets/icons/languages/kr.png').readAsBytes();
    final cache = GalleryResourceCache(
        directory: directory,
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(png, 200);
        }));
    for (var iteration = 0; iteration < 2; iteration++) {
      final provider = CachedIdleImageProvider(uri.toString(), cache: cache);
      final ready = Completer<ImageInfo>();
      final stream = provider.resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener(
          (image, _) => ready.complete(image.clone()),
          onError: ready.completeError);
      stream.addListener(listener);
      final image = await ready.future;
      expect(image.image.width, png.buffer.asByteData().getUint32(16));
      expect(image.image.height, png.buffer.asByteData().getUint32(20));
      image.dispose();
      stream.removeListener(listener);
      PaintingBinding.instance.imageCache.clear();
    }
    expect(requests, 1);
  });
}
