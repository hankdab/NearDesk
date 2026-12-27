#!/bin/sh
set -eu
dir=.build/$(cat .build/current-lab)
run=.build/relay
stop() { if [ -n "${pid:-}" ]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; pid=; fi; }
trap stop EXIT
start() {
  log="$dir/$1.log"
  "$run" "$dir" test-host "$1" > "$log" 2>&1 &
  pid=$!
  for i in $(seq 1 100); do
    port=$(awk '/^PORT /{print $2}' "$log")
    if [ -n "$port" ]; then break; fi
    sleep .1
  done
  test -n "$port"
  bound=$(lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN -Fn | sed -n 's/^n//p')
  test "$bound" = "127.0.0.1:$port"
  echo "PASS listener $bound"
}
probe() { "$run" "$dir" "$1" "$port"; sleep .25; }
start unpaired
probe unpaired
grep 'trust=true pin=true paired=false' "$log"
stop
start paired
probe wrong
grep 'trust=true pin=false paired=true' "$log"
probe deny
probe view
probe control
grep 'CLOSED released=true access=control' "$log"
probe reconnect
cat "$log"
