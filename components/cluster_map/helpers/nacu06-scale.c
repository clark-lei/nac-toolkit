/*
 * nacu06-scale - CarPlay instrument-cluster 1280x768 to 800x480 bridge.
 *
 * nacu06-cpdec can decode the higher quality CarPlay cluster picture, but
 * nacu06-clustermap v1.9/v1.10 still expects the stock 800x480 frame layout.
 * This helper keeps both programs unchanged:
 *
 *   nacu06-cpdec -> /tmp/nacu06-cluster-frame       (1280x768)
 *   nacu06-scale -> /tmp/nacu06-cluster-frame-800   (800x480)
 *   nacu06-clustermap reads the second file
 *
 * The frame file has a 4096-byte header followed by four NV12 buffers.  The
 * header contains a current index and registered file/physical addresses; we
 * fill a complete inactive output buffer before publishing it in the header.
 */

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define HEADER_SIZE 4096u
#define BUFFER_COUNT 4u
#define SRC_WIDTH 1280u
#define SRC_HEIGHT 768u
#define DST_WIDTH 800u
#define DST_HEIGHT 480u
/* Stock 800x480 buffers have 1536 bytes of allocator padding after NV12. */
#define DST_BUFFER_SIZE 577536u

/* Header fields are little-endian uint32_t values. */
#define H_MAGIC            0x00u
#define H_VERSION          0x04u
#define H_TOKEN            0x08u
#define H_WIDTH            0x0cu
#define H_HEIGHT           0x10u
#define H_STRIDE           0x14u
#define H_CHROMA_STRIDE    0x18u
#define H_CURRENT_OFFSET   0x1cu
#define H_UV_START         0x20u
#define H_UV_END           0x24u
#define H_CURRENT_INDEX    0x28u
#define H_BUFFER_COUNT     0x2cu
#define H_FRAME_COUNTER    0x30u
#define H_DECODER_PID      0x34u
#define H_ALIVE_ANCHOR     0x38u
#define H_SEQUENCE         0x3cu
#define H_OFFSETS          0x40u
#define H_UV_STARTS        0xc0u
#define H_OFFSETS2         0x100u
#define H_SESSION_FLAGS    0x1c0u
#define H_SESSION_ID       0x1c4u

/* This token is from a known-good 800x480 frame produced by nacu06-cpdec. */
#define KNOWN_GOOD_TOKEN 0x00000330u

struct frame_header {
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    uint32_t chroma_stride;
    uint32_t current_index;
    uint32_t frame_counter;
    uint32_t stamp_low;
    uint32_t stamp_high;
    uint32_t offsets[BUFFER_COUNT];
};

static volatile sig_atomic_t stopped = 0;

static void on_signal(int sig)
{
    (void)sig;
    stopped = 1;
}

static uint32_t rd32(const unsigned char *p, uint32_t offset)
{
    uint32_t value;
    memcpy(&value, p + offset, sizeof(value));
    return value;
}

static void wr32(unsigned char *p, uint32_t offset, uint32_t value)
{
    memcpy(p + offset, &value, sizeof(value));
}

static uint64_t now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000u + (uint32_t)ts.tv_nsec / 1000000u;
}

static uint64_t now_realtime_ns(void)
{
    struct timespec ts;

    clock_gettime(CLOCK_REALTIME, &ts);
    return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}

static uint64_t get_starttime(uint32_t pid)
{
    char path[64];
    char line[1024];
    int fd;
    ssize_t got;
    uint64_t value = 0u;
    unsigned int field = 0u;
    const char *p;
    char *end;

    snprintf(path, sizeof(path), "/proc/%u/stat", (unsigned int)pid);
    fd = open(path, O_RDONLY);
    if (fd < 0) {
        return 0u;
    }
    got = read(fd, line, sizeof(line) - 1u);
    close(fd);
    if (got <= 0) {
        return 0u;
    }
    line[got] = '\0';

    /* Skip the comm field in parentheses, then count remaining fields. */
    p = strrchr(line, ')');
    if (!p || p[1] != ' ') {
        return 0u;
    }
    field = 1u;
    while (*p && field < 22u) {
        while (*p == ' ') {
            ++p;
        }
        if (!*p) {
            return 0u;
        }
        ++field;
        if (field == 22u) {
            break;
        }
        while (*p && *p != ' ') {
            ++p;
        }
    }
    if (field != 22u || !*p) {
        return 0u;
    }
    while (*p == ' ') {
        ++p;
    }
    value = strtoull(p, &end, 10);
    if (end == p) {
        return 0u;
    }
    return value;
}

