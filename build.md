# Thru3D Media Player — Quest 3 APK 编译指南

本文档记录在 **Windows 11 + Git Bash** 环境下，将 **Thru3D Media Player v0.20.6（versionCode 182，Godot 4.7.2）** 编译为 **Meta Quest 3 Debug APK** 的完整流程，包含**一键自动编译**与**人工分步编译**方法。

> 本机约束：
> - **所有工具链、SDK、缓存、临时文件必须放在 D 盘**（C 盘空间不足），统一根目录为 `D:\DevCache\thru3d-toolchain`。
> - 使用 **PowerShell 7.4.6**（`pwsh.exe`），不能用 Windows 自带 PowerShell 5.1（缺少 `[Convert]::ToHexString`）。
> - 本地代理：`http://127.0.0.1:2081`（命令行与 Gradle 均需配置）。
> - 编译时保持 Godot 编辑器关闭，限制并行任务数为 4，避免 8 GB 固定页面文件导致提交内存不足。

---

## 零、一键脚本（推荐）

仓库根目录提供了两个开箱即用的 PowerShell 7 脚本，已内置 D 盘工具链环境变量、Windows 原生 `tar.exe` 优先级、恢复资源注入、`uid_cache.bin` 重建、`room.scn` 完整替换、`ZIP_STORED` 防冷启动 EOF、16 KB 对齐、v2 签名与全部官方校验：

```powershell
# 1. 一键完整编译（自动读取 export_presets.cfg 版本号，输出 build\output\Thru3D-QUEST-<版本>-debug.apk）
D:\DevCache\thru3d-toolchain\pwsh\7.4.6\pwsh.exe -ExecutionPolicy Bypass -File .\build.ps1

# 2. 一键安装到已连接的 Quest 头显（自动检测设备、校验签名并 adb install -r，保留官方 com.thru3d.quest）
D:\DevCache\thru3d-toolchain\pwsh\7.4.6\pwsh.exe -ExecutionPolicy Bypass -File .\publish.ps1
```

常用参数：
- `build.ps1 -SkipUnitTests`：跳过 Gradle 单元测试。
- `build.ps1 -SkipBuild`：跳过 Gradle/Godot 导出，仅对已有 APK 重新执行完整校验（常规构建的校验已并入 `tools/Build-Player.ps1`，导出后即完成，不再重复跑两遍）。
- `publish.ps1 -Build`：先执行完整编译再安装。
- `publish.ps1 -CleanInstall`：先卸载 `com.wapok.thru3d` 再安装（头显存储不足报 `INSTALL_FAILED_INSUFFICIENT_STORAGE` 时使用）。
- `publish.ps1 -Launch`：安装完成后自动启动应用（若设备处于 `unauthorized`/`offline`，会等待最多 30 秒供你在头显内勾选“始终允许”并确认，无需重跑脚本）。
- `publish.ps1 -Serial <设备序列号>`：连接多台设备时指定目标头显。
- `publish.ps1 -Connect <ip>:<port>`：连接无线 ADB 头显；脚本会将上次目标保存到 `build/output/.publish-target`，后续运行自动复用/重连。
- `publish.ps1 -LaunchOnly`：跳过 APK 校验与安装，直接复用已连接设备和已安装应用启动。

依赖的仓库内工具脚本：
- `tools/Prepare-RecoveredAssets.ps1`：按 `tools/recovery/recovered-assets.manifest.json` 校验本地私有模型、原生库与转换后的 Godot `.res`/`.scn` 资源（路径 + 大小 + SHA-256 + UID）。
- `tools/recovery/`：一次性资源提取、原生化转换与引用迁移脚本（日常构建无需运行，也无需官方 APK）。
- `tools/Verify-PlayerApk.ps1`：执行签名、16 KB 对齐、Manifest、模型、词典、各功能包完整性与诊断文件排除校验。

---

## 一、目录与工具链清单（D 盘）

