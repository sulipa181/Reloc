# Reloc 维护手册

> 本仓库是 `Reukix/Reloc` 的本地维护分支。上游已于 2026-11-30 停止维护，本分支用于自行修复问题、适配新系统与构建验证。
>
> 上游仓库：https://github.com/Reukix/Reloc  
> 上游最后提交：`0c96a84`（docs: announce project discontinuation in READMEs）  
> 许可：AGPL-3.0-only

---

## 1. 维护目标与边界

这个分支只做三件事：

1. **修可复现的问题**：崩溃、编译失败、定位不生效、轨迹异常、导入导出失败。
2. **做兼容性适配**：iOS 升级导致的私有 API/ABI 变化、后台策略变化、权限流程变化。
3. **保留可回滚性**：每个修复尽量小、可单独回滚、有验证记录。

不承诺：

- 永久兼容未来 iOS；私有 `CoreAccessories` ABI 不受控。
- 绕过系统安全机制或为非法用途提供支持。
- 在没有 MFi 凭据和真机的情况下保证端到端定位生效。

---

## 2. 环境要求

| 工具 | 要求 | 说明 |
| --- | --- | --- |
| macOS | 建议当前稳定版 | 需要完整 Xcode，不是仅 Command Line Tools |
| Xcode | 15 或更高 | `xcodebuild -version` 必须能正常输出 |
| XcodeGen | 可选 | 修改 `project.yml` 后需要；`brew install xcodegen` |
| Git | 任意较新版本 | 用于分支与补丁管理 |
| 真机 | iOS 16+ | 协议链路验证必须真机 |
| MFi 凭据 | `certificate.p7b` + `identity.pk8` | 需自行合法持有；构建不需要，装好后在 App 内导入（见 §6.1） |

先跑环境检查：

```bash
./scripts/check-env.sh
```

---

## 3. 目录速查

```text
Reloc/
├── Reloc/
│   ├── Core/
│   │   ├── Swift/        # ViewModel、会话、NMEA、轨迹、持久化、后台保活
│   │   └── ObjC/         # 虚拟外设、iAP2 线格式、MFi 签名、socket、DER
│   ├── UI/               # SwiftUI 页面与共享组件
│   ├── Resources/        # 本地化、Assets、MFi 凭据目录
│   └── Info.plist
├── Reloc.xcodeproj/      # 已提交的 Xcode 工程
├── project.yml           # XcodeGen 配置（版本号、能力、依赖）
├── scripts/
│   ├── check-env.sh      # 环境检查
│   ├── build.sh          # 构建 app
│   └── package-ipa.sh    # 打包未签名 IPA
├── MAINTENANCE.md
└── README.md
```

关键模块职责见 [`Reloc-功能模块拆解.md`](../Reloc-功能模块拆解.md)（工作区根目录）。

---

## 4. 首次搭建

```bash
git clone https://github.com/Reukix/Reloc.git
cd Reloc
git switch maintenance   # 如果本地已有该分支
```

如果 `Reloc.xcodeproj` 缺失或 `project.yml` 有改动：

```bash
xcodegen generate
```

准备 MFi 凭据：

**从本分支起，凭据不再打包进 App。** 编译产物本身不含任何密钥，安装后在 App 内「设置 → MFi 凭据」导入即可（见 §6）。因此构建这一步无需放置凭据，也无需改动 `Resources/MFi/`。

如果只是想让构建产物内自带凭据（仅限自己使用、绝不分发），仍可沿用旧方式：

```text
Reloc/Resources/MFi/certificate.p7b
Reloc/Resources/MFi/identity.pk8
```

`.gitignore` 已排除 `Reloc/Resources/MFi/*`、`*.p7b`、`*.pk8` 等敏感文件。

---

## 5. 构建

### 5.1 Xcode GUI

1. 打开 `Reloc.xcodeproj`。
2. Scheme 选择 `Reloc`。
3. 选择真机或模拟器。
4. 真机运行需要签名配置；仅编译可用 `CODE_SIGNING_ALLOWED=NO`。

