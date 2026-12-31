/* nacu06_iap2_bridge.c — NAC 41.03.05.22 ipod-player iAP2 RouteGuidance 桥接库
 *
 * 功能：
 *   1. 在 ipod-player 进程内拦截 libiap comm-ops 表（0x3ab0c / 0x3c8a0）；
 *   2. 扩展 0x1d01 声明 RouteGuidance (0x001e) 与 0x5200/0x5203/0x5201/0x5202/0x5204；
 *   3. 在 0x5000 发出后发送 0x5200 StartRouteGuidance；
 *   4. 解析 iPhone 下发的 0x5201 / 0x5202，原子写入 /tmp/nacu06-nav-cn.state 供 nacu06-nav-cn 消费。
 */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define OPS_DATA_ADDR   0x3ab0cu
#define OPS_BSS_ADDR    0x3c8a0u
#define FUNC_WRITE      0x0002439cu
#define FUNC_READ       0x000244a4u
#define OFF_WRITE       0x04
#define OFF_READ        0x08

#define STATE_PATH      "/tmp/nacu06-nav-cn.state"
#define STATE_TMP       "/tmp/nacu06-nav-cn.state.tmp"
#define LOG_PATH        "/tmp/nacu06-iap2-bridge.log"
#define STREAM_MAX      (256u * 1024u)
#define MAX_MANEUVERS   32

typedef int (*read_fn_t)(void **p0, void **p1, int timeout);
typedef int (*write_fn_t)(const void *buf, size_t len);

typedef struct {
    int      valid;
    uint16_t index;
    uint8_t  type;
    char     after_road[128];
} maneuver_t;

static read_fn_t  g_orig_read  = NULL;
static write_fn_t g_orig_write = NULL;
static int        g_fd         = -1;
static pthread_mutex_t g_mtx   = PTHREAD_MUTEX_INITIALIZER;

static uint8_t  g_buf[STREAM_MAX];
static size_t   g_len = 0;

static int      g_id_accepted = 0;
static int      g_rg_sent     = 0;
static int      g_seq_offset  = 0;
static uint16_t g_rg_comp_id  = 0x0002;

/* 实时导航状态 */
static uint8_t    g_rg_state       = 0;
static uint8_t    g_maneuver_state = 0;
static uint32_t   g_eta_sec        = 0;
static uint32_t   g_dist_total_m   = 0;
static uint32_t   g_dist_next_m    = 0;
static uint16_t   g_cur_maneuver   = 0xffffu;
static char       g_cur_road[128]  = {0};
static char       g_dest_name[128] = {0};
static maneuver_t g_maneuvers[MAX_MANEUVERS];
static uint32_t   g_state_seq      = 0;

