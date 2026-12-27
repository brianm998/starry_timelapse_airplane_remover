// MatWrapper.cpp — Pure C++ implementation of MatWrapper C API
#include "MatWrapper.h"
#include "MatWrapperImpl.hpp"
#include "logging_impl.hpp"

#include <opencv2/opencv.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>

#include <string>
#include <vector>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <cerrno>
#include <cctype>
#include <algorithm>
#include <chrono>
#include <thread>
#include <filesystem>
#include <system_error>
#include <fcntl.h>
#ifdef _WIN32
  // MSVC ships POSIX-flavoured file I/O in <io.h>, but uses underscore-prefixed
  // names (_open / _close / _commit) and has no fsync. Map the POSIX names we
  // use below onto the MSVC equivalents so the call sites stay portable.
  #include <io.h>
  #include <process.h>
  static inline int fsync(int fd) { return _commit(fd); }
  #ifndef open
    #define open  _open
  #endif
  #ifndef close
    #define close _close
  #endif
  static inline long currentProcessId() { return _getpid(); }
#else
  #include <unistd.h>
  static inline long currentProcessId() { return static_cast<long>(getpid()); }
#endif

// Static member definitions
std::atomic<uint64_t> MatWrapperImpl::totalBytes_{0};
std::atomic<uint64_t> MatWrapperImpl::totalInstances_{0};

// Disambiguates concurrent writes to the same destination path, below.
static std::atomic<uint64_t> writeSequence_{0};

// For tests: the errno every fsync below reports instead of flushing, 0 to flush.
static std::atomic<int> forcedSyncError_{0};

void mat_wrapper_debug_fail_fsync(int error) { forcedSyncError_.store(error); }

// Flushes `path` to disk, returning 0 or the errno fsync gave.  A file system that has no fsync
// (EINVAL, ENOTSUP) counts as flushed, and so does a file that cannot be reopened.
static int flushFile(const std::string &path) {
#ifdef _WIN32
    const int fd = open(path.c_str(), O_RDWR);   // _commit refuses a read-only descriptor
#else
    const int fd = open(path.c_str(), O_RDONLY);
#endif
    if (fd < 0) return 0;
    int error = forcedSyncError_.load();
    if (error == 0 && fsync(fd) != 0) error = errno;
    close(fd);
    return (error == EINVAL || error == ENOTSUP) ? 0 : error;
}

// Min/max stretch: for near-black debug images that are shown to be seen.
static cv::Mat ensure8UStretched(const cv::Mat& input) {
    if (input.depth() == CV_8U) return input;
    cv::Mat output;
    double minVal, maxVal;
    cv::minMaxLoc(input, &minVal, &maxVal);
    if (minVal == maxVal) {
        output = cv::Mat::zeros(input.size(), CV_MAKETYPE(CV_8U, input.channels()));
    } else {
        input.convertTo(output, CV_MAKETYPE(CV_8U, input.channels()),
                        255.0 / (maxVal - minVal),
                        -minVal * 255.0 / (maxVal - minVal));
    }
    return output;
}

// Faithful conversion: fixed 1/257 for 16-bit (65535 -> 255), 255 for a 0-1 float.
// Other depths have no fixed scale and fall back to the stretch.
static cv::Mat ensure8U(const cv::Mat& input) {
    if (input.depth() == CV_8U) return input;
    cv::Mat output;
    int type = CV_MAKETYPE(CV_8U, input.channels());
    if (input.depth() == CV_16U) {
        input.convertTo(output, type, 1.0 / 257.0);
        return output;
    }
    if (input.depth() == CV_32F || input.depth() == CV_64F) {
        input.convertTo(output, type, 255.0);
        return output;
    }
    return ensure8UStretched(input);
}

// Helper: create a MatWrapperRef from a freshly produced cv::Mat that the caller is
// about to drop, sharing its buffer rather than copying it. Never pass a live
// wrapper's mat here — use MatWrapperImpl's deep constructor for that.
static MatWrapperRef wrap(const cv::Mat& mat) {
    return new MatWrapperImpl(MatWrapperImpl::Adopt{}, mat);
}

// --- Create / Destroy ---

