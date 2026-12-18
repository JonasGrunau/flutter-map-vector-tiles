import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';

import 'cache/byte_cache.dart';
import 'cache/cache_resolver.dart';
import 'core/cancellation.dart';
import 'core/tile_key.dart';
import 'core/tile_zoom.dart';
import 'extrusion_mode.dart';
import 'grid/grid_layout.dart';
import 'grid/raster_tile_store.dart';
import 'grid/render_job_queue.dart';
import 'grid/tile_byte_loader.dart';
import 'grid/tile_result_cache.dart';
import 'grid/tile_retention.dart';
import 'grid/tile_store.dart';
import 'label_mode.dart';
import 'logger.dart';
import 'pipeline/executor/executor.dart';
import 'pipeline/prepared_tile.dart';
import 'pipeline/tile_filters.dart';
import 'render/display_tile_data.dart';
import 'render/extrusion_layouter.dart';
import 'render/extrusion_painter.dart';
import 'render/fade.dart';
import 'render/feature_query.dart';
import 'render/heatmap_layouter.dart';
import 'render/heatmap_painter.dart';
import 'render/hillshade_renderer.dart';
import 'render/hit_test.dart';
import 'render/label_continuity.dart';
import 'render/label_identity.dart';
import 'render/label_painter.dart';
import 'render/label_worker.dart';
import 'render/pattern_resolver.dart';
import 'render/symbol_layouter.dart';
import 'render/tile_rasterizer.dart';
import 'style/feature_state.dart';
import 'style/sprite_atlas.dart';
import 'style/theme.dart';
import 'text/glyph_source.dart';
import 'tile_offset.dart';
import 'tile_providers.dart';
import 'vector_tile_layer_controller.dart';
import 'zoom_snapping.dart';

/// A vector tile layer for `flutter_map`, drawing a MapLibre-style
/// [Theme] from MVT tile sources.
///
/// ```dart
/// FlutterMap(
///   options: MapOptions(...),
///   children: [
///     VectorTileLayer(
///       theme: style.theme,
///       tileProviders: style.providers,
///       rasterSources: style.rasterSources,
///       sprites: style.sprites,
///       glyphs: style.glyphs,
///     ),
///   ],
/// )
/// ```
class VectorTileLayer extends StatefulWidget {
  /// The compiled style to render.
  final Theme theme;

  /// Tile sources keyed by style source id. The layer does not take
  /// ownership: dispose them (or the [Style] that created them) after
  /// the map is disposed.
  final TileProviders tileProviders;

  /// Raster sources referenced by the style's `raster` layers, keyed by
  /// style source id (satellite/hybrid imagery, pre-rendered
  /// hillshading). Populated by `StyleReader` for styles that declare
  /// them; the layer does not take ownership.
  final Map<String, RasterTileSource> rasterSources;

  /// Sprite atlas for icon rendering (optional).
  final SpriteAtlas? sprites;

  /// The style's glyphs (optional; `StyleReader` provides them as
  /// `Style.glyphs` for every style that declares `glyphs`). With them,
  /// labels draw in the style's own fonts, as in MapLibre, and their
  /// text is laid out from the glyphs' metrics instead of by the
  /// platform's text shaper — a fraction of the UI-thread time per
  /// tile. Text in scripts that need complex shaping (right-to-left,
  /// Indic, Southeast Asian), CJK, emoji, and text whose glyphs fail to
  /// load keep the platform's renderer and system fonts, as all labels
  /// do without this. The layer does not take ownership.
  final GlyphSource? glyphs;

  /// See [TileOffset]. Defaults to [TileOffset.maplibre], which renders
  /// MapLibre-authored styles (MapTiler etc.) exactly as designed.
  final TileOffset tileOffset;

  /// Number of background isolates decoding tiles.
  final int concurrency;

  /// Maximum size of the tile byte cache on disk. Zero disables disk
  /// caching. Has no effect on web (no disk cache).
  final int diskCacheMaximumSizeInBytes;

  /// Freshness window for disk-cached tiles: tiles younger than this are
  /// served without touching the network. Older tiles are still served
  /// instantly but revalidated in the background
  /// (stale-while-revalidate): when the refetch delivers changed data
  /// the tile cross-fades to it, and when the network is unavailable the
  /// old imagery simply stays. Mind your tile provider's terms. Has no
  /// effect on web (no disk cache).
  final Duration diskCacheTtl;

  /// Resolves the disk cache directory path; defaults to a subdirectory
  /// of the application support directory, which — unlike the temporary
  /// directory — the OS does not purge, so recently viewed areas stay
  /// available offline.
  ///
  /// Ignored on web, which has no persistent tile cache: tiles fall back
  /// to the in-memory cache and the browser's own HTTP cache.
  final Future<String> Function()? cachePath;

  /// Memory budget for decoded tile data, per source. The caches are
  /// shared process-wide, so when several layers (or successive mounts)
  /// use the same source, the most recently applied value wins.
  final int memoryCacheMaxBytes;

  /// Duration of the fade-in of newly rasterized tiles.
  final Duration tileFadeDuration;

  /// Duration of the fade-in of newly appearing labels/icons, masking
  /// the pop when a zoom level first shows symbol layers. Zero disables
  /// the fade and immediately finishes any fade already in progress
  /// (labels appear instantly, as before 2.3.0).
  ///
  /// This also paces the label collision pass (capped at 300ms): a
  /// freshly published tile's labels are placed at the pass after their
  /// publish, so they appear at most one such interval later — the same
  /// window their fade-in spans anyway.
  ///
  /// Has no effect with [LabelMode.tile], where labels are part of the
  /// tile image and fade in with it ([tileFadeDuration]).
  final Duration labelFadeDuration;

  /// Byte budget for finished display tiles (rasterized geometry plus
  /// extracted symbols), kept so that zooming back to a recently shown
  /// level swaps its imagery in instead of re-rendering it. Shared
  /// process-wide per style, like [memoryCacheMaxBytes]. Zero disables.
  ///
  /// Defaults to [autoRasterCacheBytes], which sizes the budget for the
  /// actual device pixel ratio and viewport — see
  /// [autoRasterCacheBytesFor]. A fixed byte count overrides it.
  ///
  /// These are GPU texture bytes — with 3D buildings, plus the buildings
  /// each tile holds, up to a few hundred KB — and one tile costs
  /// `(256·dpr)²·4` bytes of texture —
  /// ~1 MiB at devicePixelRatio 2, ~2.25 MiB at 3, in either
  /// [labelMode], since [LabelMode.tile] draws its labels into that
  /// same texture — and one phone viewport is ~25-35 tiles per zoom
  /// level (~35-50 with [ZoomSnapping.nearest], whose tiles shrink to
  /// 0.71×), so a *single* level runs to ~80 MiB on a large dpr-3
  /// phone. That is why a fixed default is
  /// the wrong shape: the 64 MiB this used to default to held about two
  /// levels at dpr 2 but under one at dpr 3, so on exactly the densest
  /// devices a zoom round trip evicted the level it was returning to
  /// and re-rendered the screen every crossing.
  final int rasterCacheMaxBytes;

  /// Whether to draw text/icon symbol layers.
  final bool showLabels;

  /// Where labels and icons are drawn: every frame in screen space
  /// ([LabelMode.screen], the default), or once into each tile's raster
  /// ([LabelMode.tile], which `vector_map_tiles` calls raster mode).
  /// [LabelMode.tile] removes all per-frame label work from a moving
  /// map, at the cost of labels that rotate and scale with the map and
  /// are dropped where they would cross a tile edge — see [LabelMode].
  final LabelMode labelMode;

  /// How `fill-extrusion` layers are drawn: as flat footprints in the
  /// tile images ([ExtrusionMode.flat], the default, no per-frame cost)
  /// or, opted into, as 3D buildings leaning with the camera
  /// ([ExtrusionMode.perspective]) — see [ExtrusionMode]. With
  /// [LabelMode.tile] they are always flat.
  final ExtrusionMode extrusionMode;

  /// Which zoom level the tile images are drawn for: the one below the
  /// camera's zoom ([ZoomSnapping.floor], the default), so images scale
  /// 1× to 2× and zoom cuts at whole zooms match MapLibre, or, opted
  /// into, the nearest one ([ZoomSnapping.nearest]), so images scale
  /// 0.71× to 1.41× and line widths stay much closer to MapLibre's
  /// between whole zooms, while those cuts move half a level early and
  /// about 1.4× as many tiles are on screen — see [ZoomSnapping].
  final ZoomSnapping zoomSnapping;

  /// Queries this layer's rendered features and sets the feature state
  /// its style reads — see [VectorTileLayerController]. Optional: a layer
  /// without one pays nothing for either.
  final VectorTileLayerController? controller;

  /// Whether decoded tiles keep every feature property, rather than only
  /// the properties the style reads — which is all that drawing needs,
  /// and all a [VectorTileLayerController.queryRenderedFeatures] result
  /// carries otherwise.
  ///
  /// Costs memory and decode time in proportion to what the tiles carry
  /// beyond the style: OpenMapTiles-schema tiles, for instance, ship a
  /// name in dozens of languages for every place and POI. Decoded tiles
  /// stay within [memoryCacheMaxBytes] either way, so the cost shows as
  /// fewer tiles held — more decoding on the way back to an area — not
  /// as unbounded growth.
  final bool retainAllProperties;

  final Logger logger;

  const VectorTileLayer({
    super.key,
    required this.theme,
    required this.tileProviders,
    this.rasterSources = const {},
    this.sprites,
    this.glyphs,
    this.tileOffset = TileOffset.maplibre,
    this.concurrency = 3,
    this.diskCacheMaximumSizeInBytes = 50 * 1024 * 1024,
    this.diskCacheTtl = const Duration(days: 14),
    this.cachePath,
    this.memoryCacheMaxBytes = 24 * 1024 * 1024,
    this.tileFadeDuration = const Duration(milliseconds: 150),
    this.labelFadeDuration = const Duration(milliseconds: 150),
    this.rasterCacheMaxBytes = autoRasterCacheBytes,
    this.showLabels = true,
    this.labelMode = LabelMode.screen,
    this.extrusionMode = ExtrusionMode.flat,
    this.zoomSnapping = ZoomSnapping.floor,
    this.controller,
    this.retainAllProperties = false,
    this.logger = const Logger.noop(),
  });

  /// [rasterCacheMaxBytes] value meaning "size it for this device".
  ///
  /// Negative so it can never collide with a real byte budget, and so
  /// the documented `0` still means *disabled*.
  static const int autoRasterCacheBytes = -1;

  /// Tiles currently retained from a previous zoom level, as last
  /// written by whichever layer most recently changed its retained set
  /// — test instrumentation for the release-without-a-rebuild path,
  /// meaningless when several layers are mounted.
  @visibleForTesting
  static int debugRetainedTileCount = 0;

  /// The labels the mounted layers' identity indexes hold, and the
  /// distinct label ids their tiles and parked cohorts actually offer —
  /// test instrumentation for the holder contract: whatever a tile takes
  /// when it publishes it hands back when it goes, so the two are equal.
  @visibleForTesting
  static ({int held, int offered}) debugLabelIds() {
    var held = 0;
    var offered = 0;
    for (final layer in _VectorTileLayerState._mounted) {
      held += layer._labelIds.length;
      offered += {
        for (final tile in [...layer._tiles.values, ...layer._retained.values])
          ...tile.labelIds,
        for (final ghosts in layer._ghostLabels) ...ghosts.ids,
      }.length;
    }
    return (held: held, offered: offered);
  }

  /// Replaces the render pump's per-frame time budget in tests. Zero
  /// makes every frame do exactly one unit of work — one layer of a
  /// tile's recording, or one label of its shaping — which spreads each
  /// phase over as many frames as it can take.
  @visibleForTesting
  static int? debugPumpBudgetMicros;

  /// Whether the last render-pump tick counted the camera as still, and
  /// so ran on the larger budget — recorded whether or not
  /// [debugPumpBudgetMicros] then replaced it. Null before the first.
  @visibleForTesting
  static bool? debugPumpCameraStill;

  /// How many screenfuls of finished tiles [autoRasterCacheBytes] aims
  /// to hold. Two would be the bare minimum for a zoom round trip — one
  /// level each side of a threshold — and the half is headroom for the
  /// buffer ring and a partly-scrolled third level. Measured on a
  /// dpr-3 phone crossing a POI threshold at ~7 crossings/second: at
  /// two-and-a-half levels the crossing re-rendered nothing at all,
  /// and doubling the budget again changed nothing, so this is the knee
  /// rather than a guess.
  static const double _cacheLevels = 2.5;

  /// Floor and ceiling for the automatic budget. The floor keeps small
  /// windows (a map in a card, a phone in split view) from caching so
  /// little that nothing survives a crossing; the ceiling keeps a large
  /// desktop window from pinning an unreasonable amount of GPU memory,
  /// since these are textures and not evictable pages.
  static const int _minAutoCacheBytes = 64 * 1024 * 1024;
  static const int _maxAutoCacheBytes = 256 * 1024 * 1024;

  /// The automatic [rasterCacheMaxBytes] for a [viewport] at
  /// [devicePixelRatio]: enough finished tiles for [_cacheLevels]
  /// screenfuls, clamped to a sane range.
  ///
  /// The tile count mirrors `GridLayout.forCamera(buffer: 1)`: a screen
  /// spans at most `ceil(extent / size) + 1` tiles per axis, plus one
  /// each side for the buffer ring, `size` being the smallest a tile is
  /// drawn under [snapping] — 256 logical pixels with
  /// [ZoomSnapping.floor], about 181 with [ZoomSnapping.nearest].
  @visibleForTesting
  static int autoRasterCacheBytesFor(Size viewport, double devicePixelRatio,
      {ZoomSnapping snapping = ZoomSnapping.floor}) {
    final tilePx = displayTileSize * devicePixelRatio;
    final tileBytes = tilePx * tilePx * 4;
    final onScreen = displayTileSize * snapping.minTileScale;
    final tilesX = (viewport.width / onScreen).ceil() + 3;
    final tilesY = (viewport.height / onScreen).ceil() + 3;
    final perLevel = tilesX * tilesY * tileBytes;
    return (perLevel * _cacheLevels)
        .round()
        .clamp(_minAutoCacheBytes, _maxAutoCacheBytes);
  }

  /// Releases the decoded tiles held in memory between map opens, and
  /// the label text open maps have shaped for places no longer on screen.
  ///
  /// Decoded tiles outlive the layer that loaded them so that reopening a map
  /// paints immediately instead of decoding everything again. They are capped
  /// by [memoryCacheMaxBytes] per source and style, but nothing else frees
  /// them — call this from a memory-pressure handler if that budget is too
  /// generous for your app. Visible maps keep their rasterized imagery and
  /// their labels; only tiles panned to afterwards are re-read from disk,
  /// and only labels met again re-shaped.
  ///
  /// The label text is held per open map, up to 8000 shaped labels so a
  /// zoom round trip comes back without re-shaping them. After a session
  /// through several dense cities that is tens of MB, over a hundred with
  /// `TileOffset.none`, and short of eviction at that cap this is the only
  /// call that releases it while the map stays open. The labels of the
  /// tiles a map is showing stay. With 3D buildings, those of the tiles a
  /// map no longer shows are let go of at once, not after their grace
  /// period of two seconds.
  static void clearMemoryCache() {
    TileStore.clearMemoryCaches();
    RasterTileStore.clearMemoryCaches();
    TileResultCache.clearAll();
    for (final layer in _VectorTileLayerState._mounted) {
      layer._trimLabelCaches();
      layer._extrusionPainter.trim();
    }
  }

  @override
  State<VectorTileLayer> createState() => _VectorTileLayerState();
}

