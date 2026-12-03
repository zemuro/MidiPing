// SPDX-License-Identifier: MIT
#define UNICODE
#define _UNICODE
#include <windows.h>
#include <dbt.h>
#include <mmsystem.h>
#include <wchar.h>
#include <process.h>
#include <stdio.h>
#include "midi_ping_trace.h"
#include "midi_ping_usb.h"
#include "midi_ping_backup.h"

extern const char *midi_ping(unsigned input, unsigned output);
extern int midi_named_identity(void);
extern void midi_set_english(int enabled);
extern int midi_quick_identity(unsigned input, unsigned output);
extern const char *midi_last_report(void);
enum { INPUT_BOX = 100, OUTPUT_BOX, PING, RESULT, ENTER_ROM, BACKUP, NAND_ID, DONE = WM_APP + 1, BACKUP_PROGRESS, SCAN_DONE };
enum { LANGUAGE_BOX = NAND_ID + 1 };
static HWND nandButton, languageBox;
static const WCHAR settingsKey[] = L"Software\\MidiPing";
static BOOL nandTask;
static BOOL lostTempoIdentity;
static HWND backupButton;
static BOOL canBackup,backupTask;
static BOOL standaloneRom;
static WCHAR backupPath[1024];
static HWND romButton;
static BOOL romTask, canEnter;
static UsbPort verified;
static USHORT backupPid;
static const WCHAR *backupFamily(void) { return family(0x4c4a,backupPid); }
static USB_DEVICE_DESCRIPTOR baseline;
static WCHAR usbReport[12288], romReport[12288];
static HWND inBox, outBox, ping, pong, details, hint;
static HWND inLabel, outLabel;
static HFONT font;
static WNDPROC editProc;
static BOOL busy;
static BOOL closing;
enum { PORT_CHANGE_TIMER = 1 };
static BOOL portsPending;
typedef struct { UINT id; WCHAR name[MAXPNAMELEN]; } Port;
static Port input, output;

static HWND control(HWND parent, LPCWSTR cls, LPCWSTR title, DWORD style, int id) {
    HWND h = CreateWindowW(cls, title, WS_CHILD | WS_VISIBLE | style, 0,0,0,0,
                           parent, (HMENU)(INT_PTR)id, GetModuleHandleW(NULL), NULL);
    SendMessageW(h, WM_SETFONT, (WPARAM)font, TRUE);
    return h;
}

extern BOOL midi_catalog_refresh(void);
extern UINT midi_catalog_count(BOOL);
extern BOOL midi_catalog_name(BOOL,UINT,WCHAR *);

static BOOL selection(HWND box, Port *port) {
    LRESULT i = SendMessageW(box, CB_GETCURSEL, 0, 0);
    if (i == CB_ERR) return FALSE;
    port->id = (UINT)SendMessageW(box, CB_GETITEMDATA, i, 0);
    SendMessageW(box, CB_GETLBTEXT, i, (LPARAM)port->name);
    return TRUE;
}

static void fill(HWND box, BOOL incoming) {
    Port previous;
    BOOL selected = selection(box, &previous);
    SendMessageW(box, CB_RESETCONTENT, 0, 0);
    UINT n = midi_catalog_count(incoming);
    for (UINT i = 0; i < n; ++i) {
        WCHAR name[MAXPNAMELEN];
        if (!midi_catalog_name(incoming, i, name)) continue;
        LRESULT at = SendMessageW(box, CB_ADDSTRING, 0, (LPARAM)name);
        if (at < 0) continue;
        SendMessageW(box, CB_SETITEMDATA, at, i);
        if (selected && previous.id == i && !wcscmp(previous.name,name))
            SendMessageW(box, CB_SETCURSEL, at, 0);
    }
}

static void matchOutput(void) {
    Port p;
    if (!selection(inBox, &p)) return;
    LRESULT match = CB_ERR, count = SendMessageW(outBox, CB_GETCOUNT, 0, 0);
    for (LRESULT i = 0; i < count; ++i) {
        WCHAR name[MAXPNAMELEN];
        SendMessageW(outBox, CB_GETLBTEXT, i, (LPARAM)name);
        if (!lstrcmpiW(name,p.name)) {
            if (match != CB_ERR) { match = CB_ERR; break; }
            match = i;
        }
    }
    SendMessageW(outBox, CB_SETCURSEL, match, 0);
}

static BOOL nandAvailable(void) {
    return canBackup && backupPid==0x2542 && (standaloneRom || lostTempoIdentity);
}
static void ready(void) {
    EnableWindow(languageBox,!busy);
    Port p;
    BOOL ok = selection(inBox,&p) && selection(outBox,&p);
    EnableWindow(ping, ok && !busy);
    EnableWindow(romButton, ok && canEnter && !busy);
    EnableWindow(backupButton,canBackup && !busy);
    EnableWindow(nandButton,nandAvailable() && !busy);
    if (!busy) SetWindowTextW(hint, ok ? L"" : UI_TEXT(L"Подключите педаль и выберите её вход и выход.", L"Connect the device and select its MIDI input and output."));
}

static BOOL resolvePair(UsbPort *p) {
    UsbPort out={0};
    return locatePort(TRUE,input.id,p) && locatePort(FALSE,output.id,&out) && sameUsb(p,&out);
}

static UsbPort scannedUsb;
static BOOL (*portLocation)(BOOL,UINT,UsbPort *)=locatePort;
static UsbPort selectedUsb, returnedUsb;
static UINT returnedIn,returnedOut;
static unsigned refreshRetries;
static WCHAR abLog[MAX_PATH];
static unsigned abTrial;
static void logProbe(const char *mode, UINT i, UINT o, const char *report) {
    if (!abLog[0]) return;
    FILE *f=_wfopen(abLog,L"ab");
    if (!f) return;
    fprintf(f,"[%s] IN=%u OUT=%u\r\n%s\r\n",mode,i,o,report);
    fclose(f);
}
static BOOL findStartupPair(BOOL (*locate)(BOOL,UINT,UsbPort *), UINT *inputId, UINT *outputId, UsbPort *device,
                            const UsbPort *target, unsigned *attempts) {
    UINT inputs=midi_catalog_count(TRUE), outputs=midi_catalog_count(FALSE);
    ULONGLONG deadline=GetTickCount64()+5000;
    for (UINT i=0;i<inputs && GetTickCount64()<deadline;i++) {
        UsbPort rx;
        if (!locate(TRUE,i,&rx)) continue;
        if (target && (rx.port!=target->port || _wcsicmp(rx.hub,target->hub))) continue;
        for (UINT o=0;o<outputs && GetTickCount64()<deadline;o++) {
            UsbPort tx;
            if (!locate(FALSE,o,&tx) || !sameUsb(&rx,&tx)) continue;
            if (attempts) ++*attempts;
            BOOL found=midi_quick_identity(i,o);
            logProbe(target?"return":"startup",i,o,midi_last_report());
            if (found) {
                *device=rx;
                *inputId=i; *outputId=o;
                return TRUE;
            }
        }
    }
    return FALSE;
}
static unsigned __stdcall scanStartup(void *window) {
    UINT in,out;
    if (findStartupPair(portLocation,&in,&out,&scannedUsb,NULL,NULL)) PostMessageW(window,SCAN_DONE,in,out);
    else PostMessageW(window,SCAN_DONE,(WPARAM)-1,0);
    return 0;
}

