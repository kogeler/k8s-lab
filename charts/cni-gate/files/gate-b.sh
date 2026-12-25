#!/bin/sh
# Gate B client: every endpoint of the headless Service answers over IPv4 and
# over IPv6, and the answers come from REPLICAS different servers (one per
# worker) that saw this Pod's own address, not one a NAT on the way put there; a
# port the gate's NetworkPolicy does not allow answers on none.
# Environment: SERVICE, REPLICAS, PORT, DENIED_PORT, POD_IPS
# (comma-separated), TIMEOUT (seconds).
set -eu
deadline=$(($(date +%s) + TIMEOUT))
last="no DNS answer yet"
while [ "$(date +%s)" -lt "$deadline" ]; do
  # A failed lookup (no answer from the cluster DNS yet) is retried: under
  # `set -e` it would end the script without a word. dig prints its error on
  # stdout, so it ends up in `last`.
  v4=$(dig +short +search "$SERVICE" A || true)
  v6=$(dig +short +search "$SERVICE" AAAA || true)
  if [ "$(printf '%s\n' "$v4" | grep -c .)" -eq "$REPLICAS" ] && [ "$(printf '%s\n' "$v6" | grep -c .)" -eq "$REPLICAS" ]; then
    answers="" failed="" translated=""
    for address in $v4 $v6; do
      case $address in
        *:*) url="http://[$address]:$PORT/hostname" ;;
        *) url="http://$address:$PORT/hostname" ;;
      esac
      if answer=$(curl -fsS --max-time 3 "$url"); then
        answers="$answers$answer
"
        source=$(curl -fsS --max-time 3 "${url%/hostname}/clientip" | sed 's/:[0-9]*$//; s/[][]//g' || true)
        case ",$POD_IPS," in *",$source,"*) ;; *) translated="$address saw ${source:-no address}" ;; esac
      else
        failed="$url"
        break
      fi
    done
    servers=$(printf '%s' "$answers" | sort -u | grep -c . || true)
    # The policy may reach a node after the Pods do: an open port is retried.
    open=""
    if [ -z "$failed" ]; then
      for address in $v4 $v6; do
        case $address in *:*) url="http://[$address]:$DENIED_PORT/hostname" ;; *) url="http://$address:$DENIED_PORT/hostname" ;; esac
        if curl -fsS --max-time 2 "$url" >/dev/null 2>&1; then open="$url"; fi
      done
    fi
    if [ -n "$open" ]; then
      last="$open answers although the NetworkPolicy does not allow it"
      sleep 5
      continue
    fi
    if [ -n "$translated" ]; then
      last="$translated as the source instead of $POD_IPS: something between the nodes translates Pod addresses"
      sleep 5
      continue
    fi
    if [ -z "$failed" ] && [ "$servers" -eq "$REPLICAS" ]; then
      printf 'Gate B: %s over IPv4 (%s) and IPv6 (%s), from:\n%s' "$SERVICE" "$(echo "$v4" | tr '\n' ' ')" "$(echo "$v6" | tr '\n' ' ')" "$answers"
      exit 0
    fi
    last="no answer from ${failed:-every server}; servers seen: $servers"
  else
    last="DNS: A $(echo "$v4" | tr '\n' ' ') AAAA $(echo "$v6" | tr '\n' ' ')"
  fi
  sleep 5
done
echo "FAIL: Gate B: not within ${TIMEOUT}s; last: $last" >&2
exit 1
