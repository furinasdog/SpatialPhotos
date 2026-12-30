# SpatialPhotos · 空间照片

在 HarmonyOS 上，把一张普通照片做成可随手机倾斜的空间照片。打开就是照片墙，内置三张可以直接体验的样片。

**完全离线。** 所有模型随安装包分发和更新，首次启动无需下载，不需要账号。应用只声明陀螺仪和振动权限，未申请 `INTERNET`。所有 AI 计算都在设备上完成，应用不会上传照片。

<p align="center">
  <img src="docs/images/wall.png" width="23%" alt="内置样片组成的照片墙">
  <img src="docs/images/style.png" width="23%" alt="滑动选择二次元或现实超分">
  <img src="docs/images/ripple.png" width="23%" alt="处理过程中起伏的水波">
  <img src="docs/images/dots.png" width="23%" alt="点阵效果和批量进度">
</p>

以上为内置样片的应用截图。摄影作品署名与衍生内容许可见[第三方声明](THIRD_PARTY_NOTICES.md#样片)。

## 从照片墙开始

- 轻点底部「添加照片」选择单张，旁边的小按钮可一次选择最多 50 张。长按照片可预览、分享、保存、重新处理或移除。
- 选图后向左滑动卡片进入快速模式，向右进入高精模式。轻点对应选项也可以确认。拖动时可以反向、松手回弹，再次按住可以接管动效。
- 照片短边小于屏幕像素宽度时，再次左滑跳过超分，右滑开启。批量导入时整批只选一次是否超分，只有符合条件的照片会先超分再生成景深。
- 「自动识别图片风格」默认开启。IsACG v2 逐张判断二次元和非二次元，显示类别与置信度。低于 85% 或识别失败时，左滑选二次元，右滑选现实。同批中待定的照片统一手选一次，已识别的照片各自保留匹配结果。关闭自动识别后整批手选一次。
- 照片墙右上角的魔棒打开「小工具箱」。涂抹需要移除的区域，可调笔刷、撤销和清空。修补会按原尺寸合成整张图片。独立超分也可改选风格。结果通过系统确认另存为 JPEG，不加入照片墙。
- 设置可关闭界面动效，也可启用「增加景深」，把视差上限从 100% 提到 200%。大幅倾斜时边缘有可能失真。
- 设置中「总是询问是否超分」默认关闭。「超分大小限制」默认开启，按模型原生倍率放大，长边最多 4096 像素，保持原比例。关闭后按原生倍率输出，超过内存或位图容量时跳过该张并提示。
- 默认使用水波处理动效，可切换为点阵。完成时用大波纹揭开新图，超分结果会停留几秒。超分按分块计数，DA3 按阶段计数，无法取得内部进度时显示估计值。
- 可随时停止，已完成的照片会保留。切到后台后申请[短时任务](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/js-apis-resourceschedule-backgroundtaskmanager/)，系统不再允许执行时会暂停，回到前台继续。系统回收应用后，可从照片墙重新处理已暂存的未完成项。
- 处理结束后回到照片墙。轻点照片，倾斜手机或直接拖动，点「回正」重设中心。可以在原图与感应模式之间切换。界面固定竖屏，跟随系统亮暗模式。

## 保存和分享

| 方式 | 结果 |
| --- | --- |
| 保存 | 当前视差画面、超分后的图片、4 秒循环 MP4、动态照片或空间照片文件 |
| 普通分享 | 将原图和 MP4 一起交给 [Share Kit](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/share-system-share/) 系统面板 |
| 动态照片 | 通过 [Media Library Kit](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/photoaccesshelper-movingphoto/) 和系统保存控件将静态图与视频存为同一条图库资源，可继续分享 |
| 空间照片 | 导出包含原图、处理图、景深、补全背景、预览视频和视差参数的 [`.spatialphoto` v1 文件](docs/FORMAT.md) |
| 用作壁纸 | 在应用中取景并保存，打开系统图库后由用户设为壁纸。[系统壁纸接口](https://developer.huawei.com/consumer/en/doc/harmonyos-references/js-apis-wallpaper/)限制普通应用直接修改壁纸。桌面使用静态图，实时感应在应用内可用 |

分享由用户主动发起，接收应用及其支持的格式取决于设备。原图可能带有定位等 EXIF 信息。早期版本中没有保留原图的条目使用已保存的照片。导出缓存会在超过 24 小时后的下一次启动时清理。移出照片墙只删除应用内的副本。

## 离线推理

| 任务 | 模型 | 执行路径 |
| --- | --- | --- |
| 快速景深 | Depth Anything V2 Small | ncnn Vulkan 或 CPU |
| 高精景深 | Depth Anything 3 Base 单图分支 | 尝试用 NNRt 在 NPU 上执行注意力，其余由 CPU 计算。失败后尝试 ncnn Vulkan 或 CPU |
| 遮挡区补全 | LaMa-Dilated | 按遮挡掩膜运行，ncnn Vulkan 或 CPU |
| 风格识别 | IsACG v2 | ncnn CPU，按置信度选择超分倍率 |
| 二次元超分 | RealESRGAN x4plus Anime 6B | 4×，NNRt NPU → ncnn Vulkan → CPU |
| 现实超分 | RealESRGAN x2plus | 2×，NNRt NPU → ncnn Vulkan → CPU |

在「设置 → 神经网络处理器」中选择自动、NPU、Vulkan 或 CPU。手选加速器时，不支持的任务回退 CPU。Vulkan 与界面共用 GPU，启用前会提示卡顿风险。加速能力按模型和设备判定。编译、执行或数值校验失败会回退，同一进程内跳过已失败的模型与后端组合。在「设置 → 本机处理」可区分检测到的硬件和最近实际使用的后端。

在 Kirin 8000 / Mali-G610 测试机上，NNRt 拒绝了所测模型的编译，重型 Vulkan 推理会占用图形队列。自动模式避开该 GPU，使用 ncnn CPU 路径。尚无已验证的 NPU 加速耗时或功耗数据。

## 构建

使用 DevEco Studio 26.0、HarmonyOS SDK 26.0.1 及配套 NDK。工程声明的最低兼容版本为 5.0.0 (API 12)。包含 `arm64-v8a` 与 `x86_64` 两个 ABI，Vulkan 加速库随 arm64 版本提供。声明的兼容版本不代表全部系统版本都已完成真机验证。

1. 克隆仓库，将根目录的 `build-profile.example.json5` 复制为 `build-profile.json5`。已有本地签名配置时请保留原文件。
2. 下载匹配的[离线资源包 v1](https://github.com/furinasdog/SpatialPhotos/releases/download/assets-v1/SpatialPhotos-offline-assets-v1.zip)，核对下方 SHA-256 后将压缩包内的 `entry/` 合并到项目的 `entry/`，保留源码根目录中的新版第三方声明。此步骤面向构建者，安装后的应用不联网。GitHub 自动生成的源码压缩包不含大型权重和原生静态库。
3. 运行 `python tools/verify_assets.py` 校验 37 个文件（其中 IsACG v2 的两个文件随源码提供）。使用 Python 3.11 或更新版本，仅依赖标准库。
4. 在 DevEco Studio 打开仓库根目录并同步工程。可直接构建无签名 HAP。真机运行时请在 **Project Structure → Signing Configs** 配置自己的签名。公开仓库不含签名材料。

资源包 `SpatialPhotos-offline-assets-v1.zip` 的 SHA-256 为

```text
dc9df0c24706c3e85443740921a34cef1d6658e09a445fd75b10aa28f510e70d
```

使用 DevEco Studio 终端也可执行以下命令。测试使用 Node.js 24。

```sh
ohpm install
node --experimental-transform-types --test tests/*.test.mjs
hvigorw --no-daemon --mode module -p product=default -p module=entry@default -p buildMode=debug assembleHap
```

HAP 输出到 `entry/build/default/outputs/default/`。可以运行 `python tools/verify_assets.py --hap <HAP 路径>` 检查包内离线文件、权限和竖屏配置。详见[构建、模型转换与测试说明](docs/BUILD.md)。

## 代码和许可

- [ArkUI 页面与交互](entry/src/main/ets/) · [原生推理、渲染和视频编码](entry/src/main/cpp/) · [验证工具](tools/) · [测试](tests/)
- 自研代码依照 [GNU General Public License v3.0 或更新版本](LICENSE) 发布，SPDX 标识为 `GPL-3.0-or-later`。
- 第三方模型、依赖、样片及其衍生内容分别保留原许可与署名。详见[第三方声明](THIRD_PARTY_NOTICES.md)。应用内也可通过「设置 → 关于空间照片 → 查看许可」离线阅读。
