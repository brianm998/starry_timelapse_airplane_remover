import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession, URLRequest live here on Linux
#endif
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/*
 saves the given set of blobs as a binary file
 UInt16 - number of blobs
 [
   UInt16 - blob id
   UInt16 - blob number of pixels
   [
     UInt16 - pixel x
     UInt16 - pixel y
     UInt16 - pixel intensity
   ]
 ]
*/
/// A saved outlier file that exists but cannot be read or decoded.  Whoever meets one reports it and
/// leaves the file alone: detecting again would write over the saved groups (docs/decisions/3815).
public struct OutlierFileUnreadable: LocalizedError, CustomStringConvertible, Equatable {
    public let path: String

    public init(path: String) { self.path = path }

    public var description: String { localized("error.outlier_file_unreadable", path) }
    public var errorDescription: String? { description }
}

public struct BlobBinaryLoader {
    // returns good blobs first, then the trash
    public func load(from dirname: String,
                     with frameIndex: Int) async throws -> [Int32: Blob]
    {
        try await loadMap(from: "\(dirname)/\(BlobBinarySaver.outlierBinaryFilename)",
                          with: frameIndex)
    }

    public func loadTrash(from dirname: String,
                            with frameIndex: Int) async throws -> [Int32: Blob]
    {
         try await loadMap(from: "\(dirname)/\(BlobBinarySaver.trashBinaryFilename)",
                           with: frameIndex)
    }

    private func loadMap(from filename: String,
                         with frameIndex: Int) async throws -> [Int32: Blob]
    {
        // a local file: read it directly. URLSession fails these loads with NSURLErrorUnsupportedURL (-1002) on Linux.
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: filename, isDirectory: false))
        } catch {
            Log.w("cannot read \(filename): \(error)")
            throw OutlierFileUnreadable(path: filename)
        }
        let blobDataArray = data.uInt16Array
        var index = 0
        // the saver always writes the count, so a file without one has been cut
        guard !blobDataArray.isEmpty else { throw OutlierFileUnreadable(path: filename) }
        let numberOfBlobs = blobDataArray[index]
        index += 1
        var blobMap: [Int32:Blob] = [:]
        for _ in 0..<numberOfBlobs {
            if let blob = Blob(frameIndex: frameIndex,
                               with: blobDataArray,
                               atIndex: index)
            {
                // advance by the count the file records, not by what loaded: a duplicate
                // pixel in the file would otherwise shift every later blob.
                index += 2 + Int(blobDataArray[index + 1]) * 3
                blobMap[blob.id] = blob
            } else {
                throw OutlierFileUnreadable(path: filename) // the data ran out: never part of a map
            }
        }
        return blobMap
    }
}

public actor BlobBinarySaver {

    // map of all known blobs keyed by blob id
    private var blobMap: [Int32: Blob]

    init(blobMap: [Int32: Blob]) {
        self.blobMap = blobMap
    }

    public static let outlierBinaryFilename = "outliers.bin"

    // the trash used to be called the dustbin
    public static let trashBinaryFilename = "dust.bin" 
    
    public func save(to filename: String) async throws {
        // save the blob refs as an image here

        // Blobs the format cannot hold (id past 16 bits) come back empty and are skipped; the
        // count written is the number actually written, and at most UInt16.max.
        var body = Data()
        var written = 0
        for (_, blob) in blobMap {
            if written == Int(UInt16.max) {
                Log.e("too many blobs to save in \(filename): dropping the rest")
                break
            }
            let words = await blob.persistentDataArray()
            if words.isEmpty { continue }
            body.append(words.data)
            written += 1
        }
        var buffer = [UInt16(written)].data
        buffer.append(body)
        
        try buffer.write(to: URL(fileURLWithPath: filename), options: .atomic)
    }
}

