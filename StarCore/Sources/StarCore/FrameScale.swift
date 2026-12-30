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
}
