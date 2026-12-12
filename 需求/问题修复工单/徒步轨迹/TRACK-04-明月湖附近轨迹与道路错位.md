# TRACK-04 明月湖附近轨迹与道路错位

**首轮已接入，待现场验收 · P0 · 现象已确认，坐标系原因待验证**
2026-12-12 · iOS 徒步记录

[返回总索引](./00-轨迹问题与工单索引.md) · 原清单编号 08、09、10、11、12、13

## 问题说明

对照 Hiking 的 IMG_9700.PNG 和两步路的 IMG_9698.PNG，Hiking 折线穿过明月湖。末段 72 对同秒点位置差中位数约 2.77 米，最大约 14.81 米。原始点接近，仍需核查底图、投影与折线绘制。

### 现有证据能定位到哪一层

Hiking 最后一段从 14:25:56 至 14:36:50，共 155 点。用两份文件中 UTC 时间落在同一秒的点配对，比较的是采样位置，无法直接求出它们相对底图道路的偏差。两张截图视口和缩放不同，不能用截图之间的像素差直接换算米数。参考 GPX 本身也有定位误差。

回看入口 `HikingSavedActivityView` 读取 `segments(for:)`，按 stamp 组织经纬度。回看组件直接把坐标传入 MKPolyline，实时界面有独立的轨迹和参考线绘制路径。WGS84 是当前轨迹存储约定，GCJ‑02 是另一种地理坐标表示。若点相互接近且两条折线在同一底图上共同偏离道路，应继续检查坐标适配和底图。只有少数弯角切过湖面时，优先查点间隔与绘制简化。

采用下方 DreamHua 原始实现作为对照，分别验证坐标声明、底图输入和区域覆盖。区域资源共 9,933 个顶点，需把单点判定正确性与整条轨迹刷新开销分别验收。

## 复现与核查

在同一真机、同一地图区域和相近缩放级别回放末段。用文昌西路转弯处等已知道路控制点，逐一叠加原始点、折线、航点和参考线，记录系统版本、底图和各点偏差方向。

样本为 2026 年 12 月 12 日 13:49 开始的 Hiking 活动（14.06 km）及两步路 `2026-12-12 13 57 58.gpx`。文中时间均为北京时间，GPX 时间按 UTC+8 换算。

## 修复方向

1. 核查 WGS84 从定位、SQLite、OSS 到 MKPolyline 的传递路径。GCJ‑02 与 WGS84 表示同一地点时经纬度可能不同，先验证当前 MapKit 的输入约定和系统处理。
2. 仅在证实底图需要时于渲染边界统一适配一次。排查重复转换、经纬度顺序及缺点直连。存储、距离计算与 GPX 导出保持 WGS84。

### 真机定位实验

1. 选取国展路与文昌西路附近转弯、明月湖东侧直线、终点附近转弯三个易辨认区域。逐点记录时间、来源、定位精度、与邻点的时间差。补充一处已知真实位置的实测点，明确其坐标来源。
2. 在同一 MKMapView 固定中心、比例尺、正北方向和俯仰角。分层开关 Hiking 原始散点、分段线、GPX 散点、航点和参考线。使用不同形状区分数据来源。分别在街道和全程尺度截图。
3. 对齐采集坐标、SQLite 读取值、导出 lat/lon、恢复值、构造折线的输入和地图投影后的屏幕点。检查经纬度顺序及投影往返误差。记录控制点东西、南北方向残差，缺少可信控制点时只能报告相对偏差。
4. 在相同设备重复实时、历史缩略图、全屏回看及“以此为参考开始记录”。验证城市内、境外、不同系统语言和旋转后结果，避免按语言或所在时区决定坐标系。

### 根据实验结果选择改动

| 观察结果 | 处理位置 | 验证方式 |
|---|---|---|
| SQLite 与导出或恢复值不同 | 导出字段映射、解码及数据库绑定 | 与原样本逐点比对 |
| 原始散点贴路，折线跨湖 | 断段处理、抽稀或缓存复用 | 显示全量点和相邻边，定位跨湖的两个时间戳 |
| 同坐标的标注与折线分离 | 检查各图层输入、绘制缓存及重复转换 | 同图上比较投影点与顶点 |
| 全部图层同向偏离已知控制点 | 核实具体底图与 SDK 对输入的要求后再决定适配 | 同地区多处控制点验证，附处理前后误差 |
| 仅旧记录或导入路线偏移 | 核实来源坐标声明及导入逻辑 | 在副本上验证，保留原文件 |

