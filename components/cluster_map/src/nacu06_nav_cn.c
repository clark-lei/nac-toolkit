/* nacu06_nav_cn.c — 读取 /tmp/nacu06-nav-cn.state，经由 libAfwNavExport.so 推送国行仪表转向与 ETA */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define STATE_PATH "/tmp/nacu06-nav-cn.state"

typedef void (*fn0_t)(void *);
typedef void (*fn1_t)(void *, void *);
typedef void (*fn2_t)(void *, void *, void *);
typedef void (*qapp_ctor_t)(void *, int *, char **, int);
typedef void (*set_int_t)(void *, int);
typedef void (*set_u8_t)(void *, unsigned char);
typedef void (*qstr_from_utf8_t)(void *, const char *, int);
typedef void (*qstr_dtor_t)(void *);

typedef struct {
    uint32_t seq;
    uint32_t state;
    uint32_t maneuver_state;
    uint32_t eta_sec;
    uint32_t dist_total_m;
    uint32_t dist_next_m;
    uint32_t maneuver_type;
    char     road[128];
    char     dest[128];
    long     ts;
    int      pid;
} nav_state_t;

static volatile sig_atomic_t g_stop = 0;
static void on_sig(int s) { (void)s; g_stop = 1; }

typedef enum {
    CARD_MODE_LONG = 0,
    CARD_MODE_SHORT = 1,
} card_mode_t;

static card_mode_t parse_card_mode(int argc, char **argv)
{
    const char *val = getenv("CARD_MODE");
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--card-mode") == 0 && i + 1 < argc) {
            val = argv[++i];
        } else if (strncmp(argv[i], "--card-mode=", 12) == 0) {
            val = argv[i] + 12;
        }
    }
    if (val && strcmp(val, "short") == 0) return CARD_MODE_SHORT;
    return CARD_MODE_LONG;
}

/* Apple iAP2 ManeuverType -> PSA EPictoNumber (对照原厂 libGAdaptor.so initTurnIDMapEv) */
static int map_iap2_picto(uint32_t t)
{
    switch (t) {
        case 3:  return 0;   /* StraightAhead (原厂直行 = 0) */
        case 5:  return 0;   /* FollowRoad (原厂直行 = 0) */
        case 1:  return 6;   /* TurnLeft */
        case 2:  return 7;   /* TurnRight */
        case 4:  return 3;   /* UTurn (原厂左掉头 = 3) */
        case 49: return 1;   /* SlightLeftTurn */
        case 50: return 2;   /* SlightRightTurn */
        case 47: return 6;   /* SharpLeftTurn */
        case 48: return 7;   /* SharpRightTurn */
        case 13: return 1;   /* KeepLeft */
        case 14: return 2;   /* KeepRight */
        case 6:  return 5;   /* EnterRoundabout */
        case 7:  return 5;   /* ExitRoundabout */
        case 10:
        case 12:
        case 24:
        case 25: return 25;  /* Arrive (实车确认彩旗终点) */
        default: return 0;
    }
}

/* 原厂距离枚举表（提取自 libGAdaptor.so initEDistance2InstructionMapEv / initEPreInstructionDistanceMapEv） */
static const int DIST_TABLE[30] = {
    0,
    10, 20, 30, 40, 50, 60, 70, 80, 90, 100,
    150, 200, 250, 300, 350, 400,
    600, 800, 1000, 1200, 1400, 1600, 1800, 2000, 2200, 2400,
    2600, 2800, 3000
};

/* 按原厂 tranInstructionDistance / tranPreinstructionDistance 的 middleDistance 规则查表 */
static int lookup_dist_table(int d_next, int max_idx)
{
    if (d_next <= 0) return 0;
    for (int i = 1; i <= max_idx; i++) {
        if (d_next <= DIST_TABLE[i]) {
            int mid = DIST_TABLE[i - 1] + (DIST_TABLE[i] - DIST_TABLE[i - 1]) / 2;
            return (d_next > mid) ? i : (i - 1);
        }
    }
    return max_idx;
}

/* 米数 -> PSA EDistance2Instruction（<=2.4km，封顶 26） */
static int map_dist_enum(int d_next)
{
    return lookup_dist_table(d_next, 26);
}