// --- Direct read of uncompressed 16-bit TIFFs -------------------------------
//
// cv::imread spends far more on these than the bytes cost.  A 42MP 16-bit RGB
// frame is 253MB of uncompressed pixels, and the page cache hands them over in
// 0.07s, but imread takes 0.354s of it: its TIFF decoder allocates a second
// buffer the size of the whole strip, has libtiff fill it, and converts into the
// Mat a row at a time.  Reading the strips straight into the Mat and swapping R
// and B in one pass over the result measured 2.1x to 3.1x across five warm 42MP
// frames, byte-identical to imread every time.  That is worth having because it
// is the entire decode cost of every merge, which loads 9 or 17 originals per
// frame and nothing else.
//
// What it does not help is a cold read: the same frame takes ~1.07s to come off
// this machine's external SSD however it is decoded, and cold measurements of the
// two were 1.2-4.4s against 4.6-12.5s — the device, not the decoder.
//
// Only the shape below is taken, and everything else falls through to imread
// unchanged.  In particular:
//
//   - 16-bit only.  For 16-bit samples OpenCV reads the strip and either copies
//     it or applies RGB->BGR, which is exactly what this does.  For 8-bit it goes
//     through libtiff's RGBA reader instead and derives a grayscale result with a
//     weighted luma conversion, so a plain copy would not agree with it.
//   - Uncompressed only, with no predictor.  This decodes nothing.  Note that
//     star's own writer is cv::imwrite, which defaults to LZW with a horizontal
//     predictor, so no file star writes takes this path — only input originals,
//     which is where the cost is.
//   - Grayscale or RGB, chunky, unsigned, top-left, untiled, host byte order.
//     Anything else — palette, MINISWHITE, CMYK, YCbCr, alpha, planar, float,
//     big-endian, BigTIFF, a rotated orientation — is somebody else's conversion
//     and is left to imread to do.
//
// The strip table is honoured as given rather than assuming one strip, so a
// multi-strip file is fine; what is not allowed is a strip count that disagrees
// with rows/rowsPerStrip, or a strip that claims fewer bytes than its rows need,
// or one that runs past the end of the file.
namespace {

// Reading a TIFF's pixels needs a 64-bit file offset and no text-mode
// translation, neither of which the POSIX names give on Windows: there is no
// pread, off_t is 32 bits, and _open without _O_BINARY would rewrite CRLF in the
// middle of a frame.  Each call site here owns its own descriptor, so seeking
// before every read costs nothing and shares nothing.
static inline int tiffOpenForRead(const char *filename) {
#ifdef _WIN32
    return _open(filename, _O_RDONLY | _O_BINARY);
#else
    return open(filename, O_RDONLY);
#endif
}

static inline int64_t tiffPread(int fd, void *buf, size_t count, int64_t offset) {
#ifdef _WIN32
    if (_lseeki64(fd, offset, SEEK_SET) < 0) return -1;
    return _read(fd, buf, (unsigned int)count);
#else
    return pread(fd, buf, count, (off_t)offset);
#endif
}

static inline int64_t tiffFileSize(int fd) {
#ifdef _WIN32
    return _lseeki64(fd, 0, SEEK_END);
#else
    return (int64_t)lseek(fd, 0, SEEK_END);
#endif
}

struct TiffDirectLayout {
    bool usable = false;
    int rows = 0, cols = 0, channels = 0, rowsPerStrip = 0;
    std::vector<uint64_t> stripOffsets;
};

static inline bool hostIsLittleEndian() {
    const uint16_t probe = 1;
    return *reinterpret_cast<const unsigned char*>(&probe) == 1;
}

static inline uint16_t tiffRead16(const uint8_t *p, bool littleEndian) {
    return littleEndian ? (uint16_t)(p[0] | (p[1] << 8))
                        : (uint16_t)((p[0] << 8) | p[1]);
}

static inline uint32_t tiffRead32(const uint8_t *p, bool littleEndian) {
    return littleEndian ? (uint32_t)(p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24))
                        : (uint32_t)(((uint32_t)p[0] << 24) | (p[1] << 16) | (p[2] << 8) | p[3]);
}

// A TIFF field's values, whether they sit in the entry itself or out of line.
// SHORT and LONG only — every field this cares about is one of the two.
static bool tiffFieldValues(int fd, const uint8_t *entry, bool le,
                            std::vector<uint64_t> &out) {
    const uint16_t type = tiffRead16(entry + 2, le);
    const uint32_t count = tiffRead32(entry + 4, le);
    const int width = (type == 3) ? 2 : (type == 4) ? 4 : 0;
    if (width == 0) return false;                        // not a SHORT/LONG field
    if (count == 0 || count > (1u << 22)) return false;   // absurd strip table
    out.clear();
    out.reserve(count);
    const size_t bytes = (size_t)count * width;
    if (bytes <= 4) {
        for (uint32_t i = 0; i < count; ++i)
            out.push_back(width == 2 ? tiffRead16(entry + 8 + i * 2, le)
                                     : tiffRead32(entry + 8 + i * 4, le));
        return true;
    }
    std::vector<uint8_t> buf(bytes);
    const uint32_t offset = tiffRead32(entry + 8, le);
    size_t got = 0;
    while (got < bytes) {
        const int64_t n = tiffPread(fd, buf.data() + got, bytes - got,
                                    (int64_t)offset + (int64_t)got);
        if (n <= 0) return false;
        got += (size_t)n;
    }
    for (uint32_t i = 0; i < count; ++i)
        out.push_back(width == 2 ? tiffRead16(buf.data() + i * 2, le)
                                 : tiffRead32(buf.data() + i * 4, le));
    return true;
}

