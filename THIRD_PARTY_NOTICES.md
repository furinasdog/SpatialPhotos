# 依赖、模型与样片

SpatialPhotos 自研代码按 [GPL-3.0-or-later](LICENSE) 分发。随附的第三方项目、模型权重和照片分别保留各自许可及署名。许可证副本位于 [licenses](entry/src/main/resources/rawfile/licenses/)，在应用的「设置 → 关于空间照片 → 查看许可」中也可离线阅读。

## 推理模型

下列模型在设备上推理，转换和校验在开发机完成。转换后的文件散列见 [assets.sha256](assets.sha256)。下文中的模型路径相对于 `entry/src/main/resources/rawfile/model`。

| 用途 | 来源与许可 | 本工程所做的修改 |
| --- | --- | --- |
| 快速景深 | [Depth Anything V2 Small](https://huggingface.co/depth-anything/Depth-Anything-V2-Small)，Lihe Yang 等，Apache-2.0 | 使用 [FeiGeChuanShu 转换的 dptv2_s](https://github.com/FeiGeChuanShu/ncnn-android-depth_anything/tree/b1a5a8cbf3fdf04e632767abcdaa6d71ad51a9b9/app/src/main/assets) 的 ncnn 权重和计算图，命名为 `depth.bin`、`depth.param`。只用 Small。 |
| 高精景深 | [Depth Anything 3 Base](https://huggingface.co/depth-anything/DA3-BASE/tree/f4a6c9b3c95e41c82048423d3493a81ec3fa810e)，ByteDance-Seed 与项目贡献者，Apache-2.0 | 提取单图景深分支，转换成 6 个编码阶段和 1 个解码阶段，半精度权重保存在 `da3/`。位置编码按需计算。 |
| 遮挡补全 | [LaMa](https://github.com/advimman/lama)，Roman Suvorov 等，[baby2008 的 LaMa-Dilated ONNX 导出](https://huggingface.co/baby2008/LaMa-Dilated)，Apache-2.0 | 合并归一化参数，转换为动态尺寸 ncnn 图和半精度权重 `repair.param`、`repair.bin`。只在遮挡区域使用输出。 |
| 风格识别 | [IsACG v2](https://huggingface.co/moyanjdc/IsACG/tree/5830068686803b64053586ee4ca8d39326f41a12)，© 2025 MoYan，[MIT](https://github.com/moyanj/IsACG/blob/main/LICENSE) | 使用官方 v2 ONNX 转换为 ncnn FP32 图和权重 `isacg.*`，许可全文见 [IsACG.txt](entry/src/main/resources/rawfile/licenses/IsACG.txt)。 |
| 二次元超分 | [RealESRGAN_x4plus_anime_6B](https://github.com/xinntao/Real-ESRGAN/blob/master/docs/model_zoo.md)，Xintao Wang 等，BSD-3-Clause | 使用 ncnn 格式的 6 个 RRDB 块、原生四倍模型，命名为 `sr/anime.*`。随附 [Real-ESRGAN-ncnn-vulkan](https://github.com/xinntao/Real-ESRGAN-ncnn-vulkan) 和 realsr-ncnn-vulkan 的 MIT 声明。 |
| 现实超分 | [RealESRGAN_x2plus](https://github.com/xinntao/Real-ESRGAN/releases/tag/v0.2.1)，Xintao Wang 等，BSD-3-Clause | 从 EMA 权重转换 23 个 RRDB 块为 `sr/real.*`。输入按 2×2 像素重排，原生两倍。 |

[Apache-2.0 全文](entry/src/main/resources/rawfile/licenses/Apache-2.0.txt) · [Real-ESRGAN 声明](entry/src/main/resources/rawfile/licenses/Real-ESRGAN.txt) · [Real-ESRGAN-ncnn-vulkan 声明](entry/src/main/resources/rawfile/licenses/Real-ESRGAN-ncnn-vulkan.txt)

## 原生依赖

- [ncnn 20261020](https://github.com/Tencent/ncnn/tree/7e36d25cb153092ba87a60530455c7376fedf452)，Copyright 2017 Tencent，BSD-3-Clause。依赖及例外见 [ncnn.txt](entry/src/main/resources/rawfile/licenses/ncnn.txt)。x86_64 使用上游 OpenHarmony 静态构建，arm64-v8a 用相同版本源码和鸿蒙 NDK 构建，启用 Vulkan、SimpleVK 和 OpenMP。预编译库与头文件必须配套。
- [glslang](https://github.com/KhronosGroup/glslang) 及其 SPIR-V 组件来自上述 ncnn 源码包。编译进 arm64-v8a 版本。各部分的 BSD、MIT 等声明见 [glslang.txt](entry/src/main/resources/rawfile/licenses/glslang.txt)。
- HarmonyOS SDK、DevEco Studio 及系统服务由各自的提供方分发。仓库不携带本机工具链、开发者证书、调试签名文件或设备授权。

## 样片

- **水下仰望**，jarsoca99 的 *michin_acuarium*，原文件 `michin_acuarium_by_jarsoca99.jpg`。
- **山间湖光**，mendhak 的 *Derwentwater*，原文件 `Derwentwater_by_mendhak.jpg`。

以上两张来自 [Ubuntu Wallpapers](https://launchpad.net/ubuntu-wallpapers)，参见 [Ubuntu 壁纸包版权清单](https://changelogs.ubuntu.com/changelogs/pool/main/u/ubuntu-wallpapers/)。缩放、压缩、缩略图、景深与示例画面中的相应照片衍生内容沿用 [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)，[本地全文](entry/src/main/resources/rawfile/licenses/CC-BY-SA-4.0.txt)。

- **悉尼港湾**，来自 [Depth Anything 3 的 SOH/000.png](https://github.com/ByteDance-Seed/Depth-Anything-3/blob/3d835ec1a5802d64a8b8b15f817a1ab54809bfe4/assets/examples/SOH/000.png)，Apache-2.0。调整大小，转换为 JPEG，生成缩略图和景深数据。

用户导入照片的权利归各自权利人所有。仓库与离线资源包仅包含上述示例。
