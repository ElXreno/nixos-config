def safe: gsub("[\u0000-\u0009\u000b-\u001f\u007f-\u009f]"; "");
def clip($n): if length > $n then .[:$n] + "..." else . end;
def flat: gsub("\\s+"; " ") | safe;
def brief:
  if type != "object" then tostring
  elif .command then .command
  elif .url then .url
  elif .urls then (.urls | join(", "))
  elif .query then .query
  elif .queries then (.queries | join(", "))
  elif .file_path then .file_path
  elif .pattern then .pattern
  elif .description then .description
  elif .prompt then .prompt
  else tostring end;

fromjson? |
(if (.agent_id // "") != "" then "    " else "" end) as $i |
if .type == "init" then
  "== \(.model // .alias), profile \(.profile)"
elif .type == "user" then
  $i + "you> " + ((.text // "") | flat | clip(400))
elif .type == "assistant" then
  $i + ((.text // "") | gsub("\n+$"; "") | safe)
elif .type == "tool_start" then
  $i + "-> \(.name) " + ((try (.input | fromjson | brief) catch .input) | tostring | flat | clip(200))
elif .type == "tool_end" then
  $i + "   <- " + ((.output // "") | flat | clip(160)) + (if .is_error then " [error]" else "" end)
elif .type == "system" then
  $i + (if .is_error then "[error] " else "[sys] " end) + ((.text // "") | flat | clip(240))
elif .type == "subagent_end" then
  $i + "== subagent \(.agent_type // "") (\(.agent_id // "")) \(.turns // 0) turns" + (if .err then " err: \(.err)" else "" end)
elif .type == "result" then
  "== done, \(.turns // 0) turns, \((.wall_time_ms // 0) / 1000 | floor) s" + (if .error then " [error: \(.error)]" else "" end)
else empty end
