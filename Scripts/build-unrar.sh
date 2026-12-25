#!/bin/bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
checkout="$RUNNER_TEMP/BookExView-unrar"
# Pin the exact 0.5.4 source tree (UnRAR 7.23).
git clone --depth 1 --branch 0.5.4 https://github.com/mtgto/Unrar.swift.git "$checkout"
test "$(git -C "$checkout" rev-parse HEAD)" = 7216007a38ac122dbdeae26cfdaf7f10775c868f
src="$checkout/Sources/Cunrar"
out="$RUNNER_TEMP/BookExView-unrar-objects"
mkdir -p "$out" "$repo/archive-ios/lib"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
compiler="$(xcrun --sdk iphoneos --find clang++)"
flags=(-arch arm64 -isysroot "$sdk" -miphoneos-version-min=16.0 -std=c++11 -O2 -DRARDLL -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -I"$src" -I"$repo/Sources")
# Match upstream Package.swift's explicitly enumerated standalone C++ sources.
sources=(filestr scantree dll qopen rar strlist strfn pathfn smallfn global file filefn filcreat archive arcread unicode system crypt crc rawread encname resource match timefn rdwrfn consio options errhnd rarvm secpassword rijndael getbits sha1 sha256 blake2s hash extinfo extract volume list find unpack headers threadpool rs16 cmddata ui largepage)
pids=()
count=0
for name in "${sources[@]}"; do
  "$compiler" "${flags[@]}" -c "$src/$name.cpp" -o "$out/$name.o" &
  pids+=("$!")
  count=$((count + 1))
  if [ "$count" -eq 4 ]; then
    for pid in "${pids[@]}"; do wait "$pid"; done
    pids=()
    count=0
  fi
done
if [ "$count" -gt 0 ]; then
  for pid in "${pids[@]}"; do wait "$pid"; done
fi
"$compiler" "${flags[@]}" -c "$repo/Native/RARBookBridge.cpp" -o "$out/bookbridge.o"
xcrun --sdk iphoneos libtool -static -o "$repo/archive-ios/lib/libbookunrar.a" "$out"/*.o
test -s "$repo/archive-ios/lib/libbookunrar.a"
