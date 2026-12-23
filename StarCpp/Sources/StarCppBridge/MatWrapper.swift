// MatWrapper.swift — Swift wrapper matching the old ObjC MatWrapper API
import Foundation
import StarCpp

public final class MatWrapper: @unchecked Sendable {
    public let ref: MatWrapperRef

    // Take ownership of an existing C handle (does NOT retain/clone)
    public init(ref: MatWrapperRef) {
        self.ref = ref
    }

    deinit {
        mat_wrapper_release(ref)
    }

    // MARK: - Factory methods

    public static func load(fromFilename filename: String) -> MatWrapper? {
        guard let r = mat_wrapper_load(filename) else { return nil }
        return MatWrapper(ref: r)
    }

    /// Whether `load(fromFilename:)` will read this file's pixels directly rather than
    /// through `cv::imread` — true only for an uncompressed, 16-bit, gray or RGB, chunky,
    /// top-left, untiled, host-byte-order TIFF.  What loads and what it loads to does not
    /// depend on this; it is here so a test can pin how narrow the fast path is.
    public static func tiffIsFastReadable(_ filename: String) -> Bool {
        mat_wrapper_tiff_is_fast_readable(filename)
    }

    public init(width: Int, height: Int, cvType: Int32, bytesPerRow: Int, data: UnsafeMutableRawPointer, takeOwnership: Bool) {
        self.ref = mat_wrapper_create(Int64(width), Int64(height), cvType,
                                       bytesPerRow, data, takeOwnership)
    }

    // MARK: - Properties

    public var rows: Int { Int(mat_wrapper_rows(ref)) }
    public var cols: Int { Int(mat_wrapper_cols(ref)) }
    public var channels: Int { Int(mat_wrapper_channels(ref)) }
    public var type: Int32 { Int32(mat_wrapper_type(ref)) }
    public var step: Int { Int(mat_wrapper_step(ref)) }
    public var lengthInBytes: Int { Int(mat_wrapper_length_in_bytes(ref)) }
    public var isEmpty: Bool { mat_wrapper_is_empty(ref) }
    public var dataPtr: UnsafeRawPointer? { mat_wrapper_data_ptr(ref) }
    public var bitsPerPixel: Int { Int(mat_wrapper_bits_per_pixel(ref)) }
    public var bitsPerComponent: Int { Int(mat_wrapper_bits_per_component(ref)) }

    // MARK: - Memory tracking

    public static var totalBytes: UInt64 { mat_wrapper_total_bytes() }
    public static var totalInstances: UInt64 { mat_wrapper_total_instances() }

    // MARK: - Operations

    /// A new wrapper around what `make` returns, or nil if this mat is empty or the C side
    /// failed (it has logged why). Never hands a null ref to `MatWrapper(ref:)`, which traps.
    private func derived(_ make: (MatWrapperRef) -> MatWrapperRef?) -> MatWrapper? {
        guard !isEmpty, let r = make(ref) else { return nil }
        return MatWrapper(ref: r)
    }

    /// A deep copy, or nil if this mat is empty or the copy could not be made.
    public func clone() -> MatWrapper? {
        derived { mat_wrapper_clone($0) }
    }

    /// Write to `filename`. Returns whether the file is now on disk.
    ///
    /// `@discardableResult` because plenty of callers write debug and preview images where a
    /// failure genuinely does not matter — but the ones writing the user's output frames must
    /// check it, or a full disk produces a run that reports success with frames missing.
    @discardableResult
    public func write(to filename: String) -> Bool {
        mat_wrapper_write_to(ref, filename)
    }

    /// As `write(to:)`; a JPEG name is written at `jpegQuality` rather than OpenCV's 95.
    @discardableResult
    public func write(to filename: String, jpegQuality: Int) -> Bool {
        mat_wrapper_write_to_quality(ref, filename, Int32(jpegQuality))
    }

    /// Writes an uncompressed TIFF without fsync, for intermediate caches that are rebuilt
    /// when missing or unreadable. Uncompressed so loading it takes the direct-read path.
    @discardableResult
    public func writeCache(to filename: String) -> Bool {
        mat_wrapper_write_cache_to(ref, filename)
    }

    @discardableResult
    public func saveJpeg(quality: UInt32, filename: String, stretched: Bool = true) -> Bool {
        mat_wrapper_save_jpeg(ref, quality, filename, stretched)
    }

