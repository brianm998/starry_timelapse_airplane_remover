#!/usr/bin/env python3
"""Build THIRD-PARTY-NOTICES.txt for one of star's packages.

    scripts/third-party-notices.py --target cli-linux [--output FILE]
    scripts/third-party-notices.py --write-all        # regenerate the committed copies

The licence texts live in third_party/licenses/ (each starts with Source: and Version: lines).
COMPONENTS below says which component goes into which target; edit it when what star links changes.
The committed outputs (third_party/notices/<target>.txt, gui/star/Licenses/) are what the package scripts
copy, so no package step needs python; scripts/test_third_party_notices.py checks they are current.

Not shipped, so not listed: wgpu-native (only wgpu.yml fetches it; StarCpp/Package.swift sets haveWGPU
only when wgpu/<platform>/include exists, which a release build never has) and StarDecisionTrees (star's own code).
"""
import argparse
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LIC = os.path.join(ROOT, "third_party", "licenses")
TARGETS = ["cli-linux", "cli-macos", "cli-windows", "gui-macos",
           "desktop-linux", "desktop-macos", "desktop-windows"]
ALL = set(TARGETS)
MAC = {"cli-macos", "gui-macos", "desktop-macos"}
LINUX = {"cli-linux", "desktop-linux"}
WIN = {"cli-windows", "desktop-windows"}
DESKTOP = {"desktop-linux", "desktop-macos", "desktop-windows"}
SWIFT_RUNTIME = LINUX | WIN          # static stdlib on Linux, DLLs in the Windows packages; system on macOS
OPENCV_V = "4.12.0"

# (id, name, version, used for, licence file or None, targets, note shown when there is no text file)
COMPONENTS = [
    ("star", "star", "this release", "star itself: GNU General Public License, version 3 (the file COPYING in this package).",
     None, ALL, "The full licence text is the file COPYING that accompanies this file."),
    ("kht", "KHT (Kernel-Based Hough Transform)", "reference implementation",
     "line detection (StarCpp/Sources/kht), GPL-3 like star; copyright Leandro A. F. Fernandes and Manuel M. Oliveira.",
     "kht.txt", ALL, None),
    ("opencv", "OpenCV", OPENCV_V, "image processing, linked statically (core, imgproc, imgcodecs, features2d, calib3d, flann, highgui).",
     "opencv.txt", ALL, None),
    ("zlib", "zlib (OpenCV's copy)", "bundled with OpenCV " + OPENCV_V, "compression inside OpenCV.",
     "opencv-zlib.txt", ALL, None),
    ("libpng", "libpng (OpenCV's copy)", "1.6.43", "PNG reading and writing inside OpenCV.",
     "opencv-libpng.txt", ALL, None),
    ("libtiff", "libtiff (OpenCV's copy)", "bundled with OpenCV " + OPENCV_V, "TIFF reading and writing inside OpenCV.",
     "opencv-libtiff.txt", ALL, None),
    ("libjpeg-turbo", "libjpeg-turbo (OpenCV's copy)", "3.1.0", "JPEG reading and writing inside OpenCV.",
     "opencv-libjpeg-turbo.txt", ALL, None),
    ("ittnotify", "ittnotify (OpenCV's copy)", "bundled with OpenCV " + OPENCV_V,
     "Intel ITT instrumentation hooks inside OpenCV; used under its BSD-3-Clause option.",
     "opencv-ittnotify.txt", ALL, None),
    # OpenCV's WITH_IPP defaults to ON on x86_64 and opencv/build.sh does not turn it off, so every
    # x86_64 build links IPPICV; arm64 builds (Apple silicon) do not. The notice is carried for all.
    ("ippicv", "Intel IPPICV (Integrated Performance Primitives)", "2021.9.1 (macOS) / 2022.1.0 (Linux, Windows)",
     "OpenCV's x86_64 acceleration library, linked into x86_64 builds.",
     "ippicv.txt", ALL, None),
    ("eigen", "Eigen", "3.4.0 (Windows), distribution or Homebrew release elsewhere",
     "linear algebra headers used by StarCpp (header-only, compiled into the binary).",
     "eigen.txt", ALL, None),
    ("sqlite", "SQLite", "3.49.1", "homography database; vendored as StarCoreSQLite on Linux and Windows (macOS uses the system library).",
     "sqlite.txt", LINUX | WIN, None),
    ("argument-parser", "swift-argument-parser", "1.8.2", "command-line parsing in the cli and the daemon.",
     "swift-argument-parser.txt", {"cli-linux", "cli-macos", "cli-windows"} | DESKTOP, None),
    ("protobuf", "swift-protobuf", "1.44.0 (1.37.0 in Linux builds, 1.39.0 in Windows builds)", "wire messages between the Star Desktop client and its daemon (stard).",
     "swift-protobuf.txt", DESKTOP, None),
    ("semaphore", "Semaphore", "0.1.0", "async semaphore used by StarCore.",
     "semaphore.txt", ALL, None),
    ("swift-runtime", "Swift runtime and Foundation", "the Swift toolchain that built the release",
     "statically linked on Linux (-static-stdlib) and shipped as DLLs in the Windows packages; "
     "Apache-2.0 with the Runtime Library Exception.",
     "swift-runtime.txt", SWIFT_RUNTIME, None),
    ("icu", "ICU data and code in swift-foundation", "from the Swift toolchain",
     "Unicode and locale data brought in by Foundation on Linux and Windows, under the Unicode / ICU licence.",
     None, SWIFT_RUNTIME,
     "The ICU licence text is not reproduced here: it is at https://github.com/unicode-org/icu/blob/main/LICENSE "
     "and in the Swift toolchain's licence files."),
    ("msvc", "Microsoft Visual C++ runtime DLLs", "redistributable",
     "vcruntime140*.dll, msvcp140*.dll, concrt140.dll, vcomp, ucrtbase: redistributable under Microsoft's terms, no notice text required.",
     None, WIN, "Listed for completeness."),
    ("ffmpeg", "FFmpeg (ffmpeg and ffprobe)", "see LICENSE-ffmpeg.txt",
     "video decode and encode, run as separate programs. GPL or LGPL build; the exact licence text, build options and "
     "source location are in LICENSE-ffmpeg.txt and ffmpeg-BUILDINFO.txt (written per build by ffmpeg/build.sh).",
     None, {"gui-macos"} | DESKTOP, "See LICENSE-ffmpeg.txt in this application's resources."),
    ("jvm", "Java runtime and Kotlin/Compose libraries (Star Desktop)", "as bundled by jpackage",
     "the bundled JVM (its own legal/ directory carries its licences, GPLv2 with Classpath Exception) and the jars: "
     "Kotlin standard library, Compose Multiplatform, Skiko, kotlinx-coroutines and Gson (Apache-2.0), "
     "protobuf-kotlin-lite (BSD-3-Clause). Listed by name; their full licence texts are in the jars' META-INF and POMs.",
     None, DESKTOP, "Listed by name only."),
]
KNOWN_ID_ORDER = [c[0] for c in COMPONENTS]


