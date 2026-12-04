# 创生模拟器 · 会话交接文档

> 面向**完全没有上下文的新对话**。读完本文件即可接手，不必翻历史聊天记录。
> 本文件更新于 2026-12-04，最新版本标签 `v0.97.0`；工作区有**阶段 A 高倍速调度修复**、**阶段 B3 独立模拟线程（默认关闭）**，均已随 v0.47.0 发布，见 §4.1–§4.5。

---

## 0. 一句话现状

我们在 Godot 4.7.2 里复刻 Cell Lab 的人工生命沙盒，第一阶段玩法已基本对齐。**v0.47.0 把碰撞内核重构成 Cell Lab 式单轮软弹力**（真实皿 1024 细胞整 tick 墙钟 8801→6869 µs，碰撞段 1795→109.5 µs，16.4×），**v0.48.0 把场采样从「每 tick 两次 GPU 往返」改成「每 tick 一次整场回读 + 两次 C++ 本机查表」**（tick1 p50 −20% 量级），**v0.49.0 把 `metab_env` 的每 tick 重建表改成世代缓存 + 副作用循环下沉 C++**（3000 细胞 `metab_env` 2512.7→1301.5 µs，`metab_env_prep` 1232.3→5.1 µs）。**v0.55.0 修掉「细胞累计到 8000 左右再也不分裂」的容量缺陷，并把连接改存两侧局部角（Cell Lab 端点弹簧）**，`SCHEMA_VERSION` 9→10；**v0.57.0 取消共弦裁剪（细胞改回完整圆 + 0.18r 内衬膜带）**；**v0.58.0 把静息中心距从 1.2r 改回 `r_a + r_b`（表面相切），并修掉「按住 Space 会连带杀菌」——根因是按钮抢键盘焦点吃掉了 `ui_accept`，不是键位绑错**。state hash 基线 v0.47–v0.49 为 `114854044`，v0.50.0 重建为 `665147009`，v0.51.0 重建为 `2825738337`，v0.52.1 重建为 `3973609741`，v0.53.0 重建为 `3092226584`（v0.54.0 全是只读渲染/UI 改动、v0.55.0 只改连接与容量，`WorkerEngineProbe` 场景无连接，所以基线**仍是 `3092226584`**；带连接场景的哈希已随局部角改变）。**真实窗口当前实测：tick1 p50 4555–5214 µs、tick3 p50 12449–13396 µs，单 tick 已稳在 8 ms 预算内。** 下一个瓶颈是 `cache`（渲染缓存重建 p50 8531–8619 µs，把 3× 倍速相位帧时推到 16.66 ms）。

---

## 1. 项目定位与约束（新对话必须先理解）

- **产品**：Godot 4.x 2D 人工生命沙盒，场景设定木卫二冰下海洋。核心是沙盒，战役/星级只是 `ExperimentDef` 表现层（只读统计快照）。
- **用户最高准则**：所有开发**先读 Cell Lab 官方版/Macro 反编译源码**，能直接借鉴成熟机制就不重造；**禁止"看起来像"的近似公式**；允许重构 tick、数据布局、渲染、物理与原生层。
- **确定性铁律**：固定 1/60 tick；倍速靠 tick 频率 + LOD，单帧上限 12 tick；确定性 = 静态分区 + 单写者 + 派生 RNG；唯一写入口 `CommandBus`。
- **冻结边界**：`GNP1` 基因布局、存档 schema、Agent 契约冻结后只做版本化追加。v2.1 标"不采纳"的机制若要引入，先修订 v1.0 并同步 §0.3/§11。
- **验收口径**：≤8 ms/tick（裸 tick = PerfProbe 7 个 STAGES 之和，不含头部 tick_setup / tick_stats 与全链采样准备）。v0.45 起同会话两轮达标；`cpu_budget_met=false` 时如实记录，**绝不表述为达标**。全链 tick1 p50 约 9.4–9.7 ms 含头部采样与统计，不计入验收口径。
- **默认测试口径 M1**：光合自分裂、保持黏附、无分裂次数限制。所有测试一律按此。

### 权威文档（冲突时以此为准）
| 用途 | 文件 |
| --- | --- |
| 玩法原件（勿改） | `C:\Users\安\Downloads\创生模拟器 · 沙盒版人工生命系统设计文档.docx` |
| 玩法合并稿 | `docs/创生模拟器_沙盒版人工生命系统设计文档_v1.1_合并稿.md` |
| 实现权威（v2.1） | `docs/Godot项目技术设计文档.md` |
| Cell Lab 代码级分析（§32+） | `analysis/CellLab_细胞物理与外观_代码级分析.md`（最新 §51 = v0.46；§48 Cell Lab/Alien 防卡源码级结论，§49–§51 为 v0.44–v0.46 性能专项） |
| 变更记录 | `CHANGELOG.md`（顶部为最新版本） |
| 项目长期笔记 | `.workbuddy-ai/memory/MEMORY.md`（含全部踩坑结论，接手必读） |

---

## 2. 我们在做什么任务

分两条线，第一条基本完成，第二条已收尾达标：

**A. 第一阶段复刻 Cell Lab（已基本完成）**
- 能量逐 Link 转移、半径-能量低通 `d=sqrt(w)/20`、倍增分裂、40 槽分化树、旧连接按 `cos(轴−连接角)` 重分配、FLAG 后向 `cos<-0.8` 判死。
- 发育预览 = 同一真实模拟类的独立实例（`PreviewWorld`：隔离 OrganismManager/EnvironmentManager，不入场景树，强制 CPU 场，种子 1337，上限 96 细胞/4000 tick，连续时间轴 t=0），**不是第二套算法**。
- 连接机制查证：分裂硬链 + 接触动态链并存，锚点按当前半径实时重算；无黄色流动粒子（Godot 里的黄色光点是 `LinkLayer.gd` 自加视图，多连接时增 draw call）。
- 皿外方点已修：根因 `Transform2D(0,pos).scaled()` 连 origin 一起缩放，512→1024 触发 MultiMesh LOD 暴露。

**B. 性能专项（已达标收尾，A + C + 后续 GDScript 扁平化路线）**
- A 路线：GDExtension/C++ 下沉热点（v0.31–v0.36、v0.44 碰撞、v0.45 collect_inputs），state hash 全程逐位一致。
- C 路线：GPU 合批 / 渲染解耦（v0.39–v0.42）。结论：**draw call 4231→259 但帧时间不变，GPU 合成不是瓶颈**；真凶是 tick CPU 与场采样准备。
- D 路线（v0.41–v0.46）：GDScript 诊断缓冲去字典化 + 批量写入，账本/索引数组/能量流/signal 分泌源逐个扁平化，纯 GDScript 拿到大收益。
- **结论：≤8 ms/tick 已达成**（v0.45 两轮 7.48 / 7.29 ms），v0.46 signal -31% 进一步扩余量。第 6 专项确认 metab_env 波动是负载噪声、beh_apply 下沉 C++ 有 1 ULP 差异被否决，性能专项到收益递减拐点。

---

## 3. 已经完成了什么

### 最近版本（重点，都是真实窗口分段计时驱动，全部逐位闸门通过）

**v0.97.0 — 预览时间轴改「固定上限 + 零步起点」，删掉里程碑快照（当前版本）**
- 结构：时间轴上限从「跑完发育反推」改成常量 `PREVIEW_TIMELINE_TICKS = 900`；
  `set_program` 只把隔离世界重置回合子（**零步**）；向前拖增量续跑、向后拖重置重跑；
  发育完成的判据下沉到 `PreviewWorld`（`settle_cell_limit` / `settle_idle_ticks`，0 = 关闭），
  静止后 `advance_to()` 只推进时钟 → **拖到最右 O(1)**。
- 删 `_states` 里程碑数组：它混了两种语义（里程碑 `splits` = 累计分裂日志，当前 `splits` =
  每细胞待分裂指示器）。只留 `get_division_count()` / `get_first_split_angle()`，
  其余 getter 读当前快照；连带删 `step_forward`/`step_back`/`get_cursor`/`is_playing`
  与只写不读的 `_accum_splits`。
- 暴露：时间轴末端现在显示真实末态，才发现类型 0（干细胞）的基因组在实验室环境里会饿死
  （只有 `CELL_TYPE_PHOTOCYTE = 4` 从光场取能，实验室无食物）。探针草案改光合细胞。
- 结果：改参数重建 **16.7s → 0.65s → 0.1ms**；`_load_mode avg=0.6ms`。
- 闸门：`SmokeTest 137/0`、`PreviewReplicaProbe 0`、`PreviewExtentProbe 20/0`、
  `ModeSwitchProbe 8/0`、`NativeParityProbe 0`。

**v0.96.0 — 修「切换细胞模式会卡」**
- 根因：`GenomePreview.set_program()` 的签名折进了 `macro_draft`（当前编辑槽的镜像），
  而它内容已在 `modes` 里 —— 切模式就判成「程序变了」，触发完整发育模拟重建，
  **单次 16.7 秒**。单模式基因组切来切去签名不变，所以只有多模式基因组卡。
- 改法：① 有模式表时签名只取 `modes`；② 签名排除 `name`（否则改名也重建）；
  ③ 预览加 12 细胞上限 + 跳过场 tick（实验室环境均匀静态，扩散是空操作）。
- 结果：切模式 16.7s → **0.5ms**；改名 16.7s → **0.1ms**；真正改参数 16.7s → **0.65s**。
- 闸门：新增 `ModeSwitchProbe 4/0`；`SmokeTest 137/0`。

**v0.95.1 — 小地图跟着皿尺寸走 + 字号放大**
- 小地图的 `_dish_radius` 只在 `_ready` 解析一次 → 新建培养皿改成 480 后仍按 240 映射，
  细胞整体缩在中心。改为每次重绘前 `sync_dish_from_manager()`，且**环境管理器优先**
  （相机的同名字段可能滞后）。
- 字号：顶栏胶囊 12、工具坞条目 12、分组标题 10、面板标题 13。
- `SmokeTest 136/0`、`MinimapInputProbe 14/0`。

**v0.95.0 — 皿尺寸真正生效 + 食物换色 + 顶栏按钮收尾**
- 新建培养皿改半径「没变化」：`DishLayer` 半径**写死 240**、场网格只在 `configure()`
  定半径、相机 `reset_view()` 钉回 zoom 2.0 —— 三处都没跟。已分别改为
  每帧同步 / 变化时重配 / 按半径自适应取景。
- 食物改暖琥珀 `(0.70,0.44,0.13)`（原薄荷绿在淡蓝底上几乎看不见）；
  Cell Lab 食物色在原生 GL 层，无法提取，按对比度选色，三个常量即旋钮。
- 删 `main.tscn` 的独立 `CellEditorButton`（没主题、没连接、与胶囊开关重复），
  语义 id 改挂顶栏胶囊；`_on_panel_toggle` 补 `move_to_front()`。
- `SmokeTest 136/0`、`NewDishProbe 11/0`。

**v0.94.0 — 收尾四项遗留**
- 删三个假旋钮（黏度/重力/盐度：背后没有字段、物理不读）；
  删死字段 `food_lump_radius`（v0.90 后无读取点，含声明/键表/分支/worker 表/测试）；
  把 v0.90 的三个食物参数补进快照键表（之前没进，worker 拿的是默认值）。
- **渲染 parity 修到全绿**：GDScript 弦上限 4 → 12（与原生 `kMaxShaderChords` 一致，
  密排时第 5 条起的切面原本被丢）；原生补上 v0.50.0 只有 GDScript 才有的「内膜环」。
  `RenderCacheParityProbe 356056/0`，已入 `SCRIPT_MANIFEST`。
- 顶栏 / 档位 / 工具坞统一 pill 样式（`_apply_pill`）；工具坞改全宽左对齐条目。
- **顺带修：worker 路径从 v0.80 起没把位置写回主世界。** `_packed_size` / `_copy_packed`
  （`WorkerSimEngine`）与 `_array_size` / `_new_array_like`（`SimSnapshot`）都缺
  `PackedFloat64Array` 分支 → 长度判 0 → `sync_main_state` 整段 `continue` 跳过。
  修完后 `WorkerEngineProbe` 从 FAIL 变 `OK match=true`。
- `SmokeTest 136/0`。

**v0.93.0 — 基因库**
- `GenomeLibrary.gd`：`user://genomes/*.genome.json`，显式字段 + `schema: 1`。
  **不用 `var_to_bytes`**（改字段名就读不回来）；先写标量最后写 `modes`
  （`set_modes()` 按 flags 校验）；Packed 数组存成 JSON 数组并重建类型。
- `GenomeLibraryPanel`：保存 / 列表 / 载入 / 删除 / 刷新 / 打开目录。
  `DevEditorPanel.load_genome()` 覆盖草案并重建控件（拒绝空模式表）。
- 刻意不做缩略图：`GenomePreview` 每个实例是一个真实 `PreviewWorld`。
- 闸门：`GenomeLibraryProbe 26/0`、`GenomeLibraryUiProbe 13/0`；`SmokeTest 135/0`。
- 设计稿四块界面（沙盒 / 细胞编辑 / 创建培养皿 / 基因库）**全部落地**。

**v0.92.0 — 神经图连线点选 + 创建培养皿**
- 神经图：连线可点选（64 条边，点到线段距离命中，6px 半径），选中那条白色加粗、
  右侧只显示这一条；`|w|>0.3` 过滤开关（选中那条与选中节点的边始终保留）。
- 创建培养皿（新面板 `NewDishPanel`）：名称 / 皿半径 / 容量上限 / 投放数量与半径 /
  光照三项 / 食物两项 / 温度 → 开始 = 应用参数 + 重建场 + **经 CommandBus** 灭菌与投放。
- 约束：`dish_radius` 三处（环境 / 个体 / 相机）必须同步；清空与投放走 CommandBus
  所以下一 tick 生效；面板位置在 `_ready` 里显式居中。
- 闸门：`NeuralGraphProbe 12/0`、`NewDishProbe 8/0`；`SmokeTest 131/0`。
- 未做：基因库（需要基因组文件读写，是下一块）。

**v0.91.4 — 小地图拖动平移 + 环境设置补齐食物参数**
- 小地图：按下即跳转、按住持续跟随（原来只跳一次）。松手/移出画布都有兜底，
  不会卡在拖动状态。闸门扩到 12 项（含「松手后移动不该再拖」）。
