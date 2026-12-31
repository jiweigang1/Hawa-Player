# Android 目录结构与作用说明

> 整理日期：2026-12-31  
> 适用范围：`android/` 当前工作区。  
> 说明依据：实际目录、`settings.gradle`、各模块 `build.gradle`、Manifest、源码及 `.gitignore`。

## 1. 总体定位

`android/` 不是单一的“`app` + 普通 Android 应用”工程，而是由以下部分组成：

1. **根 Gradle 构建**：构建播放器插件、浏览器引擎和按需启用的测试 APK。
2. **独立 `pico-window` 构建**：单独构建并发布 PICO OS 6 空间窗口 AAR。
3. **Godot 宿主补充源码**：`host/` 中的 Java 文件由构建工具注入 Godot Android 宿主模板。
4. **本地构建产物与缓存**：`.gradle/`、`.cxx/`、`build/` 等，不应作为源码维护。

当前 `android/settings.gradle` 没有包含 `app` 模块，当前工作区也不存在 `android/app/`。正式播放器 APK 由 Godot 导出及打包流程集成这些 AAR、宿主补充源码和原生组件。

### 1.1 目录总览

```text
android/
├── settings.gradle                 # 根构建的插件仓库、依赖仓库和模块开关
├── build.gradle                    # 根构建公共 Android/Kotlin 插件声明
├── gradle.properties               # AndroidX、Gradle 并行/缓存、JVM 等构建参数
├── gradlew / gradlew.bat           # Unix / Windows Gradle Wrapper 入口
├── gradle/
│   └── wrapper/                    # Wrapper 程序、版本与校验配置
├── host/                           # 注入 Godot 宿主的补充 Java 源码，非独立模块
├── player-plugin/                  # 播放器主 Android Library（AAR）
├── web-browser/                    # GeckoView 浏览器 Android Library（AAR）
├── pico-window/                    # 独立构建的 PICO 空间窗口 AAR
├── uri-fixture/                    # 可选 URI/DocumentsProvider 测试 APK
├── web-login-fixture/              # 可选 WebView 登录回归测试 APK
├── web-gecko-fixture/              # 可选 x86_64 Gecko 模拟器诊断 APK
├── .gradle/                        # 本地 Gradle 项目缓存，不提交
└── build/                          # 根任务报告及重定向的构建产物，不提交
```

各模块自己的 `build/`，以及 `player-plugin/.cxx/`，会在构建时出现，详见第 8 节。

## 2. 两套 Gradle 构建及模块关系

### 2.1 根构建：`android/`

根构建名为 `VRPassthroughPlayerAndroid`，默认包含：

| 模块 | 类型 | 作用 |
|---|---|---|
| `:player-plugin` | `com.android.library` | 播放器 Godot 插件、Android 功能桥接、资源与原生构建配置 |
| `:web-browser` | `com.android.library` | GeckoView 浏览器内核封装、网页媒体识别与浏览器资源 |

`player-plugin` 通过 `implementation project(':web-browser')` 依赖 `web-browser`。因此浏览器 AAR 可以单独编译和测试，但最终会随播放器插件进入 Godot 导出产物。

以下测试模块只有传入对应 Gradle 属性时才加入构建：

| 模块 | 启用参数 | 类型 |
|---|---|---|
| `:uri-fixture` | `-PincludeUriFixture=true` | 测试 APK |
| `:web-login-fixture` | `-PincludeWebLoginFixture=true` | 测试 APK |
| `:web-gecko-fixture` | `-PincludeWebGeckoFixture=true` | 测试 APK |

这些 Fixture 不是正式播放器的依赖，也不是正常发布目标。

### 2.2 独立构建：`android/pico-window/`

`pico-window/` 有自己的 `settings.gradle` 和 `build.gradle`，没有被根 `settings.gradle` `include`。它本身就是一个 Android Library 根工程，而不是根构建的子模块。

构建脚本通过 `maven-publish` 发布：

```text
org.vrpassthroughplayer:pico-window:1
```

`tools/Build-Player.ps1` 使用根目录的 Gradle Wrapper，通过 `-p android/pico-window` 单独构建它，并发布到工作区 `build/pico-window-maven`。PICO 的 Godot 导出配置再引用这个 Maven 构件；Quest 和通用 OpenXR 不依赖它。

## 3. 根目录公共文件与目录

