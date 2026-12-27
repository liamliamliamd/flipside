#!/bin/bash
# Installs Flipside and sets it up:   curl -fsSL https://raw.githubusercontent.com/liamliamliamd/flipside/main/install.sh | bash
# Removes it again:                   the same, ending in   | bash -s uninstall
# Works with the bash that comes with macOS (3.2).

ZIP=https://github.com/liamliamliamd/flipside/releases/latest/download/Flipside.zip
APP=/Applications/Flipside.app
ID=local.flipside

R=$'\033[0m' B=$'\033[1m' D=$'\033[2m' OR=$'\033[38;5;214m' BL=$'\033[38;5;75m' GR=$'\033[38;5;114m' RD=$'\033[38;5;203m' PL=$'\033[38;5;252m'
[ -n "$NO_COLOR" ] && R= B= D= OR= BL= GR= RD= PL=
TMP=

leave() { printf '\033[?25h%s' "$R"; stty echo 2>/dev/null </dev/tty; [ -n "$TMP" ] && rm -rf "$TMP"; }
die() { printf '\n  %s✗%s %s\n\n' "$RD" "$R" "$1"; exit 1; }
say() { printf '  %s\n' "$1"; }
good() { printf '\r\033[K  %s✓%s %s\n' "$GR" "$R" "$1"; }
key() { # one key press, in $KEY
  local more; IFS= read -rsn1 KEY </dev/tty || exit 1
  case "$KEY" in
    $'\033') IFS= read -rsn2 -t 1 more </dev/tty; case "$more" in '[A') KEY=up ;; '[B') KEY=down ;; *) KEY=esc ;; esac ;;
    '') KEY=enter ;; ' ') KEY=space ;; $'\177' | $'\b') KEY=back ;;
  esac
}

# ---- The switch. $1 runs from 0 (up, Mullvad) to 3 (down, Tailscale).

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
flip() { # from, to, text
  local i=$1; while [ "$i" -ne "$2" ]; do
    if [ "$2" -gt "$i" ]; then i=$((i + 1)); else i=$((i - 1)); fi
    printf '\033[13A'; draw "$i" "$3"; sleep 0.04
  done
}

# ---- Waiting

SPIN=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
spin() { # text, command...: shows the text while the command runs
  local text=$1 i=0 pid; shift; "$@" & pid=$!
  while kill -0 $pid 2>/dev/null; do printf '\r\033[K  %s%s%s %s' "$BL" "${SPIN[$((i % 10))]}" "$R" "$text"; i=$((i + 1)); sleep 0.08; done
  wait $pid
}
need() { # done text, missing text, what Enter opens, check
  if $4; then good "$1"; return; fi
  printf '  %s●%s %s\n    %sPress Enter to open it, or Ctrl-C to stop.%s' "$OR" "$R" "$2" "$D" "$R"
  while key; [ "$KEY" != enter ]; do :; done
  open "$3"; printf '\r\033[K'
  spin "Waiting for you…" waitfor "$4"; printf '\r\033[K\033[1A'; good "$1"
}
waitfor() { until $1; do sleep 1; done; }

tailscale() { local t; for t in /usr/local/bin/tailscale /opt/homebrew/bin/tailscale /Applications/Tailscale.app/Contents/MacOS/Tailscale; do [ -x "$t" ] && { "$t" "$@" 2>/dev/null </dev/null; return; }; done; return 1; }
mullvad() { local m; for m in /usr/local/bin/mullvad "/Applications/Mullvad VPN.app/Contents/Resources/mullvad"; do [ -x "$m" ] && { "$m" "$@" 2>/dev/null </dev/null; return; }; done; return 1; }
has_mullvad() { [ -d "/Applications/Mullvad VPN.app" ]; }
has_tailscale() { tailscale version >/dev/null; }
in_mullvad() { mullvad account get | grep -q 'Mullvad account:'; }
in_tailscale() { tailscale status --json --peers=false | grep -q '"BackendState": "Running"'; }
cities() { tailscale exit-node list | awk -F '  +' '/mullvad\.ts\.net/ { sub(/^ +/, ""); if ($4 != "Any" && !seen[$3 $4]++) print $1 "|" $4 ", " $3 }' | sort -t '|' -k 2; }
has_cities() { [ -n "$(cities)" ]; }

# ---- Questions

