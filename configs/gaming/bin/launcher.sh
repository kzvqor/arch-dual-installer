#!/bin/sh
# повторное нажатие закрывает wofi
if pgrep -x wofi >/dev/null 2>&1; then
  pkill -x wofi
  exit 0
fi
WOFI_DATA="$HOME/.local/share/wofi-xdg"
if [ -d "$WOFI_DATA/applications" ]; then
  exec env \
    WOFI_ORIG_XDG_DATA_HOME="${XDG_DATA_HOME:-}" \
    WOFI_ORIG_XDG_DATA_DIRS="${XDG_DATA_DIRS:-}" \
    XDG_DATA_HOME="$WOFI_DATA" \
    XDG_DATA_DIRS="$WOFI_DATA" \
    wofi --show drun
fi
exec wofi --show drun
