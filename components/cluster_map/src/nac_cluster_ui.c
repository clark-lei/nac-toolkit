#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <linux/input.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include "cn_labels.h"

#define CFG_PATH "/opt/nac-cluster-map/config"
#define BAK_PATH "/opt/nac-cluster-map/config.bak"
#define FB_ORIG_PATH "/tmp/nacu06-ui-fb1.orig"

#define UI_W 1280
#define UI_H 600
#define FB_POS_X 320
#define FB_POS_Y 60

/* i.MX6 MXCFB overlay ioctls (from <linux/mxcfb.h> on NAC kernel) */
#define MXCFB_SET_GBL_ALPHA   _IOW('F', 0x21, int[2])       /* {enable, alpha 0..255} */
#define MXCFB_SET_OVERLAY_POS _IOWR('F', 0x24, uint16_t[2]) /* {x_pos, y_pos} */
#define RGB565(r, g, b) (uint16_t)((((r) & 0xF8) << 8) | (((g) & 0xFC) << 3) | (((b) & 0xF8) >> 3))

static const uint16_t C_BG       = RGB565(22, 27, 34);
static const uint16_t C_PANEL    = RGB565(33, 38, 45);
static const uint16_t C_HEADER   = RGB565(31, 111, 235);
static const uint16_t C_TAB_ON   = RGB565(56, 139, 253);
static const uint16_t C_TAB_OFF  = RGB565(48, 54, 61);
static const uint16_t C_BTN      = RGB565(48, 54, 61);
static const uint16_t C_BTN_HI   = RGB565(88, 166, 255);
static const uint16_t C_GREEN    = RGB565(35, 134, 54);
static const uint16_t C_AMBER    = RGB565(158, 106, 3);
static const uint16_t C_RED      = RGB565(218, 54, 51);
static const uint16_t C_TEXT     = RGB565(240, 246, 252);
static const uint16_t C_MUTED    = RGB565(139, 148, 158);
static const uint16_t C_BORDER   = RGB565(68, 76, 86);
static const uint16_t C_CANVAS   = RGB565(13, 17, 23);

