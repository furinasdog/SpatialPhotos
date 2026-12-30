# 构建、离线资源与测试

仓库的根目录就是 HarmonyOS 工程。构建常规版本只需仓库、配套的[离线资源包](https://github.com/furinasdog/SpatialPhotos/releases/tag/assets-v1)和本机工具链，无需安装机器学习训练环境。打包完成后，手机不需要访问 GitHub。

## 可复现的工程配置

本工程使用 Stage 模型、ArkTS、C++17、CMake 与 Hvigor。已在 Windows、DevEco Studio 26.0 及 SDK 26.0.1 环境构建。推荐使用 IDE 终端提供的 Node.js、JBR、ohpm、Hvigor、CMake、Ninja 和 hdc。

在一个**新克隆**的目录中操作。下方为 PowerShell 示例，假设 ZIP 放在项目上一级目录。校验值以[项目首页](../README.md#构建)为准。解压前请先核对。

```powershell
Get-FileHash ../SpatialPhotos-offline-assets-v1.zip -Algorithm SHA256
python -c "import zipfile; z = zipfile.ZipFile('../SpatialPhotos-offline-assets-v1.zip'); z.extractall(members=[p for p in z.namelist() if p.startswith('entry/')])"
python tools/verify_assets.py
Copy-Item build-profile.example.json5 build-profile.json5
ohpm install
hvigorw --no-daemon --mode module -p product=default -p module=entry@default -p buildMode=debug assembleHap
```

- 只合并压缩包的 `entry/` 目录。保留根目录的新版第三方声明。校验脚本分别读取原版 `assets.sha256` 和随源码提供的 `classifier.sha256`。
- 解压后应存在 `entry/src/main/resources/rawfile/model/da3/decoder.bin` 与 `entry/src/main/cpp/third_party/ncnn/arm64-v8a/lib/libncnn.a`。重复一层目录通常会导致资源校验失败。
- 根配置示例不含签名。构建结果为 `entry/build/default/outputs/default/entry-default-unsigned.hap`。本地调试请在 DevEco Studio 中选择自己的设备和签名，必要时改为自己注册的包名。不要提交含密钥或证书路径的配置。
- `entry/oh-package.json5` 的本地类型包指向 `src/main/cpp/types/libspatial`。若 Windows 提示 `SymLink Dir Failed`，请在允许创建本地符号链接的环境中重新执行 `ohpm install`。
- 工程仅引用本地原生模块。离线资源包按路径包含 11 个模型权重文件、4 个静态库和许可及校验文件。12 个计算图、IsACG v2 权重、头文件和 3 组样片纳入 Git。计算图与模型按字节匹配，请保留仓库的行尾设置。
- 资源版本与应用构建对应。更新模型时同步检查 `bridge.cpp`、`da3.cpp`、`superres.h`、`repair.h` 等处的字节数、输入输出名称与参数布局，刷新清单后重新构建 HAP。

## 检查安装包

构建后，可以直接在项目根目录验证 HAP。此检查只读取文件，无需手机、调试签名或解压。适用于签名包和未签名包。

```sh
python tools/verify_assets.py --hap entry/build/default/outputs/default/entry-default-unsigned.hap
```

校验器对照清单逐一读取安装包里的模型、计算图和样片，核对 8 个许可文件，检查两个架构的原生库、竖屏入口以及陀螺仪和振动权限声明。签名及设备调试授权仍需通过 SDK 的签名工具或设备安装来验证。

## 自动测试

在仓库根目录执行。Node.js 测试使用 24.x 的 TypeScript 转换支持。原生单元测试使用本机 C++17 工具链，与鸿蒙交叉编译相互独立。

```sh
node --experimental-transform-types --test tests/*.test.mjs
python -m unittest discover -s tests -p "test_*.py"
cmake -S tests/native -B build/tests -DCMAKE_BUILD_TYPE=Release
cmake --build build/tests --config Release
ctest --test-dir build/tests -C Release --output-on-failure
```

默认测试覆盖相机惯性、手势打断、滑动决策、批量与超分规则、进度、导出元数据、场景合成及推理回退。传入主机版 ncnn 的 CMake 配置目录后，可增加超分、IsACG v2 和 LaMa 涂抹修补推理测试并构建景深验证工具。下例中的 `/opt/ncnn` 为示意安装位置，需替换为对应桌面系统和架构的 ncnn 路径。

```sh
cmake -S tests/native -B build/models -DCMAKE_BUILD_TYPE=Release -Dncnn_DIR=/opt/ncnn/lib/cmake/ncnn
cmake --build build/models --config Release
ctest --test-dir build/models -C Release --output-on-failure
python tools/prepare_examples.py build/models/depth_test build/generated --work build/frames
```

`prepare_examples.py` 需要 Pillow。它从内置 JPEG 重建缩略图和 518 × 518 景深，输出到指定目录。多配置生成器的可执行文件通常放在 `Release` 子目录下。不同 CPU 指令集和图像编码器可能导致细微差别。

## 上游模型和转换

许可、上游版本、转换来源和修改见[第三方声明](../THIRD_PARTY_NOTICES.md)。以下是需要独立复查模型时的可选步骤。脚本使用本地文件，校验固定的上游 SHA-256，无自动下载行为。

| 输入 | 工具和依赖 | 产物 |
| --- | --- | --- |
| Depth Anything V2 Small 的 `dptv2_s` | 现成 ncnn 权重和图 | `depth.param`、`depth.bin` |
| DA3 Base 的 `model.safetensors` | `convert_da3.py`，NumPy | `da3/encoder0…5` 与 `da3/decoder` |
| LaMa-Dilated 的 `model.onnx` 和 `model.data` | `convert_inpaint.py`，NumPy、ONNX | `repair.param`、`repair.bin` |
| IsACG v2 | pnnx 20261020，FP32 | `isacg.param`、`isacg.bin` |
| RealESRGAN x4plus anime 6B | 现成 ncnn 权重和图 | `sr/anime.param`、`sr/anime.bin` |
| RealESRGAN x2plus 的 EMA 权重 | `convert_sr.py`，PyTorch | `sr/real.param`、`sr/real.bin` |

```sh
python tools/convert_da3.py inputs/model.safetensors build/converted/da3
python tools/convert_inpaint.py inputs/lama build/converted
python tools/convert_sr.py inputs/RealESRGAN_x2plus.pth build/converted/sr
```

使用 `depth_test` 的 `--probe` 参数可以保存 DA3 的中间结果。以下命令基于前面生成的样片像素文件，使用仓库中的计算图与配套离线包。对比需要 NumPy 与 PyTorch。

```sh
build/models/depth_test entry/src/main/resources/rawfile/model/depth.param entry/src/main/resources/rawfile/model/depth.bin build/frames/ray.rgba 1280 960 build/frames/base --probe
python tools/verify_da3.py inputs/model.safetensors build/frames/base
build/models/superres_test entry/src/main/resources/rawfile/model/sr build/frames/test
python tools/verify_sr.py inputs/RealESRGAN_x2plus.pth build/frames/test2.rgba
```

### 复查 IsACG v2

[上游 ONNX](https://huggingface.co/moyanjdc/IsACG/tree/5830068686803b64053586ee4ca8d39326f41a12) 文件名为 `IsACG_v2_97.53%.onnx`，SHA-256 为 `3f8d188a2aba726b826d46ab6e99e08c47de9a3abe4b5820771a912ef714f25b`。本地副本命名为 `v2.onnx`，使用 pnnx 20261020 转换。

```sh
pnnx v2.onnx "inputshape=[1,3,512,512]" fp16=0
```

将 `v2.ncnn.param` 和 `v2.ncnn.bin` 分别对应到 `isacg.param` 和 `isacg.bin`。输入为缩放至 512 × 512 的 RGB，按上游均值与标准差归一化。输出为非二次元、二次元两个 logits。对两项计算 softmax，保留未取整的概率做阈值判断。原生测试对照同一合成输入的 ONNX 输出，前端测试覆盖阈值、取消重选、异常回退与混合批次。不同解码和缩放实现可能影响靠近阈值的照片。

## 重建 ncnn

版本为 [20261020](https://github.com/Tencent/ncnn/releases/tag/20261020)。x86_64 取上游 OpenHarmony 构建的头文件与 CPU 静态库。arm64-v8a 使用包含 glslang 源码的 [ncnn 1.0.20261020 源码包](https://pypi.org/project/ncnn/1.0.20261020/#files)。使用鸿蒙 NDK 的 CMake、Ninja 和工具链。示例中 `$native` 指向 SDK 的 `openharmony/native` 目录，`$src` 指向解压后的 ncnn 源码目录。

```powershell
$cmake = "$native/build-tools/cmake/bin/cmake.exe"
$ninja = "$native/build-tools/cmake/bin/ninja.exe"
& $cmake -S $src -B build/ncnn -G Ninja `
  "-DCMAKE_MAKE_PROGRAM=$ninja" "-DCMAKE_TOOLCHAIN_FILE=$native/build/cmake/ohos.toolchain.cmake" `
  -DOHOS_ARCH=arm64-v8a -DOHOS_STL=c++_shared -DOHOS_PLATFORM=OHOS -DCMAKE_BUILD_TYPE=Release `
  "-DCMAKE_INSTALL_PREFIX=$PWD/build/sdk/arm64-v8a" -DNCNN_SHARED_LIB=OFF -DNCNN_VULKAN=ON `
  -DNCNN_SIMPLEVK=ON -DNCNN_OPENMP=ON -DNCNN_BUILD_TESTS=OFF -DNCNN_BUILD_TOOLS=OFF `
  -DNCNN_BUILD_EXAMPLES=OFF -DNCNN_BUILD_BENCHMARK=OFF -DNCNN_PYTHON=OFF -DNCNN_ARM82=ON `
  -DNCNN_BUILD_MINIMAL=OFF -DNCNN_INSTALL_SDK=ON -DNCNN_RUNTIME_CPU=ON -DNCNN_VERSION=20261020
& $cmake --build build/ncnn --parallel --target install
```

将安装目录的 `include/ncnn` 与 `lib/libncnn.a`、`lib/libglslang.a`、`lib/libSPIRV.a` 配套使用，路径布局见 [CMakeLists.txt](../entry/src/main/cpp/CMakeLists.txt)。静态库文件的散列可能随工具链变化。发布包所用原始压缩文件的 SHA-256 如下。

| 上游输入 | SHA-256 |
| --- | --- |
| ncnn 1.0.20261020 源码包 | `ad8cdd63e9755cfa8e23b9b6d9ce46156077d80298a89e7c3ba325ffccfca200` |
| ncnn 20261020 OpenHarmony 构建包 | `e69e804f6161e15be07cbc1087b4486b671cc89319250883abbb4430e70ddad4` |

## 真机验收建议

1. 断开网络，冷启动查看内置样片。核对亮色和暗色下系统栏背景及按钮安全间距。
2. 在生成页多次短拖、反向、按住回弹中的照片，确认只提交一次。对不同分辨率的混合批次观察询问范围、超分结果、短时切后台和停止处理。
3. 在预览中来回切换原图和感应，检查回正与填充边缘。设备和驱动决定可执行的模型，请查看最近实际使用的后端。
4. 检查系统分享面板、动态照片保存控件与文件选择器。发布前请在自有测试设备上确认授权后的图库写入及接收方兼容性。