| 组件 | 版本 | 本机路径 |
| --- | --- | --- |
| JDK | 17.0.20.1+1 | `D:\DevCache\thru3d-toolchain\jdk\jdk-17.0.20.1+1` |
| Android SDK | Platform 37.2 / Build-Tools 36.1.0 | `D:\DevCache\thru3d-toolchain\android-sdk` |
| Android NDK | 29.0.14206865（Windows 用于 CMake；Linux 用于 WSL OpenSSL） | `...\android-sdk\ndk\29.0.14206865` / `...\ndk-linux\android-ndk-r29` |
| CMake | 3.31.6 | `...\android-sdk\cmake\3.31.6` |
| Gradle | 9.5.0（缓存 `GRADLE_USER_HOME`） | `D:\DevCache\thru3d-toolchain\gradle-cache` |
| PowerShell | 7.4.6（便携版） | `D:\DevCache\thru3d-toolchain\pwsh\7.4.6\pwsh.exe` |
| Godot 编辑器 | 4.7.2.stable.official.ed1daf0bf | `D:\Software\Godot\4.7.2\Godot_v4.7.2-stable_win64_console.exe` |
| Godot Android 模板 | 4.7.2.stable（源码模板已准备） | `...\godot-templates` |
| Python 虚拟环境 | 项目 `.venv` | `D:\Javaworks\Hawa-Player\.venv` |
| 官方 APK 备份 | `com.thru3d.quest` v0.20.5（用于补齐私有资源） | `D:\Javaworks\Hawa-Player\build\device-apk\Thru3D-QUEST-0.20.5-official.apk` |

**Gradle 代理配置**（`D:\DevCache\thru3d-toolchain\gradle-cache\gradle.properties`）：
```properties
systemProp.http.proxyHost=127.0.0.1
systemProp.http.proxyPort=2081
systemProp.https.proxyHost=127.0.0.1
systemProp.https.proxyPort=2081
org.gradle.workers.max=4
```

**Godot 编辑器导出路径**（`C:\Users\<用户名>\AppData\Roaming\Godot\editor_settings-4.7.tres`）：
```
export/android/java_sdk_path = "D:/DevCache/thru3d-toolchain/jdk/jdk-17.0.20.1+1"
export/android/android_sdk_path = "D:/DevCache/thru3d-toolchain/android-sdk"
```

---

## 二、私有资源准备（公开仓库缺失部分）

公开仓库剥离了 AI 模型、定制 MPV 原生库和部分 Godot 二进制资源。本项目从用户自有 Quest 3 的官方安装包（`Thru3D-QUEST-0.20.5-official.apk`）中恢复了缺失文件，完整清单见 [`pd/APK逆向恢复资源清单.md`](pd/APK逆向恢复资源清单.md)。

1. **MPV / FFmpeg 原生库**（8 个 `.so`）：备份于 `build/device-apk/mpv-libs/`，部署到 `android/player-plugin/src/main/jniLibs/arm64-v8a/`。
2. **AI 模型**：MOSS-TTS（旁白/声音克隆）、Silero VAD、Moonshine en/ja（听写）、ZipDepth / DA360 / DepthAnythingV2（深度 MNN）、RVM（抠图）、PP-OCRv6（日漫/文本保护）、U²-Net（拍照扫描），放置于 `models/` 与 `android/player-plugin/src/main/assets/`。
3. **拍照扫描运行时**：执行 `python research/object_scan/android/prepare_runtime.py`，生成 `build/object-scan/production/`（`libopencv_java4.so`、`libquest_photo_scan.so`、`fit.cl`、`u2netp.onnx`）。
4. **Godot 3D 资源**：已从官方包恢复的纹理、音频与模型已转换为 Godot 原生 `.res` / `.scn` 直接放入 `app/godot/` 对应目录（保留原 UID），不再依赖孤立 `.import`。日常构建前由 `tools/Prepare-RecoveredAssets.ps1` 按 `tools/recovery/recovered-assets.manifest.json` 校验哈希，**无需官方 APK**。
5. **WebVideo**：恢复 `build/web-video/yt-dlp.zip`（SHA-256：`e5e36eda175ae4e0f747d2609c0eba4b99bf775e83b994adc07d538e88c6827d`）。

---

## 三、一键自动编译（推荐）

在 **Git Bash** 中执行（注意将 `C:\Windows\System32` 放在 `PATH` 最前，确保脚本调用 Windows 原生 `tar.exe` 而非 MSYS `tar`）：

```bash
export PATH="/c/Windows/System32:$PATH"
export GODOT_EXE="D:\Software\Godot\4.7.2\Godot_v4.7.2-stable_win64_console.exe"
export THRU3D_TOOL_ROOT="D:\DevCache\thru3d-toolchain"
export THRU3D_BUILD_JOBS=4
export HTTPS_PROXY="http://127.0.0.1:2081"
export HTTP_PROXY="http://127.0.0.1:2081"

"D:/DevCache/thru3d-toolchain/pwsh/7.4.6/pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File   "D:/Javaworks/Hawa-Player/tools/Build-Player.ps1"   -ToolRoot "D:\DevCache\thru3d-toolchain"   -UsePreparedModelAssets   -XrVendor Quest   -BuildType Debug
```