| 路径 | 具体作用 | 维护注意 |
|---|---|---|
| `settings.gradle` | 固定 Android/Kotlin 插件版本，集中声明 Google、Maven Central、PICO、Mozilla 仓库，并控制正式模块和 Fixture 模块是否参与构建 | 新增根构建模块时在此登记；不要把 `pico-window` 当作普通子模块重复加入 |
| `build.gradle` | 声明根构建需要的 Android Application、Android Library、Kotlin 插件，使用 `apply false` 供模块应用 | 不承载具体播放器业务配置 |
| `gradle.properties` | 启用 AndroidX、Gradle Daemon、并行构建、构建缓存、Kotlin 增量编译，并设置 Gradle JVM 参数 | 属于共享构建配置，应提交 |
| `gradlew`、`gradlew.bat` | 使用项目指定 Gradle 版本的命令行入口 | Windows 构建通常使用 `gradlew.bat` |
| `gradle/wrapper/` | 保存 Wrapper JAR、Gradle 发行版 URL 与 SHA-256 校验值 | **应提交、应保留**，不要与 `.gradle/` 缓存混淆 |
| `host/` | 保存需要进入 Godot Android 宿主包的补充类 | 不是 Gradle 模块，没有自己的 `build.gradle` |

### 3.1 `host/`

| 文件 | 作用 |
|---|---|
| `GodotLaunchIntentGuard.java` | 在 `GodotActivity` 处理启动参数前清理外部 Intent 中的启动控制 Extra，降低外部路由篡改引擎启动参数的风险 |
| `YvrOpenXR.java` | 识别 YVR / Play For Dream 设备，从已安装且签名校验由系统保障的 APK 中释放随包 OpenXR Loader，预加载 SDK，并向引擎传递 Loader 选择；失败时回退系统 Loader |

相关工具：`tools/environment/prepare_android_host.py` 负责准备宿主，`tools/Test-AndroidHostGuard.py` 提供对应测试。

## 4. `player-plugin/`：播放器主插件

这是播放器最主要的 Android 源码目录，提供 Godot Android Plugin V2 入口、Activity/Service、媒体与存储能力、窗口与网页协同、语音功能、调试探针、模型资源和原生库集成。

### 4.1 目录树

```text
player-plugin/
├── build.gradle
├── consumer-rules.pro
└── src/
    ├── main/
    │   ├── AndroidManifest.xml
    │   ├── java/org/vrpassthroughplayer/plugin/
    │   ├── assets/
    │   │   ├── depth-mnn/
    │   │   ├── rvm-mnn/
    │   │   ├── rvm/
    │   │   └── web-video/
    │   ├── res/
    │   │   ├── drawable/
    │   │   ├── drawable-nodpi/
    │   │   ├── values/
    │   │   └── values-zh/
    │   └── jniLibs/arm64-v8a/       # 当前存在；本地准备、Git 忽略
    ├── debug/
    │   ├── AndroidManifest.xml
    │   └── java/org/vrpassthroughplayer/plugin/
    └── test/
        └── java/org/vrpassthroughplayer/plugin/
```

### 4.2 模块级文件

| 路径 | 具体作用 |
|---|---|
| `build.gradle` | 配置 Android Library、Java 17、ARM64、NDK/CMake；校验 ncnn、MNN、Godot AAR 路径；声明 Media3、OkHttp、SMB、日语读音、字幕编码等依赖；依赖 `:web-browser`；准备模型、许可证、网页视频运行时和照片扫描资源；生成过滤后的依赖 JAR |
| `consumer-rules.pro` | 随 AAR 传递给最终应用的混淆/保留规则，保证插件及 Native 回调需要的声明在 Release 压缩时正确处理 |

原生构建入口不在 `android/` 内，而是 `player-plugin/build.gradle` 指向的 `native/rvm/CMakeLists.txt`。Godot AAR、PICO 部分库等使用 `compileOnly`，避免在插件 AAR 中重复打包最终宿主已经提供的运行时。

### 4.3 `src/main/`：正式共享实现

