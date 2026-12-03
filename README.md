# Clock

作者：Ning

锁屏玻璃时钟，支持字重、大小、宽度、高度、圆润程度、五色渐变和自定义单色。总开关默认关闭。默认和自定义单色在数字轮廓（含内孔）绘制抗锯齿亮暗边，并加柔和向下投影，不另加底色。五色渐变不使用这组光影。1.0.3 在浅色和深色模式下仅将白色亮边强度提高 60%、内侧宽度加宽 20%，并让时钟和光影随通知卡片及分组操作按钮连续避让。缩放期间保留已挂载的玻璃材质，停止后再合并刷新，降低单帧闪暗的风险。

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