### 实现边界与交付证据

若确需适配，建立明确标注来源和目标的地图显示入口，覆盖实时轨迹、回看、航点、参考路线和相机范围。地图选点回写时走匹配的逆向路径。系统自绘蓝点独立核查，避免重复转换。地理计算和偏航判断始终使用存储坐标。若实验显示直接输入已正确，保留现有输入并修复被证实的具体路径。

回归沿用 [同坐标测试](../../../HikingApp/HikingAppTests/Features/HikingRecordingSessionTests.swift) 中的原始坐标一致性检查，另加屏幕投影对比。提交同尺度前后截图、控制点偏差表和原始文件往返比对结果。

### 统一坐标系类型与使用约定

在 HikingApp 共享地图领域层定义一次。实时地图、历史回看、参考路线、文件导入、地图选点共用该类型。下列枚举保持用户指定的拼写。

```swift
enum CoordinateSystem: String, Codable {
    case wgs84
    case gcj02
}
```

| 环节 | 数据约定 | 必须验证的结果 |
|---|---|---|
| 采集与存储 | Core Location 提供的原始 WGS84 进入会话与 SQLite；海拔、精度、采样时间和段号随原点保存 | 切换底图、查看历史后，原始点和活动摘要逐项不变 |
| 距离与导航 | 去噪、速度、段内距离、偏航、轨迹匹配、海拔横轴统一使用 WGS84 | 同一活动在不同底图上计算结果相同 |
| 标准导出 | GPX、标准轨迹和 OSS 文件均从 WGS84 数据生成 | 导出逻辑不依赖地图初始化或展示缓存 |
| 第三方导入 | 解析器明确声明来源坐标系，保存原始文件或原始点与来源标记，另生成标准化 WGS84 副本 | 明确为 GCJ‑02 的点只逆转一次，原始输入可追溯 |
| 展示 | 按底图实际要求和每个点的地理区域派生显示坐标 | 原始点和展示点分开，历史重绘不会二次偏移 |
| 缓存 | 仅缓存可重新生成的展示结果 | 命中、清空、切换底图、重新加载的结果一致 |

**协议兼容。** 枚举默认编码值是小写 wgs84 和 gcj02。当前 [OSS 导出](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingTrackStore+OSS.swift)、[恢复端](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingTrackStore+SyncRestore.swift) 与 [服务端解析](../../../HikingServer/hiking_records/content.py) 使用大写 `"coordinate_system": "WGS84"`，旧文件可缺省。对外 DTO 保留既有大写映射，单测覆盖编码字节和缺省解码。禁止把枚举 rawValue 直接替换现有协议常量。显式 GCJ‑02 的第三方文件先经导入层标准化，再走正常上传。

### 第三方导入与标准化

1. GPX 按标准约定识别 WGS84，特定供应商明确给出其他坐标时展示来源和差异。无声明的自定义 JSON、CSV 或剪贴板输入，用导入配置或用户明确选择确定。未知、冲突先暂停入库并显示预览，不能根据经纬度范围猜测坐标系。
2. 对每个来源记录格式、来源坐标系、是否已标准化和算法版本。原值只读。WGS84 直接复用，GCJ‑02 对有效覆盖区按逆转换生成 WGS84。来源和区域矛盾时单独标记复核。经度纬度按源格式解码，检查数值有限、经纬度范围与段内顺序，保留时间、精度、海拔及断段。
3. 标准化完成后从 WGS84 重新建立段内索引。导入失败回滚本批，重试从原文件开始。再次打开已导入活动只读取标准化副本。地图选点按该点实际显示坐标系反算再保存。逆转换为近似计算，保留原始值，测量往返误差。

### DreamHua 的区域判断如何接入

旧项目的 `Main/AppDelegate.swift` 启动 `JZLocationConverter.start`，加载 `GCJ02.json`。轨迹段扩展通过首点缓存区域结果，地图中心和图片标注使用 `unknownCheck`。同步函数名中的 gcj02Point 是旧形参名称，原调用传入待判断的坐标。区域数据按 **[纬度, 经度]** 排列，共 9,933 个顶点。下方附原始代码以便逐行复用。

