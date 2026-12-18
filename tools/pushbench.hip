// Written by GPT-6.3 Astra, 15 December 2026. Two gfx906 cards only. All pointers called peer_* are write targets only.
// hipcc -O3 --offload-arch=gfx906 pushbench.hip -o pushbench
#include <hip/hip_runtime.h>
#include <hip/hip_fp16.h>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <csignal>
#include <unistd.h>
#include <vector>
#if defined(__HIP_DEVICE_COMPILE__) && !defined(__gfx906__)
#error Only gfx906 is supported
#endif

using U = unsigned;
using L = unsigned long long;
static_assert(sizeof(U)==4 && sizeof(L)==8 && alignof(L)==8);
constexpr int N=2560, NP=N/2, HALF=NP/2, RCH=NP+1, HD=256, H=12, W=HD+2;
constexpr int FLAGS=256; // disjoint from all payloads, including raw writes
enum Kind { Sum, Moe, Att, Prefill, PfAtt, Raw, Ping };
enum Path { Host, Push, Bundle };
const char* kinds[]={"sum","moe","att","prefill","pf-att","write","flag"};
const char* paths[]={"host","push","bundle"};
struct Case {
    Kind kind;
    int rows, bytes; // payload incl. inline tags, one direction, separate flags excluded
    __host__ __device__ int count() const {
        if (kind==Raw) return bytes/4;
        if (kind==Ping) return 1;
        return rows*((kind==Att || kind==PfAtt) ? H*HD : N);
    }
};
struct Status { U error, bad; L ticks; };
struct Watch { Status* state; L limit; };
struct Box { U *flags, *data, *ag; };
struct Input { float *x, *parts, *weights, *logits, *gate; };
#define DEV __device__ __forceinline__

// The ONLY instructions with a foreign address. Never pass a peer_* to a load.
// The same algorithms also target the two portable mapped host buffers.
template<bool V=true> DEV void put32(U* peer_dst, U value) {
    if constexpr (V) *reinterpret_cast<volatile U*>(peer_dst)=value;
    else *peer_dst=value; // only the direct gather to host RAM
}
DEV void put64(L* peer_dst, L value) {
    *reinterpret_cast<volatile L*>(peer_dst)=value;
}

// Only the OWNER calls these on device memory. Fine-grained allocation, explicit
// vector loads on gfx906, no cached scalar hoisting. Do not infer PCIe atomicity.
template<bool P> DEV U get32(const U* local) {
    if constexpr (!P) return *reinterpret_cast<const volatile U*>(local);
    U v;
    asm volatile("global_load_dword %0, %1, off glc slc\n\ts_waitcnt vmcnt(0)"
                 : "=v"(v) : "v"(local) : "memory");
    return v;
}
template<bool P> DEV L get64(const L* local) {
    if constexpr (!P) return *reinterpret_cast<const volatile L*>(local);
    L v;
    asm volatile("global_load_dwordx2 %0, %1, off glc slc\n\ts_waitcnt vmcnt(0)"
                 : "=v"(v) : "v"(local) : "memory");
    return v;
}
// Same instruction as wall_clock64(), kept between the two protocol steps.
DEV L now_ticks() {
    L v;
    asm volatile("s_memrealtime %0\n\ts_waitcnt lgkmcnt(0)" : "=s"(v) :: "memory");
    return v;
}
DEV bool failed(Watch w) { return *(volatile U*)&w.state->error != 0; }
DEV bool stop(Watch w, L start, U code) {
    if (now_ticks()-start >= w.limit) {
        atomicOr(&w.state->error,code); // always local
        return true;
    }
    return failed(w);
}
template<bool P> DEV bool wait32(const U* local, U tag, Watch w, U code) {
    L start=now_ticks();
    while (get32<P>(local)!=tag) {
        if (stop(w,start,code)) return false;
        __builtin_amdgcn_s_sleep(1);
    }
    return true;
}
template<bool P> DEV U take(const L* local, U tag, Watch w) {
    L start=now_ticks();
    for (;;) {
        L v=get64<P>(local);
        if (U(v>>32)==tag) return U(v);
        if (stop(w,start,2)) return 0;
    }
}
DEV L tagged(U value, U tag) { return (L(tag)<<32)|value; }
DEV U pack(float2 v, Watch w) {
    if (!(fabsf(v.x)<=65504.f && fabsf(v.y)<=65504.f)) atomicOr(&w.state->error,4u);
    return __builtin_bit_cast(U,__floats2half2_rn(v.x,v.y));
}
DEV float2 unpack(U h) { return __half22float2(__builtin_bit_cast(__half2,h)); }
DEV float2 add(float2 a, float2 b) { return make_float2(a.x+b.x,a.y+b.y); }
DEV float sigmoid(float v) { return 1.f/(1.f+__expf(-v)); }
DEV int index1() { return blockIdx.x*blockDim.x+threadIdx.x; }
DEV int stride() { return blockDim.x*gridDim.x; }