- 环境设置面板对齐 v0.90：`food_spawn_amount` 改名「单颗食物质量」并改范围；
  新增投放间隔 / 气味强度 / 定点间隔 / 定点强度；移除已失效的「食物团块半径」行
  （字段保留，`WorkerSimEngine` 与 `SmokeTest` 仍引用）。整型参数按属性类型写入。
- `SmokeTest 127/0`、`MinimapInputProbe 12/0`。

**v0.91.3 — 修小地图「点击跳转 / 滚轮缩放」无效**
- 根因：`Minimap` 挂在 `UI` 下，默认导出路径 `../Camera2D`、`../Simulation/OrganismManager`
  解析成 `UI/Camera2D`、`UI/Simulation/...` —— **都不存在** → `camera == null`。
  而点击跳转与滚轮缩放都靠 `camera`，于是整段静默跳过；拖动/关闭走 `PanelChrome` 不受影响。
- 改法：导出路径改绝对路径；`_find_node()` 三级回退；`_resolve_camera()` 优先
  `get_viewport().get_camera_2d()`；`_attach_canvas()` 里再解析一次。
- 闸门：新增 `MinimapInputProbe 10/0`（喂合成事件验证跳转/缩放/视野框）；`SmokeTest 127/0`。

**v0.91.2 — 小地图挪到右上角 + 真正可交互**
- 根因：GameHUD 用 `call_deferred` 延迟装 chrome，而 Minimap 在 `_ready` 里就 add_child，
  那时 ChromeRoot 不存在 → 画布被 PanelContainer 拉满、盖住标题栏（拖不动）且命中框错位。
- 改法：画布改 `call_deferred("_attach_canvas")` 挂进 ChromeRoot；位置由代码算
  （视口宽−212, 96）并跟随 `viewport.size_changed`；默认**右上角**（左下角是工具坞）。
- `SmokeTest 126/0`；headless 打印确认 panel=(1708,96) 200×268、canvas host=ChromeRoot。

**v0.91.1 — 修编辑器底部空白 + 小地图全功能失效**
- 编辑器空白：`PanelChrome.install()` 把内容搬进 `ChromeRoot`(VBox) 时没设扩展标志，
  内容只占最小高度。v0.82 前最小高度接近满屏所以没暴露，v0.91 搬走预览/神经图后暴露。
  修法：搬入时对 Control 子节点设 `SIZE_EXPAND_FILL`（横+纵），**所有面板受益**。
- 小地图：`.tscn` 只有 `anchors_preset` 缺 `layout_mode` → 锚点被忽略、面板尺寸错；
  画布被压到几十像素 → 输入一进来就 `radius <= 1` 直接 return。
  改为在 `_ready()` 里落实 anchors+offsets，半径用 `maxf(1.0,…)` 兜底；
  配色改成浅蓝皿底（原来和面板底色几乎一样）。
- `SmokeTest 126/0`。

**v0.91.0 — UI 统一：全局主题 + 小地图 + 编辑器三栏**
- `UiTheme.gd`：设计稿 token → `Theme`，`Main._ready` 挂 `root.theme`，
  一次性统一所有面板/按钮/滑块/滚动条（此前只有编辑器有自定义 StyleBox）。
- `Minimap.gd`：空面板 → 真小地图。接 `CellArray` 画细胞，视野框由 `camera.zoom` 反算，
  点击跳转、滚轮走 `CameraController.zoom_at`、拖动/关闭复用 `PanelChrome`。
  重绘 10 帧节流、最多 2400 点。挪到左下角。
- 编辑器三栏重排：左=模式槽+基因槽+程序；中=预览(280)+神经权重(≥320)；右=八性状+模式参数。
- `SmokeTest 126/0`，headless 启动 60 帧无错。配色/布局需开窗口确认。

**v0.90.0 — 食物改为有限实体（Cell Lab 的 Food[] 方法）**
- 根因：营养场每 tick 注入 ≈1.1 单位（0.8 随机团块 + 6×0.05 固定源），
  一个吞噬细胞只吃 0.00075 —— **注入量够 1400 个细胞**，且场上限没有钳制。
- 改法：异养型（受精卵/吞噬）**不再从营养场取能**，改吃 `FoodStore` 颗粒
  （新增 `FoodIntake.gd`，质量与能量 1:1）。营养场退化为「颗粒气味」，只供趋化。
- 投放改间隔：`food_spawn_interval` 6 tick、`food_source_interval` 30 tick。
- 实测 16 个吞噬细胞 6000 tick：541 → 826 峰值 → **763**，在 ~800 收敛。
- 闸门：新增 `FoodIntakeProbe 6/0`；`CellTypeProbe 11/0`（改吃颗粒口径）、
  `SmokeTest 124/0`、`NativeParityProbe OK`。
- 坑：`_energy_flow["production"]` 是 `PackedFloat64Array`，按 float32 取会
  `Invalid cast` 并整段跳过（吃了不涨）。

**v0.89.0 — 细胞质上色 + 皿底取 Cell Lab 环境色**
- 细胞质 alpha `0.30·vitality+0.10`（0.10–0.40）→ `0.80·vitality+0.12`（0.85–0.92），
  细胞变成实心色块；轮廓 ×1.35 提亮 → ×0.58 压暗（浅底上亮边会消失）。
  原生 / 多边形批渲染 / 场景视图三处逐位同式。
- 皿底取 Cell Lab 环境 0 的 `glClearColor(0.85,0.85,1.0)` 淡蓝（`q.java:245`），
  替代上一版纯白；皿描边 `(0.38,0.42,0.60)`。
- `SmokeTest 123/0`。`RenderCacheParityProbe` 仍 52 项失败，全是 chords/批数组长度
  （既有分叉），不是颜色。

**v0.88.0 — 细胞类型功能化（第一切片：营养级）**
- 18 种类型里原本只有 3 种有代谢，其余纯装饰。本版落地 4 个：
  吞噬（营养 ×1.8）、掠食（弱光合 ×0.4 + **本能攻击下限 0.65** + 抽取 ×2）、
  角质（被抽取 ×0.35）、鞭毛（不摄取、推进 ×1.5 / 转向 ×1.2）。
- **掠食的本能攻击是关键**：`Predation` 原本只看神经攻击意图，随机权重下几乎不触发；
  现在 type 7 有意图下限，捕食成为类型属性。
- **坑**：原生 `consume_cells` 与 GDScript 分派必须一一对应，否则吞噬细胞会去扣信号通道，
  摄取归零（实测 phago=0）。
- 闸门：新增 `CellTypeProbe 10/0`；`SmokeTest 123/0`、`NativeParityProbe OK`、
  `PhysicsStepParityProbe OK`。
- 未做：lipocyte 储能 / myocyte 收缩 / senseocyte 感知 / luminocyte 发光 / virocyte 感染。

**v0.87.0 — 背景改白底**
- 清屏色纯白、皿填充纯白、皿描边深青 `#2e6b5e`（浅青在白底上看不见）。
- 暗角 0.35 → 0.12、扫描线 0.06 → 0.02（白底上原值会把四角压成脏灰）。
- `StatusBar`/`FeedbackLabel`/`PerfLabel` 是裸 Label（无深色底板），补 `font_color` 深色，
  否则白底上完全看不见。顶栏与面板本身是深色 PanelContainer，不受影响。
- D 盘 `project.godot` 只改 `default_clear_color` 一行（不能整体覆盖，会丢 MCP autoload）。
- `SmokeTest 122/0`；配色需开窗口确认。

**v0.86.0 — 修 v0.85 未同步 + 收缩光斑**
- **v0.85 的参数从未生效**：D 盘运行工程的 `OrganismManager.gd` 与 DLL 都是旧的
  （`自身耗能` 显示 0.0001 = 0.006/60 就是铁证）。已全量同步，`scripts/tools/scenes`
  三个目录 `diff -rq` 零差异、两盘 DLL md5 一致。
- **承载量由受光面积决定**：`light_range 1.25 → 0.70`，受光半径 183 → 103，
  面积 48,246 → 17,490（约 1/2.8）。
- **光源模式 1 → 2**：边缘光下「光斑小」与「中心有光」不可兼得
  （reach > 595 才能点亮皿心，而那样又覆盖整皿）。改中心点光，亮区居中、边界可见。
- `SmokeTest 122/0`。

**v0.83.1 — 补上「繁殖」trait**
- 上一版折进 `_native_org_mode_thresholds` 会让高 trait 个体完全不分裂。
  根因：**这张表双用途** —— `compute_energy_radius_scales` 拿它当半径松弛的 E_ref。
- 正解：给 `select_lifecycle_candidates` 加独立的按个体乘数 `org_reproduction`，
  在阈值解析后单独乘，阈值表不动。
- 顺带修闸门 BUG：能量斜坡探针用长度 1 的数组覆盖 `cell_energy`，分裂后数组被截断、
  子细胞饿死 → 假象「永不分裂」。改为直接单测原生选择器。
- `TraitEffectProbe 10/0`、`SmokeTest 122/0`、`NativeParityProbe OK`。
- 遗留：低能量分裂的子细胞起始能量很低（0.084），零产能环境下会被饥饿清掉（既有行为）。

**v0.83.0 — traits 8 项接线（E1）**
- 口径：trait 0 = 中性（乘数 1.0），255 = 上限 → **默认基因组行为与接线前逐位一致**。
- 已接 7 项：速度 `×1.5`、感知 `×1.6`、外壳 `×0.4`、攻击 `×2.0`、代谢 `×0.6`、
  神经（转向/加速）`×1.6`、耐温（温度压力容忍度）`×2.0`。
- 传递沿用 `org_thrust` 模式：按 org_id 索引的数组，每 tick 由
  `_rebuild_trait_multipliers()` 重建，作为**可选参数**传入；空数组 = 全 1.0。
- 耐温在原生 `compute_environment_batch` 里做（温度只有那里拿得到），
  折进 `movement_costs`，273 K 时零成本。
- **繁殖未接**：阈值由原生分裂选择器读 `_native_org_mode_thresholds`，
  GDScript 侧折乘数无效；直接改原生表会让高 trait 个体完全不分裂（原因未定位）。
  下一版需改原生选择器。
- 闸门：新增 `TraitEffectProbe 8/0`；`SmokeTest 122/0`、`NativeParityProbe OK`。

**v0.82.1 — 修「细胞编辑面板顶部超出屏幕、关不掉」**
- 根因两层：① 面板场景根是**固定 1440×840 居中**，窗口更小时 `top` 为负、标题栏跑到屏幕外；
  ② 左栏/中栏**没有滚动容器**（只有右栏有），内容高度把面板撑得比设计尺寸更高。
- 改法：场景根改全屏边距布局（四边 16px）；左栏/中栏各包一层 `ScrollContainer`；
  **Esc 关闭面板**（走 HUD `_on_panel_close` 同步顶栏开关）。
- `SmokeTest 121/0`。布局本身 headless 验不了，需开窗口确认。

**v0.82.0 — 植物分裂节奏调平衡 + 形态模板 + 基因组问题检查**
- **分裂太快**：`division_mass` 0.05 → **0.24**（Cell Lab 能量上限也是 0.36，分裂阈值接近满值；
  0.05 只有 14% 容量，子代一分裂完就又够阈值 → 连续爆裂）。光合 0.08 → **0.06**，
  `light_falloff` 0.55 → **0.70**。倍增从 22 tick/代降到 **200–1200 tick/代**。
- **诊断修复**：`_energy_flow.get("self_cost")` 拿到的是 Packed 数组副本，写回没同步到字典 →
  面板「自身耗能」恒为 0。已补写回。
- **D2 形态模板**：`Genome.morphology_modes(kind)`（链4/管6/三角3/矩形4/之字4）+ 编辑器一键生成。
  两个坑：① 基因模式下 `max_divisions` **不是**分裂闸门，形状靠 `link_division_limit` +
  `max_cells_per_organism`；② `split_angle2` 默认 0.25（90°）会让链卷成环，模板必须清零。
- **D1 问题列表 + 一键修复**：`Genome.collect_issues()` / `repair()`。`repair` 必须直接赋值
  `modes` 属性，不能走 `set_modes()`（会二次归一并把子代槽重新放宽）。
- 闸门：新增 `MorphologyProbe 21/0`；`SmokeTest 121/0`；`LinkContactProbe` 与两处分裂用例
  改为「每 tick 补能量」，与能量平衡解耦。

**v0.81.0 — 修「细胞不可见」+ 连接求解器不再传播 NaN**
- **细胞不可见**：`CellRenderCache.rebuild()` 的 `pos_x/pos_y` 还是 float32，而位置已升
  float64 → 调用失败 → 返回空 → `visible_instance_count = 0` → 细胞不画；
  连线走 `LinkLayer`（纯 GDScript）所以还在。headless 不跑渲染，只有开窗口能看见。
  已改签名 + 新增 `RenderCacheTypeProbe 8/0`（把真数组喂给 `rebuild`）。
- **NaN 根因**：连接求解器 `nx = dx * inverse`，`distance` 溢出成 inf 时 `inverse = 0`、
  `correction = inf` → `0 * inf = NaN`，顺连接灌给所有邻居（一 tick 18 个）。
  v0.79 追踪只覆盖 a 侧，b 侧没保护 → NaN 从 b 落进去、下一 tick 记成「stage 1 积分」，
  所以前几轮一直定位错。
- 改法：`distance` / `correction` 非有限就跳过；**a/b 两侧一起校验**；角速度非有限清零；
  皿壁投影的 `effective_radius` 非有限时钳回皿半径（原来连「复位」也会写 NaN）。
- 诊断：`reset_nan_trace()` 改为每 tick 重置（原来永久保留第一次现场）；新增 `stage 3`。
- 闸门：新增 `LinkNanGuardProbe 7/0`（`1e200` 坐标不得污染邻居，且必须记录 stage 3）；
  `SmokeTest 120/0`、`NativeParityProbe OK`、`PhysicsStepParityProbe OK`。

**v0.80.0 — 位置/速度改 float64 + 接触力有界**
- **七个数组升 float64**：`cell_pos_x/y`、`cell_prev_x/y`、`cell_vel_x/y`、`cell_spin`。
  原生 6 个函数的签名同步；热循环 `const float*` → `const double*`，写回去掉 float 截断。
  `float32` 的 `length_squared` 在 1e19 溢出，`double` 到 1e308 —— 这就是 Cell Lab 不炸的原因。
