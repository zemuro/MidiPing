# MidiPing roadmap

[English](#english) / [Русский](#русский)

## English

MidiPing identifies USB MIDI devices and backs up firmware from supported JieLi devices. It only reads device flash and saves the backup on the computer. For compatible GD32 looper pedals, MidiPing identifies the device. Switchyard handles backup and restoration.

1. **Add JieLi WL83 support on Windows.** On a named device, verify MIDI identification, entry into USB recovery on the same port, and SPI NOR backup to the existing `.bin` format. Both reads and the saved file must match. After returning to normal mode, the same device must answer MIDI Ping. Add the tested model to the compatibility table once the full cycle succeeds.
2. **Release macOS and Debian builds.** As each Feribot MIDI and SCSI transport connector becomes available, integrate it into MidiPing and adapt the interface for that OS. Before releasing each build, verify the full backup cycle on BR25 and WL82 hardware, including automatic MIDI port selection after reconnection.
3. **Save JieLi firmware backups as UF2.** Once Feribot’s UF2 format is ready, add it for both stock and custom firmware. Verify that the bytes extracted from the UF2 match the flash dump and that Feribot recognizes the target. Keep raw `.bin` available and continue reporting the SHA-256 of the flash contents so backups can be compared across formats.

WL83 is the next priority. The OS ports and UF2 support can then ship independently as their Feribot dependencies become ready.

## Русский

MidiPing определяет USB-MIDI-устройства и сохраняет резервные копии прошивок совместимых устройств на чипах JieLi. Программа только читает флеш-память устройства и сохраняет копию на компьютере. Для совместимых луперов на GD32 в MidiPing доступна идентификация, а резервным копированием и восстановлением занимается Switchyard.

1. **Добавить поддержку JieLi WL83 в Windows.** На конкретной модели проверить идентификацию по MIDI, переход в режим восстановления на том же порту USB и сохранение SPI NOR в привычный формат `.bin`. Оба чтения и сохранённый файл должны совпасть. После возврата в штатный режим то же устройство должно ответить на MIDI Ping. После проверки полного цикла добавить модель в таблицу совместимости.
2. **Выпустить сборки для macOS и Debian.** По мере готовности коннекторов MIDI и SCSI в Feribot подключить их в MidiPing и адаптировать интерфейс под каждую ОС. Перед выпуском каждой сборки проверить полный цикл резервного копирования на устройствах BR25 и WL82, включая автоматический выбор MIDI-портов после переподключения.
3. **Сохранять прошивки JieLi в UF2.** Когда формат UF2 в Feribot будет готов, добавить сохранение в нём как штатных, так и пользовательских прошивок. Проверить, что извлечённые из UF2 байты совпадают с дампом, а Feribot правильно определяет целевое устройство. Сохранить возможность выгрузки в `.bin` и по-прежнему указывать SHA-256 содержимого флеш-памяти, чтобы можно было сравнивать копии в разных форматах.

Ближайший приоритет — WL83. Затем сборки для новых ОС и поддержку UF2 можно выпускать независимо, по мере готовности соответствующих компонентов Feribot.
