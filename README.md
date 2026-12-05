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
  CM2012_toolbox.bat       唯一入口，菜单里包含全部功能
  unpack.ps1               从 update.zip 中按需解出指定文件
  make_perm.ps1            从 zip 记录里还原文件权限（生成 chmod 脚本）
  rec_check.ps1            recovery 镜像校验（格式/大小/内核标识/MD5）
box/
  deploy_system.sh         放到 U 盘，在盒子 root shell 里一条命令跑完
  flash_rec.sh             盒子端单独刷 recovery（带备份与回读校验）
config.example.txt         配置模板，改名 config.txt 后生效
```

## 快速使用

1. 把 `adb.exe`、`AdbWinApi.dll`、`AdbWinUsbApi.dll` 放进 `windows/` 目录
   （也可以把 `adb` 加入 PATH，脚本会用 `where adb` 找）
2. `update.zip` 放在任意盘的根目录或 `X:\upgrade\update.zip`，脚本会自动扫描 D–I 盘
3. 双击 `CM2012_toolbox.bat`，菜单如下

```
[1] 环境检测（连接 / root / 分区 / 备份状态）
[2] 一键完整刷机  boot+logo+system，最后重启
[3] 只刷 boot + logo
[4] 只刷 recovery
[5] 只部署 system
[6] 备份全部分区 boot/logo/misc/recovery
[7] 回滚 boot / logo / recovery
[0] 退出
```

平时直接用 [2]；只想换 rec 用 [4]；出问题用 [7] 回滚。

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
| 分步回滚 | 菜单 [7] 用备份写回 boot / logo / recovery |

## 已知风险

- `boot.img` 与设备 SoC 不匹配会黑屏，只能短接 R37 强刷救砖
- 部署 system 过程中断电会导致系统无法启动
- 本工具针对目录式固件包（`system/` 目录树），不适用于 `system.img` / block OTA 包

## 刷写 Recovery（新增）

菜单 [4] 是独立入口，**只动 recovery 分区**（`mmcblk0p3`，16MB），
不碰 boot / system / userdata。

流程：

```
连接 → 备份原机 recovery → 定位镜像 → 校验 → 写入 → 回读比对 MD5
```

镜像来源优先级：

1. `config.txt` 里的 `CUSTOM_REC=` 指向的路径
2. `payload\recovery.img`
3. 自动从 `update.zip` 里解出 `recovery.img`

内置校验：

| 检查 | 说明 |
|---|---|
| 大小 | 超过 16MB 或小于 4MB 直接拒绝 |
| 格式 | 必须是 `ANDROID!`（boot v0）或 uImage（magic `0x27051956`） |
| 内核标识 | 和原机 recovery 的 `Linux-xxx_hi3798xxx` 不一致时告警，需输入 `FORCE` 才继续 |
| 回读校验 | 写入后用 `head -c` 读回分区，`md5sum` 与源文件比对 |

盒子端等价脚本：`box/flash_rec.sh`，用法 `sh flash_rec.sh /path/recovery.img`。

### 风险

recovery 刷错会失去进入恢复模式的能力，救砖只能靠短接 R37 强刷。
脚本已强制备份到 `/data/bak_recovery.img` 并回传到电脑 `backup/`。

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
