<!-- Parent: ../AGENTS.md -->
<!-- Generated: 2026-08-09 | Updated: 2026-08-09 -->

# fixtures

## Purpose

Test data builders. There are no checked-in binary tile fixtures — test tiles
are constructed programmatically so the input to a failing test is readable in
the test itself. Two exceptions are data, not tiles: maplibre-style-spec's
expression fixtures, generated into a Dart file, and `liberty_layers.dart`,
the layers of a real style reduced to what selects features.

## Key Files

| File | Description |
|------|-------------|
| `mvt_builder.dart` | `MvtTileBuilder` / `MvtLayerBuilder` — a minimal MVT (protobuf) encoder: layers, features, tags, geometry commands, varint and tag writing |
| `glyph_pbf_builder.dart` | `GlyphPbfBuilder` / `TestGlyph` — a minimal glyph PBF encoder written from the schema, independently of `lib/src/text/glyph_pbf.dart`, with optional unknown fields to skip; `boxField` makes the distance field of a solid box, so a test font's glyphs are known rectangles |
| `pmtiles_builder.dart` | `PmTilesArchiveBuilder` — a minimal PMTiles v3 archive writer: header, delta-varint directories, optional leaf splitting and pluggable compression. Web-safe (arithmetic only) so the same fixtures run in the browser suite |
| `lifecycle_harness.dart` | The widget-test harness: `app()` (a `FlutterMap` with one `VectorTileLayer` at a fixed 600×600, `landTheme()` unless a `theme` is passed, `ZoomSnapping.floor` unless a `zoomSnapping` is), `CountingProvider` / `EverywhereProvider`, the pixel readers (`centrePixel`, `fullyPainted`) and the waits (`pumpUntil`, `settle`, `settleLoads`, `sampleDuring`) |
| `maplibre_expression_fixtures.dart` | GENERATED — maplibre-style-spec's expression fixtures as one JSON string, a line per fixture, plus the spec commit they came from. Embedded in Dart, not read from disk, so the conformance test runs in the browser too. BSD-3-Clause, MapLibre contributors: `MAPLIBRE_LICENSE.txt` |
| `maplibre_expression_fixtures_gen.dart` | Regenerates the file above from a maplibre-style-spec checkout: `dart run test/fixtures/maplibre_expression_fixtures_gen.dart <checkout>`. Then run the conformance test and update its divergence list |
| `label_ids.dart` | `labelIdOf(label)`: one stable label id per distinct value, for hand-built `PlacedSymbol`s — the stand-in for the `LabelIdentityIndex` a real layer runs. Two candidates built from one value are copies of one label |
| `liberty_layers.dart` | `libertyLayersJson` — OpenFreeMap Liberty's layers (BSD-3-Clause, from OSM Liberty) reduced to id, type, source, source layer, zoom range and filter, fetched 2026-10-26; real-world filters for `tile_filters_test.dart` |

## For AI Agents

### Working In This Directory

- **This encoder is written independently against the MVT 2.1 spec**, deliberately
  *not* by inverting `lib/src/mvt/mvt_decoder.dart`. That independence is the
  whole point: if the builder were derived from the decoder, a shared
  misreading of the spec would round-trip cleanly and prove nothing. Do not
  refactor the two to share code.
- When adding wire-format support to the decoder, add the corresponding
  *encoding* here from the spec, not from the decoder's implementation.

### Testing Requirements

Exercised through `test/mvt_decoder_test.dart` and any test needing a tile with
specific geometry. It has no tests of its own — a bug here shows up as a
failing decoder test.

### Common Patterns

- Builders return `Uint8List` ready to hand to `decodeMvt` or to a
  `MemoryVectorTileProvider`.
- **Widget tests wait on the wall clock, never on a frame count.** The decode
  isolates and disk IO these tests wait for run outside the fake clock, so a
  `for (var i = 0; i < 30; i++) pump()` loop is a *shorter* deadline the busier
  the machine is — which is how the lifecycle tests used to flake in a parallel
  suite while passing alone. Wait with `pumpUntil` (or `settle` /
  `settleLoads`, both built on it) and let the timeout be the bound.
- **`settle` returns at the centre pixel; `settleLoads` waits for the grid.**
  Anything that compares what a *later* phase fetches or renders needs
  `settleLoads`: `settle` leaves the rest of the screenful — and the off-screen
  buffer ring — still in flight, and a tile in flight when the layer rebuilds
  is legitimately requested again, which then reads as a refetch of something
  already loaded. Pass `painted: false` when the tiles are not expected to
  paint at all, as during a simulated outage.
- **Assert `reloads`, not a `loads` snapshot**, for "this must reuse what it
  already has". A key fetched twice is unambiguous whenever it happens, where a
  count captured between two phases attributes late arrivals to the wrong one.

## Dependencies

### Internal

- None (deliberately independent of `lib/src/mvt/`)

### External

- `dart:typed_data`, `dart:convert`

<!-- MANUAL: -->