static uint32_t nv12_size(uint32_t width, uint32_t height, uint32_t stride)
{
    (void)width;
    /*
     * The header's chroma_stride counts U/V pairs, not bytes.  One chroma
     * row contains chroma_stride * 2 bytes and there are height / 2 rows.
     */
    return stride * height + (stride / 2u) * 2u * (height / 2u);
}

static int read_header(const unsigned char *h, struct frame_header *out)
{
    uint32_t i;

    if (rd32(h, H_MAGIC) != 0x3543414eu || rd32(h, H_VERSION) != 2u ||
        rd32(h, H_BUFFER_COUNT) != BUFFER_COUNT) {
        return -1;
    }

    out->width = rd32(h, H_WIDTH);
    out->height = rd32(h, H_HEIGHT);
    out->stride = rd32(h, H_STRIDE);
    out->chroma_stride = rd32(h, H_CHROMA_STRIDE);
    out->current_index = rd32(h, H_CURRENT_INDEX);
    out->frame_counter = rd32(h, H_FRAME_COUNTER);
    out->stamp_low = rd32(h, H_ALIVE_ANCHOR);
    out->stamp_high = rd32(h, H_SEQUENCE);

    if (out->stride != out->width || out->chroma_stride != out->width / 2u ||
        out->width == 0u || out->height == 0u || (out->width & 1u) != 0u ||
        (out->height & 1u) != 0u ||
        out->current_index >= BUFFER_COUNT) {
        return -1;
    }

    for (i = 0u; i < BUFFER_COUNT; ++i) {
        out->offsets[i] = rd32(h, H_OFFSETS + i * 4u);
        if (out->offsets[i] < HEADER_SIZE) {
            return -1;
        }
    }
    return 0;
}

/*
 * Both 1280->800 and 768->480 are exactly 8->5.  Nearest-neighbour is
 * intentional on the i.MX6: full area filtering only reached about 6 fps while
 * CarPlay decoding was active.  These sequences keep the same source mapping
 * but read one source sample per destination sample, leaving CPU time for
 * cpdec and clustermap.
 */
static const uint8_t scale8to5_start[5] = {0u, 1u, 3u, 4u, 6u};

static void scale_nv12(const unsigned char *src, const struct frame_header *sh,
                       unsigned char *dst, const struct frame_header *dh)
{
    const unsigned char *src_y_plane = src;
    const unsigned char *src_uv = src + (uint64_t)sh->stride * sh->height;
    const uint32_t src_chroma_pitch = sh->chroma_stride * 2u;
    unsigned char *dst_y = dst;
    unsigned char *dst_uv = dst + (uint64_t)dh->stride * dh->height;
    uint32_t y;
    uint32_t x;

    for (y = 0u; y < DST_HEIGHT; ++y) {
        const uint8_t yi = (uint8_t)(y % 5u);
        const uint32_t src_y = (y / 5u) * 8u + scale8to5_start[yi];
        unsigned char *dst_row = dst_y + (uint64_t)y * dh->stride;

        for (x = 0u; x < DST_WIDTH; ++x) {
            const uint8_t xi = (uint8_t)(x % 5u);
            const uint32_t xbase = (x / 5u) * 8u;
            const uint32_t src_x = xbase + scale8to5_start[xi];
            dst_row[x] = src_y_plane[src_y * sh->stride + src_x];
        }
    }

    for (y = 0u; y < DST_HEIGHT / 2u; ++y) {
        const uint8_t yi = (uint8_t)(y % 5u);
        const uint32_t src_y = (y / 5u) * 8u + scale8to5_start[yi];
        const unsigned char *src_row = src_uv +
            (uint64_t)src_y * src_chroma_pitch;
        /*
         * chroma_stride counts U/V pairs, while a destination NV12 row is
         * addressed in bytes, so it must be multiplied by two here.
         */
        unsigned char *dst_row =
            dst_uv + (uint64_t)y * dh->chroma_stride * 2u;

        for (x = 0u; x < DST_WIDTH / 2u; ++x) {
            const uint8_t xi = (uint8_t)(x % 5u);
            const uint32_t xbase = (x / 5u) * 8u;
            const uint32_t src_x = xbase + scale8to5_start[xi];
            dst_row[x * 2u] = src_row[src_x * 2u];
            dst_row[x * 2u + 1u] = src_row[src_x * 2u + 1u];
        }
    }
}

