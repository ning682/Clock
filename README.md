# SBXClockStandalone — 独立源码还原工程

维护：Ning；原实现作者：wkk。

本仓库 main 已从 1.0.0 的二进制拆包工程替换为 **Objective-C++ / Metal 源码还原工程**。不使用、不下载、不链接原 SystemBox、ClockGlass 或原设置程序的预编译可执行文件。此前的 1.0.0 deb 是二进制拆包，不是此源码的构建产物，请勿混淆。

## 源码与资源
- `src/FTClockIntegration.mm`：系统时间宿主、通知/封面障碍物、布局、偏好刷新接线。
- `src/FTClockState.mm`：原时间显隐、字形及玻璃/颜色层、避让、恢复。
- `src/FTClockOriginalFont/Glyph/Rainbow.mm`：可变字体、CoreText 字形轮廓和五色渐变/单色。
- `src/FTClockBackdrop.mm`：CABackdropLayer 与自定义滤镜前端。
- `src/FTClockMask.mm`：跨进程字形掩模发布；后端读取同一个独立文件。
- `backboard/FTClockResolver/Register/Render.mm`：QuartzCore 私有符号解析、受保护的 hook 安装、Metal 渲染。
- `backboard/FTClockGlassOriginal.metal` 与 `FTClockGlassSource.inc`：从原版提取的同一份 18,619 字节 Metal 源码，校验两者完全一致。
- `prefs/`：独立设置控制器、颜色选择器和滑杆；不是复制原设置二进制。滑杆 UI 是适配实现，不声称逐像素还原。
- `resources/FTClockOriginal-SFAdaptiveSoftNumeric.ttf`：原版解压字体资源，不是插件可执行文件；构建时放到前端 dylib 同目录。
- `tools/build.py`：Xcode 原生编译、Apple ad-hoc 签名、双架构打包。
- `tools/verify.py`：反读生成 deb，核对布局、Mach-O subtype、签名块、入口和字体。
- `evidence/`：原版短反汇编、资源偏移、时钟与非时钟分支范围说明。

## 独立范围
偏好域 `com.ning.sbxclockstandalone`，滤镜/Darwin 协议 `com.ning.sbxclockstandalone.glass.*`，共享文件 `sbxclock-*`。仅注册 Default 与 Clock 原表第 16 项；无 Dock/桌面/控制中心功能安装器。恢复出的共享渲染参考分支仍保留，但不向系统注册为可用宿主。

设置包含：总开关、五色自定义渐变、自定义单色（与渐变互斥）、字重、放大倍率、宽度、高度、圆润和通知中心文字隐藏。默认总开关关闭。

## 从源码重建
需要 macOS + Xcode iPhoneOS SDK 与 Python 3；运行时依赖 jailbreak 的 Substrate/ElleKit 兼容 hook 环境及 PreferenceLoader，而非 SBX。

```sh
python3 tools/check.py
python3 tools/build.py --arch both
```

生成普通 rootless arm64（`var/jb/`）和 RootHide arm64e（`Library/`）。arm64e 必须由 Apple 工具链生成真实 `0x80000002` ABI，不改头冒充。构建脚本对三个产物执行 Apple `codesign --verify --strict`，再核对打包后的每个产物。工作流仅 `workflow_dispatch`，推送源码不会构建。

## 真实性与当前状态
这是逆向重建源码，不是原作者发布的原始工程。目前通过本机 iPhoneOS SDK 下 14 个翻译单元 × arm64/arm64e 的语法检查及字体/Metal 哈希检查；**本次源码尚未完成 Xcode 链接、设备安装或与原版实机 A/B，因此不能宣称完整行为等价、稳定或低耗电**。

CoverSheet 可选回调只在非时钟整屏分支使用；时钟分支在此之前已返回字形掩模，不依赖它。QuartzCore 私有结构布局、系统版本符号匹配、PAC 调用和真机运行仍需要对应系统验证。发现缺口应继续依据证据补全，不得用成功占位或二进制替换冒充实现。

未获额外授权时不安装、不注入、不自动注销/重启，不发布软件源。为避免双份锁屏时间 hook，包保守声明与完整 SystemBox 和原 ClockGlass 冲突。
