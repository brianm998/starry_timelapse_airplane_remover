import Foundation
import logging
/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// The pixel loops of removal and restore (docs/decisions/3569): the frame's actor snapshots which pixels are selected, and these
/// run over raw buffers, in `NativeWork`, so a large frame neither holds a cooperative thread nor keeps the actor busy.
enum RemovalKernel {

    /// Lay the remove mask over every selected pixel, keeping the larger alpha where masks overlap.
    /// `rows[y]` is set to 0xFF for every row that got a non zero alpha.
    static func buildMask(pixelSets: [Set<SortablePixel>],
                          mask: RemoveMask,
                          width: Int,
                          height: Int) -> (levels: RemovalAlphaLevels, rows: [UInt8])
    {
        var levels = RemovalAlphaLevels(mask: mask, pixelCount: width*height)
        var rows = [UInt8](repeating: 0, count: height)
        let size = mask.size
        let center = mask.center
        let maskLevels = mask.pixels.map { levels.level(of: $0) }

        // the columns of each mask row that can raise anything: level zero never does
        let spans: [(first: Int, last: Int)] = (0..<size).map { maskY in
            let row = maskLevels[maskY*size ..< (maskY+1)*size]
            guard let first = row.firstIndex(where: { $0 > 0 }),
                  let last = row.lastIndex(where: { $0 > 0 }) else { return (0, -1) }
            return (first - maskY*size, last - maskY*size)
        }

        levels.withUnsafeMutableIndices { frame in
            maskLevels.withUnsafeBufferPointer { maskBuffer in
                for pixels in pixelSets {
                    for pixel in pixels {
                        let startX = pixel.x - center
                        let startY = pixel.y - center
                        let lastMaskY = min(size, height - startY)
                        var maskY = max(0, -startY)
                        while maskY < lastMaskY {
                            let frameY = startY + maskY
                            var maskX = max(spans[maskY].first, -startX)
                            let lastMaskX = min(spans[maskY].last, width - 1 - startX)
                            var changed = false
                            while maskX <= lastMaskX {
                                let index = frameY*width + startX + maskX
                                let level = maskBuffer[maskY*size + maskX]
                                if level > frame[index] {
                                    frame[index] = level
                                    changed = true
                                }
                                maskX += 1
                            }
                            if changed { rows[frameY] = 0xFF }
                            maskY += 1
                        }
                    }
                }
            }
        }
        return (levels, rows)
    }

    /// Write `source` over `data` (a copy of `image`) wherever `levels` is above zero, at that alpha.
    ///
    /// Each image is read with its own component count and row length; `components` is the frame's,
    /// which decides how many are written.  Both images must be 16 bit and at least frame sized.
    static func blend(levels: RemovalAlphaLevels,
                      rows: [UInt8],
                      width: Int,
                      height: Int,
                      image: PixelatedImage,
                      source: PixelatedImage,
                      components: Int,
                      data: ImageBuffer<UInt16>) throws
    {
        let original = try sixteenBitBuffer(of: image, width: width, height: height)
        let replacement = try sixteenBitBuffer(of: source, width: width, height: height)
        let imageComponents = image.componentsPerPixel
        let sourceComponents = source.componentsPerPixel
        let rowStride = image.bytesPerRow/2
        let pixelStride = image.bytesPerPixel/2
        let written = components == 1 || components == 3 || components == 4 ? components : 0
        // the furthest element any write below can reach
        precondition((height-1)*rowStride + (width-1)*pixelStride + written <= data.count,
                     "removal would write outside the image buffer")
        let output = data.pointer

        for y in 0 ..< height {
            if rows[y] == 0 { continue }
            for x in 0 ..< width {
                var alpha = levels[y*width+x]
                if !(alpha > 0) { continue }
                if alpha > 1 { alpha = 1 }

                let sourceOffset = (y*source.width + x)*sourceComponents
                var red = replacement[sourceOffset]
                var green: UInt16 = sourceComponents >= 2 ? replacement[sourceOffset+1] : 0
                var blue: UInt16 = sourceComponents >= 3 ? replacement[sourceOffset+2] : 0

                if alpha < 1 {
                    // merge in the original value, as `Pixel(merging:with:atAlpha:)` does
                    let offset = (y*image.width + x)*imageComponents
                    let oldRed = original[offset]
                    let oldGreen: UInt16 = imageComponents >= 2 ? original[offset+1] : 0
                    let oldBlue: UInt16 = imageComponents >= 3 ? original[offset+2] : 0
                    red = UInt16(UInt32(Double(oldRed)*(1-alpha)) + UInt32(Double(red)*alpha))
                    green = UInt16(UInt32(Double(oldGreen)*(1-alpha)) + UInt32(Double(green)*alpha))
                    blue = UInt16(UInt32(Double(oldBlue)*(1-alpha)) + UInt32(Double(blue)*alpha))
                }

                let offset = y*rowStride + x*pixelStride
                if written >= 1 { output[offset] = red }
                if written >= 3 {
                    output[offset+1] = green
                    output[offset+2] = blue
                }
                if written == 4 { output[offset+3] = 0xFFFF }
            }
        }
    }

    private static func sixteenBitBuffer(of image: PixelatedImage,
                                         width: Int,
                                         height: Int) throws -> UnsafeBufferPointer<UInt16>
    {
        guard image.width >= width, image.height >= height else {
            throw "a \(image.width)x\(image.height) image is too small for a \(width)x\(height) frame"
        }
        switch image.imageData {
        case .sixteenBit(let buffer): return buffer
        case .eightBit: throw PixelatedImage.ReadPixelError.unsupportedBitDepth(8)
        case .thirtyTwoBit: throw PixelatedImage.ReadPixelError.unsupportedBitDepth(32)
        }
    }
}