### 5.2 命令行构建

Debug + 真机 SDK：

```bash
./scripts/build.sh -c Debug -s iphoneos
```

Release + 真机 SDK：

```bash
./scripts/build.sh -c Release -s iphoneos
```

模拟器构建：

```bash
./scripts/build.sh -c Debug -s iphonesimulator
```

清理后重建 / 重新生成工程：

```bash
./scripts/build.sh -c Release -s iphoneos --clean
./scripts/build.sh -c Release -s iphoneos --regenerate
```

脚本默认关闭签名（`CODE_SIGNING_ALLOWED=NO`），产物在：

```text
build/DerivedData/Build/Products/<Configuration>-<sdk>/Reloc.app
```

如果需要正常签名构建，加 `--signed`，并确保 Xcode 已配置 Team/Provisioning。

**宏插件沙箱问题（受限环境必看）**

Swift 宏插件（`@State`、`@Observable` 等）由 `sandbox-exec` 启动。如果构建本身已经在沙箱内运行（CI 容器、受限终端、自动化代理），嵌套 `sandbox_apply` 会失败，表现是满屏：

```text
error: external macro implementation type 'SwiftUIMacros.StateMacro' could not be found
       for macro 'State()'; swift-plugin-server produced malformed response
```

这是环境问题，不是代码问题。`build.sh` 会自动探测：若 `sandbox-exec` 不可用，就自动追加 `-Xfrontend -disable-sandbox` 并打印提示。也可手动指定：

```bash
./scripts/build.sh -c Debug -s iphonesimulator --no-macro-sandbox
# 或用环境变量（package-ipa.sh 等下游脚本也认）
RELOC_NO_MACRO_SANDBOX=1 ./scripts/build.sh -c Release -s iphoneos
```

代价：宏插件不再受沙箱约束。只在自己可信的代码与 Apple 自带插件上这么做。

### 5.3 打包未签名 IPA

```bash
./scripts/package-ipa.sh
```

输出：

```text
build/Reloc-unsigned.ipa
```

也可以指定配置和输出路径：

```bash
./scripts/package-ipa.sh -c Release -o build/Reloc-1.0.7-unsigned.ipa
```

未签名 IPA 不能直接安装到非越狱设备；仅用于归档、静态检查或后续自行签名。

---

## 6. MFi 凭据

- `certificate.p7b`：PKCS#7 证书容器。
- `identity.pk8`：DER 编码的 PKCS#8 P-256 私钥。
- 两者必须匹配，且能被 `RLMFiSigner` 的签名-验签往返校验通过。
- 凭据属于敏感资产：不要提交、不要打进公开分发包、不要上传到网盘或 Issue。
- 如果缺少凭据，App 可以编译，但 iAP2/MFi 鉴权阶段会失败，定位不会生效。

### 6.1 运行时导入（本分支的默认方式）

凭据由用户在 App 内自行导入，构建产物不含密钥材料：

| 项目 | 实现 |
| --- | --- |
| 入口 | 设置页 → 「MFi 凭据」→ 导入凭据文件（`.p7b` / `.pk8`） |
| 存储位置 | `Application Support/Reloc/MFi/`（应用私有容器） |
| 备份 | 目录与文件均已标记 `isExcludedFromBackup`，不会进 iCloud/iTunes 备份 |
| 文件保护 | `completeUntilFirstUserAuthentication`，后台会话在首次解锁后仍可读取 |
| 分类 | 先看 PEM armor，再看扩展名，最后按文件名推断；无法判定则拒绝导入 |
| 校验 | 任意一半可先导入；两半齐全后由 `RLMFiSigner` 做配对校验，失败时只记录 `validationIssue`，不静默回退到内置凭据 |
| 上限 | 单文件 1 MB |

代码位置：

