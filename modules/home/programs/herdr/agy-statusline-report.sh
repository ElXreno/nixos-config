json=$(cat)
[[ ${HERDR_ENV:-} == 1 && -n ${HERDR_PANE_ID:-} ]] || exit 0

readarray -t in_f < <(@jq@ -r '
  [(.conversation_id // .session_id // ""),
   (if .context_window.used_percentage == null then "" else (.context_window.used_percentage | tostring) end),
   (.agent_state // ""),
   (if .tool_confirmation_pending == true then "1" else "0" end),
   (((.subagents // []) | map(select(.status == "running")) | length) | tostring),
   ((.task_count // 0) | tostring)]
  | .[]' <<<"$json" 2>/dev/null) || exit 0

sid=${in_f[0]:-}
ctx=${in_f[1]:-}
state=${in_f[2]:-}
confirm=${in_f[3]:-0}
running_subs=${in_f[4]:-0}
tasks=${in_f[5]:-0}

pane_json=$(@herdr@ pane get "$HERDR_PANE_ID" 2>/dev/null) || exit 0
readarray -t pane_f < <(@jq@ -r '
  [(.result.pane.agent_session.source // ""),
   (.result.pane.agent_status // ""),
   (.result.pane.tokens.sid // .result.pane.agent_session.value // ""),
   (.result.pane.tokens.sid // ""),
   (.result.pane.tokens.agy_state // ""),
   (.result.pane.tokens.ctx // ""),
   (.result.pane.tokens.sub // ""),
   (.result.pane.tokens.bg // ""),
   (.result.pane.tokens.bg_wait // ""),
   (.result.pane.tokens.busy_since // ""),
   (.result.pane.tokens.busy // "")]
  | .[]' <<<"$pane_json" 2>/dev/null) || exit 0

cur_sess_src=${pane_f[0]:-}
cur_status=${pane_f[1]:-}
cur_sid=${pane_f[2]:-}
cur_tok_sid=${pane_f[3]:-}
cur_agy_state=${pane_f[4]:-}
cur_ctx=${pane_f[5]:-}
cur_sub=${pane_f[6]:-}
cur_bg=${pane_f[7]:-}
cur_bg_wait=${pane_f[8]:-}
busy_since=${pane_f[9]:-}
cur_busy=${pane_f[10]:-}

orig_busy_since=$busy_since
meta=()
sid_changed=0

if [[ -n $sid && $sid != "$cur_tok_sid" ]]; then
  meta+=(--token "sid=$sid")
fi

if [[ -n $sid && $sid != "$cur_sid" ]]; then
  sid_changed=1
  busy_since=""
  if [[ -n $cur_bg_wait ]]; then
    meta+=(--clear-token bg_wait)
    cur_bg_wait=""
  fi
fi

bg_wait=$cur_bg_wait
if [[ $bg_wait == 1 ]] && ((tasks == 0)); then
  meta+=(--clear-token bg_wait)
  bg_wait=""
fi

if [[ $confirm == 1 ]]; then
  desired=blocked
elif [[ $state == working || $state == tool_use || $state == reviewing ]] || ((running_subs > 0)) || [[ $bg_wait == 1 && $tasks -gt 0 ]]; then
  desired=working
else
  desired=idle
fi

need_report=0
if [[ $cur_sess_src != herdr:antigravity_cli ]]; then
  if ((sid_changed)) || [[ $desired != "$cur_agy_state" ]]; then
    need_report=1
  elif [[ $desired == working && $cur_status != working && $cur_status != blocked ]]; then
    need_report=1
  elif [[ $desired == blocked && $cur_status != blocked ]]; then
    need_report=1
  elif [[ $desired == idle && $cur_status != idle && $cur_status != done && $cur_status != blocked ]]; then
    need_report=1
  fi
fi

if ((need_report)); then
  report_args=(
    pane report-agent "$HERDR_PANE_ID"
    --source user:agy
    --agent agy
    --state "$desired"
    --seq "$(@date@ +%s%N)"
  )
  [[ -n $sid ]] && report_args+=(-- agy --conversation "$sid")
  @herdr@ "${report_args[@]}" >/dev/null 2>&1 || true
fi

[[ $desired != "$cur_agy_state" ]] && meta+=(--token "agy_state=$desired")

if [[ -n $ctx ]]; then
  new_ctx="${ctx%%.*}%"
  [[ $new_ctx != "$cur_ctx" ]] && meta+=(--token "ctx=$new_ctx")
elif [[ -n $cur_ctx ]]; then
  meta+=(--clear-token ctx)
fi

if ((running_subs > 0)); then
  new_sub="${running_subs} sub"
  [[ $new_sub != "$cur_sub" ]] && meta+=(--token "sub=$new_sub")
elif [[ -n $cur_sub ]]; then
  meta+=(--clear-token sub)
fi

if ((tasks > 0)); then
  new_bg="${tasks} bg"
  [[ $new_bg != "$cur_bg" ]] && meta+=(--token "bg=$new_bg")
elif [[ -n $cur_bg ]]; then
  meta+=(--clear-token bg)
fi

if [[ $desired == working || $desired == blocked ]]; then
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
elif [[ -n $orig_busy_since || -n $cur_busy ]]; then
  meta+=(--clear-token busy --clear-token busy_since)
fi

if ((${#meta[@]})); then
  @herdr@ pane report-metadata "$HERDR_PANE_ID" \
    --source user:agy \
    --agent agy \
    "${meta[@]}" \
    --ttl-ms 86400000 >/dev/null 2>&1 || true
fi
