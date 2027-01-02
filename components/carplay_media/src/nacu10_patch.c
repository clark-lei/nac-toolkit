/* nacu10_patch.c — NAC CN Wave 4 CarPlay 歌名/封面/切歌刷新 (10) 通用特征码补丁器
 *
 * 用法：
 *   nacu10-patch check              检查各目标状态 (PATCHED / STOCK / UNKNOWN)
 *   nacu10-patch apply  <bkp_dir>   备份原厂文件到 <bkp_dir> 并写入全部补丁
 *   nacu10-patch restore <bkp_dir>  从 <bkp_dir> 还原原厂文件并清理备份
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define PATH_EC       "/usr/bin/ExportController"
#define PATH_EP       "/usr/bin/ExportProtocol"
#define PATH_IAP      "/usr/lib/libiap.so"
#define PATH_EXCLIENT "/usr/lib/ovip/AppFwk/Domains/libExportClient.so.1.0.0"

#define MAX_PATCH_BYTES 16

static const char *target_path(const char *env_name, const char *def_path)
{
    const char *v = getenv(env_name);
    return (v && v[0]) ? v : def_path;
}

static uint8_t *read_all(const char *path, size_t *out_len, mode_t *out_mode)
{
    struct stat st;
    if (stat(path, &st) != 0 || st.st_size <= 0 || st.st_size > 16 * 1024 * 1024)
        return NULL;
    int fd = open(path, O_RDONLY);
    if (fd < 0) return NULL;
    size_t sz = (size_t)st.st_size;
    uint8_t *buf = (uint8_t *)malloc(sz);
    if (!buf) { close(fd); return NULL; }
    size_t got = 0;
    while (got < sz) {
        ssize_t n = read(fd, buf + got, sz - got);
        if (n <= 0) { free(buf); close(fd); return NULL; }
        got += (size_t)n;
    }
    close(fd);
    *out_len = sz;
    if (out_mode) *out_mode = st.st_mode & 07777;
    return buf;
}

static int write_atomic_bytes(const char *path, size_t off, const uint8_t *new_b, size_t nbytes, mode_t mode)
{
    size_t sz = 0;
    uint8_t *buf = read_all(path, &sz, NULL);
    if (!buf || off + nbytes > sz) { free(buf); return -1; }
    memcpy(buf + off, new_b, nbytes);

    char tmp[512];
    snprintf(tmp, sizeof(tmp), "%s.nacu10-tmp", path);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) { free(buf); return -1; }
    size_t put = 0;
    while (put < sz) {
        ssize_t n = write(fd, buf + put, sz - put);
        if (n <= 0) { close(fd); unlink(tmp); free(buf); return -1; }
        put += (size_t)n;
    }
    fsync(fd);
    close(fd);
    free(buf);
    if (chmod(tmp, mode) != 0) { unlink(tmp); return -1; }
    if (rename(tmp, path) != 0) { unlink(tmp); return -1; }
    sync();
    return 0;
}

static int copy_file_exact(const char *src, const char *dst, mode_t mode)
{
    size_t sz = 0;
    uint8_t *buf = read_all(src, &sz, NULL);
    if (!buf) return -1;
    char tmp[512];
    snprintf(tmp, sizeof(tmp), "%s.part", dst);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) { free(buf); return -1; }
    size_t put = 0;
    while (put < sz) {
        ssize_t n = write(fd, buf + put, sz - put);
        if (n <= 0) { close(fd); unlink(tmp); free(buf); return -1; }
        put += (size_t)n;
    }
    fsync(fd);
    close(fd);
    free(buf);
    if (chmod(tmp, mode) != 0) { unlink(tmp); return -1; }
    if (rename(tmp, dst) != 0) { unlink(tmp); return -1; }
    sync();
    return 0;
}

/* 1. ExportController: 唯一 mov r5, #9 (09 50 a0 e3) -> mov r5, #3 (03 50 a0 e3) */
static int find_ec(const uint8_t *b, size_t sz, size_t *off,
                   uint8_t *st_bytes, uint8_t *pt_bytes, size_t *plen, int *state)
{
    int hits = 0;
    size_t found = 0;
    int is_patched = 0;
    static const uint8_t pre[12] = { 0x07,0x60,0xa0,0xe3, 0x20,0x50,0x80,0xe5, 0x74,0x51,0x80,0xe5 };
    for (size_t i = 12; i + 4 <= sz; i += 4) {
        if (memcmp(b + i - 12, pre, 12) == 0 && b[i+1] == 0x50 && b[i+2] == 0xa0 && b[i+3] == 0xe3) {
            if (b[i] == 0x09 || b[i] == 0x03) {
                hits++;
                found = i;
                is_patched = (b[i] == 0x03);
            }
        }
    }
    /* 回退：若前导 12 字节不同，先搜全文件唯一 09 50 a0 e3，再搜已打补丁的唯一 03 50 a0 e3 */
    if (hits == 0) {
        for (size_t i = 0; i + 4 <= sz; i += 4) {
            if (b[i] == 0x09 && b[i+1] == 0x50 && b[i+2] == 0xa0 && b[i+3] == 0xe3) {
                hits++;
                found = i;
                is_patched = 0;
            }
        }
    }
    if (hits == 0) {
        for (size_t i = 4; i + 4 <= sz; i += 4) {
            if (b[i] == 0x03 && b[i+1] == 0x50 && b[i+2] == 0xa0 && b[i+3] == 0xe3 &&
                b[i-4] == 0x74 && b[i-3] == 0x51 && b[i-2] == 0x80 && b[i-1] == 0xe5) {
                hits++;
                found = i;
                is_patched = 1;
            }
        }
    }
    if (hits != 1) return -1;
    *off = found;
    st_bytes[0] = 0x09;
    pt_bytes[0] = 0x03;
    *plen = 1;
    *state = is_patched ? 1 : 0;
    return 0;
}