/* Minimal 8x8 ASCII bitmap font (32..126) */
static const uint8_t FONT8X8[95][8] = {
    {0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00}, /* ' ' */
    {0x18,0x3C,0x3C,0x18,0x18,0x00,0x18,0x00}, /* '!' */
    {0x36,0x36,0x00,0x00,0x00,0x00,0x00,0x00}, /* '"' */
    {0x36,0x36,0x7F,0x36,0x7F,0x36,0x36,0x00}, /* '#' */
    {0x0C,0x3E,0x03,0x1E,0x30,0x1F,0x0C,0x00}, /* '$' */
    {0x00,0x63,0x33,0x18,0x0C,0x66,0x63,0x00}, /* '%' */
    {0x1C,0x36,0x1C,0x6E,0x3B,0x33,0x6E,0x00}, /* '&' */
    {0x06,0x06,0x03,0x00,0x00,0x00,0x00,0x00}, /* ''' */
    {0x18,0x0C,0x06,0x06,0x06,0x0C,0x18,0x00}, /* '(' */
    {0x06,0x0C,0x18,0x18,0x18,0x0C,0x06,0x00}, /* ')' */
    {0x00,0x66,0x3C,0xFF,0x3C,0x66,0x00,0x00}, /* '*' */
    {0x00,0x0C,0x0C,0x3F,0x0C,0x0C,0x00,0x00}, /* '+' */
    {0x00,0x00,0x00,0x00,0x00,0x0C,0x0C,0x06}, /* ',' */
    {0x00,0x00,0x00,0x3F,0x00,0x00,0x00,0x00}, /* '-' */
    {0x00,0x00,0x00,0x00,0x00,0x0C,0x0C,0x00}, /* '.' */
    {0x60,0x30,0x18,0x0C,0x06,0x03,0x01,0x00}, /* '/' */
    {0x3E,0x63,0x73,0x7B,0x6F,0x67,0x3E,0x00}, /* '0' */
    {0x0C,0x0E,0x0C,0x0C,0x0C,0x0C,0x3F,0x00}, /* '1' */
    {0x1E,0x33,0x30,0x1C,0x06,0x33,0x3F,0x00}, /* '2' */
    {0x1E,0x33,0x30,0x1C,0x30,0x33,0x1E,0x00}, /* '3' */
    {0x38,0x3C,0x36,0x33,0x7F,0x30,0x78,0x00}, /* '4' */
    {0x3F,0x03,0x1F,0x30,0x30,0x33,0x1E,0x00}, /* '5' */
    {0x1C,0x06,0x03,0x1F,0x33,0x33,0x1E,0x00}, /* '6' */
    {0x3F,0x33,0x30,0x18,0x0C,0x0C,0x0C,0x00}, /* '7' */
    {0x1E,0x33,0x33,0x1E,0x33,0x33,0x1E,0x00}, /* '8' */
    {0x1E,0x33,0x33,0x3E,0x30,0x18,0x0E,0x00}, /* '9' */
    {0x00,0x0C,0x0C,0x00,0x00,0x0C,0x0C,0x00}, /* ':' */
    {0x00,0x0C,0x0C,0x00,0x00,0x0C,0x0C,0x06}, /* ';' */
    {0x18,0x0C,0x06,0x03,0x06,0x0C,0x18,0x00}, /* '<' */
    {0x00,0x00,0x3F,0x00,0x00,0x3F,0x00,0x00}, /* '=' */
    {0x06,0x0C,0x18,0x30,0x18,0x0C,0x06,0x00}, /* '>' */
    {0x1E,0x33,0x30,0x18,0x0C,0x00,0x0C,0x00}, /* '?' */
    {0x3E,0x63,0x7B,0x7B,0x7B,0x03,0x1E,0x00}, /* '@' */
    {0x0C,0x1E,0x33,0x33,0x3F,0x33,0x33,0x00}, /* 'A' */
    {0x3F,0x66,0x66,0x3E,0x66,0x66,0x3F,0x00}, /* 'B' */
    {0x3C,0x66,0x03,0x03,0x03,0x66,0x3C,0x00}, /* 'C' */
    {0x1F,0x36,0x66,0x66,0x66,0x36,0x1F,0x00}, /* 'D' */
    {0x7F,0x46,0x16,0x1E,0x16,0x46,0x7F,0x00}, /* 'E' */
    {0x7F,0x46,0x16,0x1E,0x16,0x06,0x0F,0x00}, /* 'F' */
    {0x3C,0x66,0x03,0x03,0x73,0x66,0x7C,0x00}, /* 'G' */
    {0x33,0x33,0x33,0x3F,0x33,0x33,0x33,0x00}, /* 'H' */
    {0x1E,0x0C,0x0C,0x0C,0x0C,0x0C,0x1E,0x00}, /* 'I' */
    {0x78,0x30,0x30,0x30,0x33,0x33,0x1E,0x00}, /* 'J' */
    {0x67,0x66,0x36,0x1E,0x36,0x66,0x67,0x00}, /* 'K' */
    {0x0F,0x06,0x06,0x06,0x46,0x66,0x7F,0x00}, /* 'L' */
    {0x63,0x77,0x7F,0x7F,0x6B,0x63,0x63,0x00}, /* 'M' */
    {0x63,0x67,0x6F,0x7B,0x73,0x63,0x63,0x00}, /* 'N' */
    {0x1C,0x36,0x63,0x63,0x63,0x36,0x1C,0x00}, /* 'O' */
    {0x3F,0x66,0x66,0x3E,0x06,0x06,0x0F,0x00}, /* 'P' */
    {0x1E,0x33,0x33,0x33,0x3B,0x1E,0x38,0x00}, /* 'Q' */
    {0x3F,0x66,0x66,0x3E,0x36,0x66,0x67,0x00}, /* 'R' */
    {0x1E,0x33,0x07,0x0E,0x38,0x33,0x1E,0x00}, /* 'S' */
    {0x3F,0x2D,0x0C,0x0C,0x0C,0x0C,0x1E,0x00}, /* 'T' */
    {0x33,0x33,0x33,0x33,0x33,0x33,0x3F,0x00}, /* 'U' */
    {0x33,0x33,0x33,0x33,0x33,0x1E,0x0C,0x00}, /* 'V' */
    {0x63,0x63,0x63,0x6B,0x7F,0x77,0x63,0x00}, /* 'W' */
    {0x63,0x63,0x36,0x1C,0x1C,0x36,0x63,0x00}, /* 'X' */
    {0x33,0x33,0x33,0x1E,0x0C,0x0C,0x1E,0x00}, /* 'Y' */
    {0x7F,0x63,0x31,0x18,0x4C,0x66,0x7F,0x00}, /* 'Z' */
    {0x1E,0x06,0x06,0x06,0x06,0x06,0x1E,0x00}, /* '[' */
    {0x03,0x06,0x0C,0x18,0x30,0x60,0x40,0x00}, /* '\' */
    {0x1E,0x18,0x18,0x18,0x18,0x18,0x1E,0x00}, /* ']' */
    {0x08,0x1C,0x36,0x63,0x00,0x00,0x00,0x00}, /* '^' */
    {0x00,0x00,0x00,0x00,0x00,0x00,0x00,0xFF}, /* '_' */
    {0x0C,0x0C,0x18,0x00,0x00,0x00,0x00,0x00}, /* '`' */
    {0x00,0x00,0x1E,0x30,0x3E,0x33,0x6E,0x00}, /* 'a' */
    {0x07,0x06,0x06,0x3E,0x66,0x66,0x3B,0x00}, /* 'b' */
    {0x00,0x00,0x1E,0x33,0x03,0x33,0x1E,0x00}, /* 'c' */
    {0x38,0x30,0x30,0x3e,0x33,0x33,0x6E,0x00}, /* 'd' */
    {0x00,0x00,0x1E,0x33,0x3F,0x03,0x1E,0x00}, /* 'e' */
    {0x1C,0x36,0x06,0x0F,0x06,0x06,0x0F,0x00}, /* 'f' */
    {0x00,0x00,0x6E,0x33,0x33,0x3E,0x30,0x1F}, /* 'g' */
    {0x07,0x06,0x36,0x6E,0x66,0x66,0x67,0x00}, /* 'h' */
    {0x0C,0x00,0x0E,0x0C,0x0C,0x0C,0x1E,0x00}, /* 'i' */
    {0x30,0x00,0x30,0x30,0x30,0x33,0x33,0x1E}, /* 'j' */
    {0x07,0x06,0x66,0x36,0x1E,0x36,0x67,0x00}, /* 'k' */
    {0x0E,0x0C,0x0C,0x0C,0x0C,0x0C,0x1E,0x00}, /* 'l' */
    {0x00,0x00,0x33,0x7F,0x7F,0x6B,0x63,0x00}, /* 'm' */
    {0x00,0x00,0x1F,0x33,0x33,0x33,0x33,0x00}, /* 'n' */
    {0x00,0x00,0x1E,0x33,0x33,0x33,0x1E,0x00}, /* 'o' */
    {0x00,0x00,0x3B,0x66,0x66,0x3E,0x06,0x0F}, /* 'p' */
    {0x00,0x00,0x6E,0x33,0x33,0x3E,0x30,0x78}, /* 'q' */
    {0x00,0x00,0x3B,0x6E,0x66,0x06,0x0F,0x00}, /* 'r' */
    {0x00,0x00,0x3E,0x03,0x1E,0x30,0x1F,0x00}, /* 's' */
    {0x08,0x0C,0x3E,0x0C,0x0C,0x2C,0x18,0x00}, /* 't' */
    {0x00,0x00,0x33,0x33,0x33,0x33,0x6E,0x00}, /* 'u' */
    {0x00,0x00,0x33,0x33,0x33,0x1E,0x0C,0x00}, /* 'v' */
    {0x00,0x00,0x63,0x6B,0x7F,0x7F,0x36,0x00}, /* 'w' */
    {0x00,0x00,0x63,0x36,0x1C,0x36,0x63,0x00}, /* 'x' */
    {0x00,0x00,0x33,0x33,0x33,0x3E,0x30,0x1F}, /* 'y' */
    {0x00,0x00,0x3F,0x19,0x0C,0x26,0x3F,0x00}, /* 'z' */
    {0x38,0x0C,0x0C,0x07,0x0C,0x0C,0x38,0x00}, /* '{' */
    {0x18,0x18,0x18,0x00,0x18,0x18,0x18,0x00}, /* '|' */
    {0x07,0x0C,0x0C,0x38,0x0C,0x0C,0x07,0x00}, /* '}' */
    {0x6E,0x3B,0x00,0x00,0x00,0x00,0x00,0x00}, /* '~' */
};

typedef struct {
    int x, y, w, h;
} Rect;

typedef struct {
    Rect boxes[4]; /* 0: SRC_FULL, 1: CARPLAY_PICTURE, 2: SRC_WINDOW, 3: SRC_POPUP */
    int enabled;
    int card_mode; /* 0: long, 1: short */
    int full_height;
    int popup_enabled;
    int carplay_w;
    int carplay_h;
    int carplay_scale;
    int carplay_pw;
    int carplay_ph;
    int orig_enabled;
    int orig_w;
    int orig_h;
    int orig_scale;
    int orig_pw;
    int orig_ph;
    Rect orig_pic;
} ClusterCfg;

/* Tab 0..5 对应配置项：
 *   0: 基础配置（投屏开关、卡片模式）, 1: CARPLAY_PW/PH（物理尺寸）,
 *   2: SRC_FULL, 3: CARPLAY_PICTURE, 4: SRC_WINDOW, 5: FULL_HEIGHT
 * 注：L_TAB_FONT_SCALE / L_TAB_IMG_SCALE 为 cn_labels.h 中保留的旧贴图符号名。 */
static const CnLabel *TAB_LABELS[6] = {
    &L_TAB_BASIC, &L_TAB_FONT_SCALE, &L_TAB_IMG_SCALE, &L_TAB_POS, &L_TAB_WIN, &L_TAB_H
};
static uint16_t backbuf[UI_W * UI_H];
static volatile sig_atomic_t stop_req = 0;
static void on_sig(int sig) { (void)sig; stop_req = 1; }

static uint64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)ts.tv_nsec / 1000000ULL;
}

static void fill_rect(int x, int y, int w, int h, uint16_t c) {
    if (x < 0) { w += x; x = 0; }
    if (y < 0) { h += y; y = 0; }
    if (x + w > UI_W) w = UI_W - x;
    if (y + h > UI_H) h = UI_H - y;
    for (int j = 0; j < h; j++) {
        uint16_t *row = &backbuf[(y + j) * UI_W + x];
        for (int i = 0; i < w; i++) row[i] = c;
    }
}

