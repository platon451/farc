#!/bin/sh
# Build farc against the Universal CRT (ucrtbase.dll) instead of the default
# msvcrt.dll, using MinGW-w64 GCC's -mcrtdll=ucrt support (recent GCC; verified
# with w64devkit GCC 16.2). No separate ucrt64 toolchain is required.
#
# The resulting exe needs Windows 10+, where UCRT is an OS component (on 7/8.1
# the Universal CRT update must be installed). Imports are api-ms-win-crt-* API
# sets, which the loader resolves to ucrtbase.dll.
#
# Everything, including the vendored codec libs, is compiled with -mcrtdll=ucrt
# into build/ucrt/ — object files must never mix UCRT and msvcrt runtime
# references (different heaps, FILE internals, errno storage).
#
# Compilation is parallel: one gcc per translation unit, JOBS at a time, so a
# cold codec build finishes in roughly max-single-file time instead of the sum.
#
#   ./build-ucrt.sh                  -> build/farc-ucrt.exe
#   JOBS=6 ./build-ucrt.sh           -> explicit parallelism (default: nproc)
#   OUT=./farc.exe ./build-ucrt.sh   -> overwrite the release binary
#   ./build-ucrt.sh -RebuildLibs     -> force codec rebuild (REBUILD_LIBS=1 too)
set -eu

root=$(cd "$(dirname "$0")" && pwd)
crt=-mcrtdll=ucrt
obj="$root/build/ucrt/obj"
ld_a="$root/build/ucrt/libdeflate.a"
zstd_a="$root/build/ucrt/libzstd.a"
lz4_a="$root/build/ucrt/liblz4.a"
out=${OUT:-$root/build/farc-ucrt.exe}

rebuild=0
[ "${REBUILD_LIBS:-0}" = 1 ] && rebuild=1
[ "${1:-}" = "-RebuildLibs" ] && rebuild=1

if ! gcc -dumpspecs 2>/dev/null | grep -q 'mcrtdll=ucrt'; then
    echo "error: this gcc does not support -mcrtdll=ucrt (need a recent MinGW-w64 GCC; an MSYS2 ucrt64 toolchain also works)" >&2
    exit 1
fi

jobs=${JOBS:-$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}
case $jobs in ''|*[!0-9]*|0) jobs=4 ;; esac

mkdir -p "$obj"

# ---- rolling parallel job pool (POSIX sh: keep at most $jobs gcc runs) ----
pids=""
wait_oldest() {
    set -- $pids
    first=$1
    shift
    pids="$*"
    if ! wait "$first"; then
        echo "error: a compile job failed (diagnostic above)" >&2
        exit 1
    fi
}
launch() {
    "$@" &
    pids="$pids $!"
    set -- $pids
    if [ "$#" -ge "$jobs" ]; then
        wait_oldest
    fi
}
drain() {
    while [ -n "$pids" ]; do
        wait_oldest
    done
}

need_ld=0
need_zstd=0
need_lz4=0
if [ "$rebuild" = 1 ] || [ ! -f "$ld_a" ]; then need_ld=1; fi
if [ "$rebuild" = 1 ] || [ ! -f "$zstd_a" ]; then need_zstd=1; fi
if [ "$rebuild" = 1 ] || [ ! -f "$lz4_a" ]; then need_lz4=1; fi

echo "Compiling with -j$jobs (UCRT, codec libs: $([ "$need_ld" = 1 ] || [ "$need_zstd" = 1 ] || [ "$need_lz4" = 1 ] && echo rebuild || echo cached))..."

# ---- libdeflate (farc-patched vendored copy) ----
if [ "$need_ld" = 1 ]; then
    for f in deflate_compress deflate_decompress gzip_compress gzip_decompress crc32 utils; do
        case $f in utils) opt=-Os ;; *) opt=-O3 ;; esac
        launch gcc $crt $opt -ffunction-sections -fdata-sections -DNDEBUG \
            -I"$root/third_party/libdeflate" \
            -c "$root/third_party/libdeflate/lib/$f.c" -o "$obj/ld_$f.o"
    done
    launch gcc $crt -Os -ffunction-sections -fdata-sections -DNDEBUG \
        -I"$root/third_party/libdeflate" \
        -c "$root/third_party/libdeflate/lib/x86/cpu_features.c" -o "$obj/ld_cpu_features.o"
fi

