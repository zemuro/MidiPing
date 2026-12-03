# Included sources

| Directory | Origin | License and scope |
| --- | --- | --- |
| `external/feribot/` | [Feribot](https://github.com/zemuro/feribot), working snapshot based on `39ba904b62ad45990d0ad106271891fd61436e71` | [MIT](external/feribot/LICENSE). Windows MIDI and recovery connectors plus their transitive Zig sources. Includes local connector changes beyond that commit. |
| `external/m-bootloader/`, `tools/wl82_mflr/include/`, `tools/wl82_mflr/src/` | [m-bootloader](https://github.com/jvitkauskas/m-bootloader), base `64b74d009e6d21fe85ca60754b7c01d438214804` | [MIT](external/m-bootloader/LICENSE), [upstream notice](external/m-bootloader/NOTICE.md). Includes local adaptations for read-only access and return to the application. The WL82 build uses its own matching revisions of three C files and two headers. |
| `tools/pack_br25.zig` | [jl-uboot-tool](https://github.com/kagaimiq/jl-uboot-tool), `adb3f18889e88ac512ce0a3c4d8cc3d3cb30696a` | [MIT](#jl-uboot-tool-license). Reference implementation for the BR25 transfer encoding ported to Zig. |

The JieLi toolchain and Zig are external build tools. The application embeds the project-built RAM payloads.

## jl-uboot-tool license

MIT License

Copyright (c) 2023 Andrey Grigoryev (kagaimiq)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