static void draw_border(int x, int y, int w, int h, int t, uint16_t c) {
    fill_rect(x, y, w, t, c);
    fill_rect(x, y + h - t, w, t, c);
    fill_rect(x, y, t, h, c);
    fill_rect(x + w - t, y, t, h, c);
}

static void draw_text(int x, int y, const char *s, int scale, uint16_t c) {
    while (*s) {
        unsigned char ch = (unsigned char)*s++;
        if (ch >= 32 && ch <= 126) {
            const uint8_t *g = FONT8X8[ch - 32];
            for (int r = 0; r < 8; r++) {
                uint8_t bits = g[r];
                for (int col = 0; col < 8; col++) {
                    if (bits & (1 << col)) {
                        fill_rect(x + col * scale, y + r * scale, scale, scale, c);
                    }
                }
            }
        }
        x += 8 * scale;
    }
}

static void draw_cn(int x, int y, const CnLabel *lbl, uint16_t fg) {
    uint8_t fr = (uint8_t)((fg >> 11) << 3);
    uint8_t fg_c = (uint8_t)(((fg >> 5) & 0x3F) << 2);
    uint8_t fb = (uint8_t)((fg & 0x1F) << 3);
    for (int r = 0; r < lbl->h; r++) {
        int dy = y + r;
        if (dy < 0 || dy >= UI_H) continue;
        for (int c = 0; c < lbl->w; c++) {
            int dx = x + c;
            if (dx < 0 || dx >= UI_W) continue;
            uint8_t a = lbl->alpha[r * lbl->w + c];
            if (a == 0) continue;
            if (a == 255) {
                backbuf[dy * UI_W + dx] = fg;
            } else {
                uint16_t bg = backbuf[dy * UI_W + dx];
                uint8_t br = (uint8_t)((bg >> 11) << 3);
                uint8_t bg_c = (uint8_t)(((bg >> 5) & 0x3F) << 2);
                uint8_t bb = (uint8_t)((bg & 0x1F) << 3);
                uint8_t nr = (uint8_t)((fr * a + br * (255 - a)) / 255);
                uint8_t ng = (uint8_t)((fg_c * a + bg_c * (255 - a)) / 255);
                uint8_t nb = (uint8_t)((fb * a + bb * (255 - a)) / 255);
                backbuf[dy * UI_W + dx] = RGB565(nr, ng, nb);
            }
        }
    }
}

static void draw_cn_btn(int x, int y, int w, int h, const CnLabel *lbl, uint16_t bg) {
    fill_rect(x, y, w, h, bg);
    draw_border(x, y, w, h, 1, C_BORDER);
    draw_cn(x + (w - lbl->w) / 2, y + (h - lbl->h) / 2, lbl, C_TEXT);
}

static void draw_btn(int x, int y, int w, int h, const char *label, uint16_t bg, int scale) {
    fill_rect(x, y, w, h, bg);
    draw_border(x, y, w, h, 1, C_BORDER);
    int tw = (int)strlen(label) * 8 * scale;
    int th = 8 * scale;
    draw_text(x + (w - tw) / 2, y + (h - th) / 2, label, scale, C_TEXT);
}

static void draw_toggle_switch(int x, int y, int w, int h, int on) {
    uint16_t track = on ? C_GREEN : RGB565(72, 78, 88);
    uint16_t rim = on ? RGB565(100, 220, 130) : C_BORDER;
    fill_rect(x, y, w, h, track);
    draw_border(x, y, w, h, 2, rim);

    int pad = 6;
    int kw = w / 2 - pad * 2;
    int kh = h - pad * 2;
    int ky = y + pad;
    int kx = on ? (x + w - pad - kw) : (x + pad);
    uint16_t knob = on ? RGB565(240, 246, 252) : RGB565(192, 200, 210);
    fill_rect(kx, ky, kw, kh, knob);
    draw_border(kx, ky, kw, kh, 1, C_BORDER);

    int gx = kx + kw / 2 - 8;
    int gy = ky + (kh - 22) / 2;
    for (int i = 0; i < 3; i++) {
        fill_rect(gx + i * 7, gy, 2, 22, RGB565(145, 155, 165));
    }

    const char *lbl = on ? "ON" : "OFF";
    int scale = 3;
    int tw = (int)strlen(lbl) * 8 * scale;
    int th = 8 * scale;
    int half_x = on ? x : (x + w / 2);
    draw_text(half_x + (w / 2 - tw) / 2, y + (h - th) / 2, lbl, scale, C_TEXT);
}

static void cfg_defaults(ClusterCfg *c) {
    c->boxes[0] = (Rect){0, 0, 800, 330};
    c->boxes[1] = (Rect){113, 212, 340, 123};
    c->boxes[2] = (Rect){120, 80, 560, 342};
    c->boxes[3] = (Rect){184, 62, 432, 354};
    c->enabled = 1;
    c->card_mode = 0;
    c->full_height = 354;
    c->popup_enabled = 1;
    c->carplay_w = 800;
    c->carplay_h = 480;
    c->carplay_scale = 0;
    c->carplay_pw = 640;
    c->carplay_ph = 384;
    c->orig_enabled = 1;
    c->orig_w = 800;
    c->orig_h = 480;
    c->orig_scale = 0;
    c->orig_pw = 640;
    c->orig_ph = 384;
    c->orig_pic = c->boxes[1];
}

static int parse_cfg(const char *path, ClusterCfg *c) {
    cfg_defaults(c);
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    char line[512];
    while (fgets(line, sizeof(line), f)) {
        if (line[0] == '#' || line[0] == '\n') continue;
        int a, b, d, e;
        if (sscanf(line, "CLUSTER_MAP_ENABLED=%d", &a) == 1) c->enabled = (a != 0);
        else if (strncmp(line, "CARD_MODE=short", 15) == 0) c->card_mode = 1;
        else if (strncmp(line, "CARD_MODE=long", 14) == 0) c->card_mode = 0;
        else if (sscanf(line, "CARPLAY_W=%d", &a) == 1) c->carplay_w = a;
        else if (sscanf(line, "CARPLAY_H=%d", &a) == 1) c->carplay_h = a;
        else if (sscanf(line, "CARPLAY_SCALE=%d", &a) == 1) c->carplay_scale = a;
        else if (sscanf(line, "CARPLAY_PW=%d", &a) == 1) c->carplay_pw = a;
        else if (sscanf(line, "CARPLAY_PH=%d", &a) == 1) c->carplay_ph = a;
        else if (sscanf(line, "FULL_HEIGHT=%d", &a) == 1) c->full_height = a;
        else if (sscanf(line, "SRC_FULL=%d,%d,%d,%d", &a, &b, &d, &e) == 4) c->boxes[0] = (Rect){a, b, d, e};
        else if (sscanf(line, "SRC_WINDOW=%d,%d,%d,%d", &a, &b, &d, &e) == 4) c->boxes[2] = (Rect){a, b, d, e};
        else if (sscanf(line, "CARPLAY_PICTURE=\"sx=%d sy=%d sw=%d sh=%d\"", &a, &b, &d, &e) == 4) c->boxes[1] = (Rect){a, b, d, e};
        else if (strncmp(line, "EXTRA=", 6) == 0) {
            c->popup_enabled = (strstr(line, "--popup") != NULL) ? 1 : 0;
            const char *p = strstr(line, "--src-popup ");
            if (p && sscanf(p + 12, "%d,%d,%d,%d", &a, &b, &d, &e) == 4) c->boxes[3] = (Rect){a, b, d, e};
        }
    }
    fclose(f);
    c->orig_enabled = c->enabled;
    c->orig_w = c->carplay_w;
    c->orig_h = c->carplay_h;
    c->orig_scale = c->carplay_scale;
    c->orig_pw = c->carplay_pw;
    c->orig_ph = c->carplay_ph;
    c->orig_pic = c->boxes[1];
    return 0;
}

