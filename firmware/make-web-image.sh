#!/bin/sh
# Compila il firmware e aggiorna l'immagine del web flasher (docs/firmware/).
# Builds the firmware and refreshes the web flasher image.
# Dopo: aggiorna "version" in docs/manifest.json e nella pagina, poi commit e push.
set -e
cd "$(dirname "$0")"
. "$HOME/export-esp.sh"
"$HOME/.cargo/bin/cargo" build --release
"$HOME/.cargo/bin/espflash" save-image --chip esp32s3 --merge --skip-padding --flash-size 4mb \
  target/xtensa-esp32s3-none-elf/release/cyd-deck-fw ../docs/firmware/cyd-deck-fw.bin
# Il web flasher scrive due pezzi e salta la zona del Wi-Fi (0x9000-0xffff): l'immagine unica la cancellerebbe.
# The web flasher writes two parts and skips the Wi-Fi area (0x9000-0xffff): the single image would wipe it.
cd ../docs/firmware
head -c 36864 cyd-deck-fw.bin > cyd-deck-boot.bin     # 0x0-0x8fff: bootloader + tabella partizioni
tail -c +65537 cyd-deck-fw.bin > cyd-deck-app.bin     # da 0x10000: programma
echo "ok: docs/firmware/cyd-deck-{fw,boot,app}.bin"