class _VectorTileLayerState extends State<VectorTileLayer>
    with TickerProviderStateMixin, WidgetsBindingObserver
    implements FeatureQueryHost {
  late TilePrepareExecutor _executor;
  late final Future<ByteCache?> _diskCache;
  final _stores = <String, TileStore>{};
  final _rasterStores = <String, RasterTileStore>{};

  /// The `raster-dem` sources among [_rasterStores], with their
  /// encodings: a hillshade layer reads its tiles' neighbours too, and
  /// waits for its shaders.
  final _demEncodings = <String, DemEncoding>{};

  /// The hillshade layers over each of [_demEncodings]' sources — a DEM
  /// tile is fetched with its neighbours, and the shaders are waited
  /// for, only for a display tile at a zoom where one of them draws.
  /// (The shaders start loading with the stores all the same: two small
  /// assets, ready by the time a hillshade first draws.)
  final _hillshadeLayers = <String, List<HillshadeThemeLayer>>{};

  /// Whether a hillshade layer over DEM source [id] draws at
  /// [styleZoom] — the rasterizer's own zoom test.
  bool _demDrawsAt(String id, double styleZoom) =>
      _hillshadeLayers[id]?.any((layer) => layer.coversZoom(styleZoom)) ??
      false;
  final _tiles = <TileKey, _DisplayTile>{};

  /// Tiles of other zoom levels kept until the current level is ready.
  final _retained = <TileKey, _DisplayTile>{};

  /// Per-tile render jobs (rasterize, then symbol extraction), drained
  /// a few per frame by the render pump.
  late final _renderQueue =
      RenderJobQueue<_DisplayTile, _RenderJob>(onDrop: (job) => job.dispose());

  final _repaint = _RepaintNotifier();
  final _labelPainter = LabelPainter();
  late final _heatmapPainter = HeatmapPainter(onChanged: _repaint.trigger);

  /// Bumped whenever the tiles offering heatmap points, or their points,
  /// may have changed — with every change of label candidates, which
  /// follows the same tile events. The heatmap painter reruns its
  /// density pass on it; camera motion alone does not touch it.
  var _heatmapGeneration = 0;

  final _extrusionPainter = ExtrusionPainter();

  /// Bumped with [_heatmapGeneration], for the same tile events: the
  /// extrusion painter re-sorts its buildings on it.
  var _extrusionGeneration = 0;

  /// The theme's layers drawn as 3D buildings, memoized per theme.
  List<FillThemeLayer> get _extrusionLayers {
    final theme = widget.theme;
    if (!identical(_extrusionTheme, theme)) {
      _extrusionTheme = theme;
      _extrusionLayersMemo = ExtrusionLayouter.layersOf(theme);
      _firstExtrusionIndex = _extrusionLayersMemo.isEmpty
          ? theme.layers.length
          : theme.layers.indexOf(_extrusionLayersMemo.first);
    }
    return _extrusionLayersMemo;
  }

  Theme? _extrusionTheme;
  var _extrusionLayersMemo = const <FillThemeLayer>[];
  var _firstExtrusionIndex = 0;

  /// Where a tile's recording splits, as a layer index: the first 3D
  /// layer when the buildings are 3D, the layer count (no split) when
  /// they are flat. What the style puts from there on — bar labels and
  /// heatmaps, which have passes of their own — goes into the tile's
  /// [_DisplayTile.over] image and is drawn over the buildings, as
  /// MapLibre draws every layer above its first 3D layer (painter's
  /// order, no depth test).
  int get _overCut => _perspectiveExtrusions
      ? _firstExtrusionIndex
      : widget.theme.layers.length;

  /// Whether `fill-extrusion` layers are drawn as 3D buildings over the
  /// tiles rather than flat into them.
  bool get _perspectiveExtrusions =>
      _extrusionLayers.isNotEmpty && _perspectiveFor(widget);

  /// Whether [widget] asks for 3D buildings — not with the labels in the
  /// tile images, which the buildings would cover.
  static bool _perspectiveFor(VectorTileLayer widget) =>
      widget.extrusionMode == ExtrusionMode.perspective &&
      !(widget.showLabels && widget.labelMode == LabelMode.tile);

  /// The label ids of every symbol on offer — current, retained and
  /// parked tiles alike. Each holder takes its ids when it publishes
  /// ([_setTileSymbols]) and hands them back when it stops offering
  /// them, so a label keeps its id across republishes, zoom crossings
  /// and seams for exactly as long as something can draw it.
  final _labelIds = LabelIdentityIndex();
  PatternResolver? _patterns;
  late final Ticker _fadeTicker;
  late final Ticker _renderTicker;
  var _fading = false;
  int? _currentZoom;
  var _generation = 0;

  /// The grid of the previous build — see `_updateGrid`'s early-out.
  GridLayout? _lastLayout;

  /// Retained tiles whose labels must keep painting, memoized because
  /// its inputs (grid membership, tile load/symbol states) change on
  /// discrete events, not per frame — the label pass would otherwise
  /// re-derive it every frame of a zoom transition. Null = recompute.
  Set<TileKey>? _retainedSymbolKeys;

  /// Generation of the inputs to label placement. Candidate churn and
  /// camera motion mark the frozen decision dirty; the throttle picks the
  /// latest generation up at its next due pass rather than on every
  /// publish or gesture frame.
  var _labelGeneration = 0;

  /// Last camera state that fed label placement. Ticker-only repaints keep
  /// this unchanged, which is how the throttle distinguishes animation
  /// frames from a camera move that really requires another collision pass.
  ({
    double latitude,
    double longitude,
    double zoom,
    double rotation
  })? _labelCamera;

  /// Invalidates everything memoized over the current label candidates
  /// — and the heatmap's density, which the same tile events change.
  void _labelCandidatesChanged() {
    _retainedSymbolKeys = null;
    _labelGeneration++;
    _heatmapGeneration++;
    _extrusionGeneration++;
  }

  void _updateLabelCamera(MapCamera camera) {
    final current = (
      latitude: camera.center.latitude,
      longitude: camera.center.longitude,
      zoom: camera.zoom,
      rotation: camera.rotation,
    );
    if (current == _labelCamera) return;
    if (_labelCamera != null) _cameraMoved();
    _labelCamera = current;
    _labelGeneration++;
  }

  /// [LabelPainter.trimCaches], for [VectorTileLayer.clearMemoryCache].
  ///
  /// The trim keeps what the pump shaped since the last placement pass,
  /// but a tile whose shaping straddled that pass loses the text it
  /// shaped before it. Published like that, the tile would have the
  /// label pass shape the rest inside a frame, where there is no budget.
  /// Rewinding every queued shaping instead has the pump redo it, within
  /// its budget: what survived the trim costs a cache hit, the rest is
  /// shaped again.
  void _trimLabelCaches() {
    // The trim keeps what the last placing pass looked up, which is only
    // the labels near the screen of layers in zoom range. The pump shaped
    // every published tile's, the buffer ring's included, so those are
    // stamped again first — cache hits, short of what the LRU already
    // let go. Trimmed, they would be shaped again in paint, outside every
    // budget, as soon as the map moved toward them.
    // Not shaped again for new fonts, though (see [_fontsChanged]): that
    // is the pump's, within its budget, and this has none.
    for (final tile in [..._tiles.values, ..._retained.values]) {
      if (tile.symbols.isEmpty) continue;
      _labelPainter.prewarm(tile.symbols, _styleZoomOf(tile.key.z.toDouble()),
          refresh: false);
    }
    _labelPainter.trimCaches();
    for (final job in _renderQueue.symbolJobs) {
      job.shapeCursor = 0;
    }
  }

  /// Shapes the platform's text again once its fonts changed: on the
  /// web, when the fallback fonts Flutter fetched for a script none of
  /// its fonts covered (CJK, Thai, Devanagari, …) have arrived. Until
  /// then such text is laid out in boxes, and kept that way by every
  /// cache it went into — the label painter's, and with
  /// [LabelMode.tile] the tile images.
  ///
  /// The shaping is the render pump's: the painter goes on drawing the
  /// old shaping until [LabelPainter.prewarm] has replaced it, rather
  /// than shape every label on screen in one frame. What it has not
  /// replaced once through is dropped
  /// ([LabelPainter.discardOldFonts]). With [LabelMode.tile] the tiles
  /// whose labels the platform shaped are drawn again
  /// ([_DisplayTile.labelFonts]), and cached ones once asked for.
  ///
  /// Web only: elsewhere the fallback fonts are the ones installed,
  /// found while a paragraph is laid out, and a font change — an app
  /// loading a font of its own — never reaches the default family
  /// labels are shaped in. The web sends the same message for those
  /// too (every `FontLoader`, every google_fonts family or weight), and
  /// nothing tells the two apart, which is why the work stays with the
  /// platform's text.
  void _fontsChanged() {
    if (!mounted) return;
    final platformText = _labelPainter.fontsChanged();
    if (_tileLabels) {
      // Drawn by another layer, a cached tile's labels never went
      // through this one's painter: the stamp, not the painter, says
      // which images to draw again. [_fontChanges] has already counted
      // this change, so every stamp is behind it.
      for (final tile in _tiles.values) {
        if (tile.labelFonts == null) continue;
        tile.renderedWith = null; // its cached result is stale too
        tile.loadGeneration++;
        unawaited(_loadTile(tile, _priorityOf(tile), fadeIn: false));
      }
    }
    if (!platformText) return;
    // A tile shaping its labels when the fonts changed has some of them
    // shaped with the old ones; it starts over, as after a trim.
    for (final job in _renderQueue.symbolJobs) {
      job.shapeCursor = 0;
    }
    if (_screenLabels) {
      // The text cache is keyed by what the style evaluates to at a
      // zoom, and a text size under a halo, a colour or an opacity that
      // follows the zoom makes the key at the camera's fractional zoom,
      // where the label pass looks the text up, another than at the
      // tile's, where its symbols job shaped it. The camera's is the
      // one shaped again: it is what the next frames draw, and the
      // rest is dropped once the pump is through.
      final camera = _camera;
      final tiles = [
        for (final tile in [..._tiles.values, ..._retained.values])
          if (tile.symbols.isNotEmpty) tile,
      ];
      _reshape = [
        for (final tile in tiles)
          (
            tile.symbols,
            _styleZoomOf(camera?.zoom ?? tile.key.z.toDouble()),
          ),
      ];
      _reshapeBatch = 0;
      _reshapeCursor = 0;
      if (!_renderTicker.isActive) _renderTicker.start();
    } else {
      // No frame draws labels: what nothing will shape again can go now.
      _labelPainter.discardOldFonts();
    }
  }

  /// Counts the font changes the web has reported, for as long as the
  /// app runs: a cached [LabelMode.tile] image whose labels were shaped
  /// before the latest one may hold `.notdef` boxes (see
  /// [TileResult.labelFonts]). Counted by a listener of its own,
  /// registered by the first layer and never removed, since the change
  /// may come while no layer is mounted — the map left before the
  /// fallback fonts arrived, and opened again after. Registered before
  /// any layer's own [_fontsChanged], so that runs with it counted.
  static var _fontChanges = 0;
  static var _countingFontChanges = false;

  static void _countFontChanges() {
    if (_countingFontChanges) return;
    _countingFontChanges = true;
    PaintingBinding.instance.systemFonts.addListener(() => _fontChanges++);
  }

  /// The published labels still to be shaped for new fonts (see
  /// [_fontsChanged]), per tile with the style zoom to shape them at,
  /// and how far the pump has got through them.
  List<(List<SymbolInstance>, double)>? _reshape;
  var _reshapeBatch = 0;
  var _reshapeCursor = 0;

  /// One slice of [_reshape], within the pump's [tick]. Once it is
  /// through, what it did not shape again is dropped, and the next
  /// label pass places by the new sizes.
  void _reshapeLabels(Stopwatch tick) {
    final batches = _reshape!;
    while (_reshapeBatch < batches.length) {
      final (symbols, styleZoom) = batches[_reshapeBatch];
      _reshapeCursor = _labelPainter.prewarm(
        symbols,
        styleZoom,
        from: _reshapeCursor,
        outOfBudget: () => tick.elapsedMicroseconds >= _pumpBudget,
      );
      if (_reshapeCursor < symbols.length) return;
      _reshapeBatch++;
      _reshapeCursor = 0;
      if (tick.elapsedMicroseconds >= _pumpBudget) return;
    }
    _reshape = null;
    _labelPainter.discardOldFonts();
    _labelGeneration++;
    _repaint.trigger();
  }

  /// Restarts the clock behind [_cameraStill].
  void _cameraMoved() => (_sinceCameraMove ??= Stopwatch())
    ..reset()
    ..start();

  /// The map's event stream, for camera moves. [build] notices a move
  /// only after the frame's render pump has run — tickers come first —
  /// so on its own the first frame of a gesture would still pump on the
  /// still budget, and arrive late. A move event is delivered before
  /// that frame starts.
  StreamSubscription<MapEvent>? _mapEvents;
  MapController? _mapController;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = MapController.maybeOf(context);
    if (identical(controller, _mapController)) return;
    unawaited(_mapEvents?.cancel());
    _mapController = controller;
    _mapEvents = controller?.mapEventStream.listen((event) {
      // A resized map is not a moving one: the size change fires on
      // the first layout, too, and would cost the opening its budget.
      if (event is MapEventWithMove && event is! MapEventNonRotatedSizeChange) {
        _cameraMoved();
      }
    });
  }

  /// Fade-out fallbacks for labels whose tile is gone: when a retained
  /// tile is disposed, its (pinned) symbols are parked here for one
  /// fade duration, so the label pass can keep drawing a fading key's
  /// ghost while it ramps to zero. Never placement candidates, and only
  /// plain Dart objects — no tile texture is pinned by a fade.
  final _ghostLabels = <_GhostLabels>[];

  /// The label ids the last label pass actually drew.
  ///
  /// A tile's `symbols` are placement *candidates*: the collision pass
  /// picks the winners, and on a dense screen most of them lose. Only
  /// the winners were ever on screen, so only they survive the retention
  /// pin (see `_updateGrid`): an outgoing level exists to keep what was
  /// visible, never to introduce labels. Rebuilt in place each frame, so
  /// the pin never guesses.
  final _drawnLastFrame = <int>{};

  /// Bounded retries for tiles that finalized with a source missing
  /// after a transient failure. Fired just past the stores' failure
  /// throttle, so each attempt can actually reach the network again.
  static const _maxLoadRetries = 4;
  Duration get _loadRetryDelay =>
      TileByteLoader.errorRetryDelay + const Duration(seconds: 1);

  // ---------------------------------------------------------------
  // Working around an engine bug: magenta rasters after a backgrounding
  //
  // iOS revokes GPU access for the whole process while an app is in the
  // background. A `toImageSync` raster whose Metal work is rejected does
  // not fail — Impeller fills the texture with solid magenta — and
  // nothing above the rasterizer can tell that from a real tile, so it
  // paints and caches like one. Process-wide caching then makes a
  // moment's bad luck last the whole session.
  //
  // The engine *has* this guard; `toImageSync` just does not use it.
  // Checked against flutter/flutter@master, August 2026, in
  // `engine/src/flutter/shell/common/snapshot_controller_impeller.cc`:
  //
  //   * `MakeImpellerSnapshot` — the async path behind `Picture.toImage`
  //     — runs under `GetIsGpuDisabledSyncSwitch()` and, when the GPU is
  //     disabled, parks the work via `StoreTaskForGPU` until it is back.
  //   * `MakeImpellerSnapshotSync` — the path behind
  //     `Picture.toImageSync` — calls `DoMakeRasterSnapshot` directly.
  //     No sync switch, no deferral: it rasterizes regardless.
  //
  // The engine's shipped fixes for the same symptom (#169378, #169596,
  // cherry-picked in #170846, plus the follow-up #190445) all harden the
  // *image decode/upload* path — `instantiateImageCodec` — and leave
  // offscreen render passes alone. Tracked upstream as
  // https://github.com/flutter/flutter/issues/191255, filed from this
  // investigation; every *other* "pink images" issue is closed and is
  // the decode path, so a closed-issue search is not evidence that this
  // is fixed.
  //
  // TO REMOVE THIS WORKAROUND: watch flutter/flutter#191255, and check
  // whether `MakeImpellerSnapshotSync` consults
  // `GetIsGpuDisabledSyncSwitch()`. Once it defers instead of
  // rasterizing into a revoked context, every member below and the
  // `_foregrounded` guards in `_pumpRenderQueue` and `_enqueueRaster`
  // can go, along with `WidgetsBindingObserver` and
  // `test/app_lifecycle_raster_test.dart` — then raise the package's
  // Flutter constraint to the first release carrying the fix. Deleting
  // it early is not a cosmetic regression: it puts permanently magenta
  // tiles back into a process-wide cache.
  // ---------------------------------------------------------------

  /// Whether the platform is in a state where rasterizing is safe; see
  /// [_canRasterizeIn].
  ///
  /// This narrows the window rather than closing it, which is why the
  /// recovery below is the actual guarantee: `toImageSync` returns a
  /// *deferred* image, and the raster thread can get to it after the
  /// transition that the gate was checked before.
  ///
  /// Seeded from the binding rather than assumed, so a layer mounted
  /// while the app is already away does not rasterize its opening
  /// screenful into a context it does not have. `lifecycleState` is null
  /// until the first platform message arrives — and stays null under
  /// `flutter test` — and that has to read as foregrounded, or a layer
  /// waiting to be told it may paint would never paint at all.
  var _foregrounded = true;

  /// Whether rasterizing is safe in lifecycle [state].
  ///
  /// On iOS the window that matters is `inactive`, not `paused`: the
  /// scheduler keeps frames enabled through `inactive` — that is what
  /// draws the app-switcher snapshot on the way out and the first frames
  /// on the way back in — while iOS revokes the context somewhere
  /// alongside it. A frame-driven render pump left running there
  /// rasterizes into a context it is losing or has not been given back.
  /// Only `resumed` is safe there.
  ///
  /// Everywhere else `inactive` means visible but not focused: a desktop
  /// window behind another app, a browser window that lost focus, the
  /// other half of an Android split screen. Nothing revokes the GPU
  /// there, and gating `inactive` on those platforms made a map in an
  /// unfocused window paint only its background colour for every tile
  /// it had not finished before the focus moved.
  ///
  /// From `hidden` onwards no frames are produced on any platform, so
  /// the gate costs nothing there and simply stays shut.
  static bool _canRasterizeIn(AppLifecycleState? state) => switch (state) {
        // Null until the first platform message, and under `flutter test`.
        null || AppLifecycleState.resumed => true,
        AppLifecycleState.inactive =>
          kIsWeb || defaultTargetPlatform != TargetPlatform.iOS,
        _ => false,
      };

  /// How many times the app has left the foreground.
  ///
  /// Process-wide, because the caches a departure condemns are
  /// process-wide too. A map screen rebuilt on the way back in is a
  /// brand-new layer with a brand-new observer, which lived through no
  /// departure at all — a per-layer flag would leave it reading suspect
  /// textures out of a cache that no surviving observer was there to
  /// clear.
  ///
  /// Counted from `hidden` onwards rather than from `inactive`: iOS
  /// revokes the context in `applicationDidEnterBackground`, so a
  /// control-centre swipe or a permission dialog — neither of which
  /// goes further than `inactive` — must not cost a screenful of
  /// re-rasterization.
  static var _departures = 0;

  /// Whether the app is away right now, so that the several layers one
  /// screen may hold count a single departure once between them.
  static var _away = false;

  /// Every layer currently mounted, for [VectorTileLayer.clearMemoryCache]
  /// to reach the label caches each one holds.
  static final _mounted = <_VectorTileLayerState>{};

  /// The departure this layer has already recovered from; it recovers
  /// whenever this falls behind [_departures].
  late int _recovered;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (kIsWeb) {
      _countFontChanges();
      PaintingBinding.instance.systemFonts.addListener(_fontsChanged);
    }
    _mounted.add(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foregrounded = _canRasterizeIn(lifecycle);
    // A layer mounting while the app is away — or into a return that no
    // other layer was left mounted to notice — lived through no
    // departure of its own, but the caches it is about to read were
    // filled before one. It starts a departure behind, and so recovers
    // alongside the layers that did live through it.
    _recovered = _away ? _departures - 1 : _departures;
    if (_foregrounded) _away = false;
    _labelPainter.glyphs = widget.glyphs;
    _executor = TilePrepareExecutor(concurrency: widget.concurrency);
    _fadeTicker = createTicker(_onFadeTick);
    _renderTicker = createTicker(_pumpRenderQueue);
    _diskCache = _obtainDiskCache();
    _attach(widget.controller);
    _buildStores();
    _recoverIfSuspect();
  }

  // A controller follows the layer in and out of the tree, a reparented
  // layer included. Detaching is identity-guarded: a layer remounted
  // under a new key has attached before the old one is deactivated.
  @override
  void deactivate() {
    widget.controller?.detach(this);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    widget.controller?.attach(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    _foregrounded = _canRasterizeIn(state);
    if (!_foregrounded) {
      if (state != AppLifecycleState.inactive && !_away) {
        _away = true;
        _departures++;
      }
      return;
    }
    _away = false;
    _recoverIfSuspect();
    // The pump stops its own ticker when it is asked to run while the
    // app is away; whatever it left queued is still queued.
    if ((!_renderQueue.isEmpty || _reshape != null) &&
        !_renderTicker.isActive) {
      _renderTicker.start();
    }
  }

  /// Rebuilds anything this layer may be holding — or about to read —
  /// from before the last departure, once it is safe to rasterize again.
  ///
  /// Part of the `toImageSync` workaround documented above; it goes when
  /// the engine defers a snapshot instead of rasterizing into a revoked
  /// context.
  void _recoverIfSuspect() {
    if (!_foregrounded || _recovered == _departures) return;
    _recovered = _departures;
    _discardSuspectRasters();
  }

  /// Drops every image that may have been rasterized against a revoked
  /// GPU context, and rebuilds it from data that cannot have been.
  ///
  /// This is the load-bearing half of the `toImageSync` workaround
  /// documented above the lifecycle fields — the gate only narrows the
  /// window, this is what guarantees a magenta tile cannot outlive one
  /// resume. It goes when the engine's sync snapshot path defers.
  ///
  /// Recovery is cheap because only the last step of the pipeline is
  /// affected: decoded geometry is `Float32List`s on the Dart heap, so
  /// this is a re-rasterize pass — no network, no isolate, no decode.
  /// Live tiles keep their current imagery until the replacement lands
  /// (see [_refreshTiles]), so the recovery costs no blank frame.
  ///
  /// The order is load-bearing. The finished-result cache has to go
  /// first, or [_refreshTiles] hands back the very textures it is
  /// replacing: refreshing a tile resets `renderedWith`, and that is
  /// precisely what sends [_loadTile] to the cache again.
  void _discardSuspectRasters() {
    TileResultCache.clearAll();
    // Raster-source images are decoded rather than recorded, but they
    // are uploaded to the same context and are baked into the tiles
    // about to be re-rasterized. Their bytes stay on disk.
    RasterTileStore.clearMemoryCaches();
    // Pattern stamps are `toImageSync` images too, and the refresh
    // below bakes them into every fill and line that uses one.
    _patterns?.dispose();
    _patterns = null;
    // So are the curved-text glyph atlas pages.
    _labelPainter.discardGlyphAtlas();
    _refreshTiles();
  }

  /// The stores hold this future and await it before reaching for the
  /// network, so tiles requested on the first frame — before the cache has
  /// finished initializing — still come off disk.
  Future<ByteCache?> _obtainDiskCache() {
    if (widget.diskCacheMaximumSizeInBytes <= 0) return Future.value();
    return obtainTileCache(
      cachePath: widget.cachePath,
      ttl: widget.diskCacheTtl,
      maxSizeBytes: widget.diskCacheMaximumSizeInBytes,
      logger: widget.logger,
    );
  }

  void _buildStores() {
    for (final store in _stores.values) {
      store.dispose();
    }
    _stores.clear();
    for (final store in _rasterStores.values) {
      store.dispose();
    }
    _rasterStores.clear();
    _demEncodings.clear();
    _hillshadeLayers.clear();
    for (final layer in widget.theme.layers) {
      if (layer is HillshadeThemeLayer && layer.source != null) {
        (_hillshadeLayers[layer.source!] ??= []).add(layer);
      }
    }

    // What [layer] reads of its features, null for all of them: 3D
    // buildings' heights only when they are drawn in 3D.
    final perspective = _perspectiveExtrusions;
    Set<String>? readBy(ThemeLayer layer) {
      if (widget.retainAllProperties) return null;
      final props = layer.referencedProperties;
      if (perspective &&
          layer is FillThemeLayer &&
          _extrusionLayers.contains(layer)) {
        final heights = layer.extrusionReferencedProperties;
        return props == null || heights == null ? null : {...props, ...heights};
      }
      return props?.toSet();
    }

    // Per source: source-layer -> union of referenced property names.
    final propsBySource = <String, Map<String, Set<String>?>>{};
    for (final layer in widget.theme.layers) {
      final source = layer.source;
      final sourceLayer = layer.sourceLayer;
      if (source == null || sourceLayer == null) continue;
      final bySourceLayer = propsBySource[source] ??= {};
      if (bySourceLayer.containsKey(sourceLayer)) {
        final existing = bySourceLayer[sourceLayer];
        final incoming = readBy(layer);
        bySourceLayer[sourceLayer] = (existing == null || incoming == null)
            ? null
            : {...existing, ...incoming};
      } else {
        bySourceLayer[sourceLayer] = readBy(layer);
      }
    }

    widget.tileProviders.providers.forEach((sourceId, provider) {
      final layerProperties = propsBySource[sourceId];
      if (layerProperties == null) return; // source unused by theme
      // The source's `promoteId` names, per source layer, the property
      // decoding turns into the feature id — so decoding must keep it.
      final promoteId = widget.tileProviders.promoteIds[sourceId];
      final promoteIds = <String, String>{};
      if (promoteId != null) {
        for (final sourceLayer in layerProperties.keys.toList()) {
          final property = promoteId.propertyFor(sourceLayer);
          if (property == null) continue;
          promoteIds[sourceLayer] = property;
          final keep = layerProperties[sourceLayer];
          if (keep != null) layerProperties[sourceLayer] = {...keep, property};
        }
      }
      final store = TileStore(
        provider: provider,
        executor: _executor,
        layerProperties: layerProperties,
        promoteIds: promoteIds,
        meshPlan: _perspectiveExtrusions
            ? TileMeshPlan(
                _extrusionLayers.where((layer) => layer.source == sourceId),
                minimumZoom: provider.minimumZoom,
                maximumZoom: provider.maximumZoom,
                bandStart: _bandStart,
              )
            : null,
        filterPlan: TileFilterPlan(
          widget.theme.layers.where((layer) => layer.source == sourceId),
          minimumZoom: provider.minimumZoom,
          maximumZoom: provider.maximumZoom,
          bandStart: _bandStart,
        ),
        diskCache: _diskCache,
        memoryCacheMaxBytes: widget.memoryCacheMaxBytes,
        logger: widget.logger,
      );
      store.onRefreshed = (dataKey) => _reloadRefreshed(
          (displayKey) =>
              store.dataKeyFor(displayKey, widget.tileOffset.zoomOffset) ==
              dataKey,
          dataKey);
      _stores[sourceId] = store;
    });

    final rasterSourceIds = <String>{
      for (final layer in widget.theme.layers)
        if (layer is RasterThemeLayer || layer is HillshadeThemeLayer)
          if (layer.source case final source?) source,
    };
    widget.rasterSources.forEach((sourceId, source) {
      if (!rasterSourceIds.contains(sourceId)) return; // unused by theme
      final store = RasterTileStore(
        source: source,
        diskCache: _diskCache,
        memoryCacheMaxBytes: widget.memoryCacheMaxBytes,
        logger: widget.logger,
      );
      final encoding = source.encoding;
      store.onRefreshed = (dataKey) => _reloadRefreshed((displayKey) {
            final served =
                store.dataKeyFor(displayKey, widget.tileOffset.zoomOffset);
            if (served == null) return false;
            if (served == dataKey) return true;
            // A hillshade's edges are shaded from its neighbours too.
            return encoding != null &&
                _demNeighbourKeys(displayKey, served).contains(dataKey);
          }, dataKey);
      _rasterStores[sourceId] = store;
      if (encoding != null) _demEncodings[sourceId] = encoding;
    });
    if (_demEncodings.isNotEmpty) {
      // Loaded early, while the first tiles are fetched; a tile with a
      // hillshade awaits it before it renders for good.
      unawaited(HillshadePrograms.load(widget.logger));
    }

    _generation++;
    _clearTiles();
    _installLabelWorker();
  }

  /// Starts the placement worker the first time screen-space labels
  /// paint, so a layer that never draws them — `LabelMode.tile`, labels
  /// off — never spawns its isolate.
  var _labelWorkerTried = false;
  void _ensureLabelWorker() {
    if (_labelWorkerTried) return;
    _labelWorkerTried = true;
    _installLabelWorker();
  }

  /// Hands the placement worker the theme and sprites it places by,
  /// starting it if screen labels have painted and none runs yet. A new
  /// theme or sprite sheet drops the worker's mirrors with any pass in
  /// flight, so the painter forgets that pass too — but not its fades: a
  /// new sprite sheet changes no label's identity.
  ///
  /// A theme with a symbol layer whose expressions read the feature's
  /// geometry (`within`, `distance`) places in-frame instead: the
  /// worker's mirrors carry no geometry, so it would evaluate those
  /// layers differently from the frame that draws them. So does one
  /// whose symbol layer reads `feature-state` while a controller is
  /// attached: the worker sees no state, and a label's opacity — which
  /// may read it — decides whether the label claims space at all.
  void _installLabelWorker() {
    if (!_labelWorkerTried) return;
    _labelPainter.dropPendingPass();
    final hasStates = widget.controller != null;
    final inFrame = widget.theme.layers.any((layer) =>
        layer is SymbolThemeLayer &&
        (layer.readsGeometry || (hasStates && layer.readsFeatureState)));
    if (inFrame) {
      _labelPainter.worker?.dispose();
      _labelPainter.worker = null;
      return;
    }
    final worker = _labelPainter.worker ??= LabelPlacementWorker.create();
    worker?.install(widget.theme, widget.sprites?.sprites);
  }

  void _clearTiles() {
    _renderQueue.clear();
    if (_reshape != null) {
      // The labels it would have shaped again go with their tiles.
      _reshape = null;
      _labelPainter.discardOldFonts();
    }
    _dropParkedJobs();
    for (final tile in _tiles.values) {
      tile.dispose();
    }
    _tiles.clear();
    for (final tile in _retained.values) {
      tile.dispose();
    }
    _retained.clear();
    VectorTileLayer.debugRetainedTileCount = 0;
    _labelCandidatesChanged();
    _ghostLabels.clear();
    // Every holder just went at once.
    _labelIds.clear();
    // A theme or provider swap replaces every symbol instance and
    // changes what layer indices mean; stale fade state, a stale frozen
    // placement or a stale drawn snapshot would pin the old theme's
    // expression graphs.
    _labelPainter.reset();
    _heatmapPainter.reset();
    _extrusionPainter.reset();
    _drawnLastFrame.clear();
    _currentZoom = null;
    // Without this the next _updateGrid would see an unchanged grid and
    // skip recreating the tiles it just cleared.
    _lastLayout = null;
  }

  @override
  void didUpdateWidget(covariant VectorTileLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    var refresh = false;
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.detach(this);
      _attach(widget.controller);
      // Whether labels place on the worker depends on feature state
      // being possible at all.
      if ((oldWidget.controller == null) != (widget.controller == null)) {
        _installLabelWorker();
      }
      // The tiles were drawn with the old controller's feature state —
      // and, drawing labels into them without a controller, recorded no
      // label shapes for the new one to query.
      if (!(oldWidget.controller?.featureStates.isEmpty ?? true) ||
          !(widget.controller?.featureStates.isEmpty ?? true) ||
          (oldWidget.controller == null && _tileLabels)) {
        refresh = true;
      }
      for (final tile in _tiles.values) {
        if (widget.controller == null) {
          tile.sources = null;
        } else if (tile.sources == null) {
          _adoptSources(tile);
        }
      }
    }
    if (oldWidget.sprites != widget.sprites) {
      // Fill/line patterns are baked into the rasters, so live tiles
      // must be re-rasterized with the new atlas.
      _patterns?.dispose();
      _patterns = null;
      refresh = true;
      _installLabelWorker();
    }
    if (oldWidget.glyphs != widget.glyphs) {
      // Every label is shaped anew — from the new glyphs, or by the
      // platform without any — so the live tiles' symbols are redone.
      _labelPainter.glyphs = widget.glyphs;
      refresh = true;
    }
    // Symbols are laid out at rasterize time; the paint pass checks the
    // flag per frame, so disabling hides labels immediately but enabling
    // needs the live tiles re-laid-out.
    if (widget.showLabels && !oldWidget.showLabels) refresh = true;
    if (!widget.showLabels && oldWidget.showLabels) {
      // The label pass stops running, so its fade and placement state
      // stops being updated: settle it here, or the fade ticker keeps
      // scheduling frames for labels that no longer paint.
      _labelPainter.reset();
      _drawnLastFrame.clear();
      _clearGhostLabels();
    }
    if (widget.labelMode != oldWidget.labelMode ||
        (widget.labelMode == LabelMode.tile &&
            widget.showLabels != oldWidget.showLabels)) {
      // What a tile image contains changed — labels move into or out of
      // it — so every live tile is rendered again; until its
      // replacement lands it keeps the old imagery. Settled for the
      // same reason as above: the per-frame pass starts or stops.
      _labelPainter.reset();
      _drawnLastFrame.clear();
      _clearGhostLabels();
      refresh = true;
    }
    if (oldWidget.memoryCacheMaxBytes != widget.memoryCacheMaxBytes) {
      for (final store in _stores.values) {
        store.memoryCacheMaxBytes = widget.memoryCacheMaxBytes;
      }
      for (final store in _rasterStores.values) {
        store.memoryCacheMaxBytes = widget.memoryCacheMaxBytes;
      }
    }
    if (_rasterCacheBytesOf(oldWidget) != _rasterCacheBytesOf(widget) &&
        _rasterCacheBytesOf(widget) <= 0) {
      // Disabled at runtime: release the textures held for what this
      // layer was rendering. The *old* widget names that cache — this
      // update may also have changed the theme or sprites, and clearing
      // the new signature would leave the actual textures behind.
      // (Shrinking to a smaller budget is handled by `forSignature` on
      // next access.)
      TileResultCache.releaseSignature(
          _signatureOf(oldWidget, _devicePixelRatio));
    }
    // The same style under another global state reads the same
    // features from the same sources: the decoded tiles stay, and only
    // what is drawn from them is redone — like a sprites change, the old
    // imagery and labels holding until their replacements land, and the
    // placement worker taking the new theme, whose constants (text size,
    // padding, overlap) it places by.
    final themeChanged = oldWidget.theme != widget.theme;
    final siblingTheme =
        themeChanged && widget.theme.isSiblingOf(oldWidget.theme);
    if (siblingTheme) {
      refresh = true;
      _installLabelWorker();
    }
    if ((themeChanged && !siblingTheme) ||
        // Meshes are built while tiles are decoded, for 3D buildings only.
        _perspectiveFor(oldWidget) != _perspectiveFor(widget) ||
        oldWidget.tileProviders != widget.tileProviders ||
        oldWidget.rasterSources != widget.rasterSources ||
        oldWidget.tileOffset.zoomOffset != widget.tileOffset.zoomOffset ||
        // The level drawn for a zoom, and with it every zoom band the
        // stores' filter and mesh plans were built for.
        oldWidget.zoomSnapping != widget.zoomSnapping ||
        oldWidget.retainAllProperties != widget.retainAllProperties) {
      _buildStores();
    } else if (refresh) {
      _refreshTiles();
    }
  }

  /// Re-rasterizes every live tile from already-decoded data — for
  /// widget changes that alter what is baked into the raster or the
  /// symbol set (sprites, showLabels, labelMode, a sibling theme under
  /// another global state) without changing the data, and for the
  /// resume recovery. The old imagery stays on screen
  /// until its replacement is ready, and nothing re-fades.
  void _refreshTiles() {
    for (final tile in _tiles.values) {
      tile.renderedWith = null; // identical sources must still re-enqueue
      tile.loadGeneration++;
      unawaited(_loadTile(tile, _priorityOf(tile), fadeIn: false));
    }
    // The outgoing level is not rendered again, but its queued jobs were
    // built before the change — a recording half done with the old
    // patterns, a tile-mode label job holding geometry drawn with them,
    // a symbols job about to cache an image published before it — and
    // would publish, and cache under the new signature, what the change
    // replaced. Retiring the generation drops them.
    for (final tile in _retained.values) {
      tile.loadGeneration++;
    }
  }

  /// The render priority of a live tile in the current grid: viewport
  /// centre first, as for a fresh load.
  int _priorityOf(_DisplayTile tile) => _lastLayout?.priorityOf(tile.key) ?? 0;

  /// A background revalidation replaced [refreshed]'s decoded content —
  /// re-rasterize the visible display tiles it went into ([uses]). The
  /// new raster cross-fades over the old imagery (see
  /// [_DisplayTile.setImage]).
  void _reloadRefreshed(
    bool Function(TileKey displayKey) uses,
    TileKey refreshed,
  ) {
    if (!mounted) return;
    // Finished results built from the replaced content are stale too —
    // including cached display tiles not currently on screen.
    _resultCache?.removeWhere(uses);
    for (final tile in _tiles.values.toList()) {
      if (!uses(tile.key)) continue;
      tile.renderedWith = null; // identical source set must still re-enqueue
      tile.loadGeneration++;
      unawaited(_loadTile(tile, _priorityOf(tile)));
    }
    // Retained tiles are on their way out and are not worth re-rendering,
    // but their queued jobs still hold the replaced sources. Retiring
    // the generation drops those jobs, so none of them can publish the
    // old content or write it back into the cache just invalidated.
    for (final tile in _retained.values) {
      if (uses(tile.key)) tile.loadGeneration++;
    }
  }

  /// Revalidates the data tiles behind [tile] when their disk entries
  /// have expired.
  ///
  /// Only for tiles served from the finished-result cache: every other
  /// path reaches the stores, which run this check as part of loading.
  /// The stores skip data tiles still held in memory (those were loaded
  /// — and so checked — during this process), so this costs a disk stat
  /// only for tiles whose rendered result outlived their source data.
  void _revalidateSourcesOf(_DisplayTile tile) {
    final offset = widget.tileOffset.zoomOffset;
    for (final store in _stores.values) {
      final dataKey = store.dataKeyFor(tile.key, offset);
      if (dataKey != null) store.revalidateIfStale(dataKey);
    }
    for (final store in _rasterStores.values) {
      final dataKey = store.dataKeyFor(tile.key, offset);
      if (dataKey != null) store.revalidateIfStale(dataKey);
    }
  }

  PatternResolver? get _patternResolver {
    final sprites = widget.sprites;
    if (sprites == null) return null;
    return _patterns ??= PatternResolver(sprites);
  }

  /// Everything that determines what a finished display tile looks
  /// like. Anything that would render differently must land in a
  /// different cache — providers by their cache keys (same theme over
  /// different endpoints must not collide), sprites by their content
  /// signature, the theme by its documented cache id. Widget changes
  /// that re-rasterize (sprites, showLabels, labelMode) therefore simply
  /// miss the old cache — the label mode decides whether a tile's image
  /// has its labels in it.
  ///
  /// The sprite atlas contributes [SpriteAtlas.signature], not its
  /// object identity: re-reading a style yields a new atlas every time,
  /// so identity would mint a fresh cache on every map open and strand
  /// the previous one. The glyphs contribute [GlyphSource.signature] for
  /// the same reason.
  static String _signatureOf(VectorTileLayer widget, double devicePixelRatio) {
    final providers = [
      for (final entry in widget.tileProviders.providers.entries)
        '${entry.key}=${entry.value.cacheKey}',
      for (final entry in widget.rasterSources.entries)
        'raster:${entry.key}=${entry.value.provider.cacheKey}',
    ]..sort();
    // A promoted id is what `["id"]` and feature state see.
    final promoteIds = [
      for (final entry in widget.tileProviders.promoteIds.entries)
        '${entry.key}=${entry.value}',
    ]..sort();
    return '${widget.theme.id}|${widget.tileOffset.zoomOffset}|'
        '$devicePixelRatio|${widget.showLabels}|${widget.labelMode.name}|'
        // Tiles under 3D buildings are drawn without them.
        '${_perspectiveFor(widget) && ExtrusionLayouter.layersOf(widget.theme).isNotEmpty ? '3d|' : ''}'
        '${widget.sprites?.signature}|${widget.glyphs?.signature}|'
        '${providers.join(',')}'
        '${promoteIds.isEmpty ? '' : '|promoteId:${promoteIds.join(',')}'}'
        // Cached labels carry their feature's properties, which are
        // all of them only with this set.
        '${widget.retainAllProperties ? '|retainAllProperties' : ''}'
        // A level's symbols, heatmap points and buildings are laid out
        // for the zoom band it is shown in.
        '${widget.zoomSnapping == ZoomSnapping.floor ? '' : '|${widget.zoomSnapping.name}'}';
  }

  /// Memoized [_signatureOf] for the current widget: it is consulted on
  /// every tile load, store and invalidation, while its inputs only
  /// change when the widget is replaced or the screen's pixel ratio
  /// does. Sorting and joining the provider list per access was pure
  /// waste at a zoom crossing.
  String? _signature;
  VectorTileLayer? _signatureWidget;
  double? _signatureDpr;

  String get _resultSignature {
    final dpr = _devicePixelRatio;
    final cached = _signature;
    if (cached != null &&
        identical(_signatureWidget, widget) &&
        _signatureDpr == dpr) {
      return cached;
    }
    _signatureWidget = widget;
    _signatureDpr = dpr;
    return _signature = _signatureOf(widget, dpr);
  }

  /// The finished-tile cache for the current render signature, shared
  /// process-wide so a reopened map paints instantly. Null when
  /// The byte budget this layer is actually running with: the widget's
  /// value, or one sized for the device when it asks for the automatic
  /// one. Only the sentinel is special — every other value is taken
  /// literally, so `0` still disables exactly as documented.
  int _rasterCacheBytesOf(VectorTileLayer layer) =>
      layer.rasterCacheMaxBytes == VectorTileLayer.autoRasterCacheBytes
          ? VectorTileLayer.autoRasterCacheBytesFor(
              _viewportSize, _devicePixelRatio,
              snapping: layer.zoomSnapping)
          : layer.rasterCacheMaxBytes;

  /// The viewport the automatic budget is sized against, refreshed in
  /// `build`. Zero until the first one, which cannot precede any cache
  /// access: every load starts from `_updateGrid`, which `build` calls.
  Size _viewportSize = Size.zero;

  /// disabled via [VectorTileLayer.rasterCacheMaxBytes] — the one place
  /// that decides whether this layer caches at all.
  TileResultCache? get _resultCache {
    final bytes = _rasterCacheBytesOf(widget);
    return bytes <= 0
        ? null
        : TileResultCache.forSignature(_resultSignature, bytes);
  }

  @override
  void dispose() {
    widget.controller?.detach(this);
    WidgetsBinding.instance.removeObserver(this);
    if (kIsWeb) {
      PaintingBinding.instance.systemFonts.removeListener(_fontsChanged);
    }
    _mounted.remove(this);
    unawaited(_mapEvents?.cancel());
    _fadeTicker.dispose();
    _renderTicker.dispose();
    _clearTiles();
    for (final store in _stores.values) {
      store.dispose();
    }
    _stores.clear();
    for (final store in _rasterStores.values) {
      store.dispose();
    }
    _rasterStores.clear();
    _executor.dispose();
    _labelPainter.worker?.dispose();
    _labelPainter.dispose();
    _heatmapPainter.dispose();
    _extrusionPainter.reset();
    _patterns?.dispose();
    _repaint.dispose();
    super.dispose();
  }

  double _styleZoomOf(double displayZoom) =>
      math.max(0, displayZoom + widget.tileOffset.zoomOffset);

  /// Where a level's zoom band starts relative to it, under the
  /// widget's [VectorTileLayer.zoomSnapping].
  double get _bandStart => widget.zoomSnapping.bandStart;

  /// Whether the per-frame screen-space label pass runs. With
  /// [LabelMode.tile] the labels are in the tile images and tiles carry
  /// no placement candidates, so none of its bookkeeping applies.
  bool get _screenLabels =>
      widget.showLabels && widget.labelMode == LabelMode.screen;

  /// Whether tile images get their labels drawn into them.
  bool get _tileLabels =>
      widget.showLabels && widget.labelMode == LabelMode.tile;

  void _updateGrid(MapCamera camera) {
    final layout =
        GridLayout.forCamera(camera, buffer: 1, snapping: widget.zoomSnapping);

    // The integer tile bounds only change when the viewport crosses a
    // tile boundary or the zoom floor moves; on most gesture frames the
    // grid is identical and the remove/create scans (plus
    // keysByDistance's allocation and sort) would be pure waste.
    if (layout == _lastLayout) {
      _pruneRetained(camera, layout);
      return;
    }
    _lastLayout = layout;

    if (_currentZoom != layout.displayZoom) {
      // Keep the previous level's imagery underneath until the new level
      // is rasterized — this is what prevents white flicker on zoom.
      final pinLabels =
          _screenLabels && widget.labelFadeDuration > Duration.zero;
      for (final entry in _tiles.entries) {
        final existing = _retained[entry.key];
        if (existing != null && !identical(existing, entry.value)) {
          _parkGhostLabels(existing);
          _disposeTile(existing);
        }
        // Retained tiles paint at full opacity, so their cross-fade
        // underlay is never drawn again — and the fade tick that would
        // release it only walks the current level. Left alone it pins a
        // second full-tile texture for the whole retention window.
        entry.value.disposeUnderlay();
        if (pinLabels) {
          // An outgoing level only *keeps* labels on screen until the
          // new level covers them — it must not introduce any. The
          // crossing typically zoom-cuts whole layers at their minzoom
          // (POIs, say), and the freed space would otherwise go to the
          // candidates those labels had been suppressing: street names
          // never before on screen, sliding in for the moments until
          // the arriving level fades them back out. Its losing
          // candidates are dropped for good right here. (Skipped when
          // nothing tracks _drawnLastFrame — see the label pass — where
          // pinning would empty every retained cohort instead.)
          _pinToDrawn(entry.value);
        }
        _retained[entry.key] = entry.value;
      }
      _tiles.clear();
      _currentZoom = layout.displayZoom;
      VectorTileLayer.debugRetainedTileCount = _retained.length;
    }

    // Drop tiles that left the viewport.
    final toRemove = <TileKey>[];
    _tiles.forEach((key, tile) {
      if (!layout.contains(key)) toRemove.add(key);
    });
    for (final key in toRemove) {
      final tile = _tiles.remove(key);
      if (tile != null) _disposeTile(tile);
    }

    // Create/load missing tiles, centre first.
    for (final key in layout.keysByDistance()) {
      if (_tiles.containsKey(key)) continue;
      final tile = _DisplayTile(key);
      _tiles[key] = tile;
      unawaited(_loadTile(tile, layout.priorityOf(key)));
    }
    _labelCandidatesChanged();
    _pruneRetained(camera, layout);
  }

  /// The current-level tiles, described for the retention rules in
  /// `grid/tile_retention.dart`. A tile whose raster landed but whose
  /// symbol extraction is still queued counts as loading: the retained
  /// level's labels must keep covering it or every label would blink
  /// out for the frames between the two phases.
  ///
  /// Provisional cohorts — laid out from ancestor data — do not count as
  /// symbol coverage: they are nearly the previous level's own labels,
  /// so releasing (and irreversibly handing over) the retained level
  /// against them would fade out labels the final data still carries and
  /// consume the one-shot hand-over before the real arriving set exists.
  /// Until the final cohort lands, the retained labels and the
  /// provisional ones coexist as candidates; the collision pass keeps
  /// one of each pair.
  Iterable<CurrentTileStatus> _currentStatuses(DateTime now) =>
      _tiles.values.map((t) => (
            key: t.key,
            isLoading: t.state == _TileState.loading || t.symbolsPending,
            hasSymbols: !t.symbolsProvisional && t.symbols.isNotEmpty,
            isFadedIn: t.fadeProgress(now, widget.tileFadeDuration) >= 1,
          ));

  /// Recomputes [_retainedSymbolKeys] — called lazily from the label
  /// pass after any event invalidated it. A retained tile outside this
  /// set still offers its labels as fade-out fallbacks (ghost-only
  /// candidates); flipping back in is harmless, because a re-placed key
  /// resumes its fade from the current opacity rather than popping.
  Set<TileKey> _retainedKeysWithSymbols() {
    final current = _currentStatuses(DateTime.now()).toList();
    return {
      for (final retained in _retained.values)
        if (retainedSymbolsNeeded(
          retainedKey: retained.key,
          hasSymbols: retained.symbols.isNotEmpty,
          current: current,
        ))
          retained.key,
    };
  }

  void _pruneRetained(MapCamera camera, GridLayout layout) {
    if (_retained.isEmpty) return;
    final now = DateTime.now();
    final allReady = currentLevelReady(_currentStatuses(now));
    final viewport = camera.pixelBounds;
    final toRemove = <TileKey>[];
    _retained.forEach((key, tile) {
      if (allReady ||
          !tile.hasImagery ||
          !displayTileRect(key, camera.zoom).overlaps(viewport)) {
        toRemove.add(key);
      }
    });
    _dropRetained(toRemove);
  }

  /// Releases the whole retained level the moment the current one no
  /// longer needs it. [_pruneRetained] applies the same rule but only
  /// runs on rebuilds, and a rebuild needs a camera change: a crossing
  /// whose gesture has ended finishes its fades on the ticker alone, so
  /// without this the outgoing level — its tile objects, pinned symbol
  /// lists and image handles — would sit in [_retained] (and be painted
  /// under the map every frame) until the *next* gesture. Called from
  /// the publish jobs and the fade tick, the two places readiness can
  /// change outside a rebuild; never from mid-[_updateGrid] paths,
  /// where the arriving grid is still incomplete and "every current
  /// tile is ready" would be answered over a partial level.
  void _releaseRetainedIfReady(DateTime now) {
    if (_retained.isEmpty) return;
    if (!currentLevelReady(_currentStatuses(now))) return;
    _dropRetained(_retained.keys.toList());
  }

  /// Removes [keys] from [_retained], parking their labels as fade-out
  /// fallbacks and disposing the tiles.
  void _dropRetained(List<TileKey> keys) {
    if (keys.isEmpty) return;
    for (final key in keys) {
      final tile = _retained.remove(key);
      if (tile == null) continue;
      _parkGhostLabels(tile);
      _disposeTile(tile);
    }
    VectorTileLayer.debugRetainedTileCount = _retained.length;
    _labelCandidatesChanged();
  }

  /// Whether any retained tile's imagery lies beneath [key] — what
  /// decides if a cache-served tile has anything to cross-fade over.
  bool _coveredByRetained(TileKey key) {
    for (final entry in _retained.entries) {
      if (entry.value.hasImagery && tilesOverlap(entry.key, key)) {
        return true;
      }
    }
    return false;
  }

  /// Parks a disposed retained tile's labels as fade-out fallbacks for
  /// one fade duration. Its keys that the new level replaces are drawn
  /// by the new tiles; the rest are mid-fade-out in the label painter,
  /// and without a surviving instance to lay out, a fading label would
  /// vanish at whatever opacity it had reached.
  void _parkGhostLabels(_DisplayTile tile) {
    if (tile.symbols.isEmpty ||
        !_screenLabels ||
        widget.labelFadeDuration <= Duration.zero) {
      return;
    }
    // The parked cohort takes the tile's labels over, ids and all: they
    // are still on offer, as fade-out fallbacks, and no longer the tile's.
    _ghostLabels.add((
      key: tile.key,
      symbols: tile.symbols,
      ids: tile.labelIds,
      since: DateTime.now(),
    ));
    tile.symbols = const [];
    tile.labelIds = _DisplayTile._noIds;
    _ensureFadeTicker();
  }

  /// Drops every parked cohort, handing its label ids back.
  void _clearGhostLabels() {
    for (final ghosts in _ghostLabels) {
      _labelIds.release(ghosts.key, ghosts.ids);
    }
    _ghostLabels.clear();
  }

  /// Publishes [symbols] as [tile]'s labels, with the label ids
  /// [_labelIds] matches them to: a label this tile, a neighbour or
  /// another level already offers keeps its id, and the tile's previous
  /// ids are handed back.
  void _setTileSymbols(
    _DisplayTile tile,
    List<SymbolInstance> symbols, {
    required bool provisional,
  }) {
    final ids = _labelIds.assign(tile.key, symbols, replacing: tile.labelIds);
    tile.setSymbols(symbols, ids, provisional: provisional);
  }

  /// Cuts [tile]'s labels to the ones the last label pass drew — the
  /// retention pin (see `_updateGrid`) — handing the others' ids back.
  void _pinToDrawn(_DisplayTile tile) {
    final ids = tile.labelIds;
    final kept = drawnLabels(ids, _drawnLastFrame);
    if (kept == null) return;
    final symbols = tile.symbols;
    tile.symbols = [for (final i in kept) symbols[i]];
    tile.labelIds = Int32List.fromList([for (final i in kept) ids[i]]);
    _labelIds.release(
        tile.key,
        Int32List.fromList([
          for (final id in ids)
            if (!_drawnLastFrame.contains(id)) id,
        ]));
  }

  /// Disposes a tile that has left the grid, dropping any jobs still
  /// queued for it first — those jobs own cloned raster image handles,
  /// and waiting for the pump to reach them holds that GPU memory (and
  /// the tile object) for as many frames as the queue is deep.
  void _disposeTile(_DisplayTile tile) {
    // Its buildings leave the painter's set with it.
    if (tile.extrusions?.isNotEmpty ?? false) _extrusionGeneration++;
    _renderQueue.remove(tile);
    _parkedJobs.remove(tile)?.dispose();
    _labelIds.release(tile.key, tile.labelIds);
    tile.dispose();
  }

  Future<void> _loadTile(
    _DisplayTile tile,
    int priority, {
    bool fadeIn = true,
    Set<String>? keepSymbolsWith,
  }) async {
    final generation = _generation;
    final tileGeneration = tile.loadGeneration;
    final offset = widget.tileOffset.zoomOffset;

    // A finished result for this display tile skips the stores and the
    // render pump entirely — this is what makes returning to a recently
    // shown zoom level free. Only fresh tiles consult it: the refresh
    // and revalidation paths reset `renderedWith` after invalidating
    // their cache entries, so they can never be served stale content.
    // Not a retained tile redrawn for a state change: its labels were
    // cut down to what it last drew, and a cached result would bring
    // back the full list, labels the current level had already taken
    // over included.
    if (tile.renderedWith == null && !identical(_retained[tile.key], tile)) {
      // A cached result was drawn without feature state: it cannot
      // stand in for a tile that may draw a feature that has some.
      var cached =
          _mayDrawFeatureState(tile.key) ? null : _resultCache?.get(tile.key);
      // Labels drawn into a tile by a layer without a controller left no
      // shapes to query; with one, the tile is drawn again instead.
      if (cached != null &&
          _tileLabels &&
          widget.controller != null &&
          cached.labelHits == null) {
        cached = null;
      }
      // Labels drawn into it before the fonts last changed may be boxes
      // where a font was still on its way (see [TileResult.labelFonts]).
      if (cached?.labelFonts case final fonts? when fonts != _fontChanges) {
        _resultCache?.remove(tile.key);
        cached = null;
      }
      if (cached != null) {
        tile.renderedWith = cached.renderedWith;
        tile.labelFonts = cached.labelFonts;
        tile.heatmap = cached.heatmap;
        tile.extrusions = cached.extrusions;
        _extrusionGeneration++;
        tile.labelHits = cached.labelHits ?? const [];
        if (widget.controller != null) _adoptSources(tile);
        final owesShaping = cached.symbols.isNotEmpty;
        tile.setImage(
          image: cached.image?.clone(),
          over: cached.over?.clone(),
          provisional: false,
          // A cached result fades in only when retained imagery lies
          // beneath it to cross-fade over. With nothing beneath, the
          // fade runs over the bare background — on a zoom-out the
          // newly exposed ring did exactly that, a background-coloured
          // shimmer on every crossing even though the pixels were ready
          // — so ready imagery with nothing to blend against simply
          // pops. Fresh renders keep their fade: they arrive staggered,
          // and the fade is what masks that pop-in.
          fadeIn: fadeIn &&
              widget.tileFadeDuration > Duration.zero &&
              _coveredByRetained(tile.key),
          symbolsPending: owesShaping,
        );
        if (owesShaping) {
          // The imagery is free — that is what the cache is for — but
          // these labels never passed through the render pump, so
          // nothing has shaped their text. Shaping them here would be
          // the worst place for it: this runs synchronously inside
          // `build` (there is no `await` above it, and `_updateGrid`
          // calls `_loadTile` for every tile of the arriving level), so
          // a warm zoom crossing would shape a whole screen's labels —
          // tens of milliseconds — in one frame, outside every budget
          // this class has. Queue it as a symbol phase that owes only
          // the shaping instead, and let the pump slice it.
          _renderQueue.enqueueSymbols(
            tile,
            priority,
            _RenderJob(
              sources: const {},
              rasters: const {},
              provisional: false,
              priority: priority,
              fadeIn: fadeIn,
              complete: true,
              generation: tile.loadGeneration,
              fromCache: true,
              symbols: cached.symbols,
            ),
          );
          if (_foregrounded && !_renderTicker.isActive) {
            unawaited(_renderTicker.start());
          }
        } else {
          _setTileSymbols(tile, const [], provisional: false);
        }
        _labelCandidatesChanged();
        _repaint.trigger();
        _ensureFadeTicker();
        // Serving a rendered result bypasses the stores, and with them
        // the freshness check that would have revalidated an expired
        // data tile. Run it separately, or a cached level stays at
        // whatever it was rendered from for as long as it survives.
        _revalidateSourcesOf(tile);
        return;
      }
    }
    final sources = <String, PreparedTile>{};
    final pending = <String, Future<PreparedTile?>>{};
    final rasters = <String, RasterTile>{};
    final pendingRasters = <String, Future<RasterTile?>>{};

    // The vector and raster pipelines differ in type but not in shape;
    // one collector serves both. (Raster obtains carry no priority —
    // image decode has no executor queue to order, unlike tile
    // preparation.)
    void collect<S, T extends Object>(
      Map<String, S> stores,
      TileKey? Function(S store) dataKeyOf,
      T? Function(S store, TileKey key) peekIn,
      Future<T?> Function(S store, TileKey key) obtainFrom,
      Map<String, T> ready,
      Map<String, Future<T?>> pendingOut,
    ) {
      stores.forEach((id, store) {
        final dataKey = dataKeyOf(store);
        if (dataKey == null) return;
        final cached = peekIn(store, dataKey);
        if (cached != null) {
          ready[id] = cached;
        } else {
          pendingOut[id] = obtainFrom(store, dataKey);
        }
      });
    }

    collect(
      _stores,
      (s) => s.dataKeyFor(tile.key, offset),
      (s, k) => s.peek(k),
      (s, k) =>
          s.obtain(k, priority: priority, cancellation: tile.cancellation),
      sources,
      pending,
    );
    // A DEM source is read by hillshade layers alone: at a zoom where
    // none of them draws, its tiles are not needed, and one that failed
    // would only hold the result back from the cache and retry.
    final styleZoom = _styleZoomOf(tile.key.z.toDouble());
    final rasterStores = _demEncodings.isEmpty
        ? _rasterStores
        : {
            for (final MapEntry(key: id, value: store) in _rasterStores.entries)
              if (!_demEncodings.containsKey(id) || _demDrawsAt(id, styleZoom))
                id: store,
          };
    collect(
      rasterStores,
      (s) => s.dataKeyFor(tile.key, offset),
      (s, k) => s.peek(k),
      (s, k) => s.obtain(k, cancellation: tile.cancellation),
      rasters,
      pendingRasters,
    );

    // A hillshade shades its tile's edges from the neighbouring DEM
    // tiles, so those load too and are awaited with the rest — but are
    // never by themselves the reason for a provisional render, which
    // would rasterize the whole tile twice for the sake of its border.
    final neighbours = <String, List<RasterTile>>{};
    final pendingNeighbours = <String, Map<TileKey, Future<RasterTile?>>>{};
    for (final id in _demEncodings.keys) {
      if (!_demDrawsAt(id, styleZoom)) continue;
      final store = _rasterStores[id]!;
      final dataKey = store.dataKeyFor(tile.key, offset);
      if (dataKey == null) continue;
      for (final key in _demNeighbourKeys(tile.key, dataKey)) {
        final cached = store.peek(key);
        if (cached != null) {
          (neighbours[id] ??= []).add(cached);
        } else if (!store.knownAbsent(key)) {
          (pendingNeighbours[id] ??= {})[key] =
              store.obtain(key, cancellation: tile.cancellation);
        }
      }
    }

    if (pending.isNotEmpty || pendingRasters.isNotEmpty) {
      // Render a provisional image from already-decoded ancestors so
      // fast zoom-ins never show blank tiles.
      void addAncestors<S extends Object, T extends Object>(
        Map<String, S> stores,
        Iterable<String> pendingIds,
        TileKey? Function(S store) dataKeyOf,
        T? Function(S store, TileKey key) peekAncestors,
        Map<String, T> into,
      ) {
        for (final id in pendingIds) {
          final store = stores[id]!;
          final dataKey = dataKeyOf(store);
          final ancestor =
              dataKey == null ? null : peekAncestors(store, dataKey);
          if (ancestor != null) into[id] = ancestor;
        }
      }

      final provisionalSources = Map.of(sources);
      addAncestors(_stores, pending.keys, (s) => s.dataKeyFor(tile.key, offset),
          (s, k) => s.peekWithAncestors(k), provisionalSources);
      final provisionalRasters = <String, RasterTile>{
        for (final entry in rasters.entries) entry.key: entry.value.retain(),
      };
      addAncestors(
          _rasterStores,
          pendingRasters.keys,
          (s) => s.dataKeyFor(tile.key, offset),
          (s, k) => s.peekWithAncestors(k),
          provisionalRasters);
      // A zoom-out has no ancestors to borrow — the level just left lies
      // *below* the pending key. Compose its cached descendants instead:
      // a partial cover of sharp pixels beats the background.
      final descendantSources = <String, List<PreparedTile>>{};
      for (final id in pending.keys) {
        if (provisionalSources.containsKey(id)) continue;
        final store = _stores[id]!;
        final dataKey = store.dataKeyFor(tile.key, offset);
        if (dataKey == null) continue;
        final children = store.peekDescendants(dataKey);
        if (children.isNotEmpty) descendantSources[id] = children;
      }
      final descendantRasters = <String, List<RasterTile>>{};
      for (final id in pendingRasters.keys) {
        if (provisionalRasters.containsKey(id)) continue;
        final store = _rasterStores[id]!;
        final dataKey = store.dataKeyFor(tile.key, offset);
        if (dataKey == null) continue;
        final children = store.peekDescendants(dataKey);
        if (children.isNotEmpty) descendantRasters[id] = children;
      }
      if (provisionalSources.isNotEmpty ||
          provisionalRasters.isNotEmpty ||
          descendantSources.isNotEmpty ||
          descendantRasters.isNotEmpty) {
        _enqueueRaster(tile, provisionalSources,
            rasters: provisionalRasters,
            descendantSources: descendantSources,
            descendantRasters: descendantRasters,
            neighbourRasters: _peekDemNeighbours(tile.key, provisionalRasters),
            provisional: true,
            priority: priority);
      }
      for (final entry in pending.entries) {
        final prepared = await entry.value;
        if (prepared != null) sources[entry.key] = prepared;
      }
      for (final entry in pendingRasters.entries) {
        final raster = await entry.value;
        if (raster != null) rasters[entry.key] = raster;
      }
    }
    for (final MapEntry(key: id, value: pendingKeys)
        in pendingNeighbours.entries) {
      for (final pendingNeighbour in pendingKeys.values) {
        final raster = await pendingNeighbour;
        if (raster != null) (neighbours[id] ??= []).add(raster);
      }
    }
    if (HillshadePrograms.loaded == null &&
        _demEncodings.keys.any((id) => _demDrawsAt(id, styleZoom))) {
      // The rasterizer draws a hillshade only once its shaders are in,
      // and a result rendered without it would be cached as final.
      await HillshadePrograms.load(widget.logger);
    }

    void disposeHandles() {
      for (final raster in rasters.values) {
        raster.dispose();
      }
      for (final list in neighbours.values) {
        for (final raster in list) {
          raster.dispose();
        }
      }
    }

    if (!mounted ||
        generation != _generation ||
        tileGeneration != tile.loadGeneration ||
        tile.cancellation.isCancelled) {
      // Includes the case where the content changed while this load was
      // awaiting: publishing now would show — and cache — sources that
      // were replaced, and would make the reload look like a no-op.
      disposeHandles();
      return;
    }

    // A source that was awaited but never arrived failed transiently
    // (network loss, 5xx) — NotFound answers arrive as empty tiles, and
    // known-absent rasters are permanent. The stores throttle failed
    // keys but never re-ask on their own, so without a retry here the
    // tile would stay blank or partial until recreated.
    final missing = pending.keys.any((id) => !sources.containsKey(id)) ||
        pendingRasters.keys.any((id) {
          if (rasters.containsKey(id)) return false;
          final store = _rasterStores[id]!;
          final dataKey =
              store.dataKeyFor(tile.key, widget.tileOffset.zoomOffset);
          return dataKey != null && !store.knownAbsent(dataKey);
        }) ||
        pendingNeighbours.entries.any((entry) {
          final store = _rasterStores[entry.key]!;
          final arrived = {for (final n in neighbours[entry.key] ?? []) n.key};
          return entry.value.keys
              .any((key) => !arrived.contains(key) && !store.knownAbsent(key));
        });

    final resolved = {
      ...sources.keys,
      for (final id in rasters.keys) 'raster:$id',
      for (final MapEntry(key: id, value: list) in neighbours.entries)
        for (final neighbour in list) 'raster:$id:${neighbour.key}',
    };
    if (setEquals(tile.renderedWith, resolved)) {
      // A retry that recovered nothing: re-rasterizing identical content
      // would only restart the fade. _enqueueRaster would take ownership
      // of the handles, so release them here instead.
      disposeHandles();
    } else {
      tile.renderedWith = resolved;
      tile.retryAttempt = 0; // progress restores the retry budget
      _enqueueRaster(tile, sources,
          rasters: rasters,
          neighbourRasters: neighbours,
          provisional: false,
          priority: priority,
          fadeIn: fadeIn,
          complete: !missing,
          // Kept only when the labels were laid out from exactly these
          // sources: one that failed then and arrived now brings labels
          // of its own.
          keepSymbols:
              keepSymbolsWith != null && setEquals(keepSymbolsWith, resolved));
    }

    if (missing && tile.retryAttempt < _maxLoadRetries) {
      tile.retryAttempt++;
      tile.scheduleRetry(_loadRetryDelay, () {
        if (!mounted || generation != _generation) return;
        unawaited(_loadTile(tile, priority));
      });
    }
  }

  /// The DEM tiles bordering [dataKey] whose texels display tile
  /// [displayKey]'s hillshade reads: all eight neighbours, or at
  /// overzoom those of the edges the display tile touches.
  static List<TileKey> _demNeighbourKeys(TileKey displayKey, TileKey dataKey) =>
      [
        for (final (dx, dy)
            in HillshadeRenderer.neighboursNeeded(displayKey, dataKey))
          if (HillshadeRenderer.neighbourKey(dataKey, dx, dy) case final key?)
            key,
      ];

  /// Owned handles to the in-memory neighbours of each DEM tile in
  /// [centers] that [displayKey] reads — for a provisional render, which
  /// waits for nothing.
  Map<String, List<RasterTile>> _peekDemNeighbours(
    TileKey displayKey,
    Map<String, RasterTile> centers,
  ) {
    final result = <String, List<RasterTile>>{};
    centers.forEach((id, center) {
      final store = _demEncodings.containsKey(id) ? _rasterStores[id] : null;
      if (store == null) return;
      final found = [
        for (final key in _demNeighbourKeys(displayKey, center.key))
          if (store.peek(key) case final neighbour?) neighbour,
      ];
      if (found.isNotEmpty) result[id] = found;
    });
    return result;
  }

  /// Rasterization happens on the UI thread (`Picture.toImageSync`), so
  /// completed tiles are queued and processed within a per-frame time
  /// budget instead of all at once — with warm caches a zoom-level
  /// change completes every tile in the same instant, and rasterizing
  /// ~20 tiles in one frame drops frames. Each tile passes through two
  /// queue phases — geometry raster, then symbol extraction — so a
  /// crossing shows imagery for the whole viewport before it pays for
  /// any labels, and the worst single-job overrun is halved. (With
  /// [LabelMode.tile] a tile shows once both phases are done, and the
  /// pump finishes one tile before starting the next instead.)
  /// Takes ownership of [rasters]: the handles are disposed with the job,
  /// whether it is painted, replaced or rejected.
  void _enqueueRaster(
    _DisplayTile tile,
    Map<String, PreparedTile> sources, {
    Map<String, RasterTile> rasters = const {},
    Map<String, List<PreparedTile>> descendantSources = const {},
    Map<String, List<RasterTile>> descendantRasters = const {},
    Map<String, List<RasterTile>> neighbourRasters = const {},
    required bool provisional,
    required int priority,
    bool fadeIn = true,
    bool complete = false,
    bool keepSymbols = false,
  }) {
    final job = _RenderJob(
        sources: sources,
        rasters: rasters,
        descendantSources: descendantSources,
        descendantRasters: descendantRasters,
        neighbourRasters: neighbourRasters,
        provisional: provisional,
        priority: priority,
        fadeIn: fadeIn,
        complete: complete,
        generation: tile.loadGeneration,
        keepSymbols: keepSymbols,
        stateVersion: _featureStates?.version ?? 0);
    if (tile.cancellation.isCancelled) {
      job.dispose();
      return;
    }
    if (provisional) {
      // Provisional imagery stands in for content that has not arrived
      // yet; it must never displace content that has. Each of these
      // says final content is already here or on its way, and accepting
      // the provisional job would undo it: the tile's own raster would
      // be disposed and its state flipped back to loading — which a
      // retry recovering nothing then never leaves, because an
      // unchanged source set skips the final re-enqueue.
      // A final tile's own labels count as content even without an
      // image — an overlay's geometry may draw nothing where its labels
      // do — and a final symbols job parked on its glyphs is on its way
      // like a queued one.
      final queuedRaster = _renderQueue.pendingRaster(tile);
      final queuedSymbols = _renderQueue.pendingSymbols(tile);
      final parked = _parkedJobs[tile];
      if ((queuedRaster != null && !queuedRaster.provisional) ||
          (queuedSymbols != null && !queuedSymbols.provisional) ||
          (parked != null && !parked.provisional) ||
          (!tile.isProvisional &&
              (tile.hasImagery ||
                  (tile.symbols.isNotEmpty && !tile.symbolsProvisional)))) {
        job.dispose();
        return;
      }
    }
    _renderQueue.enqueueRaster(tile, priority, job);
    // As in the queue, an accepted raster supersedes the tile's symbols
    // job — a parked one too, or it would resume after this raster's own
    // labels and publish what they replaced over them.
    _parkedJobs.remove(tile)?.dispose();
    // The accepted raster decides anew whether symbols will follow
    // (any pending symbol job for this tile was just superseded).
    tile.symbolsPending = !keepSymbols && _symbolsFollow(tile, sources);
    // That flag feeds the retained-label decision: a tile awaiting
    // symbols keeps the previous level's labels covering it.
    _labelCandidatesChanged();
    if (_foregrounded && !_renderTicker.isActive) _renderTicker.start();
  }

  /// Whether a raster job for [tile] will be followed by a symbol
  /// phase. False below the first symbol layer's minzoom, so zooms
  /// without labels never pay for the extra phase.
  bool _symbolsFollow(_DisplayTile tile, Map<String, PreparedTile> sources) =>
      widget.showLabels &&
      sources.isNotEmpty &&
      SymbolLayouter.anySymbolLayerCovers(
          widget.theme, _styleZoomOf(tile.key.z.toDouble()),
          bandStart: _bandStart, exact: _tileLabels);

  /// Wall-clock the render pump may spend per frame. Checked before
  /// every job, between the layers of a raster job's recording and
  /// between the labels of a symbol job's shaping, so the units of work
  /// that run whole are small: one geometry layer of a tile, one
  /// label's shaping — and with [LabelMode.tile], one tile's label
  /// placement, drawing and snapshot, which a tick starts with rather
  /// than adds to a spent budget. Only a unit that is itself longer
  /// than a frame, such as the buildings layer of the densest tiles,
  /// still makes one frame late.
  ///
  /// Small while the camera moves, when every frame the pump makes late
  /// is a visible stutter. Once it has stood still for
  /// [_stillAfterMs], a late frame shows nothing but a fade-in a frame
  /// behind, while a tight budget would leave most of each frame idle
  /// and fill the screen seconds later — measured on a phone, 6.7 s to
  /// a complete map at 4 ms, against 3.8 s before tiles were sliced and
  /// 1.0 s with this budget. The price is paid by anything else that
  /// animates over a still map while it loads: the pump takes most of
  /// a 60 Hz frame then, and more than a 120 Hz one.
  int get _pumpBudget =>
      VectorTileLayer.debugPumpBudgetMicros ??
      (_cameraStill ? _stillPumpBudget : _movingPumpBudget);

  static const int _movingPumpBudget = 4000;
  static const int _stillPumpBudget = 12000;

  /// How long after its last move the camera counts as still: longer
  /// than the gap between two frames of a drag or a fling, even a late
  /// one.
  static const int _stillAfterMs = 150;

  /// Time since the camera last moved; null until it first does.
  Stopwatch? _sinceCameraMove;

  bool get _cameraStill =>
      (_sinceCameraMove?.elapsedMilliseconds ?? _stillAfterMs) >= _stillAfterMs;

  void _pumpRenderQueue(Duration _) {
    // Rasterizing while the app is away yields magenta textures that the
    // result cache would then serve for the life of the process. Park
    // the queue instead — [didChangeAppLifecycleState] restarts it.
    // Engine workaround; see the block above [_foregrounded] for what
    // has to change upstream before this can go.
    if (!_foregrounded) {
      _renderTicker.stop();
      return;
    }
    developer.Timeline.startSync('VT render pump');
    VectorTileLayer.debugPumpCameraStill = _cameraStill;
    final stopwatch = Stopwatch()..start();
    var processed = 0;
    // At least one job per frame, more while within the time budget:
    // the viewport centre comes first, rasters before symbol jobs —
    // except with labels drawn into the tiles, where a tile shows only
    // once both its phases are done, so each tile is finished in turn.
    // The budget is checked before every job and inside both phases, at
    // the points where they can stop and resume: a job that runs out of
    // tick is requeued with its progress, not run to the end.
    final tileMajor = _tileLabels;
    while (!_renderQueue.isEmpty &&
        (processed == 0 || stopwatch.elapsedMicroseconds < _pumpBudget)) {
      final next = _renderQueue.pop(tileMajor: tileMajor)!;
      final tile = next.key;
      final job = next.job;
      // A job outlived by its tile's generation was built from content
      // that has since been replaced; running it would paint — and
      // cache — what the revalidation just invalidated.
      if (!tile.cancellation.isCancelled &&
          job.generation == tile.loadGeneration) {
        switch (next.phase) {
          case RenderPhase.raster:
            if (!_rasterizeJob(tile, job, stopwatch)) {
              // Recording ran out of tick. The job keeps its layer
              // cursor, the slices recorded so far and its raster
              // handles, which layers still to come may draw — so it
              // must not be disposed here. Requeued for the same reason
              // as a symbols job below; a newer raster for this tile
              // supersedes it, slices and all.
              _renderQueue.enqueueRaster(tile, job.priority, job,
                  resumed: true);
              processed++;
              continue;
            }
          case RenderPhase.symbols:
            final outcome = _symbolsJob(tile, job, stopwatch);
            if (outcome == _SymbolsOutcome.parked) {
              // Waiting for glyphs; [_parkForGlyphs] owns the job now.
              processed++;
              continue;
            }
            if (outcome == _SymbolsOutcome.outOfTick) {
              // Shaping ran out of tick. The job keeps its cursor and
              // its already-extracted candidates (and, drawing labels
              // into the tile, its recorded geometry, which therefore
              // must not be disposed here); requeueing rather than
              // looping here is what lets a raster for another tile —
              // or a newer one for this tile, which supersedes it —
              // take its turn first.
              assert(
                  job.rasters.isEmpty &&
                      job.descendantRasters.isEmpty &&
                      job.neighbourRasters.isEmpty,
                  'a requeued symbols job must own no raster handles: the '
                  'pump skips dispose() for it');
              _renderQueue.enqueueSymbols(tile, job.priority, job,
                  resumed: true);
              processed++;
              continue;
            }
        }
        processed++;
      }
      job.dispose();
    }
    if (_reshape != null &&
        (processed == 0 || stopwatch.elapsedMicroseconds < _pumpBudget)) {
      _reshapeLabels(stopwatch);
    }
    if (_renderQueue.isEmpty && _reshape == null) _renderTicker.stop();
    developer.Timeline.finishSync();
  }

  /// One slice of a tile's raster phase: record its geometry layers for
  /// as long as this tick allows (see [TileRasterizer.recordSlice]).
  /// Returns whether the phase finished — the caller requeues the job
  /// if not. Nothing is published before the last slice, so a tile
  /// never shows half its layers: until then it counts as loading, and
  /// what covered it before (the previous level, or its own previous
  /// image) keeps covering it.
  bool _rasterizeJob(_DisplayTile tile, _RenderJob job, Stopwatch tick) {
    developer.Timeline.startSync('VT rasterize');
    final styleZoom = _styleZoomOf(tile.key.z.toDouble());
    final data = DisplayTileData(
        displayKey: tile.key,
        sources: job.sources,
        rasters: job.rasters,
        descendantSources: job.descendantSources,
        descendantRasters: job.descendantRasters,
        featureStates: _featureStates,
        neighbourRasters: job.neighbourRasters,
        demEncodings: _demEncodings);
    // A theme change rebuilds the stores, which empties this queue, and
    // a sprites change retires every queued job (see [_refreshTiles]):
    // the pixel ratio is the one input that can change under a job
    // between its slices.
    if (job.recordedPixelRatio != _devicePixelRatio) {
      job.resetRecording();
      job.recordedPixelRatio = _devicePixelRatio;
    }
    // Up to the cut into the tile's image, from there on into its over
    // image (see [_overCut]); one tick may record across the cut.
    final layerCount = widget.theme.layers.length;
    final cut = _overCut;
    while (true) {
      final over = job.layerCursor >= cut;
      final slice = TileRasterizer.recordSlice(
        theme: widget.theme,
        data: data,
        styleZoom: styleZoom,
        devicePixelRatio: _devicePixelRatio,
        patterns: _patternResolver,
        from: job.layerCursor,
        end: over ? layerCount : cut,
        outOfBudget: () => tick.elapsedMicroseconds >= _pumpBudget,
        flatExtrusions: !_perspectiveExtrusions,
      );
      if (slice.picture case final picture?) {
        (over ? job.overParts : job.geometryParts).add(picture);
      }
      job.layerCursor = slice.next;
      if (slice.next >= layerCount) break;
      if (slice.next < cut || tick.elapsedMicroseconds >= _pumpBudget) {
        developer.Timeline.finishSync();
        return false;
      }
    }
    final geometry = TileRasterizer.compose([...job.geometryParts]);
    job.geometryParts.clear();
    final overGeometry = TileRasterizer.compose([...job.overParts]);
    job.overParts.clear();

    final symbolsFollow = !job.keepSymbols && _symbolsFollow(tile, job.sources);
    if (symbolsFollow && _tileLabels) {
      // Never split: tile labels draw the buildings flat (see
      // [_perspectiveFor]).
      overGeometry?.dispose();
      // The labels go into the same image, so nothing is published
      // until they are drawn: the geometry is only recorded here, and
      // the symbol phase rasterizes it together with them — one
      // snapshot per tile. Meanwhile the tile counts as loading, so the
      // previous level (labels included) keeps covering it.
      developer.Timeline.finishSync();
      _renderQueue.enqueueSymbols(
          tile,
          job.priority,
          _RenderJob(
            sources: job.sources,
            rasters: const {},
            provisional: job.provisional,
            priority: job.priority,
            fadeIn: job.fadeIn,
            complete: job.complete,
            generation: job.generation,
            stateVersion: job.stateVersion,
            geometry: geometry,
          )..recordedPixelRatio = job.recordedPixelRatio);
      return true;
    }
    final image = geometry == null
        ? null
        : TileRasterizer.toImage(geometry, _devicePixelRatio);
    final over = overGeometry == null
        ? null
        : TileRasterizer.toImage(overGeometry, _devicePixelRatio);
    developer.Timeline.finishSync();

    tile.setImage(
      image: image,
      over: over,
      provisional: job.provisional,
      // With fades disabled no ticker runs to release an underlay, so
      // never create one — the swap is instant either way.
      fadeIn: job.fadeIn && widget.tileFadeDuration > Duration.zero,
      symbolsPending: symbolsFollow,
    );
    tile.heatmap = _layoutHeatmap(data, styleZoom);
    tile.extrusions = _layoutExtrusions(data, styleZoom);
    _extrusionGeneration++;
    tile.labelHits = const [];
    tile.labelFonts = null;
    tile.sources = widget.controller == null ? null : job.sources;
    if (job.keepSymbols) {
      // Drawn again for a feature-state change, which a symbol layout
      // cannot read: the published labels stand, and so does the
      // placement over them — nothing for the label pass to redo. They
      // are the layouter's whole list only while the tile is current: a
      // retained tile's were cut to what was drawn.
      if (identical(_tiles[tile.key], tile)) {
        _cacheResult(tile, job, tile.symbols);
      }
      _repaint.trigger();
      return true;
    }
    if (symbolsFollow) {
      // The symbol phase reuses the prepared sources; the raster
      // handles are not carried over — they die with this job.
      _renderQueue.enqueueSymbols(
          tile,
          job.priority,
          _RenderJob(
            sources: job.sources,
            rasters: const {},
            provisional: job.provisional,
            priority: job.priority,
            fadeIn: job.fadeIn,
            complete: job.complete,
            generation: job.generation,
            stateVersion: job.stateVersion,
          )..recordedPixelRatio = job.recordedPixelRatio);
    } else {
      // Still a publish: a tile that finishes with no labels at all is
      // what releases the retained level's labels over it into their
      // fade-out.
      _setTileSymbols(tile, const [], provisional: job.provisional);
      // Drawing labels into tiles, this one has none to query.
      _cacheResult(tile, job, const [],
          labelHits: _tileLabels ? const [] : null);
    }
    _labelCandidatesChanged();
    _repaint.trigger();
    _ensureFadeTicker();
    // A publish can be what completes the current level (with fades
    // disabled nothing else would notice), and the pump runs outside
    // the grid update, so the level is complete enough to judge.
    _releaseRetainedIfReady(DateTime.now());
    return true;
  }

  /// One slice of a tile's symbol phase: extract the candidates (once),
  /// then shape their text for as long as this tick allows. Returns
  /// whether the phase finished — the caller requeues the job if not.
  ///
  /// The tile publishes nothing until the whole batch is shaped. That
  /// is the point: the label pass shapes on a text-cache miss, so
  /// handing it a half-shaped tile would just move the remaining cost
  /// into paint, which has no budget. Until then [_DisplayTile.symbolsPending]
  /// stays set, which is what keeps the previous level's labels
  /// covering the tile — the same mechanism that already covers the
  /// gap between a tile's raster and its symbols.
  ///
  /// With [LabelMode.tile] the finished phase publishes the tile's
  /// image instead, geometry and labels together (see
  /// [_rasterizeWithLabels]); a tile in that mode shows nothing of its
  /// own until then.
  _SymbolsOutcome _symbolsJob(
      _DisplayTile tile, _RenderJob job, Stopwatch tick) {
    developer.Timeline.startSync('VT symbols');
    final styleZoom = _styleZoomOf(tile.key.z.toDouble());
    var symbols = job.symbols;
    final shapedBefore = symbols != null && job.shapeCursor >= symbols.length;
    if (symbols == null) {
      // Extraction is cheap next to shaping (sub-ms against several ms
      // on a dense tile), so it runs whole rather than in slices.
      final data = DisplayTileData(
          displayKey: tile.key, sources: job.sources, rasters: const {});
      // Drawn into the tile, the labels are gated at the tile's own
      // zoom (`LabelPainter.paintTile`), so only those layers are laid
      // out and shaped.
      symbols = job.symbols = SymbolLayouter.layout(
          theme: widget.theme,
          data: data,
          styleZoom: styleZoom,
          bandStart: _bandStart,
          exact: _tileLabels);
    }
    if (!job.glyphsSettled) {
      // Shaping waits for the glyph ranges the labels need, so they
      // appear in the style's fonts rather than switch to them.
      final wait = _labelPainter.glyphsPending(symbols, styleZoom);
      if (wait != null) {
        developer.Timeline.finishSync();
        _parkForGlyphs(tile, job, wait);
        return _SymbolsOutcome.parked;
      }
      job.glyphsSettled = true;
    }
    job.shapeCursor = _labelPainter.prewarm(
      symbols,
      styleZoom,
      from: job.shapeCursor,
      outOfBudget: () => tick.elapsedMicroseconds >= _pumpBudget,
    );
    developer.Timeline.finishSync();
    if (job.shapeCursor < symbols.length) return _SymbolsOutcome.outOfTick;
    // Drawing labels into the tile, what is left — placing and drawing
    // every label, then the snapshot — is one more unit of work, and
    // the largest. A tick whose budget the extraction or the shaping
    // just used up leaves it to the next one, which starts with it.
    if (_tileLabels &&
        !shapedBefore &&
        tick.elapsedMicroseconds >= _pumpBudget) {
      return _SymbolsOutcome.outOfTick;
    }

    if (_tileLabels) {
      // The tile's first publish: its geometry and labels in one image,
      // and no placement candidates — nothing is left for the
      // per-frame pass.
      // Recorded only for a controller to query: a layer without one pays
      // nothing for it.
      final labelHits = widget.controller == null ? null : <LabelHit>[];
      tile.setImage(
        image: _rasterizeWithLabels(job, symbols, styleZoom, labelHits),
        // Tile labels draw the buildings flat: nothing goes over them.
        over: null,
        provisional: job.provisional,
        fadeIn: job.fadeIn && widget.tileFadeDuration > Duration.zero,
        symbolsPending: false,
      );
      tile.heatmap = _layoutHeatmap(
          DisplayTileData(displayKey: tile.key, sources: job.sources),
          styleZoom);
      tile.extrusions = const [];
      tile.labelHits = labelHits ?? const [];
      // Only the web's fonts change under a drawn tile (see
      // [_fontsChanged]).
      tile.labelFonts = kIsWeb && _labelPainter.shapedByPlatform(symbols)
          ? _fontChanges
          : null;
      tile.sources = widget.controller == null ? null : job.sources;
      _setTileSymbols(tile, const [], provisional: job.provisional);
      _cacheResult(tile, job, const [], labelHits: labelHits);
    } else {
      _setTileSymbols(tile, symbols, provisional: job.provisional);
      _cacheResult(tile, job, symbols);
      _labelPainter.mirror(symbols);
    }
    _labelCandidatesChanged();
    _repaint.trigger();
    _ensureFadeTicker();
    // Same as [_rasterizeJob]: a symbol publish can be the last thing
    // the current level was waiting on.
    _releaseRetainedIfReady(DateTime.now());
    return _SymbolsOutcome.done;
  }

  /// Symbols jobs waiting for glyph ranges, out of the queue meanwhile —
  /// at most one per tile, since a raster accepted for the tile drops
  /// its parked job just as it drops a queued one.
  final _parkedJobs = <_DisplayTile, _RenderJob>{};

  /// How long a tile's labels wait for their glyph ranges at most. A
  /// range normally arrives in a fraction of a second, or fails at once
  /// offline; a request hanging on a bad connection would otherwise
  /// keep the tile's labels off the map for as long as it hangs. Past
  /// this they are shaped by the platform, in the system font, and
  /// switch to the style's once the range does arrive.
  static const _glyphWaitLimit = Duration(seconds: 5);

  /// Takes [job] out of the pump until [wait] — its glyph ranges
  /// loading — completes or [_glyphWaitLimit] passes, then queues it
  /// again where it left off; unless its tile has moved on in the
  /// meantime (disposed, reloaded, re-rendered — a raster accepted for
  /// the tile drops the parked job at once), in which case it is dropped
  /// like any superseded job.
  void _parkForGlyphs(_DisplayTile tile, _RenderJob job, Future<void> wait) {
    final previous = _parkedJobs[tile];
    if (previous != null && !identical(previous, job)) previous.dispose();
    _parkedJobs[tile] = job;
    var gaveUp = false;
    // Ranges that arrive after the job gave up on them: the label pass
    // shapes such text again from the glyphs on its next lookup, so one
    // repaint shows the switch rather than leaving it to the next
    // camera move. (`LabelMode.tile` keeps the labels it baked.)
    unawaited(wait.then((_) {
      if (gaveUp && mounted) _repaint.trigger();
    }));
    unawaited(wait.timeout(_glyphWaitLimit, onTimeout: () {
      gaveUp = true;
    }).then((_) {
      // Dropped with the tiles, or superseded by a newer raster.
      if (!identical(_parkedJobs[tile], job)) return;
      _parkedJobs.remove(tile);
      if (!mounted ||
          tile.cancellation.isCancelled ||
          job.generation != tile.loadGeneration ||
          _renderQueue.pendingRaster(tile) != null ||
          _renderQueue.pendingSymbols(tile) != null) {
        job.dispose();
        return;
      }
      job.glyphsSettled = true;
      _renderQueue.enqueueSymbols(tile, job.priority, job, resumed: true);
      if (_foregrounded && !_renderTicker.isActive) _renderTicker.start();
    }));
  }

  void _dropParkedJobs() {
    for (final job in _parkedJobs.values) {
      job.dispose();
    }
    _parkedJobs.clear();
  }

  /// [LabelMode.tile]'s tile image: the geometry the raster phase
  /// recorded, with [symbols] placed and drawn over it in tile space,
  /// rasterized in one snapshot. Null when neither draws anything.
  ///
  /// A `toImageSync` like the geometry-only path, so it is covered by
  /// the same backgrounding workaround: it only runs inside the render
  /// pump, which the lifecycle gate parks, and the glyph-atlas pages
  /// it may add to are discarded with the rest on the way back in.
  ///
  /// The drawn labels' hit shapes are added to [labelHits], when given,
  /// for rendered-feature queries.
  ui.Image? _rasterizeWithLabels(_RenderJob job, List<SymbolInstance> symbols,
      double styleZoom, List<LabelHit>? labelHits) {
    developer.Timeline.startSync('VT rasterize with labels');
    try {
      // The ratio the geometry was recorded at, which the screen may
      // have left since: the clip, the label scale and the image size
      // have to match the picture.
      final dpr = job.recordedPixelRatio ?? _devicePixelRatio;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final geometry = job.geometry;
      if (geometry != null) canvas.drawPicture(geometry);
      final pixelSize = TileRasterizer.pixelSizeFor(dpr).toDouble();
      canvas.clipRect(Rect.fromLTWH(0, 0, pixelSize, pixelSize));
      final scale = TileRasterizer.pixelScaleFor(dpr);
      canvas.scale(scale);
      _labelPainter.rasterizeGlyphs = _foregrounded;
      final drawn = _labelPainter.paintTile(
        canvas: canvas,
        symbols: symbols,
        styleZoom: styleZoom,
        sprites: widget.sprites,
        devicePixelRatio: scale,
        hits: labelHits,
      );
      final picture = recorder.endRecording();
      if (geometry == null && drawn.isEmpty) {
        picture.dispose();
        return null;
      }
      return TileRasterizer.toImage(picture, dpr);
    } finally {
      developer.Timeline.finishSync();
    }
  }

  /// Stores a finished tile in the result cache — final, fully sourced
  /// results only, so a cache hit can never mask a pending retry.
  ///
  /// [symbols] is the layouter's canonical output in its canonical
  /// order, which the collision and draw-order tiebreaks of every
  /// future session inherit through the shared entry.
  ///
  /// A tile drawn with feature state is not cached either: the cache is
  /// shared by every layer over the style, and state belongs to one
  /// layer's controller.
  void _cacheResult(
      _DisplayTile tile, _RenderJob job, List<SymbolInstance> symbols,
      {List<LabelHit>? labelHits}) {
    if (job.provisional || !job.complete || job.fromCache) return;
    // Judged against the state now; a change since the job began may
    // have left a recording of the state before it, so that is not
    // cached either.
    if (job.stateVersion != (_featureStates?.version ?? 0) ||
        _drewFeatureState(tile.key, job.sources)) {
      return;
    }
    // An image rasterized at a pixel ratio the screen has since left
    // would be stored under the new ratio's signature.
    if (job.recordedPixelRatio case final dpr? when dpr != _devicePixelRatio) {
      return;
    }
    _resultCache?.put(
      tile.key,
      image: tile.image?.clone(),
      over: tile.over?.clone(),
      symbols: symbols,
      heatmap: tile.heatmap ?? const [],
      extrusions: tile.extrusions ?? const [],
      renderedWith: tile.renderedWith ?? const {},
      labelHits: labelHits,
      labelFonts: _tileLabels ? tile.labelFonts : null,
    );
  }

  /// The heatmap points of a tile whose image is being published —
  /// nothing, and no work, for the styles without a heatmap layer. Null
  /// when the tile has none of its heatmap sources yet (a zoom-out's
  /// provisional cover, drawn from descendants): the retained level's
  /// points must keep counting there, which an empty list would stop.
  List<HeatmapPoints>? _layoutHeatmap(DisplayTileData data, double styleZoom) {
    if (!HeatmapLayouter.any(widget.theme)) return const [];
    if (!HeatmapLayouter.hasSource(widget.theme, data)) return null;
    return HeatmapLayouter.layout(
        theme: widget.theme,
        data: data,
        styleZoom: styleZoom,
        bandStart: _bandStart);
  }

  /// The 3D buildings of a tile whose image is being published — none
  /// for a style without extrusion layers, and none in
  /// [LabelMode.tile], which draws them flat. Null when the tile has
  /// none of their sources yet, like [_layoutHeatmap].
  List<ExtrusionLayout>? _layoutExtrusions(
      DisplayTileData data, double styleZoom) {
    if (!_perspectiveExtrusions) return const [];
    return ExtrusionLayouter.layout(
        layers: _extrusionLayers,
        data: data,
        styleZoom: styleZoom,
        bandStart: _bandStart);
  }

  /// The buildings on offer to the extrusion painter: every finished
  /// current tile's, each data tile's once — display tiles over the same
  /// data tile share its layouts — then, where those draw nothing from
  /// the same place, a current tile's drawn from an ancestor while its
  /// own data loads, and, while a zoom crossing is in flight, the
  /// retained level's. Data tiles of one level are shared across display
  /// levels up to the source's deepest, so for most crossings that is no
  /// building at all; past a source's deepest level the two levels hold
  /// the same buildings, and drawing both would draw them twice. An
  /// ancestor's copy of a building another tile draws from its own data
  /// is the same building again. Only the retained level nearest the
  /// current one takes part, as for [_heatmapTiles].
  ///
  /// Each data tile's buildings are offered once per layer and zoom,
  /// whichever display tiles hold them: two of them can hold different
  /// layouts of the same buildings — a cached result laid out under an
  /// earlier reading of the style or an earlier feature state, a data
  /// tile decoded again — and the painter would draw both.
  Iterable<ExtrusionTile> _extrusionLayouts() {
    final layers = _extrusionLayers;
    final finished = <(String, TileKey, int?), ExtrusionLayout>{};
    void choose(
        Map<(String, TileKey, int?), ExtrusionLayout> into, _DisplayTile tile) {
      for (final layout in tile.extrusions ?? const <ExtrusionLayout>[]) {
        final key = (layout.layer.id, layout.tile, layout.zoom);
        final held = into[key];
        if (held == null || _preferLayout(layout, held, layers)) {
          into[key] = layout;
        }
      }
    }

    final provisional = <(String, TileKey, int?), ExtrusionLayout>{};
    for (final tile in _tiles.values) {
      choose(tile.isProvisional ? provisional : finished, tile);
    }
    final out = <ExtrusionTile>[
      for (final layout in finished.values)
        (layout: layout, skip: null, side: 1),
    ];
    // Per layer id, the data tiles drawn so far.
    final drawn = <String, Set<TileKey>>{};
    for (final layout in finished.values) {
      (drawn[layout.layer.id] ??= {}).add(layout.tile);
    }
    final offered = <ExtrusionTile>[];
    void offer(Iterable<ExtrusionLayout> layouts) {
      offered.clear();
      for (final layout in layouts) {
        final tile = _uncoveredLayout(
            layout, drawn[layout.layer.id] ?? const <TileKey>{});
        if (tile != null) offered.add(tile);
      }
      out.addAll(offered);
      // What is offered now counts as drawn for the next round: a
      // retained tile under it is drawn already.
      for (final tile in offered) {
        (drawn[tile.layout.layer.id] ??= {}).add(tile.layout.tile);
      }
    }

    offer(provisional.values);
    final level = _currentZoom;
    if (_retained.isEmpty || level == null) return out;
    final nearest = _nearestRetainedLevel(level);
    final retained = <(String, TileKey, int?), ExtrusionLayout>{};
    for (final tile in _retained.values) {
      if (tile.key.z == nearest) choose(retained, tile);
    }
    offer(retained.values);
    return out;
  }

  /// [layout] as offered under the data tiles [drawn] already draws: not
  /// at all when one of them is its own data tile or an ancestor of it;
  /// with a skip mask where its descendants up to three levels deeper
  /// are drawn; whole otherwise.
  static ExtrusionTile? _uncoveredLayout(
      ExtrusionLayout layout, Set<TileKey> drawn) {
    final key = layout.tile;
    if (drawn.contains(key)) return null;
    int? depth;
    for (final other in drawn) {
      final shift = other.z - key.z;
      if (shift < 0 &&
          other.x == key.x >> -shift &&
          other.y == key.y >> -shift) {
        return null;
      }
      if (shift > 0 &&
          shift <= 3 &&
          other.x >> shift == key.x &&
          other.y >> shift == key.y) {
        depth = shift;
      }
    }
    if (depth == null) return (layout: layout, skip: null, side: 1);
    final mask = _uncovered(key, depth, drawn.contains);
    if (mask == null) return null;
    return (layout: layout, skip: mask.skip, side: mask.side);
  }

  /// The retained level nearest [level] — the deeper of two as near.
  int? _nearestRetainedLevel(int level) {
    int? nearest;
    for (final key in _retained.keys) {
      final d = (key.z - level).abs();
      if (nearest == null ||
          d < (nearest - level).abs() ||
          (d == (nearest - level).abs() && key.z > nearest)) {
        nearest = key.z;
      }
    }
    return nearest;
  }

  /// What of [key]'s tile shows past the tiles [shift] levels deeper —
  /// or, at a shift of 0 or less, the one over it — that [covers] says
  /// are drawn: null when they cover it whole; otherwise a `side × side`
  /// grid over it marking the covered cells, a null mask when none is.
  static ({Uint8List? skip, int side})? _uncovered(
      TileKey key, int shift, bool Function(TileKey key) covers) {
    if (shift <= 0) {
      return covers(TileKey(key.z + shift, key.x >> -shift, key.y >> -shift))
          ? null
          : (skip: null, side: 1);
    }
    final side = 1 << shift;
    final skip = Uint8List(side * side);
    var covered = 0;
    for (var dy = 0; dy < side; dy++) {
      for (var dx = 0; dx < side; dx++) {
        if (covers(TileKey(
            key.z + shift, (key.x << shift) + dx, (key.y << shift) + dy))) {
          skip[dy * side + dx] = 1;
          covered++;
        }
      }
    }
    if (covered == side * side) return null;
    return covered == 0 ? (skip: null, side: 1) : (skip: skip, side: side);
  }

  /// Whether [a] is the layout to offer over [b], of the same buildings:
  /// laid out under the newer feature state, then under the current
  /// theme's layer objects — a fixed choice, so the painter is offered
  /// the same instance frame after frame.
  static bool _preferLayout(
      ExtrusionLayout a, ExtrusionLayout b, List<FillThemeLayer> layers) {
    if (a.stateVersion != b.stateVersion) {
      return a.stateVersion > b.stateVersion;
    }
    return layers.any((layer) => identical(layer, a.layer)) &&
        !layers.any((layer) => identical(layer, b.layer));
  }

  /// The tiles offering points to a heatmap density pass: every current tile that has its points, and — while
  /// a zoom crossing is in flight — the retained level's, but only
  /// where no current tile has points yet. Both levels hold the same
  /// points, so letting both count would double the density wherever
  /// they overlap. For the same reason only one retained level takes
  /// part, the one nearest the current level, when a fast zoom has left
  /// several.
  Iterable<HeatmapTile> _heatmapTiles() sync* {
    for (final tile in _tiles.values) {
      final heatmap = tile.heatmap;
      if (heatmap != null) {
        yield (key: tile.key, heatmap: heatmap, skip: null);
      }
    }
    final level = _currentZoom;
    if (_retained.isEmpty || level == null) return;
    final nearest = _nearestRetainedLevel(level);
    bool covers(TileKey key) => _tiles[key]?.heatmap != null;
    for (final tile in _retained.values) {
      final heatmap = tile.heatmap;
      final key = tile.key;
      if (heatmap == null || key.z != nearest) continue;
      // A zoom-out: one current tile lies over this one, whole. A
      // zoom-in: the current tiles over this one cut it into a
      // side × side grid; past three levels at once there is no
      // fallback, the arriving tiles cover what they can.
      final shift = level - key.z;
      if (shift > 3) continue;
      final mask = _uncovered(key, shift, covers);
      if (mask != null) yield (key: key, heatmap: heatmap, skip: mask.skip);
    }
  }

  // -------------------------------------------------------------------
  // Rendered-feature queries and feature state — what a
  // [VectorTileLayerController] asks of the layer it is attached to.

  /// The camera the next paint draws with — what a query's screen
  /// pixels are mapped through. Null before the first build.
  MapCamera? _camera;

  /// The feature state tiles and labels are drawn with: the
  /// controller's, or none.
  FeatureStates? get _featureStates => widget.controller?.featureStates;

  void _attach(VectorTileLayerController? controller) {
    controller?.attach(this);
    _labelPainter.featureStates = controller?.featureStates;
  }

  /// The `(source, source layer)` pairs drawn into the tile images by a
  /// layer that reads `feature-state`: state anywhere else changes no
  /// image. Symbol layers count only while labels are drawn into the
  /// tiles — in screen space they follow state every frame. Memoized
  /// per theme and label mode.
  Set<(String, String)> get _stateSourceLayers {
    final tileLabels = _tileLabels;
    if (!identical(_stateSourceLayersTheme, widget.theme) ||
        _stateSourceLayersTileLabels != tileLabels) {
      _stateSourceLayersTheme = widget.theme;
      _stateSourceLayersTileLabels = tileLabels;
      _stateSourceLayersMemo = {
        for (final layer in widget.theme.layers)
          if (layer.readsFeatureState &&
              (tileLabels || layer is! SymbolThemeLayer) &&
              layer.source != null &&
              layer.sourceLayer != null)
            (layer.source!, layer.sourceLayer!),
      };
    }
    return _stateSourceLayersMemo;
  }

  Theme? _stateSourceLayersTheme;
  bool? _stateSourceLayersTileLabels;
  Set<(String, String)> _stateSourceLayersMemo = const {};

  /// Fetches the decoded data behind [tile], whose image came from the
  /// finished-tile cache without it — with a controller attached a live
  /// tile keeps the data it is drawn from, to answer queries and state
  /// changes even after the decoded-tile cache let it go. Data already
  /// in memory is taken at once; the rest is loaded at the lowest
  /// priority.
  void _adoptSources(_DisplayTile tile) {
    final offset = widget.tileOffset.zoomOffset;
    final sources = <String, PreparedTile>{};
    final pending = <String, Future<PreparedTile?>>{};
    _stores.forEach((id, store) {
      final dataKey = store.dataKeyFor(tile.key, offset);
      if (dataKey == null) return;
      final data = store.peek(dataKey);
      if (data != null) {
        sources[id] = data;
      } else {
        pending[id] = store.obtain(dataKey,
            priority: _adoptPriority, cancellation: tile.cancellation);
      }
    });
    tile.sources = sources;
    for (final entry in pending.entries) {
      unawaited(entry.value.then((data) {
        // A render since then brought the tile its own sources.
        if (data != null && identical(tile.sources, sources)) {
          sources[entry.key] = data;
        }
      }));
    }
  }

  /// Behind every load a tile needs to show anything.
  static const _adoptPriority = 1 << 30;

  /// Whether display tile [displayKey] may draw a feature whose state is
  /// set, judged from the decoded tiles in memory — a source whose tile
  /// is not counts as yes, since it cannot be checked. A finished result
  /// cached without state cannot stand in for such a tile.
  bool _mayDrawFeatureState(TileKey displayKey) {
    final states = _featureStates;
    if (states == null || states.isEmpty) return false;
    for (final (source, sourceLayer) in _stateSourceLayers) {
      final ids = states.sourceLayer(source, sourceLayer);
      final store = _stores[source];
      if (ids == null || store == null) continue;
      final dataKey =
          store.dataKeyFor(displayKey, widget.tileOffset.zoomOffset);
      if (dataKey == null) continue;
      final data = store.peek(dataKey);
      if (data == null ||
          FeatureQuery.drawsAny(displayKey, data, sourceLayer, ids.keys,
              slackPx: _stateSlackPx(displayKey, source, sourceLayer))) {
        return true;
      }
    }
    return false;
  }

  /// How much further than the cull buffer [FeatureQuery.drawsAny] has
  /// to look around [displayKey] for features of [source]'s
  /// [sourceLayer]: as far as a layer reading their state translates
  /// them at the tile's style zoom.
  double _stateSlackPx(TileKey displayKey, String source, String sourceLayer) =>
      FeatureQuery.stateSlackPx(widget.theme, source, sourceLayer,
          _styleZoomOf(displayKey.z.toDouble()));

  /// Whether a tile drawn from [sources] drew a feature with state.
  bool _drewFeatureState(
      TileKey displayKey, Map<String, PreparedTile> sources) {
    final states = _featureStates;
    if (states == null || states.isEmpty) return false;
    for (final (source, sourceLayer) in _stateSourceLayers) {
      final ids = states.sourceLayer(source, sourceLayer);
      final data = sources[source];
      if (ids != null &&
          data != null &&
          FeatureQuery.drawsAny(displayKey, data, sourceLayer, ids.keys,
              slackPx: _stateSlackPx(displayKey, source, sourceLayer))) {
        return true;
      }
    }
    return false;
  }

  @override
  void featureStateChanged(String source, String sourceLayer, Set<Object> ids) {
    if (!mounted) return;
    var geometry = false;
    var labels = false;
    var buildings = false;
    final perspective = _perspectiveExtrusions;
    for (final layer in widget.theme.layers) {
      if (!layer.readsFeatureState ||
          layer.source != source ||
          layer.sourceLayer != sourceLayer) {
        continue;
      }
      if (layer is SymbolThemeLayer) {
        labels = true;
      } else if (perspective && _extrusionLayers.contains(layer)) {
        buildings = true;
      } else {
        geometry = true;
      }
    }
    // 3D buildings are not in the tile images: their layouts are redone
    // under the new state, once per data tile, and drawn next frame.
    if (buildings) _relayoutExtrusions(source, sourceLayer, ids);
    // Screen-space labels evaluate their paint every frame, against a
    // style memo the state version invalidates, so a shown label follows
    // on the next frame. Whether a label shows at all — its opacity may
    // read the state — is a placement decision: the new generation has
    // the next collision pass take it. Drawn into the tiles, labels are
    // part of the image.
    if (labels && _screenLabels) {
      _labelGeneration++;
      _repaint.trigger();
    }
    if (!geometry && !(labels && _tileLabels)) return;
    final store = _stores[source];
    if (store == null) return;
    final offset = widget.tileOffset.zoomOffset;
    PreparedTile? dataOf(_DisplayTile tile) {
      final dataKey = store.dataKeyFor(tile.key, offset);
      return tile.sources?[source] ??
          (dataKey == null ? null : store.peek(dataKey));
    }

    for (final tile in _tiles.values) {
      final data = dataOf(tile);
      if (data == null) {
        // A tile still loading is drawn with the new state when its
        // data arrives. One already showing an image whose data cannot
        // be checked — let go of by the decoded-tile cache, or still
        // being fetched after a cache hit — is drawn again, which
        // fetches it.
        if (tile.state != _TileState.loading) _renderForFeatureState(tile);
        continue;
      }
      // One that never draws the feature — most of them, at overzoom —
      // keeps its image.
      if (FeatureQuery.drawsAny(tile.key, data, sourceLayer, ids,
          slackPx: _stateSlackPx(tile.key, source, sourceLayer))) {
        _renderForFeatureState(tile);
      }
    }
    // The outgoing level still shows wherever the new one has not
    // covered it yet. Its finished tiles that draw the feature are drawn
    // again too, but only their geometry: one still loading or
    // provisional is about to go, and one whose labels live in its image
    // ([LabelMode.tile]) or whose data cannot be checked is not worth a
    // symbol phase or a speculative redraw on its way out.
    if (_tileLabels) return;
    for (final tile in _retained.values) {
      if (tile.state != _TileState.ready ||
          tile.isProvisional ||
          tile.symbolsPending ||
          tile.symbolsProvisional) {
        continue;
      }
      final data = dataOf(tile);
      if (data != null &&
          FeatureQuery.drawsAny(tile.key, data, sourceLayer, ids,
              slackPx: _stateSlackPx(tile.key, source, sourceLayer))) {
        _renderForFeatureState(tile);
      }
    }
  }

  /// Lays the 3D buildings of every current and retained tile whose data
  /// holds one of [ids] out again from that data, under the current
  /// feature state. The other tiles keep theirs: a hover changes one
  /// building, and every new layout costs the painter a sort.
  void _relayoutExtrusions(String source, String sourceLayer, Set<Object> ids) {
    final states = _featureStates;
    for (final tile in [..._tiles.values, ..._retained.values]) {
      final sources = tile.sources;
      if (tile.extrusions == null || sources == null) continue;
      final data = sources[source]?.layers[sourceLayer];
      if (data == null || !FeatureQuery.holdsAny(data, ids)) continue;
      tile.extrusions = _layoutExtrusions(
          DisplayTileData(
              displayKey: tile.key, sources: sources, featureStates: states),
          _styleZoomOf(tile.key.z.toDouble()));
    }
    _extrusionGeneration++;
    _repaint.trigger();
  }

  /// Ahead of everything queued: a state change answers a tap.
  static const _featureStateRenderPriority = -1;

  /// Draws [tile] again with the current feature state, from the
  /// decoded data it already has. Only the geometry is redone when the
  /// tile's labels are published and live outside its image: no symbol
  /// layout can read state, so they stand, and so does their placement.
  /// The swap does not fade — the change is the point.
  void _renderForFeatureState(_DisplayTile tile) {
    final keepSymbols = !_tileLabels &&
        tile.state == _TileState.ready &&
        !tile.isProvisional &&
        !tile.symbolsPending &&
        !tile.symbolsProvisional;
    final renderedWith = tile.renderedWith;
    tile.renderedWith = null; // identical sources must still re-enqueue
    tile.loadGeneration++; // drops a job recorded with the old state
    unawaited(_loadTile(tile, _featureStateRenderPriority,
        fadeIn: false, keepSymbolsWith: keepSymbols ? renderedWith : null));
  }

  @override
  List<RenderedFeature> queryRenderedFeatures(
      HitArea area, Set<String>? layerIds) {
    final camera = _camera;
    if (!mounted || camera == null) return const [];
    final states = _featureStates;
    final results = <RenderedFeature>[];
    final seen = <(String, Object)>{};
    void add(ThemeLayer layer, Object? id, Map<String, Object?> properties,
        String geometryType) {
      final source = layer.source, sourceLayer = layer.sourceLayer;
      if (source == null || sourceLayer == null) return;
      // One result per feature and layer: its id, or — without one —
      // the decoded feature itself, which every display tile cut from
      // one data tile shares.
      final key =
          id == null ? _Identity(properties) : FeatureStates.normalizeId(id);
      if (!seen.add((layer.id, key))) return;
      results.add(RenderedFeature(
        layerId: layer.id,
        source: source,
        sourceLayer: sourceLayer,
        id: id,
        properties: UnmodifiableMapView(properties),
        geometryType: geometryType,
        state: Map.unmodifiable(
            states?.lookup(source, sourceLayer, id) ?? const {}),
      ));
    }

    bool wanted(ThemeLayer layer) =>
        layerIds == null || layerIds.contains(layer.id);

    // Labels draw above every tile image, so they come first.
    if (_screenLabels) {
      for (final instance in _labelPainter.hitTestLabels(area)) {
        if (wanted(instance.layer)) {
          add(instance.layer, instance.featureId, instance.properties,
              instance.geometryType);
        }
      }
    }

    // The query in world pixels at the camera zoom — the inverse of the
    // painter's translate · rotate — then in each tile's logical pixels.
    final screenCenter = camera.nonRotatedSize.center(Offset.zero);
    final worldCenter = camera.projectAtZoom(camera.center, camera.zoom);
    final cosR = math.cos(-camera.rotationRad);
    final sinR = math.sin(-camera.rotationRad);
    final world = area.map((p) {
      final d = p - screenCenter;
      return Offset(worldCenter.dx + d.dx * cosR - d.dy * sinR,
          worldCenter.dy + d.dx * sinR + d.dy * cosR);
    });

    // 3D buildings draw over the tile images, below the labels and the
    // layers the style puts above them (see [_overCut]).
    final perspective = _perspectiveExtrusions;
    final buildings = perspective
        ? FeatureQuery.hitExtrusions(
            theme: widget.theme,
            tiles: _extrusionLayouts(),
            area: world.map((p) => p - worldCenter),
            cameraZoom: camera.zoom,
            styleZoom: _styleZoomOf(camera.zoom),
            worldCenter: worldCenter,
            latitude: camera.center.latitude,
            viewportHeight: camera.nonRotatedSize.height,
            layerIds: layerIds,
          )
        : const <GeometryHit>[];
    const tileSquare = Rect.fromLTWH(
        0, 0, TileRasterizer.logicalTileSize, TileRasterizer.logicalTileSize);
    final offset = widget.tileOffset.zoomOffset;
    final tileLabels = <(int, int, SymbolInstance)>[];
    final geometry = <(int, int, GeometryHit)>[];
    for (final tile in _tiles.values) {
      final rect = displayTileRect(tile.key, camera.zoom);
      if (!rect.inflate(1).overlaps(world.bounds.inflate(1))) continue;
      final scale = TileRasterizer.logicalTileSize / rect.width;
      final local =
          world.map((p) => (p - rect.topLeft) * scale).clipTo(tileSquare);
      if (local == null) continue;
      for (final hit in tile.labelHits) {
        if (wanted(hit.instance.layer) && hit.hits(local)) {
          tileLabels
              .add((hit.instance.layerIndex, tileLabels.length, hit.instance));
        }
      }
      // What the tile is drawn from: its own data, or — still loading —
      // the ancestor its provisional image comes from.
      final sources = <String, PreparedTile>{};
      _stores.forEach((id, store) {
        final dataKey = store.dataKeyFor(tile.key, offset);
        final data = tile.sources?[id] ??
            (dataKey == null ? null : store.peekWithAncestors(dataKey));
        if (data != null) sources[id] = data;
      });
      if (sources.isEmpty) continue;
      for (final hit in FeatureQuery.hitTile(
        theme: widget.theme,
        data: DisplayTileData(
            displayKey: tile.key, sources: sources, featureStates: states),
        styleZoom: _styleZoomOf(tile.key.z.toDouble()),
        area: local,
        layerIds: layerIds,
        perspectiveExtrusions: perspective,
      )) {
        geometry.add((hit.layerIndex, geometry.length, hit));
      }
    }
    // Topmost first: the higher style layer, then within one layer what
    // was drawn later.
    int topmostFirst((int, int, Object) a, (int, int, Object) b) =>
        a.$1 != b.$1 ? b.$1 - a.$1 : b.$2 - a.$2;
    for (final (_, _, instance) in tileLabels..sort(topmostFirst)) {
      add(instance.layer, instance.featureId, instance.properties,
          instance.geometryType);
    }
    geometry.sort(topmostFirst);
    final cut = _overCut;
    for (final (index, _, hit) in geometry) {
      if (index >= cut) {
        add(hit.layer, hit.feature.id, hit.feature.properties,
            hit.feature.geometryType);
      }
    }
    for (final hit in buildings) {
      add(hit.layer, hit.feature.id, hit.feature.properties,
          hit.feature.geometryType);
    }
    for (final (index, _, hit) in geometry) {
      if (index < cut) {
        add(hit.layer, hit.feature.id, hit.feature.properties,
            hit.feature.geometryType);
      }
    }
    return results;
  }

  /// Drops parked fade-out fallbacks whose fade window has passed — any
  /// key still fading from them started no later than the moment its
  /// tile was disposed. Returns whether any are left, so the fade
  /// ticker knows to keep going.
  bool _expireGhostLabels(DateTime now) {
    _ghostLabels.removeWhere((ghosts) {
      if (fadeProgressOf(ghosts.since, now, widget.labelFadeDuration) < 1) {
        return false;
      }
      _labelIds.release(ghosts.key, ghosts.ids);
      return true;
    });
    return _ghostLabels.isNotEmpty;
  }

  void _ensureFadeTicker() {
    final anyFades = widget.tileFadeDuration > Duration.zero ||
        widget.labelFadeDuration > Duration.zero;
    if (!_fading && anyFades) {
      _fading = true;
      if (!_fadeTicker.isActive) _fadeTicker.start();
    }
  }

  void _onFadeTick(Duration _) {
    final now = DateTime.now();
    // Readiness can complete on a fade tick (the last tile's fade-in
    // finishing is exactly such a tick), and after the gesture there is
    // no rebuild left to prune on. Before the ghost expiry: releasing
    // parks ghost labels, which must count as still fading below.
    _releaseRetainedIfReady(now);
    var anyFading = _expireGhostLabels(now);
    for (final tile in _tiles.values) {
      if (tile.fadeProgress(now, widget.tileFadeDuration) < 1) {
        anyFading = true;
      } else {
        tile.disposeUnderlay(); // fully opaque — the underlay is covered
      }
    }
    // Label fades advance inside the label pass; the painter reports
    // whether the last painted frame left any mid-flight. A frame that
    // replayed a frozen placement over changed input (a camera move or
    // candidate churn the throttle has not placed yet) also owes a pass
    // — without one more frame, a decision taken mid-gesture would stand
    // for good once the gesture stops producing frames. An unchanged
    // replay owes nothing, which is what lets the ticker stop.
    anyFading |= _labelPainter.hasActiveFades || _labelPainter.placementPending;
    _repaint.trigger();
    if (!anyFading) {
      _fading = false;
      _fadeTicker.stop();
    }
  }

  /// Restarts the fade ticker from inside a paint. Label fades are
  /// driven by per-frame placement, so one can begin on any painted
  /// frame — the last frame of a gesture, say — without any publish
  /// having primed the ticker. Deferred to after this frame: a paint
  /// callback must not start tickers.
  void _requestFadeFrames() {
    if (_fading || !mounted) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ensureFadeTicker();
    });
  }

  double get _devicePixelRatio =>
      MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    _camera = camera;
    _updateLabelCamera(camera);
    // Sized before the grid update: that is what triggers the loads
    // that consult the result cache.
    _viewportSize = camera.nonRotatedSize;
    _updateGrid(camera);
    return CustomPaint(
      size: camera.nonRotatedSize,
      isComplex: true,
      painter: _VectorMapPainter(
        state: this,
        camera: camera,
        devicePixelRatio: _devicePixelRatio,
        repaint: _repaint,
      ),
    );
  }
}

