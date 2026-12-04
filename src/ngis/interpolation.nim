## Predictions, raster grids and spatial validation for projected point measurements.
import std/[algorithm, math, options, tables]
import ./[gridding, raster]
export gridding, raster

const MaxInterpolationNeighbors* = 32 ## Largest supported local neighborhood.

type
  InterpolationMethod* {.pure.} = enum
    nearest
    idw
    ordinaryKriging

  ExponentialVariogram* = object ## Exponential model for ordinary kriging.
    rangeDistance*: float64
      ## Distance at which approximately 95% of the sill is reached.
    partialSill*: float64 ## Spatial variance in squared measurement units.
    nugget*: float64 ## Additional variance at nonzero separation.

  InterpolationOptions* = object ## Settings in the samples' projected coordinate units.
    kind*: InterpolationMethod = InterpolationMethod.idw
    neighbors*: range[1 .. MaxInterpolationNeighbors] = 12
    minNeighbors*: range[1 .. MaxInterpolationNeighbors] = 1
    power*: float64 = 2.0 ## IDW distance exponent.
    searchRadius*: float64 = Inf ## Maximum distance to any contributing sample.
    coverageRadius*: float64 = Inf ## Maximum distance to the nearest sample.
    variogram*: ExponentialVariogram ## Required for ordinary kriging.

  Interpolator* = object ## Prepared, read-only spatial index over distinct locations.
    locations: seq[MetricSample]
    options: InterpolationOptions

  Prediction* = object ## Prediction at a single location.
    value*: float64
    variance*: Option[float64] ## Model-based variance for ordinary kriging.

  InterpolatedRaster* = object ## Top-down raster. Missing cells contain NaN.
    values*: RasterGrid[float64]
    variance*: Option[RasterGrid[float64]] ## Present for ordinary kriging only.

  InterpolationScore* = object ## Errors scored over predicted held-out locations.
    locations*, predicted*: int ## Coverage is predicted / locations.
    meanAbsoluteError*, rootMeanSquaredError*: Option[float64]
    thresholdErrors*: Option[int] ## Errors at or above the configured threshold.

  Neighbor = object
    index: int
    distance: float64

  Neighborhood = object
    count: int
    entries: array[MaxInterpolationNeighbors, Neighbor]

func finite(value: float64): bool =
  classify(value) notin {fcNan, fcInf, fcNegInf}

proc checkOptions(options: InterpolationOptions) =
  if options.minNeighbors > options.neighbors or not (options.searchRadius > 0) or
      not (options.coverageRadius > 0):
    raise newException(ValueError, "invalid interpolation neighborhood")
  case options.kind
  of InterpolationMethod.idw:
    if not finite(options.power) or options.power <= 0:
      raise newException(ValueError, "IDW power must be positive and finite")
  of InterpolationMethod.ordinaryKriging:
    let m = options.variogram
    if not finite(m.rangeDistance) or m.rangeDistance <= 0 or not finite(m.partialSill) or
        m.partialSill <= 0 or not finite(m.nugget) or m.nugget < 0 or
        not finite(m.partialSill + m.nugget):
      raise newException(ValueError, "invalid exponential variogram")
  of InterpolationMethod.nearest:
    discard

proc compareX(a, b: MetricSample): int =
  result = cmp(a.x, b.x)
  if result == 0:
    result = cmp(a.y, b.y)

proc compareY(a, b: MetricSample): int =
  result = cmp(a.y, b.y)
  if result == 0:
    result = cmp(a.x, b.x)

proc orderLocations(samples: var seq[MetricSample], first, last: int, byX: bool) =
  if first < last:
    if byX:
      samples.toOpenArray(first, last).sort(compareX)
    else:
      samples.toOpenArray(first, last).sort(compareY)
    let middle = first + (last - first) div 2
    orderLocations(samples, first, middle - 1, not byX)
    orderLocations(samples, middle + 1, last, not byX)

proc initInterpolator*(
    samples: openArray[MetricSample],
    options = InterpolationOptions(),
    maxSamples: Positive = 10_000,
): Interpolator =
  ## Ignore nonfinite samples and average exact-position replicates per analyte.
  ## Distances are Euclidean in the supplied projected coordinates.
  checkOptions(options)
  result = Interpolator(locations: locationMeans(samples, maxSamples), options: options)
  orderLocations(result.locations, 0, result.locations.high, true)

proc add(neighbors: var Neighborhood, entry: Neighbor, limit: int) =
  var at = neighbors.count
  while at > 0:
    let previous = neighbors.entries[at - 1]
    if (previous.distance, previous.index) <= (entry.distance, entry.index):
      break
    if at < limit:
      neighbors.entries[at] = previous
    dec at
  if at < limit:
    neighbors.entries[at] = entry
    neighbors.count = min(neighbors.count + 1, limit)

