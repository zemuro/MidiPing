// SPDX-License-Identifier: MIT
#define UNICODE
#define _UNICODE
#include <windows.h>
#include <mmsystem.h>
#include <stdio.h>
#include <assert.h>
#include "midi_ping_usb.h"

int main(int argc,char **argv) {
    assert(!wcscmp(family(0x4c4a,0x3442),L"BR28"));
    assert(!wcscmp(family(0x4c4a,0x2542),L"BR25"));
    assert(!wcscmp(family(0x4c4a,0x8057),L"WL82"));
    assert(!family(0x4c4a,0xc755) && !family(0x0416,0x5555) && !family(0x1234,0x3442));
    UsbPort a={.hub=L"Hub-A",.port=1,.instance=L"Device-A"}, b=a;
    assert(sameUsb(&a,&b));
    b.port=2; assert(!sameUsb(&a,&b)); b=a;
    b.hub[0]=L'X'; assert(!sameUsb(&a,&b)); b=a;
    b.instance[0]=L'X'; assert(!sameUsb(&a,&b));
    if (argc==1) return 0;
    if (argc!=2 || strcmp(argv[1],"--descriptors")) return 2;
    unsigned count=0;
    for (UINT i=0;i<midiInGetNumDevs();i++) {
        if (!locatePort(TRUE,i,&a)) continue;
        HANDLE hub=openHub(&a);
        USB_DEVICE_DESCRIPTOR d;
        if (hub==INVALID_HANDLE_VALUE) continue;
        if (readDevice(hub,a.port,&d)) {
            WCHAR text[8192];
            usbText(hub,a.port,&d,text,ARRAYSIZE(text));
            printf("IN %u: %04X:%04X bcdDevice %04X port %lu · ",i,d.idVendor,d.idProduct,d.bcdDevice,a.port);
            BOOL match=FALSE;
            for (UINT o=0;o<midiOutGetNumDevs();o++)
                if (locatePort(FALSE,o,&b) && sameUsb(&a,&b)) {printf("OUT %u ",o);match=TRUE;}
            printf("interfaces=%d\n",wcsstr(text,L"· IF ")!=NULL);
            if (match && wcsstr(text,L"· IF ")) count++;
        }
        CloseHandle(hub);
    }
    return count?0:1;
}
