# Included sources

| Directory | Origin | License and scope |
| --- | --- | --- |
| `external/feribot/` | [Feribot](https://github.com/zemuro/feribot), working snapshot based on `39ba904b62ad45990d0ad106271891fd61436e71` | [MIT](external/feribot/LICENSE). Windows MIDI and recovery connectors plus their transitive Zig sources. Includes local connector changes beyond that commit. |
| `external/m-bootloader/`, `tools/wl82_mflr/include/`, `tools/wl82_mflr/src/` | [m-bootloader](https://github.com/jvitkauskas/m-bootloader), base `64b74d009e6d21fe85ca60754b7c01d438214804` | [MIT](external/m-bootloader/LICENSE), [upstream notice](external/m-bootloader/NOTICE.md). Includes local adaptations for read-only access and return to the application. The WL82 build uses its own matching revisions of three C files and two headers. |
| `external/jl-uboot-tool/jltech/` | [jl-uboot-tool](https://github.com/kagaimiq/jl-uboot-tool), `adb3f18889e88ac512ce0a3c4d8cc3d3cb30696a` | [MIT](external/jl-uboot-tool/LICENSE). The Python cipher and CRC modules are used to package the BR25 RAM payloads. |

The JieLi toolchain, Zig, Python and crcmod are external build tools. The application embeds the project-built RAM payloads.
