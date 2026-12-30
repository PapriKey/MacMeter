// 依赖调用方提供的 SMC 和风扇读写函数，测试使用内存替身。
#pragma once

static int release_curve(unsigned *owned) {
    for (int attempt = 0; attempt < 3 && *owned; ++attempt) {
        for (int i = 0; i < 10; ++i) {
            unsigned bit = 1u << i;
            if (!(*owned & bit)) continue;
            if (!set_auto(i) && manual_state(i) == 0) *owned &= ~bit;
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
        if (manual_state(i) != 0 || fan_limits(i, &mn[i], &mx[i])) return 1;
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
                if (manual_state(i) != active) goto finish;
                double target = mn[i] + (mx[i] - mn[i]) * fraction;
                if (active && fabs(last[i] - target) < 50 && (fraction < 1 || last[i] == target)) continue;
                if (!active) {
                    if (set_manual(i)) goto finish;
                    owned |= bit;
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
