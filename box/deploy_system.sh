#!/system/bin/sh
# CM201-2 盒端一键部署（在盒子 root shell 里执行）
# 用法： sh /mnt/sda/sda1/盒端部署.sh
# 或   : adb shell "sh /mnt/sda/sda1/盒端部署.sh"

U="/mnt/sda/sda1"
Z="$U/upgrade/update.zip"

echo "=================================="
echo " CM201-2 盒端部署脚本"
echo "=================================="

if [ "$(id -u)" != "0" ]; then
  echo "[错误] 需要 root，当前不是 root"
  exit 1
fi

if [ ! -f "$Z" ]; then
  echo "[错误] 找不到 $Z"
  echo "把 update.zip 放到 U 盘的 upgrade 目录"
  exit 1
fi

if ! command -v unzip >/dev/null 2>&1; then
  echo "[错误] 盒子里没有 unzip，这个脚本用不了"
  echo "改用电脑端的 一键刷机工具.bat 模式 B"
  exit 1
fi

echo "[1/4] 备份 boot 到 /data"
dd if=/dev/block/platform/soc/by-name/boot of=/data/bak_boot.img 2>/dev/null
echo "      done: $(wc -c < /data/bak_boot.img) bytes"

echo "[2/4] /system 重新挂载为读写"
mount -o remount,rw /system

echo "[3/4] 解压 system 目录树，等待几分钟，不要断电"
cd /
unzip -o "$Z" 'system/*'

echo "[4/4] sync"
sync
mount -o remount,ro /system

echo "=================================="
echo " 完成。重启用： reboot"
echo "=================================="