| 路径 | 具体作用 |
|---|---|
| `AndroidManifest.xml` | 声明存储、网络、麦克风、前台服务等权限与硬件特性；声明外部播放 Activity、重启 Activity、语音克隆和 AirPlay Service；通过 `org.godotengine.plugin.v2.QuestPlayer` 元数据注册 `QuestPlayerPlugin` |
| `java/org/vrpassthroughplayer/plugin/` | 正式 Kotlin/Java 实现。当前主要采用单包加功能类名前缀组织，而不是再按业务拆成深层子包；覆盖 Godot 桥接、播放、窗口、存储、网页、语音、USB 等能力 |
| `assets/depth-mnn/` | MNN 深度模型、对应 Manifest 与许可证；覆盖照片、视频、CPU/兼容路径及全景深度模型。构建脚本会按当前运行策略排除退役或改为下载的模型 |
| `assets/rvm-mnn/` | RVM 抠像/人像分割的 MNN 模型、模型清单和许可证；包含普通及 Lite 版本 |
| `assets/rvm/` | RVM 资源清单与许可证；本地可另放参考/诊断数据，但正常构建默认排除大体积参考载荷 |
| `assets/web-video/` | 网页视频提取运行入口 `extract.py`；与构建阶段校验并加入的固定版本 `yt-dlp.zip` 配合，凭据通过标准输入传递，避免写入命令行或磁盘 |
| `res/drawable/` | 窗口返回、播放/暂停、快进快退、目录、网络、字幕等矢量图标 |
| `res/drawable-nodpi/` | 不随密度缩放的启动横幅 `thru3d_launcher_banner.png`，供横向 Android/Quest Launcher 使用 |
| `res/values/` | 默认语言的外部播放相关文本资源 |
| `res/values-zh/` | 上述文本的中文资源 |
| `jniLibs/arm64-v8a/` | 本地准备的 ARM64 预编译依赖，包括 FFmpeg 的 `libav*`/`libsw*`、`libmpv.so`、`libmoonshine.so` |

注意：`src/main/jniLibs/` 被 `.gitignore` 明确忽略。它不是普通编译缓存，清理后需要通过项目环境准备流程恢复，不能假设执行 Gradle 就会重新生成全部 `.so`。

### 4.4 `src/debug/`：仅 Debug 源码集

| 路径 | 具体作用 |
|---|---|
| `debug/AndroidManifest.xml` | 只在 Debug 构建时合并的组件与调试声明 |
| `debug/java/org/vrpassthroughplayer/plugin/` | 调试诊断实现，例如网页视频诊断、听记网络探针、RVM 独立探针、SMB 加密探针、OpenList 云盘探针等 |

这里与 `src/main/` 的区别是**参与构建的变体不同**，不是“主源码的备用副本”。Release 不应依赖这里的类。

### 4.5 `src/test/`

`test/java/org/vrpassthroughplayer/plugin/` 保存本地 JVM 单元测试，覆盖播放器策略、数据解析、窗口、网络、网页视频、照片/深度、语音等逻辑。它不等同于 `androidTest/`，通常不需要真机或模拟器即可运行。

## 5. `web-browser/`：独立浏览器 AAR

该模块封装 GeckoView 浏览器、网页媒体识别、站点适配、书签与登录能力。`player-plugin` 依赖此模块，但原生播放构建与浏览器代码在模块层面保持分离。

### 5.1 目录树

```text
web-browser/
├── build.gradle
├── consumer-rules.pro
├── quest-gecko-size.gradle
└── src/
    ├── main/
    │   ├── AndroidManifest.xml
    │   ├── java/org/vrpassthroughplayer/plugin/
    │   └── assets/
    │       ├── bookmark-remote/
    │       ├── thunder-login/
    │       └── web-browser/
    ├── standard/
    │   └── java/org/vrpassthroughplayer/plugin/
    └── test/
        ├── java/org/vrpassthroughplayer/plugin/
        ├── js/
        └── resources/
```

### 5.2 模块级文件与正式源码

| 路径 | 具体作用 |
|---|---|
| `build.gradle` | 配置 Android Library、ARM64 GeckoView 依赖和 Java 17；构建前校验 GeckoView 与 `third_party/geckoview/runtime.json` 固定版本、大小和 SHA-256 一致；将 `src/standard/java` 加入主源码集 |
| `consumer-rules.pro` | 浏览器 AAR 的消费者混淆规则 |
| `quest-gecko-size.gradle` | Quest Gecko 自适应播放尺寸相关的可选 ASM 字节码插桩脚本，由 `tools/environment/Prepare-WebBrowserToolchain.ps1` 读取和装配；不是网页源码目录 |
| `main/AndroidManifest.xml` | 声明网络、唤醒锁、Wi-Fi 和前台服务权限，以及 Bilibili 尺寸初始化 Provider、书签前台 Service 等组件 |
| `main/java/org/vrpassthroughplayer/plugin/` | GeckoSession/GeckoView 封装、导航、键盘、Cookie/登录、下载、Surface、窗口布局、网页媒体与站点适配等 Kotlin/Java 实现 |

### 5.3 `src/main/assets/`

| 路径 | 具体作用 |
|---|---|
| `bookmark-remote/` | 远程书签页面的 HTML、CSS 和 JavaScript |
| `thunder-login/` | 迅雷登录相关 WebExtension 清单与脚本 |
| `web-browser/` | 正式浏览器 WebExtension：后台协调、网络观察、媒体发现、弹幕、桌面视频处理，以及 Bilibili、抖音、爱奇艺、腾讯、优酷、Niconico 等站点适配脚本 |