> **说明**：恢复的 Godot 资源已全部原生化为 `.res` / `.scn` 纳入 `app/godot/`（保留原 UID），且 `Build-Player.ps1` 已幂等注入 `noCompress`（`bin`/`scn`/`res`/`ctex`）。Godot 导出、Gradle 打包、16 KB 对齐与 v2 签名一次完成，不再需要对 APK 做事后注入或二次签名。

---

## 四、人工分步编译（Manual Build）

如果需要手动逐步执行或排查，按以下顺序操作（PowerShell 命令均在 **pwsh 7.4.6** 中运行）：

### 1. 激活环境变量
```powershell
$env:PYTHONIOENCODING = 'utf-8'
. "D:\Javaworks\Hawa-Player\tools\environment\Activate-QuestEnvironment.ps1" -ToolRoot "D:\DevCache\thru3d-toolchain"
$env:THRU3D_BUILD_JOBS = '4'
```

### 2. 执行各模块准备脚本（`tools/environment/`）
```powershell
$env:PATH = "C:\Windows\System32;" + $env:PATH
& tools\environment\Prepare-MpvAndroid.ps1
& tools\environment\Prepare-DebugSigning.ps1        # 生成 keystore/signing/thru3d-debug.keystore
& tools\environment\Prepare-GodotAndroidTemplate.ps1 # 准备 4.7.2 Android 源码模板
& tools\environment\Prepare-Narration.ps1
& tools\environment\Prepare-NarrationModels.ps1 -SourceDirectory "models/narration/moss-nano-int8-recovery-20261018"
& tools\environment\Prepare-Listening.ps1
& tools\environment\Prepare-WebVideo.ps1
& tools\environment\Prepare-WebBrowserToolchain.ps1
& tools\environment\Prepare-OpenList.ps1            # 编译 cloudcore.aar（需空 patch 守卫）
python research/object_scan/android/prepare_runtime.py
python tools/prepare_pc_stream.py
```
AirPlay 所需的 `libcrypto.a` 在 WSL Ubuntu 中用 Linux NDK r29 交叉编译 OpenSSL 3.5.9：
```bash
wsl.exe bash /mnt/d/DevCache/thru3d-toolchain/tmp/build_openssl_wsl.sh
# 然后运行 Prepare-Airplay.ps1 校验 receipt.json
```

### 3. 编译 Android 插件与单元测试
```bash
cd /d/Javaworks/Hawa-Player/android/player-plugin
export ANDROID_HOME="D:\DevCache\thru3d-toolchain\android-sdk"
export JAVA_HOME="D:\DevCache\thru3d-toolchain\jdk\jdk-17.0.20.1+1"
export GRADLE_USER_HOME="D:\DevCache\thru3d-toolchain\gradle-cache"
./gradlew assembleDebug assembleRelease testDebugUnitTest --max-workers=4
```

### 4. Godot 无头导入与导出 APK
```bash
cd /d/Javaworks/Hawa-Player/app/godot
# 先刷新导入缓存（避免导出时误判 .res/.import 为无效资源）
"$GODOT_EXE" --headless --xr-mode off --editor --quit-after 120
# 导出 Debug APK（--xr-mode off 避免 OpenXR profile_def 空指针）
"$GODOT_EXE" --headless --xr-mode off --path . --export-debug "Quest" "D:/Javaworks/Hawa-Player/build/output/Thru3D-QUEST-0.20.6-debug.apk"
```

### 5. 校验私有资源与运行无头冒烟测试
由于源文件 `.glb`/`.png`/`.ogg` 不在仓库中，Godot 导出会跳过孤立 `.import` / `.godot/imported/*`，且可能剥离 `christmas_cabin/room.scn` 的网格引用。用 Python 从 `Thru3D-QUEST-0.20.5-official.apk` 补齐：

```bash
python "D:/DevCache/thru3d-toolchain/tmp/patch_apk_imports.py"   # 注入 566 个经 SHA-256 核验的 .import/.godot/imported/gifts.scn
```
同时检查并修复两项：
- **`assets/.godot/exported/133200997/export-...-room.scn`**：若体积小于 6,999 字节（被剥离网格），替换为 `Thru3D-QUEST-0.20.5-official.apk` 中的完整版本。
- **`assets/.godot/uid_cache.bin`**：在解包目录运行 `Godot --headless --editor --quit-after 90` 扫描全部 419 个 `.import` 重新生成，确保 `ResourceUID.has_id()` 100% 覆盖。
- **关键启动文件不压缩存储**：写回 APK 时，`uid_cache.bin` 与 `room.scn` 必须使用 `zipfile.ZIP_STORED`（不压缩，脚本：`apply_final_fix.py`）。这样 Android 通过 `mmap` 直接映射读取，避免安装后首次启动高 I/O 压力下 zlib 流式解压短读导致 `Premature end of file (EOF)` 或 UID 缓存提前中断。

