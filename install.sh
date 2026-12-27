#!/bin/bash
# Installs Flipside and opens it:   curl -fsSL https://raw.githubusercontent.com/liamliamliamd/flipside/main/install.sh | bash
# Removes it again:                 the same, ending in   | bash -s uninstall
# Works with the bash that comes with macOS (3.2).

ZIP=https://github.com/liamliamliamd/flipside/releases/latest/download/Flipside.zip
APP=/Applications/Flipside.app
ID=local.flipside

R=$'\033[0m' B=$'\033[1m' D=$'\033[2m' OR=$'\033[38;5;214m' BL=$'\033[38;5;75m' GR=$'\033[38;5;114m' RD=$'\033[38;5;203m' PL=$'\033[38;5;252m'
[ -n "$NO_COLOR" ] && R= B= D= OR= BL= GR= RD= PL=
TMP=

leave() { [ -t 1 ] && printf '\033[?25h%s' "$R"; [ -n "$TMP" ] && rm -rf "$TMP"; }
die() { printf '\n  %s✗%s %s\n\n' "$RD" "$R" "$1"; exit 1; }

# The switch. $1 runs from 0 (up, Mullvad) to 3 (down, Tailscale). $2 is the line under the logo.
LOGO=('  __ _ _           _     _' ' / _| (_)_ __  ___(_) __| | ___' "| |_| | | '_ \\/ __| |/ _\` |/ _ \\" '|  _| | | |_) \__ \ | (_| |  __/' '|_| |_|_| .__/|___/_|\__,_|\___|' '        |_|')
draw() {
  local up=$D down=$D c=$PL i row right
  if [ "$1" -eq 0 ]; then up=$B$OR c=$OR; elif [ "$1" -eq 3 ]; then down=$B$BL c=$BL; fi
  for i in 0 1 2 3 4 5 6 7 8 9 10 11 12; do
    case $i in
      0) row="${PL}╭───────────────╮" ;;
      1 | 11) row="${PL}│       ${D}⊘$R$PL       │" ;;
      2) row="${PL}│    ${up}MULLVAD$R$PL    │" ;;
      3) row="${PL}│    ┌─────┐    │" ;;
      9) row="${PL}│    └─────┘    │" ;;
      10) row="${PL}│   ${down}TAILSCALE$R$PL   │" ;;
      12) row="${PL}╰───────────────╯" ;;
      *) if [ $((i - 4)) -ge "$1" ] && [ $((i - 4)) -le $(($1 + 1)) ]; then row="${PL}│    │${c}█████$R${PL}│    │"; else row="${PL}│    │     │    │"; fi ;;
    esac
    right=
    [ "$i" -ge 2 ] && [ "$i" -le 7 ] && right="$B${LOGO[$((i - 2))]}$R"
    [ "$i" -eq 9 ] && right="${2:-}"
    printf '\r\033[K   %s%s   %s\n' "$row" "$R" "$right"
  done
}
redraw() { printf '\033[13A'; draw "$@"; }

# Flips the switch back and forth while a step runs, and leaves it down.
work() { # text, command...
  local text=$1 pid at=${AT:-3} to=0 hold=0; shift
  if [ ! -t 1 ]; then echo "  $text"; "$@"; return; fi
  "$@" & pid=$!
  while kill -0 $pid 2>/dev/null || [ "$at" -ne 3 ]; do
    if [ "$hold" -gt 0 ]; then hold=$((hold - 1))
    elif [ "$at" -eq "$to" ]; then to=$((3 - to)) hold=9
    elif [ "$to" -gt "$at" ]; then at=$((at + 1)); else at=$((at - 1)); fi
    redraw "$at" "$D$text$R"; sleep 0.045
  done
  wait $pid
}

quit_app() { pkill -x Flipside; local i; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do pgrep -x Flipside >/dev/null || return 0; sleep 0.5; done; return 1; }
fetch() { curl -fsSL --proto '=https' --max-time 300 -o "$TMP/Flipside.zip" "$ZIP" && ditto -x -k "$TMP/Flipside.zip" "$TMP" && codesign --verify --strict --deep "$TMP/Flipside.app" 2>/dev/null; }
place() { quit_app && rm -rf "$APP" && ditto "$TMP/Flipside.app" "$APP"; }

uninstall() {
  [ -d "$APP" ] || die "Flipside isn't installed."
  quit_app || die "Flipside didn't quit. Quit it from the menu bar and try again."
  rm -rf "$APP" "$HOME/Library/Application Support/Flipside" "$HOME/Library/Logs/Flipside.log"; defaults delete $ID 2>/dev/null
  printf '\n  %s✓%s Flipside is gone. Mullvad and Tailscale were left as they are.\n' "$GR" "$R"
  printf '    %sIf you used it from your phone, also remove the flipside device in Tailscale.%s\n\n' "$D" "$R"
}

main() {
  [ "$(uname)" = Darwin ] || die "Flipside only runs on macOS."
  [ "$1" = uninstall ] && { uninstall; exit 0; }
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 13 ] || die "Flipside needs macOS 13 or later."
  trap leave EXIT; trap 'printf "\n"; exit 130' INT TERM
  TMP=$(mktemp -d)
  if [ -t 1 ]; then printf '\033[?25l\n'; draw 3; fi
  work "Downloading…" fetch || die "The download didn't work. Check your connection and try again."
  work "Installing…" place || die "Couldn't install it in /Applications."
  open "$APP"
  [ -t 1 ] && redraw 3 "$GR${B}Installed.$R Finish in the window that just opened."
  printf '\n'
}
main "$@"
