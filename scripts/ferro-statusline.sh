#!/bin/sh
# Claude Code status line for Ferro.
# Claude Code pipes its status JSON (model, context, and your plan's rate_limits) to this script.
# It keeps a copy for Ferro's Claude tab, then prints a short status line:  Opus 5.5 · 5h 37% · week 62%
#
# Install: cp scripts/ferro-statusline.sh ~/.claude/ && chmod +x ~/.claude/ferro-statusline.sh
# then add to ~/.claude/settings.json:  "statusLine": { "type": "command", "command": "~/.claude/ferro-statusline.sh" }

dir="$HOME/Library/Application Support/Ferro"
mkdir -p "$dir"
tmp="$dir/.claude-status.$$"
cat > "$tmp" && mv -f "$tmp" "$dir/claude-status.json"

/usr/bin/python3 - "$dir/claude-status.json" <<'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1]))
parts = [(d.get("model") or {}).get("display_name") or "Claude"]
limits = d.get("rate_limits") or {}
for key, label in (("five_hour", "5h"), ("seven_day", "week")):
    w = limits.get(key)
    if w and w.get("used_percentage") is not None:
        parts.append(f"{label} {round(w['used_percentage'])}%")
print(" · ".join(parts))
PY
