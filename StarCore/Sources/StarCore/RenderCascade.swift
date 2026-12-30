/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// The rule both clients' Render Video pickers follow when a choice has to be made to fit: a value that is still valid is kept;
/// otherwise the first pixel format of the list (which is `VideoExport.prioritized`) and the codec's default container.  A change
/// of codec also moves the container to the new codec's default when the old one is not among its defaults.
///
/// It works on names, so `gherkin/ui/vectors/renderCascade.json` can hand it a capability graph of its own; the desktop's
/// `resolveVideoChoice` is the same rule over the graph the daemon sends.
public enum RenderCascade {

    public struct Encoder: Equatable {
        public let name: String
        /// In the order the picker lists them.
        public let pixelFormats: [String]
        public let muxers: [String]
        public init(name: String, pixelFormats: [String], muxers: [String]) {
            self.name = name; self.pixelFormats = pixelFormats; self.muxers = muxers
        }
    }

    public struct Codec: Equatable {
        public let name: String
        /// The containers this codec belongs in, best first.
        public let defaultMuxers: [String]
        public let encoders: [Encoder]
        public init(name: String, defaultMuxers: [String], encoders: [Encoder]) {
            self.name = name; self.defaultMuxers = defaultMuxers; self.encoders = encoders
        }
    }

    public struct Choice: Equatable {
        public var codec: String
        public var encoder: String
        public var pixelFormat: String
        public var muxer: String
        public init(codec: String, encoder: String, pixelFormat: String, muxer: String) {
            self.codec = codec; self.encoder = encoder; self.pixelFormat = pixelFormat; self.muxer = muxer
        }
    }

    /// `wanted`, made to fit `codecs`.  `codecChanged` says the user just picked the codec; a codec that is not offered
    /// counts as a change too.  nil when there is nothing to offer.
    public static func resolve(_ wanted: Choice, codecChanged: Bool = false, in codecs: [Codec]) -> Choice? {
        guard let codec = codecs.first(where: { $0.name == wanted.codec }) ?? codecs.first,
              let encoder = codec.encoders.first(where: { $0.name == wanted.encoder }) ?? codec.encoders.first,
              let pixelFormat = encoder.pixelFormats.contains(wanted.pixelFormat) ? wanted.pixelFormat : encoder.pixelFormats.first,
              let fallback = codec.defaultMuxers.first(where: { encoder.muxers.contains($0) }) ?? encoder.muxers.first
        else { return nil }
        let changed = codecChanged || codec.name != wanted.codec
        let keepMuxer = encoder.muxers.contains(wanted.muxer) && (!changed || codec.defaultMuxers.contains(wanted.muxer))
        return Choice(codec: codec.name, encoder: encoder.name, pixelFormat: pixelFormat,
                      muxer: keepMuxer ? wanted.muxer : fallback)
    }
}
