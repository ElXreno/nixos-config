#!/usr/bin/env bash
export LC_ALL=C

json=$(cat)

readarray -t f < <(@jq@ -r '
  [(.workspace.current_dir // .cwd // ""),
   (.model.display_name // ""),
   (.model.effort // ""),
   (.context_window.used_percentage // ""),
   (.cost.total_usd // ""),
   ((.subagents // []) | map(select(.status == "running")) | length),
   (.task_count // 0)]
  | map(tostring) | .[]' <<<"$json")

dir=${f[0]} model=${f[1]} effort=${f[2]} ctx=${f[3]} cost=${f[4]} sub=${f[5]} tasks=${f[6]}

dim=$'\e[2m' reset=$'\e[0m' bold=$'\e[1m'
green=$'\e[32m' yellow=$'\e[33m' red=$'\e[31m' cyan=$'\e[36m'

seg=()

if [[ -n $dir ]]; then
  s=$(basename "$dir")
  branch=$(@git@ -C "$dir" --no-optional-locks branch --show-current 2>/dev/null)
  if [[ -z $branch ]]; then
    branch=$(@git@ -C "$dir" --no-optional-locks rev-parse --short HEAD 2>/dev/null)
  fi
  if [[ -n $branch ]]; then
    star=""
    [[ -n $(@git@ -C "$dir" --no-optional-locks status --porcelain 2>/dev/null | head -c1) ]] && star="*"
    s="$s ($branch$star)"
  fi
  seg+=("$bold$s$reset")
fi

if [[ -n $model ]]; then
  if [[ -n $effort && $model != *"("* ]]; then
    seg+=("$model $effort")
  else
    seg+=("$model")
  fi
fi

if [[ -n $ctx ]]; then
  p=${ctx%%.*}
  c=$green
  ((p >= 50)) && c=$yellow
  ((p >= 80)) && c=$red
  seg+=("ctx $c$p%$reset")
fi

if [[ -n $cost ]]; then
  printf -v costf '$%.2f' "$cost"
  seg+=("$costf")
fi

if ((sub > 0)); then
  seg+=("agents $sub")
fi

if ((tasks > 0)); then
  seg+=("tasks $tasks")
fi

line1=""
for s in "${seg[@]}"; do
  line1+="${line1:+$dim | $reset}$s"
done

fmt_dur() {
  local s=$1 d h m
  ((s <= 0)) && return
  if ((s >= 86400)); then
    d=$((s / 86400))
    h=$(((s % 86400) / 3600))
    if ((h > 0)); then
      printf '%dd%dh' "$d" "$h"
    else
      printf '%dd' "$d"
    fi
  elif ((s >= 3600)); then
    h=$((s / 3600))
    m=$(((s % 3600) / 60))
    if ((m > 0)); then
      printf '%dh%dm' "$h" "$m"
    else
      printf '%dh' "$h"
    fi
  elif ((s >= 60)); then
    printf '%dm' $((s / 60))
  else
    printf '%ds' "$s"
  fi
}

readarray -t qlines < <(@jq@ -r '
  (.quota // {})
  | to_entries
  | map(select((.value.disabled // false) | not))
  | sort_by(.key)
  | .[]
  | [
      .key,
      (if .value.remaining_fraction != null then "frac"
       elif .value.remaining_amount != null then "amt"
       else "none" end),
      (if .value.remaining_fraction != null then ((.value.remaining_fraction * 100) | round | tostring)
       elif .value.remaining_amount != null then (.value.remaining_amount | tostring)
       else "" end),
      ((.value.reset_in_seconds // 0) | floor | tostring)
    ]
  | @tsv' <<<"$json")

declare -A grp_items
grp_order=()

for row in "${qlines[@]}"; do
  [[ -z $row ]] && continue
  IFS=$'\t' read -r key kind val rsec <<<"$row"
  [[ $kind == none ]] && continue

  if [[ $kind == frac ]]; then
    c=$green
    ((val <= 50)) && c=$yellow
    ((val <= 20)) && c=$red
    vstr="$c$val%$reset"
  else
    vstr="$cyan$val$reset"
  fi

  dur=$(fmt_dur "$rsec")
  item="$vstr${dur:+ $dim($dur)$reset}"

  if [[ $key == *-* ]]; then
    grp=${key%-*}
    subk=${key##*-}
    entry="$subk $item"
  else
    grp=$key
    entry=$item
  fi

  if [[ -z ${grp_items[$grp]+x} ]]; then
    grp_order+=("$grp")
    grp_items[$grp]=$entry
  else
    grp_items[$grp]+=", $entry"
  fi
done

line2=""
for grp in "${grp_order[@]}"; do
  entry="$dim$grp$reset ${grp_items[$grp]}"
  line2+="${line2:+$dim | $reset}$entry"
done

hooks=(@hooks@)
for hook in "${hooks[@]}"; do
  "$hook" <<<"$json" || true
done

if [[ -n $line2 ]]; then
  printf '%s\n%s' "$line1" "$line2"
else
  printf '%s' "$line1"
fi