/* 2. ExportProtocol: strrchr('.') 后 cmp r0, #0 + beq <skip> -> 改为跳向 ImageMagick convert 分支 (beq2 + 4) */
static int find_ep(const uint8_t *b, size_t sz, size_t *off,
                   uint8_t *st_bytes, uint8_t *pt_bytes, size_t *plen, int *state)
{
    /* mov r1, #0x2e; ...; bl ...; cmp r0, #0; beq1; ...; subs r1, r0, #0; beq2 */
    int hits = 0;
    size_t found = 0;
    uint8_t orig_b = 0, new_b = 0;
    int is_patched = 0;

    for (size_t i = 0; i + 40 <= sz; i += 4) {
        if (b[i] != 0x2e || b[i+1] != 0x10 || b[i+2] != 0xa0 || b[i+3] != 0xe3) continue;
        /* 在接下来的 24 字节内找 cmp r0, #0 (00 00 50 e3) + beq1 */
        for (size_t j = i + 4; j <= i + 24 && j + 24 <= sz; j += 4) {
            if (b[j] == 0x00 && b[j+1] == 0x00 && b[j+2] == 0x50 && b[j+3] == 0xe3 &&
                b[j+7] == 0x0a && b[j+6] == 0x00 && b[j+5] == 0x00) {
                /* 在 beq1 之后 16 字节内找 subs r1, r0, #0 (00 10 50 e2) + beq2 */
                for (size_t k = j + 8; k <= j + 24 && k + 8 <= sz; k += 4) {
                    if (b[k] == 0x00 && b[k+1] == 0x10 && b[k+2] == 0x50 && b[k+3] == 0xe2 &&
                        b[k+7] == 0x0a && b[k+6] == 0x00 && b[k+5] == 0x00) {
                        size_t beq1 = j + 4;
                        size_t beq2 = k + 4;
                        size_t convert_entry = beq2 + 4;
                        if (convert_entry <= beq1 + 8 || (convert_entry - (beq1 + 8)) % 4 != 0) continue;
                        size_t new_imm = (convert_entry - (beq1 + 8)) / 4;
                        if (new_imm > 0xff) continue;
                        hits++;
                        found = beq1;
                        new_b = (uint8_t)new_imm;
                        orig_b = b[beq1];
                        is_patched = (b[beq1] == new_b);
                        break;
                    }
                }
                break;
            }
        }
    }
    if (hits != 1) return -1;
    *off = found;
    st_bytes[0] = orig_b;
    pt_bytes[0] = new_b;
    *plen = 1;
    *state = is_patched ? 1 : 0;
    return 0;
}

