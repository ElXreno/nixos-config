trap 'printf "{}\n"' EXIT

mode=${1:-}
payload=$(cat)
[[ ${HERDR_ENV:-} == 1 && -n ${HERDR_PANE_ID:-} ]] || exit 0

pane_json=$(@herdr@ pane get "$HERDR_PANE_ID" 2>/dev/null) || exit 0
readarray -t pane_f < <(@jq@ -r '
  [(.result.pane.agent_session.value // ""),
   (.result.pane.tokens.busy_since // ""),
   (.result.pane.tokens.busy // "")]
  | .[]' <<<"$pane_json" 2>/dev/null) || exit 0

cur_sid=${pane_f[0]:-}
busy_since=${pane_f[1]:-}
cur_busy=${pane_f[2]:-}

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

case "$mode" in
pre-invocation)
  readarray -t in_f < <(@jq@ -r '
    [(.conversationId // ""),
     (.transcriptPath // "")]
    | .[]' <<<"$payload" 2>/dev/null) || exit 0
  cid=${in_f[0]:-}
  tpath=${in_f[1]:-}

  if [[ -n $cid && -z $cur_sid ]]; then
    sess_args=(
      pane report-agent-session "$HERDR_PANE_ID"
      --source herdr:antigravity_cli
      --agent agy
      --seq "$(@date@ +%s%N)"
      --agent-session-id "$cid"
    )
    [[ -n $tpath ]] && sess_args+=(--agent-session-path "$tpath")
    @herdr@ "${sess_args[@]}" >/dev/null 2>&1 || true
  fi

  if [[ -z $busy_since ]]; then
    @herdr@ pane report-metadata "$HERDR_PANE_ID" \
      --source user:agy-busy \
      --agent agy \
      --token "busy_since=$(@date@ +%s)" \
      --token busy=0s \
      --ttl-ms 86400000 >/dev/null 2>&1 || true
  else
    busy=$(fmt_busy "$busy_since")
    if [[ $busy != "$cur_busy" ]]; then
      @herdr@ pane report-metadata "$HERDR_PANE_ID" \
        --source user:agy-busy \
        --agent agy \
        --token "busy=$busy" \
        --ttl-ms 86400000 >/dev/null 2>&1 || true
    fi
  fi
  ;;
post-tool-use)
  [[ -n $busy_since ]] || exit 0
  busy=$(fmt_busy "$busy_since")
  if [[ $busy != "$cur_busy" ]]; then
    @herdr@ pane report-metadata "$HERDR_PANE_ID" \
      --source user:agy-busy \
      --agent agy \
      --token "busy=$busy" \
      --ttl-ms 86400000 >/dev/null 2>&1 || true
  fi
  ;;
stop)
  cid=$(@jq@ -r '.conversationId // empty' <<<"$payload" 2>/dev/null || true)
  if [[ -n $cur_sid && -n $cid && $cid != "$cur_sid" ]]; then
    exit 0
  fi
  if [[ -n $busy_since || -n $cur_busy ]]; then
    @herdr@ pane report-metadata "$HERDR_PANE_ID" \
      --source user:agy-busy \
      --agent agy \
      --clear-token busy \
      --clear-token busy_since >/dev/null 2>&1 || true
  fi
  ;;
esac
