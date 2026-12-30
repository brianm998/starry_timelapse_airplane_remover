import Foundation

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// How noisy a frame's subtraction image is, and the detection level that follows from it.
///
/// A blob processor's `minPixelIntensity` is the floor of that level: on a quiet frame it is
/// used as it is, and on a noisy one the level rises to a multiple of the noise, so that the
/// noise itself does not start blobs.
public enum SubtractionNoise {

    /// The level is at least this many times the noise.  For Gaussian noise the clipped
    /// difference has a median, over its nonzero values, of 0.67 standard deviations, so
    /// this is about 4 of them.
    public static let thresholdNoiseMultiple = 6.0

    /// The upper quartile of the sky's values, or nil if there is no sky.
    ///
    /// The subtraction is clipped at zero, so about half of the noise is exactly 0 and the
    /// upper quartile of all of it is the median of the other half.  It is taken over every
    /// value, not the nonzero ones, so that on a frame with no noise, where only the lights
    /// are nonzero, it reads 0 and not the strength of the lights.
    ///
    /// `skyMask` is one byte per pixel, above 127 in the sky.  Without one, or with one of
    /// another size, every pixel counts.  The bottom `ignoreLowerPixels` rows never do.
    public static func noise(in subtraction: [UInt16],
                             width: Int,
                             height: Int,
                             skyMask: [UInt8]? = nil,
                             ignoreLowerPixels: Int = 0) -> Double?
    {
        let rows = max(0, height - max(0, ignoreLowerPixels))
        let count = min(width * rows, subtraction.count)
        let mask = skyMask?.count == subtraction.count ? skyMask : nil

        var histogram = [Int](repeating: 0, count: Int(UInt16.max) + 1)
        subtraction.withUnsafeBufferPointer { values in
            histogram.withUnsafeMutableBufferPointer { bins in
                if let mask {
                    mask.withUnsafeBufferPointer { sky in
                        for i in 0..<count where sky[i] > 127 { bins[Int(values[i])] += 1 }
                    }
                } else {
                    for i in 0..<count { bins[Int(values[i])] += 1 }
                }
            }
        }

        let samples = histogram.reduce(0, +)
        guard samples > 0 else { return nil }

        var seen = 0
        for value in 0..<histogram.count {
            seen += histogram[value]
            if seen * 4 >= samples * 3 { return Double(value) }
        }
        return nil
    }

    /// The larger of `floor` and the noise times `thresholdNoiseMultiple`.
    public static func threshold(floor: UInt16, noise: Double?) -> UInt16 {
        guard let noise else { return floor }
        let scaled = (noise * thresholdNoiseMultiple).rounded()
        return max(floor, UInt16(min(scaled, Double(UInt16.max))))
    }
}
