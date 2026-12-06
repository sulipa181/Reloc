# iOS 升级应对预案

上游已于 v1.0.7 后停更，此后每一次 iOS 大版本更新都需要自行评估与适配。
本文件解决一个问题：**某天突然不生效了，从哪一步开始查，查到什么程度算定位完成。**

---

## 1. 先分级：是整体失效，还是局部异常

| 现象 | 分级 | 走哪一节 |
| --- | --- | --- |
| 弹「Unable to load CoreAccessories on this iOS version」 | A 类：框架加载失败 | §4.1 |
| 弹「No compatible ACCTransportClient found」 | A 类：类不存在 | §4.2 |
| 弹「Incompatible virtual accessory interface: xxx」 | A 类：方法签名变化 | §4.3 |
| 弹「System refused to create/publish...」或「did not answer iAP2 detection」 | B 类：枚举值或时序变化 | §4.4 |
| A/B 类连续两个 iOS 大版本都修不动 | **放弃虚拟外设，转 Plan B** | §9 |
| 能启动、能建外设，但定位就是不生效 | C 类：协议链中途断 | §3 |
| 能生效但会回弹、跳变、跑一会儿断 | D 类：系统策略/保活 | §5 |
| 完全无法启动或闪退 | E 类：工程/签名/桥接 | §6 |

A/B 类几乎都是私有 ABI 变化导致，是升级后最常见的结果；C/D 类是行为变化，改动量大但通常可绕。

---

## 2. 第一分钟：先把证据固定下来

不要急着改代码，先拿到三样东西：

1. **`ProtocolLogsView` 全量日志**
   - 过滤 `session_phase`，看最后停在哪一阶段
   - 过滤 `isError`，看第一条错误而不是最后一条
2. **App 内显示的报错原文**（截图即可，错误文案本身就指向失败点）
3. **环境信息**：机型、iOS 版本、Reloc commit、是否放入了 MFi 凭据

有了 `session_phase` 就能跳过 §3 的大部分猜测，直接进 §4。

---

## 3. C 类：按 `session_phase` 定位断点

日志里每条 `session_phase` 事件包含 `phase` / `from` / `generation` / `dwell_ms`。

| 最后停在哪 | 断点位置 | 先查什么 |
| --- | --- | --- |
| 无 `transportReady` | `RLVirtualAccessoryTransport` 初始化 | 走 §4 |
| `transportReady` → 无 `linkReady` | `IAP2Link.handshake()` | SYN 是否发出、有没有 SYN-ACK、socket 是否可读写 |
| `linkReady` → 无 `identified` | `0x1D00` / `0x1D02` | 是否收到 StartIdentification；回了 identification 但没有 Accepted |
| `identified` → 无 `authenticated` | `0xAA00` / `0xAA02` / `0xAA05` | 证书是否被接受、challenge 签名是否被拒（`0xAA04`） |
| `authenticated` → 无 `subscribed` | `0xFFFA` | 系统没来请求定位，通常是外设身份判定变了 |
| `subscribed` → 无 `streaming` | NMEA 首帧 | 报文生成是否抛错、`0xFFFB` 是否写出、链路是否阻塞 |
| `streaming` → `backingOff` | 中途断链 | 看 `reason` / `kind`，配合 §5 |

判定技巧：`generation` 在错误前后**没变**，说明是同一次运行内的逻辑问题；**变了**说明是老 run 的残留回调在写状态，问题在 `stop()` / 重连的竞态窗口。

---

## 4. A/B 类：私有 ABI 失效的专用流程

适配点全部集中在 `Reloc/Core/ObjC/RLVirtualAccessoryTransport.m`。它按顺序做四件事，每一件失败都有独立文案：

| 顺序 | 检查 | 失败文案 key | 错误码 |
| --- | --- | --- | --- |
| 1 | `dlopen` 私有框架 | `error.virtual.no_framework` | 2 |
| 2 | `ACCTransportClient` 且 `sharedClient` 签名 | `error.virtual.no_client` | 2 |
| 3 | 6 个方法的返回值/参数个数/参数类型 | `error.virtual.incompatible_abi` | 2 |
| 4 | 创建连接、发布 endpoint（含枚举值） | `error.virtual.create_conn` / `create_endpoint` | 1 |
| 5 | iAP2 探测握手（`ff 55 02 00 ee 10` 回环） | `error.virtual.no_detection` | 1 |

