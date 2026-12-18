# Changelog

## Unreleased

Opt-in line widths closer to MapLibre's between whole zoom levels.

- ✨ **Zoom snapping**, opt-in with `VectorTileLayer.zoomSnapping:
  ZoomSnapping.nearest`: tile images are drawn for the nearest zoom
  level rather than the one below, the way flutter_map's raster
  `TileLayer` and MapLibre's raster sources pick theirs. They then scale
  between 0.71× and 1.41× instead of 1× to 2×, so roads and borders no
  longer grow up to about twice the style's width just below each whole
  zoom (+60–70% against MapLibre GL JS at 14.99 and 15.99 in the
  measurements reported in #48) and the images stay sharper. The cost:
  layers and filters the style switches at a whole zoom switch half a
  level early, since the image for zoom 14 is shown from 13.5 to 14.5,
  and about 1.4× as many tiles are on screen, which the automatic
  `rasterCacheMaxBytes` budget now allows for. Labels in the default
  `LabelMode.screen`, heatmaps and 3D buildings keep their layer's
  `minzoom` / `maxzoom` at the exact zoom. `ZoomSnapping.floor` stays
  the default, so no map changes on update; see
  [Line widths between whole zooms](doc/CONFIGURATION.md#line-widths-between-whole-zooms-zoomsnapping).

## 2.12.0

Opt-in 3D buildings, drawn the way MapLibre GL draws them when the
camera looks straight down, taps on turned labels that find them
where they are drawn, and, on the web, labels in every script rather
than boxes.

- ✨ **3D buildings**, opt-in with `VectorTileLayer.extrusionMode:
  ExtrusionMode.perspective`: `fill-extrusion` layers draw as MapLibre
  GL draws them at pitch 0, through its perspective camera. Each roof sits
  further from the screen centre than its foot, in proportion to
  `fill-extrusion-height` (and `-base`), and the walls facing the
  centre show, so buildings lean outward, more towards the screen edges
  and the closer the zoom. Roofs and walls are shaded by the style's
  root `light` (MapLibre's default when the style has none), with
  `fill-extrusion-vertical-gradient`, and `fill-extrusion-opacity`
  composites the layer once, as MapLibre does. The buildings are drawn
  over the tile images on every frame the map moves, and what the style
  puts above them — boundary lines, a route or highlight an app adds on
  top — over the buildings, as MapLibre has it; rendered-feature
  queries find a building where it is drawn, roof and walls included,
  and in that order. A wall with another building right in front of it —
  a terraced neighbour, the outline a taller building part rises out
  of — shows only above that building's roof, as MapLibre's depth
  buffer would have it. An extrusion colour that reads `feature-state`
  follows the state. On a Nothing Phone (1) the pass adds about a
  millisecond to the 90th-percentile UI frame at style zoom 14 and
  nothing measurable from 16 on; a map without labels pays more at 14
  (see *3D buildings* in `doc/STYLE_SUPPORT.md`). The default, `ExtrusionMode.flat`,
  draws them as before — flat footprints in the tile images, at no
  per-frame cost — so updating changes no map; patterned extrusions,
  and every extrusion under `LabelMode.tile`, stay flat in either mode.
  flutter_map has no pitch, so the map itself never tilts.
- ✨ `Theme.light` holds the style's root `light` (`anchor`,
  `position`, `color`, `intensity`); `FillThemeLayer` gains
  `extrusionHeight`, `extrusionBase` and `extrusionVerticalGradient`.
- 🐛 On the web, labels in scripts the style's glyphs don't cover —
  Chinese, Japanese, Korean, Thai, Arabic, Hebrew, the Indic scripts
  and more — no longer stay empty boxes. The browser lends Flutter no
  system fonts: it lays such a label out in boxes and fetches a font
  that covers it, and the layer kept the boxed layout (with
  `LabelMode.tile`, the tiles drawn with it) after the font had
  arrived, for as long as the label was on the map. It now shapes
  those labels again once Flutter reports the new fonts, a second or
  two after they first show, spread over frames within the render
  budget like a new tile's labels. Native platforms were not affected.
- 🐛 Georgian in upper-cased labels is drawn in the style's font on
  the web too, such as the district names under `KALA` or `RIKE` in
  OpenFreeMap's Liberty over Tbilisi. JavaScript upper-cases Georgian
  into Mtavruli, capitals the style's glyphs don't have, so the label
  went to the platform's fonts: boxes (see above), and a font unlike
  every other label's once the boxes were gone. `text-transform:
  uppercase` and `upcase` now leave Georgian as written on every
  platform, as they already did on native ones. (MapLibre GL JS
  converts it and draws nothing there.)
- 🐛 `queryRenderedFeatures` finds turned label text where it is
  drawn. Text moved by `text-translate`, and point text with
  `text-rotate` and a `text-offset` or `text-anchor`, was tested turned
  about its unmoved anchor, so a tap on the label could miss it and a
  tap beside it could hit it.
- 📚 **A short README with screenshots.** It is an overview now —
  features, quick start, the options most often touched, tile sources
  and the comparison — a fifth of its former length. Nothing was
  dropped: the reference moved into pages of its own under `doc/`
  (configuration, tile sources with offline and web, style support,
  labels, querying, troubleshooting), each with a contents list.
- 📚 The README's comparison with `vector_map_tiles` is measured again,
  on all four platforms from one build with 3D buildings (and an
  experiment in drawing curved street names, taken out again before
  2.11.1), and with 3D buildings switched on as well: on the Nothing Phone (1) this
  package's default now gets 91–96 % of frames while the camera moves,
  where 2.9.1 got 78–86 %, and 84–92 % with 3D buildings.
- 📦 A fourth image in the pub.dev gallery: Midtown Manhattan with 3D
  buildings.

## 2.11.1

Full pub points again on Flutter 3.50.

- 📦 The layer imports `package:flutter/widgets.dart` instead of
  `package:flutter/material.dart`, which Flutter 3.50 deprecated in
  favour of the separate `material_ui` package. pub.dev analyses with
  the latest stable Flutter, so 2.11.0 lost 10 of its 50 static-analysis
  points for that one import; the package never used anything from
  Material.

## 2.11.0

Hillshade and heatmap layers, global and feature state, queries for what
is drawn at a tap, the style's own fonts, every expression operator of
the MapLibre spec, and label placement off the UI thread.

- ✨ **Global state**: styles can use `global-state` expressions, with
  defaults from the style's root `state`, and
  `Theme.withGlobalState({...})` gives the theme for other values. The
  state is compiled into the theme, so drawing costs nothing extra, and
  the same state returns the same theme, so the call is safe in `build`.
  Keys no expression in the style reads are ignored, so an app can pass
  more of its state than the style needs without a redraw; a key the
  style reads without declaring it in `state` still takes effect.
  When `VectorTileLayer` gets the same style under another state, it
  redraws from the tiles it already decoded and keeps the old imagery
  until the new one is ready. `Theme.globalState` holds the values in
  effect.
- ✨ **Hillshade**: `hillshade` layers draw now, shading the terrain from
  a style's `raster-dem` source (Terrarium, Mapbox Terrain-RGB or a
  `custom` encoding) at the layer's position, with every paint property
  MapLibre has: all five `hillshade-method`s (`multidirectional` with up
  to four lights), illumination direction, altitude and anchor,
  exaggeration, shadow, highlight and accent colours, and `resampling`.
  Before, the layer was skipped with a log line. Slopes are read across
  tile edges from the neighbouring elevation tiles, so the shading has
  no seams; those neighbours are fetched too. `StyleReader` puts
  `raster-dem` sources into `style.rasterSources`, which you already
  pass to the layer; built by hand, a `RasterTileSource` takes the new
  `encoding` (`DemEncoding.terrarium`, `.mapbox`, or your own factors).
  Next to MapLibre GL JS at the same camera the shading differs by 0.2–5
  grey levels on average, natively and on the web. Tiles are shaded
  once and turn with the map, so `hillshade-illumination-anchor:
  viewport`, the default, is drawn as if the map were not rotated.
  On a mid-range Android phone the shading adds about 0.2 ms of UI
  time per tile and frame times stay where they were; the decoded
  elevation tiles add about 35 MB of memory at z13.
- ✨ **Heatmaps**: `heatmap` layers draw, where they were skipped with
  a log line before. The density is MapLibre's — every point of the
  source layer adds a Gaussian kernel of `heatmap-radius`, scaled by
  `heatmap-weight` and `heatmap-intensity`, and `heatmap-color` is read
  at the sum through `["heatmap-density"]` (until now a constant 0) —
  with data-driven weights and radii, and `heatmap-opacity`. Like
  MapLibre's it is summed in screen space across tile seams. It is
  recomputed on a worker isolate (on the event loop on web) when the
  zoom or the tiles change, at most every 100 ms, and follows the camera
  in between. A heatmap draws over every geometry layer and under the
  labels, wherever the style puts it, and counts point features only.
  `HeatmapThemeLayer` joins the sealed `ThemeLayer` hierarchy, so a
  `switch` over `ThemeLayer` that names every subtype needs a case for
  it.
- ✨ **Rendered-feature queries**: a `VectorTileLayerController` passed
  to `VectorTileLayer.controller` answers what the layer draws at a
  point or in a rectangle of the map widget (`queryRenderedFeatures`,
  `queryRenderedFeaturesInRect`, optionally limited to some style layer
  ids), topmost first, as MapLibre's `queryRenderedFeatures` does: the
  labels and icons the last frame drew, then fill, line and circle
  features. Each `RenderedFeature` names the style layer that drew it,
  its source, source layer, id, properties, geometry type and state.
  Hits follow what is drawn, holes, line widths and casings, circle
  radii, overzoom and map rotation included; a query on a dense z16
  screen takes 1–2 ms on a mid-range Android phone.
- ✨ **Feature state**: `setFeatureState`, `removeFeatureState` and
  `getFeatureState` on the controller, read in paint properties by the
  `feature-state` expression, which used to evaluate to nothing. A change
  re-renders only the display tiles that draw the feature from a layer
  that reads state, labels kept in place; selecting a building
  redraws its tiles in about a quarter of a second on the same phone.
- ✨ Vector sources' `promoteId` is applied, so a property can stand in
  for feature ids, in `["id"]`, feature state and query results.
  `StyleReader` reads it; `TileProviders.promoteIds` carries it for
  hand-built sources.
- ✨ `VectorTileLayer.retainAllProperties` keeps every feature property
  when tiles are decoded, so query results carry the properties the
  style does not read too. On OpenMapTiles data the decoded tiles grow
  by about 27%, inside the same memory cap.
- ✨ **Style fonts**: `VectorTileLayer.glyphs` takes the style's glyph
  PBFs, which `StyleReader` now loads as `Style.glyphs` for every style
  that declares `glyphs`. Labels in Latin, Greek, Cyrillic, Armenian and
  Georgian are then drawn in the style's own fonts, as MapLibre draws
  them, wrapped into balanced lines as MapLibre wraps them, and laid out
  in Dart from the glyphs' metrics instead of by the platform's text
  shaper. Text that needs complex shaping (right-to-left and Indic
  scripts, Thai and its neighbours, combining marks, emoji), CJK, and
  text whose glyphs are missing keep the system fonts. Glyph ranges load
  on first use, go through the style cache (so they work offline where
  the map has been), and a tile's labels wait for theirs instead of
  switching fonts once they arrive. New public API: `GlyphSource`,
  `GlyphRangeLoader`.
- 🎨 Every expression operator of the current MapLibre style spec now
  compiles. `within` and `distance` test the feature's geometry against
  a GeoJSON argument, `distance` in metres. Also new: `number-format`
  (locale digits and currencies through `intl`, English unit symbols),
  `join`, `split` and `semiliteral`. `elevation` is null, since no
  terrain is drawn. Before, a layer using any of these got the
  property's default and logged a warning. Checked against the 583
  expression fixtures of `maplibre-style-spec`, 383 of the 425 that
  MapLibre evaluates now give its result, up from 203. The rest are
  listed with reasons in the test suite.
- 🎨 Expressions are as strict about types as MapLibre's. Where an
  operand has the wrong type — a numeric string compared with a number
  or fed to `+`, a `case` condition that is not a boolean, an array
  index out of bounds, an `rgb` channel above 255 — the property now
  falls back to its default and a filter leaves the feature out. Before,
  the value was converted and drawn, so a style could look different
  here than in MapLibre. Number, boolean and array properties take only
  values of their type, legacy property functions need a number rather
  than a numeric string, and a legacy identity function falls back to
  its own `default` for a value of the wrong type (`text-field`,
  `icon-image` and the patterns still take any value, a number as its
  digits). Math follows JavaScript: `["/", 1, 0]` is Infinity and
  `["max"]` -Infinity, where both were null, so `coalesce` no longer
  skips them; a property reading one falls back. The OpenFreeMap
  styles and six older OpenMapTiles styles evaluate exactly as before
  on real tiles.
- 🎨 **More of the style spec drawn on fills, lines, circles and
  backgrounds.** `fill-translate`, `line-translate`, `circle-translate`
  and `fill-extrusion-translate` move their geometry, patterns included
  (Bright's and VersaTiles' raised building tops, OSM Bright's water
  edge); `fill-sort-key`, `line-sort-key` and `circle-sort-key` order a
  layer's features (Americana stacks its roads with them); `line-offset`
  shifts a line sideways and insets a polygon's outline; `line-blur`
  fades line edges over MapLibre's ramp (Americana's roads, the borders
  of OpenFreeMap's dark and fiord styles, the MapLibre demo's
  coastline) — a blur under about 0.6 px only thins the line, since
  blurring costs GPU passes; `circle-blur`, `background-pattern`, and `resampling` /
  `raster-resampling: nearest` for blocky overzoomed rasters. Until now
  all of these were parsed past and drawn as if unset. The compiled
  `FillThemeLayer`, `LineThemeLayer`, `CircleThemeLayer`,
  `BackgroundThemeLayer` and `RasterThemeLayer` carry them as new
  optional fields, and `Theme.backgroundColor` is null under a
  `background-pattern`, which replaces the colour. `line-gradient`
  (which needs a GeoJSON source) and `line-round-limit` are still not
  drawn; the README's style support section has the details.
- 🎨 **Symbol properties**: labels and icons now honour
  `text-halo-blur` and `icon-halo-blur`, `icon-optional`,
  `icon-padding`, `icon-text-fit` and `icon-text-fit-padding` (with a
  sprite's `stretchX`, `stretchY` and `content`, so road shields stretch
  where they are meant to), `text-justify`, `text-line-height`,
  `text-overlap` / `icon-overlap`, `text-ignore-placement` /
  `icon-ignore-placement`, `symbol-z-order`, `symbol-avoid-edges`,
  `text-variable-anchor-offset`, `text-rotate`, `text-translate` /
  `icon-translate` with their anchors, and `icon-keep-upright`. All of
  them used to be ignored; Liberty's and Positron's place and POI labels
  now get the soft halo the style asks for. Text drawn in the style's
  own fonts (`glyphs`) blurs its halo the way MapLibre does, by widening
  the edge of the glyph's distance field; that edge is drawn once per
  glyph and size, so it adds nothing to a frame. Other text blurs its
  halo with a mask filter. `text-writing-mode` is still unsupported and
  logged.
- 🎨 Point labels with `text-rotation-alignment: map` turn with the map
  instead of staying upright.
- 🎨 Within a layer, symbols that may overlap (`*-allow-overlap`,
  `*-ignore-placement`) draw the lower ones on screen on top, and a
  feature-dependent `symbol-sort-key` orders drawing too, as
  `symbol-z-order: auto` says; they used to draw in tile order.
- 🎨 Text lines are `text-line-height` apart (1.2 em by default, as in
  MapLibre) instead of a fixed 1.15 em, so every label's box is a little
  taller, and a wrapped label's box is as wide as its longest line
  rather than as `text-max-width`. The space a line has beyond its
  letters goes evenly above and below them, so a line mixing fonts (an
  Arabic street name with a Latin number) sits where it would in one
  font, and Latin text comes out about half a pixel lower, nearer where
  MapLibre centres it.
- ⚡ **Label placement off the UI thread**: on platforms with isolates
  the label collision pass runs in an isolate of its own, from a copy of
  the theme and the metrics of the text the UI already shaped, and the
  frame that needs a new decision no longer makes it. Zooming over a
  dense city on an Android phone, the frames over 16.7 ms fell from
  7–10 % to about 2 %. Placement shows one frame later than before,
  which in a very fast zoom draws fewer labels per frame; web, label
  fades turned off, `LabelMode.tile`, styles whose label expressions
  use `within` or `distance`, and styles whose label opacity reads
  `feature-state` while a `VectorTileLayerController` is attached still
  place in-frame.
- ⚡ With `glyphs`, laying out a tile's labels takes a small fraction
  of the UI-thread time it did: the 222 label candidates of a dense
  Munich tile took 31–32 ms of platform text shaping on a Nothing
  Phone (1) and now take 0.7–0.8 ms, and the first labels of a session
  no longer pay the ~20 ms of the platform's first shaping call. A
  shaped label also keeps about a hundred bytes in the text cache
  instead of two `TextPainter`s.
- ⚡ A fresh tile no longer tests its features against the style's
  layer filters on the UI thread. The background isolates that decode
  tiles now also resolve every filter that reads neither the zoom nor
  `global-state` nor the feature's geometry, so the first draw of a
  tile only looks up the features they matched. On the Android test
  phone this takes a dense Munich tile's filter matching from 19 ms to
  under 1 ms of UI time and a fresh z17 tile's first draw and label
  layout from 21 ms to 4 ms; the first complete map came 40–90 ms
  sooner (median of five runs), and frame rates didn't change. On an
  iPhone 15 Pro Max the same tile's filter matching drops from about
  6 ms to under 0.5 ms. The isolates spend about 16 ms (Android) and
  4 ms (iPhone) more per such tile. Web, whose tile preparation already
  runs on the UI thread, is unchanged.
- ⚡ Evaluating the style's filters over a fresh tile takes about
  2.7 ms less on a mid-range Android phone (OpenFreeMap Liberty, 13–16%
  of the work), most of it now on the background isolates that resolve
  zoom-free filters, the rest on the UI thread for filters that read
  the zoom and on web. Ordering comparisons such as
  `[">=", ["get", "rank"], 5]` are now compiled per operator and
  compare as doubles — an integer tile value against a decimal limit
  used to take a slow path in the Dart VM — and `all` / `any` no longer
  create an iterator per feature.
- ⚡ The label pass spends less of the UI thread on bookkeeping. On
  every frame that drew a curved label it built a `style#character`
  string per glyph just to find that glyph's cached painters, and it
  rehashed each label's identity key several times over; on an Android
  phone zooming through the bench's sweeps that was up to 9 % of the UI
  thread's samples. Shaped text now keeps its glyphs and those keys
  carry their hash, so the label pass takes 4–10 % less UI-thread time
  there, and frames that replay the last placement 19–31 % less.
  Labels look the same.
- ⚡ The label pass no longer searches for every label's previous place
  on screen each frame, which makes its sort and fade sweep cheaper. On
  the Nothing Phone (1), the compare harness's camera runs deliver 1 to
  2 points more frames, with a UI-thread p90 1 to 2 ms lower.
- ⚡ The label pass resolves a layer's symbol properties once per zoom
  step instead of once per label per frame when they read no feature
  data, as in practice they never do. Constant string and boolean
  properties and absent list properties (an unset `text-offset`, say)
  also no longer run an expression on every read, which speeds up the
  properties labels already used.
- 🐛 An Arabic or Hebrew label holding a Latin word read from the left:
  labels were laid out left to right whatever their script, so
  "شارع King Fahd" drew the Arabic word first, on the left. Each line
  now takes its direction from its first letter, as in MapLibre, and a
  line `text-max-width` wraps keeps the direction of the text it came
  from.
- 🐛 Chinese labels never wrapped at `text-max-width`: the text engine
  reports a run of ideographs without a space as one unbreakable word,
  so the whole name stayed on one line. Chinese and Japanese now break
  between characters, as in MapLibre.
- 🐛 A label with a word wider than `text-max-width` could split a
  word across two lines: when a line began with a character made of
  several code units (a Bengali or Devanagari syllable, an emoji, a
  letter with a combining accent), that character stayed at the end of
  the line above — "হযরত শা" over "হজালাল".
- 🐛 `interpolate-hcl` and `interpolate-lab` blended in RGB, so every
  colour between two stops differed from MapLibre's. They now blend in
  their own colour space.
- 🐛 `cubic-bezier` easing was off by up to 0.7% of the ramp (0.2% for
  the common `ease` curves), because Flutter's `Cubic` only
  approximates the curve. It is now solved to 1e-6.
- 🐛 `to-number` gave 0 for a value it could not convert, so the
  property drew 0 instead of its default; it now falls back as MapLibre
  does, and still turns null into 0.
- 🐛 String operators counted UTF-16 code units, so `length`, `slice` and
  `index-of` split emoji and other characters outside the Basic
  Multilingual Plane. `slice` gave an empty result for negative indices,
  `index-of` ignored its start index, `in` found a null needle in any
  string, and `to-string` wrote arrays and objects in Dart's notation
  instead of JSON. `typeof` now names an array's item type.
- 🐛 `format` drew the names of its inline images as text, in front of
  or between the label's words. Images are now left out.
- 🐛 Legacy zoom-and-property functions (stops keyed
  `{"zoom": …, "value": …}`) were not understood and drew their
  property's default. They now ramp between their zoom stops wherever
  the property interpolates, whatever their `type`, as MapLibre does,
  so a `categorical` road width widens smoothly with the zoom; on
  `line-dasharray` and the sort keys they step. Legacy functions over
  numeric strings (`[[0, "0"], [1, "1"]]`) blended them as numbers, and
  a stop listed twice took the second output instead of the first; it
  now keeps the first and ramps on from it to the next stop, as
  maplibre-native does.
- 🐛 A ramp between lists of three or four numbers — dash arrays,
  `icon-padding` — was blended as if they were colours, so the property
  fell back to its default between stops: a legacy zoom function on
  `line-dasharray` drew a solid line there. Legacy functions that name
  no `type` on `line-dasharray` and the sort keys now step through their
  stops, as MapLibre does, instead of ramping.
- 🐛 A feature property of Infinity made `match`, `in` and legacy
  categorical functions and `in` filters throw, which could leave the
  whole tile blank.
- 🐛 `%` with a negative dividend gave a positive result: `["%", -5, 3]`
  was 1, where MapLibre gives -2. It is now JavaScript's remainder.
- 🐛 Sharp corners of miter-joined lines — `miter` is the spec's
  default join — drew long spikes. Lines were stroked with Skia's miter
  limit of 4 instead of the spec's `line-miter-limit` default of 2, so
  turns leaving an angle between about 29° and 60° were mitered where
  MapLibre bevels them. `line-miter-limit` is now read, and its default
  applies.
- 🐛 Circle strokes were centred on `circle-radius`, half of them over
  the fill, so a stroked circle came out half a stroke width smaller
  than in MapLibre. The stroke now lies outside the radius, as the spec
  says.
- 🐛 A symbol allowed to overlap (`text-allow-overlap` /
  `icon-allow-overlap`) now reserves its space, as in MapLibre: labels
  that may not overlap keep clear of it, where before they could be
  placed on top of it. A symbol's icon is tested with its own
  `icon-allow-overlap`; it used the text's.
- 🐛 `text-offset` now applies to labels with `text-variable-anchor`
  and no `text-radial-offset`, as distances away from each anchor the
  way MapLibre takes them; it was ignored.
- 🐛 When two labels of one layer collide and neither has a lower
  `symbol-sort-key`, the one MapLibre shows now wins. The label higher
  on the screen used to win, so a different label could show than in
  MapLibre: at Munich's Marienplatz, the shield of staircase MP30 where
  MapLibre shows MP31's. Labels are now placed in MapLibre's order,
  tile by tile and, within a tile, feature by feature. During a zoom
  crossing the level on its way out takes part in that order too, as
  in MapLibre: on a zoom-out its label can now win a tie with the
  arriving level's, where the arriving level always won before.
- 🐛 During a fast zoom, a label the last collision pass had placed
  could stop drawing until the next pass once its tile was replaced
  under it (a republish, the next zoom level arriving), because the
  label pass no longer recognised it. It now keeps drawing from the new
  tile's copy: the bench's fastest sweep draws about half as many
  labels again per frame.
- 🐛 One-way arrows just past a zoom crossing could vanish at full
  opacity instead of fading out. They fade now.
- 🐛 A label two tiles laid out at once — the feature on a seam that
  both neighbours claim, or the outgoing and arriving level's copy
  during a zoom crossing — drew twice, one copy over the other, in a
  layer with `text-allow-overlap` or `icon-allow-overlap`, where nothing
  collided to remove the second copy. One label now draws once.
- 📚 The README's trade-offs with `vector_map_tiles` no longer list
  revisits. The one gap measured there was a single point of frames on
  the Android phone's repeated pan (97.7% against 98.7%, with the same
  stalls and the same worst frame gap), and every other device tied.
- 📦 `intl` is now a direct dependency, for `number-format`. Every app
  already has it through `latlong2`.
- 🧹 Every label has an identity that outlives the tile it was laid out
  for: when a tile publishes, its labels are matched to the ones already
  on screen by name and position, and a republished tile, the next zoom
  level and both sides of a seam carry the same label on. The label pass
  keys its fades, its placement memory and the frozen decision between
  collision passes on it, instead of matching every label by screen
  position on every frame. Two same-named labels within 32 px of each
  other no longer share one fade.

## 2.10.1

API keys kept out of log messages.

- 🐛 API keys no longer reach your `Logger`. A tile request that failed
  or was refused (HTTP 401/403) was logged with its full URL, key
  included, a failed request's `ClientException` repeated it after
  `uri=`, and the PMTiles provider and the style reader's own failure
  messages did the same, so an app forwarding warnings to a crash
  reporter sent its key along. `Logger` now replaces the value of every
  `key`, `apikey`, `api_key`, `access_token` and `token` query parameter
  in a message with `***`, whichever part of the package logs it. Where
  the style reader did redact, it wrote a literal `$1=***` in place of
  the parameter's name, and caught parameters merely ending in `key` too
  (`?monkey=1` came out as `?mon$1=***`); its messages, and
  `StyleReaderException`'s, now read `?key=***` and leave other
  parameters alone. Code that parses these messages sees `key=***` where
  it saw `$1=***`.

## 2.10.0

Opt-in labels baked into the tiles, labels in a language of your
choice, smoother frames on dense tiles and label-heavy screens, and
closer MapLibre parity for road shields, long words and buildings.

- ✨ **Labels baked into tiles**: `VectorTileLayer.labelMode` chooses
  where labels and icons are drawn. The default, `LabelMode.screen`, is
  the per-frame screen-space pass as before. `LabelMode.tile` places and
  draws them once per tile, into the tile's image, as `vector_map_tiles`
  does in its raster mode, so a moving map does no per-frame label
  work; a tile that arrives while the map moves still has its labels
  laid out, shaped, placed and drawn, once, by the render pump that
  records its roads. The same text engine draws them, curved road
  names and SDF icons included, but with the limits of a pre-rendered
  tile: collision is per tile and a label that would cross a tile edge
  is dropped, a road name can repeat on both sides of a tile edge,
  `minzoom` and `maxzoom` apply at the tile's zoom level, and text
  turns with the map, scales with the tile between zoom levels, and
  fades in with its tile. Texture memory per tile is unchanged. On a
  Nothing Phone (1) at 60 Hz, the map got a frame on
  94–98% of display refreshes while zooming, panning, rotating and
  flinging, against
  78–86% with screen-space labels (rotating: 78–81% → 94–98%). On an
  iPhone 15 Pro Max and a MacBook Pro (M4 Pro) both modes get 97–100%.
- ✨ **Label language**: `StyleReader(language: 'de')` shows labels in
  that language wherever the tiles carry a translation (`name:de`, as
  in OpenMapTiles, MapTiler and OpenFreeMap tiles, or `name_de`, as in
  Mapbox Streets and Shortbread) and in the style's own text everywhere
  else. Only the name changes: an elevation or road ref shown beside it
  stays, and a place the style shows in two scripts shows its
  translation once. The style's `resolved-locale` expression returns
  the language too; until now it always returned `en`.
- ✨ `VectorTileLayer.clearMemoryCache()` now also trims the label text
  every open map keeps down to the labels of the tiles it is showing.
  Each map keeps up to 8000 shaped labels, so that zooming back to a
  level does not shape them all again, and until now only closing the
  map released them.
  Nothing on screen changes, and a label met again later is shaped
  again. On a Nothing Phone (1), after a run through four dense cities,
  RSS fell by 23–30 MB within 3 s, and by 36–43 MB with
  `TileOffset.none`.
- 🎨 `fill-extrusion` layers, such as the `building-3d` layer of
  OpenFreeMap's Liberty style, now follow MapLibre's opacity rules.
  `fill-extrusion-opacity` applies to the layer as a whole, patterned
  extrusions included: each building used to be blended on its own, so
  wherever a building part overlapped its outline, the overlap drew
  darker than the rest of the building. And the alpha of
  `fill-extrusion-color` is ignored, as the style spec says; an `rgba`
  colour used to make buildings translucent, with the same darker
  overlaps.
- 🎨 Fill outlines (`fill-outline-color`) now draw as MapLibre and
  Mapbox GL draw them: dimmed by `fill-opacity`, one device pixel wide
  in the tile image, and not at all under `fill-antialias: false`.
  Outlines used to be drawn at the outline colour's own alpha, so a
  faint fill such as Mapbox Streets' buildings (`fill-opacity` 0.07,
  outline alpha 0.74) got outlines about 14 times more opaque than in
  MapLibre, standing out against the fill instead of barely showing.
  They were also 0.6 logical pixels wide, 1.8 device pixels on a 3×
  screen, and still drew, without antialiasing, when `fill-antialias`
  was false. Like the rest of a tile, the outline still scales with the
  map between zoom levels, up to 2 pixels wide.