static void publish_header(unsigned char *h, const struct frame_header *dh,
                           const struct frame_header *sh, uint32_t index,
                           uint32_t decoder_pid)
{
    const uint32_t y_size = dh->stride * dh->height;
    const uint32_t uv_size = dh->chroma_stride * (dh->height / 2u);
    const uint32_t uv_start = dh->offsets[index] + y_size;
    const uint32_t uv_end = uv_start + uv_size;
    const uint64_t stamp = now_realtime_ns();
    /* Fill all metadata for the new buffer before changing current_index. */
    /*
     * cpdec uses header token as a seqlock: make it odd while metadata is
     * being written, then make it even again after the fields are complete.
     */
    wr32(h, H_TOKEN, rd32(h, H_TOKEN) + 1u);
    wr32(h, H_CURRENT_OFFSET, dh->offsets[index]);
    wr32(h, H_UV_START, uv_start);
    wr32(h, H_UV_END, uv_end);
    wr32(h, H_UV_STARTS + index * 4u, uv_start);
    wr32(h, H_OFFSETS2 + index * 4u, dh->offsets[index]);
    /*
     * clustermap watches the decoder process, not this scaler.  The runner
     * supplies cpdec's PID explicitly because a forked child's getppid() can
     * still be the shell for a short startup window.
     */
    wr32(h, H_DECODER_PID, decoder_pid);
    /*
     * cpdec stores CLOCK_REALTIME nanoseconds at 0x38 and the decoder's
     * /proc/PID/stat starttime at 0x3c.  clustermap uses both to tie the
     * stream to the PID whose lifetime it checks.
     */
    wr32(h, H_ALIVE_ANCHOR, (uint32_t)stamp);
    wr32(h, H_SEQUENCE, get_starttime(decoder_pid));
    wr32(h, H_SESSION_FLAGS, 0x1c0u);
    wr32(h, H_SESSION_ID, 1u);
    wr32(h, H_FRAME_COUNTER, sh->frame_counter);
    __sync_synchronize();
    wr32(h, H_CURRENT_INDEX, index);
    wr32(h, H_TOKEN, rd32(h, H_TOKEN) + 1u);
    __sync_synchronize();
}

