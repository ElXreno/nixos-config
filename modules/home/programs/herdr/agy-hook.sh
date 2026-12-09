trap 'printf "{}\n"' EXIT

mode=${1:-}
payload=$(cat)
[[ ${HERDR_ENV:-} == 1 && -n ${HERDR_PANE_ID:-} ]] || exit 0

pane_json=$(@herdr@ pane get "$HERDR_PANE_ID" 2>/dev/null) || exit 0
readarray -t pane_f < <(@jq@ -r '
  [(.result.pane.agent_session.source // ""),
   (.result.pane.agent_status // ""),
   (.result.pane.tokens.sid // .result.pane.agent_session.value // ""),
   (.result.pane.tokens.sid // ""),
   (.result.pane.tokens.agy_state // ""),
   (.result.pane.tokens.sub // ""),
   (.result.pane.tokens.bg_wait // ""),
   (.result.pane.tokens.busy_since // ""),
   (.result.pane.tokens.busy // "")]
  | .[]' <<<"$pane_json" 2>/dev/null) || exit 0

cur_sess_src=${pane_f[0]:-}
cur_status=${pane_f[1]:-}
cur_sid=${pane_f[2]:-}
cur_tok_sid=${pane_f[3]:-}
cur_agy_state=${pane_f[4]:-}
cur_sub=${pane_f[5]:-}
cur_bg_wait=${pane_f[6]:-}
busy_since=${pane_f[7]:-}
cur_busy=${pane_f[8]:-}

fmt_busy() {
  local d=$(($(@date@ +%s) - $1))
  ((d < 0)) && d=0
  if ((d >= 3600)); then
    printf '%dh%02dm' $((d / 3600)) $((d % 3600 / 60))
  elif ((d >= 60)); then
    printf '%dm%02ds' $((d / 60)) $((d % 60))
  else
    printf '%ds' "$d"
  fi
}

report_state() {
  local st=$1 sid=$2
  [[ $cur_sess_src == herdr:antigravity_cli ]] && return 0
  local args=(
    pane report-agent "$HERDR_PANE_ID"
    --source user:agy
    --agent agy
    --state "$st"
    --seq "$(@date@ +%s%N)"
  )
  [[ -n $sid ]] && args+=(-- agy --conversation "$sid")
  @herdr@ "${args[@]}" >/dev/null 2>&1 || true
}

case "$mode" in
pre-invocation)
  cid=$(@jq@ -r '.conversationId // empty' <<<"$payload" 2>/dev/null || true)

  if [[ -n $cur_sid && -n $cid && $cid != "$cur_sid" ]]; then
    if [[ -n $busy_since ]]; then
      busy=$(fmt_busy "$busy_since")
      if [[ $busy != "$cur_busy" ]]; then
        @herdr@ pane report-metadata "$HERDR_PANE_ID" \
          --source user:agy \
          --agent agy \
          --token "busy=$busy" \
          --ttl-ms 86400000 >/dev/null 2>&1 || true
      fi
    fi
    exit 0
  fi

  sid=${cur_sid:-$cid}
  if [[ $cur_agy_state != working && $cur_status != blocked ]]; then
    report_state working "$sid"
  fi

  meta=()
  [[ -n $sid && $sid != "$cur_tok_sid" ]] && meta+=(--token "sid=$sid")
  [[ $cur_agy_state != working ]] && meta+=(--token agy_state=working)

  if [[ -z $busy_since ]]; then
    meta+=(--token "busy_since=$(@date@ +%s)" --token busy=0s)
  else
    busy=$(fmt_busy "$busy_since")
    [[ $busy != "$cur_busy" ]] && meta+=(--token "busy=$busy")
  fi

  if ((${#meta[@]})); then
    @herdr@ pane report-metadata "$HERDR_PANE_ID" \
      --source user:agy \
      --agent agy \
      "${meta[@]}" \
      --ttl-ms 86400000 >/dev/null 2>&1 || true
  fi
  ;;
post-tool-use)
  [[ -n $busy_since ]] || exit 0
  busy=$(fmt_busy "$busy_since")
  if [[ $busy != "$cur_busy" ]]; then
    @herdr@ pane report-metadata "$HERDR_PANE_ID" \
      --source user:agy \
      --agent agy \
      --token "busy=$busy" \
      --ttl-ms 86400000 >/dev/null 2>&1 || true
  fi
  ;;
stop)
  readarray -t in_f < <(@jq@ -r '
    [(.conversationId // ""),
     (.terminationReason // ""),
     (if .fullyIdle == true then "1" else "0" end)]
    | .[]' <<<"$payload" 2>/dev/null) || exit 0
  cid=${in_f[0]:-}
  reason=${in_f[1]:-}
  fully_idle=${in_f[2]:-0}

  if [[ -n $cur_sid && -n $cid && $cid != "$cur_sid" ]]; then
    exit 0
  fi

  if [[ $reason == NO_TOOL_CALL && $fully_idle != 1 ]]; then
    if [[ $cur_bg_wait != 1 ]]; then
      @herdr@ pane report-metadata "$HERDR_PANE_ID" \
        --source user:agy \
        --agent agy \
        --token bg_wait=1 \
        --ttl-ms 86400000 >/dev/null 2>&1 || true
    fi
    exit 0
  fi

  meta=()
  [[ -n $cur_bg_wait ]] && meta+=(--clear-token bg_wait)

  if [[ -z $cur_sub ]]; then
    sid=${cur_sid:-$cid}
    if [[ $cur_agy_state != idle && $cur_status != blocked ]]; then
      report_state idle "$sid"
    fi
    [[ $cur_agy_state != idle ]] && meta+=(--token agy_state=idle)
    if [[ -n $busy_since || -n $cur_busy ]]; then
      meta+=(--clear-token busy --clear-token busy_since)
    fi
    if [[ -n "@phoneNotify@" ]]; then
      @setsid@ -f "@bash@" -c 'printf "%s\n" "$1" | "$2"' _ '{"agent":"agy","message":"Waiting for input"}' "@phoneNotify@" </dev/null >/dev/null 2>&1 || true
    fi
  fi

  if ((${#meta[@]})); then
    @herdr@ pane report-metadata "$HERDR_PANE_ID" \
      --source user:agy \
      --agent agy \
      "${meta[@]}" \
      --ttl-ms 86400000 >/dev/null 2>&1 || true
  fi
  ;;
esac
