import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart';
import 'package:flutter_map_vector_tiles/src/pipeline/tile_filters.dart';
import 'package:flutter_map_vector_tiles/src/zoom_snapping.dart';
import 'package:flutter_test/flutter_test.dart';

/// The zoom band a display level is shown in under each [ZoomSnapping],
/// and the band checks that follow it: a level is drawn for `[z, z + 1)`
/// when floored, for `[z - 0.5, z + 0.5)` when rounded.
void main() {
  group('ZoomSnapping', () {
    test('picks the level below, or the nearest one', () {
      expect(ZoomSnapping.floor.displayZoomFor(13.99), 13);
      expect(ZoomSnapping.nearest.displayZoomFor(13.49), 13);
      expect(ZoomSnapping.nearest.displayZoomFor(13.5), 14);
      expect(ZoomSnapping.nearest.displayZoomFor(31), 30);
      expect(ZoomSnapping.floor.displayZoomFor(-1), 0);
    });

    test('a level\'s band starts at it, or half a level below', () {
      expect(ZoomSnapping.floor.bandStart, 0);
      expect(ZoomSnapping.nearest.bandStart, -0.5);
      expect(ZoomSnapping.floor.minTileScale, 1);
      expect(ZoomSnapping.nearest.minTileScale, closeTo(0.7071, 1e-4));
    });
  });

  group('ThemeLayer.coversZoomBand', () {
    final theme = const ThemeReader().read({
      'layers': [
        {
          'id': 'from14',
          'type': 'symbol',
          'source': 's',
          'source-layer': 'x',
          'minzoom': 14,
        },
        {
          'id': 'until14',
          'type': 'symbol',
          'source': 's',
          'source-layer': 'x',
          'maxzoom': 14,
        },
      ],
    });
    final from14 = theme.layers[0], until14 = theme.layers[1];

    test('the default band is [z, z + 1)', () {
      expect(from14.coversZoomBand(13), isFalse);
      expect(from14.coversZoomBand(14), isTrue);
      expect(until14.coversZoomBand(13), isTrue);
      expect(until14.coversZoomBand(14), isFalse);
    });

    test('a band centred on the level reaches half a level down', () {
      // Level 14 is shown from 13.5: a layer starting at 14 is on it
      // and, shown up to 13.5, level 13 still has its last half level
      // of a layer ending at 14.
      expect(from14.coversZoomBand(13, bandStart: -0.5), isFalse);
      expect(from14.coversZoomBand(14, bandStart: -0.5), isTrue);
      expect(until14.coversZoomBand(14, bandStart: -0.5), isTrue);
      expect(until14.coversZoomBand(15, bandStart: -0.5), isFalse);
    });
  });

  group('drawsDataZoom', () {
    bool draws(double min, double max, int z, double bandStart) =>
        drawsDataZoom(min, max, z,
            minimumZoom: 0, maximumZoom: 20, bandStart: bandStart);

    test('a layer ending at 13.7 draws the z14 tile only when centred', () {
      // Floored, z14 is shown from 14.0, past the layer; rounded, from
      // 13.5, so it must have the layer's meshes and filters.
      expect(draws(0, 13.7, 14, 0), isFalse);
      expect(draws(0, 13.7, 14, -0.5), isTrue);
    });

    test('a layer starting at 14.6 leaves the z14 tile to z15 when centred',
        () {
      expect(draws(14.6, 24, 14, 0), isTrue);
      expect(draws(14.6, 24, 14, -0.5), isFalse);
      expect(draws(14.6, 24, 15, -0.5), isTrue);
    });

    test('the source\'s deepest level still serves every zoom past it', () {
      expect(
          drawsDataZoom(18, 24, 14,
              minimumZoom: 0, maximumZoom: 14, bandStart: -0.5),
          isTrue);
    });
  });

  group('TileMeshPlan', () {
    final theme = const ThemeReader().read({
      'layers': [
        {
          'id': 'buildings',
          'type': 'fill-extrusion',
          'source': 's',
          'source-layer': 'building',
          'maxzoom': 13.7,
        },
      ],
    });

    test('builds meshes for the levels whose band the layer reaches', () {
      final floor = TileMeshPlan(theme.layers,
          minimumZoom: 0, maximumZoom: 20, bandStart: 0);
      final nearest = TileMeshPlan(theme.layers,
          minimumZoom: 0, maximumZoom: 20, bandStart: -0.5);
      expect(floor.at(14), isEmpty);
      expect(nearest.at(14), {'building'});
    });

    test('signs the decoded tiles apart per band', () {
      // Decoded tiles are shared across maps by this signature: a tile
      // decoded for a floored map has no z14 meshes a rounding one needs.
      final floor = TileMeshPlan(theme.layers,
          minimumZoom: 0, maximumZoom: 20, bandStart: 0);
      final nearest = TileMeshPlan(theme.layers,
          minimumZoom: 0, maximumZoom: 20, bandStart: -0.5);
      // The default band signs as it did before the option existed, so
      // floored maps keep sharing decoded tiles exactly as they did.
      expect(floor.signatureOf('building'), '${0.0}-${13.7}');
      expect(nearest.signatureOf('building'),
          isNot(floor.signatureOf('building')));
    });
  });
}
