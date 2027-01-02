#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

typedef struct { uint32_t domain; int32_t code; char *message; } GError;

static int g_out_fd = -1;
static int g_log_fd = -1;
static int g_last_mode = -1;

static void log_msg(const char *fmt, ...) {
    if (g_log_fd < 0) return;
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    dprintf(g_log_fd, "%ld.%03ld ", (long)ts.tv_sec, ts.tv_nsec / 1000000);
    va_list ap;
    va_start(ap, fmt);
    vdprintf(g_log_fd, fmt, ap);
    va_end(ap);
}

static const char *map_sensor_759_to_dlt(uint8_t val) {
    switch (val) {
        case 1: return "displayMode FULLSCREEN";
        case 2: return "displayMode POPUP";
        case 3: return "displayMode WINDOW";
        default: return NULL;
    }
}

static void emit_mode_line(uint8_t val) {
    const char *line = map_sensor_759_to_dlt(val);
    log_msg("sensor759 val=%u -> %s\n", (unsigned)val, line ? line : "(ignored)");
    if (!line || g_out_fd < 0) return;
    if ((int)val == g_last_mode) return;
    g_last_mode = (int)val;
    /* nacu06-clustermap scans /tmp/nacu06-view.dlt via memmem("displayMode ", 12)
     * followed immediately by FULLSCREEN / WINDOW / POPUP. */
    char buf[64];
    int len = snprintf(buf, sizeof(buf), "%s\n", line);
    if (len > 0) {
        ssize_t wr = write(g_out_fd, buf, (size_t)len);
        (void)wr;
    }
}

#ifndef BRIDGE_SELFTEST_ONLY
static volatile sig_atomic_t g_stop = 0;
static void on_sig(int sig) {
    (void)sig;
    g_stop = 1;
}
static void *(*p_g_bus_get_sync)(int, void *, GError **);
static void *(*p_g_dbus_connection_call_sync)(void *, const char *, const char *, const char *,
                                              const char *, void *, const void *, int, int, void *, GError **);
static void *(*p_g_dbus_connection_new_for_address_sync)(const char *, int, void *, void *, GError **);
static unsigned int (*p_g_dbus_connection_signal_subscribe)(void *, const char *, const char *, const char *,
                                                            const char *, const char *, int,
                                                            void (*cb)(void *, const char *, const char *, const char *, const char *, void *, void *),
                                                            void *, void *);
static void (*p_g_type_init)(void);
static void *(*p_g_variant_new_parsed)(const char *, ...);
static void (*p_g_variant_get)(void *, const char *, ...);
static void *(*p_g_variant_get_child_value)(void *, size_t);
static size_t (*p_g_variant_n_children)(void *);
static const void *(*p_g_variant_get_fixed_array)(void *, size_t *, size_t);
static void *(*p_g_variant_type_new)(const char *);
static void (*p_g_variant_unref)(void *);
static void (*p_g_free)(void *);
static void (*p_g_error_free)(GError *);
static void *(*p_g_main_loop_new)(void *, int);
static void (*p_g_main_loop_run)(void *);
static void (*p_g_main_loop_quit)(void *);
static unsigned int (*p_g_timeout_add)(unsigned int, int (*)(void *), void *);

static void *g_loop = NULL;

/* params has signature (a(iiay)) */
static void handle_signal_list(void *tuple) {
    if (!tuple) return;
    void *arr = p_g_variant_get_child_value(tuple, 0);
    if (!arr) return;
    size_t n = p_g_variant_n_children(arr);
    for (size_t i = 0; i < n; i++) {
        void *item = p_g_variant_get_child_value(arr, i);
        if (!item) continue;
        void *v_id = p_g_variant_get_child_value(item, 0);
        int32_t sig_id = 0;
        p_g_variant_get(v_id, "i", &sig_id);
        p_g_variant_unref(v_id);
        if (sig_id == 759) {
            void *bytes = p_g_variant_get_child_value(item, 2);
            size_t len = 0;
            const uint8_t *ptr = (const uint8_t *)p_g_variant_get_fixed_array(bytes, &len, 1);
            if (ptr && len > 0) {
                emit_mode_line(ptr[0]);
            }
            p_g_variant_unref(bytes);
        }
        p_g_variant_unref(item);
    }
    p_g_variant_unref(arr);
}

static void on_signal(void *conn, const char *sender, const char *path,
                      const char *iface, const char *signal_name,
                      void *params, void *user_data) {
    (void)conn; (void)sender; (void)path; (void)iface; (void)signal_name; (void)user_data;
    handle_signal_list(params);
}

static int check_stop(void *data) {
    (void)data;
    if (g_stop && g_loop) {
        p_g_main_loop_quit(g_loop);
        return 0;
    }
    return 1;
}

