# 徒步首页性能测试

在 HikingServer/performance 运行。依赖项目的 ../.venv、k6（本轮 2.4.0），数据规模测试另需本机 mysql 和 mysqld。k6 仅读取公开 HTTPS 或本机接口，禁止把登录令牌、设备推送凭证或 OSS 签名写入报告。

## 常用命令

```bash
../.venv/bin/python monitoring/test_guard.py
./run.sh local smoke
./run.sh production smoke
./run.sh production recovery
./run.sh production baseline
bash datasets/mysql.sh > reports/scale.log
grep '^{' reports/scale.log > reports/scale.jsonl
```

只在单独的低峰窗口逐条运行。生产异常后先检查 SSH、健康、换页、服务进程和其他任务，禁止自动重试或继续升压。不要在基准窗口发布、备份、运行 manage.py 或其他负载。生产和独立环境用 SSH 启动只读探针，需 Linux、python3、mysql 本地免交互只读查询、systemd hiking-web 服务。本机 local 仅运行 k6 阈值检查。配置 staging.json 的专用测试域名和 STAGING_SSH 后才能运行高负载档。该服务器必须与生产数据、队列、推送、支付和 OSS 写权限隔离。

| 脚本 | 负载 | 可用环境 |
|---|---|---|
| smoke | 1 VU 共 8 请求 | 全部 |
| recovery | 2 VU 90 秒 | 全部 |
| baseline | 5 VU 5 分钟 | 全部 |
| load | 每 5 分钟线性变化至 10、20、30、0 | staging |
| stress | 每 5 分钟线性变化至 10、30、50、80、100、0 | staging |
| spike | 5 秒升至 100，保持 60 秒，30 秒回落 | staging |
| endurance | 默认 3 VU 2 小时，SAFE_VUS 设置已验证安全容量的 60% | staging |

VU 是有思考时间的闭环虚拟用户。生产每次请求后随机等待 2 至 2.4 秒。每个 VU 前八步依次读取首页地区、附近线路、地图首页、全国汇总、苏州搜索、动态详情、下一页、ETag 复验。后续随机请求权重依次为 1、2、4、2、2、2、1、1。分页和复验需要苏州附近超过 20 条公开线路和匿名 ETag。根据报告确认八组指标都有样本。该流量模型衡量接口，未模拟整个 App 的第三方网络流量。

## 验收与熔断

- 每项检查包含状态码和业务字段。P95 目标为全国及复验 500 ms、搜索 1000 ms、其余 800 ms。总业务错误率低于 1%。阈值不通过时 k6 返回非零码，保留 summary JSON。
- 累计业务错误率达到 5%（12 秒后）或总体 P95 达到 3 秒（15 秒后）触发 k6 停测。HTTP 超时 5 秒，单列 503。
- 约每 2 秒记录可用内存、CPU、I/O 等待、Web RSS、Swap、OOM、MySQL 连接、慢查询。首次 SSH 超时 35 秒，其后心跳超时 8 秒。采集失败、Web PID 改变、OOM、可用内存低于 200 MiB、连接占用达到 85%、CPU 达到 90%、I/O 等待达到 40% 或累计换出超过 8192 页即停测。不会自动重启服务。报告同名前缀 .json 为 k6 汇总、.jsonl 为采样、.stop 为中止原因。
- 网络 P95 与应用日志耗时应按相同时间窗口分开对照。不要用两个分位数相减推算网络耗时。独立容量验证至少重复三轮并记录瓶颈、流量和恢复状态。

## 数据与回归

datasets/mysql.sh 在权限受限的临时目录新建 MySQL，关闭 TCP 和 MySQL X，退出时仅清理本次临时实例。使用 Django testing 设置、真实 ORM、请求客户端及临时 MySQL，按模型创建表。每个规模额外保留 4 条种子线路，10% 起点集中在苏州附近，其余为确定性分布。复制轻量示例版本并改变索引坐标，测试查询规模，不代表完整真实轨迹或相册。每个接口首轮单独记录，之后三次计算中位数，记录慢 SQL 的 EXPLAIN。该测试不含外网、TLS、并发或真实 OSS。

iOS 使用 HikingHomePanelTests、HikingDiscoveryReaderTests 运行测例。连续移动测试调用首页实际的延迟和取消逻辑，磁盘测试使用模拟传输与两个读取器。真机地图帧率与真实手势需另外测量。

## 隔离 HTTP 测试与报告

```bash
bash datasets/mysql.sh --http
../.venv/bin/python reports/summarize.py >reports/summary.md
```

加上 --http 会在 10 万条数据就绪后启动临时回环 WSGI 服务，k6 按 1、5、10、20、30 VU 逐档各执行 8 个请求/人，每步等待 1.5 至 1.9 秒，在首次未达标时退出。只适合短时回归，不是持续吞吐量测试。各批结果写入单独的时间戳目录。首次报告中 round1 为第一轮，reports 根目录 fixture 文件为第二轮。额外的 monitoring/path_check.py 会对生产健康路径做 5 对串行取样，输出为毫秒，tls 指从请求开始至 TLS 完成的累计时间。

[本轮压测报告](reports/REPORT.md) · [原始指标汇总](reports/summary.md)
