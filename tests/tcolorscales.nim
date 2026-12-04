import std/[math, options, unittest]
import ngis

const black = Rgba8(a: 255)
const white = Rgba8(r: 255, g: 255, b: 255, a: 255)
const red = Rgba8(r: 255, a: 255)

suite "numeric raster color scales":
  test "linear and logarithmic ramps clamp and preserve missing cells":
    let linear = initLinearScale(0, 10, [black, white])
    check linear.colorAt(-1) == black
    check linear.colorAt(12) == white
    check linear.colorAt(5) == Rgba8(r: 128, g: 128, b: 128, a: 255)
    check linear.colorAt(NaN) == Rgba8()
    check linear.colorAt(-1, some(-1.0)) == Rgba8()
    let logScale = initLogScale(1, 100, [black, white])
    check logScale.colorAt(10).r == 128
    check logScale.colorAt(0) == Rgba8()

  test "diverging anchors and thresholds retain the intended classes":
    let diverging = initDivergingScale(-1, 0, 30, black, white, red)
    check diverging.colorAt(0) == white
    check diverging.colorAt(-1) == black
    check diverging.colorAt(30) == red
    check diverging.stops == @[-1.0, 0.0, 30.0]
    let classes = initThresholdScale([1.0, 2.0], [black, white, red])
    check classes.colorAt(0) == black
    check classes.colorAt(1) == white
    check classes.colorAt(2) == red
    expect ValueError:
      discard initThresholdScale([1.0, 1.0], [black, white, red])

  test "percentiles omit NoData and handle constant or empty bands":
    let scale = percentileColorScale(
      [-999.0, 1, 3, 5, NaN],
      [black, white],
      lower = 25,
      upper = 75,
      noData = some(-999.0),
    ).get
    check scale.stops == @[2.0, 4.0]
    check percentileColorScale([4.0], [black, white]).get.colorAt(4).r == 128
    check percentileColorScale([NaN], [black, white]).isNone
    expect ValueError:
      discard initLogScale(0, 1, [black, white])

  test "numeric colors work on grids and reusable clipped lookups":
    let lookup = initRasterLookup(3, 1, 2, @[2'u32, 0, 1])
    let scale = initLinearScale(0, 100, [black, white])
    let grid = initRasterGrid(2, 1, @[0'f32, 100])
    check grid.colorize(scale).data == @[black, white]
    var output: array[3, Rgba8]
    lookup.colorize(grid.data, scale, output)
    check output == [white, Rgba8(), black]