    public func bottomCrop(_ n: Int32) -> MatWrapper? {
        guard let r = mat_wrapper_bottom_crop(ref, n) else { return nil }
        return MatWrapper(ref: r)
    }

    public func upScale(to width: UInt, height: UInt) -> MatWrapper? {
        guard let r = mat_wrapper_up_scale(ref, UInt64(width), UInt64(height)) else { return nil }
        return MatWrapper(ref: r)
    }

    public func downScale(to width: UInt, height: UInt) -> MatWrapper? {
        guard let r = mat_wrapper_down_scale(ref, UInt64(width), UInt64(height)) else { return nil }
        return MatWrapper(ref: r)
    }

    public func ensureEightBit(stretched: Bool = true) -> MatWrapper? {
        derived { mat_wrapper_ensure_eight_bit($0, stretched) }
    }

    /// Convert to single-channel 8-bit grayscale (CV_8UC1).
    /// This is required for images used as horizon masks.
    public func ensureGray8U() -> MatWrapper? {
        derived { mat_wrapper_ensure_gray_8u($0) }
    }

    public func addWhiteRows(onTop rows: Int32) -> MatWrapper? {
        derived { mat_wrapper_add_white_rows_on_top($0, rows) }
    }

    public var is16Bits: Bool { mat_wrapper_is_16_bits(ref) }
    public var is8Bits: Bool { mat_wrapper_is_8_bits(ref) }

    public func ensure16Bits() -> MatWrapper? {
        let r: MatWrapperRef? = mat_wrapper_ensure_16_bits(ref)
        return r.map { MatWrapper(ref: $0) }
    }

    public func ensure8Bits() -> MatWrapper? {
        derived { mat_wrapper_ensure_8_bits($0) }
    }

    public func atDouble(row: Int32, col: Int32) -> Double {
        mat_wrapper_at_double(ref, row, col)
    }

    // MARK: - Homography

    public var homographyValues: [Double]? {
        var out = [Double](repeating: 0, count: 9)
        if mat_wrapper_get_homography_values(ref, &out) {
            return out
        }
        return nil
    }

    /// A 3x3 CV_64F mat from 9 row-major values, or nil if there are not 9 or it cannot be made.
    public static func fromHomographyValues(_ values: [Double]) -> MatWrapper? {
        MatWrapper(homographyValues: values)
    }

    /// Convenience init matching old ObjC `initWithHomographyValues:` pattern
    public convenience init?(homographyValues: [Double]) {
        guard homographyValues.count == 9 else { return nil }
        let made: MatWrapperRef? = mat_wrapper_from_homography_values(homographyValues)
        guard let made else { return nil }
        self.init(ref: made)
    }

    // MARK: - Split/Combine

    public func split(tileWidth: Int32, tileHeight: Int32, overlapPercent: Double) -> [MatTileElement] {
        var elemsPtr: UnsafeMutablePointer<CImageMatrixElement>?
        let count = mat_wrapper_split(ref, tileWidth, tileHeight, overlapPercent, &elemsPtr)
        guard count > 0, let elems = elemsPtr else { return [] }

        var result: [MatTileElement] = []
        for i in 0..<Int(count) {
            let e = elems[i]
            result.append(MatTileElement(x: Int(e.x), y: Int(e.y),
                                          width: Int(e.width), height: Int(e.height),
                                          image: MatWrapper(ref: e.image)))
        }
        // Free the C array but NOT the images (we took ownership above)
        free(elems)
        return result
    }

    public static func combine(from elements: [MatTileElement]) -> MatWrapper? {
        let cElems = elements.map { e in
            CImageMatrixElement(x: Int32(e.x), y: Int32(e.y),
                                width: Int32(e.width), height: Int32(e.height),
                                image: e.image.ref)
        }
        guard let r = cElems.withUnsafeBufferPointer({ buf in
            mat_wrapper_combine(buf.baseAddress, Int32(buf.count))
        }) else { return nil }
        return MatWrapper(ref: r)
    }

    // MARK: - CV type helper

    public static func cvType(forBitsPerComponent bits: Int32, componentsPerPixel components: Int32) -> Int32 {
        Int32(mat_wrapper_cv_type_for(bits, components))
    }
}

// Swift-level tile element returned by MatWrapper.split / used by MatWrapper.combine
public struct MatTileElement: Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
    public let image: MatWrapper

    public init(x: Int, y: Int, width: Int, height: Int, image: MatWrapper) {
        self.x = x; self.y = y; self.width = width; self.height = height; self.image = image
    }
}
