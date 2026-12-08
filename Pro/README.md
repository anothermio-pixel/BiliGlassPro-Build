# BiliGlass Pro

适配哔哩哔哩 iOS `9.22.0 / 92200100` 的本地 UI 插件。`BiliGlassPro.dylib` 以 `arm64` 构建，需要可用的 `UIGlassEffect`。目标取自同一版本的本地类表与方法审计。

在支持的 macOS/Xcode 环境中，运行 `bash build-dylib.sh` 生成 `build/BiliGlassPro.dylib`，也可以通过 XcodeGen 的 `project.yml` 生成工程。GitHub Actions 构建插件并测试类局部替换、开关持久化、打包和 Info.plist 回读。

在保存本地 IPA 的电脑上运行以下命令生成未签名的安装包。可选 `--compatibility-output` 会同时生成保留兼容外观设置的对照版。

```text
python package_ipa.py <原始IPA> <BiliGlassPro.dylib> --output bilibili_9.22.0_BiliGlassPro.ipa
```

打包器核对应用版本、主二进制与 Kntr 的哈希，保留原始 IPA。产物需要使用自己的签名方式安装，并保留原 Bundle ID，供版本守卫判断。若此前用独立开关启用了全局设备适配，建议先恢复该工具的原始备份，再单独验证插件。原生底栏开关在下次启动时生效。其他开关更新当前已挂载的底板，并在后续布局时应用。

打开 B站的设置页，点右上的「玻璃设置」管理六个模块。`Documents/BiliGlassPro-status.json` 记录方法是否成功替换、实际是否被调用，以及当前模块开关。真机检查时可分别比较原生底栏、竖版视频坐标、搜索输入、评论主题切换、直播底部控件和私信输入框。