static TiffDirectLayout tiffProbeDirect(const char *filename) {
    TiffDirectLayout layout;
    if (!filename) return layout;

    const int fd = tiffOpenForRead(filename);
    if (fd < 0) return layout;
    struct Closer { int fd; ~Closer() { close(fd); } } closer{fd};

    const int64_t fileSize = tiffFileSize(fd);
    if (fileSize <= 8) return layout;

    uint8_t header[8];
    if (tiffPread(fd, header, 8, 0) != 8) return layout;
    const bool le = header[0] == 'I' && header[1] == 'I';
    const bool be = header[0] == 'M' && header[1] == 'M';
    if (!le && !be) return layout;
    if (le != hostIsLittleEndian()) return layout;   // 16-bit samples need host order
    if (tiffRead16(header + 2, le) != 42) return layout;   // 43 is BigTIFF

    const uint32_t ifd = tiffRead32(header + 4, le);
    uint8_t countBuf[2];
    if (tiffPread(fd, countBuf, 2, (int64_t)ifd) != 2) return layout;
    const int entries = tiffRead16(countBuf, le);
    if (entries <= 0) return layout;

    // -1 means "the file did not say", which for most of these means the default
    long long width = -1, height = -1, compression = -1, photometric = -1;
    long long samplesPerPixel = -1, rowsPerStrip = -1, planar = -1, predictor = -1;
    long long fillOrder = -1, orientation = -1;
    std::vector<uint64_t> bitsPerSample, sampleFormat, stripOffsets, stripByteCounts;
    bool tiled = false, extraSamples = false, unreadableField = false;

    std::vector<uint64_t> values;
    for (int i = 0; i < entries; ++i) {
        uint8_t entry[12];
        if (tiffPread(fd, entry, 12, (int64_t)ifd + 2 + (int64_t)i * 12) != 12) return layout;
        const int tag = tiffRead16(entry, le);
        auto scalar = [&]() -> long long {
            if (!tiffFieldValues(fd, entry, le, values) || values.empty()) {
                unreadableField = true;
                return -1;
            }
            return (long long)values[0];
        };
        switch (tag) {
            case 256: width           = scalar(); break;   // ImageWidth
            case 257: height          = scalar(); break;   // ImageLength
            case 259: compression     = scalar(); break;
            case 262: photometric     = scalar(); break;
            case 266: fillOrder       = scalar(); break;
            case 274: orientation     = scalar(); break;
            case 277: samplesPerPixel = scalar(); break;
            case 278: rowsPerStrip    = scalar(); break;
            case 284: planar          = scalar(); break;
            case 317: predictor       = scalar(); break;
            case 322: case 323: tiled = true; break;       // TileWidth / TileLength
            case 338: extraSamples = true; break;
            case 258:                                       // BitsPerSample
                if (!tiffFieldValues(fd, entry, le, bitsPerSample)) unreadableField = true;
                break;
            case 339:                                       // SampleFormat
                if (!tiffFieldValues(fd, entry, le, sampleFormat)) unreadableField = true;
                break;
            case 273:                                       // StripOffsets
                if (!tiffFieldValues(fd, entry, le, stripOffsets)) unreadableField = true;
                break;
            case 279:                                       // StripByteCounts
                if (!tiffFieldValues(fd, entry, le, stripByteCounts)) unreadableField = true;
                break;
            default: break;
        }
    }
    if (unreadableField || tiled || extraSamples) return layout;

    if (width <= 0 || height <= 0) return layout;
    // The same ceilings cv::imread applies (OPENCV_IO_MAX_IMAGE_*), so that a file too
    // large for it does not quietly become one this path loads.  Overriding them through
    // the environment would raise imread's limit and not this one, which errs the safe
    // way: the file goes to imread.
    if ((uint64_t)width > (1u << 20) || (uint64_t)height > (1u << 20)) return layout;
    if ((uint64_t)width * (uint64_t)height > (1ull << 30)) return layout;
    if (compression != 1) return layout;                       // uncompressed only
    if (planar != -1 && planar != 1) return layout;            // chunky only
    if (predictor != -1 && predictor != 1) return layout;
    if (fillOrder != -1 && fillOrder != 1) return layout;
    if (orientation != -1 && orientation != 1) return layout;  // top-left only
    if (samplesPerPixel != 1 && samplesPerPixel != 3) return layout;
    if (photometric != (samplesPerPixel == 1 ? 1 : 2)) return layout;  // gray / RGB
    if ((long long)bitsPerSample.size() != samplesPerPixel) return layout;
    for (uint64_t b : bitsPerSample) if (b != 16) return layout;       // 16-bit only
    for (uint64_t f : sampleFormat) if (f != 1) return layout;         // unsigned only
    if (stripOffsets.empty() || stripOffsets.size() != stripByteCounts.size()) return layout;

    // A missing or 0xFFFFFFFF RowsPerStrip means the whole image is one strip
    if (rowsPerStrip <= 0 || rowsPerStrip > height) rowsPerStrip = height;

    const uint64_t expectedStrips = ((uint64_t)height + rowsPerStrip - 1) / rowsPerStrip;
    if (stripOffsets.size() != expectedStrips) return layout;

    const uint64_t rowBytes = (uint64_t)width * samplesPerPixel * 2;
    for (size_t s = 0; s < stripOffsets.size(); ++s) {
        const uint64_t stripRows =
          std::min<uint64_t>(rowsPerStrip, (uint64_t)height - (uint64_t)s * rowsPerStrip);
        const uint64_t need = rowBytes * stripRows;
        if (stripByteCounts[s] < need) return layout;
        if (stripOffsets[s] + need > (uint64_t)fileSize) return layout;
    }

    layout.usable = true;
    layout.rows = (int)height;
    layout.cols = (int)width;
    layout.channels = (int)samplesPerPixel;
    layout.rowsPerStrip = (int)rowsPerStrip;
    layout.stripOffsets = std::move(stripOffsets);
    return layout;
}

// Reads the strips straight into a Mat.  Returns an empty Mat if anything about
// the read falls short, so the caller can still go to imread.
static cv::Mat tiffReadDirect(const char *filename, const TiffDirectLayout &layout) {
    cv::Mat mat(layout.rows, layout.cols,
                CV_MAKETYPE(CV_16U, layout.channels));
    if (!mat.isContinuous()) return cv::Mat();   // strips land across whole rows

    const int fd = tiffOpenForRead(filename);
    if (fd < 0) return cv::Mat();
    struct Closer { int fd; ~Closer() { close(fd); } } closer{fd};

    const size_t rowBytes = (size_t)layout.cols * layout.channels * 2;
    for (size_t s = 0; s < layout.stripOffsets.size(); ++s) {
        const int y0 = (int)s * layout.rowsPerStrip;
        const int stripRows = std::min(layout.rowsPerStrip, layout.rows - y0);
        if (stripRows <= 0) break;
        const size_t want = rowBytes * (size_t)stripRows;
        uint8_t *dst = mat.ptr(y0);
        size_t got = 0;
        while (got < want) {
            const int64_t n = tiffPread(fd, dst + got, want - got,
                                        (int64_t)(layout.stripOffsets[s] + got));
            if (n <= 0) return cv::Mat();
            got += (size_t)n;
        }
    }

    // TIFF stores RGB; OpenCV hands back BGR, and imread does this same swap
    if (layout.channels == 3) cv::cvtColor(mat, mat, cv::COLOR_RGB2BGR);
    return mat;
}

} // namespace

