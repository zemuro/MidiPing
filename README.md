<a name="english"></a>

# <img src="docs/assets/midiping.png" width="96" align="left" alt=""> MidiPing<br><sub>USB MIDI device identification and firmware backup</sub><br clear="left">

[English](#english) / [Русский](#русский)

MidiPing identifies compatible USB MIDI devices and backs up their firmware. It uses the device’s built-in USB recovery mode for **read-only access to SPI NOR flash**. The backup file is saved on your computer. To identify a device, MidiPing sends a SysEx Ping and reads the model ID from the reply.

MidiPing runs on Windows x64. Use **En / Ru** to choose the language for the interface and new reports. MidiPing remembers your choice.

### Download

Download the Windows x64 ZIP from [GitHub Releases](https://github.com/zemuro/MidiPing/releases), extract it and run `MidiPing.exe`.

### Using MidiPing

#### Compatibility

| Platform | Features | Tested | Awaiting verification |
| :--- | :--- | :--- | :--- |
| **JieLi WL82** (AC791N) | Ping + SPI NOR backup | FM-1, SMK-37 Elite, Elemental | Mini Universe, SMK-37 Pro, MKE-P37, STARRYKEY-37 PLAY, Elemental Pro, Galaxia, BlackBox, Pocket AMP, SP100, TANK-G, TANK-Gv2, TANK-B, TANK-Bv2 |
| **JieLi BR25** (AC636N, AC696N) | Ping + SPI NOR backup | SMC-PAD Pro, Lost Tempo II¹ | — |
| **GigaDevice GD32F103** | Ping only | Ammoon AP-09, Rowin LEF-332² | — |

¹ Lost Tempo II was backed up with an earlier MidiPing build using the stock loader.<br>
² Compatible FAME, Donner and Harley Benton Mini Looper pedals with the `DFU-Midi` interface also support Ping.

#### Instructions

1. Connect the device and open `MidiPing.exe`. MidiPing looks for a recognized reply and selects the input and output belonging to the same device. Click **Ping** to see the model identifier and USB details. The port lists update automatically when you connect or disconnect a device.
2. Click **Enter ROM…** to start a backup. This temporarily interrupts normal operation. When the device reappears on the same USB port in recovery mode, click **Save SPI NOR…** and choose a new filename.
3. MidiPing reads the flash twice, checks that both reads and the saved file match, and displays the SHA-256 hash. It then uses MIDI Ping to check whether the device has returned to normal mode. If the device stays in recovery mode, unplug and reconnect USB. If it has a separate power supply, disconnect that too before powering it back on. Click the report to copy it.

> **Lost Tempo II:** **NAND ID…** identifies the separate NAND chip after you confirm the board model. The firmware backup reads SPI NOR.

<a href="docs/assets/screenshots/fm-1-en.png"><img src="docs/assets/screenshots/fm-1-en.png" width="480" alt="MidiPing confirms the FM-1 firmware backup and return to normal mode."></a>

### Building from source

You need Windows x64, PowerShell, Zig 0.16.0 and the JieLi pi32v2 toolchain. Install the toolchain and set `JL_TOOLCHAIN` to the directory containing `clang.exe`, `pi32v2-ld.exe`, `pi32v2-lto-wrapper.exe`, `llvm-objcopy.exe` and `llvm-objdump.exe`.

```powershell
$env:JL_TOOLCHAIN = 'C:\JL\pi32\bin'
.\build.ps1
.\test.ps1
```

If Zig is outside your PATH, pass `-Zig 'C:\path\to\zig.exe'` to both scripts. The build compiles the RAM loaders from source and produces `out/midi_ping/MidiPing.exe`. You can run the tests without a connected device.

### GitHub Actions builds

Open **Actions → Windows release → Run workflow** to build and test the selected branch. The workflow artifact contains the Windows x64 archive and `SHA256SUMS.txt`. Pushing a tag such as `v1.0.0` runs the same tests and publishes both files to GitHub Releases if the build succeeds.

### Source code and licenses

* `tools/looper/` contains the Win32 interface, MIDI Ping, USB recovery code, resources and tests.
* `tools/br25_mflr/` and `tools/wl82_mflr/` contain the platform-specific RAM loader code and build scripts.
* `external/` contains the bundled dependencies. See [THIRD_PARTY.md](THIRD_PARTY.md) for versions, modifications and licenses.

MidiPing code is licensed under [MIT](LICENSE). MidiPing documentation is licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), © 2026 Ruslan Mazavin.

<a name="русский"></a>

# <img src="docs/assets/midiping.png" width="96" align="left" alt=""> MidiPing<br><sub><sub>Идентификация USB-MIDI-устройств и резервное копирование прошивок</sub></sub><br clear="left">

[English](#english) / [Русский](#русский)

MidiPing распознаёт совместимые USB-MIDI-устройства и сохраняет резервные копии их прошивок. В штатном режиме восстановления по USB программа обращается к флеш-памяти SPI NOR **только для чтения**. Файл резервной копии сохраняется на компьютере. Чтобы определить модель, MidiPing отправляет SysEx Ping и читает идентификатор из ответа.

MidiPing работает в Windows x64. Переключатель **En / Ru** задаёт язык интерфейса и новых отчётов. Программа запоминает выбор.

### Скачать

Скачайте ZIP-архив для Windows x64 со [страницы релизов](https://github.com/zemuro/MidiPing/releases), распакуйте его и запустите `MidiPing.exe`.

### Использование

#### Совместимость

| Платформа | Возможности | Проверено | Ожидают проверки |
| :--- | :--- | :--- | :--- |
| **JieLi WL82** (AC791N) | Ping + бэкап SPI NOR | FM-1, SMK-37 Elite, Elemental | Mini Universe, SMK-37 Pro, MKE-P37, STARRYKEY-37 PLAY, Elemental Pro, Galaxia, BlackBox, Pocket AMP, SP100, TANK-G, TANK-Gv2, TANK-B, TANK-Bv2 |
| **JieLi BR25** (AC636N, AC696N) | Ping + бэкап SPI NOR | SMC-PAD Pro, Lost Tempo II¹ | — |
| **GigaDevice GD32F103** | Только Ping | Ammoon AP-09, Rowin LEF-332² | — |

¹ На Lost Tempo II копию сняли ранней сборкой MidiPing со штатным загрузчиком.<br>
² Ping также поддерживают совместимые луперы FAME, Donner и Harley Benton Mini Looper с интерфейсом `DFU-Midi`.

#### Порядок работы

1. Подключите устройство и запустите `MidiPing.exe`. Программа ищет знакомый ответ и выбирает вход и выход одного физического устройства. Кнопка **Ping** показывает идентификатор модели и отчёт USB. При подключении и отключении устройств списки обновляются автоматически.
2. Нажмите **Перевести в ROM…**, чтобы начать резервное копирование. Устройство временно прервёт обычную работу. Когда оно появится на том же порту USB в режиме восстановления, нажмите **Сохранить SPI NOR…** и выберите новое имя файла.
3. MidiPing дважды читает NOR, сверяет данные и сохранённый файл, показывает SHA-256 и проверяет возврат устройства по MIDI Ping. Если устройство осталось в режиме восстановления, переподключите USB. Если есть отдельный блок питания, отключите и его, затем снова включите устройство. Нажмите на отчёт, чтобы скопировать его.

> У **Lost Tempo II** есть отдельная микросхема NAND. Кнопка **ID NAND…** позволяет узнать её идентификатор после подтверждения модели платы. Резервная копия прошивки считывается из SPI NOR.

<a href="docs/assets/screenshots/smc-pad-pro-ru.png"><img src="docs/assets/screenshots/smc-pad-pro-ru.png" width="480" alt="MidiPing подтверждает сохранение прошивки SMC-PAD Pro и возврат в штатный режим."></a>

### Сборка из исходников

Для сборки нужны Windows x64, PowerShell, Zig 0.16.0 и toolchain JieLi pi32v2. В каталоге toolchain нужны `clang.exe`, `pi32v2-ld.exe`, `pi32v2-lto-wrapper.exe`, `llvm-objcopy.exe` и `llvm-objdump.exe`. Установите toolchain и укажите путь к его каталогу bin.

```powershell
$env:JL_TOOLCHAIN = 'C:\JL\pi32\bin'
.\build.ps1
.\test.ps1
```

Если Zig отсутствует в PATH, передайте `-Zig 'C:\путь\zig.exe'` обоим скриптам. Готовый файл — `out/midi_ping/MidiPing.exe`. Сборка компилирует RAM-загрузчики из исходников. Тесты работают без подключённого устройства.

### Сборки GitHub Actions

В разделе **Actions → Windows release → Run workflow** можно собрать и проверить текущую ветку. В артефакте прогона появятся архив для Windows x64 и файл SHA256SUMS.txt. Отправка тега вида `v1.0.0` запускает те же тесты и публикует эти файлы в GitHub Releases после успешной сборки.

### Исходники и лицензии

* `tools/looper/` — окно Win32, MIDI Ping, работа с режимом восстановления, ресурсы и тесты.
* `tools/br25_mflr/` и `tools/wl82_mflr/` — целевые реализации и сборка RAM-загрузчиков.
* `external/` — включённые зависимости. Версии, изменения и лицензии указаны в [THIRD_PARTY.md](THIRD_PARTY.md).

Код MidiPing распространяется по [MIT](LICENSE). Документация MidiPing — [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), © 2026 Ruslan Mazavin.

[Roadmap](ROADMAP.md#english) / [Дорожная карта](ROADMAP.md#русский)
