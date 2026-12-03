# Sift — 功能完善计划

状态：全部完成。问卷结论已实现（`tag_scope: file_native`、`keep_strategy: all`、`scope: a-e`）。

## 目标
1. 确保每项功能可用（审计 + 修复断链）
2. 高效便捷
3. 增加 macOS 原生标签（Finder Tags）功能
4. 给用户更多选择（可选范围更广）

## 一、功能审计：已发现的断链

| 问题 | 位置 | 状态 |
|---|---|---|
| `cleanupPlan()` 从未被调用 | AppModel.swift | 已删 |
| `cleanupBlockedReason`（属性版）逻辑反了 | AppModel.swift | 已修 |
| `history` 有数据但无任何 UI | AppModel.swift | 已补 UI（工具栏菜单 + `Cmd+Shift+H`）|
| `keeperRule` 设置项保存后不生效 | AppModel.swift | 已修：扫描结束和偏好变更时都调用 `applyKeeperRule` |
| `hasScannedOnce` 死代码 | AppModel.swift | 已删 |
| `ScanLocation.name/symbol/isFolder` 死代码 | ScanLocation.swift | 已删 |
| Select 菜单整体禁用 | ContentView.swift | 已修：只有 `Deselect All` 在未选中时禁用 |

## 二、标签功能（Finder Tags）— 已完成

### 存储
macOS 标签存在扩展属性 `com.apple.metadata:_kMDItemUserTags`，
值是字符串数组的 binary plist。Swift 侧用 `setxattr`/`getxattr` 读写，
不需要 Rust 改动。

### 功能
- 读：每个重复组成员读出自己的标签（`TagStore`，2000 条 LRU 缓存）
- 写：给选中的文件加/去标签（批量）
- UI：检查器中显示标签条；右键菜单「Tag as…」；标签名补全
- **自定义标签名**：用户可以输入标签名，名字保存在 `preferences.customTagNames`，
  在设置里可以管理和删除

### 关键约束
- 标签属于**单个文件**，不是**重复组**。同一组不同副本可有不同标签。
- 标签不参与去重判定（内容相同但标签不同仍是重复）——但要在 UI 上明确提示，
  否则用户移到废纸篓会丢掉标签信息。

## 三、更多选择 — 已完成

1. **扫描范围粒度**：
   - 单个文件夹（含子目录）— 已有
   - 多选文件夹 — 已有
   - 驱动器 — 已有
   - 排除规则 — 已有
   - **排除「隐藏文件」开关** — 已加（`include_hidden`）
   - **只扫大于 N KB 的文件** — 已加（`minimum_size`，1KB–100MB）
2. **清理粒度**：
   - 按文件选中 — 已有
   - **按组保留策略** — 已加（最短路径 / 最长路径 / 最新 / 最旧 /
     第一个卷 / 最后一个卷 / 手动保护）
3. **结果视图选择**：
   - **排序** — 已加（扫描顺序 / 大小 / 副本数 / 可释放空间 / 名称）
   - **只显示有 N 个以上副本的组** — 已加（`min_copies`，2–5+）
   - **文件种类** — 已加（图片 / 文档 / 压缩包 / 音频 / 视频 / 代码）

## 四、执行顺序 — 已完成

1. 审计修复（死代码、逻辑反转的 guard）✅
2. 核心：keeper 持久化回读、扫描过滤参数 ✅
3. Swift：标签读写 + 标签 UI ✅
4. Swift：保留策略 + 排序 + 更多过滤 ✅
5. 测试 + 打包 + 截图 ✅

## 五、2026-11-30 第二轮审计：修复的缺陷

这一轮不写新功能，只把已有的功能查一遍能真的用。查出四个真实缺陷：

| 缺陷 | 位置 | 影响 | 修复 |
|---|---|---|---|
| `name` 排序把组打散 | `core/src/storage.rs` | 组按 `m.path` 排序，两个组的行交错，行组装器按相邻行归组 → 同一个组的副本被拆散，副本丢失 | 排序改为按组排名（`ROW_NUMBER()`），行在组选好后再读 |
| 分页按行计数 | `core/src/storage.rs` | `LIMIT/OFFSET` 作用于 member 行，100 行的页只有 ~33 组，且跨页把组切成两半 | 先排名分组，页是页「组」，组不会跨页 |
| 多根目录只扫第一个 | `core/src/scanner.rs` | `WalkBuilder::new(&roots[0].path)` — 兄弟目录完全没被扫 | 每个根单独走一遍；嵌套根由外层根到达，不重复扫 |
| 文件夹过滤在 Swift 端 | `AppModel.swift` | 文件夹过滤在分页之后做，页被过滤到不足 100 组，「加载更多」出现空页 | 文件夹过滤下沉到核心 SQL（`folder` 参数） |

路径一致性：扫描器上报用户写的原始路径（不再 canonicalize），
文件夹过滤两边都用原始路径，避免 `/var` 与 `/private/var` 不匹配。

### 新增测试
- `core/src/storage.rs`：`the_order_by_name_keeps_the_copies_of_a_group_together`、
  `a_page_holds_whole_groups`
- `core/src/scanner.rs`：`two_roots_side_by_side_are_both_walked`
- `app/Tests/SiftTests/PaginationTests.swift`（5 个）：
  页按组不按行、每组只在一页、计数是总数、name 排序不拆组、文件夹只显示本文件夹

### 验证
- 67 个 Rust 测试通过
- 45 个 Swift 测试通过
- `./verify.sh` 端到端安全检查通过
- 发布版实测：两个文件夹的 6 个副本被正确归为一组
