# NOTICE — 修改声明

本仓库是 [`Reukix/Reloc`](https://github.com/Reukix/Reloc) 的**维护分支（fork）**，不是原作者发布版本。

原作者已于 v1.0.7 后停止更新与维护。本仓库在不改变原有许可的前提下继续维护，所有修改如下。

## 许可

- 原项目与本文档均依据 **GNU Affero General Public License v3.0（`AGPL-3.0-only`）** 发布，完整条款见 [`LICENSE`](LICENSE)。
- 依 AGPL-3.0 第 5(a) 条，此处载明修改事实与日期；依第 13 条，若通过网络提供交互服务，须提供完整对应源代码。
- 原项目版权归原作者所有。本仓库仅主张对下述修改部分的权利。

## 修改声明

- **修改起始日期**：2026-12-02
- **基线**：上游 `main` @ `0c96a84`（v1.0.7 后的停更公告）
- **维护分支**：`maintenance`

## 修改清单

| 日期 | 提交 | 内容 | 性质 |
| --- | --- | --- | --- |
| 12-02 | `8c8656a` | 新增维护手册与构建脚本 | 新增文档/工具 |
| 12-02 | `2c03806` | 环境检查脚本识别 Xcode 首次启动未完成 | 脚本修正 |
| 12-02 | `79470d2` | 环境检查脚本提示许可接受顺序 | 脚本修正 |
| 12-02 | `bc0988c` | 构建脚本解析 xcodebuild 路径、无 scheme 时回退 `-target` | 脚本修正 |
| 12-04 | `faa9e55` | **新增 `SessionPhase` 诊断埋点**（`AccessoryLocationSession.swift`） | 新增可观测性 |
| 12-04 | `8d51e3f` | 新增 iOS 升级应对预案、记录工具链基线 | 新增文档 |
| 12-06 | `f5900ea` | 新增 Plan B（开发者通道路线）章节 | 新增文档 |
| 12-06 | `6ab516e` | Plan B 验证清单独立成文档 | 新增文档 |

对应用行为的修改**仅 `faa9e55` 一处**：新增阶段枚举与埋点事件，不参与任何控制流，不改变协议行为。其余全部为文档与构建脚本。

## 本仓库不包含的内容

- **MFi 凭据**：`Reloc/Resources/MFi/certificate.p7b` 与 `identity.pk8` **从不进入版本库**（见 `.gitignore` 第 33–36 行）。
- 任何构建产物、个人签名材料、设备备份、账号信息。

## 构建

构建需要**合法持有的 MFi 凭据**放入 `Reloc/Resources/MFi/`，否则可以编译运行，但 iAP2/MFi 鉴权会失败、定位不会生效（`CredentialStore.loadBundledMFiSigner()` 在凭据缺失时返回 `nil`）。

```bash
./scripts/check-env.sh
./scripts/build.sh -c Debug -s iphonesimulator
./scripts/package-ipa.sh
```

详见 [`MAINTENANCE.md`](MAINTENANCE.md)。

## 分发须注意

1. **不要把 MFi 私钥打进公开分发物**。构建时若凭据在 `Reloc/Resources/MFi/`，会被作为 Bundle 资源打包进 App，拿到 IPA 即可提取。
2. 分发二进制时须同时提供对应源代码（AGPL-3.0 第 5、13 条）。
3. 原作者在 README 中明确本项目**仅限开发调试**，并因倒卖与滥用停止维护。分发时请勿用于任何付费、灰产或违法用途。
4. 本项目依赖 iOS 私有接口，公开分发可能带来不必要的风险，建议保持仓库私有。
