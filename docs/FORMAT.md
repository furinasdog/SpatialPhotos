# 空间照片文件格式 v1

`.spatialphoto` 是一个普通 ZIP 容器。当前应用提供导出与分享。接收方可以解压后直接查看 `photo.jpg` 或播放 `preview.mp4`，也可以读取描述文件自行渲染。应用暂未提供此文件的回导入口。

## 目录

所有条目位于根目录，名称为 ASCII，描述文件使用 UTF-8 JSON。导出时调用鸿蒙 zlib 的零压缩级别。真机生成的条目使用 Deflate 方法（8）封装未压缩数据块。兼容读取器应同时支持 Store（0）和 Deflate（8）。读取时应按名称查找，校验 CRC、条目尺寸、重复路径和版本，拒绝绝对路径、父目录跳转和符号链接。按需读取可避免解压不需要的原图。

| 条目 | 说明 |
| --- | --- |
| `manifest.json` | `format` 固定为 `spatialphoto`，`version` 为整数 1 |
| `original.<ext>` | 系统选图返回的文件。格式未知时扩展名为 `img`。旧条目缺少原始文件时用已有 JPEG，并标注 `originalPreserved: false` |
| `photo.jpg` | 已按方向校正的处理图或超分结果。以 `width`、`height` 为准 |
| `depth.bin` | 518 × 518 单通道相对视差，共 268324 字节。行优先、左上为原点、无填充。0 最远，255 最近 |
| `background.jpg` | 补全的底图。尺寸由 `backgroundWidth` 与 `backgroundHeight` 给出，可能小于处理图 |
| `repair.bin` | 可选，仅在高精模式生成了遮挡补全图集时出现 |
| `preview.mp4` | 4 秒 H.264 视差循环短片，24 fps、96 帧，无音轨 |

原图可能保留 EXIF 和位置数据。导出文件未加密，分享前请确认接收方和文件内容。

## 本地校验

使用 Python 3.11 或更高版本，在仓库根目录运行以下命令。工具只读取本地文件，不解压、不联网。

```sh
python tools/verify_photo.py sample.spatialphoto
```

它检查清单和路径、模型字段、视差范围、景深大小、可选补全图集的头部与大小、JPEG 和 MP4 文件标识，以及 ZIP 中每个条目的 CRC。检查通过仅表示文件结构符合 v1 约定，视频解码和图像质量需要另行检查。

## 示例描述文件

以下为一张 2048 × 1536 的高精样片。未启用的模型字段和缺失的可选文件名写为空字符串。

```json
{
  "format": "spatialphoto",
  "version": 1,
  "original": "original.jpg",
  "originalPreserved": true,
  "processed": "photo.jpg",
  "width": 2048,
  "height": 1536,
  "depth": "depth.bin",
  "depthEncoding": "uint8-row-major-near-white",
  "depthWidth": 518,
  "depthHeight": 518,
  "background": "background.jpg",
  "backgroundWidth": 2048,
  "backgroundHeight": 1536,
  "repair": "repair.bin",
  "repairEncoding": "SPR1-RGBA8",
  "preview": "preview.mp4",
  "durationMs": 4000,
  "fps": 24,
  "depthModel": "DA3-Base",
  "repairModel": "LaMa-Dilated",
  "upscaleModel": "",
  "parallax": 0.65,
  "horizontalTravel": 0.06,
  "verticalRatio": 0.76,
  "focalPlane": 0.47,
  "overscan": 0.086,
  "positionX": 0,
  "positionY": 0,
  "fit": "cover"
}
```

`depthModel` 为 `DA2-Small` 或 `DA3-Base`。开启超分时 `upscaleModel` 为 `RealESRGAN-x4plus-anime-6B` 或 `RealESRGAN-x2plus`。保持原比例将处理图按 `cover` 裁切或按 `contain` 完整显示。景深图和补全图集的归一化坐标对应整个处理图。

## 遮挡补全图集

`repair.bin` 共 589832 字节，前 8 字节为固定头部。程序内部将其拼接在景深数组之后，导出时拆成独立文件。

| 字节偏移 | 内容 |
| --- | --- |
| 0–2 | ASCII `SPR` |
| 3 | 二进制版本号 1 |
| 4 | 前景分割阈值，uint8 |
| 5 | 保留，0 |
| 6–7 | 正方形边长，小端 uint16，当前为 384 |
| 8 起 | 384 × 384 RGBA8 行优先，RGB 为非预乘颜色，A 为补全区域的掩膜 |

## 视差

`parallax` 默认取 0 到 1，打开「增加景深」时上限为 2。`positionX` 与 `positionY` 为导出时的相机偏移，各取 −1 到 1。近似重建时将景深值除以 255 得到 `d`，画面短边为 `s`，相机偏移为 `x, y`。

```text
travel = (d - focalPlane) * horizontalTravel * s * parallax
dx = x * travel
dy = y * travel * verticalRatio
zoom = 1 + overscan * parallax
```

渲染时先铺底图，使用深度感知的上采样和遮挡处理，再围绕画面中心施加缩放。精确实现参见 [scene.cpp](../entry/src/main/cpp/scene.cpp) 和 [surface.cpp](../entry/src/main/cpp/surface.cpp)。导出端见 [Archive.ets](../entry/src/main/ets/services/Archive.ets)。
