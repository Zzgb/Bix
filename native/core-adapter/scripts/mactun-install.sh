#!/bin/sh
# 脚本嵌入宿主。只向两个固定位置安装，先在仅 root 可写的目录校验副本。
set -eu
umask 077
label=io.github.zzgb.nodex.mactun
bin=/Library/PrivilegedHelperTools/$label
plist=/Library/LaunchDaemons/$label.plist
for dir in /Library/PrivilegedHelperTools /Library/LaunchDaemons; do
  if [ ! -e "$dir" ]; then install -d -o root -g wheel -m 755 "$dir"; fi
  [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -f %u "$dir")" = 0 ] || exit 1
done
tmp=$(mktemp -d /Library/PrivilegedHelperTools/.nodex-tun.XXXXXXXX)
trap 'rm -f "$tmp/new" "$tmp/job" "$tmp/old" "$tmp/previous"; rmdir "$tmp"' EXIT
install -m 755 -o root -g wheel "$1" "$tmp/new"
[ "$(shasum -a 256 "$tmp/new" | cut -d " " -f1)" = "$2" ] || exit 1
codesign --verify --strict -R="$4" "$tmp/new"
printf '%s' "$3" > "$tmp/job"
chmod 644 "$tmp/job"
plutil -lint "$tmp/job" >/dev/null
for path in "$bin" "$plist"; do
  [ ! -L "$path" ] && { [ ! -e "$path" ] || [ -f "$path" ]; } || exit 1
done
if [ -f "$bin" ]; then cp -p "$bin" "$tmp/old"; fi
if [ -f "$plist" ]; then cp -p "$plist" "$tmp/previous"; fi
loaded=0
if launchctl print "system/$label" >/dev/null 2>&1; then
  launchctl bootout "system/$label"
  loaded=1
fi
# 重装失败时恢复原文件和注册状态，不结束其他服务。
if mv -f "$tmp/new" "$bin" && mv -f "$tmp/job" "$plist" && launchctl bootstrap system "$plist"; then
  exit 0
fi
if [ -f "$tmp/old" ]; then mv -f "$tmp/old" "$bin"; else rm -f "$bin"; fi
if [ -f "$tmp/previous" ]; then mv -f "$tmp/previous" "$plist"; else rm -f "$plist"; fi
if [ "$loaded" = 1 ]; then launchctl bootstrap system "$plist"; fi
exit 1
