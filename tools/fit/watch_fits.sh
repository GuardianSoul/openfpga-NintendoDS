#!/bin/bash
# Wait until every given nds-fit build has finished, printing each one's RESULT line as it lands.
# Run it in the background right after queuing, so the session is woken when the fits are done.
#   watch_fits.sh GIT_REF:SEED...   (full or abbreviated commit, as queued; the newest matching build counts)
# Builds are found by their parameters (queue items expire minutes after their build starts).
Q=$(dirname "$0")/../jenkins/queue-nds-fit.sh
declare -A done_
start=$(date +%s)
while :; do
  left=0
  js=$("$Q" recent 40 2>/dev/null)
  for k in "$@"; do
    [ -n "${done_[$k]}" ] && continue
    ref=${k%%:*}; seed=${k##*:}
    row=$(jq -r --arg r "$ref" --arg s "$seed" '[.builds[] | select((.actions[]?.parameters[]? | select(.name=="GIT_REF") | .value | startswith($r)) and (.actions[]?.parameters[]? | select(.name=="SEED") | .value == $s))][0] | "\(.number) \(.building) \(.description // "" | gsub("\n";" "))"' <<<"$js" 2>/dev/null)
    n=${row%% *}
    if [ -z "$row" ] || [ "$n" = null ]; then left=1; continue; fi
    b=$(cut -d' ' -f2 <<<"$row")
    if [ "$b" = false ]; then
      echo "#$n $k $(grep -o 'RESULT.*' <<<"$row" | cut -c1-220)"; done_[$k]=1
    else left=1; fi
  done
  [ $left = 0 ] && break
  [ $(( $(date +%s) - start )) -gt 14400 ] && { echo "watch_fits: 4 h without all results"; break; }
  sleep 60
done
