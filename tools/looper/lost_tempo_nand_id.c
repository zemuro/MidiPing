// SPDX-License-Identifier: MIT
// Fixed BR25 recovery diagnostic. Standalone, no runtime or flash driver.
typedef unsigned int u32;
#define REG(address) (*(volatile u32 *)(address))
#define OUT REG(0x1e5080)
#define IN  REG(0x1e5084)
#define DIR REG(0x1e5088)
#define DIE REG(0x1e508c)
#define CS 4u
#define MISO 8u
#define CLK 16u
#define MOSI 32u
#define PINS (CS | MISO | CLK | MOSI)

static inline __attribute__((always_inline)) void settle(void) {
    for (volatile unsigned i = 0; i < 12; ++i) {}
}

void probe(void) {
    volatile u32 *result = (volatile u32 *)0x12180;
    result[0] = 0;
    result[1] = result[2] = 0;
    // Avoid taking a peripheral away from the ROM if it is already active.
    if (REG(0x1e1d00) & 1) {
        result[0] = 0x42555359;
        return;
    }
    u32 out = OUT, dir = DIR, die = DIE;
    OUT = (OUT & ~(CLK | MOSI)) | CS;
    DIE |= PINS;
    DIR = (DIR & ~(CS | CLK | MOSI)) | MISO;
    for (unsigned pass = 1; pass <= 2; ++pass) {
        u32 tx = 0x9f000000, rx = 0;
        settle();
        OUT &= ~CS;
        for (unsigned bit = 0; bit < 32; ++bit) {
            if (tx & 0x80000000u) OUT |= MOSI;
            else OUT &= ~MOSI;
            settle();
            OUT |= CLK;
            settle();
            rx = (rx << 1) | ((IN & MISO) != 0);
            OUT &= ~CLK;
            tx <<= 1;
        }
        OUT |= CS;
        result[pass] = rx;
    }
    DIR = (DIR & ~PINS) | (dir & PINS);
    OUT = (OUT & ~PINS) | (out & PINS);
    DIE = (DIE & ~PINS) | (die & PINS);
    result[0] = 0x4e414e44;
}