bool mat_wrapper_tiff_is_fast_readable(const char *filename) {
    try {
        return tiffProbeDirect(filename).usable;
    } catch (...) {
        return false;
    }
}

MatWrapperRef mat_wrapper_load(const char *filename) {
    try {
        cv::Mat img;
        const TiffDirectLayout direct = tiffProbeDirect(filename);
        if (direct.usable) {
            img = tiffReadDirect(filename, direct);
            if (img.empty())
                Log_w("direct TIFF read of %s came up short, falling back", filename);
        }
        if (img.empty()) img = cv::imread(std::string(filename), cv::IMREAD_UNCHANGED);
        if (img.empty()) {
            Log_w("Failed to load image from filename %s", filename);
            return nullptr;
        }
        Log_d("Loaded from filename %s", filename);
        return wrap(img);
    } catch (const std::exception &e) {
        Log_e("C++ exception: %s", e.what());
    } catch (...) {
        Log_e("Unknown exception loading %s", filename);
    }
    return nullptr;
}

MatWrapperRef mat_wrapper_clone(MatWrapperRef ref) {
    if (!ref) return nullptr;
    try {
        return new MatWrapperImpl(ref->mat);
    } KHT_CATCH_LOG("mat_wrapper_clone")
    return nullptr;
}

// Shares ref's buffer rather than copying it — see the contract in MatWrapper.h.
MatWrapperRef mat_wrapper_alias(MatWrapperRef ref) {
    if (!ref) return nullptr;
    try {
        return new MatWrapperImpl(MatWrapperImpl::Alias{}, ref->mat);
    } KHT_CATCH_LOG("mat_wrapper_alias")
    return nullptr;
}

MatWrapperRef mat_wrapper_share(MatWrapperRef ref) {
    if (!ref) return nullptr;
    return new MatWrapperImpl(MatWrapperImpl::View{}, ref->mat);
}

void mat_wrapper_release(MatWrapperRef ref) {
    delete ref;
}

MatWrapperRef mat_wrapper_create(int64_t width, int64_t height, int cvType,
                                 size_t bytesPerRow, void *data,
                                 bool takeOwnership) {
    try {
        if (takeOwnership) {
            cv::Mat mat((int)height, (int)width, cvType, data, bytesPerRow);
            return new MatWrapperImpl(mat); // clones
        } else {
            return new MatWrapperImpl((int)height, (int)width, cvType, data, bytesPerRow);
        }
    } KHT_CATCH_LOG("mat_wrapper_create")
    return nullptr;
}

// An owned, continuous, uninitialised Mat the caller fills through mat_wrapper_data_ptr.
MatWrapperRef mat_wrapper_new(int64_t width, int64_t height, int cvType) {
    try {
        cv::Mat mat((int)height, (int)width, cvType);
        if (mat.empty()) return nullptr;
        return new MatWrapperImpl(MatWrapperImpl::Adopt{}, mat); // fresh, refcount 1: shared, not copied
    } KHT_CATCH_LOG("mat_wrapper_new")
    return nullptr;
}

// A cv::MatAllocator whose memory belongs to somebody else (a pooled Metal buffer). The Mat
// it backs is an ordinary refcounted one: copies of it share the UMatData, and `deallocate`
// runs when the LAST copy drops, which is when the caller's release function may hand the
// memory on. (A Mat over bare external memory has u == nullptr, so its copies keep nothing alive.)
namespace {
struct ExternalOwner {
    void (*release)(void *context);
    void *context;
};

thread_local ExternalOwner *g_pendingExternal = nullptr;
thread_local void *g_pendingData = nullptr;

class ExternalMatAllocator final : public cv::MatAllocator {
public:
    cv::UMatData *allocate(int dims, const int *sizes, int type, void *data0, size_t *step,
                           cv::AccessFlag, cv::UMatUsageFlags) const override {
        void *data = data0 ? data0 : g_pendingData;
        CV_Assert(data && g_pendingExternal && dims == 2);
        size_t total = CV_ELEM_SIZE(type);
        if (step) { step[1] = total; }
        total *= sizes[1];
        if (step) { step[0] = total; }
        total *= sizes[0];
        auto *u = new cv::UMatData(this);
        u->data = u->origdata = static_cast<uchar *>(data);
        u->size = total;
        u->flags |= cv::UMatData::USER_ALLOCATED;
        u->userdata = g_pendingExternal;
        g_pendingExternal = nullptr;
        g_pendingData = nullptr;
        return u;
    }
    bool allocate(cv::UMatData *u, cv::AccessFlag, cv::UMatUsageFlags) const override { return u != nullptr; }
    void deallocate(cv::UMatData *u) const override {
        if (!u) return;
        auto *owner = static_cast<ExternalOwner *>(u->userdata);
        delete u;
        if (owner) {
            if (owner->release) owner->release(owner->context);
            delete owner;
        }
    }
};

ExternalMatAllocator &externalAllocator() {
    static ExternalMatAllocator instance;
    return instance;
}
} // namespace