static LRESULT portIndex(HWND box, UINT id) {
    LRESULT count=SendMessageW(box,CB_GETCOUNT,0,0);
    for (LRESULT i=0;i<count;i++)
        if ((UINT)SendMessageW(box,CB_GETITEMDATA,i,0)==id) return i;
    return CB_ERR;
}

static void startPortScan(HWND h) {
    if (busy || !midi_catalog_count(TRUE) || !midi_catalog_count(FALSE)) return;
    uintptr_t thread=_beginthreadex(NULL,0,scanStartup,h,0,NULL);
    if (!thread) return;
    CloseHandle((HANDLE)thread);
    busy=TRUE;
    EnableWindow(inBox,FALSE); EnableWindow(outBox,FALSE);
    SetWindowTextW(hint,UI_TEXT(L"Поиск устройства по MIDI Ping…", L"Searching for a device with MIDI Ping…"));
    ready();
}

static BOOL choosePair(UINT in,UINT out,const UsbPort *device) {
    UsbPort rx,tx;
    LRESULT i=portIndex(inBox,in),o=portIndex(outBox,out);
    if (i==CB_ERR || o==CB_ERR || !portLocation(TRUE,in,&rx) || !sameUsb(&rx,device) ||
        !portLocation(FALSE,out,&tx) || !sameUsb(&tx,device)) return FALSE;
    SendMessageW(inBox,CB_SETCURSEL,i,0); SendMessageW(outBox,CB_SETCURSEL,o,0);
    selectedUsb=rx;
    return TRUE;
}

typedef struct { UsbPort wanted, found; USHORT wantedPid, foundPid; } DiskSelection;
int midi_match_disk(void *context, DWORD node) {
    DiskSelection *s=context;
    UsbPort p={0};
    if (!usbAncestor(node,&p)) return 0;
    USHORT pid=0;
    const WCHAR br[]=L"USB\\VID_4C4A&PID_2542\\", wl[]=L"USB\\VID_4C4A&PID_8057\\";
    if (!_wcsnicmp(p.instance,br,ARRAYSIZE(br)-1)) pid=0x2542;
    else if (!_wcsnicmp(p.instance,wl,ARRAYSIZE(wl)-1)) pid=0x8057;
    if (!pid || (s->wantedPid && pid!=s->wantedPid)) return 0;
    if (s->wanted.port && (p.port!=s->wanted.port || _wcsicmp(p.hub,s->wanted.hub))) return 0;
    s->found=p;
    s->foundPid=pid;
    return 1;
}
int midi_verify_output(void) {
    UsbPort p={0};
    return resolvePair(&p) && sameUsb(&p,&verified);
}
extern DWORD midi_send_recovery(UINT);
extern DWORD midi_find_disk(void *);
extern DWORD midi_scsi_open(void *,USHORT,DWORD *,void **);
extern DWORD midi_wl82_launch(void *);
extern DWORD midi_wl82_read(void *,BYTE *,DWORD,BOOL,DWORD *,Progress,void *);
extern void midi_scsi_close(void *);
extern DWORD midi_scsi_exchange(void *,const BYTE *,BYTE,BYTE *,DWORD,BOOL);

static void transition(void) {
    UsbPort p={0};
    USB_DEVICE_DESCRIPTOR d;
    if (!resolvePair(&p) || !sameUsb(&p,&verified)) {
        StringCchCopyW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"Выбранное устройство изменилось. Повторите Ping.", L"The selected device changed. Run Ping again.")); return;
    }
    HANDLE hub=openHub(&p);
    if (hub==INVALID_HANDLE_VALUE || !readDevice(hub,p.port,&d) || memcmp(&d,&baseline,sizeof d)) {
        if (hub!=INVALID_HANDLE_VALUE) CloseHandle(hub);
        StringCchCopyW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"Не удалось подтвердить исходное USB-устройство.", L"Could not verify the original USB device.")); return;
    }
    MMRESULT rc=midi_send_recovery(output.id);
    StringCchPrintfW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"Запрос перехода в ROM · Feribot: %ls\r\n", L"ROM entry request · Feribot: %ls\r\n"),rc==0?UI_TEXT(L"отправлен", L"sent"):rc==MMSYSERR_BADDEVICEID?UI_TEXT(L"порт изменился", L"port changed"):UI_TEXT(L"ошибка отправки", L"send failed"));
    if (rc!=MMSYSERR_BADDEVICEID) {
        ULONGLONG start=GetTickCount64();
        USHORT prevVid=0,prevPid=0;
        BOOL changed=FALSE;
        while (GetTickCount64()-start<20000) {
            Sleep(300);
            if (!readDevice(hub,p.port,&d) || (d.idVendor==baseline.idVendor && d.idProduct==baseline.idProduct)) {
                prevVid=prevPid=0; continue;
            }
            if (prevVid==d.idVendor && prevPid==d.idProduct) {
                WCHAR after[8192];
                usbText(hub,p.port,&d,after,ARRAYSIZE(after));
                StringCchCatW(romReport,ARRAYSIZE(romReport),after);
                const WCHAR *chip=family(d.idVendor,d.idProduct);
                StringCchCatW(romReport,ARRAYSIZE(romReport),chip?UI_TEXT(L"Семейство по USB ID Mask ROM: ", L"Mask ROM family by USB ID: "):UI_TEXT(L"Новый USB ID на том же порту. Семейство неизвестно.", L"New USB ID on the same port. Unknown family."));
                if (chip) StringCchCatW(romReport,ARRAYSIZE(romReport),chip);
                backupPid=d.idProduct;
                canBackup=d.idVendor==0x4c4a && (backupPid==0x2542 || backupPid==0x8057);
                changed=TRUE; break;
            }
            prevVid=d.idVendor; prevPid=d.idProduct;
        }
        if (!changed) StringCchCatW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"За 20 секунд новый USB ID на этом порту не подтверждён.", L"No new USB ID was confirmed on this port within 20 seconds."));
    }
    CloseHandle(hub);
}

