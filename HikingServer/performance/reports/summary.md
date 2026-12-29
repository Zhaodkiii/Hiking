# k6 实测汇总

各档按实际发送请求统计。单位为毫秒。阈值失败或停测的样本不能认定为安全容量。

|批次|请求|业务失败|RPS|P50|P95|P99|503|结果|
|---|---:|---:|---:|---:|---:|---:|---:|---|
|[fixture-1](fixture-1.json)|8|0|0.56|20.0|218.4|251.3|0|达标|
|[fixture-10](fixture-10.json)|80|0|5.02|19.2|258.7|272.8|0|达标|
|[fixture-20](fixture-20.json)|160|0|10.14|18.9|314.6|401.8|0|达标|
|[fixture-30](fixture-30.json)|240|0|13.89|13.1|1387.3|1804.6|0|超标|
|[fixture-5](fixture-5.json)|40|0|2.56|15.8|260.2|288.8|0|达标|
|[local-smoke](local-smoke.json)|8|0|0.76|14.8|28.5|30.3|0|达标|
|[production-baseline-20261229-091744](production-baseline-20261229-091744.json)|224|0|1.76|545.2|1536.2|2011.1|0|中止 swap|
|[production-recovery-20261229-092102](production-recovery-20261229-092102.json)|64|0|0.68|560.7|1755.4|2255.5|0|超标|
|[production-smoke-20261229-091657](production-smoke-20261229-091657.json)|8|0|0.33|407.3|1824.4|2097.5|0|超标|
|[production-smoke-20261229-092628](production-smoke-20261229-092628.json)|6|1|0.30|326.2|3992.6|4799.7|0|中止 STOP missing heartbeat|
|[fixture-1](round1/fixture-1.json)|8|0|0.56|11.9|423.4|525.9|0|达标|
|[fixture-10](round1/fixture-10.json)|80|0|4.60|15.8|1219.8|1406.5|0|超标|
|[fixture-5](round1/fixture-5.json)|40|0|2.50|6.9|428.3|474.1|0|达标|

|监控批次|采样次数|峰值 CPU|最低可用 MiB|峰值 MySQL 连接|峰值 I/O 等待|换出页增量|
|---|---:|---:|---:|---:|---:|---:|
|[production-baseline-20261229-091744](production-baseline-20261229-091744.jsonl)|64|71.3%|601|4|16.8%|10241|
|[production-recovery-20261229-092102](production-recovery-20261229-092102.jsonl)|48|31.8%|754|3|1.4%|563|
|[production-smoke-20261229-091657](production-smoke-20261229-091657.jsonl)|15|28.1%|663|3|0.7%|0|
|[production-smoke-20261229-092628](production-smoke-20261229-092628.jsonl)|8|21.3%|777|2|0.7%|0|
|[production-smoke-20261229-092937](production-smoke-20261229-092937.jsonl)|12|28.5%|767|2|0.7%|0|
