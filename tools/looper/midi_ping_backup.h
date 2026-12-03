// SPDX-License-Identifier: MIT
// Include after midi_ping_usb.h. The ROM and loader share one SPTI handle.
#include <setupapi.h>
#include <ntddscsi.h>
#include <commdlg.h>
#include <stddef.h>

extern const BYTE br25_mflr_loader[], br25_mflr_loader_end[];
extern void br25_digest(const BYTE *,size_t,char [65]);

typedef DWORD (*Exchange)(void *, const BYTE *,BYTE,BYTE *,DWORD,BOOL);
typedef void (*Progress)(void *,unsigned,unsigned);
static void requestCode(BYTE c[16],WORD code) { memset(c,0xff,16); c[0]=code>>8; c[1]=(BYTE)code; }
static void addressLength(BYTE *p,DWORD address,WORD n) {
    p[0]=address>>24; p[1]=address>>16; p[2]=address>>8; p[3]=(BYTE)address;
    p[4]=n>>8; p[5]=(BYTE)n;
}
static WORD blockCrc(const BYTE *b, size_t n) {
    WORD crc=0;
    for (size_t i=0;i<n;i++) {
        crc^=(WORD)b[i]<<8;
        for (int j=0;j<8;j++) crc=(WORD)((crc<<1)^((crc&0x8000)?0x1021:0));
    }
    return crc;
}
static DWORD response(Exchange io,void *ctx,BYTE *cmd,BYTE *reply) {
    DWORD e=io(ctx,cmd,16,reply,16,FALSE);
    if (e) return e;
    return memcmp(cmd,reply,2)?ERROR_INVALID_DATA:0;
}
typedef struct {
    BYTE *bytes;
    DWORD size,id;
    const WCHAR *stage;
    BYTE jedecReply[16];
    BOOL gotJedecReply;
    BOOL nandFinished;
} Snapshot;
extern const BYTE br25_nand_probe[512],br25_nand_mask[12];
static DWORD probeNand(Exchange io,void *ctx,Snapshot *image,DWORD raw[2]) {
    BYTE inquiry[]={0x12,0,0,0,36,0}, reply[36], cmd[16], block[512];
    image->stage=L"SCSI INQUIRY";
    DWORD e=io(ctx,inquiry,6,reply,36,FALSE);
    if (e) return e;
    if (memcmp(reply+8,"BR25    ",8) || memcmp(reply+16,"UBOOT1.00       ",16)) return ERROR_BAD_DEVICE;
    image->stage=UI_TEXT(L"Загрузка зонда Lost Tempo 2", L"Loading the Lost Tempo 2 probe");
    memcpy(block,br25_nand_probe,sizeof block);
    requestCode(cmd,0xfb06); addressLength(cmd+2,0x12000,sizeof block);
    WORD crc=blockCrc(block,sizeof block);
    cmd[8]=0; cmd[9]=(BYTE)crc; cmd[10]=(BYTE)(crc>>8);
    if ((e=io(ctx,cmd,16,block,sizeof block,TRUE))) return e;
    image->stage=UI_TEXT(L"Опрос внешней NAND", L"Probing external NAND");
    requestCode(cmd,0xfb08); addressLength(cmd+2,0x12000,0);
    if ((e=response(io,ctx,cmd,reply))) return e;
    image->stage=UI_TEXT(L"Чтение результата зонда", L"Reading the probe result");
    requestCode(cmd,0xfd07); addressLength(cmd+2,0x12180,12);
    if ((e=io(ctx,cmd,16,reply,12,FALSE))) return e;
    if (memcmp(reply,"DNAN",4) && memcmp(reply,"YSUB",4))
        for (unsigned i=0;i<12;i++) reply[i]^=br25_nand_mask[i];
    if (!memcmp(reply,"YSUB",4)) { image->nandFinished=TRUE; return ERROR_BUSY; }
    if (memcmp(reply,"DNAN",4)) return ERROR_INVALID_DATA;
    image->nandFinished=TRUE;
    memcpy(raw,reply+4,8);
    image->id=raw[0]&0xffff;
    image->stage=UI_TEXT(L"Проверка двух ответов NAND", L"Checking both NAND replies");
    if (image->id!=(raw[1]&0xffff) || !(image->id>>8) || (image->id>>8)==255) return ERROR_INVALID_DATA;
    return 0;
}
static DWORD readNorTwice(Exchange io,void *ctx,Progress notify,void *ui,Snapshot *image) {
    BYTE cmd[16],reply[36],buffer[4096];
    DWORD e;
    image->stage=UI_TEXT(L"SCSI FC0A · запрос JEDEC", L"SCSI FC0A · requesting JEDEC ID");
    requestCode(cmd,0xfc0a);
    if ((e=io(ctx,cmd,16,reply,16,FALSE))) return e;
    memcpy(image->jedecReply,reply,16);
    image->gotJedecReply=TRUE;
    image->stage=UI_TEXT(L"Проверка ответа JEDEC", L"Checking the JEDEC reply");
    if (memcmp(cmd,reply,2)) return ERROR_INVALID_DATA;
    if (reply[2]!=3 || reply[7]!=0 || !reply[6] || reply[6]==255 ||
        reply[4]<0x10 || reply[4]>0x18) return ERROR_NOT_SUPPORTED;
    image->id=((DWORD)reply[6]<<16)|((DWORD)reply[5]<<8)|reply[4];
    image->size=1u<<reply[4];
    image->stage=UI_TEXT(L"SCSI FC14 · запрос размера блока", L"SCSI FC14 · requesting block size");
    requestCode(cmd,0xfc14);
    if ((e=response(io,ctx,cmd,reply))) return e;
    DWORD block=((DWORD)reply[2]<<24)|((DWORD)reply[3]<<16)|((DWORD)reply[4]<<8)|reply[5];
    if (!block) return ERROR_INVALID_DATA;
    if (block>sizeof buffer) block=sizeof buffer;
    image->bytes=malloc(image->size);
    if (!image->bytes) return ERROR_OUTOFMEMORY;
    for (unsigned pass=1;pass<=2;pass++) {
        image->stage=pass==1?UI_TEXT(L"Чтение SPI NOR", L"Reading SPI NOR"):UI_TEXT(L"Повторное чтение SPI NOR", L"Reading SPI NOR again");
        unsigned last=101;
        for (DWORD off=0;off<image->size;) {
            WORD n=(WORD)min(block,image->size-off);
            requestCode(cmd,0xfd05); addressLength(cmd+2,off,n);
            if ((e=io(ctx,cmd,16,buffer,n,FALSE))) return e;
            if (pass==1) memcpy(image->bytes+off,buffer,n);
            else if (memcmp(image->bytes+off,buffer,n)) return ERROR_CRC;
            off+=n;
            unsigned percent=off*100u/image->size;
            if (percent!=last) { notify(ui,pass,percent); last=percent; }
        }
    }
    return 0;
}
static DWORD launchBr25Mflr(Exchange io,void *ctx,Snapshot *image,char version[8]) {
    BYTE cmd[16],reply[36],buffer[512];
    BYTE inquiry[]={0x12,0,0,0,36,0};
    image->stage=L"SCSI INQUIRY";
    DWORD e=io(ctx,inquiry,6,reply,36,FALSE);
    if (e) return e;
    if (memcmp(reply+8,"BR25    ",8) || memcmp(reply+16,"UBOOT1.00       ",16)) return ERROR_BAD_DEVICE;
    image->stage=UI_TEXT(L"Загрузка MFLR в RAM", L"Loading MFLR into RAM");
    size_t length=(uintptr_t)br25_mflr_loader_end-(uintptr_t)br25_mflr_loader;
    if (!length || length>0x8000 || (length%512)) return ERROR_INVALID_DATA;
    for (unsigned off=0;off<length;off+=512) {
        memcpy(buffer,br25_mflr_loader+off,512);
        requestCode(cmd,0xfb06); addressLength(cmd+2,0x12000+off,512);
        WORD crc=blockCrc(buffer,512); cmd[8]=0; cmd[9]=(BYTE)crc; cmd[10]=crc>>8;
        if ((e=io(ctx,cmd,16,buffer,512,TRUE))) return e;
    }
    requestCode(cmd,0xfb08); addressLength(cmd+2,0x12000,1);
    if ((e=response(io,ctx,cmd,reply))) return e;
    image->stage=UI_TEXT(L"Проверка версии MFLR", L"Checking the MFLR version");
    requestCode(cmd,0xfc40);
    if ((e=response(io,ctx,cmd,reply))) return e;
    DWORD entry=((DWORD)reply[10]<<24)|((DWORD)reply[11]<<16)|((DWORD)reply[12]<<8)|reply[13];
    if (memcmp(reply+2,"MFLRRO1",7) || entry!=0x12000) return ERROR_INVALID_DATA;
    if (version) { memcpy(version,reply+2,7); version[7]=0; }
    return 0;
}
static DWORD captureNorMflr(Exchange io,void *ctx,Progress notify,void *ui,Snapshot *image,char version[8]) {
    DWORD e=launchBr25Mflr(io,ctx,image,version);
    if (e) return e;
    return readNorTwice(io,ctx,notify,ui,image);
}
static DWORD runAppMflr(Exchange io,void *ctx,BOOL *resetSent) {
    BYTE cmd[16],reply[16];
    if (resetSent) *resetSent=TRUE;
    requestCode(cmd,0xfc0c);
    return response(io,ctx,cmd,reply);
}
typedef DWORD (*MidiPingCheck)(void *ctx);
typedef struct {
    BOOL saved, resetSent, appConfirmed;
    DWORD saveError, resetError, pingError;
} MflrBackupStatus;
static DWORD publishSnapshot(const WCHAR *path,Snapshot *s);
static DWORD backupNorMflrAndRunApp(Exchange io,void *ctx,Progress notify,void *ui,
                                     const WCHAR *path,MidiPingCheck pingApp,void *pingCtx,
                                     Snapshot *image,char version[8],MflrBackupStatus *status) {
    memset(status,0,sizeof *status);
    DWORD e=captureNorMflr(io,ctx,notify,ui,image,version);
    if (e) return e;
    image->stage=UI_TEXT(L"Сохранение и проверка копии на диске", L"Saving and verifying the backup on disk");
    e=publishSnapshot(path,image);
    if (e) { status->saveError=e; return e; }
    status->saved=TRUE;
    image->stage=UI_TEXT(L"Перезапуск приложения (RUN_APP)", L"Restarting the application (RUN_APP)");
    status->resetError=runAppMflr(io,ctx,&status->resetSent);
    if (pingApp) {
        image->stage=UI_TEXT(L"Подтверждение приложения по MIDI Ping", L"Confirming the application with MIDI Ping");
        status->pingError=pingApp(pingCtx);
        status->appConfirmed=(status->pingError==0);
    }
    return 0;
}