# ---- zstd (all levels, LDM, runtime BMI2) ----
if [ "$need_zstd" = 1 ]; then
    hot=" zstd_fast zstd_double_fast zstd_ldm zstd_decompress_block huf_compress huf_decompress fse_compress fse_decompress zstd_compress_literals zstd_compress_sequences xxhash "
    bmi2_hot=" zstd_decompress_block huf_decompress zstd_compress_sequences "
    for f in "$root"/third_party/zstd/lib/common/*.c \
             "$root"/third_party/zstd/lib/compress/*.c \
             "$root"/third_party/zstd/lib/decompress/*.c; do
        b=$(basename "$f" .c)
        case " $hot " in *" $b "*) opt=-O3 ;; *) opt=-Os ;; esac
        case " $bmi2_hot " in *" $b "*) bmi2=1 ;; *) bmi2=0 ;; esac
        launch gcc $crt $opt -ffunction-sections -fdata-sections -DNDEBUG \
            -DZSTD_MULTITHREAD -DZSTD_LEGACY_SUPPORT=0 -DZSTD_DISABLE_ASM -DDYNAMIC_BMI2=$bmi2 \
            -DZSTD_NO_UNUSED_FUNCTIONS -DZSTD_STRIP_ERROR_STRINGS -DZSTD_NO_TRACE \
            -I"$root/third_party/zstd/lib" -I"$root/third_party/zstd/lib/common" \
            -c "$f" -o "$obj/zstd_$b.o"
    done
fi

# ---- lz4 (frame format, fast + HC levels) ----
if [ "$need_lz4" = 1 ]; then
    for f in lz4 lz4hc lz4frame xxhash; do
        case $f in lz4) opt=-O3 ;; lz4hc) opt=-O2 ;; *) opt=-Os ;; esac
        launch gcc $crt $opt -ffunction-sections -fdata-sections -DNDEBUG -DLZ4F_MULTITHREAD=1 \
            -I"$root/third_party/lz4" \
            -c "$root/third_party/lz4/$f.c" -o "$obj/lz4_$f.o"
    done
fi

# ---- farc itself ----
for f in win_fs sha256 gz_stream zip_engine tarzst_engine main; do
    case $f in gz_stream|sha256) opt=-O3 ;; *) opt=-Os ;; esac
    launch gcc $crt -std=c11 $opt -Wall -Wextra -DNDEBUG -ffunction-sections -fdata-sections \
        -I"$root/src" -I"$root/third_party/libdeflate" -I"$root/third_party/zstd/lib" \
        -I"$root/third_party/lz4" \
        -c "$root/src/$f.c" -o "$obj/app_$f.o"
done

drain

# ---- archive the codec objects (all ar calls concurrently) ----
ar_rc=0
pid_ld=""
pid_zstd=""
pid_lz4=""
[ "$need_ld" = 1 ] && { rm -f "$ld_a"; ar rcs "$ld_a" "$obj"/ld_*.o & pid_ld=$!; }
[ "$need_zstd" = 1 ] && { rm -f "$zstd_a"; ar rcs "$zstd_a" "$obj"/zstd_*.o & pid_zstd=$!; }
[ "$need_lz4" = 1 ] && { rm -f "$lz4_a"; ar rcs "$lz4_a" "$obj"/lz4_*.o & pid_lz4=$!; }
[ -z "$pid_ld" ] || wait "$pid_ld" || ar_rc=1
[ -z "$pid_zstd" ] || wait "$pid_zstd" || ar_rc=1
[ -z "$pid_lz4" ] || wait "$pid_lz4" || ar_rc=1
[ "$ar_rc" = 0 ] || { echo "error: ar failed" >&2; exit 1; }

# ---- link ----
echo "Linking $out..."
gcc $crt -s -Wl,--gc-sections -Wl,--as-needed \
    "$obj"/app_win_fs.o "$obj"/app_sha256.o "$obj"/app_gz_stream.o \
    "$obj"/app_zip_engine.o "$obj"/app_tarzst_engine.o "$obj"/app_main.o \
    "$ld_a" "$zstd_a" "$lz4_a" -lshell32 -o "$out"

# Fail loudly if the CRT switch silently didn't take effect.
if command -v objdump >/dev/null 2>&1; then
    if objdump -p "$out" | grep -q "DLL Name: msvcrt.dll"; then
        echo "error: $out still imports msvcrt.dll; -mcrtdll=ucrt was not honored" >&2
        exit 1
    fi
    echo "Imports:"
    objdump -p "$out" | sed -n 's/^\s*DLL Name: /  /p'
fi
ls -l "$out"
