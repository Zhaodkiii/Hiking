# 地点详情导览

发布服务前应用迁移 `hiking_routes.0007_destination_guide`。旧地点的导览默认为空对象。公开列表不携带导览，`GET /api/v1/hiking/destinations/{id}/` 返回的 `data.guide` 只含已发布内容，`data.forecast_available` 独立表示服务端是否配置了天气来源且有中心点。

## 编辑与发布

1. 通过 `GET /api/admin/v1/destinations/{id}/` 读取当前地点及草稿。已有草稿时优先以 `draft.guide` 为编辑基础，缺失时使用顶层 `guide`。
2. 向 `PATCH /api/admin/v1/destinations/{id}/draft/` 提交 `expected_revision`（当前 `draft_revision`）及完整的 `guide`。省略 `guide` 保留现有内容，传入 `{}` 清空。创建管理端地点时也可提交导览。普通用户的地点提议不接收导览。
3. 在同一地点下向 `preview/` POST 新的 `draft_revision`，再向 `publish/` POST 预览返回的 `preview_id`、`draft_revision`、`base_revision` 和变更原因 `reason`。沿用原地点编辑和发布权限及区域限制。

以下为示意请求。正式内容应使用已核对的坐标、图片和本地点实际线路 UUID。

```json
{
  "expected_revision": 3,
  "guide": {
    "highest_elevation_m": 1918,
    "photos": ["https://upload.wikimedia.org/wikipedia/commons/b/ba/Wugongshan.jpg"],
    "sights": [{
      "name": "高山草甸",
      "description": "山脊沿线的开阔草坡",
      "lon": 114.16,
      "lat": 27.465,
      "photo_url": "https://upload.wikimedia.org/wikipedia/commons/b/ba/Wugongshan.jpg",
      "route_ids": ["00000000-0000-4000-8000-000000000001"]
    }],
    "services": [{"name": "游客中心", "description": "入口咨询处"}],
    "transport": "车站换乘景区专线。",
    "season": "初夏看绿草，深秋看金色草甸。",
    "best_months": [5, 6, 9, 10, 11],
    "updates": [{"date": "2026-12-12", "title": "示例公告", "body": "仅供开发验收。"}]
  }
}
```

导览中的各项都可省略。景观和服务必须有名称，经纬度同时提供或同时省略。景观关联的线路在公开读取时按本地点的已发布线路重新过滤。公告须有日期及标题，顺序按提交顺序展示，日期不控制定时发布。

图片只接收公开、长期有效的 HTTPS 链接，禁止查询参数、片段及凭证。通过 `HIKING_GUIDE_IMAGE_HOSTS` 配置允许的完整主机名，多个以逗号分隔，默认 `upload.wikimedia.org`。不要加入私有存储域名。演示环境需保留该默认域名。

只在独立演示库运行 `python manage.py seed_hiking_routes --demo --with-guide`。示例线路、点位和文案均不得用于导航。隔离测试使用 `python manage.py test hiking_routes --settings=hiking_server.test_settings`。

## 可选天气预报

默认关闭。仅在符合供应商免费非商业使用条件的环境设置 `HIKING_OPEN_METEO=free`。商业环境可通过密钥管理服务注入 `HIKING_OPEN_METEO` 为 Open-Meteo 客户密钥，使用 customer-api 域名。避免在代理和 HTTP 客户端日志中记录查询参数。配置后重启服务。

`GET /api/v1/hiking/destinations/{id}/forecast/` 根据公开地点中心取当地 7 天预报，不上传用户定位。返回当地日期、最高和最低摄氏温度、WMO 天气代码、当地日出日落时间。成功结果缓存 30 分钟，失败缓存 60 秒。未配置、地点不可见或缺坐标时返回 404，上游异常返回 503，不影响地点详情。客户端展示数据来源和链接。
