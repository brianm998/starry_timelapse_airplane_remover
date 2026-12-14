## opencv is a pain to compile



### need c++ 17

add

set(CMAKE_CXX_STANDARD 17) ## HACK HACK

to the top of CMakeLists.txt

### need macos 10.14+

update platforms/osx/build_framework.py:

MACOSX_DEPLOYMENT_TARGET='14'  # default, can be changed via command line options or environment variable

### need to make sure to use apple's libtool, not homebrew's

same command, kindof, but /usr/bin/libtool is the one that works.


## CI supply chain

- `build.sh` pins the clone to commit `49486f61fb25722cbcf586b7f4320921d46fb38e` (the 4.12.0 tag, which upstream
  could move), checks `git rev-parse HEAD` after checkout, and re-clones an existing `opencv/` at any other commit.
  The pin is in `build.sh`, so it is part of `cache_key.sh`'s digest.
- Only a push to `develop` uploads `opencv-prebuilt` release assets (`ci_release_asset.sh upload` refuses any other
  ref or event). PR and task-branch runs may use the cache or build, never upload.
- A downloaded asset must match a SHA-256 listed in `prebuilt-sha256.txt` (`sha256sum` format). An unlisted or
  mismatched asset is a miss and OpenCV is built from source.
- Release tag builds skip the release-asset tier; they may still use `actions/cache`.
- To record a new hash: after the develop push uploads an asset, copy the `record in opencv/prebuilt-sha256.txt:`
  line from the job notice or step summary into `prebuilt-sha256.txt` and commit it.
- Test: `bash opencv/tests/test_ci_release_asset.sh`.

- A successful `build.sh` writes `lib/<os>/CACHE_KEY` (the `cache_key.sh` digest); the `release_*.sh` scripts rebuild a prebuilt library whose stamp is missing or differs.