// One new source pattern per invocation. Integer inputs exercise both FP16 roundings.
__host__ __device__ inline U pattern(U i, U tag, U g) {
    U x=i*0x9e3779b9u + tag*0x7f4a7c15u + g*0xd1b54a35u;
    x=(x^(x>>16))*0x85ebca6bu;
    return x^(x>>13);
}
__host__ __device__ inline int value(U i,U tag,U g) {
    return int(pattern(i,tag,g)&8191)-4096;
}
__host__ __device__ inline int partial(int i, int head, U tag, U g) {
    if (i==HD) return int((head+tag)%127); // same m, exp(0)=1
    if (i==HD+1) return g ? 3-int((head+tag)%3) : 1+int((head+tag)%3);
    return value(head*HD+i,tag,g);
}
__global__ void prepare(Input a, Case c, int g, U tag) {
    const bool att=c.kind==Att || c.kind==PfAtt;
    int n=att ? c.rows*2*H*W : c.count();
    for (int i=index1();i<n;i+=stride()) {
        if (c.kind==Raw) { reinterpret_cast<U*>(a.x)[i]=pattern(i,tag,g); continue; }
        if (att) {
            int h=i/W;
            if (c.kind==PfAtt) h=(h%(c.rows*H))/H*2*H+(h/(c.rows*H))*H+h%H;
            a.x[i]=float(partial(i%W,h,tag,g));
            continue;
        }
        float v=float(value(i,tag,g));
        a.x[i]=v;
        if (c.kind==Moe) {
            int t=i/N, j=i%N;
            for (int k=0;k<10;k++) {
                a.parts[(t*10+k)*N+j]=v+float(2*k-9);
                if (j==0) a.weights[t*10+k]=0.0625f;
            }
            a.parts[(c.rows*10+t)*N+j]=0.75f*v;
            if (j==0) a.logits[t*513+512]=0.f;
        }
    }
}
template<bool M> DEV float source(Input a,int T,int i) {
    if constexpr (!M) return a.x[i];
    int t=i/N, j=i%N;
    float s=0;
    #pragma unroll
    for (int k=0;k<10;k++) s=fmaf(a.weights[t*10+k],a.parts[(t*10+k)*N+j],s);
    return fmaf(sigmoid(a.logits[t*513+512]),a.parts[(T*10+t)*N+j],s);
}
template<bool M> DEV float2 pair_at(Input a,int T,int p) {
    return make_float2(source<M>(a,T,2*p),source<M>(a,T,2*p+1));
}

// kernels.cu:904-963, NCARD=2, W=1. Same per-row split, padding, two hops and output.
template<bool P,bool M> __global__ void ring(Input a, int T,int g,U tag,Box local,Box peer_out,Watch w) {
    int tid=index1(), n=stride();
    L* ag=reinterpret_cast<L*>(local.ag);
    for (int e=tid;e<T*HALF;e+=n) {
        int t=e/HALF, i=e%HALF;
        U h=pack(pair_at<M>(a,T,t*NP+g*HALF+i),w);
        put64(reinterpret_cast<L*>(peer_out.data)+t*RCH+i,tagged(h,tag));
    }
    for (int e=tid;e<T*HALF;e+=n) {
        int t=e/HALF, i=e%HALF, p=t*NP+(1-g)*HALF+i;
        U h=take<P>(reinterpret_cast<const L*>(local.data)+t*RCH+i,tag,w);
        if (failed(w)) return;
        float2 v=add(unpack(h),pair_at<M>(a,T,p));
        *reinterpret_cast<volatile L*>(ag+p)=tagged(pack(v,w),tag);
        put64(reinterpret_cast<L*>(peer_out.ag)+p,tagged(pack(v,w),tag));
    }
    for (int e=tid;e<T*NP;e+=n) {
        U h=take<P>(ag+e,tag,w);
        if (failed(w)) return;
        reinterpret_cast<float2*>(a.x)[e]=unpack(h);
    }
}