static void progress(void *h,unsigned pass,unsigned percent) {
    PostMessageW((HWND)h,BACKUP_PROGRESS,pass,percent);
}
typedef struct {
    unsigned total, named;
    UINT last, namedId;
    BOOL originalIndex;
} ReturnPorts;

static void countReturnedPort(ReturnPorts *ports,const Port *previous,UINT index,const WCHAR *name) {
    ++ports->total;
    ports->last=index;
    if (previous && name && !wcscmp(previous->name,name)) {
        ++ports->named;
        ports->namedId=index;
        if (index==previous->id) ports->originalIndex=TRUE;
    }
}

static BOOL selectReturnedPort(ReturnPorts ports,const Port *previous,UINT *id) {
    if (previous && ports.originalIndex) *id=previous->id;
    else if (previous && ports.named==1) *id=ports.namedId;
    else if (!previous && ports.total==1) *id=ports.last;
    else return FALSE;
    return TRUE;
}

static ReturnPorts returnedPorts(BOOL incoming,const Port *previous) {
    ReturnPorts ports={0};
    for (UINT i=0;i<midi_catalog_count(incoming);i++) {
        UsbPort p={0};
        if (!locatePort(incoming,i,&p) || p.port!=verified.port || _wcsicmp(p.hub,verified.hub)) continue;
        if (!standaloneRom && !sameUsb(&p,&verified)) continue;
        WCHAR name[MAXPNAMELEN];
        countReturnedPort(&ports,previous,i,midi_catalog_name(incoming,i,name)?name:NULL);
    }
    return ports;
}
static void appendReturnResult(BOOL confirmed,const char *report,DWORD scsiCode) {
    if (confirmed) {
        StringCchCatW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"Педаль вернулась в штатный режим. Подтверждено по MIDI Ping.", L"The device returned to normal mode. Confirmed by MIDI Ping."));
        const char *name=report ? strstr(report,"ASCII  ") : NULL;
        if (name) {
            name+=7;
            size_t n=strcspn(name,"\r\n");
            while (n && name[n-1]=='.') --n;
            WCHAR identity[256];
            int count=n && n<ARRAYSIZE(identity) ? MultiByteToWideChar(CP_UTF8,0,name,(int)n,identity,ARRAYSIZE(identity)-1) : 0;
            if (count) {
                identity[count]=0;
                StringCchCatW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"\r\nИдентификатор: ", L"\r\nIdentifier: "));
                StringCchCatW(romReport,ARRAYSIZE(romReport),identity);
            }
        }
    } else StringCchCatW(romReport,ARRAYSIZE(romReport),nandTask ? UI_TEXT(L"Возврат в штатный режим по MIDI не подтверждён.", L"MIDI Ping could not confirm the return to normal mode.") : UI_TEXT(L"Возврат в штатный режим по MIDI не подтверждён. Проверенный файл сохранён.", L"MIDI Ping could not confirm the return to normal mode. The verified backup was saved."));
    WCHAR detail[128];
    StringCchPrintfW(detail,ARRAYSIZE(detail),UI_TEXT(L"\r\n\r\nТехнические детали\r\nRUN_APP · SCSI · код результата %lu", L"\r\n\r\nTechnical details\r\nRUN_APP · SCSI · result code %lu"),scsiCode);
    StringCchCatW(romReport,ARRAYSIZE(romReport),detail);
}
static void confirmReturn(DWORD scsiCode) {
    ULONGLONG start=GetTickCount64();
    unsigned attempts=0, inputs=0, outputs=0;
    BOOL catalogOk=FALSE, sawIdentity=FALSE;
    do {
        UINT in=0,out=0;
        catalogOk=midi_catalog_refresh();
        const Port *priorIn=standaloneRom?NULL:&input, *priorOut=standaloneRom?NULL:&output;
        ReturnPorts rxPorts={0},txPorts={0};
        if (catalogOk) {
            rxPorts=returnedPorts(TRUE,priorIn);
            txPorts=returnedPorts(FALSE,priorOut);
        }
        inputs=rxPorts.total;
        outputs=txPorts.total;
        UsbPort rx={0},tx={0}, scanned={0};
        const char *report=NULL;
        if (selectReturnedPort(rxPorts,priorIn,&in) && selectReturnedPort(txPorts,priorOut,&out)) {
            ++attempts;
            report=midi_ping(in,out);
        } else if (standaloneRom && inputs && outputs &&
                   findStartupPair(locatePort,&in,&out,&scanned,&verified,&attempts)) {
            report=midi_last_report();
        }
        if (report) {
            BOOL named=midi_named_identity();
            if (named) sawIdentity=TRUE;
            if (named && locatePort(TRUE,in,&rx) && locatePort(FALSE,out,&tx) &&
                sameUsb(&rx,&tx) && rx.port==verified.port && !_wcsicmp(rx.hub,verified.hub) &&
                (!scanned.port || sameUsb(&rx,&scanned)) && (standaloneRom || sameUsb(&rx,&verified))) {
                appendReturnResult(TRUE,report,scsiCode);
                returnedUsb=rx; returnedIn=in; returnedOut=out;
                return;
            }
        }
        Sleep(150);
    } while (GetTickCount64()-start<30000);
    USB_DEVICE_DESCRIPTOR descriptor={0};
    HANDLE hub=verified.port ? openHub(&verified) : INVALID_HANDLE_VALUE;
    BOOL present=hub!=INVALID_HANDLE_VALUE && readDevice(hub,verified.port,&descriptor);
    if (hub!=INVALID_HANDLE_VALUE) CloseHandle(hub);
    appendReturnResult(FALSE,NULL,scsiCode);
    WCHAR detail[256];
    if (present) {
        StringCchPrintfW(detail,ARRAYSIZE(detail),UI_TEXT(L"\r\nUSB на порту %lu в конце проверки: %04X:%04X", L"\r\nUSB on port %lu at the end of verification: %04X:%04X"),verified.port,descriptor.idVendor,descriptor.idProduct);
        StringCchCatW(romReport,ARRAYSIZE(romReport),detail);
    } else StringCchCatW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"\r\nUSB-дескриптор в конце проверки прочитать не удалось.", L"\r\nCould not read the USB descriptor at the end of verification."));
    StringCchPrintfW(detail,ARRAYSIZE(detail),UI_TEXT(L"\r\nКаталог MIDI: %ls · совпадений IN/OUT: %u/%u · попыток Ping: %u · валидный ответ с именем: %ls", L"\r\nMIDI port list: %ls · matching inputs/outputs: %u/%u · Ping attempts: %u · valid reply with a name: %ls"),
        catalogOk?UI_TEXT(L"доступен", L"available"):UI_TEXT(L"ошибка", L"error"),inputs,outputs,attempts,sawIdentity?UI_TEXT(L"да", L"yes"):UI_TEXT(L"нет", L"no"));
    StringCchCatW(romReport,ARRAYSIZE(romReport),detail);
}
static const WCHAR *br25Route(BYTE marker) {
    switch (marker) {
    case 0xa5: return L"A · CS PD3";
    case 0xa6: return L"B · CS PC1";
    case 0xa7: return L"B · CS PA13";
    default: return NULL;
    }
}
static unsigned __stdcall backupWorker(void *window) {
    const WCHAR *const stages[]={UI_TEXT(L"Поиск диска ROM на выбранном порту", L"Finding the ROM disk on the selected port"),UI_TEXT(L"Ожидание тома выбранного диска", L"Waiting for the selected disk volume"),UI_TEXT(L"Открытие и блокировка тома", L"Opening and locking the volume")};
    Snapshot s={0};
    DWORD raw[2]={0},stage=0;
    DiskSelection selection={.wanted=verified,.wantedPid=backupPid};
    void *connection=NULL;
    DWORD e=midi_scsi_open(&selection,backupPid,&stage,&connection);
    const BOOL opened=!e;
    s.stage=stages[stage];
    if (!e) {
        if (backupPid==0x8057) {
            s.stage=UI_TEXT(L"Проверка WL82 и загрузка MFLRRO1", L"Verifying WL82 and loading MFLRRO1");
            e=midi_wl82_launch(connection);
            if (!e) {
                s.size=1u<<20;
                s.bytes=malloc(s.size);
                if (!s.bytes) e=ERROR_OUTOFMEMORY;
            }
            for (unsigned pass=1; !e && pass<=2; ++pass) {
                s.stage=pass==1 ? UI_TEXT(L"WL82: первое чтение NOR и CRC32", L"WL82: first NOR read and CRC32") : UI_TEXT(L"WL82: второе чтение NOR и сравнение", L"WL82: second NOR read and comparison");
                progress(window,pass,0);
                e=midi_wl82_read(connection,s.bytes,s.size,pass==2,&s.id,progress,window);
            }
        } else if (nandTask) e=probeNand(midi_scsi_exchange,connection,&s,raw);
        else e=captureNorMflr(midi_scsi_exchange,connection,progress,window,&s,NULL);
    }
    if (!e && !nandTask) {
        s.stage=UI_TEXT(L"Сохранение и проверка файла", L"Saving and verifying the file");
        e=publishSnapshot(backupPath,&s);
    }
    DWORD resetError=0;
    if (nandTask && s.nandFinished) {
        if (e==ERROR_BUSY) StringCchCopyW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"Опрос NAND пропущен: контроллер SPI занят.\r\n", L"NAND probe skipped: the SPI controller is busy.\r\n"));
        else {
            StringCchPrintfW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"Lost Tempo 2 · внешняя SPI NAND\r\nRX: %08lX / %08lX\r\n", L"Lost Tempo 2 · external SPI NAND\r\nRX: %08lX / %08lX\r\n"),raw[0],raw[1]);
            size_t end=wcslen(romReport);
            if (e) StringCchCatW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"Достоверный ID NAND не получен.\r\n", L"No reliable NAND ID received.\r\n"));
            else StringCchPrintfW(romReport+end,ARRAYSIZE(romReport)-end,L"ID: %02lX %02lX\r\n",s.id>>8,s.id&255);
        }
        DWORD launchError=launchBr25Mflr(midi_scsi_exchange,connection,&s,NULL);
        if (!launchError) resetError=runAppMflr(midi_scsi_exchange,connection,NULL);
        midi_scsi_close(connection);
        if (!launchError) confirmReturn(resetError);
        else {
            size_t end=wcslen(romReport);
            StringCchPrintfW(romReport+end,ARRAYSIZE(romReport)-end,UI_TEXT(L"%ls: %lu. Для возврата отключите USB и питание.", L"%ls: %lu. Disconnect USB and power to return to normal mode."),s.stage,launchError);
        }
        PostMessageW((HWND)window,DONE,0,(LPARAM)"");
        return 0;
    }
    if (!e && !nandTask) resetError=runAppMflr(midi_scsi_exchange,connection,NULL);
    if (opened) midi_scsi_close(connection);
    if (e) {
        WCHAR msg[256]={0};
        FormatMessageW(FORMAT_MESSAGE_FROM_SYSTEM|FORMAT_MESSAGE_IGNORE_INSERTS,NULL,e,0,msg,ARRAYSIZE(msg),NULL);
        const WCHAR *next=!opened ? UI_TEXT(L"Повторите операцию, пока устройство в ROM.", L"Retry while the device is in ROM mode.") : UI_TEXT(L"Для повторного запуска загрузчика верните устройство в обычный режим и повторите Ping.", L"Return the device to normal mode and run Ping again to restart the loader.");
        if (!opened) canBackup=TRUE;
        StringCchPrintfW(romReport,ARRAYSIZE(romReport),L"%ls: %lu. %ls\r\n%ls",s.stage,e,msg,next);
        if (s.gotJedecReply) {
            const BYTE *r=s.jedecReply;
            WCHAR diagnostic[256]=L"\r\nFC0A RX:";
            for (unsigned i=0;i<16;i++) {
                size_t end=wcslen(diagnostic);
                StringCchPrintfW(diagnostic+end,ARRAYSIZE(diagnostic)-end,L" %02X",r[i]);
            }
            const WCHAR *route=br25Route(r[15]);
            if (r[0]==0xfc && r[1]==0x0a && route) {
                size_t end=wcslen(diagnostic);
                StringCchPrintfW(diagnostic+end,ARRAYSIZE(diagnostic)-end,
                    L"\r\nSPI0 %ls: stage=%u · rx_count=%u · RX=%02X %02X %02X · CON=%04X",
                    route,r[8],r[9],r[10],r[11],r[12],r[13]|(r[14]<<8));
            }
            StringCchCatW(romReport,ARRAYSIZE(romReport),diagnostic);
        }
        if (nandTask && (raw[0] || raw[1]))
            StringCchPrintfW(romReport+wcslen(romReport),ARRAYSIZE(romReport)-wcslen(romReport),L"\r\nRX: %08lX / %08lX",raw[0],raw[1]);
    } else {
        char sha[65]; br25_digest(s.bytes,s.size,sha);
        WCHAR digest[65]; MultiByteToWideChar(CP_UTF8,0,sha,-1,digest,65);
        StringCchPrintfW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"%ls · SPI NOR · JEDEC %06lX · %lu байт\r\nОба чтения и файл совпали.\r\nSHA-256  %ls\r\n%ls\r\n", L"%ls · SPI NOR · JEDEC %06lX · %lu bytes\r\nBoth reads and the saved file match.\r\nSHA-256  %ls\r\n%ls\r\n"),backupFamily(),s.id,s.size,digest,backupPath);
        const WCHAR *route=s.gotJedecReply ? br25Route(s.jedecReply[15]) : NULL;
        if (route) StringCchPrintfW(romReport+wcslen(romReport),ARRAYSIZE(romReport)-wcslen(romReport),L"SPI0 %ls\r\n",route);
        confirmReturn(resetError);
    }
    free(s.bytes);
    PostMessageW((HWND)window,DONE,0,(LPARAM)"");
    return 0;
}

