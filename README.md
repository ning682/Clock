# SBXClockStandalone
原版 SystemBox 1.5-8 锁屏玻璃时钟二进制拆分版，维护 Ning，原作者 wkk。

仅含原时钟前端、backboardd 后端及原设置控制器（入口直达 Clock）。不含 SystemBox.dylib、不含 Dock 引擎。
保留字重/倍率/宽高/圆润、五色渐变、自定义单色与原版玻璃渲染。默认关闭，安装后在设置中启用。

## 重要边界
- 这是二进制拆包工程，不是已还原的全量源代码；原设置程序内部仍包含其他控制器，但入口及资源仅开放时钟页。
- 沿用原偏好域 com.wkk.systembox 和 SystemBoxPrefs 路径，必须与完整 SystemBox、com.wkk.clockglass 二选一安装。
- 仅 RootHide 64e 包；未把原版 libroothide 依赖伪装为普通 rootless。
- 前端保留原版 UIKit 注入范围。原引擎包含共享玻璃宿主逻辑，未声称已删除所有非时钟代码。旧 SBX 偏好可能仍被读取。
- 未真机验证、未承诺与原完整 SBX 完全行为等价或无耗电问题。不会自动注销/重启。

## 重现打包
python3 tools/package.py

原版 Mach-O 保持字节不变，未重新编译或签名。安装环境是否接受原签名以设备为准。
