#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>

#define NV_CHAR_MAJOR 195u
#define NV_ESC_RM_CONTROL 0xc020462au
#define RM_NVPCF_GET_POWER_MODE_INFO 0x0000013bu
#define RM_NVPCF_GET_ABS_LIMITS 0x2080a618u
#define RM_SET_POWER_LIMIT 0x2080e634u
#define NVPCF_DSM_2X_GET_DYNAMIC_CASE 3u
#define APEX_MIN_STOCK_BOOST_MW 25000u
#define MAX_EXTRA_MW 100000u

static pthread_once_t g_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static int (*g_real_ioctl)(int, unsigned long, ...);
static uint32_t g_extra_mw;
static uint32_t g_base_mw;
static uint32_t g_max_mw;
static uint32_t g_stock_boost_mw;
static uint32_t g_last_applied_mw;

static void init_once(void) {
    g_real_ioctl = dlsym(RTLD_NEXT, "ioctl");
    const char *env = getenv("NVPOWERD_BOOST_EXTRA_MW");
    if (env && *env) {
        char *end = NULL;
        long v = strtol(env, &end, 10);
        if (end && *end == '\0' && v > 0 && (unsigned long)v <= MAX_EXTRA_MW) {
            g_extra_mw = (uint32_t)v;
        }
    }
}

static int is_nvidia_fd(int fd) {
    struct stat st;
    return fstat(fd, &st) == 0 && S_ISCHR(st.st_mode) && major(st.st_rdev) == NV_CHAR_MAJOR;
}

static uint32_t abs_diff(uint32_t a, uint32_t b) {
    return a > b ? a - b : b - a;
}

int ioctl(int fd, unsigned long req, ...) {
    pthread_once(&g_once, init_once);

    va_list ap;
    va_start(ap, req);
    void *arg = va_arg(ap, void *);
    va_end(ap);

    if (g_extra_mw == 0 || req != NV_ESC_RM_CONTROL || !arg || !is_nvidia_fd(fd)) {
        return g_real_ioctl(fd, req, arg);
    }

    const uint8_t *nvos = (const uint8_t *)arg;
    uint32_t cmd = 0;
    uint64_t ptr = 0;
    uint32_t psize = 0;
    memcpy(&cmd, nvos + 8, sizeof(cmd));
    memcpy(&ptr, nvos + 16, sizeof(ptr));
    memcpy(&psize, nvos + 24, sizeof(psize));

    if (cmd == RM_SET_POWER_LIMIT && ptr && psize == 0x328) {
        uint32_t *dw = (uint32_t *)(uintptr_t)ptr;
        uint32_t seen = dw[11];
        pthread_mutex_lock(&g_lock);
        if (g_base_mw > 0 && g_stock_boost_mw >= APEX_MIN_STOCK_BOOST_MW &&
            g_max_mw > g_base_mw + g_stock_boost_mw &&
            seen > g_base_mw && seen <= g_base_mw + g_stock_boost_mw) {
            uint32_t target_max = g_base_mw + g_stock_boost_mw + g_extra_mw;
            if (target_max > g_max_mw) {
                target_max = g_max_mw;
            }
            uint32_t scaled = g_base_mw + (uint32_t)(((uint64_t)(seen - g_base_mw) * (target_max - g_base_mw)) / g_stock_boost_mw);
            if (scaled > target_max) {
                scaled = target_max;
            }
            dw[11] = scaled;
            if (g_last_applied_mw == 0 || abs_diff(scaled, g_last_applied_mw) >= 1000u) {
                fprintf(stderr, "nvpowerd-boost: limit %u -> %u mW (base=%u max=%u)\n",
                        seen, scaled, g_base_mw, g_max_mw);
                fflush(stderr);
                g_last_applied_mw = scaled;
            }
        } else if (seen >= 50000u && seen <= 350000u &&
                   (g_last_applied_mw == 0 || abs_diff(seen, g_last_applied_mw) >= 1000u)) {
            g_last_applied_mw = seen;
        }
        pthread_mutex_unlock(&g_lock);
    }

    int ret = g_real_ioctl(fd, req, arg);
    if (ret != 0 || !ptr) {
        return ret;
    }

    uint32_t status = 0;
    memcpy(&status, nvos + 28, sizeof(status));
    if (status != 0) {
        return ret;
    }

    if (cmd == RM_NVPCF_GET_ABS_LIMITS && psize >= 230u * 4u) {
        const uint32_t *dw = (const uint32_t *)(uintptr_t)ptr;
        uint32_t max_mw = dw[185];
        uint32_t base_mw = dw[226];
        if (base_mw >= 50000u && base_mw <= 250000u && max_mw > base_mw && max_mw <= 350000u) {
            pthread_mutex_lock(&g_lock);
            g_base_mw = base_mw;
            g_max_mw = max_mw;
            pthread_mutex_unlock(&g_lock);
        }
    } else if (cmd == RM_NVPCF_GET_POWER_MODE_INFO && psize >= 72u) {
        const uint32_t *u = (const uint32_t *)(uintptr_t)ptr;
        const int32_t *s = (const int32_t *)(uintptr_t)ptr;
        const uint8_t *b = (const uint8_t *)(uintptr_t)ptr;
        if (u[4] == 0u && u[5] == NVPCF_DSM_2X_GET_DYNAMIC_CASE) {
            uint32_t boost = (b[68] == 1u && s[8] > 0) ? (uint32_t)s[8] : 0u;
            pthread_mutex_lock(&g_lock);
            g_stock_boost_mw = boost;
            pthread_mutex_unlock(&g_lock);
        }
    }

    return ret;
}
