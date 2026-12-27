# AGENTS.md

farc is a Windows-only C11 CLI archiver built as one small static `farc.exe` with
vendored `libdeflate` + `zstd` + `lz4`. User-facing docs: `README.md`; agent-facing
CLI/JSON usage: `SKILL.md`.

## Shell tooling

- Prefer the BusyBox applets shipped in `D:/apps/w64devkit/bin` (`grep`, `sed`,
  `awk`, `find`, `xargs`, `patch`, `diff`, `xxd`, `sort`, `wc`, …) run through the
  w64devkit bash for searching, text editing, and file generation, instead of
  OpenCode's built-in read/grep/glob/edit tools.
- BusyBox `grep` is not GNU grep: no `--include`, `--exclude`, or `--line-buffered`.
  Filter with `find … | xargs grep`, pass file globs explicitly, or use `-r`.
  Fall back to a built-in tool only when an applet genuinely lacks the needed option.

## Build

- `Makefile` is only a thin convenience wrapper (`make`, `make fast`, `make ucrt`,
  `make rebuild`, `make test`, `make perf RUNS=1`, `make clean`) over the scripts
  below; the scripts remain the source of truth. `make perf` runs the benchmark
  suite and A/B-compares `farc.exe` with `build/farc-ucrt.exe`; the UCRT rows are
  skipped if that binary is missing. Build drivers, all equivalent in flags:
  - `powershell -ExecutionPolicy Bypass -File .\build.ps1` — canonical Windows build.
  - `./build.sh` — same build from w64devkit / MSYS2 / Git Bash (msvcrt DLL).
  - `./build-fast.sh` — `-O0 -g` dev build of `src/` only, reusing the codec libs;
    writes `build/farc-fast.exe` so it never clobbers the release binary.
  - `./build-ucrt.sh` — release build against `ucrtbase.dll` via `-mcrtdll=ucrt`;
    writes `build/farc-ucrt.exe`.
  Requires MinGW-w64 GCC (`w64devkit` or MSYS2); Cygwin GCC is rejected because it
  would pull in `cygwin1.dll`. Auto-detected, or pass `-Gcc` / `-Ar` (PowerShell only).
- `build-ucrt.sh` must compile the codecs too, because object files must never mix
  UCRT and msvcrt runtime references; it keeps its own `build/ucrt/` objects/libs.
  A `-mcrtdll=ucrt` link that still imports `msvcrt.dll` is a bug — the script checks
  with `objdump` and fails.
- `build-ucrt.sh` compiles one `gcc` per translation unit through a rolling job
  pool (`JOBS=N`, default `nproc`): a cold UCRT build is ~13 s here vs ~47 s
  sequential. `build.sh`, `build-fast.sh`, and `build.ps1` are still sequential.
- The build emits `farc.exe` at the repo root, with objects and
  `libdeflate.a` / `libzstd.a` / `liblz4.a` under `build/` (both gitignored).
- The static libs are cached: if `build\libdeflate.a` / `build\libzstd.a` /
  `build\liblz4.a` exist, `third_party/` is **not** recompiled. After editing
  anything under `third_party/` or the per-file flags, add `-RebuildLibs`
  (PowerShell) or `./build.sh -RebuildLibs` / `REBUILD_LIBS=1 ./build.sh` (bash),
  or you will silently test stale codec code.
  This includes `-DLZ4F_MULTITHREAD=1`: a `liblz4.a` cached from before that flag still
  works, but silently compresses `.lz4` on one thread.
  The UCRT libs under `build/ucrt/` have their own `./build-ucrt.sh -RebuildLibs`.
- Source lists are hardcoded in every build script (`build.ps1` `$appSrc`,
  `build.sh`, `build-fast.sh`, `build-ucrt.sh`, `fuzz/build.sh`). Adding a
  `src/*.c` requires updating all of them. `src/main.c` is deliberately excluded
  from the fuzz build.
- Default thread counts respect the process affinity mask: `farc_get_core_count()` (physical
  cores) for zstd/lz4, `farc_get_cpu_count()` (logical processors) for zip/gz. Measured on a
  6-core/12-thread CPU: 12 threads slow zstd/lz4 down, but speed Deflate up by about 15%.
- `lz4hc.c` is built with `-O2`: about 15-30% faster at levels 9-12 than `-Os`, for ~32 KB.
- The per-file `-O3` (hot codecs) / `-Os` (cold) split and `-Wl,--gc-sections` are
  what keep the single-exe size claim true; binary size is a headline feature, so
  don't add codecs or heavyweight flags casually.

## Tests and benchmarks

