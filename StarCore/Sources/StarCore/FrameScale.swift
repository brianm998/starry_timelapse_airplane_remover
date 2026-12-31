/*
This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

import Foundation

/// How a frame's size compares with the one the raw pixel constants were chosen at, a
/// 6000x4000 (24 MP) frame.
public struct FrameScale: Sendable {
    /// The long side of the reference frame.
    public static let referenceLongSide = 6000.0

    /// Multiplies a length given in pixels at the reference size.  Taken from the long side,
    /// so a portrait frame scales like a landscape one.
    public let factor: Double

    /// The frame's diagonal in pixels, the unit for lengths that are themselves features.
    public let diagonal: Double

    public init(width: Double, height: Double) {
        factor = max(width, height) / Self.referenceLongSide
        diagonal = (width*width + height*height).squareRoot()
    }

    // MARK: - reference pixel values
    //
    // Blob detection's settings are pixel values at the reference size.  These turn one into
    // the value for this frame.  At the reference size each returns its input.  Below it no
    // positive value shrinks past 1 (or past itself, when smaller than 1), so that a small frame
    // never turns a limit off.

    /// A length in pixels.
    public func length(_ value: Int, atLeast minimum: Int = 1) -> Int {
        scaled(value, by: factor, atLeast: minimum)
    }

    /// A length in pixels.
    public func length(_ value: Double) -> Double {
        guard factor != 1, value > 0 else { return value }
        return max(value*factor, min(value, 1))
    }

    /// A number of pixels, which goes with the square of the lengths.
    public func area(_ value: Int) -> Int {
        scaled(value, by: factor*factor, atLeast: 1)
    }

    private func scaled(_ value: Int, by multiplier: Double, atLeast minimum: Int) -> Int {
        guard multiplier != 1, value > 0 else { return value }
        let scaled = (Double(value)*multiplier).rounded()
        // a huge value typed in as "no limit" stays one
        guard scaled < Double(Int.max) else { return Int.max }
        return max(Int(scaled), min(value, minimum))
    }
}
