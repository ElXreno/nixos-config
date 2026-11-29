json=$(cat)
[[ ${HERDR_ENV:-} == 1 && -n ${HERDR_PANE_ID:-} ]] || exit 0

readarray -t in_f < <(@jq@ -r '
  [(.conversation_id // .session_id // ""),
   (.transcript_path // ""),
   (if .context_window.used_percentage == null then "" else (.context_window.used_percentage | tostring) end),
   (.agent_state // ""),
   (if .tool_confirmation_pending == true then "1" else "0" end)]
  | .[]' <<<"$json" 2>/dev/null) || exit 0

sid=${in_f[0]:-}
tpath=${in_f[1]:-}
ctx=${in_f[2]:-}
state=${in_f[3]:-}
confirm=${in_f[4]:-0}

pane_json=$(@herdr@ pane get "$HERDR_PANE_ID" 2>/dev/null) || exit 0
readarray -t pane_f < <(@jq@ -r '
  [(.result.pane.agent_session.value // ""),
   (.result.pane.tokens.ctx // ""),
   (.result.pane.tokens.busy_since // ""),
   (.result.pane.tokens.busy // "")]
  | .[]' <<<"$pane_json" 2>/dev/null) || exit 0

cur_sid=${pane_f[0]:-}
cur_ctx=${pane_f[1]:-}
busy_since=${pane_f[2]:-}
cur_busy=${pane_f[3]:-}

if [[ -n $sid && $sid != "$cur_sid" ]]; then
  sess_args=(
    pane report-agent-session "$HERDR_PANE_ID"
    --source herdr:antigravity_cli
    --agent agy
    --seq "$(@date@ +%s%N)"
    --agent-session-id "$sid"
  )
  [[ -n $tpath ]] && sess_args+=(--agent-session-path "$tpath")
  @herdr@ "${sess_args[@]}" >/dev/null 2>&1 || true
fi

meta=()

if [[ -n $ctx ]]; then
  new_ctx="${ctx%%.*}%"
  [[ $new_ctx != "$cur_ctx" ]] && meta+=(--token "ctx=$new_ctx")
elif [[ -n $cur_ctx ]]; then
  meta+=(--clear-token ctx)
fi

if [[ $state == working || $state == tool_use || $state == reviewing || $confirm == 1 ]]; then
  now=$(@date@ +%s)
  if [[ -z $busy_since ]]; then
    meta+=(--token "busy_since=$now" --token "busy=0s")
  else
    d=$((now - busy_since))
    ((d < 0)) && d=0
    if ((d >= 3600)); then
      printf -v busy '%dh%02dm' $((d / 3600)) $((d % 3600 / 60))
    elif ((d >= 60)); then
      printf -v busy '%dm%02ds' $((d / 60)) $((d % 60))
    else
      printf -v busy '%ds' "$d"
    fi
    [[ $busy != "$cur_busy" ]] && meta+=(--token "busy=$busy")
  fi
elif [[ $state == idle || $state == error || $state == initializing || $state == authenticating ]]; then
  if [[ -n $busy_since || -n $cur_busy ]]; then
    meta+=(--clear-token busy --clear-token busy_since)
  fi
fi

if ((${#meta[@]})); then
  @herdr@ pane report-metadata "$HERDR_PANE_ID" \
    --source user:agy-statusline \
    --agent agy \
    "${meta[@]}" \
    --ttl-ms 86400000 >/dev/null 2>&1 || true
fi
