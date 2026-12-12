# 即时通讯 · 本地源码索引

[返回 18F 客户端设计](../18F-地点详情与消息客户端设计.md)。下表是首读入口。完整索引见 [18F 功能定位表](../18F-地点详情与消息客户端设计.md#features) 与 [逐仓库文件、方法和行号](../18F-地点详情与消息客户端设计.md#sources)，共 44 个 Swift 文件、146 处符号。

| 仓库 | 固定提交 | 源码入口 |
|---|---|---|
| [element-hq/element-x-ios](element-x-ios/) | `2ddef9ad2682` | [RoomScreen.swift](element-x-ios/ElementX/Sources/Screens/RoomScreen/View/RoomScreen.swift) · [RoomScreenViewModel.swift](element-x-ios/ElementX/Sources/Screens/RoomScreen/RoomScreenViewModel.swift) |
| [exyte/Chat](Chat/) | `a1191692b180` | [ChatView.swift](Chat/Sources/ExyteChat/Views/ChatView.swift) |
| [TelegramMessenger/Telegram-iOS](Telegram-iOS/) | `4334a025cfdf` | [ChatListController.swift](Telegram-iOS/submodules/ChatListUI/Sources/ChatListController.swift) · [ChatController.swift](Telegram-iOS/submodules/TelegramUI/Sources/ChatController.swift) · [ChatTextInputPanelNode.swift](Telegram-iOS/submodules/TelegramUI/Components/Chat/ChatTextInputPanelNode/Sources/ChatTextInputPanelNode.swift) |
| [signalapp/Signal-iOS](Signal-iOS/) | `6303e7f2a1b8` | [ConversationViewController.swift](Signal-iOS/Signal/ConversationView/ConversationViewController.swift) · [CVLoader.swift](Signal-iOS/Signal/ConversationView/Loading/CVLoader.swift) · [CVRenderItem.swift](Signal-iOS/Signal/ConversationView/Loading/CVRenderItem.swift) |
| [ekazaev/ChatLayout](ChatLayout/) | `dd4cb5c8f916` | [CollectionViewChatLayout.swift](ChatLayout/ChatLayout/Classes/Core/CollectionViewChatLayout.swift) |
| [MessageKit/MessageKit](MessageKit/) | `7f9741e2d441` | [MessagesViewController.swift](MessageKit/Sources/Controllers/MessagesViewController.swift) |
| [GetStream/stream-chat-swiftui](stream-chat-swiftui/) | `9763c019c4ed` | [MessageListView.swift](stream-chat-swiftui/Sources/StreamChatSwiftUI/ChatMessageList/MessageListView.swift) · [MessageComposerView.swift](stream-chat-swiftui/Sources/StreamChatSwiftUI/ChatComposer/MessageComposerView.swift) |

仓库保留各自的 .git 和 origin，按 18F 的提交浅检出一层。未递归初始化子模块、下载额外 Git LFS 对象或安装构建依赖。仅用于本地阅读，引用或集成时请核对各项目许可证。

第三方工作目录由本目录的 .gitignore 排除，避免把第三方源码提交到 Hiking 主仓库。[版本清单](revisions.txt) 与[恢复脚本](restore.sh)可随文档保存。新设备在本目录运行 `sh restore.sh` 可补齐缺失仓库，不覆盖已有目录。