def components_for(target):
    if target not in ALL:
        raise SystemExit(f"unknown target {target!r}; one of {', '.join(TARGETS)}")
    return [c for c in COMPONENTS if target in c[5]]


def read_license(fname):
    with open(os.path.join(LIC, fname), encoding="utf-8") as f:
        return f.read().rstrip("\n")


def render(target):
    out = [f"star: third-party notices for the {target} package",
           "=" * 72, "",
           "star is free software under the GNU General Public License, version 3 (see COPYING).",
           "This package contains or links the components below; each section gives its name, version,",
           "what it is used for and its licence.", ""]
    for cid, name, version, use, fname, _t, note in components_for(target):
        out += ["=" * 72, f"{name}", f"Version: {version}", f"Used for: {use}", "-" * 72]
        out.append(read_license(fname) if fname else (note or ""))
        out.append("")
    text = "\n".join(out)
    # No trailing whitespace on any line and exactly one final newline (git diff --check).
    return "\n".join(l.rstrip() for l in text.split("\n")).rstrip("\n") + "\n"


OUTPUTS = {t: f"third_party/notices/{t}.txt" for t in TARGETS}
OUTPUTS_EXTRA = {"gui-macos": ["gui/star/Licenses/THIRD-PARTY-NOTICES.txt"]}


def write_all():
    for t in TARGETS:
        for rel in [OUTPUTS[t]] + OUTPUTS_EXTRA.get(t, []):
            p = os.path.join(ROOT, rel)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w", encoding="utf-8") as f:
                f.write(render(t))
    gp = os.path.join(ROOT, "gui/star/Licenses/COPYING")
    with open(os.path.join(ROOT, "COPYING"), "rb") as s, open(gp, "wb") as d:
        d.write(s.read())


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--target", choices=TARGETS)
    ap.add_argument("--output")
    ap.add_argument("--write-all", action="store_true")
    a = ap.parse_args()
    if a.write_all:
        write_all()
        return
    if not a.target:
        ap.error("--target or --write-all is required")
    text = render(a.target)
    if a.output:
        with open(a.output, "w", encoding="utf-8") as f:
            f.write(text)
    else:
        sys.stdout.write(text)


if __name__ == "__main__":
    main()