/* 米数 -> PSA EPreInstructionDistance（长距离预指令，最高 1025） */
static int map_pre_dist_enum(int d_next)
{
    if (d_next <= 3000) return lookup_dist_table(d_next, 29);
    if (d_next <= 4000) return (d_next > 3500) ? 30 : 29;
    int km = (d_next + 499) / 1000; /* 4001..4500->4(30), 4501..5500->5(31) */
    int idx = 26 + km;
    return (idx > 1025) ? 1025 : idx;
}

static int read_state(nav_state_t *out)
{
    FILE *fp = fopen(STATE_PATH, "r");
    if (!fp) return 0;
    memset(out, 0, sizeof(*out));
    char line[256];
    while (fgets(line, sizeof(line), fp)) {
        size_t l = strlen(line);
        while (l > 0 && (line[l - 1] == '\n' || line[l - 1] == '\r')) line[--l] = '\0';
        if (sscanf(line, "seq=%u", &out->seq) == 1) continue;
        if (sscanf(line, "state=%u", &out->state) == 1) continue;
        if (sscanf(line, "maneuver_state=%u", &out->maneuver_state) == 1) continue;
        if (sscanf(line, "eta_sec=%u", &out->eta_sec) == 1) continue;
        if (sscanf(line, "dist_total=%u", &out->dist_total_m) == 1) continue;
        if (sscanf(line, "dist_next=%u", &out->dist_next_m) == 1) continue;
        if (sscanf(line, "maneuver_type=%u", &out->maneuver_type) == 1) continue;
        if (sscanf(line, "ts=%ld", &out->ts) == 1) continue;
        if (sscanf(line, "pid=%d", &out->pid) == 1) continue;
        if (strncmp(line, "road=", 5) == 0) {
            snprintf(out->road, sizeof(out->road), "%s", line + 5);
        } else if (strncmp(line, "dest=", 5) == 0) {
            snprintf(out->dest, sizeof(out->dest), "%s", line + 5);
        }
    }
    fclose(fp);
    return 1;
}