static unsigned __stdcall worker(void *window) {
    WCHAR a[MAXPNAMELEN], b[MAXPNAMELEN];
    const char *result = UI_TEXT("Список MIDI-портов изменился. Обновите его и повторите Ping.", "The MIDI port list changed. Check the selected ports and run Ping again.");
    if (midi_catalog_refresh() && midi_catalog_name(TRUE,input.id,a) && !wcscmp(a,input.name) &&
        midi_catalog_name(FALSE,output.id,b) && !wcscmp(b,output.name))
    {
        if (romTask) transition();
        else {
            UsbPort p={0};
            BOOL paired=resolvePair(&p);
            BOOL after=abLog[0] && (++abTrial % 2 == 0);
            if (after) result=midi_ping(input.id,output.id);
            HANDLE hub=paired?openHub(&p):INVALID_HANDLE_VALUE;
            BOOL measured=hub!=INVALID_HANDLE_VALUE && readDevice(hub,p.port,&baseline);
            if (measured) usbText(hub,p.port,&baseline,usbReport,ARRAYSIZE(usbReport));
            else StringCchCopyW(usbReport,ARRAYSIZE(usbReport),
                UI_TEXT(L"Не удалось связать пару MIDI с USB-портом или прочитать дескрипторы.\r\n", L"Could not match the MIDI pair to a USB port or read its descriptors.\r\n"));
            if (hub!=INVALID_HANDLE_VALUE) CloseHandle(hub);
            if (!after) result=midi_ping(input.id,output.id);
            logProbe(after?"B":"A",input.id,output.id,result);
            canEnter=measured && midi_named_identity() && !family(baseline.idVendor,baseline.idProduct);
            lostTempoIdentity=canEnter && strstr(result,"\r\nASCII  LooperDrumV2_")!=NULL;
            if (canEnter) verified=p;
        }
    }
    else if (romTask) StringCchCopyW(romReport,ARRAYSIZE(romReport),UI_TEXT(L"MIDI-порт изменился. Повторите Ping.", L"The MIDI port changed. Run Ping again."));
    PostMessageW((HWND)window, DONE, 0, (LPARAM)result);
    return 0;
}

