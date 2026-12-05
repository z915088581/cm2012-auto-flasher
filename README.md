# CM201-2 刷机工具（按钮版）

中国移动魔百盒 CM201-2 / 朝歌 ZG 代工 / 主板 M8273 / Hi3798MV300 / 1GB / 8GB eMMC 的免拆刷机工具。
纯 adb 直写分区，不依赖 recovery 刷包。

## 为什么不用 recovery 刷 update.zip

本机 recovery 的 `res/keys` 是厂商私有密钥表（Sunniwell / CMDC 那套），
不是 AOSP testkey。第三方 DIY 包没有对应私钥，OTA 路径必然
`E:Signature verification failed, This is a bad package`。

所以本工具完全绕开 recovery，直接 `dd` 写 boot / logo / recovery，
`adb push` 覆盖 system 目录树。

## 用法

1. 解压，把 `adb.exe` 和 `update.zip` 放进同一目录
2. 双击 `启动工具.vbs`（无黑框）或 `启动工具.bat`
3. 点【环境检测】确认连接和 root
4. 点【一键完整刷机】，或按需选单项

`update.zip` 也可以放 U 盘根目录或 U 盘 `upgrade/` 目录，工具会自动扫 D-I 盘。

## 内置拦截

- 没有原机 boot 备份 → 不写 boot
- 新 boot 内核串与原机不一致 → 中止，零写入
- push 后盒子端字节数不符 → 不写
- dd 无 `records out` → 立即停
- recovery 镜像 >16MB / <4MB / 头不对 → 不写
- 写完 recovery 自动回读取 MD5 比对

## 分区映射（实机取值）

| 分区 | 设备 | 大小 |
|---|---|---|
| system | mmcblk0p15 | 1024MB |
| boot | mmcblk0p9 | 16MB |
| logo | mmcblk0p7 | 8MB |
| recovery | mmcblk0p3 | 16MB |
| misc | mmcblk0p10 | 2MB |
| userdata | mmcblk0p16 | 5.2GB |

工具内部全部走 `/dev/block/platform/soc/by-name/`，不写死 p 编号。

## 环境

Windows 7+，系统自带 PowerShell 5.1 即可，无需安装任何依赖。

想做成单文件 exe：双击 `打包成EXE.bat`（会联网装一次 PS2EXE）。

## 不做的事

- 不走 recovery 刷 update.zip（厂商私钥，必失败）
- 不写 loader / bootargs / baseparam（写错直接变砖）

## License

MIT