static void write_extra_line(const char *orig_line, const ClusterCfg *c, FILE *out) {
    char buf[512];
    snprintf(buf, sizeof(buf), "%s", orig_line + 6);
    size_t len = strlen(buf);
    while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r' || buf[len - 1] == ' ' || buf[len - 1] == '\t')) {
        buf[--len] = '\0';
    }
    char *val = buf;
    if (len >= 2 && ((val[0] == '"' && val[len - 1] == '"') || (val[0] == '\'' && val[len - 1] == '\''))) {
        val[len - 1] = '\0';
        val++;
    }
    char kept[512];
    kept[0] = '\0';
    size_t klen = 0;
    char *p = val;
    while (*p) {
        while (*p == ' ' || *p == '\t') p++;
        if (!*p) break;
        char *tok = p;
        while (*p && *p != ' ' && *p != '\t') p++;
        if (*p) *p++ = '\0';
        if (strcmp(tok, "--popup") == 0) continue;
        if (strcmp(tok, "--src-popup") == 0) {
            while (*p == ' ' || *p == '\t') p++;
            while (*p && *p != ' ' && *p != '\t') p++;
            if (*p) *p++ = '\0';
            continue;
        }
        if (strncmp(tok, "--src-popup=", 12) == 0) continue;
        size_t tlen = strlen(tok);
        if (klen + tlen + 2 < sizeof(kept)) {
            if (klen > 0) kept[klen++] = ' ';
            memcpy(kept + klen, tok, tlen);
            klen += tlen;
            kept[klen] = '\0';
        }
    }
    fprintf(out, "EXTRA=\"%s%s%s--src-popup %d,%d,%d,%d\"\n",
            kept,
            (klen > 0) ? " " : "",
            c->popup_enabled ? "--popup " : "",
            c->boxes[3].x, c->boxes[3].y, c->boxes[3].w, c->boxes[3].h);
}

static int write_cfg(const ClusterCfg *c) {
    FILE *in = fopen(CFG_PATH, "r");
    if (!in) return -1;
    FILE *out = fopen(CFG_PATH ".tmp", "w");
    if (!out) { fclose(in); return -1; }
    char line[512];
    int wrote_enabled = 0;
    int wrote_card_mode = 0;
    while (fgets(line, sizeof(line), in)) {
        if (strncmp(line, "CLUSTER_MAP_ENABLED=", 20) == 0) {
            fprintf(out, "CLUSTER_MAP_ENABLED=%d\n", c->enabled ? 1 : 0);
            wrote_enabled = 1;
        }
        else if (strncmp(line, "CARD_MODE=", 10) == 0) {
            fprintf(out, "CARD_MODE=%s\n", c->card_mode ? "short" : "long");
            wrote_card_mode = 1;
        }
        else if (strncmp(line, "CARPLAY_W=", 10) == 0) fprintf(out, "CARPLAY_W=%d\n", c->carplay_w);
        else if (strncmp(line, "CARPLAY_H=", 10) == 0) fprintf(out, "CARPLAY_H=%d\n", c->carplay_h);
        else if (strncmp(line, "CARPLAY_SCALE=", 14) == 0) fprintf(out, "CARPLAY_SCALE=%d\n", c->carplay_scale);
        else if (strncmp(line, "CARPLAY_PW=", 11) == 0) fprintf(out, "CARPLAY_PW=%d\n", c->carplay_pw);
        else if (strncmp(line, "CARPLAY_PH=", 11) == 0) fprintf(out, "CARPLAY_PH=%d\n", c->carplay_ph);
        else if (strncmp(line, "FULL_HEIGHT=", 12) == 0) fprintf(out, "FULL_HEIGHT=%d\n", c->full_height);
        else if (strncmp(line, "SRC_FULL=", 9) == 0) fprintf(out, "SRC_FULL=%d,%d,%d,%d\n", c->boxes[0].x, c->boxes[0].y, c->boxes[0].w, c->boxes[0].h);
        else if (strncmp(line, "SRC_WINDOW=", 11) == 0) fprintf(out, "SRC_WINDOW=%d,%d,%d,%d\n", c->boxes[2].x, c->boxes[2].y, c->boxes[2].w, c->boxes[2].h);
        else if (strncmp(line, "CARPLAY_PICTURE=", 16) == 0) fprintf(out, "CARPLAY_PICTURE=\"sx=%d sy=%d sw=%d sh=%d\"\n", c->boxes[1].x, c->boxes[1].y, c->boxes[1].w, c->boxes[1].h);
        else if (strncmp(line, "EXTRA=", 6) == 0) write_extra_line(line, c, out);
        else fputs(line, out);
    }
    if (!wrote_enabled) fprintf(out, "CLUSTER_MAP_ENABLED=%d\n", c->enabled ? 1 : 0);
    if (!wrote_card_mode) fprintf(out, "CARD_MODE=%s\n", c->card_mode ? "short" : "long");
    fclose(in);
    fflush(out);
    fsync(fileno(out));
    fclose(out);
    return rename(CFG_PATH ".tmp", CFG_PATH);
}

static void clamp_rect(int tab, ClusterCfg *c) {
    if (tab == 5) {
        if (c->carplay_pw < 100) c->carplay_pw = 100;
        if (c->carplay_pw > 1000) c->carplay_pw = 1000;
        if (c->carplay_ph < 60) c->carplay_ph = 60;
        if (c->carplay_ph > 600) c->carplay_ph = 600;
        return;
    }
    if (tab == 4) {
        if (c->full_height < 16) c->full_height = 16;
        if (c->full_height > 480) c->full_height = 480;
        c->full_height &= ~1;
        return;
    }
    Rect *r = &c->boxes[tab];
    int max_w = (tab == 1) ? c->carplay_w : 800;
    int max_h = (tab == 1) ? c->carplay_h : 480;
    int min_wh = (tab == 1) ? 1 : 16;
    if (r->x < 0) r->x = 0;
    if (r->y < 0) r->y = 0;
    if (r->w < min_wh) r->w = min_wh;
    if (r->h < min_wh) r->h = min_wh;
    if (tab != 1) {
        r->x &= ~7;
        r->w = (r->w + 7) & ~7;
        if (r->w < 16) r->w = 16;
        r->y &= ~1;
        r->h &= ~1;
        if (r->h < 16) r->h = 16;
    }
    if (r->x + r->w > max_w) {
        if (r->w > max_w) { r->x = 0; r->w = max_w; }
        else r->x = max_w - r->w;
        if (tab != 1) r->x &= ~7;
    }
    if (r->y + r->h > max_h) {
        if (r->h > max_h) { r->y = 0; r->h = max_h; }
        else r->y = max_h - r->h;
        if (tab != 1) r->y &= ~1;
    }
}