// One completion flag per block. Every writer fences before the leader publishes.
// Each receiving thread reads only its own card's mailbox, after the block barrier.
DEV bool exchange_block(U* local, U* peer_flag, U tag, Watch w) {
    __shared__ int ok;
    __threadfence_system();
    __syncthreads();
    if (threadIdx.x==0) {
        put32(peer_flag,tag);
        ok=wait32<true>(local,tag,w,8);
        __threadfence_system();
    }
    __syncthreads();
    return ok;
}
// One hop per 256 pairs of half-rows. Send the first addend rounded and
// the second at full precision. Both devices reproduce the original order.
template<bool M> __global__ void bundled(Input a,int T,int g,U tag,Box local,Box peer_out,Watch w) {
    int e=index1(), t=e/HALF, i=e%HALF, p=t*NP+g*HALF+i, q=t*NP+(1-g)*HALF+i;
    U first=0;
    float2 second{};
    if (e<T*HALF) {
        first=pack(pair_at<M>(a,T,p),w);
        second=pair_at<M>(a,T,q);
        put32(peer_out.data+e,first);
        put64(reinterpret_cast<L*>(peer_out.ag)+e,__builtin_bit_cast(L,second));
    }
    if (!exchange_block(local.flags+blockIdx.x,peer_out.flags+blockIdx.x,tag,w) || e>=T*HALF) return;
    float2 b=__builtin_bit_cast(float2,get64<true>(reinterpret_cast<const L*>(local.ag)+e));
    float2 c=unpack(get32<true>(local.data+e));
    auto out=reinterpret_cast<float2*>(a.x);
    out[p]=unpack(pack(add(unpack(first),b),w));
    out[q]=unpack(pack(add(c,second),w));
}

DEV void merge(Input a,float* out,int t,int h,int i,int g,const float* own,
               float m,float z,float acc) {
    float m2=own[HD], z2=own[HD+1], a2=own[i], mx=fmaxf(m,m2);
    float w1=m==-INFINITY?0.f:__expf(m-mx), w2=m2==-INFINITY?0.f:__expf(m2-mx);
    float gate=a.gate[((t*2*H+g*H+h)*2+1)*HD+i];
    out[(t*H+h)*HD+i]=(w1*acc+w2*a2)/(w1*z+w2*z2)*sigmoid(gate);
}
// k_att_merge, one block per head and row. B replaces 258 tags with one flag.
template<bool P, bool B> __global__ __launch_bounds__(HD)
void attention(Input a,float* out,int g,U tag,Box local,Box peer_out,Watch w) {
    int t=blockIdx.y,h=blockIdx.x,i=threadIdx.x, b=t*H+h, off=b*W;
    const float* src=a.x+(t*2*H+(1-g)*H+h)*W;
    const float* own=a.x+(t*2*H+g*H+h)*W;
    auto send=[&](int k) {
        U v=__float_as_uint(src[k]);
        if constexpr (B) put32(peer_out.data+off+k,v);
        else put64(reinterpret_cast<L*>(peer_out.data)+off+k,tagged(v,tag));
    };
    send(i);
    if (!i) { send(HD); send(HD+1); }
    if constexpr (B)
        if (!exchange_block(local.flags+b,peer_out.flags+b,tag,w)) return;
    auto read_local=[&](int k) {
        if constexpr (B) return __uint_as_float(get32<true>(local.data+off+k));
        return __uint_as_float(take<P>(reinterpret_cast<const L*>(local.data)+off+k,tag,w));
    };
    float m=read_local(HD), z=read_local(HD+1), v=read_local(i);
    if (!failed(w)) merge(a,out,t,h,i,g,own,m,z,v);
}

// pf_ring_plan_direct(2,g): pack, send, signal/wait, gather, signal/wait, out.
// The production D2H copy for Host is issued separately, always to pinned RAM.
__global__ void pf_pack(const float2* x,U* send,int n,Watch w) {
    for (int e=index1();e<n;e+=stride()) send[e]=pack(x[e],w);
}
template<bool P> __global__ void pf_gather(const float2* x,int n,int off,Box local,Box peer_out,Watch w) {
    if (failed(w)) return;
    for (int e=index1();e<n;e+=stride()) {
        U v;
        if constexpr (P) v=get32<true>(local.data+e);
        else v=local.data[e];
        U h=pack(add(unpack(v),x[off+e]),w);
        local.ag[off+e]=h;
        put32<P>(peer_out.ag+off+e,h);
    }
    if constexpr (P) __threadfence_system();
}
template<bool P> __global__ void pf_out(float2* x,int n,Box local,Watch w) {
    if (failed(w)) return;
    for (int e=index1();e<n;e+=stride()) {
        if constexpr (P) x[e]=unpack(get32<true>(local.ag+e));
        else x[e]=unpack(local.ag[e]);
    }
}
template<bool P> __global__ __launch_bounds__(HD)
void pf_attention(Input a,float* out,int C,int g,const U* local,Watch w) {
    if (failed(w)) return;
    int t=blockIdx.x,h=blockIdx.y,i=threadIdx.x, off=(t*H+h)*W;
    const float* own=a.x+g*C*H*W+off;
    auto read_local=[&](int k) {
        if constexpr (P) return __uint_as_float(get32<true>(local+off+k));
        return __uint_as_float(local[off+k]);
    };
    merge(a,out,t,h,i,g,own,read_local(HD),read_local(HD+1),read_local(i));
}
__global__ void signal_flag(U* peer_flag,U tag,Watch w) {
    if (failed(w)) return;
    __threadfence_system();
    put32(peer_flag,tag);
    __threadfence_system();
}
template<bool P> __global__ void await_flag(const U* local,U tag,Watch w,U code) {
    if (!failed(w)) wait32<P>(local,tag,w,code);
    __threadfence_system();
}
// Pure simultaneous writes. No polling, packing, receiving or reduction in this kernel.
__global__ void write_only(const U* src,U* peer_dst,int n) {
    for (int e=index1();e<n;e+=stride()) put32(peer_dst+e,src[e]);
    __threadfence_system();
}
template<bool P> __global__ void ping(bool lead,const U* local,U* peer_flag,U tag,Watch w) {
    if (lead) {
        if (!wait32<P>(local+1,tag,w,32)) return; // respondent already running
        L start=now_ticks();
        put32(peer_flag,tag);
        __threadfence_system();
        if (!wait32<P>(local,tag,w,32)) return;
        w.state->ticks=now_ticks()-start;
    } else {
        put32(peer_flag+1,tag);
        __threadfence_system();
        if (!wait32<P>(local,tag,w,32)) return;
        put32(peer_flag,tag);
        __threadfence_system();
    }
}