static int init_output_frame(int fd, struct frame_header *dh,
                             uint32_t decoder_pid)
{
    unsigned char header[HEADER_SIZE];
    const uint32_t buffer_size = DST_BUFFER_SIZE;
    const uint64_t file_size = HEADER_SIZE + (uint64_t)buffer_size * BUFFER_COUNT;
    uint32_t i;

    if (ftruncate(fd, 0) != 0 || ftruncate(fd, (off_t)file_size) != 0) {
        return -1;
    }
    {
        /* Touch the last byte before mmap.  macOS keeps sparse tails more
         * stable this way; Linux needs only the normal ftruncate semantics. */
        const unsigned char zero = 0u;
        if (pwrite(fd, &zero, sizeof(zero), (off_t)(file_size - 1u)) !=
            (ssize_t)sizeof(zero)) {
            return -1;
        }
    }

    memset(header, 0, sizeof(header));
    wr32(header, H_MAGIC, 0x3543414eu); /* "NAC5" */
    wr32(header, H_VERSION, 2u);
    wr32(header, H_TOKEN, KNOWN_GOOD_TOKEN);
    wr32(header, H_WIDTH, DST_WIDTH);
    wr32(header, H_HEIGHT, DST_HEIGHT);
    wr32(header, H_STRIDE, DST_WIDTH);
    wr32(header, H_CHROMA_STRIDE, DST_WIDTH / 2u);
    wr32(header, H_BUFFER_COUNT, BUFFER_COUNT);

    for (i = 0u; i < BUFFER_COUNT; ++i) {
        const uint32_t offset = HEADER_SIZE + i * buffer_size;
        const uint32_t uv_start = offset + DST_WIDTH * DST_HEIGHT;

        dh->offsets[i] = offset;
        wr32(header, H_OFFSETS + i * 4u, offset);
        wr32(header, H_OFFSETS2 + i * 4u, offset);
        wr32(header, H_UV_STARTS + i * 4u, uv_start);
    }

    dh->width = DST_WIDTH;
    dh->height = DST_HEIGHT;
    dh->stride = DST_WIDTH;
    dh->chroma_stride = DST_WIDTH / 2u;
    dh->current_index = 0u;
    dh->frame_counter = 0u;

    wr32(header, H_CURRENT_OFFSET, dh->offsets[0]);
    wr32(header, H_UV_START, dh->offsets[0] + DST_WIDTH * DST_HEIGHT);
    wr32(header, H_UV_END, dh->offsets[0] + DST_WIDTH * DST_HEIGHT +
         (DST_WIDTH / 2u) * (DST_HEIGHT / 2u));
    wr32(header, H_DECODER_PID, decoder_pid);
    wr32(header, H_SESSION_FLAGS, 0x1c0u);
    wr32(header, H_SESSION_ID, 1u);

    if (pwrite(fd, header, sizeof(header), 0) != (ssize_t)sizeof(header)) {
        return -1;
    }
    return fsync(fd);
}

static void usage(const char *program)
{
    fprintf(stderr,
            "usage: %s --in FILE --out FILE [--decode-ppid PID] [--fps N] "
            "[--once] [--quiet]\n",
            program);
}

