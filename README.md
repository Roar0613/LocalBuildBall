# 悬浮出装 · LocalBuildBall（iPad + 巨魔）

基于 **`lixuqiang888/IOSFullScreenOverlayWindow-TrollStore`** 的全局悬浮场景骨架改造，把「王者荣耀实时出装助手」的显式规则引擎接到 iOS 悬浮球上。产物为**单个 IPA**，拖入巨魔商店注入即可安装。

## 悬浮球交互（按需求实现）

| 操作 | 行为 |
| --- | --- |
| 轻点悬浮球 | 展开菜单：**「抓取当前帧」** / **「退出」** |
| 点「抓取当前帧」 | 立刻抓当前屏幕帧 → 上传服务器 → **自动识别我方英雄、敌方英雄、我方/敌方装备** → 出装与保命秒换建议，无需任何手动输入 |
| 点「退出」 | 结束本 App 进程并隐藏悬浮球 |
| 长按悬浮球 1 秒 | 隐藏悬浮球与菜单（不干扰游戏） |
| 隐藏后在屏幕正中心三连击 | 通过全局 HID 监听唤回悬浮球（不拦截任何触摸） |
| 拖动悬浮球 | 调整位置并持久化 |

球与菜单以外的区域触摸 100% 穿透到王者；主 App 页面可设置服务器地址并手动唤回。

## 全局悬浮窗机制（沿用参考项目）

`FBSystemShellInitialize()` → `FBSceneManager createSceneWithDefinition:initialParameters:` → `UIRootWindowScenePresentationBinder`，配合 `Info.plist` 的 `BSServiceDomains: com.apple.frontboard` 与 `entitlements.plist` 的 `platform-application` + `com.apple.private.security.no-sandbox` + HID/IOKit/FrontBoard 私有权限。全局悬浮球不依赖注入 SpringBoard，因此无需越狱或半越狱。

## 抓帧通道（三级回退）

`FrameGrabber` 依次尝试，任一成功即上传 JPEG：

1. `silent-private`：`_SBMainScreenScreenshotProvider captureScreenshot`（静默、无闪屏，视 iOS 版本可能不可用）
2. `iosurface`：`[UIWindow createScreenIOSurface]` + `UICreateCGImageFromIOSurface`（部分系统返回白板，已做方差检测剔除）
3. `hid-screenshot-photokit`（保底）：用 `IOHIDEvent` 注入系统截屏组合键，监听截屏生成后从相册读取最新 `photoScreenshot`，上传后**立即删除该临时截图**

所有路径都经过 8×8 灰度方差检测拒绝空白帧。抓帧通道与失败原因会显示在结果卡片上，便于真机排查。

## 服务端（Docker 一键部署，适配宝塔）

整个仓库自带后端源码、132 英雄头像、108 装备图标与索引，镜像内全离线，无需再下载数据。

**宝塔面板部署**：
1. 宝塔 → Docker → -compose/容器编排，或 SSH 登录服务器执行：
   ```bash
   git clone https://github.com/Roar0613/LocalBuildBall.git
   cd LocalBuildBall
   docker compose up -d --build
   ```
2. 宝塔「安全」放行 TCP **8000** 端口（如套反代/域名可映射到 80/443）
3. 验证：`curl http://<服务器IP>:8000/docs` 返回 200
4. iPad 打开 App 一次，在设置页把服务器地址改成 `http://<服务器IP>:8000`，返回桌面后悬浮球常驻

本地无 Docker 时也可直接跑：
```bash
pip install -r server/requirements.txt
cd server && python -m uvicorn app.main:app --host 0.0.0.0 --port 8000 --app-dir backend
```

新接口 `POST /api/frames/full-analyze` 接收 raw JPEG body，返回：

- `ally_heroes` / `enemy_heroes`：16×16 灰度模板匹配 132 英雄头像，按屏幕水平/垂直分离自动分敌我
- `ally_items` / `enemy_items`：16×16 灰度模板匹配 108 件官方装备图标，按空间距离归属队伍
- `recommendation`：复用既有显式规则引擎（威胁聚合 → 优先需求 → 装备覆盖 → 金币/格子/唯一组/次数约束），附官方装备文本证据与保命秒换
- `disclosure`：识别假设与边界声明

## 拿到 IPA（无需 Mac）

1. 把 `LocalBuildBall/` 整个目录（**含 `.github` 隐藏目录**）推到自己的公开 GitHub 仓库
2. Actions → `Build LocalBuildBall IPA`（约 3–5 分钟；`macos-latest` 上 `xcodebuild` + `brew install ldid` 伪签名）
3. 下载构件 `LocalBuildBall.ipa` → 拖入巨魔商店注入

本地 Mac 则直接 `./build-ipa.sh`。

## 边界与真值（不夸大）

- **隐私边界已按需求变更**：原项目只上传 5 个 16×16 灰度网格、原始帧不离开手机；本 iOS 分支按你的要求上传整帧到你指定的服务器，并保留原 `/api/frames/analyze` 不变。
- **人工确认已按需求跳过**：本分支是「自动识别 + 自动出装」，与原项目「识别结果必须人工确认」的红线不同；规则引擎本身仍是显式、可解释、带证据的，未引入黑箱模型。
- **推荐只对敌不对己**：识别出的我方英雄仅作展示，不进入决策；未新增我方定位/经济阶段输入。
- **装备标签真值**：121 件官方装备目录中 **48 件**进入功能标签体系（人工 28 + 文本解析 20），不是 121 件全部标注；装备图标索引覆盖 108 件。
- **识别坐标与阈值未真机校准**：模板匹配基于 16×16 灰度指纹，选人界面/局内 HUD 的分屏、分辨率、皮肤差异都需真机截图校准，不宣称识别准确率，也不做胜率承诺。
- **TrollStore 仅支持 iOS/iPadOS 14.0β2–16.6.1、16.7 RC、17.0**；建议关闭 Stage Manager；私有 API 仅供个人学习研究。

## 致谢与许可

全局悬浮窗骨架来自 [lixuqiang888/IOSFullScreenOverlayWindow-TrollStore](https://github.com/lixuqiang888/IOSFullScreenOverlayWindow-TrollStore)（作者：十三哥），本工程在其结构上扩展悬浮球、抓帧与服务端分析。