// A continuous Mat over `data` whose lifetime is tied to OpenCV's own refcount: `release(context)`
// runs once, on whichever thread drops the last copy of the Mat.
MatWrapperRef mat_wrapper_create_external(int64_t width, int64_t height, int cvType,
                                          void *data, void (*release)(void *context), void *context) {
    if (!data || width <= 0 || height <= 0) { if (release) release(context); return nullptr; }
    auto *owner = new (std::nothrow) ExternalOwner{release, context};
    if (!owner) { if (release) release(context); return nullptr; }
    try {
        cv::Mat mat;
        g_pendingExternal = owner;
        g_pendingData = data;
        mat.allocator = &externalAllocator();
        mat.create((int)height, (int)width, cvType);
        g_pendingExternal = nullptr;
        g_pendingData = nullptr;
        // refcount 1, allocator-backed, continuous: shared by the wrapper, not cloned.
        return new MatWrapperImpl(MatWrapperImpl::Adopt{}, mat);
    } catch (...) {
        // If allocate() ran, the Mat's destructor already released `owner`; if it did not, do it here.
        if (g_pendingExternal == owner) {
            g_pendingExternal = nullptr;
            g_pendingData = nullptr;
            delete owner;
            if (release) release(context);
        }
    }
    return nullptr;
}

bool mat_wrapper_has_refcounted_buffer(MatWrapperRef ref) { return ref && ref->mat.u != nullptr; }

// --- Properties ---

int64_t    mat_wrapper_rows(MatWrapperRef ref) { return ref ? ref->mat.rows : 0; }
int64_t    mat_wrapper_cols(MatWrapperRef ref) { return ref ? ref->mat.cols : 0; }
int64_t    mat_wrapper_channels(MatWrapperRef ref) { return ref ? ref->mat.channels() : 0; }
int        mat_wrapper_type(MatWrapperRef ref) { return ref ? ref->mat.type() : 0; }
size_t     mat_wrapper_step(MatWrapperRef ref) { return ref ? ref->mat.step : 0; }
size_t     mat_wrapper_data_length(MatWrapperRef ref) { return ref ? ref->mat.total() * ref->mat.elemSize() : 0; }
size_t     mat_wrapper_length_in_bytes(MatWrapperRef ref) { return mat_wrapper_data_length(ref); }
bool       mat_wrapper_is_empty(MatWrapperRef ref) { return !ref || ref->mat.empty(); }
const void *mat_wrapper_data_ptr(MatWrapperRef ref) { return ref ? ref->mat.data : nullptr; }

int64_t mat_wrapper_bits_per_pixel(MatWrapperRef ref) {
    return ref ? (int64_t)(ref->mat.elemSize() * 8) : 0;
}

int64_t mat_wrapper_bits_per_component(MatWrapperRef ref) {
    return ref ? (int64_t)(ref->mat.elemSize1() * 8) : 0;
}

bool mat_wrapper_owns_data(MatWrapperRef ref) {
    return ref && ref->mat.u != nullptr;
}

// --- Operations ---

// Writes `mat` to `fname` via a uniquely-named temp file, fsync, and an atomic rename —
// shared by every encoder here (TIFF output, JPEG previews) so none of them can regress
// back to a direct in-place write.
//
// The temp filename is unique per call, not just per destination: two writers targeting
// the same path used to share one deterministic `<name>.tmp.<ext>` temp file (or, for the
// jpeg path, no temp file at all), so nothing stopped their imwrite calls from interleaving
// into one corrupt file before either writer's rename ever ran — the rename can't protect
// against a collision that already happened one step earlier. The pid+sequence suffix means
// concurrent writers (same process or two) always get their own temp file, so the worst
// that can happen is a clean last-one-wins at the rename.
static bool writeMatAtomically(const cv::Mat &mat, const std::string &fname,
                               const std::vector<int> &params, const char *logLabel,
                               bool durable = true) {
    if (mat.empty()) {
        Log_w("%s: not writing empty mat to %s", logLabel, fname.c_str());
        return false;
    }

    std::string extension, base;
    size_t dotPos = fname.find_last_of('.');
    size_t slashPos = fname.find_last_of("/\\");
    if (dotPos != std::string::npos && (slashPos == std::string::npos || dotPos > slashPos)) {
        extension = fname.substr(dotPos + 1);
        base = fname.substr(0, dotPos);
    } else {
        base = fname;
    }

    std::string unique = std::to_string(currentProcessId()) + "-" +
      std::to_string(writeSequence_.fetch_add(1, std::memory_order_relaxed));
    std::string tmp = extension.empty()
      ? fname + ".tmp." + unique
      : base + ".tmp." + unique + "." + extension;

    // imwrite returns false rather than throwing for some failures (an unsupported
    // extension, an encoder that could not be initialised), so the return value has to
    // be checked as well as the exception caught. A full disk usually throws, but not
    // always — and either way the caller has to be told.
    if (!cv::imwrite(tmp, mat, params)) {
        Log_e("%s: imwrite failed for %s", logLabel, fname.c_str());
        std::error_code ignored;
        std::filesystem::remove(tmp, ignored);
        return false;
    }

    // `durable == false` is for cache files that are recomputed when missing or
    // unreadable: the rename below is still atomic, so a reader never sees a torn file,
    // and after a crash an unflushed one fails to decode and is rebuilt.  Skipping the
    // fsync keeps a full-size write from queueing behind the disk's whole write backlog.
    // A volume that reports write errors late says so here, and then the temp file is not to be
    // trusted over what it would replace.
    if (durable) {
        if (const int error = flushFile(tmp)) {
            Log_e("%s: flush failed for %s: %s", logLabel, fname.c_str(),
                  std::generic_category().message(error).c_str());
            std::error_code ignored;
            std::filesystem::remove(tmp, ignored);
            return false;
        }
    }

    // std::filesystem::rename replaces an existing destination atomically
    // on every platform we support (POSIX rename(2) does this natively;
    // the MS STL implements it via MoveFileExW with MOVEFILE_REPLACE_EXISTING).
    // POSIX rename(3) would also replace, but Windows' CRT rename(3) fails
    // with EEXIST if the destination already exists — which is why we don't
    // use the plain C call here.
    //
    // On Windows the rename fails while something else (a reader, a virus scanner) holds the
    // destination open, which usually passes in moments.  So a failed rename — never the encode —
    // is retried with a doubling delay, the same schedule as Config.retryingSharingViolation:
    // from 25ms, sleeping 2s at most in total.  Every error is retried, not just the Windows ones.
    std::error_code ec;
    std::filesystem::rename(tmp, fname, ec);
    int delayMs = 25;
    for (int sleptMs = 0; ec && sleptMs + delayMs <= 2000; sleptMs += delayMs, delayMs *= 2) {
        Log_w("%s: rename failed for %s, retrying in %dms: %s",
              logLabel, fname.c_str(), delayMs, ec.message().c_str());
        std::this_thread::sleep_for(std::chrono::milliseconds(delayMs));
        std::filesystem::rename(tmp, fname, ec);
    }
    if (ec) {
        Log_e("%s: rename failed for %s: %s", logLabel, fname.c_str(), ec.message().c_str());
        std::error_code ignored;
        std::filesystem::remove(tmp, ignored);
        return false;
    }
    return true;
}