- ⚡ **Layer filters run once per data tile.** Every display tile used to
  test each feature of a source layer against every style layer reading
  it — on a MapTiler theme about 45 filter tests per feature drawn — and
  at overzoom one data tile is cut into many display tiles, up to 64
  between z15.5 and z17.5 over z14 data, each repeating that work.
  Filters that don't read the zoom, which is nearly all of them, are now
  evaluated once per data tile and their matches reused, so in that
  band a tile rasterizes in a third to almost half less time on a
  mid-range Android phone. Filters that read the zoom are still
  evaluated per display tile.
- ⚡ Dense tiles are now rendered over several frames instead of in
  one. Recording a tile's roads and buildings took 16–49 ms on a phone
  for central Berlin, all in one frame; the render pump now records it
  one style layer at a time, as it already shaped labels one at a time,
  and stops for the frame once its budget is spent: 4 ms while the
  camera moves, from the first frame of a drag or zoom, and 12 ms once
  it has stood still for 150 ms. A layer is never split, so one very
  dense layer can still take a frame of its own (22 ms for the densest
  buildings layer measured), and with `LabelMode.tile` so can a tile's
  label placement, drawing and snapshot, which wait for the next frame
  rather than run in one whose budget is already spent. On a Nothing
  Phone (1) with `LabelMode.tile`, the map got a frame on 95–98% of
  display refreshes while panning (was 84–89%) and 94–96% while zooming
  (was 85–93%). The first complete map appeared after 1.0 s instead of
  3.8 s, and after 1.1–1.2 s instead of 3.0–3.1 s with the default
  `LabelMode.screen`, whose frames while moving are held up by its
  label pass and did not change. The tiles drawn are the same, pixel
  for pixel. In exchange, with `LabelMode.tile` the last tiles can land
  up to 0.2 s after a pan ends, and 0.9 s after a long zoom; and while
  a still map is loading, the pump may take most of a 60 Hz frame and
  more than a 120 Hz one, so an animation running over it can drop
  frames until the tiles are in.