### 6. 打包、16 KB 页对齐与 Debug 签名（由 Godot 导出与 Gradle 自动完成，无需手动补丁）
```powershell
$bt = "D:\DevCache\thru3d-toolchain\android-sdk\build-tools\36.1.0"
$ks = "D:\Javaworks\Hawa-Player\keystore\signing\thru3d-debug.keystore"
& "$bt\zipalign.exe" -f -P 16 4 Thru3D-QUEST-debug.patched.apk aligned.apk
& "$bt\apksigner.bat" sign --v1-signing-enabled false --v2-signing-enabled true --v3-signing-enabled false --v4-signing-enabled false `
  --ks $ks --ks-pass pass:thru3d-debug-local --ks-key-alias thru3d-debug --key-pass pass:thru3d-debug-local `
  --out build\output\Thru3D-QUEST-0.20.6-debug.apk aligned.apk
```

### 7. 完整校验与安装到头显
```bash
# 运行全部官方 Assert-*Packaged.ps1、原生库压缩、签名、对齐、Manifest 校验
GODOT_EXE="D:\Software\Godot\4.7.2\Godot_v4.7.2-stable_win64_console.exe"   "D:/DevCache/thru3d-toolchain/pwsh/7.4.6/pwsh.exe" -NoProfile -ExecutionPolicy Bypass   -File "D:/DevCache/thru3d-toolchain/tmp/verify_final_apk.ps1"

# 安装（若头显剩余空间不足 1.5 GB，先 adb uninstall com.wapok.thru3d）
"D:/DevCache/thru3d-toolchain/android-sdk/platform-tools/adb.exe" install -r "D:/Javaworks/Hawa-Player/build/output/Thru3D-QUEST-0.20.6-debug.apk"
```
> Debug 包名为 `com.wapok.thru3d`，可与官方版 `com.thru3d.quest` 共存，不会覆盖老版本。

---

## 五、常见问题排查（FAQ）

| 现象 / 报错 | 原因与解决方法 |
| --- | --- |
| `Cannot connect to D: resolve failed`（tar） | Git Bash 的 MSYS `tar` 把 `D:` 当远程主机。将 `/c/Windows/System32` 加到 `PATH` 最前，使用 Windows 原生 `tar.exe`。 |
| `[Convert]::ToHexString` 不存在 | 使用了 PowerShell 5.1，改用 D 盘的 `pwsh\7.4.6\pwsh.exe`。 |
| OpenSSL 编译报 `clang-21: error: no input files` | Windows 解压 Linux NDK 破坏了符号链接。在 WSL 中运行 `restore_ndk_symlinks.py` 恢复 37 个软链接。 |
| `openlist-request-context.patch` 报 `No valid patches` | 空补丁文件会被 `git apply` 拒绝，`Prepare-OpenList.ps1` 已增加 `.Length -gt 0` 判断。 |
| Godot 导出报 `ANDROID_HOME` 冲突或 JDK 版本错误 | 修改 `editor_settings-4.7.tres` 中的 `java_sdk_path` 与 `android_sdk_path` 指向 D 盘工具链。 |
| Godot 编辑器报 OpenXR `profile_def` 空指针 | 命令行启动加 `--xr-mode off`。 |
| `Recovered asset verification failed` | 本地私有资源缺失或被改动，对照 `tools/recovery/recovered-assets.manifest.json` 从私有备份恢复。 |
| `No loader found for resource: ...ctex` | 独立 `.ctex` 无法按 `Texture2D` 类型解析，必须使用 `tools/recovery/Convert-RecoveredGodotAssets.py` 生成的 `.res`。 |
| 原生场景提示找不到旧 `.png`/`.jpg` | 确认 `project.godot` 中 `RecoveredAssetRedirect` 自动加载存在，且 `app/godot/data/recovered_asset_map.json` 已生成。 |
| `SphericalVideoMetadataTest` NullPointerException | 公开仓库缺少 `src/test/resources/spherical/` 测试视频头，用 `gen_spherical_fixtures.py` 生成最小合法 MP4/WebM 头。 |
| `INSTALL_FAILED_INSUFFICIENT_STORAGE` | 头显剩余空间不足以暂存覆盖安装包，先 `adb uninstall com.wapok.thru3d` 再安装（不影响官方版）。 |
| 头显 `adb logcat` 抓不到 Godot 日志 | Quest 默认缓冲区被 `OVRInput` 刷满。执行 `adb logcat -G 16M`，再按进程过滤：`adb logcat -d --pid=$(adb shell pidof com.wapok.thru3d) -s godot:E`。 |
