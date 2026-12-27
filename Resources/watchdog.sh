#!/bin/sh
# watchdog.sh <Flipside pid> <path to mullvad> <hold file>
# Turns Mullvad off if it blocks all traffic for about 45 seconds without connecting, so the Mac gets its
# internet back, unless Flipside is running and blocks it on purpose (the hold file is fresh). A separate process, so it works if Flipside hangs, and finishes the job if Flipside dies.
pid=$1; mv=$2; hold=$3; stuck=0; after=0
limit() { perl -e 'alarm 5; exec @ARGV' "$@" 2>/dev/null; }
while :; do
  kill -0 "$pid" 2>/dev/null || after=$((after + 1))
  if [ "$after" -eq 0 ] && [ -n "$(find "$hold" -mmin -2 2>/dev/null)" ]; then stuck=0
  elif ! ifconfig -a inet | grep -A3 '^en' | grep 'inet ' | grep -qv 'inet 169\.254'; then stuck=0    # no Wi-Fi or cable
  else case "$(limit "$mv" status | head -1)" in
    Connected*) stuck=0 ;;
    Disconnected*) if limit "$mv" lockdown-mode get | grep -q 'on$'; then stuck=$((stuck + 3)); else stuck=0; fi ;;
    *) stuck=$((stuck + 3)) ;;   # connecting or error: Mullvad blocks by itself
  esac; fi
  if [ "$stuck" -ge 45 ]; then
    limit "$mv" lockdown-mode set off; limit "$mv" disconnect; stuck=0
    echo "$(date '+%Y-%m-%d %H:%M:%S') watchdog: Mullvad was stuck, turned it off" >> "$HOME/Library/Logs/Flipside.log"
  fi
  # Once Flipside is gone, stay only until Mullvad has settled.
  [ "$after" -ge 3 ] && [ "$stuck" -eq 0 ] && exit
  sleep 3
done