错误码含义：`1` = `RLVirtualErrorCodeTransient`（会退避重试），`2` = `RLVirtualErrorCodeIncompatible`（永久失败，直接停）。

### 4.1 框架加载失败

```objc
dlopen("/System/Library/PrivateFrameworks/CoreAccessories.framework/CoreAccessories",
       RTLD_NOW | RTLD_LOCAL);
```

排查：

- 先确认路径是否还存在（系统可能改名或迁入 dyld shared cache 的其他位置）
- 在调试构建里打印 `dlerror()` 的真实原因

```objc
if (!framework) { NSLog(@"[Reloc] dlopen failed: %s", dlerror()); }
```

### 4.2 `ACCTransportClient` 不存在

```objc
Class cls = NSClassFromString(@"ACCTransportClient");
```

可能原因：类被改名、被拆分到另一个私有框架、或需要先初始化别的组件。

定位：在设备上用 lldb attach 后执行

```
(lldb) image lookup -rn ACCTransportClient
(lldb) po NSClassFromString(@"ACCTransportClient")
```

若类不存在，用 `strings` 扫框架二进制找新名字（从 IPSW 提取或设备上拷贝，注意 shared cache 需先解包）。

### 4.3 方法签名变化（最常见）

`HasSignature` 会逐项比对：返回值类型、参数个数（`numberOfArguments == 参数数 + 2`）、每个参数的类型编码。

当前依赖的 6 个方法：

```
sharedClient                                                          -> @
createConnectionWithType:andIdentifier:                               -> @ (i, @)
createEndpointWithTransportType:andProtocol:andIdentifier:
  andDataOutHandler:forConnectionWithUUID:publishConnection:          -> @ (i, i, @, @?, @, B)
publishConnectionWithUUID:                                            -> B (@)
processIncomingData:forEndpointWithUUID:                              -> B (@, @)
destroyEndpointWithUUID:                                              -> B (@)
destroyConnectionWithUUID:                                            -> B (@)
```

**最快定位法**：临时加一段调试代码，把实际签名打出来，和上表逐字对比。

```objc
// 临时调试用，定位完删除
Class cls = NSClassFromString(@"ACCTransportClient");
id client = [cls performSelector:NSSelectorFromString(@"sharedClient")];
unsigned int count = 0;
Method *methods = class_copyMethodList(object_getClass(client), &count);
for (unsigned int i = 0; i < count; i++) {
    SEL sel = method_getName(methods[i]);
    NSMethodSignature *sig = [client methodSignatureForSelector:sel];
    if (sig) NSLog(@"[Reloc] %@ ret=%s args=%lu", NSStringFromSelector(sel),
                  sig.methodReturnType, (unsigned long)sig.numberOfArguments);
}
free(methods);
```

对比结论只有三种：

1. 方法没了 → 换新 API 或放弃该路径
2. 参数个数变了 → 补默认值（如新增一个 `BOOL`），并保留旧签名的分支
3. 类型编码变了（`@` ↔ `@"NSString"`、`i` ↔ `q` 等）→ 按新编码调整 `objc_msgSend` 的强制转换

注意 `i`（int）与 `q`（long）互换是最常见的坑，`HasSignature` 会直接判定不兼容，但实际调用往往仍可用。这种情况可以放开比对，改为「参数个数 + 返回值」宽松校验，把风险留给运行时。

### 4.4 枚举值变化

```objc
// Verified against iOS 27.0.1's exported enum string tables:
// connection 0 = Virtual, transport 5 = Generic, protocol 4 = iAP2.
createConnectionWithType:0
createEndpointWithTransportType:5 andProtocol:4
```

这三个数字是硬编码的私有枚举，**换 iOS 版本时最容易静默改变**。表现是：签名校验全过，但 `createConnection` 返回 nil 或 `publishConnection` 失败。