这些脚本会进入 AAR/Android Assets，不是 `src/test/js` 的测试文件。

### 5.4 `src/standard/`

`standard/java/` 当前保存 `BrowserExperiment.kt`，为普通 APK 固定正式扩展资源路径、Gecko 桌面模式及空实验钩子。

虽然目录名叫 `standard`，但它**不是独立模块，也不是由 Product Flavor 自动识别的变体目录**。`web-browser/build.gradle` 通过：

```groovy
sourceSets {
    main.java.srcDir 'src/standard/java'
}
```

把它加入 `main`，因此这些源码参与该模块的普通构建。

### 5.5 `src/test/`

| 路径 | 具体作用 |
|---|---|
| `test/java/` | 浏览器 Kotlin/Java 本地 JVM 单元测试 |
| `test/js/` | 针对 Assets 中网页脚本的 Node.js `.cjs` 测试，以及测试辅助脚本 |
| `test/resources/` | JVM/脚本测试使用的 JSON 等固定输入数据 |

## 6. `pico-window/`：PICO 空间窗口库

```text
pico-window/
├── settings.gradle
├── build.gradle
└── src/main/
    ├── AndroidManifest.xml
    └── java/org/vrpassthroughplayer/window/
        └── SpacePicture.kt
```

| 路径 | 具体作用 |
|---|---|
| `settings.gradle` | 定义独立的 `pico-window` 根工程及 PICO、Google、Maven Central 仓库 |
| `build.gradle` | 配置 Compose、PICO Spatial 依赖、Release 单变体发布和 Maven Publication；排除由 PICO 系统自行提供的部分 Compose 依赖，避免重复打包 |
| `src/main/AndroidManifest.xml` | 空间窗口库 Manifest 声明，最终随 AAR 合并到 PICO 应用 |
| `SpacePicture.kt` | 实现 `SpaceWindow` 提前创建 PICO 窗口容器、生命周期/SavedState 适配，以及 `SpacePicture` 空间画面、Surface 回调、窗口尺寸适配和 Mono/SBS/上下立体布局 |

该模块将构建目录重定向到 `picoWindowMaven` 指定的位置，因此不要默认在 `android/pico-window/build/` 寻找最终产物；项目构建脚本使用的是工作区 `build/pico-window-maven/`。

## 7. 三个 Fixture 测试模块

### 7.1 `uri-fixture/`

```text
uri-fixture/
├── build.gradle
└── src/main/
    ├── AndroidManifest.xml
    └── java/org/vrpassthroughplayer/urifixture/
```

- 构建独立 UID 的测试 APK，用于验证播放器处理外部 URI 的行为。
- `FixtureDocumentsProvider` 提供测试文档，`FixtureCommandReceiver` 接收受权限保护的测试控制命令。
- `build.gradle` 把 Assets 源目录指向 `app/godot/media`，复用测试媒体；不是把媒体复制进正式播放器源码目录。
- 版本名明确标记为 `0.1-test-only`。

### 7.2 `web-login-fixture/`

```text
web-login-fixture/
├── build.gradle
└── src/main/
    ├── AndroidManifest.xml
    ├── assets/login.html
    └── java/org/vrpassthroughplayer/webfixture/
```

- 构建不依赖 XR/原生播放库的本地 WebView 登录回归 APK。
- `login.html` 提供测试页面，`WebLoginFixtureActivity.kt` 提供测试宿主。
- 构建时把正式插件中的 `WebLoginViewport.kt`、`RayKeyboardWebView.kt`、`RayKeyboardImeGate.kt` 复制到本模块 `build/sharedViewport/` 后参与编译，以复用正式视口与键盘逻辑。
- `build/sharedViewport/` 是生成源码目录，不应直接编辑。

### 7.3 `web-gecko-fixture/`

```text
web-gecko-fixture/
├── build.gradle
└── src/
    ├── main/
    │   ├── AndroidManifest.xml
    │   └── java/org/vrpassthroughplayer/plugin/
    └── test/java/org/vrpassthroughplayer/plugin/
```

- 用于本地模拟器 Gecko 诊断，不作为真机验收或正式分发 APK。
- ABI 为 `x86_64`，使用经过版本和哈希校验的 GeckoView 模拟器构件。
- `FixtureMediaBinding`、`FixtureMemoryBridge`、`GeckoFixtureActivity` 提供诊断宿主和媒体绑定。
- 构建时复制正式 `web-browser` 的部分 Kotlin 源码与 WebExtension Assets，并可按互斥开关加入芒果、爱奇艺、咪咕的隔离观察逻辑。
- 构建目录被重定向到 `android/build/web-gecko-fixture/`；其中 `shared/java/` 和 `shared/assets/` 是生成副本，维护时应修改正式来源文件。

