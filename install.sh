#!/usr/bin/env bash
# Installa CYD Deck con un solo comando: firmware sulla scheda e programma sul PC (Linux x86_64).
# Installs CYD Deck in one go: firmware on the board and desktop app on the PC (Linux x86_64).
#
# ALPHA, EXPERIMENTAL: not tested on a real board yet / non ancora testato su una scheda vera.
#
#   curl -fsSL https://raw.githubusercontent.com/Gabritech14/cyd-deck/main/install.sh | bash
#
# Opzioni / options:  ... | bash -s -- --help
# Si può rilanciare quando vuoi: aggiorna tutto senza toccare la config né il Wi-Fi della scheda.
set -euo pipefail

REPO=Gabritech14/cyd-deck
RAW=https://raw.githubusercontent.com/$REPO/main
# esptool ufficiale di Espressif, versione fissata: non serve Python.
ESPTOOL_VERSION=5.7.0
ESPTOOL_SHA256=f35ac7ab299b1fcdcf2a583ef447705dcc2409c48ecf34178bb30587253b042b

BIN=$HOME/.local/bin/cyd-deck
UDEV_RULE=/etc/udev/rules.d/70-cyd-deck.rules
CONF=${XDG_CONFIG_HOME:-}
[[ $CONF == /* ]] || CONF=$HOME/.config

FLASH=1 APP=1 ERASE=0 YES=0 PORT=''
WORK='' DAEMON_STOPPED=0 FLASH_RESULT=skipped

case ${LC_ALL:-${LC_MESSAGES:-${LANG:-}}} in it*) IT=1 ;; *) IT=0 ;; esac
t() { if ((IT)); then printf '%s' "$1"; else printf '%s' "$2"; fi; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$(t "$1" "$2")"; }
say() { printf '    %s\n' "$(t "$1" "$2")"; }
warn() { printf '\033[33m  ! %s\033[0m\n' "$(t "$1" "$2")" >&2; }
die() { printf '\033[31m  x %s\033[0m\n' "$(t "$1" "$2")" >&2; exit 1; }

usage() {
  t "uso: install.sh [opzioni]
  --no-flash    installa solo il programma sul PC
  --no-app      flasha solo la scheda
  --port PORTA  porta della scheda (es. /dev/ttyACM0), se non viene trovata da sola
  --erase       cancella tutta la scheda prima del flash (dimentica anche il Wi-Fi)
  --yes         non chiede conferme
" "usage: install.sh [options]
  --no-flash    only install the desktop app
  --no-app      only flash the board
  --port PORT   the board's port (e.g. /dev/ttyACM0) if it isn't found on its own
  --erase       erase the whole board before flashing (it forgets the Wi-Fi too)
  --yes         don't ask for confirmation
"
}

has_tty() { { : </dev/tty; } 2>/dev/null; }

# Con `curl | bash` lo standard input è lo script: le risposte si leggono dal terminale.
ask() {
  ((YES)) && return 0
  has_tty || return 1
  local r
  printf '  ? %s [%s] ' "$(t "$1" "$2")" "$(t S/n Y/n)" >/dev/tty
  read -r r </dev/tty || return 1
  [[ $r =~ ^([sSyY].*)?$ ]]
}

get() { curl -fsSL --retry 3 --proto '=https' -o "$2" "$1" || die "download non riuscito: $1" "download failed: $1"; }

check_sha() {
  echo "$2  $1" | sha256sum -c --status - || die "file scaricato danneggiato: ${1##*/}" "corrupted download: ${1##*/}"
}

# Porte USB dell'ESP32-S3 (303a:1001), come fa il programma.
find_ports() {
  local d usb
  for d in /sys/class/tty/ttyACM*; do
    [[ -e $d/device ]] || continue
    usb=$(readlink -f "$d/device")/..
    [[ $(cat "$usb/idVendor" 2>/dev/null) == 303a && $(cat "$usb/idProduct" 2>/dev/null) == 1001 ]] || continue
    echo "/dev/${d##*/}"
  done
}

# Ferma solo il programma in background, non l'editor: potrebbe avere modifiche non salvate.
stop_daemon() {
  local pid args i
  for pid in $(pgrep -u "$EUID" -x cyd-deck || true); do
    mapfile -d '' -t args 2>/dev/null <"/proc/$pid/cmdline" || continue
    [[ ${args[1]:-run} == run ]] || continue
    kill "$pid" 2>/dev/null || continue
    DAEMON_STOPPED=1
    for ((i = 0; i < 30; i++)); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.1
    done
  done
}

start_daemon() {
  local exe=$BIN
  [[ -x $exe ]] || exe=$(command -v cyd-deck) || return 1
  mkdir -p "$HOME/.cache/cyd-deck"
  (cd "$HOME" && setsid -f "$exe" run </dev/null >"$HOME/.cache/cyd-deck/daemon.log" 2>&1)
  DAEMON_STOPPED=0
}

# shellcheck disable=SC2329  # la chiama trap
cleanup() {
  [[ -z $WORK ]] || rm -rf "$WORK"
  # Se ci si ferma a metà, il deck torna a funzionare come prima.
  if ((DAEMON_STOPPED)); then start_daemon || true; fi
}

install_app() {
  step "Programma per il PC" "Desktop app"
  local line url sha
  get "https://api.github.com/repos/$REPO/releases/latest" "$WORK/release.json"
  line=$(awk -F'"' '
    $2 == "digest" { d = $4 }
    $2 == "browser_download_url" { if ($4 ~ /-x86_64\.AppImage$/) { print $4, d; exit } d = "" }
  ' "$WORK/release.json")
  read -r url sha <<<"$line"
  [[ -n $url ]] || die "nell'ultima versione non c'è l'AppImage" "the latest release has no AppImage"
  say "scarico ${url##*/}" "downloading ${url##*/}"
  get "$url" "$WORK/app.AppImage"
  [[ -z $sha ]] || check_sha "$WORK/app.AppImage" "${sha#sha256:}"
  # Dentro c'è un solo programma: estratto non ha bisogno di FUSE e resta `cyd-deck`.
  chmod +x "$WORK/app.AppImage"
  (cd "$WORK" && ./app.AppImage --appimage-extract >/dev/null)
  mkdir -p "${BIN%/*}"
  install -m755 "$WORK/squashfs-root/usr/bin/cyd-deck" "$BIN.new"
  mv -f "$BIN.new" "$BIN"
  # Il messaggio su hyprland.conf qui non serve: ci pensa hyprland_autostart.
  env -u HYPRLAND_INSTANCE_SIGNATURE -u APPIMAGE "$BIN" install | sed 's/^/    /'
  hyprland_autostart

  local other
  other=$(command -v cyd-deck || true)
  if [[ -n $other && $other != "$BIN" ]]; then
    warn "nel PATH c'è anche un altro cyd-deck: $other. Quello appena installato è $BIN" \
      "there's another cyd-deck in your PATH: $other. The one just installed is $BIN"
  fi
  if ! command -v playerctl >/dev/null; then
    if command -v pacman >/dev/null && ask "Installo playerctl (serve ai tasti del lettore musicale)?" "Install playerctl (used by the music player keys)?"; then
      sudo pacman -S --needed --noconfirm playerctl || warn "playerctl non installato" "playerctl not installed"
    else
      warn "per i tasti del lettore musicale installa playerctl" "install playerctl for the music player keys"
    fi
  fi
  command -v wpctl >/dev/null || warn "per i tasti del volume serve wpctl (WirePlumber)" "the volume keys need wpctl (WirePlumber)"
}

# Hyprland non legge l'avvio automatico standard: si aggiunge una riga alla sua config (Lua o vecchia).
hyprland_autostart() {
  local main user file entry desktop found
  if [[ -f $CONF/hypr/hyprland.lua ]]; then
    main=$CONF/hypr/hyprland.lua user=$CONF/caelestia/hypr-user.lua
    entry='hl.on("hyprland.start", function() hl.exec_cmd("~/.local/bin/cyd-deck run") end)'
  elif [[ -f $CONF/hypr/hyprland.conf ]]; then
    main=$CONF/hypr/hyprland.conf user=$CONF/caelestia/hypr-user.conf
    entry='exec-once = ~/.local/bin/cyd-deck run'
  else
    return 0
  fi
  # Con UWSM anche l'avvio standard funziona: senza questa riga partirebbero due copie.
  desktop=$CONF/autostart/cyd-deck.desktop
  grep -qs '^NotShowIn=' "$desktop" || echo 'NotShowIn=Hyprland;' >>"$desktop"

  # Le dotfile Caelestia si aggiornano da git: le aggiunte vanno nel file dell'utente.
  file=$main
  if [[ -f $user ]] && grep -q 'hypr-user' "$main"; then file=$user; fi

  found=$(grep -RhEi --include='*.lua' --include="*.conf" 'cyd[-_]deck' "$CONF/hypr" "$CONF/caelestia" 2>/dev/null |
    grep -Ev '^[[:space:]]*(--|#)' | grep -E 'exec' | head -1 || true)
  if [[ $found == *.local/bin/cyd-deck* ]]; then
    say "avvio con Hyprland: già a posto" "start with Hyprland: already set up"
  elif [[ -n $found ]]; then
    warn "Hyprland avvia già un altro cyd-deck. Per usare questa versione cambia la riga: $found" \
      "Hyprland already starts another cyd-deck. To use this version change the line: $found"
    say "nuova riga: $entry" "new line: $entry"
  elif [[ $file == *.lua ]] && grep -qE '^return\b' "$file"; then
    warn "aggiungi a mano a $file, prima di return: $entry" "add this to $file by hand, before return: $entry"
  elif ask "Aggiungo l'avvio automatico a $file?" "Add the autostart line to $file?"; then
    cp -L "$file" "$file.bak-cyd-deck"
    printf '\n%s CYD Deck\n%s\n' "$([[ $file == *.lua ]] && echo -- || echo '#')" "$entry" >>"$file"
    say "aggiunto (copia di prima: $file.bak-cyd-deck)" "added (previous copy: $file.bak-cyd-deck)"
  else
    say "per l'avvio automatico aggiungi a $file: $entry" "to start it at login add to $file: $entry"
  fi
}

# Permesso di usare la porta: una regola udev vale subito, senza uscire e rientrare.
serial_access() {
  [[ -r $PORT && -w $PORT ]] && return 0
  step "Permesso per la porta USB (chiede la password)" "USB port access (asks for your password)"
  command -v sudo >/dev/null || { warn "serve sudo per il permesso sulla porta" "sudo is needed for port access"; return 1; }
  sudo tee "$UDEV_RULE" >/dev/null <<'RULE' || return 1
# CYD Deck (ESP32-S3)
SUBSYSTEM=="tty", ATTRS{idVendor}=="303a", ATTRS{idProduct}=="1001", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
RULE
  sudo udevadm control --reload && sudo udevadm trigger --subsystem-match=tty --action=change && sudo udevadm settle || true
  [[ -r $PORT && -w $PORT ]] && return 0
  # Senza una sessione grafica locale (es. ssh) la regola non basta: si ripiega sul gruppo.
  local group
  group=$(stat -c %G "$PORT")
  [[ $group == uucp || $group == dialout ]] || { warn "non posso usare $PORT" "can't use $PORT"; return 1; }
  sudo usermod -aG "$group" "$USER" || return 1
  warn "ti ho aggiunto al gruppo $group: esci, rientra e rilancia il comando" "added you to the $group group: log out, log back in and run this again"
  return 1
}

choose_port() {
  local ports=()
  if [[ -n $PORT ]]; then
    [[ -e $PORT ]] || { warn "$PORT non esiste" "$PORT doesn't exist"; return 1; }
    return 0
  fi
  while :; do
    mapfile -t ports < <(find_ports)
    ((${#ports[@]} == 0)) || break
    ((YES)) && return 1
    ask "Scheda non trovata: collegala con un cavo USB dati e premi Invio (n per saltare il flash)" \
      "Board not found: plug it in with a USB data cable and press Enter (n to skip flashing)" || return 1
    sleep 1
  done
  if ((${#ports[@]} > 1)); then
    warn "ci sono più schede ESP32 collegate (${ports[*]}): scegli con --port" "several ESP32 boards are connected (${ports[*]}): pick one with --port"
    return 1
  fi
  PORT=${ports[0]}
}

hex_at() { od -An -tx1 -j "$2" -N "$3" "$1" | tr -d ' \n'; }

flash_board() {
  step "Firmware della scheda" "Board firmware"
  FLASH_RESULT=failed
  local fw=$WORK/fw.bin tgz=$WORK/esptool.tgz version extra=()
  choose_port || { warn "flash saltato" "flashing skipped"; return 0; }
  serial_access || return 0

  get "$RAW/docs/manifest.json" "$WORK/manifest.json"
  get "$RAW/docs/firmware/cyd-deck-fw.bin" "$fw"
  version=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$WORK/manifest.json")
  # L'immagine unica contiene anche la zona del Wi-Fi (0x9000-0xefff), vuota: scriverla intera
  # lo cancellerebbe. Si controlla che sia fatta come ci si aspetta e si scrive il resto.
  [[ $(hex_at "$fw" 0 1) == e9 && $(hex_at "$fw" $((0x10000)) 1) == e9 &&
    $(hex_at "$fw" $((0x8000)) 12) == aa5001020090000000600000 ]] ||
    die "immagine del firmware non riconosciuta" "unexpected firmware image"
  head -c $((0x9000)) "$fw" >"$WORK/boot.bin"
  tail -c +$((0x10000 + 1)) "$fw" >"$WORK/main.bin"

  # La stessa sigla USB è comune a tante schede ESP32: meglio chiedere prima di sovrascrivere.
  ask "Scrivo il firmware $version su $PORT? Quello che c'è ora sulla scheda viene sostituito" \
    "Write firmware $version to $PORT? It replaces whatever is on the board now" ||
    { FLASH_RESULT=skipped; say "flash saltato" "flashing skipped"; return 0; }

  say "scarico esptool $ESPTOOL_VERSION (circa 80 MB, poi lo cancello)" "downloading esptool $ESPTOOL_VERSION (about 80 MB, removed afterwards)"
  get "https://github.com/espressif/esptool/releases/download/v$ESPTOOL_VERSION/esptool-v$ESPTOOL_VERSION-linux-amd64.tar.gz" "$tgz"
  check_sha "$tgz" "$ESPTOOL_SHA256"
  tar -xzf "$tgz" -C "$WORK"

  stop_daemon
  ((ERASE)) && extra=(--erase-all)
  until "$WORK/esptool-linux-amd64/esptool" --chip esp32s3 --port "$PORT" write-flash "${extra[@]}" \
    0x0 "$WORK/boot.bin" 0x10000 "$WORK/main.bin" </dev/null; do
    warn "flash non riuscito. Tieni premuto BOOT, premi RESET, lascia BOOT" "flashing failed. Hold BOOT, tap RESET, let go of BOOT"
    if ((YES)) || ! ask "Riprovo?" "Try again?"; then return 0; fi
  done
  FLASH_RESULT=ok
  say "fatto. Se lo schermo resta spento premi RESET" "done. If the screen stays dark press RESET"
}

main() {
  while (($#)); do
    case $1 in
      --no-flash) FLASH=0 ;;
      --no-app) APP=0 ;;
      --erase) ERASE=1 ;;
      --yes | -y) YES=1 ;;
      --port) PORT=${2:-}; [[ -n $PORT ]] || die "--port vuole una porta" "--port needs a port"; shift ;;
      --help | -h) usage; exit 0 ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || die "per ora funziona solo su Linux x86_64" "only Linux x86_64 is supported for now"
  ((EUID != 0)) || die "lancialo con il tuo utente, non con sudo" "run it as your own user, not with sudo"
  ((YES)) || has_tty || die "nessun terminale per le conferme: usa --yes" "no terminal to ask for confirmation: use --yes"
  local c
  for c in curl tar awk od sha256sum pgrep setsid; do
    command -v "$c" >/dev/null || die "manca il comando $c: installalo e riprova" "missing command $c: install it and try again"
  done

  warn "ALPHA, sperimentale: non ancora testato su una scheda vera" "ALPHA, experimental: not tested on a real board yet"
  WORK=$(mktemp -d)
  trap cleanup EXIT
  trap 'exit 130' INT TERM

  ((!APP)) || install_app
  ((!FLASH)) || flash_board

  step "Fine" "Done"
  if ((APP)) || ((DAEMON_STOPPED)); then
    if [[ -n ${WAYLAND_DISPLAY:-}${DISPLAY:-} ]]; then
      stop_daemon
      sleep 2 # la scheda si sta riavviando
      if start_daemon; then say "il programma che comanda il deck è avviato" "the app that drives the deck is running"; fi
    else
      DAEMON_STOPPED=0
      say "avvia il deck dal tuo desktop con: $BIN run" "start the deck from your desktop with: $BIN run"
    fi
  fi
  ((!APP)) || say "editor: \"CYD Deck\" nel menu delle app, oppure $BIN gui" "editor: \"CYD Deck\" in the app menu, or $BIN gui"
  if [[ $FLASH_RESULT == failed ]]; then
    die "la scheda NON è stata flashata. Rilancia con --no-app quando è collegata" "the board was NOT flashed. Run again with --no-app once it's connected"
  fi
}

main "$@"; exit