/// How far a symbols job got in one pump turn.
enum _SymbolsOutcome {
  /// Shaped and published.
  done,

  /// Ran out of tick; requeue it with its progress.
  outOfTick,

  /// Waiting for glyph ranges, out of the queue until they arrive.
  parked,
}

class _RepaintNotifier extends ChangeNotifier {
  void trigger() => notifyListeners();
}

class _RenderJob {
  final Map<String, PreparedTile> sources;

  /// Owned raster tile handles; disposed with the job. Only the raster
  /// phase carries any — the symbol phase never needs them.
  final Map<String, RasterTile> rasters;

  /// Source id → cached descendant tiles composing a (possibly partial)
  /// provisional cover on zoom-out. Geometry only — the symbol phase
  /// never lays out from descendants. Only provisional jobs carry any.
  final Map<String, List<PreparedTile>> descendantSources;

  /// Owned descendant raster handles, disposed with the job — the
  /// zoom-out counterpart of the ancestors in [rasters].
  final Map<String, List<RasterTile>> descendantRasters;

  /// Owned handles to the DEM tiles bordering those in [rasters], for a
  /// seamless hillshade (see [DisplayTileData.neighbourRasters]);
  /// disposed with the job.
  final Map<String, List<RasterTile>> neighbourRasters;
  final bool provisional;
  final int priority;

