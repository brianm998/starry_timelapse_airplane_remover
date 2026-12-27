// Writes StarCore's FFmpegMuxer.swift: every muxer the linked libavformat has, with its
// description, its default file extension, and the encoders it can hold.
//
//   muxer_codecs [extra_encoders.txt] > FFmpegMuxer.swift
//
// Run by StarCore/regenerate_ffmpeg_tables.sh, which builds it against the same FFmpeg the
// codec and pixel format tables are generated from, so the three agree.
//
// A container is listed for an encoder only if it can really hold what the encoder writes, in one
// video file (see muxer_holds): the dialog offers exactly these, and any other fails the render.
// Every muxer stays an enum case, listed or not, since config.json names containers by case.
//
// extra_encoders.txt is StarCore's list of encoders that FFmpeg cannot be built with here (see
// that file).  An encoder fits a muxer when its codec does, so each is added to every muxer
// that accepts its codec.

#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <stdio.h>
#include <string.h>
#include <ctype.h>
#include <stdlib.h>

#define MAX_MUXERS 1024
#define MAX_EXTRA 64

struct extra_encoder {
    char name[64];
    enum AVCodecID codec_id;
};
static struct extra_encoder extras[MAX_EXTRA];
static int extra_count = 0;

static char *trim(char *s) {
    while (isspace((unsigned char)*s)) s++;
    char *end = s + strlen(s);
    while (end > s && isspace((unsigned char)end[-1])) *--end = '\0';
    return s;
}

// Lines of "encoder | codec | description | pixel formats"; only the first two matter here.
static void load_extra_encoders(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) {
        fprintf(stderr, "cannot read %s\n", path);
        exit(1);
    }
    char line[1024];
    while (fgets(line, sizeof line, f)) {
        char *text = trim(line);
        if (!*text || *text == '#') continue;
        char *bar = strchr(text, '|');
        if (!bar) continue;
        *bar++ = '\0';
        char *codec_end = strchr(bar, '|');
        if (codec_end) *codec_end = '\0';
        const char *encoder = trim(text);
        const char *codec = trim(bar);
        const AVCodecDescriptor *descriptor = avcodec_descriptor_get_by_name(codec);
        if (!descriptor || extra_count >= MAX_EXTRA) {
            fprintf(stderr, "%s: unknown codec '%s' for encoder '%s'\n", path, codec, encoder);
            exit(1);
        }
        snprintf(extras[extra_count].name, sizeof extras[extra_count].name, "%s", encoder);
        extras[extra_count].codec_id = descriptor->id;
        extra_count++;
    }
    fclose(f);
}

static const char *excluded_codecs[] = {
    "vnull",
    "anull",
    "libfdk_aac",
    "hdr",
    "wbmp",
    NULL
};

int is_excluded(const char *name) {
    for (int i = 0; excluded_codecs[i] != NULL; i++) {
        if (strcmp(name, excluded_codecs[i]) == 0) {
            return 1;
        }
    }
    return 0;
}

// Muxers that do not write one video file: checksums and test outputs, network streams,
// playlists and segmenters that write many files, metadata, and audio or icon files whose only
// "video" is an attached picture.  They hold nothing here.
static const char *not_a_video_file[] = {
    "null", "crc", "framecrc", "md5", "framemd5", "hash", "framehash", "streamhash",
    "uncodedframecrc", "mkvtimestamp_v2", "ffmetadata", "data",
    "rtsp", "rtp", "rtp_mpegts", "sap", "mpjpeg",
    "tee", "fifo", "segment", "stream_segment,ssegment", "hls", "hds", "dash", "smoothstreaming",
    "webm_chunk", "webm_dash_manifest", "image2",
    "aiff", "flac", "mp3", "oga", "opus", "spx", "ico",
    NULL
};

// Real containers that hold these codecs although FFmpeg cannot say so (avformat_query_codec
// answers "unknown" for a muxer with no codec table, for all but its default codec).  Each pair
// was checked by encoding into the container and reading the codec back with ffprobe.
struct known_holder {
    const char *muxer;
    enum AVCodecID codec_id;
};
#define MPEG_STREAM(muxer) \
    {muxer, AV_CODEC_ID_H264}, {muxer, AV_CODEC_ID_HEVC}, {muxer, AV_CODEC_ID_MPEG4}, \
    {muxer, AV_CODEC_ID_MPEG1VIDEO}, {muxer, AV_CODEC_ID_MPEG2VIDEO}