// CPU reference, evaluated independently of both kernels. All operands are
// integers in [-4096,4095], intermediate magnitudes <=8192, ties to even.
int half_integer(int v) {
    int a=std::abs(v);
    int s=a>=4096 ? 4 : a>=2048 ? 2 : 1;
    int q=a/s, r=2*(a%s);
    int y=(q+(r>s || (r==s && (q&1))))*s;
    return v<0 ? -y : y;
}
U bits(float v) { U u; std::memcpy(&u,&v,4); return u; }
void reference(U* ref,Case c,int g,U tag) {
    int n=c.count();
    if (c.kind==Ping) { ref[0]=tag; return; }
    if (c.kind==Raw) {
        for (int i=0;i<n;++i) ref[i]=pattern(i,tag,1-g);
    } else if (c.kind==Att || c.kind==PfAtt) {
        for (int b=0;b<c.rows*H;++b) {
            int head=(b/H*2+g)*H+b%H;
            for (int i=0;i<W;++i) {
                int v=partial(i,head,tag,1-g);
                ref[n+b*W+i]=bits(float(v)); // received data including both metadata words
                if (i<HD) ref[b*HD+i]=bits((v+partial(i,head,tag,g))*0.125f);
            }
        }
    } else {
        for (int i=0;i<n;++i) {
            int first=c.kind==Prefill ? i>=n/2 : i%N>=N/2;
            int x=half_integer(value(i,tag,first));
            ref[i]=bits(float(half_integer(x+value(i,tag,1-first))));
        }
    }
}
// Launched on the owner after BOTH streams finished. ref is pinned CPU RAM.
template<bool P> __global__ void verify(Case c,bool bundle,const U* local_result,
                                        Box local,const U* ref,Status* status,U tag) {
    int n=c.count();
    U bad=0;
    for (int e=index1();e<n;e+=stride()) {
        U got;
        if (c.kind==Raw) got=get32<P>(local.data+e);
        else if (c.kind==Ping) got=get32<P>(local.flags);
        else got=local_result[e];
        bad+=got!=ref[e];
    }
    if (c.kind==Att || c.kind==PfAtt) {
        for (int e=index1();e<c.rows*H*W;e+=stride()) {
            if (c.kind==Att && !bundle)
                bad+=get64<P>(reinterpret_cast<const L*>(local.data)+e)!=tagged(ref[n+e],tag);
            else bad+=get32<P>(local.data+e)!=ref[n+e];
        }
    }
    if (bad) atomicAdd(&status->bad,bad); // local, outside timed region
}

using Clock=std::chrono::steady_clock;
const char* stage;
Case current{Sum,0,0};
Path route;
int device=-1;
U seq=0x7f800000u; // no earlier finite FP16 pair or FP32 payload can imitate a tag
bool use_host, use_peer, small;

__attribute__((format(printf,1,2))) void line(const char* fmt, ...) {
    va_list args;
    va_start(args,fmt);
    std::vprintf(fmt,args);
    va_end(args);
    std::putchar('\n');
    if (std::fflush(stdout)!=0) _exit(3);
}
[[noreturn]] void fail(const char* what,int at=0,int hip=0,U error=0,U bad0=0,U bad1=0) {
    line("{\"type\":\"error\",\"stage\":\"%s\",\"what\":\"%s\",\"line\":%d,\"hip\":%d,"
         "\"device\":%d,\"case\":\"%s\",\"rows\":%d,\"path\":\"%s\",\"tag\":%u,"
         "\"error_bits\":%u,\"bad\":[%u,%u]}",
         stage,what,at,hip,device,kinds[current.kind],current.rows,paths[route],seq,error,bad0,bad1);
    _exit(1); // no more launches or frees while either device may still be busy
}
#define CK(call) do { hipError_t rc_=(call); if (rc_!=hipSuccess) fail(hipGetErrorName(rc_),__LINE__,int(rc_)); } while(0)
#define LAUNCH(...) do { __VA_ARGS__; CK(hipGetLastError()); } while(0)
void select_gpu(int g) { device=g; CK(hipSetDevice(g)); }
void deadline(int) {
    static const char msg[]="{\"type\":\"error\",\"what\":\"process_timeout\"}\n";
    (void)!write(STDOUT_FILENO,msg,sizeof(msg)-1);
    _exit(124);
}

