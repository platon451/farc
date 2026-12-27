#!/bin/sh
# Bash equivalent of build.ps1, for w64devkit / MSYS2 / Git Bash with MinGW gcc.
# Usage: ./build.sh [-RebuildLibs]      (or REBUILD_LIBS=1 ./build.sh)
set -eu

root=$(cd "$(dirname "$0")" && pwd)
rebuild=0
[ "${REBUILD_LIBS:-0}" = 1 ] && rebuild=1
[ "${1:-}" = "-RebuildLibs" ] && rebuild=1

obj="$root/build/obj"
ld_a="$root/build/libdeflate.a"
zstd_a="$root/build/libzstd.a"
lz4_a="$root/build/liblz4.a"
mkdir -p "$obj"

# ---------- libdeflate (farc-patched vendored copy) ----------
if [ "$rebuild" = 1 ] || [ ! -f "$ld_a" ]; then
    echo "Building libdeflate.a (-O3 hot kernels)..."
    for f in deflate_compress deflate_decompress gzip_compress gzip_decompress crc32 utils; do
        case $f in utils) opt=-Os ;; *) opt=-O3 ;; esac
        gcc $opt -ffunction-sections -fdata-sections -DNDEBUG \
            -I"$root/third_party/libdeflate" \
            -c "$root/third_party/libdeflate/lib/$f.c" -o "$obj/ld_$f.o"
    done
    gcc -Os -ffunction-sections -fdata-sections -DNDEBUG \
        -I"$root/third_party/libdeflate" \
        -c "$root/third_party/libdeflate/lib/x86/cpu_features.c" -o "$obj/ld_cpu_features.o"
    rm -f "$ld_a"
    ar rcs "$ld_a" "$obj"/ld_*.o
fi

# ---------- zstd (all levels, LDM, runtime BMI2) ----------
if [ "$rebuild" = 1 ] || [ ! -f "$zstd_a" ]; then
    echo "Building FULL libzstd.a..."
    hot=" zstd_fast zstd_double_fast zstd_ldm zstd_decompress_block huf_compress huf_decompress fse_compress fse_decompress zstd_compress_literals zstd_compress_sequences xxhash "
    bmi2_hot=" zstd_decompress_block huf_decompress zstd_compress_sequences "
    for f in "$root"/third_party/zstd/lib/common/*.c \
             "$root"/third_party/zstd/lib/compress/*.c \
             "$root"/third_party/zstd/lib/decompress/*.c; do
        b=$(basename "$f" .c)
        case " $hot " in *" $b "*) opt=-O3 ;; *) opt=-Os ;; esac
        case " $bmi2_hot " in *" $b "*) bmi2=1 ;; *) bmi2=0 ;; esac
        gcc $opt -ffunction-sections -fdata-sections -DNDEBUG \
            -DZSTD_MULTITHREAD -DZSTD_LEGACY_SUPPORT=0 -DZSTD_DISABLE_ASM -DDYNAMIC_BMI2=$bmi2 \
            -DZSTD_NO_UNUSED_FUNCTIONS -DZSTD_STRIP_ERROR_STRINGS -DZSTD_NO_TRACE \
            -I"$root/third_party/zstd/lib" -I"$root/third_party/zstd/lib/common" \
            -c "$f" -o "$obj/zstd_$b.o"
    done
    rm -f "$zstd_a"
    ar rcs "$zstd_a" "$obj"/zstd_*.o
fi

# ---------- lz4 (frame format, fast + HC levels) ----------
if [ "$rebuild" = 1 ] || [ ! -f "$lz4_a" ]; then
    echo "Building liblz4.a..."
    for f in lz4 lz4hc lz4frame xxhash; do
        case $f in lz4) opt=-O3 ;; lz4hc) opt=-O2 ;; *) opt=-Os ;; esac
        gcc $opt -ffunction-sections -fdata-sections -DNDEBUG -DLZ4F_MULTITHREAD=1 \
            -I"$root/third_party/lz4" \
            -c "$root/third_party/lz4/$f.c" -o "$obj/lz4_$f.o"
    done
    rm -f "$lz4_a"
    ar rcs "$lz4_a" "$obj"/lz4_*.o
fi

# ---------- farc.exe ----------
echo "Building farc.exe..."
for f in win_fs sha256 gz_stream zip_engine tarzst_engine main; do
    case $f in gz_stream|sha256) opt=-O3 ;; *) opt=-Os ;; esac
    gcc -std=c11 $opt -Wall -Wextra -DNDEBUG -ffunction-sections -fdata-sections \
        -I"$root/src" -I"$root/third_party/libdeflate" -I"$root/third_party/zstd/lib" \
        -I"$root/third_party/lz4" \
        -c "$root/src/$f.c" -o "$obj/app_$f.o"
done
gcc -s -Wl,--gc-sections -Wl,--as-needed "$obj"/app_*.o "$ld_a" "$zstd_a" "$lz4_a" -lshell32 -o "$root/farc.exe"
ls -l "$root/farc.exe"
