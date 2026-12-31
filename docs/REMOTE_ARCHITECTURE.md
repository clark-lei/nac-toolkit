# NAC Toolkit 本地客户端 + 远端模块仓库 改造技术方案

## 1. 背景与目标

当前 `nac-toolkit` 将所有功能模块（配方 `41.*.json`、车机部署脚本 `deploy.sh`、二进制与补丁文件 `helpers/`）以及支持固件列表静态打包在桌面客户端内。每次新增固件适配（如 `41.03.05.20`）或新增/修复功能模块，都需要重新构建并分发完整的 Windows/macOS 客户端。

本次改造目标：
1. **保留现有 PySide6 桌面端**：复用成熟的局域网扫描、SSH 通道、ESP32-S3 烧录、本地备份/离线还原及图形界面。
2. **模块与配方远端托管**：将功能模块从客户端解耦，由自建后端服务器托管模块索引与模块离线包，客户端有网时增量同步到本地缓存，上车连车机热点（无外网）时直接从本地缓存加载运行。
3. **支持全新模块动态下发**：客户端不再硬编码模块列表，新增 `10`、`11` 等模块时，PySide6 界面根据远端清单动态渲染卡片，无需重新打包客户端。
4. **原厂文件提取与一键上传**：在「原厂文件提取」中补充新模块所需目标文件，并支持将导出的 `nac-stock-*.zip` 一键上传至后端服务器，方便快速收集车友固件并完成适配。

---

## 2. 总体架构

```text
+---------------------------------------------------------------+
|                    自建后端服务器 (HTTP/HTTPS)                  |
|                                                               |
|  1. GET  /modules_index.json          (模块总清单与版本索引)     |
|  2. GET  /packages/<key>-<ver>.zip    (单模块离线包 + 配方)      |
|  3. POST /api/stock-upload            (车友原厂固件包上传)       |
+-------------------------------+-------------------------------+
                                |
                    [有外网时同步 / 上传]
                                v
+---------------------------------------------------------------+
|                  PySide6 桌面客户端 (nac-toolkit)              |
|                                                               |
|  - core/remote_modules.py : 清单拉取、SHA-256 校验、本地缓存加载  |
|  - core/models.py         : 动态合并远端模块与内置兜底模块        |
|  - core/engine.py         : 本地 staging、备份、离线还原与校验    |
|  - gui/widgets/nac_tab.py : 远端同步栏 + 动态渲染模块卡片         |
|  - gui/widgets/stock_extract_tab.py : 提取 + 一键上传原厂包     |
|                                                               |
|  本地缓存目录:                                                  |
|    macOS   : ~/.nac-toolkit/                                  |
|    Windows : %LOCALAPPDATA%\nac-toolkit\                      |
+-------------------------------+-------------------------------+
                                |
                 [上车连接车机热点, 全程离线]
                                v
+---------------------------------------------------------------+
|                    NAC Wave 4 车机 (SSH:22)                   |
+---------------------------------------------------------------+
```

### 核心安全与离线原则
1. **远端不下发可执行 Python 代码**：模块包内仅包含声明式 JSON 元数据（`module.json`、`41.*.json`）与车机端静态文件（`deploy.sh`、`helpers/*`），客户端不动态 `import` / `exec` 远端 `.py`。
2. **先缓存后上车**：车机热点通常无外网，所有远端同步均在有外网时提前缓存到本地，上车后全程离线读取缓存执行。
3. **还原不依赖远端**：原厂备份、清单校验与恢复逻辑（`core/engine.py`）完全留在本地，即使断网或后端不可达，也能随时将车机恢复原厂。
4. **整包完整性校验**：下载模块包后必须校验整包 SHA-256，校验通过后再原子解压覆盖本地缓存目录。

---

## 3. 后端接口规范（无 Token）

### 3.1 获取模块总清单：`GET /modules_index.json`

```json
{
  "schema_version": 1,
  "updated_at": "2026-12-26T23:30:00Z",
  "modules": [
    {
      "key": "fullscreen",
      "title": "全屏 CarPlay (03)",
      "description": "支持 1920x720 / 1912x720 / 1740x720 协商上报、CarPlay 地图单指拖动，Qt 共享内存隐藏侧栏。",
      "version": "1.0.4",
      "order": 3,
      "service": "nac-true-fullscreen.service",
      "firmwares": ["41.02.65.40", "41.02.65.42", "41.03.05.20", "41.03.05.22", "41.03.06.16"],
      "health_checks": [
        ["CHECK_DIPO", "active"],
        ["CHECK_CARPLAY", "active"],
        ["CHECK_HMI", "active"],
        ["CHECK_DRIVE", "active"]
      ],
      "hidden_actions": [],
      "features": {
        "carplay_resolution_selector": true
      },
      "package_url": "/packages/fullscreen-1.0.4.zip",
      "sha256": "<64位小写hex>",
      "size": 123456
    }
  ]
}
```

