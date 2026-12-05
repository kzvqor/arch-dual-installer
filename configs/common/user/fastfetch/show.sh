#!/bin/sh
D="$HOME/.config/fastfetch"
LOGO=""
for e in png jpg jpeg webp PNG JPG JPEG WEBP; do
  [ -f "$D/logo.$e" ] && { LOGO="$D/logo.$e"; break; }
done
if [ -n "$LOGO" ]; then
  fastfetch --logo "$LOGO" --logo-type chafa --logo-width 30 --logo-height 15
else
  fastfetch --logo none
fi
exec bash
