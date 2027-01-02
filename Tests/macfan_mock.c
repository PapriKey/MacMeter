// Link-time substitutes for all IOKit entry points used by macfan. Shared
// state allows the supervisor to observe a worker's last write after SIGKILL.
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <unistd.h>
#include <sys/mman.h>
#include <fcntl.h>

typedef struct { int pid, flag, mode[2]; float rpm[2], temp; int reject, fault; } State;
enum { REJECT_AUTO = 1, FAIL_AUTO_READ_ONCE = 2 };
static State *s;
uint32_t IOServiceGetMatchingService(uint32_t port, void *arg) { return 1; }
void *IOServiceMatching(const char *name) { return (void*) 1; }
int IOServiceOpen(uint32_t dev, uint32_t task, uint32_t type, uint32_t *out) {
    int fd = open("mock.bin", O_RDWR);
    if (fd < 0) abort();
    s = mmap(NULL, sizeof(State), PROT_READ|PROT_WRITE, MAP_SHARED, fd, 0);
    if (s == MAP_FAILED) abort();
    close(fd);
    *out = 42;
    return 0;
}
int IOServiceClose(uint32_t id) { return 0; }
int IOObjectRelease(uint32_t id) { return 0; }
int IOConnectCallStructMethod(uint32_t conn, uint32_t selector, unsigned char *in, size_t n,
                              unsigned char *out, size_t *len) {
    if (conn != 42 || n != 80 || *len != 80) abort();
    char k[] = {in[3], in[2], in[1], in[0], 0};
    int fan = k[1] - '0';
    int mode = (fan == 0 || fan == 1) && !strcmp(k+2, "Md");
    int scalar = mode || !strcmp(k,"Ftst") || !strcmp(k,"FNum");
    float val = 0;
    if (!strcmp(k, "TCMb")) val = s->temp;
    else if (!strcmp(k, "FNum")) val = 2;
    else if (!strcmp(k, "Ftst")) val = s->flag;
    else if (mode) val = s->mode[fan];
    else if (fan < 0 || fan > 1) goto absent;
    else if (!strcmp(k+2,"Mn")) val = 2317;
    else if (!strcmp(k+2,"Mx")) val = 6800;
    else if (!strcmp(k+2,"Tg") || !strcmp(k+2,"Ac")) val = s->rpm[fan];
    else goto absent;
    if (in[42] == 9) {
        out[28] = scalar ? 1 : 4;
        memcpy(out+32, scalar ? " 8iu" : " tlf", 4);
    } else if (in[42] == 5) {
        if (mode && val == 3 && s->fault == FAIL_AUTO_READ_ONCE) {
            s->fault = 0;
            out[40] = 0x86;
            return 0;
        }
        if (scalar) out[48] = val;
        else memcpy(out+48, &val, 4);
    } else if (in[42] == 6) {
        if (mode && in[48] == 1 && s->reject && !s->flag) { out[40] = 0x82; return 0; }
        if (mode && in[48] == 0 && s->fault == REJECT_AUTO) { out[40] = 0x86; return 0; }
        if (mode) s->mode[fan] = in[48] ? 1 : 3;
        else if (!strcmp(k,"Ftst")) s->flag = in[48];
        else if (!strcmp(k+2,"Tg")) memcpy(&s->rpm[fan],in+48,4);
        else abort();
        s->pid = getpid();
    } else abort();
    return 0;
absent:
    out[40] = 0x84;
    return 0;
}
