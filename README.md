# PSA NAC CN Wave 4 & ESP32-S3 Toolkit (`Windows` / `macOS`)

## 🙏 参考项目 & 特别感谢

本工具箱站在巨人的肩膀上，向以下开源项目致敬：

| 项目 | 作者 | 本工具箱借鉴之处 |
| :--- | :--- | :--- |
| [nac_unchained](https://github.com/Omelnyk55/nac_unchained) | [@Omelnyk55](https://github.com/Omelnyk55) | 8 大 NAC 功能模块的移植参考（全屏、无线、仪表投屏、触控、精简、主题等） |
| [arduino-psa-nac_rcc_cirocco](https://github.com/ludwig-v/arduino-psa-nac_rcc_cirocco) | [@ludwig-v](https://github.com/ludwig-v) | NAC 修改与配置思路，开启车机 WiFi 的方法 |
| [open-my-nac](https://github.com/ludwig-v/open-my-nac) | [@ludwig-v](https://github.com/ludwig-v) | ESP32-S3 解锁固件，一键开启车机 SSH |

同时特别感谢国内各位大神在拆解、逆向、调试过程中给予的无私帮助与指点，很多关键的坑都是靠大佬们的经验填平的。

> 感谢开源社区的无私分享。本工具箱仅供个人学习与自有车辆调整使用，商用请遵循各上游项目的开源协议。

---

## 📸 界面预览

<img src="assets/screenshot_main.png" width="920" alt="NAC 工具箱主界面">

## ⬇️ 下载

**方式一（推荐）：Release 打包版**——开箱即用，无需安装 Python：

1. 打开本仓库的 [**Releases**](../../releases) 页面（仓库页右侧也有 "Releases" 入口）；
2. 下载对应系统的压缩包（Windows 版 / macOS 版）；
3. 解压后双击运行：Windows 为 `NAC-Toolkit.exe`，macOS 为 `NAC-Toolkit.app`。

> 若 Releases 暂时为空：每次 push 后 GitHub Actions 会自动构建，可在 **Actions** 页面最新一次构建记录底部下载 Artifacts（需登录 GitHub）；正式发布包由作者整理后上传至 Releases。

**方式二：源码运行**——见文末[快速运行](#快速运行开发--源码模式)章节。

---

独立的跨平台桌面与命令行一体化工具（原 `pas-carplay` 与 `pas-carplay-port` 均保持未动）：

1. **ESP32-S3 (`open-my-nac`) 解锁刷录**：内置 6 个离线烧录镜像（`Wave 2/3/4 default`、`aio2`、`wave1`），支持 Windows (`COMx`) 与 macOS (`/dev/cu.*`) USB 串口自动打分识别、烧录与整片擦除。
2. **NAC CN Wave 4（`41.02.65.42` / `41.03.05.22`）8 大增强模块**：
   - `fullscreen` (`03`)：CarPlay `1920x720` 全屏 + Qt 共享内存侧栏/触摸穿透
   - `wireless` (`02`)：无线 CarPlay
   - `carlife` (`04`)：百度 CarLife 默认 `1920x720` 全屏（联动 `03` 隐藏侧栏）与 `1280x720` 原比例高清切换
   - `speed` (`05`)：`49Hz` 全帧率 + 快速触控直通
   - `cluster` (`06`)：CarPlay 仪表台导航副屏投屏解码与 `800x480` 适配
   - `debloat` (`07`)：禁用 4 个冗余 DLT 性能监控服务
   - `camera` (`08`)：倒车影像全宽屏与 OpenGL 锐化（与 `03` 无侧栏联动）
   - `themes` (`09`)：Pixel 3/5 号主题互换 + 7 SAPPHIRE / 8 CASHMERE

---

## ⚠️ 使用前须知

- **固件范围**：仅支持 NAC CN Wave 4 固件 `41.02.65.42` / `41.03.05.22`，其他固件版本请勿尝试（工具检测到不认识的固件会直接拒绝）。
- **先试后装**：请务必先跑「批量内存测试」——RAM 挂载方式，不落盘、车机一重启就还原，零风险试功能；确认满意后再「批量安装」持久化。
- **双重备份**：持久安装前工具会自动做「电脑备份 + 车机 `/opt` 备份」两份，翻车随时能救回来。
- **过程勿断电断网**：安装 / 还原进行中请保持车机供电与 WiFi 连接稳定，安装完成后车机会自动重启，重启属于正常现象。
- **整片擦除不可逆**：ESP32 的 `erase_flash` 会清空整片 Flash，擦之前想清楚里面还有没有你要的东西。
- **串口环境**：Windows 首次使用请确认 USB 串口驱动正常（设备管理器能看到 `COMx` 口）；macOS 使用 `/dev/cu.*` 设备。
- **SSH 安全**：解锁后车机 SSH 以 root 可登录，操作完成后请尽快关闭/恢复，不要让车机长期"裸奔"在热点网络里。

## 免责声明

1. 本工具仅供个人学习、研究以及对**自有车辆**进行个性化调整使用，请勿用于商业用途或任何违法违规场景。
2. 修改车机系统存在变砖、功能异常、**失去原厂质保**等风险，请在充分了解后果后谨慎操作。
3. 使用本工具产生的一切直接或间接后果（包括但不限于车辆故障、数据丢失、质保失效、行车安全问题）均由使用者自行承担，作者概不负责。
4. 本项目与 Stellantis、Peugeot、Citroën 及任何官方厂商无关；文中提及的品牌与商标归各自权利人所有。
5. 一旦继续使用本工具，即视为您已完整阅读、理解并接受以上全部条款。

## 📖 使用教程

### 第零步：准备环境

- **方式一（推荐）**：直接下载 Release 打包版（`NAC-Toolkit` / `NAC-Toolkit.app`），解压双击运行，无需装 Python。
- **方式二（源码）**：见下方[快速运行](#快速运行开发--源码模式)章节。

### 第一步：烧录 ESP32-S3 解锁器（Tab 2）

1. USB 线连接 ESP32-S3 开发板，点「刷新串口」选择端口（一般可自动识别）。
2. 「固件版本」下拉选择与你车机对应的变体。
3. 点「开始烧录 open-my-nac 固件」，等待烧录完成。
4. 烧录成功后按 open-my-nac 项目说明接线部署，ESP32 会连上车机热点并开启车机 SSH；界面上会出现「已开启 SSH，前往 NAC 功能增强 →」按钮。

### 第二步：扫描并连接车机（Tab 1）

1. 电脑连接与车机相同的 WiFi（通常是车机热点）。
2. 点「扫描局域网车机」，等待设备出现在列表中。
3. 点「连接并检查全部状态」，确认固件版本、挂载与服务状态正常。

### 第三步：内存测试（零风险试运行）

1. 勾选想体验的模块（`03` 全屏 / `02` 无线 CarPlay / `04` CarLife / `05` 触控 / `06` 仪表 / `09` 主题……）。
2. 点「批量内存测试」——功能即时生效，但不落盘，车机重启即消失。
3. 满意 → 进入第四步；不满意 → 点「批量卸载测试」一键还原。

### 第四步：持久化安装

1. 点「批量安装（PC + /opt 双备份）」，工具自动完成：备份 → 安装 → 重启车机。
2. 重启完成后重新「连接并检查全部状态」验证功能已固化。

### 第五步：翻车急救（还原）

- 「从车机 /opt 备份还原」：使用车机本地备份，速度最快。
- 「从电脑备份目录还原...」：手动选择电脑上的备份目录进行还原。

### 命令行对照表

| GUI 操作 | 等价命令 |
| --- | --- |
| 扫描局域网车机 | `python main.py --scan` |
| 连接并检查状态 | `python main.py --check <IP>` |
| 批量内存测试 | `python main.py --test <IP>` |
| 卸载测试还原 | `python main.py --untest <IP>` |
| 批量持久安装 | `python main.py --install <IP>` |
| 从电脑备份还原 | `python main.py --restore <备份目录> <IP>` |
| 从车机备份还原 | `python main.py --restore-device <IP>` |
| 烧录 ESP32-S3 | `python main.py --flash-esp32 --esp32-variant default` |
| 整片擦除 ESP32 | `python main.py --erase-esp32` |
| 离线配方校验 | `python main.py --validate-payload` |

> 更多参数（子网、SSH 账号密码、备份目录、波特率等）见 `python main.py --help`。
>
### 功能持续更新中。。。

## 📮 联系我

> 微信联系（扫码加好友）：
>
> <img src="assets/wechat.jpg" width="200" alt="微信联系二维码">


---
## ☕ 请作者喝一杯（自愿，绝不强求）

这个工具箱从拆车、抓包、逆向到写代码，作者的头发以肉眼可见的速度离开了头皮。

如果它：

- 能让你体验到自己动手的快乐；
- 让你的车机拥有了 `1920x720` 全屏 CarPlay 的快乐；
- 或者只是让你在车友群里小装到了一下——

那么欢迎请作者喝杯咖啡 / 奶茶 / 冰美式，据说打赏过的车主，车机都变得更丝滑了（玄学，但可以试试）。

**金额随意，心意满格。不打赏也完全没关系——点个 Star、留句"好用"，作者一样美滋滋。**

| 微信赞赏 | 支付宝 |
|:---:|:---:|
| <img src="assets/wechant_pay.jpg" width="240" alt="微信赞赏"> | <img src="assets/al_pay.jpg" width="240" alt="支付宝"> |