  /// False for refreshes of already-visible content (sprite or label
  /// changes), where restarting the fade would flash the background.
  final bool fadeIn;

  /// Whether every source resolved — only complete final results may
  /// enter the shared result cache.
  final bool complete;

  /// The tile's [_DisplayTile.loadGeneration] when this job was built.
  /// The pump drops the job if the tile has moved on since — its
  /// sources predate whatever replaced them.
  final int generation;

  /// Whether this job draws a published tile again for a feature-state
  /// change: geometry only, keeping the tile's labels, which no state
  /// can move (see `_renderForFeatureState`).
  final bool keepSymbols;

  /// The feature-state version when the job began. A result finished
  /// under another one may hold the state before the change, and is not
  /// cached.
  final int stateVersion;

  /// Whether this job's content came straight out of the result cache,
  /// in which case it is already there and must not be re-put — a
  /// second `put` under the same key mints a second master image and
  /// disposes the one the display tile's clone came from.
  final bool fromCache;

  /// The symbol phase's extracted candidates, held across the ticks its
  /// shaping is spread over. Null until the phase's first slice runs
  /// (or set up front by the result-cache path, which has them already
  /// and only owes the shaping).
  List<SymbolInstance>? symbols;

  /// How far [LabelPainter.prewarm] has got through [symbols]. The
  /// batch is published only once this reaches its length.
  int shapeCursor = 0;

