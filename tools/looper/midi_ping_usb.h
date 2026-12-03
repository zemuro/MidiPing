// SPDX-License-Identifier: MIT
// WinMM interface -> physical USB device -> its parent hub and connection index.
#include <cfgmgr32.h>
#include <mmddk.h>
#include <usbioctl.h>
#include <strsafe.h>
#include "midi_ping_language.h"

static const GUID hubClass = {0xf18a0e88,0xc30c,0x11d0,{0x88,0x15,0,0xa0,0xc9,0x06,0xbe,0xd8}};
typedef struct {
    WCHAR hub[1024], instance[MAX_DEVICE_ID_LEN];
    ULONG port;
} UsbPort;

static BOOL usbAncestor(DEVINST node, UsbPort *p);
static BOOL locatePort(BOOL incoming, UINT index, UsbPort *p) {
    WCHAR path[2048] = {0};
    MMRESULT rc = incoming
        ? midiInMessage((HMIDIIN)(UINT_PTR)index,DRV_QUERYDEVICEINTERFACE,(DWORD_PTR)path,sizeof path)
        : midiOutMessage((HMIDIOUT)(UINT_PTR)index,DRV_QUERYDEVICEINTERFACE,(DWORD_PTR)path,sizeof path);
    if (rc || wcsncmp(path,L"\\\\?\\",4)) return FALSE;
    WCHAR *end = wcsstr(path+4,L"#{");
    if (!end) return FALSE;
    *end = 0;
    for (WCHAR *c=path+4; *c; ++c) if (*c==L'#') *c=L'\\';
    DEVINST node;
    if (CM_Locate_DevNodeW(&node,path+4,CM_LOCATE_DEVNODE_NORMAL)!=CR_SUCCESS) return FALSE;
    return usbAncestor(node,p);
}
static BOOL usbAncestor(DEVINST node, UsbPort *p) {
    WCHAR id[MAX_DEVICE_ID_LEN],parent[MAX_DEVICE_ID_LEN];
    DEVINST up;
    for (;;) {
        if (CM_Get_Device_IDW(node,id,MAX_DEVICE_ID_LEN,0)!=CR_SUCCESS ||
            CM_Get_Parent(&up,node,0)!=CR_SUCCESS) return FALSE;
        if (!_wcsnicmp(id,L"USB\\VID_",8) && !wcsstr(id,L"&MI_")) break;
        node=up;
    }
    ULONG len=sizeof p->port, type;
    if (CM_Get_DevNode_Registry_PropertyW(node,CM_DRP_ADDRESS,&type,&p->port,&len,0)!=CR_SUCCESS ||
        type!=REG_DWORD || !p->port || CM_Get_Device_IDW(up,parent,MAX_DEVICE_ID_LEN,0)!=CR_SUCCESS)
        return FALSE;
    if (CM_Get_Device_Interface_ListW((LPGUID)&hubClass,parent,p->hub,ARRAYSIZE(p->hub),
        CM_GET_DEVICE_INTERFACE_LIST_PRESENT)!=CR_SUCCESS || !p->hub[0]) return FALSE;
    StringCchCopyW(p->instance,ARRAYSIZE(p->instance),id);
    return TRUE;
}

static BOOL sameUsb(const UsbPort *a,const UsbPort *b) {
    return a->port==b->port && !_wcsicmp(a->hub,b->hub) && !_wcsicmp(a->instance,b->instance);
}
static HANDLE openHub(const UsbPort *p) {
    return CreateFileW(p->hub,GENERIC_WRITE,FILE_SHARE_READ|FILE_SHARE_WRITE,NULL,OPEN_EXISTING,0,NULL);
}
static BOOL readDevice(HANDLE hub,ULONG port,USB_DEVICE_DESCRIPTOR *desc) {
    USB_NODE_CONNECTION_INFORMATION_EX info = {.ConnectionIndex=port};
    DWORD got=0;
    if (!DeviceIoControl(hub,IOCTL_USB_GET_NODE_CONNECTION_INFORMATION_EX,&info,sizeof info,
        &info,sizeof info,&got,NULL) || info.ConnectionStatus!=DeviceConnected ||
        info.DeviceDescriptor.bLength!=sizeof *desc) return FALSE;
    *desc=info.DeviceDescriptor;
    return TRUE;
}
static const WCHAR *family(USHORT vid,USHORT pid) {
    if (vid!=0x4c4a) return NULL;
    switch (pid) {
    case 0x2542: return L"BR25";
    case 0x3442: return L"BR28";
    case 0x8057: return L"WL82";
    default: return NULL;
    }
}