- **顺带修了真 BUG**：`cell_spin`/`cell_vel_x/y` 自 v0.64 起只被 `capture` 收录、
  `restore` 从未写回 → **读档丢失全部速度与角速度**。`SaveCompatProbe` 抓到，已补齐。
- **接触力有界**：分母 `/ max(s, 0.05·(r1+r2))`，钳制点 5% 相切距（= 0.1r）**低于出生距 0.2r**，
  所以分裂弹开推力与旧版逐位一致；Heron 式钳进 `|r1−r2| ≤ s ≤ r1+r2` 有效域，
  内含时 `d50 = 0`。上界 ≈ 0.67r/tick。
- `SCHEMA_VERSION 10 → 11`，`_copy_for_slot()` 自动把旧档 float32 升位；`GNP1` 不动。
- 出生距提成 `BIRTH_SEPARATION_RATIO = 0.2`（与 Cell Lab 一致，可调）。
- **副作用**：float32 截断原来在当隐式阻尼用。分裂后瞬态峰值 1.20 → 1.39（静息仍 0.80，
  `DivisionKickProbe` 窗口 24 → 60 tick）；九细胞链受压伸长率 ≥4.0 → 2.71（`CHAIN_MIN_ELONGATION`
  4.0 → 2.5，links 未断）。A/B 确认不是钳制造成的。
- 闸门：`SmokeTest 118/0`、新增 `ContactForceBoundProbe 190/0` 与 `SaveCompatProbe 23/0`，
  其余 22 个探针全绿。

**v0.79.0 — native 级 NaN 源头追踪**
- `CellSpatial` 新增 `get_nan_trace()` / `reset_nan_trace()`：`step_verlet_and_links` 里
  两处写位置的地方（积分 `x+vx`、连接约束 `pos+correction`）检测第一次写入非有限值，
  记下 stage 与当时的 `x/y/vx/vy/correction/rest`。
- 诊断多一行 `NaN 源头：cell #N · 积分 x+vx · x=... vx=...`。
  `stage 1` + `x=nan` → NaN 是上一 tick 写进位置的；`x` 有限但 `vx` 极端 → 冲量推爆；
  `stage 2` → 连接约束产生 NaN。
- 新增 `NanTraceProbe 6/0`（手工写 NaN 位置，追踪必须捕获 stage 1 并指向该细胞）。
- **Cell Lab / Alien 为什么不炸**：它们用 `double`（1e308 才溢出），我们用 `float32`
  （1e19 就溢出）；且它们接触力在 2r 平滑归零、没有 0.2r 深重叠。根治要把位置/速度
  改成 64 位存储，代价是内存带宽翻倍。

**v0.78.0 — 接触力拦 NaN，阻止位置污染扩散**
- 证据：`pos(nan, nan) vel(0.0, 0.0)` —— 速度已清零但位置仍 NaN，说明 NaN 来自邻居的接触力。
- 根因：`s2 = NaN` 时 `s2 >= sum²` 与 `s2 <= 1e-12` **都是 false**，代码继续算并生成 NaN 力，
  一个 NaN 细胞污染 8 个邻居 → 复位数成片。
- 改法：邻居遍历先 `isfinite(s2)` 返回；自身位置非有限整轮跳过；GDScript 同改。
- **只阻断传播，没消除源头**：复位数应从「成片」降到「个位数」，最初的 NaN 产生点仍未找到。
- 探针改成无黏附场景（高发路径），600 tick / 8000 细胞仍 `reset_total=0`，暂不复现。

**v0.77.0 — 修复位详情的格式化**
- `_describe_reset` 用了 `%.3e`，**GDScript 的 `%` 不支持 `%e`**，格式化静默失败并原样返回
  格式串（截图里显示 `pos(%.3f, %.3f)`）。改用 `str()` 拼接，NaN/inf 会原样打出来。

**v0.76.0 — 复位详情诊断 + 探针改用真实分裂场景**
- **旧探针根本不分裂**：`NumericHealthProbe` 用空 `dev_program` 且没设 `FLAG_GENE_MODE`，
  所以 `reset_total` 恒 0 —— 验证的是不存在的场景。已改为 gene mode + `solo_photo_modes`
  + 无限个体规模，会一路分裂到容量 8000。
- 新增 `CellPhysics.last_reset_detail`：本 tick 第一个被复位的细胞的
  `pos / vel / scale / length_squared`，NaN 会原样打印，能直接判断是位置 NaN 还是
  `length_squared` 溢出。
- **仍未定位**：探针 1800 tick / 8000 细胞仍 `reset_total=0`。已排除 `magnitude` 上限、
  `vel` 钳制、`_solve_links` 除零、撕裂阈值四条路径。

**v0.75.0 — 修「复位位置画成圆环」+ 复位计数诊断**
- 根因：v0.70.0 把非有限位置的细胞复位到**固定半径**（`effective_radius * 0.5`）+ 黄金角
  均匀角度 = **等间距点状圆环**。视频 13.5 秒左侧那条弧线就是它。
- 改法：半径改面积均匀 `r = R·√u`（`u` 由 `cell_index × 0.7548776662` 小数部分给出，
  确定性、不引 RNG），复位点均匀铺满全皿。
- 新增 `CellPhysics.last_reset_count` + 诊断行 `本 tick 位置复位 N 个`；
  `NumericHealthProbe` 断言 `reset_total == 0`（3000 细胞 / 240 tick 实测 0）。
- **仍未定位**：位置为什么会变非有限。目前只有兜底没有源头，复位计数是给下次复现留证据。

**v0.74.0 — 修「编辑器权重装载后丢失」**
- 根因：`duplicate_genome()` 逐字段复制但**漏了 `neural_weights`**，而「装载合成器」正是
  `draft_applied.emit(draft.duplicate_genome(), _type_id)` —— 权重在装载那刻就丢了，
  投放出去的细胞仍按 hash 随机播种（诊断里 `权重范数 1.173`）。
- 修法：补 `copy.set("neural_weights", neural_weights.duplicate())`。
- 权重滑块/输入框范围 `−1.5..1.5` → `−3.0..3.0`。
- `modes` 本来就有复制，所以「黏附 关」不是这个 bug —— 更可能是皿里留着改动前投放的旧细胞，
  改完必须清空皿重投。

**v0.73.0 — 细胞诊断加「前进意图 / 权重范数」**
- 新增 `前进意图`（`behavior_intents[cell*6]`）与 `权重范数`（64 权重 L2）。
- 用途：两张对比图速度都是 0，需要区分「行为没驱动」与「被接触力锁死」。
  意图非 0 + 速度 0 → 锁死；意图也 0 → 行为层没驱动。

**v0.72.0 — 细胞诊断加位置精度、距皿心、速度**
- 位置精度 2 → 3 位；新增「距皿心」（判断卡中心直接看它）；新增速度与速率（5 位小数）。
- 速度取 `cell_vel`，旧档缺该数组时退回 `pos − prev`。
- 配合 v0.71.0 的 `黏附 开/关 · 连接上限 N`，一次能区分：配置没开黏附 / 上限为 0 /
  速度被清零 / 位置被钳住。

**v0.71.0 — 细胞诊断加「黏附 / 连接上限」**
- 细胞诊断多一行 `黏附 开/关 · 连接上限 N`。`make_glue` 与 `max_connections` 直接决定
  `divide_cell` 后是否调 `link_cells`，能一眼区分「配置没开」与「代码没执行」。
- 对「圆环」的判断：无黏附 + 高密度时细胞只剩接触排斥，会在排斥半径处晶格化 ——
  圆环是这种排列的典型形态，不是新的物理缺陷。异常在**连接数为 0**。

**v0.70.0 — 中心卡住二次修复 + 权重数值输入框**
- **v0.68 的修复不彻底**：速度是 `inf` 时 `shrink = max/inf = 0`，`vx *= 0` 得到 **NaN**
  （`inf × 0`），位置随即 NaN，皿壁只能复位 —— 3000 细胞时中心仍堆住。
- 改法：① 冲量上限 `magnitude = min(raw, 2r)`（源头）；② 钳制前 `isfinite` 检查，
  非有限直接清零（原生 + GDScript）；③ `project_to_dish` 把非有限细胞放到**半半径处的
  确定性方向**（`cell_index × 黄金角`），不再复位到正中心。
- `NumericHealthProbe` 扩到 **3000 细胞 / 皿半径 300 / 240 tick**，判据改为「中心区
  （< 0.25R）连续 30 tick 不动」。实测 `non_finite=0 pinned=0 stuck=0`。
- 权重行加 `SpinBox`（−1.5..1.5，step 0.01），与滑块双向同步，可直接键入精确值。
- `SmokeTest 115/0`。

**v0.69.0 — 神经权重编辑器改成可视化图**
- 新增 `scripts/ui/NeuralGraphView.gd`：三列网络图（10 输入 → 4 隐层 → 6 输出），
  连线粗细 = `|权重|`、颜色 = 正负，`|w| < 0.02` 不画。
- 点击节点展开相连权重：输入 → 4 条出边；隐层 → 10 条入边；输出 → 4 条入边。
  隐层的出边通过点输出节点访问，64 个权重都能点到。
- 滑块改动即时重画图。`SmokeTest 115/0`（新脚本已登记 manifest）。
- **headless 不执行 `_draw`**，只验证了解析与信号接线，观感与点击命中需开窗口手测。

**v0.68.0 — 修「细胞卡在正中心并吸住邻居」**
- 根因：接触冲量无上限 → 深重叠时 `d50/s` 发散 → 位置溢出 `inf` → `project_to_dish` 的
  `normalized()` 对 inf 退化成 `(0,0)` → 细胞被钳到**正中心**，速度仍爆炸 → 邻居被吸住。
- 附带：`project_to_dish` 还在改 `prev`，而 v0.64 后物理用 `cell_vel` → 撞墙不反射，贴墙不动。
- 修法：`MAX_STEP_RADIUS_RATIO = 1.0`（单 tick 位移 ≤ 1r）；皿壁投影反射**速度**；
  `length_squared` 非有限时复位并清零；用 `offset/length` 代替 `normalized()`。
- 闸门新增 `NumericHealthProbe 4/0`（320 细胞挤半径 60 跑 150 tick：位置全有限、无卡中心、
  全在皿内）；`SmokeTest 114/0`。

**v0.67.0 — 神经权重编辑器（D3）**
- `Genome.neural_weights`（64 个 float，空 = 随机）；`initialize_weights` 加 `template` 参数，
  长度匹配时原样采用，否则回退 hash 随机。`register_zygote` 传模板 → **策略遗传给子代**。
- `DevEditorPanel` 中间栏加「神经权重（10 → 4 → 6）」页：下拉选 `隐层 h0..h3` 或
  `输出 · 前进/转向/攻击/吞噬/分泌/静止`，只显示对应那排权重（10 或 4 个）。
  呈现方式照 Alien：点选节点 → 调它的输入权重，而不是铺 64 格矩阵。
- 闸门新增 `GenomeWeightProbe 3/0`（模板被原样采用 + 空模板回退随机）；`SmokeTest 113/0`。
- **已知限制**：权重不进 GNP1（无扩展块机制），导出/导入 `.gnp1` 会丢权重；
  UI 只验证了解析与数据层，滑块手感需窗口手测。

**v0.66.0 — 行为输入 8→10，梯度占独立槽**
- 槽 0–4 场、5 同类、6 异类、7 能量比、**8 营养梯度**、**9 信号梯度**；权重 56 → **64**。
  槽 1 恢复温度（v0.60 曾借用它放梯度）。
- **`SENSE_LOOKAHEAD 0.6 → 1.6`**：前瞻距离必须大于一个场网格格子，否则「前方」与「脚下」
  同格、最近格采样给相同值，梯度恒 0（实测 0/32 → 30/32）。
- `GNP1` **不动**（只编码 loci/traits/dev_program，不含权重）；`SCHEMA_VERSION` 保持 10，
  但**旧存档的 `neural_weights` 长度不兼容**，需重建。
- 效果：`corr(前进, 槽8) = 0.975`。
- 闸门：新增 `ChemotaxisProbe 2/0`；`CollectInputsGridParityProbe 51390/0`（自动适配 10 通道）；
  `SmokeTest 112/0`。
- **踩坑**：`corr` 必须用同一份 inputs 重跑网络，拿上一 tick 的 `_behavior_outputs_flat`
  会因朝向变化错位（0.315 vs 0.975）。

**v0.65.0 — 连接阻尼改到速度级，约束参数回归**
- 旧阻尼调**位置**（`pos += n·along`），位置被拉回但速度还在 → 下一 tick 继续推离，
  稳态比静息距大 15%。改成消**速度**：`vel_a += n·along; vel_b -= n·along`。
- `LINK_VELOCITY_DAMPING = 1.0`（速度版完全消掉轴向相对速度，等价 Cell Lab 速度级冲量）；
  **位置版硬编码 0.12**（旧路径的 `rel_v` 是整段位移，1.0 会过冲，SmokeTest 实测 rest=10.5→30）。
- 约束参数回归：`CONSTRAINT_ITERATIONS 4→2`、`LINK_STIFFNESS 0.90→0.55`。
- 效果：分裂后连接稳态 0.992→**0.800**（静息 0.75 的 1.07×）；below 0.70 从 0.7%→**0.0%**；
  连接迭代成本减半。
- **踩坑**：GDScript `_solve_links` 不能用「cells 里有没有 `cell_vel_x`」推断分支
  （`PhysicsStepParityProbe` 的 CellArray 带该数组但走旧路径 → 495/2501 失败），
  必须由调用方传参。

**v0.64.0 — 显式速度模型 + 物理角速度（滚动）**
- **根因**：`CellBehavior` 三处位移都先 `prev = pos` 再移动，把物理速度每 tick 清零 ——
  接触冲量下一 tick 就没了，没有惯性、`damping` 失效、挤压传不到邻居。
- 新增 `cell_vel_x/y`：行为步只改速度（`vel += (target−vel)×0.15`），物理步
  `vel += impulse; vel *= damping; pos += vel`。空数组退回旧 `v = pos − prev`。
- 新增 `cell_spin`：接触切向速度按滚动无滑松弛，**只有 `link_count == 0`** 的细胞
  把 spin 写进朝向（已连接细胞的朝向由连接几何约束）。
