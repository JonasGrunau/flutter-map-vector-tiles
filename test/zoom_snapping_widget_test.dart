import 'dart:typed_data';

import 'package:flutter/material.dart' hide Theme;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/lifecycle_harness.dart';
import 'fixtures/mvt_builder.dart';

/// A tile crossed by one horizontal road at half its height, edge to edge.
Uint8List _roadTile() => MvtTileBuilder()
    .layer('road', extent: extent)
    .feature(type: 2, geometry: [
      cmd(1, 1), zig(-64), zig(extent ~/ 2), //
      cmd(2, 1), zig(extent + 128), zig(0),
    ])
    .done()
    .build();

/// A blue background under red roads 8 px wide at every zoom.
Theme _roadTheme() => const ThemeReader().read({
      'layers': [
        {
          'id': 'bg',
          'type': 'background',
          'paint': {'background-color': '#0000ff'},
        },
        {
          'id': 'road',
          'type': 'line',
          'source': 's',
          'source-layer': 'road',
          'paint': {'line-color': '#ff0000', 'line-width': 8},
        },
      ],
    });

/// The widest run of road-coloured pixels down the middle of the map.
Future<int> _roadWidth(WidgetTester tester) async {
  var widest = 0, run = 0;
  for (final c in await pixelColumn(tester, 0.5)) {
    run = c.r > c.b ? run + 1 : 0;
    if (run > widest) widest = run;
  }
  return widest;
}

void main() {
  setUp(VectorTileLayer.clearMemoryCache);

  testWidgets('switching zoomSnapping redraws the map at the new level',
      (tester) async {
    tester.view.physicalSize = const Size(600, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // At 14.6 the level below is 14 and the nearest one 15.
    final provider = EverywhereProvider(fullTile());
    final controller = MapController();
    await tester.pumpWidget(app(controller, provider, initialZoom: 14.6));
    await settleLoads(tester, provider);
    expect({for (final key in provider.served) key.z}, {14});

    await tester.pumpWidget(app(controller, provider,
        initialZoom: 14.6, zoomSnapping: ZoomSnapping.nearest));
    await settleLoads(tester, provider);
    expect({for (final key in provider.served) key.z}, contains(15));
    expect(await centrePixel(tester), land);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('just below a whole zoom, nearest keeps lines at their width',
      (tester) async {
    // The issue (#48): a style's 8-px line drawn into the level-below
    // image and stretched to 14.99 is nearly 16 px wide; drawn into the
    // nearest level's image it is the 8 px the style asks for.
    tester.view.physicalSize = const Size(600, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<int> widthAt(ZoomSnapping snapping) async {
      VectorTileLayer.clearMemoryCache();
      final provider = EverywhereProvider(_roadTile());
      await tester.pumpWidget(app(MapController(), provider,
          initialZoom: 14.99, theme: _roadTheme(), zoomSnapping: snapping));
      // Mostly background, so not "painted" by the harness's measure:
      // wait for the loads to stop, then for a road to show.
      await settleLoads(tester, provider, painted: false);
      expect(await pumpUntil(tester, () async => await _roadWidth(tester) > 0),
          isTrue,
          reason: 'no road was ever drawn');
      final width = await _roadWidth(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      return width;
    }

    expect(await widthAt(ZoomSnapping.floor), inInclusiveRange(15, 17));
    expect(await widthAt(ZoomSnapping.nearest), inInclusiveRange(7, 9));
  });

  testWidgets('nearest snapping draws the level above past the half zoom',
      (tester) async {
    tester.view.physicalSize = const Size(600, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final provider = EverywhereProvider(fullTile());
    await tester.pumpWidget(app(MapController(), provider,
        initialZoom: 13.6, zoomSnapping: ZoomSnapping.nearest));
    await settleLoads(tester, provider);
    expect({for (final key in provider.served) key.z}, {14});
    expect(await centrePixel(tester), land);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