- `Reloc/Core/Swift/CredentialStore.swift`：`mfiCredentialStatus()`、`loadMFiSigner()`、`importMFICredential(from:)`、`removeImportedMFICredentials()`
- `Reloc/Core/Swift/RelocViewModel.swift`：`importMFICredentialFile(from:)`、`refreshMFICredentials()`
- `Reloc/UI/ConfigurationView.swift`：「MFi 凭据」区块
- `Reloc/UI/DocumentPickerSheet.swift`：`DocumentImportKind.mfiCredential`

加载优先级：**已导入 > 内置**。若已导入但配对无效，`loadMFiSigner()` 返回 `nil`（不会回退到内置），以免把错误配置当成正常状态。

### 6.2 分发含义

因为产物不含密钥，把编译好的 IPA 发给他人时：

- 对方可以安装、可以打开界面，但定位不会生效，直到他导入自己合法持有的凭据；
- 不再存在「解压 IPA 即提取 MFi 私钥」的泄露路径（此前 issue #73 指出的问题）。

反过来，如果为了自用把凭据放进 `Resources/MFi/` 再打包，那么这份包**等同于私钥**，不能对外分发。

---

## 7. 分支与提交约定

| 分支 | 用途 |
| --- | --- |
| `main` | 上游只读镜像，不直接改 |
| `maintenance` | 本地长期维护基线 |
| `fix/<short-name>` | 单个问题修复 |
| `compat/ios-<version>` | 系统兼容性适配 |

提交信息建议：

```text
fix(nmea): handle checksum overflow for negative altitude
compat(ios18): probe CoreAccessories endpoint protocol before connect
docs(maintenance): add build troubleshooting
```

每个提交只做一件事，便于 `git revert`。不要把格式化、重命名和功能修复混在一个提交里。

---

## 8. 问题排查流程

### 8.1 先收集信息

- 设备型号、iOS 版本、Reloc 版本/commit
- 复现步骤、发生频率、是否只在后台/远距离/特定地图源
- `ProtocolLogsView` 日志、Xcode Console、crash log、构建日志
- 是否已放置 MFi 凭据，是否能真机调试

### 8.2 按链路定位

| 现象 | 优先检查 |
| --- | --- |
| 编译失败 | Xcode 版本、`project.yml`、桥接头、ObjC 符号、签名设置 |
| 启动崩溃 | `RelocApp`、`Info.plist`、动态库加载、桥接类型 |
| 外设创建失败 | `RLVirtualAccessoryTransport` 的 `dlopen`、方法签名探测、错误码 |
| 鉴权失败 | `RLMFiSigner`、证书/私钥匹配、`0xAA00/0xAA02` 日志 |
| 定位不生效 | 订阅 `0xFFFA`、NMEA `0xFFFB`、ACK、CoreLocation 来源标志 |
| 轨迹不动/回弹 | `TrajectoryDriver` 起跑锁、`evaluateCoreLocationConfirmation`、后台保活 |
| 后台被挂起 | `BackgroundKeepAlive`、定位权限、低电量模式、Jetsam |
| 导入失败 | `GPXCodec`、`CredentialStore`、UTType、安全作用域 |

### 8.3 用 `session_phase` 定位卡点

`AccessoryLocationSession` 里没有显式状态机（状态是十几个被 `stateLock` 保护的独立变量），所以排查时不要靠读代码猜，直接看日志里的阶段事件。

**日志读法**：`ProtocolLogsView` 中过滤 `session_phase`，每条事件的 detail 形如：

```json
{"phase":"authenticated","from":"identified","generation":3,"dwell_ms":812,
 "event":"session_phase"}
```

- `phase` — 当前进入的阶段
- `from` — 上一个阶段（看出跳转是否合法）
- `generation` — 本次运行代号；**若错误前后的 generation 变了，说明是老 run 的残留回调在写状态**，不是同一次运行内的逻辑错误
- `dwell_ms` — 在上一阶段停留了多久（哪个阶段卡住的直接证据）

