/* SPDX-License-Identifier: MIT */
#include "loader.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(cond) do { if (!(cond)) { fprintf(stderr, "FAILED line %d: %s\n", __LINE__, #cond); return 1; } } while (0)

static uint8_t sim_nor[65536];
static uint8_t tx_buf[4096];
static uint32_t tx_len;
static int reset_called;

static int sim_send(const void *data, uint32_t n) {
    if (tx_len + n > sizeof(tx_buf)) abort();
    memcpy(tx_buf + tx_len, data, n);
    tx_len += n;
    return 0;
}

static int sim_receive(void *data, uint32_t n) {
    memset(data, 0, n);
    return 0;
}

static bool sim_read(void *ctx, uint32_t addr, void *out, uint32_t n) {
    (void)ctx;
    if (addr > sizeof(sim_nor) || n > sizeof(sim_nor) - addr) return false;
    memcpy(out, sim_nor + addr, n);
    return true;
}

static uint32_t sim_jedec(void) { return 0x856010u; }
static void sim_uid(uint8_t out[8]) { memset(out, 0xaa, 8); }
static void sim_reset(void) { reset_called++; }

static void make_cbw(uint8_t cbw[31], uint16_t op, uint32_t count, uint8_t dir_in, uint32_t addr, uint16_t len) {
    memset(cbw, 0xff, 31);
    cbw[0] = 'U'; cbw[1] = 'S'; cbw[2] = 'B'; cbw[3] = 'C';
    cbw[8] = (uint8_t)count; cbw[9] = (uint8_t)(count >> 8);
    cbw[10] = (uint8_t)(count >> 16); cbw[11] = (uint8_t)(count >> 24);
    cbw[12] = dir_in ? 0x80u : 0x00u;
    cbw[14] = 16;
    cbw[15] = (uint8_t)(op >> 8); cbw[16] = (uint8_t)op;
    cbw[17] = (uint8_t)(addr >> 24); cbw[18] = (uint8_t)(addr >> 16);
    cbw[19] = (uint8_t)(addr >> 8); cbw[20] = (uint8_t)addr;
    cbw[21] = (uint8_t)(len >> 8); cbw[22] = (uint8_t)len;
}

int main(void) {
    for (size_t i = 0; i < sizeof(sim_nor); i++) sim_nor[i] = (uint8_t)(i ^ (i >> 8));

    struct loader_state st;
    struct loader_services io = {
        .nor = { { 0, sizeof(sim_nor), sim_read }, 0, 0 },
        .send = sim_send,
        .receive = sim_receive,
        .jedec = sim_jedec,
        .uid = sim_uid,
        .entry = LOADER_ADDRESS,
        .cpu_mhz = 48,
        .reset = sim_reset,
    };
    loader_init(&st, &io);

    uint8_t cbw[31], ans[16];

    /* FC40: MFLRRO1 + entry 0x12000 */
    make_cbw(cbw, 0xfc40u, 16, 1, 0, 0);
    CHECK(loader_dispatch(&st, cbw, ans) == 1 && st.error == 0);
    CHECK(memcmp(ans + 2, "MFLRRO1", 7) == 0);
    CHECK(core_be32(ans + 10) == 0x12000u);

    /* FC0A: JEDEC + capacity */
    make_cbw(cbw, 0xfc0au, 16, 1, 0, 0);
    CHECK(loader_dispatch(&st, cbw, ans) == 1 && st.error == 0);
    CHECK(ans[2] == 3 && ans[4] == 0x10 && ans[5] == 0x60 && ans[6] == 0x85);

    /* FC14: block limit 4096 */
    make_cbw(cbw, 0xfc14u, 16, 1, 0, 0);
    CHECK(loader_dispatch(&st, cbw, ans) == 1 && st.error == 0);
    CHECK(core_be32(ans + 2) == 4096u);

    /* FD05: valid read + bounds error */
    tx_len = 0;
    make_cbw(cbw, 0xfd05u, 256, 1, 0x100u, 256);
    CHECK(loader_dispatch(&st, cbw, ans) == 1 && st.error == 0 && tx_len == 256);
    CHECK(memcmp(tx_buf, sim_nor + 0x100u, 256) == 0);

    make_cbw(cbw, 0xfd05u, 256, 1, sizeof(sim_nor) - 128, 256);
    CHECK(loader_dispatch(&st, cbw, ans) == 1 && st.error == 3);

    /* Write/erase opcodes must be rejected (unknown) */
    const uint16_t blocked[] = { 0xfb00u, 0xfb01u, 0xfb02u, 0xfb04u, 0xfc12u, 0xfc48u };
    for (size_t i = 0; i < sizeof(blocked) / sizeof(blocked[0]); i++) {
        make_cbw(cbw, blocked[i], 16, 0, 0, 0);
        CHECK(loader_dispatch(&st, cbw, ans) == 0);
    }

    /* FC0C: RUN_APP sends 16-byte echo and invokes reset() */
    tx_len = 0;
    reset_called = 0;
    make_cbw(cbw, 0xfc0cu, 16, 1, 0, 0);
    CHECK(loader_dispatch(&st, cbw, ans) == 1);
    CHECK(tx_len == 16 && tx_buf[0] == 0xfc && tx_buf[1] == 0x0c && reset_called == 1);

    puts("br25_mflr host tests passed: MFLRRO1, FC0A, FC14, FD05 bounds, read-only gate, FC0C RUN_APP.");
    return 0;
}