template<class T> T* local_alloc(size_t n) {
    T* p=nullptr;
    CK(hipMalloc(&p,n*sizeof(T)));
    return p;
}
U* pinned(size_t n,unsigned extra=0) {
    U* p=nullptr;
    CK(hipHostMalloc(&p,n*4,hipHostMallocPortable|hipHostMallocMapped|extra));
    std::memset(p,0,n*4);
    return p;
}
U* mailbox(size_t n) {
    void* ptr=nullptr;
    CK(hipExtMallocWithFlags(&ptr,n*4,hipDeviceMallocFinegrained));
    hipPointerAttribute_t a{};
    CK(hipPointerGetAttributes(&a,ptr));
    if (a.type!=hipMemoryTypeDevice || a.isManaged || a.device!=device ||
        a.devicePointer!=ptr || (reinterpret_cast<uintptr_t>(ptr)&7))
        fail("mailbox_owner_or_alignment");
    CK(hipMemset(ptr,0,n*4)); // owner only, before any sends
    return static_cast<U*>(ptr);
}

struct Card {
    int khz, can;
    hipStream_t stream;
    hipEvent_t begin,end;
    Watch watch;
    Input a;
    float* out;
    U *send, *ref, *host_ram, *inbox;
    int data_words, slot;
    Box box(Path path,int set) const {
        U* base=(path==Host ? host_ram : inbox)+set*slot;
        return {base,base+FLAGS,base+FLAGS+data_words};
    }
    void open(int g) {
        select_gpu(g);
        if (use_peer) CK(hipDeviceEnablePeerAccess(1-g,0));
        CK(hipStreamCreateWithFlags(&stream,hipStreamNonBlocking));
        CK(hipEventCreate(&begin));
        CK(hipEventCreate(&end));
        watch={local_alloc<Status>(1),L(khz)*500}; // kHz = ticks/ms, 500 ms (was 200 at first)
    }
    void allocate(int g,Case c) {
        select_gpu(g);
        int T=c.rows,n=c.count();
        bool att=c.kind==Att || c.kind==PfAtt;
        int meta=att ? T*H*W : 0;
        data_words=c.bytes/4;
        int ag_words=0;
        if (c.kind==Sum || c.kind==Moe) {
            data_words=2*16*RCH; // MAXT rows per set as in k_ring
            ag_words=2*16*N;
        }
        if (c.kind==Att) data_words=2*64*H*W; // ATT_ROWS per set
        if (c.kind==Prefill) { data_words=n/4; ag_words=n/2; }
        slot=(FLAGS+data_words+ag_words+31)&~31;
        host_ram=use_host ? pinned(2*slot) : nullptr;
        inbox=use_peer ? mailbox(2*slot) : nullptr;
        ref=pinned(n+meta);
        a.x=local_alloc<float>(att ? 2*meta : n);
        if (att) {
            a.gate=local_alloc<float>(4*n);
            CK(hipMemset(a.gate,0,4*n*sizeof(float)));
            out=local_alloc<float>(n);
        }
        if (c.kind==Moe) {
            a.parts=local_alloc<float>(11*n);
            a.weights=local_alloc<float>(10*T);
            a.logits=local_alloc<float>(513*T);
        }
        if (c.kind==Prefill) send=local_alloc<U>(n/4);
        CK(hipStreamSynchronize(nullptr));
    }
    void release(int g) {
        select_gpu(g);
        for (void* p : {a.x,a.parts,a.weights,a.logits,a.gate,out}) if (p) CK(hipFree(p));
        if (send) CK(hipFree(send));
        if (inbox) CK(hipFree(inbox));
        if (host_ram) CK(hipHostFree(host_ram));
        CK(hipHostFree(ref));
        a={}; out=nullptr; send=nullptr; inbox=nullptr; host_ram=nullptr; ref=nullptr;
    }
    void close(int g) {
        select_gpu(g);
        CK(hipFree(watch.state));
        CK(hipEventDestroy(begin));
        CK(hipEventDestroy(end));
        CK(hipStreamDestroy(stream));
        if (use_peer) CK(hipDeviceDisablePeerAccess(1-g));
    }
} cards[2]{};
U* gate=nullptr;
int grid(int n) { return std::min(4096,(n+255)/256); }

