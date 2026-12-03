// SPDX-License-Identifier: MIT
// Alternate window entry point: exercise the real child-process boundary
// twice. Invalid indices are rejected before MIDI enumeration.
#include <stdint.h>
#include <stdio.h>
#include <windows.h>
#include <mmsystem.h>
#include "midi_ping_trace.h"
#include <string.h>

extern const char *midi_ping(unsigned, unsigned);
extern int midi_named_identity(void);
extern void midi_set_english(int);
int midi_verify_output(void) { return 0; }
int midi_match_disk(void *ctx, uint32_t node) { (void)ctx; (void)node; return 0; }

int run_window(void) {
    for (int i = 0; i < 2; ++i) {
        midi_set_english(i);
        const char *report = midi_ping(UINT32_MAX, UINT32_MAX);
        if (!strstr(report, i ? "MIDI error (PortMissing)" : "Ошибка MIDI (PortMissing)") || midi_named_identity()) {
            fprintf(stderr, "Unexpected worker report: %s\n", report);
            return 1;
        }
    }
    puts("Two isolated identity workers returned their reports.");
    return 0;
}