定位方法：从对应 iOS 的 IPSW 里取 `CoreAccessories` 二进制，扫枚举字符串表：

```bash
strings CoreAccessories | grep -i -E 'virtual|generic|iap2|transport|protocol'
```

枚举的字符串表通常按声明顺序排列，可以据此推断新值。改完必须真机验证「能发布 + 能收到探测回环」，两者缺一都不算成功。

### 4.5 修补原则

- **只加探测和降级，不改协议逻辑**。协议层（`RLIAP2Wire`）与 MFi 签名（`RLMFiSigner`）几乎不随系统变化，不要动。
- 保留旧签名分支：新系统用新路径，旧系统走老路径，靠 `HasSignature` 分流。
- 每个新分支都要能单独回退，别把两套逻辑揉成一个函数。
- 改完必须补一行兼容性矩阵（`MAINTENANCE.md` 第 10 节）。

---

## 5. D 类：行为变化（不报错但不好用）

这类没有明确错误，只能靠现象对齐：

| 现象 | 可能变化 | 观察点 |
| --- | --- | --- |
| 定位生效但频繁回弹 | NMEA 被筛查更严 | `CLNmeaScreener` 相关；尝试提高报文拟真度（HDOP、卫星数、速度一致性） |
| 后台几分钟后被断 | 保活策略收紧 | `BackgroundKeepAlive`；检查是否有新的后台模式限制 |
| 停止后定位不恢复 | 降级报文或 RST 时机变了 | `stop()` 里的三步拆除顺序 |
| 跳圈/瞬移被拦截 | void fix 不再被接受 | `TrajectoryDriver` 的 void 脉冲与跳圈处理 |
| 首次生效变慢 | 采集窗口变长 | `triggerFastBurst` 的 5 Hz 窗口是否够 |

处理思路：**先加观测再调参**。这类问题的参数（burst 时长、HDOP、停顿长度）都带魔法数味道，盲调只会让问题更难复现。

---

## 6. E 类：工程与签名

与 iOS 版本无关，检查顺序：

```bash
./scripts/check-env.sh
./scripts/build.sh -c Debug -s iphonesimulator
```

- 编译失败先看 Xcode 版本是否支持当前 `project.yml`（`xcodeVersion: "15.0"`）
- 桥接头报错看 `Reloc-Bridging-Header.h` 与 `SWIFT_OBJC_BRIDGING_HEADER`
- 真机装不上看 Team / Bundle ID / 描述文件，与代码无关

---

## 7. 回滚预案（比修复更重要）

升级适配可能耗时数天。在此之前要保证「随时能退回可用状态」：

1. **保留上一个可用 IPA**，命名带版本与日期，例如 `Reloc-1.0.7-ios26-ok.ipa`
2. **关闭 App 自动更新**（若通过侧载工具分发）
3. **记录可用环境**：iOS 版本、Xcode 版本、commit，写进兼容性矩阵
4. 升级前先导出一次 JSON 备份（收藏/路线），避免适配期间丢数据

出问题时优先回滚到「可用环境」，再在独立设备上做适配，不要在唯一设备上边用边改。

---

## 8. 记录模板

每次适配完成后补一条：

```markdown
### iOS <版本> 适配

- 设备：<机型>
- 现象：<一句话>
- 断点阶段：<session_phase 最后停在哪>
- 根因：<签名变化 / 枚举值 / 行为变化>
- 修改：<文件:行> <一句话>
- commit：<hash>
- 验证：<定格 / 轨迹 / 后台时长>
- 遗留风险：<还有什么没覆盖>
```

---

## 9. Plan B：不依赖私有 ABI 的开发者通道路线

前面 §4 全是「把 `CoreAccessories` 重新对上」。但如果某个 iOS 版本把虚拟外设这条腿彻底砍掉，修是修不出来的 —— 那就需要一条**不碰私有 ABI** 的备用方案。

作者自己在 `README.md`「与其他定位方案的差异」里已经写过三方案对比，本节不重造轮子，只做两件事：把其中「开发者定位模拟」这条补齐到可实施，以及给出切换判据。