#define MXF_FILE(muxer) \
    {muxer, AV_CODEC_ID_H264}, {muxer, AV_CODEC_ID_DNXHD}, {muxer, AV_CODEC_ID_PRORES}, \
    {muxer, AV_CODEC_ID_DVVIDEO}, {muxer, AV_CODEC_ID_JPEG2000}, {muxer, AV_CODEC_ID_MPEG2VIDEO}
static const struct known_holder known_holders[] = {
    MPEG_STREAM("mpegts"), MPEG_STREAM("mpeg"), MPEG_STREAM("vob"), MPEG_STREAM("dvd"),
    MXF_FILE("mxf"), MXF_FILE("mxf_opatom"),
    {"gxf", AV_CODEC_ID_DVVIDEO},
    {"ogg", AV_CODEC_ID_VP8},
    {"swf", AV_CODEC_ID_MJPEG},
};

// Still-image codecs that no video container takes.  Their frames go one after another into a
// single file, which is all image2pipe does, and it is offered for no other codec.
static const enum AVCodecID image_pipe_codecs[] = {
    AV_CODEC_ID_ALIAS_PIX, AV_CODEC_ID_BITPACKED, AV_CODEC_ID_BMP, AV_CODEC_ID_PAM,
    AV_CODEC_ID_PBM, AV_CODEC_ID_PCX, AV_CODEC_ID_PFM, AV_CODEC_ID_PGM, AV_CODEC_ID_PGMYUV,
    AV_CODEC_ID_PHM, AV_CODEC_ID_PPM, AV_CODEC_ID_QOI, AV_CODEC_ID_SUNRAST, AV_CODEC_ID_VBN,
    AV_CODEC_ID_XBM, AV_CODEC_ID_XWD,
};

static int muxer_holds(const AVOutputFormat *ofmt, enum AVCodecID codec_id) {
    for (int i = 0; not_a_video_file[i] != NULL; i++) {
        if (strcmp(ofmt->name, not_a_video_file[i]) == 0) return 0;
    }
    if (strcmp(ofmt->name, "image2pipe") == 0) {
        for (size_t i = 0; i < sizeof image_pipe_codecs / sizeof *image_pipe_codecs; i++) {
            if (image_pipe_codecs[i] == codec_id) return 1;
        }
        return 0;
    }
    for (size_t i = 0; i < sizeof known_holders / sizeof *known_holders; i++) {
        if (known_holders[i].codec_id == codec_id && strcmp(ofmt->name, known_holders[i].muxer) == 0) {
            return 1;
        }
    }
    // 1 is yes, 0 is no and a negative value is "unknown", which C would count as true
    return avformat_query_codec(ofmt, codec_id, FF_COMPLIANCE_STRICT) == 1;
}

void print_swift_case_name(const char *name) {
    if (!isalpha(name[0]) && name[0] != '_') {
        putchar('_');
    }
    for (int i = 0; name[i] != '\0'; i++) {
        if (name[i] == '-') {
            putchar('_');
        } else {
            putchar(name[i]);
        }
    }
}

int already_seen(const char *name, char **seen_names, int count) {
    for (int i = 0; i < count; i++) {
        if (strcmp(name, seen_names[i]) == 0) {
            return 1;
        }
    }
    return 0;
}

void print_escaped_string(const char *str) {
    while (*str) {
        if (*str == '"') {
            printf("\\\"");
        } else {
            putchar(*str);
        }
        str++;
    }
}

char *replace_comma_with_comma_dot(const char *input) {
    if (!input) return NULL;
    size_t len = strlen(input);
    size_t max_len = len * 2 + 1;
    char *output = malloc(max_len);
    if (!output) return NULL;
    size_t j = 0;
    for (size_t i = 0; i < len; i++) {
        if (input[i] == ',') {
            output[j++] = ',';
            output[j++] = '.';
        } else {
            output[j++] = input[i];
        }
    }
    output[j] = '\0';
    return output;
}