- 连接参数补偿：`LINK_STIFFNESS 0.55→0.90`、`CONSTRAINT_ITERATIONS 2→4`。
- 效果：回弹 14.14→17.53（**过冲 1.5**，惯性）；滚动 `spin_a=+0.0095 / spin_b=−0.0095`、
  朝向 0→0.2527；连接 below 0.70 从 3.0%→**0.7%**。
- 闸门：新增 `SpinRollProbe 3/0`；`ContactBounceProbe` 判据改成「**必须过冲**」
  （位置投影恰好停在 2r，过冲是力模型 + 惯性的直接证据）；`DivisionKickProbe` 容差 0.06→0.18。
- **遗留**：连接缺速度阻尼，稳态偏大 15%（待加速度阻尼）；`CONSTRAINT_ITERATIONS` 翻倍，
  性能未测。

**v0.63.0 — 四项行为输出接线 + 输出语义错位修正 + 能量比归一化**
- **发现语义错位**：文档说 6 输出是「前进/转向/攻击/吞噬/分泌/静止」，但代码把「分泌」读在
  **输出[3]**（= 吞噬槽），真正的 [4] 从未被消费。本版按文档修正：[3]=吞噬、[4]=分泌。
- 吞噬 `feeding_factor *= (1 + min(max(0,intent),1))`，拉满翻倍（实测 0.0099→0.0197）。
- 静止 `speed *= (1 − clamp(intent,0,1))`，dx 归零。**两条路径都要改**
  （`apply_outputs_flat_range` 与 `apply_cached_intents`），否则 parity 分叉。
- 能量比改除以 `ENERGY_INPUT_REFERENCE = 0.05`（原 1.0，实际能量 0.015–0.05 → 恒 0.035）。
- 闸门新增 `BehaviorOutputProbe 5/0`；`NativeParityProbe OK`、`SmokeTest 110/0`、
  `BehaviorSignalParityProbe 4844/0`。

**v0.62.0 — 接触改用 Cell Lab 式力模型（被压回弹 / 组织蠕动）**
- 位置投影做不到「回弹 + 蠕动」：它直接改位置、单轮消一半穿透，**没有速度**，推不动邻居。
  换成「相交面积驱动的力 → 积分 → 速度」，形式照抄 Cell Lab `CellWorld` 的 `d50`。
- 关键公式：`d50 = (-s+r1-r2)(-s-r1+r2)(-s+r1+r2)(s+r1+r2)/s²`（纯代数、无超越函数，
  `s=r1+r2` 处为 0）；`冲量 = d50·k/(0.5/k1+0.5/k2)/s·dt`，按质量 `scale²` 分配，方向远离。
- 已连接对两侧半径各缩 `(gap−length)/2 = 0.25r`，力在**连接静息距**归零，与位置约束同目标。
- 积分：`step_verlet_and_links` 新增 `impulse_x/y`（空数组退回旧行为）。
  `CELLARIUM_CONTACT_MODEL=projection` 可回退 A/B。
- 效果：重叠 12.5% 的两细胞 14.14→15.97（相切 16）、无过冲、径向速度 0.14→0.0023 单调衰减；
  连接对 p10=0.727、below 0.70=3.0%（与 v0.61.0 相当）。
- **踩坑三条**：① 力的方向写反会让连接对压得更狠（p10 0.727→0.433）；② GDScript 用
  `PackedFloat32Array` 累加会累积 1e-8 误差、tick=10 就分叉，必须 `PackedFloat64Array`；
  ③ `k=5` 在分裂出生距 0.2r 时 `d50/s` 爆炸，一 tick 弹到 3.3r，`k=1` 才全绿。
- 闸门：新增 `ContactBounceProbe 8/0`；`NativeParityProbe OK`、`PhysicsStepParityProbe 2501/0`、
  `LinkContactProbe 4/0`、`SmokeTest 109/0`、`DivisionKickProbe 0`、`ContactChordProbe 25/0`。
- 遗留：角速度 / 滚动未做（细胞只有平移自由度，接触不传力矩），属独立一版。

**v0.61.0 — 已连接细胞的接触目标改取静息距（修「细胞被切得太深」）**
- 根因一行：`resolve_collisions_soft` 里 `if (linked.has(a, b)) return;` 让已连接对**完全跳过接触**，
  只剩连接弹簧工作，没有任何东西阻止继续靠近 —— 10% 的连接被压到静息距 53%。
- 解法不是跳过，是**让两者目标一致**：已连接对的 `contact` 取连接静息距
  `r_a + r_b − 2·gap·min + 2·len·min`（等半径 1.5r），与 `CellPhysics.link_rest_base()` 同式。
  `gap_ratio`/`length_ratio` 作为新参数传入（默认 0.4 / 0.15），由 `OrganismManager` 从
  `CellPhysics` 常量表取，保证与弹簧同一套常量。
- 同场景 A/B（N=16、240 tick）：min 0.467→**0.650**、p10 0.629→**0.727**、
  below 0.70 **22.9%→2.2%**（10 倍）。判据是「中心距 / 2r」，静息 1.5r 对应 0.75。
- **高密度仍被挤压**（884 细胞 p10=0.393、47%）：多层堆叠的物理结果，Cell Lab 的力模型同样如此；
  要彻底解决得加接触迭代或提高 softness，属调参。
- 闸门：新增 `LinkContactProbe 4/0`（p10>0.68、below 0.70<10%、median>0.72）；
  `PhysicsStepParityProbe 2501/0`、`NativeParityProbe OK`、`SmokeTest 108/0`。
- 渲染闸门补跑：`ShaderMembraneProbe 19/0`、`CellExtentProbe 7/0`、`MembraneLayerProbe 7/0`。

**v0.60.0 — 行为输入归一化 + 前瞻采样与营养梯度 + 稳定食物源（当前版本）**
- **根因不是「没接线」，是量纲**：`collect_inputs_grid` 把场值直接 `clamp(-1,1)`，
  273 K 温度整片钳成 **1.0**、营养 1.0 钳成常数。实测 8 个输入里 **5 个是死的**
  （营养 0.40±0.016、温度 1.0±0.033、氧 0、同类恒 1.0、异类恒 0）。
- **叠加根因**：`DECAY=[0.004,0.002,0.003,0,0.02]` 让温度 240 tick 从 273 K 掉到 **168 K**、
  营养 10 秒内耗尽 —— 场自己先没了，归一化也无从谈起。
- 改法四条：① `DECAY` 温度/氧归 0、营养降 20 倍；② 原生 `collect_inputs_grid` 加
  `field_baseline`/`field_scale`，`(raw-baseline)/scale` 再 clamp（空数组退回旧行为）；
  ③ 采样点返回 **2N**（脚下 + 前方 0.6r），差分写进输入槽 1（温度槽）；
  ④ 营养 `DIFFUSION 0.08→0.01`、团块 `0.12→0.8`、新增 `apply_food_sources()` 固定食物中心。
- 效果：营养 0.40±0.016 → **-0.04±0.22**、温度 1.0 → **0±0.024**、光照 0.236→**0.31**、
  信号 0.217→**0.43**、营养梯度 ±0.373。手工装「前进=+2×梯度」权重后
  `corr(前进,梯度)=0.549` —— 链路通了。
- **但聚集比仍 0.97**：随机权重不会觅食，400 tick（约 6 代）也演化不出来。
  这条要靠 P3（8→10 输入）+ 神经权重编辑器，不是 P0 能解决的。
- 闸门：新增 `BehaviorInputProbe`（7 项，**把旧 bug 本身写成断言**：273 K 必须被钳成 1.0、
  两点营养差必须 < 0.01）；`SmokeTest` 的 `_legacy_diffuse_cell` 改为从常量读 `DIFFUSION`/`DECAY`
  （原来硬编码，改常量后立即挡住一次）；`CollectInputsGridParityProbe 41112/0`、
  `NativeParityProbe OK`、`PhysicsStepParityProbe 2501/0`、`SmokeTest 107/0`。
- 闸门补跑：`ShaderMembraneProbe 19/0`、`CellExtentProbe 7/0`、`MembraneLayerProbe 7/0`
  （首次因 D 盘编辑器占 GPU 卡死，关掉后带窗口跑通）。

**v0.59.2 — 修 shader 局部 y 轴反向（斜向弦错位 / 90° 反向的真根因）**
- **一行修复**：`vec2 p = (UV - 0.5) * 2.0 * cell_pad` → `vec2 p = vec2(UV.x - 0.5, 0.5 - UV.y) * 2.0 * cell_pad`。
  `QuadMesh` 的 `UV.y` 与 canvas/world 的 `+y`（向下）反向，而弦端点、细胞器偏移都是「世界坐标 −
  圆心，再除以半径」，两边坐标系不一致 = 把整张参数纹理做了 **y 镜像**。
- **为什么躲过所有闸门**：镜像对圆/膜带/内膜环/核（y 对称图形）和**竖直弦**完全不可见，而此前
  每一个弦探针都把细胞摆成水平线（弦垂直于连线 = 竖直线，镜像后是同一条线）。用户原话
  「你的测试都是细胞在同一水平线，这就是你测试这么多轮都没有发现问题的原因」判断正确。
- 症状映射：0° 正常；30°–75° 弦偏离；90°（弦是水平线）镜像后切到圆的另一侧 → 「彻底反过来」。
- 定位证据：逐细胞单独渲染，实测切边过 `(334.1,300)`、斜率 `+1.78`，与「弦关于本细胞圆心做
  y 镜像」的解析解 `333.86` 对上；另一条与弦无关的证据是局部偏移 `(0,-0.5)` 的细胞器被画在圆心
  **下方** 19.5px，修复后在上方 20.5px。顺带修正了「细胞器一直上下颠倒」。
- 闸门 `ShaderMembraneProbe` 15 → **19 条**：新增 30° 斜向与 90° 竖直两对（1.20r 重叠、各写自己
  那条真实弦、后一个细胞染蓝），在共享弦两侧各 0.30r 断言「本侧显示本侧颜色」。
  **阴性验证**：改回旧写法重跑，30°/90° 各失败一条。
- 遗留（都不在渲染层）：①相切/近相切的一对不产生弦（几何上弦长为 0，看不出差别）；
  ②`RATIO p10=0.401` —— 连接对跳过接触导致被压到静息距 53%，弦因此切到 0.20r 附近。
  改法是让连接对的接触目标距离取**静息距**而不是 2r，需原生重编，下一版单独做。

**v0.59.1 — 共享弦不变式闸门 + 撤回未发布的 `min_contact_depth` 实验**
- **切面不许平移**。排查途中给 `half_plane()` 加过 `min_contact_depth = 0.40`（把切面推到距圆心
  至少 0.40r）来压掉拥挤处的尖角碎片。但平移量是「**本细胞**圆心到弦的距离」，两个细胞各算各的：
  一对 0.60r 的细胞，真实共享弦在 x=200，左细胞切面被推到 204、右细胞推到 196，接触面从一条
  共享边界裂成两条错开的竖条，中间露出细胞体。1.40r 正常静息距下 c=0.70r，下限不生效，
  所以只在拥挤处发作。
- **该钳制从未提交**，所以它不是用户「弦生成BUG」截图的直接原因；但它是一条同症状的差一点
  发布出去的 bug。已删除，shader 运行时行为与 v0.59.0 完全一致。
- shader 头部契约加第 5 条「切面必须原样落在共享弦上」；`ShaderMembraneProbe` 的「最小切深」
  两条断言换成**共享弦不变式**闸门（G/H 一对 0.60r，弦所在直线 ±6px 必须是膜带、两侧 0.55r
  仍是细胞体），13 → 15 条。
- 已排除的方向（别再重复查）：弦数据错、弦配错邻居、单侧缺弦（`AUDIT missing=0`）、
  shader 不读弦、`min_contact_depth`。**用户截图那条现象仍未定位。**
- 拥挤到弦穿过圆心附近时，正确做法是**修物理**（别让细胞压那么深），不是改渲染几何。
- 遗留：`RATIO p10=0.401`（静息 0.75，217 细胞）—— 仍有 10% 连接被压到静息距 53%。连接对跳过
  接触，连接弹簧每 tick 只消 `0.55/连接数 ≈ 9%`，没有压缩阻力。改法见 `CHANGELOG.md` v0.59.1 末段。
- `SmokeTest` 本轮未通过，崩在 `EnvironmentField._select_backend()` 的
  `create_local_rendering_device()`；stash 掉本次改动后崩溃位置完全一致 —— D 盘编辑器
  （`--edit`，PID 14400）占着 GPU，属环境问题，关掉编辑器后要补跑。

**v0.59.0 — 连接约束改中心距 + 静息距 1.5r + 恢复共享弦裁剪**
- **「叠成一坨、分不开」的真因是端点距约束有退化分支**，不是静息距。`|epB − epA| = arm_a + arm_b` 在「两臂朝外、两中心重合」时同样成立 —— 弹簧判定已到静止距，细胞叠在同一个点，反平行约束也满足，没有任何力把它推开。实测 `link#51 d=0.50 rest=13.30 ep_d=13.77`。改成**中心距**约束后退化分支消失；撕裂判据同步改中心距（端点距判据在退化分支下永不触发）。
- **静息距不是 1.2r，也不是 2r，是 1.507r**。v0.58.0 的 2r 依据（`ref_cells.png` 填充圆分离）是**引导页图标，不是游戏内画面**，作废。Cell Lab 的静止距 ≠ 平衡距：连接力拉向 1.2r，接触斥力（∝ 相交面积，**对已连接细胞同样生效**）把它推开，两式联立解出 1.507r。数值表见 `CHANGELOG.md` v0.59.0 §2。`LINK_LENGTH_RATIO 0.4 → 0.15`。
- **恢复共享弦裁剪**：v0.57.0 删错了。`CellWorld.d(int)` 确实按 Heron 式算一条公共弦写进双方 `A[]`。当时「内切多边形」的根因是静息距 1.2r（弦几乎穿圆心），不是裁剪本身。静息距回 1.5r 后切面在 0.75r 处，接触面宽 1.32r（占直径 66%）。
- `LINK_TEAR_RATIO 2.4 → 2.13`（= 3.2r，等价 Cell Lab「端点距 > 2·max(r)」）。
- 菌落实测（77 细胞 / 68 连接，中心距 ÷ 半径和）：`min 0.038→0.100 p10 0.164→0.590 median 0.979→0.809 p90 2.048→1.187 max 2.721→1.552`。
- 闸门：`SmokeTest SCRIPTS=106 FAILURES=0`、`PhysicsStepParityProbe 2501/0`、`DivisionKickProbe 0`（断言重写：settle 必须贴 `link_rest_base`）、`ShaderMembraneProbe 11/0`（+3 条弦裁剪断言）、`WorkerEngineProbe hash=3092226584` 不变，其余 parity/分裂/渲染探针全 0 失败。
- **双工程已同步**：D 盘 `cellarium_native.windows.template_debug.x86_64.dll` 在本轮改完时被运行中的编辑器占用，关掉编辑器后已覆盖（两处 md5 一致 `f836ee02…`），D 盘补跑 `SmokeTest 106/0`、`PhysicsStepParityProbe 2501/0`、`DivisionKickProbe 0`、`ContactChordProbe 25/0`、`ShaderMembraneProbe 11/0` 全绿。

