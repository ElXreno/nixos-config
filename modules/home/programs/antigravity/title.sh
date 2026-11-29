#!/usr/bin/env bash
export LC_ALL=C

title=$(@jq@ -r '(.conversation_title // empty) | gsub("[\r\n]+"; " ")' 2>/dev/null || true)
if [[ -n $title ]]; then
  printf '%s' "$title"
else
  printf 'Antigravity'
fi
