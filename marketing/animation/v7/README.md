# V7 · 一步，一张照片

四条短片是动作测试。真实拍屏与宣传动画分开保存。角色使用客户端 Plaza 的二进制网格，动作由独立 OpenGL 着色器控制，不修改 App。场景取自 Vista0 和 Vista2，地图取自历史简中路线原图。夕阳图来自场景素材，仅演示打卡转场，不证明该地点实景。地图路径按截图像素采样，未校准为 GPS 坐标。

| 文件 | 画面 | 检查重点 |
| --- | --- | --- |
| A | 四人从山景深处走近，起步相位各异 | 四种装备轮廓分开，观察登山杖与地面接触 |
| B | 侧面匀速跟拍 | 橙线随当前位置绘制，保留作基线 |
| B2 | 近景跟拍再拉远 | 双脚交替固定在路线坐标，重心下沉，步声随同一组落脚事件变化 |
| C | 举相机，2.53 秒快门，4.30 秒照片落点 | 保留按快门前的静止和落点后的阅读时间 |

根目录运行 `bash marketing/animation/render.sh v7`，输出到此目录下的 output。需要 macOS、Python 3.12、OpenGL、FFmpeg 和 ffprobe。默认重新生成同名实验输出，正式留版应先复制到单独的版本目录。comparison.mp4 左侧 B，右侧 B2，声音取右侧。review.jpg 是 A、B、C 分镜。

## 参考方法与下一步

- [Never Breaks Stride](https://github.com/RezAIT00/agent-demos/blob/main/prompts/never-breaks-stride/generations/opus-5.6-claude-code-team/NOTES.md) 在画风变化时保留动作节奏。B2 的 stride.py 共用一组时间，后续从山景转地图应延续同一只脚的支撑相位。
- [Titan Mech Walk](https://github.com/RezAIT00/agent-demos/blob/main/prompts/titan-mech/generations/gpt-6.2-astra-codex/NOTES.md) 先确定地面接触，再求关节位置。B2 已固定二维落脚目标，腿部仍是网格加权变形。下一轮用髋、膝、踝两段逆向运动学处理坡度，分别检查脚跟与脚尖。
- [Tiny War](https://github.com/RezAIT00/agent-demos/blob/main/prompts/tiny-war/generations/opus-5.6-gpt-6.3-astra-team/NOTES.md) 用两种尺度交代同一件事。剪辑时保留快门时的地点，把相机里的照片缩到同一地点，再拉远显示同行者。先校验地点和照片绑定，再制作双语版本。

## 旧工程

在根目录运行 `bash marketing/animation/render.sh V5 zh test` 或 `bash marketing/animation/render.sh V6 en test` 验证分镜。去掉 test 可完整渲染。运行目录独立存放在 .local/jobs，依赖共享的 assets 和 macOS 系统字体。V1–V4 原稿仅用于归档查阅。不要在原目录直接运行历史的一次性修改脚本。