**v0.58.0 — 静息距改回「表面相切」（2r）+ Space 不再杀菌（当前版本）**
- **用户猜对了**：v0.57.0 之后连接的细胞还是挤成一坨（`BUG00004.png` 实测 1.21r）。真因是 Cell Lab 静息距公式 `r_a + r_b − 0.8·min + 2·link_l` 里 **`2·link_l` 整项被丢掉**——我们所有 `link_cells(...)` 都传 `offset = 0.0`，静息距只剩 `1.2r`（等半径两圆重叠 40%）。
- **比例取 0.4 而不是 `Gene.o` 缺省 0.125**：0.125 只到 1.45r（仍重叠 27%）；官方截图 `celllabshot/ref_cells.png` 里相邻细胞的**填充圆是分离的，只有膜环相切**。取 0.4 时 `−0.8·min + 2·0.4·min` 精确抵消（同一双精度常量，浮点上严格为 0）→ 静息距 = `r_a + r_b` = 接触距，**两套约束从打架变成同值**（v0.55.0 加的「连接对跳过接触」从此只是省一次重复求解）。
- 改动：`CellPhysics.LINK_LENGTH_RATIO` + `native/src/cell_spatial.cpp` 的 `kLinkLengthRatio`（三处 arm + `derive_link_rest_lengths`），`PhysicsStepParityProbe 2501/0` 守着。
- **Space 会暂停顺带杀菌 —— 不是键位绑错**：Godot 内置 `ui_accept` 默认绑 Space/Enter，`GameHUD._make_button` 的按钮是默认 `FOCUS_ALL`，点过一次就长期持有焦点，之后 Space 被焦点按钮吃掉、**根本到不了 `_unhandled_input`**。修法三层：`_make_button` 显式 `FOCUS_NONE` + `Main._ready` 全树扫一遍并挂 `node_added` 兜住动态创建的按钮 + 工具终于有真键盘入口（`TOOL_HOTKEYS` + `select_tool_by_key`）。
- **顺带修显示与行为不符**：`ToolCatalog` 前三个工具的 `key` 写着 1/2/3，但那三个键是倍速。改成 **Z/C/V**；「培养基灭菌」确认是 **X**。`SmokeTest` 新增两条闸门（每个 `key` 必须在 `TOOL_HOTKEYS` 有路由且不占裸 1/2/3；HUD 子树不得有可聚焦按钮）。
- 闸门：`SmokeTest SCRIPTS=106 FAILURES=0`（`spring rest=14.0000 one_step=17.3933 settled=14.0000 center=15.000442`）、`PhysicsStepParityProbe 2501/0`、`LinkDeriveProbe 0`、`CellSlotReuseProbe 32/0`、`SplitAxisProbe 0`、`DivisionAlignmentProbe 0`、`SplitBandProbe 4/0`、`DivisionKickProbe 0`、`PreviewExtentProbe 20/0`、`CellParamsTextureProbe 9/0`、`ContactChordProbe 25/0`、`NativeParityProbe OK (failures=0)`、`WorkerEngineProbe hash=3092226584 match=true`（该场景无连接，基线不变）、`ShaderMembraneProbe 8/0`、`CellExtentProbe 7/0`、`MembraneLayerProbe 7/0`。
- 实测：两枚连接细胞 `distance=14.0000 rest=14.0000 ratio=2.0000`；117 细胞菌落 `links=104`，每枚细胞独立可辨。

**v0.57.0 — 取消共弦裁剪：细胞改回完整圆 + 粗膜带**
- **先排除 quad 归一化**：`_Diag.gd` 真实主场景 + 217 细胞实测 `quad half = 9.1000 = 7×1.30`、`implied_radius = 7.0000`（每细胞一致），尺寸链路是好的。
- **真因**：v0.55.0 把平衡中心距 2r→1.2r，相交弦位置从 `1.0r`（正好切线、裁了等于没裁）变成 `0.6r`（深切进细胞内部），「按弦裁剪」必然把每个细胞切成**内切多边形** → 蜂窝/碎玻璃。弦数据本身正确（`|弦中点|` 与中心距严格吻合）。**「共弦」在 `docs/` 里一次都没出现**，是早期自加的实现，不是玩法要求。
- **参考基准**：Cell Lab 官方版视频抽帧（`celllabshot/ref_40.png`）—— 细胞是完整圆，膜是向内 ~0.15r 的实心带，重叠处两条膜弧自然交叉，无平切壁。
- **改法**：shader 删掉弦半平面叠加（`sd = length(p) - 1.0`）；膜从「跨在半径上的细线（半宽 0.07）」改成「向内占 0.18r 的实心带，外沿即边界」；`LinkLayer.link_width` 2.2→0.8（2.2 对 14 直径的细胞是 0.31r，1.2r 间距下退化成粉色方砖）。
- 弦数据仍由原生生成（`CellPolygonBatchRenderer` 兜底 + `PreviewWorld` 快照在用），**shader 不再消费弦槽位**；槽位布局保持 32 texel。
- 闸门：`ShaderMembraneProbe 8/0`（断言按新契约重写）、`CellExtentProbe 7/0`（`half_width=15.00 ratio=1.000`）、`MembraneLayerProbe 7/0`、`CellParamsTextureProbe 9/0`、`ContactChordProbe 25/0`、`SmokeTest SCRIPTS=106 FAILURES=0`、`WorkerEngineProbe hash=3092226584`。
- **已知未处理**：217 个初始 40% 重叠的细胞在 30 tick 内只收敛到 0.83r（`resolve_collisions_soft` 单遍 + 低增益），属碰撞收敛速度问题。

**v0.56.0 — 共弦膜把细胞切成透镜形**
- **病象**：`celllabshot/BUG00001.png` —— 每个细胞都被一条亮线斜切，切口方向与邻居位置无关；相邻两细胞之间露出「眼睛」形双弧。
- **根因**：`native/src/cell_render_cache.cpp` 把**两条接触弦塞进同一个 texel**（`a.xy` 一条、`b.zw` 一条，按 `chord_index % 2` 交替写）。一个 texel 只有 `vec4` = 两个 `vec2` = **正好一条弦**，后写的整条覆盖先写的。六角密排里中心细胞 6 个邻居只有 2 条弦存活，轮廓被一对与邻居无关的半平面裁掉 → 方向随机的透镜/叶子形。
- **连带**：邻居上限硬编码 `4`，第 5 个邻居起根本不会产生切边。
- **修法**：`kParamTexels` 16→32、`kMaxShaderChords` 8→12、弦槽位 `4..15` 每条独占一个 texel、细胞器挪到 `16..20`、邻居上限改用 `kMaxShaderChords`。**改布局必须同步五处**：`cell_render_cache.cpp` / `cell_membrane.gdshader` / `CellShaderLayer.PARAM_TEXELS` / `CellParamsTextureProbe` / `ShaderMembraneProbe`。
- 闸门：`ContactChordProbe 25/0`（新增，不依赖 GPU，直接解 `cell_params` 弦槽位；hex 6 条、dense 12 条、布局契约解析 shader 源码）、`CellParamsTextureProbe 9/0`、`ShaderMembraneProbe 7/0`（顺带把它自己残留的 16-texel 旧布局修了）、`CellExtentProbe 7/0`、`MembraneLayerProbe 7/0`、`SmokeTest SCRIPTS=106 FAILURES=0`、其余 parity/分裂探针全 0 失败、`WorkerEngineProbe hash=3092226584`（不变）。
- **几何必然（非缺陷，未改）**：1.2r 平衡间距 + 等半径 → 相交弦必在 0.6r，密排里被裁的细胞**必然拼成蜂窝**。若要 Cell Lab 那种「重叠圆 + 各自完整弧线」，得改成不裁剪填充，属设计取舍。

**v0.55.0 — 8000 细胞容量墙 + 连接改两侧局部角**
- **「累计到 8000 左右再也不分裂」**：`append_cell`/`divide_cell` 用 `size() >= max_cell_capacity` 判容量，而 `size()` 是**含死亡槽位的数组长度、只增不减**（`remove_cell` 只置 `cell_alive=0`，全工程无压缩）→ 容量实际是「累计出生上限」，到 8000 后即使大批死亡也永久冻结。用户截图「活体 7997 / 累计出生 2」正是这个墙。
- 修法：`free_slots` 后进先出复用栈 + `_reset_cell_slot()`（把每一个逐细胞数组写回缺省值）+ 闸门换 `has_free_slot()`。**新增逐细胞数组必须同步加进 `_reset_cell_slot()`。**
- 连带：`_apply_autonomous_lifecycle()` 分裂后从未记出生统计（「累计出生」恒为 2），已补；槽位复用后 `child_index` 不再是数组末尾，`energies` 快照必须在 `divide_cell` 之后重读，否则整表写回会把死者复活。
- **连接**：`link_angle`（世界角，求解器根本不读）→ `link_local_a`/`link_local_b` + Cell Lab 端点弹簧（臂长 = `r − 0.4·min(r) + offset`），静止中心距 **2r→1.2r**，细胞互相嵌入；撕裂判据改端点距；`resolve_collisions_soft` 跳过已连接对；原生 16→22 参并回写 `orientation`；`SCHEMA_VERSION` 9→10（旧档反推局部角）。
- **踩坑**：旋转约束最初写成「臂指向对方端点」，折叠时两端点重合 → 方向无定义 → 跳过 → 零推力链条自己弯掉（`chain_nobehavior` span_y 0→3.3）。改成「两臂反平行」后恢复 `span_y=0.0`。
- 闸门：`CellSlotReuseProbe 32/0`、`PhysicsStepParityProbe 2501/0`、`LinkDeriveProbe 0`、`SplitAxisProbe 0`、`DivisionAlignmentProbe 0`、`SplitBandProbe 4/0`、`DivisionKickProbe 0`、`NativeParityProbe OK`、`SmokeTest SCRIPTS=105 FAILURES=0`、`WorkerEngineProbe hash=3092226584`、`PreviewExtentProbe 20/0`。
- **已知未修**：`RenderCacheParityProbe` 自 v0.50/v0.52 渲染重构后 GDScript 兜底批三角与 C++ `batch_*` 分叉（`128493 vs 82413`），遗留视图路径，不影响 state hash。

**v0.49.0 — metab_env 三项下沉**
- 定位：`metab_env_prep` 占 `metab_env` 的一半（3000 细胞 1232.3 / 2512.7 µs），每 tick 遍历 `genomes` 重建 `respiration` / `nutrition_priority` 两张按个体表 —— 而它们只在基因变化时才会变。
- 改动：两张表并入按世代失效的原生缓存；`compute_environment_batch` 新增 `consume_cells` 输出；新增 `apply_environment_outcome()` 把逐细胞副作用 + 账本分组整段下沉（裸指针 + 256 定长桶单遍）；`EnergyLedger.record_batch()` 改单遍扫描 + 环形缓冲。
- A/B（`MetabolismBreakdownProbe`，3000 细胞 / 60 tick / native）：`metab_env` 2512.7→**1301.5 µs（−48.2%）**、`metab_env_prep` 1232.3→**5.1 µs（−99.6%）**。
- 真实窗口（1025 细胞，同机四跑）：tick1 p50 off 6107/6154 → eager **4555/5214**；tick3 off 16568/16628 → eager **12449/13396**；`STAGE metabolism` 1819.7/1756.0 → **1162.2/1215.7**。off 两跑差 0.77%。
- **口径**：本轮绝对值可与 v0.47 日志直接对比（off 走 v0.47 路径，6130 vs 6282 吻合）。v0.48.0 记录的 27426/20587 是后台进程抢 GPU 的高位。

**v0.48.0 — 整场回读一次 + C++ 批量查表（阶段 2 主方案）**
- 定位：一个 tick 里两次按细胞采样用的是同一份场状态（场扩散在 physics tick 之后才推进），旧路径却付了两次完整 GPU 往返，每次约 967 µs。
- 改动：`CellSpatial.sample_fields_nearest()` 新增 C++ 最近格查表（**全程 float32**，逐位复刻 shader；GDScript 的 double 乘法在 resolution 非 2 的幂时会分叉）；`_read_active_buffer()` 改 `to_float32_array()` + `slice()` 并同时产出 `_field_flat_mirror`；`sample_cells_flat()` 三级路由（镜像查表 / CPU 回退 / GPU dispatch）；`eager_mirror_readback` 把回读放在 `diffuse_tick` 的 sync 之后（比延迟到下次采样便宜 5.2×）。
- A/B（同机背靠背，off/lazy/eager 三跑）：tick1 p50 27426 / 22341 / **20587**；tick3 47742 / 38938 / **34671**；`setup_dispatch` 9823.9 / 8190.2 / **112.1**；`metab_fields` 2060.2 / 245.3 / **239.6**。基线噪声带 4.4%。
- 新闸门：`tools/FieldMirrorParityProbe.gd`（10000 值逐位对照镜像查表 vs GPU dispatch，0 差异）。
- **口径**：该轮绝对数值比 v0.47 日志高约 4 倍（测量期间机器有无关后台进程抢 GPU），只承认同会话相对比较。

