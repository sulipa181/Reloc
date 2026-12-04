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