### 9.1 两条路线的本质差异

| 维度 | Reloc（本机虚拟外设） | 开发者定位模拟（Plan B） |
| --- | --- | --- |
| 注入层级 | `locationd` 之上，伪装成外接 GPS 外设 | `locationd` 之下，走 DVT 调试服务直接改位置 |
| 依赖 | `CoreAccessories` 私有 ABI + MFi 凭据 | 开发者模式 + 开发者镜像 + 配对文件 + 回环代理 |
| 私有 ABI 风险 | **高**，iOS 升级即可能失效 | **无**，走公开调试接口 |
| `CoreLocation` 来源标识 | `isProducedByAccessory = true`、`isSimulatedBySoftware = false` | `isProducedByAccessory = false`、**`isSimulatedBySoftware = true`** |
| VPN 槽位 | 不占用 | **占用**，需常驻回环代理 |
| 可检测性 | 低（标准外设身份） | **高**，系统明确打上「软件模拟」标记 |

那条 `isSimulatedBySoftware = true` 是决定性的：**本仓库的 `LiveCoreLocationMonitor` 自己就能看到这个标记**，说明任何 App 同样能读到。走 Plan B 就等于主动放弃「看起来像真实外设」这个优势。

> 第三条路 MitM 改写 `gs-loc` 不在本文覆盖范围：作者 README 已标注，受信任资产版本 `1014` 起该路径失效，且需装自签 CA、占 VPN 槽位，可用性比 Plan B 更差。

### 9.2 什么时候才该切

满足任意一条，且**已经在 §4 里试过两轮以上**：

- A 类错误连续跨两个 iOS 大版本都无法修复（框架改名、类拆分、方法整体移除）
- `HasSignature` 在多个候选签名组合下都判不兼容，且放宽校验后 `createConnection` 仍返回 nil
- 枚举值反推不出来，`publishConnection` 始终失败
- 你确认使用场景**不要求** `isProducedByAccessory`（例如只做开发调试，不面对会检测该标记的 App）

**不该切的情况**：C/D 类行为问题（回弹、后台断、跳圈被拦）。那些是参数与策略问题，在虚拟外设路线上调得动；切到 Plan B 只会换来更差的可检测性。

### 9.3 现成实现：`Reukix/retools` 的定位模拟

同作者的 `retools`（Swift/SwiftUI，AGPL-3.0）里有完整实现，可直接作为参考或直接拿来用。调用链（文件路径为 retools 仓库内）：

```
DeviceLocationStore.simulate()                      App/LocationSimulation.swift:133
  → tools.ensureDeveloperImage(renewal:)            App/DeviceTools.swift:1070
  → backend.openLocationChannel(host:port:udid:)    App/DeviceTools.swift:590
  → IdeviceGateway.openLocationSession()            App/LocalDeviceLink.swift:191
  → requireRemotePairing()                          IdeviceGateway+DeveloperServices.swift:95
  → remote_server_connect_rsd()                     ← DVT 远程服务
  → location_simulation_new(server, &handle)        ← FFI 句柄
  → location_simulation_set(handle, lat, lon)       ← 真正设位置
  → location_simulation_clear(handle)               ← 恢复真实位置
```

必须同时满足的前置条件，缺一个都跑不起来：

| 条件 | 失败表现 |
| --- | --- |
| 配对文件是 `.rppairing`（Remote Pairing，iOS 17+） | 「开发者工具服务需要 Remote Pairing 配对」 |
| 开发者镜像已挂载，且与当前 iOS 版本匹配 | 「连接开发者工具失败（请确认开发者镜像已挂载）」 |
| 外部回环代理把宿主 RSD 端口转到设备 | 连接超时（30s） |
| 设备已信任该配对 | 连接被拒 |

几个容易踩的实现细节：

