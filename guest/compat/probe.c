/* Freestanding Win32 compatibility probe. No CRT or Windows SDK required. */
typedef unsigned long DWORD;
typedef unsigned short USHORT;
typedef int BOOL;
typedef void *HANDLE;
__declspec(dllimport) HANDLE __stdcall GetCurrentProcess(void);
__declspec(dllimport) BOOL __stdcall IsWow64Process2(HANDLE, USHORT *, USHORT *);
__declspec(dllimport) __declspec(noreturn) void __stdcall ExitProcess(DWORD);
__declspec(dllimport) HANDLE __stdcall GetStdHandle(DWORD);
__declspec(dllimport) BOOL __stdcall WriteFile(HANDLE,const void *,DWORD,DWORD *,void *);
static void say(const char *s,DWORD n) {
    DWORD count=0; WriteFile(GetStdHandle((DWORD)-11),s,n,&count,0);
}
void __cdecl entry(void) {
    USHORT process=0xffff,native=0xffff;
    if (!IsWow64Process2(GetCurrentProcess(),&process,&native)) ExitProcess(10);
    if (native!=0xaa64) ExitProcess(11);
#if defined(_M_IX86)
    if (process!=0x014c) ExitProcess(12);
    const char msg[]="x86 Win32 execution OK\r\n";
#elif defined(_M_X64)
    /* Some ARM64 Windows versions report UNKNOWN for x64 emulation. */
    if (process!=0x8664 && process!=0) ExitProcess(12);
    const char msg[]="x64 Win32 execution OK\r\n";
#elif defined(_M_ARM64)
    if (process!=0) ExitProcess(12);
    const char msg[]="ARM64 Win32 execution OK\r\n";
#else
#error Unsupported target
#endif
    say(msg,sizeof(msg)-1);
    ExitProcess(42);
}
