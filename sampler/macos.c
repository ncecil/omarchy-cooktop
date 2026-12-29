// Darwin counters for the shared sampler. Never shell out or request privileges.
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <poll.h>
#include <stdint.h>
#include <string.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

uint64_t cook_hz(void) {
    // proc_taskinfo uses Mach absolute time, including on Apple silicon.
    mach_timebase_info_data_t time;
    mach_timebase_info(&time);
    return 1000000000ULL * time.denom / time.numer;
}
uint64_t cook_page(void) { return getpagesize(); }
uint64_t cook_cpus(void) { return sysconf(_SC_NPROCESSORS_ONLN); }

// The app connects cooktop-vm's stdout to this sampler's stdin. Drain whole
// frames, retaining only the newest one. Slow or dead guests never block the
// host sample. A partial or oversized line cannot become the next sample.
uint64_t cook_guests(uint8_t *out, size_t cap) {
    static uint8_t frame[16384];
    static size_t used;
    struct pollfd fd = { .fd = STDIN_FILENO, .events = POLLIN };
    size_t latest = 0;
    uint8_t buf[4096];
    for (int i=0; i<16 && poll(&fd,1,0)>0 && (fd.revents & POLLIN); i++) {
        ssize_t n = read(fd.fd,buf,sizeof buf);
        if (n <= 0) break;
        for (ssize_t k=0; k<n; k++) {
            if (buf[k]=='\n') {
                latest = used < sizeof frame && used <= cap ? used : 0;
                memcpy(out,frame,latest);
                used = 0;
            } else if (used < sizeof frame) {
                frame[used++] = buf[k];
            }
        }
    }
    return latest;
}

int32_t cook_cpu(uint64_t *out, size_t len) {
    host_cpu_load_info_data_t cpu;
    mach_msg_type_number_t n = HOST_CPU_LOAD_INFO_COUNT;
    host_t host = mach_host_self();
    kern_return_t rc = host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&cpu, &n);
    mach_port_deallocate(mach_task_self(), host);
    if (len < 2 || rc != KERN_SUCCESS) return 0;
    out[0] = 0;
    for (int i = 0; i < CPU_STATE_MAX; i++) out[0] += cpu.cpu_ticks[i];
    out[1] = cpu.cpu_ticks[CPU_STATE_IDLE];
    return 1;
}

int32_t cook_memory(uint64_t *out, size_t len) {
    uint64_t total;
    size_t size = sizeof total;
    if (len < 2 || sysctlbyname("hw.memsize",&total,&size,NULL,0)) return 0;
    vm_statistics64_data_t vm;
    mach_msg_type_number_t n = HOST_VM_INFO64_COUNT;
    host_t host = mach_host_self();
    kern_return_t rc = host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &n);
    mach_port_deallocate(mach_task_self(), host);
    if (rc != KERN_SUCCESS) return 0;
    // Exclude file cache and purgeable pages. Count the compressor's physical pages.
    uint64_t used = (uint64_t)vm.internal_page_count + vm.wire_count + vm.compressor_page_count;
    if (used < vm.purgeable_count) return 0;
    used = (used - vm.purgeable_count) * cook_page();
    out[0] = (used < total ? used : total) / 1048576;
    out[1] = total / 1048576;
    return 1;
}

uint64_t cook_pids(int32_t *out, size_t cap) {
    int bytes = proc_listpids(PROC_UID_ONLY,getuid(),out,(int)(cap * sizeof *out));
    return bytes > 0 ? bytes / sizeof *out : 0;
}