proc findNeighbors(
    samples: openArray[MetricSample],
    first, last: int,
    byX: bool,
    x, y, radius: float64,
    limit: int,
    groups: openArray[int],
    excluded: int,
    neighbors: var Neighborhood,
) =
  if first <= last:
    let middle = first + (last - first) div 2
    let sample = samples[middle]
    let dx = x - sample.x
    let dy = y - sample.y
    let delta = if byX: dx else: dy
    if excluded < 0 or groups[middle] != excluded:
      let distance = hypot(dx, dy)
      if distance <= radius and distance < Inf:
        neighbors.add(Neighbor(index: middle, distance: distance), limit)
    let nearFirst =
      if delta <= 0:
        first
      else:
        middle + 1
    let nearLast =
      if delta <= 0:
        middle - 1
      else:
        last
    findNeighbors(
      samples,
      nearFirst,
      nearLast,
      not byX,
      x,
      y,
      radius,
      limit,
      groups,
      excluded,
      neighbors,
    )
    let bound =
      if neighbors.count == limit:
        neighbors.entries[limit - 1].distance
      else:
        radius
    if abs(delta) <= bound:
      let farFirst =
        if delta <= 0:
          middle + 1
        else:
          first
      let farLast =
        if delta <= 0:
          last
        else:
          middle - 1
      findNeighbors(
        samples,
        farFirst,
        farLast,
        not byX,
        x,
        y,
        radius,
        limit,
        groups,
        excluded,
        neighbors,
      )

proc krige(
    samples: openArray[MetricSample],
    neighbors: Neighborhood,
    model: ExponentialVariogram,
): Option[Prediction] =
  # Factor the covariance matrix in units of total sill. Solve for C^-1 c and
  # C^-1 1 together, then impose the ordinary kriging sum-of-weights constraint.
  let count = neighbors.count
  let sill = model.partialSill + model.nugget
  let fraction = model.partialSill / sill
  var lower: array[MaxInterpolationNeighbors, array[MaxInterpolationNeighbors, float64]]
  var rhs, ones, covariances: array[MaxInterpolationNeighbors, float64]
  for i in 0 ..< count:
    let a = samples[neighbors.entries[i].index]
    covariances[i] =
      fraction * exp(-3 * (neighbors.entries[i].distance / model.rangeDistance))
    for j in 0 .. i:
      let b = samples[neighbors.entries[j].index]
      var c =
        if i == j:
          1.0
        else:
          fraction * exp(-3 * (hypot(a.x - b.x, a.y - b.y) / model.rangeDistance))
      for k in 0 ..< j:
        c -= lower[i][k] * lower[j][k]
      if i == j:
        if c <= 1e-14:
          return none(Prediction)
        lower[i][j] = sqrt(c)
      else:
        lower[i][j] = c / lower[j][j]
    var left = covariances[i]
    var right = 1.0
    for j in 0 ..< i:
      left -= lower[i][j] * rhs[j]
      right -= lower[i][j] * ones[j]
    rhs[i] = left / lower[i][i]
    ones[i] = right / lower[i][i]
  var rhsSum, onesSum: float64
  for i in countdown(count - 1, 0):
    for j in i + 1 ..< count:
      rhs[i] -= lower[j][i] * rhs[j]
      ones[i] -= lower[j][i] * ones[j]
    rhs[i] /= lower[i][i]
    ones[i] /= lower[i][i]
    rhsSum += rhs[i]
    onesSum += ones[i]
  let multiplier = (rhsSum - 1) / onesSum
  var value, explained: float64
  for i in 0 ..< count:
    let weight = rhs[i] - multiplier * ones[i]
    value += weight * samples[neighbors.entries[i].index].value
    explained += weight * covariances[i]
  let variance = max(0.0, 1 - explained - multiplier) * sill
  if finite(value) and finite(variance):
    result = some(Prediction(value: value, variance: some(variance)))

