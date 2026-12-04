## Map numeric raster values to straight RGBA for previews and legends.
import std/[algorithm, math, options]
import ./[raster, rendering]
export raster, rendering

type
  ColorScaleKind* {.pure.} = enum
    linear
    logarithmic
    diverging
    thresholds

  ColorScale* = object ## A resolved scale in the source measurement units.
    scaleKind: ColorScaleKind
    stops: seq[float64]
    palette: seq[Rgba8]
    logMinimum, logMaximum: float64

func finite(value: float64): bool =
  classify(value) notin {fcNan, fcInf, fcNegInf}

proc ramp(
    kind: ColorScaleKind, stops: openArray[float64], colors: openArray[Rgba8]
): ColorScale =
  if colors.len == 0:
    raise newException(ValueError, "a color scale needs at least one color")
  for i, stop in stops:
    if not finite(stop) or (i > 0 and stop < stops[i - 1]):
      raise newException(ValueError, "color scale stops must be finite and ordered")
  result = ColorScale(scaleKind: kind, stops: @stops, palette: @colors)

proc initLinearScale*(minimum, maximum: float64, colors: openArray[Rgba8]): ColorScale =
  ## Spread evenly spaced colors across the inclusive range. Clamp values at its ends.
  ## A constant range uses the middle of the palette.
  result = ramp(ColorScaleKind.linear, [minimum, maximum], colors)

proc initLogScale*(minimum, maximum: float64, colors: openArray[Rgba8]): ColorScale =
  ## Spread colors logarithmically across a positive range. Values <= 0 are transparent.
  if not (minimum > 0):
    raise newException(ValueError, "log color scale limits must be positive")
  result = ramp(ColorScaleKind.logarithmic, [minimum, maximum], colors)
  result.logMinimum = ln(minimum)
  result.logMaximum = ln(maximum)

proc initDivergingScale*(
    minimum, center, maximum: float64, low, middle, high: Rgba8
): ColorScale =
  ## Assign a fixed midpoint color, with a linear ramp on either side.
  if not (minimum < center and center < maximum):
    raise newException(ValueError, "a diverging scale needs three distinct limits")
  result =
    ramp(ColorScaleKind.diverging, [minimum, center, maximum], [low, middle, high])

proc initThresholdScale*(
    thresholds: openArray[float64], colors: openArray[Rgba8]
): ColorScale =
  ## Values on a threshold use the color of the interval starting at that value.
  if thresholds.len != colors.len - 1:
    raise
      newException(ValueError, "threshold scale needs one more color than thresholds")
  for i in 1 ..< thresholds.len:
    if thresholds[i] == thresholds[i - 1]:
      raise newException(ValueError, "thresholds must be distinct")
  result = ramp(ColorScaleKind.thresholds, thresholds, colors)

func kind*(scale: ColorScale): ColorScaleKind =
  ## Whether the scale is continuous, centered, or classified.
  scale.scaleKind

proc stops*(scale: ColorScale): lent seq[float64] =
  ## Resolved limits, midpoint or thresholds in measurement units, for legends.
  scale.stops

proc colors*(scale: ColorScale): lent seq[Rgba8] =
  ## Palette in ascending data order, for legends.
  scale.palette

func validValue(value: float64, noData: Option[float64]): bool =
  finite(value) and (noData.isNone or value != noData.get)

func mix(low, high: int, fraction: float64): uint8 =
  uint8(round(float64(low) + float64(high - low) * fraction))

func mix(low, high: Rgba8, fraction: float64): Rgba8 =
  Rgba8(
    r: mix(int(low.r), int(high.r), fraction),
    g: mix(int(low.g), int(high.g), fraction),
    b: mix(int(low.b), int(high.b), fraction),
    a: mix(int(low.a), int(high.a), fraction),
  )

func position(value, minimum, maximum: float64): float64 =
  if minimum == maximum:
    0.5
  elif value <= minimum:
    0.0
  elif value >= maximum:
    1.0
  elif maximum - minimum == Inf:
    (value * 0.5 - minimum * 0.5) / (maximum * 0.5 - minimum * 0.5)
  else:
    (value - minimum) / (maximum - minimum)

