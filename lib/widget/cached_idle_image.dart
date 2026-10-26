import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../service/gallery_resource_cache.dart';

/// Network image whose encoded bytes survive memory eviction, restarts and updates.
class CachedIdleImageProvider extends ImageProvider<CachedIdleImageProvider> {
  final String url;
  final GalleryResourceCache cache;
  final int generation;

  CachedIdleImageProvider(this.url, {GalleryResourceCache? cache})
      : cache = cache ?? GalleryResourceCache.shared,
        generation = (cache ?? GalleryResourceCache.shared).generation;

  static Future<void> clearCache() async {
    try {
      await GalleryResourceCache.shared.clear();
    } finally {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    }
  }

  @override
  Future<CachedIdleImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
          CachedIdleImageProvider key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(key, decode), scale: 1);

  Future<ui.Codec> _load(
      CachedIdleImageProvider key, ImageDecoderCallback decode) async {
    try {
      final bytes = await cache.read(Uri.parse(url));
      try {
        return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
      } catch (error) {
        await cache.rejectImage(Uri.parse(url), error, generation: generation);
        rethrow;
      }
    } catch (_) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is CachedIdleImageProvider &&
      other.url == url &&
      identical(other.cache, cache) &&
      other.generation == generation;

  @override
  int get hashCode => Object.hash(url, cache, generation);
}

class CachedIdleImage extends StatelessWidget {
  final String url;
  final BoxFit fit;
  final FilterQuality filterQuality;
  final GalleryResourceCache? cache;

  const CachedIdleImage(
      {super.key,
      required this.url,
      this.fit = BoxFit.contain,
      this.cache,
      this.filterQuality = FilterQuality.low});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: cache ?? GalleryResourceCache.shared,
      builder: (context, _) => Image(
            image: CachedIdleImageProvider(url, cache: cache),
            fit: fit,
            gaplessPlayback: true,
            filterQuality: filterQuality,
            errorBuilder: (_, __, ___) => const ColoredBox(
              color: Color(0xFF111827),
              child: Center(
                  child: Icon(Icons.church_outlined,
                      size: 120, color: Color(0xFFD1D5DB))),
            ),
          ));
}
