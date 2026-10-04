# Release tool provenance

- Apple Silicon FFmpeg: 8.1.1, built from https://ffmpeg.org/releases/ffmpeg-8.1.1.tar.xz with static LAME 3.100 from https://downloads.sourceforge.net/project/lame/lame/3.100/lame-3.100.tar.gz. macOS deployment target 13.0; LGPL, no nonfree/GPL build flags.
- Intel FFmpeg: 6.1.1-tessus, official ffmpeg-static b6.1.1 asset ffmpeg-darwin-x64.gz from https://github.com/eugeneware/ffmpeg-static/releases/tag/b6.1.1 (underlying source/build: https://evermeet.cx/ffmpeg/ and https://github.com/eugeneware/ffmpeg-static/tree/b6.1.1). GPL v3 or later.
- NCM tool: https://github.com/taurusxin/ncmdump/tree/76a55d862f767ee20ae417ecd128fde442eea77f (1.5.1), statically linked TagLib 2.1.1 from https://github.com/taglib/taglib/tree/7d86716194777e0294453bfdc9dd170bd033e1f4. Universal arm64/x86_64, deployment target 13.0. Dependencies include utf8cpp 4.1.1 headers. Upstream sources were not modified.
- Intel executable is downloaded before local/CI builds by `scripts/prepare-release-tools.sh`, with pinned archive and executable SHA256 validation. It is included in the app, not checked into Git.
- The app chooses the FFmpeg executable for its own architecture. yt-dlp receives the same tool directory through PATH.
- The other bundled tools retain their v2.3.0 versions: yt-dlp 2026.08.19 and Apple Silicon uv. Instrumental processing remains Apple Silicon/macOS 14+.

## Build commands for Apple Silicon FFmpeg

Build LAME with CFLAGS and LDFLAGS containing -mmacosx-version-min=13.0, --disable-shared --enable-static --disable-frontend, and install to an isolated prefix.

```sh
./configure --arch=arm64 --cc=clang --disable-shared --enable-static --disable-autodetect --enable-libmp3lame --enable-videotoolbox --disable-ffplay --disable-ffprobe --disable-doc --disable-debug --extra-cflags='-I/PREFIX/include -mmacosx-version-min=13.0' --extra-ldflags='-L/PREFIX/lib -mmacosx-version-min=13.0'
make -j8
```

Build TagLib with CMAKE_OSX_ARCHITECTURES='arm64;x86_64', CMAKE_OSX_DEPLOYMENT_TARGET=13.0, BUILD_SHARED_LIBS=OFF, BUILD_TESTING=OFF, BUILD_BINDINGS=OFF and SDK libz.tbd. Build ncmdump with the same architectures/target and CMAKE_PREFIX_PATH set to that isolated TagLib installation.

## SHA256 (packaged executables)

- ffmpeg (arm64): ee1b100b86980818be74e8a3fe26817764ab2dae3fd073eb60846008c9a024e8
- ffmpeg (x86_64): c3600fa7d36f36907cb00391ada99c38c61a4ad1526369be34db4bd5c4d82ad3
- ncmdump (Resources): 9d0e66db169e6a996903a03987c896b0edc3b236143454e99d140ab1d73cc82f