字段说明：
- `package_url`：支持相对路径（自动拼接服务端 `base_url`）或完整 `http(s)://` URL。
- `hidden_actions`：可选数组（例如 `["test", "untest", "install"]` 用于屏蔽 `08`/`09` 等实验性失效模块的操作按钮）。
- `features`：可选 UI 扩展能力开关（例如 `carplay_resolution_selector`、`cluster_calibration`）。

### 3.2 下载单模块离线包：`GET /packages/<key>-<version>.zip`

模块压缩包内部目录结构（对应当前 `components/<subpath>/`）：

```text
<key>-<version>.zip
├── module.json              # 声明式模块元数据（替代原 profile.py 中的静态配置）
├── deploy.sh                # 车机端部署脚本
├── 41.02.65.40.json         # 各固件配方文件
├── 41.02.65.42.json
├── ...
└── helpers/                 # 辅助脚本与 ARM 二进制文件
    ├── config
    ├── 41.03.05.22/...
    └── ...
```

其中 `module.json` 结构示例：

```json
{
  "key": "fullscreen",
  "version": "1.0.4",
  "service": "nac-true-fullscreen.service",
  "expected_count": 9,
  "expected_guards": 1,
  "firmwares": ["41.02.65.40", "41.02.65.42", "41.03.05.20", "41.03.05.22", "41.03.06.16"],
  "resolution_overrides": {
    "41.03.05.22|1912x720": {
      "usr/lib/ovip/Conn/libCarPlayAL.so.1.0.0": {
        "edits": [[428832, 428836, "780700e3"], [491796, 491797, "08"]],
        "after": "<sha256>"
      },
      "usr/share/ovip/CarPlayHMILib/libCarPlayHMILib.so.1.0.0": {
        "edits": [[397148, 397184, "773700e3"]],
        "after": "<sha256>"
      }
    }
  }
}
```

> 说明：将 `components/true_fullscreen/profile.py` 中的 `_RESOLUTION_OVERRIDES` 以及各模块的 `EXPECTED_COUNT`（支持整数或按固件字典，如 `wireless_carplay`）、`EXPECTED_GUARDS` 数据化到 `module.json` 后，客户端即可用一套通用加载器 `load_declarative_targets(module_dir, firmware)` 加载任意远端模块。

### 3.3 上传车友原厂固件包：`POST /api/stock-upload`

- 请求类型：`multipart/form-data`
- 表单字段：
  - `file`：`nac-stock-*.zip` 压缩包文件
  - `version_id`：车机固件版本（从包内 `manifest.json` 读取，如 `NAC_SOC_SYS_41.03.05.20_NAC`）
  - `hardware_id`：可选，车机标识或主机 MAC
  - `note`：可选，车友补充备注（如车型/年份/车机问题）
- 响应格式（JSON）：

```json
{
  "ok": true,
  "id": "20261226_233000_41.03.05.20",
  "message": "上传成功"
}
```

---

## 4. 客户端详细改造模块

### 4.1 新增 `core/remote_modules.py`
- **本地缓存管理**：
  - 统一确定用户数据目录（`~/.nac-toolkit` / `%LOCALAPPDATA%\nac-toolkit`）；
  - 读写 `remote_config.json`（保存默认后端 `server_url`）及本地已下载的 `modules_index.json`。
- **增量同步逻辑 `sync_remote_modules(server_url, observer)`**：
  1. 请求 `<server_url>/modules_index.json`（超时 8 秒，失败时给出明确提示但不影响使用已有缓存）；
  2. 遍历清单中的每个模块，比对本地 `modules/<key>/active.json` 的 `version` 与 `sha256`；
  3. 仅下载有新增或变更的模块 `.zip`，校验整包 SHA-256；
  4. 解压至临时目录并校验内部存在 `module.json`、`deploy.sh` 与至少一个配方 JSON 后，原子切换激活目录，保留旧版目录回滚能力或清理旧缓存。
- **通用声明式加载器 `build_remote_component_spec(module_meta, module_dir)`**：
  - 复用 `components/recipe.py` 的 `load_targets_from(...)` 校验每条配方与 `helpers/` SHA-256；
  - 对携带 `resolution_overrides` 的模块（如 `03`），复用通用分辨率覆盖逻辑。