| 底图接收的坐标 | 区域结果 | 用于绘制的值 |
|---|---|---|
| WGS84 | 任意区域 | 直接使用标准点 |
| 区域内要求 GCJ‑02 | isOutOfAreaSync 返回 false | WGS84 正向转换一次 |
| 区域内要求 GCJ‑02 | isOutOfAreaSync 返回 true | 保留 WGS84 |
| 区域尚未加载或加载失败 | 未知 | 暂用 WGS84，标记待刷新，不写入有效缓存 |

旧变量 `isChina` 的布尔含义与字面相反。新调用用 `isOutside` 表示，按实际底图接收的输入坐标选择分支。底图内部已处理偏移时传 WGS84。区域边界代表旧资源定义的适用范围，边缘、岛屿、跨区域轨迹分别验证。以下为 Hiking 的拟接入示例，输入限定为标准化后的原始点。

```swift
func displayCoordinate(
    wgs84: CLLocationCoordinate2D,
    mapInput: CoordinateSystem,
    boundaryReady: Bool
) -> CLLocationCoordinate2D {
    guard mapInput == .gcj02, boundaryReady else { return wgs84 }
    let isOutside = JZAreaManager.default.isOutOfAreaSync(gcj02Point: wgs84)
    guard !isOutside else { return wgs84 }
    return WGS84Convert().wgs84ToGCJ02(wgs84Coordinate: wgs84)
}
```

### 对接位置、资源和缓存细节

- **区域资源**。将 DreamHua 的 `Component/JZLocationConverter/GCJ02.json` 添加到目标 App 的 Copy Bundle Resources。初始化仅执行一次，验证每项两个有效数值、顶点数量和顺序。异步加载成功后发布只读边界快照。原版在 points 未就绪时会返回 true，需单独维护加载状态，避免误判为境外。移植时隔离共享可变状态并去掉逐点打印。
- **跨区域**。旧版首点缓存只适合整段位于同一适用区域的情况。建议先用边界外接矩形快速排除明显在外的点，再对候选使用原多边形算法。对边界附近点逐点判断，避免首点决定全程。切换显示坐标系造成的跳线仅在绘制时切开，保留原始分段。
- **实时与回看**。HikingMapSurface 的现行轨迹增量块和参考线、HikingSavedRouteMap 的多点折线与单点、航点图层、起终点、精度圈中心和相机范围统一取同一显示快照。复用同一 MKMapView 时坐标策略变更需触发覆盖物更新，不能被 fitted 的早退拦截。用户已经移动地图时保留当前镜头。
- **缓存键**。按活动或参考线路 ID、几何版本、段 ID、来源坐标系、底图输入策略、区域资源版本与算法版本区分。相同点数的坐标替换也要更新几何版本。实时录制缓存已封闭块，只对新点和变化的尾块计算。缩放不改变地理转换结果，屏幕箭头布局另行刷新。
- **缓存生命周期**。优先使用有容量限制的内存缓存。后台按段批量转换，回到主线程前校验当前活动与版本，丢弃过期结果。删除、切换账号、轨迹替换、资源更新或内存压力时清理。失败时保留原始录制并允许重建，禁止将缓存用于统计、同步或导出。

### 原代码样例实测与新增验收

本次用 Swift 5 语言模式运行 DreamHua 的原始同步判断、unknownCheck 和 WGS84Convert，直接读取旧项目随附的边界文件。下表采用纬度在前，数值按显示精度取舍。这里验证分支与计算结果，MapKit 真机道路对齐仍需执行上方实验。

| 输入 | 旧函数返回 | unknownCheck 输出 |
|---|---|---|
| 扬州 32.390000, 119.374000 | false | 32.3881059503, 119.3794741902 |
| 东京 35.680000, 139.760000 | true | 35.680000, 139.760000 |

- [ ] 扬州同一点切换两种底图输入策略，分别得到原值和上表转换值。东京在两种策略下均保留原值。
- [ ] 单条轨迹跨区域往返、首点在边界、资源冷启动延迟及缺失都能正确处理，不污染后续缓存。
- [ ] 同一活动重复打开三次，记录转换调用次数、缓存命中与耗时。命中时不重复全量转换。替换同点数轨迹后只显示新坐标。
- [ ] WGS84 与 GCJ‑02 两份来源明确的同一路线分别导入，比较标准化后的控制点误差。未知来源要求明确选择。导出后可按现有服务端协议读取。
- [ ] 对比转换前后的 SQLite 原始点、OSS 导出、段内距离、偏航结果和海拔横轴，确认展示过程中没有写回。