proc predictAt(
    interpolator: Interpolator, x, y: float64, groups: openArray[int], excluded: int
): Option[Prediction] =
  let options = interpolator.options
  var neighbors: Neighborhood
  let limit =
    if options.kind == InterpolationMethod.nearest:
      int(options.minNeighbors)
    else:
      int(options.neighbors)
  findNeighbors(
    interpolator.locations, 0, interpolator.locations.high, true, x, y,
    options.searchRadius, limit, groups, excluded, neighbors,
  )
  if neighbors.count == 0 or neighbors.entries[0].distance > options.coverageRadius:
    return none(Prediction)
  let first = neighbors.entries[0]
  if first.distance == 0:
    let variance =
      if options.kind == InterpolationMethod.ordinaryKriging:
        some(0.0)
      else:
        none(float64)
    return some(
      Prediction(value: interpolator.locations[first.index].value, variance: variance)
    )
  if neighbors.count < options.minNeighbors:
    return none(Prediction)
  case options.kind
  of InterpolationMethod.nearest:
    result = some(Prediction(value: interpolator.locations[first.index].value))
  of InterpolationMethod.idw:
    var mean, sum: float64
    for i in 0 ..< neighbors.count:
      let candidate = neighbors.entries[i]
      let weight = pow(first.distance / candidate.distance, options.power)
      let total = sum + weight
      mean =
        mean * (sum / total) +
        interpolator.locations[candidate.index].value * (weight / total)
      sum = total
    result = some(Prediction(value: mean))
  of InterpolationMethod.ordinaryKriging:
    result = krige(interpolator.locations, neighbors, options.variogram)

proc predict*(interpolator: Interpolator, x, y: float64): Option[Prediction] =
  ## Predict at finite coordinates. Exact hits return the observed location mean.
  ## Insufficient coverage or an unsolvable kriging neighborhood returns none.
  if not finite(x) or not finite(y):
    raise newException(ValueError, "prediction coordinates must be finite")
  result = interpolator.predictAt(x, y, [], -1)

proc interpolate*(
    interpolator: Interpolator, spec: GridSpec, maxCells: Positive = 2_000_000
): InterpolatedRaster =
  ## Predict at cell centers in top-down row order, as used by north-up GeoTIFFs.
  spec.validateGridSpec(maxCells)
  var values = newSeq[float64](spec.columns * spec.rows)
  var variances: seq[float64]
  if interpolator.options.kind == InterpolationMethod.ordinaryKriging:
    variances = newSeq[float64](values.len)
  for row in 0 ..< spec.rows:
    let y = spec.originY + (float64(spec.rows - row) - 0.5) * spec.cellSize
    for column in 0 ..< spec.columns:
      let x = spec.originX + (float64(column) + 0.5) * spec.cellSize
      let i = row * spec.columns + column
      let prediction = interpolator.predictAt(x, y, [], -1)
      values[i] = if prediction.isSome: prediction.get.value else: NaN
      if variances.len > 0:
        variances[i] = if prediction.isSome: prediction.get.variance.get else: NaN
  result.values = initRasterGrid(spec.columns, spec.rows, values)
  if variances.len > 0:
    result.variance = some(initRasterGrid(spec.columns, spec.rows, variances))

proc crossValidate*(
    interpolator: Interpolator, blockSize = 0.0, threshold = none(float64)
): InterpolationScore =
  ## Leave out each distinct location, or each origin-aligned square block if
  ## blockSize is positive. Supply a variogram calibrated on independent data.
  ## Count unsupported locations in coverage and score errors over predictions.
  if not finite(blockSize) or blockSize < 0 or
      (threshold.isSome and not finite(threshold.get)):
    raise newException(ValueError, "invalid cross-validation configuration")
  result.locations = interpolator.locations.len
  var groups = newSeq[int](result.locations)
  var blocks = initTable[(float64, float64), int]()
  for i, sample in interpolator.locations:
    if blockSize == 0:
      groups[i] = i
    else:
      let x = floor(sample.x / blockSize)
      let y = floor(sample.y / blockSize)
      if not finite(x) or not finite(y):
        raise newException(ValueError, "cross-validation blocks exceed numeric limits")
      groups[i] = blocks.mgetOrPut((x, y), blocks.len)
  var mae, rmse: float64
  var thresholdErrors = 0
  for i, sample in interpolator.locations:
    let prediction = interpolator.predictAt(sample.x, sample.y, groups, groups[i])
    if prediction.isSome:
      let value = prediction.get.value
      let error = abs(value - sample.value)
      inc result.predicted
      let weight = 1.0 / float64(result.predicted)
      mae = mae * (1 - weight) + error * weight
      rmse = hypot(rmse * sqrt(1 - weight), error * sqrt(weight))
      if threshold.isSome and
          ((value >= threshold.get) != (sample.value >= threshold.get)):
        inc thresholdErrors
  if result.predicted > 0:
    result.meanAbsoluteError = some(mae)
    result.rootMeanSquaredError = some(rmse)
    if threshold.isSome:
      result.thresholdErrors = some(thresholdErrors)