int nacu06_nav_main(int argc, char **argv)
{
    signal(SIGINT, on_sig);
    signal(SIGTERM, on_sig);

    void *h_qt = dlopen("/usr/lib/libQt5Core.so.5", RTLD_NOW | RTLD_GLOBAL);
    void *h_sf = dlopen("/usr/lib/ovip/AppFwk/Domains/libAfwSensorFwService.so", RTLD_NOW | RTLD_GLOBAL);
    void *h_ne = dlopen("/usr/lib/ovip/AppFwk/Domains/libAfwNavExport.so.1.0.0", RTLD_NOW | RTLD_GLOBAL);
    if (!h_qt || !h_sf || !h_ne) {
        dprintf(2, "nacu06-nav-cn: dlopen failed: %s\n", dlerror());
        return 1;
    }

    qapp_ctor_t qapp_ctor = (qapp_ctor_t)dlsym(h_qt, "_ZN16QCoreApplicationC1ERiPPci");
    qstr_from_utf8_t qstr_from_utf8 = (qstr_from_utf8_t)dlsym(h_qt, "_ZN7QString8fromUtf8EPKci");
    qstr_dtor_t qstr_dtor = (qstr_dtor_t)dlsym(h_qt, "_ZN7QStringD1Ev");

    fn0_t plugin_ctor = (fn0_t)dlsym(h_sf, "_ZN15SensorFwkPluginC1Ev");
    fn0_t install_svc = (fn0_t)dlsym(h_sf, "_ZN15SensorFwkPlugin14installServiceEv");
    fn1_t priv_ctor   = (fn1_t)dlsym(h_sf, "_ZN13SensorPrivateC1EP7QObject");
    fn2_t svc_ctor    = (fn2_t)dlsym(h_sf, "_ZN20SensorFwkServiceImplC1EP7QObjectP13SensorPrivate");

    fn1_t info_ctor   = (fn1_t)dlsym(h_ne, "_ZN10InfoNavMsgC1EP16SensorFwkService");
    fn0_t info_init   = (fn0_t)dlsym(h_ne, "_ZN10InfoNavMsg4initEv");
    set_int_t info_st = (set_int_t)dlsym(h_ne, "_ZN10InfoNavMsg19setNavigationStatusEN3afw6sensor9navexport17ENavigationStatusE");
    set_int_t info_ca = (set_int_t)dlsym(h_ne, "_ZN10InfoNavMsg20setCalculationStatusEN3afw6sensor9navexport18ECalculationStatusE");
    set_u8_t info_tp  = (set_u8_t)dlsym(h_ne, "_ZN10InfoNavMsg19setArrivalTimePictoEb");
    set_u8_t info_fp  = (set_u8_t)dlsym(h_ne, "_ZN10InfoNavMsg19setArrivalFlagPictoEb");
    set_u8_t info_hr  = (set_u8_t)dlsym(h_ne, "_ZN10InfoNavMsg14setArrivalHourEh");
    set_u8_t info_mn  = (set_u8_t)dlsym(h_ne, "_ZN10InfoNavMsg16setArrivalMinuteEh");
    set_int_t info_dt = (set_int_t)dlsym(h_ne, "_ZN10InfoNavMsg18setArrivalDistanceEN3afw6sensor9navexport16EArrivalDistanceE");
    set_int_t info_pre_pic = (set_int_t)dlsym(h_ne, "_ZN10InfoNavMsg22setPreInstructionPictoEN3afw6sensor9navexport26EPreInstructionPictoNumberE");
    set_int_t info_pre = (set_int_t)dlsym(h_ne, "_ZN10InfoNavMsg25setPreInstructionDistanceEN3afw6sensor9navexport23EPreInstructionDistanceE");
    fn0_t info_send   = (fn0_t)dlsym(h_ne, "_ZN10InfoNavMsg4sendEv");

    fn1_t ros_ctor    = (fn1_t)dlsym(h_ne, "_ZN12NavRosaceMsgC1EP16SensorFwkService");
    fn0_t ros_init    = (fn0_t)dlsym(h_ne, "_ZN12NavRosaceMsg4initEv");
    set_int_t ros_st  = (set_int_t)dlsym(h_ne, "_ZN12NavRosaceMsg20setInstructionStatusEN3afw6sensor9navexport18EInstructionStatusE");
    set_int_t ros_pic = (set_int_t)dlsym(h_ne, "_ZN12NavRosaceMsg14setPictoNumberEN3afw6sensor9navexport12EPictoNumberE");
    set_int_t ros_dt  = (set_int_t)dlsym(h_ne, "_ZN12NavRosaceMsg11setDistanceEN3afw6sensor9navexport21EDistance2InstructionE");
    set_u8_t ros_bar  = (set_u8_t)dlsym(h_ne, "_ZN12NavRosaceMsg17setBargraphLengthEh");
    fn0_t ros_send    = (fn0_t)dlsym(h_ne, "_ZN12NavRosaceMsg4sendEv");

    fn1_t zoom_ctor   = (fn1_t)dlsym(h_ne, "_ZN10NavZoomMsgC1EP16SensorFwkService");
    fn0_t zoom_init   = (fn0_t)dlsym(h_ne, "_ZN10NavZoomMsg4initEv");
    set_int_t zoom_st = (set_int_t)dlsym(h_ne, "_ZN10NavZoomMsg20setInstructionStatusEN3afw6sensor9navexport18EInstructionStatusE");
    set_int_t zoom_pic= (set_int_t)dlsym(h_ne, "_ZN10NavZoomMsg14setPictoNumberEN3afw6sensor9navexport12EPictoNumberE");
    set_int_t zoom_dt = (set_int_t)dlsym(h_ne, "_ZN10NavZoomMsg11setDistanceEN3afw6sensor9navexport21EDistance2InstructionE");
    set_u8_t zoom_bar = (set_u8_t)dlsym(h_ne, "_ZN10NavZoomMsg17setBargraphLengthEh");
    fn1_t zoom_road   = (fn1_t)dlsym(h_ne, "_ZN10NavZoomMsg13setStreetNameERK7QString");
    fn0_t zoom_send   = (fn0_t)dlsym(h_ne, "_ZN10NavZoomMsg4sendEv");

    fn1_t n2z_ctor    = (fn1_t)dlsym(h_ne, "_ZN11Nav2ZoomMsgC1EP16SensorFwkService");
    fn0_t n2z_init    = (fn0_t)dlsym(h_ne, "_ZN11Nav2ZoomMsg4initEv");
    set_int_t n2z_st  = (set_int_t)dlsym(h_ne, "_ZN11Nav2ZoomMsg20setInstructionStatusEN3afw6sensor9navexport18EInstructionStatusE");
    set_int_t n2z_pic = (set_int_t)dlsym(h_ne, "_ZN11Nav2ZoomMsg14setPictoNumberEN3afw6sensor9navexport12EPictoNumberE");
    set_int_t n2z_dt  = (set_int_t)dlsym(h_ne, "_ZN11Nav2ZoomMsg11setDistanceEN3afw6sensor9navexport21EDistance2InstructionE");
    set_u8_t n2z_bar  = (set_u8_t)dlsym(h_ne, "_ZN11Nav2ZoomMsg17setBargraphLengthEh");
    fn1_t n2z_road    = (fn1_t)dlsym(h_ne, "_ZN11Nav2ZoomMsg13setStreetNameERK7QString");
    fn0_t n2z_send    = (fn0_t)dlsym(h_ne, "_ZN11Nav2ZoomMsg4sendEv");

    (void)qstr_from_utf8; (void)qstr_dtor; (void)zoom_road; (void)n2z_road;

    if (!qapp_ctor || !priv_ctor || !svc_ctor || !info_ctor || !info_send || !ros_ctor || !ros_send) {
        dprintf(2, "nacu06-nav-cn: missing required symbols\n");
        return 2;
    }

    void *qapp = calloc(1, 512);
    qapp_ctor(qapp, &argc, argv, 0x050500);
    void *plugin = calloc(1, 1024);
    if (plugin_ctor) plugin_ctor(plugin);
    if (install_svc) install_svc(plugin);
    void *priv = calloc(1, 2048);
    priv_ctor(priv, NULL);
    void *svc = calloc(1, 2048);
    svc_ctor(svc, NULL, priv);

    fn0_t info_dtor   = (fn0_t)dlsym(h_ne, "_ZN10InfoNavMsgD1Ev");
    fn0_t ros_dtor    = (fn0_t)dlsym(h_ne, "_ZN12NavRosaceMsgD1Ev");
    fn0_t zoom_dtor   = (fn0_t)dlsym(h_ne, "_ZN10NavZoomMsgD1Ev");
    fn0_t n2z_dtor    = (fn0_t)dlsym(h_ne, "_ZN11Nav2ZoomMsgD1Ev");

    void *info = calloc(1, 2048);
    void *ros  = calloc(1, 2048);
    void *zoom = calloc(1, 2048);
    void *n2z  = calloc(1, 2048);

    info_ctor(info, svc);
    ros_ctor(ros, svc);
    if (zoom_ctor) zoom_ctor(zoom, svc);
    if (n2z_ctor) n2z_ctor(n2z, svc);
    card_mode_t card_mode = parse_card_mode(argc, argv);
    dprintf(2, "nacu06-nav-cn: initialized (info_pre=%p, card_mode=%s)\n",
            (void *)info_pre, card_mode == CARD_MODE_SHORT ? "short" : "long");

    int was_active = 0;
    int was_zoom = -1;
    while (!g_stop) {
        nav_state_t st;
        int ok = read_state(&st);
        long now_ts = (long)time(NULL);
        int alive = (st.pid > 0) ? (kill(st.pid, 0) == 0) : ((now_ts - st.ts) <= 1);
        int active = (ok && st.state != 0 && alive);

        if (active) {
            time_t arr_t = (time_t)(now_ts + (long)st.eta_sec);
            struct tm arr_tm;
            localtime_r(&arr_t, &arr_tm);
            int dist_km = (int)((st.dist_total_m + 500u) / 1000u);
            if (st.dist_total_m > 0 && dist_km == 0) dist_km = 1;
            int picto = map_iap2_picto(st.maneuver_type);
            int d_next = (int)st.dist_next_m;

            int dist_enum = map_dist_enum(d_next);
            /* <=2.4km 使用 NavZoomMsg 显示路名+距离；>2.4km 按 CARD_MODE 切远距离预指令(long)或原厂罗盘(short) */
            int use_zoom = (d_next <= 2400);
            int show_pre = (!use_zoom && card_mode == CARD_MODE_LONG);

            if (info_init) info_init(info);
            if (info_st) info_st(info, 1);
            if (info_ca) info_ca(info, 0);
            if (info_tp) info_tp(info, 1);
            if (info_fp) info_fp(info, 1);
            if (info_hr) info_hr(info, (unsigned char)arr_tm.tm_hour);
            if (info_mn) info_mn(info, (unsigned char)arr_tm.tm_min);
            if (info_dt) info_dt(info, dist_km);
            if (info_pre_pic) info_pre_pic(info, show_pre ? picto : 0);
            if (info_pre) info_pre(info, show_pre ? map_pre_dist_enum(d_next) : 0);
            info_send(info);

            if (use_zoom) {
                /* 持续压制原厂后台发出的罗盘，防止与转向卡片交替闪烁 */
                if (ros_init) ros_init(ros);
                if (ros_st) ros_st(ros, 0);
                ros_send(ros);

                void *qstr = NULL;
                if (qstr_from_utf8 && st.road[0] != '\0') {
                    qstr_from_utf8(&qstr, st.road, (int)strlen(st.road));
                }
                if (zoom_ctor && zoom_send) {
                    if (zoom_init) zoom_init(zoom);
                    if (zoom_st) zoom_st(zoom, 1);
                    if (zoom_pic) zoom_pic(zoom, picto);
                    if (zoom_dt) zoom_dt(zoom, dist_enum);
                    if (zoom_bar) zoom_bar(zoom, 50);
                    if (zoom_road && qstr) zoom_road(zoom, &qstr);
                    zoom_send(zoom);
                }
                if (n2z_ctor && n2z_send) {
                    if (n2z_init) n2z_init(n2z);
                    if (n2z_st) n2z_st(n2z, 1);
                    if (n2z_pic) n2z_pic(n2z, picto);
                    if (n2z_dt) n2z_dt(n2z, dist_enum);
                    if (n2z_bar) n2z_bar(n2z, 50);
                    if (n2z_road && qstr) n2z_road(n2z, &qstr);
                    n2z_send(n2z);
                }
                if (qstr_dtor && qstr) {
                    qstr_dtor(&qstr);
                }
            } else {
                /* >2.4km: 隐藏放大转向卡片；long 模式持续压制罗盘，short 模式放行原厂罗盘 */
                if (!was_active || was_zoom != 0) {
                    if (zoom_ctor && zoom_send) {
                        if (zoom_init) zoom_init(zoom);
                        if (zoom_st) zoom_st(zoom, 0);
                        zoom_send(zoom);
                    }
                    if (n2z_ctor && n2z_send) {
                        if (n2z_init) n2z_init(n2z);
                        if (n2z_st) n2z_st(n2z, 0);
                        n2z_send(n2z);
                    }
                }
                if (card_mode == CARD_MODE_LONG) {
                    if (ros_init) ros_init(ros);
                    if (ros_st) ros_st(ros, 0);
                    ros_send(ros);
                }
            }
            was_zoom = use_zoom;
            was_active = 1;
        } else if (was_active) {
            if (info_init) info_init(info);
            if (info_st) info_st(info, 0);
            info_send(info);

            if (ros_init) ros_init(ros);
            if (ros_st) ros_st(ros, 0);
            ros_send(ros);

            if (zoom_ctor && zoom_send) {
                if (zoom_init) zoom_init(zoom);
                if (zoom_st) zoom_st(zoom, 0);
                zoom_send(zoom);
            }
            if (n2z_ctor && n2z_send) {
                if (n2z_init) n2z_init(n2z);
                if (n2z_st) n2z_st(n2z, 0);
                n2z_send(n2z);
            }

            was_zoom = -1;
            was_active = 0;
        }
        usleep(500000);
    }
    if (info_dtor) info_dtor(info);
    if (ros_dtor) ros_dtor(ros);
    if (zoom_ctor && zoom_dtor) zoom_dtor(zoom);
    if (n2z_ctor && n2z_dtor) n2z_dtor(n2z);
    free(info); free(ros); free(zoom); free(n2z);
    return 0;
}

int main(int argc, char **argv)
{
    return nacu06_nav_main(argc, argv);
}