### 09 · 统一坐标系类型与文件协议映射（P0）

**类型约定待落地**。检查导出常量、恢复解码和服务端白名单。分别输入缺省、WGS84、gcj02 和未知值，记录识别和拒绝路径。

1. 在共享领域层只定义一次下方枚举。原始点、导入源、显示副本通过带类型的接口传递。解析器负责来源判定，未知第三方文件先确认，不按地名猜测。
2. Codable 默认值为小写。OSS DTO 显式写大写 WGS84，兼容旧版缺省。显式 GCJ-02 经导入标准化后才能生成标准文件。

### 10 · 隔离原始坐标与地图展示坐标（P0）

**设计风险**。同一路线连续切换两种底图，依次打开回看、选择参考、添加航点、导出文件，逐步核对首末点和里程。

1. 采集、数据库、距离、匹配、偏航、海拔横轴、标准导出均读取 WGS84。保留第三方来源声明与原件，将标准化结果和显示结果放到独立对象。
2. 地图显示根据底图输入要求和区域转换一次，选点回写按实际显示类型逆转。显示缓存只读，不向录制会话覆盖原坐标。

### 11 · 多入口地图绘制缺少统一坐标处理（P1）

**实现分散**。以同一已知控制点检查实时、历史、参考、目的地、线路浏览、计划选点和 GPX 预览。记录每个入口的来源、底图和转换次数。

1. 共用一处按底图和区域生成显示坐标的入口，统一输出折线、标记、相机拟合范围。MapKit 和 SwiftUI Map 的绘制组件各自消费同一显示快照。
2. 先接入实时与回看，再接入路线和选点。底图自绘蓝点独立核对，搜索结果明确来源。入口切换后丢弃旧异步结果。

### 12 · 坐标转换缓存与区域判断性能（P1）

**性能待测**。分别用本次 505 点、1 万点与跨区域样本，记录首次显示、连续缩放、返回详情和追加定位点的转换次数及主线程耗时。

1. 用轨迹 ID、几何版本、段号、源坐标系、底图输入策略、边界资源与算法版本建立内存缓存。先排除明显境外点，保留边界附近的逐点判断。
2. 后台批量处理已封闭的段，实时只计算新点。边界未加载时的临时值不入正式缓存。限制容量，内存压力、切换账号或删除时释放关联项。

### 13 · 地图折线与镜头缓存失效条件不足（P1）

**条件已核实，症状待复现**。构造 A-B-C 与 A-D-C 两条线，保持标识、点数和首末点不变，先后绘制到同一地图。再测试边界资源延迟加载。

1. 将实时分块、参考线和历史覆盖物与几何版本、显示策略版本绑定。追加点复用已完成块，中间点替换只脏化受影响块及相邻共享边。
2. 将 fitted 限于首次镜头定位，覆盖物刷新单独判断。删除旧图层时保留用户航点，异步任务回写前核对活动版本。

## 验收标准

- [ ] **08 · P0** 底图、参考线、实时位置和历史航点逐入口比对，并记录转换次数。
- [ ] **09 · P0** 枚举编码为 wgs84 和 gcj02，正式文件编码为 WGS84。
- [ ] **09 · P0** 旧文件与新文件均可恢复，第三方未知坐标声明有明确提示。
- [ ] **10 · P0** 切换地图十次后坐标、距离和导出点序列不变。
- [ ] **10 · P0** 境内外及跨区域样本航点与折线对齐，重复打开无累积偏移。
- [ ] **11 · P1** 七个入口均保留相同原始点，附同尺度截图与控制点误差。
- [ ] **11 · P1** 计划选点写回再打开后位置一致，实时参考线与航点无二次偏移。
- [ ] **12 · P1** 同一版本重复缩放无全量重新转换，新增一个点只更新变化部分。
- [ ] **12 · P1** 切换底图或更新边界文件后结果重建，旧任务晚到不覆盖新图。
- [ ] **13 · P1** 第二次只显示 A-D-C，切回第一版可恢复，图层数量稳定。
- [ ] **13 · P1** 拖动镜头后更新坐标不抢镜头，切换记录后可重新定位。

