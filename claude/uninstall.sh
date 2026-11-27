#!/bin/zsh
# 彻底卸载：停掉常驻、删登录项、删小程序、删设置和日志。Claude.app 本来就没被改过。
UID_=$(id -u)
for L in io.github.celestewynne0506-pixel.claude-boot-animation io.github.celeste.claude-boot-animation; do
  launchctl bootout "gui/$UID_/$L" 2>/dev/null
  rm -f "$HOME/Library/LaunchAgents/$L.plist"
done
pkill -f 'ClaudeBootAnimation.app/Contents/MacOS/ClaudeBootAnimation' 2>/dev/null
rm -rf "$HOME/Applications/ClaudeBootAnimation.app"
rm -rf "$HOME/Library/Application Support/ClaudeBootAnimation"
rm -f  "$HOME/Library/Logs/ClaudeBootAnimation.log"
defaults delete io.github.celestewynne0506-pixel.claude-boot-animation 2>/dev/null
/usr/bin/security delete-generic-password -s io.github.celestewynne0506-pixel.claude-boot-animation.SteamWorkshop -a "Steam Workshop" >/dev/null 2>&1
echo "已卸载干净。"