- **连接即状态**：句柄关闭 = 模拟立刻结束，手机恢复真实位置。没有「设一次然后撒手」这回事。
- **必须心跳**：retools 每 20s 重发一次当前位置（`LocationSimulation.swift:120`），既防超时断开，也顺带做断线探测。
- **断线要重开**：`set` 失败时先 `close` 再 `openChannel` 重试一次，不是重发同一句柄。
- **后台靠 `CLBackgroundActivitySession`**（`LocationSimulation.swift:80`）保活，代价是状态栏出现定位图标。
- 底层是 SideStore/Minimuxer 的 `idevice` FFI，不是自己写的协议栈。

### 9.4 移植到 Reloc 的三条路

| 方案 | 工作量 | 适用 |
| --- | --- | --- |
| A. 不移植，另装 retools 作为备用工具 | 0 | 只是自己偶尔用，能接受手动切换 |
| B. 只移植定位通道，UI 与轨迹引擎复用 | 约 250~400 行 | **推荐**，保留 Reloc 的选点/轨迹/收藏体验 |
| C. 自己实现 DVT 协议栈 | 数千行 | 不推荐，等于重造 `idevice` |

方案 B 的落点很明确 —— **把注入方式抽象成可替换的 sink**：

```swift
// 新增，与 AccessoryLocationSession 并列，不改动它
public protocol LocationSink: AnyObject {
    func start(configuration: Configuration) throws
    func push(_ fix: Fix)          // 坐标 + 海拔 + 速度
    func stop()
}
```

现状是 `RelocViewModel` 直接持有 `AccessoryLocationSession`。移植时新增 `DeveloperChannelSink` 实现同一协议，`TrajectoryEngine`、`JoystickDriver`、地图、收藏**一行都不用改** —— 它们只产出坐标，不关心坐标怎么下发。

注意两个不能省的适配：

1. **坐标语义不同**：Reloc 走 NMEA，需要 WGS-84 原始值 + 海拔 + 速度；DVT 只吃经纬度。海拔与速度要由 sink 自己丢弃或另想办法，不要指望它透传。
2. **`push` 频率**：虚拟外设按 NMEA 间隔逐帧下发；DVT 通道不需要那么密，20s 一次就够，但轨迹模拟要求平滑位移，实际得压到 1s 左右并自行观察设备端是否抖动。

### 9.5 必须先接受的代价

1. `isSimulatedBySoftware = true`，**任何 App 都能检测**，包括银行、游戏反作弊、部分社交风控
2. 需要打开开发者模式，设置里可见，部分 App 直接拒绝启动
3. 常驻回环代理占 VPN 槽位，与 Surge / Shadowrocket 等冲突，无法并用
4. 状态栏显示定位图标，隐蔽性归零
5. 开发者镜像与 iOS 版本强绑定，每次系统升级都要重新准备
6. 设备重启后镜像卸载，需重新挂载

### 9.6 双轨并行的建议

最省心的形态是**同一个 App 内两条 sink 并存**：

- 默认走 `AccessoryLocationSession`（虚拟外设），保持现有能力与隐蔽性
- 捕获到 A 类永久失败（错误码 2 且 `incompatible_abi` / `no_detection`）时，**不静默降级**，而是弹一次说明：「当前系统已不支持外设注入，可切换为开发者模拟，但会被系统标记为软件模拟」
- 用户确认后再切 sink，并在状态栏与日志里持续标注当前模式

静默降级是最差的做法 —— 用户会以为还在用外设模式，实际已经被打上模拟标记。

### 9.7 Plan B 的验证清单

**完整执行版见 [`plan-b-verification.md`](plan-b-verification.md)**：含前置条件核对、每步判定标准、失败对照表与结果记录模板。下面只是索引，动手时以那份为准。

切到这条路线后，按此顺序验，任一不过都不算成功：

1. `location_simulation_new` 成功拿到句柄（失败多半是镜像没挂或版本不匹配）
2. `set` 之后 `LiveCoreLocationMonitor` 读到坐标变化
3. 确认 `isSimulatedBySoftware == true`（这是预期结果，不是 bug）
4. 断开句柄后定位在数秒内回到真实位置
5. 锁屏 10 分钟后仍在模拟（验证 `CLBackgroundActivitySession` 生效）
6. 换一个 iOS 版本重复 1~5（镜像版本敏感性最高的一环）