- [ ] 明月湖样本在实时、回看和参考路线中与已知道路控制点对齐，附同尺度截图和偏差数据。
- [ ] 同一坐标绘制的航点与折线顶点重合，缩放和旋转后仍重合。
- [ ] 覆盖境内外测试点，导出与恢复前后原始经纬度一致。

## 代码与需求

- [HikingRecordingSession.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Application/HikingRecordingSession.swift)
- [HikingDestinationMap.swift](../../../HikingApp/HikingAppClient/Features/HikingRoutes/Presentation/HikingDestinationMap.swift)
- [HikingRouteBrowseMap.swift](../../../HikingApp/HikingAppClient/Features/HikingRoutes/Presentation/HikingRouteBrowseMap.swift)
- [HikingPlanMeetingPicker.swift](../../../HikingApp/HikingAppClient/Features/HikePlanning/Presentation/PlanEditor/HikingPlanMeetingPicker.swift)
- [content.py](../../../HikingServer/hiking_records/content.py)
- [HikingSavedRouteMap.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Presentation/History/HikingSavedRouteMap.swift)
- [HikingMapSurface.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Presentation/Recording/HikingMapSurface.swift)
- [HikingTrackStore+OSS.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingTrackStore+OSS.swift)
- [08-iOS原生地图定位与隐私](../../08-iOS原生地图定位与隐私.md)

## 附录 · DreamHua 原始源码

以下片段直接提取自同一工作区旧项目，保留原有命名、注释和分支。文件路径相对于 DreamHua/DreamHua。扩展成员需放回相应类型内。边界文件沿用原 JSON 资源。移植同步版本时将下方前两段按顺序拼接，前置 import Foundation 与 import CoreLocation。原项目第 252–309 行的异步查询在这里省略。

### 区域加载与初始化

`Component/JZLocationConverter/JZAreaManager.swift` 第 181–251 行

```swift
// 定义文件错误枚举
public enum JZFileError: Error {
    case FileNotFound       // 文件未找到
    case EmptyData          // 数据为空
    case invalidData        // 数据无效
}

// 定义 JZAreaManager 类
open class JZAreaManager {

    // 用于存储区域边界点的数组
    private(set) var points: Array<Array<Double>>?

    // 创建一个串行队列，用于异步任务
    fileprivate let queue = DispatchQueue(label: "JZ.LocationConverter.AreaManager")

    // 单例模式，提供默认实例
    public static let `default`: JZAreaManager = {
        return JZAreaManager()
    }()

    // 静态方法，启动区域管理器
    public static func start(filePath: String? = Bundle.main.path(forResource: "GCJ02", ofType: "json"),
                             finished: ((_ error: JZFileError?) -> Void)?) {
        // 检查文件路径是否存在
        guard let filePath = filePath else {
            DispatchQueue.main.async {
                if finished != nil {
                    finished!(JZFileError.FileNotFound)
                }
            }
            return
        }
        // 异步读取文件内容
        JZAreaManager.default.queue.async {
            // 尝试读取文件内容为字符串
            guard let jsonString = try? String(contentsOfFile: filePath) else {
                DispatchQueue.main.async {
                    if finished != nil {
                        finished!(JZFileError.EmptyData)
                    }
                }
                return
            }
            // 将字符串转换为数据
            guard let data = jsonString.data(using: .utf8) else {
                DispatchQueue.main.async {
                    if finished != nil {
                        finished!(JZFileError.invalidData)
                    }
                }
                return
            }
            // 尝试解析 JSON 数据
            guard let array = try? JSONSerialization.jsonObject(with: data, options: []) else {
                DispatchQueue.main.async {
                    if finished != nil {
                        finished!(JZFileError.invalidData)
                    }
                }
                return
            }
            // 将解析后的数据存储在 points 属性中
            JZAreaManager.default.points = array as? Array<Array<Double>>
            DispatchQueue.main.async {
                if finished != nil {
                    finished!(nil)
                }
            }
        }
    }
```

### 多边形射线判断

`Component/JZLocationConverter/JZAreaManager.swift` 第 310–361 行

