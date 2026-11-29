#!/bin/bash
# install.sh

set -euo pipefail

DOTFILES="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# 支持 sudo ./install.sh：此时 ~/$HOME 会变成 /root，
# 所以显式回到调用 sudo 的用户来创建用户级软链接。
if [[ "$(id -u)" -eq 0 ]]; then
  if [[ -z "${SUDO_USER:-}" ]]; then
    echo "错误：请不要直接以 root 运行，请用普通用户执行 ./install.sh。" >&2
    exit 1
  fi
  RUN_USER="$SUDO_USER"
else
  RUN_USER="$(id -un)"
fi

RUN_HOME="$(getent passwd "$RUN_USER" | cut -d: -f6)"
if [[ -z "$RUN_HOME" ]]; then
  echo "错误：无法确定用户 $RUN_USER 的家目录。" >&2
  exit 1
fi

as_user() {
  if [[ "$(id -un)" == "$RUN_USER" ]]; then
    "$@"
  else
    sudo -u "$RUN_USER" "$@"
  fi
}

as_user mkdir -p "$RUN_HOME/.config"

# -n 防止目标已是软链接时，把新链接创建到链接指向的目录里
for name in nvim waybar niri sunsetr ghostty zellij fuzzel mako matugen swaylock yay kitty xremap; do
  as_user ln -sfn "$DOTFILES/config/$name" "$RUN_HOME/.config/$name"
done

as_user ln -sfn "$DOTFILES/home/.zshrc" "$RUN_HOME/.zshrc"
as_user ln -sfn "$DOTFILES/home/.gitconfig" "$RUN_HOME/.gitconfig"

# 用户级 systemd 配置：缩短停止超时，避免 Flatpak Chrome 等应用在关机时卡 90 秒
as_user ln -sfn "$DOTFILES/home/.config/systemd/user.conf" \
  "$RUN_HOME/.config/systemd/user.conf"

# dsh web 用户级服务：开机登录后静默启动（不打开浏览器）
as_user mkdir -p "$RUN_HOME/.config/systemd/user"
as_user ln -sfn "$DOTFILES/home/.config/systemd/user/dsh-web.service" \
  "$RUN_HOME/.config/systemd/user/dsh-web.service"
# xremap 带 --watch=device，蓝牙键盘断线重连后会自动重新接管
as_user ln -sfn "$DOTFILES/home/.config/systemd/user/xremap.service" \
  "$RUN_HOME/.config/systemd/user/xremap.service"

sudo cp -r "$DOTFILES/etc/." /etc/
sudo sysctl --system >/dev/null
# 镜像源由 etc/cron.daily/update-mirrors 每日更新，停用 reflector 包自带的每周定时器
sudo systemctl enable --now cronie.service
sudo systemctl disable --now reflector.timer 2>/dev/null || true
# 每周自动清理 pacman 旧包缓存（/etc/conf.d/pacman-contrib 中保留 1 个版本）
sudo systemctl enable --now paccache.timer 2>/dev/null || true
sudo systemctl daemon-reload

# 清理旧版 ln -sf 产生的嵌套链接
rm -rf "$DOTFILES"/config/{niri/niri,nvim/nvim,waybar/waybar,sunsetr/sunsetr,ghostty/ghostty,zellig/zellij,fuzzel/fuzzel,swaylock/swaylock,yay/yay,kitty/kitty,xremap/xremap}

# 所有文件就位后，让常驻服务和图形会话中的程序立即加载新配置
RUN_UID="$(id -u "$RUN_USER")"
if [[ -S "/run/user/$RUN_UID/bus" ]]; then
  # 从 systemd 用户管理器取回图形会话环境，供 niri/mako 等命令使用
  user_env=(XDG_RUNTIME_DIR="/run/user/$RUN_UID")
  while IFS='=' read -r key value; do
    case "$key" in
      WAYLAND_DISPLAY|DISPLAY|NIRI_SOCKET) user_env+=("$key=$value") ;;
    esac
  done < <(as_user env "${user_env[@]}" systemctl --user show-environment 2>/dev/null || true)

  user_run() {
    as_user env "${user_env[@]}" "$@"
  }

  # dsh web 的 unit 文件有改动时才重启，避免无谓地中断运行中的会话
  dsh_web_reload="$(user_run systemctl --user show -p NeedDaemonReload --value dsh-web.service 2>/dev/null || true)"

  user_run systemctl --user daemon-reload
  user_run systemctl --user enable dsh-web.service

  # xremap 已安装时设为开机自启；--watch=device 负责设备热插拔
  if [[ -x /usr/bin/xremap ]]; then
    user_run systemctl --user enable xremap.service
  fi

  # 常驻用户服务只在启动时读取配置：重启以立即生效
  if user_run systemctl --user cat xremap.service >/dev/null 2>&1; then
    user_run systemctl --user try-restart xremap.service >/dev/null 2>&1 || true
  fi

  # sunsetr 通常由 niri 的 spawn-at-startup 启动，并非由 systemd 服务管理；
  # 用 niri 拉起 restart 子命令，让新实例继续留在图形会话中。
  if user_run systemctl --user is-active --quiet sunsetr.service 2>/dev/null; then
    user_run systemctl --user try-restart sunsetr.service >/dev/null 2>&1 || true
  elif user_run pgrep -x sunsetr >/dev/null 2>&1; then
    user_run niri msg action spawn -- sunsetr restart --instant >/dev/null 2>&1 || true
  fi

  # 图形会话程序使用各自的运行时重载机制
  user_run pkill -USR2 -x waybar >/dev/null 2>&1 || true
  user_run makoctl reload >/dev/null 2>&1 || true
  user_run niri msg action load-config-file >/dev/null 2>&1 || true

  # 最后重启 dsh web：若它正托管当前终端，前面的重载已经完成
  if [[ "$dsh_web_reload" == "yes" ]]; then
    user_run systemctl --user try-restart dsh-web.service >/dev/null 2>&1 || true
  fi
fi