static LRESULT CALLBACK edit(HWND h, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_LBUTTONUP) {
        CallWindowProcW(editProc,h,msg,wp,lp);
        SendMessageW(h, EM_SETSEL, 0, -1);
        DWORD before = GetClipboardSequenceNumber();
        SendMessageW(h, WM_COPY, 0, 0);
        SendMessageW(h, EM_SETSEL, 0, 0);
        SetWindowTextW(hint,GetClipboardSequenceNumber() != before ? UI_TEXT(L"Отчёт скопирован.", L"Report copied.") : UI_TEXT(L"Не удалось скопировать отчёт. Попробуйте ещё раз.", L"Could not copy the report. Try again."));
        return 0;
    }
    return CallWindowProcW(editProc,h,msg,wp,lp);
}

static void fileSelectionReport(const WCHAR *text) {
    int len=GetWindowTextLengthW(details);
    size_t cap=(size_t)len+wcslen(text)+5;
    WCHAR *log=calloc(cap,sizeof *log);
    if (log) {
        GetWindowTextW(details,log,len+1);
        if (len) StringCchCatW(log,cap,L"\r\n\r\n");
        StringCchCatW(log,cap,text);
        SetWindowTextW(details,log);
        free(log);
    } else SetWindowTextW(details,text);
    ShowWindow(pong,SW_SHOW); ShowWindow(details,SW_SHOW);
    SendMessageW(details,EM_SETSEL,-1,-1);
    SendMessageW(details,EM_SCROLLCARET,0,0);
}

static void applyLanguage(void) {
    midi_set_english(uiEnglish);
    SetWindowTextW(inLabel,UI_TEXT(L"MIDI-вход", L"MIDI input"));
    SetWindowTextW(outLabel,UI_TEXT(L"MIDI-выход", L"MIDI output"));
    SetWindowTextW(romButton,UI_TEXT(L"Перевести в ROM…", L"Enter ROM…"));
    SetWindowTextW(backupButton,UI_TEXT(L"Сохранить SPI NOR…", L"Save SPI NOR…"));
    SetWindowTextW(pong,UI_TEXT(L"Pong   ·   нажмите на отчёт, чтобы скопировать", L"Pong   ·   click the report to copy it"));
    SetWindowTextW(nandButton,UI_TEXT(L"ID NAND…", L"NAND ID…"));
}

