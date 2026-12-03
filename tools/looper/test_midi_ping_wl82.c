// SPDX-License-Identifier: MIT
// Exercise the GUI backup worker with a simulated WL82 and real file publication.
#include <assert.h>
#include <stdio.h>
#include "midi_ping_window.c"
void midi_set_english(int enabled) { (void)enabled; }

static unsigned launches, reads, resets, closes;
static BOOL corrupt;
const char *midi_ping(unsigned i,unsigned o) { abort(); }
static BOOL responds;
static unsigned quickCalls;
static UINT portOffset;
static BOOL fakeLocation(BOOL incoming,UINT id,UsbPort *usb) {
    if (id>=2) return FALSE;
    *usb=(UsbPort){0};
    usb->port=(incoming?id:1-id)+1+portOffset;
    return TRUE;
}
int midi_quick_identity(unsigned i,unsigned o) {
    assert(i<2 && o==1-i);
    ++quickCalls;
    return responds && i==1;
}
int midi_named_identity(void) { return 0; }
const char *midi_last_report(void) { return ""; }
static UINT simulatedPorts, enumerations;
BOOL midi_catalog_refresh(void) { ++enumerations; return TRUE; }
UINT midi_catalog_count(BOOL dir) { return simulatedPorts; }
BOOL midi_catalog_name(BOOL dir,UINT i,WCHAR *name) {
    if (i>=simulatedPorts) return FALSE;
    return SUCCEEDED(StringCchCopyW(name,MAXPNAMELEN,L"USB-Midi"));
}
DWORD midi_send_recovery(UINT i) { abort(); }
DWORD midi_find_disk(void *s) { return ERROR_NOT_FOUND; }
void br25_digest(const BYTE *b,size_t n,char hex[65]) { memset(hex,'0',64); hex[64]=0; }
DWORD midi_scsi_open(void *selection,USHORT pid,DWORD *stage,void **ctx) {
    assert(pid==0x8057 && ((DiskSelection *)selection)->wantedPid==pid);
    *stage=2; *ctx=&reads; return 0;
}
DWORD midi_wl82_launch(void *ctx) { assert(ctx==&reads); ++launches; return 0; }
void midi_scsi_close(void *ctx) { assert(ctx==&reads); ++closes; }
DWORD midi_wl82_read(void *ctx,BYTE *bytes,DWORD size,BOOL compare,DWORD *id,Progress notify,void *window) {
    assert(ctx==&reads && size==(1u<<20) && compare==(reads%2));
    ++reads;
    if (compare) {
        assert(*id==0xef4014 && bytes[size-1]==0xa5);
        if (corrupt) return ERROR_CRC;
    } else {
        *id=0xef4014;
        memset(bytes,0xa5,size);
    }
    return 0;
}
DWORD midi_scsi_exchange(void *ctx,const BYTE *cmd,BYTE clen,BYTE *reply,DWORD size,BOOL out) {
    WIN32_FILE_ATTRIBUTE_DATA file;
    assert(ctx==&reads && clen==16 && cmd[0]==0xfc && cmd[1]==0x0c && !out);
    assert(GetFileAttributesExW(backupPath,GetFileExInfoStandard,&file) && file.nFileSizeLow==(1u<<20));
    ++resets;
    return ERROR_DEVICE_NOT_CONNECTED;
}
static void finishScan(HWND h) {
    MSG msg;
    ULONGLONG limit=GetTickCount64()+3000;
    while (!PeekMessageW(&msg,h,SCAN_DONE,SCAN_DONE,PM_REMOVE)) {
        assert(GetTickCount64()<limit);
        Sleep(1);
    }
    windowProc(h,msg.message,msg.wParam,msg.lParam);
}
static void checkPortChanges(void) {
    HWND h=CreateWindowW(L"STATIC",L"",WS_OVERLAPPED,0,0,200,100,NULL,NULL,NULL,NULL);
    assert(h);
    inBox=control(h,L"COMBOBOX",L"",CBS_DROPDOWNLIST,INPUT_BOX);
    outBox=control(h,L"COMBOBOX",L"",CBS_DROPDOWNLIST,OUTPUT_BOX);
    assert(inBox && outBox);
    backupButton=control(h,L"BUTTON",L"",0,BACKUP);
    WCHAR caption[64];
    uiEnglish=TRUE;
    applyLanguage();
    GetWindowTextW(backupButton,caption,ARRAYSIZE(caption));
    assert(!wcscmp(caption,L"Save SPI NOR…"));
    romReport[0]=0;
    appendReturnResult(TRUE,"ASCII  TEST_001",121);
    assert(wcsstr(romReport,L"Identifier: TEST_001") && wcsstr(romReport,L"result code 121"));
    romReport[0]=0;
    uiEnglish=FALSE;
    applyLanguage();
    GetWindowTextW(backupButton,caption,ARRAYSIZE(caption));
    assert(!wcscmp(caption,L"Сохранить SPI NOR…"));
    hint=control(h,L"STATIC",L"",0,0);
    nandButton=control(h,L"BUTTON",L"",0,NAND_ID);
    canBackup=TRUE; backupPid=0x2542;
    ready();
    GetWindowTextW(hint,caption,ARRAYSIZE(caption));
    assert(!wcscmp(caption,L"Устройство в Mask ROM (BR25)."));
    assert(IsWindowEnabled(backupButton) && !(GetWindowLongW(nandButton,GWL_STYLE)&WS_VISIBLE));
    lostTempoIdentity=TRUE;
    ready();
    assert(GetWindowLongW(nandButton,GWL_STYLE)&WS_VISIBLE);
    lostTempoIdentity=FALSE; standaloneRom=TRUE;
    ready();
    assert(GetWindowLongW(nandButton,GWL_STYLE)&WS_VISIBLE);
    uiEnglish=TRUE; backupPid=0x8057;
    ready();
    GetWindowTextW(hint,caption,ARRAYSIZE(caption));
    assert(!wcscmp(caption,L"Device in Mask ROM (WL82)."));
    assert(!(GetWindowLongW(nandButton,GWL_STYLE)&WS_VISIBLE));
    uiEnglish=FALSE; standaloneRom=FALSE; canBackup=FALSE;
    UINT initial=enumerations;
    portLocation=fakeLocation;
    simulatedPorts=2;
    busy=TRUE;
    windowProc(h,WM_DEVICECHANGE,DBT_DEVNODES_CHANGED,0);
    windowProc(h,WM_TIMER,PORT_CHANGE_TIMER,0);
    assert(portsPending && enumerations==initial);
    busy=FALSE;
    windowProc(h,WM_DEVICECHANGE,DBT_DEVNODES_CHANGED,0);
    windowProc(h,WM_DEVICECHANGE,DBT_DEVNODES_CHANGED,0);
    windowProc(h,WM_TIMER,PORT_CHANGE_TIMER,0);
    windowProc(h,WM_TIMER,PORT_CHANGE_TIMER,0);
    Port rx,tx;
    assert(!portsPending && enumerations==initial+1 && portIndex(inBox,0)==0 && portIndex(outBox,0)==0);
    finishScan(h);
    assert(selection(inBox,&rx) && rx.id==1 && selection(outBox,&tx) && tx.id==0);
    assert(selectedUsb.port==2);
    // Different hardware, same WinMM names and indices.
    portOffset=3;
    windowProc(h,WM_DEVICECHANGE,DBT_DEVNODES_CHANGED,0);
    windowProc(h,WM_TIMER,PORT_CHANGE_TIMER,0);
    assert(busy && !selection(inBox,&rx) && !selection(outBox,&tx));
    finishScan(h);
    assert(selectedUsb.port==5 && selection(inBox,&rx) && selection(outBox,&tx));
    // A confirmed RUN_APP return also restores empty controls without a PnP event.
    returnedUsb=selectedUsb; returnedIn=1; returnedOut=0;
    SendMessageW(inBox,CB_SETCURSEL,-1,0); SendMessageW(outBox,CB_SETCURSEL,-1,0);
    unsigned previousCalls=quickCalls;
    windowProc(h,DONE,0,(LPARAM)"");
    assert(!returnedUsb.port && selection(inBox,&rx) && rx.id==1 && selection(outBox,&tx) && tx.id==0);
    assert(quickCalls==previousCalls);
    simulatedPorts=0;
    windowProc(h,WM_DEVICECHANGE,DBT_DEVNODES_CHANGED,0);
    windowProc(h,WM_TIMER,PORT_CHANGE_TIMER,0);
    assert(!selection(inBox,&rx) && !selection(outBox,&tx));
    DestroyWindow(h);
    portLocation=locatePort;
    puts("MIDI device changes: arrival, removal, debounce and busy deferral passed");
}
int main(void) {
    UINT in,out;
    UsbPort device;
    simulatedPorts=3;
    assert(!findStartupPair(fakeLocation,&in,&out,&device,NULL,NULL) && quickCalls==2);
    responds=TRUE;
    assert(findStartupPair(fakeLocation,&in,&out,&device,NULL,NULL) && in==1 && out==0 && device.port==2 && quickCalls==4);
    unsigned attempts=0;
    UsbPort target={.port=1};
    assert(!findStartupPair(fakeLocation,&in,&out,&device,&target,&attempts) && attempts==1);
    target.port=2;
    assert(findStartupPair(fakeLocation,&in,&out,&device,&target,&attempts) && in==1 && out==0 && attempts==2);
    simulatedPorts=0;
    canBackup=TRUE; backupPid=0x2542;
    assert(!nandAvailable());
    lostTempoIdentity=TRUE;
    assert(nandAvailable());
    lostTempoIdentity=FALSE; canBackup=FALSE;
    Port previous={7,L"SMC-PAD"};
    ReturnPorts candidates={0};
    UINT selected=0;
    countReturnedPort(&candidates,&previous,7,L"Other");
    countReturnedPort(&candidates,&previous,8,L"SMC-PAD");
    countReturnedPort(&candidates,&previous,9,L"Third");
    assert(candidates.total==3 && selectReturnedPort(candidates,&previous,&selected) && selected==8);
    assert(!selectReturnedPort(candidates,NULL,&selected));
    candidates=(ReturnPorts){0};
    for (UINT i=6;i<=8;i++) countReturnedPort(&candidates,&previous,i,L"SMC-PAD");
    assert(selectReturnedPort(candidates,&previous,&selected) && selected==7);
    previous.id=15;
    candidates=(ReturnPorts){0};
    for (UINT i=6;i<=8;i++) countReturnedPort(&candidates,&previous,i,L"SMC-PAD");
    assert(!selectReturnedPort(candidates,&previous,&selected));
    appendReturnResult(TRUE,"ASCII  FM-1_1990..................",121);
    assert(wcsstr(romReport,L"Педаль вернулась в штатный режим.")==romReport);
    assert(wcsstr(romReport,L"FM-1_1990\r\n\r\nТехнические детали\r\nRUN_APP · SCSI · код результата 121"));
    romReport[0]=0;
    appendReturnResult(FALSE,NULL,0);
    assert(wcsstr(romReport,L"не подтверждён") && !wcsstr(romReport,L"Педаль вернулась"));
    romReport[0]=0;
    checkPortChanges();
    WCHAR tmp[MAX_PATH];
    assert(GetTempPathW(ARRAYSIZE(tmp),tmp));
    assert(SUCCEEDED(StringCchPrintfW(backupPath,ARRAYSIZE(backupPath),L"%lsMidiPing-WL82-%lu-%llu.bin",tmp,GetCurrentProcessId(),GetTickCount64())));
    assert(GetFileAttributesW(backupPath)==INVALID_FILE_ATTRIBUTES);
    standaloneRom=TRUE;
    backupPid=0x8057;
    corrupt=TRUE;
    backupWorker(NULL);
    assert(!resets && GetFileAttributesW(backupPath)==INVALID_FILE_ATTRIBUTES);
    corrupt=FALSE;
    backupWorker(NULL);
    assert(resets==1 && wcsstr(romReport,L"SHA-256"));
    assert(wcsstr(romReport,L"совпадений IN/OUT: 0/0 · попыток Ping: 0"));
    backupWorker(NULL); // Existing destination must survive and suppress RUN_APP.
    assert(resets==1 && launches==3 && reads==6 && closes==3);
    assert(DeleteFileW(backupPath));
    puts("WL82 GUI backup: mismatch, verified publication, disconnect and name collision passed");
    return 0;
}