static void render_ui(uint8_t *fb_mem, uint32_t stride, const ClusterCfg *c, int tab, int fast_step, const CnLabel *status) {
    fill_rect(0, 0, UI_W, UI_H, C_BG);
    fill_rect(0, 0, UI_W, 64, C_HEADER);
    draw_cn(20, (64 - L_TITLE.h) / 2, &L_TITLE, C_TEXT);

    /* 6 Tabs */
    for (int i = 0; i < 6; i++) {
        draw_cn_btn(16 + i * 210, 76, 198, 56, TAB_LABELS[i], (i == tab) ? C_TAB_ON : C_TAB_OFF);
    }

    /* Left Panel: Preview + Info */
    fill_rect(16, 146, 456, 350, C_PANEL);
    draw_border(16, 146, 456, 350, 1, C_BORDER);
    int cw = 424, ch = 238;
    int cx = 32, cy = 160;
    fill_rect(cx, cy, cw, ch, C_CANVAS);
    draw_border(cx, cy, cw, ch, 1, C_BORDER);

    int bidx = (tab >= 2 && tab <= 4) ? (tab - 2) : -1;
    int max_w = (bidx == 1) ? c->carplay_w : 800;
    int max_h = (bidx == 1) ? c->carplay_h : 480;
    if (tab == 0) {
        draw_cn(cx + 28, cy + 32, c->enabled ? &L_MASTER_ON : &L_MASTER_OFF, c->enabled ? RGB565(120, 255, 160) : RGB565(255, 140, 140));
        draw_cn(cx + 28, cy + 88, c->card_mode ? &L_CARD_SHORT : &L_CARD_LONG, C_BTN_HI);
        draw_cn(cx + 28, cy + 150, &L_TIP_LONG, C_MUTED);
        draw_cn(cx + 28, cy + 186, &L_TIP_SHORT, C_MUTED);
    } else if (tab == 1) {
        char pw_s[40], ph_s[40];
        snprintf(pw_s, sizeof(pw_s), "PW: %d mm", c->carplay_pw);
        snprintf(ph_s, sizeof(ph_s), "PH: %d mm", c->carplay_ph);
        draw_text(cx + 36, cy + 54, pw_s, 3, C_BTN_HI);
        draw_text(cx + 36, cy + 124, ph_s, 3, C_BTN_HI);
        draw_cn(28, 408, &L_SCALE_TIP1, C_TEXT);
    } else if (tab == 5) {
        int py = c->full_height * ch / 480;
        fill_rect(cx, cy, cw, py, RGB565(31, 111, 235));
    } else {
        Rect r = c->boxes[bidx];
        int vx = (bidx == 1) ? r.x : (max_w - r.x - r.w);
        int vy = (bidx == 1) ? r.y : (max_h - r.y - r.h);
        int rx = cx + vx * cw / max_w;
        int ry = cy + vy * ch / max_h;
        int rw = r.w * cw / max_w;
        int rh = r.h * ch / max_h;
        if (rw < 4) rw = 4;
        if (rh < 4) rh = 4;
        draw_border(rx, ry, rw, rh, 3, C_BTN_HI);
    }

    char info[64];
    if (tab == 0 || tab == 1) {
        /* info already drawn inside tab == 0 / tab == 1 above */
    } else if (tab == 5) {
        draw_cn(32, 412, &L_FULL_H_LBL, C_TEXT);
        snprintf(info, sizeof(info), "%d", c->full_height);
        draw_text(32 + L_FULL_H_LBL.w + 10, 416, info, 3, C_TEXT);
    } else {
        Rect r = c->boxes[bidx];
        snprintf(info, sizeof(info), "X:%-4d Y:%-4d", r.x, r.y);
        draw_text(32, 408, info, 2, C_TEXT);
        snprintf(info, sizeof(info), "W:%-4d H:%-4d", r.w, r.h);
        draw_text(250, 408, info, 2, C_TEXT);
    }

    {
        char mlabel[32];
        draw_cn(28, 450, &L_RES_INFO, C_MUTED);
        snprintf(mlabel, sizeof(mlabel), "%dx%d", c->carplay_w, c->carplay_h);
        draw_text(28 + L_RES_INFO.w + 8, 454, mlabel, 2, C_MUTED);
    }

    /* Right Panel: Controls */
    fill_rect(488, 146, 776, 350, C_PANEL);
    draw_border(488, 146, 776, 350, 1, C_BORDER);
    (void)fast_step;
    if (tab == 0) {
        fill_rect(512, 166, 728, 114, RGB565(40, 46, 54));
        draw_border(512, 166, 728, 114, 1, C_BORDER);
        draw_cn(536, 182, &L_HDR_CLUSTER_SW, C_TEXT);
        draw_cn(536, 226, c->enabled ? &L_MASTER_ON : &L_MASTER_OFF,
                c->enabled ? RGB565(120, 255, 160) : RGB565(255, 140, 140));
        draw_toggle_switch(964, 184, 252, 78, c->enabled);

        draw_cn(520, 308, &L_HDR_CARD_MODE, C_MUTED);
        draw_cn_btn(520, 352, 344, 88, &L_MODE_LONG, (c->card_mode == 0) ? C_TAB_ON : C_BTN);
        draw_cn_btn(888, 352, 344, 88, &L_MODE_SHORT, (c->card_mode == 1) ? C_AMBER : C_BTN);
    } else if (tab == 1) {
        int is_max = (c->carplay_pw == 155 && c->carplay_ph == 93);
        int is_mid = (c->carplay_pw == 310 && c->carplay_ph == 186);
        int is_min = (c->carplay_pw == 640 && c->carplay_ph == 384);
        draw_cn_btn(520, 160, 226, 58, &L_PW_MAX, is_max ? C_TAB_ON : C_BTN);
        draw_cn_btn(763, 160, 226, 58, &L_PW_MID, is_mid ? C_TAB_ON : C_BTN);
        draw_cn_btn(1006, 160, 226, 58, &L_PW_MIN, is_min ? C_TAB_ON : C_BTN);
        draw_cn(520, 232, &L_PW_PH_HDR, C_MUTED);
        draw_cn_btn(520, 266, 348, 76, &L_RATIO_MINUS, C_TAB_ON);
        draw_cn_btn(884, 266, 348, 76, &L_RATIO_PLUS, C_TAB_ON);
        draw_cn_btn(520, 360, 166, 92, &L_PW_MINUS, C_BTN);
        draw_cn_btn(702, 360, 166, 92, &L_PW_PLUS, C_BTN);
        draw_cn_btn(884, 360, 166, 92, &L_PH_MINUS, C_BTN);
        draw_cn_btn(1066, 360, 166, 92, &L_PH_PLUS, C_BTN);
    } else if (tab == 5) {
        draw_cn(520, 174, &L_HEIGHT, C_TEXT);
        draw_cn_btn(540, 232, 320, 96, &L_H_PLUS, C_BTN);
        draw_cn_btn(884, 232, 320, 96, &L_H_MINUS, C_BTN);
        draw_cn(520, 368, &L_RANGE, C_MUTED);
    } else if (bidx == 0) {
        Rect r0 = c->boxes[0];
        int is_l = (r0.x == 120 && r0.y == 40 && r0.w == 560 && r0.h == 240);
        int is_m = (r0.x == 0 && r0.y == 0 && r0.w == 800 && r0.h == 330);
        int is_s = (r0.x == 0 && r0.y == 0 && r0.w == 800 && r0.h == 480);
        draw_cn_btn(520, 160, 226, 56, &L_PRESET_L, is_l ? C_TAB_ON : C_BTN);
        draw_cn_btn(763, 160, 226, 56, &L_PRESET_M, is_m ? C_TAB_ON : C_BTN);
        draw_cn_btn(1006, 160, 226, 56, &L_PRESET_S, is_s ? C_TAB_ON : C_BTN);

        draw_cn(520, 228, &L_MOVE_HDR, C_MUTED);
        draw_cn_btn(520, 260, 166, 80, &L_UP, C_BTN);
        draw_cn_btn(702, 260, 166, 80, &L_DOWN, C_BTN);
        draw_cn_btn(884, 260, 166, 80, &L_LEFT, C_BTN);
        draw_cn_btn(1066, 260, 166, 80, &L_RIGHT, C_BTN);

        draw_cn(520, 352, &L_SIZE_HDR, C_MUTED);
        draw_cn_btn(520, 384, 166, 86, &L_W_MINUS, C_BTN);
        draw_cn_btn(702, 384, 166, 86, &L_W_PLUS, C_BTN);
        draw_cn_btn(884, 384, 166, 86, &L_H_MINUS, C_BTN);
        draw_cn_btn(1066, 384, 166, 86, &L_H_PLUS, C_BTN);
    } else {
        /* Left half: D-pad (x=504..892) */
        draw_cn(648, 158, &L_MOVE_HDR, C_MUTED);
        draw_cn_btn(638, 198, 120, 82, &L_UP, C_BTN);
        draw_cn_btn(510, 290, 120, 82, &L_LEFT, C_BTN);
        draw_cn_btn(766, 290, 120, 82, &L_RIGHT, C_BTN);
        draw_cn_btn(638, 382, 120, 82, &L_DOWN, C_BTN);

        /* Right half: Size controls (x=916..1248) */
        draw_cn(1036, 158, &L_SIZE_HDR, C_MUTED);
        draw_cn_btn(920, 212, 154, 108, &L_W_MINUS, C_BTN);
        draw_cn_btn(1088, 212, 154, 108, &L_W_PLUS, C_BTN);
        draw_cn_btn(920, 338, 154, 108, &L_H_MINUS, C_BTN);
        draw_cn_btn(1088, 338, 154, 108, &L_H_PLUS, C_BTN);
    }

    /* Bottom Action Bar */
    draw_cn_btn(16, 512, 456, 72, &L_APPLY, C_GREEN);
    draw_cn_btn(488, 512, 380, 72, &L_RESET, C_AMBER);
    draw_cn_btn(884, 512, 380, 72, &L_EXIT, C_RED);

    if (status) {
        draw_cn(UI_W - status->w - 24, (64 - status->h) / 2, status, C_TEXT);
    }

    draw_border(0, 0, UI_W, UI_H, 2, C_BTN_HI);

    for (int y = 0; y < UI_H; y++) {
        memcpy(fb_mem + y * stride, &backbuf[y * UI_W], UI_W * 2);
    }
}

