import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_map_vector_tiles/src/core/tile_key.dart';
import 'package:flutter_map_vector_tiles/src/pipeline/prepared_tile.dart';
import 'package:flutter_map_vector_tiles/src/render/display_tile_data.dart';
import 'package:flutter_map_vector_tiles/src/render/symbol_layouter.dart';
import 'package:flutter_map_vector_tiles/src/render/tile_rasterizer.dart';
import 'package:flutter_map_vector_tiles/src/style/theme.dart';
import 'package:flutter_map_vector_tiles/src/style/theme_reader.dart';
import 'package:flutter_test/flutter_test.dart';

const _extent = 4096;

Theme _theme({
  Map<String, Object?> layout = const {},
  Map<String, Object?> layer = const {},
}) =>
    const ThemeReader().read({
      'layers': [
        {
          'id': 'poi',
          'type': 'symbol',
          'source': 's',
          'source-layer': 'poi',
          'layout': {'text-field': '{name}', 'text-size': 14, ...layout},
          ...layer,
        },
      ],
    });

/// A point feature at [x],[y] in tile-extent units.
PreparedFeature _point(double x, double y, String name) => PreparedFeature(
      id: null,
      type: PreparedGeomType.point,
      parts: [
        Float32List.fromList([x, y])
      ],
      properties: {'name': name},
    );

/// A line feature; [withBounds] mimics decoder-computed bounds so the
/// feature participates in culling (fixtures without bounds never cull).
PreparedFeature _line(List<double> coords, String name,
    {bool withBounds = true}) {
  var minX = double.infinity, minY = double.infinity;
  var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  for (var i = 0; i + 1 < coords.length; i += 2) {
    if (coords[i] < minX) minX = coords[i];
    if (coords[i] > maxX) maxX = coords[i];
    if (coords[i + 1] < minY) minY = coords[i + 1];
    if (coords[i + 1] > maxY) maxY = coords[i + 1];
  }
  return PreparedFeature(
    id: null,
    type: PreparedGeomType.line,
    parts: [Float32List.fromList(coords)],
    properties: {'name': name},
    minX: withBounds ? minX : double.negativeInfinity,
    minY: withBounds ? minY : double.negativeInfinity,
    maxX: withBounds ? maxX : double.infinity,
    maxY: withBounds ? maxY : double.infinity,
  );
}

/// Reference along-line placement: the pre-windowing algorithm — build
/// the full path, enumerate every global target, keep the ones the
/// anchor buffer accepts. The windowed implementation must match it.
({List<double> distances, List<double> xs, List<double> ys})
    _bruteForceAnchors({
  required TileKey displayKey,
  required TileKey dataKey,
  required List<double> part,
  required double spacing,
}) {
  final frac = displayKey.fractionOf(dataKey);
  final scale = TileRasterizer.logicalTileSize / (_extent * frac.scale);
  final offsetX = -frac.dx * TileRasterizer.logicalTileSize / frac.scale;
  final offsetY = -frac.dy * TileRasterizer.logicalTileSize / frac.scale;
  final n = part.length ~/ 2;
  final points = Float32List(n * 2);
  final cumulative = Float32List(n);
  var total = 0.0;
  for (var i = 0; i < n; i++) {
    points[i * 2] = part[i * 2] * scale + offsetX;
    points[i * 2 + 1] = part[i * 2 + 1] * scale + offsetY;
    if (i > 0) {
      final dx = points[i * 2] - points[i * 2 - 2];
      final dy = points[i * 2 + 1] - points[i * 2 - 1];
      total += math.sqrt(dx * dx + dy * dy);
    }
    cumulative[i] = total;
  }
  final path = SymbolPath(points, cumulative);
  final targets = <double>[];
  if (total < spacing) {
    targets.add(total / 2);
  } else {
    final mid = total / 2;
    var k = (-mid / spacing).ceil();
    for (; mid + k * spacing < total; k++) {
      targets.add(mid + k * spacing);
    }
  }
  final distances = <double>[], xs = <double>[], ys = <double>[];
  for (final d in targets) {
    final p = path.pointAt(d);
    if (p.dx < -0.5 ||
        p.dy < -0.5 ||
        p.dx >= TileRasterizer.logicalTileSize + 0.5 ||
        p.dy >= TileRasterizer.logicalTileSize + 0.5) {
      continue;
    }
    distances.add(d);
    xs.add(p.dx);
    ys.add(p.dy);
  }
  return (distances: distances, xs: xs, ys: ys);
}