```swift
    public func isOutOfAreaSync(gcj02Point: CLLocationCoordinate2D) -> Bool {

        // 初始化标记为 false
        var flag = false
        // 获取边界点数据
        if JZAreaManager.default.points != nil {
            // 获取边界点数组的长度
            let length = JZAreaManager.default.points!.count
            // 遍历边界点数组
            for idx in 0 ..< length {
                // 获取下一个点的索引，如果当前点是最后一个，则下一个点是第一个
                let nextIdx = (idx + 1) == length ? 0 : idx + 1
                // 获取当前边界点
                let edgePoint = JZAreaManager.default.points![idx]
                // 获取下一个边界点
                let nextPoint = JZAreaManager.default.points![nextIdx]

                // 获取当前边界点的经度和纬度
                let pointX = edgePoint[1]
                let pointY = edgePoint[0]

                // 获取下一个边界点的经度和纬度
                let nextPointX = nextPoint[1]
                let nextPointY = nextPoint[0]

                // 检查当前点是否与任意一个边界点重合
                if (gcj02Point.longitude == pointX && gcj02Point.latitude == pointY) ||
                    (gcj02Point.longitude == nextPointX && gcj02Point.latitude == nextPointY) {
                    flag = true
                }
                // 检查当前点是否在边界线上
                if ((nextPointY < gcj02Point.latitude && pointY >= gcj02Point.latitude) ||
                    (nextPointY >= gcj02Point.latitude && pointY < gcj02Point.latitude)) {
                    // 计算当前点的水平交点
                    let thX = nextPointX + (gcj02Point.latitude - nextPointY) * (pointX - nextPointX) / (pointY - nextPointY)
                    // 如果当前点的经度与水平交点相同，则当前点在边界线上
                    if (thX == gcj02Point.longitude) {
                        flag = true
                        break
                    }
                    // 如果水平交点在当前点的右边，则翻转标记
                    if (thX > gcj02Point.longitude) {
                        flag = !flag
                    }
                }
            }
        }
        // 返回是否在区域外的结果
        print("isOutOfAreaSync： 检查是否中国境内 ??? \(!flag)")
        return !flag
    }
}
```

### 坐标扩展和区域选择

`Component/Extensions/CLLocationCoordinate2D+.swift` 第 40–60 行

```swift
    // MARK: 将 GCJ-02 坐标转换为 WGS-84 坐标
      var GCJ02ToWGS84: CLLocationCoordinate2D {
          let converter = WGS84Convert()
          let adjustedCoordinate = converter.convertGCJ02ToWGS84(gcjCoordinate: self)
          return adjustedCoordinate
      }

      //MARK: 将 WGS-84 坐标转换为 GCJ-02 坐标
      var WGS84ToGCJ02: CLLocationCoordinate2D {
          let converter = WGS84Convert()
          let adjustedCoordinate = converter.wgs84ToGCJ02(wgs84Coordinate: self)
          return  adjustedCoordinate
      }

    //MARK: 检查是否中国境内返回中国GCJ-02  或者 国标 WGS-84
    var unknownCheck: CLLocationCoordinate2D {
        let converter = WGS84Convert()
        let isChina = JZAreaManager.default.isOutOfAreaSync(gcj02Point: self)
        let adjustedCoordinate = isChina ? self : converter.wgs84ToGCJ02(wgs84Coordinate: self)
        return  adjustedCoordinate
    }
```

### 轨迹段首次判断

`View/Map/GpxTracker/Map/Extensions/GPXTrackSegment+MapKit.swift` 第 20–29 行

```swift
    public var overlay: MKPolyline {
        if self.isChina == nil {
            let firstLocation = self.points.first?.coordinate ?? CLLocationCoordinate2D()
            self.isChina = JZAreaManager.default.isOutOfAreaSync(gcj02Point: firstLocation)
        }

        var coords: [CLLocationCoordinate2D] = self.trackPointsToCoordinates(isChina: self.isChina ?? false)
        let pl = MKPolyline(coordinates: &coords, count: coords.count)
        return pl
    }
```

### 逐点生成展示坐标

`View/Map/GpxTracker/Map/Extensions/GPXTrackSegment+MapKit.swift` 第 65–71 行

```swift
    func trackPointsToCoordinates(isChina: Bool = false) -> [CLLocationCoordinate2D] {
        var coords: [CLLocationCoordinate2D] = []
        for point in self.points {
            coords.append(isChina ? point.coordinate : point.coordinate.WGS84ToGCJ02)
        }
        return coords
    }
```

### 正向及逆向变换完整类

