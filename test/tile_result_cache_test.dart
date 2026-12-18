import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Theme;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart';
import 'package:flutter_map_vector_tiles/src/grid/tile_result_cache.dart';
import 'package:flutter_map_vector_tiles/src/pipeline/prepared_tile.dart';
import 'package:flutter_map_vector_tiles/src/pipeline/tile_processor.dart';
import 'package:flutter_map_vector_tiles/src/render/display_tile_data.dart';
import 'package:flutter_map_vector_tiles/src/render/extrusion_layouter.dart';
import 'package:flutter_map_vector_tiles/src/render/symbol_layouter.dart'
    hide SymbolInstance;
import 'package:flutter_map_vector_tiles/src/render/tile_rasterizer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'fixtures/lifecycle_harness.dart';
import 'fixtures/mvt_builder.dart';
import 'show_labels_test.dart'
    show hasColor, labelApp, labelColor, labelledTile;

/// The 3D buildings of a data tile of 40 × 40 houses, as a display tile
/// over it lays them out.
List<ExtrusionLayout> _buildings(TileKey tile) {
  final layer = MvtTileBuilder().layer('building');
  for (var i = 0; i < 40; i++) {
    for (var j = 0; j < 40; j++) {
      layer.feature(type: 3, properties: {
        'h': 10 + i + j,
      }, geometry: [
        cmd(1, 1), zig(i * 100 + 10), zig(j * 100 + 10), //
        cmd(2, 3), zig(70), zig(0), zig(0), zig(70), zig(-70), zig(0),
        cmd(7, 1),
      ]);
    }
  }
  final prepared = prepareTileSync(PrepareInput(
    z: tile.z,
    x: tile.x,
    y: tile.y,
    bytes: layer.done().build(),
    layerProperties: const {'building': null},
    extrusionLayers: const {'building'},
  ));
  final theme = const ThemeReader().read({
    'layers': [
      {
        'id': 'b',
        'type': 'fill-extrusion',
        'source': 's',
        'source-layer': 'building',
        'paint': {
          'fill-extrusion-color': '#e0d8cc',
          'fill-extrusion-height': ['get', 'h'],
        },
      },
    ],
  });
  return ExtrusionLayouter.layout(
    layers: ExtrusionLayouter.layersOf(theme),
    data: DisplayTileData(
        displayKey: tile, sources: <String, PreparedTile>{'s': prepared}),
    styleZoom: tile.z.toDouble(),
    bandStart: 0,
  )!;
}

