// 无 IOKit 依赖，内存模拟双风扇、温度采样和应用退出。
#include <assert.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static double samples[8], targets[2];
static int reject = -1, reclaim, auto_mode, writes;
static int mode[2], step, fail_write, fail_auto, releases;
static double smc_number(const char *key, int *ok) {
    *ok = 1;
    if (!strcmp(key, "FNum")) return 2;
    return samples[step];
}
static int fan_mode(int i) { return mode[i]; }
static int fan_limits(int i, double *mn, double *mx) {
    *mn = 2000 + i * 100;
    *mx = 6000 + i * 100;
    return 0;
}
static int set_manual(int i) { if (i == reject) return -1; mode[i] = 1; return 0; }
static int set_auto(int i) { ++releases; mode[i] = fail_auto ? 1 : auto_mode; return fail_auto; }
static int write_target(int i, double t) { assert(mode[i] == 1); ++writes; targets[i] = t; return fail_write && i == 1; }
static int next_event(struct pollfd *fd, nfds_t n, int timeout) {
    assert(n == 1 && fd->fd == STDIN_FILENO);
    if (timeout > 0 && ++step == 1 && reclaim) mode[0] = 3;
    assert(step < 8);
    return samples[step] == 0;
}
#define poll next_event
#include "../Tools/fan_curve.h"

static int run_slope(double t1, double t2, int slope) {
    step = releases = 0;
    samples[0] = t1;
    samples[1] = t2;
    return cmd_curve("TCMb", 50, 80, 2, slope);
}
static int run(double t1, double t2) {
    return run_slope(t1, t2, 10);
}
int main(void) {
    int fd[2];
    assert(pipe(fd) == 0 && dup2(fd[0], STDIN_FILENO) == 0);
    assert(cmd_curve("TCMb", 80, 50, 2, 10) == 2);
    assert(cmd_curve("F0Tg", 50, 80, 2, 10) == 2);
    assert(run_slope(65, 0, 4) == 2 && run_slope(65, 0, 16) == 2);
    assert(run_slope(65, 0, 5) == 0 && targets[0] == 3500 && targets[1] == 3600);
    assert(run_slope(65, 0, 15) == 0 && targets[0] == 4500 && targets[1] == 4600);
    assert(run_slope(80, 0, 5) == 0 && targets[0] == 6000 && releases == 2);
    assert(run(49,50.5) == 0 && releases == 0);
    assert(run(65,0) == 0 && targets[0] == 4000 && targets[1] == 4100 && releases == 2);
    assert(run(85,48) == 0 && targets[0] == 6000 && releases == 2);
    assert(run(65,NAN) == 1 && releases == 2);
    assert(run(65,95) == 1 && releases == 2);
    mode[1] = 1;
    assert(run(65,0) == 1 && releases == 0 && mode[1] == 1);
    mode[1] = 0;
    mode[0] = 2;
    assert(run(65,0) == 1 && releases == 0);
    assert(cmd_set(0, 3000, 0) == 1);
    mode[0] = -1;
    assert(run(65,0) == 1 && releases == 0);
    mode[0] = mode[1] = auto_mode = 3;
    writes = 0;
    assert(run(49,0) == 0 && writes == 0 && releases == 0);
    assert(run(65,0) == 0 && writes == 2 && releases == 2 && mode[0] == 3 && mode[1] == 3);
    writes = 0;
    reject = 0;
    assert(run(65,0) == 4 && releases == 0 && writes == 0);
    reject = 1;
    assert(run(65,0) == 4 && releases == 1 && writes == 1 && mode[0] == 3);
    reject = -1;
    reclaim = 1;
    assert(run(65,70) == 4 && releases == 1 && mode[0] == 3 && mode[1] == 3);
    reclaim = 0;
    assert(cmd_set(0, 0, 0) == 1 && mode[0] == 3);
    assert(cmd_set(0, 3000, 0) == 0 && mode[0] == 1 && targets[0] == 3000);
    assert(cmd_set(0, 4000, 0) == 1 && targets[0] == 3000);
    assert(cmd_set(0, 4000, 1) == 0 && targets[0] == 4000);
    assert(restore_auto(0) == 0 && mode[0] == 3);
    assert(cmd_set(0, 4000, 1) == 1 && mode[0] == 3);
    mode[0] = mode[1] = auto_mode = 0;
    fail_write = 1;
    assert(run(65,0) == 1 && releases == 2 && !mode[0] && !mode[1]);
    fail_write = 0;
    fail_auto = 1;
    assert(run(65,0) == 3 && releases == 6);
    puts("Fan session and failover checks passed.");
}