**阶段与卡点对照**：

| 最后停在哪 | 含义 | 应该去看 |
| --- | --- | --- |
| 没有 `transportReady` | 虚拟外设没建起来 | `RLVirtualAccessoryTransport` 的 `dlopen`、ABI 探测、错误码（`code == 2` 为永久失败） |
| `transportReady` 之后没有 `linkReady` | iAP2 握手失败 | `IAP2Link.handshake()`、SYN/SYN-ACK 超时、socket 读写 |
| `linkReady` 之后没有 `identified` | 识别没完成 | `0x1D00` 是否收到、`0x1D02`/`0x1D03` 结果 |
| `identified` 之后没有 `authenticated` | MFi 鉴权失败 | `0xAA00`/`0xAA02`/`0xAA04`、`RLMFiSigner` 与凭据是否匹配 |
| `authenticated` 之后没有 `subscribed` | iOS 没请求定位 | `0xFFFA` 未到达，通常是外设身份或权限判定问题 |
| `subscribed` 之后没有 `streaming` | 首帧没发出去/没 ACK | NMEA 生成、`0xFFFB` 发送、链路阻塞 |
| `streaming` 之后掉回 `backingOff` | 中途被断 | 看 `reason`/`kind`：`transport_create`、`run_error`、`reconnect` |
| `backingOff` 反复出现 | 重连退避循环 | `consecutiveFailures` 增长、`backoff_s` 是否封顶 30s、外设是否被系统回收 |

注意事项：

- 埋点是**纯观测**，`SessionPhase` 不被任何控制流读取，增删调用不会改变行为。
- 只在阶段**变化**时发一条事件，稳态运行不会刷屏。
- 事件经 `Task { @MainActor }` 投递，且带 `session?.id == sessionID` 校验；会话被替换后旧事件会被丢弃，属预期行为。

### 8.4 最小修复

- 先加日志/断言复现，再改逻辑。
- 优先修根因；如果只能规避，写清触发条件与回滚方式。
- 涉及私有 API 时，先做运行时探测与降级，不要硬编码新 ABI。
- 改完补一条回归记录，写进第 10 节。

---

## 9. 常见故障速查

| 症状 | 可能原因 | 处理 |
| --- | --- | --- |
| `xcodebuild: error: tool 'xcodebuild' requires Xcode` | 只装了 Command Line Tools | 安装完整 Xcode，执行 `sudo xcode-select -s /Applications/Xcode.app` |
| `xcodegen: command not found` | 未安装 XcodeGen | `brew install xcodegen`，或直接使用已提交的 `.xcodeproj` |
| `Reloc.xcodeproj` 缺失 | 未生成工程 | `xcodegen generate` |
| 编译报桥接头找不到 | 路径或 target 配置变化 | 检查 `SWIFT_OBJC_BRIDGING_HEADER` 与 `project.yml` |
| 真机安装失败 | 未签名/描述文件不匹配 | 配置 Team 与 Bundle ID，或使用未签名 IPA 自行签名 |
| 鉴权阶段失败 | 凭据缺失/不匹配 | 检查 `certificate.p7b` 与 `identity.pk8`，看 `0xAA00/0xAA02` 日志 |
| 定位不生效 | 订阅/报文/来源确认某段失败 | 按第 8.2 节链路逐段排查 |
| iOS 升级后整体失效 | 私有 ABI 或枚举值变化 | 检查 `RLVirtualAccessoryTransport` 的探测逻辑，必要时降级 |

---

## 10. 兼容性矩阵

每次适配新系统时补一行：

| iOS 版本 | 设备 | 结果 | 关键问题 | 补丁/commit | 备注 |
| --- | --- | --- | --- | --- | --- |
| 16.x | 待填 | 待验证 | | | |
| 17.x | 待填 | 待验证 | | | |
| 18.x | 待填 | 待验证 | | | |
| 26.x | 待填 | 待验证 | | | |