- ⚡ Frames between two label placement passes now sort only the labels
  on screen — about a hundred — instead of every candidate, often a few
  thousand: 1.5–2.6× less sorting per frame. Together with the filter
  change, fast zoom sweeps between z15.5 and z17.5 over Munich (MapTiler
  style, Nothing Phone (1)) ran at 8–37% more frames per second, with
  45–71% fewer frames over 16.7 ms.
- 🐛 Zooming back to a level you had just left in a label-dense city
  brought its labels back tile by tile over several seconds, and the map
  kept rendering until they were all there. Finished tiles come back from
  the cache with their labels but not with the shaped text, and the
  2500-entry text cache could not hold one zoom round trip: a fling from
  z15 to z17 and back over central London shapes about 7,400 distinct
  labels on a phone with `TileOffset.none`, and settled 4–7.5 s after the
  camera stopped. The cache now holds 8000 entries, and the same fling
  settles in about 0.3 s. The price is memory, once that many distinct
  labels have been drawn: after a run through four dense cities on that
  phone, RSS was 37–49 MB higher with the default `TileOffset`, and
  117–119 MB higher with `TileOffset.none`, whose peak rose from 384 to
  491–495 MB. `VectorTileLayer.clearMemoryCache()` now gives part of it
  back (see above).
- 🐛 A map in an unfocused window kept painting only its background
  colour for every tile it had not finished. The layer stops rasterizing
  in `AppLifecycleState.inactive`, which guards against iOS revoking the
  GPU on the way to the background, but on macOS, Windows, Linux, web
  and an Android split screen `inactive` just means the window lost
  focus. The gate now applies to `inactive` on iOS only.