- **原厂包上传 `upload_stock_archive(server_url, zip_path, note="")`**：
  - 自动读取 `.zip` 中的 `manifest.json` 提取 `version_id` 与 `host/hardware_id`，使用 `urllib` / `requests` 发起 `multipart/form-data` 上传。

### 4.2 改造 `core/models.py` 与 `components/recipe.py`
- `core/models.py`：
  - 将静态 `COMPONENTS` 重命名为内置兜底集合 `BUILTIN_COMPONENTS`，并提供 `get_components()` / `reload_components()`：优先使用本地缓存中已同步的远端模块，未覆盖的模块仍可由内置兜底（或支持纯远端模式）；
  - `resolve_components()` 改为从当前动态注册表解析，保证 GUI 与 CLI（`main.py`）行为完全一致；
  - 在 `ComponentSpec` 上补充 `version`、`hidden_actions`、`features` 字段，使 UI 不再需要硬编码 `if comp.key in ("camera", "themes")` 等特判。

### 4.3 改造 `gui/widgets/nac_tab.py` 与 `gui/widgets/component_card.py`
- **`nac_tab.py`**：
  - 顶部增加「远端模块仓库」设置条：服务器地址输入框、**「检查 / 同步远端模块」**按钮、当前清单版本/同步时间标签；
  - 抽离 `rebuild_component_cards()` 方法：同步完成后自动清空并按最新 `get_components()` 重建卡片网格与复选框状态，支持动态展示后端新增的 `10`、`11` 等模块。
- **`component_card.py`**：
  - 标题栏支持展示模块版本号（如 `v1.0.4`）与来源标记（`远端缓存` / `内置`）；
  - 根据 `ComponentSpec.hidden_actions` 动态隐藏指定按钮，取代原先在 UI 层按模块 key 硬编码屏蔽。

### 4.4 改造 `core/stock_extractor.py` 与 `gui/widgets/stock_extract_tab.py`
- **`core/stock_extractor.py`**：
  - 在提取文件列表中补充 `/usr/bin/ExportController` 和 `/usr/bin/ExportProtocol`，为后续适配 `10`（CarPlay 仪表曲目文字与封面）提前收齐车友固件样本。
- **`gui/widgets/stock_extract_tab.py`**：
  - 在提取完成区域增加 **「选择并上传原厂包到服务器」** 按钮（默认选中刚导出的 `.zip`，也允许手动选择之前在车上离线导出的 `.zip`），附带可选备注输入框；
  - 明确提示：连着车机热点无外网时，可先导出保存在电脑本地，回家连上外网后再点击上传。

---

## 5. 服务端打包工具与联调脚本

### 5.1 新增 `tools/pack_remote_modules.py`
- 扫描当前仓库 `components/` 下各模块目录，读取各模块当前配方、脚本、二进制及版本元数据；
- 自动生成：
  - `dist_remote/modules_index.json`
  - `dist_remote/packages/<key>-<version>.zip`
- 自动计算每个 `.zip` 的 `sha256` 与字节数 `size`，并校验所有内置配方完整无误；你只需把 `dist_remote/` 上传到后端服务器即可完成发布。

### 5.2 参考后端示例（供联调）
- 在 `tools/` 下附带一个轻量测试/参考服务端脚本（Python 标准库或 FastAPI），完整实现：
  - 静态托管 `modules_index.json` 与 `packages/*.zip`；
  - 接收 `POST /api/stock-upload` 并按 `version_id` 分类落盘。

---

## 6. 分阶段实施顺序

1. **阶段 1：协议与打包脚本落地**
   - 编写 `tools/pack_remote_modules.py`，验证能把现有 8 个模块无损打包为 `modules_index.json` + 8 个声明式模块 `.zip`。
2. **阶段 2：客户端远端同步与动态加载层**
   - 实现 `core/remote_modules.py` 与 `core/models.py` 动态加载机制，确保无缓存/断网时 100% 兼容原有内置流程，且 `--validate-payload` 对缓存模块同样生效。
3. **阶段 3：PySide6 界面动态化与原厂包上传**
   - 更新 `nac_tab.py`、`component_card.py`、`stock_extractor.py`、`stock_extract_tab.py`。
4. **阶段 4：本地联调与实车回归**
   - 本地起测试后端验证：同步更新、断网回退、新增虚拟测试模块动态出卡、原厂 `.zip` 上传，以及对已有车机（`192.168.43.113`）执行一次 `check` / `test` / `restore` 回归。
