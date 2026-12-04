import std/[algorithm, math, options, random, unittest]
import ngis

suite "analyte interpolation":
  test "local IDW uses distinct projected locations and independent coverage and search":
    let samples = [
      MetricSample(x: 1, value: 0),
      MetricSample(x: 1, value: 20),
      MetricSample(x: 2, value: 70),
      MetricSample(value: NaN),
    ]
    let idw =
      initInterpolator(samples, InterpolationOptions(neighbors: 2, coverageRadius: 1))
    check idw.predict(1, 0).get.value == 10
    check abs(idw.predict(0, 0).get.value - 22) < 1e-12
    check idw.predict(-0.001, 0).isNone
    let local =
      initInterpolator(samples, InterpolationOptions(searchRadius: 1, minNeighbors: 2))
    check local.predict(0, 0).isNone
    check local.predict(1, 0).get.value == 10

  test "indexed nearest and IDW match a scan across varied queries":
    var rng = initRand(32564)
    var samples: seq[MetricSample]
    for i in 0 ..< 90:
      samples.add(
        MetricSample(x: rng.rand(100.0), y: rng.rand(100.0), value: float64(i))
      )
    let nearest =
      initInterpolator(samples, InterpolationOptions(kind: InterpolationMethod.nearest))
    let idw = initInterpolator(samples, InterpolationOptions(neighbors: 7, power: 1.5))
    for i in 0 ..< 30:
      let x = rng.rand(100.0)
      let y = rng.rand(100.0)
      var distances: seq[tuple[d, value: float64]]
      for sample in samples:
        distances.add((hypot(x - sample.x, y - sample.y), sample.value))
      distances.sort()
      check nearest.predict(x, y).get.value == distances[0].value
      var numerator, denominator: float64
      for j in 0 ..< 7:
        let weight = 1 / pow(distances[j].d, 1.5)
        numerator += distances[j].value * weight
        denominator += weight
      check abs(idw.predict(x, y).get.value - numerator / denominator) < 1e-11

  test "ordinary kriging matches a symmetric two-point solution and variance":
    let samples = [MetricSample(value: 2), MetricSample(x: 2, value: 8)]
    let model = ExponentialVariogram(rangeDistance: 3, partialSill: 4, nugget: 1)
    let kriging = initInterpolator(
      samples,
      InterpolationOptions(kind: InterpolationMethod.ordinaryKriging, variogram: model),
    )
    let midpoint = kriging.predict(1, 0).get
    check abs(midpoint.value - 5) < 1e-12
    check abs(midpoint.variance.get - (5 + (5 + 4 * exp(-2.0)) / 2 - 8 * exp(-1.0))) <
      1e-12
    check kriging.predict(0, 0).get == Prediction(value: 2, variance: some(0.0))
    let spec = GridSpec(originX: 0.5, originY: -0.5, cellSize: 1, columns: 1, rows: 1)
    let image = kriging.interpolate(spec)
    check image.variance.get[0, 0] == midpoint.variance.get

  test "grids have north-up rows and explicit missing values":
    let samples =
      [MetricSample(x: 0.5, y: 0.5, value: 1), MetricSample(x: 0.5, y: 1.5, value: 8)]
    let interpolator = initInterpolator(
      samples,
      InterpolationOptions(kind: InterpolationMethod.nearest, coverageRadius: 0.25),
    )
    let spec = GridSpec(cellSize: 1, columns: 2, rows: 2)
    let surface = interpolator.interpolate(spec)
    check surface.values[0, 0] == 8
    check surface.values[0, 1] == 1
    check classify(surface.values[1, 0]) == fcNan
    check surface.variance.isNone

  test "held-out blocks exclude every location in that block":
    let samples = [
      MetricSample(x: 0.2, value: 0),
      MetricSample(x: 0.5, value: 0),
      MetricSample(x: 10.2, value: 10),
      MetricSample(x: 10.5, value: 10),
      MetricSample(x: 10.5, value: 10),
    ]
    let nearest =
      initInterpolator(samples, InterpolationOptions(kind: InterpolationMethod.nearest))
    let leaveOneOut = nearest.crossValidate(threshold = some(5.0))
    check leaveOneOut.locations == 4
    check leaveOneOut.predicted == 4
    check leaveOneOut.meanAbsoluteError == some(0.0)
    let blocked = nearest.crossValidate(blockSize = 5, threshold = some(5.0))
    check blocked.meanAbsoluteError == some(10.0)
    check blocked.rootMeanSquaredError.get > 9.9999
    check blocked.thresholdErrors == some(4)
    let singleBlock = nearest.crossValidate(blockSize = 20)
    check singleBlock.predicted == 0
    check singleBlock.meanAbsoluteError.isNone

  test "invalid settings and empty inputs have explicit results":
    expect ValueError:
      discard initInterpolator([], InterpolationOptions(power: 0))
    expect ValueError:
      discard initInterpolator(
        [], InterpolationOptions(kind: InterpolationMethod.ordinaryKriging)
      )
    expect ValueError:
      discard initInterpolator([], InterpolationOptions(neighbors: 1, minNeighbors: 2))
    let missing = initInterpolator([])
    check missing.predict(0, 0).isNone
    expect ValueError:
      discard missing.predict(NaN, 0)
