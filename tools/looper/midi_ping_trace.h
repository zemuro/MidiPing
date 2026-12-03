// SPDX-License-Identifier: MIT
// One diagnostic child per exchange. Callbacks only publish bounded records.
typedef struct {
    LARGE_INTEGER tick;
    const char *event;
    DWORD value;
    LONG ready;
} MidiTraceEvent;
static MidiTraceEvent traceEvents[256];
static volatile LONG traceCount;
static LARGE_INTEGER traceOrigin,traceFrequency;
typedef void (CALLBACK *TraceInputProc)(HMIDIIN,UINT,DWORD_PTR,DWORD_PTR,DWORD_PTR);
static TraceInputProc traceNext;
static void traceEvent(const char *event,DWORD value) {
    LONG i=InterlockedIncrement(&traceCount)-1;
    if (i>=ARRAYSIZE(traceEvents)) return;
    MidiTraceEvent *e=&traceEvents[i];
    QueryPerformanceCounter(&e->tick);
    e->event=event; e->value=value;
    InterlockedExchange(&e->ready,1);
}
static void CALLBACK traceCallback(HMIDIIN h,UINT msg,DWORD_PTR instance,DWORD_PTR p1,DWORD_PTR p2) {
    if ((msg==MIM_LONGDATA || msg==MIM_LONGERROR) && p1)
        traceEvent(msg==MIM_LONGDATA?"MIM_LONGDATA":"MIM_LONGERROR",((MIDIHDR *)p1)->dwBytesRecorded);
    traceNext(h,msg,instance,p1,p2);
}
MMRESULT WINAPI traceInputOpen(LPHMIDIIN h,UINT id,DWORD_PTR callback,DWORD_PTR instance,DWORD flags) {
    traceNext=(TraceInputProc)callback;
    QueryPerformanceFrequency(&traceFrequency);
    QueryPerformanceCounter(&traceOrigin);
    traceEvent("open-in",id);
    MMRESULT r=midiInOpen(h,id,(DWORD_PTR)traceCallback,instance,flags);
    traceEvent("open-in-result",r);
    return r;
}
MMRESULT WINAPI midiPingStartInput(HMIDIIN h) {
    if (traceNext) traceEvent("start-in",0);
    MMRESULT r=midiInStart(h);
    if (traceNext) traceEvent("start-in-result",r);
    // Allow WinMM to deliver the first SysEx reply after a cold input open.
    if (r==MMSYSERR_NOERROR) Sleep(3);
    return r;
}
MMRESULT WINAPI traceSend(HMIDIOUT h,LPMIDIHDR hdr,UINT size) {
    traceEvent("send",hdr->dwBufferLength);
    MMRESULT r=midiOutLongMsg(h,hdr,size);
    traceEvent("send-result",r); return r;
}
MMRESULT WINAPI traceReset(HMIDIIN h) {
    traceEvent("reset-in",0);
    return midiInReset(h);
}
const char *midi_callback_trace(void) {
    static char text[8192];
    size_t used=0;
    LONG count=InterlockedCompareExchange(&traceCount,0,0);
    for (LONG i=0;i<count && i<ARRAYSIZE(traceEvents);i++) {
        MidiTraceEvent *e=&traceEvents[i];
        if (!InterlockedCompareExchange(&e->ready,0,0)) continue;
        long long us=(e->tick.QuadPart-traceOrigin.QuadPart)*1000000/traceFrequency.QuadPart;
        int n=snprintf(text+used,sizeof(text)-used,"%lld us %s %lu\r\n",us,e->event,e->value);
        if (n<0 || (size_t)n>=sizeof(text)-used) break;
        used+=n;
    }
    return text;
}