// Never pass the peer mailbox to a HIP copy. Only a pinned host destination
// (host_target) and a source belonging to the current GPU are legal here.
template<bool P> void enqueue(int g,int set,int leader) {
    Card& d=cards[g];
    Case c=current;
    Box local=d.box(route,set);
    Box peer_out=cards[1-g].box(route,set); // address calculation only
    auto s=d.stream;
    Input a=d.a;
    Watch w=d.watch;
    int T=c.rows, n=c.count();
    switch (c.kind) {
    case Sum: case Moe: {
        int blocks=route==Bundle ? grid(T*HALF) : std::max(4,std::min(40,grid(T*HALF)));
        if (route==Bundle) {
            if (c.kind==Moe) LAUNCH(bundled<true><<<blocks,256,0,s>>>(a,T,g,seq,local,peer_out,w));
            else LAUNCH(bundled<false><<<blocks,256,0,s>>>(a,T,g,seq,local,peer_out,w));
        } else if (c.kind==Moe)
            LAUNCH(ring<P,true><<<blocks,256,0,s>>>(a,T,g,seq,local,peer_out,w));
        else LAUNCH(ring<P,false><<<blocks,256,0,s>>>(a,T,g,seq,local,peer_out,w));
        break;
    }
    case Att:
        if (route==Bundle)
            LAUNCH(attention<true,true><<<dim3(H,T),HD,0,s>>>(a,d.out,g,seq,local,peer_out,w));
        else LAUNCH(attention<P,false><<<dim3(H,T),HD,0,s>>>(a,d.out,g,seq,local,peer_out,w));
        break;
    case Prefill: case PfAtt: {
        auto send_piece=[&](const U* src,int off,int words,int f) {
            if constexpr (P) {
                LAUNCH(write_only<<<grid(words),256,0,s>>>(src,peer_out.data+off,words));
            } else {
                U* host_target=cards[1-g].box(Host,set).data+off;
                CK(hipMemcpyAsync(host_target,src,words*4,hipMemcpyDeviceToHost,s));
            }
            LAUNCH(signal_flag<<<1,1,0,s>>>(peer_out.flags+f,seq,w));
        };
        auto wait_piece=[&](int f) {
            LAUNCH(await_flag<P><<<1,1,0,s>>>(local.flags+f,seq,w,16));
        };
        if (c.kind==Prefill) {
            int m=n/4; // half the rows, in pairs
            float2* x=reinterpret_cast<float2*>(a.x);
            LAUNCH(pf_pack<<<grid(m),256,0,s>>>(x+g*m,d.send,m,w));
            send_piece(d.send,0,m,0);
            wait_piece(0);
            LAUNCH(pf_gather<P><<<grid(m),256,0,s>>>(x,m,(1-g)*m,local,peer_out,w));
            LAUNCH(signal_flag<<<1,1,0,s>>>(peer_out.flags+1,seq,w));
            wait_piece(1);
            LAUNCH(pf_out<P><<<grid(2*m),256,0,s>>>(x,2*m,local,w));
        } else {
            int m=T*H*W/4;
            const U* src=reinterpret_cast<const U*>(a.x)+(1-g)*4*m;
            for (int j=0;j<4;++j) send_piece(src+j*m,j*m,m,j);
            for (int j=0;j<4;++j) wait_piece(j);
            LAUNCH(pf_attention<P><<<dim3(T,H),HD,0,s>>>(a,d.out,T,g,local.data,w));
        }
        break;
    }
    case Raw:
        LAUNCH(write_only<<<grid(n),256,0,s>>>(reinterpret_cast<U*>(a.x),peer_out.data,n));
        break;
    case Ping:
        LAUNCH(ping<P><<<1,1,0,s>>>(g==leader,local.flags,peer_out.flags,seq,w));
        break;
    }
}

