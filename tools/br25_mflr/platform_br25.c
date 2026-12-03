/* SPDX-License-Identifier: MIT */
/*
 * Minimal read-only BR25 (AC636N) SPI NOR HAL and soft-reset primitive for MFLR.
 * Register bases follow external/fw-AC63_BT_SDK/include_lib/driver/cpu/br25/asm/br25.h
 * and external/fw-AC63_BT_SDK/cpu/br25/tools/rom.lst.
 */
#include "platform.h"
#include <string.h>

#define BR25_LS_BASE    0x001e0000u
#define BR25_HS_BASE    0x001f0000u
#define BR25_SFC_CON    (BR25_HS_BASE + 0x0200u)
#define BR25_SPI0       (BR25_LS_BASE + 0x1c00u)
#define BR25_PORTA      (BR25_LS_BASE + 0x5000u)
#define BR25_PORTD      (BR25_LS_BASE + 0x50c0u)
#define BR25_IOMAP_CON0 (BR25_LS_BASE + 0x5118u)
#define BR25_IOMAP_CON1 (BR25_LS_BASE + 0x511cu)

#define BR25_NVRAM_TAG0 0x00010884u
#define BR25_NVRAM_TAG1 0x00010888u
#define BR25_CHIP_RESET 0x00117fccu
#define BR25_FLASH_POWERON 0x00117fd4u
#define BR25_ROM_MDELAY 0x001162beu

#define PD_REG(off)     REG(BR25_PORTD + (off))

static bool failed;
static uint32_t cached_jedec;
static uint32_t capacity;
static uint8_t diag_stage;
static uint8_t diag_rx_count;
static uint8_t diag_rx[3];
static uint16_t diag_con;
static uint32_t cs_port;
static unsigned cs_pin;

static void settle(unsigned n) {
    while (n--)
        __asm__ volatile("nop" ::: "memory");
}

static bool wait_mask(uint32_t address, uint32_t mask, bool value) {
    for (uint32_t n = 3000000u; n; --n) {
        if (!!(REG(address) & mask) == value)
            return true;
    }
    if (!failed)
        diag_con = (uint16_t)REG(BR25_SPI0);
    failed = true;
    return false;
}

bool hal_fault(void) { return failed; }
void hal_fault_clear(void) { failed = false; }

static void cs(bool high) {
    if (high) REG(cs_port) |= BIT(cs_pin);
    else      REG(cs_port) &= ~BIT(cs_pin);
    settle(40);
}

static uint8_t spi_byte(uint8_t v, bool rx) {
    if (failed) return 0xff;
    if (rx) REG(BR25_SPI0) |= BIT(12);
    else    REG(BR25_SPI0) &= ~BIT(12);
    REG(BR25_SPI0 + 8u) = v;
    sync_cpu();
    bool ok = wait_mask(BR25_SPI0, BIT(15), true);
    uint8_t r = (uint8_t)REG(BR25_SPI0 + 8u);
    REG(BR25_SPI0) |= BIT(14);
    return ok ? r : 0xff;
}

static void spi_single(void) {
    REG(BR25_SPI0) &= ~((3u << 10) | BIT(12));
}

static void cmd_start(uint8_t op) {
    spi_single();
    cs(false);
    spi_byte(op, false);
}

static uint32_t read_jedec_raw(void) {
    cmd_start(0x9fu);
    if (failed && diag_stage == 0)
        diag_stage = 3;
    uint32_t id = 0;
    for (unsigned i = 0; i < 3; i++) {
        uint8_t b = spi_byte(0xff, true);
        if (!failed) {
            diag_rx[i] = b;
            diag_rx_count = (uint8_t)(i + 1);
        } else if (diag_stage == 0) {
            diag_stage = (uint8_t)(4u + i);
        }
        id = (id << 8) | b;
    }
    cs(true);
    return id;
}

static void stock_route(unsigned route, unsigned baud) {
    diag_stage = 0;
    diag_rx_count = 0;
    diag_rx[0] = diag_rx[1] = diag_rx[2] = 0;
    diag_con = 0;

    /* br25loader.bin 0x13ce0, 0x13e50: SPI0, default configuration 0x10300. */
    ((void (*)(void))(uintptr_t)BR25_FLASH_POWERON)();
    ((void (*)(unsigned))(uintptr_t)BR25_ROM_MDELAY)(20);
    REG(BR25_SFC_CON) = 0;
    REG(BR25_SPI0) = 0x28u;
    REG(BR25_SPI0 + 4u) = baud;
    REG(BR25_IOMAP_CON1) &= ~BIT(1);
    REG(BR25_IOMAP_CON0) = (REG(BR25_IOMAP_CON0) & ~(3u << 2)) | (route << 2);
    cs_port = route ? BR25_PORTA : BR25_PORTD;
    cs_pin = route ? 13u : 3u;
    unsigned di = route ? 14u : 2u;
    REG(cs_port) |= BIT(cs_pin);
    REG(cs_port + 0x08u) &= ~BIT(cs_pin);
    PD_REG(0x08u) &= ~BIT(0);
    PD_REG(0x1cu) |= BIT(0);
    PD_REG(0x08u) &= ~BIT(1);
    REG(cs_port + 0x08u) |= BIT(di);
    REG(cs_port + 0x0cu) |= BIT(di);
    REG(cs_port + 0x10u) |= BIT(di);
    REG(cs_port + 0x14u) &= ~BIT(di);
    REG(BR25_SPI0) |= BIT(14) | BIT(0);
    cs(true);
}