**v0.47.0 — 碰撞内核重构为 Cell Lab 式单轮软弹力（已 tag + push）**
- 定位：碰撞成本真凶是**网格尺寸**不是迭代次数。旧路径 `cell_size` 写死 64.0 而典型细胞直径仅 14 → 每桶挤约 20 个细胞、9 桶扫 180 候选只有约 6 个真邻居（30× 无效扫描）；单这一项 2.5×，叠加迭代与 pairs 物化才有 16–56×。
- 改动：`resolve_collisions_soft()` 单次网格遍历、不迭代、不物化 pairs、先比距离平方再开方、每对只推开 `穿透×0.5×stiffness×softness`；`cell_size <= 0` 由内核按存活细胞最大半径倍率自动推导（9 格邻域不漏对的下界）。
- A/B：`phys_collision` 1795.1→109.5 µs（16.4×）、整 tick 8800.6→6869.0 µs（TPS 113.6→145.6）。手感：最坏重叠 8.44→4.62（更小）、平均 0.437→0.679（contact 14 的 1.7%）。state hash 基线重建为 `114854044`。

**v0.46.0 — signal 分泌源批量写入（纯 GDScript，DLL 未动）**
- 定位：signal 段加 `sig_collect`/`sig_add` 埋点，834 µs 中 sig_add 占 795（95%，524 源）。真凶是每源三次跨对象动态 `call()` + Vector2 分配 + 双层字典写入，与 C++ 采集（32 µs）无关。
- 改动：`EnvironmentField.add_signal_sources_batch()` 把 N 次 call 合成 1 次（同脚本内静态调 `get_grid_position` + 内联 `add_source`），indices 升序 / float32 位置 / 累加顺序不变。
- A/B：sig_add 795→516/535 µs（-33%）、signal 834→559/577 µs（-31%）。SHA 不变 `BFCF3222…00D7`。

**v0.45.0 — behavior 裸指针化 + 去字典（核心达标版本）**
- 定位：behavior 段加 5 段埋点，1456 µs 中 beh_collect 694（47%，C++ `collect_inputs_grid` 内层 1025×8 次 `inputs.set()` 的 COW/边界检查，与 v0.44 碰撞同源）+ idxarr 110 + apply 283。
- 改动：`collect_inputs_grid()` 一次 `ptrw()` 裸指针化；`get_field_sample_index_array()` 用活细胞升序索引直写替代字典 `.get()`；`_apply_base_metabolism()` 的 `self_cost` 诊断写入循环外取数组直写。
- A/B：beh_collect 694→392、beh_idxarr 102→30、metab_base 690→311、裸 tick **8.04→7.48/7.29 ms（同会话两轮均低于 8 ms，首次稳定达标）**。DLL SHA 更新为 `BFCF3222…00D7`。

**v0.44.0 — metab_env 扁平化 + C++ 碰撞裸指针化**
- 微探针：typed 属性访问 344→176 µs；`_energy_flow_add` 字典查找 1099 µs vs 扁平直写 329 µs。physics 拆 FFI 两侧后确认 3.97 ms 中 3.68 ms（93%）在 C++ `resolve_collisions`，GDScript 准备/写回 <10 µs。
- 改动：genome typed 访问 + 能量流扁平直写；`resolve_collisions()` 内层 pair 循环一次 `ptrw()` 裸指针。
- A/B：metab_env 2888→1496（-48%）、碰撞 3682→1679（-54%）、裸 tick 10.66→7.92/8.10 ms（两轮跨线，未达标）。DLL SHA `81142C2A…0738F`。

**更早里程碑**：v0.43 dev 只读数组外提（p50 3285→71 µs）；v0.42 场采样准备下沉（setup_positions 559→150、GPU post 678→279、metab_fields 2243→1022 µs）；v0.41 账本批量化（metab_env 5.27→2.56 ms）；v0.40 三角展开下沉 C++（渲染缓存 32.8→8.7 ms）；v0.39 GPU 合批（draw call 4231→259 但帧时不变）；v0.38 皿外方点修复；v0.37 原生默认开启（此前优化从未生效！native=false 6.2 TPS vs true 54–62 TPS）；v0.36 `collect_inputs_grid` 融合；v0.33 C++ 源码/DLL 入库；v0.29 分裂对齐；v0.25–v0.28 预览真实内核/膜弦/时间轴。

### 闸门现状（接手后任何改动都要重跑）
- `SmokeTest: SCRIPTS=106 FAILURES=0`（工作区 + D 盘双工程，新增脚本必须登记 manifest）。
- `NativeParityProbe: NATIVE_E2E: OK (failures=0)`。
- `ContactChordProbe`（headless，v0.56.0 新增）：`checks=25 failures=0`。**改渲染槽位布局必跑**：直接解 `cell_params` 的弦槽位，断言 hex 中心 6 条 / 12 邻居 12 条互不重复的弦，并解析 `cell_membrane.gdshader` 源码核对槽位常量。
- `CellParamsTextureProbe`（headless）：`checks=9 failures=0`。
- `ShaderMembraneProbe`（**需 Vulkan 窗口**）：`checks=7 failures=0`。
- `CellExtentProbe` / `MembraneLayerProbe`（**需 Vulkan 窗口**）：`7/0`、`7/0`。
- `WorkerEngineProbe`（场景，非 `--script`）：`PROBE_SEQ hash=3092226584` / `PROBE_WORKER hash=3092226584` / `match=true`（v0.53.0 基线；v0.52.1 为 `3973609741`，v0.51.0 为 `2825738337`）。
- `SplitBandProbe`（headless）：`glue_off_d0 links=0`（未生成黏附素时零连接）。
- `FieldMirrorParityProbe`（**需 Vulkan 窗口**）：`FIELD_MIRROR_PARITY values=10000 failures=0`。
- `GpuSamplingTest`（**需 Vulkan 窗口**）：`GPU_SAMPLING PASS`，headless 打印 SKIP。
- `LedgerBatchParityProbe`（headless）：`LEDGER_PARITY: checked=36 failures=0 entries=7`。
- 真实 GPU 窗口 `WINDOW_BENCH_FLAT_PARITY values=5125 failures=0`（逐轮通过）。
- 生产 DLL SHA-256 `C58878CECF49F76C7B66181ACE0738D1DE43C0B874EF18B8FCDEF9AB6ED54FD5`（v0.49.0）。

---

## 4. 当前状态：≤8 ms/tick 已达标

**v0.49.0 真实窗口实测（Vulkan，1025 细胞冻结，同机四跑）**：

| 指标 | off #1 | off #2 | eager #1 | eager #2 |
| --- | ---: | ---: | ---: | ---: |
| tick1 work p50 | 6107 | 6154 | **4555** | **5214** |
| tick3 work p50 | 16568 | 16628 | **12449** | **13396** |
| tick1 frame ms avg | 6.96 | 6.86 | 6.76 | 6.68 |
| tick3 frame ms avg | 16.56 | 16.76 | 13.38 | 14.58 |

tick3 除以 3 即单 tick 成本：eager 下 4150–4465 µs，**稳在 8 ms 预算内，余量 3.5 ms 以上**。1× 倍速帧时 6.68–6.76 ms（≈148 fps）；3× 倍速帧时 13.38–14.58 ms，仍低于 16.7 ms 但余量只剩 2 ms 左右。

eager 模式下 1025 细胞的分段：

| 段 | 耗时 | 说明 |
| --- | ---: | --- |
| `PART physics` | 3337–3542 µs | 含 `STAGE physics 345`（`phys_collision` 137.7、`phys_project` 130.3、`phys_verlet` 38.3）+ `STAGE metabolism 1162–1216` + `behavior 1062` + `signal 479` |
| `PART field` | 1087–1316 µs | 含那一次 20 KB 整场回读（eager 下搬到这里） |
| `cache`（渲染缓存重建） | 8651–8672 µs | **新头号单项**，`tick3_cache` 帧时 16.66 ms 的主因 |
| `STAGE metabolism` | 1162–1216 µs | `metab_env` 558–581（`ledger` 382 / `compute` 62 / `tail` 39 / `fetch` 23 / `prep` 4.5 / `consume` 2）+ `metab_base` 232 + `metab_fields` 180 |
| `STAGE behavior` | 1000–1062 µs | `beh_collect` 418、`beh_eval` 310、`beh_apply` 195（**不可下沉 C++**）、`beh_copy` 38、`beh_idxarr` 22 |

**已到收益递减区**：`beh_apply` 下沉 C++ 经 20000 组原型验证有 53 处 1 ULP 差异被否决；GDScript 层多核分片实测负收益（Amdahl 上限 ~1.08×）。再降只能动 C++ 内核内部并行或阶段 4 GPU 主体化（需重建 hash 基线）。

**注意物理限制**：机器长时间满载会过热蓝屏（`clock_watchdog_timeout`）。性能基准单次 ≤60 秒，禁止长跑满载扫描；并发编译 `-j 4`。

### 4.1 阶段 A：高倍速调度修复（已实施，未发布）

新增 `tools/HighSpeedPerfBenchmark.gd/.tscn`（真实 Vulkan 窗口、真实 main.tscn tick 链、固定细胞数、1×/8×/16×/32× 实测）。实测确认 16×/32× 有效倍速封顶 12× 是 §2.6 冻结规格（"每帧 12 tick 余量结转"）+ T11 硬断言的结果，**不是 bug**；真正的问题是 carry 双重计数。

改动（不改 tick 内容、不改 hash、不改冻结规格）：
- `TickCore._process()`：修复 carry 双重计数（`_accumulator` 只留小数余量，整数并入唯一 carry 欠账来源，下一帧优先消化）。1024 细胞 carry max 16× 4096→294、32× 4096→1456。
- `Main._on_speed_changed_render()`：接 `speed_changed` → 按 `get_render_fps()` 设 `Engine.max_fps` + `ProjectSettings run/max_fps`，32× 锁 30 fps。
- 未做：自适应 budget（无收益）、放宽单帧上限 24（违反 §2.6/T11）、`should_update_field()`（改 hash，需用户拍板）。

闸门：SmokeTest `SCRIPTS=72 FAILURES=0` + T11、NativeParityProbe `OK (failures=0)`、state hash 全 match。详见 `analysis/高倍速真实窗口实测与架构判断.md` §5。

### 4.2 阶段 B3：独立模拟线程生产接入（已实施，未发布，默认关闭）

- 权威模拟进入 worker：`scripts/system/WorkerSimEngine.gd` + `SimSnapshot.gd` 扩展；主线程通过 `Main.start_threaded_simulation()` 建立隔离 CPU 场世界、native 主线程预热、worker 连续跑完整 tick，每帧把渲染所需 SoA 写回主场景 `CellArray`，现有渲染器零改动。
- 调度：`TickCore.worker_target_mode` 发布 `target_tick`，不再走主线程每帧 12 tick；旧同步路径与 12 tick 上限保留。`Main.threaded_simulation_enabled` 默认 false；`HighSpeedPerfBenchmark --worker=1` 可启用 A/B。
- 修复：`SaveManager.capture()` 深拷 `field._pending_sources`，否则 64×64 场 restore 后残留 32×32 源缓冲导致信号写入越界；`WorkerSimEngine.repair_field_after_restore()` 兜底重建场缓冲。
- hash 基线：worker 路径采用 CPU 权威场，黄金值重建；`tools/WorkerEngineProbe.tscn` 512 细胞 / 32 场 / native / 30 tick，主线程顺序执行与 worker 同为 `4234109495`，快照首细胞坐标一致。旧主线程 GPU 场基线 `3284848376` 继续用于 legacy 路径。**v0.47.0 起这两个值都已作废**：碰撞软弹力重建后 worker 基线为 `114854044`（v0.48.0 仍为 `114854044`）。
- **⚠️ 2026-11-28 重大纠正**：B3 初版宣称的「512 worker 32× 有效 32.09–32.24× / 连续 5 秒 32.02×」**全部作废**。根因是 `HighSpeedPerfBenchmark` 用 `_process(delta)` 累加墙钟，delta 被 vsync/max_fps 钳在 16.7ms，60 帧只累计 1.0s，而外部 Stopwatch 实测进程真实运行 32.2s。基准已改用 OS 单调钟为墙钟。
- 修正墙钟后同会话真实 A/B（32× 档，60 帧）：**512** 旧 0.36×（720 tick/33.2s）→ worker **1.21×**（1910 tick/26.3s，85.3 tick/s）；**1024** 旧 0.86× → worker 0.83×（无提升）。worker 相对旧路径在 512 约 3.4× 提升，但两条路径都远未达 32×。**阶段 B3「突破 12×」目标未达成。**
- 权威单 tick 成本（worker 世界 PerfProbe）：512 total 6.24ms（metabolism 3.45、physics 1.86、metab_fields 1.33、collision 1.62），1024 total 12.10ms（metabolism 6.38、physics 3.98）。各段近线性 2×，无单一病理热点；单 worker 理论上限 161/82 tick/s 与实测 85/60 自洽。
- **未达标项**：worker 单 tick 成本是高倍速的真正瓶颈，需阶段 C（多核分片）或阶段 D（GPU 主体化）实质降低。worker 模式保持默认关闭，**不得对外宣称已达 32×**。

闸门：双工程 SmokeTest `SCRIPTS=81 FAILURES=0`、NativeParityProbe `OK (failures=0)`、WorkerEngineProbe `PROBE_VERDICT OK`。详见 `analysis/阶段B_独立模拟线程方案.md` §10。

### 4.3 v0.47.0 阶段 1：碰撞内核重构（已实施，未发布）

按 `analysis/架构诊断与重构路线.md` 的阶段 1 落地。诊断结论是碰撞**超线性爆炸**（1024 细胞 3.5 µs/细胞 → 3000 细胞 36 µs/细胞），根因不是"迭代次数太多"而是**网格尺寸与细胞直径严重不匹配**。

- 新增 `CellSpatial.resolve_collisions_soft()`：单轮固定网格遍历、不迭代、不物化 pairs、先比平方再开方、每对只推开 `穿透 × 0.5 × stiffness × softness`。旧 `resolve_collisions` 保留做 A/B 与回滚。
- **`cell_size` 从写死 64.0 改为按 `2 × cell_radius × 存活细胞最大半径倍率` 自动推导**。旧值 64 而典型细胞直径 14，每桶约 20 个细胞、9 桶扫 180 个候选只有约 6 个真邻居 —— 单项就浪费 2.5×。这是本次收益的最大来源。
- `CellPhysics.resolve_collisions_soft()` GDScript 回退与 C++ 逐位同序（`NativeParityProbe` 已验证）。
- `OrganismManager.soft_collision_enabled`（默认 true）= 回滚 / 同会话 A/B 开关。

实测（同会话，OS 单调钟）：