/* 3. libiap.so: 唯一 [00|01] 90 a0 e3 da 00 00 ea (mov r9, #0 -> #1) 强制刷新专辑封面 */
static int find_iap(const uint8_t *b, size_t sz, size_t *off,
                    uint8_t *st_bytes, uint8_t *pt_bytes, size_t *plen, int *state)
{
    int hits = 0;
    size_t found = 0;
    int is_patched = 0;
    for (size_t i = 0; i + 8 <= sz; i += 4) {
        if ((b[i] == 0x00 || b[i] == 0x01) &&
            b[i+1] == 0x90 && b[i+2] == 0xa0 && b[i+3] == 0xe3 &&
            b[i+4] == 0xda && b[i+5] == 0x00 && b[i+6] == 0x00 && b[i+7] == 0xea) {
            hits++;
            found = i;
            is_patched = (b[i] == 0x01);
        }
    }
    if (hits != 1) return -1;
    *off = found;
    st_bytes[0] = 0x00;
    pt_bytes[0] = 0x01;
    *plen = 1;
    *state = is_patched ? 1 : 0;
    return 0;
}

/* 4. libiap.so: NowPlay title 更新时同步置位 [sp, #32] = 1 并跳转到下一 TLV，
 *    使第三方 App 切歌或歌词滚动仅下发 Title 时同样触发 ipod-player TrackChange。 */
static int find_iap_nowplay_title(const uint8_t *b, size_t sz, size_t *off,
                                  uint8_t *st_bytes, uint8_t *pt_bytes, size_t *plen, int *state)
{
    static const uint8_t sig_head[12] = {
        0x00, 0x00, 0x50, 0xe3, /* cmp r0, #0 */
        0x40, 0x00, 0x83, 0xe5, /* str r0, [r3, #64] */
        0x00, 0x30, 0xa0, 0x11  /* movne r3, r0 */
    };
    static const uint8_t sig_stock[12] = {
        0x57, 0x5f, 0x8d, 0xe2, /* add r5, sp, #348 */
        0xe4, 0x23, 0x9f, 0xe5, /* ldr r2, [pc, #996] */
        0x01, 0x1c, 0xa0, 0xe3  /* mov r1, #256 */
    };
    static const uint8_t sig_next_tlv[8] = {
        0x2c, 0xe0, 0x9d, 0xe5, /* ldr lr, [sp, #44] */
        0x0e, 0x90, 0x89, 0xe0  /* add r9, r9, lr */
    };

    int hits = 0;
    size_t found = 0;
    int is_patched = 0;
    uint8_t stock_buf[12] = {0};
    uint8_t patch_buf[12] = {0};

    for (size_t i = 0; i + 48 <= sz; i += 4) {
        if (memcmp(b + i, sig_head, sizeof(sig_head)) != 0) continue;
        /* i + 20 处 (0xb044) 后接 i + 40 处 b <log> (xx 00 00 ea) */
        size_t p_off = i + 20;
        size_t b_log = i + 40;
        if (b[b_log + 3] != 0xea || b[b_log + 2] != 0x00 || b[b_log + 1] != 0x00) continue;
        size_t log_tgt = b_log + 8 + ((size_t)b[b_log] * 4);
        if (log_tgt + 0x100 > sz) continue;

        /* 从 log_tgt 附近找下一 TLV 更新指令 ldr lr, [sp, #44]; add r9, r9, lr */
        size_t next_tlv = 0;
        for (size_t k = log_tgt; k <= log_tgt + 0xe0 && k + 8 <= sz; k += 4) {
            if (memcmp(b + k, sig_next_tlv, sizeof(sig_next_tlv)) == 0) {
                next_tlv = k;
                break;
            }
        }
        if (next_tlv <= p_off + 16 || (next_tlv - (p_off + 16)) % 4 != 0) continue;
        size_t br_imm = (next_tlv - (p_off + 16)) / 4;
        if (br_imm > 0xffffff) continue;

        uint8_t want_patch[12] = {
            0x01, 0x10, 0xa0, 0x13, /* movne r1, #1 */
            0x20, 0x10, 0x8d, 0x15, /* strne r1, [sp, #32] */
            (uint8_t)(br_imm & 0xff),
            (uint8_t)((br_imm >> 8) & 0xff),
            (uint8_t)((br_imm >> 16) & 0xff),
            0xea
        };

        if (memcmp(b + p_off, want_patch, 12) == 0) {
            hits++;
            found = p_off;
            memcpy(stock_buf, sig_stock, 12);
            memcpy(patch_buf, want_patch, 12);
            is_patched = 1;
        } else if (b[p_off + 3] == 0xe2 && b[p_off + 7] == 0xe5 && b[p_off + 11] == 0xe3) {
            hits++;
            found = p_off;
            memcpy(stock_buf, b + p_off, 12);
            memcpy(patch_buf, want_patch, 12);
            is_patched = 0;
        }
    }
    if (hits != 1) return -1;
    *off = found;
    memcpy(st_bytes, stock_buf, 12);
    memcpy(pt_bytes, patch_buf, 12);
    *plen = 12;
    *state = is_patched ? 1 : 0;
    return 0;
}

