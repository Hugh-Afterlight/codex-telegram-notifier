# Codex Telegram Notifier

**语言 / Language:** [中文](#中文) · [English](#english)

## 中文

这是一个仅提供源码的个人完成提醒器，同时支持 Codex 和 Claude Code，可以装在多台自己的 Mac 上。当用户发起的、受支持的根轮次到达 `Stop` 后，它会尝试发送一次简短的 Telegram 通知：

```text
Codex 本轮已结束

项目：{安全项目名或“无本地项目”}
时间：{本地时间}
```

设置设备标识后，首行还会带上机器名：

```text
Claude Code Mac mini 本轮已结束

项目：{安全项目名或“无本地项目”}
时间：{本地时间}
```

首行标明来源，因此两个宿主可以同时启用，共用同一个 Bot 和同一组 Keychain 凭据；再配合设备标识，多台机器的通知也能一眼分清。

设备标识**必须手动指定**，不会自动读取机器名——macOS 默认把电脑命名为「某某的 MacBook」，那会把真名发到 Telegram。

`Stop` 只表示受支持的轮次已经结束，不代表用户的业务目标一定成功。

### 功能范围

本仓库保存已经可用的个人版源码、测试、设置方法和安全边界。它不是：

- 已签名或公证的二进制发行版；
- 面向其他用户或其他 Mac、经过支持承诺的安装器；
- 菜单栏应用、任务面板、历史记录查看器或远程控制工具；
- 与另一个会在根 `Stop` 后自动要求宿主继续的 Hook 兼容；
- 对通知必达或绝对 exactly-once 的保证。

目前只验证过以下环境：

| 组件 | 实测值 |
| --- | --- |
| macOS | 26.5.2（`25F84`） |
| 硬件 | Apple Silicon（`arm64`）；已在 MacBook Air (M1) 和 Mac mini 两台上实测 |
| Codex 兼容性基线 | Desktop 26.730.61639（内置核心 0.147.0-alpha.1.2）；早前验证过 Desktop 0.145.0-alpha.30 |
| Claude Code 兼容性基线 | 桌面 App，`Stop` Hook 载荷含 `prompt_id` |
| Swift | 6.3.3 |
| 1Password CLI | 2.32.1 |
| jq | `/usr/bin/jq`（系统自带，仅 Claude Code 安装路径需要） |

Swift package 声明的最低部署目标是 macOS 13，但这不代表已经验证兼容 macOS 13。其他 macOS、Codex、Claude Code、Swift 或硬件版本均未验证。

离线验证器不会运行 `codex --version` 或 `claude --version`，也不依赖 `PATH` 中的任何宿主 CLI。

### 工作原理

1. 宿主的根 `Stop` Hook 调用同一个小型 shell wrapper。Codex 侧需要人工审查并信任；Claude Code 侧只需重启即可加载。
2. Wrapper 为 Helper 设置有界运行时间，并始终向宿主返回中性的 `{}`。
3. Helper 只接受 `hook_event_name = Stop`、`stop_hook_active` 不为 `true`、且轮次身份有效的输入。根轮次来源依赖已安装 Hook 的调用环境；Helper 不会独立认证调用者。
4. 轮次标识按宿主区分：Codex 用 `turn_id`，Claude Code 用 `prompt_id`。Helper 对经过长度分隔的 `session_id + 轮次标识` 计算哈希，并以原子方式领取一个匿名 marker。两个宿主使用彼此独立的哈希命名空间。
5. Helper 从 macOS Keychain 读取两个精确凭据，并向 Telegram `sendMessage` 发起一次有界请求。
6. 配置缺失、输入畸形、重复事件、Telegram 拒绝、超时或本地故障都不会阻止宿主结束，也不会要求宿主继续。

本工具不会读取会话记录路径、提示词、回答、工具内容、宿主私有数据库、私有日志或界面像素。

### 前置条件

- 使用上表中的实测环境。
- 已安装 Swift 6 和 Xcode Command Line Tools。
- 拥有自己的 Telegram Bot 和聊天目标。
- 已安装 1Password CLI（`op`），并把两个值保存在隐藏字段中。
- 不存在本工具的 support directory。
- 安装 Codex Hook 时：不存在 `~/.codex/hooks.json`。
- 安装 Claude Code Hook 时：`~/.claude/settings.json` 可以已经存在并含有其他设置。

两个宿主的写入策略不同，这是它们的文件归属决定的：

- `~/.codex/hooks.json` 由本工具独占。已存在就停止，不合并、不覆盖。Codex 也支持在 `config.toml` 里内联声明同一个钩子，但**两处都写会被加载两次**，导致重复通知，所以本工具只用 `hooks.json`。
- `~/.claude/settings.json` 与其他设置共享，因此只能合并写入。安装前会备份，写入后会逐项验证：除了本工具新增的那一条 Hook，文件其余部分必须完全一致，否则不落盘。

### 验证源码

安装任何内容前，先运行离线验证：

```sh
./scripts/v0-personal/validate-offline.sh
```

它会以 Debug 和 Release 模式构建 Helper，运行 3 个 suite 中的 28 个测试，使用假 HOME 演练两个宿主的安装与回滚，验证 Claude Code 设置合并不会改动无关键与无关 Hook，使用 Keychain 和网络替身检查中性 Hook 行为，并扫描公共源码边界。它不会使用真实 Telegram、真实凭据或真实的 `~/.claude/settings.json`。

### 在实测 Mac 上安装

运行每一步前都应先审查命令。设置流程会修改本机 Application Support 文件、两个 Keychain 项；只有通过测试闸门后，才会创建用户级 Hook。

#### 1. 只读预检

```sh
./scripts/v0-personal/manage.sh plan
```

`runtime-preflight` 必须是 `ready`。`hook-codex-preflight` 为 `ready` 表示可以独占创建；`hook-claude-preflight` 为 `ready-by-merge` 或 `ready-by-creation` 表示可以安全合并。出现 `blocked-` 开头的结果就停止。

#### 2. 安装自有运行时

```sh
./scripts/v0-personal/manage.sh install-runtime
```

这一步会构建 Release Helper，把 Helper 和 wrapper 安装到当前用户的 Application Support 目录，并记录私有的 owner、文件模式和 SHA-256 状态。两个宿主共用这一份运行时。

#### 3. 从 1Password 导入凭据

传入 1Password 引用，不要传入秘密本身：

```sh
./scripts/v0-personal/manage.sh configure \
  'op://<vault>/<item>/<bot-token-field>' \
  'op://<vault>/<item>/<chat-target-field>'
```

`manage.sh` 会执行 `op read`，并通过标准输入把每个值传给已安装的 Helper。两个值会存入两个精确的 macOS Keychain Generic Password 项，不会写入本仓库、环境文件、命令参数或本地诊断状态。两个宿主共用这一组凭据。

#### 4. 设置设备标识（可选，多机时推荐）

```sh
./scripts/v0-personal/manage.sh set-device 'MacBook'
```

标识最长 24 个字符，必须是单行、首尾无空格。设置后所有通知的首行变成「宿主 标识 本轮已结束」。不设置就保持只显示宿主名。用 `clear-device` 可以撤销。

#### 5. 发送一条固定测试消息

```sh
./scripts/v0-personal/manage.sh test
```

- 如果结果是 `test: accepted`，可以继续。
- 如果结果是 `test: result_unknown`，先检查 Telegram。只有明确看到那条固定配置测试消息时，才可以记录独立的“用户可见”证据：

  ```sh
  ./scripts/v0-personal/manage.sh confirm-test-visible \
    --after-result-unknown \
    --confirm-exact-test-message-visible
  ```

- 如果结果是拒绝、缺少配置或本地故障，请停止并排查；不要改写结果含义，也不要自动重试。

#### 6. 安装根 Stop Hook

按需要选择一个或两个宿主。只有存在安全测试证据时命令才会继续，两条路径都会创建超时为三秒的 `Stop` command Hook。

```sh
./scripts/v0-personal/manage.sh install-hook codex
```

```sh
./scripts/v0-personal/manage.sh install-hook claude
```

Claude Code 这条会先备份 `~/.claude/settings.json`，并把备份路径打印出来。重复执行是幂等的，只会报告 `hook-claude: already installed`。

#### 7. 让宿主加载 Hook

- **Codex**：找到 Codex 的 Hook 审核界面，检查唯一的 `Stop` command 及其已安装 wrapper，然后手工信任。设置脚本不会修改 Codex 的私有信任数据。入口随版本变化：CLI 用 `/hooks`；桌面版在 **Settings → Hooks**（列表为空时先点 *Reload hooks*，然后在 *User config* 下面点 *Trust*）。信任绑定的是命令内容的哈希，所以命令字符串一旦变化就要重新信任。
- **Claude Code**：没有单独的信任步骤，重启 Claude Code 即可加载。每个会话在启动时读取一次 Hook 配置。

#### 8. 检查安全状态

```sh
./scripts/v0-personal/manage.sh check
```

预期类别是：

```text
runtime: installed
credentials: configured
device: MacBook
hook-codex: installed
hook-claude: installed
```

没设标识时 `device:` 显示 `unset`。只装了一个宿主时，另一个会显示 `missing`，这是正常的；两个都 `missing` 时 `check` 返回非零。这些类别只确认自有本地文件和凭据格式，不确认 Codex 信任状态，也不能证明 Telegram 已经送达。

### 更新到新版本

拉取新代码后，一条命令完成全部更新：

```sh
git pull
./scripts/v0-personal/upgrade-here.sh
```

`upgrade-here.sh` 依次执行离线验证、原地升级、按 `hw.model` 自动命名本机、状态检查，最后发一条验证通知。它存在的理由是让多机更新变成一条短命令，而不是一段需要正确转义的 shell——那种形式一经转手就会出错。想指定别的标识就传参数：`./scripts/v0-personal/upgrade-here.sh 'Studio'`。

只想单独重建运行时的话：

```sh
./scripts/v0-personal/manage.sh upgrade-runtime
```

它只替换 Helper 和 wrapper 这两个自有可执行文件，并重新记录哈希。凭据、设备标识、去重记录、测试凭证和两个宿主的 Hook 全部保留，**不需要重启，也不需要在 Codex 里重新信任**——Hook 指向的 wrapper 路径没有变化。

构建失败或任何一步出错时，原来的运行时会被原样恢复，不会留下半新半旧的状态。如果之前的运行时已经被改动过，升级会照常进行并报告 `previous-runtime: drifted`——用一份全新构建覆盖掉，正是修复方式。

只有 Hook 本身的写法发生变化时（比如超时秒数改了），才需要重新安装 Hook；`upgrade-runtime` 不碰 Hook。

### 卸载

只移除 Claude Code 那一条 Hook，保留运行时和 Codex Hook：

```sh
./scripts/v0-personal/manage.sh uninstall-hook claude
```

它同样会先备份 `~/.claude/settings.json`，并且只删除本工具那一条，其余设置原样保留。

默认卸载会删除两个宿主的 Hook、Helper 和 wrapper：

```sh
./scripts/v0-personal/manage.sh uninstall
```

它会保留两个 Keychain 项和匿名 attempt markers。

显式 purge 还会删除这两个精确 Keychain 项和自有个人状态：

```sh
./scripts/v0-personal/manage.sh uninstall --purge --confirm-purge
```

两条路径都会在删除前检查 owner、文件类型、模式和已记录哈希。只要某个自有目标被修改或所有权证据缺失，卸载就会在删除任何东西之前停止，共享的 `~/.claude/settings.json` 也不会被动过。Hook 文件删除后，Codex 中可能仍保留一个已经失效的信任记录；Claude Code 需要重启才会卸载 Hook。

### 隐私和投递限制

- Telegram 只会收到固定状态、来源名称、你自己设置的设备标识、作为项目显示名的有界路径最后一段或兜底名称，以及本地时间。
- 设备标识永远不会自动从机器名推导，避免把 macOS 默认命名里的真实姓名发出去。
- “安全项目名”只表示结构受限，不代表语义脱敏；一个格式有效但敏感的目录名仍可能被发送。
- 磁盘上的 attempt marker 只包含 schema 版本和领取时间；文件名包含 SHA-256 摘要，不包含原始宿主身份。
- 运行时投递结果不会持久化；`check` 无法报告此前自动请求是已接受、已拒绝还是结果未知。
- 正常运行时，Bot Token 和聊天目标保存在 macOS Keychain 中。
- 每个有效轮次最多启动一次本地尝试。Telegram 不提供客户端幂等键，因此请求开始后的超时或断线可能无法判断结果。
- 结果未知时不会自动重试。
- 匿名 claim 会在凭据和网络检查前写入；失败后该轮次不会重试，attempt markers 也不会自动清理。
- Wrapper 和 Helper 在 Hook 路径上保持静默，并始终向宿主返回中性结果。
- 每个宿主的每个会话各自触发：同时开着多个窗口会收到多条通知。

### 文档

- [架构](documentation/architecture.md)
- [关键流程](documentation/flows.md)
- [权限](documentation/permissions.md)
- [配置与秘密](documentation/variables.md)
- [测试覆盖](documentation/tests.md)
- [首次配置指南](documentation/first-time-setup.md)
- [Hook 自动化](documentation/automation.md)
- [产品简述](BRIEF.md)
- [个人版 PRD](iterations/v0-personal/PRD.md)
- [Antigravity 双 Mac 交接要求](ANTIGRAVITY-HANDOFF.md)

### Antigravity.app 个人版补充（Mac mini 已验证）

本仓库现同时包含独立的 **`Antigravity.app`（2.0 桌面端）** 本轮结束通知器（[AntigravityNotifier.swift](Sources/TaskMonitorCore/Personal/AntigravityNotifier.swift)、[AntigravityNotifierHelper](Sources/AntigravityNotifierHelper/main.swift)、[scripts/v0-antigravity/manage.sh](scripts/v0-antigravity/manage.sh)），与 Codex / Claude Code 个人版完全隔离：

- **通知文案**：`Antigravity 本轮已结束` + 安全项目名或 `无本地项目` + `设备：{Mac mini 或 MacBook}` + 本地时间。
- **已验证环境（Mac mini）**：macOS `27.2`（`26B123`）、Apple Silicon（`arm64`）、`Antigravity.app 2.32.1`、Swift `6.4.2`（`Antigravity IDE 2.5.5` 与 `agy 1.5.9` 未实测支持）。
- **独立隔离**：独立运行时目录 `~/Library/Application Support/Antigravity Telegram Notifier/`、独立 Keychain service `com.hugh.antigravity-telegram-notifier.v0-personal`、以及 `~/.gemini/config/hooks.json` 下的 `"antigravity-telegram-notifier"` 键（支持新建或安全合并并保留已有 Hook）。
- **事件语义与边界**：
  - 仅在 `NO_TOOL_CALL`、`fullyIdle == true`、`continuationActive == false` 且本地状态识别为非子代理根会话时尝试发送一次；`fullyIdle == false`、报错、取消或达到步数上限不误报。
  - 因为实测 `Stop.executionNum` 每轮重置为 `0` 且无官方 `isSubagent` 字段，Hook 同时挂载了不发 Telegram 的 `SessionStart` 与 `PreInvocation`，用每轮起始 `initialNumSteps` 区分连续多轮，并用首次 `PreInvocation(invocationNum == 0)` 时 `initialNumSteps == 0` 的实测特征抑制子代理（安装前已打开的老会话不触发新 Hook）。
- **离线验证与安装命令**：

  ```sh
  ./scripts/v0-antigravity/validate-offline.sh
  ./scripts/v0-antigravity/manage.sh plan --device "MacBook"
  ./scripts/v0-antigravity/manage.sh install-runtime --device "MacBook"
  ./scripts/v0-antigravity/manage.sh configure 'op://<vault>/<item>/<bot-token-field>' 'op://<vault>/<item>/<chat-target-field>'
  ./scripts/v0-antigravity/manage.sh test
  ./scripts/v0-antigravity/manage.sh install-hook
  ./scripts/v0-antigravity/manage.sh check
  ```

- **卸载**：`./scripts/v0-antigravity/manage.sh uninstall`（仅移除自身 Hook 条目与运行时），`--purge --confirm-purge` 一并清除 Antigravity Keychain 项与匿名状态。

### 别人想装的话

**推荐做法：把仓库地址交给你自己的 AI 助手，让它读完再带你装。** 这个仓库是照着「AI 读得懂」来写的：

1. 让它先跑一次环境自检，一条命令就能知道缺什么、以及每一项该怎么补：

   ```sh
   ./scripts/v0-personal/manage.sh doctor
   ```

   它是只读的，不会改任何东西，输出 `findings: 0` 就表示环境齐了。

2. 建 Telegram bot、拿聊天目标 ID、存进 1Password，照 [首次配置指南](documentation/first-time-setup.md) 走，里面也列了常见报错和对应原因。

3. 然后照下面的安装步骤逐条执行。

本仓库是源码归档，不是发行版。它可以照着装，但请先看清楚这些**硬性前提**——缺任何一条都装不起来：

| 前提 | 说明 |
| --- | --- |
| macOS + Apple Silicon | 只在上表两台机器上实测过，Intel、Windows、Linux 均未验证 |
| Xcode Command Line Tools + Swift 6 | 需要本地从源码构建，没有预编译二进制，也没有签名或公证 |
| **1Password CLI（`op`）** | **硬依赖，没有替代路径。** `configure` 只接受 `op://` 引用，这是刻意的：秘密不进命令行参数、不进文件、不进日志。没有 1Password 就无法完成配置 |
| 自己的 Telegram Bot | 需要自己找 BotFather 建 bot，并拿到聊天目标 ID |

安装是一套需要逐条审查的手动流程（预检 → 装运行时 → 导入凭据 → 测试 → 装钩子 → 在宿主里信任）。这不是「下载即用」的产品，作者也不为其他人的机器提供支持承诺。

仓库名保留了 `Codex Telegram Notifier` 这个最初的名字。Keychain 项名、Application Support 目录名都基于它，改名会让已有安装找不到凭据，因此刻意不改。

### 许可证

本项目采用 MIT 许可证，详见 [LICENSE](LICENSE)。

---

## English

This is a small, source-only personal completion reminder supporting both Codex and Claude Code, installable on several Macs of your own. After a supported user-started root turn reaches `Stop`, it tries once to send a short Telegram message:

```text
Codex 本轮已结束

项目：{safe project name or 无本地项目}
时间：{local time}
```

With a device label set, the first line also names the machine:

```text
Claude Code Mac mini 本轮已结束

项目：{safe project name or 无本地项目}
时间：{local time}
```

The first line names the host, so both can be enabled at once while sharing one Bot and one pair of Keychain credentials; the optional device label then separates several machines at a glance.

The device label is **always set by hand** and never derived from the machine name: macOS names a Mac "<real name>'s MacBook" by default, which must not reach Telegram.

`Stop` means that the supported turn ended. It does not prove that the user's business goal succeeded.

### Scope

This repository archives the source, tests, setup method, and safety boundaries of the working personal version. It is not:

- a signed or notarized binary release;
- a supported installer for other people or Macs;
- a menu bar app, task dashboard, history viewer, or remote-control tool;
- compatible with another Hook that automatically continues the host after a root `Stop`;
- a guarantee of delivery or absolute exactly-once behavior.

Only the following environment has been tested:

| Component | Tested value |
| --- | --- |
| macOS | 26.5.2 (`25F84`) |
| Hardware | Apple Silicon (`arm64`); verified on both a MacBook Air (M1) and a Mac mini |
| Codex compatibility baseline | Desktop 26.730.61639 (bundled core 0.147.0-alpha.1.2); previously verified on Desktop 0.145.0-alpha.30 |
| Claude Code compatibility baseline | Desktop app, `Stop` Hook payload carrying `prompt_id` |
| Swift | 6.3.3 |
| 1Password CLI | 2.32.1 |
| jq | `/usr/bin/jq` (system-provided; required only by the Claude Code install path) |

The Swift package declares macOS 13 as its deployment target, but that declaration is not a compatibility claim. Other macOS, Codex, Claude Code, Swift, or hardware versions have not been verified.

The offline validator does not invoke `codex --version` or `claude --version`, and does not depend on any host CLI found on `PATH`.

### How It Works

1. The host's root `Stop` Hook invokes the same small shell wrapper. Codex requires manual review and trust; Claude Code only needs a restart.
2. The wrapper gives the Helper a bounded execution window and always returns neutral `{}` output to the host.
3. The Helper accepts only `hook_event_name = Stop` with `stop_hook_active` not `true` and a valid round identity. Root provenance comes from the installed Hook context; the Helper does not independently authenticate the caller.
4. The round identity is host-specific: Codex uses `turn_id`, Claude Code uses `prompt_id`. The Helper hashes the length-separated `session_id + round identity` and atomically claims one anonymous marker. The two hosts use separate hash namespaces.
5. It reads two exact credentials from macOS Keychain and makes one bounded Telegram `sendMessage` request.
6. Missing configuration, malformed input, duplicate events, Telegram rejection, timeout, or local failure never blocks or continues the host.

The product does not read session-record paths, prompts, answers, tool content, host private databases, private logs, or UI pixels.

### Prerequisites

- The tested environment above.
- Swift 6 and Xcode Command Line Tools.
- A Telegram Bot and chat target owned by you.
- 1Password CLI (`op`) with both values stored as concealed fields.
- No existing notifier support directory.
- For the Codex Hook: no existing `~/.codex/hooks.json`.
- For the Claude Code Hook: `~/.claude/settings.json` may already exist and hold unrelated settings.

The two hosts are written differently because they own their files differently:

- `~/.codex/hooks.json` is owned exclusively by this tool. An existing file is a stop condition; it is never merged or overwritten. Codex also accepts the same Hook inline in `config.toml`, but declaring it in **both places loads it twice** and produces duplicate notifications, so this tool uses `hooks.json` only.
- `~/.claude/settings.json` is shared with unrelated settings, so it can only be merged. The file is backed up first, and the merged result is verified entry by entry: apart from the one Hook this tool adds, every other part of the document must be identical or nothing is written.

### Validate the Source

Run the offline validation before installing anything:

```sh
./scripts/v0-personal/validate-offline.sh
```

It builds the Helper in debug and release modes, runs 28 tests in 3 suites, exercises fake-HOME installation and rollback paths for both hosts, proves the Claude Code settings merge leaves unrelated keys and unrelated hooks untouched, uses Keychain and network doubles, checks neutral Hook behavior, and scans the public source boundary. It does not use real Telegram, real credentials, or the real `~/.claude/settings.json`.

### Install on the Tested Mac

Review each step before running it. The setup changes local Application Support files, two Keychain items, and—only after the test gate—user-level Hooks.

#### 1. Read-only preflight

```sh
./scripts/v0-personal/manage.sh plan
```

`runtime-preflight` must be `ready`. `hook-codex-preflight: ready` means the exclusive file can be created; `hook-claude-preflight: ready-by-merge` or `ready-by-creation` means the shared file can be merged safely. Any `blocked-` result is a stop condition.

#### 2. Install the owned runtime

```sh
./scripts/v0-personal/manage.sh install-runtime
```

This builds the release Helper, installs the Helper and wrapper under the current user's Application Support directory, and records private owner, mode, and SHA-256 state. Both hosts share this one runtime.

#### 3. Import credentials from 1Password

Pass 1Password references, not secret values:

```sh
./scripts/v0-personal/manage.sh configure \
  'op://<vault>/<item>/<bot-token-field>' \
  'op://<vault>/<item>/<chat-target-field>'
```

`manage.sh` runs `op read` and pipes each value through standard input to the installed Helper. The values are stored in two exact macOS Keychain Generic Password items. They are not written to this repository, an environment file, a command argument, or local diagnostic state. Both hosts share these credentials.

#### 4. Set a device label (optional, recommended with several machines)

```sh
./scripts/v0-personal/manage.sh set-device 'MacBook'
```

The label is at most 24 characters on a single line with no surrounding whitespace. Once set, every notification starts with "<host> <label> 本轮已结束". Without it, only the host is named. `clear-device` removes it.

#### 5. Send one fixed test message

```sh
./scripts/v0-personal/manage.sh test
```

- If the result is `test: accepted`, continue.
- If the result is `test: result_unknown`, first check Telegram. Only if the exact fixed configuration-test message is visible may you record that separate user-visible evidence:

  ```sh
  ./scripts/v0-personal/manage.sh confirm-test-visible \
    --after-result-unknown \
    --confirm-exact-test-message-visible
  ```

- For rejection, missing configuration, or local failure, stop and diagnose. Do not reinterpret the result or retry automatically.

#### 6. Install the root Stop Hook

Choose one or both hosts. Each command runs only after safe test evidence exists, and both create one `Stop` command Hook with a three-second Hook timeout.

```sh
./scripts/v0-personal/manage.sh install-hook codex
```

```sh
./scripts/v0-personal/manage.sh install-hook claude
```

The Claude Code path backs up `~/.claude/settings.json` first and prints the backup path. Repeating it is idempotent and only reports `hook-claude: already installed`.

#### 7. Let the host load the Hook

- **Codex**: open Codex's Hook review surface, inspect the single `Stop` command and its installed wrapper, then trust it manually. The setup script does not modify Codex private trust data. The entry point differs by version: `/hooks` in the CLI; **Settings → Hooks** in the desktop app (press *Reload hooks* if the list is empty, then *Trust* under *User config*). Trust is bound to a hash of the command, so a changed command string has to be trusted again.
- **Claude Code**: there is no separate trust step; restart Claude Code to load it. Each session reads the Hook configuration once at startup.

#### 8. Check safe status

```sh
./scripts/v0-personal/manage.sh check
```

The expected categories are:

```text
runtime: installed
credentials: configured
device: MacBook
hook-codex: installed
hook-claude: installed
```

`device:` reads `unset` when no label is set. With only one host installed the other reads `missing`, which is expected; `check` returns non-zero only when both are `missing`. These categories confirm owned local files and credential shape. They do not confirm Codex trust state or prove Telegram delivery.

### Update to a New Version

After pulling new code, one command does the whole update:

```sh
git pull
./scripts/v0-personal/upgrade-here.sh
```

`upgrade-here.sh` runs the offline validation, upgrades the runtime in place, names this Mac from `hw.model`, checks status, and sends one verification notification. It exists so that updating several machines is one short command rather than a block of quoted shell, which breaks as soon as anything re-quotes it. Pass a label to override the name: `./scripts/v0-personal/upgrade-here.sh 'Studio'`.

To rebuild only the runtime:

```sh
./scripts/v0-personal/manage.sh upgrade-runtime
```

It replaces only the two owned executables and re-records their hashes. Credentials, the device label, attempt markers, test evidence and both hosts' Hooks are all retained, and **no restart and no renewed Codex trust are needed** — the Hooks call the same wrapper path as before.

If the build fails, or any step goes wrong, the previous runtime is restored exactly as it was; a half-upgraded state is never left behind. If the installed runtime had already drifted, the upgrade proceeds and reports `previous-runtime: drifted` — overwriting it with a fresh build is the repair.

Only a change to the Hook contract itself (a different timeout, for example) requires reinstalling the Hook; `upgrade-runtime` never touches it.

### Uninstall

Remove only the Claude Code entry, keeping the runtime and the Codex Hook:

```sh
./scripts/v0-personal/manage.sh uninstall-hook claude
```

It also backs up `~/.claude/settings.json` first and removes only this tool's entry, leaving every other setting in place.

Default uninstall removes both hosts' Hooks, the Helper, and the wrapper:

```sh
./scripts/v0-personal/manage.sh uninstall
```

It intentionally retains the two Keychain items and anonymous attempt markers.

Explicit purge also deletes those two exact Keychain items and the owned personal state:

```sh
./scripts/v0-personal/manage.sh uninstall --purge --confirm-purge
```

Both paths verify ownership, file type, mode, and recorded hashes before removal. If an owned target has changed or ownership evidence is missing, uninstall stops before deleting anything and the shared `~/.claude/settings.json` is left untouched. An inert Codex trust record may remain after the Hook file is removed; Claude Code unloads its Hook on restart.

### Privacy and Delivery Limits

- Telegram receives only the fixed status, the host name, the device label you chose yourself, a bounded final path component used as the project display name or the fallback, and local time.
- The device label is never derived from the machine name, so a macOS default containing a real name cannot leak.
- “Safe project name” means structurally bounded, not semantically redacted. A valid but sensitive directory name could still be sent.
- The on-disk attempt marker contains only a schema version and claim time; its filename contains a SHA-256 digest, not the raw host identities.
- Runtime delivery results are not persisted; `check` cannot report whether a prior automatic request was accepted, rejected, or ambiguous.
- The Bot Token and chat target remain in macOS Keychain during normal use.
- One valid round starts at most one local attempt. Telegram provides no client idempotency key, so a timeout or connection loss after a request starts can be ambiguous.
- Ambiguous results are not retried automatically.
- The anonymous claim is written before credential and network checks. A failed attempt is not retried for that round, and attempt markers have no automatic retention cleanup.
- The wrapper and Helper remain silent on Hook paths and always return neutral output to the host.
- Every session of every host fires independently: several open windows produce several notifications.

### Documentation

- [Architecture](documentation/architecture.md)
- [Load-bearing flows](documentation/flows.md)
- [Permissions](documentation/permissions.md)
- [Configuration and secrets](documentation/variables.md)
- [Test coverage](documentation/tests.md)
- [First-time setup](documentation/first-time-setup.md)
- [Hook automation](documentation/automation.md)
- [Product brief](BRIEF.md)
- [Personal iteration PRD](iterations/v0-personal/PRD.md)
- [Antigravity dual-Mac handoff](ANTIGRAVITY-HANDOFF.md)

### Antigravity.app Personal Notifier (Verified on Mac mini)

This repository also includes a separate **`Antigravity.app` (2.0 desktop)** end-of-turn notifier ([AntigravityNotifier.swift](Sources/TaskMonitorCore/Personal/AntigravityNotifier.swift), [AntigravityNotifierHelper](Sources/AntigravityNotifierHelper/main.swift), [scripts/v0-antigravity/manage.sh](scripts/v0-antigravity/manage.sh)), fully isolated from the Codex and Claude Code notifier:

- **Message format**: `Antigravity 本轮已结束` + safe project name or `无本地项目` + `设备：{Mac mini or MacBook}` + local time.
- **Verified environment (Mac mini)**: macOS `27.2` (`26B123`), Apple Silicon (`arm64`), `Antigravity.app 2.32.1`, Swift `6.4.2` (`Antigravity IDE 2.5.5` and `agy 1.5.9` are unverified).
- **Isolation**: separate runtime `~/Library/Application Support/Antigravity Telegram Notifier/`, separate Keychain service `com.hugh.antigravity-telegram-notifier.v0-personal`, and `"antigravity-telegram-notifier"` inside `~/.gemini/config/hooks.json` (safely merges and preserves existing hooks).
- **Event semantics & boundaries**:
  - Notifies only when `terminationReason == "NO_TOOL_CALL"`, `fullyIdle == true`, `continuationActive == false`, and local state identifies a non-subagent root conversation (`fullyIdle == false`, errors, cancellations, and step limits are ignored).
  - Because `Stop.executionNum` resets to `0` each turn and Antigravity exposes no explicit `isSubagent` field, auxiliary non-notifying `SessionStart` and `PreInvocation` hooks track per-round `initialNumSteps` and suppress subagents observed to start at `initialNumSteps == 0` on `invocationNum == 0` (already-open conversations before installation do not pick up the new hook).
- **Offline validation & setup**:

  ```sh
  ./scripts/v0-antigravity/validate-offline.sh
  ./scripts/v0-antigravity/manage.sh plan --device "MacBook"
  ./scripts/v0-antigravity/manage.sh install-runtime --device "MacBook"
  ./scripts/v0-antigravity/manage.sh configure 'op://<vault>/<item>/<bot-token-field>' 'op://<vault>/<item>/<chat-target-field>'
  ./scripts/v0-antigravity/manage.sh test
  ./scripts/v0-antigravity/manage.sh install-hook
  ./scripts/v0-antigravity/manage.sh check
  ```

- **Uninstall**: `./scripts/v0-antigravity/manage.sh uninstall` removes only its own Hook key and runtime; `--purge --confirm-purge` also deletes the Antigravity Keychain items and anonymous state.

### If Someone Else Wants to Run It

**The recommended path is to hand this repository to your own AI assistant and let it walk you through the install.** The repository is written to be legible to one:

1. Have it run the environment report first. One command names everything missing and its remedy:

   ```sh
   ./scripts/v0-personal/manage.sh doctor
   ```

   It is read-only and changes nothing; `findings: 0` means the machine is ready.

2. Creating the Telegram bot, finding the chat target and storing both in 1Password are covered in the [first-time setup guide](documentation/first-time-setup.md), together with the errors people actually hit and what each one means.

3. Then follow the install steps below.

This repository is a source archive, not a release. It can be followed, but these are **hard prerequisites** — miss any one and the install cannot complete:

| Prerequisite | Note |
| --- | --- |
| macOS on Apple Silicon | Verified only on the two machines in the table above. Intel, Windows and Linux are unverified |
| Xcode Command Line Tools + Swift 6 | Everything is built locally from source; there is no prebuilt, signed or notarized binary |
| **1Password CLI (`op`)** | **A hard dependency with no alternative path.** `configure` accepts only `op://` references, deliberately: secrets never become command arguments, files or log lines. Without 1Password the configuration step cannot be completed |
| Your own Telegram Bot | Create it with BotFather yourself and obtain your chat target |

Installation is a manual, review-each-step procedure (preflight, runtime, credentials, test, Hook, trust in the host). It is not a download-and-run product, and the author offers no support commitment for anyone else's machine.

The repository keeps its original `Codex Telegram Notifier` name. The Keychain item names and the Application Support directory derive from it, so renaming would strand existing installations; it is left alone on purpose.

### License

MIT. See [LICENSE](LICENSE).