  /// Whether the glyph ranges [symbols] need have all loaded or failed
  /// (see [LabelPainter.glyphsPending]) — asked once, before shaping.
  bool glyphsSettled = false;

  /// [LabelMode.tile]'s symbol phase only: the tile's geometry as the
  /// raster phase recorded it, still to be rasterized together with the
  /// labels. Owned, and disposed with the job; null when the tile has
  /// no geometry to draw.
  final ui.Picture? geometry;

  /// The raster phase's progress through the theme's layers, held
  /// across the ticks its recording is spread over (see
  /// [TileRasterizer.recordSlice]): the next layer to record, and the
  /// pictures of the slices recorded so far, owned and disposed with
  /// the job.
  int layerCursor = 0;
  final List<ui.Picture> geometryParts = [];

  /// The slices recorded past [_VectorTileLayerState._overCut], for the
  /// tile's over image; owned like [geometryParts].
  final List<ui.Picture> overParts = [];

  /// The pixel ratio the recorded slices were drawn at. A later slice at
  /// a different one would not stack onto them, so the recording starts
  /// over instead. The symbol phase inherits it: [LabelMode.tile]
  /// rasterizes the recorded geometry at it, and a tile finished at a
  /// ratio the screen has left is not cached.
  double? recordedPixelRatio;