proc mapColor(scale: ColorScale, value: float64, noData: Option[float64]): Rgba8 =
  if not validValue(value, noData):
    return Rgba8()
  var t: float64
  case scale.scaleKind
  of ColorScaleKind.linear:
    t = position(value, scale.stops[0], scale.stops[1])
  of ColorScaleKind.logarithmic:
    if value <= 0:
      return Rgba8()
    t = position(ln(value), scale.logMinimum, scale.logMaximum)
  of ColorScaleKind.diverging:
    if value <= scale.stops[1]:
      t = 0.5 * position(value, scale.stops[0], scale.stops[1])
    else:
      t = 0.5 + 0.5 * position(value, scale.stops[1], scale.stops[2])
  of ColorScaleKind.thresholds:
    return scale.palette[scale.stops.upperBound(value)]
  let last = scale.palette.high
  let index = t * float64(last)
  let low = int(index)
  result =
    mix(scale.palette[low], scale.palette[min(low + 1, last)], index - float64(low))

proc checkScale(scale: ColorScale) =
  if scale.palette.len == 0:
    raise newException(ValueError, "uninitialized color scale")

proc colorAt*(scale: ColorScale, value: float64, noData = none(float64)): Rgba8 =
  ## Map a value to straight RGBA. NoData and nonfinite values are transparent black.
  checkScale(scale)
  result = scale.mapColor(value, noData)

func percentile(sorted: openArray[float64], percent: float64): float64 =
  let last = sorted.high
  let index = percent * float64(last) / 100.0
  let low = int(index)
  let fraction = index - float64(low)
  sorted[low] * (1 - fraction) + sorted[min(low + 1, last)] * fraction

proc percentileColorScale*[T: SomeNumber](
    values: openArray[T],
    colors: openArray[Rgba8],
    lower = 2.0,
    upper = 98.0,
    noData = none(float64),
): Option[ColorScale] =
  ## Resolve an exact percentile stretch once over the supplied valid values.
  ## Returns none when there are no valid values. Reuse the scale across windows.
  if not (0 <= lower and lower < upper and upper <= 100) or colors.len == 0:
    raise newException(ValueError, "invalid percentile scale")
  var sorted: seq[float64]
  for sample in values:
    let value = float64(sample)
    if validValue(value, noData):
      sorted.add(value)
  if sorted.len > 0:
    sorted.sort()
    result = some(
      initLinearScale(percentile(sorted, lower), percentile(sorted, upper), colors)
    )

proc colorize*[T: SomeNumber](
    grid: RasterGrid[T], scale: ColorScale, noData = none(float64)
): RasterGrid[Rgba8] =
  ## Apply a numeric scale over an already aligned raster or raster window.
  checkScale(scale)
  var pixels = newSeq[Rgba8](grid.len)
  for i, value in grid.data:
    pixels[i] = scale.mapColor(float64(value), noData)
  result = initRasterGrid(grid.width, grid.height, pixels)

proc colorize*[T: SomeNumber](
    lookup: RasterLookup,
    values: openArray[T],
    scale: ColorScale,
    output: var openArray[Rgba8],
    noData = none(float64),
) =
  ## Render values using a reusable nearest-neighbor and clipping lookup.
  checkScale(scale)
  if lookup.len == 0 or values.len != lookup.sourceCellCount or output.len != lookup.len:
    raise
      newException(ValueError, "value or output length does not match raster lookup")
  var i = 0
  for index in lookup.items:
    output[i] =
      if index.isSome:
        scale.mapColor(float64(values[index.get]), noData)
      else:
        Rgba8()
    inc i

proc colorize*[T: SomeNumber](
    lookup: RasterLookup,
    values: openArray[T],
    scale: ColorScale,
    noData = none(float64),
): seq[Rgba8] =
  ## Allocate a straight RGBA buffer for a reusable nearest-neighbor lookup.
  result = newSeq[Rgba8](lookup.len)
  lookup.colorize(values, scale, result, noData)
