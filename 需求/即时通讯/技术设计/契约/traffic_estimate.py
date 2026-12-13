"""估算可见头像整页刷新带来的应用层请求，不代表实测容量。"""
from argparse import ArgumentParser

def estimate(viewers, publishers, interval, window, row_bytes):
    # 基线假设每次上报都实际产生一条通知，所有前台观看者都重新拉取。
    reports = publishers / interval
    naive = reports * viewers
    merged = min(reports, 1 / window) * viewers
    print(f"上报 {reports:.2f} 次/秒；可见用户 {viewers}；每行假定 {row_bytes} 字节")
    for label, qps in [('逐次全量刷新', naive), ('按窗口合并全量刷新', merged)]:
        rows = qps * publishers
        print(f"{label}：约 {qps:.2f} 请求/秒，{rows:.2f} 行/秒，{rows * row_bytes / 1e6:.3f} MB/秒")
    print("仅估算持续变化时的平均值。未计压缩、协议头、重试、缓存、头像文件和突发请求。")

if __name__ == '__main__':
    args = ArgumentParser(description=__doc__)
    for field, default in [('viewers', 1000), ('publishers', 300), ('interval', 15),
                           ('window', 5), ('row-bytes', 200)]:
        args.add_argument('--' + field, default=default, type=int)
    values = vars(args.parse_args())
    if min(values.values()) <= 0:
        args.error("参数必须为正整数")
    estimate(**values)