bool flash_init(unsigned width, unsigned baud) {
    (void)width;
    stock_route(0, baud);
    cmd_start(0xabu);
    for (unsigned i = 0; i < 3; ++i) spi_byte(0, false);
    spi_byte(0xff, true);
    cs(true);
    if (failed) diag_stage = 7;
    ((void (*)(unsigned))(uintptr_t)BR25_ROM_MDELAY)(1);

    cached_jedec = read_jedec_raw();
    /* Stock 0x140c6..0x140f0: switch route exactly once on an empty bus. */
    if (!failed && (cached_jedec == 0 || cached_jedec == 0xffffffu)) {
        stock_route(1, baud);
        cached_jedec = read_jedec_raw();
    }
    if (diag_stage == 0)
        diag_con = (uint16_t)REG(BR25_SPI0);
    if (failed || cached_jedec == 0 || cached_jedec == 0xffffffu) {
        capacity = 0;
        return false;
    }
    uint8_t cap_code = (uint8_t)(cached_jedec & 0xffu);
    capacity = (cap_code >= 0x10u && cap_code <= 0x18u) ? (1u << cap_code) : 0u;
    return capacity != 0;
}

uint32_t flash_jedec(void) {
    return cached_jedec;
}

void flash_jedec_diag(uint8_t out[8]) {
    out[0] = diag_stage;
    out[1] = diag_rx_count;
    out[2] = diag_rx[0];
    out[3] = diag_rx[1];
    out[4] = diag_rx[2];
    out[5] = (uint8_t)(diag_con & 0xffu);
    out[6] = (uint8_t)(diag_con >> 8);
    out[7] = cs_port == BR25_PORTA ? 0xa7u : 0xa5u;
}

uint32_t flash_capacity(void) {
    return capacity;
}

void flash_uid(uint8_t out[8]) {
    memset(out, 0, 8);
    cmd_start(0x4bu);
    for (int i = 0; i < 4; i++) spi_byte(0xff, false);
    for (int i = 0; i < 8; i++) out[i] = spi_byte(0xff, true);
    cs(true);
}

bool flash_read(void *ctx, uint32_t address, void *out, uint32_t size) {
    (void)ctx;
    if (failed || !capacity || address > capacity || size > capacity - address)
        return false;
    uint8_t *dst = (uint8_t *)out;
    cmd_start(0x03u);
    spi_byte((uint8_t)(address >> 16), false);
    spi_byte((uint8_t)(address >> 8), false);
    spi_byte((uint8_t)address, false);
    for (uint32_t i = 0; i < size; i++)
        dst[i] = spi_byte(0xff, true);
    cs(true);
    return !failed;
}

/* Read-only build: flash_program/flash_erase stay disabled. */
bool flash_dma_start(uint32_t a, void *o, uint32_t s) { (void)a; (void)o; (void)s; return false; }
bool flash_dma_finish(void) { return false; }
bool flash_program(void *c, uint32_t a, const void *d, uint32_t s) { (void)c; (void)a; (void)d; (void)s; return false; }
bool flash_erase(void *c, uint32_t a, uint32_t s) { (void)c; (void)a; (void)s; return false; }

void gpio_output(unsigned p, unsigned n, bool v) { (void)p; (void)n; (void)v; }
void gpio_level(unsigned p, unsigned n, bool v) { (void)p; (void)n; (void)v; }
void gpio_input(unsigned p, unsigned n, bool u, bool d) { (void)p; (void)n; (void)u; (void)d; }
bool gpio_read(unsigned p, unsigned n) { (void)p; (void)n; return false; }
void hal_early(void) {}
bool hal_clock_a(void) { return true; }
unsigned hal_clock_b(void) { return 48; }
void hal_timer_clock(unsigned mhz) { (void)mhz; }
bool hal_delay_us(uint32_t us) { settle(us * 12u); return true; }
uint8_t p33_read(unsigned a) { (void)a; return 0; }
void p33_write(unsigned a, uint8_t v) { (void)a; (void)v; }
void p33_or(unsigned a, uint8_t v) { (void)a; (void)v; }
void p33_and(unsigned a, uint8_t v) { (void)a; (void)v; }
uint32_t hal_efuse(unsigned bank, unsigned row) { (void)bank; (void)row; return 0; }

/* Clear USB update marker in nvram_list and trigger BR25 ROM chip_reset (P3_PMU_CON0 BIT(4)). */
void hal_reset(void) {
    REG(BR25_NVRAM_TAG0) = 0;
    REG(BR25_NVRAM_TAG1) = 0;
    sync_cpu();
    ((void (*)(void))(uintptr_t)BR25_CHIP_RESET)();
    for (;;) {}
}