static int in_rect(int x, int y, int rx, int ry, int rw, int rh) {
    return x >= rx && x < rx + rw && y >= ry && y < ry + rh;
}

static int restore_fb1_state(const struct fb_var_screeninfo *orig_opt) {
    int fb = open("/dev/fb1", O_RDWR);
    if (fb < 0) return -1;
    struct fb_var_screeninfo orig;
    const struct fb_var_screeninfo *to_restore = orig_opt;
    if (!to_restore) {
        int fd_orig = open(FB_ORIG_PATH, O_RDONLY);
        if (fd_orig >= 0) {
            if (read(fd_orig, &orig, sizeof(orig)) == (ssize_t)sizeof(orig)) {
                to_restore = &orig;
            }
            close(fd_orig);
        }
    }
    uint16_t pos[2] = {0, 0};
    ioctl(fb, MXCFB_SET_OVERLAY_POS, pos);
    int ga[2] = {0, 0};
    ioctl(fb, MXCFB_SET_GBL_ALPHA, ga);
    ioctl(fb, FBIOBLANK, FB_BLANK_POWERDOWN);
    if (to_restore) {
        ioctl(fb, FBIOPUT_VSCREENINFO, to_restore);
    }
    close(fb);
    unlink(FB_ORIG_PATH);
    return 0;
}

static const CnLabel *apply_cfg_now(uint8_t *fb_mem, uint32_t stride,
                                    ClusterCfg *c, int tab, int fast_step, int *wrote_ok) {
    render_ui(fb_mem, stride, c, tab, fast_step, &L_APPLYING);
    if (write_cfg(c) != 0) {
        if (wrote_ok) *wrote_ok = 0;
        return &L_WRITE_ERR;
    }
    if (wrote_ok) *wrote_ok = 1;
    int pic_changed = (c->boxes[1].x != c->orig_pic.x || c->boxes[1].y != c->orig_pic.y ||
                       c->boxes[1].w != c->orig_pic.w || c->boxes[1].h != c->orig_pic.h);
    int need_dipo = (c->enabled != c->orig_enabled || pic_changed ||
                     c->carplay_w != c->orig_w || c->carplay_h != c->orig_h ||
                     c->carplay_scale != c->orig_scale || c->carplay_pw != c->orig_pw ||
                     c->carplay_ph != c->orig_ph);
    int rc = need_dipo
        ? system("systemctl stop ovip-sys-conn-carplayapplication.service >/dev/null 2>&1; systemctl restart nac-cluster-cpdec.service nac-cluster-map.service oip-pi-dipo.service >/dev/null 2>&1; sleep 1; systemctl start ovip-sys-conn-carplayapplication.service >/dev/null 2>&1")
        : system("systemctl restart nac-cluster-map.service >/dev/null 2>&1");
    if (rc == 0) {
        c->orig_enabled = c->enabled;
        c->orig_w = c->carplay_w; c->orig_h = c->carplay_h; c->orig_scale = c->carplay_scale;
        c->orig_pw = c->carplay_pw; c->orig_ph = c->carplay_ph; c->orig_pic = c->boxes[1];
        return &L_APPLIED;
    }
    return &L_SVC_ERR;
}

static void drain_touch(int touch_fd, int *tid, int *cnt, uint64_t *last_click_ms) {
    struct input_event ev;
    while (read(touch_fd, &ev, sizeof(ev)) == sizeof(ev)) {}
    for (int i = 0; i < 10; i++) tid[i] = -1;
    *cnt = 0;
    *last_click_ms = now_ms();
}

