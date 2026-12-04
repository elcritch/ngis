## Encode straight RGBA previews with the optional Pixie dependency.
import pixie/fileformats/png as pixiePng
import ./[raster, rendering]
export raster, rendering

proc encodePng*(pixels: openArray[Rgba8], width, height: Positive): string =
  ## Encode a top-down RGBA buffer without copying it or premultiplying alpha.
  if width > high(int) div height div sizeof(Rgba8) or pixels.len != width * height:
    raise newException(ValueError, "RGBA buffer length does not match PNG dimensions")
  result =
    pixiePng.encodePng(width, height, 4, addr pixels[0], pixels.len * sizeof(Rgba8))

proc encodePng*(pixels: RasterGrid[Rgba8]): string =
  ## Encode an RGBA raster returned by colorize or readColors.
  result = encodePng(pixels.data, pixels.width, pixels.height)