**当前基线（本机工具链）**：

| 项目 | 值 |
| --- | --- |
| Xcode | 27.2 (27B52)，`/Applications/Xcode.app` |
| 分支 / commit | `maintenance` / `faa9e55` |
| 上游版本 | v1.0.7（已停更） |
| Swift | 5.0（`project.yml` 指定） |
| 部署目标 | iOS 16.0 |
| 编译验证 | **已通过**：模拟器 Debug 与真机 Release 均 `BUILD SUCCEEDED`（2026-12-06，零警告） |
| 共享 scheme | 已补 `Reloc.xcodeproj/xcshareddata/xcschemes/Reloc.xcscheme` |

**升级适配流程见 [`docs/ios-upgrade-playbook.md`](docs/ios-upgrade-playbook.md)**：先分级（A~E 类），再按 `session_phase` 定断点，最后按私有 ABI 四步排查。

若私有 ABI 连续两个大版本都修不动，直接跳到该文档 **§9 Plan B**：改用开发者通道（DVT）注入，不依赖 `CoreAccessories`，代价是会被系统标记 `isSimulatedBySoftware = true`。同作者的 `Reukix/retools` 里有完整参考实现。

建议同时记录：Xcode 版本、Reloc 版本、是否使用 MFi 凭据、是否后台运行、测试时长。

---

## 11. 回归清单

每次修改后至少确认：

- [ ] `./scripts/check-env.sh` 通过（警告可接受）
- [ ] `./scripts/build.sh -c Debug -s iphonesimulator` 能编译
- [ ] `./scripts/build.sh -c Release -s iphoneos --clean` 能编译
- [ ] App 启动不崩溃，三个 Tab 可切换
- [ ] 定格定位：选点 → 开始 → 确认生效 → 停止恢复
- [ ] 运行中热更新：改点 → 更新 → 不跳变/不回弹
- [ ] 轨迹模拟：贴路/手绘/GPX 至少各跑一次
- [ ] 摇杆：拖动、松手归零、巡航锁定
- [ ] 后台 5 分钟不被挂起（真机）
- [ ] 导入/导出 GPX 与 JSON 备份
- [ ] 切换语言/RTL 后布局与数字输入正常
- [ ] 日志面板无未处理的持续错误

---

## 12. 发布流程

1. 在 `fix/*` 或 `compat/*` 分支完成修改与回归。
2. 合并到 `maintenance`。
3. 更新版本号：`project.yml` 的 `CFBundleShortVersionString` / `CFBundleVersion`，以及 `Reloc/Info.plist` 对应字段。
4. 重新生成工程（如改了 `project.yml`）：`xcodegen generate`。
5. 构建并打包：`./scripts/package-ipa.sh`。
6. 记录变更：版本、commit、解决的问题、已知风险、验证设备。
7. 如需分发修改版，遵守 AGPL-3.0：提供对应源码与许可声明。

---

## 13. 上游同步与许可

```bash
git remote add upstream https://github.com/Reukix/Reloc.git  # 只需一次
git fetch upstream
git switch maintenance
git merge upstream/main   # 或按需 rebase
```

上游已停更，通常不会再有新提交；保留 `upstream` 远程便于追溯历史。

本分支的修改同样受 **AGPL-3.0-only** 约束。分发二进制时，需要同时提供对应源码和许可文本；不要移除版权与许可声明。

---

## 14. 已知限制

- 私有 `CoreAccessories` API 没有公开文档，ABI、枚举值、方法签名都可能随 iOS 变化。
- MFi 凭据是功能前提，不能由代码生成或绕过。
- 后台保活、防回弹、定位来源确认都依赖系统未公开行为，属于启发式适配。
- 仓库没有测试 target；当前验证以构建 + 真机手工回归为主，后续可补 XCTest。
- 本项目仅适用于协议研究、开发调试与自动化测试；使用者需自行确认当地法律与平台规则。