/* 5. libiap.so: NowPlay UID == 0 时依然置位 [sp, #32] = 1 (movne r5, #1 -> mov r5, #1) */
static int find_iap_nowplay_uid(const uint8_t *b, size_t sz, size_t *off,
                                uint8_t *st_bytes, uint8_t *pt_bytes, size_t *plen, int *state)
{
    static const uint8_t pre[8]  = { 0x05, 0x20, 0x94, 0xe1, 0x20, 0x50, 0x9d, 0xe5 };
    static const uint8_t post[4] = { 0x20, 0x50, 0x8d, 0xe5 };
    int hits = 0;
    size_t found = 0;
    int is_patched = 0;

    for (size_t i = 8; i + 12 <= sz; i += 4) {
        if (memcmp(b + i - 8, pre, 8) == 0 &&
            memcmp(b + i + 4, post, 4) == 0 &&
            b[i] == 0x01 && b[i + 1] == 0x50 && b[i + 2] == 0xa0 &&
            (b[i + 3] == 0x13 || b[i + 3] == 0xe3)) {
            hits++;
            found = i + 3;
            is_patched = (b[i + 3] == 0xe3);
        }
    }
    if (hits != 1) return -1;
    *off = found;
    st_bytes[0] = 0x13;
    pt_bytes[0] = 0xe3;
    *plen = 1;
    *state = is_patched ? 1 : 0;
    return 0;
}