int main(int argc, char **argv) {
    if (argc > 1) load_extra_encoders(argv[1]);

    void *muxer_iter = NULL;
    const AVOutputFormat *ofmt = NULL;
    void *codec_iter = NULL;
    const AVCodec *codec = NULL;
    char *seen_muxers[MAX_MUXERS];
    int seen_count = 0;

    printf("import Foundation\n\n");
    printf("// Auto Generated by muxer_codecs.c from FFmpeg %s\n\n", av_version_info());
    printf("// DO NOT EDIT BY HAND\n");
    printf("// DO NOT EDIT BY HAND\n");
    printf("// DO NOT EDIT BY HAND\n\n");
    printf("public enum FFmpegMuxer: String, CaseIterable, Codable, Sendable {\n");

    // Enum cases
    while ((ofmt = av_muxer_iterate(&muxer_iter))) {
        if (already_seen(ofmt->name, seen_muxers, seen_count)) continue;
        if (seen_count >= MAX_MUXERS) {
            fprintf(stderr, "Too many muxers, increase MAX_MUXERS\n");
            break;
        }
        seen_muxers[seen_count++] = strdup(ofmt->name);

        printf("    case ");
        print_swift_case_name(ofmt->name);
        int needs_quote = (!isalpha(ofmt->name[0]) && ofmt->name[0] != '_');
        if (needs_quote) {
            printf(" = \"%s\"", ofmt->name);
        }
        printf("\n");
    }
    printf("\n");

    // Description
    printf("    public var description: String {\n        switch self {\n");
    for (int i = 0; i < seen_count; i++) {
        char *safe_name = replace_comma_with_comma_dot(seen_muxers[i]);
        printf("        case .");
        print_swift_case_name(safe_name);
        free(safe_name);
        printf(":\n            return \"");
        muxer_iter = NULL;
        while ((ofmt = av_muxer_iterate(&muxer_iter))) {
            if (strcmp(ofmt->name, seen_muxers[i]) == 0) {
                if (ofmt->long_name) {
                    print_escaped_string(ofmt->long_name);
                } else {
                    printf("N/A");
                }
                break;
            }
        }
        printf("\"\n");
    }
    printf("        }\n    }\n\n");

    // Supported Encoders
    printf("    public var supportedEncoders: [FFmpegEncoder] {\n        switch self {\n");
    for (int i = 0; i < seen_count; i++) {
        char *safe_name = replace_comma_with_comma_dot(seen_muxers[i]);
        printf("        case .");
        print_swift_case_name(safe_name);
        free(safe_name);
        printf(":\n            return [");
        muxer_iter = NULL;
        while ((ofmt = av_muxer_iterate(&muxer_iter))) {
            if (strcmp(ofmt->name, seen_muxers[i]) == 0) {
                int first = 1;
                codec_iter = NULL;
                while ((codec = av_codec_iterate(&codec_iter))) {
                    if (!av_codec_is_encoder(codec)) continue;
                    if (!is_excluded(codec->name) && muxer_holds(ofmt, codec->id)) {
                        if (!first) printf(", ");
                        printf(".");
                        print_swift_case_name(codec->name);
                        first = 0;
                    }
                }
                // the encoders this FFmpeg cannot have: they fit wherever their codec does
                for (int e = 0; e < extra_count; e++) {
                    if (muxer_holds(ofmt, extras[e].codec_id)) {
                        if (!first) printf(", ");
                        printf(".");
                        print_swift_case_name(extras[e].name);
                        first = 0;
                    }
                }
                break;
            }
        }
        printf("]\n");
    }
    printf("        }\n    }\n\n");

    // Default file extension property
    printf("    public var defaultFileExtension: String? {\n        switch self {\n");
    for (int i = 0; i < seen_count; i++) {
        char *safe_name = replace_comma_with_comma_dot(seen_muxers[i]);
        printf("        case .");
        print_swift_case_name(safe_name);
        free(safe_name);
        printf(":\n            return ");
        muxer_iter = NULL;
        const char *ext = NULL;
        while ((ofmt = av_muxer_iterate(&muxer_iter))) {
            if (strcmp(ofmt->name, seen_muxers[i]) == 0) {
                if (ofmt->extensions && strlen(ofmt->extensions) > 0) {
                    // Take first extension before comma
                    char ext_buf[64];
                    strncpy(ext_buf, ofmt->extensions, sizeof(ext_buf));
                    ext_buf[sizeof(ext_buf) - 1] = '\0';
                    char *comma = strchr(ext_buf, ',');
                    if (comma) *comma = '\0';
                    printf("\"%s\"\n", ext_buf);
                } else {
                    printf("nil\n");
                }
                break;
            }
        }
    }
    printf("        }\n    }\n");

    printf("}\n");

    for (int i = 0; i < seen_count; i++) {
        free(seen_muxers[i]);
    }
    return 0;
}
