# Clock

作者：Ning

锁屏玻璃时钟，支持字重、大小、宽度、高度、圆润程度、五色渐变和自定义单色。总开关默认关闭。默认和自定义单色在数字轮廓（含内孔）绘制抗锯齿亮暗边，并加柔和向下投影，不另加底色。五色渐变不使用这组光影。1.0.3 在浅色和深色模式下仅将白色亮边强度提高 60%、内侧宽度加宽 20%。1.0.4 从锁屏通知列表采集可见卡片与分组控件的位置；折叠和收缩期间维持同一玻璃滤镜与字形图层，不修改通知布局或动画。

- 包标识与偏好域：`com.ning.clock`
- 设置入口：`Clock`
- 运行依赖：Substrate / ElleKit 兼容环境、PreferenceLoader

## 构建

需要 macOS、Xcode iPhoneOS SDK、Python 3 和 dpkg。

```sh
brew install dpkg
python3 tools/check.py
python3 tools/build.py --arch both
```

输出位于 `dist/`：

- arm64：普通无根版，安装路径 `/var/jb/`
- arm64e：RootHide 版，安装路径 `/Library/`

工作流仅支持手动触发；推送源码不会自动构建。

## 检查

```sh
python3 tools/check.py --static-only
python3 tools/test_packaging.py
```

静态模式检查源码、资源、设置接线和打包结构；默认模式另外执行字形光栅回归和双架构语法检查。打包测试在临时目录中运行，不修改设备安装状态。

1.0.4：补登记通知卡片与 collapse／clear 控件，按 presentation 几何避让；同容器换源标签保留玻璃、字形和光影，几何更新不再切换滤镜变体。源码与打包检查不代表四项问题已在设备上验证修复，仍须安装后复测。

1.0.5：避让时保持用户选定的字体轮廓不变，数字、亮暗边和投影共用同一几何变换；新字形的光影准备好后与数字同帧提交。玻璃背景采样与材质参数不变。收起、展开通知时的效果仍需实机复测。