struct Trial { double gpu, wall, rtt; };
Trial run_trial(Path path,int turn,int first,int leader) {
    route=path;
    ++seq;
    Case c=current;
    int set=turn&1;
    for (int g=0;g<2;++g) {
        select_gpu(g);
        auto& d=cards[g];
        CK(hipMemsetAsync(d.watch.state,0,sizeof(Status),d.stream));
        if (c.kind!=Ping) {
            int m=(c.kind==Att || c.kind==PfAtt) ? c.rows*2*H*W : c.count();
            LAUNCH(prepare<<<grid(m),256,0,d.stream>>>(d.a,c,g,seq));
        }
    }
    for (int g=0;g<2;++g) {
        select_gpu(g);
        CK(hipStreamSynchronize(cards[g].stream));
    }
    // Both queues wait on ONE mapped host word. No cross-device event subtraction.
    for (int i=0;i<2;++i) {
        int g=i^first;
        select_gpu(g);
        auto& d=cards[g];
        LAUNCH(await_flag<false><<<1,1,0,d.stream>>>(gate,seq,d.watch,1));
        CK(hipEventRecord(d.begin,d.stream));
        if (path==Host) enqueue<false>(g,set,leader);
        else enqueue<true>(g,set,leader);
        CK(hipEventRecord(d.end,d.stream));
    }
    auto t0=Clock::now();
    __atomic_store_n(gate,seq,__ATOMIC_RELEASE);
    for (int i=0;i<2;++i) {
        int g=i^first;
        select_gpu(g);
        CK(hipStreamSynchronize(cards[g].stream));
    }
    Trial result{0,std::chrono::duration<double,std::micro>(Clock::now()-t0).count(),0};
    Status stat[2]{};
    for (int g=0;g<2;++g) {
        select_gpu(g);
        auto& d=cards[g];
        CK(hipMemcpy(&stat[g],d.watch.state,sizeof(Status),hipMemcpyDeviceToHost));
        if (stat[g].error) fail(stat[g].error&4 ? "fp16_range":"kernel_timeout",0,0,stat[g].error);
        float ms=0;
        CK(hipEventElapsedTime(&ms,d.begin,d.end));
        if (!(ms>0 && std::isfinite(ms))) fail("event_time");
        result.gpu=std::max(result.gpu,double(ms)*1000);
        if (c.kind==Ping && g==leader) {
            if (!stat[g].ticks || stat[g].ticks>=d.watch.limit) fail("flag_time");
            result.rtt=1000.*stat[g].ticks/d.khz;
        }
    }
    for (int g=0;g<2;++g) {
        select_gpu(g);
        auto& d=cards[g];
        reference(d.ref,c,g,seq);
        const U* local=reinterpret_cast<const U*>((c.kind==Att || c.kind==PfAtt)?d.out:d.a.x);
        Box b=d.box(path,set);
        if (path==Host)
            LAUNCH(verify<false><<<grid(c.count()),256,0,d.stream>>>(c,false,local,b,d.ref,d.watch.state,seq));
        else
            LAUNCH(verify<true><<<grid(c.count()),256,0,d.stream>>>(c,path==Bundle,local,b,d.ref,d.watch.state,seq));
    }
    for (int g=0;g<2;++g) {
        select_gpu(g);
        auto& d=cards[g];
        CK(hipStreamSynchronize(d.stream));
        CK(hipMemcpy(&stat[g],d.watch.state,sizeof(Status),hipMemcpyDeviceToHost));
    }
    if (stat[0].bad || stat[1].bad) {
        device=stat[0].bad?0:1;
        fail("mismatch",0,0,0,stat[0].bad,stat[1].bad);
    }
    return result;
}

double quantile(std::vector<double> v,int pct) {
    std::sort(v.begin(),v.end());
    int n=int(v.size());
    if (pct==50) return (v[(n-1)/2]+v[n/2])*0.5;
    return v[(pct*n+99)/100-1];
}
struct Samples {
    std::vector<double> gpu, wall, rtt;
    void append(Trial t) {
        gpu.push_back(t.gpu); wall.push_back(t.wall); rtt.push_back(t.rtt);
    }
    void report(Path path,int leader) const {
        Case c=current;
        bool pack=path==Bundle;
        int bytes=pack ? c.rows*(c.kind==Att ? H*W*4 : N*3) : c.bytes;
        int flags=pack ? (c.kind==Att ? c.rows*H : grid(c.rows*HALF)) :
                  c.kind==Prefill ? 2 : c.kind==PfAtt ? 4 : 0;
        double med=quantile(gpu,50), rt=quantile(rtt,50);
        line("{\"type\":\"result\",\"stage\":\"%s\",\"case\":\"%s\",\"rows\":%d,\"path\":\"%s\","
             "\"bytes_per_dir\":%d,\"flags_per_dir\":%d,\"n\":%zu,\"bad\":[0,0],"
             "\"median_us\":%.6f,\"p95_us\":%.6f,\"wall_median_us\":%.6f,\"wall_p95_us\":%.6f,"
             "\"write_GBs_per_dir\":%.6f,\"leader\":%d,\"rtt_us\":%.6f,\"rtt_p95_us\":%.6f,\"half_rtt_us\":%.6f}",
             stage,kinds[c.kind],c.rows,paths[path],bytes,flags,gpu.size(),med,quantile(gpu,95),
             quantile(wall,50),quantile(wall,95),c.kind==Raw ? bytes/(1000*med) : 0.,
             c.kind==Ping ? leader : -1,rt,quantile(rtt,95),rt/2);
    }
};
void measure(Case c,int leader=0) {
    current=c;
    for (int g=0;g<2;++g) cards[g].allocate(g,c);
    int rounds=small ? 4 : (!use_peer ? 20 : c.rows>=96 ? 24 : 64);
    bool third=use_peer && !small && (c.kind==Sum || c.kind==Moe || c.kind==Att);
    std::vector<Path> order;
    if (use_host) order.push_back(Host);
    if (use_peer) order.push_back(Push);
    if (third) order.push_back(Bundle);
    int turns[3]{};
    Samples results[3];
    // Warm up both buffer sets, verify even these trials. ABBA, or ABCCBA
    // with an extra pair. Swap enqueue order on the return leg and next cycle.
    for (int cycle=-1;cycle<rounds/2;++cycle) {
        for (int back=0;back<2;++back) {
            for (int j=0;j<int(order.size());++j) {
                Path p=order[back ? order.size()-1-j : j];
                Trial t=run_trial(p,turns[p]++,back^((cycle+1)&1),leader);
                if (cycle>=0) results[p].append(t);
            }
        }
    }
    for (Path p:order) results[p].report(p,leader);
    for (int g=0;g<2;++g) cards[g].release(g);
}

