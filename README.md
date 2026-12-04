# CM201-2 一键刷机工具

针对 **魔百盒 CM201-2（朝歌 ZG 代工 / 板号 M8273 / Hi3798MV300 / 1GB RAM / 8GB eMMC）**
的 Windows 一键刷机脚本。

不依赖 recovery 的签名校验，全程通过 adb 直接读写分区：

```
连接 → 备份 → 解包 → 比对内核 → 写 boot + logo → 部署 system → 重启
```

## 为什么不用 recovery

这类盒子的原厂 recovery 内置了厂商 RSA 公钥（`res/keys` 里是 `v2 {64,0x...}` 格式的密钥表），
第三方 DIY 固件包没有对应私钥，签名校验必然失败：

```
E:failed to verify whole-file signature
E:Signature verification failed, This is a bad package
```

本工具绕开 recovery，直接 `dd` 分区，不需要任何签名。

## 目录结构

```
windows/
  01_auto_flash.bat        全自动，双击即跑（推荐）
  02_step_by_step.bat      分步菜单，用于排查与回滚
  unpack.ps1               从 update.zip 中按需解出指定文件
  make_perm.ps1            从 zip 记录里还原文件权限（生成 chmod 脚本）
box/
  deploy_system.sh         放到 U 盘，在盒子 root shell 里一条命令跑完
config.example.txt         配置模板，改名 config.txt 后生效
```

## 快速使用

1. 把 `adb.exe`、`AdbWinApi.dll`、`AdbWinUsbApi.dll` 放进 `windows/` 目录
   （也可以把 `adb` 加入 PATH，脚本会用 `where adb` 找）
2. `update.zip` 放在任意盘的根目录或 `X:\upgrade\update.zip`，脚本会自动扫描 D–I 盘
3. 双击 `01_auto_flash.bat`
4. 10 秒倒计时内可按 `Ctrl+C` 取消

## 配置文件

把 `config.example.txt` 复制为 `config.txt` 放在 bat 同目录：

```ini
IP=192.168.3.185:5555
ADB=D:\platform-tools\adb.exe
```

两项都可省略，省略则用默认值 / 自动查找。

## 内置安全机制

| 检查 | 作用 |
|---|---|
| 内核标识比对 | 写入前从原机 boot 和新包 boot 里提取 `Linux-x.x.x_hi3798xxx`，不一致直接中止 |
| 备份字节校验 | boot 必须 16777216、logo 8388608、misc 2097152 |
| 推送字节校验 | push 后用 `wc -c` 比对本地与设备上的大小 |
| dd 结果校验 | 检查 `records out`，异常立即停 |
| 分步回滚 | `02_step_by_step.bat` 菜单 [6] 用备份写回 boot + logo |

## 已知风险

- `boot.img` 与设备 SoC 不匹配会黑屏，只能短接 R37 强刷救砖
- 部署 system 过程中断电会导致系统无法启动
- 本工具针对目录式固件包（`system/` 目录树），不适用于 `system.img` / block OTA 包

## 关于 APK 版

打包 APK 需要 Android 编译链（aapt2 / d8），本项目不附带。
盒子上的一键版本用 `box/deploy_system.sh` 代替：

```bash
adb shell "sh /mnt/sda/sda1/deploy_system.sh"
```

## 免责声明

刷机有风险，操作前请确认已理解流程并做好备份。因使用本工具导致的设备损坏，作者不承担责任。

## License

MIT
