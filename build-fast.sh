#!/bin/sh
# Quick unoptimized (-O0) development build.
#
# Compiles only farc's own sources in src/ and links them against the existing
# optimized codec static libs, so iterating on the archive logic is fast. Do NOT
# benchmark or ship this binary.
#
#   ./build-fast.sh                 -> build/farc-fast.exe
#   OUT=./farc.exe ./build-fast.sh  -> overwrite the release binary (testing)
#
# After editing anything under third_party/ or the codec flags, rebuild the libs
# with `./build.sh -RebuildLibs`; this script just reuses build/*.a.
set -eu

root=$(cd "$(dirname "$0")" && pwd)
obj="$root/build/obj_fast"
ld_a="$root/build/libdeflate.a"
zstd_a="$root/build/libzstd.a"
lz4_a="$root/build/liblz4.a"
out=${OUT:-$root/build/farc-fast.exe}

if [ ! -f "$ld_a" ] || [ ! -f "$zstd_a" ] || [ ! -f "$lz4_a" ]; then
    echo "Codec libs missing; running ./build.sh once to create them..."
    ( cd "$root" && ./build.sh )
fi

mkdir -p "$obj"

echo "Building $out (-O0)..."
objs=""
for f in win_fs sha256 gz_stream zip_engine tarzst_engine main; do
    gcc -std=c11 -O0 -g -Wall -Wextra -DNDEBUG \
        -I"$root/src" -I"$root/third_party/libdeflate" -I"$root/third_party/zstd/lib" \
        -I"$root/third_party/lz4" \
        -c "$root/src/$f.c" -o "$obj/$f.o"
    objs="$objs $obj/$f.o"
done

gcc -g -Wl,--as-needed $objs "$ld_a" "$zstd_a" "$lz4_a" -lshell32 -o "$out"
ls -l "$out"
