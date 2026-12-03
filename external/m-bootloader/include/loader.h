/* SPDX-License-Identifier: MIT */
#ifndef MB_LOADER_H
#define MB_LOADER_H
#include "core.h"
#ifndef LOADER_ADC2_PROBE
#define LOADER_ADC2_PROBE 0
#endif
#ifndef LOADER_ADC2_PU_US
#define LOADER_ADC2_PU_US 0
#endif
#ifndef LOADER_ADC2_STATUS_TAIL
#define LOADER_ADC2_STATUS_TAIL 0
#endif
#if LOADER_ADC2_PROBE
#undef LOADER_READ_ONLY
#define LOADER_READ_ONLY 1
#endif
#ifndef LOADER_READ_ONLY
#define LOADER_READ_ONLY 0
#endif
#if LOADER_READ_ONLY
#undef LOADER_WRITE_GATE
#define LOADER_WRITE_GATE 0
#endif
/* Device-side write gate (pi32v2_re fork): program and erase only inside a window
   armed by FC48 for this chip's unique ID. 0 builds the upstream loader unchanged. */
#ifndef LOADER_WRITE_GATE
#define LOADER_WRITE_GATE 1
#endif
/* Soft reset to the app at end of a session (FC0C), pi32v2_re fork. 0 keeps the upstream loader. */
#ifndef LOADER_RUN_APP
#define LOADER_RUN_APP 1
#endif
#if LOADER_ADC2_PROBE && (LOADER_ADC2_PU_US > 0) && LOADER_ADC2_STATUS_TAIL && LOADER_RUN_APP
#define LOADER_VERSION "PU2"
#elif LOADER_ADC2_PROBE && (LOADER_ADC2_PU_US > 0) && LOADER_ADC2_STATUS_TAIL
#define LOADER_VERSION "P20"
#elif LOADER_ADC2_PROBE && (LOADER_ADC2_PU_US > 0) && LOADER_RUN_APP
#define LOADER_VERSION "PU1"
#elif LOADER_ADC2_PROBE && (LOADER_ADC2_PU_US > 0)
#define LOADER_VERSION "PU0"
#elif LOADER_ADC2_PROBE && LOADER_RUN_APP
#define LOADER_VERSION "AD1"
#elif LOADER_ADC2_PROBE
#define LOADER_VERSION "AD0"
#elif LOADER_READ_ONLY && LOADER_RUN_APP
#define LOADER_VERSION "RO1"
#elif LOADER_READ_ONLY
#define LOADER_VERSION "RO0"
#elif LOADER_WRITE_GATE && LOADER_RUN_APP
#define LOADER_VERSION "GA1"
#elif LOADER_WRITE_GATE
#define LOADER_VERSION "G12"
#elif LOADER_RUN_APP
#define LOADER_VERSION "A12"
#else
#define LOADER_VERSION "1.2"
#endif
struct loader_services {
    struct core_nor nor;
    int (*send)(const void *, uint32_t);
    int (*receive)(void *, uint32_t);
    bool (*read_start)(uint32_t, void *, uint32_t);
    bool (*read_finish)(void);
    uint32_t (*jedec)(void);
    void (*jedec_diag)(uint8_t out[8]);
    uint16_t (*key)(void);
    void (*uid)(uint8_t [8]);
    bool (*screen_init)(unsigned);
    void (*screen_row)(unsigned, uint16_t, uint16_t, const char *, unsigned);
    void (*screen_progress)(unsigned, uint16_t);
    uint32_t entry;
    uint8_t cpu_mhz;
#if LOADER_RUN_APP
    void (*reset)(void);        /* soft reset to the app (power-control bit 4); FC0C */
#endif
#if LOADER_ADC2_PROBE
#if LOADER_ADC2_PU_US > 0
    void (*adc2_precharge)(void); /* PA10 input + weak pull-up only (DIR=1,DIE=0,PU=1,PD=0), SAR off */
#endif
    void (*adc2_begin)(void);   /* switch PA10 to analog input (DIR=1,DIE=0,PU=0,PD=0) & init SAR ch2 */
    int (*adc2_sample)(void);   /* trigger & poll one 10-bit sample (0..1023), or <0 on timeout */
    void (*adc2_end)(void);     /* disable SAR ADC */
    bool (*delay_us)(uint32_t);
#endif
};
struct loader_state {
    struct loader_services io;
    uint32_t crc_table[256];
    uint8_t buffer[2][4096];
    uint8_t error, screen;
#if LOADER_WRITE_GATE
    uint32_t gate_start, gate_end;
    bool gate_armed;
#endif
};
void loader_init(struct loader_state *, const struct loader_services *);
int loader_dispatch(struct loader_state *, const uint8_t command[31], uint8_t answer[16]);
#endif
