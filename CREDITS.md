# 素材和第三方内容

## 本项目自己的图

- 示例宠物 `samples/dami-chibi/`、画风示例 `style-examples/`、图标 `icon/`：由图像生成模型绘制，再经本项目的工具处理。示例宠物和画风示例照着作者自己的猫画成，原始照片没有公开。

## 照着第三方照片画的图

`pet-skill/references/examples/` 里的图，由图像生成模型照着下面的照片绘制，再经剪裁、做成动画、加上文字标注。照片均以 [CC BY 2.0](https://creativecommons.org/licenses/by/2.0/) 发布，照片本身没有收进仓库。摄影者和本项目没有关系，也没有为它背书。

| 图里的动物 | 照片 | 作者 |
| --- | --- | --- |
| 长毛白狗 | [Dora the Silken Windhound 1](https://www.flickr.com/photos/7326810@N08/4757665195)、[2](https://www.flickr.com/photos/7326810@N08/4757668857)、[Silken Windhound](https://www.flickr.com/photos/7326810@N08/3465905852) | Jean Ogden Just Chaos Photography |
| 虎斑猫 | [Carlos 1](https://www.flickr.com/photos/barockschloss/7142466787)、[2](https://www.flickr.com/photos/barockschloss/6180200475)、[Indignant Charly](https://www.flickr.com/photos/barockschloss/6180202397) | barockschloss |

## 不在仓库里、安装制作工具时下载的

| 名称 | 用途 | 许可证 |
| --- | --- | --- |
| [rife-ncnn-vulkan](https://github.com/nihui/rife-ncnn-vulkan) 20221029（含 rife-v4.6 模型） | 补中间帧 | 程序为 MIT；模型来自 [RIFE](https://github.com/hzwer/Practical-RIFE)，MIT |
| Pillow、NumPy、SciPy | 图像处理 | 见各自项目 |
| imageio-ffmpeg（附带 ffmpeg 程序） | 导出预览视频 | 见各自项目 |