/* 6. libExportClient.so.1.0.0: add_object_in_send_buffer 单对象长度上限 123 -> 250 字节 */
static int find_export_client(const uint8_t *b, size_t sz, size_t *off,
                              uint8_t *st_bytes, uint8_t *pt_bytes, size_t *plen, int *state)
{
    /* ldrh lr, [r5, #-2]; cmp lr, #[0x7b|0xfa]; movls r1, #0; movhi r1, #1 */
    static const uint8_t pre[4] = { 0xb2, 0xe0, 0x55, 0xe1 };
    static const uint8_t post[11] = {
        0x00, 0x5e, 0xe3,
        0x00, 0x10, 0xa0, 0x93,
        0x01, 0x10, 0xa0, 0x83
    };
    int hits = 0;
    size_t found = 0;
    int is_patched = 0;

    for (size_t i = 0; i + 16 <= sz; i += 4) {
        if (memcmp(b + i, pre, 4) == 0 &&
            (b[i + 4] == 0x7b || b[i + 4] == 0xfa) &&
            memcmp(b + i + 5, post, sizeof(post)) == 0) {
            hits++;
            found = i + 4;
            is_patched = (b[i + 4] == 0xfa);
        }
    }
    if (hits != 1) return -1;
    *off = found;
    st_bytes[0] = 0x7b;
    pt_bytes[0] = 0xfa;
    *plen = 1;
    *state = is_patched ? 1 : 0;
    return 0;
}

typedef int (*finder_t)(const uint8_t *, size_t, size_t *,
                        uint8_t *, uint8_t *, size_t *, int *);

typedef struct {
    const char *name;
    const char *env_name;
    const char *def_path;
    const char *bkp_name;
    finder_t    finder;
} target_def_t;

#define NUM_TARGETS 6

static const target_def_t TARGETS[NUM_TARGETS] = {
    { "CARPLAY_TEXT",          "NACU10_EC",       PATH_EC,       "ExportController",         find_ec },
    { "CARPLAY_COVER",         "NACU10_EP",       PATH_EP,       "ExportProtocol",           find_ep },
    { "COVER_FRESH",           "NACU10_IAP",      PATH_IAP,      "libiap.so",                find_iap },
    { "NOWPLAY_TITLE_TRIGGER", "NACU10_IAP",      PATH_IAP,      "libiap.so",                find_iap_nowplay_title },
    { "NOWPLAY_UID_ZERO",      "NACU10_IAP",      PATH_IAP,      "libiap.so",                find_iap_nowplay_uid },
    { "EXPORT_MAX_OBJ_SIZE",   "NACU10_EXCLIENT", PATH_EXCLIENT, "libExportClient.so.1.0.0", find_export_client },
};

static int cmd_check(void)
{
    int patched = 0, stock = 0, unknown = 0;
    for (int i = 0; i < NUM_TARGETS; i++) {
        size_t sz = 0, off = 0, plen = 0;
        uint8_t sb[MAX_PATCH_BYTES] = {0}, pb[MAX_PATCH_BYTES] = {0};
        int st = -1;
        const char *tpath = target_path(TARGETS[i].env_name, TARGETS[i].def_path);
        uint8_t *buf = read_all(tpath, &sz, NULL);
        if (buf && TARGETS[i].finder(buf, sz, &off, sb, pb, &plen, &st) == 0) {
            if (st == 1) { patched++; printf("%s=PATCHED@0x%zx\n", TARGETS[i].name, off); }
            else         { stock++;   printf("%s=STOCK@0x%zx\n", TARGETS[i].name, off); }
        } else {
            unknown++;
            printf("%s=UNKNOWN\n", TARGETS[i].name);
        }
        free(buf);
    }
    printf("SUMMARY patched=%d stock=%d unknown=%d\n", patched, stock, unknown);
    return (unknown > 0) ? 2 : 0;
}