yes() { # question, y or n by default
  local hint='Y/n'; [ "$2" = n ] && hint='y/N'
  printf '  %s?%s %s %s%s%s ' "$BL" "$R" "$1" "$D" "$hint" "$R"
  while key; do case "$KEY" in y | Y) KEY=y ;; n | N) KEY=n ;; enter) KEY=$2 ;; *) continue ;; esac; break; done
  printf '\r\033[K  %s✓%s %s %s%s%s\n' "$GR" "$R" "$1" "$B" "$([ $KEY = y ] && echo Yes || echo No)" "$R"
  [ $KEY = y ]
}
pick() { # chooses a city: arrows to move, letters to search. Sets NODE and CITY.
  local all=() hits=() find= at=0 top=0 line i n rows=7 current=$1
  while IFS= read -r line; do all+=("$line"); [ "${line%%|*}" = "$current" ] && at=$((${#all[@]} - 1)); done < <(cities)
  hits=("${all[@]}")
  while :; do
    n=${#hits[@]}
    [ $at -ge $n ] && at=$((n - 1)); [ $at -lt 0 ] && at=0
    [ $at -lt $top ] && top=$at; [ $at -ge $((top + rows)) ] && top=$((at - rows + 1))
    printf '\r\033[K  %s?%s Tailscale location: %s%s%s%s▏%s\n' "$BL" "$R" "$B" "$find" "$R" "$BL" "$R"
    for ((i = top; i < top + rows; i++)); do
      if [ $i -ge $n ]; then printf '\033[K\n'; elif [ $i -eq $at ]; then printf '\033[K    %s❯ %s%s\n' "$B$BL" "${hits[$i]#*|}" "$R"; else printf '\033[K      %s\n' "${hits[$i]#*|}"; fi
    done
    printf '\033[K    %s↑↓ to move, type to search, Enter to choose (%d)%s' "$D" "$n" "$R"
    key
    case "$KEY" in
      up) at=$((at - 1)) ;; down) at=$((at + 1)) ;;
      enter) [ "$n" -gt 0 ] && break ;;
      esc) find= ;; back) find=${find%?} ;; space) find="$find " ;; [[:print:]]) find=$find$KEY ;;
    esac
    case "$KEY" in up | down | enter) ;; *)
      hits=(); shopt -s nocasematch
      for line in "${all[@]}"; do [[ "${line#*|}" == *"$find"* ]] && hits+=("$line"); done
      shopt -u nocasematch; at=0 top=0 ;;
    esac
    printf '\r\033[%dA' $((rows + 1))
  done
  NODE=${hits[$at]%%|*} CITY=${hits[$at]#*|}
  printf '\r\033[%dA\033[J' $((rows + 1)); good "Tailscale location: $B$CITY$R"
}

# ---- Installing

quit_app() { pkill -x Flipside; local i; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do pgrep -x Flipside >/dev/null || return 0; sleep 0.5; done; return 1; }
fetch() { curl -fsSL --proto '=https' --max-time 300 -o "$TMP/Flipside.zip" "$ZIP" && ditto -x -k "$TMP/Flipside.zip" "$TMP" && codesign --verify --strict --deep "$TMP/Flipside.app" 2>/dev/null; }
place() { quit_app && rm -rf "$APP" && ditto "$TMP/Flipside.app" "$APP"; }

uninstall() {
  [ -d "$APP" ] || die "Flipside isn't installed."
  printf '\n'; yes "Remove Flipside and its settings?" n || { printf '\n'; exit 0; }
  spin "Removing…" quit_app
  rm -rf "$APP" "$HOME/Library/Application Support/Flipside" "$HOME/Library/Logs/Flipside.log"; defaults delete $ID 2>/dev/null
  good "Flipside is gone. Mullvad and Tailscale were left as they are."
  say "${D}If you used the web page, remove its device in Tailscale's admin page too.$R"; printf '\n'
}

main() {
  [ "$(uname)" = Darwin ] || die "Flipside only runs on macOS."
  { : </dev/tty; } 2>/dev/null || die "Please run this in a Terminal window."
  trap leave EXIT; trap 'printf "\n"; exit 130' INT TERM
  stty -echo </dev/tty; printf '\033[?25l'
  [ "$1" = uninstall ] && { uninstall; exit 0; }
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 13 ] || die "Flipside needs macOS 13 or later."
  TMP=$(mktemp -d)

  # Play with it first
  local at=3 hint="${D}Space to flip it. Enter to install.$R"
  printf '\n'; draw 0; sleep 0.4; flip 0 3 "$hint"
  while key; [ "$KEY" != enter ]; do
    case "$KEY" in space | up | down) if [ $at -eq 3 ]; then flip 3 0 "$hint"; at=0; else flip 0 3 "$hint"; at=3; fi ;; esac
  done
  printf '\033[13A'; draw $at; printf '\n'

  need "Mullvad VPN is installed" "Mullvad VPN isn't installed" https://mullvad.net/download/vpn/macos has_mullvad
  need "Mullvad VPN is signed in" "Mullvad VPN isn't signed in" "/Applications/Mullvad VPN.app" in_mullvad
  need "Tailscale is installed" "Tailscale isn't installed" https://tailscale.com/download/mac has_tailscale
  need "Tailscale is on" "Tailscale is off or signed out" /Applications/Tailscale.app in_tailscale
  need "Tailscale can use Mullvad" "This Mac doesn't have Tailscale's Mullvad add-on" https://tailscale.com/kb/1258/mullvad-exit-nodes has_cities
  printf '\n'
  pick "$(defaults read $ID exitNode 2>/dev/null)"
  local lock=false web=false
  yes "Block the internet if both VPNs fail?" y && lock=true
  yes "Flip it from your phone, on a private web page?" y && web=true
  printf '\n'
  spin "Downloading Flipside…" fetch || die "The download didn't work. Check your connection and try again."
  good "Downloaded"
  spin "Installing…" place || die "Couldn't install it in /Applications."
  good "Installed in Applications"
  defaults write $ID exitNode "$NODE"; defaults write $ID lockdown -bool $lock; defaults write $ID remote -bool $web; defaults write $ID setUp -bool true

  # The last flip starts it
  printf '\n'; draw 0 "${B}Press space to switch it on.$R"
  while key; [ "$KEY" != space ] && [ "$KEY" != enter ]; do :; done
  open "$APP"; flip 0 3 "$GR${B}Flipside is on.$R"
  printf '\n'; say "Look for the little switch in your menu bar."
  [ $web = true ] && say "For your phone, open its ${B}Settings → Web page → Sign In$R."
  printf '\n'
}
main "$@"