int main(int argc, char **argv)
{
    const char *in_path = NULL;
    const char *out_path = NULL;
    unsigned int target_fps = 15u;
    int once = 0;
    int quiet = 0;
    uint32_t decoder_pid = 0u;
    int in_fd = -1;
    int out_fd = -1;
    int rc = 1;
    unsigned char *in_map = MAP_FAILED;
    unsigned char *out_map = MAP_FAILED;
    struct stat st;
    struct frame_header sh;
    struct frame_header dh;
    uint32_t in_file_size;
    uint32_t out_buffer_size;
    uint64_t out_file_size;
    uint64_t last_counter = UINT64_MAX;
    uint32_t out_index = 0u;
    uint32_t sequence = 0u;
    uint64_t last_frame_ms = 0u;
    int i;

    for (i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--in") == 0 && i + 1 < argc) {
            in_path = argv[++i];
        } else if (strcmp(argv[i], "--out") == 0 && i + 1 < argc) {
            out_path = argv[++i];
        } else if (strcmp(argv[i], "--decode-ppid") == 0 && i + 1 < argc) {
            decoder_pid = (uint32_t)strtoul(argv[++i], NULL, 0);
        } else if (strcmp(argv[i], "--fps") == 0 && i + 1 < argc) {
            target_fps = (unsigned int)strtoul(argv[++i], NULL, 0);
        } else if (strcmp(argv[i], "--once") == 0) {
            once = 1;
        } else if (strcmp(argv[i], "--quiet") == 0) {
            quiet = 1;
        } else {
            usage(argv[0]);
            return 2;
        }
    }

    if (!in_path || !out_path || target_fps == 0u || target_fps > 60u ||
        decoder_pid == 0u) {
        usage(argv[0]);
        return 2;
    }

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGPIPE, SIG_IGN);

    in_fd = open(in_path, O_RDONLY);
    if (in_fd < 0) {
        /* cpdecoder starts alongside this process; wait for its frame file.
         * Boot and late phone plug-in can easily exceed 30 seconds. */
        while (in_fd < 0 && !stopped) {
            usleep(100000);
            in_fd = open(in_path, O_RDONLY);
        }
    }
    if (in_fd < 0) {
        fprintf(stderr, "nacu06-scale: cannot open %s: %s\n",
                in_path, strerror(errno));
        goto done;
    }
    if (fstat(in_fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        fprintf(stderr, "nacu06-scale: %s is not a regular file\n", in_path);
        goto done;
    }

    out_buffer_size = DST_BUFFER_SIZE;
    out_file_size = HEADER_SIZE + (uint64_t)out_buffer_size * BUFFER_COUNT;
    in_file_size = HEADER_SIZE + nv12_size(SRC_WIDTH, SRC_HEIGHT, SRC_WIDTH) * BUFFER_COUNT;

    if ((uint64_t)st.st_size < in_file_size) {
        fprintf(stderr,
                "nacu06-scale: %s is %llu bytes, expected at least %u bytes\n",
                in_path, (unsigned long long)st.st_size, in_file_size);
        goto done;
    }

    in_map = mmap(NULL, in_file_size, PROT_READ, MAP_SHARED, in_fd, 0);
    if (in_map == MAP_FAILED) {
        fprintf(stderr, "nacu06-scale: cannot map %s: %s\n",
                in_path, strerror(errno));
        goto done;
    }

    out_fd = open(out_path, O_RDWR | O_CREAT, 0666);
    if (out_fd < 0) {
        fprintf(stderr, "nacu06-scale: cannot open %s: %s\n",
                out_path, strerror(errno));
        goto done;
    }
    if (init_output_frame(out_fd, &dh, decoder_pid) != 0) {
        fprintf(stderr, "nacu06-scale: cannot initialize %s: %s\n",
                out_path, strerror(errno));
        goto done;
    }
    out_map = mmap(NULL, out_file_size, PROT_READ | PROT_WRITE,
                   MAP_SHARED, out_fd, 0);
    if (out_map == MAP_FAILED) {
        fprintf(stderr, "nacu06-scale: cannot map %s: %s\n",
                out_path, strerror(errno));
        goto done;
    }

    while (!stopped) {
        struct frame_header snapshot;
        uint64_t counter;
        uint32_t input_index;
        uint64_t started;

        memcpy(&snapshot, in_map, sizeof(snapshot));
        if (read_header(in_map, &sh) != 0) {
            usleep(50000);
            continue;
        }
        snapshot = sh;
        counter = sh.frame_counter;
        input_index = sh.current_index;

        if (sh.width != SRC_WIDTH || sh.height != SRC_HEIGHT ||
            sh.stride != SRC_WIDTH) {
            fprintf(stderr,
                    "nacu06-scale: unexpected decoder frame %ux%u stride %u\n",
                    sh.width, sh.height, sh.stride);
            usleep(500000);
            continue;
        }
        if (counter == last_counter) {
            const uint64_t deadline = last_frame_ms + 1000u / target_fps;
            const uint64_t now = now_ms();
            if (now + 2u < deadline) {
                usleep((useconds_t)(deadline - now) * 1000u);
            }
            continue;
        }
        if (last_counter != UINT64_MAX && counter < last_counter &&
            counter - last_counter > 0x80000000u) {
            /* Decoder restarted; accept the new counter without emitting it. */
            last_counter = counter;
            continue;
        }

        started = now_ms();
        out_index = (out_index + 1u) & 3u;
        dh.frame_counter = ++sequence;
        scale_nv12(in_map + sh.offsets[input_index], &sh,
                   out_map + dh.offsets[out_index], &dh);
        __sync_synchronize();
        publish_header(out_map, &dh, &sh, out_index, decoder_pid);
        msync(out_map, out_file_size, MS_ASYNC);
        last_counter = counter;
        last_frame_ms = now_ms();

        if (!quiet && (sequence == 1u || (sequence & 0x3fu) == 0u)) {
            fprintf(stderr,
                    "nacu06-scale: frame %u, %ux%u -> %ux%u, %u ms\n",
                    sequence, SRC_WIDTH, SRC_HEIGHT, DST_WIDTH, DST_HEIGHT,
                    (uint32_t)(last_frame_ms - started));
        }
        if (once) {
            rc = 0;
            break;
        }
        rc = 0;
    }

done:
    if (out_map != MAP_FAILED) {
        munmap(out_map, out_file_size);
    }
    if (out_fd >= 0) {
        close(out_fd);
    }
    if (in_map != MAP_FAILED) {
        munmap(in_map, in_file_size);
    }
    if (in_fd >= 0) {
        close(in_fd);
    }
    return stopped ? 0 : rc;
}