static int cmd_apply(const char *bkp_dir)
{
    mkdir(bkp_dir, 0755);
    for (int i = 0; i < NUM_TARGETS; i++) {
        size_t sz = 0, off = 0, plen = 0;
        mode_t mode = 0755;
        uint8_t sb[MAX_PATCH_BYTES] = {0}, pb[MAX_PATCH_BYTES] = {0};
        int st = -1;
        const char *tpath = target_path(TARGETS[i].env_name, TARGETS[i].def_path);
        uint8_t *buf = read_all(tpath, &sz, &mode);
        if (!buf || TARGETS[i].finder(buf, sz, &off, sb, pb, &plen, &st) != 0) {
            fprintf(stderr, "ERROR: signature not found for %s (%s)\n", tpath, TARGETS[i].name);
            free(buf);
            return 1;
        }
        free(buf);
        char bkp_path[512];
        snprintf(bkp_path, sizeof(bkp_path), "%s/%s", bkp_dir, TARGETS[i].bkp_name);
        if (st == 1) {
            if (access(bkp_path, F_OK) != 0) {
                fprintf(stderr, "WARN: %s already patched without backup, saving current file to %s\n",
                        tpath, bkp_path);
                if (copy_file_exact(tpath, bkp_path, mode) != 0) {
                    fprintf(stderr, "ERROR: failed to backup %s\n", tpath);
                    return 1;
                }
            }
            continue;
        }
        if (access(bkp_path, F_OK) != 0) {
            if (copy_file_exact(tpath, bkp_path, mode) != 0) {
                fprintf(stderr, "ERROR: failed to backup %s\n", tpath);
                return 1;
            }
        }
        if (write_atomic_bytes(tpath, off, pb, plen, mode) != 0) {
            fprintf(stderr, "ERROR: failed to patch %s (%s)\n", tpath, TARGETS[i].name);
            return 1;
        }
        printf("PATCHED %s (%s) @0x%zx (%zu bytes)\n", tpath, TARGETS[i].name, off, plen);
    }
    return 0;
}

static int cmd_restore(const char *bkp_dir)
{
    for (int i = 0; i < NUM_TARGETS; i++) {
        const char *tpath = target_path(TARGETS[i].env_name, TARGETS[i].def_path);
        char bkp_path[512];
        snprintf(bkp_path, sizeof(bkp_path), "%s/%s", bkp_dir, TARGETS[i].bkp_name);
        if (access(bkp_path, F_OK) == 0) {
            mode_t mode = 0755;
            struct stat st;
            if (stat(bkp_path, &st) == 0) mode = st.st_mode & 07777;
            if (copy_file_exact(bkp_path, tpath, mode) != 0) {
                fprintf(stderr, "ERROR: failed to restore %s from %s\n", tpath, bkp_path);
                return 1;
            }
            unlink(bkp_path);
            printf("RESTORED %s from backup\n", tpath);
            continue;
        }
        /* 若无备份文件，仅当当前处于已打补丁状态且为已知常量时才回退 */
        size_t sz = 0, off = 0, plen = 0;
        mode_t mode = 0755;
        uint8_t sb[MAX_PATCH_BYTES] = {0}, pb[MAX_PATCH_BYTES] = {0};
        int pstate = -1;
        uint8_t *buf = read_all(tpath, &sz, &mode);
        if (buf && TARGETS[i].finder(buf, sz, &off, sb, pb, &plen, &pstate) == 0 && pstate == 1) {
            free(buf);
            if (i == 1) {
                fprintf(stderr, "SKIP: %s already patched without backup (cannot auto-revert ExportProtocol)\n",
                        tpath);
            } else {
                if (write_atomic_bytes(tpath, off, sb, plen, mode) != 0) return 1;
                printf("REVERTED %s (%s) @0x%zx\n", tpath, TARGETS[i].name, off);
            }
        } else {
            free(buf);
        }
    }
    if (rmdir(bkp_dir) != 0 && errno != ENOENT) {
        fprintf(stderr, "ERROR: failed to remove backup dir %s: %s\n", bkp_dir, strerror(errno));
        return 1;
    }
    return 0;
}

int main(int argc, char **argv)
{
    if (argc >= 2 && strcmp(argv[1], "check") == 0)
        return cmd_check();
    if (argc >= 3 && strcmp(argv[1], "apply") == 0)
        return cmd_apply(argv[2]);
    if (argc >= 3 && strcmp(argv[1], "restore") == 0)
        return cmd_restore(argv[2]);
    fprintf(stderr, "Usage: %s <check|apply <bkp_dir>|restore <bkp_dir>>\n", argv[0]);
    return 2;
}
