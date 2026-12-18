/// Vector tiles for flutter_map: a MapLibre-style vector tile layer with
/// isolate-based decoding, GPU-resident tile rasters and screen-space
/// label collision.
library;

export 'src/core/cancellation.dart' show CancellationToken;
// For third-party providers: coalescing concurrent loads correctly is
// part of the provider contract, and hand-rolling an in-flight map walks
// into a documented deadlock. JoinedCancellationToken stays internal —
// it never appears in this type's public signature.
export 'src/core/single_flight.dart' show SingleFlight;
export 'src/core/tile_key.dart';
export 'src/extrusion_mode.dart';
export 'src/label_mode.dart';
export 'src/logger.dart';
export 'src/provider/memory_vector_tile_provider.dart';
export 'src/provider/network_vector_tile_provider.dart';
export 'src/provider/pmtiles/pmtiles_format.dart';
export 'src/provider/pmtiles/pmtiles_vector_tile_provider.dart';
export 'src/provider/vector_tile_provider.dart';
export 'src/style/attribution.dart';
export 'src/style/expression.dart' show EvalContext;
export 'src/style/sprite_atlas.dart';
export 'src/style/style_reader.dart';
export 'src/style/theme.dart' hide GlobalStateFamily;
export 'src/style/theme_reader.dart';
export 'src/text/glyph_source.dart' show GlyphRangeLoader, GlyphSource;
export 'src/tile_offset.dart';
export 'src/tile_providers.dart';
export 'src/vector_tile_layer.dart';
// FeatureQueryHost stays internal: it is how a layer attaches itself.
export 'src/vector_tile_layer_controller.dart'
    show RenderedFeature, VectorTileLayerController;
export 'src/zoom_snapping.dart' show ZoomSnapping;