- 🐛 Road shields no longer sit on road pieces too short for them. A
  symbol placed along a line but not curved letter by letter, such as
  a shield, a one-way arrow or text in the viewport's orientation, was
  drawn at the middle of any line however short, so short ramps and
  crossings, Munich's Karlsplatz for one, carried shields MapLibre does
  not show. It now needs all of itself on the line, the longer of its
  text and icon centred on its anchor, as curved text already did and
  as MapLibre requires; an icon alone at `line-center` is exempt, as
  there.
- 🐛 A word wider than `text-max-width` is no longer broken in the
  middle. Flutter's line breaker split it where the width ran out, so
  a district label read LUDWIGSVORST / ADT; MapLibre breaks lines only
  between words, and so does this package now. The long word runs past
  the width on a line of its own, and the lines around it still break
  at `text-max-width`.
- 🐛 A `fill`, `fill-extrusion` or `line` layer whose paint reads only
  the feature id (`["id"]`) or geometry type (`["geometry-type"]`), and
  no feature property, now draws each feature with its own value. Every
  feature used to get the value for no feature at all, so a fill made
  visible only for certain ids was not drawn, and a building or road
  coloured by its id took the fallback colour.
- 🐛 Changing `VectorTileLayer.sprites` while a zoom was still
  settling no longer leaves tiles drawn with the old sprites in the
  finished-tile cache. Tiles of the level being zoomed away from
  finished rendering with the old fill and line patterns after the
  change, were cached under the new sprites, and came back with the
  old patterns on a later visit.
- 🐛 A tile that finished rendering just after the screen's pixel
  ratio changed (a window moved to another monitor, a browser zoom) is
  no longer kept in the finished-tile cache at the old resolution,
  where it came back blurry on the next visit.
- 📚 The README's comparison with `vector_map_tiles` now covers iOS,
  macOS and Chrome as well as Android. Android, macOS and Chrome were
  measured on one build from this release's development (c1dc45c),
  which predates the road-shield and long-word fixes above, and iOS on a
  later one (d8c2e86) that has them. `compare/RESULTS.md` puts a
  MapLibre GL JS render next to every Chrome screenshot.
  `compare/SUMMARY.md` explains the results in plain words, and
  `compare/README.md` walks through measuring every session again, on
  your own devices.
- 📚 The README now says that the package is developed with Claude Code,
  and links the agent instructions Claude works under.
- 📦 Versions are now published from GitHub Actions. Pushing a `vX.Y.Z`
  tag runs the release checks against that exact commit (format, analyze,
  tests on the VM and on Chrome, a publish dry run, pana at full points)
  and only then uploads it to pub.dev, authenticated by OIDC. pub.dev
  lists GitHub Actions as the uploader.

## 2.9.1

Steadier, cheaper labels while zooming, and fixes for raw
`{name:latin}` templates, hairlines along icon edges and street names
drawn half upside down on hairpin bends.

- 🎨 **Street names stay put across zoom levels.** Along-line labels were
  spaced `spacing/2 + k·spacing` from the start of their line, so the
  next zoom level (spacing halved in world terms) shared no position with
  the current one: every street name moved a quarter spacing along its
  road at every crossing and cross-faded there, which read as labels
  jumping and flickering while zooming. They are now spaced out from the
  line's midpoint, so the deeper level keeps every position and only adds
  names in between. That holds wherever both levels draw from the same
  data, i.e. every zoom past the source's maxzoom, with a `symbol-spacing`
  that doesn't change with the zoom. Where a level brings new data tiles,
  names can still move and cross-fade as before. On an
  iPhone along the street from the original report, along-line jumps per
  z15.5–17.5 sweep dropped from 15–18 to 1–7.
- ⚡ Labels no longer re-rasterize every glyph while zooming. The drawn
  text size followed the `text-size` ramp in tiny steps, and Impeller
  caches glyphs per size, so each step rasterized every visible glyph
  and halo again on the raster thread. Drawn sizes now snap to whole
  device pixels. On a Snapdragon 778G+ phone the raster-thread p90 during
  a slow zoom sweep fell from 34–40 ms to 18 ms and the sweep went from
  44 to 55 fps.
- ⚡ Curved street names draw from a glyph atlas. Each letter used to be
  its own text draw with its own transform, twice over for halo and fill,
  which made curved labels most of the label draw time on both threads.
  Glyphs are now rasterized once per size and a curved label draws in
  two calls. On a Snapdragon 778G+ phone, drawing labels takes 57–65%
  less UI time while zooming. In a slow zoom sweep the raster-thread p90
  fell by a third and the frame rate rose by 15%. Fast zooms keep their
  frame rate, because tile rasterization limits them.
- 🐛 Curved street names blinked while zooming: between two placement
  passes (and while fading out) a label was re-checked against
  `text-max-angle` at every frame's zoom and dropped, with nothing drawn,
  whenever its bend tipped over the limit — Schmuzerstraße in Munich
  blinked two dozen times per zoom sweep. The bend is now only judged by
  a placement pass, and a label already on screen gets a little more
  leeway there than a newcomer.
- 🐛 Zooming out made street names vanish at full opacity with no fade:
  once the text grew longer than its stretch of road, both the label and
  its fade-out ghost failed to lay out. Such a label is now drawn
  straight at its anchor until the next placement pass, and fades out
  from there.
- 🐛 Icons showed hairlines along their edges in the colour of whichever
  icon sat next to them in the sprite sheet, such as a blue line beside
  the hotel bed on MapTiler styles. Sheets pack icons edge to edge, and
  an icon drawn magnified or at a fractional position was sampled half
  a texel into its neighbour. `StyleReader` now repacks the sheet with
  a transparent gutter around every icon, as MapLibre does.
- 🐛 A street name on a road that turns back on itself, such as
  Petersplatz in Munich looping round its church, was drawn with the
  letters past the turn upside down. `text-max-angle` only limits the
  turn between neighbouring letters, which a smooth hairpin never
  exceeds. A kept-upright label is now dropped when any letter would
  turn more than 30° past vertical on screen.
- 🐛 A legacy `{"stops": …}` function in `text-field` or `icon-image`
  returned its outputs (and its `default`) verbatim, so a style staging
  labels by zoom
  (`[[14, "{name:latin}\n{name:nonlatin}"]]`) drew the template itself
  as the label. Tokens in stop outputs are now expanded, as MapLibre
  does.
- 🐛 Legacy stop functions over non-interpolatable values (strings, such
  as a zoom-staged `text-field` or `icon-image`) switched to the next
  stop's value halfway between the stops instead of at the stop, half a
  zoom level early.

## 2.9.0

Icons finally rotate with their roads, street names stop doubling up and
floating off junctions, an idle map stops draining the battery, and the
README got shorter.

- 🎨 **`icon-rotate` and `icon-rotation-alignment`** are now read;
  before, neither was parsed or applied, so every icon drew axis-aligned
  regardless of style or line direction — most visibly
  `road_oneway`/`road_oneway_opposite`, whose arrows always pointed to
  the top of the screen instead of the street's actual direction. A
  line-placed, map-aligned icon rotates to the line's on-screen angle
  plus `icon-rotate`; point icons with explicit map alignment follow the
  camera bearing. Rotation also carries `icon-anchor`/`icon-offset` and
  uses the rotated extent for collision and fade bounds.
- 🐛 A `symbol-placement: line`/`line-center` layer was placing an anchor
  for *any* Point feature it saw, falling back to point placement instead
  of the MapLibre behaviour of skipping geometry it can't walk a line
  over. `transportation_name`'s single-vertex junction-destination points
  (e.g. "Lazdynai") rendered as if they were street names, floating off
  any actual street, near trunk/motorway interchanges.
- 🐛 A street split across many features — one per OSM way, one per class
  layer (`highway-name-major`/`-minor`/`-path`) — got its own label
  anchor per feature, and the collision pass only rejects *overlapping*
  boxes, so 2-5 copies of the same name a few dozen pixels apart all
  survived. Placement now drops a new anchor whose text already has one
  within `symbol-spacing / 2` along the same road — the two carriageways
  of a motorway, neighbouring switchbacks and parallel same-named roads
  sit beside each other and keep their labels. The final screen-space
  placement shares that exclusion zone between line symbol layers
  reading the same source layer, so the topmost candidate that is
  actually visible and fits wins; point and `line-center` placement
  remain unaffected.
- 🐛 An idle map with labels kept repainting every frame and re-running
  label collision every 150 ms, draining battery. The fade ticker now
  stops once the last owed placement pass has run. Setting
  `labelFadeDuration` to zero at runtime also clears any fade still in
  progress, so the ticker settles there too.
- 📚 The README says the same things in fewer words: sales-flavoured
  phrasing, filler and duplicated explanations are gone, and every
  section is tightened without dropping a single documented behaviour,
  option or caveat.

## 2.8.1

Zoom crossings stop stuttering and labels stop twitching: dashed-line
rasterization and the label collision pass were each spending whole
frame budgets in single frames, and city labels flickered, popped and
swapped while zooming.