DisplayTileData _data({
  required TileKey displayKey,
  required TileKey dataKey,
  required List<PreparedFeature> features,
}) =>
    DisplayTileData(
      displayKey: displayKey,
      sources: {
        's': PreparedTile(
          key: dataKey,
          layers: {
            'poi': PreparedSourceLayer(extent: _extent, features: features),
          },
          byteSize: 0,
        ),
      },
    );

List<SymbolInstance> _layout(
  Theme theme,
  DisplayTileData data, {
  double styleZoom = 14,
}) =>
    SymbolLayouter.layout(
        theme: theme, data: data, styleZoom: styleZoom, bandStart: 0);

void main() {
  group('zoom band gating', () {
    // A tile laid out at integer style zoom z is painted at fractional
    // zooms [z, z + 1), so layout keeps any layer whose range
    // intersects that band; the label pass gates precisely per frame.
    const key = TileKey(14, 100, 100);
    DisplayTileData data() => _data(
          displayKey: key,
          dataKey: key,
          features: [_point(_extent / 2, _extent / 2, 'Centre')],
        );

    test('a layer entering mid-band is laid out', () {
      final theme = _theme(layer: {'minzoom': 14.5});
      expect(_layout(theme, data(), styleZoom: 14), hasLength(1));
      expect(
          SymbolLayouter.anySymbolLayerCovers(theme, 14, bandStart: 0), isTrue);
    });

    test('a layer whose range starts above the band is dropped', () {
      final theme = _theme(layer: {'minzoom': 15.5});
      expect(_layout(theme, data(), styleZoom: 14), isEmpty);
      expect(SymbolLayouter.anySymbolLayerCovers(theme, 14, bandStart: 0),
          isFalse);
    });

    test('maxzoom stays exclusive at the band floor', () {
      final theme = _theme(layer: {'maxzoom': 14});
      expect(_layout(theme, data(), styleZoom: 14), isEmpty);
      expect(SymbolLayouter.anySymbolLayerCovers(theme, 14, bandStart: 0),
          isFalse);
    });
  });

  group('tile-seam deduplication', () {
    // Each display tile lays out only the symbols anchored inside it.
    // Without this, a feature duplicated into the neighbouring tile's
    // geometry buffer would be drawn twice — once per tile — and the
    // screen-space collision pass cannot remove it, because the two
    // copies sit at the same place and the first one placed wins.
    const key = TileKey(14, 100, 100);

    test('anchors inside the tile are laid out', () {
      final instances = _layout(
        _theme(),
        _data(
          displayKey: key,
          dataKey: key,
          features: [_point(_extent / 2, _extent / 2, 'Centre')],
        ),
      );
      expect(instances, hasLength(1));
      expect(instances.single.anchor.dx,
          closeTo(TileRasterizer.logicalTileSize / 2, 0.01));
    });

    test('anchors beyond the tile edge are dropped', () {
      // Tiles carry a geometry buffer, so features from the neighbour
      // appear at coordinates outside 0..extent.
      final instances = _layout(
        _theme(),
        _data(
          displayKey: key,
          dataKey: key,
          features: [
            _point(-_extent * 0.1, _extent / 2, 'Left neighbour'),
            _point(_extent * 1.1, _extent / 2, 'Right neighbour'),
            _point(_extent / 2, -_extent * 0.1, 'Above'),
            _point(_extent / 2, _extent * 1.1, 'Below'),
          ],
        ),
      );
      expect(instances, isEmpty);
    });

    test('a feature on a shared edge is never lost', () {
      // The accepted band is [-0.5, 256.5): half a logical pixel wider
      // than the tile on each side. A feature landing exactly on the
      // boundary is therefore claimed by *both* neighbours rather than
      // risking neither claiming it — `extent` need not be a power of
      // two, so the edge coordinate is not always exactly representable
      // and a strict `[0, 256)` test could drop the label on both sides.
      //
      // Losing a label outright is worse than drawing it twice at the
      // same spot, which the screen-space collision pass suppresses for
      // any layer that does not set `*-allow-overlap`.
      final theme = _theme();
      final fromLeft = _layout(
        theme,
        _data(
          displayKey: const TileKey(14, 100, 100),
          dataKey: const TileKey(14, 100, 100),
          // Right edge of the left tile.
          features: [_point(_extent.toDouble(), _extent / 2, 'Shared')],
        ),
      );
      final fromRight = _layout(
        theme,
        _data(
          displayKey: const TileKey(14, 101, 100),
          dataKey: const TileKey(14, 101, 100),
          // Same world position, expressed in the right tile: x = 0.
          features: [_point(0, _extent / 2, 'Shared')],
        ),
      );
      expect(fromLeft.length + fromRight.length, greaterThanOrEqualTo(1),
          reason: 'a boundary feature must never vanish from both tiles');
      // Both land on the shared edge, so collision removes the copy.
      expect(fromLeft.single.anchor.dx,
          closeTo(TileRasterizer.logicalTileSize, 0.01));
      expect(fromRight.single.anchor.dx, closeTo(0, 0.01));
    });

    test('features a full pixel past the edge are still dropped', () {
      // The tolerance band is narrow: it must not become a licence to
      // lay out the neighbour's interior features.
      const key = TileKey(14, 100, 100);
      const oneLogicalPixel = _extent / TileRasterizer.logicalTileSize;
      final instances = _layout(
        _theme(),
        _data(
          displayKey: key,
          dataKey: key,
          features: [
            _point(-oneLogicalPixel, _extent / 2, 'Just outside left'),
            _point(
                _extent + oneLogicalPixel, _extent / 2, 'Just outside right'),
          ],
        ),
      );
      expect(instances, isEmpty);
    });
  });

  group('overzoom positioning', () {
    // Sources stop at a maximum zoom (OpenMapTiles caps at 15), so at
    // high zoom several display tiles share one data tile and each must
    // render its own quarter of it.
    test('each child tile maps its own quadrant of the parent', () {
      const parent = TileKey(14, 100, 100);
      // A point at the exact centre of the parent tile falls on the
      // shared corner of its four children, so give each child a point
      // at the centre of that child's own quadrant instead.
      const size = TileRasterizer.logicalTileSize;
      for (final (childX, childY, quadX, quadY) in [
        (200, 200, 0.25, 0.25),
        (201, 200, 0.75, 0.25),
        (200, 201, 0.25, 0.75),
        (201, 201, 0.75, 0.75),
      ]) {
        final instances = _layout(
          _theme(),
          _data(
            displayKey: TileKey(15, childX, childY),
            dataKey: parent,
            features: [_point(_extent * quadX, _extent * quadY, 'P')],
          ),
        );
        expect(instances, hasLength(1),
            reason: 'child ($childX,$childY) should claim its own quadrant');
        // Within its child tile the point sits at the centre.
        expect(instances.single.anchor.dx, closeTo(size / 2, 0.01));
        expect(instances.single.anchor.dy, closeTo(size / 2, 0.01));
      }
    });

    test('a point in one quadrant is not claimed by its siblings', () {
      const parent = TileKey(14, 100, 100);
      // Top-left quadrant of the parent.
      final feature = _point(_extent * 0.25, _extent * 0.25, 'P');
      var claimed = 0;
      for (final (childX, childY) in [
        (200, 200),
        (201, 200),
        (200, 201),
        (201, 201),
      ]) {
        claimed += _layout(
          _theme(),
          _data(
            displayKey: TileKey(15, childX, childY),
            dataKey: parent,
            features: [feature],
          ),
        ).length;
      }
      expect(claimed, 1, reason: 'exactly one child renders the point');
    });
  });

  group('zoom range', () {
    test('layers outside their zoom range contribute nothing', () {
      final theme = const ThemeReader().read({
        'layers': [
          {
            'id': 'poi',
            'type': 'symbol',
            'source': 's',
            'source-layer': 'poi',
            'minzoom': 12,
            'maxzoom': 16,
            'layout': {'text-field': '{name}', 'text-size': 14},
          },
        ],
      });
      DisplayTileData data() => _data(
            displayKey: const TileKey(14, 100, 100),
            dataKey: const TileKey(14, 100, 100),
            features: [_point(_extent / 2, _extent / 2, 'Centre')],
          );

      expect(_layout(theme, data(), styleZoom: 14), hasLength(1));
      expect(_layout(theme, data(), styleZoom: 10), isEmpty);
      expect(_layout(theme, data(), styleZoom: 17), isEmpty);
    });
  });

  group('symbol content', () {
    test('features with neither text nor icon are skipped', () {
      final instances = _layout(
        _theme(),
        _data(
          displayKey: const TileKey(14, 100, 100),
          dataKey: const TileKey(14, 100, 100),
          features: [
            PreparedFeature(
              id: null,
              type: PreparedGeomType.point,
              parts: [
                Float32List.fromList([_extent / 2, _extent / 2])
              ],
              properties: const {}, // no name -> text-field resolves empty
            ),
          ],
        ),
      );
      expect(instances, isEmpty);
    });

    test('text-transform is applied', () {
      final instances = _layout(
        _theme(layout: {'text-transform': 'uppercase'}),
        _data(
          displayKey: const TileKey(14, 100, 100),
          dataKey: const TileKey(14, 100, 100),
          features: [_point(_extent / 2, _extent / 2, 'Kirchheim')],
        ),
      );
      expect(instances.single.text, 'KIRCHHEIM');
    });

    test('text-transform uppercase leaves Georgian in Mkhedruli', () {
      // Liberty's district labels in Tbilisi. JavaScript, and so Dart
      // on the web, upper-cases Georgian into Mtavruli, which the glyph
      // ranges lack: the label left the style's font for the platform's.
      final instances = _layout(
        _theme(layout: {'text-transform': 'uppercase'}),
        _data(
          displayKey: const TileKey(14, 100, 100),
          dataKey: const TileKey(14, 100, 100),
          features: [_point(_extent / 2, _extent / 2, 'Rike\nრიყე')],
        ),
      );
      expect(instances.single.text, 'RIKE\nრიყე');
    });
  });

  group('along-line windowed enumeration', () {
    Theme lineTheme({double spacing = 250}) => _theme(layout: {
          'symbol-placement': 'line',
          'symbol-spacing': spacing,
        });

    test(
        'windowed anchors match the full enumeration on a complex '
        'overzoomed polyline', () {
      // A zigzag with a duplicate vertex, crossing the display window
      // several times, laid out at overzoom shift 2.
      const part = <double>[
        0.0, 1500, 800, 1500, 800, 100, 1600, 100, 1600, 100, //
        1600, 1500, 2600, 1500, 2600, 2600, 3500, 200,
      ];
      const displayKey = TileKey(5, 9, 9);
      const dataKey = TileKey(3, 2, 2);
      const spacing = 40.0;

      final expected = _bruteForceAnchors(
        displayKey: displayKey,
        dataKey: dataKey,
        part: part,
        spacing: spacing,
      );
      final instances = _layout(
        lineTheme(spacing: spacing),
        _data(
          displayKey: displayKey,
          dataKey: dataKey,
          features: [_line(part, 'Road')],
        ),
        styleZoom: 5,
      );
      expect(instances, hasLength(expected.distances.length));
      expect(expected.distances, isNotEmpty,
          reason: 'the fixture must actually place anchors in this tile');
      for (var i = 0; i < instances.length; i++) {
        expect(instances[i].pathDistance, expected.distances[i]);
        expect(instances[i].anchor.dx, closeTo(expected.xs[i], 1e-9));
        expect(instances[i].anchor.dy, closeTo(expected.ys[i], 1e-9));
      }
    });

    test(
        'a target landing exactly on a vertex takes the following '
        'segment\'s angle', () {
      // L-shape: 100 logical px right, then 100 px down. spacing 200
      // puts the single target at distance 100 — exactly the corner.
      final instances = _layout(
        lineTheme(spacing: 200),
        _data(
          displayKey: const TileKey(5, 9, 9),
          dataKey: const TileKey(5, 9, 9),
          features: [
            _line(const [0, 0, 1600, 0, 1600, 1600], 'Corner'),
          ],
        ),
        styleZoom: 5,
      );
      expect(instances.single.pathDistance, 100);
      expect(instances.single.anchor.dx, closeTo(100, 1e-6));
      expect(instances.single.anchor.dy, closeTo(0, 1e-6));
      // The downward segment owns the boundary distance.
      expect(instances.single.angle, closeTo(math.pi / 2, 1e-9));
    });

    test(
        'sibling display tiles claim disjoint anchors that together '
        'cover the global target set', () {
      // A horizontal line over three quarters of the data tile; at
      // shift 1 its total logical length is 384, so with spacing 100
      // the global targets sit at mid 192 ± 100: 92, 192 and 292.
      const part = <double>[0, 1024, 3072, 1024];
      final left = _layout(
        lineTheme(spacing: 100),
        _data(
          displayKey: const TileKey(6, 20, 20),
          dataKey: const TileKey(5, 10, 10),
          features: [_line(part, 'Road')],
        ),
        styleZoom: 6,
      );
      final right = _layout(
        lineTheme(spacing: 100),
        _data(
          displayKey: const TileKey(6, 21, 20),
          dataKey: const TileKey(5, 10, 10),
          features: [_line(part, 'Road')],
        ),
        styleZoom: 6,
      );
      expect([for (final i in left) i.pathDistance], [92, 192]);
      expect(left.last.anchor.dx, closeTo(192, 1e-6));
      expect(right.single.pathDistance, 292);
      // 292 along a line starting at logical -256 in the right tile.
      expect(right.single.anchor.dx, closeTo(36, 1e-6));
    });

    test(
        'anchors of the next zoom level contain every anchor of this one '
        '(overzoom over the same data)', () {
      // A street crossing the data tile off-axis. The display level one
      // deeper doubles the logical length at constant spacing, so it
      // must re-place every anchor of the shallower level at the same
      // world position — a showing street name stays put across the
      // crossing and new ones only appear between.
      const part = <double>[0, 700, 1500, 1300, 2600, 1100, 4096, 2900];
      const dataKey = TileKey(14, 8000, 5000);
      List<Offset> worldAnchors(TileKey displayKey) {
        final f = 1 << (17 - displayKey.z);
        return [
          for (final i in _layout(
            lineTheme(),
            _data(
              displayKey: displayKey,
              dataKey: dataKey,
              features: [_line(part, 'Straße')],
            ),
            styleZoom: displayKey.z.toDouble(),
          ))
            Offset((displayKey.x * 256 + i.anchor.dx) * f,
                (displayKey.y * 256 + i.anchor.dy) * f),
        ];
      }

      List<Offset> level(int z) {
        final shift = z - dataKey.z;
        return [
          for (var dx = 0; dx < 1 << shift; dx++)
            for (var dy = 0; dy < 1 << shift; dy++)
              ...worldAnchors(TileKey(
                  z, (dataKey.x << shift) + dx, (dataKey.y << shift) + dy)),
        ];
      }

      for (var z = 15; z < 17; z++) {
        final shallow = level(z);
        final deep = level(z + 1);
        expect(shallow, isNotEmpty);
        expect(deep.length, greaterThan(shallow.length));
        for (final a in shallow) {
          final nearest =
              deep.map((b) => (a - b).distance).reduce((x, y) => x < y ? x : y);
          // World pixels at z17 — screen pixels at the crossing.
          expect(nearest, lessThan(0.5), reason: 'z$z anchor $a moved');
        }
      }
    });

    test('line-center places the single mid-line anchor', () {
      final instances = _layout(
        _theme(layout: {'symbol-placement': 'line-center'}),
        _data(
          displayKey: const TileKey(5, 9, 9),
          dataKey: const TileKey(5, 9, 9),
          features: [
            _line(const [0, 2048, 4096, 2048], 'Mid'),
          ],
        ),
        styleZoom: 5,
      );
      expect(instances.single.pathDistance, 128);
      expect(instances.single.anchor.dx, closeTo(128, 1e-6));
      expect(instances.single.anchor.dy, closeTo(128, 1e-6));
    });
  });

  group('point geometry under line placement', () {
    // `transportation_name` carries single-vertex POINT features for
    // motorway-junction destinations (subclass=junction). MapLibre gives
    // symbol-placement: line/line-center no anchors for them — there is
    // no line to walk — so they must not fall back to point placement
    // just because the geometry happens to be a point.
    test('a point feature under symbol-placement: line gets no anchor', () {
      final instances = _layout(
        _theme(layout: {'symbol-placement': 'line'}),
        _data(
          displayKey: const TileKey(14, 100, 100),
          dataKey: const TileKey(14, 100, 100),
          features: [_point(_extent / 2, _extent / 2, 'Lazdynai')],
        ),
      );
      expect(instances, isEmpty);
    });

    test('a multi-point feature under symbol-placement: line gets no anchor',
        () {
      // One part, several vertices: without an explicit skip the line
      // placer would walk it as a polyline between unrelated points.
      final instances = _layout(
        _theme(layout: {'symbol-placement': 'line'}),
        _data(
          displayKey: const TileKey(14, 100, 100),
          dataKey: const TileKey(14, 100, 100),
          features: [
            PreparedFeature(
              id: null,
              type: PreparedGeomType.point,
              parts: [
                Float32List.fromList([1000, 2048, 3000, 2048])
              ],
              properties: {'name': 'Lazdynai'},
            ),
          ],
        ),
      );
      expect(instances, isEmpty);
    });

    test('a point feature under symbol-placement: line-center gets no anchor',
        () {
      final instances = _layout(
        _theme(layout: {'symbol-placement': 'line-center'}),
        _data(
          displayKey: const TileKey(14, 100, 100),
          dataKey: const TileKey(14, 100, 100),
          features: [_point(_extent / 2, _extent / 2, 'Lazdynai')],
        ),
      );
      expect(instances, isEmpty);
    });

    test('a point feature under the default (point) placement is unaffected',
        () {
      final instances = _layout(
        _theme(),
        _data(
          displayKey: const TileKey(14, 100, 100),
          dataKey: const TileKey(14, 100, 100),
          features: [_point(_extent / 2, _extent / 2, 'Centre')],
        ),
      );
      expect(instances, hasLength(1));
    });

    test('nearby point features with the same text both get anchors', () {
      final instances = _layout(
        _theme(),
        _data(
          displayKey: const TileKey(14, 100, 100),
          dataKey: const TileKey(14, 100, 100),
          features: [
            _point(1800, 2048, 'Parking'),
            _point(2200, 2048, 'Parking'),
          ],
        ),
      );
      expect(instances, hasLength(2));
    });
  });

  group('feature culling', () {
    test('a line whose bounds miss the display window is skipped', () {
      final instances = _layout(
        _theme(layout: {'symbol-placement': 'line'}),
        _data(
          // Window is extent [1024, 2048]^2 of the data tile.
          displayKey: const TileKey(5, 9, 9),
          dataKey: const TileKey(3, 2, 2),
          features: [
            _line(const [100, 100, 500, 100], 'Far away')
          ],
        ),
        styleZoom: 5,
      );
      expect(instances, isEmpty);
    });

    test(
        'a straddling line yields the same anchors with and without '
        'bounds', () {
      const part = <double>[0, 0, 4096, 4096];
      List<double> distancesOf({required bool withBounds}) => _layout(
            _theme(layout: {'symbol-placement': 'line'}),
            _data(
              displayKey: const TileKey(5, 9, 9),
              dataKey: const TileKey(3, 2, 2),
              features: [_line(part, 'Diagonal', withBounds: withBounds)],
            ),
            styleZoom: 5,
          ).map((i) => i.pathDistance).toList();
      final withBounds = distancesOf(withBounds: true);
      final withoutBounds = distancesOf(withBounds: false);
      expect(withBounds, isNotEmpty);
      expect(withBounds, withoutBounds);
    });
  });
}
