when defined(features.ngis.pixie):
  import std/unittest
  import ngis/pixie
  import pixie/fileformats/png as pixiePng

  suite "Pixie PNG output":
    test "preserves straight RGBA including translucent and transparent colors":
      let pixels = [Rgba8(r: 222, g: 25, b: 19, a: 127), Rgba8(g: 170)]
      let data = encodePng(pixels, 2, 1)
      let decoded = pixiePng.decodePng(data)
      check decoded.width == 2
      check decoded.height == 1
      check decoded.data[0].r == 222
      check decoded.data[0].g == 25
      check decoded.data[0].a == 127
      check decoded.data[1].g == 170
      check decoded.data[1].a == 0
      check encodePng(initRasterGrid(2, 1, @pixels)) == data

    test "rejects inconsistent buffer dimensions":
      expect ValueError:
        discard encodePng([], 2, 2)