// Whether LZW with OpenCV's horizontal predictor takes enough off this image to be worth what it
// costs to write.  It costs a good deal — on a whole merge phase of 24 MP night frames the LZW
// encode was 15% of the CPU — and night-sky noise does not compress: each final frame came out at
// 148 MB against 144 MB uncompressed.  Smooth frames, and the 8-bit masks, compress several-fold
// and keep their compression.
//
// The file's own encoder is the measure: a few rows spread evenly over the image are encoded the
// way the file would be (OpenCV gives a wide image one row to a strip, and each strip is
// compressed on its own, so a row's compressed size does not depend on its neighbours), and the
// image is written uncompressed unless that comes off by a tenth or more.  `STAR_TIFF_COMPRESSION`
// in the environment overrides it: `lzw` always compresses (what was written before), `none`
// never does, anything else (or nothing) is this rule.  Images under 8 MB are always compressed as
// before: they are cheap, and thumbnails and previews are not what this is for.
static bool lzwWorthIt(const cv::Mat &m) {
    const char *env = std::getenv("STAR_TIFF_COMPRESSION");
    if (env && std::strcmp(env, "lzw") == 0) return true;
    if (env && std::strcmp(env, "none") == 0) return false;
    const size_t bytes = m.total() * m.elemSize();
    if (bytes < (8u << 20) || m.rows < 64 || m.dims != 2) return true;
    try {
        const int k = 32;
        cv::Mat sample(k, m.cols, m.type());
        for (int i = 0; i < k; ++i)
            m.row((int)(((int64_t)(2 * i + 1) * m.rows) / (2 * k))).copyTo(sample.row(i));
        std::vector<uchar> encoded;
        if (!cv::imencode(".tiff", sample, encoded)) return true;
        const double raw = (double)k * m.cols * (double)m.elemSize();
        const double ratio = (double)encoded.size() / raw;
        Log_d("writeTo: LZW on %d sample rows comes to %.3f of raw", k, ratio);
        return ratio < 0.90;
    } catch (...) {
        return true;
    }
}

static bool nameIsTiff(const char *filename) {
    const std::string name(filename);
    auto ends = [&](const char *suffix) {
        const size_t n = std::strlen(suffix);
        if (name.size() < n) return false;
        for (size_t i = 0; i < n; ++i)
            if (std::tolower((unsigned char)name[name.size() - n + i]) != suffix[i]) return false;
        return true;
    };
    return ends(".tif") || ends(".tiff");
}

static bool nameIsJpeg(const char *filename) {
    const std::string name(filename);
    auto ends = [&](const char *suffix) {
        const size_t n = std::strlen(suffix);
        if (name.size() < n) return false;
        for (size_t i = 0; i < n; ++i)
            if (std::tolower((unsigned char)name[name.size() - n + i]) != suffix[i]) return false;
        return true;
    };
    return ends(".jpg") || ends(".jpeg");
}

// jpegQuality <= 0 leaves OpenCV's default (95); it only matters for a JPEG name.
static bool writeToImpl(MatWrapperRef ref, const char *filename, int jpegQuality) {
    if (!ref) return false;
    try {
        Log_d("writeTo: %s", filename);
        std::vector<int> params;
        if (jpegQuality > 0 && nameIsJpeg(filename))
            params = {cv::IMWRITE_JPEG_QUALITY, std::min(jpegQuality, 100)};
        if (nameIsTiff(filename) && !lzwWorthIt(ref->mat))
            params = {cv::IMWRITE_TIFF_COMPRESSION, 1};     // as writeCacheTo
        return writeMatAtomically(ref->mat, std::string(filename), params, "writeTo");
    } catch (const std::exception &e) {
        // Where a full disk usually lands: libtiff fails to write, OpenCV turns that into
        // a cv::Exception. Caught and logged here since it must not cross the extern "C"
        // boundary — but until this returned a value, that log line was the only trace and
        // the Swift caller carried on as though the frame had been written.
        Log_e("writeTo: %s C++ exception: %s", filename, e.what());
    } catch (...) {
        Log_e("writeTo: %s unknown exception", filename);
    }
    return false;
}

bool mat_wrapper_write_to(MatWrapperRef ref, const char *filename) {
    return writeToImpl(ref, filename, 0);
}

bool mat_wrapper_write_to_quality(MatWrapperRef ref, const char *filename, int jpegQuality) {
    return writeToImpl(ref, filename, jpegQuality);
}