| 指标 | 旧 | 新 | 变化 |
| --- | ---: | ---: | --- |
| `phys_collision`（真实皿 1024 细胞） | 1795.1 µs | 109.5 µs | 16.4× |
| 整 tick 墙钟 | 8800.6 µs | 6869.0 µs | -21.9% |
| TPS | 113.6 | 145.6 | +28.2% |
| 等密度微基准 1024 / 3000 / 5000 | — | — | 24.2× / 40.9× / 56.5× |

手感：最坏重叠 4.62 单位（旧 8.44）、平均重叠 0.679 vs 0.437（contact 14 的 1.7%），细胞数与总能量两条路径一致。

闸门：双工程 SmokeTest `SCRIPTS=84 FAILURES=0`、NativeParityProbe `OK (failures=0)`、WorkerEngineProbe `PROBE_VERDICT OK`（**新 hash 基线 `114854044`**，旧 `4234109495` 作废）、BenchTest `FAILURES=0`。探针：`tools/CollisionSoftProbe.gd`（合成等密度 + cell_size 扫描）、`tools/CollisionRealProbe.gd`（真实皿完整 tick 链）。

### 4.4 v0.48.0 阶段 2：整场回读一次 + C++ 批量查表（已实施）

**关键事实**：一个 tick 里两次按细胞采样（behavior 前 / metabolism 前）用的是**同一份场状态**。`advance_field_tick` 在整个 `advance_physics_tick` 之后才推进，两次采样之间只有细胞位置在变，场值不变。旧路径却为这同一份场付了两次 `submit()+sync()`。

- `CellSpatial.sample_fields_nearest(field_flat, positions, resolution, center, radius)`：C++ 最近格查表，**全程 float32**。这一点不能省 —— GDScript 的 `float` 是 double，`normalized.x * resolution` 在 GDScript 里会被提升成 double 乘法；resolution 为 32/64 时因为乘 2 的幂恰好不出错，换成非 2 的幂就会与 shader 分叉。内核不做皿内判定（与 shader 一致，越界按最近格 clamp）。
- `EnvironmentField._read_active_buffer()` 改 `to_float32_array()` + 5 次 `slice()`，同时产出 `_field_flat_mirror`（扁平 5R²，零拷贝交给 C++）与 5 个通道数组。
- `sample_cells_flat()` 三级路由：native 内核可用且镜像新鲜 → 镜像查表；否则同步镜像后走 CPU 回退；再否则旧 GPU dispatch。native 缺失时行为等同 v0.47。
- **`eager_mirror_readback = true`（默认）**：回读放在 `diffuse_tick` 的 sync 之后立刻做。同一份 20 KB 回读，紧跟 sync 约 1.3–1.6 ms，拖到下一个 physics tick 开头（渲染队列已堆积）会涨到 8.5 ms —— **5.2×** 差距，这是 lazy/eager 两档的唯一区别。
- 镜像失效点：`_upload_active_buffer()`、`diffuse_tick` 的 buffer 翻转、`_flush_pending_deltas()`。`sample()` 也优先读镜像，让 `consume()` 不再触发单元素 dispatch。

真实窗口三档 A/B（同机背靠背，环境变量 `WINDOW_BENCH_MIRROR=off|lazy|eager`）：

| µs/tick | off | lazy | eager |
| --- | ---: | ---: | ---: |
| tick1 p50 | 27426 | 22341 | **20587** |
| tick3 p50 | 47742 | 38938 | **34671** |
| `setup_dispatch` | 9823.9 | 8190.2 | **112.1** |
| `metab_fields` | 2060.2 | 245.3 | **239.6** |
| `PART physics` | 17436.6 | 13785.2 | **5321.9** |
| `PART field` | 1196.6 | 1329.2 | 7878.9 |

**口径**：本轮绝对值比 v0.47 日志（tick1 p50 6282）高约 4 倍，因为测量期间机器上有无关后台进程抢 GPU（同一张 RTX 3050 Laptop）。只承认同会话相对比较；基线噪声带 4.4%（off vs off2）。

闸门：双工程 SmokeTest `SCRIPTS=95 FAILURES=0`、NativeParityProbe `OK`、WorkerEngineProbe hash `114854044` 不变、`FieldMirrorParityProbe values=10000 failures=0`、`GpuSamplingTest PASS`、`WINDOW_BENCH_FLAT_PARITY 5125/0`。新探针 `tools/FieldMirrorParityProbe.gd` 已登记 manifest。

---

### 4.5 v0.49.0 metab_env 三项下沉（已实施）

**关键事实**：`metab_env_prep` 占 `metab_env` 的一半（3000 细胞 1232.3 / 2512.7 µs），它每 tick 遍历 `genomes` 重建两张按个体表（`respiration`、`nutrition_priority`）—— 而这两张表只在基因变化时才会变。同一份数据在 `_rebuild_native_metabolism_cache()` 里本来就要每世代遍历一遍，顺手派生即可。

- `OrganismManager._native_org_respiration` / `_native_org_priority`：在世代缓存里派生；失效已覆盖 `_apply_gene_payload()`（`nutrition_priority` 在同 payload 落地）与 `_set_gene_respiration()`。**新增基因写入路径时记得调 `_invalidate_native_metabolism_cache()`**，否则这两张表会读到旧值。无原生扩展时保留原每 tick 重建路径作为等价参照。
- `CellMetabolism.compute_environment_batch()` 新增 `consume_cells` 输出（升序、仅 `food_gain > 0 && (ZYGOTE || NITROCYTE)`）。M1 全 PHOTOCYTE 时为空表，省掉全细胞类型扫描。
- `CellMetabolism.apply_environment_outcome(...)`：逐细胞能量/能量流/健康更新 + 账本分组整段下沉，裸指针 + 256 定长桶单遍走完，`consume` 结果按升序稀疏覆盖写回。中间值仍走 `PackedFloat64Array` 保 double。
- `EnergyLedger.record_batch()` 改单遍扫描 + 环形缓冲；淘汰从逐条 `pop_front()`（每次 O(n)）改成一次性裁头。

`MetabolismBreakdownProbe`（3000 细胞 / 60 tick / `CELLARIUM_NATIVE=1`，同会话 A/B）：`metab_env` 2512.7→**1301.5 µs（−48.2%）**，`metab_env_prep` 1232.3→**5.1 µs（−99.6%）**，`metab_fields` 持平。收益几乎全部来自 prep 归零。

真实窗口 A/B（1025 细胞，同机四跑）：

| µs/tick | off #1 | off #2 | eager #1 | eager #2 |
| --- | ---: | ---: | ---: | ---: |
| tick1 p50 | 6107 | 6154 | **4555** | **5214** |
| tick3 p50 | 16568 | 16628 | **12449** | **13396** |
| `STAGE metabolism` | 1819.7 | 1756.0 | **1162.2** | **1215.7** |
| `metab_fields` | 851.3 | 830.5 | 180.0 | 189.4 |
| `setup_dispatch` | 1319.8 | 1595.0 | 78.9 | 82.6 |

`off` 两跑差 0.77%，噪声带很紧；eager 两跑差 14.5%，取均值 tick1 −20.3% / tick3 −22.1%。

**口径**：本轮绝对值可与 v0.47 日志直接对比 —— `off` 走的就是 v0.47 采样路径，本轮 6130 / 6154 µs 与 v0.47 记录的 6282 µs 吻合。v0.48.0 记录的 27426 / 20587 是那次测量期间后台进程抢 GPU 的高位，不代表代码退化。**下次重跑基准时若 `off` 显著高于 6300，先查后台进程再下结论。**

闸门：双工程 SmokeTest `SCRIPTS=95 FAILURES=0`、NativeParityProbe `OK`、WorkerEngineProbe hash `114854044` 不变、`LedgerBatchParityProbe checked=36 failures=0`、`WINDOW_BENCH_FLAT_PARITY 5125/0`（off 与 eager 各一次）。

---

## 5. 下一步计划（v0.49 之后）

碰撞已不是瓶颈（137.7 µs），场采样 GPU 往返已减半，`metab_env_prep` 已归零。剩余大头按 `analysis/架构诊断与重构路线.md`：

1. **`cache`（渲染缓存重建）p50 8531–8619 µs** —— 现在它是 `tick3_cache` 相位帧时 16.66 ms 的主因，3× 倍速已经贴着 60 fps 的线。这是当前最值得动的一块。
2. **`advance_field_tick` 里的那一次 20 KB 整场回读**（eager 下 `PART field` avg 1087–1316 / p50 829–958）。要再降只有两条路：把场整体移出主 tick 关键路径（阶段 4 GPU 主体化 / 阶段 B 独立模拟线程），或减少回读频率（场按固定间隔推进，会改语义）。
3. **`metab_env_consume`（3000 细胞 590.1 µs，M1 真实皿只有 2 µs）** —— 全是 `consume_nutrient` / `consume_signal` 的跨对象动态 call，批量化为一次 native 调用是明确收益，但会动到环境场消耗语义，需要单独闸门。
4. **`metab_env_ledger` 307.8 µs** —— 现在只剩每 tick 为尾部 `_max_entries` 条建 Dictionary。
5. **`behavior`（约 1000–1062 µs）**：`beh_collect` ~418 + `beh_eval` ~310。**注意 `beh_apply` 的 `Vector2.rotated` 已两次验证不可下沉 C++（1 ULP 差异）**。
6. **阶段 3：调度层降频 + 工作量硬上限**（低成本）：神经/行为按固定间隔更新；每细胞接触数硬上限。
7. **阶段 4：GPU 主体化**（长期）：collision 的 Gauss-Seidel 依赖已被阶段 1 消除；behavior（8→4→6 网络）+ `collect_inputs_grid`（整数邻域计数可保位）可搬 compute。
8. **高倍速真实体感**：worker 单 tick 成本降下来后 B3 的 32× 才有实际可能；先用 OS 单调钟口径重测，不要用 delta。
9. **玩法完成度收尾**：与 v1.1 合并稿逐条对照，列出剩余缺口。

**任何改动的固定流程**：分段计时定位 → 同会话 A/B → 双工程 SmokeTest + NativeParityProbe + WorkerEngineProbe + FieldMirrorParityProbe + LedgerBatchParityProbe + 真实窗口 flat parity → 如实记录 `cpu_budget_met` → CHANGELOG / 分析文档 / 技术设计文档 / 项目记忆同步 → 提交 + tag + push。

**改物理/连接/分裂时必须额外跑的三道**（v0.52 起，v0.55.0 更新读数）：
- `PhysicsStepParityProbe`：`checked=2501 failures=0`。**v0.55.0 起它直接调用真实 `CellPhysics.step()` 作参考**（不再手抄算式，抄写版会随实现漂移而失效）；450 连接 / 500 细胞 / 随机局部角，位置·prev·朝向逐位一致，两侧撕裂数相同。
- `LinkDeriveProbe`：`failures=0`，`native_us` 应为个位数（1025 细胞 / 999 连接，实测 2 µs；GDScript 回退 291 µs）。
- `SplitAxisProbe`：`RESULT failures=0`，四用例瞬间 `axis_dy=0.000` —— **分裂排布只由分裂轴决定**（技术设计文档 §4.5 不变式）。
- `CellSlotReuseProbe`（v0.55.0 新增）：`checks=32 failures=0`。**容量必须约束存活数**：`CellArray.size()` 含死亡槽位只增不减，不能拿来判容量；释放槽位后必须能继续分裂且复用槽位状态干净。
- `SplitBandProbe`（v0.55.0 起是连接模型的回归闸门）：`checks=4 failures=0`，其中 `chain_nobehavior` 必须 `span_y < 0.5` —— 零推力链条必须完全共线。**两臂反平行约束写错（例如按「指向对方端点」求误差）会让折叠态失去恢复力，这条断言立刻炸**。

**改渲染 / 预览画布时必须额外跑的几道**（v0.53.0 起，v0.54.0 补齐）：
- `CellExtentProbe`（`--script`，真实 Vulkan 窗口）：`half_width == half_height == half_diagonal`，
  三者都是 `radius × zoom × (1 + 轮廓带宽)` —— 抓「细胞被拉伸 / quad 把圆裁成八边形」。
  **只看横竖两个方向抓不到八边形**，必须看 45°。
- `CellParamsTextureProbe`（`--script`，headless）：参数纹理单维必须 ≤ 16384、宽必须等于
  `TEX_ROW_TEXELS`、texel 总数 ≥ `capacity × 16` —— 抓「2000+ 细胞后整片纯白」。
- `PreviewExtentProbe`（`--script`，headless 可跑）：个体必须铺满预览画布且 `worst_overflow <= 1px`；
  另外逐 ratio 校验分裂指示器几何（弦端点在膜上、偏移 = `r(2·ratio−1)`、箭头尖在膜内）。
- `DivisionKickProbe`（`--script`，headless）：分裂出生距必须是 0.10（单位 = 半径和），
  峰值必须高出静息距 0.10 以上，回落点必须贴 `link_rest_base`（等半径 = 0.75）±0.06 ——
  抓「分裂后不分开」和「静息距算错」。**注意比值是「除以半径和」，1.5r 的静息距对应 0.75**。

**不要重试的路线（已证伪）**：
- `beh_apply` / `apply_outputs_flat()` 下沉 C++（`Vector2.rotated` 与 `Math::sin/cos` 有 1 ULP 差异）。
- GDScript 层多核分片（逐位一致但 0.35–0.42× 负收益，可并行占比 <11%）。
- GPU 合成 / draw call 合批（4231→259 但帧时间不变）。
- 用「分裂后的 `cell_orientation`」反推分裂轴（已被 `Gene.e/f` 覆盖，见 §4.5）。
- **给黏附加「按子代区分的开关」或「补连到下限」**：Macro 版 `SimulationWorld` 分裂末尾只有
  `if (motherGene.E && 20 > cell.l && 20 > cell2.l)` 一条路径，两者都没有对应物（v0.53.0 已删除）。
- **靠「加宽 quad」以外的手段修八边形**：细胞被裁是 quad 几何边界，只能在 quad 尺寸或
  shader 的 UV 归一上解决；`aa` 必须设上限，否则小细胞时轮廓外沿照样越界。
- **用 `CellArray.size()` 判容量**（v0.55.0）：`size()` 是含死亡槽位的数组长度、只增不减，
  用它判容量等于「累计出生上限」，到顶后即使大批死亡也永久冻结。判容量只能用 `has_free_slot()`。
