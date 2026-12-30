// 依赖调用方提供的 SMC 和风扇读写函数，测试使用内存替身。
#pragma once

// Apple Silicon 的 3 是系统热管理，1 才是手动。未知值不可接管。
static int system_managed(int mode) { return mode == 0 || mode == 3; }

static int restore_auto(int fan) {
    int mode = fan_mode(fan);
    if (system_managed(mode)) return 0;
    if (mode != 1 || set_auto(fan)) return -1;
    return system_managed(fan_mode(fan)) ? 0 : -1;
}

static int cmd_set(int fan, int rpm, int adjust) {
    double mn, mx;
    if (fan_limits(fan, &mn, &mx) || rpm < mn || rpm > mx) return 1;
    int mode = fan_mode(fan);
    if (adjust ? mode != 1 : !system_managed(mode)) return 1;
    if (mode != 1 && set_manual(fan)) return 4;
    if (fan_mode(fan) != 1 || write_target(fan, rpm)) {
        if (mode != 1 && restore_auto(fan)) return 3;
        return 1;
    }
    return 0;
}

static int release_curve(unsigned *owned) {
    for (int attempt = 0; attempt < 3 && *owned; ++attempt) {
        for (int i = 0; i < 10; ++i) {
            unsigned bit = 1u << i;
            if (!(*owned & bit)) continue;
            if (!restore_auto(i)) *owned &= ~bit;
        }
        if (*owned) usleep(100000);
    }
    return *owned ? 3 : 0;
}

static volatile sig_atomic_t stopping;
static void stop_curve(int sig) { (void)sig; stopping = 1; }

// stdin 是应用持有的管道。退出、崩溃或用户停止时 EOF 唤醒 poll，恢复自动模式。
// 独立读取 CPU 温度，不依赖界面刷新间隔或主线程响应。
static int cmd_curve(const char *sensor, int low, int high, int count, int slope_tenths) {
    if ((strcmp(sensor, "TCMb") && strcmp(sensor, "TCXC")) ||
        low < 40 || low > 75 || high < low + 5 || high > 90 ||
        count < 1 || count > 10 || slope_tenths < 5 || slope_tenths > 15) return 2;
    struct stat st;
    if (fstat(STDIN_FILENO, &st) || !S_ISFIFO(st.st_mode)) return 2;
    int ok = 0;
    if (smc_number("FNum", &ok) != count || !ok) return 1;
    double mn[10], mx[10], last[10] = {0};
    for (int i = 0; i < count; ++i) {
        if (!system_managed(fan_mode(i)) || fan_limits(i, &mn[i], &mx[i])) return 1;
    }
    signal(SIGTERM, stop_curve);
    signal(SIGHUP, stop_curve);
    signal(SIGINT, stop_curve);
    unsigned owned = 0;
    int status = 1;
    struct pollfd control = {STDIN_FILENO, POLLIN, 0};
    while (!stopping) {
        int event = poll(&control, 1, 0);
        if (event != 0) { status = event < 0 ? 1 : 0; break; }
        double temp = smc_number(sensor, &ok);
        if (!ok || !isfinite(temp) || temp < 5 || temp >= 95) break;
        if (temp <= low) {
            if (release_curve(&owned)) break;
        } else if (owned || temp >= low + 1) {
            double x = fmin(1, (temp - low) / (high - low));
            double fraction = x + (slope_tenths - 10) / 10.0 * x * (1 - x);
            for (int i = 0; i < count; ++i) {
                unsigned bit = 1u << i;
                int active = (owned & bit) != 0;
                int mode = fan_mode(i);
                if (active && system_managed(mode)) { status = 4; goto finish; }
                if (active ? mode != 1 : !system_managed(mode)) goto finish;
                double target = mn[i] + (mx[i] - mn[i]) * fraction;
                if (active && fabs(last[i] - target) < 50 && (fraction < 1 || last[i] == target)) continue;
                if (!active) {
                    // 仅请求正常的手动模式。固件拒绝或系统接管时退出，不覆盖热管理。
                    if (set_manual(i)) { status = 4; goto finish; }
                    owned |= bit;
                    if (fan_mode(i) != 1) { status = 4; goto finish; }
                }
                if (write_target(i, target)) goto finish;
                last[i] = target;
            }
        }
        event = poll(&control, 1, 2000);
        if (event != 0) { status = event < 0 ? 1 : 0; break; }
    }
finish:
    if (release_curve(&owned)) return 3;
    return status;
}