bool mat_wrapper_write_cache_to(MatWrapperRef ref, const char *filename) {
    if (!ref) return false;
    try {
        Log_d("writeCacheTo: %s", filename);
        // Uncompressed, so `mat_wrapper_load` can read it back through tiffReadDirect:
        // LZW saved 0-8% on this data and cost every re-read a trip through imread.
        std::vector<int> params = {cv::IMWRITE_TIFF_COMPRESSION, 1};
        return writeMatAtomically(ref->mat, std::string(filename), params,
                                  "writeCacheTo", /*durable=*/false);
    } catch (const std::exception &e) {
        Log_e("writeCacheTo: %s C++ exception: %s", filename, e.what());
    } catch (...) {
        Log_e("writeCacheTo: %s unknown exception", filename);
    }
    return false;
}

bool mat_wrapper_save_jpeg(MatWrapperRef ref, uint32_t quality, const char *filename,
                           bool stretched) {
    if (!ref) return false;
    try {
        cv::Mat eightBit = stretched ? ensure8UStretched(ref->mat) : ensure8U(ref->mat);
        std::vector<int> params = {cv::IMWRITE_JPEG_QUALITY, (int)quality};
        return writeMatAtomically(eightBit, std::string(filename), params, "saveJpeg");
    } KHT_CATCH_LOG("mat_wrapper_save_jpeg")
    return false;
}

MatWrapperRef mat_wrapper_bottom_crop(MatWrapperRef ref, int n) {
    if (!ref) return nullptr;
    try {
        int newHeight = ref->mat.rows - n;
        if (newHeight <= 0) {
            Log_w("invalid newHeight %d", newHeight);
            return wrap(cv::Mat());
        }
        cv::Rect roi(0, n, ref->mat.cols, newHeight);
        return wrap(ref->mat(roi));
    } KHT_CATCH_LOG("mat_wrapper_bottom_crop")
    return nullptr;
}

MatWrapperRef mat_wrapper_up_scale(MatWrapperRef ref, uint64_t width, uint64_t height) {
    if (!ref) return nullptr;
    try {
        cv::Mat output;
        cv::resize(ref->mat, output, cv::Size((int)width, (int)height), 0, 0, cv::INTER_CUBIC);
        return wrap(output);
    } KHT_CATCH_LOG("mat_wrapper_up_scale")
    return nullptr;
}

MatWrapperRef mat_wrapper_down_scale(MatWrapperRef ref, uint64_t width, uint64_t height) {
    if (!ref) return nullptr;
    try {
        cv::Mat output;
        cv::resize(ref->mat, output, cv::Size((int)width, (int)height), 0, 0, cv::INTER_AREA);
        return wrap(output);
    } KHT_CATCH_LOG("mat_wrapper_down_scale")
    return nullptr;
}

MatWrapperRef mat_wrapper_ensure_eight_bit(MatWrapperRef ref, bool stretched) {
    if (!ref) return nullptr;
    try {
        return wrap(stretched ? ensure8UStretched(ref->mat) : ensure8U(ref->mat));
    } KHT_CATCH_LOG("mat_wrapper_ensure_eight_bit")
    return nullptr;
}

// Convert to single-channel 8-bit grayscale — required for horizon masks
MatWrapperRef mat_wrapper_ensure_gray_8u(MatWrapperRef ref) {
    if (!ref) return nullptr;
    try {
        cv::Mat result = ensure8UStretched(ref->mat);
        if (result.channels() > 1) {
            cv::Mat gray;
            if (result.channels() == 4)      cv::cvtColor(result, gray, cv::COLOR_BGRA2GRAY);
            else if (result.channels() == 3) cv::cvtColor(result, gray, cv::COLOR_BGR2GRAY);
            else                             gray = result;   // shouldn't happen, but be safe
            return wrap(gray);
        }
        return wrap(result);
    } KHT_CATCH_LOG("mat_wrapper_ensure_gray_8u")
    return nullptr;
}

MatWrapperRef mat_wrapper_add_white_rows_on_top(MatWrapperRef ref, int rows) {
    if (!ref) return nullptr;
    try {
        cv::Scalar white;
        int ch = ref->mat.channels();
        if (ch == 1) white = cv::Scalar(255);
        else if (ch == 3) white = cv::Scalar(255, 255, 255);
        else if (ch == 4) white = cv::Scalar(255, 255, 255, 255);
        else white = cv::Scalar(255);

        cv::Mat result;
        cv::copyMakeBorder(ref->mat, result, rows, 0, 0, 0, cv::BORDER_CONSTANT, white);
        return wrap(result);
    } KHT_CATCH_LOG("mat_wrapper_add_white_rows_on_top")
    return nullptr;
}

bool mat_wrapper_is_16_bits(MatWrapperRef ref) {
    return ref && ref->mat.depth() == CV_16U;
}

bool mat_wrapper_is_8_bits(MatWrapperRef ref) {
    return ref && ref->mat.depth() == CV_8U;
}

// Both of these return a NEW ref that the caller owns and releases, but when no
// conversion is needed it shares the existing pixels rather than copying them.  Deep
// copying a conversion that does nothing cost a full frame — 241MB at 42MP, and
// finishSelective calls ensure16Bits twice per merge.
//
// Sharing is the semantic these already had one level up: PixelatedImage.ensure16Bits
// returns `self` when the mat is already 16-bit, so callers have always had to tolerate
// getting the same pixels back.  The clone was only ever reached by the two sites that
// bypass that property and call through MatWrapper directly.
//
// As with mat_wrapper_alias, neither handle may be mutated afterwards.  Nothing does:
// mat_wrapper_data_ptr is const, and the one Swift accessor that casts it away
// (MatWrapper.mutableBuffer) has no callers.
MatWrapperRef mat_wrapper_ensure_16_bits(MatWrapperRef ref) {
    if (!ref) return nullptr;
    try {
        if (ref->mat.depth() != CV_16U) {
            cv::Mat img16;
            ref->mat.convertTo(img16, CV_16U, 257.0);
            return wrap(img16);
        }
        return mat_wrapper_alias(ref);
    } KHT_CATCH_LOG("mat_wrapper_ensure_16_bits")
    return nullptr;
}

