// Small Linux/NVML ABI adapter. No external SDK or hard dependency on NVIDIA.
#include <stdint.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>
#include <dlfcn.h>

uint64_t cook_hz(void) { return sysconf(_SC_CLK_TCK); }
uint64_t cook_page(void) { return sysconf(_SC_PAGESIZE); }
uint64_t cook_cpus(void) { return sysconf(_SC_NPROCESSORS_ONLN); }
size_t cook_environment(uint64_t pid, char *data, size_t cap) {
    char path[64];
    snprintf(path,sizeof path,"/proc/%llu/environ",(unsigned long long)pid);
    FILE *fp=fopen(path,"re");
    if (!fp) return 0;
    size_t n=fread(data,1,cap,fp);
    fclose(fp);
    return n;
}

int32_t cook_owned(uint64_t pid) {
    if (pid == (uint64_t)getpid()) return 0;
    char path[40];
    snprintf(path, sizeof path, "/proc/%llu", (unsigned long long)pid);
    struct stat st;
    return stat(path, &st) == 0 && st.st_uid == getuid();
}

typedef struct { unsigned gpu, memory; } utilization;
typedef struct { uint64_t total, free, used; } memory;
typedef struct { unsigned pid; uint64_t at; unsigned sm, mem, enc, dec; } sample;
static void *dev;
static int (*rates)(void *, utilization *);
static int (*info)(void *, memory *);
static int (*samples)(void *, sample *, unsigned *, uint64_t);

int32_t cook_init(void) {
    void *lib = dlopen("libnvidia-ml.so.1", RTLD_LOCAL | RTLD_NOW);
    if (!lib) return 0;
    int (*init)(void) = dlsym(lib,"nvmlInit_v2");
    int (*device)(unsigned, void **) = dlsym(lib,"nvmlDeviceGetHandleByIndex_v2");
    rates = dlsym(lib,"nvmlDeviceGetUtilizationRates");
    info = dlsym(lib,"nvmlDeviceGetMemoryInfo");
    samples = dlsym(lib,"nvmlDeviceGetProcessUtilization");
    return init && device && rates && !init() && !device(0, &dev);
}

// [busy, used bytes, capacity, pid, SM, timestamp, ...]. Caller checks init.
uint64_t cook_gpu(uint64_t since, uint64_t *out, size_t len) {
    utilization u;
    if (len < 3 || !dev || !rates || rates(dev,&u)) return 0;
    memory m;
    out[0] = u.gpu;
    if (info && !info(dev,&m)) { out[1] = m.used; out[2] = m.total; }
    else { out[1] = out[2] = 0; }
    sample data[1024];
    unsigned n = 1024;
    if (!samples || samples(dev,data,&n,since) || n > 1024) return 3;
    size_t j = 3;
    for (unsigned i = 0; i < n && j + 3 <= len; ++i) {
        out[j++] = data[i].pid;
        out[j++] = data[i].sm;
        out[j++] = data[i].at;
    }
    return j;
}
