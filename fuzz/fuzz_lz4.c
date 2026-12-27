/*
 * libFuzzer target: drive farc's LZ4 frame reader (.lz4 / .tar.lz4): frame
 * boundaries, concatenated and truncated frames, and cat/grep/line logic.
 *
 * The fuzzer input is the whole file content, seeded with farc-made archives.
 * Any crash inside liblz4 itself is out of scope per campaign policy.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "common.h"
#include "tarzst_engine.h"

static char g_dir[256];

int LLVMFuzzerInitialize(int *argc, char ***argv) {
    (void)argc; (void)argv;
    if (!getenv("FARC_FUZZ_VERBOSE")) {
        freopen("/dev/null", "w", stdout);
    }
    snprintf(g_dir, sizeof(g_dir), "/tmp/farc-fuzz-lz4-XXXXXX");
    if (!mkdtemp(g_dir)) g_dir[0] = '\0';
    return 0;
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    if (size < 4 || size > (1u << 20) || !g_dir[0]) return 0;

    char apath[512];
    snprintf(apath, sizeof(apath), "%s/fuzz.lz4", g_dir);
    FILE *f = fopen(apath, "wb");
    if (!f) return 0;
    fwrite(data, 1, size, f);
    fclose(f);

    char pattern[48];
    size_t pn = size < 40 ? size : 40;
    for (size_t i = 0; i < pn; i++) pattern[i] = (char)(data[i] & 0x7F);
    pattern[pn] = '\0';

    farc_opts opts;
    memset(&opts, 0, sizeof(opts));
    opts.level = -1;
    opts.threads = 1;
    opts.max_matches = 16;
    opts.json_mode = 1;
    /* --lines derived from the input to exercise line slicing */
    uint64_t a = (uint64_t)(data[0] | (data[1] << 8)) % 64;
    uint64_t b = (uint64_t)(data[2] | (data[3] << 8)) % 128;
    opts.line_start = a;
    opts.line_end = b;

    farc_lz4_cat_file(apath, &opts);
    farc_lz4_grep_file(apath, pattern, &opts);
    farc_lz4_decompress_file(apath, g_dir, &opts, true);
    farc_tar_list_ex(apath, &opts, FARC_TAR_LZ4);
    farc_tar_extract_ex(apath, g_dir, &opts, true, FARC_TAR_LZ4);

    unlink(apath);
    return 0;
}