`View/Map/Trail/Controllers/Shared/WGS84Convert.swift` 第 1–105 行

```swift
//
//  WGS84Convert.swift
//  MapPathRecord
//
//  Created by 話 on 2024/1/19.
//

import Foundation

import MapKit
import CoreLocation
class WGS84Convert {

    /// 将 GCJ-02 坐标转换为 WGS-84 坐标
    ///
    /// - Parameter gcjCoordinate: 待转换的 GCJ-02 坐标 CLLocationCoordinate2D
    /// - Returns: 转换后的 WGS-84 坐标 CLLocationCoordinate2D
    func convertGCJ02ToWGS84(gcjCoordinate: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let a = 6378245.0
        let ee = 0.00669342162296594323

        // 计算纬度和经度的偏移
        let dLat1 = transformLat1(x: gcjCoordinate.longitude - 105.0, y: gcjCoordinate.latitude - 35.0)
        let dLon1 = transformLon1(x: gcjCoordinate.longitude - 105.0, y: gcjCoordinate.latitude - 35.0)

        // 将纬度转换为弧度
        let radLat = gcjCoordinate.latitude / 180.0 * .pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)

        // 计算纬度和经度的最终偏移量
        let dLat = (dLat1 * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * .pi)
        let dLon = (dLon1 * 180.0) / (a / sqrtMagic * cos(radLat) * .pi)

        // 应用偏移量并返回新的 WGS-84 坐标
        return CLLocationCoordinate2D(latitude: gcjCoordinate.latitude - dLat, longitude: gcjCoordinate.longitude - dLon)
    }

    /// 计算纬度偏移
    func transformLat1(x: Double, y: Double) -> Double {
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(fabs(x))
        ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * .pi) + 40.0 * sin(y / 3.0 * .pi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * .pi) + 320.0 * sin(y * .pi / 30.0)) * 2.0 / 3.0
        return ret
    }

    /// 计算经度偏移
    func transformLon1(x: Double, y: Double) -> Double {
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(fabs(x))
        ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * .pi) + 40.0 * sin(x / 3.0 * .pi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * .pi) + 300.0 * sin(x / 30.0 * .pi)) * 2.0 / 3.0
        return ret
    }



    /// 将 WGS-84 坐标转换为 GCJ-02 坐标
    ///
    /// - Parameter wgs84Coordinate: 待转换的 WGS-84 坐标 CLLocationCoordinate2D
    /// - Returns: 转换后的 GCJ-02 坐标 CLLocationCoordinate2D
    func wgs84ToGCJ02(wgs84Coordinate: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let a = 6378245.0
        let ee = 0.00669342162296594323

        // 坐标转换闭包
        let transform = { (lat: Double, lon: Double) -> CLLocationCoordinate2D in
            var dLat = self.transformLat(x: lon - 105.0, y: lat - 35.0)
            var dLon = self.transformLon(x: lon - 105.0, y: lat - 35.0)
            let radLat = lat / 180.0 * Double.pi
            var magic = sin(radLat)
            magic = 1 - ee * magic * magic
            let sqrtMagic = sqrt(magic)
            dLat = (dLat * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * Double.pi)
            dLon = (dLon * 180.0) / (a / sqrtMagic * cos(radLat) * Double.pi)
            return CLLocationCoordinate2D(latitude: lat + dLat, longitude: lon + dLon)
        }

        // 应用坐标转换并返回新的 GCJ-02 坐标
        return transform(wgs84Coordinate.latitude, wgs84Coordinate.longitude)
    }

    /// 纬度偏移转换
    func transformLat(x: Double, y: Double) -> Double {
        let pi = Double.pi
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(fabs(x))
        ret += (20.0 * sin(6.0 * x * pi) + 20.0 * sin(2.0 * x * pi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * pi) + 40.0 * sin(y / 3.0 * pi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * pi) + 320 * sin(y * pi / 30.0)) * 2.0 / 3.0
        return ret
    }

    /// 经度偏移转换
    func transformLon(x: Double, y: Double) -> Double {
        let pi = Double.pi
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(fabs(x))
        ret += (20.0 * sin(6.0 * x * pi) + 20.0 * sin(2.0 * x * pi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * pi) + 40.0 * sin(x / 3.0 * pi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * pi) + 300.0 * sin(x / 30.0 * pi)) * 2.0 / 3.0
        return ret
    }

}
```
