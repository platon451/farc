# Thin convenience wrapper around the build scripts; the scripts stay the
# source of truth (see AGENTS.md). `make clean` removes every build artifact.
.PHONY: all fast ucrt rebuild test clean

all:
	./build.sh

fast:
	./build-fast.sh

ucrt:
	./build-ucrt.sh

rebuild:
	./build.sh -RebuildLibs

test:
	powershell -ExecutionPolicy Bypass -File ./test_and_bench.ps1 -SkipBench

clean:
	rm -rf build farc.exe test_work bench_work
	rm -rf fuzz/build_obj fuzz/corpus fuzz/crashes fuzz/seeds
	rm -rf fuzz/fuzz_zip fuzz/fuzz_tarzst fuzz/fuzz_zst fuzz/fuzz_helpers fuzz/gen_seeds fuzz/fuzz_*.log