static void log_gerror(const char *step, GError **perr) {
    if (perr && *perr) {
        GError *e = *perr;
        log_msg("ERR %s: domain=%u code=%d msg=%s\n",
                step, (unsigned)e->domain, (int)e->code,
                e->message ? e->message : "(null)");
        if (p_g_error_free) p_g_error_free(e);
        else if (p_g_free) p_g_free(e);
        *perr = NULL;
    } else {
        log_msg("ERR %s: failed (no GError)\n", step);
    }
}

static void *load_so(const char *name) {
    void *h = dlopen(name, RTLD_NOW | RTLD_GLOBAL);
    if (!h) {
        const char *e = dlerror();
        log_msg("ERR dlopen(%s) failed: %s\n", name, e ? e : "(null)");
    }
    return h;
}

static void close_bridge_fds(void) {
    if (g_out_fd >= 0) { close(g_out_fd); g_out_fd = -1; }
    if (g_log_fd >= 0) { close(g_log_fd); g_log_fd = -1; }
}

static int run_dbus_bridge(const char *out_path) {
    g_log_fd = open("/tmp/nacu06-dlt-bridge.log", O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (g_log_fd >= 0) {
        struct stat lst;
        if (fstat(g_log_fd, &lst) == 0 && lst.st_size > 262144) {
            if (ftruncate(g_log_fd, 0) == 0) lseek(g_log_fd, 0, SEEK_SET);
        }
    }
    log_msg("bridge start out=%s pid=%d\n", out_path, (int)getpid());

    /* Truncate output on start/restart so clustermap never reads a stale
     * displayMode from a previous session and 1 MB rotations reset size. */
    g_out_fd = open(out_path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (g_out_fd < 0) {
        log_msg("ERR open out=%s failed: errno=%d (%s)\n", out_path, errno, strerror(errno));
        close_bridge_fds();
        return 1;
    }

    setenv("DBUS_SYSTEM_BUS_ADDRESS", "unix:path=/run/dbus/system_bus_socket", 0);

    void *hglib = load_so("libglib-2.0.so.0");
    void *hgobj = hglib ? load_so("libgobject-2.0.so.0") : NULL;
    void *hgio  = hgobj ? load_so("libgio-2.0.so.0") : NULL;
    if (!hglib || !hgobj || !hgio) {
        close_bridge_fds();
        return 2;
    }

    p_g_type_init = dlsym(hgobj, "g_type_init");
    p_g_bus_get_sync = dlsym(hgio, "g_bus_get_sync");
    p_g_dbus_connection_call_sync = dlsym(hgio, "g_dbus_connection_call_sync");
    p_g_dbus_connection_new_for_address_sync = dlsym(hgio, "g_dbus_connection_new_for_address_sync");
    p_g_dbus_connection_signal_subscribe = dlsym(hgio, "g_dbus_connection_signal_subscribe");
    p_g_variant_new_parsed = dlsym(hglib, "g_variant_new_parsed");
    p_g_variant_get = dlsym(hglib, "g_variant_get");
    p_g_variant_get_child_value = dlsym(hglib, "g_variant_get_child_value");
    p_g_variant_n_children = dlsym(hglib, "g_variant_n_children");
    p_g_variant_get_fixed_array = dlsym(hglib, "g_variant_get_fixed_array");
    p_g_variant_type_new = dlsym(hglib, "g_variant_type_new");
    p_g_variant_unref = dlsym(hglib, "g_variant_unref");
    p_g_free = dlsym(hglib, "g_free");
    p_g_error_free = dlsym(hglib, "g_error_free");
    p_g_main_loop_new = dlsym(hglib, "g_main_loop_new");
    p_g_main_loop_run = dlsym(hglib, "g_main_loop_run");
    p_g_main_loop_quit = dlsym(hglib, "g_main_loop_quit");
    p_g_timeout_add = dlsym(hglib, "g_timeout_add");

    if (!p_g_bus_get_sync || !p_g_dbus_connection_call_sync ||
        !p_g_dbus_connection_new_for_address_sync || !p_g_dbus_connection_signal_subscribe ||
        !p_g_variant_new_parsed || !p_g_variant_get || !p_g_variant_get_child_value ||
        !p_g_variant_n_children || !p_g_variant_get_fixed_array || !p_g_variant_type_new ||
        !p_g_variant_unref || !p_g_free || !p_g_main_loop_new ||
        !p_g_main_loop_run || !p_g_main_loop_quit || !p_g_timeout_add) {
        log_msg("ERR dlsym missing required glib/gio symbol\n");
        close_bridge_fds();
        return 2;
    }

    if (p_g_type_init) p_g_type_init();

    GError *err = NULL;
    void *sys = p_g_bus_get_sync(1, NULL, &err);
    if (!sys) {
        log_gerror("g_bus_get_sync(system)", &err);
        close_bridge_fds();
        return 3;
    }

    const void *t_s = p_g_variant_type_new("(s)");
    void *res = p_g_dbus_connection_call_sync(
        sys, "com.contiautomotive.sensor", "/com/contiautomotive/sensor",
        "com.contiautomotive.sensor.ISensorConnection", "getSockAddress",
        NULL, t_s, 0, 5000, NULL, &err);
    if (!res) {
        log_gerror("getSockAddress", &err);
        close_bridge_fds();
        return 4;
    }

    char *addr = NULL;
    p_g_variant_get(res, "(s)", &addr);
    p_g_variant_unref(res);
    if (!addr || !addr[0]) {
        log_msg("ERR getSockAddress returned empty/NULL address\n");
        if (addr) p_g_free(addr);
        close_bridge_fds();
        return 4;
    }

    void *peer = p_g_dbus_connection_new_for_address_sync(addr, 1, NULL, NULL, &err);
    p_g_free(addr);
    if (!peer) {
        log_gerror("g_dbus_connection_new_for_address_sync", &err);
        close_bridge_fds();
        return 5;
    }

    const void *t_sig = p_g_variant_type_new("(a(iiay))");
    void *sigres = p_g_dbus_connection_call_sync(
        peer, NULL, "/com/contiautomotive/sensorserver",
        "com.contiautomotive.sensor.ISensorServer", "getSignals",
        p_g_variant_new_parsed("([759],)"), t_sig, 0, 5000, NULL, &err);
    if (sigres) {
        handle_signal_list(sigres);
        p_g_variant_unref(sigres);
    } else {
        log_gerror("getSignals([759])", &err);
    }

    void *rres = p_g_dbus_connection_call_sync(
        peer, NULL, "/com/contiautomotive/sensorserver",
        "com.contiautomotive.sensor.ISensorServer", "registerFor",
        p_g_variant_new_parsed("([759],)"), NULL, 0, 5000, NULL, &err);
    if (rres) {
        p_g_variant_unref(rres);
    } else if (err) {
        log_gerror("registerFor([759])", &err);
    }

    unsigned int sub_id = p_g_dbus_connection_signal_subscribe(
        peer, NULL, "com.contiautomotive.sensor.ISensorServer",
        "newSignalNotification", "/com/contiautomotive/sensorserver",
        NULL, 0, on_signal, NULL, NULL);
    log_msg("bridge subscribed sub_id=%u\n", sub_id);

    g_loop = p_g_main_loop_new(NULL, 0);
    p_g_timeout_add(200, check_stop, NULL);
    p_g_main_loop_run(g_loop);

    log_msg("bridge exit stop=%d\n", (int)g_stop);
    close_bridge_fds();
    return 0;
}
#endif

static int run_selftest(void) {
    char tmpl[] = "/tmp/nacu06_dlt_selftest_XXXXXX";
    int fd = mkstemp(tmpl);
    if (fd < 0) return 1;
    g_out_fd = fd;
    g_last_mode = -1;

    emit_mode_line(1);
    emit_mode_line(1); /* duplicate ignored */
    emit_mode_line(3);
    emit_mode_line(0); /* unmapped ignored */
    emit_mode_line(2);
    emit_mode_line(1);
    close(fd);
    g_out_fd = -1;

    FILE *f = fopen(tmpl, "rb");
    char buf[512];
    size_t n = f ? fread(buf, 1, sizeof(buf) - 1, f) : 0;
    if (f) fclose(f);
    unlink(tmpl);
    buf[n] = '\0';

    const char *expected =
        "displayMode FULLSCREEN\n"
        "displayMode WINDOW\n"
        "displayMode POPUP\n"
        "displayMode FULLSCREEN\n";
    if (strcmp(buf, expected) != 0) {
        dprintf(2, "SELFTEST FAIL: got:\n%s\n", buf);
        return 1;
    }
    dprintf(1, "BRIDGE_SELFTEST_OK\n");
    return 0;
}

int main(int argc, char **argv) {
    const char *out_path = "/tmp/nacu06-view.dlt";
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--selftest") == 0) {
            return run_selftest();
        }
        if (strcmp(argv[i], "-o") == 0 && i + 1 < argc) {
            out_path = argv[++i];
        }
    }
#ifdef BRIDGE_SELFTEST_ONLY
    (void)out_path;
    return run_selftest();
#else
    signal(SIGTERM, on_sig);
    signal(SIGINT, on_sig);
    return run_dbus_bridge(out_path);
#endif
}
