# 武功山地点范围

`wugongshan.geojson` 用于本地演示地点 `demo-wugongshan` 的大区域展示和线路检索。坐标为 WGS84，经度在前，纬度在后。轮廓包含明月山，按球面估算约 969 平方公里。该数字是当前多边形的面积，不代表法定景区面积。

数据来自 [OpenStreetMap way 651493710](https://www.openstreetmap.org/way/651493710)，通过 [Geofabrik 江西提取包](https://download.geofabrik.de/asia/china/jiangxi.html) 取得。© OpenStreetMap contributors，边界数据按 [ODbL 1.0](https://www.openstreetmap.org/copyright) 提供。提取包名称见 GeoJSON 的 properties.extract。保留了原始闭合线的经纬度和顺序，服务端入库时规范化为 MultiPolygon。

## 更新和核验

- 本地演示库运行 `python manage.py seed_hiking_routes --demo` 时读取该文件。仅首次创建或命中未编辑的初始演示矩形时写入。后续的人工修改、草稿和审核结果不会被覆盖。
- 轮廓覆盖项目石鼓寺往返金顶轨迹全部 1,203 个采样点、发云界和羊狮慕。轨迹包含性只能说明这些点在多边形内，无法证明边界准确。
- 保持 `approximate`。若需要萍乡景区现场判定，应向景区管理机构获取带坐标系和使用授权的规划界线，核对吉安、宜春片区及交界处的内外测试点。通过后台预览对线路归属的影响，经核验后再发布。地质公园和风景名胜区有[不同的总体规划](https://www.forestry.gov.cn/c/www/zrdzgy/580387.jhtml)。
