#!/bin/sh
# повторное нажатие закрывает wofi
if pgrep -x wofi >/dev/null 2>&1; then
  pkill -x wofi
  exit 0
fi
exec wofi --show drun