static DWORD descriptor(HANDLE hub, ULONG port, BYTE type, BYTE index, WORD lang,
                        BYTE *dest, WORD size) {
    DWORD head=sizeof(USB_DESCRIPTOR_REQUEST), got=0;
    USB_DESCRIPTOR_REQUEST *r=calloc(1,head+size);
    if (!r) return 0;
    r->ConnectionIndex=port;
    r->SetupPacket.bmRequest=0x80;
    r->SetupPacket.bRequest=6;
    r->SetupPacket.wValue=((WORD)type<<8)|index;
    r->SetupPacket.wIndex=lang;
    r->SetupPacket.wLength=size;
    if (DeviceIoControl(hub,IOCTL_USB_GET_DESCRIPTOR_FROM_NODE_CONNECTION,r,head+size,
        r,head+size,&got,NULL) && got>=head && got<=head+size) {
        got-=head; memcpy(dest,r->Data,got);
    } else got=0;
    free(r);
    return got;
}

static void usbText(HANDLE hub,ULONG port,const USB_DEVICE_DESCRIPTOR *d,WCHAR *text,size_t cap) {
    StringCchPrintfW(text,cap,UI_TEXT(L"USB %04X:%04X · bcdDevice %04X · bcdUSB %04X · порт хаба %lu\r\n", L"USB %04X:%04X · bcdDevice %04X · bcdUSB %04X · hub port %lu\r\n"),
        d->idVendor,d->idProduct,d->bcdDevice,d->bcdUSB,port);
    BYTE buf[256];
    DWORD n=descriptor(hub,port,3,0,0,buf,255);
    if (n>=4 && buf[1]==3 && buf[0]>=4) {
        WORD lang=buf[2]|((WORD)buf[3]<<8);
        const BYTE ids[]={d->iManufacturer,d->iProduct,d->iSerialNumber};
        const WCHAR *labels[]={UI_TEXT(L"Производитель", L"Manufacturer"),UI_TEXT(L"Продукт", L"Product"),UI_TEXT(L"Серийный номер", L"Serial number")};
        for (int i=0;i<3;++i) {
            if (!ids[i]) continue;
            n=descriptor(hub,port,3,ids[i],lang,buf,255);
            if (n<2 || buf[1]!=3 || buf[0]>n || buf[0]<2 || (buf[0]&1)) continue;
            WCHAR value[128]={0};
            memcpy(value,buf+2,buf[0]-2);
            StringCchCatW(text,cap,labels[i]); StringCchCatW(text,cap,L"  ");
            StringCchCatW(text,cap,value); StringCchCatW(text,cap,L"\r\n");
        }
    }
    for (unsigned cfg=0;cfg<d->bNumConfigurations;cfg++) {
        BYTE header[9];
        if (descriptor(hub,port,2,(BYTE)cfg,0,header,9)!=9 || header[1]!=2) continue;
        WORD size=header[2]|((WORD)header[3]<<8);
        if (size<9) continue;
        BYTE *data=malloc(size);
        if (!data) break;
        n=descriptor(hub,port,2,(BYTE)cfg,0,data,size);
        for (DWORD i=0;i+2<=n && data[i]>=2 && data[i]<=n-i;i+=data[i]) {
            if (data[i+1]!=4 || data[i]<9) continue;
            WCHAR line[160];
            StringCchPrintfW(line,ARRAYSIZE(line),L"Config %u · IF %u alt %u · class %02X/%02X/%02X · EP %u\r\n",
                header[5],data[i+2],data[i+3],data[i+5],data[i+6],data[i+7],data[i+4]);
            if (FAILED(StringCchCatW(text,cap,line))) break;
        }
        free(data);
    }
}
