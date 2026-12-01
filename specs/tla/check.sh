#!/bin/sh
# Run every spec/config and require the exit code everystate should return.
# Not a CI job. Usage: EVERYSTATE=everystate ./check.sh
set -u
cd "$(dirname "$0")"
ES="${EVERYSTATE:-everystate}"

fail=0
run() {
  spec="$1"
  want="$2"
  cfg="${3:-}"
  if [ -n "$cfg" ]; then
    "$ES" -config "$cfg" "$spec" >"/tmp/everystate-check.out" 2>&1
  else
    "$ES" "$spec" >"/tmp/everystate-check.out" 2>&1
  fi
  code=$?
  label="$spec ${cfg:-"(default)"}"
  if [ "$code" -eq "$want" ]; then
    echo "ok   $label exit $code"
  else
    echo "FAIL $label exit $code want $want"
    tail -n 20 /tmp/everystate-check.out
    fail=1
  fi
}

run Outbound.tla 12
run Outbound.tla 12 OutboundTold.cfg
run Outbound.tla 12 OutboundRetry.cfg
run Outbound.tla 12 OutboundQuota.cfg
run Outbound.tla 0 OutboundFixed.cfg
run Outbound.tla 12 OutboundBroken.cfg

run Migration.tla 12
run Migration.tla 0 MigrationFixed.cfg
run Migration.tla 13 MigrationBroken.cfg

run Inbound.tla 12 InboundLookup.cfg
run Inbound.tla 12 InboundLoop.cfg
run Inbound.tla 12 InboundForward.cfg
run Inbound.tla 0 InboundFixed.cfg
run Inbound.tla 12 InboundBroken.cfg

run_conform() {
  spec="$1"
  cfg="$2"
  trace="$3"
  want="$4"
  if [ -n "$cfg" ]; then
    "$ES" conform -trace "$trace" -config "$cfg" "$spec" >"/tmp/everystate-check.out" 2>&1
  else
    "$ES" conform -trace "$trace" "$spec" >"/tmp/everystate-check.out" 2>&1
  fi
  code=$?
  label="conform $trace $spec ${cfg:-"(default)"}"
  if [ "$code" -eq "$want" ]; then
    echo "ok   $label exit $code"
  else
    echo "FAIL $label exit $code want $want"
    tail -n 20 /tmp/everystate-check.out
    fail=1
  fi
}

run_conform Outbound.tla "" traces/outbound-phantom.jsonl 12
run_conform Outbound.tla OutboundFixed.cfg traces/outbound-phantom.jsonl 20
run_conform Migration.tla "" traces/migration-skip.jsonl 12
run_conform Migration.tla MigrationFixed.cfg traces/migration-skip.jsonl 20

exit "$fail"