- 🎨 **Labels hold steady while zooming**, two mechanisms at once.
  Fades are now tracked per label *sitting* (key + screen position)
  instead of one state per key, so labels sharing a key — every parking
  icon on a layer, every housenumber "12", same-named chain stores —
  fade in and out individually; before, whenever any copy was on
  screen, the others appeared and vanished as instant pops with no fade
  at all. And placement passes now prefer incumbents: a label on screen
  is never evicted by a same-layer newcomer (higher style layers still
  win), where previously each zoom crossing let the arriving level's
  re-ranked candidates push visible labels out and hand the space back
  half a level later — the visible→hidden→visible twitch. Measured on
  a city-centre zoom sweep of a symbol-heavy production style (the
  bench's new stability mode counts all three artefact classes):
  labels appearing at full opacity with no fade fell from ~125 to ~7
  per sweep, full-opacity labels vanishing with no fade from ~155 to
  ~13, blinks by a third to a half — at unchanged frame times, 120 Hz
  pinned.
- ⚡ **Dashed lines rasterize ~5× faster**: dash segments are now
  computed by walking the polyline coordinates directly instead of
  `PathMetrics.extractPath` per dash — which on a footpath-dense tile
  was thousands of engine calls and a `Path` allocation each. A single
  dense z15–16 tile could cost up to 20 ms of UI-thread time to record,
  felt as a hitch when zooming across the band where a style admits its
  path layers; the worst tiles now stay well inside a 120 Hz frame
  budget. Output is pixel-equivalent, dash phase still survives clip
  boundaries and display-tile seams.
- ⚡ **Label placement no longer storms during tile churn**: a tile
  publish forced a full collision pass on the next frame, so zooming
  across a symbol-heavy style's label gates re-ran the whole
  O(candidates) pass every few frames — a 10 ms+ UI-thread spike
  several times a second. Publishes now wait for the throttle's next
  due pass, at most one `labelFadeDuration` away (the window a new
  label's fade-in spans anyway), which on a 235-layer style cut
  over-budget frames during a z15 crossing from 6 % to 0.4 %. Newly
  published labels appear at the next pass instead of the next frame,
  and fade-outs start only at a pass: between passes a label whose
  instance was merely replaced (a republish, a level hand-over) keeps
  drawing at its held opacity instead of dipping and re-fading into
  itself.

## 2.8.0

Zoom-crossing artefacts: labels flashed, street names jumped along
their roads, zoom-outs shimmered background colour at the edges, and
the outgoing level outstayed its welcome. The arrival waves 2.7.0
introduced are gone; every label that holds a spot paints again, and a
cold zoom-out now paints from the tiles it just showed instead of the
background.

- ✨ **Zoom-outs substitute cached child tiles**: a display tile whose
  data had not arrived could only borrow a cached *ancestor* — good for
  zoom-ins, useless for zoom-outs, where the level just left lies below
  the pending tile, so a network-cold zoom-out (or a map reopened at a
  lower zoom than it last showed) sat on the bare background until the
  network answered. With no cached ancestor, the layer now composes the
  already-decoded descendant tiles — up to two levels down, possibly a
  partial cover — into a provisional image, each shrunk into its
  sub-square, until the tile's own data arrives.
- 🐛 **Labels no longer flash or pulse during a zoom gesture**: 2.7.0
  grouped arriving labels into waves that shared one opacity, so a label
  arriving while a fade was in flight waited, painting nothing, until
  that fade landed. Three things went wrong with that. A queued label
  sat at exactly zero opacity, where a single frame of lost placement
  took it below zero and dropped it — so it came back as a brand-new
  label and queued all over again, which during a gesture (tiles
  republish constantly) could repeat indefinitely: measured over 120
  frames, a label placed on 80 of them painted on 2. A steady stream of
  arrivals, which is exactly what a zoom sweep produces, could therefore
  only ever become visible when a wave started — one burst every
  `labelFadeDuration`, instead of a continuous fade-in. And a queued
  label kept the collision space it had won while painting nothing, so
  for up to a full fade duration there was a hole in the map that
  nothing else was allowed to fill. Arrivals fade in on their own clocks
  again, as they did before 2.7.0, and a label paints on every frame it
  is placed on. `labelFadeDuration` goes back to meaning only how long a
  fade takes — it is no longer also a delay before one starts.
- 🐛 **Street names no longer jump along their road at a zoom
  crossing**: along-line labels are re-spaced per zoom level, so the
  arriving level's copy of a street name genuinely sits somewhere else —
  up to half the `symbol-spacing` away on a straight road — and because
  the label fade tracked one opacity per name, the new position
  inherited the old one's full opacity: the name teleported (or showed
  a momentary duplicate that then hard-cut away) on every crossing,
  with the provisional ancestor-data layout adding a third position on
  the way. Along-line fades are now tracked per sitting position: a
  moved label cross-fades — the old position eases out where it was
  while the new one fades in — and a label that only drifted a few
  pixels (simplification noise, a provisional→final swap, seam twins)
  still resumes its fade state exactly as before. A fading street
  name's ghost also now draws at the position that is fading rather
  than at the name's topmost repeat on screen. Point labels — places,
  POIs — are unchanged: their anchors are world-stable, and their
  position-free fade identity is what keeps a crossing blink-free.
- 🐛 **Zooming out no longer shimmers the background colour at the
  edges**: the ring of tiles a zoom-out exposes was served instantly
  from the finished-tile cache and then faded in anyway — over the bare
  background, since nothing lies beneath newly exposed ground — a
  rhythmic 150 ms dip on every crossing of a zoom threshold. A cached
  tile now fades only when retained imagery beneath it gives the fade
  something to cross-fade over; with nothing beneath, ready imagery
  simply appears. Freshly rendered tiles keep their fade-in, and a
  reopened map now shows its cached screenful at full opacity
  immediately.
- 🐛 **The outgoing zoom level is released as soon as the new one is
  ready**: the check that drops it used to run only on rebuilds, and a
  rebuild needs a camera change — so ending a pinch left the whole
  previous level (its tile objects, pinned label lists and image
  handles) in memory, painted invisibly beneath the map on every frame,
  until the next gesture. Readiness is now also checked when a tile
  publishes and on the fade tick that completes the last fade-in.
- 🧹 The wave bookkeeping is deleted rather than tuned, and removing it
  costs nothing measurable. Benchmarked back to back on a dpr-3 phone
  oscillating across a POI threshold ~7 times a second, UI-thread frame
  time is *better* without it (99th percentile 6.67 ms → 4.93 ms, max
  7.84 → 5.97) and the raster thread it was meant to relieve moves from
  1.63 ms to 1.93 ms at the 99th percentile — against an 8.3 ms budget
  that neither arm ever exceeded. The frame-time win in 2.7.0 came from
  the cache sizing and the pump slicing, both of which are untouched and
  still measure 0 re-layouts and 0 re-rasterizations across a crossing.

## 2.7.0

Zoom crossings on label-dense maps: the finished-tile cache now sizes
itself for the device, and the label work a crossing pays for is spread
across frames instead of landing in one.

- ✨ **`rasterCacheMaxBytes` sizes itself** (`VectorTileLayer.autoRasterCacheBytes`,
  the new default): the budget is computed from the live viewport and
  device pixel ratio — 2.5 screenfuls of finished tiles, clamped to
  64–256 MiB — instead of a fixed 64 MiB. Pass a byte count to pin it;
  `0` still disables.
- ⚡ **Crossing a zoom threshold no longer re-renders the level it
  returns to**: one display tile costs `(256·dpr)²·4` GPU texture bytes
  and a phone screenful is 25–35 tiles, so a single zoom level runs to
  ~80 MiB on a large dpr-3 phone — against which the old fixed 64 MiB
  default held **0.81 of a level**. The cache could not hold even the
  screen in front of it, so zooming in and out across a threshold
  evicted the level it was about to return to and re-rendered
  everything, every crossing. Measured on a dpr-3 phone oscillating
  across a POI threshold ~7 times a second, an 8-second window went
  from ~1200 re-rasterizations and ~1200 re-layouts to **zero**, frames
  over the 120 Hz budget from 4.7% to **0%**, and the frame rate from
  115 to a pinned 120 fps.
- ⚡ **The label shaping that a zoom crossing pays for is now spread
  over frames**: extracting a tile's label candidates costs well under a
  millisecond, but *shaping* their text costs 2–9 ms on a dense city
  tile — several times the render pump's whole per-frame budget, which
  until now was checked only between jobs and so could not interrupt
  one. A dozen such tiles land per crossing. The symbol phase is now
  resumable: it shapes in slices, yields when the frame's budget is
  spent, and resumes on the next tick, publishing the tile only once the
  whole batch is shaped (a half-shaped tile handed to the label pass
  would simply be shaped during paint instead, where there is no budget
  at all). Measured over one screen of real city tiles, the worst pump
  tick drops from ~9 ms to ~4 ms and no tick exceeds the budget, for the
  same total work. Meanwhile the previous level's labels keep covering
  the tile, as they already did between its raster and its symbols.
- ⚡ **Returning to a cached zoom level no longer shapes a screenful of
  labels in one frame**: a finished-tile cache hit is served
  synchronously inside `build`, and the grid loads every tile of the
  arriving level in one pass, so the shaping it owed — the text caches
  are not part of what is cached — all landed in a single frame,
  outside every budget the layer has. It now goes through the render
  pump like any other symbol work.
- ⚡ **Labels fade in in waves**: tiles finish one per frame, so a
  screen's labels used to arrive over tens of frames, each starting its
  own fade — and since every distinct label opacity is drawn through its
  own translucent layer, whose bounds are the union of the labels in it,
  a crossing could be drawing through up to seven effectively
  full-screen `saveLayer`s at once. Labels arriving while a fade is in
  flight now join the next wave instead of starting their own, so
  everything fading in shares one opacity and the peak drops from seven
  layers to two. A label can now wait up to `labelFadeDuration` before
  it starts fading in; one appearing on a quiet map still starts
  immediately. (Honest scope: on the dpr-3 phone this was measured on,
  raster-thread time was already low either way — under 2.5 ms at the
  99th percentile, with no frame over budget — so this is a reduction in
  render passes and a steadier fade, not the source of the frame-time
  win above.)

## 2.6.2

Surviving an app backgrounding on iOS.

- 🐛 **Magenta tiles after resuming an app**: iOS revokes GPU access
  while an app is in the background, and Impeller fills a texture whose
  Metal work was rejected with solid magenta rather than failing — so a
  tile rasterized on the way out or on the way back in returned a
  perfectly ordinary-looking image that was pure magenta, and the
  process-wide finished-tile cache then served it for the rest of the
  session. The layer now watches the app lifecycle: it stops rasterizing
  from `inactive` onwards (parking the work rather than dropping it),
  and on the way back it discards the finished-tile cache, the
  raster-source images and the pattern stamps, then re-rasterizes what
  is on screen. Recovery reads no network and decodes nothing — the
  geometry never left the Dart heap — and the old imagery stays up until
  its replacement lands, so there is no blank frame. A map screen
  rebuilt during the return is covered too: the "has been away" mark is
  process-wide, not per layer. This works around an engine gap rather
  than fixing it — Impeller parks an async `Picture.toImage` snapshot
  while the GPU is disabled but rasterizes `Picture.toImageSync`
  regardless — so it is written to be deleted once
  [flutter#191255](https://github.com/flutter/flutter/issues/191255)
  lands.

## 2.6.1

Documentation only — the style support section, rewritten to be
scannable. The library is unchanged from 2.6.0.

- 📚 **Style support**: layer types are a table with a row per type,
  icons and expressions sit together as the reference block they are,
  and the label behaviour becomes a Labels subsection of bold-led
  bullets instead of five dense paragraphs — with the zoom-handover
  guarantees split out from the general fade rule, since they answer a
  different question. No behaviour claim changed.

## 2.6.0

Everything a third-party tile source needs: providers can now be
substituted into a hosted style, opt out of the disk cache, and coalesce
their own requests — enough that
[`flutter_map_vector_tiles_mbtiles`](https://pub.dev/packages/flutter_map_vector_tiles_mbtiles)
adds MBTiles archives without this package taking on SQLite. Labels also
hold the spot they are sitting on across a zoom crossing.

- ✨ **Bring your own provider**: `StyleReader(resolveProvider: …)` swaps
  in a provider for any source by id, so a local archive can back a
  hosted style while that style still supplies the theme, sprites and
  attribution. Returning null falls through to the style's own URL, and
  it applies to raster sources too. This replaces the need for per-format
  URL schemes: a device-absolute path is not something a portable style
  document can name.
- ✨ `SingleFlight` is exported, so a provider outside this package can
  coalesce concurrent loads the same way the built-in ones do rather than
  hand-rolling an in-flight map.
- ⚡ Providers backed by local storage no longer duplicate their tiles
  into the on-disk cache, or leave a zero-byte marker for every
  coordinate they do not cover. Opt a custom provider out with the new
  `VectorTileProvider.cacheBytesToDisk`; `MemoryVectorTileProvider`
  already does. The opt-out covers reads as well as writes, so an entry
  written before a source became local cannot shadow it.
- 🐛 Street names no longer flip to the other side of their street, and
  labels at a `text-variable-anchor` no longer hop, at the moment a zoom
  level hands over or a tile is re-rendered. The choices a label makes
  when it is placed — which anchor it sits at, which way it reads — were
  kept on the symbol instance, and a new zoom level's copy of a street
  is a new instance: it decided again from scratch, at full opacity,
  with no fade to cover the change. They are now remembered per label
  and position, so the arriving copy inherits what the label it replaces
  was sitting on.
- 📚 The offline documentation now points at a real MBTiles
  implementation instead of describing one you would have to write.

## 2.5.0

Labels that hold still. Every appearance and disappearance animates
through one per-label fade, and which labels win their space is decided
on a timer instead of on every frame — so gestures no longer flicker
labels out and back, or walk them around the map.

- ✨ **Per-label fades**: `labelFadeDuration` now drives one fade state
  per label *identity* (layer, text, icon) instead of one per tile
  cohort — rising while the label is on screen, falling once it no
  longer is, whatever the cause. Labels fade in when a tile arrives,
  when they win collision space mid-gesture, or when panning brings
  them in; they fade out when the tileset stops carrying them at the
  next zoom, when denser labelling crowds them out, or when a zoom
  crossing cuts their layer at its `minzoom` — cases that used to pop
  in one frame. A departing label frees its space immediately, so its
  replacement crossfades in over it rather than popping in when the
  fade ends, and a label mid-fade that comes back resumes from its
  current opacity instead of restarting.
- 🎨 Labels ramp out over the last quarter zoom level before their
  layer's declared `maxzoom` instead of snapping away, and ramp back in
  when you zoom out across it. `minzoom` gets no zoom-based ramp — it
  is inclusive, so one would leave a `minzoom: 14` layer invisible on a
  map resting at exactly zoom 14 — but crossing it now eases labels out
  through the time-based fade above.
- ⚡ Frames between two collision passes lay out only the labels that
  are on screen, skipping the candidates that lost — most of them on a
  dense screen — and reserve no collision space at all.
- 🐛 Labels no longer wink out for a moment and return while you zoom.
  Collision was re-decided on every painted frame, and label boxes scale
  with the zoom, so every brush past a neighbour was acted on: a label
  lost its spot for a few frames and took it straight back. The
  collision pass now runs once per `labelFadeDuration` (at most every
  300 ms) and its decision is held in between, with the labels allowed
  to overlap for those frames — the trade MapLibre makes. Labels from a
  tile that just landed still place immediately.
- 🐛 Labels no longer wander while you pan. A name that can be drawn
  from more than one feature — a street label on both carriageways, or
  the same name coming from two zoom levels — jumped between them as
  their screen order changed; a label with `text-variable-anchor` hopped
  to its second anchor and back when a neighbour brushed past; and a
  road running near vertical flipped its label's reading direction on
  alternate frames, mirroring it (and any perpendicular `text-offset`)
  to the other side of the street each time. Each of those choices is
  now kept from the previous placement unless it genuinely stops
  fitting.
- 🐛 Labels no longer blink — or visibly fade into themselves — when
  you cross a zoom level. Crossing one replaces the whole display level
  with new tiles whose labels used to carry fresh fade state, so a
  label present at both levels could be re-faded against its own
  still-visible copy, with collision deciding between the two on a
  sub-pixel anchor difference. The two copies now share one fade state
  by construction: whichever wins collision draws at the same opacity,
  and the swap is invisible.
- 🐛 Street names no longer flash up in the moment between a zoom-out
  crossing and the new level's tiles arriving. The crossing cuts whole
  symbol layers at their `minzoom` (POIs, typically), and the space
  their labels held went to whatever the outgoing level had been
  suppressing — street names never previously on screen appeared, only
  to be faded straight back out. An outgoing level is now pinned to the
  labels that were actually visible: it keeps them on screen until the
  new level covers them, but can no longer introduce new ones.

## 2.4.0

What a full review of 2.3.0 turned up: tiles honour their freshness
deadline again, the finished-tile cache stops stranding textures across
map opens, and labels switch exactly at the zoom their layer declares.

- ✨ **`SpriteAtlas.signature`**: a sprite sheet now identifies its
  content — the URL `StyleReader` loaded it from, or its layout for a
  hand-built atlas — and `SpriteAtlas` accepts an optional `cacheKey`.
- 🎨 Stroked polygon outlines keep the corner at a ring's first vertex
  when clipped at deep zoom. The two halves of the contour were stroked
  separately, so butted end caps left a notch there.
- 🎨 Labels appear and disappear at exactly their layer's `minzoom` and
  `maxzoom`. The threshold was tested against a zoom rounded to 1/8 of a
  level, so labels could switch up to 1/16 of a level early or late.
- ⚡ Reopening a map over the same style paints from the finished-tile
  cache as documented. Its key changed on every style read, so styles
  with sprites — nearly all of them — re-rendered every open, and each
  open stranded the previous one's textures for the process lifetime.
  The number of retained caches is now bounded as well.
- ⚡ Fading labels draw through layers bounded to what they cover,
  instead of a full-screen offscreen pass per opacity step per frame.
- ⚡ Tiles held over from the previous zoom level release their
  cross-fade underlay at once, and render jobs queued for a tile that
  leaves the viewport are dropped rather than waiting for the pump —
  both used to hold a full tile texture longer than it was needed.
- 🐛 An expired tile whose cached bytes are corrupt is refetched. It was
  served, failed to decode, and every retry re-read the same bad entry,
  so the tile stayed blank until the cache evicted it.
- 🐛 A tile the source reports missing is re-checked when the
  revalidation meant to confirm that could not reach the source. A
  single failed request used to hide the tile for the whole session.
- 🐛 A background revalidation is no longer lost to a tile load that was
  already in flight: the older load could finish first, publish the
  replaced content and make the reload look like a no-op.
- 🐛 Content replaced by a revalidation can no longer be written back
  into the cache that revalidation just invalidated by a render job
  queued before it.
- 🐛 Display tiles served from the finished-tile cache are revalidated
  too. They never reach the tile stores, so `diskCacheTtl` did not apply
  to them for as long as they stayed cached.
- 🐛 A retry no longer replaces imagery that has already arrived. It
  could flip a finished tile back to loading and — when the retry
  recovered nothing — leave it there, pinning the previous zoom level's
  tiles and labels on screen.
- 🐛 Labels held over from the previous zoom level no longer stay hidden
  for several frames when a visible tile is re-rendered mid-transition.
- 🐛 A `labelFadeDuration` shorter than a millisecond no longer throws
  during paint, and a fade no longer spends its first frame invisible.
- 🐛 Setting `rasterCacheMaxBytes` to `0` at runtime releases the
  textures actually being held; changing the style in the same rebuild
  made it clear a different, empty cache instead.
- ✈️ Browsing an expired area offline no longer starts a request per
  cache miss: failed revalidations are throttled. Failed *loads* still
  are not, so stale tiles keep painting.
- ✈️ Tiles that finish downloading while a map is closing are written to
  the disk cache instead of dropped, so reopening does not refetch them.
- 📚 The README now documents the public API it never mentioned:
  tappable attribution links (`StyleAttribution.spans` /
  `AttributionSpan.url`), the exceptions `StyleReader.read()` and
  `PmTilesVectorTileProvider.open` throw, the full option sets of
  `NetworkVectorTileProvider` and `open()` (headers, zoom clamps,
  retries, custom `http.Client`), `StyleReader.httpClient`, and manual
  `RasterTileSource` wiring for raster imagery.
- 📚 `VectorTileLayer.clearMemoryCache()` is now covered in the README and
  the architecture guide — it had been public since 2.2.0 with no mention
  outside its dartdoc.

## 2.3.0

Smooth zooming where labels live: text is shaped once and scaled,
zoom-level crossings stagger their work, finished tiles are cached for
instant re-crossings — plus expired tiles that paint instantly and
refresh in the background, deep-zoom performance in dense cities, and
pub.dev gallery screenshots.

- ✨ **Finished-tile cache** (`rasterCacheMaxBytes`, default 64 MiB,
  0 disables): rasterized display tiles and their symbols are kept in a
  process-wide LRU, so zooming out and back in — or reopening a map on
  the same style — swaps the level back in instead of re-rendering it.
  These are GPU texture bytes (~1 MiB per tile at devicePixelRatio 2,
  ~2.25 MiB at 3); the default holds roughly two phone-screen zoom
  levels at dpr 2. `VectorTileLayer.clearMemoryCache()` releases it.
- ✨ **Label fade-in** (`labelFadeDuration`, default 150 ms, 0 restores
  the old instant pop): newly appearing labels and icons now fade in,
  masking the pop when a zoom level first shows symbol layers. Fading
  labels reserve their full collision space, so placements never shift
  mid-fade.
- ✨ **Stale-while-revalidate tiles**: disk-cached tiles older than
  `diskCacheTtl` are no longer refetched *before* they can paint —
  the expired tile is shown immediately and revalidated in the
  background. When the server returns changed data the tile
  cross-fades to the new imagery; when the fetch fails (e.g. offline)
  the old tile simply stays. Previously the map held back such tiles
  for the full network round-trip (plus retries) and fell back to the
  expired copy only after it failed.
- 🎨 A re-rasterized tile that replaces visible imagery (background
  refresh, a source recovered by a retry, provisional→final) now keeps
  the previous raster underneath while the new one fades in, instead of
  fading in over the map background.
- ⚡ **Scale-invariant text shaping**: label text used to be re-shaped
  (two `TextPainter.layout` passes per label, inside the paint phase)
  roughly every 0.1 px of a `text-size` zoom ramp — a full-screen
  re-shape ~10× per pinched zoom level, felt as stutter wherever labels
  were visible. Text is now shaped once at a 16 px reference size and
  drawn through the canvas transform, which keeps it vector-crisp at
  every fractional zoom; `text-opacity` and `text-halo-width` ramps
  re-shape a bounded handful of times per label ever instead of per
  zoom step. The per-frame style memo compares evaluated primitives, so
  a pinch frame no longer builds cache-key strings per symbol.
- ⚡ **Two-phase zoom crossings**: crossing an integer zoom used to
  rasterize geometry *and* extract symbols for every tile in one
  un-preemptible job each, and the first frame with new labels shaped
  all their text inside the paint phase — the visible stutter at the
  zoom where text and icons appear. Rasters and symbol extraction are
  now separate budgeted jobs (geometry for the whole viewport lands
  first, labels follow a frame or two later), text shaping is prewarmed
  in the same budgeted tick that publishes a tile's symbols, and the
  retained-level label bookkeeping is memoized instead of recomputed
  per frame during transitions.
- ⚡ **Overzoom culling and clipping**: zoomed past the source's
  maxzoom (z15+ for typical OpenMapTiles sources), every display tile
  used to re-process *all* features of its data tile for every style
  layer — in a dense city that meant millions of filter evaluations and
  full-tile path building per zoom crossing, and dash/line-pattern cost
  that grew 4× per zoom level. Features are now rejected on
  decode-time bounds before any expression work, and geometry is
  clipped to the tile's visible window from two levels of overzoom,
  with dash and line-pattern phase preserved across tile seams. A dense
  city tile at z20 over z14 data rasterizes ~80× faster in the bundled
  benchmark (85 ms → 1 ms).
- ⚡ Along-line label anchors are enumerated only within the display
  tile's window (their global spacing is kept, so labels never shift
  between tiles), and symbol layout skips features outside the tile
  before evaluating any style expressions — previously every display
  tile scanned every POI, house number and road of the whole data tile.
- ⚡ `line-gap-width` casings no longer allocate a full-tile offscreen
  buffer per feature — the compositing layer is bounded to the stroked
  path, which in a city of casing-styled roads was a large hidden
  raster-thread cost.
- ⚡ Smooth labels during pinch zoom in dense areas: the label pass now
  evaluates at a zoom quantized to 1/8-level steps and the text/glyph
  caches grew (800→2500 and 1500→4000 entries). Previously any
  fractional zoom change invalidated every label's cached style on
  every frame, and a dense city screen overflowed the text cache and
  re-laid-out every label every frame.
- 🐛 **Labels respect their layer's zoom range continuously**: zooming
  out toward a symbol layer's `minzoom`, street names used to burst on
  all at once just before the threshold and then all vanish together —
  the range was only checked at integer tile zoom, so labels (including
  the retained previous level's) kept painting until the tile grid
  flipped. The label pass now enforces `minzoom`/`maxzoom` every frame
  at the fractional style zoom, exactly where the style author set the
  cut.
- 🐛 Text whose `text-size` ramps toward zero is skipped instead of
  inflated to a 4 px floor — the near-invisible labels used to flood
  the collision grid at the bottom of the ramp (the other half of the
  burst). Text sized between 1 px and 4 px now draws at its true size.
- 🐛 Symbol layers with a fractional `minzoom` (e.g. 14.5) now appear
  at exactly that zoom when zooming in, instead of one whole zoom level
  late.
- 🐛 When current- and previous-level copies of a label tie for the
  same spot during a zoom crossing, the current level now wins
  deterministically instead of the winner flickering between the two.
- 📦 The pub.dev page now shows three screenshots (`screenshots/`), framed
  in an iPhone bezel: Munich in OpenFreeMap Liberty, Zermatt with an Esri
  hillshade raster blended into the vector style, and Munich in the dark
  Fiord style.
- 🧹 DevTools timeline events (`VT render pump`, `VT rasterize`,
  `VT symbols`, `VT labels`) around the render pipeline's UI-thread
  stages, for profiling zoom behaviour.
- 🧹 The example app draws its attribution as a rounded translucent
  pill centered at the bottom of the map instead of a flush white bar
  in the bottom-right corner.

## 2.2.0

Mapbox-hosted and header-authenticated styles now load, over a broad
correctness and performance pass.

- ✨ `StyleReader` now actually resolves `mapbox://` URIs — style ids,
  sprite bases and bare tileset ids expand to their `api.mapbox.com`
  equivalents with `apiKey` as the access token. The capability was
  documented but never implemented.
- ✨ `StyleReader` accepts `headers`, sent with the style, TileJSON and
  sprite requests and forwarded to the created tile providers — style
  loading now works end-to-end against header-authenticated services.
- ⚡ MVT tile decoding is about twice as fast (measured 2.0–2.3× on
  real tiles): geometry vertices accumulate into a reusable typed-data
  scratch buffer instead of a growable `List<double>`, which boxed
  every coordinate on the VM.
- ⚡ PMTiles tile blobs are no longer gzip-inflated on the UI isolate
  on native platforms: the worker isolate inflates them just before
  decoding (0.5–3 ms per tile that used to compete with the frame
  budget while panning on a cold cache), and the disk cache now stores
  the smaller compressed form. As a side effect, servers that send
  gzip-compressed MVT without declaring it now decode instead of
  failing. Feature properties are also filtered during decoding
  instead of being fully materialized and then trimmed.
- ⚡ Tile bytes travel lighter: downloaded tiles are no longer copied a
  second time before decoding, tiles a source has said don't exist
  (oceans, sparse zooms) are remembered on disk instead of being
  re-requested every app session, the offline fallback reads the disk
  once instead of probing existence first, and PMTiles leaf-directory
  caching is bounded by bytes rather than entry count alone.
- ⚡ The style engine does far less work per evaluation: zoom-only
  paint properties (pure zoom ramps — the most common shape) are
  detected at compile time and memoized against the zoom, so a tile
  pass evaluates each once instead of per feature; parsed CSS colours
  are cached; legacy `in` filters use set lookups instead of linear
  scans; literal `get`/`has` keys read the property map directly;
  operator dispatch moved from evaluation to parse time; exponential
  ramps precompute their per-interval `pow` factors; and legacy
  `{token}` templates are split once instead of regex-replaced per
  feature.
- ⚡ Less per-frame and per-feature work: zoom-only line layers resolve
  their stroke style once per tile instead of per feature, circle
  paints are built per feature instead of per point, literal list
  properties (fonts, offsets, dash arrays) are converted once at parse
  time, each symbol's text style is re-evaluated only when the zoom
  changes instead of every frame, the label collision index no
  longer allocates an iterator per collision box, curve-safety of
  label text is computed once per symbol instead of re-scanned per
  frame, the label pass sorts the per-frame symbol list in place
  instead of copying it first, and grid maintenance (visible-key
  enumeration and sorting) is skipped on the ~95% of gesture frames
  where the integer tile bounds are unchanged.
- 🐛 Coalesced tile loads no longer inherit the first requester's
  cancellation: a display tile disposed mid-flight (panned away,
  zoomed past) used to cancel the shared load and leave every other
  tile waiting on it permanently blank until recreated. Loads now poll
  a token joined over *all* waiters — cancelled only when nobody is
  left — in both tile stores and both network providers.
- 🐛 Tiles whose source failed transiently (network loss, 5xx) now
  retry: visible tiles re-request missing sources a bounded number of
  times, just past the stores' failure throttle, instead of staying
  blank or partial until the zoom level changes. Already-rendered
  content is not re-rasterized when a retry recovers nothing.
- 🐛 A raster tile load could return no image despite succeeding when
  the decoded image was evicted by a concurrent load in the same
  instant; callers now receive a handle that cannot be evicted out
  from under them.
- 🐛 On devices where isolate spawning fails, the decode pipeline now
  falls back to the event loop permanently instead of hanging every
  tile enqueued after the first batch; a decode isolate killed by the
  OS no longer strands its tile and shrinks the pool — it is replaced
  and the tile retried.
- 🐛 Turning `showLabels` on now lays out labels on the tiles already
  on screen (they used to appear only on tiles loaded afterwards), and
  changing `sprites` re-rasterizes live tiles so fill/line patterns
  from the old atlas don't linger. Neither refresh refetches or
  re-fades anything.
- 🐛 MVT decoding: a packed field ending in a continuation byte now
  fails as a decode error instead of silently reading past the field —
  which could render corrupt geometry — or crashing at the buffer end;
  and negative `int_value` properties (10-byte varints) decode to the
  correct negative number on web instead of a garbage positive one.
- 🐛 The label painter's text and glyph caches now dispose their
  `TextPainter`s on eviction and teardown instead of leaking the native
  paragraph memory (flagged under Flutter leak tracking; panning across
  label-dense areas grew it unboundedly).
- 🐛 Legacy `interval` functions evaluated exactly on a middle stop
  returned the previous band's output (wrong style values at every
  integer zoom boundary); they now select the greatest stop ≤ input,
  matching MapLibre.
- 🐛 Legacy `identity` functions now return the feature property's raw
  value; they — like every stop-less legacy function — used to be
  silently compiled to a constant raw JSON map, making typed paint
  properties fall back to their spec defaults with no warning.
  Uncompilable function shapes now degrade with a parser warning.
- 🐛 A tile property carrying `Infinity` no longer crashes the layer
  when stringified into a `text-field` token.
- 🐛 `MemoryVectorTileProvider` no longer defaults every instance to
  the same `cacheKey`: two providers bundling different regions shared
  decoded-tile and disk cache entries, rendering one region's tiles
  inside the other. The default key is now derived from the tile set
  (deterministic, so identical data still shares); pass an explicit
  `cacheKey` to control sharing. Disk entries cached under the old
  constant key are re-fetched once.
- 🐛 `VectorTileLayer.clearMemoryCache` during an open map no longer
  orphans the caches that in-flight loads keep refilling — refilled
  entries used to be unreachable by every later clear (a bounded
  `ui.Image` leak, worst on exactly the memory-pressure path the call
  serves). `memoryCacheMaxBytes` now actually applies when the shared
  cache for a source already exists (latest layer wins, including via
  `didUpdateWidget`); it used to be fixed by whichever layer mounted
  first in the process.
- 📦 pub.dev topics retagged for discoverability: `map` replaces
  `maps` (the topic page the flutter_map ecosystem actually uses) and
  `pmtiles` replaces `mvt`.

## 2.1.1

Style attribution and MVT decode performance.

- ✨ **Style attribution**: `Style.attributions` exposes what the style's
  sources (or the TileJSON they point at) declare, deduplicated and in
  document order. Attribution is HTML by convention, so each
  `StyleAttribution` carries the flattened `text` for a plain `Text`
  widget and the `spans` — text plus link — if you want it tappable. A
  source's own `attribution` overrides its TileJSON's, as in MapLibre.
  The example app now shows this instead of a hardcoded string.
- ⚡ Zigzag decoding is branchless again, recovering the ~5% of
  whole-tile decode time that 2.0.0's web-safe rewrite spent on
  mispredicted branches. Output is unchanged and still bit-identical
  between native and web; a latent wrong-sign overflow at the int64
  maximum is fixed as a side effect.

## 2.1.0

PMTiles support: Protomaps-style single-file tile archives now work.

- ✨ **PMTiles v3 archives**: styles with
  `pmtiles://https://…/planet.pmtiles` source URLs load out of the box,
  and `PmTilesVectorTileProvider.open(url)` serves any archive directly.
  Tiles come from HTTP range requests — the header and root directory
  are fetched once, leaf directories are LRU-cached, and each tile costs
  at most two range requests. Works on all six platforms; on web the
  archive host must allow ranged CORS requests, and gunzip uses the
  browser's native `DecompressionStream`. Archives with brotli or zstd
  internal compression are rejected with a clear error (gzip and
  uncompressed are supported — Protomaps builds ship gzip).
- The source's `minzoom`/`maxzoom` in the style override the archive
  header, matching the behaviour of TileJSON sources.

## 2.0.1

Real-world style compatibility: ArcGIS/Esri `root.json` styles now work.

- 🐛 Relative tile URL templates from TileJSON documents now resolve
  against the TileJSON URL instead of the style URL. ArcGIS vector tile
  services (`…/VectorTileServer/resources/styles/root.json`) declare
  their source as `"url": "../../"` with a relative
  `tile/{z}/{y}/{x}.pbf` template, which previously produced 404s for
  every tile.
- 🐛 Relative tile templates no longer break on `{z}`/`{x}`/`{y}`
  placeholders: URL resolution percent-encoded the braces to `%7Bz%7D`,
  defeating placeholder substitution.
- 🐛 `{key}` is now substituted in TileJSON source URLs
  (`"url": "https://…/tiles.json?key={key}"`), not only in the style
  URL and the tile templates.
- 📚 The README provider table now lists ArcGIS/Esri and self-hosted
  servers as verified (Esri `World_Basemap_v2`, MapLibre demo tiles)
  and documents that Protomaps `pmtiles://` archives are not supported.

## 2.0.0

The layer now runs on Flutter web.

- 🌐 **Web support**: rendering, styles, labels and raster sources work
  identically in the browser (CanvasKit/Skwasm renderer — the default
  since Flutter 3.29; the removed HTML renderer lacks
  `Picture.toImageSync`). Tile decoding runs on a yielding event-loop
  queue instead of worker isolates (`concurrency` is ignored), and
  there is no persistent cache on web: `cachePath`, `diskCacheTtl`,
  `diskCacheMaximumSizeInBytes` and `StyleReader(cache: …)` are no-ops
  there — tiles and the style bundle rely on the in-memory caches plus
  the browser's own HTTP cache, so the disk-backed offline behaviour
  remains native-only. Style, TileJSON, sprite and tile hosts must send
  `Access-Control-Allow-Origin` (MapTiler, OpenFreeMap and Stadia do).
- 💥 **Breaking**: the `cacheFolder` parameter
  (`Future<Directory> Function()?`) on `VectorTileLayer` and
  `StyleReader` is now `cachePath` (`Future<String> Function()?`), so
  the public API no longer carries a `dart:io` type. Migration:
  `cacheFolder: () async => dir` becomes
  `cachePath: () async => dir.path`; if you never passed `cacheFolder`,
  nothing changes — cache locations and defaults are identical, and
  existing on-disk caches are reused as-is.
- 🐛 MVT varint and zigzag decoding no longer relies on 64-bit bitwise
  operations, which JavaScript truncates to 32 bits — negative
  coordinate deltas decoded as huge positive values on web. Native
  results are bit-identical.

## 1.2.0

Two style features that used to be skipped now render.

- 🎨 `line-pattern`: the sprite is stamped along the line, rotated to
  the local direction and scaled so its height matches the line width
  (MapLibre semantics, data-driven patterns included). Per spec the
  pattern replaces `line-color` and `line-dasharray`; `line-opacity`
  still applies. A missing sprite falls back to the color stroke.
- 🛰️ Raster sources inside vector styles (satellite/hybrid imagery,
  pre-rendered hillshade tiles): `raster` layers draw their tiles at
  the correct position in the layer order. `raster-opacity`,
  `raster-brightness-min`/`-max`, `raster-contrast`,
  `raster-saturation` and `raster-hue-rotate` replicate MapLibre's
  fragment-shader math (including its factor curves and spin weights).
  Raster tiles share the tile disk cache, are decoded once and cached
  process-wide (released by `VectorTileLayer.clearMemoryCache()`),
  overzoom past the source maximum, respect the source `tileSize`
  (512/256) under `TileOffset`, and render in-memory ancestors as
  provisional imagery during zoom — the same lifecycle vector tiles
  get. `StyleReader` picks raster sources up automatically (inline
  `tiles` or TileJSON `url`); pass `style.rasterSources` to the new
  `VectorTileLayer.rasterSources` parameter.

## 1.1.0

Reopening a map is now nearly instant. Both caches used to die with the
layer, so every time a map screen was pushed it started from nothing.

- ⚡ The disk cache is awaited rather than raced. It initializes
  asynchronously — its directory comes from a platform channel — but tiles
  are requested on the very first frame, and the load path read it as a
  plain field that was still null. Every map open therefore fetched its
  opening screenful over the network, with the tiles already on disk. The
  stores now hold the pending cache and await it.
- ⚡ Decoded tiles are cached process-wide instead of per layer, so a
  reopened map paints without decoding anything again. Entries are keyed by
  source *and* by the properties the theme reads — two styles over one
  source do not share trimmed tiles — and are capped by
  `VectorTileLayer.memoryCacheMaxBytes` per key. They outlive the layer by
  design; `VectorTileLayer.clearMemoryCache()` releases them, e.g. from a
  memory-pressure handler.
- ⚡ `DiskCache` instances are shared per directory, so a second layer over
  the same folder reuses an initialized cache instead of setting up its own.
- 📝 `VectorTileProvider.cacheKey` now also identifies the in-memory cache.
  Providers serving different bytes must not share one.

## 1.0.0

First stable release: the public API is now considered settled and will
follow semantic versioning from here.

- ✨ `icon-color`, `icon-halo-color` and `icon-halo-width` are supported
  for SDF sprite sheets (see the rendering fix below).
- 🐛 The map no longer shakes while zooming and no longer slides out
  from under its labels while dragging. Tile rectangles are now made
  camera-relative in Dart before they reach the canvas: world pixel
  coordinates pass 2^24 around zoom 16, and the canvas transform is
  float32, so absolute coordinates were snapping the imagery onto a
  grid — 0.25 px at zoom 14, but 4 px at zoom 18 and 16 px at zoom 20.
  The label pass does its own float64 arithmetic, so the two drifted
  apart. This is why the artifacts only appeared when heavily zoomed
  in.
- 🐛 SDF sprites are rendered correctly instead of as dark blobs.
  Sheets flagged `"sdf": true` store a distance field in the alpha
  channel over flat RGB; they were being blitted directly, which
  painted the raw field. They are now thresholded and tinted, adding
  support for `icon-color`, `icon-halo-color` and `icon-halo-width`.
  Ordinary sprites are unaffected. Dark MapLibre styles are typically
  entirely SDF, which is why icons looked correct in light styles and
  wrong in dark ones.
- 🐛 `text-opacity` is now applied. Labels the style fades out are also
  no longer laid out at all, so they stop reserving collision space and
  suppressing the visible labels around them.

## 0.4.1

Nothing on screen disappears before its replacement is ready — the
blanking, flashing and dropped frames around zoom changes are gone.

- 🐛 The map no longer blanks and reloads moments after first paint:
  the async disk-cache initialization now attaches to the running tile
  stores instead of rebuilding them (which disposed every rendered
  tile).
- 🐛 No more flash on zoom level changes: the previous level's imagery
  is kept until the new tiles are rasterized *and* fully faded in —
  it used to be dropped mid-fade, dipping to the background color.
- 🐛 Labels no longer blink out on zoom level changes: the previous
  level's labels keep drawing wherever the new level has no label data
  yet (current-level labels win collisions as they arrive).
- ⚡ Smoother zooming: tiles are rasterized through a priority queue
  with a per-frame time budget (viewport centre first) instead of all
  in one frame. With warm caches, a zoom change used to rasterize the
  entire grid synchronously in a single frame, dropping frames.

## 0.4.0

Places you have already visited keep working without a network.

- ✈️ Offline support for recently visited places:
  - `StyleReader` now caches the style bundle (style.json, TileJSON,
    sprites) on disk with stale-while-revalidate: the cached copy is
    served instantly — including fully offline — and refreshed in the
    background once older than `refreshAfter` (12 h default). Opt out
    with `cache: false`.
  - Tiles: when a network fetch fails, an expired disk-cache entry is
    served instead of a blank tile. `diskCacheTtl` is now a freshness
    window — stale tiles are kept (up to the size cap, evicted oldest
    first) as the offline fallback instead of being deleted by age.
  - The default cache folder moved from the system temp directory to
    the application support directory, which the OS doesn't purge.
    Existing temp-dir caches are simply abandoned and refetched once.

## 0.3.0

Road labels now follow the curve of their line.

- ✨ Curved line text: road labels now follow their line glyph by glyph,
  with MapLibre semantics — `text-max-angle` (labels on too-sharp bends
  are not placed), `text-keep-upright` (reading direction flips so text
  is never upside-down) and `text-rotation-alignment: viewport`
  (horizontal shield text). Glyph spacing/kerning comes from the full
  string layout; per-glyph collision boxes; nearly straight labels are
  drawn as a single rotated string for speed.
- Scripts with contextual shaping (Arabic, Indic, Thai, …) fall back to
  straight placement so glyphs are never mis-joined; labels longer than
  their line are dropped instead of sticking out (matches MapLibre).
- Along-line labels no longer wrap to multiple lines.
- ⬆️ `latlong2` constraint widened to `>=0.9.1 <0.11.0`, so 0.10.x resolves.
  Still compatible with flutter_map 8.2.0+, which pins `^0.9.1` until 8.3.1.
- 🧹 Source reformatted with the Dart formatter (no behaviour change).

## 0.2.0

Denser labels and pattern fills, plus a parser fix that quietly broke
font stacks and label offsets in most real styles.

- ✨ `text-variable-anchor` + `text-radial-offset`: labels try alternate
  anchors before being dropped on collision — dense areas keep far more
  POI and place labels visible (matches MapLibre behaviour).
- ✨ `fill-pattern` (and `fill-extrusion-pattern`): polygon fills render
  repeating sprite patterns (wetlands, glaciers, pedestrian zones),
  world-grid aligned across tile seams; missing sprites fall back to the
  color fill.
- 🐛 Bare literal arrays in style JSON (`text-offset: [0, 0.6]`,
  `text-font: [...]`, `line-dasharray: [2, 1]`, anchor lists) were
  mis-parsed as expressions and silently fell back to defaults —
  affected font stacks and label offsets in most real styles.
- `LabelPainter.paint` now returns the symbols that were actually drawn.

## 0.1.0

Initial release. 🎉

- `VectorTileLayer` for flutter_map ≥ 8 rendering MapLibre/Mapbox GL
  styles from MVT vector tile sources.
- Self-contained: built-in MVT decoder, style/expression engine
  (modern expressions + legacy filters/functions/tokens), sprite support.
- GPU-resident per-tile rasterization (`Picture.toImageSync`) with
  fade-in, ancestor-tile retention and provisional rendering from
  cached parent tiles (no white flashes on zoom).
- Screen-space label pass with global cross-tile collision, upright
  text under rotation, halo and sprite icon support.
- Worker-isolate decode pipeline with priority ordering and silent
  cancellation.
- Deterministic LRU memory caches (byte budgets) and TTL + size-capped
  disk cache.
- `StyleReader` for style.json / TileJSON / sprites with `{key}`
  substitution, tolerant of real-world provider quirks
  (MapTiler, OpenFreeMap, Stadia, ArcGIS, Protomaps).
- `TileOffset.maplibre` default for correct 512px-convention rendering.