  /// Drops the slices recorded so far, for a recording that has to
  /// start over.
  void resetRecording() {
    for (final part in [...geometryParts, ...overParts]) {
      part.dispose();
    }
    geometryParts.clear();
    overParts.clear();
    layerCursor = 0;
  }

  _RenderJob({
    required this.sources,
    required this.rasters,
    required this.provisional,
    required this.priority,
    required this.fadeIn,
    required this.complete,
    required this.generation,
    this.descendantSources = const {},
    this.descendantRasters = const {},
    this.neighbourRasters = const {},
    this.fromCache = false,
    this.keepSymbols = false,
    this.stateVersion = 0,
    this.symbols,
    this.geometry,
  });

  void dispose() {
    geometry?.dispose();
    resetRecording();
    for (final raster in rasters.values) {
      raster.dispose();
    }
    for (final rasters in [
      ...descendantRasters.values,
      ...neighbourRasters.values,
    ]) {
      for (final raster in rasters) {
        raster.dispose();
      }
    }
  }
}

/// A disposed retained tile's labels, parked since [since] as fade-out
/// fallbacks — never placement candidates. [key] is the display tile
/// they were laid out for, which is what positions them.
typedef _GhostLabels = ({
  TileKey key,
  List<SymbolInstance> symbols,
  Int32List ids,
  DateTime since,
});

