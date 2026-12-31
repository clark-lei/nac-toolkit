/* nacu10_patch.c — NAC CN Wave 4 CarPlay 歌名/封面/切歌刷新 (10) 通用特征码补丁器
 *
 * 用法：
 *   nacu10-patch check              检查 3 个目标状态 (PATCHED / STOCK / UNKNOWN)
 *   nacu10-patch apply  <bkp_dir>   备份原厂文件到 <bkp_dir> 并写入 3 处 1 字节补丁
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

#define PATH_EC   "/usr/bin/ExportController"
#define PATH_EP   "/usr/bin/ExportProtocol"
#define PATH_IAP  "/usr/lib/libiap.so"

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

static int write_atomic_byte(const char *path, size_t off, uint8_t new_b, mode_t mode)
{
    size_t sz = 0;
    uint8_t *buf = read_all(path, &sz, NULL);
    if (!buf || off >= sz) { free(buf); return -1; }
    buf[off] = new_b;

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
static int find_ec(const uint8_t *b, size_t sz, size_t *off, uint8_t *st_byte, uint8_t *pt_byte, int *state)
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
    *st_byte = 0x09;
    *pt_byte = 0x03;
    *state = is_patched ? 1 : 0;
    return 0;
}

/* 2. ExportProtocol: strrchr('.') 后 cmp r0, #0 + beq <skip> -> 改为跳向第二个 beq <open_cover> 目标 */
static int find_ep(const uint8_t *b, size_t sz, size_t *off, uint8_t *st_byte, uint8_t *pt_byte, int *state)
{
    /* mov r1, #0x2e; ...; bl ...; cmp r0, #0; beq1; ...; beq2 */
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
                        size_t target2 = beq2 + 8 + ((size_t)b[beq2] * 4);
                        if (target2 <= beq1 + 8 || (target2 - (beq1 + 8)) % 4 != 0) continue;
                        size_t new_imm = (target2 - (beq1 + 8)) / 4;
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
    *st_byte = orig_b;
    *pt_byte = new_b;
    *state = is_patched ? 1 : 0;
    return 0;
}

/* 3. libiap.so: 唯一 [00|01] 90 a0 e3 da 00 00 ea (mov r9, #0 -> #1) */
static int find_iap(const uint8_t *b, size_t sz, size_t *off, uint8_t *st_byte, uint8_t *pt_byte, int *state)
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
    *st_byte = 0x00;
    *pt_byte = 0x01;
    *state = is_patched ? 1 : 0;
    return 0;
}

typedef int (*finder_t)(const uint8_t *, size_t, size_t *, uint8_t *, uint8_t *, int *);

typedef struct {
    const char *name;
    const char *path;
    const char *bkp_name;
    finder_t    finder;
} target_def_t;

static const target_def_t TARGETS[3] = {
    { "CARPLAY_TEXT",  PATH_EC,  "ExportController", find_ec  },
    { "CARPLAY_COVER", PATH_EP,  "ExportProtocol",   find_ep  },
    { "COVER_FRESH",   PATH_IAP, "libiap.so",        find_iap },
};

static int cmd_check(void)
{
    int patched = 0, stock = 0, unknown = 0;
    for (int i = 0; i < 3; i++) {
        size_t sz = 0, off = 0;
        uint8_t sb = 0, pb = 0;
        int st = -1;
        uint8_t *buf = read_all(TARGETS[i].path, &sz, NULL);
        if (buf && TARGETS[i].finder(buf, sz, &off, &sb, &pb, &st) == 0) {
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
    for (int i = 0; i < 3; i++) {
        size_t sz = 0, off = 0;
        mode_t mode = 0755;
        uint8_t sb = 0, pb = 0;
        int st = -1;
        uint8_t *buf = read_all(TARGETS[i].path, &sz, &mode);
        if (!buf || TARGETS[i].finder(buf, sz, &off, &sb, &pb, &st) != 0) {
            fprintf(stderr, "ERROR: signature not found for %s\n", TARGETS[i].path);
            free(buf);
            return 1;
        }
        free(buf);
        char bkp_path[512];
        snprintf(bkp_path, sizeof(bkp_path), "%s/%s", bkp_dir, TARGETS[i].bkp_name);
        if (st == 1) {
            if (access(bkp_path, F_OK) != 0) {
                fprintf(stderr, "WARN: %s already patched without backup, saving current file to %s\n",
                        TARGETS[i].path, bkp_path);
                if (copy_file_exact(TARGETS[i].path, bkp_path, mode) != 0) {
                    fprintf(stderr, "ERROR: failed to backup %s\n", TARGETS[i].path);
                    return 1;
                }
            }
            continue;
        }
        if (access(bkp_path, F_OK) != 0) {
            if (copy_file_exact(TARGETS[i].path, bkp_path, mode) != 0) {
                fprintf(stderr, "ERROR: failed to backup %s\n", TARGETS[i].path);
                return 1;
            }
        }
        if (write_atomic_byte(TARGETS[i].path, off, pb, mode) != 0) {
            fprintf(stderr, "ERROR: failed to patch %s\n", TARGETS[i].path);
            return 1;
        }
        printf("PATCHED %s @0x%zx (0x%02x -> 0x%02x)\n", TARGETS[i].path, off, sb, pb);
    }
    return 0;
}

static int cmd_restore(const char *bkp_dir)
{
    for (int i = 0; i < 3; i++) {
        char bkp_path[512];
        snprintf(bkp_path, sizeof(bkp_path), "%s/%s", bkp_dir, TARGETS[i].bkp_name);
        if (access(bkp_path, F_OK) == 0) {
            mode_t mode = 0755;
            struct stat st;
            if (stat(bkp_path, &st) == 0) mode = st.st_mode & 07777;
            if (copy_file_exact(bkp_path, TARGETS[i].path, mode) != 0) {
                fprintf(stderr, "ERROR: failed to restore %s from %s\n", TARGETS[i].path, bkp_path);
                return 1;
            }
            unlink(bkp_path);
            printf("RESTORED %s from backup\n", TARGETS[i].path);
            continue;
        }
        /* 若无备份文件，仅当当前处于已打补丁状态且为已知常量时才回退 */
        size_t sz = 0, off = 0;
        mode_t mode = 0755;
        uint8_t sb = 0, pb = 0;
        int pstate = -1;
        uint8_t *buf = read_all(TARGETS[i].path, &sz, &mode);
        if (buf && TARGETS[i].finder(buf, sz, &off, &sb, &pb, &pstate) == 0 && pstate == 1) {
            free(buf);
            if (i == 1) {
                fprintf(stderr, "SKIP: %s already patched without backup (cannot auto-revert ExportProtocol)\n",
                        TARGETS[i].path);
            } else {
                if (write_atomic_byte(TARGETS[i].path, off, sb, mode) != 0) return 1;
                printf("REVERTED %s @0x%zx\n", TARGETS[i].path, off);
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