static void run_ui(int touch_fd) {
    int fb = open("/dev/fb1", O_RDWR);
    if (fb < 0) return;
    struct fb_var_screeninfo orig, var;
    int got_saved_orig = 0;
    int fd_orig = open(FB_ORIG_PATH, O_RDONLY);
    if (fd_orig >= 0) {
        if (read(fd_orig, &orig, sizeof(orig)) == (ssize_t)sizeof(orig)) got_saved_orig = 1;
        close(fd_orig);
    }
    if (!got_saved_orig) {
        if (ioctl(fb, FBIOGET_VSCREENINFO, &orig) < 0) { close(fb); return; }
        int fd_save = open(FB_ORIG_PATH, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (fd_save >= 0) {
            ssize_t wr = write(fd_save, &orig, sizeof(orig));
            (void)wr;
            close(fd_save);
        }
    }
    var = orig;
    var.xres = UI_W; var.yres = UI_H;
    var.xres_virtual = UI_W; var.yres_virtual = UI_H;
    var.bits_per_pixel = 16; var.nonstd = 0; var.activate = FB_ACTIVATE_NOW;
    if (ioctl(fb, FBIOPUT_VSCREENINFO, &var) < 0) { close(fb); return; }

    struct fb_fix_screeninfo fix;
    ioctl(fb, FBIOGET_FSCREENINFO, &fix);
    uint16_t pos[2] = {FB_POS_X, FB_POS_Y};
    ioctl(fb, MXCFB_SET_OVERLAY_POS, pos);
    int ga[2] = {1, 242};
    ioctl(fb, MXCFB_SET_GBL_ALPHA, ga);
    ioctl(fb, FBIOBLANK, FB_BLANK_UNBLANK);

    uint8_t *fb_mem = mmap(NULL, fix.line_length * UI_H, PROT_READ | PROT_WRITE, MAP_SHARED, fb, 0);
    if (fb_mem == MAP_FAILED) {
        close(fb);
        restore_fb1_state(&orig);
        return;
    }

    int abs_max_x = 800, abs_max_y = 800;
    struct input_absinfo ai;
    if (ioctl(touch_fd, EVIOCGABS(ABS_MT_POSITION_X), &ai) == 0 && ai.maximum > 0) abs_max_x = ai.maximum;
    if (ioctl(touch_fd, EVIOCGABS(ABS_MT_POSITION_Y), &ai) == 0 && ai.maximum > 0) abs_max_y = ai.maximum;

    ioctl(touch_fd, EVIOCGRAB, 1);

    ClusterCfg cfg;
    const CnLabel *status = NULL;
    if (parse_cfg(CFG_PATH, &cfg) < 0) status = &L_NO_CFG;
    int tab = 0, fast_step = 0;
    render_ui(fb_mem, fix.line_length, &cfg, tab, fast_step, status);

    int slot = 0, tid[10], sx[10], sy[10];
    for (int i = 0; i < 10; i++) { tid[i] = -1; sx[i] = 0; sy[i] = 0; }
    int prev_cnt = 0, gesture_max = 0, running = 1;
    uint64_t last_click_ms = 0, gesture_start = 0, last_tap2_end = 0;

    while (running && !stop_req) {
        struct input_event ev;
        ssize_t n = read(touch_fd, &ev, sizeof(ev));
        if (n != sizeof(ev)) { usleep(10000); continue; }
        if (ev.type == EV_ABS) {
            if (ev.code == ABS_MT_SLOT && ev.value >= 0 && ev.value < 10) slot = ev.value;
            else if (ev.code == ABS_MT_TRACKING_ID) tid[slot] = ev.value;
            else if (ev.code == ABS_MT_POSITION_X) sx[slot] = ev.value;
            else if (ev.code == ABS_MT_POSITION_Y) sy[slot] = ev.value;
        } else if (ev.type == EV_KEY && ev.code == BTN_TOUCH && ev.value == 0) {
            for (int i = 0; i < 10; i++) tid[i] = -1;
        } else if (ev.type == EV_SYN && ev.code == SYN_DROPPED) {
            for (int i = 0; i < 10; i++) tid[i] = -1;
            prev_cnt = 0;
        } else if (ev.type == EV_SYN && ev.code == SYN_REPORT) {
            int cnt = 0, first_slot = -1;
            for (int i = 0; i < 10; i++) {
                if (tid[i] >= 0) {
                    if (first_slot < 0) first_slot = i;
                    cnt++;
                }
            }
            uint64_t t = now_ms();
            if (prev_cnt == 0 && cnt > 0) {
                gesture_start = t;
                gesture_max = cnt;
            } else if (cnt > 0 && cnt > gesture_max) {
                gesture_max = cnt;
            } else if (prev_cnt > 0 && cnt == 0) {
                uint64_t dur = t - gesture_start;
                if (gesture_max == 2 && dur <= 450) {
                    if (last_tap2_end != 0 && (t - last_tap2_end) <= 600) {
                        running = 0;
                        break;
                    }
                    last_tap2_end = t;
                } else if (gesture_max != 2) {
                    last_tap2_end = 0;
                }
            }
            if (prev_cnt == 0 && cnt == 1 && first_slot >= 0 && (t - last_click_ms) >= 160) {
                last_click_ms = t;
                int lx = sx[first_slot] * 1920 / abs_max_x - FB_POS_X;
                int ly = sy[first_slot] * 720 / abs_max_y - FB_POS_Y;
                printf("UI TAP lx=%d ly=%d\n", lx, ly);
                fflush(stdout);
                status = NULL;
                /* Tabs (6) */
                for (int i = 0; i < 6; i++) {
                    if (in_rect(lx, ly, 16 + i * 210, 76, 198, 56)) tab = i;
                }
                /* Controls */
                int bidx = (tab >= 2 && tab <= 4) ? (tab - 2) : -1;
                int sx_step = (bidx == 1) ? 2 : 8;
                int sy_step = 2;
                if (tab == 0) {
                    if (in_rect(lx, ly, 512, 166, 728, 114)) {
                        int prev = cfg.enabled;
                        int wrote_ok = 0;
                        cfg.enabled = !cfg.enabled;
                        status = apply_cfg_now(fb_mem, fix.line_length, &cfg, tab, fast_step, &wrote_ok);
                        if (!wrote_ok) cfg.enabled = prev;
                        drain_touch(touch_fd, tid, &cnt, &last_click_ms);
                    } else if (in_rect(lx, ly, 520, 352, 344, 88) && cfg.card_mode != 0) {
                        int prev = cfg.card_mode;
                        int wrote_ok = 0;
                        cfg.card_mode = 0;
                        status = apply_cfg_now(fb_mem, fix.line_length, &cfg, tab, fast_step, &wrote_ok);
                        if (!wrote_ok) cfg.card_mode = prev;
                        drain_touch(touch_fd, tid, &cnt, &last_click_ms);
                    } else if (in_rect(lx, ly, 888, 352, 344, 88) && cfg.card_mode != 1) {
                        int prev = cfg.card_mode;
                        int wrote_ok = 0;
                        cfg.card_mode = 1;
                        status = apply_cfg_now(fb_mem, fix.line_length, &cfg, tab, fast_step, &wrote_ok);
                        if (!wrote_ok) cfg.card_mode = prev;
                        drain_touch(touch_fd, tid, &cnt, &last_click_ms);
                    }
                } else if (tab == 1) {
                    if (in_rect(lx, ly, 520, 160, 226, 58)) { cfg.carplay_pw = 155; cfg.carplay_ph = 93; }
                    else if (in_rect(lx, ly, 763, 160, 226, 58)) { cfg.carplay_pw = 310; cfg.carplay_ph = 186; }
                    else if (in_rect(lx, ly, 1006, 160, 226, 58)) { cfg.carplay_pw = 640; cfg.carplay_ph = 384; }
                    else if (in_rect(lx, ly, 520, 266, 348, 76)) { cfg.carplay_pw -= 20; cfg.carplay_ph -= 12; clamp_rect(5, &cfg); }
                    else if (in_rect(lx, ly, 884, 266, 348, 76)) { cfg.carplay_pw += 20; cfg.carplay_ph += 12; clamp_rect(5, &cfg); }
                    else if (in_rect(lx, ly, 520, 360, 166, 92)) { cfg.carplay_pw -= 10; clamp_rect(5, &cfg); }
                    else if (in_rect(lx, ly, 702, 360, 166, 92)) { cfg.carplay_pw += 10; clamp_rect(5, &cfg); }
                    else if (in_rect(lx, ly, 884, 360, 166, 92)) { cfg.carplay_ph -= 10; clamp_rect(5, &cfg); }
                    else if (in_rect(lx, ly, 1066, 360, 166, 92)) { cfg.carplay_ph += 10; clamp_rect(5, &cfg); }
                } else if (tab == 5) {
                    if (in_rect(lx, ly, 540, 232, 320, 96)) { cfg.full_height += sy_step; clamp_rect(4, &cfg); }
                    else if (in_rect(lx, ly, 884, 232, 320, 96)) { cfg.full_height -= sy_step; clamp_rect(4, &cfg); }
                } else if (bidx == 0) {
                    Rect *r = &cfg.boxes[0];
                    if (in_rect(lx, ly, 520, 160, 226, 56)) { cfg.boxes[0] = (Rect){120, 40, 560, 240}; }
                    else if (in_rect(lx, ly, 763, 160, 226, 56)) { cfg.boxes[0] = (Rect){0, 0, 800, 330}; }
                    else if (in_rect(lx, ly, 1006, 160, 226, 56)) { cfg.boxes[0] = (Rect){0, 0, 800, 480}; }
                    else if (in_rect(lx, ly, 520, 260, 166, 80)) { r->y += sy_step; clamp_rect(0, &cfg); }
                    else if (in_rect(lx, ly, 702, 260, 166, 80)) { r->y -= sy_step; clamp_rect(0, &cfg); }
                    else if (in_rect(lx, ly, 884, 260, 166, 80)) { r->x += sx_step; clamp_rect(0, &cfg); }
                    else if (in_rect(lx, ly, 1066, 260, 166, 80)) { r->x -= sx_step; clamp_rect(0, &cfg); }
                    else if (in_rect(lx, ly, 520, 384, 166, 86)) { r->w -= sx_step; clamp_rect(0, &cfg); }
                    else if (in_rect(lx, ly, 702, 384, 166, 86)) { r->w += sx_step; clamp_rect(0, &cfg); }
                    else if (in_rect(lx, ly, 884, 384, 166, 86)) { r->h -= sy_step; clamp_rect(0, &cfg); }
                    else if (in_rect(lx, ly, 1066, 384, 166, 86)) { r->h += sy_step; clamp_rect(0, &cfg); }
                } else if (bidx >= 0) {
                    Rect *r = &cfg.boxes[bidx];
                    /* For SRC_FULL/SRC_WINDOW/SRC_POPUP (crop rects), moving image UP/LEFT increases Y/X. */
                    int dir = (bidx == 1) ? 1 : -1;
                    if (in_rect(lx, ly, 638, 198, 120, 82)) { r->y -= dir * sy_step; clamp_rect(bidx, &cfg); }
                    else if (in_rect(lx, ly, 638, 382, 120, 82)) { r->y += dir * sy_step; clamp_rect(bidx, &cfg); }
                    else if (in_rect(lx, ly, 510, 290, 120, 82)) { r->x -= dir * sx_step; clamp_rect(bidx, &cfg); }
                    else if (in_rect(lx, ly, 766, 290, 120, 82)) { r->x += dir * sx_step; clamp_rect(bidx, &cfg); }
                    else if (in_rect(lx, ly, 920, 212, 154, 108)) { r->w -= sx_step; clamp_rect(bidx, &cfg); }
                    else if (in_rect(lx, ly, 1088, 212, 154, 108)) { r->w += sx_step; clamp_rect(bidx, &cfg); }
                    else if (in_rect(lx, ly, 920, 338, 154, 108)) { r->h -= sy_step; clamp_rect(bidx, &cfg); }
                    else if (in_rect(lx, ly, 1088, 338, 154, 108)) { r->h += sy_step; clamp_rect(bidx, &cfg); }
                }
                /* Bottom Bar */
                if (in_rect(lx, ly, 16, 512, 456, 72)) {
                    status = apply_cfg_now(fb_mem, fix.line_length, &cfg, tab, fast_step, NULL);
                    drain_touch(touch_fd, tid, &cnt, &last_click_ms);
                } else if (in_rect(lx, ly, 488, 512, 380, 72)) {
                    if (parse_cfg(BAK_PATH, &cfg) < 0) cfg_defaults(&cfg);
                    status = &L_RESET_OK;
                } else if (in_rect(lx, ly, 884, 512, 380, 72)) {
                    running = 0;
                }
                if (running) render_ui(fb_mem, fix.line_length, &cfg, tab, fast_step, status);
            }
            prev_cnt = cnt;
        }
    }

    ioctl(touch_fd, EVIOCGRAB, 0);
    munmap(fb_mem, fix.line_length * UI_H);
    close(fb);
    restore_fb1_state(&orig);
}

int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "--restore-fb") == 0) {
        return restore_fb1_state(NULL) == 0 ? 0 : 1;
    }
    signal(SIGTERM, on_sig);
    signal(SIGINT, on_sig);
    int fd = open("/dev/input/localgestures0", O_RDONLY | O_NONBLOCK);
    if (fd < 0) { perror("open /dev/input/localgestures0"); return 1; }

    int slot = 0, tid[10];
    for (int i = 0; i < 10; i++) tid[i] = -1;
    int prev_cnt = 0, gesture_max = 0;
    uint64_t gesture_start = 0, last_tap2_end = 0;

    printf("nac_cluster_ui running. 2-finger double-tap to open.\n");
    fflush(stdout);

    while (!stop_req) {
        struct input_event ev;
        ssize_t n = read(fd, &ev, sizeof(ev));
        if (n != sizeof(ev)) { usleep(15000); continue; }
        if (ev.type == EV_ABS) {
            if (ev.code == ABS_MT_SLOT && ev.value >= 0 && ev.value < 10) slot = ev.value;
            else if (ev.code == ABS_MT_TRACKING_ID) tid[slot] = ev.value;
        } else if (ev.type == EV_KEY && ev.code == BTN_TOUCH && ev.value == 0) {
            for (int i = 0; i < 10; i++) tid[i] = -1;
        } else if (ev.type == EV_SYN && ev.code == SYN_DROPPED) {
            for (int i = 0; i < 10; i++) tid[i] = -1;
            prev_cnt = 0;
        } else if (ev.type == EV_SYN && ev.code == SYN_REPORT) {
            int cnt = 0;
            for (int i = 0; i < 10; i++) if (tid[i] >= 0) cnt++;
            uint64_t t = now_ms();
            if (prev_cnt == 0 && cnt > 0) {
                gesture_start = t;
                gesture_max = cnt;
            } else if (cnt > 0) {
                if (cnt > gesture_max) gesture_max = cnt;
            } else if (prev_cnt > 0 && cnt == 0) {
                uint64_t dur = t - gesture_start;
                if (gesture_max == 2 && dur <= 450) {
                    if (last_tap2_end != 0 && (t - last_tap2_end) <= 600) {
                        last_tap2_end = 0;
                        run_ui(fd);
                        for (int i = 0; i < 10; i++) tid[i] = -1;
                        prev_cnt = 0;
                        continue;
                    }
                    last_tap2_end = t;
                } else if (gesture_max != 2) {
                    last_tap2_end = 0;
                }
            }
            prev_cnt = cnt;
        }
    }
    return 0;
}