enum _TileState { loading, ready, empty }

class _DisplayTile {
  final TileKey key;
  final cancellation = CancellationToken();
  var state = _TileState.loading;
  ui.Image? image;

  /// The raster that was visible when [image] last changed with a fade,
  /// painted at full opacity beneath it until the fade completes — so a
  /// swap (background refresh, recovered source) cross-fades instead of
  /// dipping to the background colour.
  ui.Image? underlay;

  /// With 3D buildings only: what the style puts above its first 3D
  /// layer, drawn over the buildings (see `_overCut`). Null when that
  /// draws nothing on this tile — Liberty's boundary lines are all it
  /// has there — so most tiles have none.
  ui.Image? over;

  /// [underlay]'s counterpart for [over], under the same fade.
  ui.Image? overUnderlay;

  /// Whether the tile has rasterized imagery, below the buildings or
  /// over them.
  bool get hasImagery => image != null || over != null;
  List<SymbolInstance> symbols = const [];

  /// The tile's heatmap points, per heatmap layer — null until its
  /// image is first published (empty for a style without a heatmap).
  List<HeatmapPoints>? heatmap;

  /// The tile's 3D buildings, per extrusion layer — null until its
  /// image is first published.
  List<ExtrusionLayout>? extrusions;

  /// [LabelMode.tile] only: the labels drawn into [image], for
  /// rendered-feature queries — the per-frame pass has none to offer.
  List<LabelHit> labelHits = const [];