## 8. 本地生成目录与依赖目录

| 路径 | 产生方式与内容 | 是否提交 | 清理/维护原则 |
|---|---|---|---|
| `.gradle/` | 当前 Gradle 版本的项目级配置缓存、执行历史、文件哈希和锁文件 | 否 | Gradle 完全停止后可清理；会重新生成，下次构建需要重建状态 |
| `build/`（根目录） | 根任务报告，以及被重定向到这里的构建产物；也是 Gecko Fixture 配置使用的输出位置 | 否 | 属于可再生构建输出，不要编辑其中文件 |
| `<module>/build/` | 各模块的 AAR/APK、Intermediates、生成源码、合并 Assets、测试报告等 | 否 | 优先使用 Gradle clean 或项目构建脚本清理；不要把它当源码目录 |
| `player-plugin/build/playerAssets/` | 构建脚本汇总正式 Assets、第三方许可证、模型和网页视频运行时后的暂存目录 | 否 | 修改原始 Assets 或暂存规则，不直接改暂存副本 |
| `player-plugin/.cxx/` | CMake/Ninja 的原生构建中间文件、ABI/变体目录和构建日志 | 否 | 原生构建停止后可重建；清理后下一次 CMake 配置和编译开销较大 |
| `player-plugin/src/main/jniLibs/` | 环境准备流程放置的预编译 ARM64 `.so` | 否 | **不是纯缓存**；删除前必须确认能够恢复，不能用“Gradle 会生成”推断 |
| `local.properties` | Android 工具通常写入 SDK 等本机绝对路径 | 否 | 当前工作区不存在；若由工具生成，应保持本机化，不提交 |
| `.kotlin/` | Kotlin 工具可能生成的本地状态 | 否 | 当前工作区不存在；不要作为源码维护 |

### 8.1 不应混为一谈的目录

- `gradle/wrapper/`：**项目构建工具的一部分，需要提交**。
- `.gradle/`：**本机缓存，不需要提交**。
- `build/`：**构建输出，不直接修改**。
- `src/main/assets/`：**正式资源来源**；其中部分模型文件通过 `.gitignore` 例外规则纳入版本管理，不能一概视为可删除模型缓存。
- `src/main/jniLibs/`：**本地准备的二进制依赖**，与 `build/`、`.cxx/` 的性质不同。

## 9. 常见修改应放在哪里

| 修改目标 | 首选位置 |
|---|---|
| 正式播放器 Android/Godot 桥接、Activity、Service、媒体、窗口、存储或语音功能 | `player-plugin/src/main/` |
| 仅 Debug 使用的诊断组件或探针 | `player-plugin/src/debug/` |
| 播放器 JVM 单元测试 | `player-plugin/src/test/java/` |
| Gecko 浏览器、网页登录、导航、Surface、网页媒体能力 | `web-browser/src/main/` |
| 正式 WebExtension 或站点适配脚本 | `web-browser/src/main/assets/web-browser/` |
| 浏览器 JVM 测试或网页脚本测试 | `web-browser/src/test/java/`、`web-browser/src/test/js/` |
| PICO OS 6 空间窗口画面 | `pico-window/src/main/`，并通过独立构建发布 |
| Godot 宿主启动防护、YVR/Play For Dream OpenXR 预加载 | `host/`，同时维护对应准备脚本与测试 |
| 外部 URI、WebView 登录、模拟器 Gecko 专项诊断 | 对应 `*-fixture/`，不要塞进正式模块 |
| 新根构建模块或 Fixture 开关 | `android/settings.gradle` |

## 10. 主要依据位置

- 根模块与 Fixture 开关：`android/settings.gradle:29`
- `player-plugin` 对 `web-browser` 的依赖：`android/player-plugin/build.gradle:228`
- `player-plugin` 主源码集、Assets 暂存及原生构建：`android/player-plugin/build.gradle:120`
- `web-browser` 加入 `src/standard/java`：`android/web-browser/build.gradle:22`
- Gecko Fixture 构建目录与暂存源码：`android/web-gecko-fixture/build.gradle:5`
- PICO 独立发布及构建目录：`android/pico-window/build.gradle:9`
- PICO 独立构建调用：`tools/Build-Player.ps1:344`
- 生成目录与本地依赖忽略规则：`.gitignore:5`、`.gitignore:48`
