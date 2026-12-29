# Google 登录依赖

HikingApp.xcodeproj 通过 XCLocalSwiftPackageReference 引用 GoogleSignIn-iOS。其余七个包使用同级目录的相对路径。请保留目录名，避免同时在 Xcode 添加同名远程包。

源码取自 Xcode 本地 SwiftPM 工作副本，[版本清单](GoogleSignIn-versions.json) 记录每个上游仓库、版本号与提交号。各包保留原始 LICENSE 及隐私清单。GoogleSignIn 的两个清单移除了上游测试目标和仅供测试的 OCMock，GTMAppAuth、app-check 和 GoogleSignIn 的外部依赖改为本地路径。升级时请同步核对依赖版本及这些清单。

在 HikingApp 下检查本地解析结果，八项均应显示 @ local。

```sh
xcodebuild -resolvePackageDependencies -project HikingApp.xcodeproj -scheme HikingApp \
  -clonedSourcePackagesDirPath "$(mktemp -d)" -disablePackageRepositoryCache -skipPackageUpdates
```