MatWrapperRef mat_wrapper_ensure_8_bits(MatWrapperRef ref) {
    if (!ref) return nullptr;
    try {
        if (ref->mat.depth() != CV_8U) {
            cv::Mat img8;
            ref->mat.convertTo(img8, CV_8U, 1.0/257.0);
            return wrap(img8);
        }
        return mat_wrapper_alias(ref);
    } KHT_CATCH_LOG("mat_wrapper_ensure_8_bits")
    return nullptr;
}

double mat_wrapper_at_double(MatWrapperRef ref, int row, int col) {
    if (!ref) return 0.0;
    try {
        return ref->mat.at<double>(row, col);
    } KHT_CATCH_LOG("mat_wrapper_at_double")
    return 0.0;
}

// --- Homography ---

bool mat_wrapper_get_homography_values(MatWrapperRef ref, double *out9) {
    if (!ref || ref->mat.empty() || ref->mat.rows != 3 || ref->mat.cols != 3 || ref->mat.type() != CV_64F)
        return false;
    try {
        for (int r = 0; r < 3; r++)
            for (int c = 0; c < 3; c++)
                out9[r * 3 + c] = ref->mat.at<double>(r, c);
        return true;
    } KHT_CATCH_LOG("mat_wrapper_get_homography_values")
    return false;
}

MatWrapperRef mat_wrapper_from_homography_values(const double *values9) {
    try {
        cv::Mat H(3, 3, CV_64F);
        for (int r = 0, i = 0; r < 3; r++)
            for (int c = 0; c < 3; c++, i++)
                H.at<double>(r, c) = values9[i];
        return wrap(H);
    } KHT_CATCH_LOG("mat_wrapper_from_homography_values")
    return nullptr;
}

// --- Matrix split/combine ---

int mat_wrapper_split(MatWrapperRef ref, int tileWidth, int tileHeight,
                      double overlapPercent, CImageMatrixElement **outElements) {
    if (!ref || outElements == nullptr) return 0;
    try {
        int stepX = (int)(tileWidth * (1.0 - overlapPercent));
        int stepY = (int)(tileHeight * (1.0 - overlapPercent));
        if (stepX <= 0 || stepY <= 0) return 0;

        // Count tiles
        int count = 0;
        for (int y = 0; y < ref->mat.rows; y += stepY)
            for (int x = 0; x < ref->mat.cols; x += stepX)
                count++;

        auto *elems = (CImageMatrixElement *)malloc(sizeof(CImageMatrixElement) * count);
        if (!elems) return 0;
        int idx = 0;
        for (int y = 0; y < ref->mat.rows; y += stepY) {
            for (int x = 0; x < ref->mat.cols; x += stepX) {
                int w = std::min(tileWidth, ref->mat.cols - x);
                int h = std::min(tileHeight, ref->mat.rows - y);
                cv::Rect roi(x, y, w, h);
                elems[idx].x = x;
                elems[idx].y = y;
                elems[idx].width = w;
                elems[idx].height = h;
                elems[idx].image = wrap(ref->mat(roi));
                idx++;
            }
        }

        *outElements = elems;
        return count;
    } KHT_CATCH_LOG("mat_wrapper_split")
    return 0;
}

MatWrapperRef mat_wrapper_combine(const CImageMatrixElement *elements, int count) {
    if (!elements || count <= 0) return nullptr;
    try {
        int maxX = 0, maxY = 0;
        for (int i = 0; i < count; i++) {
            maxX = std::max(maxX, elements[i].x + elements[i].width);
            maxY = std::max(maxY, elements[i].y + elements[i].height);
        }

        const cv::Mat& first = elements[0].image->mat;
        cv::Mat combined(maxY, maxX, first.type(), cv::Scalar::all(0));

        for (int i = 0; i < count; i++) {
            const cv::Mat& tile = elements[i].image->mat;
            cv::Rect roi(elements[i].x, elements[i].y, elements[i].width, elements[i].height);
            tile.copyTo(combined(roi));
        }

        return wrap(combined);
    } KHT_CATCH_LOG("mat_wrapper_combine")
    return nullptr;
}

// --- CV type helper ---

int mat_wrapper_cv_type_for(int bitsPerComponent, int componentsPerPixel) {
    if (bitsPerComponent == 8) {
        if (componentsPerPixel == 1) return CV_8UC1;
        if (componentsPerPixel == 3) return CV_8UC3;
        if (componentsPerPixel == 4) return CV_8UC4;
    } else if (bitsPerComponent == 16) {
        if (componentsPerPixel == 1) return CV_16UC1;
        if (componentsPerPixel == 3) return CV_16UC3;
        if (componentsPerPixel == 4) return CV_16UC4;
    } else if (bitsPerComponent == 32) {
        if (componentsPerPixel == 1) return CV_32FC1;
    }
    return -1;
}

// --- Memory tracking ---

uint64_t mat_wrapper_total_bytes(void) {
    return MatWrapperImpl::totalBytes_.load(std::memory_order_relaxed);
}

uint64_t mat_wrapper_total_instances(void) {
    return MatWrapperImpl::totalInstances_.load(std::memory_order_relaxed);
}
