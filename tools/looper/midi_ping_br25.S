// RAM payloads embedded in MidiPing.
.section .rdata,"dr"
.balign 16
.globl br25_nand_probe
br25_nand_probe:
.incbin "out/midi_ping/nand.transfer"
.globl br25_nand_mask
br25_nand_mask:
.incbin "out/midi_ping/nand.readmask"
.globl br25_mflr_loader
br25_mflr_loader:
.incbin "out/br25_mflr/br25-mflr-ro1.transfer"
.globl br25_mflr_loader_end
br25_mflr_loader_end:
.balign 16
.globl wl82_ro1_loader
wl82_ro1_loader:
.incbin "out/wl82_mflr/mflr-probe-a.bin"
