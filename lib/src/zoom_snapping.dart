/// Which zoom level `VectorTileLayer` draws its tile images for, given
/// a fractional camera zoom: the level below ([floor], the default) or
/// the nearest one ([nearest], opt-in).
///
/// Tile geometry is drawn once per level, into images that are then
/// scaled for every fractional zoom until the next level replaces them.
/// Everything sized in pixels in those images (line widths, dashes,
/// icons and, with `LabelMode.tile`, text) scales with them. MapLibre GL
/// sizes vector lines at the exact zoom every frame, so the two modes
/// trade off differently against it:
///
/// | | [floor] (default) | [nearest] |
/// |---|---|---|
/// | Image scale | 1× up to 2× | 0.71× up to 1.41× |
/// | Line widths vs MapLibre | exact at whole zooms, up to about 2× too wide just below the next one | exact at whole zooms, between about 0.71× and 1.41× in between |
/// | Sharpness | images stretched up to 2× soften just below each whole zoom | never stretched past 1.41× |
/// | Zoom cuts the style puts at whole zooms (`minzoom: 14`, `["step", ["zoom"], …, 14, …]`) | at the whole zoom, as in MapLibre | half a level early: the image for zoom 14 covers 13.5 to 14.5 |
/// | Tiles on screen | fewer | about 1.4× as many, so more to draw and to cache |
///
/// Labels in the default `LabelMode.screen` appear and vanish at their
/// layer's exact `minzoom` / `maxzoom` in both modes, since that is
/// checked every frame; what a symbol layer reads from the zoom at
/// layout time (a filter, `symbol-placement`, `text-field`) switches
/// with the tile images, at the half level under [nearest].
enum ZoomSnapping {
  /// The level below the camera's zoom, `floor(zoom)`: images scale
  /// 1× to 2×, and zoom cuts at whole zooms match MapLibre. The default,
  /// as in every version before this option existed.
  floor,

  /// The nearest level, `round(zoom)`, as flutter_map's raster
  /// `TileLayer` and MapLibre's raster sources choose theirs: images
  /// scale 0.71× to 1.41×, so line widths stay much closer to the
  /// style's, at the cost of whole-zoom cuts moving half a level early.
  nearest,
}

/// What the layer derives from a [ZoomSnapping]. Internal: the barrel
/// exports only the enum.
extension ZoomSnappingBand on ZoomSnapping {
  /// The display level drawn for a camera at [zoom], clamped to 0..30.
  int displayZoomFor(double zoom) => switch (this) {
        ZoomSnapping.floor => zoom.floor().clamp(0, 30),
        ZoomSnapping.nearest => zoom.round().clamp(0, 30),
      };

  /// Where a level's zoom band starts, relative to the level: a tile
  /// drawn for level z is shown at zooms `[z + bandStart, z + bandStart
  /// + 1)` — 0 for [ZoomSnapping.floor], -0.5 for [ZoomSnapping.nearest].
  double get bandStart => switch (this) {
        ZoomSnapping.floor => 0,
        ZoomSnapping.nearest => -0.5,
      };

  /// The smallest a 256-pixel tile is drawn on screen, as a share of
  /// its size: 1 for [ZoomSnapping.floor], `1/√2` for
  /// [ZoomSnapping.nearest].
  double get minTileScale => switch (this) {
        ZoomSnapping.floor => 1,
        ZoomSnapping.nearest => 0.7071067811865476,
      };
}
