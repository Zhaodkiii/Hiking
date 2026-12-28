# 徒步小广场

地点详情里的小窗和全屏共用一套场景。默认看今天起七天的公开行程。横向拖动停在任意位置，双指捏合拉远，点人物或气泡进入特写，点空地或返回箭头回到刚才的位置。特写时横扫可以查看相邻的行程。头像配置入口在「我的 → 徒步形象」。

## 360° 横向全景

广场右上角的全景图标可以选择雪山草甸、杉林溪谷、海岸栈道或湖畔原景。切换时归零，记住上次选择。底部方向按钮显示相对于初始视角的旋转角度，轻点返回起点。它不提供地理罗盘读数。景色是装饰性的虚拟环境，地点地图与行程仍来自真实业务数据。

`PlazaHorizon` 在摄影机前方构造圆柱内壁的可见弧段。首尾重叠 3.6%，用渐变透明度融合后按水平方向重复采样。用户可连续转动多圈，没有垂直天顶或脚下视图。人物使用独立三维网格，按行程数量安排一圈的长度，留出无人的过渡区域。近景沿用当前环境。转向时调整灯光方位和脚下投影，三套新场景使用不同色温。天空、树木和地面上的固定投影已画在环景贴图里。

[Afterlight 技术文章](https://developers.openai.com/blog/building-afterlight-with-astra) 中的固定光与动态阴影分层、边界两侧重复取景是本次参考重点。项目采用轻量级近似，不包含文章的 C++ 路径追踪器、实时水面反射或自由行走。

## 实现与边界

- `build.py` 用 Blender Python 构造角色、衣物、相机、地图、登山杖和可编辑环境草模。生成 `TrailPlaza.blend` 和移动端用的 `TrailPlaza.meshdata`。前者便于查看网格和配件，重新生成会覆盖它。持久修改要同步到脚本。
- 每个顶点在离线阶段沿 21 个候选方向检测遮挡，估算日照、一次反弹和地面暖光。iOS 读取顶点色、法线和索引，使用 SceneKit 的材质、主光、补光和逆光实时渲染。接触阴影和方向阴影用程序绘制的半透明贴片近似。手机端没有逐像素路径追踪。
- 角色和装备是可旋转的三维网格。远岸、地砖和柳树是根据参考图生成的绘景贴图。人物服装预览的湖面高光用 Canvas 绘制。这里支持横向查看和镜头推近，不支持在岸边自由绕行。
- 约伴数据来自 `outings/calendar/?plaza=true`。日期范围最多七天。按行程组织站位，不表示真人实时坐标。客户端只实例化镜头附近至多六组行程，不限制列表总数。网络层仍按日期整批加载。一个队伍最多展示四个代表形象，真实总人数以气泡为准。公开列表没有真实队员名单，演示中的队员特长只来自本地样例。单人仅在允许查看对应主页时展示自定义外观。团队走原计划详情流程，单人通过现有私聊流程邀请。
- 上线要先应用 Django 的 `hiking_routes.0023_plaza_look` 迁移。个人配置使用 `me/plaza-look/`，支持 GET 和 PUT。游客仅在本机保存。地点导航传递已发布的地点中心，核对入口后再使用。

## 本地复现

在仓库根目录运行，使用干净的 Blender Python 环境，Blender 版本 5.2。只需修改模型时重建资源。

```sh
python3.13 -m venv /tmp/plaza-art
/tmp/plaza-art/bin/python -m pip install bpy==5.2.0 numpy
/tmp/plaza-art/bin/python -I HikingApp/scripts/plaza/build.py
```

Xcode 使用 iPhone 18 Pro 模拟器。Debug 启动参数 `-plaza-test -preview` 打开本地地点样例，单独用 `-plaza-test` 打开全景，可追加 `-few`（一队一人）、`-team`、`-solo` 或 `-wardrobe`。示例线路与用户是测试数据，不能用于导航或发出邀请。去掉调试参数后走正常业务接口。

```sh
xcodebuild test -project HikingApp/HikingApp.xcodeproj -scheme ChatPhotoUI \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -only-testing:ChatPhotoUITests/PlazaUITests -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO
cd HikingServer
.venv/bin/python manage.py test hiking_routes.test_profiles hiking_plans.test_outings --settings=hiking_server.settings.testing
```

## 模拟器回归

在 iPhone 18 Pro / iOS 27.2 验证。三套场景分别滑动八次，每次为 0.75 屏宽，检查半圈的 180° 与整圈后的原始坐标，再点入队伍特写。拖动约屏宽的 24% 后，气泡位置和位移的误差应在 18 pt 以内，反拖应回到原位置。点队伍标签查看计划，点单人模型进入邀请特写。拉远后相邻组仍可点击。选择今天可验证空态，返回未来七天应恢复列表。少量行程时单独检查拖动 38% 屏宽后是否还能点中单人。运行截图和录屏保存在仓库根目录的 `运行截图/徒步广场360`。对比去除状态栏和人物的远景带，缩到 80 × 40 后逐字节计算绝对差异的均值。本次三套场景 180° 时分别为 34.44、38.25、44.96，360° 回位后分别为 3.33、3.33、0.79（雪山、杉林、海岸）。测试允许少量手势坐标舍入误差。

## 取舍和参考

- [Afterlight](https://developers.openai.com/showcase/afterlight) 区分离线间接光与随镜头变化的反射。[Abyss](https://developers.openai.com/showcase/abyss) 展示了由环境总览推向局部细节的思路。[Backyard POV](https://github.com/RezAIT00/agent-demos/tree/main/prompts/backyard-pov) 适合参考 Blender 场景分工和离线出片流程。[Codex 论坛的 Blender 与 UE5 环境案例](https://www.reddit.com/r/codex/comments/1ylmcoa/3d_game_environment_created_using_astra_63/) 和 [World Builder](https://www.reddit.com/r/codex/comments/1ytf9dh/for_the_past_7_months_ive_been_working_with_codex/) 是个人经验，不能据此推断全站排名或手机性能。
- [Blender Principled BSDF](https://docs.blender.org/manual/en/5.0/render/shader_nodes/shader/principled.html) 和 [Filament 材质](https://google.github.io/filament/) 区分皮肤、织物与光滑表面的光照。这里用分部件高光和顶点色近似，未实现皮肤体积散射。
- 考察过 [Quaternius 模块角色](https://quaternius.com/packs/ultimatemodularcharacters.html)、[自然场景包](https://quaternius.com/packs/stylizednaturemegakit.html)、[户外背包](https://poly.pizza/m/pVuHdEBRUs) 和 [相机](https://poly.pizza/m/8v2_CZvuyg_)。为保持头身比例和手持位置一致，当前包中使用自制网格，未引入这些第三方模型。
