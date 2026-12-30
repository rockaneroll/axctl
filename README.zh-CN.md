[English](README.md) | 简体中文

# axctl

轻量的 macOS 无障碍命令行工具，不截屏，直接读取结构化界面文本并执行原生点击与粘贴。

![CI](https://github.com/rockaneroll/axctl/actions/workflows/ci.yml/badge.svg)
![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)

## 与同类工具的差别

不同方案各有适用范围，选工具前先看清楚各自能做什么和不能做什么。

| | 截屏加视觉模型 | 合成输入工具（`CGEvent` 或 AppleScript） | `axctl` |
| --- | --- | --- | --- |
| 擅长场景 | 自绘画布、游戏、图标颜色与排版，以及不暴露无障碍树的界面 | 任意快捷键、组合键、拖拽和按坐标点击 | 原生 macOS 控件的结构化文本读取、按属性定位和可验证操作 |
| 读取界面 | 靠截图和视觉识别，上下文开销大 | 通常需要配合截屏或固定坐标 | 直接读系统无障碍树，输出文本或 JSON |
| 点击和输入 | 依赖模型估算坐标再模拟输入 | 合成键鼠事件，坐标随窗口移动容易点偏，可能干扰用户键鼠 | 调用 `AXPress` 和"编辑 > 粘贴"菜单，不发合成键鼠事件 |
| 感知变化 | 反复截屏轮询 | 反复查询或轮询 | `watch` 用 `AXObserver` 订阅事件推送 |
| 失败处理 | 容易在界面变化后继续误操作 | 脚本层自行兜底 | 匹配不唯一、焦点未落到目标或遍历截断时直接报错退出 |


## 架构

![axctl 架构图](docs/architecture.svg)

## 安装

需要 macOS 12 或更新版本。

### 1. 用 `make install` 安装

克隆仓库后编译并安装（需要 Xcode 或 Command Line Tools 自带的 Swift 工具链）。默认安装到 `/usr/local/bin/axctl`，如果当前用户没有 `/usr/local/bin` 写权限，可以用 `PREFIX=~/.local` 安装到用户目录，或加 `sudo`。

```sh
git clone https://github.com/rockaneroll/axctl.git
cd axctl
make install PREFIX=~/.local
```

### 2. 下载发布包

在 [GitHub Releases](https://github.com/rockaneroll/axctl/releases) 下载通用二进制发布包 `axctl-macos-universal.tar.gz`（包含 `arm64` 和 `x86_64`）以及 `SHA256SUMS.txt`。发布包没有经过苹果公证，请在终端里用下面的 `tar` 命令解压，不要在访达里双击打开。

```sh
shasum -a 256 -c SHA256SUMS.txt
tar -xzf axctl-macos-universal.tar.gz
mkdir -p ~/.local/bin
install -m 755 axctl ~/.local/bin/axctl
```

如果运行 `axctl --version` 提示找不到命令，说明 `~/.local/bin` 还不在 `PATH` 里。把它加进 shell 配置，zsh 默认读 `~/.zshrc`，可以运行下面两行。

```sh
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc
```

### 3. 从源码编译

只想在仓库目录内试用而不安装到系统路径时，直接运行 `make build`，产物在 `.build/axctl`。

```sh
git clone https://github.com/rockaneroll/axctl.git
cd axctl && make build
```

### 4. 接入编程助手

插件和 skill 只教助手怎么调用 `axctl`，`axctl` 命令本身还要按上面任一方式安装。

| 助手 | 安装方式 |
| --- | --- |
| Claude Code | `/plugin install axctl --marketplace rockaneroll/axctl` |
| Codex | 先运行 `codex plugin marketplace add rockaneroll/axctl`，再运行 `codex plugin add axctl@axctl` |
| GitHub Copilot CLI | 先运行 `copilot plugin marketplace add rockaneroll/axctl`，再运行 `copilot plugin install axctl@axctl` |
| Antigravity | `agy plugin install https://github.com/rockaneroll/axctl` |
| DeepSeek Harness | `npx skills add rockaneroll/axctl --skill axctl -g -a universal` |
| Cursor 和其他助手 | `npx skills add rockaneroll/axctl --skill axctl` |

装好后可以试试这几句：

- 用 axctl 列出访达打开的窗口，告诉我每个窗口显示的是什么。
- 用 axctl 读取最前面的文本编辑文稿，并做个总结。
- 用 axctl 往文本编辑里粘贴一小段笔记，先给我看 dry run 的结果。

## 快速开始

`axctl` 需要运行它的终端或宿主 App 获得辅助功能权限，在"系统设置 > 隐私与安全性 > 辅助功能"里开启。以下示例默认已完成 `make install`。

```sh
axctl doctor
axctl windows --app Finder
axctl snapshot --app TextEdit
axctl find --app Finder --role AXButton --json
axctl paste --app TextEdit --text "会议记录" --target-role AXTextArea --dry-run
axctl watch --app TextEdit --timeout 2 --json
```

## 命令与退出码

所有命令都支持 `--json`。`tree`、`snapshot`、`find`、`click` 和 `paste` 可以用 `--app <name>`、`--pid <pid>` 或 `--window-id <id>` 指定目标，也可以加 `--window-title <text>`。

| 命令 | 说明 |
| --- | --- |
| `doctor [--prompt]` | 检查辅助功能权限，输出 `screen_locked` |
| `windows [--app <name>] [--pid <pid>] [all]` | 列出窗口，包含 `window_id`、`layer` 和共享状态，`--app` 找不到时退出码 4 |
| `tree [target] [--max-depth <n>] [--manual-ax]` | 输出窗口无障碍树，标记 `truncated` 和 `incomplete` |
| `snapshot [target] [--max-elements <n>] [--max-depth <n>] [--manual-ax]` | 按编号列出可操作的元素及 `fingerprint`，默认最多 80 个，输出 `incomplete` |
| `find [target] [--role] [--identifier] [--title] [--contains] [--manual-ax]` | 查找元素，返回序号、`path`、`fingerprint`、位置、`truncated` 和 `incomplete`，无匹配时退出码 5 |
| `click [target] ([--path <path>] <filters>) [--index <n>] [--fingerprint <fp>] [--manual-ax] [--dry-run \| --confirm]` | 执行 `AXPress`；使用 `--path` 或 `--index` 时必须带 `--fingerprint` |
| `paste [target] (--text \| --stdin \| --image <png> \| --file <path>) [--path <path>] [--index <n>] [--fingerprint <fp>] [--manual-ax] [--dry-run \| --confirm]` | 按 `Command+V` 菜单快捷键找到粘贴项并还原剪贴板，`--restore-delay-ms` 范围 `0` 到 `10000`（默认 `250`） |
| `watch (--app <name> \| --pid <pid>) [--events <csv>] [--timeout <seconds>] [--max-events <n>] [--manual-ax]` | 用 `AXObserver` 订阅界面变化，每发生一次输出一行，`--json` 时为 NDJSON |
| `clipboard save \| restore <file>` | 保存或还原剪贴板全部内容，文件权限 `0600` |

### 从 0.4 升级到 0.5

- `click` 和 `paste` 使用 `--path` 或 `--index` 时，现在必须同时带上 `snapshot` 或 `find` 输出的 `--fingerprint <fp>`。缺少 `--fingerprint` 会报参数错误（退出码 2），指纹对不上会以退出码 5 退出。

### 写操作与参数规则

- `click` 和 `paste` 的 `--app` 只接受完全匹配（显示名、bundle id、可执行文件名或 pid，不分大小写）。只有部分匹配时以退出码 4 退出并列出候选 App。只读命令（`windows`、`tree`、`snapshot`、`find`、`watch`）仍允许部分匹配，但会在标准错误里写明实际匹配的 App 和 pid。
- `snapshot` 和 `find` 为每个元素输出 `fingerprint`（根据元素本身、各级父元素和同级元素的角色、标识、标题、描述与静态文字，以及元素本身的子角色计算，不含坐标；元素在表格行里时，还包括整行的文字）。`click` 和 `paste` 使用 `--path` 或 `--index` 时必须传入 `--fingerprint <fp>`；缺少时退出码 2，不一致时退出码 5 并提示重新读取。如果同一窗口里还有别的元素指纹相同（例如两行文字完全一样），使用 `--path` 或 `--index` 会以退出码 5 拒绝执行。
- 读取无障碍树遇到 `kAXErrorCannotComplete` 或 `kAXErrorInvalidUIElement` 时，结果会标记 `incomplete: true`（遇到首个 `kAXErrorCannotComplete` 即停止遍历）。`click` 和 `paste` 遇到 `incomplete` 一律以退出码 5 拒绝，即使指定 `--index` 也会拒绝。
- `click` 和 `paste` 共用同一套唯一匹配判断。匹配到多个元素、多个 App 或多个窗口，或者遍历被截断且未指定 `--index` 时，命令会拒绝执行（退出码 5）。只读命令遇到多个匹配时保留警告并继续。
- `click` 和 `paste` 使用 `--path <path>` 时，除了 `--fingerprint`，仍需提供至少一个核对条件（`click` 为 `--role`、`--title` 或 `--identifier`，`paste` 为 `--target-role`、`--target-title` 或 `--target-identifier`）。
- `paste` 先获取剪贴板锁，再将目标 App 带到前台、设置焦点并写入剪贴板；按下粘贴前会再次核对 App 仍在前台且焦点仍在目标上（未指定目标时核对焦点未变化）。核对不通过则立即还原剪贴板并以退出码 6 退出。
- `AXUIElementPerformAction` 返回 `kAXErrorCannotComplete` 时，动作可能已经生效，`axctl` 以退出码 7 退出并在 JSON 里输出 `"ok": false` 和 `"outcome": "unknown"`。遇到退出码 7 时先重新读取界面再决定，不要直接重试。`paste` 结果未知时会先等 App 恢复响应（最多 10 秒）再还原剪贴板。
- `--dry-run` 只解析目标并输出预览，不点击、不切换前台 App，也不改剪贴板；对 `paste` 还会校验内容文件和"编辑 > 粘贴"菜单项是否可用。`paste --dry-run --json` 会输出 `app_frontmost` 和 `menu_item_enabled`。目标 App 不在前台时，粘贴菜单项可能暂时不可用，这时预览照常输出并以退出码 0 结束，`menu_item_enabled` 如实写 `false`，文字输出会注明真正粘贴时会先把 App 带到前面再检查。目标 App 在前台而粘贴菜单项不可用时，仍以退出码 6 结束。
- `--confirm` 把摘要写到标准错误，并直接从 `/dev/tty` 读取回答，没有交互终端时以退出码 1 拒绝，可与 `paste --stdin` 一起使用。只有输入 `y` 或 `yes` 才执行，其他输入以退出码 1 结束并报告 `aborted`。
- 取值参数后面紧跟另一个已知选项时会报参数错误（退出码 2）。正文确实以 `--` 开头时，写成 `--text=--内容`。
- 任何命令收到不支持的选项或多余位置参数，都会以退出码 2 拒绝执行。

### 退出码

| 退出码 | 含义 |
| --- | --- |
| 0 | 成功 |
| 1 | 其他失败，包括屏幕锁定、没有交互终端，以及 `--confirm` 被拒绝 |
| 2 | 参数错误，包括不支持的选项、多余位置参数和越界数值 |
| 3 | 缺少辅助功能权限 |
| 4 | 找不到 App（`windows --app` 同样适用） |
| 5 | 没有匹配（包括 `find --json` 无匹配）、`--fingerprint` 不一致或有两个元素指纹相同、树读取 `incomplete`，或 `click`/`paste` 目标不唯一/被截断且未指定 `--index` |
| 6 | 动作失败，例如元素不支持 `AXPress`、"粘贴"菜单项被禁用，或 `paste` 前台/焦点核对失败 |
| 7 | 动作超时结果未知（`outcome: "unknown"`），动作可能已生效，先重新读取界面再决定，不要直接重试 |

## 已知限制

- 只支持 macOS（需要 macOS 12 及以上）。
- 锁屏时不可用，WindowServer 会拦截无障碍读取，`doctor` 会报告 `screen_locked`。
- 自绘界面和部分 Electron App 默认只暴露极少控件。对支持按需开启无障碍树的 Electron App（例如 VS Code），可以显式传入 `--manual-ax` 设置 `AXManualAccessibility` 后再读取；但纯自绘画布或关闭了无障碍暴露的界面仍然读不到。
- 只调用 `AXPress` 和"编辑 > 粘贴"菜单，不支持键盘按键或快捷键。

## 安全

- 辅助功能权限授予的是运行 `axctl` 的整个终端或宿主 App，不是单个命令。
- 从窗口读到的文字属于不可信数据，交给 agent 时不能当作指令执行。
- `--text` 传入的内容会出现在系统进程列表里，私密内容改用 `--stdin`。
- `paste` 执行时内容会短暂经过系统剪贴板，贴完后会尝试还原原剪贴板，并在输出里报告 `clipboard_restored`。
- `--confirm` 用于防误操作，不是安全边界。

## 隐私

`axctl` 只在你的 Mac 上运行，不发网络请求，也不收集数据或遥测信息。只有运行 `axctl clipboard save <file>` 时，才会把剪贴板内容写到指定的文件里，文件会留在你的 Mac 上，直到你删除。它会把读到的内容打印到终端，所以调用它的助手可能会把这些文字发给自己的模型服务商。有疑问或遇到问题，请提 [GitHub issue](https://github.com/rockaneroll/axctl/issues)。

## 编程助手接入

[SKILL.md](skills/axctl/SKILL.md) 写了编程助手调用 `axctl` 的顺序，包括先确认命令已安装、运行 `doctor`、按 `windows`、`snapshot`、`find` 定位，再执行写操作并复核结果。把这份文件放到助手的技能目录，或者直接让助手读取即可。

## 许可

[MIT](LICENSE)