int main(int argc,char** argv) {
    if (argc!=2 || (std::strcmp(argv[1],"info") && std::strcmp(argv[1],"host") &&
                    std::strcmp(argv[1],"push-small") && std::strcmp(argv[1],"all"))) {
        line("%s","{\"type\":\"error\",\"what\":\"usage: pushbench info|host|push-small|all\"}");
        return 2;
    }
    stage=argv[1];
    bool info=!std::strcmp(stage,"info");
    small=!std::strcmp(stage,"push-small");
    use_host=!small;
    use_peer=small || !std::strcmp(stage,"all");
    // Without this switch ROCr offers no fine-grained card memory over PCIe, and HIP then falls back SILENTLY
    // to coarse-grained, cached memory (rocdevice.cpp:2556, amd_gpu_agent.cpp:571).
    const char* fg=std::getenv("HSA_FORCE_FINE_GRAIN_PCIE");
    if (use_peer && !(fg && !std::strcmp(fg,"1"))) { line("%s","{\"type\":\"error\",\"what\":\"HSA_FORCE_FINE_GRAIN_PCIE=1 missing\"}"); return 2; }
    route=small ? Push : Host;
    int seconds=info ? 15 : small ? 20 : use_peer ? 200 : 100; // limits widened after the first run
    std::signal(SIGALRM,deadline);
    alarm(seconds);
    auto start=Clock::now();
    line("{\"type\":\"start\",\"stage\":\"%s\",\"timeout_s\":%d,\"wait_ms\":500}",stage,seconds);
    int n=0;
    CK(hipGetDeviceCount(&n));
    if (n!=2) fail("need_exactly_two_devices");
    for (int g=0;g<2;++g) {
        select_gpu(g);
        hipDeviceProp_t prop{};
        CK(hipGetDeviceProperties(&prop,g));
        if (std::strncmp(prop.gcnArchName,"gfx906",6) ||
            (prop.gcnArchName[6] && prop.gcnArchName[6]!=':')) fail("need_gfx906");
        auto& d=cards[g];
        CK(hipDeviceGetAttribute(&d.khz,hipDeviceAttributeWallClockRate,g));
        CK(hipDeviceCanAccessPeer(&d.can,g,1-g));
        line("{\"type\":\"device\",\"device\":%d,\"arch\":\"gfx906\",\"bus\":%d,"
             "\"wall_khz\":%d,\"can_access\":%d,\"peer_enabled_by_test\":false}",
             g,prop.pciBusID,d.khz,d.can);
        if (d.khz<=0) fail("wall_clock_unavailable");
        if ((info || use_peer) && !d.can) fail("peer_unavailable");
    }
    if (!info) {
        for (int g=0;g<2;++g) cards[g].open(g);
        select_gpu(0);
        gate=pinned(1,hipHostMallocCoherent);
        measure({Sum,1,N*4});
        for (int lead=0;lead<2;++lead) measure({Ping,0,4},lead);
        measure({Raw,1,N*4});
        if (!small) {
            for (int t=1;t<=16;++t) {
                if (t>1) measure({Sum,t,t*N*4});
                measure({Moe,t,t*N*4});
                measure({Att,t,t*H*W*8});
                if (t<=4 || t==16) {
                    if (t>1) measure({Raw,t,t*N*4});
                    measure({Raw,t,t*H*W*8});
                }
            }
            for (int c:{96,512,2048}) {
                measure({Prefill,c,c*N*2});
                measure({Raw,c,c*N*2});
                measure({PfAtt,c,c*H*W*4});
                measure({Raw,c,c*H*W*4});
            }
        }
        select_gpu(0);
        CK(hipHostFree(gate));
        for (int g=0;g<2;++g) cards[g].close(g);
    }
    line("{\"type\":\"done\",\"stage\":\"%s\",\"bad\":[0,0],\"elapsed_s\":%.4f}",
         stage,std::chrono::duration<double>(Clock::now()-start).count());
    alarm(0);
}
