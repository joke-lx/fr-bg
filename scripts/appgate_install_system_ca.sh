#!/usr/bin/env bash
#
# APPGate Root CA 一键装入 Android 系统证书区（需已 root 的设备）。
#
# 为什么需要：Android 7（API 24）起，第三方应用默认不信任「用户安装」的 CA，
# 只信任系统证书区。不把 CA 装进系统区，HTTPS 解密必被目标应用拒绝
# （抓包页出现「TLS 握手被拒绝」记录并回退透传），明文永远看不到。
#
# 原理：在 /system/etc/security/cacerts 上叠加一层 tmpfs（不动系统分区，
# 兼容 Android 7 ~ 15 的动态分区/只读 /system），把系统现有证书 + APPGate CA
# 一起放进去。重启后失效，重新跑一次本脚本即可。
#
# 用法（Git Bash / WSL / Linux，需要 adb 与 openssl 在 PATH 中）：
#   bash scripts/appgate_install_system_ca.sh                # 自动从设备拉取 CA
#   bash scripts/appgate_install_system_ca.sh ca.pem         # 用本地 PEM 文件
#
# 前置：
#   1. 设备已 root（su 可用；Magisk/KernelSU 均可）；
#   2. 先在 APPGate「网关」页点过「导出」（或已拿到 appgate_root_ca.pem）；
#   3. 装完后【杀掉并重开目标应用】（连接池里可能残留旧信任的会话）。
set -euo pipefail

PEM_LOCAL="${1:-}"
DEVICE_PEM="/sdcard/Download/APPGate/appgate_root_ca.pem"
WORK_DIR="/data/local/tmp/appgate_cacerts"

if [ -z "$PEM_LOCAL" ]; then
  echo "==> 未指定本地 PEM，先从设备拉取 $DEVICE_PEM"
  adb pull "$DEVICE_PEM" appgate_root_ca.pem
  PEM_LOCAL="appgate_root_ca.pem"
fi
if [ ! -f "$PEM_LOCAL" ]; then
  echo "!! 找不到 PEM 文件：$PEM_LOCAL" >&2
  exit 1
fi

HASH="$(openssl x509 -subject_hash_old -noout -in "$PEM_LOCAL")"
CERT_NAME="$HASH.0"
echo "==> 证书哈希（旧算法，系统证书文件名）：$CERT_NAME"

adb push "$PEM_LOCAL" "/data/local/tmp/$CERT_NAME" >/dev/null

echo "==> 通过 su 在系统证书区叠加 tmpfs（需在设备上确认 root 授权）"
adb shell << REMOTE
set -e
if ! su -c 'id -u' | grep -qx 0; then
  echo '!! su 不可用：设备未 root，无法装入系统证书区。' >&2
  echo '   备选：只用「用户证书」时，仅 targetSdk<24 或信任 user CA 的 debug 应用可被解密。' >&2
  exit 1
fi
su -c '
  set -e
  mkdir -p "$WORK_DIR"
  cp /system/etc/security/cacerts/* "$WORK_DIR"/ 2>/dev/null || true
  cp "/data/local/tmp/$CERT_NAME" "$WORK_DIR"/
  mount -t tmpfs tmpfs /system/etc/security/cacerts
  cp "$WORK_DIR"/* /system/etc/security/cacerts/
  chmod 644 /system/etc/security/cacerts/*
  chown -R root:root /system/etc/security/cacerts 2>/dev/null || true
  if command -v restorecon >/dev/null 2>&1; then
    restorecon -R /system/etc/security/cacerts 2>/dev/null || true
  fi
  rm -rf "$WORK_DIR"
  echo "==> 已写入 /system/etc/security/cacerts/$CERT_NAME"
  ls -la "/system/etc/security/cacerts/$CERT_NAME"
'
REMOTE

echo
echo "完成。接下来："
echo "  1. 杀掉并重开目标应用；"
echo "  2. APPGate 网关页重新打开「HTTPS 解密」（若失败缓存已把主机标为透传，重开开关即复位）；"
echo "  3. 注意：重启设备后 tmpfs 失效，需要重跑本脚本。"
