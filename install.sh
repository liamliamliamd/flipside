#!/bin/bash
# Installs Flipside and opens it:   curl -fsSL https://raw.githubusercontent.com/liamliamliamd/flipside/main/install.sh | bash
# Removes it again:                 the same, ending in   | bash -s uninstall
# Works with the bash that comes with macOS (3.2).

ZIP=https://github.com/liamliamliamd/flipside/releases/latest/download/Flipside.zip
APP=/Applications/Flipside.app
ID=local.flipside

R=$'\033[0m' B=$'\033[1m' D=$'\033[2m' OR=$'\033[38;5;214m' BL=$'\033[38;5;75m' GR=$'\033[38;5;114m' RD=$'\033[38;5;203m' PL=$'\033[38;5;252m'
[ -n "$NO_COLOR" ] && R= B= D= OR= BL= GR= RD= PL=
TMP= JOB=

leave() { [ -n "$JOB" ] && { pkill -P "$JOB"; kill "$JOB"; } 2>/dev/null; [ -t 1 ] && printf '\033[?25h%s' "$R"; [ -n "$TMP" ] && rm -rf "$TMP"; }
die() { [ -t 1 ] && printf '\033[J'; printf '\n  %s✗%s %s\n\n' "$RD" "$R" "$1"; exit 1; }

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

# Below the switch: the files as they arrive, and how much is here. Both are read from the download itself.
SHADES=(214 215 216 181 146 111 75) WIDE=42 SHOWN=5
HAVE=0 TOTAL=0 SCANNED=1 FILES=()
scan() { # finds the names of the files that have arrived since the last look
  local name have=$HAVE
  while IFS= read -r name; do
    name=${name#Flipside.app/Contents/} name=${name%UX}
    case " ${FILES[*]} " in *" $name "*) ;; *) FILES[${#FILES[@]}]=$name ;; esac
  done < <(tail -c +$SCANNED "$TMP/Flipside.zip" 2>/dev/null | LC_ALL=C grep -aoE 'Flipside\.app/Contents/[A-Za-z0-9._/-]*[A-Za-z0-9]UX')
  [ "$have" -gt 300 ] && SCANNED=$((have - 300))
}
panel() { # frame number
  local i n=${#FILES[@]} first=0 pct=0 full bar= mark
  HAVE=$(stat -f %z "$TMP/Flipside.zip" 2>/dev/null) || HAVE=0
  [ "$TOTAL" -gt 0 ] || TOTAL=$(tr -d '\r' 2>/dev/null <"$TMP/headers" | awk 'tolower($1)=="content-length:" {n=$2} END {print n+0}')
  [ $(($1 % 6)) -eq 0 ] && scan
  [ "$TOTAL" -gt 0 ] && pct=$((HAVE * 100 / TOTAL))
  [ "$n" -gt $SHOWN ] && first=$((n - SHOWN))
  printf '\r\033[K\n'
  for ((i = first; i < first + SHOWN; i++)); do
    if [ "$i" -ge "$n" ]; then printf '\r\033[K\n'; continue; fi
    if [ "$i" -eq $((n - 1)) ] && [ "$pct" -lt 100 ]; then mark="${BL}↓$R ${FILES[$i]}"; else mark="${GR}✓$R $D${FILES[$i]}$R"; fi
    printf '\r\033[K   %s\n' "$mark"
  done
  full=$((pct * WIDE / 100))
  for ((i = 0; i < WIDE; i++)); do
    if [ "$i" -lt "$full" ]; then
      [ -n "$R" ] && bar="$bar"$'\033[38;5;'"${SHADES[$((i * 7 / WIDE))]}m"
      bar="${bar}━"
    elif [ "$i" -eq "$full" ]; then bar="$bar$R${B}●$R$D"
    else bar="${bar}─"; fi
  done
  printf '\r\033[K\n\r\033[K   %s%s %s%3d%%%s' "$bar" "$R" "$B" "$pct" "$R"
  [ "$TOTAL" -gt 0 ] && printf '  %s%d.%d of %d.%d MB%s' "$D" $((HAVE / 1000000)) $((HAVE / 100000 % 10)) $((TOTAL / 1000000)) $((TOTAL / 100000 % 10)) "$R"
  printf '\n\033[%dA' $((SHOWN + 3))
}

# Flips the switch back and forth while a step runs, and leaves it down.
work() { # text, command...
  local text=$1 at=3 to=0 hold=0 frame=0; shift
  if [ ! -t 1 ]; then echo "  $text"; "$@"; return; fi
  "$@" & JOB=$!
  while kill -0 $JOB 2>/dev/null || [ "$at" -ne 3 ]; do
    if [ "$hold" -gt 0 ]; then hold=$((hold - 1))
    elif [ "$at" -eq "$to" ]; then to=$((3 - to)) hold=9
    elif [ "$to" -gt "$at" ]; then at=$((at + 1)); else at=$((at - 1)); fi
    redraw "$at" "$D$text$R"; panel $frame; frame=$((frame + 1)); sleep 0.045
  done
  scan; panel 1
  wait $JOB; set -- $?; JOB=
  return $1
}

quit_app() { pkill -x Flipside; local i; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do pgrep -x Flipside >/dev/null || return 0; sleep 0.5; done; return 1; }
fetch() { curl -fsSL --proto '=https' --max-time 600 -D "$TMP/headers" -o "$TMP/Flipside.zip" "$ZIP" 2>/dev/null; }
unpack() { ditto -x -k "$TMP/Flipside.zip" "$TMP" 2>/dev/null && codesign --verify --strict --deep "$TMP/Flipside.app" 2>/dev/null; }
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
  trap leave EXIT; trap '[ -t 1 ] && printf "\033[0m\033[99B"; printf "\n  Stopped. Nothing else will be installed.\n\n"; exit 130' INT TERM
  TMP=$(mktemp -d)
  if [ -t 1 ]; then printf '\033[?25l\n'; draw 3; fi
  work "Downloading…" fetch || die "The download didn't work. Check your connection and try again."
  work "Unpacking…" unpack || die "The download was incomplete. Try again."
  work "Installing…" place || die "Couldn't install it in /Applications."
  open "$APP"
  [ -t 1 ] && redraw 3 "$GR${B}Installed.$R Finish in the window that just opened." && printf '\033[J'
  printf '\n'
}
main "$@"