static void logf(const char *fmt, ...)
{
    if (g_fd < 0) return;
    char line[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(line, sizeof(line), fmt, ap);
    va_end(ap);
    if (n > 0) { if (write(g_fd, line, (size_t)n) < 0) {} }
}

static uint8_t iap2_sum(const uint8_t *p, size_t n)
{
    uint32_t s = 0;
    for (size_t i = 0; i < n; i++) s += p[i];
    return (uint8_t)((0u - s) & 0xffu);
}

static uint16_t be16(const uint8_t *p)
{
    return (uint16_t)(((uint16_t)p[0] << 8) | p[1]);
}

static uint32_t be32(const uint8_t *p)
{
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

static uint64_t be64(const uint8_t *p)
{
    return ((uint64_t)be32(p) << 32) | be32(p + 4);
}

static void put_be16(uint8_t *p, uint16_t v)
{
    p[0] = (uint8_t)(v >> 8);
    p[1] = (uint8_t)(v & 0xffu);
}

static void copy_utf8_clean(char *dst, size_t dcap, const uint8_t *src, size_t slen)
{
    if (dcap == 0) return;
    size_t n = slen < dcap - 1 ? slen : dcap - 1;
    size_t j = 0;
    for (size_t i = 0; i < n && src[i] != '\0'; i++) {
        uint8_t c = src[i];
        dst[j++] = (c == '\n' || c == '\r' || c == '\t') ? ' ' : (char)c;
    }
    dst[j] = '\0';
}

static void publish_state_locked(void)
{
    const maneuver_t *m = NULL;
    if (g_cur_maneuver != 0xffffu) {
        for (int i = 0; i < MAX_MANEUVERS; i++) {
            if (g_maneuvers[i].valid && g_maneuvers[i].index == g_cur_maneuver) {
                m = &g_maneuvers[i];
                break;
            }
        }
    }
    if (!m) {
        for (int i = 0; i < MAX_MANEUVERS; i++) {
            if (g_maneuvers[i].valid) { m = &g_maneuvers[i]; break; }
        }
    }

    int fd = open(STATE_TMP, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return;
    char buf[640];
    int n = snprintf(
        buf, sizeof(buf),
        "seq=%u\nstate=%u\nmaneuver_state=%u\neta_sec=%u\ndist_total=%u\ndist_next=%u\n"
        "maneuver_type=%u\nroad=%s\ndest=%s\nts=%ld\npid=%d\n",
        ++g_state_seq,
        (unsigned)g_rg_state,
        (unsigned)g_maneuver_state,
        (unsigned)g_eta_sec,
        (unsigned)g_dist_total_m,
        (unsigned)g_dist_next_m,
        m ? (unsigned)m->type : 0u,
        (m && m->after_road[0]) ? m->after_road : g_cur_road,
        g_dest_name,
        (long)time(NULL),
        (int)getpid()
    );
    if (n > 0) { if (write(fd, buf, (size_t)n) < 0) {} }
    close(fd);
    rename(STATE_TMP, STATE_PATH);
}

static void parse_5201_locked(const uint8_t *msg, uint16_t mlen)
{
    size_t pos = 6;
    while (pos + 4 <= mlen) {
        uint16_t plen = be16(msg + pos);
        uint16_t pid  = be16(msg + pos + 2);
        if (plen < 4 || pos + plen > mlen) break;
        const uint8_t *val = msg + pos + 4;
        size_t vlen = plen - 4;
        switch (pid) {
            case 0x0001: /* RouteGuidanceState */
                if (vlen >= 1) g_rg_state = val[0];
                break;
            case 0x0002: /* ManeuverState */
                if (vlen >= 1) g_maneuver_state = val[0];
                break;
            case 0x0003: /* CurrentRoadName */
                copy_utf8_clean(g_cur_road, sizeof(g_cur_road), val, vlen);
                break;
            case 0x0004: /* DestinationName */
                copy_utf8_clean(g_dest_name, sizeof(g_dest_name), val, vlen);
                break;
            case 0x0006: /* TimeRemainingToDestination (uint64 seconds) */
                if (vlen >= 8) g_eta_sec = (uint32_t)be64(val);
                else if (vlen >= 4) g_eta_sec = be32(val);
                break;
            case 0x0007: /* DistanceRemaining (uint32 meters) */
                if (vlen >= 4) g_dist_total_m = be32(val);
                break;
            case 0x000a: /* DistanceRemainingToNextManeuver (uint32 meters) */
                if (vlen >= 4) g_dist_next_m = be32(val);
                break;
            case 0x000d: /* RouteGuidanceManeuverCurrentList */
                if (vlen >= 2) g_cur_maneuver = be16(val);
                break;
            default:
                break;
        }
        pos += plen;
    }
    if (g_rg_state == 0) {
        g_eta_sec = 0;
        g_dist_total_m = 0;
        g_dist_next_m = 0;
        g_cur_maneuver = 0xffffu;
        memset(g_maneuvers, 0, sizeof(g_maneuvers));
    }
    publish_state_locked();
}

static void parse_5202_locked(const uint8_t *msg, uint16_t mlen)
{
    uint16_t idx = 0;
    int has_idx = 0;
    uint8_t mtype = 0;
    char after_road[128] = {0};

    size_t pos = 6;
    while (pos + 4 <= mlen) {
        uint16_t plen = be16(msg + pos);
        uint16_t pid  = be16(msg + pos + 2);
        if (plen < 4 || pos + plen > mlen) break;
        const uint8_t *val = msg + pos + 4;
        size_t vlen = plen - 4;
        switch (pid) {
            case 0x0001: /* Index */
                if (vlen >= 2) { idx = be16(val); has_idx = 1; }
                break;
            case 0x0002: /* ManeuverDescription */
                if (!after_road[0]) copy_utf8_clean(after_road, sizeof(after_road), val, vlen);
                break;
            case 0x0003: /* ManeuverType */
                if (vlen >= 1) mtype = val[0];
                break;
            case 0x0004: /* AfterManeuverRoadName */
                copy_utf8_clean(after_road, sizeof(after_road), val, vlen);
                break;
            default:
                break;
        }
        pos += plen;
    }
    if (has_idx) {
        int slot = idx % MAX_MANEUVERS;
        g_maneuvers[slot].valid = 1;
        g_maneuvers[slot].index = idx;
        g_maneuvers[slot].type  = mtype;
        snprintf(g_maneuvers[slot].after_road, sizeof(g_maneuvers[slot].after_road), "%s", after_road);
        publish_state_locked();
    }
}

static void feed_locked(const uint8_t *p, size_t n)
{
    if (n > STREAM_MAX - g_len) g_len = 0;
    if (n > STREAM_MAX) n = STREAM_MAX;
    memcpy(g_buf + g_len, p, n);
    g_len += n;

    size_t pos = 0;
    while (g_len - pos >= 9) {
        if (g_buf[pos] != 0xff || g_buf[pos + 1] != 0x5a) {
            pos++;
            continue;
        }
        uint16_t pkt_len = be16(g_buf + pos + 2);
        if (pkt_len < 9 || pkt_len > 0x4000 || iap2_sum(g_buf + pos, 8) != g_buf[pos + 8]) {
            pos++;
            continue;
        }
        if (g_len - pos < pkt_len) break;

        if (pkt_len > 10 && (g_buf[pos + 4] & 0x40) && g_buf[pos + 7] == 0x0a) {
            size_t mpos = pos + 9;
            size_t mend = pos + pkt_len - 1;
            while (mpos + 6 <= mend && g_buf[mpos] == 0x40 && g_buf[mpos + 1] == 0x40) {
                uint16_t mlen = be16(g_buf + mpos + 2);
                if (mlen < 6 || mpos + mlen > mend) break;
                uint16_t msgid = be16(g_buf + mpos + 4);
                if (msgid == 0x1d02) {
                    g_id_accepted = 1;
                    logf("[RG] 0x1d02 IdentificationAccepted\n");
                } else if (msgid == 0x1d03) {
                    logf("[RG] 0x1d03 IdentificationRejected\n");
                } else if (msgid == 0x5201) {
                    parse_5201_locked(g_buf + mpos, mlen);
                } else if (msgid == 0x5202) {
                    parse_5202_locked(g_buf + mpos, mlen);
                }
                mpos += mlen;
            }
        }
        pos += pkt_len;
    }
    if (pos) {
        memmove(g_buf, g_buf + pos, g_len - pos);
        g_len -= pos;
    }
}

static int my_read(void **p0, void **p1, int timeout)
{
    if (!g_orig_read) return -22;
    int r = g_orig_read(p0, p1, timeout);
    if (r != 0 || !p0 || !p1) return r;

    uintptr_t a = (uintptr_t)(*p0), b = (uintptr_t)(*p1);
    uint8_t *buf = NULL;
    size_t len = 0;

    int a_is_len = (a > 0 && a <= 0x10000);
    int b_is_len = (b > 0 && b <= 0x10000);

    if (a_is_len && !b_is_len)      { len = (size_t)a; buf = (uint8_t *)b; }
    else if (b_is_len && !a_is_len) { len = (size_t)b; buf = (uint8_t *)a; }
    else if (a_is_len && b_is_len)  { len = (size_t)(a < b ? a : b);
                                      buf = (uint8_t *)(a < b ? b : a); }
    else return r;

    if (!buf || len == 0 || len > 0x10000) return r;

    pthread_mutex_lock(&g_mtx);
    if (len >= 9 && buf[0] == 0xff && buf[1] == 0x5a) {
        if (g_seq_offset != 0 && (buf[4] & 0x40)) {
            buf[6] = (uint8_t)(buf[6] - (uint8_t)g_seq_offset);
            buf[8] = iap2_sum(buf, 8);
        }
    }
    feed_locked(buf, len);
    pthread_mutex_unlock(&g_mtx);
    return r;
}

static size_t patch_1d01(const uint8_t *src, size_t slen, uint8_t *dst, size_t dcap)
{
    if (slen < 16 || slen + 128 > dcap) return 0;
    if (src[0] != 0xff || src[1] != 0x5a || src[9] != 0x40 || src[10] != 0x40 || src[13] != 0x1d || src[14] != 0x01)
        return 0;

    uint16_t orig_msg_len = be16(src + 11);
    if (9 + (size_t)orig_msg_len + 1 > slen) return 0;

    uint16_t max_cid = 0;
    int has_001e = 0;
    size_t tpos = 15;
    size_t msg_end = 9 + (size_t)orig_msg_len;
    while (tpos + 4 <= msg_end) {
        uint16_t plen = be16(src + tpos);
        uint16_t pid  = be16(src + tpos + 2);
        if (plen < 4 || tpos + plen > msg_end) break;
        if (pid == 0x001e) has_001e = 1;
        if (plen >= 10 && src[tpos + 4] == 0x00 && src[tpos + 5] == 0x06 && src[tpos + 6] == 0x00 && src[tpos + 7] == 0x00) {
            uint16_t cid = be16(src + tpos + 8);
            if (cid >= max_cid) max_cid = cid + 1;
        }
        tpos += plen;
    }
    if (has_001e) return 0;
    if (max_cid == 0) max_cid = 2;
    g_rg_comp_id = max_cid;

    memcpy(dst, src, 15);
    size_t out = 15;
    tpos = 15;
    while (tpos + 4 <= msg_end) {
        uint16_t plen = be16(src + tpos);
        uint16_t pid  = be16(src + tpos + 2);
        if (plen < 4 || tpos + plen > msg_end) break;
        if (pid == 0x0006) {
            memcpy(dst + out, src + tpos, plen);
            put_be16(dst + out, (uint16_t)(plen + 4));
            put_be16(dst + out + plen, 0x5200);
            put_be16(dst + out + plen + 2, 0x5203);
            out += plen + 4;
        } else if (pid == 0x0007) {
            memcpy(dst + out, src + tpos, plen);
            put_be16(dst + out, (uint16_t)(plen + 6));
            put_be16(dst + out + plen, 0x5201);
            put_be16(dst + out + plen + 2, 0x5202);
            put_be16(dst + out + plen + 4, 0x5204);
            out += plen + 6;
        } else {
            memcpy(dst + out, src + tpos, plen);
            out += plen;
        }
        tpos += plen;
    }

    const char *cname = "RouteGuidance";
    size_t cname_len = strlen(cname) + 1;
    uint8_t comp[128];
    size_t cl = 4;
    put_be16(comp + cl, 6); put_be16(comp + cl + 2, 0x0000); put_be16(comp + cl + 4, g_rg_comp_id); cl += 6;
    put_be16(comp + cl, (uint16_t)(4 + cname_len)); put_be16(comp + cl + 2, 0x0001); memcpy(comp + cl + 4, cname, cname_len); cl += 4 + cname_len;
    put_be16(comp + cl, 6); put_be16(comp + cl + 2, 0x0002); put_be16(comp + cl + 4, 128); cl += 6;
    put_be16(comp + cl, 6); put_be16(comp + cl + 2, 0x0003); put_be16(comp + cl + 4, 128); cl += 6;
    put_be16(comp + cl, 6); put_be16(comp + cl + 2, 0x0004); put_be16(comp + cl + 4, 128); cl += 6;
    put_be16(comp + cl, 6); put_be16(comp + cl + 2, 0x0005); put_be16(comp + cl + 4, 128); cl += 6;
    put_be16(comp + cl, 6); put_be16(comp + cl + 2, 0x0006); put_be16(comp + cl + 4, 20);  cl += 6;
    put_be16(comp, (uint16_t)cl);
    put_be16(comp + 2, 0x001e);

    memcpy(dst + out, comp, cl);
    out += cl;

    put_be16(dst + 11, (uint16_t)(out - 9));
    size_t total_len = out + 1;
    put_be16(dst + 2, (uint16_t)total_len);
    dst[8] = iap2_sum(dst, 8);
    dst[out] = iap2_sum(dst + 9, out - 9);
    logf("[RG] patched 0x1d01: %zu -> %zu bytes (comp_id=0x%04x)\n", slen, total_len, g_rg_comp_id);
    return total_len;
}

static void send_5200_locked(uint8_t base_seq, uint8_t ack)
{
    uint8_t pkt[22];
    pkt[0] = 0xff; pkt[1] = 0x5a;
    put_be16(pkt + 2, 22);
    pkt[4] = 0x40;
    pkt[5] = (uint8_t)(base_seq + 1);
    pkt[6] = ack;
    pkt[7] = 0x0a;
    pkt[8] = iap2_sum(pkt, 8);
    pkt[9] = 0x40; pkt[10] = 0x40;
    put_be16(pkt + 11, 12);
    put_be16(pkt + 13, 0x5200);
    put_be16(pkt + 15, 6);
    put_be16(pkt + 17, 0x0000);
    put_be16(pkt + 19, g_rg_comp_id);
    pkt[21] = iap2_sum(pkt + 9, 12);
    int wr = g_orig_write(pkt, sizeof(pkt));
    if (wr == (int)sizeof(pkt)) {
        g_seq_offset = 1;
        g_rg_sent = 1;
    }
    logf("[RG] sent 0x5200 StartRouteGuidance seq=%u ack=%u -> wr=%d\n", pkt[5], pkt[6], wr);
}

static int my_write(const void *buf, size_t len)
{
    if (!g_orig_write) return -22;
    const uint8_t *b = (const uint8_t *)buf;
    uint8_t stack_tmp[4096];
    uint8_t *heap_tmp = NULL;
    int send_5200_now = 0;
    uint8_t sent_seq = 0, sent_ack = 0;

    pthread_mutex_lock(&g_mtx);
    if (b && len > 15 && b[0] == 0xff && b[1] == 0x5a && b[9] == 0x40 && b[10] == 0x40 && b[13] == 0x1d && b[14] == 0x01) {
        size_t need = len + 128;
        uint8_t *dst = stack_tmp;
        size_t dcap = sizeof(stack_tmp);
        if (need > dcap) {
            heap_tmp = (uint8_t *)malloc(need);
            if (heap_tmp) { dst = heap_tmp; dcap = need; }
        }
        size_t nlen = patch_1d01(b, len, dst, dcap);
        if (nlen > 0) {
            b = dst;
            len = nlen;
        }
    } else if (g_seq_offset != 0 && b && len >= 9 && b[0] == 0xff && b[1] == 0x5a && (b[4] & 0x40)) {
        uint8_t *dst = stack_tmp;
        if (len > sizeof(stack_tmp)) {
            heap_tmp = (uint8_t *)malloc(len);
            dst = heap_tmp;
        }
        if (dst) {
            memcpy(dst, b, len);
            if (len > 10) dst[5] = (uint8_t)(dst[5] + (uint8_t)g_seq_offset);
            dst[8] = iap2_sum(dst, 8);
            b = dst;
        }
    }

    if (g_id_accepted && !g_rg_sent && b && len > 15 &&
        b[0] == 0xff && b[1] == 0x5a && (b[4] & 0x40) &&
        b[9] == 0x40 && b[10] == 0x40 && b[13] == 0x50 && b[14] == 0x00) {
        send_5200_now = 1;
        sent_seq = b[5];
        sent_ack = b[6];
    }
    pthread_mutex_unlock(&g_mtx);

    int r = g_orig_write(b, len);
    free(heap_tmp);
    if (send_5200_now && r >= 0) {
        pthread_mutex_lock(&g_mtx);
        if (!g_rg_sent) send_5200_locked(sent_seq, sent_ack);
        pthread_mutex_unlock(&g_mtx);
    }
    return r;
}

static void *watchdog(void *arg)
{
    (void)arg;
    uint32_t *tabs[2] = { (uint32_t *)OPS_DATA_ADDR, (uint32_t *)OPS_BSS_ADDR };
    for (;;) {
        for (int i = 0; i < 2; i++) {
            volatile uint32_t *t = tabs[i];
            if (t[OFF_WRITE / 4] == FUNC_WRITE && t[OFF_READ / 4] == FUNC_READ) {
                g_orig_write = (write_fn_t)(uintptr_t)FUNC_WRITE;
                g_orig_read  = (read_fn_t)(uintptr_t)FUNC_READ;
                t[OFF_READ / 4]  = (uint32_t)(uintptr_t)my_read;
                t[OFF_WRITE / 4] = (uint32_t)(uintptr_t)my_write;
                logf("[init] hooked table @0x%08lx (slot %d)\n",
                     (unsigned long)(uintptr_t)t, i);
            }
        }
        usleep(100000);
    }
    return NULL;
}

__attribute__((constructor))
static void boot(void)
{
    const char *env = getenv("NAC_IAP2_RG");
    if (!env || env[0] != '1') return;

    char comm[64] = {0};
    int cfd = open("/proc/self/comm", O_RDONLY);
    if (cfd >= 0) {
        ssize_t n = read(cfd, comm, sizeof(comm) - 1);
        close(cfd);
        if (n > 0 && comm[n - 1] == '\n') comm[n - 1] = '\0';
    }
    if (strcmp(comm, "ipod-player") != 0) return;

    g_fd = open(LOG_PATH, O_WRONLY | O_CREAT | O_APPEND, 0644);
    logf("=== nacu06_iap2_bridge start pid=%d ===\n", (int)getpid());

    typedef int (*pthread_create_fn)(pthread_t *, const pthread_attr_t *, void *(*)(void *), void *);
    typedef int (*pthread_detach_fn)(pthread_t);
    pthread_create_fn pcreate = (pthread_create_fn)dlsym(RTLD_DEFAULT, "pthread_create");
    pthread_detach_fn pdetach = (pthread_detach_fn)dlsym(RTLD_DEFAULT, "pthread_detach");
    pthread_t th;
    if (pcreate && pcreate(&th, NULL, watchdog, NULL) == 0 && pdetach)
        pdetach(th);
}