static DWORD publishSnapshot(const WCHAR *path,Snapshot *s) {
    WCHAR tmp[2048]; DWORD n;
    if (FAILED(StringCchPrintfW(tmp,ARRAYSIZE(tmp),L"%ls.%lu.%llu.partial",path,GetCurrentProcessId(),GetTickCount64())))
        return ERROR_FILENAME_EXCED_RANGE;
    HANDLE f=CreateFileW(tmp,GENERIC_READ|GENERIC_WRITE,0,NULL,CREATE_NEW,FILE_ATTRIBUTE_NORMAL,NULL);
    if (f==INVALID_HANDLE_VALUE) return GetLastError();
    DWORD e=0;
    if (!WriteFile(f,s->bytes,s->size,&n,NULL) || !FlushFileBuffers(f)) e=GetLastError();
    else if (n!=s->size) e=ERROR_WRITE_FAULT;
    else if (!SetFilePointerEx(f,(LARGE_INTEGER){0},NULL,FILE_BEGIN)) e=GetLastError();
    BYTE scratch[4096];
    for (DWORD off=0;!e && off<s->size;) {
        DWORD want=min(sizeof scratch,s->size-off);
        if (!ReadFile(f,scratch,want,&n,NULL)) e=GetLastError();
        else if (n!=want || memcmp(scratch,s->bytes+off,n)) e=ERROR_CRC;
        off+=want;
    }
    CloseHandle(f);
    if (!e && !MoveFileExW(tmp,path,MOVEFILE_WRITE_THROUGH)) e=GetLastError();
    if (e) DeleteFileW(tmp);
    return e;
}