ui.Image _image(int size) {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
    ui.Paint()..color = const ui.Color(0xff00ff00),
  );
  final picture = recorder.endRecording();
  final image = picture.toImageSync(size, size);
  picture.dispose();
  return image;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TileResultCache', () {
    test('a handed-out clone survives eviction of the master', () {
      final cache = TileResultCache.forSignature('t-clone', 10 * 1024 * 1024);
      addTearDown(cache.clear);
      cache.put(const TileKey(1, 0, 0),
          image: _image(4), symbols: const [], renderedWith: const {'s'});

      final entry = cache.get(const TileKey(1, 0, 0))!;
      final clone = entry.image!.clone();
      cache.clear(); // disposes the master
      expect(clone.debugDisposed, isFalse);
      expect(clone.width, 4);
      clone.dispose();
    });

    test('byte accounting evicts oldest entries past the budget', () {
      // 8x8 RGBA = 256 bytes + 64 overhead per entry; budget fits two.
      final cache = TileResultCache.forSignature('t-bytes', 700);
      addTearDown(cache.clear);
      for (var x = 0; x < 3; x++) {
        cache.put(TileKey(2, x, 0),
            image: _image(8), symbols: const [], renderedWith: const {});
      }
      expect(cache.length, 2);
      expect(cache.get(const TileKey(2, 0, 0)), isNull, reason: 'evicted');
      expect(cache.get(const TileKey(2, 2, 0)), isNotNull);
    });

    test('an over image counts towards the budget and is evicted with it', () {
      // The layers above 3D buildings: a second image of a tile.
      final cache = TileResultCache.forSignature('t-over', 10 * 1024 * 1024);
      addTearDown(cache.clear);
      final over = _image(8);
      cache.put(const TileKey(2, 0, 0),
          image: _image(8),
          over: over,
          symbols: const [],
          renderedWith: const {});
      expect(cache.totalCost, 2 * 256 + 64);
      final kept = cache.get(const TileKey(2, 0, 0))!.over!.clone();
      cache.clear();
      expect(over.debugDisposed, isTrue);
      expect(kept.debugDisposed, isFalse);
      kept.dispose();
    });

    test('3D buildings count towards the budget, mesh and all', () {
      // They outlive the decoded tile they come from: what they keep
      // reachable is the cache's to account for.
      const key = TileKey(14, 8192, 8192);
      final buildings = _buildings(key);
      final layout = buildings.single;
      final cache =
          TileResultCache.forSignature('t-extrusions', 10 * 1024 * 1024);
      addTearDown(cache.clear);
      cache.put(key,
          image: _image(4),
          symbols: const [],
          extrusions: buildings,
          renderedWith: const {'s'});
      expect(cache.totalCost,
          4 * 4 * 4 + 64 + layout.byteSize + layout.mesh.byteSize);
    });

    test('tiles whose 3D buildings are past the budget are evicted', () {
      // Each tile's image is 64 bytes, its buildings tens of KB: by the
      // images alone a 4 KB budget holds all four tiles.
      final cache = TileResultCache.forSignature('t-extrusions-budget', 4096);
      addTearDown(cache.clear);
      for (var x = 0; x < 4; x++) {
        final key = TileKey(14, 8192 + x, 8192);
        cache.put(key,
            image: _image(4),
            symbols: const [],
            extrusions: _buildings(key),
            renderedWith: const {'s'});
      }
      // The newest is kept, past the budget or not.
      expect(cache.length, 1);
      final kept = cache.get(const TileKey(14, 8195, 8192))!;
      var pinned = 0;
      for (final layout in kept.extrusions) {
        pinned += layout.byteSize + layout.mesh.byteSize;
      }
      expect(pinned, greaterThan(4096));
      expect(cache.totalCost, greaterThanOrEqualTo(pinned));
    });

    test('releaseSignature frees a signature without creating one', () {
      final cache = TileResultCache.forSignature('t-release', 10 * 1024 * 1024);
      cache.put(const TileKey(1, 1, 1),
          image: _image(4), symbols: const [], renderedWith: const {});

      TileResultCache.releaseSignature('t-release');
      expect(cache.length, 0);
      // Asking about an unused signature must not mint a cache for it.
      TileResultCache.releaseSignature('t-never-used');
      expect(identical(TileResultCache.forSignature('t-release', 1024), cache),
          isTrue);
      addTearDown(cache.clear);
    });

    test('a new signature releases the least recently used one past budget',
        () {
      // 8x8 RGBA = 256 bytes + 64 overhead; the budget fits two entries,
      // so two full signatures are over it.
      const budget = 700;
      final first = TileResultCache.forSignature('t-lru-a', budget);
      final second = TileResultCache.forSignature('t-lru-b', budget);
      for (final cache in [first, second]) {
        for (var x = 0; x < 2; x++) {
          cache.put(TileKey(2, x, 0),
              image: _image(8), symbols: const [], renderedWith: const {});
        }
      }
      expect(first.length, 2);

      // A third style/sprite/dpr combination: without a bound each one
      // would pin its own budget of GPU textures for the process
      // lifetime, which is what re-reading a style used to do on every
      // map open.
      final third = TileResultCache.forSignature('t-lru-c', budget);
      addTearDown(third.clear);
      expect(first.length, 0, reason: 'least recently used, released');
      expect(second.length, 2, reason: 'still within the combined budget');
      expect(identical(TileResultCache.forSignature('t-lru-b', budget), second),
          isTrue,
          reason: 'a released cache is dropped, a retained one is reused');
    });

    test('removeWhere invalidates matching keys only', () {
      final cache = TileResultCache.forSignature('t-rm', 10 * 1024 * 1024);
      addTearDown(cache.clear);
      for (var x = 0; x < 3; x++) {
        cache.put(TileKey(3, x, 0),
            image: _image(4), symbols: const [], renderedWith: const {});
      }
      cache.removeWhere((key) => key.x == 1);
      expect(cache.get(const TileKey(3, 1, 0)), isNull);
      expect(cache.get(const TileKey(3, 0, 0)), isNotNull);
      expect(cache.get(const TileKey(3, 2, 0)), isNotNull);
    });

    test('forSignature shares one cache per signature, latest budget wins', () {
      final a = TileResultCache.forSignature('t-shared', 1024);
      final b = TileResultCache.forSignature('t-shared', 2048);
      expect(identical(a, b), isTrue);
      expect(
          identical(a, TileResultCache.forSignature('t-other', 1024)), isFalse);
    });
  });

  group('zoom round-trip', () {
    Theme labelledTheme() => const ThemeReader().read({
          'name': 'result-cache-test',
          'layers': [
            {
              'id': 'bg',
              'type': 'background',
              'paint': {'background-color': '#0000ff'},
            },
            {
              'id': 'land',
              'type': 'fill',
              'source': 's',
              'source-layer': 'land',
              'paint': {'fill-color': '#ff0000'},
            },
            {
              // Exercises the symbol phase without painting glyphs over
              // the sampled centre pixel.
              'id': 'poi',
              'type': 'symbol',
              'source': 's',
              'source-layer': 'land',
              'layout': {'text-field': 'X'},
              'paint': {'text-opacity': 0},
            },
          ],
        });

    testWidgets('returning to a zoom level re-renders nothing', (tester) async {
      final controller = MapController();
      final provider = EverywhereProvider(fullTile());
      await tester.pumpWidget(MaterialApp(
        home: RepaintBoundary(
          key: boundaryKey,
          child: FlutterMap(
            mapController: controller,
            options: const MapOptions(
              initialCenter: LatLng(48.1725, 11.7375),
              initialZoom: 14,
            ),
            children: [
              VectorTileLayer(
                theme: labelledTheme(),
                tileProviders: TileProviders({'s': provider}),
                tileOffset: TileOffset.none,
                tileFadeDuration: Duration.zero,
                labelFadeDuration: Duration.zero,
                concurrency: 1,
                diskCacheMaximumSizeInBytes: 0,
              ),
            ],
          ),
        ),
      ));
      // `settle` returns at first paint; keep pumping so the buffer
      // ring finishes too — only *finished* tiles enter the cache.
      await settle(tester);
      await sampleDuring(tester, frames: 40);
      expect(await centrePixel(tester), land);

      controller.move(const LatLng(48.1725, 11.7375), 13);
      await settle(tester);
      await sampleDuring(tester, frames: 40);
      expect(await centrePixel(tester), land);

      final rasterized = TileRasterizer.debugRasterizeCount;
      final laidOut = SymbolLayouter.debugLayoutCount;

      controller.move(const LatLng(48.1725, 11.7375), 14);
      await settle(tester);
      expect(await centrePixel(tester), land);
      expect(TileRasterizer.debugRasterizeCount, rasterized,
          reason: 'the level-14 tiles must come from the result cache');
      expect(SymbolLayouter.debugLayoutCount, laidOut,
          reason: 'symbol extraction must come from the result cache too');
    });

    testWidgets('cached labels are published by the pump, and still drawn',
        (tester) async {
      // The result-cache hit runs inside `build` (no await precedes it),
      // so shaping its labels there would put a whole arriving level's
      // paragraphs into one frame. The shaping is handed to the render
      // pump instead — which must not lose the labels on the way.
      tester.view.physicalSize = const Size(600, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final controller = MapController();
      final provider = EverywhereProvider(labelledTile());
      await tester.pumpWidget(labelApp(controller, provider, showLabels: true));
      // Not `settle`: it waits for the land colour at the centre, and
      // the tile's label sits exactly there.
      expect(
          await pumpUntil(tester, () => hasColor(tester, labelColor)), isTrue,
          reason: 'labels are on screen before the round trip');
      await sampleDuring(tester, frames: 20); // finished tiles reach the cache

      controller.move(const LatLng(48.1725, 11.7375), 13);
      expect(await pumpUntil(tester, () => fullyPainted(tester)), isTrue);
      await sampleDuring(tester, frames: 20);

      // Back to a level whose finished tiles are in the result cache.
      final laidOut = SymbolLayouter.debugLayoutCount;
      controller.move(const LatLng(48.1725, 11.7375), 14);
      expect(
          await pumpUntil(tester, () => hasColor(tester, labelColor)), isTrue,
          reason: 'deferring the shaping to the pump must not drop the labels');
      expect(SymbolLayouter.debugLayoutCount, laidOut,
          reason: 'the labels came from the cache, not a fresh layout');
    });
  });
}