- **把旋转约束写成「臂指向对方端点」**（v0.55.0）：折叠时两臂端点恰好重合，方向无定义 →
  退化成 `continue` → 折叠态没有恢复力。必须是「两臂反平行」。
- **在一个 texel 里塞两条接触弦**（v0.56.0）：texel = `vec4` = 两个 `vec2` = **正好一条弦**。
  两两打包会让后写的整条覆盖先写的，密排里 6 个邻居只剩 2 条切边，细胞被切成方向随机的透镜形。
- **改 shader 参数纹理槽位时只改一处**：必须同步 `cell_render_cache.cpp` / `cell_membrane.gdshader` /
  `CellShaderLayer.PARAM_TEXELS` / `CellParamsTextureProbe` / `ShaderMembraneProbe` 五处，
  跑 `ContactChordProbe`（它解析 shader 源码核对常量）。v0.56.0 之前 `ShaderMembraneProbe`
  自己就残留着 16-texel 旧布局，三个像素断言在报错却没人看见。
- **给邻居数设硬编码上限**：`kMaxShaderChords` 之外的邻居会被静默丢弃。上限只能来自布局预算，
  且必须由探针断言「12 邻居 → 12 条弦」。
- **给接触弦加「最小切深」钳制**（v0.59.1，已撤回）：`min_contact_depth` 按「本细胞圆心到弦的
  距离」把切面往外推，两个细胞各算各的，共享弦立刻裂成两条错开的边（0.60r 的一对被推到 204/196）。
  要压掉拥挤处的尖角碎片只能修物理，渲染侧不许动几何。闸门见 `ShaderMembraneProbe` 第 ⑥ 条。
- **按相交弦裁剪细胞膜**（v0.59.0 **已重新加回**，v0.57.0 的删除是错的）：Cell Lab 的接触面就是
  共享弦切出来的平直边界（`CellWorld.d(int)` 按 Heron 式算一条弦写进双方 `A[]`）。v0.57.0 看到的
  「内切多边形」根因是**当时静息距只有 1.2r**（弦几乎穿过圆心），不是裁剪本身。现在
  `sd = max(圆, 每条弦的半平面)`，静息距 1.5r 时切面在 0.75r 处。**静息距与弦裁剪是一套的，
  不要单独改其中一个。** 弦槽位必须被 shader 采样，否则 `ShaderMembraneProbe` 的「无弦 = 完整圆」
  断言在 shader 完全不读弦时也能通过（v0.57.0 就是这么漏掉机制的）。
- **把连接位置约束写成端点距**（v0.59.0）：`|epB − epA| = arm_a + arm_b` 有合法退化解 ——
  两臂朝外、两中心重合时同样成立，弹簧认为已到静止距，细胞叠在同一个点。实测
  `d=0.50 rest=13.30 ep_d=13.77`。必须约束**中心距**；撕裂判据同理（端点距判据在退化分支下永不触发）。
- **在 shader 里用 `(UV - 0.5)` 当局部坐标**（v0.59.2）：`QuadMesh` 的 `UV.y` 与世界 `+y` 反向，
  必须写 `vec2(UV.x - 0.5, 0.5 - UV.y)`。写错的后果只在**斜向/竖直弦**与**细胞器位置**上可见，
  水平排列的弦是竖直线、镜像后不变，所以闸门全绿也发现不了。**闸门用例不许只摆水平/竖直。**
- **把静息距取成 1.2r 或 2r**（v0.59.0）：Cell Lab 的**静止距 ≠ 平衡距**。连接力拉向 1.2r，
  接触斥力（∝ 相交面积，**对已连接细胞同样生效**）把它推开，联立解出等半径平衡 **1.507r**。
  `LINK_LENGTH_RATIO = 0.15` → 1.5r。2r（v0.58.0）的依据是引导页图标 `ref_cells.png`，
  不是游戏内画面，已作废。**改这个常量必须同时改 `native/src/cell_spatial.cpp` 的 `kLinkLengthRatio`**。
- **把 `LINK_TEAR_RATIO` 当半径倍数用**：它是**静止长度**的倍数。静息距变了它必须跟着变，
  否则撕裂阈值漂移（v0.59.0：1.5r × 2.13 = 3.2r = Cell Lab 的等价中心距阈值）。
- **怀疑 quad 尺寸 / shader 归一化**：先跑 `_Diag.gd` 量 `quad half / CELL_PAD`，正常应精确等于
  细胞半径（v0.57.0 实测 9.1/1.30 = 7.000）。这个链路从 v0.54.0 起就是对的，别再从这儿找原因。
- **按「键位绑错」去查 Space 误触**（v0.58.0）：Space 的绑定一直是对的。真因是按钮抢键盘焦点 ——
  Godot `ui_accept` 默认绑 Space/Enter，按钮拿到焦点后会把 Space 吃掉，事件根本到不了
  `Main._unhandled_input`。所有 `BaseButton` 必须 `FOCUS_NONE`（`Main` 在 `_ready` 全树扫一遍 +
  挂 `node_added` 兜住动态创建的按钮）。
- **在 `ToolCatalog.key` 里写一个 `Main.TOOL_HOTKEYS` 没接线的键**：面板显示什么键、按下去就必须是
  什么键。前三个工具曾标 1/2/3，而那三个键是倍速。`SmokeTest` 现在逐条断言（不得占裸 1/2/3 +
  必须有路由 + HUD 子树无聚焦按钮）。

**测量纪律（本轮新增，务必遵守）**：
- 跑真实窗口基准前先确认没有残留 Godot 进程（`Get-Process | Where ProcessName -like "Godot*"`）。一个残留进程就能让 `dispatch+sync` 从 567 µs 涨到 4787 µs。
- 同会话背靠背跑 `off` 两遍界定噪声带，再跑目标变体；只承认超出噪声带的差值。
- 基准跑完进程不会退出（`_report()` 之后游戏继续跑），看到 `WINDOW_BENCH_FILE` 就手动 `Stop-Process`。

**不要重做已完成的事**：GPU 合批、consume、账本、场采样、碰撞内核、behavior 裸指针、signal 批量、整场镜像查表都已做；原生默认已开启。别再回头猜这些。

---

## 6. 新对话开工必读：路径、命令、铁律

### 工程路径
- **工作区（源码/git）**：`C:\Users\安\WorkBuddy AI\创生模拟器`
- **D 盘运行工程（Godot MCP 实际跑的）**：`D:\Tools\Godot_v4.7.2\project\cellarium`
- **Godot 可执行文件**：`D:\Tools\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe`
- **原生源码**：`native/`；**DLL 与 .gdextension**：`godot/cellarium-release/bin/`
- **Cell Lab 反编译源码**：`analysis/celllab_apk_extract/decompiled_zh|macro/`（gitignore，代码级分析见分析文档 §32+）
- **GitHub**：`Oatol/cellarium`
- **Shell**：PowerShell 7（默认已是 Core）；禁止用 Git Bash。验证一律程序化，**不动用户鼠标、不截图**。

### 双工程同步（每次改完脚本必做）
工作区与 D 盘各有一份脚本。改完把相关 `.gd` 从 `godot/cellarium-release/` 复制到 `D:\Tools\Godot_v4.7.2\project\cellarium\` 对应路径。**保留 D 盘工程的 MCP autoload、脚本 `.uid`、场景 `unique_id`**。

### 常用命令
```powershell
$exe="D:\Tools\Godot_v4.7.2\Godot_v4.7.2-stable_win64_console.exe"
$ws="C:\Users\安\WorkBuddy AI\创生模拟器"
$proj="D:\Tools\Godot_v4.7.2\project\cellarium"

# 无头闸门（先看 ASCII/数字，中文输出会乱码）
& $exe --headless --path $proj --script res://tools/SmokeTest.gd 2>&1 | Select-String "SCRIPTS=|FAILURES="
& $exe --headless --path $proj --script res://tools/NativeParityProbe.gd 2>&1 | Select-String "NATIVE_E2E|FAIL"

# 真实 Vulkan 窗口基准（须 GPU，headless 不行）
# 用 Godot MCP project_run 打开 res://tools/WindowPerfBenchmark.tscn，跑完读：
# C:\Users\安\AppData\Roaming\Godot\app_userdata\cellarium\window_perf_bench.txt

# 推送（每版 tag + CHANGELOG + 快照）
$tok=(gh auth token).Trim()
git -C $ws -c credential.helper= push "https://Oatol:$tok@github.com/Oatol/cellarium.git" main
git -C $ws -c credential.helper= push "https://Oatol:$tok@github.com/Oatol/cellarium.git" v0.46.0
```

### 测量口径（关键，避免误判）
- 真实窗口基准：`tools/WindowPerfBenchmark.tscn/.gd`，固定 1025 细胞冻结，手动 5 相位各 120 帧，读数**在场景内落盘**到 `user://window_perf_bench.txt`，不经 debugger/game_eval。
- 高倍速体感基准：`tools/HighSpeedPerfBenchmark.tscn/.gd`，真实 `main.tscn` tick 链，固定 512 / 1024 细胞，测 1× / 8× / 16× / 32×，落盘 `user://high_speed_perf_bench.txt`。实测 16× / 32× 均封顶约 12×，carry 到 4096，帧时未爆；结论见 `analysis/高倍速真实窗口实测与架构判断.md`。
- 实时诊断场景：`tools/WindowPerfScenario.tscn`（铺 1324 细胞冻结做 A/B）。
- `FrameProfiler` 自写分段在 GUI/调试器下与 TPS 不自洽，**只保留采样不上屏**。
- 真实窗口跑完会后台冻结，`game_eval` 报 `EVAL_GAME_NOT_READY` —— 这是正常的，分段读数必须落盘后再读文件。
- **同会话 A/B 才宣称收益**；跨会话基线受机器负载影响会漂移。
- `PerfProbe` 埋点用任意键 `begin/end`，只读诊断不进 STAGES / state hash；输出过滤器在 `WindowPerfBenchmark.gd`（`metab_`/`tick_`/`setup_`/`phys_`/`beh_`/`sig_` 前缀，另输出 ENVIDIAG / GPUDIAG / SIGSRC 三段诊断）。子阶段 average 用 `diagnostic_averages()`。

### 确定性 / C++ 铁律
- GDScript `float`=double，`PackedFloat32Array`=float32；C++ 用 double 累加/tanh，写回转 float32；**中间值回 GDScript 必须 `PackedFloat64Array`**。
- 完整 `apply_outputs_flat()` 下沉曾因 1 ULP 差异被否决，位移留在 GDScript `apply_cached_intents()`。
- **改 C++ 必须**：同步 `native/` 与 D 盘 `gdext_work/template/src/` → 重编译 DLL → 复制双工程 → 跑逐位闸门。第三方 godot-cpp/API JSON 不入库，`native/README.md` 记 commit/hash。
- 不传 APK / 反编译中间产物 / 凭据到 GitHub。

### 脚本层约定
- Autoload 实为 `CmdBus → TickCore → EnvironmentMgr → OrganismMgr`；静态单例 `CommandBus.instance` / `TickEngine.instance`。
- 脚本不用 `class_name`，调用方 `preload`；Variant 目标显式写类型。
- `Camera2D.zoom` 必须 `Vector2(2,2)`；`PanelChrome` 内容重挂到 `ChromeRoot`，外部深层路径须带 `ChromeRoot`；HUD 在 `UI/HUD`，DishView 路径 `../../DishView/...`。
- 细胞数据对象一律 `RefCounted`；MultiMesh 只作千级 LOD；CPU 场越界 0.0，GPU shader 一致；`main.tscn`/`sandbox.tscn` 结构同步。
- GDScript lambda 按值捕获，回写外层用 RefCounted 包装；`add_source` 写 pending 需 `advance_field_tick()` 结算；解析断言用 `ResourceLoader.load(..., CACHE_MODE_IGNORE)` + `can_instantiate()`。

---

## 7. 已证伪的猜测（别重复踩坑）

- ❌ "GPU 合成/合批能降帧时间" —— v0.39 证明 draw call 4231→259 帧时间不变。
- ❌ "metab_env 瓶颈是 consume" —— v0.41 微探针证明 M1 光合不调 consume，真凶是账本逐条建 entry。
- ❌ "physics 差额是 GPU 同步" —— v0.42 证明 dispatch+sync 仅 0.30 ms，真凶是逐细胞临时数组/字典缓存。
- ❌ "原生优化已生效" —— v0.37 前默认 false，从未生效；现在默认 true，DLL 缺失自动回退。
- ❌ "GDScript 手写插入排序建 CSR 更快" —— 实测反慢。
- ❌ "碰撞远邻可全过滤" —— 会破坏连锁分离。
- ❌ "behavior 的 `Vector2.rotated` 可下沉 C++" —— v0.35 判断，v0.46 第 6 专项原型 20000 组复验：godot-cpp `Math::sin/cos(float)` = `std::sin/cos(float)`，但与 GDScript rotated 有 53 处 1 ULP 差异，位移必须留 GDScript。
- ❌ "metab_env 1.4–2.3 ms 波动是隐藏热点" —— v0.46 第 6 专项微探针（稳定态）证明是机器负载噪声：prep_typed 197 + group_flow 382 + ledger_batch 461 ≈ 1.04 ms，与低负载窗口吻合。
- ❌ "碰撞贵是因为 6 轮迭代太多" —— v0.47 分解证明最大单项是**网格尺寸 64 vs 细胞直径 14**（约 2.5×），迭代+pairs 物化约 6×，两者相乘才有 16–56×。只减迭代只拿到 3–4×。
- ⚠️ **写碰撞/密度探针的两个坑（v0.47 连踩三次）**：① 若 `r_eff` 从 `spacing` 反推，`pack` 系数会被抵消，永远刚好相切、零碰撞对；半径必须由**基准间距**决定。② 若铺点循环在点数不足时收缩间距重试，同样会把 `pack` 抵消掉。探针必须先打印 `pen_before`/`resolved` 确认真的产生了重叠，再相信耗时。
- ⚠️ 拖拽卡顿真凶是每 tick 后 `_rebuild_cache()`（43.4 ms），已 C++ 降到 1.03 ms。
- ⚠️ GDScript `PackedFloat32Array` 局部引用写回有效：`local = arr[0]` 后 `local[i] = v` 会写回原数组（v0.46 实测），批量缓冲直写可用。