static LRESULT CALLBACK windowProc(HWND h, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
    case WM_CREATE: {
        NONCLIENTMETRICSW metrics = { .cbSize = sizeof metrics };
        SystemParametersInfoW(SPI_GETNONCLIENTMETRICS,sizeof metrics,&metrics,0);
        font = CreateFontIndirectW(&metrics.lfMessageFont);
        inLabel = control(h,L"STATIC",L"",0,0);
        outLabel = control(h,L"STATIC",L"",0,0);
        inBox = control(h,L"COMBOBOX",L"",CBS_DROPDOWNLIST|WS_VSCROLL|WS_TABSTOP,INPUT_BOX);
        outBox = control(h,L"COMBOBOX",L"",CBS_DROPDOWNLIST|WS_VSCROLL|WS_TABSTOP,OUTPUT_BOX);
        ping = control(h,L"BUTTON",L"Ping",WS_TABSTOP|BS_DEFPUSHBUTTON,PING);
        romButton=control(h,L"BUTTON",L"",WS_TABSTOP,ENTER_ROM);
        backupButton=control(h,L"BUTTON",L"",WS_TABSTOP,BACKUP);
        nandButton=control(h,L"BUTTON",L"ID NAND…",WS_TABSTOP,NAND_ID);
        hint = control(h,L"STATIC",L"",0,0);
        pong = control(h,L"STATIC",L"",0,0);
        details = control(h,L"EDIT",L"",ES_MULTILINE|ES_READONLY|WS_VSCROLL|WS_BORDER|WS_TABSTOP,RESULT);
        editProc = (WNDPROC)SetWindowLongPtrW(details,GWLP_WNDPROC,(LONG_PTR)edit);
        languageBox=control(h,L"COMBOBOX",L"",CBS_DROPDOWNLIST|WS_TABSTOP,LANGUAGE_BOX);
        SendMessageW(languageBox,CB_ADDSTRING,0,(LPARAM)L"En");
        SendMessageW(languageBox,CB_ADDSTRING,0,(LPARAM)L"Ru");
        DWORD saved=0, size=sizeof saved;
        uiEnglish=RegGetValueW(HKEY_CURRENT_USER,settingsKey,L"English",RRF_RT_REG_DWORD,NULL,&saved,&size)==ERROR_SUCCESS
            ? saved!=0 : PRIMARYLANGID(GetUserDefaultUILanguage())!=LANG_RUSSIAN;
        SendMessageW(languageBox,CB_SETCURSEL,uiEnglish?0:1,0);
        applyLanguage();
        ShowWindow(pong,SW_HIDE); ShowWindow(details,SW_HIDE);
        midi_catalog_refresh();
        fill(inBox,TRUE); fill(outBox,FALSE);
        DiskSelection disk={0};
        if (!midi_find_disk(&disk)) {
            verified=disk.found; backupPid=disk.foundPid; canBackup=TRUE; standaloneRom=TRUE;
        }
        startPortScan(h);
        ready();
        if (!busy && standaloneRom) SetWindowTextW(hint,UI_TEXT(L"Обнаружен ROM. Можно сохранить SPI NOR.", L"ROM detected. You can save a SPI NOR backup."));
        return 0;
    }
    case WM_GETMINMAXINFO:
        ((MINMAXINFO*)lp)->ptMinTrackSize = (POINT){785,380}; return 0;
    case WM_SIZE: {
        int width = LOWORD(lp), half = (width-52)/2;
        MoveWindow(inLabel,18,18,half,20,TRUE); MoveWindow(outLabel,34+half,18,half,20,TRUE);
        MoveWindow(inBox,18,41,half,250,TRUE); MoveWindow(outBox,34+half,41,half,250,TRUE);
        MoveWindow(ping,18,79,92,32,TRUE);
        MoveWindow(romButton,124,79,160,32,TRUE);
        MoveWindow(backupButton,296,79,166,32,TRUE);
        MoveWindow(nandButton,470,79,100,32,TRUE);
        MoveWindow(languageBox,width-74,83,56,96,TRUE);
        MoveWindow(hint,18,123,width-36,38,TRUE); MoveWindow(pong,18,164,width-36,22,TRUE);
        MoveWindow(details,18,190,width-36,max(30,HIWORD(lp)-210),TRUE);
        return 0;
    }
    case WM_DEVICECHANGE:
        if (wp==DBT_DEVNODES_CHANGED || wp==DBT_DEVICEARRIVAL || wp==DBT_DEVICEREMOVECOMPLETE) {
            portsPending=TRUE;
            refreshRetries=2;
            if (!busy) SetTimer(h,PORT_CHANGE_TIMER,400,NULL);
            return TRUE;
        }
        break;
    case WM_TIMER:
        if (wp!=PORT_CHANGE_TIMER) break;
        if (!IsWindowEnabled(h)) return 0;
        KillTimer(h,PORT_CHANGE_TIMER);
        if (busy || !portsPending) return 0;
        portsPending=FALSE;
        midi_catalog_refresh();
        fill(inBox,TRUE); fill(outBox,FALSE);
        Port currentIn,currentOut;
        BOOL havePair=selection(inBox,&currentIn) && selection(outBox,&currentOut);
        if (selectedUsb.port && (!havePair || !choosePair(currentIn.id,currentOut.id,&selectedUsb))) {
            SendMessageW(inBox,CB_SETCURSEL,-1,0); SendMessageW(outBox,CB_SETCURSEL,-1,0);
            selectedUsb.port=0;
            havePair=FALSE;
        }
        if (canEnter) {
            Port rx,tx;
            canEnter=selection(inBox,&rx) && selection(outBox,&tx) &&
                rx.id==input.id && tx.id==output.id && midi_verify_output();
        }
        if (canBackup) {
            HANDLE hub=openHub(&verified);
            USB_DEVICE_DESCRIPTOR d;
            canBackup=hub!=INVALID_HANDLE_VALUE && readDevice(hub,verified.port,&d) &&
                d.idVendor==0x4c4a && d.idProduct==backupPid;
            if (hub!=INVALID_HANDLE_VALUE) CloseHandle(hub);
        }
        if (!canEnter && !canBackup) {
            DiskSelection disk={0};
            if (!midi_find_disk(&disk)) {
                verified=disk.found; backupPid=disk.foundPid; canBackup=TRUE; standaloneRom=TRUE;
            }
        }
        if (!havePair && !canBackup) {
            startPortScan(h);
            if (!busy && refreshRetries) {
                --refreshRetries; portsPending=TRUE; SetTimer(h,PORT_CHANGE_TIMER,800,NULL);
            }
        }
        ready();
        return 0;
    case SCAN_DONE: {
        if (closing) { DestroyWindow(h); return 0; }
        busy=FALSE;
        BOOL chosen=wp!=(WPARAM)-1 && choosePair((UINT)wp,(UINT)lp,&scannedUsb);
        if (!chosen && refreshRetries && !portsPending) {
            --refreshRetries; portsPending=TRUE;
        }
        if (portsPending) SetTimer(h,PORT_CHANGE_TIMER,800,NULL);
        EnableWindow(inBox,TRUE); EnableWindow(outBox,TRUE);
        ready();
        if (canBackup && standaloneRom) SetWindowTextW(hint,UI_TEXT(L"Обнаружен ROM. Можно сохранить SPI NOR.", L"ROM detected. You can save a SPI NOR backup."));
        return 0;
    }
    case WM_COMMAND:
        if (busy) break;
        switch (LOWORD(wp)) {
        case LANGUAGE_BOX:
            if (HIWORD(wp)==CBN_SELCHANGE) {
                uiEnglish=SendMessageW(languageBox,CB_GETCURSEL,0,0)==0;
                DWORD saved=uiEnglish;
                RegSetKeyValueW(HKEY_CURRENT_USER,settingsKey,L"English",REG_DWORD,&saved,sizeof saved);
                applyLanguage();
                ready();
                if (canBackup && standaloneRom) SetWindowTextW(hint,UI_TEXT(L"Обнаружен ROM. Можно сохранить SPI NOR.", L"ROM detected. You can save a SPI NOR backup."));
            }
            return 0;
        case INPUT_BOX: case OUTPUT_BOX:
            if (HIWORD(wp)==CBN_SELCHANGE) {
                canBackup=FALSE;
                canEnter=FALSE;
                if (LOWORD(wp)==INPUT_BOX) matchOutput();
                Port in,out;
                UsbPort rx,tx;
                selectedUsb.port=0;
                if (selection(inBox,&in) && selection(outBox,&out) && portLocation(TRUE,in.id,&rx) &&
                    portLocation(FALSE,out.id,&tx) && sameUsb(&rx,&tx)) selectedUsb=rx;
                ready();
            }
            return 0;
        case NAND_ID: case BACKUP: {
            if (!canBackup || (LOWORD(wp)==NAND_ID && !nandAvailable())) return 0;
            nandTask=LOWORD(wp)==NAND_ID;
            if (nandTask) {
                WCHAR note[300];
                StringCchPrintfW(note,ARRAYSIZE(note),UI_TEXT(L"На порту %lu подключён Lost Tempo 2? Зонд использует разводку PC2–PC5 этой педали.", L"Is Lost Tempo 2 connected to port %lu? The probe uses this pedal's PC2–PC5 pinout."),verified.port);
                if (MessageBoxW(h,note,UI_TEXT(L"ID внешней NAND", L"External NAND ID"),MB_YESNO|MB_DEFBUTTON2)!=IDYES) return 0;
            } else {
            if (standaloneRom) {
                WCHAR message[320];
                StringCchPrintfW(message,ARRAYSIZE(message),UI_TEXT(L"Обнаружен %ls в ROM, порт хаба %lu.\n%ls\nЗагрузить MFLRRO1 в RAM и прочитать SPI NOR?", L"Detected %ls in ROM mode on hub port %lu.\n%ls\nLoad MFLRRO1 into RAM and read SPI NOR?"),backupFamily(),verified.port,verified.instance);
                if (MessageBoxW(h,message,UI_TEXT(L"Снимок SPI NOR", L"SPI NOR backup"),MB_YESNO|MB_DEFBUTTON2)!=IDYES) return 0;
            }
            SYSTEMTIME now; GetLocalTime(&now);
            StringCchPrintfW(backupPath,ARRAYSIZE(backupPath),L"%ls-%04u%02u%02u-%02u%02u%02u.bin",backupFamily(),now.wYear,now.wMonth,now.wDay,now.wHour,now.wMinute,now.wSecond);
            OPENFILENAMEW save={.lStructSize=sizeof save,.hwndOwner=h,.lpstrFile=backupPath,.nMaxFile=ARRAYSIZE(backupPath),
                .lpstrDefExt=L"bin",.lpstrFilter=UI_TEXT(L"Образ SPI NOR (*.bin)\0*.bin\0", L"SPI NOR image (*.bin)\0*.bin\0"),.lpstrTitle=UI_TEXT(L"Сохранить дважды проверенный образ SPI NOR", L"Save verified SPI NOR image"),
                .Flags=OFN_PATHMUSTEXIST|OFN_NOCHANGEDIR|OFN_EXPLORER|OFN_NOTESTFILECREATE};
            WCHAR selectionNote[1280];
            if (!GetSaveFileNameW(&save)) {
                DWORD error=CommDlgExtendedError();
                if (error) {
                    StringCchPrintfW(selectionNote,ARRAYSIZE(selectionNote),UI_TEXT(L"Ошибка выбора файла (0x%08lX). Чтение SPI NOR не началось.", L"File selection failed (0x%08lX). The SPI NOR read did not start."),error);
                    fileSelectionReport(selectionNote);
                }
                return 0;
            }
            if (GetFileAttributesW(backupPath)!=INVALID_FILE_ATTRIBUTES) {
                StringCchPrintfW(selectionNote,ARRAYSIZE(selectionNote),UI_TEXT(L"Файл уже существует: %ls\r\nЧтение SPI NOR не началось. Выберите новое имя.", L"File already exists: %ls\r\nThe SPI NOR read did not start. Choose a new name."),backupPath);
                fileSelectionReport(selectionNote);
                MessageBoxW(h,UI_TEXT(L"Файл уже существует. Выберите новое имя.", L"File already exists. Choose a new name."),UI_TEXT(L"Снимок SPI NOR", L"SPI NOR backup"),MB_OK); return 0;
            }
            StringCchPrintfW(selectionNote,ARRAYSIZE(selectionNote),UI_TEXT(L"Выбран файл: %ls\r\nПодключение к SCSI-тому %ls…", L"Selected file: %ls\r\nConnecting to the %ls SCSI volume…"),backupPath,backupFamily());
            fileSelectionReport(selectionNote);
            }
            busy=TRUE; backupTask=TRUE; canBackup=FALSE; romReport[0]=0;
            EnableWindow(languageBox,FALSE);
            EnableWindow(nandButton,FALSE);
            EnableWindow(backupButton,FALSE); EnableWindow(romButton,FALSE); EnableWindow(ping,FALSE);
            EnableWindow(inBox,FALSE); EnableWindow(outBox,FALSE);
            SetWindowTextW(hint,nandTask?UI_TEXT(L"Опрос NAND Lost Tempo 2…", L"Probing Lost Tempo 2 NAND…"):backupPid==0x8057?UI_TEXT(L"Подключение к WL82 и загрузка MFLRRO1…", L"Connecting to WL82 and loading MFLRRO1…"):UI_TEXT(L"Подключение к BR25 UBOOT и загрузка MFLRRO1 в RAM…", L"Connecting to BR25 UBOOT and loading MFLRRO1 into RAM…"));
            uintptr_t t=_beginthreadex(NULL,0,backupWorker,h,0,NULL);
            if (t) CloseHandle((HANDLE)t); else PostMessageW(h,DONE,0,(LPARAM)UI_TEXT("Не удалось запустить чтение.", "Could not start the read."));
            return 0;
        }
        case ENTER_ROM: case PING: {
            if (!selection(inBox,&input) || !selection(outBox,&output)) return 0;
            romTask=LOWORD(wp)==ENTER_ROM;
            if (romTask && (!canEnter || MessageBoxW(h,UI_TEXT(L"Педаль получит запрос перезапуска в Mask ROM. Звук может прерваться. Для возврата в обычный режим отключите USB и питание, затем включите педаль снова. Продолжить?", L"Restart the device in Mask ROM? Audio may stop. To return to normal mode, disconnect USB and power, then power the device back on."),UI_TEXT(L"Переход в ROM", L"Enter ROM"),MB_YESNO|MB_DEFBUTTON2|MB_ICONQUESTION)!=IDYES)) return 0;
            canEnter=FALSE; canBackup=FALSE; standaloneRom=FALSE; backupTask=FALSE; romReport[0]=0;
            EnableWindow(backupButton,FALSE);
            EnableWindow(nandButton,FALSE);
            if (!romTask) usbReport[0]=0;
            busy = TRUE;
            EnableWindow(languageBox,FALSE);
            EnableWindow(romButton,FALSE);
            EnableWindow(inBox,FALSE); EnableWindow(outBox,FALSE); EnableWindow(ping,FALSE);
            ShowWindow(pong,SW_HIDE); ShowWindow(details,SW_HIDE);
            SetWindowTextW(hint,romTask?UI_TEXT(L"Ожидаем повторного подключения на том же порту USB…", L"Waiting for the device to reconnect on the same USB port…"):UI_TEXT(L"Ожидание ответа…", L"Waiting for a reply…"));
            uintptr_t t = _beginthreadex(NULL,0,worker,h,0,NULL);
            if (t) CloseHandle((HANDLE)t);
            else PostMessageW(h,DONE,0,(LPARAM)UI_TEXT("Не удалось запустить MIDI-опрос.", "Could not start the MIDI query."));
            return 0;
        }}
        break;
    case BACKUP_PROGRESS: {
        WCHAR msg[100];
        StringCchPrintfW(msg,ARRAYSIZE(msg),UI_TEXT(L"Чтение SPI NOR · проход %u из 2 · %u%%", L"Reading SPI NOR · pass %u of 2 · %u%%"),(unsigned)wp,(unsigned)lp);
        SetWindowTextW(hint,msg); return 0;
    }
    case DONE: {
        if (closing) { DestroyWindow(h); return 0; }
        static WCHAR result[45000];
        WCHAR body[16385];
        MultiByteToWideChar(CP_UTF8,0,(const char*)lp,-1,body,16385);
        if (romTask || backupTask) {
            if (backupTask && standaloneRom) StringCchPrintfW(result,ARRAYSIZE(result),UI_TEXT(L"%ls ROM · %ls · порт %lu", L"%ls ROM · %ls · port %lu"),backupFamily(),verified.instance,verified.port);
            StringCchCatW(result,ARRAYSIZE(result),L"\r\n\r\n");
            StringCchCatW(result,ARRAYSIZE(result),romReport[0]?romReport:body);
        } else StringCchPrintfW(result,ARRAYSIZE(result),L"MIDI IN   %ls\r\nMIDI OUT  %ls\r\n%ls\r\n%ls",input.name,output.name,usbReport,body);
        SetWindowTextW(details,result);
        ShowWindow(pong,SW_SHOW); ShowWindow(details,SW_SHOW);
        busy = FALSE;
        if (portsPending) SetTimer(h,PORT_CHANGE_TIMER,400,NULL);
        EnableWindow(inBox,TRUE); EnableWindow(outBox,TRUE);
        if (returnedUsb.port) {
            midi_catalog_refresh(); fill(inBox,TRUE); fill(outBox,FALSE);
            if (!choosePair(returnedIn,returnedOut,&returnedUsb)) {
                SendMessageW(inBox,CB_SETCURSEL,-1,0); SendMessageW(outBox,CB_SETCURSEL,-1,0);
                portsPending=TRUE; refreshRetries=2; SetTimer(h,PORT_CHANGE_TIMER,400,NULL);
            }
            returnedUsb.port=0;
        }
        ready(); return 0;
    }
    case WM_CLOSE: if (busy) { closing = TRUE; ShowWindow(h,SW_HIDE); return 0; } break;
    case WM_DESTROY: DeleteObject(font); PostQuitMessage(0); return 0;
    }
    return DefWindowProcW(h,msg,wp,lp);
}