// Parent, start in Unix microseconds, CPU ticks, RSS pages, optional read+write
// bytes, name length, cwd length. A denied cwd or I/O query needn't lose the row.
int32_t cook_process(uint64_t pid, uint64_t *out, size_t len, uint8_t *name,
                     size_t namesize, uint8_t *cwd, size_t pathsize) {
    struct proc_taskallinfo info;
    if (len < 7 || !pid || pid == (uint64_t)getpid() ||
        proc_pidinfo((int)pid,PROC_PIDTASKALLINFO,0,&info,sizeof info) != sizeof info ||
        info.pbsd.pbi_uid != getuid()) return 0;
    struct proc_bsdinfo *b = &info.pbsd;
    out[0] = b->pbi_ppid;
    out[1] = b->pbi_start_tvsec * 1000000 + b->pbi_start_tvusec;
    out[2] = info.ptinfo.pti_total_user + info.ptinfo.pti_total_system;
    out[3] = info.ptinfo.pti_resident_size / cook_page();
    struct rusage_info_v2 usage;
    out[4] = proc_pid_rusage((int)pid,RUSAGE_INFO_V2,(rusage_info_t *)&usage)
        ? UINT64_MAX : usage.ri_diskio_bytesread + usage.ri_diskio_byteswritten;
    const char *label = b->pbi_name[0] ? b->pbi_name : b->pbi_comm;
    out[5] = strnlen(label,b->pbi_name[0] ? sizeof b->pbi_name : sizeof b->pbi_comm);
    if (out[5] > namesize) return 0;
    memcpy(name,label,out[5]);
    struct proc_vnodepathinfo paths;
    out[6] = 0;
    if (proc_pidinfo((int)pid,PROC_PIDVNODEPATHINFO,0,&paths,sizeof paths) == sizeof paths) {
        size_t n = strnlen(paths.pvi_cdir.vip_path,sizeof paths.pvi_cdir.vip_path);
        if (n <= pathsize) {
            memcpy(cwd,paths.pvi_cdir.vip_path,n);
            out[6] = n;
        }
    }
    return 1;
}

// KERN_PROCARGS2 returns argc, a padded executable path, argv, then environment.
// Skip oversized or incomplete records rather than scanning argv for a marker.
static size_t arguments(uint64_t pid, void *out, size_t cap, int environment) {
    int mib[] = {CTL_KERN,KERN_PROCARGS2,(int)pid};
    char data[65536];
    size_t n = sizeof data;
    int argc;
    if (sysctl(mib,3,data,&n,NULL,0) || n <= sizeof argc || n >= sizeof data) return 0;
    memcpy(&argc,data,sizeof argc);
    if (argc < 1) return 0;
    char *end = data+n, *argv = data+sizeof argc;
    while (argv < end && *argv) ++argv;
    while (argv < end && !*argv) ++argv;
    char *p = argv;
    for (int i = 0; i < argc; ++i) {
        p = memchr(p,0,end-p);
        if (!p) return 0;
        ++p;
    }
    size_t size = environment ? end-p : p-argv;
    if (size > cap) size = cap;
    memcpy(out,environment ? p : argv,size);
    return size;
}

size_t cook_environment(uint64_t pid, char *data, size_t cap) {
    return arguments(pid,data,cap,1);
}

uint64_t cook_arguments(uint64_t pid, uint8_t *out, size_t cap) {
    return arguments(pid,out,cap,0);
}

// Claude Code on macOS records the local "ps -o lstart=" timestamp.
int32_t cook_started(uint64_t start, const char *stamp, size_t len) {
    time_t sec = start / 1000000;
    struct tm local;
    char buf[32];
    return len && localtime_r(&sec,&local) &&
        strftime(buf,sizeof buf,"%a %b %e %T %Y",&local) == len && !memcmp(stamp,buf,len);
}

// Apple GPUs share system memory. Only the device-wide utilization is available.
static io_service_t device;
int32_t cook_init(void) {
    device = IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("IOAccelerator"));
    return device != IO_OBJECT_NULL;
}

uint64_t cook_gpu(uint64_t since, uint64_t *out, size_t len) {
    (void)since;
    if (!device || len < 3) return 0;
    CFTypeRef stats = IORegistryEntryCreateCFProperty(device,CFSTR("PerformanceStatistics"),NULL,0);
    if (!stats) return 0;
    int busy = -1;
    if (CFGetTypeID(stats) == CFDictionaryGetTypeID()) {
        CFTypeRef value = CFDictionaryGetValue(stats,CFSTR("Device Utilization %"));
        if (value && CFGetTypeID(value) == CFNumberGetTypeID())
            CFNumberGetValue(value,kCFNumberIntType,&busy);
    }
    CFRelease(stats);
    if (busy < 0 || busy > 100) return 0;
    out[0] = busy;
    out[1] = out[2] = 0;
    return 3;
}
