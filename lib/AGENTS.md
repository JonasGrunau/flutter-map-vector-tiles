<!-- Parent: ../AGENTS.md -->
<!-- Generated: 2026-08-09 | Updated: 2026-08-09 -->

# lib

## Purpose

The package source root. Contains exactly one public file — the barrel that
defines the package's entire public API — and `src/`, which holds every
implementation detail.

## Key Files

| File | Description |
|------|-------------|
| `flutter_map_vector_tiles.dart` | The public API barrel. Exports `VectorTileLayer`, `LabelMode`, `StyleReader`/`Style`, `Theme`/`ThemeReader`, the provider hierarchy (incl. `PmTilesVectorTileProvider` and the PMTiles format API: `PmTilesHeader`, `PmTilesDirectory`, `PmTilesEntry`, `PmTilesCompression`, `PmTilesException`, `zxyToTileId`, `pmTilesMaxAddressableZoom`), `TileKey`, `TileOffset`, `TileProviders` (with `PromoteId`), `VectorTileLayerController` and `RenderedFeature` (`show`-limited: the `FeatureQueryHost` interface a layer attaches through stays internal), `RasterTileSource` and `DemEncoding` (a `raster-dem` source's pixel encoding), `SpriteAtlas`, `GlyphSource`/`GlyphRangeLoader` (the `show`-limited `src/text/glyph_source.dart` — `GlyphRange` stays internal), `StyleAttribution`/`AttributionSpan`, `Logger`, and the `show`-limited `CancellationToken` (from `src/core/cancellation.dart` — `JoinedCancellationToken` stays internal), `SingleFlight` (for third-party providers), `EvalContext` (from `src/style/expression.dart`), `ExtrusionMode`, and `ZoomSnapping` (the `show`-limited `src/zoom_snapping.dart` — its `ZoomSnappingBand` extension stays internal) |

## Subdirectories

| Directory | Purpose |
|-----------|---------|
| `src/` | All implementation code, grouped by concern (see `src/AGENTS.md`) |

## For AI Agents

### Working In This Directory

- **The barrel is the API contract.** Adding an `export` here widens the public
  surface and is a semver-relevant decision — do not add one incidentally to
  make a test compile (tests may import `package:flutter_map_vector_tiles/src/…`
  directly).
- Everything under `src/` is private by convention; renaming or restructuring
  there is free as long as the barrel's exported names and signatures hold.
- Exports are kept alphabetically ordered (`directives_ordering` lint).

### Testing Requirements

`flutter test` from the package root. Changes to the barrel should be sanity
checked against `example/lib/main.dart`, which consumes the package through it
with a `vt.` prefix.

### Common Patterns

- Library-level doc comment on `flutter_map_vector_tiles.dart` is what pub.dev
  shows as the library description — keep it in step with the `pubspec.yaml`
  description.

## Dependencies

### Internal

- `lib/src/` — everything re-exported here

### External

- None directly; see the root `AGENTS.md`

<!-- MANUAL: -->
