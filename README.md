# MacMeter

在 macOS 菜单栏用两行数字查看 CPU、内存、温度和整机功耗。点开卡片可查看最近 10 分钟的趋势、核心负载和外设连接情况。

**[下载 DMG、ZIP 和校验值](https://github.com/PapriKey/MacMeter/releases/latest)**

当前版本仅支持 Apple Silicon（arm64），需要 macOS 12 或更高版本。macOS 26 上可使用原生 Liquid Glass 悬停效果。硬件读数取决于机型和驱动。

![菜单栏双行布局](docs/screenshots/menu.png)

| 总览 | GPU 详情 |
|---|---|
| ![总览](docs/screenshots/light.png) | ![GPU 详情](docs/screenshots/gpu.png) |

## 安装

从 [Releases](https://github.com/PapriKey/MacMeter/releases/latest) 选择 DMG 或 ZIP，两个包内的应用相同。升级前先退出旧版。

1. 打开 `MacMeter-v1.0-arm64.dmg`，将 MacMeter 拖到 Applications，再推出磁盘映像。也可以解压 ZIP 后将应用移入“应用程序”。
2. 从“应用程序”启动 MacMeter，点击菜单栏中的监控数字打开面板。
3. 这个版本采用本地签名，未经 Apple 公证。如果 macOS 提示无法验证开发者，先确认来源并对照 `SHA256SUMS.txt` 校验下载文件，再参考 [Apple 的首次打开说明](https://support.apple.com/zh-cn/102445)。

监控无需管理员权限。风扇控制已内置 MacFanControl。旧版用户可在「风扇」页点击「更新辅助工具」替换原有安装。旧工具不会用于调速。每次开始控制会话时由 macOS 请求授权，结束后不保留管理员权限。

## 查看数据

- 点击菜单栏展开面板，点击面板外部收起。点击卡片进入详情，按 Esc 返回。顶部波形按钮打开系统活动监视器。
- 默认展示最近 10 分钟，点击时钟可切换 1、5、10 或 15 分钟。多条曲线共用纵轴，点击图例可单独查看，再次点击恢复对比。数据仅在内存保留，启动前与休眠期间没有采样的时间段留空。
- 面板使用常驻的 AppKit 窗口背景模糊层。macOS 26 起，卡片和导航按钮使用原生 Liquid Glass，叠加随指针移动的局部高光。开启“减弱动态效果”后，高光位置固定。开启系统“降低透明度”后，面板切换为实色背景。
- CPU 页按逻辑核编号分组，显示性能核、能效核的平均占用与独立趋势。分组不完整时展示通用核心列表。
- 接口与外设页按物理接口列出显示模式、协商供电上限、USB Hub 和子设备的链路速率。USB 速率表示连接规格。无法确定物理归属时独立展示 USB 设备树或外接屏。
- GPU 页可切换利用率、内存、功耗趋势。总占用、渲染和分块处理可能重叠。进程排行按相邻采样中可观测的 GPU 时间增量分组，首次打开需等待一次刷新。视频解码、编码和 ProRes 数字表示当前驱动连接数。连接数不能换算为利用率。
- 温度总览显示各区域最高读数。菜单栏优先显示 CPU 封装或平均温度。检测不到风扇时隐藏卡片和设置，有实体风扇但停转时仍显示 0 RPM。
- 菜单栏的 W 数与电源页的系统功耗使用同一数据源。芯片功耗和适配器额定功率单独展示。Apple Silicon 芯片功耗为估算值，缺失时不补零。
- 默认开启后台节能，展开时每 5 秒刷新，收起后每 10 秒刷新。关闭该选项或开启温度告警后，收起面板仍按所选间隔刷新。独立温控会话保持 2 秒检查一次。电池信息按系统电源通知和 60 秒兜底更新，瞬时功耗仍按设定间隔采样。
- 齿轮打开设置。常规页提供刷新频率、图表周期、登录自启、温度告警和缓存清理，后三项默认关闭。菜单栏页可实时预览，面板页可选择模块。已保存的自定义设置保留。

## 风扇温控

风扇页用相同的颜色标记图表和对应的风扇。每行只显示一次实际转速。

- **系统自动** 下允许风扇停转。Apple Silicon 上的模式 3 表示系统接管，即使读到 0 RPM，也无需手动恢复。
- **手动调速** 点转速旁的滑杆图标调整目标，点「应用」后启动控制会话。可以独立调整每只风扇，或点对应行的「恢复自动」。同一会话调整转速无需再次启动辅助工具。
- **CPU 温控曲线** 默认关闭。可预览和保存起调温度、全速温度和起始斜率。默认值为 55 °C、80 °C、1.0×。两端温差至少 5 °C，斜率范围 0.5× 至 1.5×。倍率越大，前段提速越快，全速温度保持不变。

### 控制与复原

温控曲线、手动调速和复原均使用 [MacFanControl](https://github.com/raminsharifi/MacFanControl/tree/v0.4.1) 库。需能读取 TCMb 温度和各风扇模式、转速范围。停转和运行中的风扇都可以请求接管。请先退出其他调速软件。固件拒绝直接调速时，该库可能使用全局诊断标志 Ftst，暂时影响 macOS 自动热管理。不同机型的固件可能拒绝接管。

- 每秒检查温度。达到起调点以上 1 °C 启动曲线，到达上限后全速，降回起调点时尝试交回系统。
- 读数异常、达到 95 °C、持续停转、休眠、禁用风扇模块或应用退出时，停止会话并尝试复原。控制进程异常退出时，独立守护进程会核对并尝试复原。两个进程同时被强制终止或固件拒绝写入时仍可能恢复失败。
- 转速图旁的「恢复系统自动」会结束控制会话，保留曲线参数。检测到其他会话留下的手动控制或诊断模式时会先询问。确认后核对风扇模式和诊断标志。自动模式下转速由系统决定，可能为 0 RPM。

## 构建与运行

需要包含 macOS 26 或更高版本 SDK、Swift 和 Clang 的 Xcode 命令行工具。构建风扇辅助工具还需要 Rust 1.92 或更新的稳定版、Cargo 和 aarch64-apple-darwin 目标。首次构建时 Cargo 从 GitHub 获取锁定的依赖。

```bash
./build.sh
open build/MacMeter.app
```

构建脚本生成本地签名的 arm64 应用，自动清除临时二进制文件。构建和测试只保留最新的 `build/MacMeter.app`，不另存旧版应用。监控无需管理员权限。清理内存缓存时单独授权执行系统 purge 命令。

## 打包

执行 `./package.sh` 会重新构建并检查主程序和辅助工具均为 arm64 架构，生成 DMG、ZIP 和 SHA-256 校验文件。产物位于 `releases/`，不提交到 Git。可将这三个文件作为同一个 GitHub Release 的附件。

## 回归测试

```bash
mkdir -p build
swiftc Sources/{Stats,FanCurve,Hardware,SMC,Power,GPU,History,MenuBar,Prefs}.swift Tests/main.swift -o build/tests
build/tests
bash Tests/macfan.sh
```

风扇控制的回归测试用内存模拟 SMC，在无管理员权限的测试程序里直接运行上游库。测试覆盖停转申请、调速进程被强制终止、应用退出、过热、复原失败及重试。

详见[采样说明与历史技术记录](docs/软件介绍.md)。

## 项目来源与致谢

感谢 [Ramin Sharifi](https://github.com/raminsharifi/MacFanControl) 提供 MIT 许可的 macfan 控制库。许可证随应用分发，见 [LICENSE.macfan](Tools/macfan/LICENSE.macfan)。Cargo.lock 固定提交，GitHub Actions 每周对比上游稳定版标签。维护者审查差异后调整 Tools/macfan/Cargo.toml 的标签，更新锁文件并重新执行回归测试。

本项目最初 fork 自 [Healer023/MacMeter](https://github.com/Healer023/MacMeter)。感谢 [Healer023](https://github.com/Healer023) 开发并分享原版 MacMeter，为菜单栏监控、硬件数据采集和风扇控制打下基础。

本仓库在原版基础上调整了面板交互、采样策略和温控曲线，并增加了 GPU 细分指标与外设拓扑视图。原项目的个人用途声明见 [NOTICE](Resources/NOTICE.txt)。