- `powershell -ExecutionPolicy Bypass -File .\test_and_bench.ps1 -SkipBench` is the
  correctness/interop/security/fuzz-regression suite; `-Runs N` (or no flags) adds
  the long head-to-head benchmark suite.
- `farc.exe` must be built first. External interop tools are used at fixed
  paths: `C:\Program Files\7-Zip\7z.exe`,
  `C:\Program Files\WinRAR\{Rar,WinRAR}.exe`, and `C:\Windows\System32\tar.exe`.
  Missing tools now skip just their own checks (`[SKIP]` lines) instead of
  aborting, so a run without WinRAR still exercises all farc-only tests; the
  final banner reports which tools were missing.
- It is one monolithic PowerShell script with no per-test filter; for a focused
  check, drive `farc.exe` directly instead.
- It regenerates a fixture corpus in `test_work/` (deleted at start/end) and compares
  trees by SHA-256; benchmarks use `bench_work/`. Some assertions are exact counts
  (e.g. `Total: 325`), so changes to input scanning / `--glob` / `--code` filtering
  require updating expectations.
- Exit-code contract relied on by tests: `0` success, `1` clean handled failure
  (including security rejections), anything else is treated as a crash.

## Fuzzing (`fuzz/`)

- POSIX + clang/libFuzzer only: `fuzz/build.sh`, then
  `fuzz/run_campaign.sh 900`. Win32 calls are shimmed by
  `fuzz/shim/windows.h` + `win_shim.c`; new Win32 API use in `src/` needs a shim
  addition or the fuzz build breaks.
- Coverage is `win_fs.c`, `zip_engine.c`, `tarzst_engine.c`, `gz_stream.c`,
  `sha256.c` — logic placed only in `main.c` is never fuzzed.
- Every parser fix must ship a minimized reproducer in `fuzz/crashes_regress/`
  named `<target>-<desc>.<ext>`; the filename prefix picks the replay binary
  (`zip-`, `tarzst-`, `zst-`, `lz4-`, `helpers-`). `test_and_bench.ps1` replays these too.
- `third_party/` is treated as trusted upstream (libdeflate, zstd, lz4): crashes
  whose top frame is there are out of scope unless farc passed bad bounds.
- `third_party/lz4` is vendored from the lz4 `dev` branch (see its `UPSTREAM`
  file); add `-Ithird_party/lz4` when compiling anything that includes `lz4frame.h`.
- Note: `patches/libdeflate_sync_flush.patch` is **already applied** to the vendored
  `third_party/libdeflate` (`libdeflate_deflate_compress_sync` is used for parallel
  Deflate). Don't re-apply it or replace the tree with pristine upstream.

## Code map and conventions

- `src/main.c` — CLI parsing/dispatch, `batch` NDJSON reader. `src/win_fs.c` — Win32
  platform layer plus shared helpers (UTF-8↔UTF-16, path sanitize, scanning,
  junction/reparse checks, buffered I/O, glob/memmem, error+JSON helpers, CRC32
  combine). `src/zip_engine.c` — ZIP. `src/tarzst_engine.c` — TAR, `.tar.zst`,
  `.zst`, seekable zstd, `.tar.gz`, `.gz`, `.tar.lz4`, `.lz4`, raw `.tar`, including
  the `farc_gz_*` / `farc_lz4_*` entrypoints and the shared
  `zst_writer`/`zst_reader` codec switch. `src/gz_stream.c` — streaming RFC 1951/1952
  inflate decoder for large `.gz`. `src/sha256.c` — SHA-256.
- All file I/O goes through Win32 handles (no `fopen`); internally strings are UTF-8
  and are widened via `farc_utf8_to_wide_path` (adds `\\?\` for long paths). Keep OS
  calls inside `win_fs.c`; a POSIX port is the planned next step.
- Report errors via `farc_set_error` / `farc_err` (first error wins, shared buffer).
  Never write diagnostics with raw `fprintf(stderr, ...)`: in `--json` and `batch`
  modes stdout must be exactly one `{"ok":false,"error":...}` line and stderr must
  stay at 0 bytes (verified behavior; `SKILL.md` documents the schemas). JSON that is
  streamed while decoding must go through `farc_json_begin` / `farc_json_end`.
- The 512 MB per-entry in-memory cap for `cat` / `grep` / `t` is intentional; real
  extraction stays file-backed and unlimited. Keep those paths consistent.
- Version lives in `src/common.h` (`FARC_VERSION`) and is duplicated in the
  `README.md` / `SKILL.md` headings. Update both when bumping.
- `BENCHMARKS.md` and the README speed tables are still v1.0.0 numbers (the README size
  table is v1.3.0); don't
  "correct" them by hand without re-running the suite.