int run_window(void) {
    if (GetEnvironmentVariableW(L"MIDIPING_AB_LOG",abLog,ARRAYSIZE(abLog))>=ARRAYSIZE(abLog)) abLog[0]=0;
    HINSTANCE instance = GetModuleHandleW(NULL);
    SetProcessDPIAware();
    WNDCLASSEXW cls = { .cbSize=sizeof cls, .lpfnWndProc=windowProc, .hInstance=instance, .lpszClassName=L"MidiPing",
        .hIcon=LoadIconW(instance,MAKEINTRESOURCEW(1)),
        .hIconSm=LoadImageW(instance,MAKEINTRESOURCEW(1),IMAGE_ICON,16,16,LR_SHARED),
        .hCursor=LoadCursorW(NULL,IDC_ARROW), .hbrBackground=(HBRUSH)(COLOR_BTNFACE+1) };
    if (!RegisterClassExW(&cls)) return 1;
    HWND h = CreateWindowW(cls.lpszClassName,L"MidiPing",WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT,CW_USEDEFAULT,800,425,NULL,NULL,instance,NULL);
    if (!h) return 1;
    ShowWindow(h,SW_SHOWNORMAL);
    MSG msg;
    while (GetMessageW(&msg,NULL,0,0)>0) {
        if (!IsDialogMessageW(h,&msg)) { TranslateMessage(&msg); DispatchMessageW(&msg); }
    }
    return 0;
}
