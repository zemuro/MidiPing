// SPDX-License-Identifier: MIT
#define UNICODE
#define _UNICODE
#include <windows.h>
#include <mmsystem.h>
#include <assert.h>
#include <stdio.h>
#include "midi_ping_usb.h"
#include "midi_ping_backup.h"

static WORD crc16Step(WORD crc,BYTE b) {
    crc^=(WORD)b<<8;
    for (int j=0;j<8;j++) crc=(WORD)((crc<<1)^((crc&0x8000)?0x1021:0));
    return crc;
}
static void br25CrcDecode(const BYTE *in,BYTE *out,size_t len) {
    static const BYTE magic[16]={0xc3,0xcf,0xc0,0xe8,0xce,0xd2,0xb0,0xae,0xc4,0xe3,0xa3,0xac,0xd3,0xf1,0xc1,0xd6};
    WORD crc=crc16Step(crc16Step(0xffffu,0xffu),0xffu);
    for (size_t i=0;i<len;i++) {
        crc=crc16Step(crc,magic[i%16]);
        out[i]=in[i]^(BYTE)(crc&0xffu);
    }
}
static DWORD pingOk(void *ctx) { (*(int*)ctx)++; return 0; }

typedef struct {
    DWORD uploaded, read; unsigned progress[2];
    BOOL wrongRom, changed, badDensity, shortRead, jumped, ranApp, disconnectOnReset;
    BYTE ram[0x8000];
} Model;
static DWORD exchange(void *v,const BYTE *c,BYTE clen,BYTE *data,DWORD n,BOOL out) {
    Model *m=v;
    if (clen==6) {
        assert(c[0]==0x12 && n==36 && !out);
        memset(data,' ',n); memcpy(data+8,m->wrongRom?"WL82":"BR25",4);
        memcpy(data+16,"UBOOT1.00",9); return 0;
    }
    assert(clen==16);
    unsigned op=c[0]*256u+c[1];
    if (op==0xfb06) {
        DWORD addr=((DWORD)c[2]<<24)|((DWORD)c[3]<<16)|((DWORD)c[4]<<8)|c[5];
        assert(out && addr==0x12000+m->uploaded && n==512 && c[6]==2 && c[7]==0 && c[8]==0);
        assert(blockCrc(data,n)==(WORD)(c[9]|(c[10]<<8)));
        assert(m->uploaded+n<=sizeof m->ram);
        br25CrcDecode(data,m->ram+m->uploaded,n);
        m->uploaded+=n; return 0;
    }
    size_t expectLen=(size_t)(br25_mflr_loader_end-br25_mflr_loader);
    assert(m->uploaded==expectLen && !out);
    if (op==0xfd05) {
        assert(n==256 && c[2]==0 && c[3]==0 && c[4]==(m->read/256)%256 && c[5]==0 && c[6]==1 && c[7]==0);
        if (m->shortRead) return ERROR_IO_DEVICE;
        for (DWORD i=0;i<n;i++) data[i]=(BYTE)(i^(m->read>>8));
        if (m->changed && m->read==65536) data[0]^=1;
        m->read+=n; return 0;
    }
    assert(n==16); memset(data,0,n); memcpy(data,c,2);
    switch(op) {
    case 0xfb08: assert(!memcmp(c+2,"\x00\x01\x20\x00\x00\x01",6)); m->jumped=TRUE; break;
    case 0xfc40: assert(m->jumped); memcpy(data+2,"MFLRRO1",7); data[11]=1; data[12]=0x20; break;
    case 0xfc0a: data[2]=3; data[4]=m->badDensity?255:16; data[5]=0x60; data[6]=0x85; break;
    case 0xfc14: data[4]=1; break;
    case 0xfc0c: assert(m->read==131072); m->ranApp=TRUE; return m->disconnectOnReset?ERROR_IO_DEVICE:0;
    default: assert(!"unexpected device operation"); return ERROR_INVALID_FUNCTION;
    }
    return 0;
}
static void progress(void *p,unsigned pass,unsigned pct) {
    Model *m=p; assert(pass>=1 && pass<=2 && pct>=m->progress[pass-1] && pct<=100);
    m->progress[pass-1]=pct;
}
typedef struct { unsigned step; DWORD first,second; BOOL masked; } NandModel;
static DWORD nandExchange(void *ctx,const BYTE *c,BYTE clen,BYTE *data,DWORD n,BOOL out) {
    NandModel *m=ctx;
    switch (m->step++) {
    case 0:
        assert(clen==6 && c[0]==0x12 && !out && n==36);
        memset(data,' ',n); memcpy(data+8,"BR25    UBOOT1.00",17); break;
    case 1:
        assert(clen==16 && out && n==512 && !memcmp(c,"\xfb\x06\0\x01\x20\0\x02\0\0",9));
        assert(!memcmp(data,br25_nand_probe,n) && blockCrc(data,n)==(WORD)(c[9]|c[10]<<8)); break;
    case 2:
        assert(!out && n==16 && !memcmp(c,"\xfb\x08\0\x01\x20\0\0\0",8));
        memset(data,0,n); memcpy(data,c,2); break;
    case 3:
        assert(!out && n==12 && !memcmp(c,"\xfd\x07\0\x01\x21\x80\0\x0c",8));
        memcpy(data,"DNAN",4); memcpy(data+4,&m->first,4); memcpy(data+8,&m->second,4);
        if (m->masked) for (unsigned i=0;i<n;i++) data[i]^=br25_nand_mask[i];
        break;
    default: assert(0);
    }
    return 0;
}
int main(int argc, char **argv) {
    if (argc != 2) return 1;
    Snapshot nand={0}; DWORD raw[2];
    NandModel nm={.first=0xffffabcd,.second=0x0000abcd,.masked=TRUE};
    assert(!probeNand(nandExchange,&nm,&nand,raw) && nand.id==0xabcd && nm.step==4 && nand.nandFinished);
    nm=(NandModel){.first=0x1234,.second=0x1235};
    nand=(Snapshot){0};
    assert(probeNand(nandExchange,&nm,&nand,raw)==ERROR_INVALID_DATA && nand.nandFinished);
    nm=(NandModel){.first=0xffffffff,.second=0xffffffff};
    assert(probeNand(nandExchange,&nm,&nand,raw)==ERROR_INVALID_DATA);
    assert(blockCrc((BYTE*)"123456789",9)==0x31c3);
    Model m={0}; Snapshot s={0};
    assert(!captureNorMflr(exchange,&m,progress,&m,&s,NULL));
    assert(s.id==0x856010 && s.size==65536 && m.read==131072 && m.progress[0]==100 && m.progress[1]==100);
    WCHAR dir[MAX_PATH],path[MAX_PATH];
    assert(GetTempPathW(ARRAYSIZE(dir),dir));
    StringCchPrintfW(path,ARRAYSIZE(path),L"%lsMidiPing-test-%lu-%llu.bin",dir,GetCurrentProcessId(),GetTickCount64());
    assert(!publishSnapshot(path,&s));
    s.bytes[0]^=1;
    assert(publishSnapshot(path,&s));
    HANDLE f=CreateFileW(path,GENERIC_READ,FILE_SHARE_READ,NULL,OPEN_EXISTING,0,NULL);
    BYTE b=255; DWORD n;
    assert(f!=INVALID_HANDLE_VALUE && ReadFile(f,&b,1,&n,NULL) && n==1 && b==0);
    CloseHandle(f); assert(DeleteFileW(path)); free(s.bytes);
    m=(Model){.wrongRom=TRUE}; s=(Snapshot){0};
    assert(captureNorMflr(exchange,&m,progress,&m,&s,NULL)==ERROR_BAD_DEVICE && !m.uploaded);
    m=(Model){.badDensity=TRUE}; assert(captureNorMflr(exchange,&m,progress,&m,&s,NULL)==ERROR_NOT_SUPPORTED && !m.read);
    assert(s.gotJedecReply && s.jedecReply[4]==255 && !wcscmp(s.stage,L"Проверка ответа JEDEC"));
    m=(Model){.changed=TRUE}; assert(captureNorMflr(exchange,&m,progress,&m,&s,NULL)==ERROR_CRC); free(s.bytes);
    m=(Model){.shortRead=TRUE}; assert(captureNorMflr(exchange,&m,progress,&m,&s,NULL)==ERROR_IO_DEVICE); free(s.bytes);

    /* Read compiled raw .bin directly from disk and compare against independently decoded 0xFB06 RAM */
    FILE *bf=fopen(argv[1],"rb");
    assert(bf!=NULL);
    BYTE rawBin[0x8000];
    size_t rawLen=fread(rawBin,1,sizeof rawBin,bf);
    fclose(bf);
    assert(rawLen>0 && (rawLen%512)!=0);

    m=(Model){.disconnectOnReset=TRUE}; s=(Snapshot){0};
    char ver[8]={0}; MflrBackupStatus st={0}; int pingCalls=0;
    WCHAR mflrPath[MAX_PATH];
    StringCchPrintfW(mflrPath,ARRAYSIZE(mflrPath),L"%lsMidiPing-mflr-%lu-%llu.bin",dir,GetCurrentProcessId(),GetTickCount64());
    assert(!backupNorMflrAndRunApp(exchange,&m,progress,&m,mflrPath,pingOk,&pingCalls,&s,ver,&st));
    assert(!strcmp(ver,"MFLRRO1") && s.id==0x856010 && s.size==65536 && m.read==131072);
    assert(m.uploaded==((rawLen+511)&~(size_t)511) && !memcmp(m.ram,rawBin,rawLen));
    for (size_t z=rawLen;z<m.uploaded;z++) assert(m.ram[z]==0);
    assert(st.saved && st.resetSent && st.resetError==ERROR_IO_DEVICE && st.appConfirmed && pingCalls==1);
    f=CreateFileW(mflrPath,GENERIC_READ,FILE_SHARE_READ,NULL,OPEN_EXISTING,0,NULL);
    assert(f!=INVALID_HANDLE_VALUE && ReadFile(f,&b,1,&n,NULL) && n==1 && b==0);
    CloseHandle(f); assert(DeleteFileW(mflrPath)); free(s.bytes);

    /* Disk save failure must NOT send RUN_APP */
    m=(Model){0}; s=(Snapshot){0}; memset(&st,0,sizeof st); pingCalls=0;
    assert(backupNorMflrAndRunApp(exchange,&m,progress,&m,L"Z:\\nonexistent_dir_xyz\\fail.bin",pingOk,&pingCalls,&s,ver,&st)!=0);
    assert(!st.saved && st.saveError!=0 && !st.resetSent && !m.ranApp && !st.appConfirmed && pingCalls==0);
    free(s.bytes);

    puts("BR25 offline: independent CrcDecode MFLRRO1 + split publish/RUN_APP, NOR read twice, verified file, existing-file protection and negative controls passed.");
}
