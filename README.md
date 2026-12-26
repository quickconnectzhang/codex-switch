# codex-switch

面向 **OpenAI Codex 0.180+**（桌面端 & CLI）的零依赖多渠道一键切换工具。

提供 **Windows**（`codex-switch.bat`）和 **macOS**（`codex-switch.command`）双平台版本，双击即可使用交互式菜单，也支持命令行参数直达。无需安装 `cc-switch`，也无需额外安装运行环境：

- Windows：使用系统自带的 `cmd` + Windows PowerShell 5.1。
- macOS：使用系统自带的 `bash` + `python3`（macOS 命令行工具自带；若提示未找到 `python3`，先执行 `xcode-select --install`）。

两个版本的菜单、命令行参数和配置写入逻辑保持一致。

---

## 第一次使用建议

1. 运行脚本（Windows 双击 `codex-switch.bat`，macOS 先 `chmod +x codex-switch.command` 再双击），在主菜单选 `[2]` 设置对应渠道的 API Key。
2. 在主菜单选 `[3]` 进入二级菜单，选择要使用的渠道。
3. 按提示一键重启 Codex 桌面端（或稍后在主菜单选 `[7]`）。
4. 在桌面端**新建一个对话**，确认左下角模型选择器中的模型。

---

## 目录

- [第一次使用建议](#第一次使用建议)
- [支持的渠道与协议说明](#支持的渠道与协议说明)
- [快速开始](#快速开始)
- [交互式二级菜单说明](#交互式二级菜单说明)
- [命令行参数速查](#命令行参数速查)
- [实现机制与安全保障](#实现机制与安全保障)
- [推荐使用流程](#推荐使用流程)
- [常见问题 FAQ](#常见问题-faq)
- [文件说明](#文件说明)

---

## 支持的渠道与协议说明

| 模式 | 接口地址 (base_url) | API Key 环境变量 | 默认模型 | 说明 |
| --- | --- | --- | --- | --- |
| DeepSeek | `https://api.deepseek.com/` | `DEEPSEEK_API_KEY` | `deepseek-flash` | 命令行 `ds`；`ds-pro` 可切换到 `deepseek-v4-pro` |
| 千问 / 阿里百炼 | `https://dashscope.aliyuncs.com/compatible-mode/v1` | `DASHSCOPE_API_KEY` | `qwen4-max` | 可用 `DASHSCOPE_BASE_URL` / `QWEN_BASE_URL` 覆盖接口地址（例如切换到国际站） |
| 智谱 GLM | `https://open.bigmodel.cn/api/v1` | `ZHIPU_API_KEY` | `glm-5.4` | 自动兼容 `ZAI_API_KEY` / `GLM_API_KEY` |
| 月之暗面 Kimi | `https://api.moonshot.cn/v1` | `MOONSHOT_API_KEY` | `kimi-k3.1-pro` | 自动兼容 `KIMI_API_KEY` |
| OpenAI 官方（ChatGPT 订阅账号登录） | OpenAI 官方默认 | 无需 API Key | 官方默认模型 | 恢复 Codex 原生的 ChatGPT 账号登录模式，使用 ChatGPT 订阅额度 |
| OpenAI 官方 API Key | OpenAI 官方默认 | `OPENAI_API_KEY` | 官方默认模型 | 走 OpenAI 官方接口，使用你自己的 `OPENAI_API_KEY` 按量计费 |

> **关于百炼 Coding Plan：** 百炼 Coding Plan 的专用地址 `coding.dashscope.aliyuncs.com/v1` 仅支持 Chat Completions 协议，**不兼容 Codex 0.180**。请使用上表中的百炼通用兼容地址 `https://dashscope.aliyuncs.com/compatible-mode/v1` 及对应的普通百炼 API Key。

### 为什么不支持直接连接 Claude / Anthropic？

Codex 0.180 只支持 `wire_api = "responses"`（OpenAI Responses API）。上表中的第三方渠道都原生提供了 `/v1/responses` 接口，因此可以直接接入；而 **Anthropic 官方接口没有 `/v1/responses`**，无法被 Codex 0.180 直连。

如果需要在 Codex 中使用 Claude，需要在本机或服务器上部署一个 **Responses → Anthropic 协议转换代理**（例如 LiteLLM、cc-switch、CLIProxyAPI 等），再把 Codex 指向该代理提供的 Responses 接口。

---

## 快速开始

### Windows

1. 下载 `codex-switch.bat`。
2. 直接**双击运行**，进入交互式菜单。
3. 或在命令行（cmd / PowerShell）中执行：

   ```bat
   codex-switch.bat [命令]
   ```

   例如：`codex-switch.bat qwen`、`codex-switch.bat status`。

### macOS

1. 下载 `codex-switch.command`。
2. 首次运行前，在终端中赋予可执行权限：

   ```bash
   chmod +x codex-switch.command
   ```

3. 之后可以在访达中**直接双击**（会自动打开“终端”并显示菜单），或在终端中运行：

   ```bash
   ./codex-switch.command [命令]
   ```

   例如：`./codex-switch.command qwen`、`./codex-switch.command status`。

> 如果是从聊天工具或浏览器下载的 `.command` 文件，macOS 可能会拦截直接保存或提示“无法打开”。可以改用 `.zip` 压缩包分发，解压后再执行 `chmod +x`；若双击时被 Gatekeeper 拦截，可在“系统设置 → 隐私与安全性”中选择仍要打开。


---

## 交互式二级菜单说明

### 主菜单

主菜单顶部会显示**当前模式**和**配置文件路径**（默认 `~/.codex/config.toml`，设置了 `CODEX_HOME` 时按其指向）：

```text
================ Codex 多渠道模型切换工具 ================
当前模式: ...
配置文件: ...
  [1] 刷新当前渠道模型列表 (同步官网 /models)
  [2] 设置 / 更新 API Key
  [3] 切换渠道 / 模型   (DeepSeek / 千问 / GLM / Kimi / OpenAI 官方)
  [4] 查看当前配置状态
  [5] 测试当前配置连通性
  [6] 从最近一次备份恢复 config.toml
  [7] 一键重启 Codex / ChatGPT 桌面端
  [0] 退出
==========================================================
```

| 选项 | 功能 |
| --- | --- |
| `[1]` | 刷新当前渠道模型列表（同步官网 `/models`） |
| `[2]` | 设置 / 更新 API Key |
| `[3]` | 切换渠道 / 模型（进入二级菜单） |
| `[4]` | 查看当前配置状态（渠道、默认模型、接口地址、Key 是否已设置、配置文件位置等） |
| `[5]` | 测试当前配置连通性（向当前渠道真实发送一次请求） |
| `[6]` | 从最近一次备份恢复 `config.toml` |
| `[7]` | 一键重启 Codex / ChatGPT 桌面端 |
| `[0]` | 退出 |

### 二级菜单：切换渠道 / 模型

在主菜单选 `[3]` 后进入：

```text
---------------- 选择要切换的渠道 ----------------
  [1] DeepSeek            (deepseek-flash 等，自动同步 /models)
  [2] 千问 / 阿里百炼     (qwen4-max 等，自动同步 /models)
  [3] 智谱 GLM            (glm-5.4 等，自动同步 /models)
  [4] 月之暗面 Kimi       (kimi-k3.1-pro 等，自动同步 /models)
  [5] OpenAI 官方         (ChatGPT 订阅账号登录，无需 API Key)
  [6] OpenAI 官方 API Key (使用 OPENAI_API_KEY 按量计费)
  [0] 返回主菜单
--------------------------------------------------
```

- `[5] OpenAI 官方 (ChatGPT 订阅账号登录，无需 API Key)`：移除第三方渠道的 `model_provider` 和本地模型列表配置，保留原有的 ChatGPT 登录态（`auth.json`），回到官方默认模型。
- `[6] OpenAI 官方 API Key (使用 OPENAI_API_KEY 按量计费)`：同样走 OpenAI 官方接口，但使用你自己的 API Key 计费。

切换完成后，脚本会询问是否现在一键重启桌面端使配置立即生效（`[Y/n]`）。

---

## 命令行参数速查

```text
codex-switch.bat     [命令]      # Windows
./codex-switch.command [命令]    # macOS
```

| 命令 | 作用 |
| --- | --- |
| `ds` | 切换到 DeepSeek（默认 `deepseek-flash`） |
| `ds-pro` | 切换到 DeepSeek，默认模型使用 `deepseek-v4-pro` |
| `qwen` | 切换到千问 / 阿里百炼 |
| `glm` | 切换到智谱 GLM |
| `kimi` | 切换到月之暗面 Kimi |
| `official` | 切换到 OpenAI 官方（ChatGPT 订阅账号登录，无需 API Key） |
| `official-api` | 切换到 OpenAI 官方 API Key 模式（`OPENAI_API_KEY` 按量计费） |
| `sync` | 刷新当前渠道模型列表（同步官网 `/models`） |
| `setkey [deepseek\|qwen\|glm\|kimi]` | 设置 / 更新指定渠道的 API Key；不带渠道参数时按提示选择 |
| `status` | 查看当前配置状态 |
| `test` | 测试当前配置连通性 |
| `restore` | 从最近一次备份恢复 `config.toml` |
| `restart` | 一键重启 Codex / ChatGPT 桌面端 |
| `--help`（或 `-h`、`help`） | 显示菜单与可用参数 |

不带任何参数运行时进入交互式菜单。

---

## 实现机制与安全保障

### 无损局部编辑 `config.toml`

- 脚本只修改与模型 / 渠道相关的顶层配置项（如 `model`、`model_provider`、`model_reasoning_effort`、`model_catalog_json` 以及对应的 `[model_providers.*]` 段）。
- 已有的 `[mcp_servers.*]`、`[plugins.*]`、`[marketplaces.*]`、`[desktop]` 等其他配置会**原样保留**。
- **每次修改前自动生成带时间戳的备份**，保存在 `~/.codex/backups/`（macOS 版最多保留最近 30 份）；主菜单 `[6]` 或命令 `restore` 可一键恢复最近一次备份。

### 严格适配 Codex 0.180

- 切换到第三方渠道时，自动写入 `wire_api = "responses"` 和 `requires_openai_auth = false`。
- **不会**写入已废弃的 `preferred_auth_method`。
- **不会**写入 `forced_login_method = "api"`，避免清空 ChatGPT 登录态 `auth.json`，因此切回官方模式后无需重新登录 ChatGPT。

### 动态 `/models` 同步

- 切换渠道或在主菜单选 `[1]` 刷新时，脚本会用该渠道的 API Key 请求官网 `/models` 接口，把最新可用模型写入 `~/.codex/<provider>-models.json`（例如 `qwen-models.json`），并在 `config.toml` 中通过 `model_catalog_json` 引用。
- 会自动过滤 embedding、rerank、TTS、图像、视频等非对话类模型。
- 接口不可达或请求失败时，会**优雅回退**到脚本内置的模型目录，不影响切换。

### 环境变量与 API Key 持久化

- **Windows**：API Key 写入**当前用户级环境变量**，新启动的 Codex 桌面端和终端都能读取。
- **macOS**：
  - API Key 保存在 `~/.codex/codex-switch.env`，权限为 `0600`（仅本人可读写）。
  - 在 `~/.zshrc` 与 `~/.zprofile` 中维护一个由脚本托管的加载块（以 `# >>> codex-switch >>>` / `# <<< codex-switch <<<` 标记），让终端中的 Codex CLI 能读取这些 Key。
  - 通过 `launchctl setenv` 把 Key 同步到 macOS 图形界面环境，使从访达 / Dock 启动的 Codex 桌面端也能读取。
- 输入 API Key 时不回显。

### 桌面端一键重启

- **Windows**：兼容微软商店 / MSIX 安装版（通过 `Get-AppxPackage` 定位 `OpenAI.Codex` / `OpenAI.ChatGPT` 应用包，并用 `shell:AppsFolder` 拉起，安装在任意盘符均可），也兼容普通 `.exe` 安装版（重启前记录正在运行的程序路径，再按原路径拉起）。
- **macOS**：优先查找 `Codex.app`，找不到时自动使用 `ChatGPT.app`；先优雅退出应用，再重新打开。

### 环境变量覆盖

| 环境变量 | 作用 |
| --- | --- |
| `CODEX_HOME` | 自定义 Codex 配置目录（默认 `~/.codex`） |
| `DASHSCOPE_BASE_URL` / `QWEN_BASE_URL` | 覆盖千问 / 阿里百炼的接口地址（Windows 与 macOS 均支持） |
| `DEEPSEEK_BASE_URL` | 覆盖 DeepSeek 的接口地址（macOS 版支持） |
| `GLM_BASE_URL` / `ZHIPU_BASE_URL` | 覆盖智谱 GLM 的接口地址（macOS 版支持） |
| `KIMI_BASE_URL` / `MOONSHOT_BASE_URL` | 覆盖月之暗面 Kimi 的接口地址（macOS 版支持） |

---

## 推荐使用流程

1. **设置 API Key**：主菜单 `[2]`，或 `setkey qwen` 等。
2. **切换渠道**：主菜单 `[3]` → 选择渠道，或直接运行 `qwen`、`ds` 等命令。
3. **（可选）刷新模型列表**：主菜单 `[1]`，或 `sync`。
4. **重启桌面端**：切换后按提示重启，或主菜单 `[7]` / `restart`。
5. **确认生效**：在桌面端新建对话，查看左下角模型选择器；也可以用主菜单 `[4]` 查看状态、`[5]` 测试连通性。

---

## 常见问题 FAQ

### 1. 为什么在对话框里问模型“你是什么模型”，它会回答 `Codex（GPT-6）`？

因为 **Codex 客户端会在每次请求的 system prompt 开头写入身份指令**（类似 “You are Codex, an agent based on GPT-6.”）。桌面端不会把 `/status` 当作命令执行，而是把它当作普通文字发给模型，模型看到 system prompt 后就会照着回答自己是 GPT-6。这与实际使用的渠道无关。

确认真实使用的模型 / 渠道，请用以下方式：

- 查看桌面端**左下角的模型选择器**（建议在新建对话中查看）。
- 查看 Codex 会话日志（`~/.codex/sessions/` 下对应的 `rollout-*.jsonl`），其中记录了该会话的 `model_provider` 和 `model`。
- 运行脚本主菜单 `[4]` 查看当前配置状态，或 `[5]` 测试连通性。
- 到对应渠道的控制台（如阿里云百炼、DeepSeek 开放平台）查看 **API 调用记录**。

### 2. 为什么切到第三方渠道后，桌面端“额度”显示“不可用”？

桌面端会话信息里的“额度”一栏只显示 **ChatGPT 官方订阅额度**。走第三方 API Key 时不消耗 ChatGPT 订阅额度，所以显示“不可用”，这恰恰说明已经成功切换到第三方渠道。实际用量和费用请到对应渠道的控制台查看。

另外，“背景信息（剩余 xx%）”显示的是**当前会话的上下文窗口占用**，不是账户余额。

### 3. 为什么切到千问 / 百炼后，模型列表里会出现 DeepSeek、GLM、Kimi 等 100+ 模型？

因为**阿里云百炼本身是聚合平台**，它的 `/models` 接口除了千问自家模型，还会返回其托管的 DeepSeek、GLM、Kimi、MiniMax 等其他厂商模型。这些模型在千问渠道下都是通过你的**百炼 API Key 和额度**调用的，并不是串到了别的渠道。

### 4. 为什么切换并重启后，界面上的模型按钮还显示旧模型名？

这是 Codex 桌面端的 **UI 缓存**：重启后它会先显示上次界面记住的模型名。**点一下模型选择器**，或**新建一个对话**，就会重新读取新渠道的模型列表并显示新模型。另外，旧对话会记住创建时选择的模型，切换后建议新建对话。

### 5. macOS 上切换后没有自动重启？

请确认使用的是最新版本的 `codex-switch.command`。新版本会同时兼容 `Codex.app` 和 `ChatGPT.app`；如果两者都没找到，请手动重新打开桌面端。

### 6. 切换出错了怎么恢复？

在主菜单选 `[6]`，或运行 `restore`，即可从最近一次备份恢复 `config.toml`。备份位于 `~/.codex/backups/`。

---

## 文件说明

| 文件 | 说明 |
| --- | --- |
| `codex-switch.bat` | Windows 版（UTF-8 无 BOM，CRLF 换行） |
| `codex-switch.command` | macOS 版（UTF-8 无 BOM，LF 换行，可执行） |
| `README.md` | 本说明文档 |

> 请勿把 `~/.codex/codex-switch.env`、任何包含 API Key 的文件或 `config.toml` 备份提交到仓库。
