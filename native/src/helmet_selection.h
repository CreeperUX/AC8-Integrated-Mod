// AC8 builds 25201480, 26002268, 26581806 and 27079173. SelectTarget(bool bForcedSelect, LiveGameObject*
// OverrideTarget, bool bForceBroadcast). Only the player release call site is
// eligible; automatic, scripted and weapon-change calls retain stock behavior.
#include <intrin.h>
namespace helmet {
// Per build: image identity, SelectTarget's RVA, and the release call site's RVA (the call ends at site+0x14, its
// return address). Build 26002268's were found from 25201480's code by masked signatures (one match each),
// 26581806's from the 2026-12 binary and 27079173's from the 2026-12-21 binary the same way (one match each, rel32
// self-consistent), and the component offsets (0x1ae8, 0x750, 0x870) are unchanged in all builds' reflected layouts.
struct Build {DWORD stamp,image;uintptr_t select,site;};
constexpr Build builds[]={
    {0x6AA0E27D,0x2195A000,0x7296f40,0x7d630cc},  // Steam build 25201480
    {0x6AD2D0A7,0x215A2000,0x7283700,0x7d529cc},  // Steam build 26002268
    {0x6AF3D2BA,0x215F4000,0x728e490,0x7d6edac},  // Steam build 26581806 (2026-12 update)
    {0x6B0FA083,0x217A4000,0x7287250,0x7d65e9c},  // Steam build 27079173 (2026-12-21 update)
};
inline const Build* build_for(DWORD stamp,DWORD image){
    for(const auto& b:builds)if(b.stamp==stamp&&b.image==image)return &b;
    return nullptr;
}
uintptr_t select_rva=builds[0].select, release_return_rva=builds[0].site+0x14;  // the running build's after install
struct Snapshot {uintptr_t pawn=0,component=0,selected=0,candidate=0;uint64_t tick=0;};
Snapshot snapshot; // Written and consumed only on the verified game thread.
using Select=uintptr_t(__fastcall*)(uintptr_t,bool,uintptr_t,bool);
Select original=nullptr;
bool supported=false;
// Whole instructions, no relative branch or RIP-relative memory operand.
// Include movss xmm0,[rcx+0x6fc] so a 14-byte absolute jump never splits it.
constexpr unsigned char entry_bytes[]={0x48,0x89,0x5c,0x24,0x18,0x55,0x57,0x41,0x57,0x48,0x83,0xec,0x20,
    0xf3,0x0f,0x10,0x81,0xfc,0x06,0x00,0x00};
bool install_absolute(unsigned char* target,void* detour,Select& trampoline_out) {
    if(memcmp(target,entry_bytes,sizeof(entry_bytes))!=0)return false;
    constexpr size_t jump_size=14,copy_size=sizeof(entry_bytes),size=copy_size+jump_size;
    auto trampoline=static_cast<unsigned char*>(VirtualAlloc(nullptr,size,MEM_RESERVE|MEM_COMMIT,PAGE_READWRITE));
    if(!trampoline)return false;
    auto jump=[](unsigned char* dst,const void* to){
        const unsigned char opcode[]={0xff,0x25,0,0,0,0};
        memcpy(dst,opcode,sizeof(opcode));memcpy(dst+6,&to,sizeof(to));
    };
    memcpy(trampoline,target,copy_size);jump(trampoline+copy_size,target+copy_size);
    DWORD protection=0;
    if(!VirtualProtect(trampoline,size,PAGE_EXECUTE_READ,&protection)){VirtualFree(trampoline,0,MEM_RELEASE);return false;}
    FlushInstructionCache(GetCurrentProcess(),trampoline,size);
    if(!VirtualProtect(target,copy_size,PAGE_EXECUTE_READWRITE,&protection)){VirtualFree(trampoline,0,MEM_RELEASE);return false;}
    // Publish the callable original before the entry point becomes reachable.
    trampoline_out=reinterpret_cast<Select>(trampoline);
    jump(target,detour);memset(target+jump_size,0x90,copy_size-jump_size);
    FlushInstructionCache(GetCurrentProcess(),target,copy_size);
    DWORD ignored=0;VirtualProtect(target,copy_size,protection,&ignored);
    return true;
}

// Never dereference a cached target unless it is still in the engine-owned
// candidate array. Check owner and selected state again at the actual key event.
bool current_member(const Snapshot& s,uintptr_t component) {
    __try {
        if(!s.candidate||s.component!=component||s.pawn!=aircraft.load())return false;
        if(*reinterpret_cast<uintptr_t*>(s.pawn+0x1ae8)!=component)return false;
        if(*reinterpret_cast<uintptr_t*>(component+0x750)!=s.selected)return false;
        auto data=*reinterpret_cast<const uintptr_t**>(component+0x870);
        auto count=*reinterpret_cast<const int*>(component+0x878);
        if(!data||count<0||count>4096)return false;
        for(int i=0;i<count;++i)if(data[i]==s.candidate)return true;
    } __except(EXCEPTION_EXECUTE_HANDLER) {return false;}
    return false;
}
uintptr_t dispatch(uintptr_t caller,uintptr_t component,bool forced,uintptr_t target,bool broadcast) {
    const auto base=reinterpret_cast<uintptr_t>(GetModuleHandleW(nullptr));
    if(caller==base+release_return_rva && !forced && !target && !broadcast &&
       on_bridge_thread() && helmet_enabled.load() && enabled.load() && active.load() &&
       !game_paused.load() && !gaze_active.load() && !context_suspended.load() &&
       foreground_is_game() && GetTickCount64()-snapshot.tick<=100 &&
       current_member(snapshot,component)) {
        target=snapshot.candidate;
        snapshot={}; // One use; a second event needs a new game-thread sample.
        const auto result=original(component,forced,target,broadcast);
        log_line("HMD_SELECT requested=%llX selected=%llX accepted=%d",
            static_cast<unsigned long long>(target),static_cast<unsigned long long>(result),result==target);
        return result;
    }
    return original(component,forced,target,broadcast);
}
uintptr_t __fastcall select(uintptr_t component,bool forced,uintptr_t target,bool broadcast) {
    return dispatch(reinterpret_cast<uintptr_t>(_ReturnAddress()),component,forced,target,broadcast);
}
bool install() {
    auto base=reinterpret_cast<unsigned char*>(GetModuleHandleW(nullptr));
    const unsigned char caller[]={0x48,0x8b,0x8b,0xe8,0x1a,0,0,0x45,0x33,0xc9,0x45,0x33,0xc0,0x33,0xd2,0xe8};
    auto* nt=reinterpret_cast<const IMAGE_NT_HEADERS64*>(base+reinterpret_cast<const IMAGE_DOS_HEADER*>(base)->e_lfanew);
    const Build* build=build_for(nt->FileHeader.TimeDateStamp,nt->OptionalHeader.SizeOfImage);
    bool match=false;
    if(build) {
        __try {match=memcmp(base+build->select,entry_bytes,sizeof(entry_bytes))==0 &&
            memcmp(base+build->site,caller,sizeof(caller))==0 &&
            *reinterpret_cast<const int32_t*>(base+build->site+0x10)==int32_t(build->select-(build->site+0x14));
        } __except(EXCEPTION_EXECUTE_HANDLER) {match=false;}
    }
    if(!match){log_line("HMD unavailable: selection signature mismatch; stock selection retained");return false;}
    select_rva=build->select;release_return_rva=build->site+0x14;
    auto status=MH_CreateHook(base+select_rva,reinterpret_cast<void*>(&select),reinterpret_cast<void**>(&original));
    if(status==MH_ERROR_MEMORY_ALLOC){
        supported=install_absolute(base+select_rva,reinterpret_cast<void*>(&select),original);
        log_line(supported?"HMD ready: absolute trampoline fallback (near allocation unavailable); F2 toggle":
            "HMD unavailable: absolute trampoline fallback failed; stock selection retained");
        return supported;
    }
    if(status!=MH_OK){log_line("HMD unavailable: create hook %s",MH_StatusToString(status));return false;}
    status=MH_EnableHook(base+select_rva);
    if(status!=MH_OK){MH_RemoveHook(base+select_rva);original=nullptr;log_line("HMD unavailable: enable hook %s",MH_StatusToString(status));return false;}
    supported=true;log_line("HMD ready: F2 toggles mouse-priority selection; original target-switch binding retained");return true;
}
}