  /// [LabelMode.tile] on the web only: the count of font changes the
  /// labels drawn into [image] were shaped after, when the platform
  /// shaped any of them; null when it shaped none, or [image] has no
  /// labels drawn into it. See [TileResult.labelFonts].
  int? labelFonts;

  /// With a controller attached only: the decoded data [image] was drawn
  /// from — held so queries and feature-state changes can answer for
  /// the tile after the decoded-tile cache let the data go. Null without
  /// a controller, so a layer without one holds nothing beyond that
  /// cache's budget.
  Map<String, PreparedTile>? sources;

  /// The label id of each of [symbols], as `LabelIdentityIndex`
  /// assigned them — this tile holds them until it hands them back.
  Int32List labelIds = _noIds;
  static final _noIds = Int32List(0);

  /// Whether [symbols] came from a provisional (ancestor-data) layout
  /// rather than this tile's own final data. Provisional labels bridge
  /// the screen but do not count as symbol coverage for the retention
  /// rules — see `_currentStatuses`.
  var symbolsProvisional = false;

  /// A symbol-extraction job is queued for this tile: its labels are
  /// not there yet, so for retention purposes it still counts as
  /// loading even when its raster already landed.
  var symbolsPending = false;
  var isProvisional = false;
  DateTime? readyAt;

  /// The source ids baked into the last final raster, and how many
  /// retries were spent recovering the missing ones — see `_loadTile`.
  Set<String>? renderedWith;
  var retryAttempt = 0;
  Timer? _retryTimer;

  /// Bumped whenever the content behind this tile changed underneath an
  /// in-flight load (a background revalidation, a sprite refresh).
  ///
  /// A load captures already-decoded sources synchronously and then
  /// awaits the rest, so one that started before the change would
  /// publish — and cache — pre-change content, and its source-id set
  /// would equal the new load's, suppressing that one as "a retry that
  /// recovered nothing". Loads and the jobs they queue carry the
  /// generation they were built for and are dropped once it moves on.
  var loadGeneration = 0;

  _DisplayTile(this.key);

  void scheduleRetry(Duration delay, void Function() run) {
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, run);
  }

  void setImage({
    required ui.Image? image,
    required ui.Image? over,
    required bool provisional,
    required bool fadeIn,
    required bool symbolsPending,
  }) {
    final previous = this.image;
    final previousOver = this.over;
    underlay?.dispose();
    overUnderlay?.dispose();
    final fade = !provisional && fadeIn;
    if (fade && previous != null && image != null) {
      // A fading raster is replacing visible imagery: keep the old
      // pixels underneath for the duration of the fade.
      underlay = previous;
    } else {
      underlay = null;
      previous?.dispose();
    }
    // The layers over the 3D buildings fade on their own: the new ones
    // in over the old, or the old out when the new tile draws none of
    // them there.
    if (fade && previousOver != null) {
      overUnderlay = previousOver;
    } else {
      overUnderlay = null;
      previousOver?.dispose();
    }
    this.image = image;
    this.over = over;
    isProvisional = provisional;
    this.symbolsPending = symbolsPending;
    // A final tile with no image cannot be classified until its symbol
    // phase reports back — see [setSymbols].
    state = provisional
        ? _TileState.loading
        : (hasImagery
            ? _TileState.ready
            : (symbolsPending
                ? _TileState.loading
                : (symbols.isEmpty ? _TileState.empty : _TileState.ready)));
    if (!provisional) {
      readyAt = fadeIn ? DateTime.now() : null;
    }
  }

  /// Publishes [symbols] as this tile's labels, with their [labelIds].
  /// Which of them fade in — and what their arrival fades *out* — is
  /// not decided here: the label painter tracks one opacity per label
  /// id across all tiles, so a republish (provisional→final swap,
  /// refresh, retry) or a zoom crossing simply changes which instances
  /// carry each id.
  void setSymbols(
    List<SymbolInstance> symbols,
    Int32List labelIds, {
    required bool provisional,
  }) {
    this.symbols = symbols;
    this.labelIds = labelIds;
    symbolsProvisional = provisional;
    symbolsPending = false;
    if (!isProvisional && state == _TileState.loading) {
      // Deferred classification of a final, image-less tile.
      state = (!hasImagery && symbols.isEmpty)
          ? _TileState.empty
          : _TileState.ready;
    }
  }

  /// Called once the fade has finished — the underlay is fully covered.
  void disposeUnderlay() {
    underlay?.dispose();
    underlay = null;
    overUnderlay?.dispose();
    overUnderlay = null;
  }

  double fadeProgress(DateTime now, Duration duration) =>
      fadeProgressOf(readyAt, now, duration);

  void dispose() {
    _retryTimer?.cancel();
    cancellation.cancel();
    image?.dispose();
    image = null;
    underlay?.dispose();
    underlay = null;
    over?.dispose();
    over = null;
    overUnderlay?.dispose();
    overUnderlay = null;
    symbols = const [];
    heatmap = null;
    extrusions = null;
    labelHits = const [];
    labelFonts = null;
    sources = null;
    labelIds = _noIds;
    symbolsProvisional = false;
    symbolsPending = false;
  }
}

class _VectorMapPainter extends CustomPainter {
  final _VectorTileLayerState state;
  final MapCamera camera;
  final double devicePixelRatio;

  _VectorMapPainter({
    required this.state,
    required this.camera,
    required this.devicePixelRatio,
    required Listenable repaint,
  }) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    final now = DateTime.now();
    final styleZoom =
        math.max(0.0, camera.zoom + state.widget.tileOffset.zoomOffset);

    // 1. Solid background so gaps between tiles never flash white.
    final background = state.widget.theme.backgroundColor(styleZoom);
    if (background != null && background.a > 0) {
      canvas.drawRect(Offset.zero & size, Paint()..color = background);
    }

    // 2. Geometry rasters in map space. Tile rectangles are made
    // relative to the camera centre in Dart (float64) *before* they
    // reach the canvas: world pixel coordinates pass 2^24 around zoom
    // 16, and the canvas transform is float32, so absolute coordinates
    // would snap tiles onto a 2-8 px grid. That snapping is what reads
    // as the map shaking while zooming, and — because the label pass
    // below does its own float64 arithmetic — as the imagery sliding
    // out from under the labels while panning.
    final screenCenter = size.center(Offset.zero);
    final worldCenter = camera.projectAtZoom(camera.center, camera.zoom);
    canvas.save();
    canvas.translate(screenCenter.dx, screenCenter.dy);
    if (camera.rotation != 0) canvas.rotate(camera.rotationRad);

    if (state._retained.isNotEmpty) {
      final retained = state._retained.entries.toList()
        ..sort((a, b) => a.key.z.compareTo(b.key.z));
      for (final entry in retained) {
        _drawTileImage(canvas, entry.value, 1, worldCenter);
      }
    }
    for (final tile in state._tiles.values) {
      _drawTileImage(canvas, tile,
          tile.fadeProgress(now, state.widget.tileFadeDuration), worldCenter);
    }

    // 3. 3D buildings, over the geometry: they lean with the camera, so
    // they cannot be drawn into the tile images. Then what the style
    // puts above them, each tile's over image.
    if (state._perspectiveExtrusions) {
      state._extrusionPainter.paint(
        canvas,
        generation: state._extrusionGeneration,
        layouts: state._extrusionLayouts,
        layers: state._extrusionLayers,
        cameraZoom: camera.zoom,
        styleZoom: styleZoom,
        worldCenter: worldCenter,
        latitude: camera.center.latitude,
        viewport: size,
        rotation: camera.rotationRad,
        light: state.widget.theme.light,
      );
      _drawOverImages(canvas, now, worldCenter);
    }

    // 4. Heatmap layers, over all the geometry: their density spans
    // tiles, so it cannot be drawn into the tile images.
    if (HeatmapLayouter.any(state.widget.theme)) {
      state._heatmapPainter.paint(
        canvas,
        theme: state.widget.theme,
        cameraZoom: camera.zoom,
        styleZoom: styleZoom,
        worldCenter: worldCenter,
        viewport: size,
        rotation: camera.rotationRad,
        devicePixelRatio: devicePixelRatio,
        generation: state._heatmapGeneration,
        tiles: state._heatmapTiles,
      );
    }
    canvas.restore();

    // 5. Labels in screen space (upright, globally collision-checked) —
    // unless they are already in the tile images.
    if (state._screenLabels) {
      _paintLabels(canvas, size, screenCenter, worldCenter, styleZoom);
    }
  }

  /// Reused across tiles and frames — the canvas records a copy of the
  /// paint at each draw call, so mutating it between calls is safe.
  static final _tilePaint = Paint()
    ..filterQuality = FilterQuality.medium
    ..isAntiAlias = false;

  /// The tiles' over images (see [_DisplayTile.over]), in the order
  /// their geometry was drawn: retained levels, then the current one.
  /// The geometry beneath is opaque where a style has a background, so
  /// a current tile covers the retained ones under it; over images are
  /// mostly transparent, so a retained tile's is cut out wherever a
  /// current tile has faded in — the previous level's boundary lines
  /// would otherwise stay on screen beside the new ones.
  void _drawOverImages(Canvas canvas, DateTime now, Offset worldCenter) {
    final fade = state.widget.tileFadeDuration;
    if (state._retained.isNotEmpty) {
      final retained = state._retained.entries.toList()
        ..sort((a, b) => a.key.z.compareTo(b.key.z));
      for (final MapEntry(:key, value: tile) in retained) {
        if (tile.over == null) continue;
        canvas.save();
        for (final current in state._tiles.values) {
          if (current.hasImagery &&
              tilesOverlap(key, current.key) &&
              current.fadeProgress(now, fade) >= 1) {
            canvas.clipRect(
                displayTileRect(current.key, camera.zoom).shift(-worldCenter),
                clipOp: ui.ClipOp.difference,
                doAntiAlias: false);
          }
        }
        _drawTileImage(canvas, tile, 1, worldCenter, over: true);
        canvas.restore();
      }
    }
    for (final tile in state._tiles.values) {
      if (tile.over == null && tile.overUnderlay == null) continue;
      _drawTileImage(canvas, tile, tile.fadeProgress(now, fade), worldCenter,
          over: true);
    }
  }

  /// Draws [tile]'s image — or, with [over], its over image — at
  /// [opacity], over its underlay while it fades in.
  void _drawTileImage(
      Canvas canvas, _DisplayTile tile, double opacity, Offset worldCenter,
      {bool over = false}) {
    final image = over ? tile.over : tile.image;
    final underlay = over ? tile.overUnderlay : tile.underlay;
    if (image == null && underlay == null) return;
    final rect = displayTileRect(tile.key, camera.zoom).shift(-worldCenter);
    if (underlay != null && opacity < 1) {
      // The previous raster keeps covering the tile while its
      // replacement fades in — a swap never dips to the background —
      // or, replaced by nothing (an over image only), fades out.
      _paintTileImage(canvas, underlay, rect, image == null ? 1 - opacity : 1);
    }
    if (image != null && opacity > 0) {
      _paintTileImage(canvas, image, rect, opacity);
    }
  }

  void _paintTileImage(
      Canvas canvas, ui.Image image, Rect rect, double opacity) {
    _tilePaint.color = opacity < 1
        ? Color.fromRGBO(255, 255, 255, opacity)
        : const Color(0xffffffff);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      rect,
      _tilePaint,
    );
  }

  void _paintLabels(
    Canvas canvas,
    Size size,
    Offset screenCenter,
    Offset worldCenter,
    double styleZoom,
  ) {
    final rotation = camera.rotationRad;
    final cosR = math.cos(rotation);
    final sinR = math.sin(rotation);
    final now = DateTime.now();
    final placed = <PlacedSymbol>[];
    final cohorts = <LabelCohortInput>[];

    // Takes the key and the list rather than a tile: labels fading out
    // can outlive the tile they were laid out for. Ghost-only symbols
    // never compete for placement — they are fallback drawables for
    // keys mid-fade-out, nothing more.
    void addSymbols(
      TileKey key,
      List<SymbolInstance> symbols,
      Int32List ids, {
      bool ghostOnly = false,
      bool retained = false,
    }) {
      if (symbols.isEmpty) return;
      final rect = displayTileRect(key, camera.zoom);
      final tileScale = rect.width / TileRasterizer.logicalTileSize;
      final d = rect.topLeft - worldCenter;
      final transform = TileTransform(
        origin: Offset(
          screenCenter.dx + d.dx * cosR - d.dy * sinR,
          screenCenter.dy + d.dx * sinR + d.dy * cosR,
        ),
        scale: tileScale,
        rotation: rotation,
      );
      cohorts.add((
        symbols: symbols,
        ids: ids,
        transform: transform,
        ghostOnly: ghostOnly,
        retained: retained,
        order: placed.length,
      ));
      for (var i = 0; i < symbols.length; i++) {
        final symbol = symbols[i];
        placed.add(PlacedSymbol(
          instance: symbol,
          id: ids[i],
          screenAnchor: transform.apply(symbol.anchor),
          // Point symbols use the map angle for explicit `map` icon
          // alignment; along-line symbols add their local bearing.
          screenAngle: symbol.angle + rotation,
          // Along-line symbols project their line through it;
          // `symbol-avoid-edges` reads every symbol's tile bounds off it.
          transform: transform,
          ghostOnly: ghostOnly,
          retained: retained,
          order: placed.length,
        ));
      }
    }

    for (final tile in state._tiles.values) {
      addSymbols(tile.key, tile.symbols, tile.labelIds);
    }
    // While a zoom level change is in flight, keep the previous level's
    // labels wherever the new level has no label data yet — otherwise
    // every label blinks out for a few frames on zoom. They compete
    // with the current level's symbols in MapLibre's order
    // (`LabelPainter._byPlacementPriority`): where layer, incumbency
    // and sort key tie, the deeper data tile wins, so on a zoom-out the
    // outgoing level's label does. Once the new level covers a retained
    // tile, its labels stop claiming space and serve only as fade-out
    // fallbacks. In steady state nothing is retained and the memoized
    // key set need not be built.
    if (state._retained.isNotEmpty) {
      final needed =
          state._retainedSymbolKeys ??= state._retainedKeysWithSymbols();
      for (final retained in state._retained.values) {
        addSymbols(retained.key, retained.symbols, retained.labelIds,
            ghostOnly: !needed.contains(retained.key), retained: true);
      }
    }
    // Parked labels of disposed retained tiles — fallbacks for fades
    // their tile no longer exists to draw.
    for (final ghosts in state._ghostLabels) {
      addSymbols(ghosts.key, ghosts.symbols, ghosts.ids, ghostOnly: true);
    }
    if (placed.isEmpty) {
      state._drawnLastFrame.clear();
      // Nothing is on offer, so nothing can fade and nothing can be
      // placed. The painter's flags are read by the fade ticker, and
      // left at whatever the last frame with labels set them to they
      // would keep it scheduling frames forever — a fade with no
      // instance left to draw it, a pass with nothing to place.
      state._labelPainter.reset();
      return;
    }
    state._labelPainter.rasterizeGlyphs = state._foregrounded;
    state._ensureLabelWorker();
    final drawn = state._labelPainter.paint(
      canvas: canvas,
      screenSize: size,
      styleZoom: styleZoom,
      symbols: placed,
      sprites: state.widget.sprites,
      devicePixelRatio: devicePixelRatio,
      labelFadeDuration: state.widget.labelFadeDuration,
      placementGeneration: state._labelGeneration,
      cohorts: cohorts,
      now: now,
    );
    // Recorded so the retention pin keeps what was actually on screen,
    // rather than every candidate offered. Rebuilt in place with a
    // plain loop: the set keeps its capacity, so steady-state frames
    // allocate nothing here. Left empty while label fades are disabled
    // — nothing consumes it then.
    state._drawnLastFrame.clear();
    if (state.widget.labelFadeDuration > Duration.zero) {
      for (final symbol in drawn) {
        state._drawnLastFrame.add(symbol.id);
      }
      // A fade can begin on any painted frame, and a frame that replayed
      // a frozen placement owes a pass, so the ticker that keeps both
      // going after the last gesture frame is requested from here.
      if (state._labelPainter.hasActiveFades ||
          state._labelPainter.placementPending) {
        state._requestFadeFrames();
      }
    }
  }

  @override
  bool shouldRepaint(covariant _VectorMapPainter oldDelegate) =>
      oldDelegate.camera != camera ||
      oldDelegate.state != state ||
      oldDelegate.devicePixelRatio != devicePixelRatio;
}

/// Identity as a set key: a feature without an id is the same feature
/// wherever it is reached from only if it is the same decoded object.
final class _Identity {
  final Object value;

  const _Identity(this.value);

  @override
  bool operator ==(Object other) =>
      other is _Identity && identical(other.value, value);

  @override
  int get hashCode => identityHashCode(value);
}
