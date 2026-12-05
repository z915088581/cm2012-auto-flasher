#!/system/bin/sh
# CM201-2 单独刷写 recovery（盒子端，需要 root）
# 用法: sh flash_rec.sh /mnt/sda/sda1/recovery.img
#   或: adb shell "sh /data/flash_rec.sh /data/new_recovery.img"

REC="/dev/block/platform/soc/by-name/recovery"
BAK="/data/bak_recovery.img"
PARTSZ=16777216

SRC="$1"

echo "=================================="
echo " CM201-2 recovery 刷写"
echo "=================================="

if [ "$(id -u)" != "0" ]; then
  echo "[错误] 需要 root"
  exit 1
fi

if [ -z "$SRC" ] || [ ! -f "$SRC" ]; then
  echo "[错误] 用法: sh flash_rec.sh <recovery.img 路径>"
  exit 1
fi

SZ=$(wc -c < "$SRC")
echo "源文件: $SRC ($SZ 字节)"

if [ "$SZ" -gt "$PARTSZ" ]; then
  echo "[错误] 超过 16MB，放不进 recovery 分区"
  exit 1
fi

if [ "$SZ" -lt 4194304 ]; then
  echo "[错误] 文件太小，不像 recovery 镜像"
  exit 1
fi

echo "[1/4] 备份原机 recovery"
if [ -f "$BAK" ]; then
  BSZ=$(wc -c < "$BAK")
  if [ "$BSZ" = "$PARTSZ" ]; then
    echo "      已存在备份，跳过"
  else
    dd if=$REC of=$BAK 2>/dev/null
    echo "      重新备份完成"
  fi
else
  dd if=$REC of=$BAK 2>/dev/null
  echo "      备份完成: $(wc -c < $BAK) 字节"
fi

echo "[2/4] 写入 recovery 分区"
dd if="$SRC" of=$REC 2>/dev/null
sync
echo "      done"

echo "[3/4] 回读校验"
head -c "$SZ" $REC > /data/rb_rec.bin 2>/dev/null
A=$(md5sum "$SRC" 2>/dev/null | cut -d' ' -f1)
B=$(md5sum /data/rb_rec.bin 2>/dev/null | cut -d' ' -f1)
rm -f /data/rb_rec.bin
if [ -n "$A" ] && [ "$A" = "$B" ]; then
  echo "      [OK] md5 $A"
else
  echo "      [警告] 回读不一致  源:$A  分区:$B"
fi

echo "[4/4] 完成"
echo "  验证: reboot recovery"
echo "  回滚: dd if=$BAK of=$REC"
echo "=================================="
