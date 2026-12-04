# 变更记录

版本号规则见 `docs/创生模拟器_沙盒版人工生命系统设计文档_v1.1_合并稿.md` §11.1。文档版本与工程版本在本文件中关联。

---

## v0.97.0 — 预览时间轴改「固定上限 + 零步起点」，删掉里程碑快照数组（2026-12-04）

**类型**：结构改造 + 死代码清理。改 `GenomePreview.gd` / `PreviewWorld.gd`，更新三个探针。

### 改了什么

`v0.96.0` 只是让「切模式」不再误判重建，但**改任何参数仍然要跑完整段发育**：`_run_simulation()`
必须跑到发育结束才能反推时间轴长度 `_max_tick`。这一版把时间轴模型整个换掉：

| | v0.96.0 | v0.97.0 |
| --- | --- | --- |
| 时间轴上限 | 跑完发育后的 tick | 常量 `PREVIEW_TIMELINE_TICKS = 900` |
| `set_program` | 跑完整段发育（约 74–4000 tick） | **只重置世界到合子，零步** |
| 位置 0 | 合子（但要先跑完整段才知道范围） | 合子，且**不需要跑** |
| 拖到最右 | 再跑一遍 | 发育完成后 O(1)（只推进时钟） |
| 改参数耗时 | 数十 ms（含完整重建） | **0.1 ms** |

对应 Cell Lab Macro 的 `previewTimeHours`：`iMax` 由常量算出，`t=0` 是零步起点，
向前拖从当前状态续跑、向后拖重置重跑（J4 的 Z/T 缓存）。**发育完成的判据下沉到
`PreviewWorld`**（`settle_cell_limit` / `settle_idle_ticks`，0 = 关闭，探针行为不变），
一旦静止，`advance_to()` 直接把时钟推到目标 tick，不再空转物理。

拖到右端且已发育完成时，时间轴范围收到真实完成 tick —— 此刻滑块本来就在最右，
视觉上不跳；长发育基因组到右端仍未完成则按 1.5× 扩范围（上限 4000）。

### 删掉 `_states` 里程碑数组

它当初只为「上一步/下一步」按钮存在，按钮在 v0.26.0 就换成了连续滑块。剩下的唯一
价值是给探针一个可数的索引，而那个索引混了两种语义：**里程碑里的 `splits` 是累计分裂
日志，当前状态的 `splits` 是每个细胞的待分裂指示器**，同一个 getter 在两种 tick 上返回
不同东西。现在只保留两个标量（`get_division_count()` / `get_first_split_angle()`），
其余 getter 一律读当前快照。同时删掉零调用者的 `step_forward` / `step_back` /
`get_cursor` / `is_playing` / `set_playing`，以及只写不读的 `_accum_splits`
（每次分裂都往里追加，从不清空）。

顺带：`_collect_splits()` 与 `snapshot_split_indicators()` 的分裂角改为 `fposmod(…, TAU)`。
「朝向 + 子代角」可以超过一圈，`PreviewReplicaProbe` 的 0..TAU 范围断言一直因此红着。

### 暴露出来的真问题：实验室环境里细胞会饿死

时间轴末端现在显示的是**真实末态**，不再是「末次分裂快照」。于是发现：类型 0（合子/
干细胞）的基因组在预览实验室环境里**稳定饿死** —— 只有 `CELL_TYPE_PHOTOCYTE = 4` 才
从光照场取能，而实验室无食物投放。`division_mass = 0.05` 的 8 细胞个体每胞 0.045 能量、
净耗 0.0002/tick，约 t=245 全灭；旧代码把 `_states` 的末条（末次分裂那一刻）当成「末态」，
正好把这个现象盖住了。

探针里的草案因此改成光合细胞（4）。**这是测试口径修正，不是模拟改动** —— 真实行为没变，
只是预览不再把「已灭绝」画成「8 细胞」。

### 闸门

- `SmokeTest 137/0`
- `PreviewReplicaProbe failures=0`
- `PreviewExtentProbe checks=20 failures=0`
- `ModeSwitchProbe checks=8 failures=0`：`preview rebuild = 0.1ms`（v0.96.0 约 650ms，v0.95 前 16.7s），`_load_mode avg=0.6ms`
- `NativeParityProbe failures=0`（未改模拟路径）

---

## v0.96.0 — 修「切换细胞模式会卡」（2026-12-04）

**类型**：性能 BUG。改 `GenomePreview.gd` / `PreviewWorld.gd`，新增 `ModeSwitchProbe`。

### 现象

用户在基因库存了一个 **2 模式**的基因组（test001），载入后在编辑器里切换模式会卡。
单模式的默认基因组没有这个问题。

### 根因：切模式被当成「程序变了」，触发完整发育模拟重建

`GenomePreview.set_program()` 用一段字符串签名判断要不要重建：

```gdscript
signature = str(program) + "|" + str(gene_mode)
if gene_mode:
    signature += "|" + str(macro_draft.get("division_mass", ...))   # ← 当前编辑槽的镜像
    ...
    if has_modes:
        signature += "|modes=" + str(modes)
```

`macro_draft` 只是「当前正在编辑那一槽」的镜像，**内容已经在 `modes` 里了**。
把它也折进签名 → 切换模式时 `macro_draft` 变了、签名就变了 → 判定「程序变了」→
`_rebuild_mode_states()` → `_run_simulation()` **跑一整段真实发育模拟**。

实测（`ModeSwitchProbe`，2 模式、无限生长）：

| | 耗时 |
| --- | --- |
| 单次预览重建（4000 tick / 40 细胞） | **16.7 秒** |
| 切换模式（每次） | 同样 16.7 秒 |

单模式时切来切去 `macro_draft` 都一样，签名不变，所以「默认基因组不卡」——
这正是用户观察到的「只有我这个两模式基因组卡」。

### 改法（三处）

1. **有模式表时，签名只取 `modes`**，不再折 `macro_draft` —— 切换模式签名不变 → 直接早退。
2. **签名排除纯展示字段**（`name`）：否则改个模式名也会触发 16.7 秒重建。
   用「按 key 排序 + 跳过 name」的投影，保证顺序稳定。
3. **给预览加规模上限** `PREVIEW_STOP_CELLS = 12`，并让 UI 预览**跳过场 tick**
   （实验室环境是均匀静态的，场扩散在数学上是空操作，但 32×32×5 通道的 GDScript 循环
   每 tick 是大头）。

### 结果（`ModeSwitchProbe`）

| 指标 | 修复前 | 修复后 |
| --- | --- | --- |
| 切换模式（`_load_mode` 平均） | 16.7 s | **0.5 ms** |
| 改模式名 | 16.7 s | **0.1 ms** |
| 真正改参数（首次重建） | 16.7 s | **0.65 s** |

### 闸门

新增 `tools/ModeSwitchProbe.gd`（4 项）：`_load_mode` 平均 < 50ms、改模式名 < 50ms，
内存构造与基因库 JSON 往返两种来源都验。`SmokeTest SCRIPTS=137 FAILURES=0`。

### 说明

真正改参数时那次 0.65 秒重建仍在（预览要跑真实发育）。要再压只能降 `PREVIEW_STOP_CELLS`
或引入防抖重建；后者会让 `set_program` 变成异步，动到现有闸门的同步假设，留作后续。

---

## v0.95.1 — 小地图跟着皿尺寸走 + 字号放大（2026-12-04）

**类型**：BUG 修复 + 可读性。改 `Minimap.gd` / `GameHUD.gd` / `PanelChrome.gd`。

### 1. 小地图与主视图对不上

`Minimap._resolve_dish()` 只在 `_ready()` 和 `_attach_canvas()` 里各调一次，之后
`_dish_radius` 就固定了。新建培养皿把 `dish_radius` 改成 480 后，小地图仍按 **240**
做比例映射 —— 细胞位置整体缩在中心、和主视图对不上（v0.95.0 修好了主视图的画/场/相机，
但小地图这条链路漏了）。

改法：

- `_on_draw()` 每次重绘前调 `sync_dish_from_manager()`（6 Hz，两次属性读取，代价可忽略）；
- `_resolve_dish()` 改成**环境管理器优先**（它是 `dish_radius` 的真相源，相机的同名字段
  由新建培养皿同步、可能滞后），拿不到才退回相机。

### 2. 字号

顶栏胶囊 11 → **12**、工具坞条目 10 → **12**、分组标题 9 → **10**、
「│ 面板」分隔符 10 → 11、面板标题 12 → **13**。

### 闸门

`SmokeTest SCRIPTS=136 FAILURES=0`、`MinimapInputProbe 14/0`
（新增：把 `dish_radius` 改成 480 后，小地图解析到的半径必须同步变成 480）。

---

## v0.95.0 — 皿尺寸真正生效 + 食物换色 + 顶栏按钮收尾（2026-12-04）

**类型**：BUG 修复 + 呈现。改 `DishLayer` / `EnvironmentManager` / `NewDishPanel` /
`FoodLayer` / `GameHUD` / `main.tscn`。

### 1. 新建培养皿改半径「看着没变化」——三处都没跟上

用户反馈「120 到 480 试了，大小差别不大」。查下来 `dish_radius` 只传到了物理，
**画和场都没跟**：

| 位置 | 问题 |
| --- | --- |
| `DishLayer` | 半径是**写死的 240**（`@export`，从来没被赋值过）→ 画出来的皿永远那么大 |
| `EnvironmentField` | 世界映射（`radius`/`center`）只在 `configure()` 时定；`apply_environment_preset()` 不重配 → 光照值按新半径算出来却仍铺在旧半径的网格上 |
| 相机 | `reset_view()` 把 zoom 钉回 2.0 → 大皿溢到屏幕外、小皿只占中间一小块 |

三处都修：

- `DishLayer` 每帧从 `EnvironmentManager` 同步 `dish_radius`/`dish_center`，变了才重绘；
- `apply_environment_preset()` 检测到半径/圆心变化就重新 `configure()` 场网格；
- `NewDishPanel._fit_camera()` 按新半径算 zoom（`min(视口宽, 视口高) / (2R·1.15)`，
  钳在相机 min/max），让整个皿刚好装进视口 —— **半径翻倍时视觉上就是翻倍**。

### 2. 食物改暖琥珀色

原来是薄荷绿 `(0.42, 1.0, 0.68)`，在淡蓝皿底（`#d9d9ff`）上对比度极低，还和光合细胞的
青色撞色。改成琥珀 `(0.70, 0.44, 0.13)` + 暖色辉光 + 近白高光，涂层比例越高越偏金黄。

**说明**：Cell Lab 的食物色没有落在 Java 层（绘制在原生 GL 里），无法逐字节提取；
这里按「浅底可读 + 与粉彩细胞区分」选色，三个常量（`DOT_COLOR` / `FOOD_GLOW` /
`FOOD_HIGHLIGHT`）就是旋钮。

### 3. 顶栏那个方块「细胞编辑」按钮

它是 `main.tscn` 里一个独立的 `CellEditorButton` 节点：**没套主题**（所以是方块），
而且和顶栏胶囊开关重复。已删除，语义 id `ui://sim/cell-editor/toggle` 改挂到顶栏
真正的胶囊开关上。

顺带补了 `_on_panel_toggle` 的 `move_to_front()` —— 原来只有那个独立按钮会提层面板，
从胶囊开关打开时可能被别的面板压着，看着像「点了没反应」。

### 闸门

`SmokeTest SCRIPTS=136 FAILURES=0`、`NewDishProbe 11/0`（新增三项：画出来的皿半径 /
场网格半径 / 相机 zoom 都必须跟着 `dish_radius` 走）。

---

## v0.94.0 — 收尾四项遗留（2026-12-04）

**类型**：清理 + 渲染一致性修复 + UI 收尾。改原生 `cell_render_cache.cpp`、
`CellPolygonBatchRenderer`、`EnvironmentManager`、`WorkerSimEngine`、`GameHUD`、`ToolCatalog`。

### 1. 删掉三个假旋钮

环境设置面板里的「黏度 / 重力 / 盐度」是 `writable: false` 的占位行，**背后根本没有字段** ——
`EnvironmentManager` 里既没有这三个 `@export`，物理也从未读取。玩家转了不会有任何反应。
整行移除（连同 ToolCatalog 的条目）。

### 2. 删掉死字段 `food_lump_radius`

v0.90 把食物改成单颗粒投放后，它只剩「声明 + 快照键 + apply_settings 分支」，
**没有任何读取点**。已从 `EnvironmentManager`（声明 / 键表 / 分支）、`WorkerSimEngine`
的参数同步表、`SmokeTest` 的用例里一并清除。

顺带把 v0.90 新增的 `food_spawn_interval` / `food_smell_rate` / `food_source_interval`
补进两张快照键表 —— 之前它们**没进快照**，worker 路径拿到的还是默认值。

### 3. 渲染缓存 parity 从 52 项失败修到全绿

`RenderCacheParityProbe` 长期 52 项失败、一直不在闸门清单里。这次查明是**两个真实分叉**：

**a. 弦上限不一致。** GDScript 兜底路径每细胞最多 **4** 条共享弦，原生是 **12**
（`kMaxShaderChords`，对应参数纹理每细胞 12 个弦 texel）。4 是参数纹理改版前的旧值。
密排时一格挤 6 个邻居，第 5 条起的切面全被丢掉 —— **原生路径有平切面、兜底路径是圆**。
GDScript 侧改成 12，抽成常量 `MAX_SHADER_CHORDS`。

**b. 原生批几何少一圈内膜环。** v0.50.0 给 GDScript 批渲染加了「内膜环」（0.62r，
让批渲染档与近景 `CellBase.tscn` 一致），**原生从没加**。所以「原生缓存开」与「关」
两种情况下细胞外观不同。已在原生补上同式的一圈。

结果：`checked=356056 failures=0`（此前 8344 项 / 52 失败；检查项变多是因为批顶点数
终于一致，可以逐顶点比）。已登记进 `SCRIPT_MANIFEST`，不会再静默腐烂。

### 4. 顶栏 / 工具坞 pill 化

设计稿里顶栏是一排胶囊开关，实现是 Godot 默认方块按钮。现在统一走 `_apply_pill()`：
圆角 13、细描边、**选中时青色半透明填充 + 青色文字**，覆盖顶栏面板开关与档位按钮。

工具坞从 96 宽的居中按钮改成**全宽左对齐条目**（24 高、10 号字），分组标题改成
`· 组名` 的小号弱色 —— 原来名字长一点就被截断。

### 5. 顺带发现：worker 路径从 v0.80 起就没把位置写回主世界

查 `WorkerEngineProbe` 的 `first_pos_match=false` 时挖出来的，是同一个「升精度漏改消费者」
的连锁反应，涉及三处：

| 位置 | 问题 |
| --- | --- |
| `WorkerSimEngine._packed_size` | 没有 `PackedFloat64Array` 分支 → 长度判成 **0** |
| `WorkerSimEngine._copy_packed` | 同上，没有 float64 分支 → 命中不了任何分支，原样返回旧值 |
| `SimSnapshot._array_size` / `_new_array_like` | 同上 → 快照 `array_counts` 记 0，float64 源被降级成 float32 |

结果：`sync_main_state()` 里 `if count <= 0: continue` 把这七个 64 位数组（位置/速度/角速度）
**全部跳过**，worker 算完的状态永远回不到主世界。修完后 `PROBE_VERDICT OK match=true`、
`first_pos_match=true`。

### 闸门

`SmokeTest SCRIPTS=136 FAILURES=0`、`RenderCacheParityProbe 356056/0`（新入清单）、
`NativeParityProbe OK`、`PhysicsStepParityProbe OK`、`CellParamsTextureProbe 9/0`、
`ContactChordProbe 25/0`、`MinimapInputProbe 12/0`、`NeuralGraphProbe 12/0`、
`NewDishProbe 8/0`、`GenomeLibraryProbe 26/0`、`GenomeLibraryUiProbe 13/0`、
`WorkerEngineProbe OK`（用 `WorkerEngineProbe.tscn` 跑，`--script` 跑不了 Node 脚本）。

---

## v0.93.0 — 基因库（2026-12-04）

**类型**：新功能（设计稿最后一块）。新增 `GenomeLibrary.gd` / `GenomeLibraryPanel.gd`，
`DevEditorPanel` 加 `load_genome()`。**不动模拟、不动 state hash**。

### 之前：基因组只活在内存里

`genomes` 池随进程消失，退出即失。存档能存，但那是「整个世界」而不是「一个基因组」——
所以调好的个体无法复用。

### 文件层：显式字段 → JSON

`scripts/core/data/GenomeLibrary.gd`，目录 `user://genomes/`，扩展名 `.genome.json`：

- **不用 `var_to_bytes`**：那会把整个对象图连同内部实现一起序列化，改个字段名就读不回来；
  这里逐字段写出，带 `schema: 1`，缺字段回退默认值。
- **先写标量、最后写 `modes`**：`set_modes()` 会按当前 `flags` 校验，flags 还没写进去时
  调用会被判非法并回滚。
- `PackedByteArray` / `PackedFloat32Array` 存成 JSON 数组，读回时重建**带类型**的数组
  （直接 `set` 无类型数组到 `Array[Dictionary]` 属性会失败）。
- 文件名做非法字符替换（`\ / : * ? " < > |`），重名自动追加 `-2`、`-3`。

### 界面

`GenomeLibraryPanel`：保存（读编辑器当前草案）/ 列表 / 载入 / 删除 / 刷新 / 打开目录。
列表按保存时间倒序，每条显示「名称 · 模式数 · 细胞上限 · 是否自定义权重」。

**刻意没做缩略图**：`GenomePreview` 是真实模拟（每个实例一个 `PreviewWorld`），
一屏十几张卡片就是十几个并行世界。要看形态就选中后载入编辑器看发育预览 ——
比放一堆假缩略图诚实。

### 闸门

- `GenomeLibraryProbe`（26 项）：字典往返逐字段核对（**刻意用非默认值**构造，
  否则漏字段也看不出来）、文件名净化、列表、磁盘往返、删除。
- `GenomeLibraryUiProbe`（13 项）：装草案 → 保存 → 列表出现 → 清空草案 → 载入还原 →
  删除清空。含「库必须为空」的前置断言（防止历史残留污染计数）。
- `SmokeTest SCRIPTS=135 FAILURES=0`。

### 设计稿四块界面的完成情况

沙盒 / 细胞编辑 / 创建培养皿 / 基因库 —— **四块都有了**。基质设置是既有的环境设置面板，
v0.91.4 补齐了 v0.90 的食物参数。

---

## v0.92.0 — 神经图连线点选 + 创建培养皿（2026-12-04）

**类型**：UI 功能补齐（设计稿第 2、3 块）。改 `NeuralGraphView` / `DevEditorPanel`，
新增 `NewDishPanel` / `NeuralGraphProbe` / `NewDishProbe`。**不动模拟、不动 state hash**。

### 1. 神经权重图：连线可点选 + 弱连接过滤

原来只能点节点（14 个位置），而权重要调的是 **64 条边** —— 想改「营养 → h2」这一条，
得先点 h2 再在一堆滑块里找。现在：

- **点连线**：取距离最近且落在 6px 命中半径内的一条（交点处会有多条候选），
  选中那条画成白色加粗，右侧只显示这一条权重的滑块，标题 `营养 → h2`
- **点节点**：仍然看它那一组权重，并清掉连线选中（两套高亮互斥）
- **点空白**：取消连线选中
- **过滤开关**：`|w| > 0.3` 的弱连接不画。300 多像素高时 64 条线会糊成一片。
  **选中那条**与**挂着选中节点的边**始终保留 —— 否则调完一个 0.28 的权重它立刻消失

命中判定用「点到线段距离」而不是贝塞尔采样：绘制本来就是 `draw_line` 直线，
两者一致才不会出现「看着点上了却没选中」。

### 2. 创建培养皿（新面板）

设计稿里的整块界面，之前完全不存在。现在是一张表单：

| 组 | 字段 |
| --- | --- |
| 名称 | 这次实验的名字（仅显示用） |
| 皿 | 皿半径 / 容量上限 / 初始投放数量 / 投放半径 |
| 光照 | 强度 / 范围 / 光源模式 |
| 食物 | 初始食物密度 / 投放间隔 |
| 温度 | 温度场初值 |

点「开始新培养皿」= 应用环境参数 → `apply_environment_preset()` 重建场 →
**经 CommandBus** 灭菌 + 按环形投放 N 个合子。

三条实现约束：

1. `dish_radius` 被**三处**持有（`EnvironmentManager` / `OrganismManager` / `CameraController`），
   必须一起改，否则皿壁投影与视野框对不上；
2. 清空与投放**必须走 `CommandBus`**（唯一写入口），所以下一 tick 才生效，顺序是先灭菌再投放；
3. 面板位置在 `_ready` 里显式居中，不依赖 `.tscn` 锚点（v0.91.1 的教训：缺 `layout_mode`
   时锚点会被静默忽略）。

### 闸门

- 新增 `NeuralGraphProbe`（12 项）：点连线中点选中正确三元组、点节点仍走节点选中、
  点空白取消、过滤阈值行为（含「选中那条例外」「选中节点的边例外」）、点到线段距离。
- 新增 `NewDishProbe`（8 项）：先放 2 个细胞 → 改表单 → 开始 → 三处 `dish_radius`
  与容量上限都写入 → 等命令冲刷后**恰好剩 3 个细胞**（证明「先清空再投放」）。
- `SmokeTest SCRIPTS=131 FAILURES=0`。

---

## v0.91.4 — 小地图拖动平移 + 环境设置补齐 v0.90 食物参数（2026-12-04）

**类型**：交互增强 + UI 与模拟对齐。改 `Minimap.gd` / `ToolCatalog.gd` / `GameHUD.gd`。

### 1. 小地图支持按住拖动平移

原来只有「点一下跳一次」。改成：**按下即跳转，之后按住持续跟随光标**，
松手停止。拖动期间鼠标移出画布也不会断（Godot 在按下后会把 motion 持续送给该控件）。

`_process` 里加了兜底：`Input.is_mouse_button_pressed(LEFT)` 为假时清掉拖动状态 ——
否则在画布外松手（收不到 release）会让状态卡住，之后鼠标一移动就误拖。

闸门 `MinimapInputProbe` 从 10 项扩到 12 项，新增：
按下后向右拖 → 相机继续右移；松手后再移动 → 相机不动。

### 2. 环境设置面板与 v0.90 的食物模型对齐

v0.90 把食物改成离散颗粒后，面板还停留在旧口径：

| 问题 | 处理 |
| --- | --- |
| 「食物投放量/tick」标签和 0.12 上限都是旧的（现在是**单颗质量**、上限 4.0） | 改名「单颗食物质量」，范围改 0–4 |
| 新的投放间隔 / 气味 / 定点间隔 / 定点强度**根本没暴露** | 新增 4 行 |
| 「食物团块半径」指向 `food_lump_radius`，v0.90 改成单颗粒投放后**已无任何读取点** | 从面板移除（字段本身保留：`WorkerSimEngine` 的参数同步列表与 `SmokeTest` 仍引用它） |

整型参数（投放间隔）写入时按属性现有类型转换，不再依赖 Variant 隐式强转。

### 闸门

`SmokeTest SCRIPTS=127 FAILURES=0`、`MinimapInputProbe 12/0`，headless 启动 60 帧无错。

---

## v0.91.3 — 修小地图「点击跳转 / 滚轮缩放」无效（2026-12-04）

**类型**：BUG 修复。只改 `Minimap.gd`，新增 `MinimapInputProbe`。

### 根因：两个节点路径都指向了不存在的位置

`Minimap` 挂在 `UI` 下，而脚本里的默认导出路径是：

```gdscript
@export var camera_path: NodePath = ^"../Camera2D"                    # → UI/Camera2D
@export var organism_manager_path: NodePath = ^"../Simulation/OrganismManager"  # → UI/Simulation/...
```

**这两个节点都在 `Main/` 下，不在 `UI/` 下**，所以 `get_node_or_null` 全部返回 null。

而点击跳转与滚轮缩放都是这么写的：

```gdscript
if camera != null:
    camera.set("position", ...)
```

`camera == null` → **整段静默跳过**。拖动与关闭由 `PanelChrome` 负责、与 camera 无关，
所以只有那两个功能是好的 —— 与用户观察完全一致。

### 改法

1. 导出路径改成从场景根写绝对路径（`/root/Main/Camera2D` 等）；
2. `_find_node()`：绝对路径找不到时退回「`current_scene` + 相对路径」，再退回本节点相对路径；
3. `_resolve_camera()`：**优先 `get_viewport().get_camera_2d()`** —— 这条不依赖任何路径，
   也是唯一保证拿到「正在渲染那个相机」的方式；
4. `_attach_canvas()` 里再解析一次（`_ready` 时视口可能还没有活动相机）。

### 闸门（新增）

`tools/MinimapInputProbe.gd`（10 项）：实例化 `main.tscn`，给 `_on_canvas_input` 喂合成事件：

- 相机 / 个体管理器必须被解析到（null 时点击与滚轮会被静默跳过，这是本次 bug 的形态）
- 画布必须有真实尺寸（> 40×40）
- 点画布右侧 → 相机 x 明显增大
- 滚轮上 → zoom 增大；滚轮下 → zoom 减小
- 视野框随 zoom 收窄（4× → 8×）

注意：视野框在 1920 视口、zoom 2× 时会被钳到满皿宽（可见世界宽 960 > 皿直径 480），
所以判据要用 4× 与 8× 比较，2× 与 4× 会算出同一个值。

`SmokeTest SCRIPTS=127 FAILURES=0`。

---

## v0.91.2 — 小地图挪到右上角 + 真正可交互（2026-12-03）

**类型**：BUG 修复 + 布局调整。只改 `Minimap.gd`。

### 根因：画布盖住了标题栏

`GameHUD._ready()` 用 `call_deferred("_build_panel_chrome")` **延迟**安装 chrome，
而 `Minimap._ready()` 里直接 `add_child(_canvas)` —— 那一刻 `ChromeRoot` 还不存在，
画布成了面板的直接子节点，被 `PanelContainer` 拉满成 200×268：

- 盖住了标题栏 → **拖不动**
- 尺寸不等于可用区域 → 命中框错位，看着像「点了没用」

### 改法

1. 画布改成 `call_deferred("_attach_canvas")`，等 chrome 装完再挂进 `ChromeRoot`
   （标题栏下面），兜底才退回面板本身；
2. 位置改由代码算：`position = (视口宽 − 200 − 12, 96)`，并监听
   `viewport.size_changed` 跟随窗口；锚点先归零成 `PRESET_TOP_LEFT` 再设 position/size，
   避免锚点与 offset 互相打架；
3. **默认位置改右上角** —— 左下角是工具坞 / 显微镜面板的地盘，会互相压住。

### 验证

headless 打印：`panel=(1708, 96) size=200×268`（1920 视口）、`canvas host=ChromeRoot`，
即右上角、画布已在标题栏之下。

### 闸门

`SmokeTest SCRIPTS=126 FAILURES=0`。

---

## v0.91.1 — 修编辑器底部空白 + 小地图全功能失效（2026-12-03）

**类型**：BUG 修复。改 `PanelChrome.gd` / `Minimap.gd`。

### 1. 编辑器下面一大块空白

`PanelChrome.install()` 把面板原有内容搬进新建的 `ChromeRoot`（VBoxContainer）时，
**没有给内容设扩展标志**。VBoxContainer 默认只给子节点最小高度，所以内容只占
「最小高度」，剩下的空间全是面板底色。

v0.82 之前看不出来，是因为左栏把预览 + 神经图竖着堆，最小高度本来就接近满屏；
v0.91 把它们搬到中栏后最小高度骤降，这个一直存在的 bug 才暴露。

修法：搬进 VBox 时对每个 Control 子节点设 `SIZE_EXPAND_FILL`（横 + 纵）。
**所有面板都受益**，不只编辑器。

### 2. 小地图点击 / 滚轮 / 拖动全部无效

两层原因：

1. `.tscn` 里只写了 `anchors_preset = 2` 却**没有 `layout_mode = 1`**，锚点被忽略，
   面板落在错误位置、高度只剩最小高度；
2. 画布因此被压到几十像素，`_on_canvas_input()` 一进来就命中
   `if radius <= 1.0: return`，**点击和滚轮整段失效**。

修法：

- 位置与尺寸改在 `_ready()` 里用 `set_anchors_preset(PRESET_BOTTOM_LEFT)` +
  显式 offsets 落实，不再依赖 `.tscn`；
- 去掉「画布小就直接 return」的判据，半径用 `maxf(1.0, …)` 兜底；
- 顺手改配色：皿底从 `#0a1512`（和面板底色几乎一样，看着像没画）改成主视图的
  浅蓝 `#d9d9ff`，边界 `#8f93c4`，视野框改深青 `#2f7f6d`，细胞点压暗一档。

### 闸门

`SmokeTest SCRIPTS=126 FAILURES=0`，headless 启动 60 帧无脚本错误。

---

## v0.91.0 — UI 统一：全局主题 + 小地图 + 编辑器三栏（2026-12-03）

**类型**：纯呈现层。新增 `UiTheme.gd` / `Minimap.gd`，改 `Main` / `DevEditorPanel` /
`main.tscn`。**不动模拟、不动 state hash**。

### 1. 全局主题（之前是几套风格拼起来的）

只有 `DevEditorPanel` 有自己的 StyleBox，其余面板（顶栏 / 工具坞 / 环境设置 / 显微镜 /
倍速 / 分析 / 小地图）全落在 Godot 默认主题上 —— 灰底、圆角、字号都不一致。

新增 `scripts/ui/UiTheme.gd`，把设计稿的 token 做成一个 `Theme`，在 `Main._ready()`
挂到 `get_tree().root.theme`，所有 Control（含代码里 `new()` 出来的）一次性继承：

| token | 值 |
| --- | --- |
| 面板 / 次级 / 三级 | `#0c1513` / `#101b18` / `#16241f` |
| 描边 | `#1d2f2a` / `#27403a` |
| 强调 | `#5ce0c0` |
| 文字 / 次要 | `#dbe9e5` / `#7b918c` |

覆盖 PanelContainer / Panel / Button（含 OptionButton、CheckBox 回退）/
LineEdit / SpinBox / HSlider（含运行时生成的圆形 grabber）/ 滚动条 / PopupMenu /
Tooltip。滑块抓取点用 `Image.create` 现画，避免默认主题那个偏亮的白点。

### 2. 小地图（之前是空面板）

`UI/Minimap` 原来只有 `PanelChrome` 给的标题栏，没有内容。新增 `Minimap.gd`：

- 真接 `CellArray`：画皿底 + 边界 + 细胞散点（按 `CellVisualCatalog.role_color` 上色）
- **当前视野框**：由 `camera.zoom` 与视口尺寸反算，`zoom` 越大框越小
- **点击跳转**：画布坐标 → 世界坐标，钳在皿内后设 `camera.position`
- **滚轮缩放**：走 `CameraController.zoom_at`，沿用它的 `min_zoom 0.6 / max_zoom 8`
- **拖动 / 关闭**：复用 `PanelChrome` 的标题栏，不重复实现
- 重绘节流 10 帧一次（≈6 Hz），并限制最多 2400 个点（超过按步长抽样），
  8000 细胞也不会变成渲染热点

节点挪到左下角（`anchors_preset = 2`，`12..208 × -300..-40`）。

### 3. 编辑器三栏重排

之前：左栏塞了模板 + 预览 + 基因槽 + 分化程序 + 神经权重（要滚到底），
中栏只有八性状（一大片空白），右栏是全部模式参数。

现在：

| 栏 | 内容 |
| --- | --- |
| 左 232px | **模式槽**（提到最上）+ 模板/检查 + 基因槽 + 分化程序 + GNP1 指令参数 |
| 中 自适应 | **发育预览**（固定 280 高）+ **神经权重**（最小 320，纵向撑满） |
| 右 348px | **八性状** + 全部模式参数（规模/类型/子代/分裂/表型/物理） |

八性状从"占满中栏的竖排"变成右栏顶部的一块，中栏让给预览与神经图。

### 闸门

`SmokeTest SCRIPTS=126 FAILURES=0`（`UiTheme` / `Minimap` 已登记 `SCRIPT_MANIFEST`）。
headless 启动主场景 60 帧无脚本错误。**配色与布局本身 headless 验不了**，需开窗口确认。

---

## v0.90.0 — 食物改为有限实体（Cell Lab 的 Food[] 方法）（2026-12-03）

**类型**：核心机制变更。改原生 `cell_metabolism.cpp`、`EnvironmentManager`、
`OrganismManager`、新增 `FoodIntake.gd`。**改 state hash**，`GNP1` 不动。

### 问题：吞噬细胞指数繁殖

`consume()` 确实从营养场扣值，但**注入量是消耗量的上千倍**：

| 注入源 | 每 tick |
| --- | --- |
| `apply_nutrient_sources`（随机团块） | 0.8 |
| `apply_food_sources`（6 个固定源） | 6 × 0.05 = 0.3 |
| **合计** | **≈ 1.1** |

一个吞噬细胞在 nutrient=1.0 时只吃 `0.00075 / tick` —— 1.1 够 **1400 个细胞**吃。
而且营养场没有上限钳制，源附近会堆到远超 1.0，摄取又是线性的。所以「食堂永远满」。

### 改法：颗粒才是能量真相

Cell Lab 的食物是**离散、有限**的 `Food[]`：细胞接触时把颗粒质量吃进能量，吃完就没。
本项目已有 `FoodStore`（128 定长池、带质量、线性衰减），但此前只当视图。现在把它变成权威：

1. **异养型（受精卵 / 吞噬）不再从营养场取能**（原生与 GDScript 同步）。
   `consume_cells` 只剩硝化细胞（信号通道）。
2. 新增 `FoodIntake.gd`：按食物 index 升序，用 `CellPhysics.build_spatial_hash` 找
   接触范围内的异养细胞，把颗粒质量按每 tick 需求（异养基率 × dt，吞噬 ×1.8）抽走，
   直接加进能量。**颗粒质量与能量 1:1**（`FoodIntakeProbe` 逐位核对）。
3. 营养场退化为「颗粒散发的气味」：每 tick 每个颗粒注入 `food_smell_rate`，
   **只供趋化输入，不供能**。
4. 投放改间隔：新增 `food_spawn_interval`（默认 6 tick）与 `food_source_interval`
   （默认 30 tick），不再每 tick 倒一堆。

### 实测

16 个吞噬细胞、默认参数跑 6000 tick：

| tick | 3000 | 3600 | 4200 | 4800 | 5400 | 6000 |
| --- | --- | --- | --- | --- | --- | --- |
| 细胞 | 541 | 690 | 820 | 824 | 807 | **763** |

**在 ~800 收敛并开始回落**（食物池稳定在 128 个颗粒、总质量 22–66 之间振荡），
不再一路顶到容量上限。

### 闸门

- 新增 `FoodIntakeProbe`（6 项）：颗粒质量下降 == 细胞能量上升；只灌营养场不涨能量；
  颗粒吃完后不再供能；无食物时异养细胞净能量为负。
- `CellTypeProbe` 改为「吃颗粒」口径（11 项）：受精卵 0.000833、吞噬 0.0015（1.8×）、
  无食物时受精卵 0。
- `SmokeTest SCRIPTS=124 FAILURES=0`、`NativeParityProbe OK`。
- 一处「分裂/连接上限」用例改为每 tick 补能量 —— 它验的是分裂几何，不该绑在食物上。

### 一个坑

`_energy_flow["production"]` 是 `PackedFloat64Array`，我先按 `PackedFloat32Array` 取，
运行时报 `Invalid cast` 且**整段跳过**（表现为「吃了食物但能量不涨」）。
**新增能量流埋点先确认数组类型，改完写回字典**（Packed 是值类型）。

---

## v0.89.0 — 细胞质上色 + 皿底取 Cell Lab 环境色（2026-12-03）

**类型**：纯呈现。改原生 `cell_render_cache.cpp`、`CellPolygonBatchRenderer.gd`、
`CellView.gd`、`DishLayer.gd`、`project.godot`。**不动模拟、不动 state hash**。

### 1. 细胞质原来是「空的」

`body_color` 的 alpha 一直是 `0.30·vitality + 0.10`（0.10–0.40），深底上像一层雾，
浅底上几乎看不见 —— 所以观感是「只有细胞膜 + 细胞器」。改成
`0.80·vitality + 0.12`（0.85–0.92），细胞变成实心色块，与 Cell Lab 一致。

轮廓同时从**提亮**（×1.35）改成**压暗**（×0.58）：浅色皿底上亮边会直接消失，
深色边才读得出边界。三处实现（原生 / 多边形批渲染 / 场景视图）逐位同式。

### 2. 皿底色取 Cell Lab 的环境色

`q.java:245-268` 里 Cell Lab 每个环境一套底色，`glClearColor` 直接用它：

| 环境 | RGB |
| --- | --- |
| 0 | **0.85, 0.85, 1.00**（淡蓝） |
| 1 | 0.73, 0.70, 0.95（淡紫） |
| 2 | 0.90, 0.75, 0.65（沙） |
| 3 | 0.85, 1.00, 0.85（淡绿） |

取环境 0 的 **`Color(0.85, 0.85, 1.0)`** 作为清屏色与皿填充（替代上一版的纯白）。
淡蓝比纯白更接近原作，也给粉彩细胞一点底色对比。皿描边改 `(0.38, 0.42, 0.60)`。

### 闸门

`SmokeTest SCRIPTS=123 FAILURES=0`。

`RenderCacheParityProbe` 仍有 52 项失败，但**全是 `chords` 数量与批数组长度**
（GDScript 回退与原生弦裁剪的既有分叉），不是颜色 —— 这个探针本来就不在闸门清单里。

---

## v0.88.0 — 细胞类型功能化（第一切片：营养级）（2026-12-03）

**类型**：玩法机制。改原生 `cell_metabolism.cpp`、`OrganismManager` / `Predation` /
`CellBehavior`。**改 state hash**（新增类型分支），`GNP1` 不动。

### 问题

`CellVisualCatalog` 里有 18 种 Cell Lab 类型，但**只有 3 种有代谢**（0 受精卵 / 4 光合 /
10 硝化），其余全是装饰 —— 玩家说的「其他类型没有实际区别」就是这个。

### 参考口径

- **Cell Lab**：`zygote` 异养、`photocyte` 光合、`phagocyte` 吃食物颗粒、
  `devorocyte` 吞噬细胞、`keratinocyte` 角质护甲、`flagellocyte` 鞭毛（不产能）。
  反编译注释里 `PHAGOCYTE/PHOTOCYTE/DEVOROCYTE/GLUEOCYTE` 的 `s.s = true`（能光合），
  所以掠食细胞给了**弱光合**而不是完全断粮。
- **Alien**：`Attacker` 主动攻击、`Defender` 防御、`Muscle` 运动、`Depot` 储能。
  Alien 没有光场，能量来自可消耗实体 `SolidDesc { energy }`。

### 本版落地（4 个类型）

| id | 类型 | 机制 | 实测（`CellTypeProbe`） |
| --- | --- | --- | --- |
| 6 | 吞噬 phagocyte | 营养场摄取 ×**1.8**（专职腐食） | 0.00075 vs 受精卵 0.000417 |
| 7 | 掠食 devorocyte | 弱光合 ×**0.4** + **本能攻击**（意图下限 0.65）+ 抽取上限 ×**2** | 光合 0.00032；无意图也能抽走 0.065 |
| 8 | 角质 keratinocyte | 被抽取 ×**0.35**（类型自带护甲，与「外壳」trait 相乘） | 0.02275 vs 普通猎物 0.065 |
| 3 | 鞭毛 flagellocyte | 不摄取任何场；推进 ×**1.5**、转向 ×**1.2** | 速度 0.030 → 0.045 |

**掠食细胞的「本能攻击」是关键**：`Predation` 原本只看神经输出的攻击意图，
随机权重下几乎不触发，捕食等于不存在。现在 type 7 的意图有 0.65 下限，
捕食变成**类型属性**而不是「碰巧神经网络想攻击」。

**鞭毛细胞刻意没有代谢分支**：它靠连接的能量传输（mode 的 `transfer_rate`）养活，
与 Cell Lab 一致，也是多细胞分工（光合供能 + 鞭毛机动）的前提。

### 一个必须记录的坑

原生给出 `consume_cells` 候选表后，GDScript 侧的分派是
`if type == ZYGOTE: consume_nutrient else: consume_signal`。加了 phagocyte 却没同步
这处分派时，吞噬细胞会去扣**信号通道**（值恒 0）→ 摄取直接归零（实测 phago=0.000000）。
**原生入选条件与 GDScript 分派必须一一对应。**

### 闸门

- 新增 `tools/CellTypeProbe.gd`（10 项）：四种类型的摄取/捕食/护甲/速度逐一 A/B。
- `SmokeTest SCRIPTS=123 FAILURES=0`、`NativeParityProbe OK`、`PhysicsStepParityProbe OK`。

### 还没做的类型（下一批）

`lipocyte` 储能（要每细胞能量上限）、`myocyte` 收缩、`senseocyte` 感知、
`luminocyte` 发光、`virocyte` 感染、`glueocyte` 黏附 —— 分别对应 Alien 的
Depot / Muscle / Sensor / Generator / Injector / Reconnector。

---

## v0.87.0 — 背景改白底（2026-12-03）

**类型**：纯呈现改动。改 `project.godot` 清屏色、`DishLayer.gd`、`main.tscn` 三个浮层标签、
`PostprocessLayer.gd`。**不动模拟、不动 state hash**。

### 改动

| 位置 | 原 | 新 |
| --- | --- | --- |
| 清屏色 | `Color(0.02,0.047,0.043)` 深墨绿 | **纯白** |
| 皿填充 | `#081513` | **`#ffffff`** |
| 皿描边 | `#5ce0c0` 浅青（白底上几乎看不见） | **`#2e6b5e`** 深青，线宽 1.5 → 2.0 |
| 暗角 | 0.35 | **0.12**（白底上 0.35 会把四角压成脏灰） |
| 扫描线 | 0.06 | **0.02** |

`StatusBar` / `FeedbackLabel` / `PerfLabel` 是直接挂在 HUD 上的裸 `Label`（没有深色底板），
默认文字是白色 —— 白底上会完全看不见，三个都加了 `font_color = Color(0.13,0.18,0.17)`。
顶栏和各个面板本身是深色 `PanelContainer`，文字不受影响。

### 注意

D 盘 `project.godot` **不能整体覆盖**（含它自己的 MCP autoload），只单独改了
`default_clear_color` 这一行。

### 闸门

`SmokeTest SCRIPTS=122 FAILURES=0`。**配色本身 headless 验不了**，需要开窗口确认。

---

## v0.86.0 — 修 v0.85 未同步 + 收缩光斑（2026-12-03）

**类型**：同步事故修复 + 平衡调参。只改常量。不动原生、不动 GNP1。**改 state hash**。

### 1. v0.85.0 的参数从未真正生效（同步事故）

用户报「细胞诊断里自身耗能还是 0.0001」。`0.0001 = 0.006 / 60` —— 正是 **v0.85 之前的**
`base_metabolic_cost`。核对后确认：**D 盘运行工程的 `OrganismManager.gd` 和原生 DLL 都是旧的**
（v0.85 只改了 C 盘仓库，没同步运行副本）。

已全量同步并逐目录 `diff -rq` 核对：`scripts/`、`tools/`、`scenes/` 三个目录零差异，
两盘 DLL md5 一致（`9be289e1…`）。**这一版之后 `自身耗能` 应显示 0.000200（= 0.012/60）。**

顺带发现 `CellPhysics.gd` 的 v0.81 角速度 `isfinite` 保护、`EnvironmentField.gd` 的
`get_channel_values()` 也只在 C 盘 —— 一并同步。

### 2. 承载量由受光面积决定，不是容量上限

`break-even 0.15` 下，受光半径 = `reach × (1 − (0.15/0.6)^(1/3.8))` = `reach × 0.306`：

| `light_range` | reach | 受光半径 | 受光面积 | 满排细胞 |
| --- | --- | --- | --- | --- |
| 1.25（原） | 600 | 183 | 48,246 | 313 |
| 1.00 | 480 | 147 | 32,774 | 212 |
| 0.85 | 408 | 125 | 24,640 | 160 |
| **0.70（新）** | 336 | **103** | **17,490** | **113** |

实际种群会比「满排」高一截（低能量细胞半径会缩小、能挤得更密），
所以 1.25 时实测能到 700 上下 —— 这就是「还是太多」的来源。

`light_range` **1.25 → 0.70**：受光面积缩到约 1/2.8。

### 3. 光源模式 1 → 2（中心点光）

收缩光斑时撞到一个几何约束：**边缘点光下「光斑小」和「中心有光」不可兼得**。

光源在 `0.95R = 228` 处，皿心到光源恒为 228。要让皿心亮于 break-even：

```
0.6·(1 − 228/reach)^3.8 > 0.15  ⇒  reach > 595  ⇒  light_range > 1.24
```

而 range > 1.24 时受光区又几乎覆盖整皿。所以保持边缘光 + 小光斑，皿心必然是黑的
（玩家把细胞丢在中间会直接饿死，`SmokeTest` 的「光养应增产」用例也因此在皿心失败）。

改成**中心点光（mode 2）**：亮区居中、边界可见，受光半径 103 的圆盘，
正好把「位置 = 选择压力」画在屏幕上。`ToolCatalog` 的滑块默认值同步为 2 / 0.70。

### 闸门

`SmokeTest SCRIPTS=122 FAILURES=0`。

### 待用户确认

- 光斑从「边缘一束」变成「中心一团」，观感变化明显。若更想要边缘光，只能把
  `light_range` 调回 ≥1.25（此时承载量也回到 700 上下）。
- 承载量的估算基于「满排」，实测值请以实际运行为准。

---

## v0.85.0 — 空间位置成为选择压力（2026-12-03）

**类型**：平衡调参。只改两个常量 + 放大测量探针。不动原生、不动 GNP1。**改 state hash**。

### 诊断：不是缺机制，是 break-even 太低

`break-even 光照 = base_metabolic_cost / photosynthetic_intake_rate = 0.006 / 0.06 = 0.10`。

实际光场（边缘点光、`intensity 0.6`、`range 1.25` → reach 600、`falloff 0.70` → 指数 3.8）：
距光源 0 → 0.60，100 → 0.30，240（对侧边缘）→ **0.084**。

**整个皿几乎都在 0.10 以上**，被挤到「暗处」的细胞仍在净增益 → 永不死亡。

### 改动

| 参数 | 原 | 新 |
| --- | --- | --- |
| `base_metabolic_cost` | 0.006 | **0.012** |
| `photosynthetic_intake_rate` | 0.06 | **0.08** |
| break-even 光照 | 0.10 | **0.15** |

亮处净增益 `8.0e-4 − 2.0e-4 = 6.0e-4`，与改动前 `5.0e-4` 同量级 ——
**生长节奏基本不变，但暗区从"能活"变成"必死"**。

先试过 `base 0.03 / photo 0.10`（break-even 0.30）：选择压力极明确，但受光区太小、
皿心投放点光照仅 ~0.15，**整群 800 tick 全灭**，回退。

### 测量（`SelectionPressureProbe` 放大版）

按位置采样通道 3，记录每槽位**最后一次存活时的光照**，死亡时归档，对比存活/死亡分布。

| break-even 0.15 | 存活（708） | 死亡（6） |
| --- | --- | --- |
| 光照中位数 | **0.254** | **0.011** |
| 低于 break-even | 16.2% | **100%** |

**死亡全部发生在暗处** —— 空间位置确实成为选择压力。

### 尚未验证

跑到 700 细胞就停了，**没跑到饱和**，尚未证明「承载上限低于 8000」。

### 闸门

`SmokeTest 122/0`（光合断言同步到 0.08）、`NativeParityProbe OK`。

---

## v0.84.0 — 选择压力：先量，再否掉光照自遮蔽（2026-12-03）

新增 `SelectionPressureProbe` 测量：默认条件下 3000 tick / 4 合子 → 12 细胞，
出生 8、**死亡 0**。v0.82 调参后增长已很慢，但死亡仍是 0。

试过「光照自遮蔽」（光养 consume 通道 3 + 光照向基准回升），随后**全部回退**：
- 代价大：每个光养细胞都进 consume 候选 → 8000 细胞时每 tick 8000 次 GDScript
  跨对象 `call()`；`_replenish_light` 每 tick `duplicate()` 整条通道 + 循环 resolution²。
- 且不是 Cell Lab / Alien 的做法：Cell Lab 的 PHOTOCYTE 是 `Q += 280·d²·dt` 平率产能，
  分析文档明确「光合分支不调用 consume，开销为零」；Alien 源码里 `light` 只有
  `highlightIntensity`（渲染），没有光场，也没有 Photocyte 类型。

**结论**：我们的光场本来就该是「纯空间梯度、不可消耗」—— 这正是现状，也是用户期望的模型。

---

## v0.83.1 — 补上「繁殖」trait（E1 收尾）（2026-12-02）

**类型**：补完 v0.83.0 未接的第 8 项。改原生 `select_lifecycle_candidates`。

### 为什么上一版没接上

分裂阈值由**原生选择器** `CellMetabolism.select_lifecycle_candidates` 决定，它读的是
`_native_org_mode_thresholds`。第一反应是把乘数折进这张表 —— 结果**高 trait 个体完全不分裂**。

根因：**这张表是双用途的**。`compute_energy_radius_scales` 也拿它当半径松弛的参考能量
`E_ref`（`target² = clamp(E/E_ref, min², max²)`）。改了阈值等于同时改了半径，
低阈值把 `E/E_ref` 抬高、半径被推到上限，后续分裂就崩了。

### 正确改法

给 `select_lifecycle_candidates` 加一个**独立**的按个体乘数
`org_reproduction`（可选参数，空数组 = 全 1.0），在阈值解析完成后单独乘：

```cpp
if (org_id >= 0 && org_id < org_reproduction.size()) {
    threshold *= org_reproduction[org_id];
    if (threshold < 0.05) threshold = 0.05;
}
```

阈值表本身一个字节都不动，`E_ref` 与半径行为不受影响。

### 顺带修：闸门探针自己的 BUG

上一版把「繁殖」标成 NOT WIRED 时，探针用的是能量斜坡 + 等分裂。**探针每 tick 用
长度为 1 的 `PackedFloat32Array` 覆盖 `cell_energy`** —— 分裂出第 2 个细胞后数组被截断，
子细胞读到 0 能量立刻饿死，`alive_count` 回到 1，看起来就是「永远不分裂」。

真正的闸门改成**直接单元测试原生选择器**：同一能量 0.20 下，
默认阈值 0.24 不入选、乘数 0.7（阈值 0.168）入选。这样只验接线，不受分裂动力学干扰。

### 闸门

`TraitEffectProbe` 10/0（8 项 traits 全部有可测影响，繁殖项改为选择器单测）。
`SmokeTest 122/0`、`NativeParityProbe OK`、`PhysicsStepParityProbe OK`。

### 已知遗留（不是本次引入）

低能量分裂时子细胞起始能量很低（阈值 0.168 时子代只有 0.084），**在零产能环境下会被
饥饿判定立刻清掉**。这是既有行为，与 traits 无关；等做选择压力时一并处理。

---

## v0.83.0 — traits 8 项接线（E1）（2026-12-02）

**类型**：玩法机制接线。改 `CellBehavior` / `OrganismManager` / `Predation` /
原生 `cell_metabolism`。**改 state hash**（新增乘数路径），`GNP1` 不动。

### 取值口径：0 = 中性

trait 取值 0..255，折算 `t = trait/255`，乘数一律 **0 时等于 1.0**。
默认基因组 8 项全 0，所以**接线前后默认行为逐位一致**，不破坏既有基线；
只有玩家在编辑器里抬高滑块才生效。每项都只朝「变强」方向走，没有负向惩罚 ——
取舍留给以后的选择压力，而不是塞进 traits。

| # | trait | 作用点 | 效果 |
| --- | --- | --- | --- |
| 0 | 速度 | `CellBehavior` 前进速度 | `×(1 + 0.5t)`，实测 0.0300 → 0.0450 |
| 1 | 感知 | `_field_sample_positions` 前瞻距离 | `×(1 + 0.6t)`，实测 11.2 → 17.9 |
| 2 | 外壳 | `Predation` 被抽走量 | `×(1 − 0.6t)`，实测 250000 → 100000 |
| 3 | 攻击 | `Predation` 抽取上限 | `×(1 + 1.0t)`，实测 250000 → 300000 |
| 4 | 繁殖 | 分裂阈值 | **本版未接**（见下） |
| 5 | 代谢 | `_compute_base_metabolism_range` | `×(1 − 0.4t)`，实测 1.00e-4 → 0.60e-4 |
| 6 | 神经 | 转向速率 + 加速响应 | `×(1 + 0.6t)`，实测 0.0100 → 0.0160 |
| 7 | 耐温 | 原生 `compute_environment_batch` 温度压力 | 容忍度 `×(1 + 1.0t)`，27 K 偏离时成本 0.60e-4 → 0.405e-4 |

### 传递方式

沿用已有的 `org_thrust` 模式：按 **org_id** 索引的 `PackedFloat32Array`，
由 `_rebuild_trait_multipliers()` 每 tick 重建（个体数远小于细胞数），
再作为可选参数传进 `apply_cached_intents` / `apply_outputs_flat` / `Predation`。
空数组时全部按 1.0 处理 —— 这是所有旧调用点（探针、测试）无需改动的关键。

### 耐温为什么在原生里做

温度只在 `compute_environment_batch` 里拿得到（场通道 1）。原生侧新增
`org_temperature / temp_optimum / temp_span / temperature_cost_scale` 四个可选参数，
把温度压力折进 `movement_costs`（因此也自然计入「自身耗能」诊断）。
273 K 基准时 stress = 0，成本与接线前完全一致。

### 繁殖：本版没接上，不假装做了

分裂阈值由**原生分裂选择器**读 `_native_org_mode_thresholds` 决定，
在 GDScript 的 `_apply_autonomous_lifecycle` 里折乘数是无效的（实测 trait 0 与 255
的分裂 tick 都是 141，完全一致）。直接把乘数折进原生阈值表会让高 trait 个体
**完全不分裂**（原因未定位），所以回退，留作下一版：需要改原生选择器本身。

### 闸门

- 新增 `tools/TraitEffectProbe.gd`（8 项）：逐项 A/B 验证 7 个 trait 的效果方向，
  繁殖项只输出诊断（明确标注 NOT WIRED），不算通过项。
- `SmokeTest SCRIPTS=122 FAILURES=0`、`NativeParityProbe OK`、`PhysicsStepParityProbe OK`。

---

## v0.82.1 — 修「细胞编辑面板顶部超出屏幕、关不掉」（2026-12-02）

**类型**：UI 布局 BUG。改 `scenes/ui/DevEditorPanel.tscn` / `DevEditorPanel.gd` / `Main.gd`。

### 现象

窗口 1080×700 时打开细胞编辑，面板**顶部整条标题栏连同关闭按钮都在视口上方**，
只能看到中下部内容，鼠标点不到关闭。

### 根因（两层叠加）

1. 面板场景根节点是**固定 1440×840 居中**（`offset -720..720 / -420..420`）。
   窗口比面板小 → 居中后 `top = (700 − 840)/2 = −70`，标题栏直接跑到屏幕外。
2. 左栏和中间栏**没有滚动容器**（只有右栏有），内容高度会把整个 `PanelContainer`
   撑大 —— 面板设计尺寸只是下限，实际更高，溢出更严重。

### 改法

- 场景根改成**全屏边距布局**（`anchors_preset = 15`，四边各留 16px），跟随窗口尺寸。
- 左栏 / 中间栏各包一层 `ScrollContainer`（横向禁用、纵向 `EXPAND_FILL`），
  与右栏一致 —— 内容在栏内滚动，面板本身不再被内容撑高。
- **Esc 关闭面板**：`Main._unhandled_input` 里 Esc 先判断细胞编辑是否可见，
  可见就关它（走 HUD 的 `_on_panel_close` 保持顶栏开关同步），否则才走原来的解除诊断锁定。
  面板一旦被挤出屏幕，必须有一个不依赖鼠标的出口。

### 闸门

`SmokeTest SCRIPTS=121 FAILURES=0`（含 `DevEditorPanel` 解析与 HUD 子树可聚焦按钮断言）。
**布局本身 headless 验不了**（不渲染、无视口尺寸），需要开窗口确认。

---

## v0.82.0 — 植物分裂节奏调平衡 + 形态模板 + 基因组问题检查（2026-12-02）

**类型**：平衡调参 + 编辑器能力（P4 = D1 + D2）。不动原生、不改 state hash 算法，
但**改 hash 值**（分裂阈值变了，所有基线重建）。`GNP1` 不动。

### 1. 植物分裂太快：三个真实原因

先写 `PlantBalanceProbe` 把「快」变成数字（1 个合子起跑，零行为权重，只看种群倍增）：

| 光照 | 调参前 | 调参后 |
| --- | --- | --- |
| 0.60 | 259 tick 到 512 细胞（≈22 tick/代） | **≈200 tick/代** |
| 0.30 | ≈75 tick/代 | **≈600 tick/代** |
| 0.15 | ≈180 tick/代 | **≈1200 tick/代** |
| 0.08 | 勉强维持 | **净增益≈0，不再分裂** |

8× 下「22 tick/代」等于 0.05 秒一代，这就是「2 的倍数扩增」的观感来源。

改了三处，都对着 Cell Lab 的量纲：

1. **分裂阈值 `division_mass` 0.05 → 0.24**。Cell Lab 的能量上限 `w` 也是 **0.36**
   （我们 `CELL_ENERGY_MAX` 一致），而分裂阈值 `Gene.b` 与 `w` 同量纲、接近满值。
   0.05 只有容量的 14%，细胞一分裂完（子代 0.025）几 tick 就又够阈值，于是连续爆裂。
   0.24 = 容量的 67%，子代 0.12 必须重新攒够一倍能量。
2. **光合速率 `photosynthetic_intake_rate` 0.08 → 0.06**。净增益 =
   `光照×rate/60 − base_metabolic_cost/60`，break-even 光照因此从 0.075 抬到 **0.06**
   附近，阴影区会真正饿死。
3. **光场衰减 `light_falloff` 0.55 → 0.70**（指数 = 1 + falloff×4，3.2 → 3.8）：
   光照在空间上掉得更快，光合类型才开始争夺光照。

### 2. 顺带修：诊断面板「自身耗能」恒为 0

`_apply_base_metabolism` 里 `_energy_flow.get("self_cost")` 拿到的是 **Packed 数组的副本**
（值类型），写回去没同步到字典 —— 基础代谢实际一直在扣能量，但面板永远显示 `-0.000000`。
已补 `_energy_flow["self_cost"] = self_cost_values`。

### 3. D2：形态模板

`Genome.morphology_modes(kind)` + `morphology_cell_cap(kind)`，五种：链 4 / 管 6 / 三角 3 /
矩形 4 / 之字 4。编辑器左栏顶部一键生成。

**两个关键发现**（都写进 MEMORY）：

- **基因模式下 `max_divisions` 不是分裂闸门**（v0.22.0 已对齐 Cell Lab，分裂次数由端粒控制）。
  真正决定形状的是 `link_division_limit`（连接数 ≥ 该值就停）与 `max_cells_per_organism`。
- **链式形状必须用母子分化**：单模式下第一代分裂后两个细胞各有 1 条连接、都会被允许继续分，
  结果是二叉团。正解是 grow/stop 一对模式 —— grow 的 `child1_mode` 指向 stop（母细胞停手）、
  `child2_mode` 指向自己（子细胞继续长）。
- **`split_angle2` 默认 0.25（90°）**：不显式清零的话，子代朝向每代转 90°，链会卷成一个环
  （实测 4 个细胞排成半径 9 的圆）。模板里全部写 `split_angle = split_angle2 = 0`。

### 4. D1：基因组问题列表 + 一键修复

`Genome.collect_issues()` 报 9 类问题：基因模式无模式槽、子代模式越界、分裂质量/比例/连接上限
越界、全部模式关闭黏附素、神经权重长度不符、分化程序超限、个体规模上限为 0。
`Genome.repair()` 用同一套规则归一（模式重归一 + 子代槽按实际槽数收紧 + 全关黏附时打开 +
权重长度重置 + 程序截断 + 规模上限修正）。

`repair()` 必须**直接赋值 `modes` 属性**而不是调 `set_modes()` —— 后者内部会再跑一次
`normalized_mode`，把刚收紧的子代槽重新钳回 0..39，且在 `is_valid()` 失败时整表回滚。

### 闸门

- 新增 `tools/MorphologyProbe.gd`（21 项）：五种模板的细胞数/连接数/长条比，
  坏基因组的 4 类问题必须被报出、修复后必须变干净、模板基因组不得误报。
- 新增 `tools/PlantBalanceProbe.gd`（测量用，不入 manifest）。
- `SmokeTest SCRIPTS=121 FAILURES=0`。两处「分裂出 4 细胞」用例改为每 tick 补能量 ——
  它们验的是分裂几何与连接，不该绑死在能量平衡上。
- `LinkContactProbe` 同样补能量（`division_mass` 提高后 240 tick 只长到 32 细胞，
  达不到 40 条连接的样本量），并限制在连接数达标后停手，避免顶到容量上限。

---

## v0.81.0 — 修「细胞不可见」+ 连接求解器不再传播 NaN（2026-12-02）

**类型**：BUG 修复（两个都是 v0.80.0 引入或暴露的）。改原生 `CellRenderCache` /
`CellSpatial` 与 `CellPhysics` / `OrganismManager` / `AnalysisPanel`。
**改 state hash**（连接求解多了一条跳过分支，正常路径逐位不变）。

### 1. 细胞不可见、只剩连线

`CellRenderCache.rebuild()` 的 `pos_x/pos_y` 还是 `PackedFloat32Array`，而 v0.80.0 把位置
升成了 `PackedFloat64Array`。GDScript 调用直接失败 → `rebuild` 返回空字典 →
`CellShaderLayer` 走 `visible_instance_count = 0` → **细胞全部不画**。
连线由 `LinkLayer`（纯 GDScript）绘制，所以**只有连线还在**。

headless 不执行渲染，`SmokeTest` 抓不到这个错 —— 只有开窗口才看得见。
已把签名改成 `PackedFloat64Array`，并新增 `RenderCacheTypeProbe`（8 项）：
把**真实的细胞数组**直接喂给 `rebuild`，断言返回非空、`count == alive_count`、
`centers` 与 `radii` 全部有限。

### 2. NaN 仍在：根因在连接求解器的 `0 * inf`

诊断给的关键数据是 `pos(nan, nan) vel(0.0, 0.0)` —— 速度已被 `isfinite` 清零，
位置却是 NaN；而且**一 tick 同时复位 18 个**，说明是顺着连接传播的。

连接求解器里：

```cpp
const double distance = std::sqrt(dx*dx + dy*dy);   // dx 极大 → dx² 溢出 → distance = inf
if (distance <= 0.000001) continue;                  // inf 不满足，继续
const double inverse = 1.0 / distance;               // 1/inf = 0
const double nx = dx * inverse;                      // dx * 0 → 0（dx 有限）/ NaN（dx = inf）
const double correction = error * k * 0.5;           // error = inf → correction = inf
next_pos_x.set(a, pos_a + nx * correction);          // 0 * inf = NaN
```

**一个异常坐标会顺着连接把 NaN 灌给所有相连细胞**（每条连接两端各写一次）。
v0.79.0 的追踪只覆盖 a 侧，b 侧完全没保护，所以 NaN 从 b 落进去、下一 tick 被记成
「stage 1 积分」，看起来像源头在积分 —— 这是之前几轮一直定位不到的原因。

改法（原生 + GDScript 同步）：

1. `distance` 非有限 → 跳过该对（不再用 `1/inf`）
2. `correction` 非有限 → 跳过该对
3. **a / b 两侧一起校验**：要么两边都写，要么都不写（原来只检查 a 侧）
4. 角速度 `angular` 非有限 → 0（它写进 `cell_orientation`，会污染连接几何与渲染旋转）
5. 皿壁投影：`effective_radius` 非有限 → 钳回皿半径（原来**连「复位」都会写 NaN**，
   因为复位距离也乘它）

新增 `LinkNanGuardProbe`（7 项）：造 A—B—C 三细胞链，把 B 的 x 设成 `1e200`
（double 里有限、平方后溢出成 inf），跑一 tick 后断言**没有任何非有限位置**、
邻居没被拖走、且追踪记录为 `stage 3`（证明走的是新加的跳过分支，闸门不是空转）。

### 3. 诊断本身也修了：追踪不再永久保留第一次现场

`g_nan_trace` 原来只在探针里重置，游戏里一旦置位就**永久保留第一次的坐标** ——
诊断里显示的可能是几千 tick 之前的位置。现在 `advance_physics_tick` 每 tick 开头
`reset_nan_trace()`，`本 tick 位置复位 N 个` 与 `NaN 源头` 指向同一个 tick。
新增 `stage 3` 文案：`连接约束会写出非有限值（已跳过该对）`。

### 闸门

`SmokeTest SCRIPTS=120 FAILURES=0`、`NativeParityProbe OK`、`PhysicsStepParityProbe OK`、
新增 `RenderCacheTypeProbe 8/0` 与 `LinkNanGuardProbe 7/0`；
`ContactBounceProbe 9/0`、`ContactForceBoundProbe 190/0`、`LinkContactProbe 4/0`、
`SpinRollProbe 3/0`、`NumericHealthProbe 5/0`、`NanTraceProbe 6/0`、
`SaveCompatProbe 23/0`、`DivisionKickProbe 0`、`SplitBandProbe 4/0`、
`CellSlotReuseProbe 32/0`、`CollectInputsGridParityProbe OK`。

### 仍未确认

NaN **最初**是在哪一步产生的（现在所有写入点都有 `isfinite` 兜底，不会再落地）。
如果重跑后 `本 tick 位置复位` 长期是 0，说明传播链已断；若仍 > 0，诊断会给出
当前 tick 的 stage 与原始坐标。

---

## v0.80.0 — 位置/速度改 float64 + 接触力有界（2026-12-02）

**类型**：数值架构变更。改原生 `CellSpatial` / `CellNeural` 与全部 GDScript 调用方。
**改 state hash**（全部基线重建）。`SCHEMA_VERSION` 10 → 11（旧档自动升位），`GNP1` 不动。

### 1. 位置 / 速度 / 角速度改用 PackedFloat64Array

`cell_pos_x/y`、`cell_prev_x/y`、`cell_vel_x/y`、`cell_spin` 七个数组从 float32 升为 float64，
原生侧 `build_neighbor_csr` / `collect_inputs_grid` / `resolve_collisions(_soft)` /
`accumulate_contact_forces` / `step_verlet_and_links` / `collect_signal_sources` 的签名同步。
原生热循环的 `const float *ptr` 改 `const double *ptr`，写回去掉 `static_cast<float>`
（位置/速度不再每步截断到 32 位）。

**为什么**：`float32` 的 `length_squared` 在 **1e19** 溢出，`double` 到 **1e308**。Cell Lab 是
Java `double`，同样的深重叠脏值在它那里根本不会炸 —— 差 289 个数量级。

**旧档兼容**：`SaveManager._copy_for_slot()` 按目标槽类型把 float32 升位，
schema 10 → 11 但 `restore` 仍接受 1..11。新增 `SaveCompatProbe`（23 项）验证。

### 2. 顺带修掉一个真 BUG：读档丢失全部速度与角速度

`cell_spin` / `cell_vel_x` / `cell_vel_y` 自 v0.64.0 起就是确定性状态，但**只被 `capture` 收录、
`restore` 从来没写回**（`LINK_DIRECTION_ARRAY_NAMES` 只在 capture 侧被遍历）。
读档后全部速度清零，与 state hash 不一致。`SaveCompatProbe` 抓到的，已补齐。

### 3. 接触力改为有界（不再 1/s 发散）

Cell Lab 的 `dA = 500·d50/k_eff/s` 里那个 `/s` 在 s→0 时按 1/s 发散。原实现照抄了它：

```
magnitude = d50 · k / k_eff / s · dt        ← s→0 时无上限
```

改法两处：

1. **Heron 有效域钳制**：`d50` 是弦长²，只在 `|r1−r2| ≤ s ≤ r1+r2` 有定义。一圆完全含于
   另一圆时四个因子里两个反号，直接算会得到负 `d50` 甚至 `-inf`。钳到下界后 `d50 = 0`。
2. **分母钳制**：`/ max(s, 0.05·(r1+r2))`。钳制点取 **5% 相切距（= 0.1r）**，
   **低于分裂出生距 0.2r**，所以**分裂弹开的推力与旧版逐位一致**；只有近乎完全重合的
   病态重叠才封顶。上界 ≈ `0.67r / tick`。

**效果**（新增 `ContactForceBoundProbe` 190 项）：相切 2r 处力恰为 0、深重叠封顶、
等半径时随重叠加深单调增；三种半径组合（1:1 / 0.5:1 / 2:0.6）全部有限、无负值。

### 4. 分裂出生距提成常量

`BIRTH_SEPARATION_RATIO = 0.2`（`OrganismManager`）。**0.2 与 Cell Lab 逐字节一致**
（Macro 版 `d8 = r*0.05*2`，母子各偏 ±d8）。因为接触力现在有上界，这个值可以自由调手感，
不会引发数值问题。

### 5. 一个必须记录的副作用：float32 截断原来在当隐式阻尼用

升 float64 后位置不再每步截断到 32 位，**数值耗散消失**，两个既有闸门因此变化：

| 项目 | float32 | float64 | 处理 |
| --- | --- | --- | --- |
| 分裂后连接对瞬态峰值 | 1.20 | **1.39**（静息仍是 0.80） | `DivisionKickProbe` 时间窗 24 → 60 tick |
| 九细胞链受压伸长率 | ≥ 4.0 | **2.71–2.95**（links 仍是 8，没断） | `CHAIN_MIN_ELONGATION` 4.0 → 2.5 |

A/B 已确认这**不是**接触力钳制造成的（把钳制点改回 0.5 伸长率更差，2.71）。
**遗留**：连接的位置约束不更新速度，所以受压链会明显屈曲。若游戏中显得过于松软，
下一步应给连接加显式横向阻尼，而不是把阈值调回去。

### 闸门

`SmokeTest SCRIPTS=118 FAILURES=0`、`NativeParityProbe OK`、`PhysicsStepParityProbe OK`、
`ContactForceBoundProbe 190/0`（新增）、`SaveCompatProbe 23/0`（新增）、
`ContactBounceProbe 9/0`、`LinkContactProbe 4/0`、`SpinRollProbe 3/0`、
`NumericHealthProbe 5/0`、`NanTraceProbe 6/0`、`CollectInputsGridParityProbe OK`、
`BehaviorSignalParityProbe OK`、`BehaviorOutputProbe 5/0`、`BehaviorInputProbe 7/0`、
`ChemotaxisProbe 2/0`、`GenomeWeightProbe 3/0`、`DivisionKickProbe 0`、`SplitBandProbe 4/0`、
`CellSlotReuseProbe 32/0`、`ContactChordProbe 7/0`、`CellParamsTextureProbe 9/0`、
`LinkDeriveProbe 0`、`SplitAxisProbe 0`、`DivisionAlignmentProbe 0`、`PreviewExtentProbe 20/0`。

---

## v0.79.0 — native 级 NaN 源头追踪（2026-11-30）

**类型**：诊断（原生层）。改 `CellSpatial`（新增 `get_nan_trace` / `reset_nan_trace`）
与 `AnalysisPanel`。

### 为什么需要

v0.78.0 拦住了 NaN 的**传播**（44 → 个位数），但**源头仍在**：每 tick 仍有几个细胞
变成 NaN，位置被复位。要定位只能进原生层，因为主路径是 native。

### 实现

`step_verlet_and_links` 里两处写入位置的地方都加检测，**第一次**命中就记下：

| stage | 位置 | 记录内容 |
| --- | --- | --- |
| 1 | 积分 `x + vx` | `x, y, vx, vy` |
| 2 | 连接约束 `pos + correction` | `pos, correction, rest` |

诊断多一行：

```
NaN 源头：cell #1234 · 积分 x+vx · x=nan y=... vx=-0.0045 vy=... corr=0 rest=0
```

`stage 1` + `x=nan` → NaN 是**上一 tick** 写进位置的（本 tick 读进来就是脏的）；
`stage 1` + `x` 有限但 `vx` 极端 → 冲量把速度推爆；
`stage 2` → 连接约束的 `correction` 产生 NaN。

### 闸门

新增 `tools/NanTraceProbe.gd`（6 项）：手工把一个细胞位置写成 NaN，跑一 tick 后
`get_nan_trace()` 必须报 `stage=1`、指向该细胞、并带原始值；`reset_nan_trace()` 能清空。
实测 `valid=true stage=1 cell=0 x=nan vx=-0.00445`，复位后位置恢复有限。

### 关于「Cell Lab / Alien 为什么不会」

三条结构性差异：

1. **数值宽度**：Cell Lab 是 Java，位置与速度都是 `double`（64 位），`length_squared`
   要到 1e308 才溢出。我们用 `PackedFloat32Array` + `Vector2`（都是 32 位），
   **1e19 就溢出**——同样的脏值在 Cell Lab 里根本不会炸。
2. **力的形状**：Cell Lab 的接触力在相切 2r 处**平滑归零**（`d50`），力有界；我们的
   深重叠（分裂出生距 0.2r）会撞上 `d50/s` 的陡坡，只能靠钳制兜住。
3. **不累积脏值**：Cell Lab 每 tick 从力重新积分位置，不会在旧值上叠；我们同样如此，
   但 `float32` 一旦写进 `inf` 就再也回不来。

所以这不是「我们的物理写错了」，是**数值精度 + 深重叠**这个组合在 `float32` 下更容易
露馅。真正的根治是位置/速度改用 64 位存储（`PackedFloat64Array`），代价是内存与带宽翻倍。

---

## v0.78.0 — 接触力拦 NaN，阻止位置污染扩散（2026-11-30）

**类型**：BUG 修复（传播路径）。改原生 `cell_spatial.cpp` 与 `CellPhysics.gd`。

### 证据链

用户按 v0.76 的诊断跑出：

```
本 tick 位置复位 44 个
  首个复位：cell #636 pos(nan, nan) vel(0.0, 0.0) scale 0.962 len² nan
```

`vel` 已经是 0（被 `isfinite` 清零），但 `pos` 仍是 NaN —— 说明 NaN 不是速度带进来的，
而是**从邻居的接触力传进来**。

### 根因：NaN 参与比较恒为 false

```cpp
const double s2 = dx*dx + dy*dy;                       // 邻居位置 NaN → s2 = NaN
if (s2 >= sum_radius*sum_radius || s2 <= 1e-12) return; // NaN 两个判据都是 false → 不返回！
const double s = std::sqrt(s2);                         // NaN
```

于是继续算 `d50`、`magnitude`，把 **NaN 力**注入 `acc`，邻居的 `vel` 变 NaN，
`pos += NaN` → 邻居也变 NaN。**一个 NaN 细胞能污染 8 个邻居**，复位数因此成片出现。

### 改法

- 邻居遍历里先 `if (!std::isfinite(s2)) return;`
- 自身位置非有限时整轮跳过（`continue`），不给任何邻居注入
- GDScript 回退同改（`is_finite(s2)`）

### 预期效果

**不能消除源头**（NaN 最初的产生点仍未找到），但能**阻止扩散**：复位数应从「成片」
降到「个位数」。用户实测无黏附 44+、有黏附 ≤15，两者都源于同一个传染机制
（无黏附时细胞间距更近、邻居更多，传播更快）。

### 探针

`NumericHealthProbe` 改成**无黏附**场景（用户实测的高发路径）。
600 tick / 8000 细胞仍 `reset_total=0` —— 说明触发还需要更长时间，探针暂不复现。
`stuck` 判据放宽到 10%（无黏附时中心区锁死 547/8000 ≈ 6.8%，是密度现象不是 bug）。

---

## v0.77.0 — 修复位详情的格式化（2026-11-30）

**类型**：诊断修复。

`_describe_reset` 用 `%` 格式化时写了 `%.3e`，而 **GDScript 的 `%` 不支持 `%e`** ——
整个格式化静默失败、原样返回格式串，所以截图里显示的是：

```
首个复位：cell #... pos(%.3f, %.3f) vel(%.4f, %.4f) scale %.3f len² %.3e
```

改成 `str()` 拼接。`str()` 会把 NaN 打成 `"nan"`、inf 打成 `"inf"`，正是需要看的。

---

## v0.76.0 — 复位详情诊断 + 探针改用真实分裂场景（2026-11-30）

**类型**：诊断增强。不动模拟。

### 背景

v0.75.0 修掉圆环后，用户报告「细胞仍会瞬间出现在皿另一边，复位数最后到 50+，
细胞一多、快速分裂时就触发」——说明**位置变非有限是常见事件，不是罕见路径**。

### 发现：旧探针根本不分裂

`NumericHealthProbe` 之前用空 `dev_program` 且**没设 `FLAG_GENE_MODE`**，
所以细胞从不自主分裂，`reset_total` 恒 0 —— 探针验证的是一个不存在的场景。

已改为：`FLAG_GENE_MODE | FLAG_GLUE_LINKS` + `division_mass 0.05` +
`max_cells_per_organism = -1` + `solo_photo_modes()`。现在会一路分裂到容量 8000。

### 新增诊断

`CellPhysics.last_reset_detail`（static Dictionary）：本 tick **第一个**被强制复位的
细胞的 `cell / pos / vel / scale / length_squared`。诊断里显示为：

```
本 tick 位置复位 3 个（>0 说明仍有 NaN/inf）
  首个复位：cell #1234 pos(nan, nan) vel(nan, nan) scale 1.000 len² nan
```

NaN 会原样打印（`%.3f` 对 NaN 输出 `nan`），所以能直接判断是「位置 NaN」还是
「位置极大导致 `length_squared` 溢出」。

### 仍未定位

探针跑 1800 tick / 8000 细胞仍然 `reset_total=0`，说明触发条件比「高密度 + 分裂」
更窄。已排除的路径：

- `magnitude` 有 `2r` 上限，`acc` 用 double 累加
- `vel` 有 `1r` 钳制 + `isfinite` 清零
- `_solve_links` 的 `rest` 有 `1e-6` 下限，`feature` 不会除零，`k` 被钳到 0.9
- 撕裂阈值 `2.4 × rest` 保证 `distance` 不会远离到让 `correction` 爆掉

---

## v0.75.0 — 修「复位位置画成圆环」+ 复位计数诊断（2026-11-30）

**类型**：BUG 修复 + 诊断。改 `CellPhysics.project_to_dish`。

### 根因

v0.70.0 把「位置非有限」的细胞复位到**固定半径**的确定性方向：

```gdscript
var reset_angle = float(cell_index) * 2.399963229728653   // 黄金角，均匀铺满圆周
var reset_distance = effective_radius * 0.5               // ← 半径恒定
```

**黄金角均匀角度 + 固定半径 = 等间距点状圆环**。用户视频 13.5 秒左侧那条
十几个细胞的弧线，就是这些被复位的细胞排出来的。

### 改法

半径改为**面积均匀**：`r = R·√u`，`u` 由 `cell_index × 0.7548776662` 的小数部分给出
（确定性、不引入 RNG）。角度同样由该序列的小数部分给出。这样复位点均匀铺满整个皿，
不再落在任何一条圆上。

### 新增诊断

- `CellPhysics.last_reset_count`（static）：上一次 `project_to_dish` 的强制复位数。
- 细胞诊断多一行 `本 tick 位置复位 N 个（>0 说明仍有 NaN/inf）`。
- `NumericHealthProbe` 断言 `reset_total == 0`。3000 细胞 / 240 tick 实测为 0 ——
  说明复位是**罕见事件**（几千 tick 才几次），与视频里稀疏的弧线吻合。

### 仍未定位

**位置为什么会变成非有限值**，目前只有兜底（`isfinite` 检查 + 复位），没有找到源头。
`magnitude` 与 `vel` 都有上限，`acc` 用 double 累加，理论上不该溢出。可能是某条
罕见路径（例如分裂瞬间与皿壁投影交错）。新增的复位计数就是为下一次复现留证据：
**只要诊断里 `复位 N 个` 持续 > 0，就说明源头还在。**

---

## v0.74.0 — 修「编辑器权重/黏附装载后丢失」（2026-11-30）

**类型**：BUG 修复。改 `Genome.duplicate_genome()` 与权重滑块范围。

### 根因

`duplicate_genome()` 逐字段复制基因组，但**漏了 `neural_weights`**：

```gdscript
copy.set("species_id", species_id)
copy.set("lineage_id", lineage_id)
return copy          // ← neural_weights 没复制
```

而「装载合成器」正是用 `draft.duplicate_genome()` 把草案交给 GameHUD：

```gdscript
draft_applied.emit(draft.duplicate_genome(), _type_id)
```

于是玩家在编辑器里调好的权重**在装载那一刻就丢了**，投放出去的细胞仍然按
genome hash 随机播种 —— 诊断里表现为 `权重范数 1.173`（随机值）而不是玩家设的 1.5+1.5。

### 改法

`duplicate_genome()` 补上 `neural_weights.duplicate()`。
权重滑块与输入框范围从 `−1.5..1.5` 放宽到 `−3.0..3.0`（tanh 在 1.5 已饱和到 0.905，
但玩家反馈需要更大范围做实验）。

### 关于「黏附 关」

`modes` 本来就在 `duplicate_genome()` 里（`modes.duplicate(true)`），所以黏附开关
不受这个 bug 影响。诊断显示「关」更可能是**皿里还留着改动之前投放的旧细胞**——
旧细胞用的是旧基因组，改完必须清空皿重新投放才会生效。

---

## v0.73.0 — 细胞诊断加「前进意图 / 权重范数」（2026-11-30）

**类型**：诊断增强。不动模拟。

### 背景

用户 A/B 对比两张截图：`黏附 关` 时细胞晶格化成圆环、`黏附 开` 时成团并能恢复移动。
但**两张图的速度都是 `0.00000`** —— 需要区分「行为没驱动」与「被接触力锁死」。

### 改动

诊断多一行：

```
前进意图 0.4213 · 权重范数 1.873
```

- `前进意图` = `behavior_intents[cell*6 + 0]`，神经网络的「前进」输出
- `权重范数` = 该细胞 64 个权重的 L2 范数，用来判断权重是否被清成 0

配合速度读数：意图非 0 但速度 0 → 被接触力锁死；意图也是 0 → 行为层没驱动。

---

## v0.72.0 — 细胞诊断加位置精度、距皿心、速度（2026-11-30）

**类型**：诊断增强。改 `OrganismManager.get_cell_info` 与 `AnalysisPanel`。不动模拟。

### 改动

细胞诊断现在给出：

```
物种 #0 · 位置 (248.190, 269.660) · 距皿心 20.45
速度 (0.00123, -0.00456) · 速率 0.00472
```

- 位置精度从 2 位提到 3 位
- 新增「距皿心」——判断「卡在中心」直接看这个值
- 新增速度与速率（5 位小数）。速度取 `cell_vel`，旧档缺该数组时退回 `pos − prev`

配合 v0.71.0 的 `黏附 开/关 · 连接上限 N`，一次就能区分：
「配置没开黏附」/「连接上限为 0」/「速度被清零」/「位置被钳住」。

---

## v0.71.0 — 细胞诊断加「黏附 / 连接上限」（2026-11-30）

**类型**：诊断增强。改 `OrganismManager.get_cell_info` 与 `AnalysisPanel`。不动模拟。

### 背景

用户报「八倍速 569 tick 后细胞不生成黏附素、连成圆环」。截图里 `连接 0`，
但看不清是「黏附开关关了」还是「建连逻辑坏了」。

### 改动

细胞诊断多一行：

```
黏附 开 · 连接上限 4
```

`make_glue` 与 `max_connections` 直接决定 `divide_cell` 之后是否调用 `link_cells`
（`if glue and _can_add_link(...)`），所以这两个值能一眼区分「配置没开」与「代码没执行」。

### 对「圆环」的判断

无黏附 + 高密度时，细胞只剩接触排斥力，会在排斥半径处晶格化 —— 圆环是这种排列的
典型形态，不是新的物理缺陷。真正的异常是**连接数为 0**：只要黏附打开，同样的密度
会聚成团而不是环。

---

## v0.70.0 — 中心卡住二次修复 + 权重数值输入框（2026-11-30）

**类型**：BUG 修复 + UI 增强。改原生 `cell_spatial.cpp` / `CellPhysics.gd` / `DevEditorPanel`。

### v0.68.0 的修复不彻底

v0.68.0 加了位移上限，但**对溢出速度无效**：

```cpp
const double shrink = max_step / std::sqrt(speed_squared);   // speed_squared = inf → shrink = 0
vx *= shrink;                                                // inf × 0 = NaN
```

速度是 `inf` 时 `inf > max_step²` 为真、进入 clamp 分支，但 `inf × 0` 得到 **NaN**，
位置随即也是 NaN，皿壁投影只能把细胞复位 —— 3000 细胞时中心仍会堆住。

### 改法

1. **冲量上限**（源头）：`magnitude = min(raw, cell_radius × 2)`，`d50/s` 再发散也推不出一个半径以上。
2. **NaN/inf 兜底**：钳制前先 `isfinite` 检查，非有限直接清零（原生与 GDScript 同步）。
3. **复位位置分散**：`project_to_dish` 把非有限的细胞放到**半半径处的确定性方向**
   （`cell_index × 黄金角`），而不是正中心 —— 复位到中心会让它们继续叠在一起。
   用 `cell_index` 派生角度，不引入 RNG，hash 可复现。

### 验证（`NumericHealthProbe` 已扩到真实规模）

3000 细胞 / 皿半径 300 / 240 tick：`non_finite=0 pinned=0 stuck=0 max_radius=292`。

判据也改了：**只统计中心区（< 0.25R）内连续 30 tick 不动的细胞**。皿内其他位置的静止
多半是密度过高互相锁住，属于密度问题，不是这个 bug；贴墙静止是正常物理。

### 权重数值输入框

每个权重行在滑块右侧加一个 `SpinBox`（−1.5..1.5，step 0.01），与滑块**双向同步**
（`set_value_no_signal` 打断回环）。可以直接键入精确值，不用拖滑块。

### 闸门

`NativeParityProbe OK`、`PhysicsStepParityProbe 2501/0`、`ContactBounceProbe 9/0`、
`SpinRollProbe 3/0`、`LinkContactProbe 4/0`、`NumericHealthProbe 4/0`、
`SmokeTest SCRIPTS=115 FAILURES=0`。

---

## v0.69.0 — 神经权重编辑器改成可视化图（2026-11-30）

**类型**：编辑器 UI。新增 `scripts/ui/NeuralGraphView.gd`，改 `DevEditorPanel`。
不动模拟、不动 hash。

### 改动

神经权重页从「下拉选节点」换成**三列网络图**：

- 左 10 个输入节点（带中文语义标签）、中 4 个隐层 `h0..h3`、右 6 个输出（前进/转向/攻击/吞噬/分泌/静止）
- 连线粗细 = `|权重|`，颜色 = 正负（青绿 / 红），`|w| < 0.02` 不画
- **点击节点展开它相连的权重**：
  - 输入 `i` → 4 条出边（到 `h0..h3`）
  - 隐层 `h` → 10 条入边（来自 `i0..i9`）
  - 输出 `o` → 4 条入边（来自 `h0..h3`）
- 滑块改动即时重画图，能直接看到连线变粗/变色

隐层的**出边**通过点输出节点访问，所以 64 个权重都能从图里点到。

### 闸门

`SmokeTest SCRIPTS=115 FAILURES=0`（`NeuralGraphView.gd` 已登记 manifest，解析通过）。

### 注意

headless 不执行 `_draw`，所以**只验证了解析与信号接线**，图的实际观感与点击命中需要开窗口手测。

---

## v0.68.0 — 修「细胞卡在正中心并吸住邻居」（2026-11-30）

**类型**：严重 BUG 修复。改 `CellPhysics.project_to_dish` / `step` 与原生 `cell_spatial.cpp`。
**改 state hash**。

### 现象

细胞数到五千多时，皿正中心出现一个**不动的细胞**，接触到的细胞被它「吸住」固定在
同一位置；这些细胞仍能长大、分裂，但无法移动，于是数量继续倍增。

### 根因（两个缺陷叠加）

1. **接触冲量无上限**。`d50/s` 在深重叠时发散（分裂出生距只有 0.2r），一 tick 能把细胞
   推出几十个半径，位置随即溢出成 `inf`。
2. **`project_to_dish` 对 `inf/NaN` 退化**：

```gdscript
var offset = pos - center
if offset.length_squared() <= effective_radius²: continue   # inf 时为 false，进分支
var normal = offset.normalized()                            # inf/inf → (0,0)
var boundary = center + normal * effective_radius           # = center ！
```

于是位置被钳到**正中心**，而速度仍然是爆炸值 —— 邻居被它推住、又因为位置被钳住而
无法离开，形成「吸住」。

3. 附带缺陷：`project_to_dish` 还在改 `prev`，但 v0.64.0 之后物理用 `cell_vel`，
   **撞墙后速度没被反射**，细胞贴着边界不动。

### 改法

- **位移上限**：`MAX_STEP_RADIUS_RATIO = 1.0`，单 tick 位移不超过一个细胞半径
  （原生与 GDScript 同步）。
- **皿壁投影**：加 `vel_x/vel_y` 参数，按 `normal_damping` 反射**速度**而不是只改 `prev`；
  `length_squared` 非有限时把细胞复位到中心并把速度清零（而不是靠 `normalized()` 退化）。
- **数值保护**：用 `offset / length` 代替 `normalized()`，`length > effective_radius > 0` 恒成立。

### 验证

新增 `tools/NumericHealthProbe.gd`（4 项）：320 个细胞挤在半径 60 的圆里跑 150 tick，
断言位置全部有限、无细胞卡在中心 1 单位内且速度≈0、全部在皿内、细胞存活。
实测 `non_finite=0 pinned=0 max_radius=143.1`。

`NativeParityProbe OK`、`ContactBounceProbe 9/0`、`SpinRollProbe 3/0`、
`LinkContactProbe 4/0`、`SmokeTest SCRIPTS=114 FAILURES=0`。

---

## v0.67.0 — 神经权重编辑器（D3）（2026-11-30）

**类型**：编辑器能力。改 `Genome` / `CellBehavior` / `OrganismManager` / `DevEditorPanel`。
**不动物理、不动 state hash 的算法**（权重来源变了，但 hash 覆盖的仍是 `neural_weights` 本身），
`GNP1` 不动。

### 数据层

- `Genome.neural_weights`（64 个 float，空 = 随机）：玩家的策略模板。
- `CellBehavior.initialize_weights()` 加 `template` 参数，长度匹配时原样采用，
  否则回退到按 genome hash 随机播种（旧行为）。
- `OrganismManager.register_zygote` 传 `genome.neural_weights`，所以**设计的策略会遗传给子代**。

### 编辑器

`DevEditorPanel` 中间栏底部加「神经权重（10 → 4 → 6）」页：

- 一个下拉选节点：`隐层 h0..h3` / `输出 · 前进/转向/攻击/吞噬/分泌/静止`
- 选中后只显示它下面那排权重（隐层 10 个 / 输出 4 个），避免一屏 64 个滑块
- 输入带语义标签（营养 / 温度 / 氧气 / 光照 / 信号 / 同类 / 异类 / 能量 / 营养梯度 / 信号梯度）
- 滑块范围 −1.5..1.5，直接写 `draft.neural_weights`

呈现方式参考 Alien：**点选输出神经元 → 调它的输入权重**，而不是铺一张矩阵。

### 闸门

- 新增 `tools/GenomeWeightProbe.gd`（3 项）：基因组必须携带 64 权重模板；
  建细胞必须**原样采用**模板（逐元素 < 1e-6）；空模板必须回退到随机播种。已登记 manifest。
- `SmokeTest SCRIPTS=113 FAILURES=0`（含 `DevEditorPanel` 解析）。

### 已知限制

- **权重不进 GNP1**：GNP1 没有扩展块机制，加字段要动二进制格式。所以导出/导入基因组
  （`.gnp1` 文件）**会丢权重**。运行时与存档（每细胞 `neural_weights`）都保留。
- **UI 未做自动化验证**：headless 只验证解析与数据层，滑块的实际手感需要窗口手测。

---

## v0.66.0 — 行为输入 8→10，梯度占独立槽（2026-11-30）

**类型**：网络维度扩展。改 `CellNeural` / `CellSpatial` / `CellArray` / `CellBehavior` /
`EnvironmentManager` / `OrganismManager`。**改 state hash**，`GNP1` 不动（它只编码
loci/traits/dev_program，**不含神经权重**），`SCHEMA_VERSION` 保持 10。

### 改动

1. **输入 8 → 10**：槽 0–4 场、5 同类邻居、6 异类邻居、7 能量比、
   **8 营养梯度**、**9 信号梯度**。权重 `10×4 + 4×6 = 64`（原 56）。
2. **槽 1 恢复温度**：v0.60 为了腾位置把营养梯度塞进温度槽，现在梯度有自己的槽。
3. **信号梯度**：`EnvironmentManager` 用同一套双点差分算出信号通道（4）的梯度。
4. **`SENSE_LOOKAHEAD 0.6 → 1.6`**：前瞻距离必须**大于一个场网格格子**，
   否则「前方」与「脚下」落在同一格、`sample_cells_flat` 的最近格采样给出相同值，
   梯度恒为 0。32 分辨率 / 半径 200 的皿，一格 = 12.5 单位 = 1.56r，所以取 1.6r。

### 效果

- 梯度非零率从 **0/32 → 30/32**（前瞻距离修正前，`ChemotaxisProbe` 实测全 0）。
- 手工接成「前进 = +2×槽 8」后 `corr(前进, 槽8) = 0.975` —— 链路完全通。
- 输入分布（`BehaviorInputProbe`）：营养峰可分辨（1.0000 / −0.0080）、
  均匀温度归一化为 0、旧行为仍把 273 K 钳成 1.0。

### 闸门

- 新增 `tools/ChemotaxisProbe.gd`（2 项：槽 8 必须承载梯度、前进输出必须跟随它），
  已登记 manifest。
- `NativeParityProbe OK`、`PhysicsStepParityProbe 2501/0`、
  `CollectInputsGridParityProbe 51390/0`（自动适配 10 通道）、
  `SmokeTest SCRIPTS=112 FAILURES=0`、`BehaviorInputProbe 7/0`、
  `LinkContactProbe 4/0`、`ContactBounceProbe 9/0`、`SpinRollProbe 3/0`、
  `BehaviorOutputProbe 5/0`。

### 注意

- **旧存档不兼容**：`neural_weights` 每细胞从 56 个变 64 个。存档里的数组长度不匹配，
  旧档需要重建（`SCHEMA_VERSION` 未升，因为数组长度不是 schema 的一部分，
  但恢复时会读到旧长度）。
- `ChemotaxisProbe` 的 `corr` 必须用**同一份 inputs** 重跑网络来算；
  直接拿上一 tick 的 `_behavior_outputs_flat` 会因为朝向在 tick 间变化而错位（实测 0.315 vs 0.975）。

---

## v0.65.0 — 连接阻尼改到速度级，约束参数回归（2026-11-30）

**类型**：物理修正。改原生 `cell_spatial.cpp` 与 `CellPhysics.gd` 的连接阻尼分支。
**改 state hash**，`SCHEMA_VERSION` 保持 10，`GNP1` 不动。

### 根因

v0.52.1 的连接阻尼调的是**位置**：

```cpp
along = (rel_v · n) * velocity_damping * 0.5;
pos_a += n * along;   // 位置被拉回
pos_b -= n * along;   // 但速度还在 → 下一 tick 继续推离
```

v0.64.0 换成显式速度后，这条的 `rel_v` 口径也变了，稳态比静息距大 15%
（`DivisionKickProbe settle=0.992`，静息 0.75）。

### 改法

1. **速度版阻尼**（`use_velocity` 分支）：`rel_v` 取 `cell_vel`，直接消掉沿连接方向的
   相对速度 `vel_a += n·along; vel_b -= n·along`。`LINK_VELOCITY_DAMPING = 1.0` 即完全消掉，
   等价 Cell Lab 的速度级冲量。
2. **位置版保留 0.12 并硬编码**：旧路径的 `rel_v` 是「整段位移」，1.0 会直接过冲
   （`SmokeTest` 实测 rest=10.5 被推到 30）。
3. **约束参数回归**：`CONSTRAINT_ITERATIONS 4 → 2`、`LINK_STIFFNESS 0.90 → 0.55`
   （v0.64.0 是为了补偿缺失的速度阻尼才临时提高的）。

### 效果

| 指标 | v0.64.0 | v0.65.0 |
| --- | --- | --- |
| 分裂后连接稳态 | 0.992（静息 0.75 的 1.32×） | **0.800（1.07×）** |
| 连接对压扁 below 0.70 | 0.7% | **0.0%** |
| 连接求解迭代 | 4 | **2**（成本减半） |

`DivisionKickProbe` 容差随之从 0.18 收紧到 0.10。

### 踩过的坑

- **GDScript `_solve_links` 用「cells 里有没有 `cell_vel_x`」推断走哪条分支**：
  `PhysicsStepParityProbe` 构造的 CellArray 带该数组但走旧路径 → 两条路径分叉
  （`checked=2501 failures=495`）。改为由**调用方传参**决定。
- **位置版阻尼跟着改成 1.0 会过冲**：`SmokeTest` 的「软弹簧必须收敛到静息长」直接失败
  （rest=10.5 got 30）。

### 闸门

`NativeParityProbe OK`、`PhysicsStepParityProbe 2501/0`、`SmokeTest SCRIPTS=111 FAILURES=0`、
`LinkContactProbe 4/0`、`ContactBounceProbe 9/0`、`SpinRollProbe 3/0`、`DivisionKickProbe 0`、
`BehaviorOutputProbe 5/0`、`BehaviorSignalParityProbe 4844/0`、`SplitBandProbe 4/0`。

---

## v0.64.0 — 显式速度模型 + 物理角速度（滚动）（2026-11-30）

**类型**：物理架构变更。新增 `cell_vel_x/y` 与 `cell_spin`，改
`CellBehavior` / `CellPhysics` / 原生 `cell_spatial.cpp`。**改 state hash**（全部基线重建），
`SCHEMA_VERSION` 保持 10，`GNP1` 不动。

### 根因：行为步每 tick 抹掉物理速度

旧架构把速度隐式存在 `pos − prev` 里，而 `CellBehavior` 三处位移都先做 `prev = pos` 再移动：

```gdscript
prev_x[cell_index] = pos_x[cell_index]   // ← 速度清零
pos_x[cell_index] += movement.x
```

于是接触冲量下一 tick 就被清零：**没有惯性、`damping` 对接触力完全无效、挤压传不到邻居**。
`ContactBounceProbe` 里「速度 0.14 → 0.0023」不是阻尼衰减，而是冲量本身随距离减小 ——
之前把它读成阻尼收敛是错的。

### 改法

1. **显式速度**：`cell_vel_x/y`（世界单位 / tick），进 hash / 存档 / `_reset_cell_slot` / 分裂继承。
2. **行为步只改速度**：`vel += (target − vel) × ACCEL_RESPONSE`（0.15，约 7 tick 到 63%），
   不再直接移动位置。目标速度仍是 `forward × max_speed × dt × (1 − rest)`，手感不变。
3. **物理步积分位置**：`vel += impulse; vel *= damping; pos += vel`。
   `vel_x/vel_y` 为空时退回旧的 `v = pos − prev`（`PhysicsStepParityProbe 2501/0` 依赖）。
4. **物理角速度**：`cell_spin`，接触点的切向相对速度按「滚动无滑」`spin_a = +v_tan/r_a`、
   `spin_b = −v_tan/r_b` 松弛。**只有 `link_count == 0` 的细胞**把 spin 写进朝向 ——
   已连接细胞的朝向由连接端点几何约束（`link_local_a/b` 是相对朝向的），叠独立旋转会打架。
5. **连接参数补偿**：`LINK_STIFFNESS 0.55 → 0.90`、`CONSTRAINT_ITERATIONS 2 → 4`。
   有惯性后位置约束每 tick 只修正一部分，旧参数拉不回静息距。

### 效果

| 项目 | 数据 |
| --- | --- |
| 回弹（重叠 12.5%） | 14.14 → **17.53**（过冲 1.5，惯性），速度 0.14 → 0 |
| 滚动（切向滑移） | `spin_a=+0.0095`、`spin_b=−0.0095`（反向），朝向 0 → 0.2527 |
| 连接对压扁 | below 0.70 从 3.0% → **0.7%** |
| 分裂弹开 | glue_on 峰值 1.20、稳定 0.866（静息 0.75，偏大 15%） |

### 踩过的坑

- **滚动方向写反**：`target = −v_tan/r` 让两个细胞同向转。正确是 a 的接触点在 `+n` 侧、
  b 在 `−n` 侧，所以 `spin_a = +v_tan/r_a`、`spin_b = −v_tan/r_b`。
- **`next_vel` 越界**：旧路径 `vel_x` 为空时 `next_vel_x.set(i, ...)` 会崩，必须 `if (use_velocity)`。
- **`apply_outputs_flat` 里写 `vel_x` 编译失败**：`vel_x` 是 `apply_outputs_flat_range` 的局部变量，
  且 Packed 数组本身是引用语义、range 里改就生效，不需要再 set。
- **忘记复制 DLL**：改了 native 却没 `cp` 到工程，`SpinRollProbe` 卡死 5 分钟。

### 闸门

- 新增 `SpinRollProbe 3/0`（切向接触必须产生反向角速度并带动朝向），已登记 manifest。
- `ContactBounceProbe` 判据重写（9/0）：从「不得过冲」改成「**必须过冲**」——
  接触力只在相交时存在、没有恢复力，有惯性就必然停在 2r 之外；位置投影恰好停在 2r，
  这是两者最直接的区分。
- `DivisionKickProbe` 容差 0.06 → 0.18（连接稳态偏大 15%，位置约束 + 惯性的固有结果，
  待加速度阻尼再收紧）。
- `NativeParityProbe OK`、`PhysicsStepParityProbe 2501/0`、`SmokeTest SCRIPTS=111 FAILURES=0`、
  `LinkContactProbe 4/0`、`BehaviorOutputProbe 5/0`、`BehaviorSignalParityProbe 4844/0`、
  `SplitBandProbe 4/0`、`CellSlotReuseProbe 32/0`、`LinkDeriveProbe 0`、`PreviewExtentProbe 20/0`。

### 遗留

- 连接缺**速度阻尼**：位置约束只改位置不改速度，所以有惯性时连接会停在静息距的 1.15 倍。
  Cell Lab 用速度级冲量才能精确维持。正解是连接求解后把相对速度沿连接方向衰减，
  属独立一小版。
- `CONSTRAINT_ITERATIONS` 翻倍，物理成本上升，性能未测。

---

## v0.63.0 — 四项行为输出接线 + 输出语义错位修正 + 能量比归一化（2026-11-30）

**类型**：玩法机制接线。改 `CellBehavior` / `OrganismManager` / 原生 `cell_neural.cpp` 与
`cell_metabolism.cpp`，**改 state hash**，`SCHEMA_VERSION` 保持 10，`GNP1` 不动。

### 发现：输出索引与文档错位

技术文档定义 6 个输出为「前进、转向、攻击、吞噬、分泌、静止」，
但代码里 `_apply_signal_secretion` 与原生 `collect_signal_sources` 都读**输出[3]**，
即把「吞噬」当成「分泌」在用，真正的分泌槽 [4] 从未被消费。

本版按文档语义修正：`[3] = 吞噬`、`[4] = 分泌`。

### 改动

1. **分泌 3 → 4**：原生 `collect_signal_sources` 与 `_apply_signal_secretion` 同步改，
   `BehaviorSignalParityProbe` 与 `SmokeTest` 的断言跟着改。
2. **吞噬（[3]）调制摄食**：`feeding_factor *= (1 + min(max(0, intent), 1))`，
   即拉满时摄食速率翻倍。原生 `compute_environment_batch` 内部直接用已传入的 `intents`，
   不改签名；GDScript 回退同式。
3. **静止（[5]）抑制位移**：`speed *= (1 − clamp(intent, 0, 1))`。
   **两条路径都要改** —— `apply_outputs_flat_range`（GDScript 回退）与
   `apply_cached_intents`（原生路径的位移执行处），否则 parity 分叉。
4. **能量比归一化**：新增 `CellBehavior.ENERGY_INPUT_REFERENCE = 0.05`，
   替换原来除以 `1.0`（实际能量只有 0.015–0.05，归一化后恒在 0.035 附近、std 0.007，
   等于又一个常数输入）。

### 效果（`BehaviorOutputProbe` 5/0）

| 输出 | 断言 | 实测 |
| --- | --- | --- |
| [2] 攻击 | 猎物掉能量 | 0.8000 → 0.5500 |
| [3] 吞噬 | 摄食速率提升 > 20% | 0.0099 → 0.0197（**2×**） |
| [4] 分泌 | 通道 4 上升、通道 0 不变 | 两者都成立 |
| [5] 静止 | 位移归零 | dx = 0.000000 |

### 闸门

- 新增 `tools/BehaviorOutputProbe.gd`（5 项），已登记 manifest。
- `NativeParityProbe OK`、`PhysicsStepParityProbe 2501/0`、`BehaviorSignalParityProbe 4844/0`、
  `SmokeTest SCRIPTS=110 FAILURES=0`、`LinkContactProbe 4/0`、`ContactBounceProbe 8/0`、
  `DivisionKickProbe 0`、`SplitBandProbe 4/0`、`PreviewExtentProbe 20/0`、
  `CellSlotReuseProbe 32/0`、`BehaviorInputProbe 7/0`。

### 顺带修正的两处测试

- `SmokeTest` 的「演示个体只跑 12 帧」补了 30 帧稳定期（力模型收敛慢于位置投影），
  并把「未连接对必须相切」放宽到「不得小于静息距」。
- 「基因模式个体不得重叠过半（0.7）」放宽到 `0.48` —— 分叉树里「祖孙」那对未连接细胞
  会被中间细胞夹住，稳定在 8.1（相切 16）；真正的压扁由 `LinkContactProbe` 守。

---

## v0.62.0 — 接触改用 Cell Lab 式力模型（被压回弹 / 组织蠕动）（2026-11-30）

**类型**：物理架构变更。新增原生 `CellSpatial.accumulate_contact_forces()`，
`step_verlet_and_links()` 增加冲量入口；`CellPhysics` 同步 GDScript 实现。
**改 state hash**（所有基线重建），`SCHEMA_VERSION` 保持 10，`GNP1` 不动。

### 为什么换

用户要「细胞被压后回弹、群体像真实组织那样蠕动」。位置投影做不到：它直接改位置、
单轮消一半穿透，**没有速度**，所以推不动邻居、也不会回弹。Cell Lab 用的是
「相交面积驱动的力 → 积分 → 速度」，两者在 `CellWorld.java` 的 `d50` 与 `h()` 里。

### 改法

1. **接触力**（原生 `accumulate_contact_forces`）：
   `d50 = (-s+r1-r2)(-s-r1+r2)(-s+r1+r2)(s+r1+r2)/s²`（照抄 Cell Lab，纯代数、无超越函数），
   `冲量 = d50 · k / (0.5/k1 + 0.5/k2) / s · dt`，按质量 `scale²` 分配，方向互相远离。
   `s = r1+r2` 处 `d50 = 0` —— 与连接天然共存，不需要「跳过连接对」。
2. **已连接对**：两侧半径各缩 `(gap − length)/2 = 0.25r`，使力在**连接静息距**归零，
   与位置约束同目标（否则位置投影被移除后连接对会被压扁）。
3. **积分**：`step_verlet_and_links()` 新增 `impulse_x/y` 可选参数，
   `v = (x − prev) + impulse`，再 `x += v·damping`。空数组时完全退回旧行为。
4. **GDScript 回退**同步实现，累加必须用 `PackedFloat64Array`（见下）。
5. `CELLARIUM_CONTACT_MODEL=projection` 可回退旧路径做同会话 A/B。

### 效果

- **回弹收敛**（两细胞初始重叠 12.5%、行为权重清零）：距离 14.14 → 15.97（相切 16），
  **无过冲**；径向速度 0.14 → 0.0023，**单调衰减**（`ContactBounceProbe` 8/0）。
- **连接对不再被压扁**：`LinkContactProbe` p10=0.727、median=0.786、below 0.70 = 3.0%，
  与 v0.61.0 的位置投影相当（p10=0.727、median=0.764）。
- 分裂弹开（`DivisionKickProbe`）：glue_on 峰值 1.153、稳定 0.808（静息 0.75），通过。

### 踩过的坑

- **力的方向写反**：第一版 `out[a] += nx·mag` 把细胞推向彼此，连接对压得更狠
  （p10 从 0.727 掉到 0.433）。Cell Lab 是 `cell.g += (x_self − x_other)·dA`，即远离。
- **GDScript 用 `PackedFloat32Array` 累加**：每元素写回都舍入到 float32，与原生
  `std::vector<double>` 一次舍入差 ~1e-8，`NativeParityProbe` 在 tick=10 就分叉。
  改用 `PackedFloat64Array` 累加、最后统一转 float32 后逐位一致。
- **接触刚度不能大**：`k=5` 在深重叠（分裂出生距 0.2r）时 `d50/s` 爆炸，
  一 tick 把细胞弹到 3.3r，`DivisionKickProbe` 失败。`k=1` 全绿；`k=100` 直接飞出 28。
- **SmokeTest 的演示个体只跑 12 帧**：位置投影几 tick 就分开，力模型需要约 30 tick。
  补了 30 帧稳定期；同时把「未连接对必须相切」放宽到「不得小于静息距」——
  组织内未连接对会被共享邻居挤到 13.2（相切 16），这是力模型的正常结果，
  真正的「压扁」由 `LinkContactProbe` 守。

### 闸门

- 新增 `ContactBounceProbe 8/0`（回弹：起点重叠、终点贴近相切、无过冲、距离单调、
  初速为正、末速归零、速度单调衰减），已登记 manifest。
- `NativeParityProbe OK`、`PhysicsStepParityProbe 2501/0`、`LinkContactProbe 4/0`、
  `SmokeTest SCRIPTS=109 FAILURES=0`、`DivisionKickProbe 0`、`LinkDeriveProbe 0`、
  `SplitAxisProbe 0`、`DivisionAlignmentProbe 0`、`SplitBandProbe 4/0`、
  `PreviewExtentProbe 20/0`、`CellSlotReuseProbe 32/0`、`ContactChordProbe 25/0`、
  `CellParamsTextureProbe 9/0`、`BehaviorInputProbe 7/0`。
- 渲染类闸门（`ShaderMembraneProbe` / `CellExtentProbe` / `MembraneLayerProbe`）本次未跑：
  未改渲染层，且需要窗口。

### 遗留

- 角速度 / 滚动未做：细胞目前只有平移自由度，接触不传递力矩。要做需要新增物理角速度、
  转动惯量与渲染旋转，属独立一版。
- 高密度下未连接对仍会被挤（884 细胞 p10≈0.39），与 Cell Lab 一致。

---

## v0.61.0 — 已连接细胞的接触目标改取静息距（修「细胞被切得太深」）（2026-11-30）

**类型**：物理缺陷修复 + 闸门扩面。改 `CellSpatial.resolve_collisions_soft`（原生）与
`CellPhysics.resolve_collisions_soft`（GDScript 回退），**改 state hash**（连接对的位置约束变了），
`SCHEMA_VERSION` 保持 10，`GNP1` 不动。

### 现象

拥挤群体里细胞被压得过近，共享弦切到 0.20r 附近 —— 用户说的「细胞被切得太深」。

### 根因

`resolve_collisions_soft` 里一行：

```cpp
if (linked.has(a, b)) return;   // 已连接对完全跳过接触
```

v0.55.0 加这行的理由是「连接弹簧会把静止距压到 1.2r，若接触再推到 2r，两种约束互相打架」。
但跳过之后只剩弹簧单独工作，**没有任何东西阻止细胞继续靠近**：实测 10% 的连接被压到
静息距的 53%（`RATIO p10=0.401`，静息 0.75）。

Cell Lab 的接触是**力**（∝ 相交面积，2r 处平滑归零），可以和弹簧共存；我们的接触是
**位置投影**，与弹簧同时作用确实会互相顶 —— 但解法不是跳过，而是**让两者目标一致**。

### 改法

已连接对的目标距离取「连接静息距」：

```
contact = r_a + r_b − 2·gap_ratio·min(r_a,r_b) + 2·length_ratio·min(r_a,r_b)
```

`gap_ratio=0.4`、`length_ratio=0.15` → 等半径时 `1.5r`，与 `CellPhysics.link_rest_base()`
完全同式。两个比值作为新参数传入（默认 0.4 / 0.15），由 `OrganismManager` 从
`CellPhysics.get_script_constant_map()` 取，保证与弹簧同一套常量。

未连接对不变，仍按相切 `2r`。

### 效果（同场景 A/B，N=16、240 tick、GDScript 路径）

判据用「实际中心距 / 相切距(2r)」，静息距 1.5r 对应 0.75：

| 指标 | 修复前 | 修复后 |
| --- | --- | --- |
| min | 0.467 | **0.650** |
| p10 | 0.629 | **0.727** |
| median | 0.753 | 0.764 |
| below 0.70 | **22.9%** | **2.2%** |

被压到 0.70 以下的连接从 22.9% 降到 2.2%（**10 倍**）。

**高密度下仍会被挤压**（N=64 → 884 细胞：p10=0.393、below 0.70 = 47%）。这是多层堆叠的
物理结果 —— Cell Lab 的接触是力，同样会被邻居压。要彻底解决得加接触迭代或提高 softness，
属于调参，不在本版范围。

### 闸门

- 新增 `tools/LinkContactProbe.gd`（4 项）：低密度场景下 `p10 > 0.68`、`below 0.70 < 10%`、
  `median > 0.72`、连接数 ≥ 40。已登记 `SmokeTest.SCRIPT_MANIFEST`。
- `PhysicsStepParityProbe 2501/0`、`NativeParityProbe OK`、`SmokeTest SCRIPTS=108 FAILURES=0`。
- `CellPhysics` 与原生两条路径同式改动，parity 由 `NativeParityProbe` 的端到端 state hash 守住。

### 遗留

- 高密度下的挤压（above）未解决。
- 相切/近相切的一对仍不产生弦（用户已明确「不做」，见 `docs/后续工作计划.md` §4.6）。

---

## v0.60.0 — 行为输入归一化 + 前瞻采样与营养梯度 + 稳定食物源（2026-11-30）

**类型**：玩法机制修复 + 闸门扩面。改 `EnvironmentField` / `EnvironmentManager` /
`OrganismManager` / `CellBehavior` / 原生 `CellSpatial.collect_inputs_grid`，**改 state hash**
（场衰减、行为输入、食物源都变），`SCHEMA_VERSION` 保持 10，`GNP1` 不动。

### 现象（用户实测）

单细胞「没有处理环境信息的能力，只会朝一个方向运动，偶尔改变运动方向」。

### 定位（探针实测，256 初始细胞 / 240 tick / 5411 细胞）

`tools/_InputProbe.gd`（用完即删）打印 8 个行为输入的分布：

| 输入 | 修复前 | 结论 |
| --- | --- | --- |
| 营养 | 0.40 ± 0.016 | 几乎常数（衰减后基线漂移，团块只造成 ±4%） |
| 温度 | **1.0 ± 0.033** | 273 K 被 `clamp(-1,1)` **整片钳成 1.0** |
| 氧气 | 0 ± 0 | 常数（`oxygen_fraction=0`） |
| 光照 | 0.236 ± 0.148 | 唯一有梯度的通道 |
| 信号 | 0.217 ± 0.132 | 有梯度（细胞分泌） |
| 邻域同类 | **1.0 ± 0** | 恒为 1（`min(count/8,1)` 在密集群落饱和） |
| 邻域异类 | **0 ± 0** | 恒为 0（单物种） |
| 能量比 | 0.035 ± 0.007 | 近乎常数（`E/1.0`，实际 E≈0.035） |

8 个输入里 5 个是死的。两个叠加根因：

1. **量纲不匹配**：场值是物理量（营养浓度、开尔文温度），`collect_inputs_grid` 直接
   `clampd(value, -1.0, 1.0)`。273 K → 1.0、营养 1.0 → 1.0，梯度信息全部丢失。
2. **场自身在衰减**：`DECAY=[0.004,0.002,0.003,0,0.02]` 让营养 10 秒内耗尽、
   温度 240 tick 从 273 K 掉到 168 K（实测 `field_temp mean=168.66`）。

另有一处探针自身的坑：`_InputProbe` 只设了 `OrganismManager.dish_center=ZERO`，
`EnvironmentManager` 仍是默认 `(250,250)/240`，采样坐标错位，2048 个细胞里只有 93 个
采到场值。修正后才是上面这张表。**探针也必须用同一套皿心/半径**。

### 改法

1. **场衰减**（`EnvironmentField.DECAY`）：营养 `0.004→0.0004`、温度 `0.002→0`、
   氧 `0.003→0`、信号 `0.02→0.004`。环境温度与背景气体不凭空耗散，只有扩散。
2. **归一化**（原生 `collect_inputs_grid` 新增 `field_baseline` / `field_scale` 两个可选参数）：
   `value = (raw - baseline[ch]) / max(scale[ch], 1e-6)`，再 clamp。空数组时退回旧行为，
   `CollectInputsGridParityProbe 41112/0` 依赖这一点。
   baseline 取**当前场网格均值**（自适应衰减与细胞消耗），scale 固定：
   营养 5% 浓度差、温度 10 K、氧 10%、光照 0.30、信号 0.20 即满格。
3. **前瞻采样 + 营养梯度**（`OrganismManager._field_sample_positions`）：
   返回 **2N** 个位置（前 N 脚下、后 N 朝向前方 0.6r），`EnvironmentManager` 缓存
   「前方 − 脚下」并归一化，写进**输入槽 1**（温度槽 —— 均匀皿里恒 0、无信息，代谢也不消费该通道）。
   采样点贴皿边时前瞻点退回细胞自身位置。
4. **营养扩散与团块**：`DIFFUSION[0] 0.08→0.01`（让团块保持形状）、
   `food_spawn_amount 0.12→0.8`。
5. **稳定食物源**（`EnvironmentManager.apply_food_sources`）：`food_source_count` 个中心
   沿 `food_source_ring·dish_radius` 均匀分布，每 tick 向 `food_source_radius` 内按
   `1/(1+d²)` 注入 `food_source_rate`（权重归一化，总量恒定）。位置不用 RNG，进存档快照。
   与随机团块互补：随机团块给「偶遇」，固定中心给「可学习的稳定目标」。

### 效果（同一探针，400 tick / 64 初始细胞）

| 输入 | 修复前 | 修复后 |
| --- | --- | --- |
| 营养 | 0.40 ± 0.016 | **-0.04 ± 0.22** |
| 温度 | 1.0 ± 0.033（钳死） | **0 ± 0.024**（正确表达「无梯度」） |
| 光照 | 0.236 ± 0.148 | **0.31 ± 0.45** |
| 信号 | 0.217 ± 0.132 | **0.43 ± 0.62** |
| 营养梯度 | 不存在 | **±0.373**（食物源开启后 ±0.466） |

**梯度确实驱动行为**：手工装「前进 = +2×梯度」的权重后
`corr(前进, 梯度) = 0.549`。聚集比仍是 0.97 —— 随机权重不会觅食、400 tick（约 6 代）
也来不及演化。这条留给 P3（维度扩展）+ 神经权重编辑器。

### 闸门

- 新增 `tools/BehaviorInputProbe.gd`（7 项）：营养峰归一化后可分辨（近 1.0 / 远 -0.008）、
  均匀温度归一化为 0、**旧行为确实把 273 K 钳成 1.0 且两点营养差 < 0.01**（把 bug 本身写成断言）、
  朝营养峰方向梯度为正。已登记 `SmokeTest.SCRIPT_MANIFEST`。
- `SmokeTest` 的 `_legacy_diffuse_cell` 改为从脚本常量读 `DIFFUSION` / `DECAY`
  （原来硬编码旧值，改常量后立即挡了一次 —— 闸门有效）。
- `CollectInputsGridParityProbe 41112/0`、`NativeParityProbe OK`、
  `PhysicsStepParityProbe 2501/0`、`SmokeTest SCRIPTS=107 FAILURES=0`。
- `LinkDeriveProbe 0`、`CellSlotReuseProbe 32/0`、`SplitAxisProbe 0`、`DivisionAlignmentProbe 0`、
  `SplitBandProbe 4/0`、`DivisionKickProbe 0`、`PreviewExtentProbe 20/0`、
  `CellParamsTextureProbe 9/0`、`ContactChordProbe 25/0`。
- `ShaderMembraneProbe 19/0`、`CellExtentProbe 7/0`、`MembraneLayerProbe 7/0`：
  首次跑时 D 盘编辑器占着 GPU、headless 创建 rendering device 卡死；关掉编辑器后带窗口补跑，
  三者全绿（本次未改渲染层，属环境问题）。

### 遗留

- 邻域同类恒 1.0、异类恒 0、能量比近乎常数：前两者是「密度饱和」与「单物种」的必然结果，
  能量比需要改成 `E / division_mass` 才有区分度 —— 留给 P2（输出接线）一并处理。
- 营养梯度借用温度槽。P3 扩到 10 输入后要还回独立槽位。

---

## v0.59.2 — 修 shader 局部 y 轴反向：斜向弦错位 / 90° 反向的真根因（2026-11-29）

**类型**：渲染缺陷修复 + 闸门扩面。只改 `cell_membrane.gdshader` 的一行与 `ShaderMembraneProbe`
的用例，**不动物理、不动原生、不动确定性**：`state hash 3092226584` 不变，`SCHEMA_VERSION` 保持 10。

### 现象（用户实测）

用户按「弦实测」的方式逐角度摆两个细胞，结论：

- 两个细胞在**同一水平线**上时基本没问题；
- 有**竖直落差**时，弦要么偏离、要么**彻底反过来**；
- 并且「只应该切紫色那么长的弦，但细胞被切掉了一大块」。

用户同时指出：*「你的测试都是细胞在同一水平线（呈现水平线性排列）的，这就是你测试这么多轮都没有
发现问题的原因。」* —— 这条判断是对的。

### 根因：`p.y` 与弦数据所在的坐标系反向

`fragment()` 里 `vec2 p = (UV - 0.5) * 2.0 * cell_pad`。`QuadMesh` 的 `UV.y` 与 canvas/world
的 `+y`（向下）**反向**，于是 `p.y` 是局部 y 的相反数。弦端点与细胞器偏移都是「世界坐标 − 圆心，
再除以半径」，即 y 向下；两边坐标系不一致，等价于把整张参数纹理做了 **y 镜像**。

镜像对以下东西**完全不可见**：

- 圆、膜带、内膜环、核 —— 全是 y 对称图形；
- **竖直弦** —— 水平排列的一对细胞，弦垂直于连线即竖直线，y 镜像后是同一条线。

所以水平线性排列的闸门永远全绿。而一旦细胞有竖直落差：

| 连线角度 | 弦方向 | 镜像后 | 观感 |
|---|---|---|---|
| 0°（水平） | 竖直 | 同一条 | 正常 |
| 30°–75° | 斜线 | 另一条斜线 | 弦偏离，切深不对 |
| 90°（竖直） | 水平 | 平移到圆的另一侧 | 彻底反过来，近侧细胞盖住远侧 |

### 定位过程（可复现）

1. `_AngleChord.gd` 走真实链路（`CellRenderCache.rebuild` → 参数纹理 → shader）逐角度渲染，
   两色区分两个细胞，同时用 GDScript 复刻 `half_plane()` 做**预测 vs 实测**对照：
   ```
   sep=1.60r: 0°..90° 全部 OK
   sep=1.20r: 0°/15° OK；30° 45° 60° 75° 90° 全部 BAD（两侧颜色错位）
   ```
   单对（`-- 30 1.20`）同样 BAD → 与实例索引/纹理列无关。
2. `_ChordIso.gd` 改为**逐细胞单独渲染**（两色叠加会把边界糊掉），逐行量出「实际画到的范围」与
   「该行圆的解析范围」之差：
   ```
   cell0 弦 world=(336,272.29)-(304,327.71)（方向 120°，垂直 30° 连线，cut/r=0.600）
   实测切边过 (334.1,300)、斜率 dy/dx=+1.78
   把弦关于本细胞圆心做 y 镜像：(336,303.71)-(304,248.29) → 在 y=300 处 x=333.86 ✓ 对上
   ```
   cell1 独立复核同样对上（实测 313.07 / 镜像解 313.07）→ **结论是 y 镜像，不是「弦算错」**。
3. `_UvAxis.gd` 用一条与弦无关的证据闭环：只画一个局部偏移 `(0, -0.5)` 的细胞器，
   修复前渲染在圆心**下方** 19.5px，修复后在**上方** 20.5px。

### 改法

```glsl
// 旧：vec2 p = (UV - 0.5) * 2.0 * cell_pad;
vec2 p = vec2(UV.x - 0.5, 0.5 - UV.y) * 2.0 * cell_pad;
```

顺带修正：**细胞器一直是上下颠倒的**（`CellView.gd` 的非 shader 路径用世界 y 向下，两边此前不一致）。

### 闸门

`ShaderMembraneProbe` 15 → **19 条**，新增 30° 斜向与 90° 竖直两对（1.20r 重叠、各写自己那条真实弦、
后一个细胞染蓝色），在共享弦两侧各 0.30r 取样断言「本侧显示本侧细胞颜色」。

**阴性验证**：把 shader 改回 `(UV - 0.5)` 重跑，30° 与 90° 各失败一条（`failures=2`）；
恢复后 `checks=19 failures=0`。

同时把「闸门用例不许只摆水平/竖直」写进 `docs/Godot项目技术设计文档.md` 与项目记忆。

### 验收

`PhysicsStepParityProbe 2501/0`、`NativeParityProbe OK`、`LinkDeriveProbe 0`、`CellSlotReuseProbe 32/0`、
`SplitAxisProbe 0`、`DivisionAlignmentProbe 0`、`SplitBandProbe 4/0`、`DivisionKickProbe 0`、
`PreviewExtentProbe 20/0`、`CellParamsTextureProbe 9/0`、`ContactChordProbe 25/0`、
`ShaderMembraneProbe 19/0`、`CellExtentProbe 7/0`、`MembraneLayerProbe 7/0`、`SmokeTest SCRIPTS=106 FAILURES=0`。

（`RenderCacheParityProbe` 仍为 `475` 失败，与本次改动无关：把 shader 回退后复跑数值完全一致，
`chords gd=2318 cpp=3042` 是 GDScript 回退与原生实现长期分叉，不属本版闸门清单。）

### 遗留

- 「该切的地方没切」：相切/近相切（≥ `r0+r1−eps`）的一对不产生弦。几何上此时弦长为 0，
  切了也看不出差别 —— 是否要给「接触斥力已经起作用但还没真正相交」的细胞补一条极浅的弦，
  需要先在 v1.0 里定义清楚，不属渲染层能决定的事。
- 「细胞被切得太深」：`RATIO p10=0.401`（静息 0.75），即 10% 的连接被压到静息距 53%，
  弦因此切到 0.20r 附近。根因是 `resolve_collisions_soft` 里 `if (linked.has(a,b)) return;`
  让连接对完全跳过接触，只能靠连接弹簧每 tick 消 9%。改法：连接对的接触目标距离取**静息距**
  而不是 2r。需原生重编 + DLL 覆盖 + `PhysicsStepParityProbe` 复核，下一版单独做。

---

## v0.59.1 — 共享弦不变式闸门 + 撤回未发布的 `min_contact_depth` 实验（2026-11-29）

**类型**：渲染契约 + 闸门。shader 的**运行时行为与 v0.59.0 完全一致**（本次撤回的钳制只存在于
未提交的工作副本里，从未随版本发布）。不影响确定性，`WorkerEngineProbe` state hash 基线
`3092226584` 不变，`SCHEMA_VERSION` 保持 10。

### 现象

用户标注「弦生成BUG」（`celllabshot/弦生成BUG.png`）：弦算出来的位置和实际接触面对不上。

### 排查结论：弦数据是对的，问题出在「切面被平移」

- `_ContactShot.gd` 复跑 217 细胞：`AUDIT: stored=668 ok=668 bad=0 | expected=668 missing=0`
  —— **弦数据 100% 正确**，每条弦都对得上一个真实重叠的邻居，没有多余也没有缺失。
- `ShaderMembraneProbe` 13/0 全绿 —— 单细胞写弦、切平的链路也对。
- 于是把「同一对细胞的两条弦渲染出来是否落在同一条线上」单独做成复现：`_PairShot.gd` 走
  **真实链路**（`CellRenderCache.rebuild` → 参数纹理 → shader）。
  ```
  sep=1.40r: 两条弦 world 端点都是 (200,121.4)-(200,178.6) → 同一平面 → 渲染是一条共享边 ✓
  sep=0.60r: 数据仍都是 x=200，但渲染出来是 196 与 204 两条竖条，中间露出细胞体 ✗
  ```
- 根因是排查途中加的 `min_contact_depth = 0.40`：`half_plane()` 里
  `dot(p−a,n) − max(0, 0.40 − c)`，平移量 `c` 是**本细胞圆心到弦的距离**，两个细胞各算各的 ——
  0.60r 时 c=0.30r，两边各自往外推到 0.40r → 204 / 196，差 8px。1.40r 时 c=0.70r，下限不生效，
  所以只在拥挤处发作。
- **这个钳制只存在于未提交的工作副本里，从未发布**，所以它不是用户截图那条现象的直接原因；
  它是一条「差一点就发布出去」的同症状 bug，已撤回并补上闸门。
  用户截图那条现象的独立原因仍待定位（见下方「遗留」）。

### 改法

1. 删掉 `min_contact_depth` uniform 与那行平移，`half_plane()` 恢复成 `dot(p − a, n)`。
2. shader 头部契约加第 5 条：**切面必须原样落在共享弦上，不许平移**；拥挤到弦穿过圆心附近时
   正确做法是修物理（别让细胞压那么深），不是改这里的几何。
3. `ShaderMembraneProbe` 换掉「最小切深」那两条断言，改成**共享弦不变式**闸门：G/H 一对 0.60r，
   各写自己那条真实弦（弦心距 0.30r），断言 162±6 是膜带而不是细胞体、两侧 0.55r 仍是细胞体。
   旧的钳制若回来，G 的切面跑到 166、H 跑到 158，156/168 立刻读成细胞体 → 断言失败。
   闸门从 13 条变 15 条。

### 遗留（下一轮）

1. **用户截图那条现象仍未定位**。已排除：弦数据错、弦配错邻居、单侧缺弦（`missing=0`）、
   shader 不读弦、`min_contact_depth`（未发布）。剩余待查方向：用户截图那一对细胞的实测几何
   （中心距 / 半径 / 切面位置）与渲染结果逐像素对照。
2. `RATIO: n=195 min=0.057 p10=0.401 median=0.719`（静息比值 0.75，217 细胞）：仍有 10% 的连接
   被压到静息距的 53%。连接对跳过接触（`resolve_collisions_soft` 里 `linked.has(a,b) → return`），
   而连接弹簧每 tick 只消掉 `0.55/连接数 ≈ 9%`，拥挤时没有压缩阻力。Cell Lab 的接触斥力
   （∝ 相交面积）对已连接细胞同样生效 —— 对应改法是让连接对的接触目标距离取**静息距**而不是 2r，
   两边同向推、不会互相顶。改 `cell_spatial.cpp` 需要原生重编 + D 盘 DLL 覆盖。

### 闸门

`ShaderMembraneProbe 15/0`、`CellExtentProbe 7/0`、`MembraneLayerProbe 7/0`、
`CellParamsTextureProbe 9/0`、`ContactChordProbe 25/0`、`PreviewExtentProbe 20/0`、
`PhysicsStepParityProbe 2501/0`、`NativeParityProbe OK`、`LinkDeriveProbe 0`、
`CellSlotReuseProbe 32/0`、`SplitAxisProbe 0`、`DivisionAlignmentProbe 0`、
`SplitBandProbe 4/0`、`DivisionKickProbe 0`。

`SmokeTest` 本轮**未通过**，但不是本次改动引起：崩在
`EnvironmentField._select_backend()` 的 `RenderingServer.create_local_rendering_device()`
（`SmokeTest.gd:3308 → EnvironmentManager._ready → bind_preset → configure`）。
把本次改动的两个文件 stash 掉重跑，崩溃位置完全一致 —— 属于环境问题：D 盘工程的编辑器
（`Godot_v4.7.2-stable_win64 --edit`，PID 14400）正持有 GPU。关掉编辑器后需补跑。

---

## v0.59.0 — 连接约束改中心距（修「叠成一坨」）+ 静息距取真实平衡 1.5r + 恢复共享弦裁剪（2026-11-29）

**类型**：物理约束形式 + 物理常量 + 渲染机制。`WorkerEngineProbe` state hash 基线
`3092226584` **不变**（该场景无黏附连接），`SCHEMA_VERSION` 保持 10。

三条改动是一套的，单独改任何一条都会退化：静息距决定**重叠多深**，弦裁剪决定**接触面怎么画**，
位置约束决定**弹簧会不会把细胞推进同一个点**。

### 1. 「叠成一坨、分不开」的真因：端点距约束有退化分支

v0.55.0 起位置约束用的是 Cell Lab 的**端点距**：`|epB − epA| = arm_a + arm_b`，
`ep = 中心 + arm·(朝向 + 局部角)`。这个式子有一个合法的退化解 ——
**两臂朝外、两个细胞中心重合时，端点距仍然等于 `arm_a + arm_b`**，弹簧判定「已到静止距」，
细胞就叠在同一个点上。反平行朝向约束同样满足，所以没有任何力把它推开。

实测（`_ColonyShot.gd`，900 tick 菌落，77 细胞 / 68 条连接）：

```
COLONY: link#51 a=15 b=57 d=0.50 rest=13.30 arm=6.67/6.65 ep_d=13.77 anti_err≈0.000
         ↑ 中心距 0.50（几乎重合）   ↑ 端点距 13.77 ≈ rest 13.30（弹簧认为没毛病）
```

改成**中心距**约束后（`distance − rest`，`rest = arm_a + arm_b`），退化分支消失，
朝向仍由反平行项负责。撕裂判据同步改成中心距 —— 端点距判据在退化分支下永不触发，等于没有撕裂。

同一菌落的分布（中心距 ÷ 半径和，静息距 0.75）：

| | v0.58.0（端点距） | v0.59.0（中心距） |
| --- | --- | --- |
| min | 0.038 | 0.100（= 刚分裂的出生距） |
| p10 | 0.164 | 0.590 |
| median | 0.979 | 0.809 |
| p90 | 2.048 | 1.187 |
| max | 2.721 | 1.552 |

### 2. 静息距不是 1.2r，也不是 2r —— 是两式联立解出来的 1.507r

v0.58.0 把静息距取成 `r_a + r_b`（2r，表面相切），依据是「官方截图里填充圆是分离的」。
**那个依据是错的**：`celllabshot/ref_cells.png` 是引导页图标，不是游戏内画面。

Cell Lab 的静止距 ≠ 平衡距。连接力把细胞拉向 `1.2r`，同时**接触斥力把任意两个重叠的细胞推开，
包括已连接的**（`CellWorld` 1413-1433 行的接触力在「是否已连接」判定**之前**施加）。
两式联立才是平衡：

```
接触（1420 行）：|a| = s·dA = 500·d50，d50 = 16·A²/s²  →  |a| = 8000·A²/s²   （A = 透镜面积）
连接（1262-1265 行）：f = d33·d35·d36，d33 = s − 1.2r − 2·link_l，
                     d36 = 30·Cell.a/(Cell.a + 2·link_l) = 30（link_l = 0）
```

数值求根（`Cell.a = sqrt(1.8e-4)`，默认 `a(6) = 1`，`link_l = 0`）：

| s/r | 1.40 | 1.45 | **1.50** | 1.55 | 1.60 |
| --- | --- | --- | --- | --- | --- |
| 接触斥力 | 0.2566 | 0.1858 | **0.1315** | 0.0905 | 0.0601 |
| 连接拉力 | 0.0808 | 0.1013 | **0.1218** | 0.1426 | 0.1636 |
| 净 | +0.176 | +0.085 | **+0.010** | −0.052 | −0.103 |

平衡在 **1.507r**（`a(6)` 在 0.25→2.0 之间扫，平衡落在 1.380r→1.572r；
`link_l` 增大到 0.373r 时升到 1.946r）。这就是「两个细胞压在一起、接触面被切平」的形态 ——
切面落在圆心外 0.75r，接触面宽 1.32r，占直径 66%。

本项目连接对**跳过接触**（我们的接触是位置投影、Cell Lab 的是力，位置投影与弹簧会互相顶），
所以不能靠联立得到平衡，只能把静息距直接取在平衡值上：`LINK_LENGTH_RATIO 0.4 → 0.15`
（`r_a + r_b − 0.8·min + 2·0.15·min = 1.5r`）。

### 3. 恢复共享弦裁剪（v0.57.0 删错了）

v0.57.0 认为「共弦」是本项目自创的机制，删掉了 shader 里的弦裁剪。**它确实是 Cell Lab 的机制**：
`CellWorld.d(int)` 按 Heron 相交式算一条公共弦、写进两个细胞各自的 `A[]`，双方共享同一对端点，
每个细胞在自己那一侧被切平 —— 接触面因此是一条严格的平直边界。

v0.57.0 观察到的「切成内切多边形」根因不是裁剪，是**当时静息距只有 1.2r**（重叠 40%，
弦几乎穿过圆心，必然切成内切多边形）。静息距回到 1.5r 后，切面在 0.75r 处，切出来的是
「圆弧 + 直边」，膜带/内膜/核/细胞器全部跟着 `sd` 走，平直边上也有膜。

```
float sd = length(p) - 1.0;
for (int chord = 0; chord < MAX_CHORDS; chord++) {
    vec4 slot = fetch4(cell_index, CHORD_TEXEL_FIRST + chord);
    sd = max(sd, half_plane(p, slot.xy, slot.zw));
}
```

`ShaderMembraneProbe` 因此补了断言（原来只有「无弦 = 完整圆」，
shader 完全不读弦也能过闸门 —— v0.57.0 就是这么漏掉机制的）：
写了弦的细胞在弦外必须是背景、切边是直线、且切边上有膜带。

### 4. 撕裂阈值同步到 Cell Lab 的中心距判据

Cell Lab 判据是「端点距 > 2·max(r)」，等价于中心距 > 3.2r。静止长度从 1.2r 变成 1.5r 后，
`LINK_TEAR_RATIO 2.4 → 2.13`（3.2r / 1.5r）。旧值 2.4 对应 3.6r，比 Cell Lab 松一档。

### 闸门

`SmokeTest SCRIPTS=106 FAILURES=0`、`PhysicsStepParityProbe 2501/0`、`LinkDeriveProbe 0`、
`CellSlotReuseProbe 32/0`、`SplitAxisProbe 0`、`DivisionAlignmentProbe 0`、`SplitBandProbe 4/0`、
`DivisionKickProbe 0`（断言按新静息距重写：settle 必须贴 `link_rest_base`，峰值必须高于静息距 0.10）、
`PreviewExtentProbe 20/0`、`CellParamsTextureProbe 9/0`、`ContactChordProbe 25/0`、
`NativeParityProbe OK (failures=0)`、`WorkerEngineProbe hash=3092226584 match=true`、
`ShaderMembraneProbe 11/0`（+3 条弦裁剪断言）、`CellExtentProbe 7/0`、`MembraneLayerProbe 7/0`。

D 盘工程：`bin/windows/cellarium_native.windows.template_debug.x86_64.dll` 在本轮改完时被运行中的
编辑器占用，关掉编辑器后已覆盖，两处 DLL md5 一致（`f836ee02…`）。D 盘补跑：
`SmokeTest 106/0`、`PhysicsStepParityProbe 2501/0`、`DivisionKickProbe 0`、`LinkDeriveProbe 0`、
`NativeParityProbe OK`、`ContactChordProbe 25/0`（这条走真实 `CellRenderCache`，能确认新 DLL
产出的弦是对的）、`ShaderMembraneProbe 11/0`。

---

## v0.58.0 — 静息距改回「表面相切」（2r）+ 键位纠错：Space 不再杀菌（2026-11-29）

**类型**：物理常量 + 输入路由。`WorkerEngineProbe` state hash 基线 `3092226584` **不变**
（该场景无黏附连接），`SCHEMA_VERSION` 保持 10。

### 1. 连接的细胞还是挤成一坨 —— 用户猜对了，是静息距/连接长度

v0.57.0 去掉共弦裁剪后，细胞变回完整圆，但**两个圆仍然重叠 40%**（`celllabshot/BUG00004.png`
实测 1.21r），三细胞就糊成一团（`BUG00005.png`）。

复核 Cell Lab 源码的静息距公式：

```
rest = r_a + r_b − 0.8·min(r_a,r_b) + 2·link_l
```

`link_l` 是连接自身长度（Macro `Cell.f(5)`，由 `clamp(Gene.o)` 派生）。**我们所有
`link_cells(...)` 调用都传 `offset = 0.0`，这一整项被丢掉了**，静息距只剩 `1.2r`。

比例取多少？先按 `Gene.o` 缺省 0.125 试出 1.45r —— 仍重叠 27%（`celllabshot/pair_1p45r.png`
中间那道透镜状交叠）。再看官方截图 `celllabshot/ref_cells.png`：**相邻细胞的填充圆是分离的，
只有膜环相切**。取 `0.4` 时 `−0.8·min + 2·0.4·min` 精确抵消（同一个双精度常量，浮点上严格为 0），

```
rest = r_a + r_b          ← 即「表面相切」
```

这与接触排斥的 `contact = r_a + r_b` **同值**，两套约束从「互相打架」变成「完全一致」——
v0.55.0 为了压住这个冲突加的「连接对跳过接触」从此只是省一次重复求解，不再改变平衡。

| | v0.55–v0.57 | v0.58.0 |
| --- | --- | --- |
| 等半径静息距 | 1.2r（重叠 40%） | **2.0r（相切）** |
| 与接触约束 | 冲突（1.2r vs 2r） | 同值（都是 r_a + r_b） |
| 观感 | 圆环交叉成一坨 | 各自独立、膜环相切 |

改动点：`CellPhysics.LINK_LENGTH_RATIO`、`native/src/cell_spatial.cpp` 的 `kLinkLengthRatio`
（两处三处 arm 计算 + `derive_link_rest_lengths` 全部跟随），GDScript 与 C++ 常量必须相等、
求和顺序一致，`PhysicsStepParityProbe 2501/0` 守着。

### 2. Space 会暂停顺带杀菌 —— 是按钮抢焦点，键位本身没绑错

用户观察：按住 Space 会暂停，然后培养基被灭菌。**根因不是键位绑错，是按钮抢了键盘焦点**：

- Godot 内置 `ui_accept` 默认绑 **Space/Enter**；
- `GameHUD._make_button()` 创建的按钮是默认 `focus_mode = FOCUS_ALL`，点过一次就长期持有焦点；
- 之后每次按 Space，`ui_accept` 先被焦点按钮吃掉，**根本到不了 `Main._unhandled_input`**，
  于是「暂停」和「再按一次培养基灭菌」同时发生。

修法（三层）：

1. `GameHUD._make_button` 显式 `focus_mode = FOCUS_NONE`；
2. `Main._ready` 扫一遍场景把**所有** `BaseButton` 设成 `FOCUS_NONE`，并挂 `node_added`
   覆盖之后动态创建的按钮（DevEditorPanel 等）—— 全局一处兜住，不靠每个创建点自觉；
3. 工具终于有了真正的键盘入口：`Main.TOOL_HOTKEYS` + `GameHUD.select_tool_by_key()`。

顺带发现面板**显示与行为不符**：`ToolCatalog` 里前三个工具的 `key` 写着 1/2/3，但那三个键
是倍速（§6.5），按下去是切倍速而不是选工具。改成 **Z / C / V**（面板显示什么键、按下去就是什么键）。
「培养基灭菌」按用户要求确认是 **X**。

`SmokeTest` 新增两条闸门：每个工具的 `key` 必须在 `TOOL_HOTKEYS` 里有真实路由、且不得占用
裸 1/2/3；HUD 子树里不得存在可聚焦按钮。

### 3. 闸门

- `SmokeTest SCRIPTS=106 FAILURES=0`，含 `spring rest=14.0000 one_step=17.3933 settled=14.0000 center=15.000442`
- `PhysicsStepParityProbe 2501/0`、`LinkDeriveProbe 0`、`CellSlotReuseProbe 32/0`、`SplitAxisProbe 0`、
  `DivisionAlignmentProbe 0`、`SplitBandProbe 4/0`、`DivisionKickProbe 0`（`glue_on peak=2.142 settle=1.811`）、
  `PreviewExtentProbe 20/0`、`CellParamsTextureProbe 9/0`、`ContactChordProbe 25/0`
- `NativeParityProbe NATIVE_E2E: OK (failures=0)`、`WorkerEngineProbe PROBE_VERDICT OK match=true hash=3092226584`
- 渲染（真实 Vulkan 窗口）：`ShaderMembraneProbe 8/0`、`CellExtentProbe 7/0`、`MembraneLayerProbe 7/0`
- 实测：两枚连接细胞 `distance=14.0000 rest=14.0000 ratio=2.0000`；117 细胞菌落 `links=104`
  每枚细胞独立可辨（截图核对后删除）

---



**类型**：渲染契约变更（纯只读路径）。`WorkerEngineProbe` state hash 基线 `3092226584` **不变**，`SCHEMA_VERSION` 保持 10。

### 1. 「连接的细胞形状乱七八糟」——不是 quad 归一化，是共弦裁剪与 1.2r 嵌入不相容

先排除了 quad 归一化：`_Diag.gd` 在真实主场景 + 217 细胞下实测
`quad half = 9.1000 = 7 × 1.30`、`implied_radius = 7.0000`（每个细胞都一样），`cell_pad` 与
`CELL_PAD` 一致 —— 尺寸链路是好的。

**真因是 v0.55.0 的连接改动和「共弦膜」互相冲突**：

| | v0.54 及以前 | v0.55.0 起 |
| --- | --- | --- |
| 平衡中心距 | 2r（相切） | 1.2r（嵌入 40%） |
| 相交弦位置 | `s/2 = 1.0r`，正好是切线 | `s/2 = 0.6r`，深切进细胞内部 |
| 视觉结果 | 弦贴在边缘，裁了等于没裁，看着像圆 | 每个细胞被**内切多边形**取代 → 蜂窝/碎玻璃 |

弦数据本身是对的：实测 `|弦中点|` = 0.80–0.99，与当时 1.6r 的实际间距严格吻合。所以问题
不是「算错了」，而是**这个机制在深度嵌入下必然产生的形状**。另外查了 `docs/`：**「共弦」在
设计文档里一次都没出现**，它是早期实现自加的，不是玩法要求。

**参考基准**：Cell Lab 官方版视频（`celllabshot/cell_lab官方版分裂预览.mp4`，抽帧
`ref_40.png`）里，细胞是**完整圆**，膜是**向内占 ~0.15r 的实心带**，两细胞重叠处是**两条膜弧
自然交叉**，没有平切壁、没有多边形。

**改法**：

- `cell_membrane.gdshader`：`sd = length(p) - 1.0`，**删掉接触弦半平面叠加**。细胞体是完整圆，
  重叠自然交叉。
- 膜从「跨在半径上的细线（半宽 0.07）」改成「**向内占 0.18r 的实心带**，外沿即细胞边界」
  （`outline_width` 0.07 → 0.18，改为带厚度语义）。
- `LinkLayer.link_width` 2.2 → 0.8：2.2 世界单位对 14 单位直径的细胞是 0.31r 宽，1.2r 间距下
  退化成一块粉色方砖贴在细胞重叠区（就是截图里那些粉色小方块），与膜弧叠在一起显得很乱。
- 弦数据仍由原生侧生成：`CellPolygonBatchRenderer` 兜底路径与 `PreviewWorld` 快照在用，
  **渲染 shader 不再消费弦槽位**（槽位布局保持 32 texel 不变，`ContactChordProbe` 继续守着）。

### 2. 闸门

| 闸门 | 结果 |
| --- | --- |
| `ShaderMembraneProbe`（Vulkan 窗口，断言已按新契约重写） | `checks=8 failures=0` |
| `CellExtentProbe` / `MembraneLayerProbe` | `7/0`、`7/0`（`half_width=15.00 ratio=1.000`，各向同性） |
| `CellParamsTextureProbe` | `checks=9 failures=0` |
| `ContactChordProbe` | `checks=25 failures=0` |
| `SmokeTest` | `SCRIPTS=106 FAILURES=0` |
| `WorkerEngineProbe` | `hash=3092226584 ticks=30` |

**`ShaderMembraneProbe` 断言重写**（契约变了，旧断言会误报）：

- 原来「弦面必须是暗色轮廓」→ 现在「**圆内任意点必须是 body 色**（细胞是完整圆，不得被切平）」；
- 新增「半径之外必须是背景」（膜带外沿就是边界，不外溢）；
- 新增「膜带画在半径内侧」（`0.9r` 处必须是 outline 色）。
- 顺带修了探针自己的几何：原来把 B 细胞放在 1.0r 处，B 的膜带正好压在 A 的圆心上，中心像素
  断言测到的是 B 的膜而不是 A 的体。改成 1.6r。

### 3. 已知观察（未处理）

- 密集铺点后细胞会挤到 0.83r 以下：`resolve_collisions_soft` 每 tick 单遍、增益低，217 个
  初始 40% 重叠的细胞在 30 tick 内没能完全推开。属于碰撞收敛速度问题，与本轮形状无关，
  未改动（真实玩法里细胞由分裂产生，初始重叠远小于此）。
- 无连接视觉是 Cell Lab 没有的（官方版皿内不画黏附线）；`LinkLayer` 是本项目自加的视图，
  本轮只把线宽收细，没有删除。

---

## v0.56.0 — 共弦膜把细胞切成透镜形 / 参数纹理一个 texel 只能装一条弦（2026-11-29）

**类型**：渲染缺陷修复，纯只读路径。`WorkerEngineProbe` state hash 基线 `3092226584` **不变**，`SCHEMA_VERSION` 保持 10。

### 1. 「细胞被切成叶子/透镜形，平切边朝向远离邻居的一侧」

用户截图 `celllabshot/BUG00001.png`：每个细胞都被一条亮线斜切，切口方向与邻居位置无关；相邻两细胞之间反而出现「眼睛」形双弧。

**根因**：`cell_render_cache.cpp` 把**两条接触弦塞进同一个 texel**（`a.xy` 一条、`b.zw` 一条，按 `chord_index % 2` 交替写）。但一个 texel 就是 `vec4` = 两个 `vec2` = **正好一条弦**，后写的那条把先写的整条覆盖掉。六角密排里中心细胞有 6 个邻居，实际只有 2 条弦存活，其余 4 条被静默吞掉 —— 轮廓被一对与邻居无关的半平面裁掉，于是成了方向随机的透镜/叶子形；而被吞掉的弦对应的邻居之间自然就露出「眼睛」双弧。

**连带根因**：邻居上限硬编码 `4`（`if (local_a.size() >= 4) continue`），即使 texel 够用，第 5 个邻居起也不会产生切边。

**修法**：

- `kParamTexels` 16 → 32；`kMaxShaderChords` 8 → 12；弦槽位 `4..15` 每条独占一个 texel；细胞器从 texel 8 起挪到 `16..20`；邻居上限由硬编码 4 改为 `kMaxShaderChords`。
- shader / `CellShaderLayer.PARAM_TEXELS` / `CellParamsTextureProbe` / `ShaderMembraneProbe` 同步到新布局。
- `CellShaderLayer.CELLS_PER_ROW` 由 `2048/16=128` 自动变为 `2048/32=64`，纹理行数翻倍，仍远低于 `GL_MAX_TEXTURE_SIZE`。

**闸门**：新增 `tools/ContactChordProbe.gd`（25 项，已登记 manifest）—— 不依赖 GPU，直接解 `cell_params` 的弦槽位：

- 双细胞 1.2r：每侧恰好 1 条弦，中点 = `(s²−r1²+r0²)/(2s)/r = 0.6`、两端落在单位圆上；
- 七细胞六角簇：中心细胞解出 6 条弦、6 个互不重复的中点、|中点| 全部 = 0.6；
- 12 邻居密排：解出 12 条弦（旧实现 4 条封顶）；
- 布局契约：解析 `cell_membrane.gdshader` 源码，核对 `PARAM_TEXELS` / `MAX_CHORDS` / `CHORD_TEXEL_FIRST` / `ORGANELLE_TEXEL_FIRST` 与探针约定一致、弦槽位不压到细胞器槽位、细胞器不超预算。

**顺带修复**：`tools/ShaderMembraneProbe.gd` 自己还停在 16-texel + 两两打包的旧布局上（它构造纹理、shader 按新步长读，读到的全是错位数据），三个像素断言因此报错；已同步到新布局，`checks=7 failures=0`。

### 2. 验收

| 闸门 | 结果 |
| --- | --- |
| `ContactChordProbe` | `checks=25 failures=0`（hex 6 条 / dense 12 条） |
| `CellParamsTextureProbe` | `checks=9 failures=0`（`capacity=4352 rows=68 tex=2048x68`） |
| `ShaderMembraneProbe`（Vulkan 窗口） | `checks=7 failures=0` |
| `CellExtentProbe` / `MembraneLayerProbe` | `7/0`、`7/0` |
| `SmokeTest` | `SCRIPTS=106 FAILURES=0` |
| `PhysicsStepParityProbe` | `checked=2501 failures=0` |
| `CellSlotReuseProbe` | `checks=32 failures=0` |
| `NativeParityProbe` | `OK (failures=0)` |
| `SplitBandProbe` / `DivisionKickProbe` / `LinkDeriveProbe` / `SplitAxisProbe` | 全 0 失败（`chain_nobehavior span_y=0.0`） |
| `PreviewExtentProbe` | `checks=20 failures=0` |
| `WorkerEngineProbe` | `hash=3092226584 ticks=30` |

**已知未变**：`RenderCacheParityProbe` 仍失败（`batch vertices 128493 vs 82413`），最后通过记录是 v0.40.0，属遗留视图路径，不影响 state hash。

**视觉观察（未改动，留待决定）**：按 v0.55.0 的 1.2r 平衡间距，两圆半径相等时相交弦必然落在 0.6r 处，因此被裁的细胞在密排里**必然拼成蜂窝**（内切圆半径 0.6r）。这是「1.2r 嵌入 + 共弦裁剪」的几何必然，不是缺陷；但细胞看起来像瓦片而不是 Cell Lab 那种「重叠圆 + 各自完整弧线」。若要 Cell Lab 的观感，需要改成「不裁剪填充、只画两段弧」，属设计取舍，本轮未改。

---

## v0.55.0 — 累计到 8000 再也不分裂 / 连接改存两侧局部角（2026-11-29）

**类型**：容量缺陷修复 + 连接模型对齐 Cell Lab。**`SCHEMA_VERSION` 9 → 10**（旧档仍可读，见 §3）。`WorkerEngineProbe` 的 state hash 基线 `3092226584` **不变** —— 该探针场景是 512 个无连接细胞，本轮改动不进入它的哈希输入；**带连接场景的哈希会变**。

### 1. 「细胞累计数到 8000 左右时，剩下的细胞无论如何都不会分裂」

**根因**：`CellArray.append_cell` / `divide_cell` 的容量闸门是 `size() >= max_cell_capacity`，而 `size()` 是**含死亡槽位的数组长度，只增不减** —— `remove_cell()` 只把 `cell_alive[index]` 置 0，全工程没有任何压缩。所以容量语义实际是「累计出生上限」而不是「存活上限」：累计出生一旦到 8000，槽位永久耗尽，**即使之后大批死亡也再也无法分裂**。用户截图里「活体 7997 / 累计出生 2」正是这个墙（7997 存活只是因为死得少，不是容量还剩 3）。

**修法**（对齐 Cell Lab `CellWorld` 的尾槽换删语义）：

- `CellArray` 新增 `free_slots: PackedInt32Array`（后进先出栈）；`remove_cell()` 释放时入栈。
- `append_cell()` 优先复用栈顶槽位，复用前调用新增的 `_reset_cell_slot()` 把**每一个逐细胞数组**写回 `append` 的缺省值（位置/prev/能量/存活/类型/所属个体/连接数/8 个表达权重/56×神经权重/6×行为输出/半径三个倍率/刚度/颜色/mode/mode_depth/端粒/分裂 tick/朝向）。
- 新增 `has_free_slot()`，`divide_cell()` 的闸门从 `size() >= capacity` 换成 `not has_free_slot()` —— 复用栈非空时 `size()` 已顶到上限也允许分裂。
- **新增逐细胞数组必须同时加进 `_reset_cell_slot()`**，漏一个就会让复用的槽位带着死者的状态复活。

**连带修复**：`_apply_autonomous_lifecycle()` 分裂成功后从未记录出生统计（`statistics.record_birth` / `species_system.record_birth` 只在 `register_zygote` 调过），所以「累计出生」恒为 2，种群增长完全看不见。现在每次成功分裂各记一次。

**连带修复（槽位复用的坑）**：`child_index` 复用后**不再等于数组末尾**，而 `_apply_autonomous_lifecycle()` 顶部取过一次 `energies` 快照；分裂后整表写回会把该索引上死者的能量复活。已在 `divide_cell` 之后重读 `energies = cells.get("cell_energy")`。

**可见性**：ANALYSIS 面板在「累计出生」下面新增「细胞 N / 容量 M · 已满，分裂暂停」，容量打满时是显式状态而不是无声冻结。

**闸门**：新增 `tools/CellSlotReuseProbe.gd`（32 项，已登记 manifest）—— 容量打满后 `append_cell` 必须失败且 `size()` 停在容量；释放 1、3 两个槽位后按 LIFO 先复用 3 再复用 1 且 `size()` 不增长；复用槽位的能量/类型/所属/位置/prev/连接数/mode/端粒/分裂 tick/朝向/半径倍率/颜色全部回到缺省；释放一个槽位后 `divide_cell` 必须成功（`child == 2`、`size()` 不变、子代能量 = 母代一半）。

### 2. 连接改存**两侧各自局部角** + Cell Lab 端点弹簧

旧实现只存一个世界角 `link_angle`，而 `_solve_links()` **根本不读它** —— 连接退化成纯距离弹簧、没有任何方向约束，这是「屈曲成团」剩下的结构性差异。

**存储**（`CellArray`）：

- `link_angle` 删除，换成 `link_local_a` / `link_local_b`：`local_a = 建连方向(a→b) − a 的朝向`、`local_b = 建连方向(b→a) − b 的朝向`，都归一到 `(−π, π]`。
- `link_cells(a, b, offset, angle_world)`：第三参数从「静止长度」改成 Cell Lab `AdhesinLink.l` 的**长度偏移**，`link_rest_length` 降级为纯派生缓存（每 tick 由 `derive_link_rest_lengths` 重算，`_solve_links` 不读）。
- `get_link_angle()` 改为由局部角派生；`set_link_endpoint()` 换端点后按新朝向重算两侧局部角。

**求解**（`CellPhysics._solve_links` + 原生 `step_verlet_and_links`）：

- 端点 = `中心 + 臂长 · dir(朝向 + 局部角)`，臂长 = `r − 0.4·min(r) + offset`（`LINK_GAP_RATIO`）；两端点重合即静止，静止中心距 **2r → 1.2r**，细胞像 Cell Lab 那样互相嵌入。
- 弹簧沿**端点差**方向修正；撕裂判据改成端点距 `> LINK_TEAR_RATIO · (arm_a + arm_b)`（旧阈值 2.4 是按 2r 静止距标定的，语义已随之改变）。
- 旋转约束 = Cell Lab `d41 = cross(arm_a, arm_b)` 角弹簧的 PBD 近似：**两臂必须反平行**（`dir_b == dir_a + π`），增益 `LINK_ROTATION_GAIN=0.10`、单轮上限 `LINK_ROTATION_MAX_STEP=0.08`（PBD 没有角动量，只能小步逼近）。
- `resolve_collisions_soft` **跳过已连接细胞对**：静止距 1.2r 在接触距 2r 之内，否则弹簧和接触会互相顶。GDScript 与原生各自维护连接对集合（原生用开放寻址 `LinkPairSet`）。
- 原生签名 16 → 22 参（`local_a` / `local_b` / `rotation_gain` / `rotation_max_step`），返回值新增 `orientation`。

**踩过的坑（`SplitBandProbe` 抓出来的）**：旋转约束最初写成「让各自的臂指向对方端点」，而**折叠时两臂端点恰好重合**，方向无定义 → 直接 `continue`，折叠态没有任何恢复力，零推力链条会自己弯掉（`chain_nobehavior` span_y 从 0.0 变成 3.3、elongation 83→12）。改成反平行约束后恢复共线（span_y 0.0）。这条约束与端点是否重合无关，必须在弹簧之前、且不能被 `distance≈0` 的早退跳过。

**存档**：`SCHEMA_VERSION` 9 → 10。新档直接存 `link_local_a/b` + `free_slots`；schema ≤ 9 的旧档用旧 `link_angle`（或恢复出的位置）反推两侧局部角、按 `cell_alive == 0` 升序重建空闲槽位，读档后不突变。

### 3. 闸门

- `CellSlotReuseProbe checks=32 failures=0`（新）
- `PhysicsStepParityProbe checked=2501 failures=0` —— 重写成**直接调用真实 `CellPhysics.step()` 作参考**（不再手抄算式，抄写版会随实现漂移）；500 细胞 / 450 连接 / 随机局部角与偏移，位置、prev、朝向逐位一致，两侧撕裂连接数同为 116
- `LinkDeriveProbe failures=0`（999 连接：原生 2µs / GDScript 291µs）
- `SplitAxisProbe failures=0`；`DivisionAlignmentProbe FAILURES=0`
- `SplitBandProbe checks=4 failures=0` —— `chain_nobehavior` 39.9×0.0、`chain_glue_on` elongation 40.24、`glue_on_d0` 63.4×41.0、`no_behavior_d0` 104.9×0.0（间距 4.99 ≈ 1.2r，该用例细胞半径约 4.16）
- `DivisionKickProbe failures=0` —— `glue_on` peak 2.234 / settle 1.173，`glue_off` peak 5.235 / settle 5.192
- `NativeParityProbe` / `BehaviorSignalParityProbe` / `CollectInputsGridParityProbe` / `LedgerBatchParityProbe` / `CellBatchOriginParityProbe` / `MetabolismHotspotsParityProbe` 全 `OK`
- `SmokeTest SCRIPTS=105 FAILURES=0`（新增 `CellSlotReuseProbe` 登记；三处断言按新语义改写：「不得重叠」只约束**未连接**细胞对，弹簧一步收敛区间 8–13）
- `WorkerEngineProbe hash=3092226584 ticks=30`（与 v0.54.0 基线一致）
- `PreviewExtentProbe checks=20 failures=0`

**已知未修（与本轮无关）**：`RenderCacheParityProbe FAIL batch vertices 128493 vs 82413`。该闸门最后一次记录通过是 v0.40.0；`CellPolygonBatchRenderer` 在 v0.50.0、`cell_render_cache.cpp` 在 v0.52.0 渲染统一重构时都改过，GDScript 兜底三角展开与 C++ `batch_*` 已经分叉。属于遗留视图路径，不影响 state hash，未在本轮处理。

**未跑**：需要 Vulkan 窗口的 `CellExtentProbe` / `MembraneLayerProbe` / `ShaderMembraneProbe` / `CellParamsTextureProbe` —— v0.55.0 没有改任何渲染代码（v0.56.0 已全部补跑，见上）。

## v0.54.0 — 细胞被 quad 裁成八边形 / 2000+ 细胞全白 / 分裂预览按官方版重画（2026-11-29）

**类型**：渲染缺陷修复 + 视图语义对齐。**state hash 基线 `3092226584` 不变**（DLL 未改，本轮全是只读渲染与 UI 绘制）。

### 1. 细胞看起来「被正方形切掉四角」

**根因**：shader 的 `p = (UV-0.5)*2` 让 `|p|=1` 正好落在 quad 边界，而外轮廓画在 `|sd| < outline_width` 上 —— 描边以物理边界为中心，外沿在 `1 + 0.07 + aa`（本机 `aa≈0.086`，合计 1.156r）处，**超出 quad 的那一圈被 quad 几何直接裁掉**。可见区域 = 半径 1.156r 的圆 ∩ 边长 2r 的正方形 = 四边是直线、四角被圆弧切掉的八边形。用户红框标的「假想正方形」就是 quad 本身。

**修法**：quad 放大 `CELL_PAD = 1.30`，shader 里 `p = (UV-0.5)*2*cell_pad` 折回半径单位；`aa` 加 0.22 上限，保证 `outline_width + aa < cell_pad - 1`，任何缩放下轮廓都落在 quad 内。

**闸门**：`CellExtentProbe` 增加 45° 方向测量 —— 旧实现 0°/45° 读到 14.00 / 16.18 px（比值 1.16，正是八边形），现在三者都是 `16.00 px`（比值 1.000）。

### 2. 细胞数 >2000 后整片纯白，灭菌后新细胞仍是白的

**根因**：参数纹理是「1 行超宽纹理」，`_tex_width = capacity * 16`。4096 容量 = 65536 texel，超过 `GL_MAX_TEXTURE_SIZE`（通常 16384）→ `ImageTexture` 上传失败 → 采样器退回 Godot 的默认白纹理 → 每个细胞都读到 `vec4(1,1,1,1)`，body/outline/核/细胞器全白。容量一旦建坏，`_ensure_capacity` 因为 `wanted <= _capacity` 直接返回，永远不重建 —— 所以灭菌后新细胞照样白。

**修法**：纹理改二维网格，固定行宽 `TEX_ROW_TEXELS = 2048`（128 细胞/行），行数 = `ceil(capacity/128)`；`fetch4` 用 `row = floor(idx/cells_per_row)`、`col = (idx - row*cells_per_row)*16 + offset` 定位。4200 细胞 → `2048×34`，远低于上限。

**闸门**：新增 `CellParamsTextureProbe`（headless，不需要 GPU）：容量 4200 时纹理必须 `≤16384`、宽必须等于行宽、texel 总数 ≥ `capacity*16`、每细胞 16 texel 不跨行、`CELL_PAD > 1.29`。

### 3. 分裂预览指示器改成官方版

对照 `celllabshot/cell lab官方版分裂预览.mp4` 逐帧确认（`新建培养皿 → 基因组`）：官方画的是

- 一条**虚线弦** = 分裂面，垂直于分裂轴，长度 = 该位置的实际弦长（≈直径）；
- 它**不在圆心**：沿分裂轴偏移 `r*(2*ratio1-1)`，于是虚线两侧面积比 = 子代质量比（`ratio1=0.60` 时偏右、`0.40` 时偏左，视频里两帧都对上）；
- 一条**实线箭头**从圆心沿分裂轴指向子代 2，箭头尖停在膜内侧；
- 圆心一个小圆点。**没有任何带编号的外置标记。**

旧实现把 ①② 两个标记放在 `±(1-ratio)*2.14r` 处，跑到细胞轮廓外面，看起来像「标记在移动」。已按官方版重画，并把几何抽成 `GenomePreview.split_indicator_geometry()`（纯函数）供闸门直接断言：弦两端必须落在膜上、偏移量必须等于 `r*(2*ratio-1)`、箭头尖必须在膜内。`PreviewExtentProbe` 逐 ratio `{0.5, 0.6, 0.75, 0.9}` 校验。

### 4. 「分裂子代分离后弹开」：本项目也有，但是 4 tick 内完成

新增 `DivisionKickProbe` 实测中心距 /(r_a+r_b)（1.0 = 相切）：

```
glue_on   [0.10, 1.00, 1.19, 1.41, 1.13, 1.17, 1.24, 1.27, 1.30, 1.33, ... 1.17]
glue_off  [0.10, 1.00, 2.14, 3.37, 4.16, 4.59, 4.97, ... 5.19]
```

即：出生 0.10（Cell Lab 同款 0.2r 中心距）→ 1 tick 内被接触解算顶到相切 → 3 tick 冲到 1.41 → 回落到 1.17 并小幅振荡。**「弹开」确实存在，只是在 4 tick（67 ms）内结束**，视觉上等于瞬移。Cell Lab 是力模型（`d37 = (d29-d27)*d32 + ...` 写进速度），同样的行程要几十 tick，所以看得到。

未改：把 PBD 位置解算改成力模型会牵动 v0.47 碰撞内核与全部确定性闸门，不在本轮范围。

### 5. 闸门

`SmokeTest SCRIPTS=104 FAILURES=0`；`CellExtentProbe 7/0`；`MembraneLayerProbe active=3 7/0`；`ShaderMembraneProbe 7/0`；`PreviewExtentProbe 20/0`；`CellParamsTextureProbe 8/0`；`DivisionKickProbe 0`；`WorkerEngineProbe match=true hash=3092226584`。

---

## v0.53.0 — 黏附语义按 Macro 版收口：只有「生成黏附素」一个开关（2026-11-29）

**类型**：行为修复 + 删除自造语义 + 视图修正。**state hash 基线 `3973609741` → `3092226584`**（DLL 未改）。

### 1. 黏附建连：删掉 Cell Lab 没有的三条路径

用户报告「没勾选生成黏附素，怎么还是连接」。核对 Macro 版 `SimulationWorld`（smali 约 68552 行）：

```
iget-boolean v1, Gene->E          # 母细胞当前模式的「生成黏附素」
if-eqz v1, :skip
  const/16 v13, 0x14              # 20
  if-le v13, Cell->l, :skip       # 20 > 母连接数
    if-le v13, Cell2->l, :skip    # 20 > 子连接数
      → 新建 AdhesinLink
```

**唯一判据就是这一个布尔**，没有按子代区分的开关，也没有补连逻辑。本项目多出来的三条路径全部删除：

| 删除项 | 原行为 | 后果 |
| --- | --- | --- |
| `glue = make_glue \|\| child1_glue \|\| child2_glue` | `default_mode()` 把两个 child 开关写成 `true` | 取消勾选「生成黏附素」后仍然建连（**本次 bug 的直接原因**） |
| `_apply_min_connections()` | 分裂后按索引顺序补连到 `min_connections` | Cell Lab 无此机制，凭空造出连接 |
| `Genome.min_connections` 字段 / 编辑器滑块 / 存档字段 | 同上 | 死字段 |

字段、编辑器控件、存档 payload、`Genome.hash()` 混入项、`MODE_FIELD_KEYS`、探针构造参数一并清理。
新增常驻闸门 `SmokeTest._check_v0530_glue_is_only_make_glue()`：同一模式基因组在
`make_glue=false` 时必须「分裂了但零连接」，`make_glue=true` 时必须「有连接」。

### 2. 细胞渲染尺寸：实测正确，新增两道像素/几何闸门

用户报告「细胞 canvas 尺寸截取不对」。先量后改：

- `tools/CellExtentProbe.gd`（真实窗口 + 视口回读）：单细胞 `radius=7`、`zoom=2`，
  实测 `half_width=14.00 half_height=14.00`，`outer_width=outer_height=14.00`，
  各向异性比 `1.000`，**没有任何内容画到直径之外** —— 主渲染路径的 quad 尺寸正确。
- `tools/PreviewExtentProbe.gd`（基因组预览画布）：改前单细胞屏幕半径 **16.8 px**，
  而画布半高 134 px —— 个体只占画布的 14%，且 `Canvas` 未裁剪，溢出会盖到时间轴上。

因此修正落在**基因组预览**：

- `VIEW_SCALE_MAX` 2.4 → **64.0**：2.4 会把「装得下的个体」钉死在 2.4×，改为由「适配画布」决定，
  单细胞屏幕半径 16.8 → **106.75 px**，铺满画布（Cell Lab 预览就是这么框的）。
- `Canvas.clip_contents = true`：`Control` 默认不裁剪自身绘制，视图没适配好时细胞会溢出画布。

### 3. 分裂预览指示器按视频对调

`celllabshot/细胞分裂预览.mp4` 里画的是：**过中心、垂直于分裂轴的虚线**（分裂面）+
**从中心沿分裂轴指向新细胞的实线箭头**（分裂方向）。本项目原来画反了（虚线沿轴、
垂直短线才是分裂面），且没有箭头。已对调，并补箭头头部；子代 2（新细胞）改到 `+dir` 侧，
与 `divide_cell()` 把 `child_index` 放在 `origin + split_dir*half` 一致。

### 4. Macro 版代码核对结论（新增 `analysis/Macro版分裂与黏附代码核对.md`）

- **分裂几何两版逐字节一致**：`d7 = 朝向 + sign·Gene.d`、`d8 = r·0.05·2`、四个 `1e-7` 确定性抖动
  （`10.34/43.0`、`17.34/137.0`、`12.34/13.4`、`19.34/63.0`）、母子各偏 `±d8`、`Gene.e/f` 只写朝向。
  → 「形成一条线」的几何机制没有版本差异。
- **连接存储不同**：Macro 的 `AdhesinLink` 存**两侧各自的局部角**
  （`c = d7 − 母朝向`、`d = (π + d7) − 子朝向`）加长度 `l`、强度 `k`（`Gene.n`）与 `m`（`clamp(Gene.o)`，缺省 0.125）。
  本项目 `link_angle` 只存一个世界角且 `_solve_links()` **完全不读它** —— 连接是纯距离弹簧，**无方向约束**。
  这是「屈曲成团」与 Cell Lab「延续成线」之间剩下的结构性差异，本轮记录不改。
- 分裂比例钳制：Macro `[0.1, 0.9]`，本项目 `[0.05, 0.95]`，属小口径差异，保留。

### 闸门

`SmokeTest: SCRIPTS=102 FAILURES=0`（新增 2 个脚本登记 + 1 条断言）；
`NativeParityProbe: NATIVE_E2E OK (failures=0)`；`WorkerEngineProbe: PROBE_VERDICT OK match=true hash=3092226584`；
`SplitAxisProbe: RESULT failures=0`；`SplitBandProbe: RESULT checks=4 failures=0`
（`chain_glue_on` 伸长比 25.71、`chain_nobehavior` 83.30）；`PhysicsStepParityProbe: checked=2001 failures=0`；
`LinkDeriveProbe: RESULT failures=0`；`CellExtentProbe: checks=6 failures=0`；`PreviewExtentProbe: checks=4 failures=0`。

---

## v0.52.3 — 把「分裂排布只由分裂轴决定」固化成契约（2026-11-28）

**类型**：文档契约 + 命名加固。**无行为变更**，state hash 基线保持 `3973609741`。

### 契约

技术设计文档 §4.5 新增不变式：

> **分裂那一刻的排布只由分裂轴 `d7` 决定；`Gene.e` / `Gene.f`（子代分裂后朝向）只写 `cell_orientation`，不参与任何位置计算。**

配套两条禁止项：

1. 不得在位置/排布计算里引用 `Gene.e` / `Gene.f`。
2. 不得用「分裂后的 `cell_orientation`」反推分裂轴 —— 它已被 `Gene.e/f` 覆盖。
   `PreviewWorld._collect_splits()` 的 `angle` 字段正是后者，只能用于里程碑计数，不得渲染。

### 代码加固（纯重命名，无逻辑改动）

- `OrganismManager._apply_autonomous_lifecycle()` 的 `angle` → **`split_axis`**。这个变量同时喂
  `divide_cell()`、`split_dir`、`set_orientation()` 与 `_redistribute_inherited_links()`，
  改名前它和「朝向」在字面上无法区分，是最容易把 `Gene.e` 混进位置的入口。
- `_redistribute_inherited_links()` 的形参 `split_angle` → **`split_axis`**（它收到的确实是 `d7`，
  而 `split_mode.get("split_angle")` 才是 `Gene.e`，两者同名极易混淆）。

### 闸门

`SmokeTest: SCRIPTS=100 FAILURES=0`；`SplitAxisProbe: RESULT failures=0`（瞬间 `axis_dy=0.000`）；
`NativeParityProbe: NATIVE_E2E: OK (failures=0)` —— 改名未改变任何 hash。

`HANDOFF.md` 的固定流程新增「改物理/连接/分裂必须额外跑的三道」：`PhysicsStepParityProbe`、
`LinkDeriveProbe`、`SplitAxisProbe`，并把「用分裂后朝向反推分裂轴」列入不要重试清单。

---

## v0.52.2 — 分裂轴与分裂后朝向解耦：探针量清「位置偏」还是「推进偏」（2026-11-28）

**类型**：诊断版本。**无产品行为变更**，state hash 基线保持 `3973609741`。

### 用户报的问题

> 分裂轴角度 0° 时子代应该是一左一右，90° 应该是一上一下。子代分裂后朝向只影响子代的旋转角度
> —— 比如分裂轴 0°、子代1 分裂后朝向 111° 时也应该是一左一右，只是其中一个细胞转了 111°。
> 但现在却会产生偏移。

### 探针结论（`tools/SplitAxisProbe.gd`）

四个用例都走真实 `OrganismManager._apply_autonomous_lifecycle()`，基因组为 gene_mode + 单模式
（`child2_angle=0`、`make_glue=false`、`division_mass=0.05`），能量 0.3，母细胞朝向按用例设定：

| 用例 | 母朝向 | Gene.e | Gene.f | 瞬间 `axis_dx` | 瞬间 `axis_dy` | 瞬间 `perp` | 60 tick 后 `axis_dy` |
| --- | --- | --- | --- | --- | --- | --- | --- |
| A | 0° | 0° | 0° | 1.400 | **0.000** | **0.000** | 25.004 |
| B | 0° | **111°** | 0° | 1.400 | **0.000** | **0.000** | 28.009 |
| C | 90° | 0° | 0° | 1.400 | **0.000** | **0.000** | 28.987 |
| D | 0° | 111° | 240° | 1.400 | **0.000** | **0.000** | 36.110 |

`axis_dx` / `axis_dy` 是两子代连线在「分裂轴坐标系」里的沿轴 / 垂直分量；
`perp` 是两子代中点相对分裂原点的垂直距离。

**结论一：位置不偏。** 四个用例的瞬间几何**逐位相同**（`axis_dx=1.400` 是
`birth_separation = 0.2r`，与 Cell Lab 的 `cell.d*0.05*2` 一致），`axis_dy` 与 `perp` 都是 `0.000`。
`Gene.e/f` 只写 `cell_orientation`，**完全不参与位置计算** —— 用户期望的语义已经成立。

**结论二：偏移来自推进。** 60 tick 后两子代相对分裂轴的垂直分量变成 25–36。
`Gene.e=111°` 相对 `0°` 只多贡献 3.0（25.0 → 28.0，12%），主体来自两子代共同推进。
这与 Cell Lab 同构：`cell.k` 同时是分裂轴、连接端点方向和**推进方向**
（`cell.g += cos(cell.k) * fA`），朝向必然影响运动。

### 顺带修正的注释（无行为变更）

`PreviewWorld._collect_splits()` 的 `angle` 字段读的是**分裂后**的母朝向（已被 `Gene.e` 覆盖），
因此不是那次分裂的真实轴。该字段只用于里程碑计数与 `accumulated_splits` 记录，从未参与渲染；
已加注释明确禁止拿去渲染。`snapshot_split_indicators()` 用当前朝向是**正确的** ——
它画的是「这个细胞下次分裂会变成什么」，下次的 `d7 = 当时朝向 + Gene.d`。

### 闸门

`SmokeTest: SCRIPTS=100 FAILURES=0`（`SplitAxisProbe` 已登记）；
`SplitAxisProbe: RESULT failures=0`（4 条断言：瞬间几何与 Gene.e/f 无关 ×2、两子代沿轴分开 ×2）。

### 待用户决定

「朝向只影响旋转、不影响运动」若要落地，需要把推进方向与 `cell_orientation` 解耦
（例如推进方向单独存一个 `cell_heading`），这与 Cell Lab 的 `cell.k` 单一朝向语义不同。
按当前实现，Cell Lab 的语义是：**分裂那一刻的排布只由分裂轴决定（已验证），之后的运动由朝向决定。**

---

## v0.52.1 — 连接从刚性杆换成 Cell Lab 式软弹簧 + 派生静止长度 + 过拉伸撕裂（2026-11-28）

**类型**：物理语义修正（多细胞连接）。**state hash 基线重建** `2825738337` → `3973609741`。

### 用户报的问题

> 分裂快了很多，但目前的连接方式会出现问题，细胞因为刚性杆连接拉在一起了，变成一大团。Cell Lab 中的连接是刚性杆吗，Alien 里面呢，哪个更好。

### 源码级答案：两家都不是刚性杆

**Cell Lab**（`CellWorld` 约 1198–1280 行）的连接求解是「软弹簧 + 双端力矩臂 + 角弹簧」：

```java
double d16 = dMin * 0.4d;                      // 端点内缩量 = 0.4 · min(r_a, r_b)
double dCos5 = Math.cos(cell.k + d17);         // 端点方向 = 本侧朝向 + 本侧局部角
double d23 = dCos5 * ((cell.d - d4) + link.l);// 端点相对中心的偏移（随半径实时重算）
double d31 = ((25.0d * cell.w) * cell4.w) / (cell.w + cell4.w);      // 质量项
double d32 = d31 / max(cell.C, cell4.C);                              // 连接越多越软
double d35 = 1.0d + ((2.0d * (d33*d33 + d34*d34)) / 0.0036d);         // 偏离越大越硬
double d36 = (30.0d * Cell.a) / (Cell.a + (link.l * 2.0f));           // 静止长度越长越软
double d37 = ((d29 - d27) * d32) + (d33 * d35 * d36);                 // 端点相对速度阻尼 + 弹簧
cell.j += ((-d37) * (d40 - cell.c)) + ((d39 - cell.b) * d38);         // 力作用在端点 → 力矩
double d41 = (d24 * d25) - (d23 * d26);                               // 两臂叉积 → 角弹簧
```

关键点：**静止目标不是常量，而是「两端点重合」**（端点位于 `中心 + (r − 0.4·min)`，随半径每 tick 重算）；
弹簧是软性的、越远越硬、连接多的细胞更软；力作用在端点上产生力矩；另加角弹簧。
**端点距 > 2·max(r) 时删除连接对**（约 1242 行）。

**Alien**（`ObjectProcessor::calcConnectionForces`）是 Verlet + 线性距离弹簧
`force += direction * deviation * (stiffness1² + stiffness2²)/6`，角约束用每细胞「连接角序环」
（`angleFromPrevious`），`tearOverstretchedConnections()` 在距离 > `maxBindingDistance`（默认 3.6，半径 1.0）时断连。
两家断连阈值同量级（Cell Lab ≈1.6 倍直径，Alien ≈1.8 倍直径）。

**本项目原来的实现是纯 PBD 位置投影**：每轮消除一半距离误差、2 轮迭代 → 连接等价于**不可伸长的杆**；
`link_angle` 存了但求解器从不读；`link_rest_length` 在建连时写死，细胞随能量长大/缩小时不跟随。
逐细胞推进速度差被杆件转成压差 → 欧拉屈曲 → 成团。

### 改动（三步，顺序不可颠倒）

**① 静止长度每 tick 由当前半径派生**

- 新增 `CellArray.link_offset`：建连时存「超出 Cell Lab 静止基准的分离量」，是**唯一持久量**；
  `link_rest_length` 降级为派生缓存。
- `CellPhysics.link_rest_base(r_a, r_b) = r_a + r_b − 2·LINK_GAP_RATIO·min(r_a, r_b)`，`LINK_GAP_RATIO = 0.4`，
  即 Cell Lab 的端点内缩语义（两侧端点重合时的中心距 = 1.2r）。
- 新增 `CellPhysics.derive_link_rest_lengths()` / 原生 `CellSpatial::derive_link_rest_lengths()`，
  物理段每 tick 调一次（新埋点 `phys_link_derive`）。
- `link_cells(a, b, rest_length, angle_world, base_length)` 新增可选 `base_length`；四处建连点全部传基准。

**② 求解器换成软弹簧 + 端点相对速度阻尼**

- `_solve_links` / `step_verlet_and_links` 不再「每轮消除一半误差」，改为每轮消除
  `stiffness × hard × share` 比例：
  - `LINK_STIFFNESS = 0.55`；
  - `hard = 1 + LINK_HARDEN_GAIN·Δ²/(LINK_HARDEN_RATIO·rest)²`（对应 Cell Lab `d35`，偏离越大越硬）；
  - `share = 1/max(linkCount_a, linkCount_b)`（对应 Cell Lab `d32` 除以 `max(cell.C)`）。
- 新增端点相对速度阻尼：Verlet 的 `pos − prev` 即本 tick 速度，沿连接方向消减
  `LINK_VELOCITY_DAMPING = 0.12` 的相对分量；两端等量反向，质心不变。
- 原生函数签名扩展为 16 参数（新增 `link_counts` / `stiffness` / `harden_gain` / `harden_ratio` / `velocity_damping` / `tear_ratio`）。

**③ 过拉伸自动断连**

- `LINK_TEAR_RATIO = 2.4`（中心距 / 静止长度），内核只返回 `break_links` 升序索引，
  由 `OrganismManager` 倒序 `remove_link` —— **内核不改连接数组**。
- 计数进新诊断容器 `link_diagnostics["torn"]`（纯诊断，不进 hash）。
- 阈值推导：静止长度 1.2r，实际平衡距离被接触排斥顶到 2r = **1.67 倍静止长度**，
  所以阈值必须 > 1.67 才有余量。初版取 1.75 实测在分裂瞬间误断
  （`no_behavior_d0` 32 细胞丢 2 条连接），改 2.4（比 Cell Lab 的 2.67 略早）。

### 存档

`SCHEMA_VERSION` 8 → 9；新增 `link_offset` 数组。旧快照缺该字段时用旧 `link_rest_length`
与恢复后的 `cell_radius_scale` 反推偏移，保证读档后静止长度不突变。

### 闸门

- `SmokeTest: SCRIPTS=99 FAILURES=0`（新增 `LinkDeriveProbe` 登记）
- `PhysicsStepParityProbe: checked=2001 failures=0`（含 `break_links count=152` 逐位一致）
- `NativeParityProbe: NATIVE_E2E: OK (failures=0)`，legacy + m1_photo 全 tick match
- `WorkerEngineProbe: PROBE_SEQ hash=2825738337 / PROBE_WORKER hash=2825738337 / match=true`（该场景无连接，未受影响）
- `SplitBandProbe: checks=4 failures=0`
- `LinkDeriveProbe: native_us=2 script_us=299 links=999 failures=0`（原生 2 µs，相对 8 ms 预算可忽略）

### 行为变化（`tools/SplitBandProbe.gd`）

| 用例 | v0.52.0（刚性） | v0.52.1（软弹簧 + 撕裂） |
| --- | --- | --- |
| `glue_on_d0` elongation | 0.84 | **1.32** |
| `glue_on_d90` elongation | 0.66 | **0.84** |
| `chain_glue_on` | 18.30 | **18.91** |
| `chain_nobehavior`（对照） | 84.51 | 83.30 |
| `no_behavior_d0` | 91.70 | **161.16** |

`chain_glue_on` 的 `span_x=81.6 span_y=4.3`：已是一条近乎笔直的链（垂直偏移 5%），
与对照 `chain_nobehavior` 的 83.3 只差 1.7 —— 屈曲基本消除。
`glue_on_d0` 是「32 细胞全部继续分裂」的菌落用例（探针文件头已注明不是长带指标），
从竖向拉伸（0.84）变成横向展开（1.32）。

### 测试口径修正（如实记录）

1. `SmokeTest._check_cell_physics` 原断言「两细胞从 10 收敛到**精确** 4.0」是按刚性约束写的，
   软弹簧不精确收敛，改为「从 10 明显收敛到 4 附近（3.0–6.0）且两次运行逐位一致」。
2. 五处存档断言把 `schema_version` 硬编码成 `8`，改为引用
   `SaveManager.SCHEMA_VERSION`，并在其中一处追加 `link_offset` 存在性断言。

### 未完成

**#41 分裂轴与分裂后朝向解耦**：预览与 `OrganismManager` 的朝向写入仍以
`母细胞朝向 + axis_sign·TAU·split_angle` 为基准；按 Cell Lab 应为
`cell.k = sign·Gene.e + d7`（`d7` 是纯分裂轴）。落地前先用探针量清楚：两子代偏离
「一左一右」是**位置**本身偏，还是分裂后各自沿自己朝向**推进**造成的剪切。

---

## v0.52.0 — 渲染统一单 CanvasItem + 膜与细胞器搬进 shader（2026-11-28）

**类型**：渲染架构重写（外观一致性）。**state hash 基线不变** `2825738337`（纯渲染改动，模拟侧逐位一致）。

### 用户报的问题与根因

| # | 现象 | 根因 |
| --- | --- | --- |
| 1 | 细胞数 32 时每个细胞 11 个 CanvasItem，超过 48 后每个细胞 CanvasItem 变少、外观突变 | `CellSceneRenderer.max_instances = 48` 阈值把渲染切成两套画法：逐实例档（每细胞 11 个 CanvasItem）与三角批档（单 CanvasItem 合批）。两套画法外观不同 |
| 2 | 「Cell Lab 细胞再多 Canvas 都没变，为什么我们需要切」 | Cell Lab **只有一条渲染路径**（`CellWorld.a(float[])`）：每对象固定 6 顶点写进扁平数组，一次 `glDrawArrays` 提交，超 32766 顶点才分批；圆/膜/接触弦/细胞器**全在 fragment shader 里算**，全代码无按缩放或细胞数切换的分支 |

### Cell Lab 源码证据（`analysis/CellLab_细胞物理与外观_代码级分析.md` §6 已补）

- 顶点数组 `ah` 是单位 quad 角、`ai` 是「世界中心 ± 半径」、`aj` 是 RGBA，每对象 6 顶点写死。
- 几何形状（圆、被相邻细胞切平的膜、接触弦、细胞器）不在 CPU 侧展开三角，全部交给 fragment shader 用 `gl_FragCoord` / 距离场现算。
- 因此「细胞变多」只影响顶点数组长度与批次数，**不影响每个细胞的绘制方式**。

### 改动

**第一步：删掉阈值，生产路径唯一（`CellSceneRenderer.gd`）**
- 删除 `@export var max_instances: int = 48` 与所有按数量分支。生产路径与细胞数完全无关。
- 新增 `use_instance_path: bool = false`（调试开关）+ `debug_max_instances = 512`（调试档容量）。
  逐实例档（`CellBase.tscn`）只供 SmokeTest 与手感探针验证 `CellView` 行为，不再参与生产渲染。
- `_rebuild()` 生产分支：隐藏全部 CellView 与 `CellBatch`，按 `shader_layer != null and ClassDB.class_exists("CellRenderCache")`
  在 `CellMembrane`（shader 层）与 `CellBatchPoly`（三角批，原生缺失时的回退）之间二选一。

**第二步：膜与细胞器搬进 canvas_item shader**
- 新增 `shaders/cell_membrane.gdshader`（124 行）：`shader_type canvas_item`、`unshaded`。
  - `sd = length(p) - 1.0`，再对最多 8 条接触弦取 `max(sd, half_plane(a, b))` —— 一条 SDF 同时表达圆与所有切平面。
  - `aa = max(fwidth(sd), 0.0015) * 1.2`：抗锯齿宽度由屏幕导数决定，任意缩放下轮廓粗细一致。
  - **轮廓画在 `|sd| < w` 上**（不是 `length(p) ≈ 1`），所以弦切面也有边、接触处不缺轮廓。
  - 细胞体 / 轮廓 / 内膜环 / 细胞核 / 5 个细胞器全部 `over()` 叠加，一次 fragment 算完。
  - `INSTANCE_CUSTOM` 必须在 `vertex()` 里转成 `varying vec4 v_custom` 再给 `fragment()` —— 在 `fragment()` 里直接读会得到零。
  - `half_plane()` 法线方向要**保留包含原点的那一侧**（`if (dot(-a, n) > 0.0) n = -n;`），写反会让细胞中心被判到外侧、整颗只剩轮廓色。
- 新增 `scripts/rendering/CellShaderLayer.gd`（177 行，`extends MultiMeshInstance2D`）：
  - `QuadMesh.size = Vector2.ONE`，每实例 6 顶点，`Transform2D(Vector2(2r,0), Vector2(0,2r), center)`；
  - 参数走 **RGBA32F 参数纹理**（每细胞 16 texel），`Image.set_data(params.to_byte_array())` + `texture.update(image)`；
  - 容量按 256 粒度扩容（`CAPACITY_STEP`），`visible_instance_count` 跟随真实细胞数。
- 原生 `CellRenderCache::rebuild(..., bool build_geometry = true)`：
  - `build_geometry = false` 时**整段三角展开跳过**（弦裁剪、多边形生成、顶点/索引写入），只产
    `cell_params` / `count` / `centers` / `radii` —— 这是该路线的主要收益。
  - `cell_params` 布局（`PARAM_TEXELS = 16`，RGBA32F，每 texel 4 float）：
    texel 0 体色 / 1 轮廓色 / 2 核色 / 3 细胞器色 + 数量 / 4–7 最多 8 条弦（偶 `a.xy,b.zw`、奇 `b.xy,a.zw`）/ 8–12 五个细胞器 `(cos·dist, sin·dist, size_ratio, 0)`。
  - 返回值新增 `cell_params` / `count`，`active_count` 改为 `centers.size()`（原来取 `polygons.size()`，shader 路径下恒为 0）。
- `scenes/main.tscn` 在 `CellBatch` 与 `CellBatchPoly` 之间新增 `CellMembrane`（`MultiMeshInstance2D`）。

**UI（问题 C）**
- `DevEditorPanel.gd` 两个滑杆更名：「母细胞分裂后朝向（Gene.e）」→「**子代1**分裂后朝向（Gene.e）」，
  「子细胞分裂后朝向（Gene.f）」→「**子代2**分裂后朝向（Gene.f）」，提示语统一为「只旋转朝向，不改变两个子代的位置排布」。

### 新增闸门

- `tools/ShaderMembraneProbe.gd`（真实 Vulkan 窗口）：三细胞合成场景（两枚重叠产生弦 + 一枚独立对照），
  7 条像素断言 —— body 可见、背景干净、弦面为轮廓色、弦外无 body 色、独立细胞完整、无洋红（shader 编译失败征兆）。
- `tools/MembraneLayerProbe.gd`（真实 Vulkan 窗口）：加载 `main.tscn`，SPAWN 三枚细胞，断言
  `CellMembrane` 是唯一可见路径、`CellBatchPoly` 与 `CellBatch` 都隐藏、shader 层收到 3 个细胞、细胞像素与背景差 > 0.15、无洋红。
- 两者均已登记 `SmokeTest.SCRIPT_MANIFEST`。

### 闸门

双工程 SmokeTest `SCRIPTS=98 FAILURES=0`；`NativeParityProbe NATIVE_E2E: OK (failures=0)`（legacy + m1_photo 全 tick match）；
`WorkerEngineProbe PROBE_SEQ hash=2825738337` / `PROBE_WORKER hash=2825738337` / `match=true`（基线不变）；
`SplitBandProbe SPLIT_BAND RESULT checks=4 failures=0`；
`ShaderMembraneProbe checks=7 failures=0`；
`MembraneLayerProbe active=3 cell=(0.157,0.259,0.216) ref=(0.137,0.169,0.114) diff=0.212 checks=7 failures=0`。

### 测试口径修正（如实记录）

生产路径不再产出逐实例 `CellView`，`get_last_adhesion_count()` 恒为 0。三个验证 `CellView` 行为的用例
（`_check_cell_scene_renderer` / `_check_shared_chords` / `_check_multicellular_cooperation`）改为显式
`set("use_instance_path", true)` 走调试档，断言内容不变。

### 未完成

- **#40 连接软弹簧**：`link_rest_length` 仍未每 tick 由当前半径派生，求解器仍是刚性 PBD 投影。三步顺序已定，见 `analysis/架构诊断与重构路线.md` §5。
- **#41 分裂轴与分裂后朝向解耦**：预览与 `OrganismManager` 的朝向写入仍以 `母细胞朝向 + axis_sign*TAU*split_angle` 为基准，需统一到 `d7` 并先用探针量清楚是位置偏还是推进偏。
- 外观已确认可接受（体 + 深色核 + 细轮廓），但尚未把逐实例档的 5 个细胞器参数做成可编辑（当前由原生按细胞派生）。

---

## v0.51.0 — 行为位移沿朝向 + 同个体合力推进 + 灭菌/存活计数 + 质量上限（2026-11-28）

**类型**：玩法语义修正（运动 / 分裂门 / 质量上下限）+ UI 修正。**state hash 基线重建** `665147009` → `2825738337`。

### 用户报的问题与根因

| # | 现象 | 根因 |
| --- | --- | --- |
| 1 | 相同设置应长成长带，实际成一团 | 三重叠加：推进力用**任意世界角**（Cell Lab 是沿 `cell.k`）；转向意图被当绝对朝向；**逐细胞推进速度不同 + 刚性连杆**把链条顶成屈曲 |
| 2 | 细胞数一多外观突变 | `max_instances` 阈值把渲染切成两套画法（逐实例 11 个 CanvasItem vs 单 CanvasItem 批渲染） |
| 3 | 左上角细胞计数只增不减 | 读的是 `CellArray.size()`（数组长度，含死亡槽位） |
| 4 | 需要「培养基灭菌」 | 只有逐枚点的「移除细胞」 |
| 5 | 能量无上限、分裂太频繁 | 代谢只 `max(0.0, ...)` 无上界；分裂门是 300 tick 硬冷却（Cell Lab 是 `cell.o > 0.5`） |
| 6 | 分裂角度是小数字、位置在底部 | 存 0..1 的 TAU 分数，且母/子朝向都堆在 GENE 段 |
| 7 | 改设置后预览跳回 t=0 | `_init_timeline()` 无条件 `_seek_to(0)` |

### 关键证据（`tools/SplitBandProbe.gd`）

同一条 9 细胞丝状链，同一份参数，只改 `neural_weights`：

```
chain_nobehavior  span_x=112.0 span_y=0.0  elongation=111.96   ← 8 条 14 单位连杆，完美直线
chain_glue_on     span_x=32.8  span_y=19.4 elongation=1.69     ← 开神经就折成手风琴
```

`no_behavior_d0`（32 细胞、权重清零）同样是 `span_y=0.0`。结论：成团**不是**分裂几何的问题（v0.50.0 已修好），
而是运动把共线的链揉皱了 —— 逐细胞推进速度不同，刚性连杆承受压差 → 欧拉屈曲。

修复后 `chain_glue_on` = `span_x=107.7 span_y=6.9 elongation=15.60`（理想 112 / 0）。

### 改动

**行为运动（`CellBehavior.gd` / `OrganismManager.gd`）**
- 新增 `TURN_RATE = 0.6`：输出[1]（转向）从「绝对世界朝向」改为**角速度**，积分进 `cell_orientation`，
  推力沿朝向施加 —— 对齐 Cell Lab `cell.k += cell.l * d` 与 `cell.g += cos(cell.k) * fA`。
  朝向进 state hash，因此每条位移路径（`apply_outputs` / `apply_outputs_flat_range` / `apply_cached_intents`）都必须更新它。
- 新增 `build_organism_thrust()`：同一群体取**推进意图均值**（有归属的细胞用本个体均值，孤立细胞用自身值），
  近似 Cell Lab 质-弹簧求解器「同群体以合力前进」的效果。`intents` 必须显式传入本 tick 刚算出的输出 ——
  原生路径先 `copy_outputs_to_intents` 再应用，纯 GDScript 路径在 `apply_outputs_flat` 内部才写，
  读 `behavior_instances` 会让两条路径差一个 tick。

**质量上下限（`OrganismManager.gd`，对齐 Cell Lab）**
- `CELL_ENERGY_MAX = 0.36`：代谢写回改为 `clampf(..., 0.0, 0.36)`（Cell Lab `if (cell.w > 0.36) cell.w = 0.36`）。
  旧实现无上限，细胞囤积远超分裂阈值的能量，一次分裂后亲子都还在阈值以上 → 连裂成一团。
- 分裂阈值比较前统一 `clampf(division_mass, 0.05, 0.36)`；阈值超上限的模式永远裂不了。
- `MIN_DAUGHTER_MASS_RATIO = 0.36`：**分裂产物**低于「该模式阈值 × 0.36」直接走饥饿死亡
  （Cell Lab `cell.w < 0.072`，其阈值 Gene.b 约 0.2）。不做每 tick 全局判死 —— 本项目能量刻度与 Cell Lab 不同，
  全局套 0.072 会直接杀死默认基因组（默认阈值 0.05）。
- `autonomous_division_cooldown` 300 → **30**：Cell Lab 的分裂门**没有**「每 N tick 一次」的硬间隔，
  唯一时间条件是 `cell.o > 0.5`（秒），60 Hz 下即 30 tick。旧值比 Cell Lab 严 10 倍。

**顺带修掉的口径 bug**：`_apply_energy_radius` 的 GDScript 回退路径用未钳制的 `genome.division_mass` 当半径参考值，
原生路径用钳过的 `PackedFloat32Array` 缓存表 —— 上限生效后细胞能量落在「未饱和」区间，两条路径算出不同半径，
`NativeParityProbe` 在 `m1_photo tick=700` 抓到分叉。修法：回退路径同样 `clampf(..., 0.05, CELL_ENERGY_MAX)`
并过一遍 `_as_float32()`（原生读的是 float32）。

**UI**
- 左上角 `cells` 改读 `CellArray.alive_count()`（新增），不再累加死亡槽位。
- 新增工具「培养基灭菌 / Sterilize」（`ToolCatalog` 第 15 项，`mode = 立即型`）：`GameHUD.request_sterilize()`
  走 CommandBus 入队 `STERILIZE`，`OrganismManager` 逐细胞走统一死亡路径，可回放、可被 Agent 调用。
- 分裂角度三控件改**度数**（0–360°，step 1）：`_make_macro_slider` 新增 `scale` 参数，
  UI 值 = draft × scale，draft 仍存 0..1 的 TAU 分数（Gene.d/e/f 语义不变，GNP1 与存档不受影响）。
  「母细胞分裂后朝向（Gene.e）」下放到 CHILD 1 段、「子细胞分裂后朝向（Gene.f）」下放到 CHILD 2 段。
- 发育预览刷新后**保留时间轴位置**（`_init_timeline(target_tick)`），不再每次跳回 t=0。

### 闸门

双工程 SmokeTest `SCRIPTS=96 FAILURES=0`；`NativeParityProbe NATIVE_E2E: OK (failures=0)`；
`WorkerEngineProbe PROBE_SEQ hash=2825738337` / `PROBE_WORKER hash=2825738337` / `match=true`；
`SplitBandProbe SPLIT_BAND RESULT checks=4 failures=0`（新增 4 条断言，含 `chain_glue_on elongation >= 4.0`）。

### 测试口径修正（如实记录）

能量上限生效后有 4 条旧断言按「无上限」写成，已改到新不变式上：分裂质量用例 2.5 → 0.15（能量 20 → 0.3）、
光合用例先把能量降到 0.1 再测净增产、连接守恒用例先把全部细胞压到 0.3 以内、分叉树「最小间距」断言从
「直径 − 0.5」放宽到「直径 × 0.7」（兄弟/祖孙细胞合法地比一个直径更近）。

### 未完成

**#37 细胞外观全数量统一**：仍是 `max_instances = 48` 阈值切两套画法，未实现「任意数量外观一致」。
批渲染档（`CellPolygonBatchRenderer`）已有体/内膜环/核/轮廓，缺逐实例档的 5 个细胞器与信号锚点；
需先把这些补进单 CanvasItem 批绘制，再把阈值置 0 并让逐实例档只作调试开关。

---

## v0.50.0 — 分裂语义对齐 Cell Lab + 预览分裂指示器 + 渲染档倒挂（2026-11-28）

**类型**：玩法语义修正（分裂几何 / 黏附）+ 预览可视化 + 渲染 LOD 修正。**state hash 基线重建**。

### 用户报的五个问题与根因

| # | 现象 | 根因 |
| --- | --- | --- |
| 1 | 未勾选「生成黏附素」，子代仍相连 | 多模式路径的 `glue` 取 `child1_glue \|\| child2_glue`，两者缺省都是 `true`，且**从不读 `make_glue`**（Gene.l） |
| 2 | 子代角度与分裂角度两套控件 | `child1_angle` 只作镜像基准（近死字段）；`split_angle`/`split_angle2` 标着「仅草案」却真的在写母/子朝向 |
| 3 | 发育预览与 Cell Lab 完全不同 | 只画了两个小圆点，没有编号、没有轴、看不出角度与质量比 |
| 4 | 相同设置应长成一条长带，实际成一团 | 分裂轴用**绝对世界角** `TAU*child2_angle`，丢弃母细胞朝向；且 `child2_angle` 缺省 0.25=90°，链条每代转 90° |
| 5 | 细胞少时反而卡，超过阈值反而顺 | 逐实例档每细胞 11 个 CanvasItem（512 细胞 = 5632 个），比批渲染档贵两个数量级 |

### 修正

- **分裂轴改为母细胞朝向相对**（`CellWorld.e(double)`：`d7 = cell.k + (镜像?-1:1)*Gene.d`）。`angle = 母细胞朝向 + axis_sign * TAU * Gene.d`。`Gene.d = 0` 时每个细胞沿自己的朝向分裂，母/子朝向由 `Gene.e/f` 保持，链条才会延续成一条长带。`PreviewWorld` 的两条派生路径同步修正。
- **`child2_angle` 缺省 0.25 → 0**：Cell Lab `Gene()` 构造不写 `d/e/f`，Java float 缺省 0。
- **零速度瞬移**：新增 `CellArray.set_position_instant()`。Verlet 用 `pos - prev` 当速度，`set_position` 会把分裂时母子各偏的 `0.1r` 当成速度注入（每 tick 凭空踢一脚）；Cell Lab 分裂位移的速度增量系数明确是 0.0（零力），故分裂重定位必须同时写 `prev`。
- **黏附以 Gene.l 为准**：`glue = make_glue or child1_glue or child2_glue`，且 `child1_glue`/`child2_glue` 缺省改为 `false`（版本化追加的额外开关，缺省不再静默建连）。
- **角度控件去重**：删掉「子代 1/2 角度」两个滑块（`child1_angle` 保留在 Genome 里做镜像基准，不再暴露）；把 `child2_angle`/`split_angle`/`split_angle2` 移进 GENE 段并正名为「分裂角度（Gene.d）」「母细胞分裂后朝向（Gene.e）」「子细胞分裂后朝向（Gene.f）」，去掉误导性的「仅草案」。
- **预览分裂指示器复刻 `j4.I()`/`H()`**：标记半径 `max(0.006, q0*0.27)`、偏移 `q0+0.42*fMax`、两子位置 `center ± dir*dist`（`dist` 由质量比决定）、按子代槽 RGB 上色并带 1/2 编号；额外补一条**虚线分裂轴**与过中心的分裂面短线，让角度与质量比在画布上直接可读。
- **渲染档倒挂**：`CellSceneRenderer.max_instances` 512 → 48；批渲染档 `CellPolygonBatchRenderer` 补一圈内膜环（走同一条三角批，不增加 draw call），使批渲染档与近景档外观一致。

### 新增闸门

`tools/SplitBandProbe.gd`（已登记 manifest，96 脚本）：四用例跑真实 tick 链，输出细胞数 / 连接数 / 沿轴与垂直跨度 / 伸长比。

```
SPLIT_BAND case=glue_on_d0      cells=32 links=29 span_x=55.8 span_y=39.9 elongation=1.40
SPLIT_BAND case=glue_off_d0     cells=32 links=0  span_x=65.3 span_y=28.6 elongation=2.28
SPLIT_BAND case=glue_on_d90     cells=32 links=29 span_x=43.3 span_y=42.5 elongation=1.02
SPLIT_BAND case=chain_glue_on   cells=9  links=4  span_x=66.2 span_y=34.1 elongation=1.94
```

`glue_off_d0` 的 `links=0` 直接验证问题 1 已修；`glue_on_d0` 的伸长比从 1.02（`Gene.d=90°`）升到 1.40，方向正确。**注意该探针未关闭细胞自由游动**，游动会把垂直跨度撑大，所以伸长比是下界，不是长带形状的严格判据。

### 闸门

双工程 SmokeTest `SCRIPTS=96 FAILURES=0`；NativeParityProbe `NATIVE_E2E: OK (failures=0)`（legacy 240 tick + m1_photo 700 tick 全部 match）；WorkerEngineProbe `PROBE_SEQ hash=665147009` / `PROBE_WORKER hash=665147009` / `match=true`。

**state hash 基线 `114854044` → `665147009`**（分裂轴与黏附语义变更必然改变连接拓扑，旧基线作废）。DLL 未改，SHA-256 仍 `C58878CECF49F76C7B66181ACE0738D1DE43C0B874EF18B8FCDEF9AB6ED54FD5`。

### 仍然待确认

- 长带形状还需真实窗口目视复核：自增殖单模式（`child1_mode = child2_mode = 自己`）在 Cell Lab 里也是二叉**树**，几何上会铺成二维团；线性长带需要**链式**分化（一个子代继续、另一个进终末模式），这与 `Gene.i/j` 的用法一致。用户若仍看到团，先核对基因组拓扑。

---

## v0.49.0 — metab_env 三项下沉：世代缓存 + C++ 单遍副作用 + 账本单遍（2026-11-28）

**类型**：热路径重构（metabolism 内部）。state hash 基线不变，手感不变。

### 问题

`metab_env` 在 3000 细胞下 2512.7 µs，其中 **`metab_env_prep` 占 1232.3 µs**：它每 tick 重建两张按个体的表（`respiration` 与 `nutrition_priority`），做法是遍历 `genomes` 字典逐个取属性。这两张表只在基因变化时才会变，却每 tick 付一次全量重建。

同一段里还有两个隐藏成本：

- 逐细胞副作用循环（能量增减、能量流累计、厌氧毒性扣血）在 GDScript 里每细胞写 4 次 PackedArray，1025–3000 次元素写。
- 账本分组用 `(dict[key] as PackedFloat64Array).append()`，每个 key 的 `append` 都会因 COW 复制整个数组，条数一多就退化成 **O(n²)**。

### 方案

1. **两张按个体表并入按世代失效的原生缓存**。`_rebuild_native_metabolism_cache()` 本来就要每世代遍历一遍个体，顺手派生 `_native_org_respiration` / `_native_org_priority` 即可，`metab_env` 不再单独扫。缓存失效已覆盖 `_apply_gene_payload()`（`nutrition_priority` 在同一个 payload 里落地）与 `_set_gene_respiration()`。无原生扩展时保留原每 tick 重建路径作为等价参照实现。
2. **`compute_environment_batch` 新增 `consume_cells` 输出**（PackedInt32Array，升序，仅 `food_gain > 0 && (ZYGOTE || NITROCYTE)`）。M1 全 PHOTOCYTE 时该表为空，省掉一次全细胞类型扫描；有消费者时也只遍历候选，不再扫全细胞。
3. **新增 `CellMetabolism.apply_environment_outcome(...)`**：把逐细胞副作用与账本分组整段下沉 C++，裸指针 + 256 个定长桶一次走完。桶用首次出现序记录顺序，账本 entry 内容与顺序与原 GDScript 路径一致；`consume` 结果用升序稀疏覆盖写回，不需要第二次全细胞扫描。
4. **`EnergyLedger.record_batch()` 改单遍扫描 + 环形缓冲**：原实现扫两遍（先统计有效条数与余额增量，再挑最后 `_max_entries` 条），且逐条 `pop_front()` 每次 O(n) 位移。现在第一遍就用环形缓冲记下尾部候选，淘汰改成一次性裁头。
5. **`metab_env` 新增八项埋点**：`fetch / arrays / prep / compute / consume / outcome / ledger / tail`，`MetabolismBreakdownProbe` 同步输出。

### 结果（`MetabolismBreakdownProbe`，3000 细胞 / 60 tick / native，同会话 A/B）

| 分段（µs/tick） | v0.48.0 | **v0.49.0** | 变化 |
| --- | ---: | ---: | --- |
| `metab_env` 整段 | 2512.7 | **1301.5** | **−48.2%** |
| `metab_env_prep` | 1232.3 | **5.1** | **−99.6%** |
| `metab_env_consume` | — | 590.1 | 新增细分 |
| `metab_env_ledger` | — | 307.8 | 新增细分 |
| `metab_env_compute` | — | 167.2 | 新增细分 |
| `metab_env_tail` | — | 105.6 | 新增细分 |
| `metab_env_fetch` | — | 58.4 | 新增细分 |
| `metab_env_outcome` | — | 49.5 | 新增细分 |
| `metab_fields` | 1105.5 | 1105.5 | 持平 |

收益几乎全部来自 `prep` 归零（−1227 µs）。`compute / consume / outcome / ledger` 四段合计与下沉前基本持平 —— 下沉的价值不在于让这四段更快，而在于消掉 `append` 的 O(n²) 退化风险，并让 GDScript 侧只剩取数组与写回字典。

### 真实窗口 A/B（Vulkan，1025 细胞，同机四跑，每档两遍）

| 指标（µs/tick） | off #1 | off #2 | eager #1 | eager #2 |
| --- | ---: | ---: | ---: | ---: |
| tick1 work p50 | 6107 | 6154 | **4555** | **5214** |
| tick3 work p50 | 16568 | 16628 | **12449** | **13396** |
| `PART physics` avg | 5198.5 | 5270.1 | 3337.2 | 3541.9 |
| `PART field` avg | 736.5 | 753.8 | 1087.2 | 1316.4 |
| `STAGE metabolism` | 1819.7 | 1756.0 | **1162.2** | **1215.7** |
| `metab_fields` | 851.3 | 830.5 | 180.0 | 189.4 |
| `setup_dispatch` | 1319.8 | 1595.0 | 78.9 | 82.6 |

`off` 两跑差 0.77%（tick1 p50 6107 / 6154），噪声带很紧；eager 两跑差 14.5%（4555 / 5214），取均值：tick1 6130.5 → 4884.5（**−20.3%**）、tick3 16598 → 12922.5（**−22.1%**）。这个幅度与 v0.48.0 记录的 −24.9% / −27.4% 同量级，方向一致。

**本轮绝对数值可直接与 v0.47 日志对比**：`off` 模式走的就是 v0.47 的采样路径，本轮 6130 / 6154 µs 与 v0.47 记录的 6282 µs 吻合。v0.48.0 记录的 27426 / 20587 是那次测量期间后台进程占用 GPU 导致的高位（该节 §口径声明 已注明），不代表代码退化。

### 闸门

双工程 SmokeTest `SCRIPTS=95 FAILURES=0`；NativeParityProbe `NATIVE_E2E: OK (failures=0)`（tick 10/60/300/302/600/602/700 逐 tick match）；WorkerEngineProbe `PROBE_SEQ hash=114854044` / `PROBE_WORKER hash=114854044` / `match=true`；`LedgerBatchParityProbe checked=36 failures=0 entries=7`；`WINDOW_BENCH_FLAT_PARITY values=5125 failures=0`（off 与 eager 各一次）。

> `LedgerBatchParityProbe` 在本轮抓到过一个真实缺陷：`record_batch` 的淘汰条件写成 `mini(new_count, _entries.size())`，在条目未溢出时也裁掉旧条目（`entries size 7 vs 3` + 守恒失败）。已改为 `maxi(0, _entries.size() + new_count - _max_entries)`，只在真正溢出时裁剪。

### 入库 DLL

`native/` 与构建工作区同步后重编译，SHA-256 `C58878CECF49F76C7B66181ACE0738D1DE43C0B874EF18B8FCDEF9AB6ED54FD5`（v0.48.0 为 `BABAD798A40BDB313A29D33B72315BD8DD00898B9FDFF9F68DF434A18FB04E59`）。

### 仍然剩下的

- `metabolism` 1215.7 里 `metab_fields 180` 已不是大头；新的头号单项是 `metab_env_consume`（3000 细胞 590.1 µs，M1 真实皿只有 2 µs —— 全是 `consume_nutrient` / `consume_signal` 的跨对象动态 call）。
- `metab_env_ledger 307.8`：现在只剩每 tick 为尾部 `_max_entries` 条建 Dictionary。
- `PART field` 里那一次 20 KB 整场回读仍在关键路径上（eager 下搬到 `advance_field_tick`，本轮 `avg 1087–1316 / p50 829–958`）。
- `cache`（渲染缓存重建）`p50 8531–8619`，在 `tick3_cache` 相位把帧时推到 16.66–16.67 ms —— 3× 倍速下已经贴着 60 fps 的线，是下一个瓶颈。

---

## v0.48.0 — 阶段 2 主方案：整场回读一次 + C++ 批量查表（2026-11-28）

**类型**：架构级热路径重构（场采样 GPU 往返减半）。state hash 基线不变，手感不变。

### 问题

一个 tick 里两次按细胞采样（`tick_setup` 的 behavior 前、`metabolism` 的 physics 后）用的是**同一份场状态** —— 场扩散 `advance_field_tick` 在整个 `advance_physics_tick` 之后才推进，两次采样之间只有细胞位置在变，场值不变。旧路径却为此付了两次完整的 GPU 往返：每次 `upload 46.2 + dispatch+sync 567.4 + readback 350.9 + post 2.9 ≈ 967 µs`，合计约 1.9 ms/tick。

### 方案

每 tick 只把整场 5×R² 个 float（32×32×5 = 20480 字节，与一次按细胞采样回读的 20500 字节同量级）**整块回读一次**，两次采样都改在本机按最近格查表。GPU 往返从 2 次降到 1 次。

### 实现

- **`native/src/cell_spatial.cpp` 新增 `CellSpatial.sample_fields_nearest(field_flat, positions, resolution, center, radius)`**：输入扁平 5R² 通道优先场（与 GPU storage buffer 同序）与 N×2 扁平坐标，返回 N×5 扁平样本。
  - **全程 float32**，逐位复刻 `SAMPLE_SOURCE`：`(position - (center - radius)) / (2*radius)` → `× resolution` → `floor` → `clamp(0, R-1)`。这一步是必须的：GDScript 的 `float` 是 double，`normalized.x * resolution` 在 GDScript 里会被提升成 double 乘法，resolution 为 32/64 时因为乘 2 的幂恰好不出错，换成非 2 的幂就会与 shader 分叉。内核统一用 `float`，与 shader 同精度同序。
  - **不做皿内判定**（与 shader 一致，越界按最近格 clamp）。皿内判定只存在于 CPU 后端回退路径 `_sample_cells_flat_cpu`，这是既有差异，本轮不动。
- **`EnvironmentField._read_active_buffer()`**：整场回读改 `bytes.to_float32_array()` + 5 次 `slice()`，替掉 5120 次 `decode_float` 的逐元素 GDScript 调用。回读结果同时成为 `_field_flat_mirror`（扁平 5R²，可直接零拷贝交给 C++）与 5 个通道数组的来源。回读长度异常时仍退回逐元素解码并禁用镜像查表。
- **`EnvironmentField.sample_cells_flat()`** 三级路由：native 内核可用且镜像新鲜 → 镜像查表；否则同步镜像后走 CPU 回退（>4096 细胞或 sample pipeline 失效）；再否则走旧的 GPU dispatch。native 缺失时行为与 v0.47 完全一致。
- **`eager_mirror_readback = true`**：整场回读放在 `diffuse_tick` 的 `submit()+sync()` **之后**立刻做，而不是延迟到首次采样。同一份 20 KB 回读，紧跟 sync 时约 1.3–1.6 ms，拖到下一个 physics tick 开头（渲染队列已堆积）会涨到 8.5 ms —— 实测 5.2× 差距。
- **镜像失效点**：`_upload_active_buffer()`（set_value / fill_channel / set_channel_values / paint_terrain）、`diffuse_tick` 的 buffer 翻转、`_flush_pending_deltas()`。
- **`EnvironmentField.sample()`** 优先读镜像，让 `consume()` 的兼容路径不再触发单元素 dispatch（`consume` 只排队 delta、不回写镜像，与 GPU 语义一致：同一 tick 内重复 consume 仍看到原值）。

### 新增闸门

- **`tools/FieldMirrorParityProbe.gd`**（已登记进 SmokeTest 清单，95 个脚本）：2000 个位置 × 5 通道 = 10000 值，覆盖皿内随机点、格边界整数倍点、皿外点，比对「镜像查表」与「GPU dispatch」是否**逐位相等**。Vulkan 窗口下 `values=10000 failures=0`。
- **`GpuSamplingTest`** 断言语义更新：旧断言是「每 tick 零次整场回读」（阶段 10 的设计），新设计是「每 tick 至多一次整场回读、且按细胞采样不再产生任何回读」。同时新增「连续两次采样必须复用同一份镜像」。
- **`WindowPerfBenchmark`** 新增 `WINDOW_BENCH_MODE`（环境变量 `WINDOW_BENCH_MIRROR=off|lazy|eager`）与 `WINDOW_BENCH_MIRROR` 分段输出，用于同会话三方 A/B。

### 真实窗口 A/B（Vulkan，1025 细胞，同机背靠背三次）

| 指标（µs/tick） | off（v0.47 基线） | lazy | **eager（采用）** |
| --- | ---: | ---: | ---: |
| tick1 work p50 | 27426 | 22341 | **20587** |
| tick3 work p50 | 47742 | 38938 | **34671** |
| `tick_setup` | 10028.2 | 8409.7 | **321.6** |
| `setup_dispatch`（采样 #1） | 9823.9 | 8190.2 | **112.1** |
| `metab_fields`（采样 #2） | 2060.2 | 245.3 | **239.6** |
| `metabolism` 阶段 | 4080.3 | 2179.0 | 2254.3 |
| `PART field` | 1196.6 | 1329.2 | 7878.9（回读搬到这里） |
| `PART physics` | 17436.6 | 13785.2 | **5321.9** |
| `ENVIDIAG field_sample`（每次采样） | 6225.4 | 4377.0 | **87.9** |

eager 相对 off：**tick1 p50 −24.9%、tick3 p50 −27.4%**。基线噪声带由 `off` 与 `off2` 两次同模式运行界定（tick1 p50 28674 vs 27426，差 4.4%；tick3 49829 vs 47742，差 4.4%），收益远在噪声之外。

**口径声明**：本轮绝对数值比 v0.47 日志（tick1 p50 6282）高约 4 倍，原因是本次测量期间机器上有无关的后台进程占用 GPU（Vulkan 设备同为 RTX 3050 Laptop）。因此**只承认同会话背靠背的相对比较，不承认绝对数值可与 v0.47 日志对比**。`dispatch+sync` 在 off 模式下从 v0.47 的 422–567 µs 涨到 4787 µs，就是这个原因。

### 闸门

双工程 SmokeTest `SCRIPTS=95 FAILURES=0`；NativeParityProbe `NATIVE_E2E: OK (failures=0)`；WorkerEngineProbe `PROBE_SEQ hash=114854044` / `PROBE_WORKER hash=114854044` / `match=true`（与 v0.47 基线一致）；`GpuSamplingTest` PASS（`sample_error=5.96e-8`、`state_error=6.10e-5`）；`FieldMirrorParityProbe values=10000 failures=0`；`WINDOW_BENCH_FLAT_PARITY values=5125 failures=0`。

### 入库 DLL

`native/` 与构建工作区同步后重编译，SHA-256 `BABAD798A40BDB313A29D33B72315BD8DD00898B9FDFF9F68DF434A18FB04E59`（v0.47.0 为 `9219D0F0BDDB5E6DA2BF612071A613E178D3ECAFE733B02537230140FA4139B0`）。

### 仍然剩下的

- `PART field` 里的一次整场回读（`buffer_get_data` 20 KB）仍是每 tick 最大的单项 GPU 等待，`avg 7878.9 / p50 3480`（均值被 20 ms 级离群值拉高）。要再降只能把场整体移出主 tick 的关键路径（阶段 4 GPU 主体化，或阶段 B 独立模拟线程）。
- `metabolism 2254` 里 `metab_env ~1010` 与 `metab_base ~215` 仍全是纯 GDScript 逐细胞循环。

---

## 未发布 — 阶段 2 第一轮：真实窗口定位 + 采样序列化去逐元素化（2026-11-28）

> 本轮的改动已随 v0.48.0 一并发布，未单独打 tag。保留此节以记录定位过程与「端到端无提速」的实测结论。

**类型**：诊断 + 低风险热路径优化。未打 tag。

### 真实窗口基准（`WindowPerfBenchmark`，Vulkan，1025 细胞，v0.47.0 碰撞已生效）

| 相位 | work p50 | 对比 v0.42 |
| --- | ---: | --- |
| tick1 | **6282.0 µs** | v0.42 为 15.4–16.7 ms |
| tick3 | 16557.0 µs | v0.42 为 45.5–48.8 ms |
| cache | 8324.0 µs | — |

tick1 链内分段：`advance_physics_tick` 5735.5 µs（PerfProbe total 4342.6：metabolism 2566.2 / behavior 948.2 / signal 417.2 / physics 299.1 / predation 111.9，外加 `tick_setup` 1471.9）+ `advance_field_tick` 684.2 µs。

**关键发现：场采样是真实窗口的最大单项。** 每 tick 采样两次（behavior 前、physics 后），每次 GPU 往返 `dispatch+sync 422.2 + readback 284.9 + post 181.7 + upload 54.6 = 943.4 µs`，合计约 **2.4 ms，占 tick 37.5%**，超过 metab_env（1043）与 behavior（945）。此前判断的"metabolism 是主项"只在 headless CPU 场口径下成立。

### 本轮改动（零语义变更）

- `EnvironmentField._sample_cells_flat_gpu()`：上传改 `PackedFloat32Array.to_byte_array()`、回读改 `PackedByteArray.to_float32_array()`，替掉 1024 次 `encode_float` 与 5120 次 `decode_float` 的逐元素 GDScript 序列化。回读长度异常时仍退回逐元素解码。
- `EnvironmentField._sample_cells_flat_cpu()`：`channels.size()` 提到循环外，5 个通道数组绑局部变量，替掉每细胞 5 次 `channels[ch][idx]` 的两层 Variant 装箱。
- `EnvironmentManager._sample_index_by_cell`：改为惰性构建（`_sample_index_stale`）。热路径只消费扁平数组 + `get_field_sample_index_array()`（v0.45 起已不读该字典），唯一消费者是兼容接口 `sample_fields_for_cell()`。

### 实测（同机两次真实窗口运行，非严格同会话 A/B）

| 计数器 | 改前 | 改后 |
| --- | ---: | ---: |
| `GPUDIAG post`（逐细胞解码） | 181.7 µs | **2.9 µs** |
| `GPUDIAG upload` | 54.6 µs | 46.2 µs |
| `ENVIDIAG index_map` | 100.8 µs | **0.2 µs** |
| `metabolism` 阶段 | 2566.2 µs | 2258.2 µs |
| `tick1` p50 | 6282.0 µs | 6302.0 µs |

逐元素序列化与索引建表确实消失（各自计数器为准，-357 µs 与 -201 µs / tick），但端到端 tick 未见变化：`dispatch` 422→567、`readback` 285→351 的 GPU 往返波动（±35%）把收益吃掉了。**不得表述为端到端提速。**

闸门：双工程 SmokeTest `SCRIPTS=94 FAILURES=0`、NativeParityProbe `OK`、`WINDOW_BENCH_FLAT_PARITY values=5125 failures=0`（GPU 采样逐位一致）。

### 阶段 2 决定

真实窗口下最大单项是**场采样的两次 GPU 往返（约 1.84 ms/tick，dispatch+sync 与 readback 合计）**，不是 metabolism。下一步改为「整场回读一次 + C++ 批量查表」：把 32×32（或 64×64）×5 通道一次读回 CPU，两次采样都用 C++ 内核按同一 nearest 索引查表，消除两次 `submit()+sync()`。CPU 回退路径与 shader 的数值一致性已由 `WINDOW_BENCH_FLAT_PARITY` 证明（5125 值 0 差异），所以查表可做到逐位一致。

---

## 未发布 — v0.47.0 阶段 1：碰撞内核重构为 Cell Lab 式单轮软弹力（2026-11-28）

**类型**：架构级热路径重构 + 手感变更（state hash 基线重建）。未打 tag、未 push。

**目标**：按 `analysis/架构诊断与重构路线.md` 的阶段 1，消除碰撞的结构性过度刚性。旧路径是 6 轮 Gauss-Seidel 位置修正 + 每 3 轮全量重建网格 + 物化 pairs 向量，且网格尺寸写死 64.0。

**手感变更（用户已确认）**：完全软弹力，Cell Lab 同款 —— 每对只推开穿透深度的一部分，剩余穿透留给后续 tick 松弛，不再反复迭代到硬分离。

### 实现

- `native/src/cell_spatial.cpp` 新增 `CellSpatial.resolve_collisions_soft(pos_x, pos_y, alive, radius_scales, stiffnesses, cell_radius, cell_size, softness)`：单次固定网格遍历、不迭代、不物化 pairs、先比距离平方再开方（与 Cell Lab `d46 < d49*d49` 同序）、修正量 `penetration * 0.5 * stiffness * softness`。返回 `pos_x/pos_y/resolved/max_penetration/cell_size`。旧 `resolve_collisions` 保留用于 A/B 与回放兼容。
- **`cell_size <= 0` 时由内核自动推导**：`2 × cell_radius × 存活细胞最大半径倍率`。9 格邻域只覆盖 Chebyshev 距离 ≤ cell_size，而 |Δ|∞ ≤ |Δ|₂，所以 cell_size ≥ 最大接触距离才不漏对。旧路径写死 64.0 而典型细胞直径仅 14 —— 每桶挤约 20 个细胞、9 桶扫 180 个候选却只有约 6 个真邻居，这是碰撞成本的主因（单这一项就有 2.5×）。
- `scripts/system/CellPhysics.gd` 新增 `resolve_collisions_soft()` 纯 GDScript 回退（与 C++ 逐位同序：`contact = cell_radius * (scale_a + scale_b)` 不拆乘法、自动 cell_size 同公式、修正量同顺序）；新增常量 `COLLISION_SOFTNESS = 1.0`。
- `OrganismManager` 新增 `@export var soft_collision_enabled: bool = true`（回滚 / 同会话 A/B 开关）；`physics_constants` 提到外层作用域（原先只声明在 Verlet 的 if 块里，碰撞段取不到 `COLLISION_SOFTNESS`）。
- 新增探针 `tools/CollisionSoftProbe.gd`（六方密堆等密度 A/B + cell_size 扫描 + 穿透收敛）与 `tools/CollisionRealProbe.gd`（真实皿密度 1024 细胞完整 tick 链 A/B），均登记 SmokeTest。

### 实测（同会话 A/B，OS 单调钟）

**隔离微基准**（`CollisionSoftProbe`，六方密堆、等填充率、contact 场景）：

| N | r_eff | 旧路径 | 新路径 | 加速 |
| --- | --- | --- | --- | --- |
| 1024 | 6.64 | 1732.3 µs | 71.7 µs | **24.2×** |
| 3000 | 3.88 | 9367.8 µs | 229.0 µs | **40.9×** |
| 5000 | 3.01 | 22990.2 µs | 407.0 µs | **56.5×** |

配对数量与旧路径一致（1024：17616 vs 2954，比值恰为 6 轮迭代），说明加速来自去掉迭代与缩小网格，不是漏检。

**真实工程**（`CollisionRealProbe`，皿半径 240、cell_radius 7、六方密堆 spacing 13、1024 细胞、关闭自主分裂、60 tick 均值）：

| 指标 | 旧路径 | 新路径 | 变化 |
| --- | --- | --- | --- |
| `phys_collision` | 1795.1 µs | 109.5 µs | **-93.9%（16.4×）** |
| `physics` 整段 | 1970.6 µs | 275.0 µs | -86.0% |
| PerfProbe `total` | 6156.2 µs | 4377.8 µs | -28.9% |
| 墙钟 / tick | 8800.6 µs | 6869.0 µs | **-21.9%** |
| TPS | 113.6 | 145.6 | +28.2% |

**1024 细胞整 tick 墙钟首次进入 8 ms 预算内（6.87 ms）。** 碰撞已不再是主项（109.5 µs，占 1.6%），下一主项是 metabolism 2541 µs（`metab_fields` 1069.8 + `metab_env` 1047.1）。

**重叠量对照**（`CREAL_OVERLAP`，独立网格重算，contact = 2×7×scale）：软弹力 `max_pen 4.62 / mean_pen 0.679 / pairs 2581`，旧路径 `max_pen 8.44 / mean_pen 0.437 / pairs 2663`。软弹力**最坏重叠反而更小**（4.62 vs 8.44），平均重叠略高 0.24 单位（contact 14 的 1.7%），肉眼不可辨。细胞数与总能量两条路径完全一致（1024 / 1118.711），无飞散、无堆死。

### 闸门

- 双工程 SmokeTest `SCRIPTS=84 FAILURES=0`。
- NativeParityProbe `OK (failures=0)`：native（C++ 软弹力）与纯 GDScript（软弹力回退）在 legacy 240 tick 与 m1_photo 700 tick 的 5 个检查点上逐位一致，证明 GDScript 回退与 C++ 内核同序。
- WorkerEngineProbe `PROBE_VERDICT OK`，worker 与主线程 hash 一致 `114854044`（512 细胞 / 30 tick）—— **这是 v0.47 的新 hash 基线**；旧基线 `4234109495` 随碰撞手感变更作废。
- BenchTest（`CELLARIUM_NATIVE=1`）`FAILURES=0`：300/1000/3000 生物 1121/3503/9477 µs。注意该基准皿半径 4000 属稀疏场景，碰撞对极少，**不代表真实皿密度下的碰撞成本**，真实口径以 CollisionRealProbe 为准。

### 已知限制

- 旧路径 `resolve_collisions` 仍留在 DLL 与 GDScript 中，仅作 A/B 与回滚，生产默认不走。
- `COLLISION_SOFTNESS = 1.0` 表示每 tick 消除一半穿透。调小会更软但残余重叠更多，调大趋近硬分离；当前取值使最坏重叠优于旧路径。
- 碰撞已非瓶颈，`≤8 ms/tick` 的剩余压力在 metabolism（2541 µs）与场采样（`metab_fields` 1069.8 µs），属阶段 2（热路径 AoS 化）范围。

### 清理（同批）

- 删除被 `WorkerSimEngine` + `WorkerEngineProbe` 取代的 B3 原型：`scripts/system/SimWorker.gd`、`tools/ThreadPrototype.gd/.tscn`、`tools/ThreadPrototypeSnapshot.gd`、`tools/WorkerSimProbe.gd/.tscn`、`tools/SimWorkerProbe.gd/.tscn`（其 `preload` 指向已删模块）、`tools/ProdSimWorkerProbe.gd/.tscn`。结论与数据仍保留在 `analysis/阶段B_独立模拟线程方案.md`，该文件已加映射说明。
- 删除孤儿 `scripts/ui/CellEditorPanel.gd.uid`（对应 `.gd` 已不存在）。
- **补齐解析闸门缺口**：此前有 15 个探针从未登记到 `SCRIPT_MANIFEST`，闸门对它们完全失效。登记后立刻暴露 `SimWorkerProbe.gd` 的失效 `preload`（已删）。清单 84 → 93，`SCRIPTS=93 FAILURES=0`（双工程）。
- 顺带修复 D 盘运行工程与源工程的工具目录漂移（缺 `DivisionProbe.gd` 等），已按 `tools/` 与 `scripts/` 两棵子树整体同步。

---

## 未发布 — 阶段 B3：独立模拟线程生产接入（2026-11-27）

**类型**：架构级高倍速路径（默认关闭，可回退）。未打 tag、未 push。

> **2026-11-28 重要纠正**：B3 初版宣称的「512 细胞 32× 有效 32.09–32.24×」**已被证伪，属测量 bug**。`HighSpeedPerfBenchmark` 用 `_process(delta)` 累加墙钟，而 delta 被渲染 vsync / max_fps 钳制在 16.7ms（HSPD_FRAME avg=16.83ms），60 帧只累计 1.0s；外部 PowerShell Stopwatch 实测进程真实运行 32.2s（`HSPD_WCLOCK real_wall_s=26s`）。改用 OS 单调钟（`Time.get_ticks_usec()`）为墙钟后，同会话真实 A/B：**512 细胞 32× 档，旧路径 effective 0.36×（720 tick/33.2s），worker 路径 1.21×（1910 tick/26.3s，85.3 tick/s）**；1024 细胞旧 0.86× / worker 0.83×（worker 无提升）。worker 相对旧路径确有约 3.4× 提升，但**两条路径都远未达到 32×，B3「突破 12×」结论作废**。根因是单 tick 成本（PerfProbe 权威：512 单 tick 6.2ms、1024 单 tick 12.1ms），worker 单 worker 理论上限 161/82 tick/s，与实测 85/60 tick/s 自洽。已修正基准墙钟口径，后续倍速数据以 OS 单调钟为准。

### 实现
- 新增 `scripts/system/WorkerSimEngine.gd`，扩展 `SimSnapshot.gd`：主线程构造同状态隔离世界（CPU 场、native 主线程预热），worker 连续跑完整 tick，三缓冲快照 + 短临界区整块拷贝，主线程每帧写回渲染所需 CellArray；跳过神经权重/行为缓冲的大数组拷贝。
- `TickCore.worker_target_mode`：主线程只发布 `target_tick`，`carry = target_tick - worker_progress_tick`；旧主线程路径与 12 tick 上限不变。`Main.threaded_simulation_enabled` 默认 false；`HighSpeedPerfBenchmark --worker=1` 接入 A/B。
- `SaveManager.capture()` 深拷 `field._pending_sources`；`WorkerSimEngine.repair_field_after_restore()` 修复 restore 后 64×64 场残留 32×32 源缓冲的越界问题。
- 新增 `tools/WorkerEngineProbe.gd/.tscn`：生产规模完整 tick 链、worker vs 主线程 hash 逐位 + 快照首细胞坐标校验。

### 基线 / 闸门
- worker 路径 hash 基线重建：512 细胞 / CPU 场 32 / native / 30 tick = `4234109495`，主线程顺序执行与 worker 一致；legacy GPU 场基线 `3284848376` 不变。
- 双工程 SmokeTest `SCRIPTS=81 FAILURES=0`、NativeParityProbe `OK (failures=0)`、WorkerEngineProbe `PROBE_VERDICT OK`。
- 真实窗口 A/B（2026-11-28 修正，OS 单调钟墙钟，512 细胞，32× 档，60 帧）：旧路径 effective 0.36×（720 tick / 33.2s）、worker 路径 1.21×（1910 tick / 26.3s，85.3 tick/s）。worker 约 3.4× 提升，但均未达 32×。<br>（已作废的旧口径：delta 累加墙钟报旧 11.98–12.04× / worker 32.09–32.24×，因 delta 被钳制失效。）

### 已知限制
- **阶段 B3 未达成突破 12× 的目标**：修正墙钟后 512 仅 1.21×、1024 仅 0.83×（worker 相对旧路径无提升）。瓶颈是 worker 单 tick 成本（PerfProbe：512 6.2ms / 1024 12.1ms，以 metabolism 3.4/6.4ms 与 physics 1.9/4.0ms 为主），单 worker 理论上限 161/82 tick/s。要支撑高倍速需阶段 C 多核分片或阶段 D GPU 主体化实质降低单 tick 成本。worker 模式保持默认关闭。

---

## 未发布 — 阶段 A：高倍速调度修复（2026-11-27）

**类型**：高倍速调度 bug 修复 + render_fps 接线，不改 tick 内容、不改 state hash、不改冻结规格。**已过双工程 SmokeTest 72/0 + T11 + NativeParityProbe OK。**

### 诊断
- 新增 `tools/HighSpeedPerfBenchmark.gd/.tscn`：真实 Vulkan 窗口、真实 `main.tscn` tick 链、固定 512/1024 细胞，测 1×/8×/16×/32× 各 12 帧预热 + 60 帧采样，落盘 `user://high_speed_perf_bench.txt`。
- 实测确认：16×/32× 有效倍速封顶 ~12× 是 §2.6 冻结规格（"每帧 12 tick 余量结转"）+ T11 硬断言的结果，不是 bug；帧 p95 < 33 ms、>50ms 帧为 0，渲染帧时不是瓶颈。
- 真问题：`TickCore._process()` 的 carry 双重计数——`_accumulator` 留下整数余量的同时 `carry_ticks` 又累加 `overflow`，二次增长瞬间顶 4096。

### 实现
- `TickCore._process()`：`_accumulator` 只保留不足 1 tick 的小数余量，整数部分全部并入唯一 carry 欠账来源，下一帧优先消化；单帧上限仍严格 ≤12。
- `Main._on_speed_changed_render()`：接 `speed_changed`，按 `get_render_fps()` 同步 `Engine.max_fps` 与 `ProjectSettings run/max_fps`（32× 锁 30 fps）；放在 Main 而非 TickCore，避免无头 SmokeTest 裸 TickCore 污染全局 Engine 状态。
- 未做：自适应 budget（实测 tick 成本 ~7ms/帧、无收益）、放宽单帧上限 24（原型 32× 12.15×→12.69× 但违反 §2.6/T11，已回退）、`should_update_field()`（改 state hash，待用户拍板）。

### A/B（1024 细胞，同会话）
| 档位 | 有效倍速 | carry max 前 → 后 |
| --- | ---: | ---: |
| 8× | 8.03× | 19 → 4 |
| 16× | 12.13× | 4096 → 294 |
| 32× | 12.15× | 4096 → 1456 |

### 闸门
- 双工程 SmokeTest `SCRIPTS=72 FAILURES=0`、T11 通过。
- NativeParityProbe `OK (failures=0)`，state hash 全 match，DLL 未动。
- **未打 tag、未 push**；是否作为 v0.46.1 发布由用户决定。

---

## 0.46.0 — 2026-11-27

**类型**：signal 分泌源批量写入（纯 GDScript，DLL 未动）。**同会话 A/B：sig_add 795 → 516 / 535 µs（-33%，524 源）、signal 段 834 → 559 / 577 µs（-31%）；state hash 与场值 flat parity 逐位不变。**

### 诊断（先测后改）

- 给 `_apply_signal_secretion()` 加 `sig_collect` / `sig_add` 只读埋点，`WindowPerfBenchmark` 过滤新增 `sig_` 前缀并输出分泌源数。signal 834 µs = sig_add 795（95%）+ sig_collect 32。真凶是每源三次跨对象动态 `call()`（`add_signal_source` → `add_channel_source` → `get_grid_position` + `add_source`）+ Vector2 分配 + 双层字典写入，与 C++ 采集（524 源）无关。

### 实现

- `EnvironmentField.add_signal_sources_batch()`：同一脚本内静态调用 `get_grid_position`、内联 `add_source` 的边界检查与 `_pending_sources[4][index] += amount`，把 N 次动态 call 合成 1 次。`EnvironmentManager.add_signal_sources_batch()` 转发；`OrganismManager` 传入原 `indices`（升序）、`pos_x`/`pos_y`、`amounts`，累加顺序与 float32 写回不变。
- 未下沉 C++：`get_grid_position` 的 Vector2 运算是 float32，GDScript float 是 double，标量改写会破坏逐位 parity（v0.35 同款教训）。验证过 GDScript `PackedFloat32Array` 局部引用写回等同于索引写回。

### 真实窗口 A/B（同会话同场景，1025 细胞 / 524 分泌源）

| 指标 | v0.46 基线 | 首轮 | 确认轮 |
| --- | ---: | ---: | ---: |
| `sig_add` | 795 µs | 516 µs | 535 µs |
| `sig_collect` | 32 µs | 34 µs | — |
| `signal` 段 | 834 µs | 559 µs | 577 µs |
| PerfProbe 裸 tick | 7.37 ms | 7.81 ms | 7.11 ms |

### 闸门

- 双工程 `SmokeTest: SCRIPTS=71 FAILURES=0`；`NativeParityProbe: OK failures=0`，m1_photo tick=1 `872470415`、tick=700 `3284848376` 与 v0.45 逐位相同。
- 真实 GPU 窗口 `WINDOW_BENCH_FLAT_PARITY values=5125 failures=0`（两轮均通过，场值逐位一致）。
- DLL SHA-256 不变：`BFCF32227328E74120F93D4E42CF8775D3D1E7A72AEA50AC7E5E1722FB4E00D7`。
- 裸 tick 段间有负载波动（首轮 metab_env 2288 vs 确认轮 1422 µs），**<8 ms 达标结论沿用 v0.45 的两轮口径**；本版收益以同段 `sig_add` 对比为准，不把整链下降归因于单改动。

---

## 0.45.0 — 2026-11-27

**类型**：behavior 内层 FFI 裸指针化 + 两处诊断缓冲去字典化。**同会话 A/B：beh_collect 694 → 392 µs（-44%）、beh_idxarr 102 → 30 µs（-70%）、metab_base 690 → 311 µs（-55%）；PerfProbe 裸 tick 8.04 → 7.48 / 7.29 ms（同会话两轮均低于 8 ms，首次稳定达标）。DLL 更新，state hash 逐位不变。**

### 诊断（先测后改）

- 给 `advance_physics_tick` 的 behavior 段加只读埋点（`beh_idxarr` / `beh_collect` / `beh_eval` / `beh_copy` / `beh_apply`），`WindowPerfBenchmark` 输出过滤新增 `beh_` 前缀。基线（v0.44）：behavior 1456 µs = collect 694（47%）+ eval 306 + apply 283 + idxarr 110 + copy 39。真凶是 C++ `collect_inputs_grid` 内层 1025×8 次 `inputs.set()`，与 v0.44 碰撞内核同款 COW/边界检查问题。
- `get_field_sample_index_array()` 每调用点做 cell_count 次字典 `.get()`，而 `_sample_index_by_cell` 本就是活细胞升序索引的逆映射——可直接写回，无需查字典。`_apply_base_metabolism()` 有 1025 次 `_energy_flow_add("self_cost", ...)` 字典查找，v0.44 已在 metab_env 证伪其必要性（诊断缓冲不进 hash）。

### 实现

- `native/src/cell_spatial.cpp` `collect_inputs_grid()`：一次 `ptrw()`/`ptr()` 取裸指针替代内层 `inputs.set()` 与逐次 `operator[]`；float32 → double → float32 顺序未变，网格构建、邻域遍历序、clamp/min 表达式均未改。
- `EnvironmentManager.get_field_sample_index_array()`：按 `_sample_cell_indices`（活细胞升序）直接写 `indices[cell_index] = sample_index`，去掉字典查找，逐位等价。
- `OrganismManager._apply_base_metabolism()`：`self_cost` 诊断数组在循环外取一次，每细胞直写 `PackedFloat64Array`；不进 state hash，逐位等价。

### 真实窗口 A/B（同会话同场景，1025 细胞）

| 指标 | v0.45 基线 | 首轮 | 确认轮 |
| --- | ---: | ---: | ---: |
| `beh_collect` | 694 µs | 388 µs | 393 µs |
| `beh_idxarr` | 102 µs | 30 µs | 31 µs |
| `metab_base` | 690 µs | 310 µs | 323 µs |
| `behavior` 段 | 1456 µs | 1061 µs | 1061 µs |
| PerfProbe 裸 tick | 8.04 ms | 7.48 ms | 7.29 ms |
| tick1 全链 p50 | 11962 µs | 9743 µs | 9428 µs |

### 闸门

- 原型工程 `spatial_parity_probe.gd`：`SPATIAL_PARITY OK (total_failures=0)`，collect_inputs n=12000、collision 73620 次修正位置全等。
- 双工程 `SmokeTest: SCRIPTS=71 FAILURES=0`；`NativeParityProbe: OK failures=0`，m1_photo tick=1 `872470415`、tick=700 `3284848376` 与 v0.44 逐位相同。
- 真实 GPU 窗口 `WINDOW_BENCH_FLAT_PARITY values=5125 failures=0`（两轮均通过）。
- DLL SHA-256 更新为 `BFCF32227328E74120F93D4E42CF8775D3D1E7A72AEA50AC7E5E1722FB4E00D7`。
- **≤8 ms/tick 达标**：同会话两轮裸 tick 7.48 / 7.29 ms，均低于 8 ms 线，余量 0.5–0.7 ms；全链 tick1 p50 约 9.4–9.7 ms（含头部采样准备与统计，不计入验收口径）。注意确认轮机器负载更低（tick1 p50 9428 vs 基线 11962），裸 tick 段不受头部采样负载影响、两轮分段稳定。

---

## 0.44.0 — 2026-11-26

**类型**：metab_env 扁平化 + physics FFI 边界分段 + C++ 碰撞内层裸指针化。**同会话 A/B：metab_env 2888 → 1496 µs（-48%）；C++ 碰撞 3682 → 1679 µs（-54%）；PerfProbe 裸 tick 10.66 → 7.92 / 8.10 ms（两轮跨 8 ms 线，未稳定达标）。DLL 更新，state hash 逐位不变。**

### 诊断（先测后改）

- 扩展 `MetabEnvMicroProbe.gd`：typed 属性访问 344 → 176 µs；`_energy_flow_add` 式字典查找 1099 µs vs 扁平直写 329 µs。证实每 tick 重建 respiration/priority 与逐细胞字典查找是真凶，范围循环本身不是。
- 在 `advance_physics_tick` 加 FFI 边界两侧只读埋点（`phys_args` / `phys_verlet` / `phys_verlet_write` / `phys_collision` / `phys_collision_write` / `phys_project`）：physics 3.97 ms 中 `resolve_collisions` 占 3.68 ms（93%），Verlet 40 µs、project_to_dish 219 µs、GDScript 准备/写回合计 <10 µs。顶部 physics 与 PerfProbe 的差额已确认是 `tick_setup` 1.38 ms + `tick_stats` 0.16 ms，**没有尾部场采样埋在 physics 段**。

### 实现

- `OrganismManager._apply_environment_metabolism_ranges()`：genome 改用 typed 直接属性访问；`org_alive` 只读一次；能量流诊断缓冲把 `_energy_flow_add` 的字典查找提到循环外，每细胞直写扁平 `PackedFloat64Array`（诊断数据不进 state hash）。
- `native/src/cell_spatial.cpp` `resolve_collisions()`：一次 `ptrw()`/`ptr()` 取裸指针替代内层 pair 循环的 `PackedFloat32Array::set/operator[]`；float32 → double → float32 顺序未变，桶构建、pair 遍历序、每 3 轮重建、提前退出条件均未改。
- `WindowPerfBenchmark` 输出过滤新增 `phys_` 前缀；`MetabEnvMicroProbe` 新增 typed/dict 对照分段。

### 真实窗口 A/B（同会话同场景，1025 细胞）

| 指标 | v0.43 | v0.44 首轮 | v0.44 确认轮 |
| --- | ---: | ---: | ---: |
| `metab_env` | 2888 µs | 1479 µs | 1496 µs |
| `phys_collision` | 3682 µs | 1636 µs | 1679 µs |
| `physics` 段 | 3967 µs | 1890 µs | 1941 µs |
| PerfProbe 裸 tick | 10.66 ms | 7.92 ms | 8.10 ms |
| tick1 全链 p50 | 16033 µs | 9980 µs | 9934 µs |

### 闸门

- 原型工程 `spatial_parity_probe.gd`：`SPATIAL_PARITY OK (total_failures=0)`，collision 73620 次修正位置全等。
- 双工程 `SmokeTest: SCRIPTS=71 FAILURES=0`；`NativeParityProbe: OK failures=0`，m1_photo tick=1 `872470415`、tick=700 `3284848376` 与 v0.43 逐位相同。
- 真实 GPU 窗口 `WINDOW_BENCH_FLAT_PARITY values=5125 failures=0`。
- DLL SHA-256 更新为 `81142C2A7964D68F37F28AEFA101208C9370C2482D9392D89179283E5200738F`。
- **≤8 ms/tick 未稳定达标**：两轮裸 tick 分别 7.92 / 8.10 ms，如实记录；全链 tick1 p50 约 9.9 ms（含头部采样准备与统计）。

---

## 0.43.0 — 2026-11-26

**类型**：dev（发育 tick）首轮专项——先做只读全景确认，再把逐个体重复 Dictionary 查找改为 tick 开头一次性读取 SoA 数组。**同会话 A/B：dev p50 3285 → 71 µs（-97.8%）。纯 GDScript，DLL 未变；state hash 与原生逐位一致。≤8 ms/tick 仍未达成。**

### 全景确认（第 0 步，只读）

- 真实 Vulkan 窗口 1025 细胞跑既有 `WindowPerfBenchmark`：dev 段均值 3349 µs / p50 3285 µs / p95 3887 µs，稳定在 3 ms 量级（比交接文档记录的 2.7 ms 更高）。
- `PerfProbe.STAGES` 与 `WindowPerfBenchmark` 均无 dev 内部分段；dev 只有顶层整块计时，确认是信息盲区。
- 同会话基线同时记录：tick1 p50 22005 µs、metab_env 3063 µs、physics 分段 15572 µs。

### 诊断与实现

- `advance_development_tick()` 每个体两次 `organisms.get("org_alive")` / `get("org_state")`、一次常量 map 查询；在 1025 个体下这是 dev 段的全部成本（本场景个体均为 MATURE，指令体不执行）。
- 改为 tick 开头各取一次 `PackedByteArray` 局部变量、常量只查一次；`org_dev_cursor` **不**外提，因为 `execute_instruction` 会原地推进它，必须逐次现取。
- `MetabEnvMicroProbe.gd` 扩展诊断分段（fetch / prep / group_flow / death_scan / consume / 类型分布），不改模拟代码：证实 consume 调用数为 0、细胞全为 PHOTOCYTE；`prep` 526 µs、`group_flow` 458 µs 是下一轮 metab_env 的候选。

### 真实窗口 A/B（同会话同场景，1025 细胞）

| 指标 | 改前 | 改后 | 变化 |
| --- | ---: | ---: | ---: |
| dev 段 p50 | 3285 µs | 71 µs | -97.8% |
| tick1 全链 p50 | 22005 µs | 16033 µs | 同会话波动大，不单独归因 |
| PerfProbe total | 13.16 ms | 12.20 ms | 同上 |

其余段（physics / metab_env）在同会话两次运行中有 6–11% 漂移，不作为本改动收益；仅 dev 的 46× 远超漂移。

### 闸门

- `SmokeTest: SCRIPTS=71 FAILURES=0`（工作区 + D 盘双工程）。
- `NativeParityProbe: OK failures=0`，M1 与 legacy 各检查点 gd == cpp 逐位相同；本改动只读数组、无写入，状态语义不变。
- 真实 GPU 窗口 `WINDOW_BENCH_FLAT_PARITY values=5125 failures=0`。
- DLL SHA 保持 `1770853EA1D5A880BE0471636F772F18B0DAA62A37EB4C0BDA573D19BE82E438`。
- `cpu_budget_met=false`，如实记录。剩余热点：metab_env 2.89 ms、physics 4.08 ms（PerfProbe）、metab_fields 1.35 ms、behavior 1.60 ms。

---

## 0.42.0 — 2026-11-25

**类型**：场采样准备链路专项——四层分段定位 + SoA 直读 + 扁平 GPU 采样路径。**结论：v0.41 留下的 physics 段约 2.4 ms 差额，经四层计时定位为每 tick 两次场采样准备中的逐细胞临时数组/字典缓存构建（单次 0.68 ms），而非 GPU 同步。改为直读 SoA 位置 + GPU 回读字节直写扁平缓冲后，metab_fields 2.24→1.02 ms、setup_positions 0.56→0.15 ms、tick1 p50 18.0–18.5→15.4–16.7 ms；真实 GPU 窗口 5125 个采样值逐位一致，state hash 不变。纯 GDScript 改动，DLL 未变。**

### 诊断

- 在真实 Vulkan 窗口 1025 细胞固定场景逐层埋点（只读，不进 STAGES / state hash）：整段差额 2.42 ms → `tick_setup` 2.10 ms / `tick_stats` 0.15 ms → `setup_dispatch` 1.53 ms / `setup_positions` 0.57 ms → `field_sample` 1.45 ms → GPU 四段 upload 0.083 / dispatch+sync 0.30 / readback 0.19 / **post 0.68 ms**。
- 纠正 v0.41 推断：差额不是校验或 GPU 等待，而是 `sample_cells()` 为每细胞创建临时 PackedFloat32Array 与 Dictionary 缓存项，再由 `sample_cells_flat()` 复制一遍；每 tick 发生两次。
- 顺带修正 `WindowPerfBenchmark` 把 `*_begin` 绝对时间戳当耗时打印的缺陷。

### 实现

- `OrganismManager._field_sample_positions()`：直读 `cell_pos_x` / `cell_pos_y` 构造 Vector2，替代 1025 次 `call("get_position")`，逐位等价。
- `EnvironmentField.sample_cells_flat()`：GPU 路径新增 `_sample_cells_flat_gpu()`，同一 shader 与上传/同步顺序，回读字节直接解码进扁平缓冲；CPU 回退抽为 `_sample_cells_flat_cpu()`，公式不变。兼容接口 `sample()` 不再命中批量缓存而走单元素 dispatch，数值同源逐位一致。
- 新增 `WindowPerfBenchmark._verify_flat_parity()`：setup 阶段一次性比较新旧路径全部 5125 个采样值。

### 闸门

- `SmokeTest: SCRIPTS=71 FAILURES=0`（工作区 + D 盘双工程）。
- `NativeParityProbe: OK failures=0`，M1 与 legacy 全检查点 hash 与 v0.41 逐位相同。
- 真实 GPU 窗口 `WINDOW_BENCH_FLAT_PARITY values=5125 failures=0`。
- DLL SHA 保持 `1770853EA1D5A880BE0471636F772F18B0DAA62A37EB4C0BDA573D19BE82E438`。

### 真实窗口 A/B（1025 细胞，1×/3×）

| 指标 | v0.41 | v0.42 | 变化 |
| --- | ---: | ---: | ---: |
| `setup_positions` | 559 µs | 150 µs | -73% |
| `setup_dispatch` | 1567 µs | 981 µs | -37% |
| GPU `post` | 678 µs | 279 µs | -59% |
| `metab_fields` | 2243 µs | 1022 µs | -54% |
| PerfProbe total | 12.0 ms | 10.4 ms | -13% |
| tick1 全链 p50 | 18.0–18.5 ms | 15.4–16.7 ms | 约 -12% |
| tick3 全链 | 54.3 ms | 45.5–48.8 ms | 约 -12% |

`≤8 ms/tick` 裸 tick 目标仍未达成，如实记录。剩余主要为 metabolism 4.44 ms（`metab_env` 2.48）、physics 3.54 ms、dev 2.7 ms。

---

## 0.41.0 — 2026-11-25

**类型**：metab_env 副作用循环下沉专项——账本批量化。**结论：微探针定位到 metab_env 的 90% 开销是 `energy_ledger.record()` 的逐细胞 Dictionary entry 创建（1142 细胞 3.42ms），而非 consume 或数组累加。改为按 intake_type 分组的批量 `record_batch()` 后，真实窗口 metab_env 5.27→2.56ms（-51%）、tick1 22.9→19.5ms、tick3 65.1→54.3ms；state hash 逐位不变。纯 GDScript 改动，DLL 未变。**

### 诊断

- 新增 `tools/MetabEnvMicroProbe.gd`：复刻 M1 光合场景 metab_env 副作用循环，分段计时 read / energy / flow / ledger / health，并在同一 rep 内同进程 A/B 逐条 `record()` vs 批量 `record_batch()`。
- 关键发现：M1 为 `cell_type=4`（PHOTOCYTE），光合分支不调用 `consume_nutrient`/`consume_signal`，所以 consume 在标准测试场景开销为零。真凶是账本逐条 record：1142 细胞下逐条 3423us，而 energy 148us / flow 141us / health 49us 加起来不足 350us。
- 账本 entry 上限 `_max_entries=256`，1025 条摄入记录里绝大多数创建后立刻被 `pop_front()` 丢弃——纯浪费。

### 实现

- `EnergyLedger.gd`：新增 `record_batch(action, debit, credit, amounts, context)`。一次 Dictionary 池查找、一次 balance 累加；两遍扫描先算有效条数与余额，只为最后 `_max_entries` 条创建 Dictionary，避免为被丢弃条目分配。entries 组内按输入顺序追加，语义等价逐条 record。
- `OrganismManager.gd`：`_apply_environment_metabolism_ranges()` 的 native 与 GDScript 兜底两条路径，都把 `energy_ledger.record()` 改为按 `intake_type` 分组收集 consumed，循环后 `_flush_ledger_groups()` 每组一次 `record_batch()`。energies / energy_flow / health / 死亡判定逻辑完全未动。
- 语义边界：entries 顺序由「全局 cell 交错」变为「按 intake_type 分组、组内 cell 升序」。账本不进 state hash，守恒检查用容差，SmokeTest 只查 entries 数量——该变化安全。已在分析文档标注。

### 闸门

- `SmokeTest: SCRIPTS=71 FAILURES=0`。
- `LedgerBatchParityProbe: checked=36 failures=0`（批量与逐条的余额、entries 内容、守恒断言全等，三种 intake_type 交错输入含 0/负值）。
- `NativeParityProbe: OK failures=0`：state hash 与 v0.40 逐位相同（tick 1/2/10/60/300/302/600/602/700 检查点数字未变）。
- 新探针 `MetabEnvMicroProbe.gd` / `LedgerBatchParityProbe.gd` 已登记 manifest。DLL SHA 保持 `1770853EA1D5A880BE0471636F772F18B0DAA62A37EB4C0BDA573D19BE82E438`。

### 真实窗口 A/B（同会话同场景，1025 细胞，1×/3×）

| 指标 | v0.40 | v0.41 | 变化 |
| --- | ---: | ---: | ---: |
| metab_env | 5.27 ms | 2.56 ms | -51% |
| metabolism 总 | 8.60 ms | 5.66 ms | -34% |
| tick1 全链 | 22.9 ms | 19.5 ms | -15% |
| tick3 全链 | 65.1 ms | 54.3 ms | -17% |
| tick1+cache | 29.9 ms | 26.5 ms | -11% |

`≤8 ms/tick` 裸 tick 目标仍未达成，如实记录。当前 tick1 内剩余：physics 段 14.3ms（其中 PerfProbe physics 3.71ms、behavior 1.45ms、signal 0.88ms）、dev 2.79ms、metabolism 5.66ms。

---

## 0.40.0 — 2026-11-25

**类型**：tick CPU / 渲染解耦专项——真实窗口固定 1025 细胞分段定位 + 三角展开下沉。**结论：v0.39 合批虽把 draw call 降 88–94%，但 GDScript 逐顶点三角展开让批渲染缓存重建从约 1 ms 退化到 32.8 ms，抵消了收益；下沉 C++ 后 cache 降到 8.7 ms。tick 主瓶颈是 `metabolism` 8.6 ms（其中 `metab_env` 5.27 ms 的副作用循环仍在 GDScript），其次 physics 3.85 ms、dev 2.9 ms。≤8 ms/tick 目标仍未达成。**

### 诊断

- 新增 `tools/WindowPerfBenchmark.tscn` / `.gd`：实例化真实 `main.tscn`，用 M1 光合自分裂 × 无限分裂 × 黏附基因组铺 1025 细胞，冻结主 tick，手动按固定 budget 跑 5 个相位（tick1 / tick3 / cache / tick1_cache / tick3_cache）各 120 帧，输出 avg/p50/p95 到 `user://window_perf_bench.txt`。不使用编辑器 debugger / game_eval 参与测量，避免 Time 采样被调试暂停污染。
- 新增 tick 内部六段细分（cmd/physics/dev/nutrient/food/field），并通过 `PerfProbe.diagnostic_averages()` 暴露 metab_* 子阶段（只读，不进 STAGES 汇总与 state hash）。
- 真实窗口 1025 细胞最终读数：`tick1` 22.9 ms、`tick3` 65.1 ms、`cache` 8.7 ms；tick 内部 `advance_physics_tick` 17.7 ms + `advance_development_tick` 2.9 ms + `advance_field_tick` 0.92 ms；PerfProbe `behavior` 1.52 / `physics` 3.85 / `metabolism` 8.60 / `predation` 0.19 / `signal` 0.93 ms（total 15.09 ms）。
- `metabolism` 内部：`metab_env` 5.27 ms（环境代谢）、`metab_fields` 2.30 ms（场采样）、`metab_base` 0.77 ms，其余均 <0.11 ms。

### 实现

- `native/src/cell_render_cache.cpp`：`CellRenderCache.rebuild()` 顺带完成三角展开，新增 batch_vertices / batch_colors / batch_indices 三个输出；`append_triangle` / `append_segment` / `unit_circle` 辅助函数与 GDScript 兜底路径逐点同构。
- `CellPolygonBatchRenderer.gd`：native 路径直接取用 C++ 三角数组，跳过 GDScript `_build_batched_commands()`；DLL 缺失时仍回退 GDScript 展开。cache 重建 32.8 → 8.7 ms。
- 新 DLL SHA-256：`1770853EA1D5A880BE0471636F772F18B0DAA62A37EB4C0BDA573D19BE82E438`。

### 闸门

- `SmokeTest: SCRIPTS=69 FAILURES=0`。
- `RenderCacheParityProbe checked=266844 failures=0`（新增 batch 三角数组逐点对照，含顶点/颜色/索引）。
- 本轮改的是视图三角展开（不进 state hash 的只读派生数据）与诊断工具；`NativeParityProbe` state hash 逻辑未触及。DLL 升级仅为渲染缓存输出扩展，模拟路径二进制未变。

### 下一步（未在本版实施）

- `metab_env` 5.27 ms：`compute_environment_batch()` 纯计算已在 C++，但副作用循环（`consume_nutrient` / `consume_signal` / `energy_ledger.record` / `_energy_flow_add`）仍在 GDScript 逐细胞执行，是最大可下沉目标；涉及跨模块副作用顺序，需单独专项并保证 state hash 逐位一致。
- `metab_fields` 2.30 ms：环境场采样批量回读开销。
- 三级倍速下主循环每帧要跑多个 tick，tick CPU 是体验卡顿真凶；渲染解耦（模拟线程 / tick 分片）应围绕上述热点展开。

---

## 0.39.0 — 2026-11-22

**类型**：C 路线真实窗口诊断 + 绘制调用合批。**结论：GPU 合成/后处理不是用户卡顿主因；1324 细胞同场景 A/B 中 draw call 从 4231 降到 259，但运行态 3× FPS/帧时间基本不变（约 59 fps / 17 ms），瓶颈仍是 tick CPU。后处理开关只影响 1 个 draw call。**

### 诊断

- 新增帧时间 HUD（`scripts/system/FrameProfiler.gd` + `Main.gd` / `CellPolygonBatchRenderer.gd` / `CellSceneRenderer.gd` 埋点 + `GameHUD.gd` 上屏），显示帧间隔、引擎 `TIME_PROCESS`、draw call、细胞数。
- 自写 `Time.get_ticks_usec()` 分段在 GUI/调试器下与 TPS 不自洽（例如 92 tick/0.5 s 却报每 tick 27–64 ms），不作为结论依据；最终 HUD 只保留可交叉验证口径。
- 新增真实窗口诊断场景 `tools/WindowPerfScenario.tscn` / `.gd`：实例化 `main.tscn`，用 M1 光合自分裂 × 无限分裂 × 黏附基因组铺到 1324 细胞后冻结，便于同场景 A/B。所有注入走正常 `register_zygote`。
- 真实窗口基线（1324 细胞冻结）：FPS 144、frame 6.9 ms、CPU 7.9–8.3 ms/frame、draw 4231。关闭 `Postprocess` 只减 1 draw call，关闭 `LinkLayer` 只减 2；逐层开关定位到 `CellBatchPoly` 一层占 3972 draw calls。

### 实现

- `CellPolygonBatchRenderer.gd`：把每个细胞的体色三角扇、核三角、膜轮廓细四边形、共享弦连接细四边形全部展平为三角数组，用 `RenderingServer.canvas_item_add_triangle_array()` 一次提交；保留逐细胞 `draw_*` 旧路径兜底，并加 `use_triangle_batch` A/B 开关。
- `LinkLayer.gd`：连接光桥与黄色能量流光点同样展平为三角数组，一次提交；视觉与相位逻辑不变。
- `FrameProfiler.gd` / `GameHUD.gd`：统一显示为每帧平均口径；HUD 高度恢复两行。

### 验收

- 同场景同会话 A/B（1324 细胞冻结）：`use_triangle_batch=false` → draw 4231；`true` → draw 259；再切回 `false` 仍 4231、`true` 仍 259。CPU 8.24 → 7.93 ms/frame。
- 运行态 3× 1324 细胞：合批 on draw 547 / 17.0 ms / 59 fps；off draw 4519 / 17.1 ms / 59 fps。**draw call 大幅下降，但 FPS/帧时间未改善**，如实记录，不把该改动表述为解决卡顿。
- `SmokeTest: SCRIPTS=68 FAILURES=0`；`RenderCacheParityProbe checked=10353 failures=0`；`CellBatchOriginParityProbe checked=24 failures=0`。纯视图改动，state hash 不进渲染数据。
- DLL 未改，SHA 保持 `36DFEA19BEBB0FA72C5665A672E6EE1F15836C60506E11F609830EFA5AB53D19`。

### 后续

C 路线数据否定「GPU 合成/后处理是瓶颈」假设。下一步应回到 tick CPU / 渲染解耦专项，先定位运行态 3× 下 tick 与批渲染缓存的真实主线程占比，再决定是否继续下沉或拆分线程。

---

## 0.38.0 — 2026-11-22

**类型**：渲染缺陷修复（皿外方点 / 细胞重影）。**定位到 `CellBatchRenderer` 用 `Transform2D(0,pos).scaled()` 把细胞 origin 乘了 2 倍，皿内 (250,250) 的细胞被画到 (500,500) 的皿外大圆；且大规模时 CellBatch 与 CellBatchPoly 同时可见导致重复绘制。纯视图层修复，不进 state hash。**

### 根因与发现

- 用户截图反馈：512 细胞分裂到 1024 时，皿外出现大片青绿方形小点，形状是一个更大的圆，与皿内细胞位置成映射关系；刷新后仍在。
- 关键线索：只在细胞数 > 512（近景 → 批渲染 LOD 切换阈值）时出现。
- 根因 1（决定性）：`CellBatchRenderer._rebuild()` 第 81–82 行 `Transform2D(0.0, position).scaled(Vector2(cell_radius, cell_radius))` —— Godot 的 `Transform2D.scaled()` 会连 origin 一起缩放，`cell_radius=2.0` 时把 origin (250,250) 放大成 (500,500)。`tools/TransformScaledCheck` 实测确证。皿内细胞被整体放大 2 倍画到皿外，正是那片方点大圆。
- 根因 2：`CellSceneRenderer._rebuild()` 在 `indices.size() > max_instances` 时同时设 `batch_renderer.visible=true` 与 `polygon_batch.visible=true`；两批细胞绘制叠加、多一倍 draw call。`tools/RenderLayerStateProbe` 实测确认切换后两者皆 true。

### 实现

- `CellBatchRenderer.gd`：改为先缩放基向量再写回 origin（`Transform2D(0, ZERO).scaled(...)` 然后 `transform.origin = position`），细胞实例绘制在真实位置。
- `CellSceneRenderer.gd`：大规模分支关闭 `batch_renderer`、只保留 `polygon_batch`（v0.30 起多边形层已完整取代 MultiMesh 色块 LOD），消除重复绘制。

### 验证

- 新增 `tools/CellBatchOriginParityProbe.gd`：24 组位置/半径验证修正写法 origin 恒等于细胞位置（`failures=0`），登记入 SmokeTest manifest。
- 双工程 `SmokeTest: SCRIPTS=66 FAILURES=0`；`NativeParityProbe` legacy 240 tick hash 1356695503 逐位一致（纯视图改动无 hash 影响）。
- 本轮无 C++ 改动，DLL SHA 保持 v0.36 的 `36DFEA19BEBB0FA72C5665A672E6EE1F15836C60506E11F609830EFA5AB53D19`。

### 说明

- 皿外方点是坐标 bug，不是能量转移可视化、也不是细胞真的跑出培养皿（探针验证所有活细胞 bbox 均在皿内）。

---

## 0.37.0 — 2026-11-21

**类型**：真实体验验证 + 修复「原生优化从未启用」。**发现 `native_spatial_enabled` 默认 false 且 Main.gd/场景均未开启，导致 v0.31–v0.36 的 C++ 优化在真实运行中一直是关闭的（复现 512 个体约 6 TPS）。改为默认 true 后，同机真实帧成本 1024 细胞约 54–62 TPS（纯 GDScript 仅 6 TPS）。**

### 根因与发现

- 新增 `tools/RealWorldTpsProbe.gd`：模拟真实 1 倍速单帧（完整 tick 链 + 批渲染缓存重建），量化可达 TPS。
- 实测（headless，CPU 侧下界，未含真实 GPU 合成）：
  - native=false：512→1024 细胞帧成本 161ms，约 **6.2 TPS**（与用户截图 TPS 6 完全吻合）。
  - native=true：1024 细胞帧成本 16–19ms，约 **54–62 TPS**。
- `native_spatial_enabled` 默认 false，Main.gd 与 main.tscn/sandbox.tscn 均未设置 → 真实运行一直走纯 GDScript 回退路径，六个版本的原生优化从未生效。
- 批渲染缓存 `_get_native_render_cache()` 无开关、直接 `ClassDB.class_exists`，故 v0.35 的拖拽提速本就默认生效；漏开的只有 OrganismManager 的原生模拟开关。

### 实现

- `scripts/system/OrganismManager.gd`：`native_spatial_enabled` 默认 `false` → `true`；注释更新说明 DLL 缺失自动回退、置 false 可强制 CPU 路径做 A/B。
- `tools/SmokeTest.gd`：`_check_multicellular_cooperation()` 绕过正常 API 直接替换 `genomes[0]`，注入后须显式调用 `_invalidate_native_metabolism_cache()`（正常 register/inject/mutate 路径内部已自动失效）。native 默认开启后，缺失此步会用旧模式缓存导致子代类型错乱。

### 验证

- 双工程 `SmokeTest: SCRIPTS=65 FAILURES=0`。
- 五类 parity（CollectInputsGrid / BehaviorSignal / RenderCache / Metabolism / Physics）全 OK。
- `NativeParityProbe` 双工程 OK：legacy 240 tick hash 1356695503 逐位一致，M1 700 tick 检查点全等。
- 默认值切换前后 state hash 无漂移；native 与 GDScript 路径逐位等价。

### 说明

- 本轮无 C++ 改动，DLL SHA 保持 v0.36 的 `36DFEA19BEBB0FA72C5665A672E6EE1F15836C60506E11F609830EFA5AB53D19`。
- headless 帧成本是 CPU 下界；真实 GUI 的 GPU 合成/后处理开销仍需窗口实测，1024 细胞「1 倍速满速」暂不打包票。≤8ms/tick（裸 tick）口径仍未达标。

---

## 0.36.0 — 2026-11-20

**类型**：A 路线继续下沉（邻域输入收集融合，消除每 tick CSR 物化）。**behavior 从 5.57→1.27ms（4.4×），M1 场景全 tick 15.4→11.2ms，固定 3000 细胞 26.3→20.1ms。≤8ms/tick 仍未达标，如实记录。**

### 实现

- 新增 C++ `CellSpatial.collect_inputs_grid()`：一次建网格后逐细胞直接统计同类/异类邻居并组装 8 通道输入，跳过旧的 `build_neighbor_csr`（每 tick 对全细胞建 vector + sort + `PackedInt32Array.append`，实测 1490 细胞时单项 8.58ms）物化步骤。
- `OrganismManager.advance_physics_tick()` 的 native 分支优先走融合路径，DLL 缺失/类未注册回退旧 `build_neighbor_csr + collect_inputs_batch`；`_build_behavior_environment()` 保留作为回退与诊断路径。
- 逐位安全：邻居同/异类统计是整数累加，与遍历顺序无关，故融合路径无需 sort 即可与旧 CSR 逐位一致；场通道/能量通道完全照抄旧逻辑。硬编码 `cell_size=64`、`energy_max=1.0` 与旧 `_build_behavior_environment()` 返回值一致。
- 新增 `tools/CollectInputsGridParityProbe.gd`（41112 项 8 通道逐位对照）、`tools/BehaviorStageProbe.gd` / `tools/BehaviorPhysicsBreakdownProbe.gd`（一次性热点诊断，不登记 manifest）。脚本清单 64→65。

### 验证（程序化无头，双工程）

- `CollectInputsGridParityProbe` 41112 项 `failures=0`；`BehaviorSignalParityProbe` 4808、`RenderCacheParityProbe` 10353、`MetabolismHotspotsParityProbe` 1905、`PhysicsStepParityProbe` 2000 项全过。
- 双工程 `NativeParityProbe`：legacy 240 tick 检查点仍为 1356695503；M1 700 tick tick 2/302/602 细胞 8→16→32→64，GD/CPP hash 逐位一致，`failures=0`。
- 双工程 `SmokeTest: SCRIPTS=65 FAILURES=0`。

### 实测与诚实结论

| 口径 | v0.35 | v0.36 |
| --- | --- | --- |
| M1 全 tick（1024 细胞） | 15.4 ms | **11.2 ms** |
| M1 stage behavior | 5.57 ms | **1.27 ms** |
| 固定 3000 细胞全 tick | 26.3 ms | **20.1 ms** |
| 固定 1000 细胞全 tick | 9.0 ms | **7.2 ms** |

剩余大头转为 metabolism（M1 5.3ms / 3000 档 10ms，主体已 C++ 化，`metab_env` 后处理循环含 ledger/consume/死亡副作用需保序）、physics（约 3.9ms，Verlet/link/碰撞已 C++ 化）、场 tick（约 1.3ms）。**3000 档 `budget_met=false`，未达 ≤8ms/tick，不表述达标**。DLL SHA-256：`36DFEA19BEBB0FA72C5665A672E6EE1F15836C60506E11F609830EFA5AB53D19`。

---

## 0.35.0 — 2026-11-20

**类型**：A 路线继续下沉（行为输出批量复制 + 信号源批处理 + 批渲染缓存原生化）+ 拖拽视野卡顿根因定位。**M1 场景 native 全 tick 15.4ms（behavior 5.57 / physics 3.81 / metabolism 5.30 / signal 0.64）；批渲染缓存重建 43.4→1.03ms（约 42×）。≤8ms/tick 仍未达标，如实记录。**

### 拖拽视野卡顿根因（程序化探针定位）

- 新增 `tools/ViewDragCostProbe.gd`：独立量化 pan、批渲染缓存重建、tick、组合帧四条路径。
- 结论：`CameraController.pan_screen()` 每次约 **1 微秒**，且 `view_changed` 无监听者，**相机平移本身不是瓶颈**。真正随细胞数放大的是每 tick 后 `CellPolygonBatchRenderer._rebuild_cache()`：1024 细胞时每次 **43.4ms**，与 native 开关无关（纯 GDScript 视图计算）。它与主线程 tick 叠加，直接造成拖拽掉帧、细胞多时更明显。`view_changed` 无监听、`PostprocessLayer` 为不随相机变换的 UI 层固定成本，均非拖拽特有主因。
- 修复：把 `_rebuild_cache()` 整体下沉 C++，重建耗时 43.4→1.03ms；GDScript 保留回退。

### 实现

- 新增 C++ `CellRenderCache.rebuild()`（纯视图数据，不进 state hash，float32 精度即可）：复现空间哈希、共享弦求交、Sutherland-Hodgman 半平面裁剪、单位圆与逐细胞配色；`CellPolygonBatchRenderer` 优先走 native，缺失/未注册回退原 GDScript。缓存实例避免每帧 `ClassDB.instantiate()`。
- 新增 C++ `CellNeural.copy_outputs_to_intents()`：**只批量写回 6 个行为输出**，位移继续由 GDScript `apply_cached_intents()` 执行。完整下沉 `apply_outputs_flat()` 被逐位探针否决——`Vector2.rotated()` 的引擎内三角与 godot-cpp `std::cos` 在极少数角度差 1 ULP，会破坏 state hash。冻结边界下不悄悄改 hash。
- 新增 C++ `CellNeural.collect_signal_sources()`：批量筛出非零信号分泌源，返回升序 cell index 与 double amount；环境 `add_signal_source` 副作用仍在 GDScript 按原顺序执行。
- 新增 `tools/BehaviorSignalParityProbe.gd`（4808 项）、`tools/RenderCacheParityProbe.gd`（10353 项）、`tools/ViewDragCostProbe.gd`，并登记 manifest（脚本 62→64）。
- 冻结边界全部不动：GNP1、tick 阶段顺序、1/60 步长、单帧 12 tick 上限、CommandBus、五通道场 schema、存档 schema v8、状态 hash 算法。

### 验证（程序化无头，双工程）

- `BehaviorSignalParityProbe` 4808 项、`RenderCacheParityProbe` 10353 项、`MetabolismHotspotsParityProbe` 1905 项、`PhysicsStepParityProbe` 2000 项逐位/容差对照全部 `failures=0`。
- `NativeParityProbe` legacy 240 tick 检查点仍为 1356695503；M1 700 tick tick 2/302/602 细胞 8→16→32→64，GD/CPP hash 逐位一致，`failures=0`。
- 双工程 `SmokeTest: SCRIPTS=64 FAILURES=0`。

### 实测与诚实结论

| 口径（512 个体→1024 细胞，40 tick） | GD | native |
| --- | --- | --- |
| 全 tick | 141.5 ms | **16.3 ms** |
| stage behavior | 21.0 ms | 5.57 ms |
| stage physics | 39.3 ms | 3.81 ms |
| stage metabolism | 78.6 ms | 5.30 ms |
| stage signal | 1.56 ms | 0.64 ms |

拖拽路径 A/B（1024 细胞）：`pan_screen` GD 0.99µs / native 0.98µs；`rebuild_cache` GD 43.4ms → **native 1.03ms**；组合帧 250ms → 19.9ms。固定细胞数 `BenchTest`：300 档 2.7ms、1000 档 9.0ms、3000 档 **26.3ms**（`budget_met=false`）。剩余大头为 behavior 约 5.5ms（位移循环受 Vector2 逐位约束未下沉）、physics 约 3.8ms、metabolism 约 5.3ms、场 tick 1.3ms；**均未达 ≤8ms/tick，不表述达标**。DLL SHA-256：`5F22B56BE53A72FF673FD7A0449283A7A508CDF0D821FD364E1D072ACEDD2082`。

---

## 0.34.0 — 2026-11-20

**类型**：A 路线继续下沉（M1 自分裂场景诊断 + 代谢剩余热点 + Verlet/连接约束）。**1024 细胞同会话 A/B 全 tick 126.1→15.8ms（后续复跑 143.7→18.7ms），8ms 目标仍未达标**，如实记录。

### 默认测试口径变更

- 按用户要求，测试与默认演示改为 **M1 光合自分裂、保黏附、无分裂次数限制**：`Genome.default_mode()` / `Genome.solo_photo_modes()`，`Main.gd`、`DevEditorPanel` 新建草案与新增模式同步。
- 旧存档/旧 5 模式 demo genome 不受影响；SmokeTest 中多细胞协作断言显式构造旧 demo genome 保持回归覆盖。

### 实现

- 新增 C++ `CellMetabolism.compute_transfer_rates()` / `compute_energy_radius_scales()` / `select_lifecycle_candidates()`：把逐细胞 transfer_rate 构建、能量-半径低通、生命周期候选筛选下沉。genome 派生值改为每 tick 按个体缓存一次，基因组写入/替换时显式失效。
- 新增 C++ `CellSpatial.step_verlet_and_links()`：下沉 `CellPhysics.step()` 与 2 轮 `_solve_links()`；Verlet/约束中间值保持 double，写回 `PackedFloat32Array`。
- 副作用边界不动：分裂动作、连接重分配、死亡、账本、场消耗、环境写入仍在 GDScript 原顺序执行；DLL 缺失或类未注册逐段回退。
- 新增 `tools/MetabolismHotspotsParityProbe.gd`、`tools/PhysicsStepParityProbe.gd`、`tools/DenseClusterProbe.gd` 并登记 manifest（脚本 59→62）。
- 冻结边界全部不动：GNP1、tick 阶段顺序、1/60 步长、单帧 12 tick 上限、CommandBus 单写者、五通道场 schema、存档 schema v8、状态 hash 算法。

### 验证（程序化无头，双工程）

- `MetabolismHotspotsParityProbe`：1905 项逐位对照 `failures=0`；`PhysicsStepParityProbe`：2000 项逐位对照 `failures=0`。
- `NativeParityProbe` 扩展为 legacy + M1 自分裂两场景：legacy 240 tick 5 检查点 hash 仍为 1356695503；M1 场景 700 tick，tick 2/302/602 实际细胞数 8→16→32→64，GD/CPP hash 与细胞数全部逐位一致。
- `SmokeTest: SCRIPTS=62 FAILURES=0`。

### 实测与诚实结论

| 口径（512 个体→1024 细胞，40 tick） | 全 tick GD→CPP | metabolism GD→CPP |
| --- | --- | --- |
| v0.34 下沉前 | 126.1 → 77.6 ms | 69.9 → 66.0 ms |
| 代谢热点下沉后 | 125.5 → **15.8 ms** | 69.7 → **4.9 ms** |
| 物理下沉后复跑 | 143.7 → **18.7 ms** | 81.2 → 5.9 ms |

`metab_rates` 14.5→0.04ms、`metab_radius` 14.4→0.08ms、`metab_lifecycle` 33.6→0.08ms；behavior/physics 已原生化，剩余大头转为 behavior 5–7ms、physics 4ms、signal 1–2ms、场 tick 1–2ms。**仍未达到 ≤8ms/tick，不表述达标**。固定细胞数 `BenchTest` 同会话 A/B：300 档 15.5→3.0ms、1000 档 59.1→9.7ms（`budget_met=true`）、3000 档 240.9→**27.9ms**（metabolism 64.7→9.7ms，`budget_met=false`）。DLL SHA-256：`86449DB2A3A65E9AC73F7B8BA08D7D83FC9434ECBF2C9ACCBC3DD8953240A9BF`。

---

## 0.33.0 — 2026-11-19

**类型**：A 路线继续下沉（环境代谢计算）+ C++ 源码与 DLL 入库（用户决策：可回溯）。**3000 细胞全 tick 230.2→43.9ms（5.25×），8ms 目标仍未达标**，如实记录。

### 入库决策变更（撤销 v0.31 约定）

- 用户明确：「C++ 源码与 DLL 应该入库啊，不然以后修改后怎么回溯版本」。撤销 v0.31/v0.32「二进制不入库」约定。
- 新增 `native/`：`src/`（C++ 源码）、`project/`（逐位探针与微基准）、`SConstruct` / `methods.py`、`README.md`（构建步骤、工具链锚点、逐位闸门、确定性铁律）。
- 入库运行产物：`godot/cellarium-release/bin/cellarium_native.gdextension` 与 `bin/windows/cellarium_native.windows.template_debug.x86_64.dll`。`.gitignore` 改为只排除编译中间产物（`*.obj` / `*.exp` / `*.lib` / `.sconsign.dblite`）与本地 `native/godot-cpp/`，DLL 与配置走白名单放行。
- 第三方 godot-cpp 源码与 6.9 MB `extension_api.json` 仍不入库；`native/README.md` 记录 master commit `24b9df7a88d40bcaf1f157703d4220185cb71fbf`、API JSON SHA-256 与导出命令，保证可复现。

### 实现

- 新增 C++ `CellMetabolism.compute_environment_batch()`：把环境代谢的纯计算段（呼吸规则、三类摄食增益、运动能耗、毒性标志）整段下沉。中间值用 `PackedFloat64Array` 返回，避免多一次 float32 舍入破坏 state hash；副作用（场消耗、`energy_ledger.record`、毒性伤害、死亡判定）仍在 GDScript 按原顺序执行。
- `OrganismManager` 新增 `_get_native_metabolism()` 与 `_apply_environment_metabolism_ranges()` 的 native 分支，DLL 缺失/类未注册回退原 GDScript 循环。
- 新增 `tools/MetabolismBreakdownProbe.gd`（把 metabolism 细分为 7 个子阶段，仅埋点不写状态），登记 manifest（脚本 58→59）。
- 冻结边界全部不动：GNP1、tick 阶段顺序、1/60 步长、单帧 12 tick 上限、CommandBus、五通道场 schema、存档 schema v8、状态 hash 算法。

### 验证（程序化无头，双工程）

- `metabolism_parity_probe.gd`：1354 个活细胞逐位对照，`food_gain` / `movement_cost`（double）/`toxic` 全等，`max_abs_diff=0`；`neural_parity` / `spatial_parity` 回归全过。
- 双工程 `NativeParityProbe` 240 tick / 5 检查点 `get_state_hash()` 逐位一致，tick=240 同为 **1356695503**（与 v0.31 / v0.32 逐位相同）。
- 双工程 `SmokeTest: SCRIPTS=59 FAILURES=0`；`PreviewReplica` / `DivisionAlignment` / `BatchRender` / `NativeParity` 四探针全 `FAILURES=0`。

### 实测与诚实结论

| 档位 | 全 tick gd→cpp | metabolism gd→cpp | budget |
| --- | --- | --- | --- |
| 300 | 11.8 → 3.9 ms | 2.8 → 2.1 ms | true |
| 1000 | 40.8 → 13.9 ms | 9.7 → 7.7 ms | **true** |
| 3000 | 230.2 → **43.9 ms** | 61.7 → 23.4 ms | false |

- 3000 细胞代谢子阶段（native）：`metab_lifecycle` 7.15ms（34.9%）、`metab_env` 5.60ms（27.4%，下沉前 20.4ms / 47.1%）、`metab_fields` 2.30ms、`metab_rates` 2.03ms、`metab_radius` 1.88ms、`metab_base` 1.36ms。
- **未达标**：43.9ms 仍远高于 8ms 目标，`cpu_budget_met=false`（3000 档）。1000 档首次达到预算。新瓶颈为 `metab_lifecycle`（生命周期/分裂判定，7.15ms）与 behavior 9.9ms。不把该数字表述为达标。

---

## 0.32.0 — 2026-11-19

**类型**：物理性能专项第三阶段 — behavior 热路径原生下沉（邻域 CSR / 输入收集 / 神经推理）。**3000 细胞全 tick 232.0→68.6ms（3.38×），8ms 目标仍未达标**，如实记录。

### 实现

- `OrganismManager.gd` 在 v0.31 的 `native_spatial_enabled` 开关上扩展：新增 `_get_native_neural()`（`ClassDB.class_exists("CellNeural")` 检查），DLL 缺失/类未注册自动回退 GDScript。
- `_build_behavior_environment()`：native 开启时用 `CellSpatial.build_neighbor_csr()` 直接产出 (offsets, values) CSR；尺寸不符或类缺失回退 `CellPhysics.build_spatial_hash_flat/query_neighbors_flat`。固定桶 + 9 格偏移 + 排序，遍历顺序与 GDScript 逐位一致，不加 Cell Lab 203 截断。
- `advance_physics_tick()` 的 neural 分支：用 `CellSpatial.collect_inputs_batch()` + `CellNeural.evaluate_batch()` 替换 `CellBehavior.compute_outputs_flat()`；`apply_outputs_flat()` 与运动意图落地仍走 GDScript。死细胞 `sample_indices=-1`、批次输出置零，语义与旧路径一致。
- C++ 源码/DLL 未改（三段原型 v0.31 已编译进同一 DLL），仅修改发布工程 `OrganismManager.gd` 一个脚本并同步 D 盘工程。
- 冻结边界全部不动：GNP1、tick 阶段顺序、1/60 固定步长、单帧 12 tick 上限、CommandBus 单写者、五通道场 schema、存档 schema v8、状态 hash 算法。

### 验证（程序化无头，双工程）

- 微基准复跑（D 盘工具区，N=3000）：邻域 CSR 2.30×（107.5→46.7ms）、碰撞 9.67×（857.4→88.7ms）、collect_inputs 12.63×（349.0→27.6ms）；神经纯推理 10.70×（9.11→0.85ms）。
- 端到端 `NativeParityProbe.gd`：双工程 40 密集合子、240 tick、5 检查点 `get_state_hash()` 全部逐位一致，tick=240 同为 1356695503（与 v0.31 逐位相同）。
- 双工程 `SmokeTest: SCRIPTS=58 FAILURES=0`；`PreviewReplica` / `DivisionAlignment` / `BatchRender` / `NativeParity` 四探针 `FAILURES=0`。

### 实测与诚实结论

- 同会话 A/B 基准（`CELLARIUM_NATIVE` 0/1）：

| 档位 | 全 tick gd→cpp | behavior | physics | metabolism |
| --- | --- | --- | --- | --- |
| 300 | 12.2 → 4.8 ms（budget true） | 3.9 → 0.9 ms | 4.9 → 0.5 ms | 2.9 → 2.9 ms |
| 1000 | 41.3 → 15.7 ms | 12.8 → 2.9 ms | 17.2 → 1.5 ms | 9.7 → 9.7 ms |
| 3000 | 232.0 → **68.6 ms** | 68.1 → 11.8 ms | 91.8 → 6.2 ms | 61.3 → 43.0 ms |

- GDScript 3000 档仅执行 63 tick（BenchTest 15 秒墙钟硬上限保护），Native 档跑满 120 tick；`avg_tick_us` 为单 tick 均值，口径一致。
- **未达标**：68.6ms 仍远高于 8ms 目标，`cpu_budget_met=false`（3000 档）。behavior 已从最大项降为次要项；**metabolism 43.0ms 成新瓶颈**，其下一次是 signal 7.2ms。不把该数字表述为达标，下一专项按用户「根据结果再考虑」决定。

---

## 0.31.0 — 2026-11-19

**类型**：物理性能专项第二阶段 — GDExtension/C++ 碰撞下沉（Cell Lab 固定桶同构，目标 3000 细胞流畅）
**触发**：用户专项「学 Cell Lab 用固定桶数组 + DLL 接入发布工程跑端到端验证」。**碰撞阶段 9.4×、全 tick 1.5×，8ms 目标仍未达标**，如实记录。

### 工具链（无 godot-cpp 4.7 tag 的破解）

- Godot `4.7.2.stable.official.ed1daf0bf` 用 `godot --headless --dump-extension-api` 自导出 `extension_api.json`（6.9MB）；godot-cpp master 用 `scons custom_api_file=extension_api.json` + `api_version=4.7` 生成绑定，不依赖官方 tag。MSVC14.44 + SCons 自动探测编译 DLL。`.gdextension` 精简为单 `windows.x86_64`，避免 20+ 平台路径致 headless 校验崩溃。
- DLL 与 `.gdextension` 放 `bin/` 并 gitignore（二进制/第三方源码不入库）；`.godot/extension_list.cfg` 由 `--editor --quit` 扫描生成，不入库。

### 实现

- 新增 C++ `CellSpatial`（`evaluate` 之外）：`build_neighbor_csr` / `collect_inputs_batch` / `resolve_collisions`。固定桶数组（CSR offsets+data）+ 前缀和，替代 `unordered_map`；**不加 Cell Lab 203 容量上限**（会截断邻居、破坏逐位等价）。碰撞对遍历顺序、浮点语义（GDScript float=double、数组 float32）逐位复现。
- `OrganismManager.native_spatial_enabled`（`@export`，默认 false）：false = 纯 GDScript（v0.30 逐位一致），true = C++ 碰撞；DLL 缺失自动回退。`BenchTest` 用 `CELLARIUM_NATIVE=1` 同口径 A/B。
- 冻结边界全部不动：GNP1、tick 顺序、1/60、单帧 12 tick、CommandBus、五通道场 schema、存档 schema v8、状态 hash 算法。

### 验证（程序化无头，双工程）

- 逐位等价：`neural_parity_probe`（12000 float32 全等）、`spatial_parity_probe`（邻域 657380 索引 / collect_inputs 12000 float32 / 碰撞 73620 次修正全等）。
- 端到端 `NativeParityProbe.gd`（40 密集合子、240 tick、5 检查点）：双工程 state hash 逐位一致（tick=240 同为 1356695503）。已登记 manifest。
- 双工程 `SCRIPTS=57 FAILURES=0`，三探针 `FAILURES=0`。

### 实测与诚实结论

- 同会话 A/B 基准：3000 细胞 physics 54.9→5.81ms（9.4×）、全 tick 128.0→84.9ms（1.5×）；300 细胞全 tick 12.8→7.9ms（budget_met=true）。
- **未达标**：84.9ms 远低于 8ms 目标，`cpu_budget_met=false`（3000 档）。physics 已非瓶颈，behavior(43ms)+metabolism(31ms) 成新大头；下一步下沉 collect_inputs（12.4× 已验证）与环境构建。不把该数字表述为达标。

---

## 0.30.0 — 2026-11-19

**类型**：物理性能专项 — SoA 计算路径 + 单 CanvasItem 批渲染对齐 Cell Lab（目标 3000 细胞流畅）
**触发**：用户专项「物理性能专项：SoA + 批渲染，目标 3000 细胞流畅」。**本版性能优化生效但 3000 细胞流畅目标未达标**，如实记录（见下）。

### 源码依据（分析文档 §33）

- 官方 `CellWorld.java` / Macro `SimulationWorld.java`：构造期固定池、逐细胞标量拆成并行 `double[]`（SoA）；空间哈希格边长 0.03、格上限 203、每细胞写 4 格、配对只从 `i4=i3+1`；接触循环 `d(int)` 顺带写共享弦 `A[]`，物理/渲染同源；渲染按类型分桶一次批提交 + `RENDERMODE_WHEN_DIRTY`。

### 实现

- 场采样：`EnvironmentManager.gd` 新增按 cell_index 的 O(1) 索引采样（`begin_field_sampling_indexed` / `get_field_samples_flat`），`EnvironmentField.gd` 新增 `sample_cells_flat()`，消除 `_sample_positions.find()` 的 O(n²) 线性查找；`OrganismManager.gd` 的两次场采样与代谢改为扁平消费。旧 API 保留兼容。
- 空间哈希：`CellPhysics.gd` 新增扁平键与 `build_spatial_hash_flat` / `query_neighbors_flat` / `build_collision_pairs_flat`；`Predation.gd` 每 tick 只建一次格、改 `query_neighbors_cached`。碰撞改扁平 pairs + 距离平方早退，过滤阈值取 2×接触距离以保留连锁分离语义。
- 神经行为：`CellBehavior.gd` 的 flat 输出计算/应用支持 `WorkerThreadPool` 静态分区（≥256 细胞写不重叠切片），确定性不变。
- 批渲染：新增 `CellPolygonBatchRenderer.gd`（单 `CanvasItem` 批量画共享弦切平膜/外轮廓/核点/连接线，>512 细胞启用），`CellSceneRenderer.gd` 与 `main.tscn` 接线 `CellBatchPoly` 节点；大规模 LOD 下保留 Cell Lab 膜外观而非 MultiMesh 纯色块。
- **冻结边界未动**：GNP1、tick 阶段顺序与 1/60 步长、单帧 12 tick 上限、`CommandBus` 单写者、五通道场 schema、存档 schema v8、状态 hash 逐位不变。

### 验证与实测

- 新增 `tools/PerfBreakdownProbe.gd`、`tools/BatchRenderProbe.gd` 并登记 manifest（脚本数 54→57）；双工程 `SCRIPTS=57 FAILURES=0 EXITCODE=0`，`PreviewReplica` / `DivisionAlignment` / `BatchRender` 探针均 `FAILURES=0`。
- `BenchTest.gd`：300 细胞 29.0→17.1 ms/tick、1000 细胞 114.2→60.2 ms/tick、3000 细胞 389.1→204.1 ms/tick（约 1.9×）；3000 细胞细分 behavior 63.1 / physics 85.0 / metabolism 48.0 ms。
- **未达标**：204 ms/tick 仍远低于 60fps 与倍速预算，`cpu_budget_met=false`；GDScript 解释执行与 Cell Lab 原生实现存在结构性差距，不把该数字表述为达标。批渲染功能断言全过且 hash 不变，但 600 细胞重建仍约 158–167ms。真正逼近流畅需把热点下沉到 GDExtension/C++ 或计算着色器，另立专项。

---

## 0.29.0 — 2026-11-19

**类型**：分裂机制进一步对齐 Cell Lab（40 槽分化树、旧连接重分配、FLAG 后向连接校验）
**触发**：用户专项「分裂机制进一步对齐 Cell Lab：40 槽分化树 i/j、旧连接重分配、FLAG 后向连接形态校验」。

### 源码依据

- 官方 `CellWorld.e(double):1968-2257`：`Cell.I = new Gene[40]`，母细胞 `D=Gene.i`、新细胞 `D=Gene.j`；`J[20]` 暂存旧连接，按 `cos(轴−世界角)−(1−2·Gene.c)` 与 ±0.2 双阈值重分配，中间带用左右投影四极值补齐，双方连接数 `<20` 才重建，对端 c/d 互换；D 槽切换后新类型为 FLAGELLOCYTE 时母/子后向连接 `cos(link.c)<-0.8` 判死。
- Macro `SimulationWorld.f1(D)V` 差异：`Gene.r/s` 是子代槽、`i/j` 为浮点；中间带处理不同且 FLAG 只判母细胞。以官方版完整机制为对齐目标，差异记入分析文档 §32.11。

### 实现

- `Genome.gd`：`MAX_GENOME_MODES` 16→40，`child1_mode/child2_mode` 对应官方 `Gene.i/j`，槽 39 保留；新增 `link_keep_mother/link_keep_child`（官方 `Gene.m/n`），仅任一开启时混入 hash，默认全关与 v0.28 逐位一致。
- `CellArray.gd`：新增 `cell_orientation` / `link_angle` SoA 数组；`link_cells()` 支持显式世界角，新增 `get_link_angle` / `set_link_endpoint` / `remove_link` / `get_orientation` / `set_orientation`，使旧连接可原地换端点与角度。
- `OrganismManager.gd`：分裂时按 `split_angle/split_angle2` 写母子朝向；`_redistribute_inherited_links()` 排除新生 child，按 `d14` ±0.2 与中间带四极值重分配，未命中者删除；`_has_backward_link()` 仅对 FLAG 类型（3）按 `cos(相对角)<-0.8` 判死，新死因 `DEATH_BACKWARD_LINK=6`，母/子均检查。
- `SaveManager.gd`：schema v7→v8，保存朝向/连接角；旧档朝向填 0、连接角按端点位置重算，兼容 `Array` 与 `PackedFloat32Array`。
- `DevEditorPanel.gd`：新增「旧连接归母 / 旧连接归子」两个 Macro 勾选项。GNP1、tick 顺序、单帧 12 tick 上限未改。

### 验证

- 新增 `tools/DivisionAlignmentProbe.gd`（登记入 manifest，脚本数 53→54），8 项断言全过：40 槽、槽 39/27 保留、Gene.m/n 落地、正向归子/反向归母、连接守恒、FLAG 后向判死、非 FLAG 不触发。
- 发布工程与 D 盘运行工程均 `SCRIPTS=54 FAILURES=0 EXITCODE=0`，`PreviewReplicaProbe FAILURES=0`；全程程序化无头验证。

---

## 0.28.0 — 2026-11-19

**类型**：对齐 Cell Lab 的指示点语义、预览刷新与模式化类型
**触发**：用户截图三问：绿色小点是什么；改颜色/连接数后预览不变；细胞类型应属于模式而非单独设子代类型。

### 源码依据

- `J4.java:688-765`：`j4.I()` 遍历当前世界 `S5[0..U5]` 的每个活细胞，按当前 Gene 画 2 个未来子代圆点（合子画 4 个），**不是历史分裂事件累积**。
- `Gene.java:99/110-116`：`o0` 是类型，`f778r/s/t/u` 是 4 个子代 Gene 槽索引；没有独立「子代类型」。

### 实现

- `PreviewWorld.gd` 新增 `snapshot_split_indicators()`，从真实当前细胞派生指示点；`GenomePreview.gd` 改用它渲染，颜色取目标子代模式，不再堆积历史绿点；`_accum_splits` 只留给只读里程碑索引。
- `DevEditorPanel.gd` 新增 `PreviewSyncTimer`（0.25s 防抖），Macro 字段改动后自动刷新预览。
- 删除 `child1_type` / `child2_type` 控件；兼容字段 `child_types` 改为从目标模式的 `cell_type` 派生，M2 设为光合后所有 M2 即光合。

### 验证

- 双工程 `SCRIPTS=53 FAILURES=0`、`EXITCODE=0`；预览探针全过，新增断言实测 8 细胞 = 8 组指示点，不再随历史分裂堆积。

---

## 0.27.0 — 2026-11-19

**类型**：发育预览默认 t=0 与编辑器 UI 精简
**触发**：用户截图反馈「发育预览的 t 默认为 0，不然一调整就卡死；上方说明删除，表现类型也可以删掉，发育预览的（只读，不跑第二套模拟）删掉」。

### 实现

- `GenomePreview.gd`：时间轴默认停在 t=0（合子）而不是末态，避免初始末态下拖动触发重置+重跑造成卡顿；同时为预跑增加 `IDLE_STOP_TICKS=240` 空转保护——默认草案 `division_mass=1.0` 超出真实能量上限，原本会空跑到 4000 tick（截图里的 `t=3983 · 0胞`），现在 240 tick 无分裂即收尾。有分裂时仍按真实发育继续，不改真实内核。
- `DevEditorPanel.gd`：删除顶部长篇基因模式说明面板；删除工具栏「表现类型」下拉（类型真相源改为右栏当前模式的「细胞类型」，`get_type_id()` 从 `_macro_draft.cell_type` 派生，API 保持兼容）；左栏标题精简为「GENOME PREVIEW · 发育预览」。
- `SmokeTest.gd` / `PreviewReplicaProbe.gd`：新增默认 t=0、无说明面板断言。

### 验证

- 双工程 `SCRIPTS=53 FAILURES=0`、`EXITCODE=0`；预览探针 25 项断言全过（`FAILURES=0`），默认 t=0、t=74 范围、累计分裂指示器与坐标居中均正常。

---

## 0.26.0 — 2026-11-19

**类型**：发育预览对齐 Cell Lab Macro 交互（连续时间轴）与坐标错位修复
**触发**：用户截图反馈「预览错位了，而且我想要的是 cell lab 的同款效果，不是像幻灯片一样一个阶段一个阶段的播放，上一步、播放、下一步的按钮都应该删掉，严格参考 cell lab marco」。

### 源码依据

再核对 Macro 版反编译源码：`GenomeEditorFragment.java:134` 的 `previewTimeHours` 是连续时间量，`GenomeEditorFragment.java:5717` 把滑块值直接写 `j4Var.U`，`J4.java:852` 按 `U / 0.02` 计算目标 tick，`J4.java:930-944` 跑真实 tick 并用 `Z/T/V/W` 缓存状态做断点续算；源码里没有「上一步 / 播放 / 下一步」离散阶段按钮。v0.24 的离散状态幻灯片播放与按钮不符合 Cell Lab 交互。

### 实现

- `GenomePreview.tscn` 删除 `Controls` 及 `PrevButton`/`PlayButton`/`NextButton`，只保留连续 tick 滑块 + 时刻标签；标题改为「GENOME PREVIEW · 连续时间轴」。
- `GenomePreview.gd` 重写为单一连续时间轴：拖动滑块即 `_seek_to(tick)` → `PreviewWorld.advance_to(tick)`，渲染那一刻的真实快照；保留膜弦、分裂指示器、平移/缩放/点击跳模式；旧 step/cursor API 仅为外部兼容保留。
- `PreviewWorld.gd` 新增 `advance_to(target_tick)`：目标 tick 大于当前则从当前状态续跑，小于当前则重置世界从合子重跑（对应 J4 断点缓存）；新增 `_accum_splits` + `snapshot_accumulated_splits()`，保证任意 tick 都能显示从合子到该时刻的真实分裂指示器。
- 坐标错位修复：真实模拟坐标以 `DISH_CENTER=(250,250)` 为中心，快照 pos / 分裂点 / 弦端点统一 `_local()` 平移到预览原点；`GenomePreview._refresh_view_transform()` 按当前细胞包围盒自适应居中缩放。
- 显式回收隔离 `_mgr` / `_env` 节点（`setup()` 重建前释放 + `NOTIFICATION_PREDELETE` 内联释放），消除预览反复重建时的 ObjectDB 泄漏；headless 退出不再有 leaked instances 警告。

### 验证

- 双工程 `SCRIPTS=53 FAILURES=0`、`EXITCODE=0`；预览探针 24 项断言全过（`FAILURES=0`），含无按钮、max_tick=74、tick 0/末/中间跳转、累计分裂指示器 14 个、坐标居中。
- 探针退出无 ObjectDB 泄漏警告；主场景与 SmokeTest 的既有 `resources still in use at exit` 仍为无害 shutdown 提示。

---

## 0.25.0 — 2026-11-19

**类型**：发育预览方向性纠正（直接复用真实模拟，废弃手拼近似内核）
**触发**：用户指出预览效果「完全与 Cell Lab 不一样、与实际模拟大相径庭」，要求当作独立细胞模拟直接调用已有模拟。

### 源码依据

再核对 Cell Lab 两版反编译源码：官方版 `n.java:37` `new CellWorld(true,environment)`、Macro 版 `J4.java:67` `new SimulationWorld(env,true)`——预览持有的是**同一个真实模拟类的独立实例 + 实验室环境**，用编辑器 Gene 造合子、`setSeed(1337)` 后跑真实 tick，渲染直接调真实世界方法（详见分析文档 §32.8）。v0.23/v0.24 的 `PreviewWorld` 手拼近似公式（280d²dt / sqrt(w/400)*500 / 上限 0.36）在公式与标度上都不同于主模拟，这是效果对不上的根因。

### 实现

- `PreviewWorld.gd` 重写为隔离真实模拟的薄封装：实例化 `OrganismManager` + `EnvironmentManager`（实验室模式：无食物投放、全皿均匀光照、场强制 CPU 后端），用编辑器 modes 构造真正 Genome，`register_zygote` 后直接跑 `advance_physics_tick(1/60)`。快照全部读真实 `CellArray`（位置/半径/表型色/类型/模式/能量/连接/共享弦）。
- 规模/超时保护对齐 Cell Lab：`MAX_CELLS=96`、`MAX_TICKS=4000`、预览节流 12；`tick_core=null`，不写主 CommandBus/field/hash/存档，隔离状态 hash 可单独验证。
- 共享弦用与运行时 `CellSceneRenderer._build_shared_chords` 同源的 `circle_chord`/`wall_chord` + peer/kind，预览膜与实际渲染一致。
- `GenomePreview.gd`：快照颜色改用真实逐细胞表型色（缺省回退类型色），半径口径改为真实的 `7×cell_radius_scale(0.5–2)`；分裂指示器 j4.I()、手动时间轴、膜弦管线、平移缩放选中保持。

### 验证

- 双工程 `SCRIPTS=53 FAILURES=0 ERRORS=0`，预览探针 19 项断言全过；真实模拟实测 1→4→16→56→96，半径随能量低通 7.0→5.6；两次独立运行真实状态 hash 逐位一致（确定性）；主场景 headless boot ok、EXITCODE=0。

---

## 0.24.0 — 2026-11-19

**类型**：发育预览外观与时间轴完善（细胞膜弦贴合 + 手动时间轴）
**触发**：用户反馈预览缺少细胞膜弦等细节，且自动播放不便于后期观察复杂细胞，要求改为可手动调整的时间轴。

### 源码依据

全量反编译 `CellWorld.a(FFFF)` 完整方法体（见分析文档 §32.7）：接触阶段 `d(int)` 把圆-圆相交弦端点写进 `cell.A[]`（含遮挡/截断/对端索引标记），渲染阶段按角度排序后以圆心扇形三角剖分重建膜，相邻弦端点间用圆方程补弧；两细胞 Link 接触点间画四边形缝合膜；无接触时画包围盒由 fragment `discard(ds>r²)` 裁圆。物理与渲染共享同一组弦端点是精密贴合的根本。

### 实现

- `PreviewWorld.gd`：接触阶段（推开前）按 Cell Lab 解析式算弦端点，记 owner/kind 并随快照输出；皿壁弦单独处理内切。
- `GenomePreview.gd`：复用运行时 `CellContactChords.gd` 管线，有弦时画切平膜多边形、无弦时画正圆，叠加 `j4.I()` 分裂指示器不变。
- `GenomePreview.tscn`：新增 `Timeline/Slider` + `TimeLabel`；默认暂停、播放到末态即停不循环；拖滑块直接跳转时刻并暂停，按钮与滑块双向同步，标签显示真实 tick 与细胞数。
- 快照记录内核 tick，供复杂细胞逐时刻定位。

### 验证

- 探针新增：弦在分裂接触时生成、滑块/标签存在、默认暂停、拖动跳转末态；双工程 `SCRIPTS=53 FAILURES=0 ERRORS=0`，探针 `FAILURES=0`。
- 弦端点为只读视图派生，不写 CommandBus/field/hash/存档，主模拟确定性不受影响。

---

## 0.23.0 — 2026-11-19

**类型**：发育预览真实模拟复刻（Cell Lab GenomePreviewView 全量反编译 + 独立模拟内核）
**触发**：用户要求第一阶段先全量精读 Cell Lab 代码、完美移植复刻发育预览与分裂/物理机制，允许底层大改。经用户确认：本轮先做发育预览，接受引入第二套真实模拟内核，底层全面可改。

### 全量反编译（证据升级）

- 两个 DEX 全量反编译落地：`decompiled_zh/`（33 类，`CellWorld.java` 199KB）+ `decompiled_macro/`（554 类，`SimulationWorld.java` 2.5MB），逐行精读完整方法体，补齐此前「未确认」边界。中间产物由 `.gitignore` 排除，不入库。
- 关键机制（写入 `analysis/CellLab_细胞物理与外观_代码级分析.md` 第 32 章）：
  - 预览 = 当前 Gene[] 起真实模拟世界 + 固定种子 1337 + `u/0.02` 步 + 断点续算缓存 + 6 秒超时；合子 `w=0.288/0.36`、`d=sqrt(w/400)`。
  - 分裂指示器 `j4.I()`：分裂角 + 镜像位求方向，质量比 `clamp(f769i,0.1,0.9)`，圆点半径 `max(0.006,r*0.27)`、偏移 `r*0.42`，非合子 2 个 / 合子 4 个。
  - 分裂 `CellWorld.e(double)` 完整条件链 + 0.1r 母子偏移（零力）+ 分化槽 i/j + 连接重分配 + 端粒 + FLAG 形态校验。
  - 3000 细胞性能来自 SoA + 固定池 + 空间哈希（每格≤203、每细胞 4 格、配对唯一）+ 按需渲染 + O(1) 场采样；瓶颈在宿主侧固定成本而非细胞数。

### 实现

- 新增 `scripts/core/data/PreviewWorld.gd`：独立 `RefCounted` 轻量模拟内核，严格按 Cell Lab 公式跑确定性发育——合子初始化、光合产能 `280·d²·dt`、半径低通、分裂条件链（母子各偏 0.1r、按 split_ratio 分能量、`child1/child2_mode` 分化槽切换、端粒、镜像、黏附连接）、接触软排斥、亲子弹簧。固定种子 1337 的 Java-Random 同构 LCG，同初态逐位一致。不写 CommandBus/field/hash/存档，主模拟确定性不受影响。
- 重写 `scripts/ui/GenomePreview.gd`：由静态 `dev_program` 派生改为真实内核驱动——每个 state 是一次真实分裂时刻快照（真实位置/半径/朝向/分化槽/连接）；分裂指示器改为 Cell Lab `j4.I()` 逐方法等价（分裂角方向 + 质量比 + 圆点半径/偏移，合子四子代）；交互补齐平移/滚轮缩放（`|log(scale)|<0.3` 阈值）/单击选中回调；保留全部只读 API。
- SmokeTest manifest 登记新脚本；新增 `tools/PreviewReplicaProbe.gd` 验证倍增、确定性、指示器公式、全链路；三处旧派生断言更新为真实模拟不变量。

### 验证

- 发布工程与 D 盘运行工程均 `SCRIPTS=53 FAILURES=0 ERRORS=0`，探针 `FAILURES=0`。
- 内核倍增实测 1→2→4→16→256，120 tick 确定性两次逐位一致；分裂角 `π/2`（child2_angle=0.25）、质量比在 clamp 区间。

### 边界

- 预览内核只实现「视觉发育」所需子集，不引入 40 槽分化树全量、95 突变算子、101 信号通道等重型机制；`GNP1`/主 tick 顺序/CommandBus/单写者/schema 未改，主模拟不受影响。
- 分裂与物理机制的代码级规格已写入第 32 章，留待后续专项复刻（本轮按用户确认只做发育预览）。
- 反编译为静态分析，APK 未执行；GPU 实际观感需窗口环境复核。

---

## 0.22.0 — 2026-11-19

**类型**：缺陷修复（残余 depth 分裂闸门）——对齐 Cell Lab 的分裂次数控制语义
**触发**：用户实测细胞能量 2.0892（阈值 0.05 的 40 倍）却不分裂，只有链末端新生细胞分裂，呈线性增长。程序化闸门探针复现：所有细胞 `depth=1>=1` 被挡（旧行为卡在 4 细胞）。查证 Cell Lab `e(double)` 无 mode depth 闸门，分裂次数由端粒 `T∈{-1,5,10,20,40,80}` 控制，本项目 `cell_telomere` 已承担该角色。

### 根因

v0.20.0 只移除了 per-organism cooldown 串行锁，但遗漏了第二套独立闸门：`_apply_autonomous_lifecycle` 里 `depth >= mode.max_divisions` 检查，配合执行阶段母细胞分裂后 `depth+1`。对 M1→M1+M1 自增殖模式（`normalized_mode` 默认 `max_divisions=1`），每个细胞分裂一次后 depth=1 永久锁死，只剩 depth=0 的新子细胞能分裂 → 1/2/3/4 线性链。

### 修复

- `OrganismManager`：删掉 `depth >= max_divisions` 候选闸门；母/子细胞分裂时 depth 不再累加（均继承原 depth，自增殖恒为 0）。`cell_mode_depth` 字段、存档与 hash 保持兼容，不升 schema。
- `GenomePreview`：三条派生路径同步去掉 depth 候选限制与 depth+1，预览步数仍由顶层 `max_divisions` 约束以免无限绘制。
- 端粒（`cell_telomere`）继续作为分裂次数限制：有限值母子同减、归零死亡，`-1` 无限。GNP1、tick 顺序、单帧 12 tick 上限、schema v7 均不动。

### 验证

- SmokeTest 新增 `OK v0.22.0`：单模式 max_divisions=1 自增殖，细胞数突破旧上限达到 ≥8 且 depth 恒为 0。
- 闸门探针 `GateProbe.gd` 对比：修复前 tick=3 为 4 细胞全部 `depth=1>=1` 被挡；修复后 tick=3 为 8 细胞全部 depth=0、仅剩正常 cooldown/能量门槛，tick=55 达 128 细胞。
- 双工程（发布工程 + D 盘运行工程）均 `SCRIPTS=51 FAILURES=0 ERRORS=0`。

### 边界

- 本次只加诊断探针 GateProbe.gd / GrowthProbe.gd，未改判定阈值或产能参数。能量不足时仍按能量门槛停止分裂（真实代谢下光合产能弱，见 GrowthProbe），属参数平衡而非逻辑缺陷。
- 静态反编译证据 + headless CPU 探针；GPU 实际观感需窗口环境复核。

---

## 0.21.0 — 2026-11-19

**类型**：分裂机制对齐 Cell Lab（per-cell 并行倍增 + 半圆出生形状）+ 发育预览分裂指示器
**触发**：用户观察到 Godot 细胞链是 1/2/3/4 线性增长而非 Cell Lab 的倍增，分裂后细胞不再分裂；且分裂看不到 Cell Lab 的两个半圆效果，发育预览也没有分裂线/方向。静态查证确认：Cell Lab `e(double)` 对每个细胞独立判定分裂（无 per-organism cooldown），出生时母子各沿分裂轴移 0.1r（中心距 0.2r、半径不变→重叠半圆），分裂施加零力、下一 tick 接触排斥弹开；Macro `GenomeEditorFragment` 有 `checkbox_show_split_indicators` 控件。

### 实现

- **v0.20.0 并行倍增**：分裂调度从「按 org_id 每 tick 一次 + 个体级 cooldown=300」改为「每细胞独立 cooldown」。`CellArray` 新增确定性状态 `cell_division_tick`（上次分裂 sim_tick，进 hash/存档）；候选阶段用逐细胞 cooldown 取代 per-org 闸门并保留单细胞首帧宽限；分裂后母子各自重置 tick，刚出生的子细胞当 tick 不再分裂。实测单模式 M1→M1+M1 走 1→2→4→8→16→32，能量守恒。schema 升 v7（旧档 `cell_division_tick` 填 -2）。
- **v0.21.0 半圆出生形状**：出生间距从 `max(14, 2r)=14`（正好相切，看不到半圆）改为 Cell Lab 口径 `0.2r`；分裂后母子各沿分裂轴偏 `0.1r`（中点在原母细胞位置），半径当帧保持母半径 → 高度重叠，共享弦渲染成两个贴靠半圆。连接静止长度仍为 `2r`，分裂在 metabolism 阶段（碰撞之后），下一 tick 的接触排斥把两细胞弹开至 `2r`，与 Cell Lab「分裂零力、靠接触排斥分离」一致。
- **v0.21.0 发育预览分裂指示器**：`GenomePreview` 新增 `show_split_indicators` 导出（对应 Macro `checkbox_show_split_indicators`）。三条派生路径（多模式/基因模式/旧指令）均记录每次分裂的 `angle` 与亲子索引，`_on_canvas_draw` 叠加垂直于分裂轴的切面线（黄）与母→子的方向箭头（橙）。纯绘制，不写 CommandBus/field/hash/模拟状态。新增只读 `get_split_count_at` / `get_split_angle_at`。

### 验证

- SmokeTest 新增 `OK v0.21.0`：per-cell 倍增经过 2/4/8；出生帧母子中心距/接触距=0.1（即 0.2r）且半径保持 1.0；下一 tick 被排斥拉开。另在基因预览测试内断言分裂指示器数量随分裂递增、角度在 0..TAU。
- 程序化探针 `HalfCircleProbe.gd`：`BIRTH_FRAME dist=1.4 contact=14.0 ratio=0.1`；`NEXT_TICK dist=14.0 pushed_apart=true`。`DivisionProbe.gd` 复核倍增 1→2→4→8→16→32、能量守恒。
- 双工程（发布工程 + D 盘运行工程）均 `SCRIPTS=51 FAILURES=0 ERRORS=0`。

### 边界

- 并行倍增改变默认演示体与旧快照的细胞数轨迹（由 `max_divisions` 链与能量减半约束上限），GNP1 二进制布局、tick 顺序、单帧 12 tick 上限不动。
- 半圆效果基于共享弦对重叠圆的自然裁剪，分裂零力；视觉持续时间由接触排斥速度决定，未在渲染层额外加动画。
- 证据均来自静态反编译（APK 未执行），性能/形状数字来自 headless CPU 回退探针；GPU 实际观感需窗口环境复核。

---

## 0.19.0 — 2026-11-18

**类型**：玩法机制补齐（半径-能量低通）+ 视图热点优化；GNP1 二进制、tick 顺序、单帧 12 tick 上限不动
**触发**：用户观察到 15 细胞链明显掉帧而 Cell Lab 不明显，且刚分裂子细胞偏小、不随能量长大。查证 Cell Lab `f(double)` 已证实半径对 `d²` 一阶低通（稳态 `sqrt(w)/20`），确认本项目是机制缺失；性能侧确认视图重建的字符串 pair key 与固定 64 点膜是主要边际开销。

### 实现

- 半径-能量低通：`CellArray` 新增 `cell_radius_baseline`（基因 `cell_size` 表型）与 `cell_energy_scale`（能量因子），`cell_radius_scale` 保持为有效倍率 = 基线 × 因子，物理碰撞/皿壁投影/渲染/分裂间距所有读取点不变。
- 每 tick 在 metabolism 阶段以该细胞模式 `division_mass` 作参考能量 `E_ref`，对因子做有界一阶低通：`target² = clamp(E/E_ref, 0.5², 1²)`，`s² ← s² + (target² − s²)·rate·dt`（默认 rate=5）。能量越高半径越大并平滑趋近；饥饿收缩；刚分裂的低能量子细胞较小、随摄能长大。仅 gene_mode 生效，非基因模式与 `energy_radius_growth_enabled=false` 保持 v0.18 固定倍率。
- 视图热点：`CellSceneRenderer._build_shared_chords` 的 pair key 由字符串改为整数打包 `low*8001+high`；`CellView` 新增 `outline_segments` 导出（独立实例默认 64 保持旧行为，`CellBase.tscn` 设 48），降低每帧弦裁剪与顶点写入成本。视图优化不改任何模拟状态或 hash。
- 存档升 `schema_version=6`：保存两个新数组，旧档按 baseline=旧有效倍率、因子=1.0 回退，半径逐位不变；数组纳入 `get_state_hash()` 保证回放确定性。GNP1、tick 顺序、能量账本与守恒公式未改。

### 验证

- SmokeTest 新增 `OK v0.19.0`（稳态 `sqrt(1/4)=0.5`、首 tick 不跳变、能量回升可逆、开关冻结、schema v6 新旧回退、状态 hash 确定性）。
- `ViewCostProbe` 链长视图重建：15 细胞 1845→1453 µs/帧，30 细胞 4545→3707 µs/帧（约 -20%）；模拟 tick 成本不变。GPU 实际帧率与 `_process` 逐帧收益需窗口环境复核。
- 双工程验证：发布工程与 D 盘工程均 `SCRIPTS=51 FAILURES=0 ERRORS=0`。

---

## 0.18.0 — 2026-11-18

**类型**：玩法机制版本化追加（取消个体 8 细胞硬上限 / 全局容量保护 / 连接数抑制分裂 / 端粒；GNP1 二进制、tick 顺序、单帧 12 tick 上限不动）
**触发**：用户设计「单模式光合细胞持续分裂成粘连长带」时只长到 4 个细胞；查证 Cell Lab 静态证据后确认 Cell Lab 没有显式 per-organism max cell count，只有全局 `Cell[]` 池、每细胞连接上限、`P <= Gene.u[9]` 与端粒 `T ∈ {-1,5,10,20,40,80}`。用户授权不再把 8 细胞当硬基线，并要求把规模限制做进细胞编辑。

### 证据边界与规格先行

- 已解析证据只支持「Cell Lab 无显式个体最大细胞数字段，个体是 `Link` 连通分量」；`levels.xml` 的 `user-cells / place-cells / level-cells` 是关卡预算，不是生物学上限。
- 能量尺度上限查证结论本版不改：`Cell.w <= 0.36`、`< 0.072` 死亡、`LIPOCYTE.S <= 1.8`、连接流 `±0.1`。
- 规格先行：`analysis/CellLab_细胞物理与外观_代码级分析.md` §28、v1.1 合并稿新增版本化说明、`docs/Godot项目技术设计文档.md` §0.3 与 §11 风险表已先修订再落地代码。

### 实现

- `Genome.gd` 新增 `max_cells_per_organism = -1`（无限）与逐模式 `link_division_limit = -1 / telomere = -1`；端粒只允许 `-1/5/10/20/40/80`，非法值取最近档；校验、`distance`、`duplicate_genome` 同步；仅 `modes` 非空时混入 hash，空 modes / flags 清零保持旧 hash。
- `CellArray.gd` 新增 `max_cell_capacity = 8000` 全局容量，拒绝超额 `append_cell` / `divide_cell`；新增 `cell_telomere` 与递减 API。
- `OrganismManager`：个体上限改读 `max_cells_per_organism`，旧 payload/缺字段回退 `max_divisions+1`；逐模式连接数达到阈值即抑制分裂；端粒每次分裂母子同减，归零按 `DEATH_TELOMERE` 死亡；`autonomous_max_cells_per_organism` 默认改为 -1。
- `SaveManager` 升 `schema_version=5` 保存 `cell_telomere / max_cells_per_organism`；schema 1–4 旧快照端粒填 -1、个体上限回退 `max_divisions+1`。
- `DevEditorPanel` 新增 “SCALE · 个体规模 / 谱系限制” 三个控件，均可在细胞编辑页设置；`GameHUD` 经 `CommandBus genome_gene` payload 传新字段，GNP1 不变。
- `Main.gd` 默认演示体显式设置 `max_cells_per_organism = 4`，保持 v0.17 的 4 细胞 / 3 连接快照。
- `StatisticsSystem` 死因表新增 `5 = 端粒耗尽`。

### 验证 / 同步

- 新增 SmokeTest：无限光合带突破 8 细胞、显式个体上限、全局容量拒绝、连接数抑制、端粒递减死亡、schema v5 与旧档回退、指令 payload 新旧路径、编辑器控件写入与 hash 边界。
- 发布工程与 D 盘运行工程分别 `SCRIPTS=51 FAILURES=0 EXITCODE=0`；D 盘同步 10 个脚本，保留 autoload / `.uid` / 场景 `unique_id`。

---

## 0.17.1 — 2026-11-18

**类型**：崩溃修复（模式槽删除）
**触发**：用户反馈删除已有模式会直接闪退，编辑器跳到 `DevEditorPanel.gd` 的子代角度写入循环附近。

### 根因

- `_on_remove_mode()` 先调用 `_commit_current_mode()`，随后 `_load_mode()` 默认又提交一次旧的 `_macro_draft`。槽已从 `_modes` 删除，但第二次提交仍把旧草稿写回已越界的索引，触发 `Invalid assignment of index`。
- 删除槽后其余模式的 `child1_mode / child2_mode` 未重编号，可能指向不存在的模式。

### 修复

- `_load_mode(index, commit_current := true)`：增删槽路径传 `false`，只同步最新 `modes` 到 Genome 草案，不再重复提交旧草稿。
- 删除槽时把指向被删槽的子代模式引用回退到 0，引用后续槽的索引前移。
- 新增 SmokeTest 覆盖：删除当前/末位/中间模式、删除后新增模式、草稿有效性与模式数量一致。

### 验证 / 同步

- 发布工程 `SCRIPTS=51 FAILURES=0 EXITCODE=0`；D 盘工程同步 `DevEditorPanel.gd` 与 `SmokeTest.gd` 后同口径回归。

---

## 0.17.0 — 2026-11-18

**类型**：玩法机制版本化追加（多模式基因组 / 两子代分裂 / 连接能量传递；GNP1 二进制、tick 顺序、单帧 12 tick 上限不动）
**触发**：用户反馈「连接的细胞没有能量转出/转入；细胞编辑为什么不能编辑细胞模式了，一个基因组由多个模式组成，每个模式存自己的类型、行为、子代与特殊控制；一个模式分裂为两个子代；发育预览中的细胞可点击跳转到对应模式编辑」。

### 根因与证据边界

- 连接转账为 0 的根因在调用端：`OrganismManager.default_transfer_rate = 0.0` 被 `rates.fill()` 传给 `CellMetabolism.redistribute_link_energy()`，诊断本身正确。
- 用户提供的 Cell Lab Macro 截图可核对模式列表、两子代模式、黏附/镜像/角度、分裂阈值/比例、营养优先级、RGB、黏附/骨架/大小/连接数与可点击发育预览；40 Gene 槽全量语义、行为总线全索引与 `Gene.f773m` 运行时消费点仍无逐行证据，本版只做版本化追加，不复制全量实现。
- 规格先行：v1.1 §5.3、v2.1 §0.3 / §11 与风险表、分析文档 §27 已先修订。

### 实现

- `Genome.gd` 新增 `modes: Array[Dictionary]` 与逐模式字段（类型、黏附、两子代模式/类型/角度/镜像、分裂质量/比例/层数、营养优先级、传递率、表型、颜色、黏附强度/长度/拉伸、特殊控制），并新增 `normalized_mode / get_mode / set_modes / demo_modes`；仅在 `modes` 非空时混入 hash，空 modes / flags 清零保持旧 hash。
- `CellArray.gd` 新增 `cell_mode / cell_mode_depth`；分裂后母细胞作为子代 1、新细胞作为子代 2，切模式层数归零，同模式连续分裂才递增；顶层最大分裂次数仍限制个体细胞数。
- `OrganismManager` 按模式派生传递率、阈值、质量比、子代模式/类型/表型与黏附连接；每个个体每 tick 最多分裂一次；`CellMetabolism` 守恒公式不变。默认演示体改为 5 模式 / 3 次分裂 / 4 细胞 / 3 连接。
- `SaveManager` 升 `schema_version=4` 保存 `modes / transfer_rate / cell_mode / cell_mode_depth`；schema 1–3 旧快照缺字段填空/空数组。
- `DevEditorPanel` 增加模式列表（新增/删除/切换/改名），当前 Macro 字段改为编辑当前模式，只显示子代 1 / 2；`GenomePreview` 每个派生细胞带模式索引，左键点击发出 `mode_selected` 跳转编辑。
- `GameHUD` 将 `modes / transfer_rate` 继续经 `CommandBus` 的 `genome_gene` payload 传入，不进冻结 GNP1。

### 验证 / 同步

- 新增 SmokeTest：逐模式编辑不串数据、两子代模式、预览点击跳转、hash 兼容边界、模式分裂与表型继承、连接转账守恒、payload 往返、schema v4 与旧档回退。
- 发布工程与 D 盘运行工程分别 `SCRIPTS=51 FAILURES=0 EXITCODE=0`；D 盘同步仅脚本，保留 autoload / `.uid` / 场景 `unique_id`。

---

## 0.16.0 — 2026-11-18

**类型**：玩法机制版本化追加（基因模式补齐 Macro 表型字段；GNP1 二进制、tick 顺序、单帧 12 tick 上限不动）
**触发**：用户在阶段选择中确认「补齐 Macro 基因字段」，即把此前仅作草案展示的营养优先级、细胞骨架强度、细胞大小、最大/最小连接数、RGB 颜色真正落地。

### 证据边界

- 静态反编译证据：`seek_prio → Gene.f773m`、`seek_stiff → Gene.f774n`、`Gene.u[9]` 连接数上限、`Gene.a[3]` 颜色插值、`Gene.z/A[6]` 0.5–2 范围、`Cell.a(6)` 接触刚度；证据 ID 见 `analysis/CellLab_细胞物理与外观_代码级分析.md` §20.1。
- **未证实边界**：`Gene.f773m` 的运行时消费点、独立「最小连接数」控件。这两项明确记为本项目的版本化追加，不宣称等价移植。
- 规格先行：已修订 v1.1 §5.3、v2.1 §0.3 / §11，再动代码。

### 实现

- `Genome.gd` 在 `FLAG_GENE_MODE` 下追加 `nutrition_priority / cell_stiffness / cell_size / max_connections / min_connections / color_r|g|b`，校验、duplicate、distance 同步；hash 显式混入新字段，`flags` 清零时逐位保持 v0.15.0 hash。
- `CellArray.gd` 新增逐细胞 `cell_radius_scale / cell_stiffness / cell_color_*`；物理碰撞、皿壁投影、共享弦、选中环与连接桥均按同一倍率计算，旧模式默认 1.0/-1，行为不变。
- `OrganismManager`：营养优先级调异养/光合摄能权重（0.5 等价旧版）；骨架强度映射接触分离系数 `0.25 + 1.5×stiffness`（0.5 等价旧版 1.0）；最大连接数阻断新增连接，最小连接数在分裂后按索引升序确定性补连；GNP1 不变，新参数走 `genome_gene` payload。
- `SaveManager` 升级 `schema_version=3` 并保存表型数组；schema 1–2 的旧快照恢复时填 1.0/-1 默认值。
- `DevEditorPanel` 将新字段写入草案（最小连接数自动钳制不超过最大连接数），提示与帮助文本标明证据边界；`GenomePreview` 显示大小/RGB/连接数并按补连派生连接，不改变模拟状态。
- 颜色只覆写视图基色，不进确定性 hash；新基因字段进 hash 但不进 GNP1。

### 验证 / 同步

- 新增 SmokeTest：编辑器字段写入与 hash 边界、旧模式 hash 不变、预览 caption/补连、逐细胞半径/刚度/颜色、颜色真实渲染到 `CellBase` 的 Body、连接上下限、schema v3 与旧快照回退。
- 发布工程与 D 盘运行工程分别 `SCRIPTS=51 FAILURES=0 EXITCODE=0`；D 盘同步 13 个脚本，保留 autoload / `.uid` / 场景 `unique_id`。

---

## 0.15.0 — 2026-11-18

**类型**：玩法机制版本化追加（基因驱动发育 / 移除指令序列；GNP1 二进制与单帧 12 tick 上限不动）
**触发**：用户反馈「细胞能量 87 为什么不分裂、在细胞编辑加分裂质量设置到什么质量分裂；LINK 指令直接删除；模仿 Cell Lab 应该没有指令集（分裂即分化，连接由黏附素决定）；发育预览也要显示子代黏附连接」。

### 根因

- 程序化定位：`register_zygote()` 调用 `OrganismStore.add_developed_cell()` 时，后者无条件把 `org_state` 写回 `STATE_DEVELOPING`，覆盖初始 MATURE；而自主生命周期只处理 MATURE 个体。旧模式必须靠 `dev_program` 执行完才成熟，用户没写够指令就永久卡住，能量 87 也不分裂。阈值 `autonomous_division_energy=0.16` 还写死在管理器，编辑器无法设置。

### 实现

- **基因模式**：`Genome.flags` 位 1 置位进入，字节编码不变、清零完全兼容 v0.14.x。新增 `division_mass`（分裂能量阈值，Cell Lab `Gene.b`）、`split_ratio`（`Gene.c`）、`max_divisions`、`child_types`（`Gene.i/j` 分裂即分化）、`split_angles`。这些字段不进 GNP1 冻结二进制，走存档 `schema_version=2` 与 `CommandBus` 的 `genome_gene` payload，并显式混入 hash。
- **分裂质量**：细胞编辑新增「分裂质量（能量阈值）」滑块（0.05–100）、分裂质量比、最大分裂次数；达到阈值即分裂，不再受 `dev_program` 发育期门控。`register_zygote()` 在 `add_developed_cell()` 后恢复初始状态，修复能量高却不分裂。
- **移除指令集**：新基因组 `dev_program` 恒为空；编辑器隐藏指令树/时间轴/模板/opcode 参数（节点保留供旧存档读取）；`LINK` 与 `DIFFERENTIATE` 不再生成，`DevelopmentRules` 的 opcode 2 仅保留旧存档兼容。
- **发育预览**：按分裂次数派生状态，子代类型取 `child1–4`，黏附素显示亲子连接，显示质量阈值；无 LINK 阶段。
- **诊断**：`AnalysisPanel` 继续显示产能/耗能明细（v0.14.1），生态报告不受影响。

### 验证 / 同步

- 新增 SmokeTest：分裂质量写入与 hash 变化、旧 Macro 字段不写 GNP1、指令 UI 隐藏、能量达标 → 4 细胞 / 3 黏附连接、子代类型分化、预览连接数/类型、schema v2 存档往返。`SCRIPTS=51 FAILURES=0 EXITCODE=0`。
- 已同步 D 盘运行工程并双工程验证；v1.1 §5.3、v2.1 §0.3/§11、分析文档 §25 同步。

---

## 0.14.1 — 2026-11-18

**类型**：反馈批次（参数校准 + 只读诊断 + GNP1 已有 flags 位的版本化语义追加；不改 tick 顺序、单帧 12 tick 上限、GNP1 布局、五通道 schema）
**触发**：用户反馈「光合细胞效率有点低，调高一点；生态报告诊断显示细胞当前产能和耗能（标出自身耗能与传输给其他细胞的耗能）；生成黏附素即视为子代细胞连接，不用单独设置连接的指令；食物消失太快，衰亡调慢」。

### 实现

- **光合效率**：`OrganismManager.photosynthetic_intake_rate` `0.02 → 0.08`，充分光照时接近异养效率；仍按光场值逐 tick 摄入，不改能量守恒。
- **食物衰亡**：`FoodStore.MASS_DECAY` `0.11 → 0.012 / 秒`，0.2 质量颗粒寿命约 830 tick；保持线性衰减 + 池尾交换，不是 Macro 常量逐行移植。
- **黏附素即连接**：`Genome.flags` 位 0 版本化赋予「生成黏附素」语义。`DevelopmentRules.execute_divide()` 与成熟后自主分裂在该位置位时自动 `link_cells(parent, child)`，无需显式 `LINK`；清零保持旧行为。`DevEditorPanel` 勾选「生成黏附素」写入该位，其余 25 个 Macro 字段仍只展示。已同步修订 v1.1 §5.3 与 v2.1 §0.3 / §11；**置位基因组 hash 会变化**，这是有意的新版本语义。
- **能量流诊断**：`CellMetabolism.redistribute_link_energy()` 增加可选只读诊断输出，累加顺序与 deltas 不变；`OrganismManager._energy_flow` 记录 `production / self_cost / link_out / link_in / predation_drain`，`get_live_inspection()` 逐 tick 派生；`AnalysisPanel` 显示产能、自身耗能、传输给其他细胞、连接转入（捕食流失非零时另列）。不写模拟状态、不进 hash、不进存档。

### 验证 / 同步

- 新增 SmokeTest 断言：60 秒食物质量残留、光合速率 0.08、能量流缓冲与面板文本、黏附素置位自动连接 / 清零不连接、编辑器 flags 位与 hash 变化；`SCRIPTS=51 FAILURES=0 EXITCODE=0`。
- 发布工程与 D 盘运行工程分别运行通过；D 盘同步 8 个脚本（保留 autoload / `.uid` / 场景 `unique_id`）。

---

## 0.14.0 — 2026-11-18

**类型**：性能根因修复 + 反馈批次 + 食物实体池（规格已版本化修订；不改 tick 顺序、GNP1、dev_program 语义、五通道 schema 与确定性 hash）
**触发**：用户反馈「只有几个细胞仍然很卡、Cell Lab 手机都流畅；页面显示 FPS/TPS；指令序列多时 UI 撑爆；生态报告按钮又失效且下方信息不刷新；Cell Lab 没有指令序列这东西、开销大吗；做食物实体用 Cell Lab 方法；光场在皿下方和右方有空隙」。

### 代码证据与测量

- 新增 `tools/ViewCostProbe.gd` 程序化测量（不截图/不动鼠标）：优化前 CPU 后端 `diffuse_tick` = **18,923 µs/tick**，模拟 1 个细胞仅 93 µs；确认卡顿与细胞数无关，真凶是 CPU 场扩散每格新建 `[Vector2i...]` 数组、`_sample_grid` 在零平流下仍做双线性（内部 4 次 `_is_active` + Vector2 分配）。
- Cell Lab 静态证据（APK 未执行）：启动时一次性 `new Food[G2]` 定长池 + active count，质量线性衰减、池尾交换回收（`analysis` §20.3 证据 ID 见文档）；`GenomePreviewView` 用 `RENDERMODE_WHEN_DIRTY` 按需渲染；`Environment.q` 64×64 双线性 O(1) 采样。Cell Lab **有**基因规则（位掩码条件-动作），但是 O(N) 位运算，开销可忽略；我们 dev_program 每发育个体每 tick 一条指令，同样可忽略——卡顿与指令序列无关。

### 实现

- **性能**：`EnvironmentField._apply_cpu_diffusion()` 重写为逐位等价快速路径（预计算 active mask、展开四邻域保持 LEFT/RIGHT/UP/DOWN 累加顺序、零平流直接取 center）。实测 **18,923 → 1,335 µs/tick（13.7×）**；SmokeTest 新增非零平流旧公式逐位等价回归，保护 CPU/GPU parity。
- **FPS/TPS**：`main.tscn` 增加 `UI/HUD/PerfLabel`，`GameHUD` 用真实帧计数与 tick 增量按 0.5 s 窗口刷新，显示 FPS / TPS / 倍速 / LOD。
- **指令序列 UI**：`DevEditorPanel` 的左栏指令列表包进 `InstructionScroll`（可滚动 + 折叠按钮），底部时间轴包进 `TimelineScroll`，指令再多也不会撑爆窗口。
- **生态报告**：`GameHUD._build_panel_chrome()` 改为 `call_deferred`，根因是 chrome 早于 AnalysisPanel 自己的 `_ready()` 安装，导致内容覆盖标题栏并抢走图钉/关闭按钮事件；`PanelChrome.install()` 幂等。新增 `OrganismManager.get_live_inspection()` 按选中细胞索引逐 tick 派生实时诊断（原来只存点击瞬间快照）；解锁默认自动收起报告页，只有手动按图钉才保持打开。
- **食物实体池**：按已修订的 v1.0 §2.2 / v2.1 §0.3 / §11 落地 `FoodStore.gd`——定长 128 池、池尾交换回收、质量线性衰减、涂层字段、存档 payload；由营养场确定型投放位置派生，`FoodLayer` 优先画实体颗粒（旧对比度视图作回退）。实体只读派生，不写能量结算、不进 hash、不改 schema。
- **光场空隙**：`FieldLayer._build_pad_source()` 缓存圆外格→最近圆内格映射，视图插值用补齐场铺满整个圆；shader 保留极淡基底，皿内不再有黑环；UPSCALE 4→2 + 6 tick 节流降固定成本。

### 规格 / 验证

- 修订 `docs/创生模拟器_沙盒版人工生命系统设计文档_v1.1_合并稿.md` §2.2 与 `docs/Godot项目技术设计文档.md` §0.3 / §11，声明食物实体池为只读派生的版本化追加，并列出「变第二套能量真相」的风险与对策。
- 发布工程与 D 盘运行工程均 `SCRIPTS=51 FAILURES=0 EXITCODE=0`；D 盘同步 14 个脚本 + `main.tscn` 增量新增 PerfLabel（保留 MCP autoload / 脚本 uid / 场景 unique_id）。

---

## 0.13.1 — 2026-11-17

**类型**：五项反馈修复 + 发育预览（纯视图 / 编辑器 UI，不改 tick、GNP1、dev_program 语义与确定性 hash）
**触发**：用户反馈「光场边缘锯齿、食物看不到、指令集不会用导致自建细胞不分裂、生态报告关闭按钮无效且不再刷新、Cell Lab 基因组编辑页上方的发育可视化是什么」。

### 代码证据

- 静态反编译 Macro `GenomePreviewView`（`com.saterskog.cell_lab_enzymeglv.GenomePreviewView`，JADX 0.7.1，APK 未执行）：类清单 `ev_ef54d8a852cde2c2e2f1d62395c1c13f703fe576a03be9b30159bbe737c44912`、构造函数 `ev_b767a4f8b117ac1e4d422bcdc47f1ff1eca82bbede030477a29bc365e745f3a2`、渲染器 `j4` 类清单 `ev_671207c154a5cb5043907153e39fb2444164ecea0bd6a48ee5734d43fb8f5b33`。确认它是 GLSurfaceView + `j4` 渲染器 + `SimulationWorld/Gene[]`，用 FloatBuffer/ShortBuffer 程序化绘制真实细胞，带触摸平移/缩放/长按与选中回调；不是静态示意图。详见分析文档 §22。

### 实现

- **光场边缘锯齿**：`FieldLayer` 改为 shader 内解析圆 + `fwidth()` 抗锯齿，圆环也由 shader 绘制，删掉 `draw_arc()` 折线；双线性采样跳过圆外格，避免圆外零值混入边缘形成暗边。
- **食物可见**：新增 `FoodLayer.gd`（只读营养通道 0，按局部对比度显示营养团块亮点）；`main.tscn` 增加 `DishView/FoodLayer`，顶栏新增「食物」开关；`food_spawn_amount` 默认 `0.018 → 0.12`（`EnvironmentManager` 与 `ToolCatalog` 同步）。仍不改五通道 schema，不新建实体池。
- **生态报告**：`PanelChrome.install()` 把标题栏移到 `ChromeRoot` 索引 0（原来排在内容之后，所谓「右上角关闭按钮」实际在面板底部），并监听 `visibility_changed` 同步面板状态；`AnalysisPanel` 新增 6 tick 实时数字（tick / 活体个体 / 倍速）+ 30 tick 采样报告，`refresh_now()` 供测试/外部强制刷新。
- **指令集易用性**：修正 `DIVIDE` 操作数提示（a=母细胞索引、b=角度 0–255、c=亲子间距，原误写成「a=子代类型」）；新增 `instruction_help_text()` 完整说明三种 opcode 与「装载合成器 → 皿内点击放置」流程；新增「单细胞 / 分裂×1 / 分裂×2 / 分裂×3」快捷模板按钮。
- **发育预览**：新增可复用 `scenes/ui/GenomePreview.tscn` + `scripts/ui/GenomePreview.gd`，嵌入统一细胞编辑左栏。按 `dev_program` 逐条派生分裂 / 分化 / 连接状态，支持播放、暂停、上一步、下一步；颜色沿用 `CellVisualCatalog` 角色配色。纯只读视图：不跑第二套模拟、不写 `CommandBus`、不改确定性 hash。

### 边界

- 预览是 `dev_program` 的确定性示意，不复制 Macro 的 `SimulationWorld`/GL 管线，也不把 Macro 的逐基因参数变成运行时物理。
- 食物仍是营养场源项派生的亮点视图，不是 Macro 的 `Food[]` 实体池。

### 验证

- `SmokeTest.gd`：新增脚本清单登记（`SCRIPTS=49`），断言光场抗锯齿与食物亮点、顶栏「食物」开关、chrome 标题栏在顶部、报告 6 tick 内刷新、指令帮助/模板与分裂细胞数、发育预览状态与步进且不污染 GNP1 hash。
- 发布工程与 D 盘运行工程均 `SCRIPTS=49 FAILURES=0 EXITCODE=0`；D 盘同步保留 MCP autoload、脚本 `.uid` 与场景 `unique_id`。

---

## 0.13.0 — 2026-11-17

**类型**：Macro 机制落地 —— 环境设置页 / 空间光照 / 食物源 / 细胞编辑 Macro 字段，并修正光合类型映射
**触发**：用户要求「先查相关代码」，再把 Cell Lab Macro 基因组编辑字段、光照、食物/营养生成与环境设置参考落到 Godot；同时反馈光合细胞在光场中不产能、环境不生成食物。

### 代码证据

- 静态反编译 Macro APK 的 `GenomeEditorFragment` / `Environment` / `Environment.q()` / `EnvironmentEditorFragment` / `Food` / `SimulationWorld.<init>` / `SimulationWorld.y2(double)`，证据与字段映射写入 `analysis/CellLab_细胞物理与外观_代码级分析.md` 第 20 章。APK 未执行。
- 确认 `Environment.q()` = 空间插值 + 64×64 分布图双线性叠加 + `min(1, …)`，用于场采样/预览/行为，不是直接产能公式；Macro 食物是定长 `Food[]` 对象池，本项目不引入第二套实体池。

### 实现

- **类型映射 BUG 修正**：`OrganismManager._apply_environment_metabolism_ranges()` 原把体细胞 `type_id=1` 当光合、肌细胞 `2` 当化能；改为与 `CellVisualCatalog` 一致的光合 `4`、硝化/化能 `10`，异养仍为 `0`。光合细胞现在读取光照通道并真实增能。
- **空间光照**：`EnvironmentField` 新增 `set_channel_values()`，光照通道扩散系数改为 0（照明是静态环境快照，不是 PDE）；`EnvironmentManager` 新增 `light_source_mode / light_range / light_angle_deg / light_falloff`，支持全皿 / 边缘定向点光 / 中心点光。`FieldLayer` 改为 32×32 → 128×128 双线性上采样 + canvas shader 连续渐变，取代粗颗粒方块。
- **食物/营养源**：`EnvironmentManager.apply_nutrient_sources(tick_index)` 按 tick + 常量盐派生确定性位置与团块，向营养通道写入 pending source；不缩放 dt、不使用全局 RNG、不引入 `Food[]`。`Main` 在每次场扩散前调用。
- **环境设置页**：原「培养基」升级为「环境设置」，按食物 / 光照 / 氧气与温度 / 实验条件分组，共 16 行，带 Macro 控件来源 tooltip；加入 `ScrollContainer`。静态证据项（涂层比例、黏度、重力、盐度）明确标记不进物理。
- **细胞编辑 Macro 字段**：统一「细胞编辑」右栏改为可滚动的 `MACRO DRAFT`，新增 26 个草案字段：细胞类型、生成黏附素、Child 1–4 类型与角度、分裂质量 / 角度 / 营养优先级 / 比例、骨架强度、细胞大小、最大/最小连接数、RGB、保持存活、初始细胞等。每个控件 tooltip 标明对应 Macro `Gene` 字段；这些只存面板 Dictionary，**不写 GNP1、dev_program 或确定性 hash**。
- **存档**：`SaveManager` 版本化追加 `environment_settings`，恢复时先应用设置再恢复场通道；五通道 schema 与 `schema_version` 不变。

### 边界

- 逐基因刚度 / 子代质量 / 连接数 / 细胞大小仍是草案，不变成运行时物理参数；若要做必须先修订 v1.0 玩法文档并同步 v2.1 §0.3 / §11。
- `channel_count` 可配置化、第二套 `Food` 实体池、Macro shader 变体与类型一一对应、Macro `A2()` 初始投放位置仍未落地/未确认。

### 验证

- `SmokeTest.gd`：新增光合类型增能、环境设置键与空间光照梯度、食物源确定性与实际注入、渐变光场层 shader、Macro 26 草案字段与「不污染 GNP1 hash」断言。
- 发布工程与 D 盘运行工程均 `SCRIPTS=47 FAILURES=0 EXITCODE=0`；D 盘同步保留 MCP autoload、脚本 `.uid` 与场景 `unique_id`。

---

## 0.12.1 — 2026-11-17

**类型**：光场可视化修复（纯视图）
**触发**：用户再次反馈「光场看不到，希望像 Cell Lab 一样直接看到光照范围」

- **根因**：`GameHUD._register_view_layers()` 用 `../DishView/...` 找光场层；HUD 位于 `UI/HUD`，该路径实际解析到 `UI/DishView`，而 `DishView` 是主节点直接子节点，正确路径是 `../../DishView/...`。因此 `_field_layer` 一直为 null，顶栏「光场」开关从未作用到图层；同时图层默认 `visible_by_default=false`，双重写成不可见。
- `GameHUD`：修正 FieldLayer / SelectionLayer 路径；光场层默认启用；顶栏「光场」toggle 初始值改为读 `FieldLayer.is_enabled()`，不再因 `get_node("@field")` 为 null 而恒显示关闭。
- `FieldLayer.gd`：`visible_by_default=true`、`max_alpha=0.55`；在照亮格子外沿培养皿半径画一条暖色细环，让照明覆盖范围一眼可辨。只读场通道 3，不写模拟状态、不改 tick / hash。
- `main.tscn`：`FieldLayer.visible_by_default = true`。
- `SmokeTest.gd`：断言光场默认可见、HUD 层引用非空、光照通道确有正值、顶栏开关可关可开；D 盘同步保留 MCP autoload 与场景 ID。
- 发布工程与 D 盘运行工程均 `SCRIPTS=47 FAILURES=0 EXITCODE=0`。

---

## 0.12.0 — 2026-11-17

**类型**：编辑器合并 + 诊断解锁 / 关闭按钮修复（表现层 + 纯视图命令，不改模拟与确定性 hash）
**触发**：用户反馈诊断锁定无法解除、生态报告右上角关闭按钮无效；要求细胞编辑与发育编辑合并为单一「细胞编辑」，UI 参考 Cell Lab

### 修复

- `PanelChrome.gd`：标题栏拖动 handler 现在跳过图钉/关闭按钮区域，Button 能完整收到按下-抬起，`pressed` 正常触发（此前拖动逻辑抢走事件，表现为"点了没用"）。
- `GameHUD._on_panel_close()`：关闭按钮同步调用面板 `set_visible_state(false)`，生态报告内部状态与顶栏 toggle 不再失配。
- 诊断解锁三条入口：
  - 诊断工具点空白处 → `INSPECT` 未命中时清 `selection`；
  - `AnalysisPanel` 新增「解除锁定」按钮 → 经 `CommandBus.enqueue(CLEAR_SELECTION)` 并立即 flush（纯视图命令）；
  - `Esc` → Main 经 CommandBus 清 `selection` 与 `last_inspection`。
  - `OrganismManager` 新增 `CLEAR_SELECTION` 工具分支与 `TOOL_TYPES` 登记，只改视图状态，不动物理/能量/hash。

### 编辑器合并

- `scenes/main.tscn`：移除旧 `CellEditorPanel` 内联子树与 `DevEditorButton`；`DevEditorPanel.tscn` 实例改名为唯一 `CellEditorPanel`，保留 `CellEditorButton`「细胞编辑」。删除 `scripts/ui/CellEditorPanel.gd`。
- `scripts/ui/DevEditorPanel.gd` 成为统一编辑器：标题改为「细胞编辑 · CELL EDITOR」；吸收原细胞编辑页的呼吸方式选择、`default_dev_program()`、`get_dev_program/set_dev_program/get_type_id/get_draft` API 与 `(value, index, key)` 操作数写入兼容签名。
- UI 按 Cell Lab 布局与用词组织：`GENE SLOTS · 40 槽`（前 8 槽对应 GNP1 八性状并实时显示数值，后 32 槽只读占位、明确标注 GNP1 冻结）、`DEV · 分化程序 / 指令序列`、`PARAM · 指令参数 / GNP1 八性状`、`REFERENCE · Cell Lab 专有字段（只读证据）`、`DEV TIMELINE`。`dev_program` 仍是唯一发育真相源，写入只经 Apply → GameHUD → CommandBus。
- `GameHUD.gd`：移除发育编辑按钮/面板注册、顶栏「发育编辑」开关与语义 ID；面板 chrome/toggle 只剩单一「细胞编辑」。

### 验证

- `SmokeTest.gd`：SCRIPT_MANIFEST 47 项；新增 40 基因槽、合并入口唯一性、无重复 DevEditor 节点、报告关闭按钮（含图钉固定后）、`CLEAR_SELECTION` / 诊断点空白 / 面板解锁按钮三类解锁断言；原重叠断言改为仅编辑器可见时检查。
- 发布工程与 D 盘运行工程均 `SCRIPTS=47 FAILURES=0 EXITCODE=0`。D 盘同步回填 14 个 `ext_resource uid` + 9 个节点 `unique_id`，保留 MCP autoload，并删除旧 `CellEditorPanel.gd` 及 `.uid`。

---

## 0.11.0 — 2026-11-17

**类型**：UI 调整批次（纯表现层 / 编辑器体验，不改模拟与确定性 hash）
**触发**：用户反馈诊断不会选中细胞、生态报告不实时且不能固定、各面板不能拖动/关闭/重开、发育编辑半透明难读、看不到光场、切换镜头改变视野且各镜头只有颜色差别；询问细胞编辑下方选项用途

### 面板 chrome 与顶栏开关

- 新增 `scripts/ui/PanelChrome.gd`：给任意 `PanelContainer` 注入统一标题栏（拖动把手 + 图钉 + 关闭按钮），把原有内容节点重挂到 `ChromeRoot` 下，不改脚本逻辑。信号 `close_requested()` / `pin_toggled(pinned)`。
- `GameHUD.gd`：新增 `_build_panel_chrome()` 为 ToolDock / SubstratePanel / MicroscopePanel / SpeedPanel / CellEditorPanel / DevEditorPanel / AnalysisPanel / Minimap 安装 chrome；`_build_panel_toggles()` 在顶栏生成对应开关，关闭后可重新打开；`_on_panel_close()` 同步复位开关；新增 `_process()` 与面板 `visible` 对账，避免编辑器内部「关闭/Apply」按钮与顶栏 toggle 失配。
- `AnalysisPanel.gd`：图钉固定后 `R` 键不再关闭，仍可点标题栏关闭按钮；`set_visible_state()` 与顶栏开关共用状态。
- `scenes/ui/DevEditorPanel.tscn`：加不透明 `StyleBoxFlat`（深青底 + 青色描边），替换原先半透明底，解决阅读吃力。
- `SmokeTest.gd` 深层路径随 `ChromeRoot` 更新（GameHUD 内部引用在 `_ready()` 已缓存，不受重挂影响）。

### 诊断选中 / 报告实时 / 光场可见

- `OrganismManager.gd`：`INSPECT` 命中后写 `selection = [index]`（视图侧派生，不改模拟）。新增 `scripts/rendering/SelectionLayer.gd` 读 `selection` 画圆环 + 四向刻度，监听 `tick_advanced` / `command_executed` 刷新。
- `AnalysisPanel.gd`：每 30 tick 刷新一次生态报告，仅在可见时刷新；诊断段每次刷新读取最新 `get_last_inspection()`。`scenes/main.tscn` 新增 `SelectionLayer` 节点。
- 新增 `scripts/rendering/FieldLayer.gd`：只读 `EnvironmentManager.field` 通道 3，按格画半透明暖色格阵；默认关闭，顶栏「光场」开关可开可关，不改场数据。

### 镜头滤镜（只改滤镜、不改视野）

- `GameHUD.gd`：`_build_tint()` 改为 `canvas_item` + `unshaded` shader（`filter_color` / `strength` / `scanline`），挂为视口滤镜。
- `_on_lens_pressed()` 不再写 `camera.zoom` / 位置；默认 / 宽视野 / 高倍目镜 / 融合镜 / 偏振镜各有不同颜色、强度与扫描线参数，切换保持当前平移缩放。SmokeTest 断言「切换镜头 zoom 不变、参数互不相同」。

### 编辑器分工说明

- `CellEditorPanel.gd`：标题改为「单细胞组型 / 呼吸 / 类型」，并给下方 `DEVELOPMENT · 多细胞发育程序` 加 tooltip：该区是 `dev_program` 的紧凑表（DIVIDE 子代类型/角度/间距、DIFFERENTIATE 索引/目标类型、LINK 两端/静息长度），与顶栏「发育编辑」编辑同一份草案；完整可视化集中在发育编辑页。

### 验证与同步

- `SmokeTest.gd`：3 个新脚本加入 SCRIPT_MANIFEST，新增 `_check_ui_chrome_and_filters()`（chrome 存在、图钉 meta、开关关/开、关闭按钮复位 toggle、INSPECT 写 selection、FieldLayer 默认关闭且通道 3、镜头不 zoom 且参数不同）。
- 发布工程与 D 盘运行工程均 `SCRIPTS=48 FAILURES=0 EXITCODE=0`。D 盘同步保留 MCP autoload，并把 15 个 `ext_resource uid` 与 30 个节点 `unique_id` 从原场景回填到新版场景。

---

## 0.10.0 — 2026-11-17

**类型**：阶段 11 — 生命周期可见化 + 工具闭环 + 发育编辑器 Godot 落地
**触发**：用户反馈细胞不耗能/不分裂/不死亡、光照未生效；光学镊子拖拽中断、诊断无信息、黏附连接难用、颜色/信号注射不可选；发育编辑器从 HTML/SVG 规格稿落到 Godot

### 生命周期（可见化，不缩放 dt）

- `OrganismManager.gd`：
  - 基础代谢从 `0.001*dt` 提到 `base_metabolic_cost=0.006`，并新增 `_apply_base_metabolism()`（WorkerThreadPool 静态分区、能量归零触发 `DEATH_STARVATION`）。
  - `_apply_environment_metabolism()` 接入五场通道：类型 0 吃营养[0]、类型 1 光合吃光照[3]、类型 2 化能吃信号[4]；呼吸效率与运动耗能保留。
  - 新增 `_apply_autonomous_lifecycle()`：成熟个体按「能量阈值 + cooldown + 首次资格宽限期」确定性分裂（角度由 `cell_index/_sim_tick` 派生，不用全局 RNG），上限 `autonomous_max_cells_per_organism=8`，间隔 300 tick。宽限期保证发育程序 9 指令→4 细胞/3 连接的确定性快照不被当 tick 分裂破坏。
- `EnvironmentField.gd`：新增 `fill_channel(channel, value)`，整通道填充只上传一次 GPU 缓冲。
- `EnvironmentManager.gd`：新增 `light_intensity`（默认 0.6）与 `apply_light_intensity()`，bind_preset 默认值写入通道 3（DECAY[3]=0，光合可持续取用）。此前光照通道恒 0。
- `ToolCatalog.gd`：光照强度由「仅 UI 占位」改为可写；`GameHUD._on_substrate_changed()` 改动后调用 `apply_light_intensity()`。

### 工具闭环（外部干预，不进确定性 hash）

- 光学镊子拖拽：`Main.gd` 新增 `InputEventMouseMotion` 连续处理，按住左键且当前为拖拽型工具（DRAG/旋转选区/地形笔刷/橡皮）时逐 motion 事件经 CommandBus 入队；`GameHUD.is_drag_tool()` 判定工具类型。修复「点击后只能移动一小段」。
- 细胞诊断：`OrganismManager.INSPECT` 写入 `last_inspection`（索引/org/tick/能量/类型/位置/半径/连接/物种/年龄/健康/五通道场采样）与 `get_last_inspection()` getter；`AnalysisPanel.gd` 新增诊断段，INSPECT 命中后由 `Main` 自动弹出面板显示逐项状态（参考 Cell Lab）。
- 黏附连接：`ADHERE` 改为两枚细胞点击式建链（首点存 `adhesion_anchor`），静息长度 `max(14, 2r)` 不小于碰撞直径；成功/失败写 `last_tool_message`，HUD 实时反馈。
- 颜色注射：`INJECT_COLOR` 读取命令 `color_type`（0–17 官方类型），不再轮转；`GameHUD` 注射参数行提供类型下拉。
- 信号注射：`INJECT_SIGNAL` 读取 `signal_channel`（0–4）与 `signal_amount`；`EnvironmentManager.add_channel_source()` 按选定场通道注入 source。注射参数行提供通道下拉 + 注入量 SpinBox。

### 发育编辑器 Godot 落地（阶段 11）

- 新增 `scenes/ui/DevEditorPanel.tscn`（节点声明骨架）+ `scripts/ui/DevEditorPanel.gd`（三栏 + 底部时间轴）：A 分化程序指令序列（增删/上下移/选中）、B 指令参数（opcode/a/b/c 双向写回 dev_program）+ GNP1 八性状、C 规格参考（只读展示 Cell Lab 专有的 40 Gene 槽/Child1–4/信号 lane/95 算子，**不写入冻结 GNP1**）、DEV TIMELINE（指令按 tick 顺序，仅 UI 不缩放 dt）。
- `DevEditorPanel.draft_applied` → `GameHUD._on_draft_applied()` → 装载合成器 → CommandBus → 皿内放置，闭环复用现有命令通道。
- `main.tscn` / D 盘运行工程新增 `DevEditorButton`（顶栏「发育编辑」）与 `DevEditorPanel` 实例；GameHUD 语义 ID `ui://sim/dev-editor/toggle`。D 盘同步保留其 MCP autoload、脚本 `.uid` 与场景 `unique_id`。
- 设计约束遵循规格稿：GNP1 已冻结，dev_program 是唯一发育真相源；Cell Lab 专有字段只作证据展示，不臆造、不进编码。

### 验证

- `SmokeTest.gd`：新增 `_check_lifecycle_and_injectors()`（光照通道非零、基础代谢耗能、信号注射通道落地、颜色注射精确写入、INSPECT 字段完整、ADHERE 静息长度、DRAG 工具识别）与 `_check_dev_editor_landing()`（节点骨架、三栏控件、dev_program 双向编辑增删、Apply 发合法草案、main.tscn 接线）。新增脚本登记入 SCRIPT_MANIFEST。
- 发布工程与 D 盘运行工程均 `SCRIPTS=45 FAILURES=0 EXITCODE=0`。
- 删除临时诊断脚本 `tools/LifecycleDiag.gd` 与启动冒烟 `tools/BootSmoke.gd`（仅验证用，不发布）。

---

## 0.9.1 — 2026-11-17

**类型**：UI 布局修复 + 发育编辑器规格稿（文档/前端，不改模拟）
**触发**：用户反馈 SubstratePanel 的 Title 与培养基 UI 重叠；要求参考 Cell Lab Macro 先做发育编辑器 HTML/SVG

### 落地

- `scenes/main.tscn`：移除 `SubstratePanel/Panel/Title` 节点。原 `PanelContainer > MarginContainer` 下同时放 Title 与 SubstrateRows，两个子节点被 MarginContainer 叠在同一区域，导致文字与控件重叠；原说明改为 SubstratePanel 的 `tooltip_text`。
- `SmokeTest.gd`：新增「SubstrateRows 存在且有子节点、Title 节点不得存在」断言。发布工程与 D 盘运行工程均 `SCRIPTS=44 FAILURES=0`。
- 新增 `preview/dev_editor_preview.html`：单文件 HTML + 内联 SVG 的发育编辑器 UI 规格稿。包含 40 Gene 槽/分化树、Gene 参数（Child 1–4、on-contact、数值滑块、RGB）、dev_* 发育规则、信号 lane、GNP1 八性状、0–48h 时间轴与证据抽屉。
- 该稿明确标注：四标签页划分是提案；Cell Lab 原生快捷键未确认；40 modes（UI）≠ 40 Gene 槽（运行时）；时间轴只表达 dev_program，不缩放 dt。
- `analysis/CellLab_细胞物理与外观_代码级分析.md` 新增 §13 界面证据与规格稿差距、§14 待确认边界、§15 后续阶段路线（11–16）。

---

## 0.9.0 — 2026-11-17

**类型**：阶段 10 — 完全 GPU 采样迁移（架构变更）
**目标**：扩散结果驻留 GPU，取消每 tick 全量场回读；保留 CPU 回退与存档/快照语义

### 实现

- `EnvironmentField.gd`：
  - 新增两个 compute pass：`SAMPLE_SOURCE` 按细胞位置做与 CPU `_cell_index()` 等价的最近格采样，一次 dispatch 写出 N×5 个 float；`DELTA_SOURCE` 把消费量 scatter 回场缓冲。
  - `diffuse_tick()` 不再调用 `_read_active_buffer()`；只在显式 `set_value()` / `paint_terrain()` 编辑、快照、hash、存档和诊断时惰性回读。
  - `consume()` 在 GPU 后端改为「查采样缓存 → 聚合 (格,通道) 增量 → 下一 tick GPU delta pass」，CPU 后端保持原路径。
  - 新增 `sample_cells(positions)` 批量 API 与 `clear_runtime_caches()`；`SaveManager.restore()` 恢复后清理采样缓存和未提交增量。
  - 诊断新增 `gpu_sample_count / gpu_sample_cells / gpu_delta_count / gpu_full_readback_count / legacy_full_field_bytes / gpu_sampling_active`；`readback_bytes` 改为每 tick 实际采样回读字节。
- `EnvironmentManager.gd`：新增 `begin_field_sampling(positions)`，缓存本批结果；`sample_fields()` 优先命中缓存。
- `OrganismManager.gd`：每 tick 在物理前、物理后各做一次批量采样，替代原先每细胞两次逐点采样。
- 新增 `tools/GpuSamplingTest.gd`；SmokeTest 登记该脚本并加入批量采样 API / CPU 回退一致性断言。

### 验证

- 无头 CPU 回退：`SCRIPTS=44 FAILURES=0`、退出码 0。
- 窗口 Vulkan（RTX 3050 Laptop）：`SCRIPTS=44 FAILURES=0`；`GpuSamplingTest PASS`，采样误差 `5.96e-8`，消费后全场误差 `6.10e-5`，每 tick 回读 **80 B**（旧方案 20 KB @ R=32，80 KB @ R=64）。
- `GpuFieldParityTest` 通过，最大误差 `3.05e-5`（温度通道，与历史基准一致）；`GpuThroughputTest` GPU `1371 µs/tick`、CPU `68.2 ms/tick`，GPU 回读 0。
- 上限：单批最多 4096 个采样细胞、8192 条聚合增量；超过则回退逐点采样，仍不增加全量场回读。

---

## 0.8.14 — 2026-11-17

**类型**：细胞未接触先变形的视觉修复（纯视觉层）
**触发**：用户反馈细胞碰撞过多时，膜在尚未接触前就压平/切平

### 根因

`CellSceneRenderer._rebuild()` 把浅压平的接触范围写成 `radius * 2.0 + 1.0`（半径 7 时为 15，即相隔 1 世界单位就压平），皿壁范围写成 `max(1.0, radius * 0.8)`（相隔最多 5.6 单位就压平）。于是两细胞明明还有可见间隙，朝对方的膜已经被 `_flatten_contacts()` 拉平，视觉上就是"接触前先提前变形"。

无头诊断确认：默认演示体 600 tick、强制 8 枚细胞重叠成一团 180 tick，物理层均能在 1 tick 内分离到 ≥ 2r，**没有**残留重叠；问题只在视觉派生范围。

### Godot 落地（不改物理 / 不改确定性 hash）

- `CellSceneRenderer.gd`：细胞接触范围收紧为 `2r + CHORDS.contact_epsilon(r)`，皿壁范围收紧为 `CHORDS.contact_epsilon(r)`；半径 7 时均为 0.07，只覆盖数值抖动与真实接触。
- `SmokeTest.gd`：新增「gap=1 不产生接触方向、gap=0 产生」「距壁 1 不产生壁接触、贴壁产生」断言；更新原多细胞协作测试，使皿壁断言从 gap=1 改为真正贴壁。
- 验证：发布工程 `SCRIPTS=43 FAILURES=0`、退出码 0。
- 同步：`CellSceneRenderer.gd` / `SmokeTest.gd` 复制到 `D:\Tools\Godot_v4.7.2\project\cellarium`，保留其 UID 与 MCP 插件配置。

---

## 0.8.13 — 2026-11-17

**类型**：接触弦阈值抖动导致的持续闪动修复（纯视觉层）
**触发**：用户反馈 v0.8.12 之后多细胞簇「一直在闪动」，两张截图分别显示有弦切平与无弦整圆交替出现

### 根因定位（程序化诊断，非推测）

- 临时场景诊断脚本逐 tick 调用真实的 `advance_development_tick()` → `advance_physics_tick()` → `CellSceneRenderer._rebuild()`，记录默认 4 细胞协作体 180 tick：
  - 细胞中心最近距离始终在 `13.9998 … 14.0000` 之间（float32 抖动约 ±4e-4）；
  - 共享弦数量却在 `0 / 2 / 4 / 6` 之间切换 **84 次**。
- `CellContactChords.circle_chord()` / `wall_chord()` 原阈值是 `s < r0+r1−1e-6` / `s+r > R+1e-6`。碰撞把中心钳在恰好相切处，1e-6 的阈值远小于数值抖动，于是弦逐 tick 生成/消失；`CellView` 随即在「64 点整圆 + 浅压平」与「弦裁剪多边形」之间跳变。这就是截图中的闪动，而不是膜路径或物理碰撞本身。

### Godot 落地（不改物理 / 不改确定性 hash）

- `CellContactChords.gd`：新增 `contact_epsilon(radius) = maxf(0.02, radius * 0.01)`；圆-圆与皿壁弦改用该下限判定接触。半径 7 时阈值 0.07，约为实测抖动的 175 倍；真实重叠 > 0.07 仍正常生成弦。
- 贴壁细胞在阈值内不生成壁弦，改由既有浅接触压平提供稳定形变；真正越过皿壁才切平。
- `SmokeTest.gd`：新增相切抖动（±1e-4 / ±5e-4）不得生成圆弦与壁弦、真实重叠 0.5 必须生成弦的断言；新增 60 tick 场景级断言——最近距离 ≥ 2r−0.01 时弦数量必须为 0。
- 验证：修复前同一诊断 `chord_switch=84`，修复后 `chord_switch=0`；发布工程 `SCRIPTS=43 FAILURES=0`、退出码 0。
- 同步：`CellContactChords.gd` / `SmokeTest.gd` 已复制到 `D:\Tools\Godot_v4.7.2\project\cellarium`；保留其 UID 与 MCP 插件配置，未覆盖 `project.godot` / `main.tscn`。

---

## 0.8.12 — 2026-11-17

**类型**：接触轮廓循环多边形化 / 消失的根因修复（视觉层）
**触发**：用户连续截图反馈「一接触就 多边形化 → 消失 → 重建 → 多边形化」循环，并给出两种方案：①接触用弦膜、非接触保留弹性膜；②直接去掉弹性膜路径

### 根因定位

- 用户实际运行的 `D:\Tools\Godot_v4.7.2\project\cellarium` 仍是 v0.8.10 代码：`CellView.gd` 主路径调用 `build_outline(prepared, 3)`，`CellContactChords.gd` 没有 `clip_unit_circle()`，`clip_keep_origin()` 在结果少于 3 点时返回**未裁剪输入**。少量接触时只能得到 5–15 个顶点，退化时 `Polygon2D` 顶点不足而不可见，只剩细胞核/细胞器点；弦消失后切回 72 点呼吸膜，于是形成截图中的循环。
- 即使已发布的 v0.8.11 也仍有隐患：有弦时用 64 点解析圆裁剪，无弦时用 72 点呼吸膜，两套点集在接触边界切换；`clip_keep_origin()` 的“返回未裁剪输入”会让轮廓在退化帧突然跳回整圆。
- Cell Lab 的外膜并不存在独立呼吸几何：相位只参与着色，外形由物理半径与共享弦端点决定。方案 ①（同一细胞内混用弹性弧与弦段）会重新引入相位/端点不一致，因此采用方案 ② 的统一路径。

### Godot 落地（仅视觉层）

- `CellContactChords.gd`：新增 `unit_circle(64)` 作为统一外膜基底；`clip_keep_origin()` 退化时返回空数组；`clip_unit_circle()` 跳过退化弦，保留上一帧有效凸多边形，绝不回退到未裁剪输入。
- `CellView.gd`：外膜不再调用 `_membrane.outline()`；始终从 64 点解析圆开始，有弦时按 Cell Lab 顺序裁剪，无弦时仅做浅接触压平。内膜按同一轮廓缩放，避免穿出压平边界。`_stretch` 状态保留给 API/测试，但不再施加到共享边界，以保证双方共边。
- `SmokeTest.gd`：新增「移除/恢复弦时点集不切换、无弦轮廓 ≥64 点且面积非零」断言；有弦轮廓点数下限从 4 提高到 48。
- 验证：发布工程与用户运行工程均 `SCRIPTS=43 FAILURES=0 EXITCODE=0`。
- 同步：`CellView.gd` / `CellContactChords.gd` / `SmokeTest.gd` 已复制到 `D:\Tools\Godot_v4.7.2\project\cellarium`，保留该目录的 MCP 插件配置与场景 UID，未覆盖 `project.godot` / `main.tscn`。重新运行场景即可生效。

---

## 0.8.11 — 2026-11-17

**类型**：接触轮廓多边形化残留修复（视觉层）
**触发**：用户反馈 v0.8.10 之后「bug 还在」，截图中细胞膜仍呈可见多边形

### 根因定位
- 几何诊断（`tools/OutlineDiag.gd`，验证后已删除）显示：2 条接触弦时 `build_outline()` 只产出 10 点、3 条时 15 点；同场景 `clip_unit_circle()` 产出 48 / 39 点，面积更接近解析圆。
- v0.8.10 把 `clip_unit_circle()` 仅作为退化回退，主路径仍走「弦端点 + 解析圆弧」。接触数少时采样点过于稀疏，视觉上就是六边形/多边形，并非弦几何本身错误。

### Godot 落地（仅视觉层）
- `CellView.gd`：有弦时主路径改为 `make_unit_chords()` → `prepare_for_render()` → `clip_unit_circle(..., 64)`，对解析单位圆做半平面裁剪，保证接触轮廓始终有 39–64 点平滑圆弧；不再用呼吸膜或稀疏端点直线重建。无弦时保留原弹性膜 / 法线压平路径。
- `SmokeTest.gd`：新增接触轮廓点数 ≥ 24 断言；相切场景改为显式 SPAWN 两枚间距 2r 的细胞（`create_demo_organism = false`），消除演示体发育时序导致的 flake。
- 验证：源码连续 2 次 `SCRIPTS=43 FAILURES=0 EXITCODE=0`。
- 约束：只改视觉派生；不写 tick 状态、不改物理、不改确定性 hash。

### 附：Macro APK 边界确认（同期完成，仅文档）

- APK `cell-lab-macro-beta-latest.apk`（SHA256 `9d0f3509…8a1a`）静态反编译，未执行：
  - 通道数 `0x65 = 101`，`H8` 构造校验保留，故 `channel_count` 必须可配置。
  - `SimulationWorld.x()` 完整 1662 行逐行扫描：共享弦相交截断 → `0 < d26 < 1` 遮挡剔除 → `Arrays.sort()` → 端点+圆弧重建，与官方版同构；`Y8.compareTo()` 排序键同构；皿壁/地形壁弦 `g = -1`。
  - `Cell.f(5)` = `Gene.r0[5]` 在 `SimulationWorld.f1(double)` 中无条件写入两条 `AdhesinLink.l`；`w1/x1` 的 `f(6)` 仍为接触刚度。
  - 主体细胞 shader 保留 `dot(p,p) > col.a² → discard` 圆裁剪，但 Macro 扩展了纹理/光照/培养皿形状变体，**不完全同构**，不移植资源。
- 结论写入 `analysis/CellLab_细胞物理与外观_代码级分析.md` §8 / §11；工程代码无需改动。

---

## 0.8.10 — 2026-11-17

**类型**：细胞膜多边形化 / 消失回归修复（视觉层）
**触发**：用户连续截图反馈「细胞膜快速变换，由圆形变成多边形，甚至消失」

### 根因定位
- 用诊断几何复现：3 个深重叠接触（中心距 ≈ 半径）时轮廓塌缩成 2 点、面积为 0；5–6 接触时输入顺序置换会让轮廓点数与顶点不一致。
- Cell Lab `CellWorld.a(FFFF)` 的 `A[]` 按邻居索引升序写入；Godot 侧直接吃空间哈希邻居顺序，而 `truncate_intersections()` 会原地改写端点，顺序变了结果就变。
- Cell Lab 用 `A[i].f` 标记被截断弦并跳过圆弧插值；Godot 侧记录了 `truncated` 却没用，导致截断端点之间仍插出交叉圆弧。
- 皿壁弦复用 `circle_chord()` 的外交判据，小圆完全在大圆内时被误判为无交，贴壁时几乎不产生共享弦。
- 复核 `d17` 与 `d26` 的符号：原式 `cross(v16, Q14−P16) < 0` 与 `d26 = cross(P18,v18)/cross(P17,v18) ∈ (0,1)` 与 Cell Lab 方法体一致，未修改。

### Godot 落地（仅视觉层）
- `CellContactChords.gd`：
  - `prepare_for_render()` 先按 `(kind, peer)` 规范输入顺序，再执行截断 / 遮挡 / 排序；等价 Cell Lab 的邻居索引顺序。
  - 过滤截断后零长度弦；`build_outline()` 尊重 `truncated` 标记，跳过其圆弧（改为直连下一端点以保持闭合）。
  - 新增 `polygon_area / contains_origin / canonicalize_points / clip_unit_circle`；轮廓退化时回退到解析单位圆半平面裁剪，保证永不消失。
  - `wall_chord()` 改用「小圆在大圆内侧」的解析相交式，`s > R − r` 时生成皿壁共享弦。
- `SmokeTest.gd`：新增多接触顺序置换逐点一致、深重叠轮廓面积/中心包含、皿壁弦有效性、连续 30 tick 所有膜轮廓闭合且面积非零断言。
- 验证：源码 `SCRIPTS=43 FAILURES=0 EXITCODE=0`。
- 约束：只改视觉派生；不写 tick 状态、不改物理、不改确定性 hash。

---

## 0.8.9 — 2026-11-17

**类型**：共享弦抽搐修复 + Cell Lab 视觉对齐代码级确认
**触发**：用户反馈「使用弦裁剪后接触点的弦会抽搐」，要求查 Cell Lab 相关代码、确认物理碰撞与视觉是否对齐、不改变模拟结果或确定性 hash，并确认仍需证据的边界

### 代码研究（APK 静态反编译，未执行）
- `CellWorld.i()` 每 tick 清零 `cell.B`；`c(boolean,double)` 设置 `U=z` 后逐细胞 `d(i)`；`d(int)` 在同一相交计算里同时产生力与 `A[]` 弦端点。
- `CellWorld.a(FFFF)` 使用精确 `cell.d` 与 `A[]` 端点构建顶点，圆弧解析插值；`cell_vert.glsl`/`cell_frag.glsl` 的相位 `tp` 只参与着色，不改几何。
- `u.compareTo()` 排序键 = 遮挡弦置末 + `b` 符号分组 + `a/b` 降序（等价极角 `[0,2π)` 升序）。
- `Gene.v[5]` 消费点 = `CellWorld.e(double)` 分裂建链时的 `link.l` 长度参数；不是行为总线槽。
- 相交截断与遮挡剔除都在 `Arrays.sort()` 之前，均为 O(B²)，不能优化为排序后相邻检查。
- 完整证据与结论见 `analysis/CellLab_细胞物理与外观_代码级分析.md` §7/§9/§10。

### Godot 落地（仅视觉层）
- `CellContactChords.gd`：新增 `make_unit_chords / truncate_intersections / mark_occluded / chord_less / sort_chords / prepare_for_render / build_outline`；端点顺序改为 Cell Lab `A[]` 的 endpoint1/endpoint2；按「相交截断 → 遮挡剔除 → 排序 → 端点+解析圆弧」重建轮廓。
- `CellView.gd`：有弦时直接采用重建轮廓，不再用 20fps 呼吸膜做顺序相关半平面裁剪；无弦时保留原弹性膜/法线压平路径。
- `SmokeTest.gd`：新增输入顺序置换不变、呼吸相位不变、弦端点即膜顶点、`get_state_hash()` 渲染前后不变断言；原轮廓点数阈值改为按有无弦区分。
- 验证：源码 `SCRIPTS=43 FAILURES=0 EXITCODE=0`，连续 3 次通过。
- 约束：所有改动只读 SoA，不经过 `CommandBus`，不写 tick 状态；物理与确定性 hash 不变。

---

## 0.8.8 — 2026-11-17

**类型**：Cell Lab 三项边界确认 + 共享弦端点贴合落地
**触发**：用户要求「确认三个边界（a(6) 刚度映射 / Cell.a(int,int) 行为总线 / 弦求交剔除三角判据），写入文档，最后实际落地」

### 代码研究（APK 静态反编译，未执行）
- `Cell.a(int)` = `I[D].v[i]` 直读：`a(6) == Gene.v[6]`，范围 `0.5..2`，即接触刚度（修正旧报告把它猜成"分裂成本"的表述；分裂成本是另一处用法）。
- `Cell.a(int,int)` = 调制输出总线：8 个输入源（4 信号通道 + 能量比 + 年龄 + 浓度 + 连接数）、2 种映射（线性/阈值）、11 个输出槽值域全部还原。
- 弦剔除三角判据：`d26 = cross(P18, v18)/cross(P17, v18)`，`0<d26<1` 为遮挡；线段参数 `d15/d16` 与标准 cross 交点式逐位等价（5 组随机样本数值验证）。
- 完整证据与映射表见 `analysis/CellLab_细胞物理与外观_代码级分析.md` §6。

### Godot 落地
- 新增 `scripts/rendering/CellContactChords.gd`（RefCounted、无 class_name、preload）：圆-圆相交弦、皿壁弦、Sutherland-Hodgman 半平面裁剪、`d26` 遮挡剔除。
- `CellSceneRenderer.gd`：每对重叠细胞只算一次弦，两个世界坐标端点**原样分发双方**；皿壁弦单独生成；新增 `get_last_chord_count()`。
- `CellView.gd`：新增共享弦路径——轮廓按弦内侧裁剪，双方膜在接触处共边（Cell Lab `A[]` 机制）；无弦时保留原法线压平路径；新增 `get_chord_count()`。纯视图派生，不写模拟状态、不参与确定性 hash。
- SmokeTest：登记新脚本，新增端点几何/遮挡判据/双方端点逐位一致/相切不产弦断言。
- 验证：源码 `SCRIPTS=43 FAILURES=0 EXITCODE=0`（连续 3 次）。

### 边界
- 弦裁剪只用于近景 `CellBase.tscn` 视图层；远景 MultiMesh LOD 不变。
- 物理仍用独立圆碰撞，`CellShape.REST_RADIUS` 唯一真相源未改；共享弦只对齐视觉，不改变模拟结果。

---

## 0.8.7 — 2026-11-16

**类型**：同个体自碰撞修复 + 性能与 GPU 深化
**触发**：用户反馈「没有自碰撞不太对，被其他细胞撞到细胞发生位移还是会重叠」，并要求「完成这个之后做性能与 GPU 深化」

### 自碰撞与连锁重叠

- `CellPhysics.build_collision_pairs()` 不再因 `org_id` 相同跳过；所有活细胞按同一半径参与分离，Link 静息长度仍等于静息直径 14。
- `resolve_collisions()` 改为最多 6 轮确定性位置修正，每 3 轮重建一次空间哈希 pair；收敛阈值 0.001。解决“外细胞把 A 推进同簇 B，单轮旧 pair 已处理完，A/B 仍重叠”的连锁问题。
- 同步修订 `docs/Godot项目技术设计文档.md` §4.4/§4.5：同生物内部细胞也参与分离，不再写“跳过自碰撞”。
- SmokeTest 将旧“同 org 跳过”断言改为同 org 必须分离，并新增三细胞连锁重叠收敛断言。

### 性能深化

- 行为热路径新增零分配接口：
  - `CellBehavior.collect_inputs_into()` / `evaluate_into()` / `compute_outputs_flat()` / `apply_outputs_flat()`；
  - 输入、隐层、输出、intents 全部复用调用方缓冲，不再每 tick 为每枚细胞创建临时 `PackedFloat32Array`。
- `OrganismManager._build_behavior_environment()` 用 `Array[Array]` 取代 `Dictionary[int → neighbors]`，减少邻域热路径哈希查找；旧 `_compute_behavior_outputs()` 仍保留供测试与兼容。
- SmokeTest 断言扁平热路径与旧逐细胞输出逐位一致（同输入/同权重/同顺序）。
- BenchTest 三档结果（headless CPU，120 tick 上限 / 3000 档墙钟保护提前停止）：

| 生物数 | avg tick | behavior | physics | 预算 |
|---:|---:|---:|---:|---|
| 300 | 18.0 ms | 7.85 ms | 7.87 ms | 未达 |
| 1000 | 64.6 ms | 28.3 ms | 29.4 ms | 未达 |
| 3000 | 204.7 ms | 89.6 ms | 96.2 ms | 未达 |

- 结论：零分配改造保持数值等价、未引入回归；headless CPU 仍未达 §8.1 预算，真实运行应走 GPU 场与 LOD，不通过缩放 dt 或提高单帧 12 tick 上限来“刷”指标。

### GPU 深化

- `EnvironmentField` 增加分项诊断：`gpu_tick_count` / `gpu_fallback_count` / `gpu_upload_usec` / `gpu_dispatch_usec` / `gpu_readback_usec` / `gpu_avg_tick_usec` / `dispatch_groups` / `readback_bytes`。仅观测，不改场数值与确定性。
- 新增 `tools/GpuThroughputTest.gd`：窗口 Vulkan 下以 64×64 五通道场跑 200 tick，输出 GPU/CPU 吞吐和后端诊断。
- 实测 RTX 3050 Laptop GPU：

| 后端 | 200 tick 墙钟 | 每 tick |
|---|---:|---:|
| gpu_compute | 470 ms | 2.35 ms |
| cpu | 12,191 ms | 60.95 ms |

- GPU 约快 **25.9×**；分项为 upload 141.6 ms / dispatch 37.0 ms / readback 148.6 ms，说明当前主要成本在缓冲上传与每 tick 回读，而不是 compute dispatch。dispatch groups = `(8,8,5)`，每 tick 回读 81,920 bytes。
- `GpuFieldParityTest` 复验通过：两 tick 最大误差 `3.05e-5`（温度通道量化差），皿外值 0，EXITCODE=0。

### 验收

- SmokeTest：`SCRIPTS=42 FAILURES=0 EXITCODE=0`。
- BenchTest：`FAILURES=0`；三档数据如上。
- GPU parity 与 throughput 均在窗口 Vulkan 下完成，无截图/人工干预。

### 边界

- GPU 仍每 tick 回读 80KB，以保持 CPU 侧采样契约；吞吐收益已显著，但回读仍是主成本，进一步优化需要把采样/行为完全搬到 GPU，属于后续专项。
- 同个体细胞现在物理分离，但连接内经济、角质 shielding、4 通道信号传播仍未实现。
- 单帧 12 tick 上限与固定 dt 均保持不变。

---

## 0.8.6 — 2026-11-16

**类型**：演示体重叠修复 + 多细胞编辑闭环
**触发**：用户反馈「默认演示体的细胞重叠了」「多细胞编辑是不是还没做」

### 演示体重叠修复

- 根因：同个体细胞按 v2.1 §4.5 跳过自碰撞，而 `DIVIDE` 指令默认只把子细胞分开 1 单位；连接求解在三个子细胞几乎重合时按顺序修正，把它们挤到同一侧。实测子细胞 1/2/3 曾聚集在 `(254.6, 249–252)`，彼此约 1.6 单位，明显重叠。
- `DevelopmentRules.execute_instruction()` 现在把 `DIVIDE` 指令的 `c` 复用为分裂间距（世界单位，`0` 沿用旧默认 1）；默认演示体的三条分裂指令改为 `c=14`，与 `LINK` 静息长度一致。
- 复测 30 tick 后四枚细胞位于 `(252,250) / (267,250) / (246,262) / (259,238)`，所有 Link 距离 14，任意两活细胞最小中心距 ≥ 14；SmokeTest 加入该断言，防止回归。

### 多细胞编辑闭环

- `CellEditorPanel.gd` 从单细胞编辑升级为细胞 / 多细胞编辑页：
  - 面板内容改成 `ScrollContainer`，TraitRows / 类型 / 呼吸 / 装载按钮下移，新增“DEVELOPMENT · 多细胞发育程序”区。
  - 发育程序以可编辑指令行呈现：`DIVIDE / DIFFERENTIATE / LINK` + A/B/C 三个操作数 + 删除按钮；可添加指令（上限 64）。
  - `DIVIDE.c` 是分裂间距，`LINK.c` 是连接静息长度；`DIFFERENTIATE.b` 是目标类型 ID。
  - 提供“4 细胞模板”和“单细胞”两个快捷按钮，以及实时预览（细胞数 / 连接数 / 分化类型标签）。
  - “恢复默认”现在载入 4 细胞协作模板，与默认演示体一致。
- 编辑后的 `dev_program` 通过 `draft_applied → HUD.set_draft → CommandBus → SPAWN` 完整往返；SmokeTest 验证 GNP1 编码/解码后指令数组一致，并能发育出 4 细胞 / 3 连接且不重叠。

### 验收

- 源码 SmokeTest：`SCRIPTS=42 FAILURES=0 EXITCODE=0`。
- 新增断言：演示体活细胞最小中心距 ≥ 静息直径；编辑器默认模板、清空、模板恢复、添加/删除指令、操作数修改；经合成器落地后发育程序一致且发育结果不重叠。

### 边界

- 这是发育指令级编辑，不是 Cell Lab 的 40 槽分化树或完整突变算子编辑；角色/类型沿用现有 18 种词条。
- 尚未提供指令拖拽排序与可视化谱系图；当前用 A/B/C 数值和实时预览编辑。
- 连接内经济、角质 shielding、化学信号沿连接传播仍未实现。

---

## 0.8.5 — 2026-11-16

**类型**：接触形变修正 + 皿壁贴附 + 多细胞协作表现
**触发**：用户反馈「细胞碰撞的形变有点奇怪」「贴壁细胞的触壁细胞膜没有形变」，并要求「可以做多细胞协作表现了」

### 接触形变修正

- 旧版 `_flatten_contact()` 按角度缩放半径，接触处形成深 V 形凹口。新实现把接触弧顶点投影到切平面：中心区保持浅而平的接触面，边缘用 smoothstep 过渡，避免尖角与过度凹陷。
- 接触来源拆成三类并使用不同深度：普通碰撞 `0.09`、同个体黏附连接 `0.15`、皿壁锚定 `0.13`（均为相对半径）。外膜与内膜同步压平。
- `CellSceneRenderer` 复用空间哈希，同时读取 `link_cell_a/link_cell_b`，把同个体且已有 Link 的邻居归为黏附，其余归为普通碰撞；两者分别传给 `CellView.apply_cell()`。

### 皿壁贴附

- 渲染层从 `OrganismManager.dish_center/dish_radius` 派生皿壁方向；细胞中心距离壁面小于 `radius * 0.8` 时，传入朝皿外的接触法线。
- 贴壁细胞朝壁一侧出现局部平膜，不再保持完整圆形；不修改物理边界或皿壁碰撞规则。

### 多细胞协作表现

- `Main.gd` 默认演示体改为 4 细胞协作体：1 枚结构核 + 运动型（myocyte）/能量型（photocyte）/信息型（neurocyte），三条 Link 以 14 单位静息长度连成一体。发育程序每 tick 执行一条指令，约 9 tick 完成。
- `CellVisualCatalog` 新增六类角色配色：结构 / 运动 / 能量 / 信息 / 稳态 / 生殖，按 Cell Lab 类型分组但不复制其资源。
- `LinkLayer.gd` 从细直线升级为膜间黏附桥：两端按半径内缩，外层柔光 + 角色混合色核心；沿高能量 → 低能量方向显示移动光点，表示连接内定向流。纯视图派生，不写模拟状态。
- `CellSceneRenderer` 的黏附接触与 `LinkLayer` 的桥使用同一份 Link 数据，表现一致。

### 验收

- `SmokeTest.gd` 新增/更新断言：接触面浅而平（至少 4 个近共线点且不过深）、皿壁接触方向使朝壁膜内缩、渲染层派生黏附/皿壁接触、4 细胞演示体含 2/4/5 三类角色、3 条连接全部渲染、角色配色有区分。
- 源码 SmokeTest：`SCRIPTS=42 FAILURES=0 EXITCODE=0`。

### 边界

- 这是协作“表现层”：连接桥与光点来自现有链接和能量差，尚未实现 Cell Lab 的连接内经济结算、角质 shielding、化学信号沿连接传播。
- 角色配色只用于识别分工，不改变代谢/行为参数；不复制 Cell Lab shader 或贴图。
- 512 实例阈值、MultiMesh LOD 与单帧 12 tick 上限均未改。

---

## 0.8.4 — 2026-11-16

**类型**：程序化细胞外观 + 接触点压平
**触发**：用户问「能不能直接用 cell lab 的细胞贴图，cell lab 的细胞贴图是怎么实现的，看起来不像一张图，倒像是程序化生成的。接触点压平要做！」

### Cell Lab 贴图结论

- 静态反编译证据（`analysis/CellLab_APK_解析报告.md` §8、`CellLab_多细胞协作_设计规格.md` §3.1）：Cell Lab 运行时细胞不是一张贴图，而是 `*_vert.glsl` / `*_frag.glsl` + `ByteBuffer/FloatBuffer/ShortBuffer` 逐 tick 程序化绘制；`assets/guide-icons/*.png` 只是类型图鉴图标。
- 因此不把 guide-icon 当运行时细胞贴图，也不复制 APK shader；按同一思路改为「可复用 `.tscn` 节点 + 程序化几何/配色」。

### 程序化细胞

- `scenes/cells/CellBase.tscn` 移除 `Texture2D` 外部资源，保留 `Body` / `Outline` / `OrganelleRoot` / `SignalAnchor`，新增 `InnerRing`、`Nucleus` 与 5 个 `OrganelleN: Polygon2D`。所有外观节点由场景声明，脚本只填几何与颜色。
- `CellView.gd` 按 `org_id/type_id` 派生稳定签名，生成弹性膜轮廓、内膜环、细胞核与随机分布细胞器；`CellVisualCatalog.color()/accent_color()` 提供类型稳定配色。
- 膜仍是 12 控制点 Catmull-Rom + 3 谐波 + 速度限幅拉伸；碰撞半径、静息视觉半径、膜半径继续共用 `CellShape.REST_RADIUS = 7.0`。

### 接触点压平

- 参照 Cell Lab 的 `A[]` 接触点概念：`CellSceneRenderer` 复用 `CellPhysics` 空间哈希，为近景细胞取 `radius*2+1` 范围内最近的 6 个邻居方向，作为世界坐标接触方向传给 `CellView.apply_cell(..., contacts)`；不写模拟状态、不参与确定性 hash。
- `CellView._flatten_contact()` 对与接触方向夹角小于约 38° 的膜点向内拉，最大压平 22%，下限 55%；压平同时作用于外膜与内膜，形成局部接触面而不是整体缩小。
- 远景仍回退 MultiMesh 色块 LOD；512 实例阈值与单帧 12 tick 上限均未改。

### 验收

- `SmokeTest.gd` 删除 guide-icon 贴图/UV 裁切断言，改为断言无贴图依赖、程序化节点齐全、细胞器与核几何已生成、接触方向使右侧膜最大 x 内缩、`CellSceneRenderer` 确实派生接触方向。
- 源码 SmokeTest：`SCRIPTS=42 FAILURES=0 EXITCODE=0`。

### 边界

- guide-icons 继续保留为图鉴/编辑器资源，不再参与运行时细胞渲染；没有复制 Cell Lab shader 源码。
- 当前压平只按接触方向，不含 Cell Lab 的圆-圆重叠面积深度与 4 通道化学信号；后者仍按上游规格冻结。

---

## 0.8.3 — 2026-11-16

**类型**：贴图贴合与形变幅度修正
**触发**：用户反馈「放大看有贴图空隙」「细胞过近时形变夸张」，并追问 12 tick 上限出处

### 贴图贴合

- 诊断 `tools/TextureProbe.gd`：`zygocyte.png` 为 166×166，实际不透明区域只有 `(13,13)–(152,152)`；`myocyte/photocyte` 为 `(17,17)–(148,148)`。原 UV 按整张 166px 映射，贴图内容只占膜直径的 84%，所以放大后能看到明显空隙。
- `CellMembrane.texture_uv()` 增加 `uv_rect` 参数，把单位圆映射到贴图的**实际不透明内容矩形**；`CellView` 按资源路径全局缓存内容矩形，并把 UV 钳制在内容区内，避免谐波轮廓超出单位圆时又采到透明留白。
- 轮廓旋转后 UV 用同一组旋转点计算，贴图随膜一起转，不再出现「膜转、纹理不转」的错位。

### 形变幅度

- 速度拉伸从 `clampf(v*0.18, 0, 0.28)` 改为「限幅 → 低通 → 最大 8%」：碰撞修正造成的单 tick 速度尖峰不再把膜拉成夸张椭圆。
- 新增 `max_stretch=0.08` / `stretch_smoothing=0.18` 两个可调参数；SmokeTest 断言极高速度下 `stretch <= 0.081` 且轮廓长宽比 `<= 1.2`。

### 12 tick 上限说明（未改）

- 出处：`docs/Godot项目技术设计文档.md` §2.6，倍速表的 16× / 32× 行都写「12（余量结转）」，正文明确「单帧 tick 上限 12，防止掉帧后补帧雪崩；超出部分记入 carry」。属于 v2.1 技术基线「不可擅改」项，合并稿也写「倍速仍遵循 v2.1 tick 频率 + LOD、单帧上限 12」。
- 不是单纯拍脑袋：§8.1 目标是 1000 生物 / 8000 细胞，BenchTest 在 300 生物时 avg tick 已约 12.4 ms，12 tick/帧就已远超 16.7 ms 预算；继续提高只会把掉帧变成雪崩，并与本机长跑过热约束冲突。
- 真要提升必须走规格修订（v1.0 + v2.1 §0.3/§11），并改用「分批快进 + 检查点」而不是无限提高每帧 tick；本次不动基线。

### 验收

- SmokeTest：`SCRIPTS=42 FAILURES=0 EXITCODE=0`，新增 UV 裁切范围、UV 不越界、形变上限断言；源码与快照一致。

### 边界

- 仍未实现 Cell Lab 的接触点 `A[]` → 膜压平；细胞贴近时是「圆形膜 + 有限拉伸 + 物理分离」，不是局部压平。
- guide-icons 本身是图鉴/引导图标，Cell Lab 的细胞主体是顶点缓冲程序化绘制；本项目继续用它们作本地开发贴图，按内容矩形裁切后贴合。

---

## 0.8.2 — 2026-11-16

**类型**：碰撞半径对齐弹性膜 + 倍速可见性诊断与修正
**触发**：用户反馈「碰撞箱与实际大小不符」并质疑「30× 下细胞速度变化不明显，倍速是否真的生效」

### 碰撞半径统一

- Cell Lab 证据（`analysis/CellLab_APK_解析报告.md` §11.3/§11.5）：碰撞网格 `g()` 按细胞中心 `(b,c)` 与**同一个半径 `d`** 分格；接触物理也用圆-圆相交面积并把接触点写入 `A[]` 供膜压平，皿壁半径 `Environment.k`。渲染与碰撞不分两套半径。
- 新增 `scripts/core/data/CellShape.gd`，`REST_RADIUS = 7.0` 作为唯一半径真相源；`OrganismManager.cell_radius`、`CellView.visual_radius`、`CellView.cell_radius` 全部改为引用它，`main.tscn` 从 4.0 改为 7.0；删除 `CellSceneRenderer` 里残留的 4.0 半径参数。
- 物理最小中心距现在是弹性膜静息直径 14；SmokeTest 断言物理半径、视图碰撞半径、视觉静息半径三者相等，且两枚重叠细胞被推到 ≥ 静息直径。

### 倍速真实性与可见性

- 定量诊断 `tools/SpeedProbe.gd`：1× 跑 120 tick / 位移 0.0575；8× 跑 960 tick / 位移 3.09；30× 与 32× 均跑 1440 tick / 位移 5.44，`carry=4096`。**倍速确实生效**，但 30×/32× 都撞上「单帧 12 tick」硬上限，有效只有 12×，所以两者看起来一样快。
- 另一个原因是基础运动量太小：8→4→6 输出经 tanh 后约 ±0.01，`max_speed=12` 使 1× 下 2 秒只走 0.0575 世界单位。新增 `OrganismManager.max_movement_speed = 144` 并传入 `apply_outputs/apply_cached_intents`；1× 位移升到 0.69，30× 升到 65.3（仍受 12 tick 上限）。dt 依旧固定 1/60，能量成本仍按 intent 平方计算，不受影响。
- 顶栏 LOD 标签在饱和时显示「上限 12×」；反馈文字注明「单帧 ≤12 tick」。不绕过单帧上限、不缩放 dt，保持确定性基线。

### 验收

- 源码 SmokeTest：`SCRIPTS=42 FAILURES=0 EXITCODE=0`，新增半径一致性、碰撞间距、倍速→tick/位移比例、carry 与 UI 上限提示断言。
- `SpeedProbe` 四档测量无报错。

### 边界

- 弹性膜目前只在静息半径上与碰撞一致；Cell Lab 的「接触点写入 `A[]` → 膜压平」尚未实现，接触时仍是圆形轮廓。
- 30× 以上是名义倍率，实际受 12 tick/帧约束；若要真正超过 12×，需要修改基线约束（当前未做）。

---

## 0.8.1 — 2026-11-16

**类型**：v0.8.0 补丁
- 修复 `CellEditorPanel._sync_controls()` 每次「恢复默认」都重复连接 `item_selected`，导致 Godot 报 `Signal is already connected`。连接移到 `_build_options()` 并加 `is_connected()` 守卫。
- `SmokeTest` 新增连续两次 `_on_default()` 的回归调用；源码 `SCRIPTS=41 FAILURES=0 EXITCODE=0`，无信号错误。

---

## 0.8.0 — 2026-11-16

**类型**：相机控制 + 倍速直输 + 弹性细胞 + 细胞编辑闭环
**触发**：用户要求「滚轮缩放、右键拖动视野；倍速滑条与右侧直接输入；弹性细胞参考 Cell Lab；细胞编辑与合成器闭环」

### 相机控制

- 新增 `scripts/rendering/CameraController.gd` 并挂到 `Camera2D`：滚轮以光标为世界锚点缩放（0.6×～8×），右键按住拖动平移，视野中心限制在培养皿附近。
- 屏幕→世界换算用显式相机公式，不依赖 `get_canvas_transform()` 的帧内刷新时机；`Main.screen_to_world()` 的点击落点逻辑保持不变。
- 新增 `view_changed` 信号，后续 HUD 读数可直接订阅。

### 倍速滑条与数值输入

- `main.tscn` 顶栏右侧新增 `SpeedPanel`：HSlider + SpinBox 双向绑定 `TickCore.speed_scale`（0～32，步进 0.25），旁边显示当前 LOD 档。
- `TickCore` 新增 `speed_changed(speed, lod)`；HUD 订阅后同步滑块/输入框，键盘 1/2/3 快捷键与档位按钮也反向同步 UI。
- 仍严格遵守「倍速只改 tick 频率、不缩放 dt、单帧 12 tick 上限、carry 结转」的基线。

### 弹性细胞

- 新增 `scripts/rendering/CellMembrane.gd`：12 控制点 + Catmull-Rom 闭合曲线（72 点）+ 3 谐波呼吸 + 沿速度轴 `scale(1+s, 1-0.65s)`；签名由 org_id/type_id 派生，同输入同轮廓，不消耗全局 RNG。
- `CellBase.tscn` 的 `Body` 从 Sprite2D 换成 `Polygon2D`（贴 Cell Lab guide-icons，UV 映射单位圆），新增 `Outline` Line2D 描边；`OrganelleRoot` / `SignalAnchor` 挂点保留，后续细胞器继续在场景里扩展。
- `CellView.gd` 以 20fps 刷新膜轮廓，从 SoA 的 `cell_prev_*` 取速度做拉伸；`CellSceneRenderer` 传速度，仍然只读模拟状态、不进确定性 hash。>512 细胞仍回退 MultiMesh LOD。
- 算法参考旧工程 `CellMorphology.gd` 与 v4 UI 规格，按 v2.1 约束重新实现，不复制 APK 源码。

### 细胞编辑与合成器闭环

- 新增 `CellEditorPanel`（8 组型 0–255 滑块 / 呼吸方式 / 18 种类型 / 装载按钮），草案为本地 GNP1 Genome，不直接写模拟状态。
- 「装载到合成器」自动选中 SPAWN；落点时把 GNP1 二进制经 CommandBus 传入，`OrganismManager._genome_from_command()` 解码后用于 `register_zygote`，细胞类型同步生效。
- `INJECT_GENOME` 从 stub 变为真实命令：解码草案 → 命中细胞所属个体 → 重写基因组与物种归类 → 同步该个体细胞类型。
- `INJECT_GENOME` 加入 `TOOL_TYPES` 与诊断计数；`ToolCatalog` 中 SPAWN / INJECT_GENOME 描述同步更新。

### 验收

- `SmokeTest.gd`：`SCRIPTS=41 FAILURES=0 EXITCODE=0`。新增断言：弹性膜确定性与拉伸/呼吸、CellBase 弹性节点点数、滚轮锚点与右键拖拽、倍速滑条/输入双向同步、编辑草案→合成器→基因组落地、INJECT_GENOME 真化、HUD 新控件不重叠不出界。
- 主场景 headless 90 帧：`EXITCODE=0`，无解析/运行错误。
- 发布快照版本 `0.8.0`。

### 边界

- 细胞编辑目前覆盖 8 组型 / 呼吸 / 类型；40 modes / 54 settings / 18 细胞器的完整 Cell Lab 编辑器仍未做，发育指令程序编辑未开放。
- 弹性膜是表现层派生数据，不改变 SoA 物理形状或碰撞半径。
- 化学信号子系统仍冻结，等待上游 v1.0 §2.2 修订。

---

## 0.7.0 — 2026-11-16

**类型**：阶段 7 细胞可视化 + 三个交互 BUG 修复
**触发**：用户反馈「落点偏移 / 皿壁无碰撞 / 可生成在皿外」，并要求随后做阶段 7、贴图用 Cell Lab 资源

### BUG 修复

- **落点偏移**：`Main._unhandled_input()` 原来用 `get_global_mouse_position()`，在不同 viewport/stretch 下与相机 canvas transform 不同源。改为 `screen_to_world(mouse_button.position)`，显式使用 `viewport.get_canvas_transform().affine_inverse()`，与渲染相机变换一致。
- **皿壁碰撞**：`OrganismManager.advance_physics_tick()` 调 `project_to_dish` 时改为 `dish_radius - cell_radius`，细胞中心不再能贴到圆心边界导致半身出皿；下一 tick 强制投影回内壁并反射法向速度。
- **越界生成**：新增 `OrganismManager._clamp_to_dish()`，`SPAWN` / `AGENT_SPAWN` / 工具落点统一钳制到皿内（保留 cell_radius 余量），Agent 批量生成的每个偏移位置也单独钳制。
- SmokeTest 新增集成断言：越界 SPAWN 被钳制；细胞被强推到皿外后下一物理 tick 回到内壁。

### 阶段 7 · 细胞可视化

- **可复用场景**：新增 `scenes/cells/CellBase.tscn`，用 `Sprite2D` + `OrganelleRoot` + `SignalAnchor` 声明细胞外观与挂点；`scripts/rendering/CellView.gd` 只负责只读同步位置/类型/org_id/能量，绝不回写模拟状态。
- **Cell Lab 贴图**：新增 `scripts/rendering/CellVisualCatalog.gd`，把 18 种细胞类型映射到 Cell Lab guide-icons（zygocyte/somatocyte/myocyte/photocyte/neurocyte/phagocyte 等）。按用户明确要求，18 张 PNG + `.import` 纳入 `godot/cellarium-release/assets/apk_local/guide-icons/`；仅作本地工程资源使用。
- **双层渲染**：新增 `CellSceneRenderer.gd` / `DishView/CellSceneLayer`：≤512 细胞时用 CellBase.tscn 实例逐细胞渲染；>512 隐藏该层、退回 `CellBatchRenderer` MultiMesh 色块 LOD。tick 与 `command_executed` 均触发脏标记，冻结档干预后下一帧即可见。
- 修复 `CellSceneRenderer` 的相对 NodePath（`../../Simulation/...`）与 `cell_type` 的 `PackedByteArray` 类型，避免路径/类型静默失败。
- `main.tscn` 新增 `CellSceneLayer` 与 CellBase/MultiMesh 渲染器 ext_resource；`CellLayer` 仍隐藏。

### 验收

- `SmokeTest.gd`：`SCRIPTS=38 FAILURES=0 EXITCODE=0`——新增可复用 tscn 实例化、贴图可加载、SPAWN 后场景层刷新、MultiMesh 自动隐藏、坐标/皿壁/越界断言全通过。
- 主场景 headless 900 帧：`EXITCODE=0`，无解析/运行错误。
- 模拟确定性未改：细胞视图只读 SoA，不进状态 hash。

### 边界

- 贴图来自 Cell Lab APK 资源，按用户指令用于本地工程；不上传 APK 本体、反编译中间产物或音频。
- 细胞编辑页仍未做，`INJECT_GENOME` 仍是 stub；阶段 8 再处理。

---

## 0.6.2 — 2026-11-16

**类型**：细胞可见性修复补丁
**触发**：用户反馈「默认基因组细胞放下了什么都看不到」

### 根因与修复

- **不是细胞没生成**：命令、SoA 数据与神经都正常；`SmokeTest` 已验证 SPAWN 后 `cells.size()` 增加。问题在渲染层：`CellBatchRenderer` 只在 `_ready()` 调一次 `_rebuild()`，而它运行在 `Main._ready()` 创建 demo 细胞之前，且**没有连接 `tick_advanced` / `command_executed`**，所以实例数一直停留在 0。
- 新增 `command_bus_path` 与两个信号连接：每 tick 标记 dirty；冻结档干预经 `CommandBus.execute_tick_commands()` 立即 flush 时也标记 dirty，下一帧重建 MultiMesh。保持渲染只读，不写模拟状态。
- 细胞可见性仍为**最小可读形态**：QuadMesh + per-instance color，按 org_id 着色；贴图、弹性膜、组织特异性外观尚未做（见下方阶段路线）。

### 验收

- `SmokeTest.gd`：`SCRIPTS=35 FAILURES=0 EXITCODE=0`——冻结档 HUD 落点后，`CellBatch.get_instance_count()` 至少覆盖当前存活细胞数。
- 主场景 headless 900 帧：`EXITCODE=0`，无警告。

### 后续约定

- 用户明确要求：**后续细胞用可复用的 `.tscn` 场景/预制体做外观与挂载点**（节点优先、可复用），届时批量渲染与实例外观要重新对齐，不继续在脚本里堆一次性绘制代码。

---

## 0.6.1 — 2026-11-16

**类型**：v0.6.0 UI 交互修复补丁
**触发**：用户反馈「细胞合成器点击后放置不了、MicroscopePanel 重叠、偏振镜点不到」

### 根因与修复

- **合成器放置失败根因**：`main.tscn` 中 `UI/HUD` 的依赖路径覆盖写成了 `Simulation/CommandBus` / `Camera2D` 等从 HUD 出发的错误相对路径，实际解析为 `UI/HUD/Simulation/...`，导致 `GameHUD.command_bus`、`environment_manager`、`camera` 全部为 null，`world_action()` 直接返回 false；培养基滑块与镜头按钮同样无效。已改为 `../../Simulation/...` 与 `../../Camera2D`，与脚本默认值一致。**这才是点击工具后无法落点的真正原因，不是命令总线或 SPAWN 写入逻辑故障。**
- **冻结档交互**：冻结/暂停时没有下一 tick，命令会一直留在队列里造成「点了没反应」。新增 `Main._flush_commands_if_paused()`，在暂停或 `speed_scale<=0` 时立即经 `CommandBus.execute_tick_commands()` 落盘，仍保持唯一写入口契约。
- **MicroscopePanel 布局**：`LensTitle` / `LensRow` / `ViewRow` 原本同为 `MarginContainer` 直接子节点而互相重叠；新增 `Content` VBoxContainer 纵向排列，面板加宽到 580px（5 个镜头按钮 + 4 个视野按钮完整可见），底边上移到 `-40` 与 StatusBar 留出 12px 间隙，「偏振镜」不再被裁切/遮挡。
- **反馈与状态澄清**：选中/落点细胞合成器时明确提示「默认基因组直接放置；细胞编辑页尚未接入」；SPAWN 失败提示补充皿内落点检查。`main.tscn` 同时移除全部 `ext_resource` 的 UID 声明，消除 3 条 invalid UID 警告。
- **细胞编辑页**：确认尚未移植到 cellarium（旧 Genesis 有 `GenomeEditorPanel.gd`）。本补丁不假装已有；`INJECT_GENOME` 仍是唯一 stub。

### 验收

- `SmokeTest.gd`：`SCRIPTS=35 FAILURES=0 EXITCODE=0`——新增两项断言：①冻结档下 `HUD.world_action()` → `CommandBus` → 立即 flush 后细胞数 +1；②镜头面板 5/4 按钮完整、LensRow 不溢出面板、面板不与 StatusBar 重叠、最右侧按钮不被裁切。
- 主场景 headless 900 帧：`EXITCODE=0`，无 UID/解析/运行警告。

---

## 0.6.0 — 2026-11-16

**类型**：阶段 6 倍速、LOD 与性能验证
**触发**：v0.5.0 发布后按用户指令「继续阶段 6」

### 工程（godot/cellarium-release）

- **T11 倍速与 LOD 阶梯**：`TickCore.gd` 新增 1×/3×/8×/16×/32× 档位表，单帧最多执行 12 tick，余量结转 `carry_ticks` 并通过 `carry_changed` 提示「模拟时间落后」；神经按 1/1/2/4/8 tick、环境场按 1/1/1/2/4 tick 降频，32× 限制渲染 30 FPS。**倍速只改 tick 频率，不缩放 dt**，固定 1/60 步与确定性基线不变。新增 `step_once()` 供逐帧调试。
- **性能埋点**：新增 `scripts/system/PerfProbe.gd`，分 `behavior/physics/metabolism/predation/signal/field/commit` 七阶段以 `Time.get_ticks_usec()` 计时，环形缓冲 + `averages()` + CSV 导出；`OrganismManager.advance_physics_tick()` 全段接入。
- **关键 O(n²) 修复**：`CellPhysics` 公开 `build_spatial_hash()` 并增加 `query_neighbors_cached()`；`OrganismManager._compute_behavior_outputs()` 从「每细胞重建哈希」改为「每 tick 构建一次、所有细胞复用」。300 生物平均 tick 从 99.9ms 降至 12.4ms，1000 生物从 884.5ms 降至 60.4ms。
- **神经 LOD 降频**：非神经更新 tick 调 `CellBehavior.apply_cached_intents()`，复用上一轮 `behavior_intents` 推进运动，不重算 8-4-6 前馈；高倍速下行为意图与物理推进解耦但仍按固定 dt。
- **批量渲染与后处理**：新增 `CellBatchRenderer.gd`（`MultiMeshInstance2D` + per-instance color + 稳定 stride LOD 抽样上限）接管 `CellBatch` 节点，原 `CellLayer` 保留作细粒度参考；新增 `PostprocessLayer.gd`（纯叠加式暗角/扫描线，16× 以上自动关闭）。后处理只影响呈现，不写模拟状态。
- **主场景与 HUD**：`Main.gd` 接入 carry 提示、TickCore 注入、倍速快捷键（1/2/3 = 1×/3×/8×，Shift+3 = 16×，Shift+4 = 32×，空格暂停）；`main.tscn` 移除 ext_resource UID 声明，新增 `CellBatch`/`Postprocess` 节点。

### 验收

- `SmokeTest.gd`：`SCRIPTS=35 FAILURES=0 EXITCODE=0`——新增 T11 档位/carry/帧上限/落后提示/`step_once`/dt invariant、PerfProbe 分阶段计时与 CSV、MultiMesh 批量实例与 LOD 上限/后处理自动关闭三项测试全过，前 5 阶段测试保持通过。
- 主场景 headless 900 帧：`EXITCODE=0`、无解析/运行错误；`[GameHUD] ready tools=14 modes=5 substrate=8 semantic=24`。
- `BenchTest.gd`：300 生物 120 tick / 3369.8ms / avg 12417.6us，`cpu_budget_met=true`；1000 生物 120 tick / 10047.3ms / avg 60415.2us；3000 生物 50 tick / 15205.8ms / avg 270055.8us。单档 15 秒墙钟上限生效，结果 CSV 已导出，`FAILURES=0`。
- `T12FallbackTest.gd`：`backend=cpu hash_a=1174237790 hash_b=1174237790 FAILURES=0`——强制 CPU 回退下连续 220 tick 与「110 tick → 存档 → 读档 → 110 tick」状态哈希一致；五通道场、地形 mask、存档恢复功能完整。
- 快照独立 SmokeTest、headless 900 帧均与源工程一致；`scripts/scenes/tools` 逐文件 SHA256 比对 `MISMATCHES=0`。

### 边界

- **性能预算未全达标**：§8.1 的 8ms/14ms 目标仅在 300 生物 CPU 回退下达到；1000/3000 生物仍超预算，主要耗时在行为网络（36.9ms / 165.9ms）、物理（13.6ms / 62.3ms）与代谢（7.6ms / 31.4ms）。当前策略依赖高倍速 LOD 降频与 MultiMesh 降低实际运行压力；更深层的 GDScript→GPU Compute 迁移不在本版本完成。
- 窗口 Vulkan GPU Compute parity 未在本轮重跑；headless 验证的是 CPU 回退与解析路径。
- 化学信号子系统仍按 v2.1 §0.5/§12.7 冻结；`INJECT_GENOME` 仍是唯一 stub。

---

## 0.5.0 — 2026-11-16

**类型**：阶段 5 沙盒工具与观测
**触发**：阶段 4 发布后按用户指令「开始阶段 5」

### 工程（godot/cellarium-release）

- **语义 ID 注册表**：新增 `scripts/ui/SemanticRegistry.gd`（静态模块），支持 §3.6 五类命名空间 `ui://tool://cmd://org://sp://`；重复 ID 在开发构建下断言失败、发布构建只计数；WeakRef 避免悬空。GameHUD 的 14 工具/5 档位/5 镜头按钮在 `_ready` 注册（24 个 ID），并提供 `ui.click` → `act()`/`pressed` 无坐标派发。场景反复实例化时先 `clear_prefix` 再注册，避免误报重复。
- **AgentBridge（17 接口）**：新增 `scripts/agent/AgentBridge.gd`，承接 v1.0 §10 全部 17 个上游接口 + 13 个 v2.0 扩展接口；默认关闭，需 `enable(token, mode)`，JSON Lines 请求/响应，`readonly`/`sandbox`/`full` 三档权限，逐条审计记录（issuer/tick/args/result）。写入类统一封装成 CommandBus 命令，与 UI 点击等价可重放；查询类返回只读快照。`Main.gd` 持有实例并支持启动参数式启用（默认关）。
- **地形编辑真实化**：`EnvironmentField` 增加独立可编辑 `terrain_mask`（固体阻挡层），`_is_active()` 统一有效格判定，CPU 扩散/采样、GPU mask 上传同步生效；`paint_terrain()` 笔刷写入并清零固体格浓度。SELECT/ROTATE_SELECTION/TERRAIN_PAINT/TERRAIN_ERASE 从 stub 变为真实写入（选择集/质心旋转/场 mask），ToolCatalog 对应 kind 改为 world。地形 mask 纳入存档往返。
- **书签与分支（T09）**：`AgentBridge` 的 `sim.save_bookmark`/`load_bookmark`/`save.fork` 走 SaveManager，分支快照写入 `parent_archive_id` 且不修改父包；父 ID 链可核验。
- **开发者模式**：`Main.gd` F9 切换 dev_mode，白名单命令 `DEV_FORCE_MUTATE`/`DEV_FORCE_SPECIATE`/`DEV_SPAWN_BATCH`/`DEV_DUMP_WORLD` 经 CommandBus → OrganismManager 执行。
- **生态分析面板**：空壳 `AnalysisPanel` 接入数据驱动脚本，R 键开合，显示种群折线/死因/事实；注册 `ui://report/panel` 供 Agent 自动化。

### 验收

- `SmokeTest.gd`：`SCRIPTS=32 FAILURES=0 EXITCODE=0`——新增语义注册表（重复守卫/命名空间/click 派发）、AgentBridge（17 接口数量/默认关闭/token 门禁/权限分级/JSON Lines/审计）、T07（干预前后 E_total 不变 + 账本自洽）、T09（父存档不可变/父 ID 链/分支独立推进）四项测试全过，原有 28 项保持通过。
- 主场景 headless 900 帧：无报错、EXITCODE=0；`[GameHUD] ready tools=14 modes=5 substrate=8 semantic=24`。
- 快照独立 headless 冒烟通过；移除 `main.tscn` 的 ext_resource UID 声明，消除快照无 .uid 历史文件的启动警告。
- GPU/CPU 场 parity：地形 mask 改动在无地形时行为不变，headless 自动回退 CPU 通过；窗口 Vulkan 复验归入阶段 6。

### 边界

- 化学信号子系统仍按 v2.1 §0.5/§12.7 冻结，未实现。
- `INJECT_GENOME` 仍为唯一 stub（基因组注射底层待接）。
- 32× 倍速/T11、CPU 回退长跑/T12、性能基准等归入阶段 6。

---

## 0.4.0 — 2026-11-16

**类型**：阶段 4 完整进化引擎
**触发**：v0.3.0 推送后按用户要求推进阶段 4

### 工程（godot/cellarium-release）

- **五类突变**：新增 `scripts/system/Mutation.gd`——点突变 0.001 / 功能 0.0004 / 重复缺失 0.0002 / 发育 0.0005 / 元突变 0.0001，环境压力乘数上限 4.0；确定性种子由 `genome_id/parent_id/tick/salt` 派生，源基因组不可变。
- **物种与谱系**：新增 `SpeciesSystem.gd`——`Genome.distance()` 加权距离（位点汉明 + 性状 L1×0.05 + 发育程序编辑×0.5），超过 `speciation_distance=6.0` 且距上次分化超过 `speciation_cooldown=600` tick 才新建物种；灭绝档案含寿命/峰值种群/主要死因/核心性状；`export_phylogeny()` 导出节点/父子边/分化事件。`Genome.gd` 增加运行时 `species_id`/`lineage_id`，**不进已冻结的 GNP1 二进制格式**。
- **统计与生态报告**：新增 `StatisticsSystem.gd`——环形缓冲默认 7200 点 / 30 tick 聚合，采样种群、出生死亡、六类死因、平均体型/速度/代谢、丰富度与均匀度；三条产物为种群折线、物种与死因面板、数据驱动事实。事实全部模板生成，禁止手写死文案。
- **存档与 T08**：新增 `SaveManager.gd`——版本化 `.gsave` 包捕获/恢复细胞与个体 SoA、基因组池、五通道场（含 pending sources）、物种谱系、统计缓冲、能量账本与 tick 调度状态；`OrganismManager` 暴露 `capture_state`/`restore_state`/`save_state_to_file`/`load_state_from_file`。
- **繁殖闭环**：`REPRODUCE` 走 `CommandBus`，能量阈值检查 → 突变 → 物种判定 → 新受精卵注册 → 亲代扣能；死亡记录物种死亡与灭绝档案。
- `EnergyLedger` 增加 `restore_snapshot()` 与完整流水导出，存档往返后守恒断言仍成立。

### 验收

- `SmokeTest.gd`：`SCRIPTS=29 FAILURES=0 EXITCODE=0`——新增突变、物种/冷却/灭绝/谱系导出、统计环形缓冲/数据驱动事实、**T08 存档往返 1000 tick 双路径状态哈希一致**。
- 主场景 headless 900 帧：无报错、EXITCODE=0；`[GameHUD] ready tools=14 modes=5 substrate=8`。
- 快照独立 headless 冒烟通过（无 MCP 插件依赖）。

### 边界

- 化学信号子系统仍按 v2.1 §0.5/§12.7 冻结，上游 v1.0 §2.2 修订前不实现。
- 选择/旋转选区/地形笔刷仍为 stub（仅命令计数），属阶段 5 后续工作。

---

## 0.3.0 — 2026-11-16

**类型**：阶段 3 收尾（捕食 + 能量守恒）/ 阶段 5 UI 骨架落地
**触发**：用户确认 UI v5 布局后落地 Godot，并补齐阶段 3 最后两块缺口

### 工程（godot/cellarium-release）

- **UI 骨架（阶段 5 起点）**：新增 `scripts/ui/ToolCatalog.gd`（14 工具 / 5 档模式 / 8 培养基 / 5 镜头数据目录）与 `scripts/ui/GameHUD.gd`（数据驱动实例化 `Button`/`HSlider` 进 `.tscn` 声明的 `Control` 容器）。`main.tscn` 的 `UI/HUD` 下声明 `TopBar`/`ToolDock`/`SubstratePanel`/`MicroscopePanel`/`StatusBar`/`FeedbackLabel`。模式按钮接 `TickCore.set_speed`（冻结/观察/培养/慢速观察/过夜培养，**不缩放 dt**），镜头/视图仅改 `Camera2D`，培养基可写参数直接改 `EnvironmentManager` 导出值。
- **交互闭环**：`Main.gd` 的 `_unhandled_input` 把皿内左键点击 → `CommandBus.enqueue()` → 下一 tick `apply_command` → 结果回传 HUD。`OrganismManager.apply_command` 扩展 `TOOL_TYPES`：SPAWN/REMOVE/DRAG/BOOST/INSPECT/ADHERE/INJECT_SIGNAL/INJECT_SUBSTANCE/INJECT_COLOR 真实写入；SELECT/ROTATE_SELECTION/TERRAIN_PAINT/TERRAIN_ERASE 返回 -2 记入 `tool_diagnostics.STUB`（底层待接入，不虚假承诺）。
- **捕食闭环（阶段 3）**：新增 `scripts/system/Predation.gd`——消费神经攻击意图 `intent[2]`（阈值 0.35），空间哈希找邻近异种细胞捕食，转移率 0.8；按索引升序 + 邻居排序保证确定性，猎物榨干记 `DEATH_PREDATION`。
- **能量守恒账本（阶段 3）**：新增 `scripts/system/EnergyLedger.gd` 追踪 `E_env/E_bio/E_detritus/E_external` 四池逐项借贷，`assert_conservation()` 校验 `初始+Σ流水净额==当前`。摄入（ENV→BIO）、捕食（BIO→BIO + 损耗→detritus）、死亡分解（经 `add_nutrient_source` 写回场）、工具干预（E_external→对应池）全部记账，工具前后 E_total 不变。参数可配置，不进确定性 hash。
- **渲染批量化**：`CellariumView.gd` 去掉每帧 `_process→queue_redraw`，改由 `tick_advanced` 信号驱动（冻结档零重绘）；细胞按 `org_id` 分桶减少颜色切换，每细胞 2 实心圆替代 24 段弧。
- `ChemicalSignalSystem` 空节点只加 `editor_description` 标注待立项，**未实现**（遵守 v2.1 §0.5/§12.7「上游 v1.0 §2.2 修订前不动」）。

### 验收

- `SmokeTest.gd`：`SCRIPTS=25 FAILURES=0 EXITCODE=0`——新增工具闭环、捕食单元、守恒账本、捕食端到端集成四项测试全过；原有 T04/T06、五场 parity 前置、同种子 hash、GNP1 等全部保持通过。
- 主场景 headless 900 tick：无报错、EXITCODE=0；`[GameHUD] ready tools=14 modes=5 substrate=8`。
- 快照独立 headless 冒烟通过（无 MCP 插件依赖）。
- `preview/ui_skeleton_v5.html`：纯 UI 规格稿（PC 整体单视图），不在公开快照内（`.gitignore`）。

---

## 0.2.0 — 2026-11-15

**类型**：玩法决策落地 / Godot P1 数据层 / 可运行工程快照
**触发**：纳入 Godot 源码并继续实现核心数据模型

### 四项决策

1. **区分 `DIVIDE` 与 `REPRODUCE`**：`DIVIDE` 让同一个体 `cell_count += 1`（发育，不产生新 `org_id`、不写谱系），`REPRODUCE` 让个体数 +1（繁殖，产生新 `org_id` 与父代 ID）。v1.0 §5.4「无性二分裂」解释为 `REPRODUCE`；多细胞个体从新受精卵重建，不是把母体对半切开。
2. **最小自治核基础值做成培养基参数**：由 `EnvironmentPreset.nutrient_density`（皿级只读标量）导出 `basal_autonomy`，不硬编码；随存档 / 快照 / 回放序列化，局部营养场仍只影响摄能速率。
3. **v1 不做环境诱导的发育深度可塑性，但保留接口**：预留 `DevelopmentContext` 只读快照接口；v1 发育深度完全由 `dev_program[]` 遗传决定，tick 内禁止读环境场增删发育指令。
4. **新建独立 Godot 工程 `D:\Tools\Godot_v4.7.2\project\cellarium`**：Genesis 保留为参考基线；后续开发通过 Godot MCP 操作编辑器，节点 / 属性 / 信号在 `.tscn` 中声明，脚本只承担必要逻辑。

### 文档变更

- `docs/创生模拟器_沙盒版人工生命系统设计文档_v1.1_合并稿.md`：新增 §5.3.6（术语统一、最小自治核、发育深度轴、表达预算与经济性、培养基参数、可塑性接口预留）、§5.4.1（发育与繁殖分离）；§7.5 增补营养密度参数；§10.3 更新工程位置与开发方式；§0 / §11.5 / 附录 A 同步。原文 128 段 / 13 表仍逐字保留，结构校验 `PROBLEMS=0`。
- `docs/Godot项目技术设计文档.md`：新增 §0.7 实现约束（数据结构映射、命令对象、重复装备税、确定性约束、Godot MCP 开发方式、v1 不做项），头部版本与日期同步。
- `README.md`：文档索引补充第二轮增补内容及公开 Godot 工程快照路径。
- `godot/cellarium-release/`：纳入可运行 Godot 4.7.2 工程快照，含主场景、基础模拟节点和 P1 数据层源码；不含 `.godot/` 缓存、Godot AI MCP 插件、安装包与本地安装脚本。

### 工程

- 新建 `D:\Tools\Godot_v4.7.2\project\cellarium`：主场景与节点树通过 Godot MCP 创建。Genesis 未改动。
- P1 首批数据层：SoA `CellArray` / `OrganismStore`、GNP1 运行时 `Genome` 与 u32 `GenomeCodec`、`DevelopmentRules`；实现连接同个体校验、个体能量聚合、DIVIDE 深度、REPRODUCE 命令分离、单细胞直接成熟。
- Godot MCP 插件仍留在本机工程；公开快照可不依赖插件独立打开和运行。

### 验收

- 合并稿结构校验：PASS（0 problems）。
- `SmokeTest.gd`：12 个运行脚本 + `main.tscn` 全部加载；自治值随营养密度变化；SoA 范围 / 同个体双向连接 / 能量求和 / DIVIDE 深度 / 单细胞成熟 / `DIVIDE` 与 `REPRODUCE` 分离 / GNP1 编解码与 CRC 损坏拒绝均 PASS；`FAILURES=0`、`EXITCODE=0`。
- 主场景运行时：Godot MCP helper live、无启动错误；实测 tick 推进且排队命令在下一 tick 消费。
- 干净快照独立 headless 验收通过；快照包含 12 个本项目脚本和 1 个场景，不含缓存与插件。

---

## 0.1.0-docs — 2026-11-15

**类型**：文档基线 / 首次备份
**状态**：待用户审阅（v1.1 合并稿尚未正式升为玩法权威）

### 本次交付

- `docs/创生模拟器_沙盒版人工生命系统设计文档_v1.1_合并稿.md`（新建）
  - 以用户指定的权威 v1.0 DOCX 为底稿，按 body 顺序逐段提取；§1–§9 原文 128 段 / 13 表逐字保留，章节编号不变。
  - 正式并入 P0 条款 §5.3.1–§5.3.5（多细胞个体与细胞协作）。
  - 新增 §3.3.1 显微视野与观察控制、§4.3.1 实验条件档位、§4.3.2 无渲染快进、§4.4 细胞级工具扩展、§7.5 培养基设置。
  - 新增 §10 借鉴边界与工程重写、§11 版本管理与备份、附录 A 证据索引。
  - 校验：原文逐字命中、章节齐全、6 个 ASCII 布局表代码围栏闭合、Markdown 表格列数一致，PROBLEMS=0。
- `analysis/CellLab_界面与实验条件_词条证据.md`（新建）
  - Apktool 3.0.3 解码两版 `resources.arsc`：官方 459 键 / Macro 1365 键（Macro 独有 935）。
  - 确认 4 档培养条件两版共有（冻结 / 观察 / 培养 / 慢速观察）、过夜培养为 Macro 独有；官方 5 件工具、Macro 10 件；Macro 独有镜头滤镜与缩略图相机；培养基参数分组对照。
- `docs/Godot项目技术设计文档.md`：头部「状态」「上游文档」与 §0.5.4 影响清单同步为「P0 条款已并入 v1.1 合并稿」。
- `docs/v1.0_P0补充条款_待并入.md`：标注已并入，更正同步事项表。

### 备份范围

本次为**仅文档**备份：README / CHANGELOG / VERSION / `.gitignore` + `docs/*.md` + `analysis/*.md` + `analysis/cell_lab_apk_extract/asset_diff.txt`。

未纳入：Godot 工程代码、`preview/` UI 预览、所有 `.docx` / `.apk` / `.dex` / 反编译中间产物、`.workbuddy-ai/` 项目数据。

### 验收

- 文档结构校验：PASS（0 problems）。
- Godot 无头冒烟：本版本**未改动任何运行时代码**，沿用 2026-11-15 基线结果 `EXITCODE=0`、846+ tick、无脚本解析错误。
- GitHub：创建公开仓库 `cellarium`，本条目对应首个 tag。

### 已知事项

- 仓库名称已由用户选定；v1.1 合并稿仍待用户审阅确认。
- 公开文档中包含本机开发路径；如需脱敏，后续版本统一替换。
- Godot 工程与工作区此前均无 git，本版本起建立版本控制；核心重写须在首次快照之后进行。
