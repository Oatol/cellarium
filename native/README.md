# Cellarium 原生扩展（GDExtension）

本目录是 **C++ 源码、构建配置与逐位验证探针的入库副本**，用于版本回溯。二进制 DLL 与运行配置随发布工程一起入库：

- `godot/cellarium-release/bin/cellarium_native.gdextension`
- `godot/cellarium-release/bin/windows/cellarium_native.windows.template_debug.x86_64.dll`

`OrganismManager.native_spatial_enabled` 默认 `false`；DLL 缺失或类未注册时逐段回退 GDScript，clone 后不开原生也能跑。

## 目录

| 路径 | 用途 |
| --- | --- |
| `src/` | `CellNeural` / `CellSpatial` / `CellMetabolism` / 注册入口的 `.cpp` / `.h` |
| `project/` | C++ 逐位等价探针与微基准（Godot 场景脚本，孤立运行） |
| `SConstruct` / `methods.py` | SCons 构建脚本（godot-cpp master + 自导出 API） |

## 构建工作区与同步

本机构建工作区：`D:\Tools\Godot_v4.7.2\gdext_work\template\`（含 `godot-cpp/` 子模块与 junction）。**该目录不入库**。

版本库 `native/` 与构建工作区的 `src/` 是两份副本：**每次改 C++ 后必须两边同步再编译**，否则 DLL 与入库源码可能错位。DLL 编译后复制到两个工程的 `bin/windows/`：

1. `godot/cellarium-release/bin/windows/`
2. `D:\Tools\Godot_v4.7.2\project\cellarium\bin\windows\`

并同步 `.gdextension`（两工程内容相同）。编译产物 `.obj/.lib/.exp/.sconsign.dblite` 不入库。

## 工具链锚点（v0.32.0 时点）

- Godot `4.7.2.stable.official.ed1daf0bf`；godot-cpp 官方无 4.7 tag，使用 master commit `24b9df7a88d40bcaf1f157703d4220185cb71fbf`。
- `extension_api.json` 由 `godot --headless --dump-extension-api` 导出，**不入库**（6.9 MB 引擎产物），v0.32.0 时点 SHA-256：`d0e4c08c03b165156dabe6bfb6a906baf0069189f62035341230a246c86d6986`。重建时重新导出，引擎版本不符会导致绑定错位。
- v0.66.0 入库 DLL SHA-256：`5DB6118900712BA59F01036D48925DAE0318B7F795C591601E624AF6C1EF214C`（`CellNeural::INPUT_COUNT` 8 → 10（槽 8 营养梯度、槽 9 信号梯度），`WEIGHT_COUNT` 56 → 64；`CellSpatial` 的输入槽数改由 `kBehaviorInputCount = 10` 驱动。）
- v0.65.0 入库 DLL SHA-256：`47A07A3DA1C9B7B1687F4835368819C6FF168260BFB6EBA4B7A79868E7530D8B`（连接阻尼在 `use_velocity` 分支改到**速度级**（`vel += n·along`，`LINK_VELOCITY_DAMPING=1.0` 完全消掉轴向相对速度）；位置分支保留 0.12 并硬编码。`CONSTRAINT_ITERATIONS` 由 4 回归 2、`LINK_STIFFNESS` 由 0.90 回归 0.55。）
- v0.64.0 入库 DLL SHA-256：`0B30E058D73CB060C68AC5D7246D6C75AFFFA7DD8F651668F91CD9F3FDAB0FB8`（`step_verlet_and_links()` 新增 `vel_x/vel_y`：非空时走显式速度积分 `vel += impulse; vel *= damping; pos += vel`，空数组退回旧的 `v = pos − prev`；新增 `spin_impulse/spin/spin_damping` 积分物理角速度。`accumulate_contact_forces()` 返回 `count*3`（fx, fy, spin_impulse），用接触点切向相对速度按滚动无滑 `spin_a = +v_tan/r_a`、`spin_b = −v_tan/r_b` 松弛。）
- v0.94.0 入库 DLL SHA-256：`CCF91F0CD9B5D5A49976D2B3207AA4636AAB7C9DA2857C2DF22ADC972606EE86`（`CellRenderCache.rebuild()` 的批几何补一圈内膜环（半径 0.62r、alpha = 轮廓 ×0.45 钳在 0.08–0.5），与 GDScript 兜底路径 v0.50.0 起的做法同式 —— 此前「原生缓存开」与「关」两种情况下细胞外观不同。仅呈现，不进 state hash。）
- v0.90.0 入库 DLL SHA-256：`9039ED29B07E4C44BD105DD89EDFF5458CD478C9B9CB94CB61014745FED12F1C`（`CellMetabolism.compute_environment_batch()`：异养型（`CELL_TYPE_ZYGOTE` / `CELL_TYPE_PHAGOCYTE`）**不再从营养场取能**，`food_gain` 归零；`consume_cells` 只剩 `CELL_TYPE_NITROCYTE`。食物改由 `FoodIntake.gd` 从 `FoodStore` 颗粒取，质量与能量 1:1。）
- v0.89.0 入库 DLL SHA-256：`602E30AF5FC0A183C85EFFE2BDCDCFF6A99899C6C75CEC28EA065BDBE06ACBFC`（`CellRenderCache.rebuild()` 细胞体 alpha `0.30·vitality+0.10` → `0.80·vitality+0.12`，轮廓色 ×1.35 提亮 → ×0.58 压暗。仅呈现，不进 state hash；与 GDScript 回退逐位同式。）
- v0.88.0 入库 DLL SHA-256：`E7C35C01B89C0B9EA7ACBACE2DC5D29BABF9C33816CAE39394A633AB064E787F`（`CellMetabolism.compute_environment_batch()` 新增三种类型的代谢分支：`CELL_TYPE_PHAGOCYTE=6` 营养场摄取 ×1.8、`CELL_TYPE_DEVOROCYTE=7` 弱光合 ×0.4、`CELL_TYPE_FLAGELLOCYTE=3` 刻意无分支（不摄取，靠连接 transfer_rate 供能）。`consume_cells` 候选新增 PHAGOCYTE。）
- v0.83.1 入库 DLL SHA-256：`9D266F2F2DE7FD8BB58405B61E149728002D8C6E666CA35C306549DA42ECC1EA`（`CellMetabolism.select_lifecycle_candidates()` 新增可选参数 `org_reproduction`：阈值解析完成后单独乘该按个体乘数，下限 0.05。**不能折进 `org_mode_thresholds`** —— 那张表同时是 `compute_energy_radius_scales` 的参考能量 `E_ref`，改了会连带改半径。）
- v0.83.0 入库 DLL SHA-256：`6690553FDDF2BC59CCDA559FC054A620BBCAD07745F14B9E647ACAC0EFCBC302`（`CellMetabolism.compute_environment_batch()` 新增 4 个可选参数 `org_temperature / temp_optimum / temp_span / temperature_cost_scale`：按 org 的温度容忍度把「偏离 273 K 的附加代谢成本」折进 `movement_costs`。273 K 时 stress = 0，与旧行为逐位一致。）
- v0.81.0 入库 DLL SHA-256：`FF75828B55E4C2B9B2EBEA2354361F810E4791E82BB5BA2C4050A67C3452A94E`（`CellRenderCache.rebuild()` 的 `pos_x/pos_y` 改 `PackedFloat64Array`（v0.80.0 漏改，导致细胞完全不渲染）；`CellSpatial.step_verlet_and_links()` 的连接约束加非有限保护：`distance` / `correction` 非有限就跳过该对，a/b 两侧一起校验后才写回，角速度 `angular` 非有限清零。）
- v0.80.0 入库 DLL SHA-256：`DB4FE12ADAC57D9DF40F58EF1E44DB0FF68B4871A5857197BE98AB3EFF21A372`（位置/速度/角速度改 `PackedFloat64Array`：`build_neighbor_csr`、`collect_inputs_grid`、`resolve_collisions(_soft)`、`accumulate_contact_forces`、`step_verlet_and_links` 的 `pos_x/pos_y/prev_x/prev_y/vel_x/vel_y/spin` 参数，以及 `CellNeural.collect_signal_sources` 的 `pos_x/pos_y`；热循环指针改 `const double*`，写回去掉 `static_cast<float>`。接触力分母改 `max(s, 0.05·(r1+r2))` 并把 Heron 式钳进 `|r1−r2| ≤ s ≤ r1+r2`：`d50` 在相切 2r 处仍为 0，但不再按 1/s 发散。）
- v0.63.0 入库 DLL SHA-256：`E0D83326C2B7BF25985922DBDD42532D2A4F13484E519226657382D095DF107C`（`CellNeural.collect_signal_sources()` 的分泌索引 3→4（[3] 改为吞噬）；`CellMetabolism.compute_environment_batch()` 用已传入的 `intents` 调制 `feeding_factor`（拉满翻倍），不改签名。）
- v0.62.0 入库 DLL SHA-256：`6BA43AFB64FD987272CF0DD78410A2B3ACA264D7436E255BAD7535548DEC1FEA`（新增 `CellSpatial.accumulate_contact_forces()`：Cell Lab 式接触力，`d50` 纯代数、相切 2r 处归零；已连接对半径各缩 0.25r，使力在连接静息距归零。`step_verlet_and_links()` 新增 `impulse_x/y` 两个可选参数，空数组完全退回旧行为。力累加用 `std::vector<double>`、最后一次转 float32，与 GDScript 的 `PackedFloat64Array` 逐位对齐。）
- v0.61.0 入库 DLL SHA-256：`EFBC4A4E3F650E898D8A484926372E2366C762CE02B9F1F8D6084C3151267A92`（`CellSpatial.resolve_collisions_soft()` 对**已连接对**的目标距离改取「连接静息距」`r_a + r_b − 2·gap·min + 2·len·min`（等半径 1.5r），不再整体 `return` 跳过接触。新增两个参数 `link_gap_ratio` / `link_length_ratio`（默认 0.4 / 0.15），由 `OrganismManager` 从 `CellPhysics` 常量表传入，与连接弹簧同一套常量。未连接对不变。实测被压到静息距 70% 以下的连接 22.9%→2.2%。）
- v0.60.0 入库 DLL SHA-256：`8DA65BBAA43F0854CA417C1AD1CF7FD24EA8B04E6358223DEA195C1C03B20F1A`（`CellSpatial.collect_inputs_grid()` 新增两个**可选**参数 `field_baseline` / `field_scale`：场通道先做 `(raw − baseline)/max(scale, 1e-6)` 再 `clamp(-1,1)`，把营养浓度与开尔文温度归一化到网络的 −1..1 输入域。传空数组时完全退回旧行为，`CollectInputsGridParityProbe 41112/0` 依赖这一点。归一化在既有循环内完成，零额外遍历；double 中间值 → float32 写回，与原 `clampd` 路径同一舍入顺序。本版 state hash 变更来自场衰减与采样语义，不是这段算术。）
- v0.49.0 入库 DLL SHA-256：`C58878CECF49F76C7B66181ACE0738D1DE43C0B874EF18B8FCDEF9AB6ED54FD5`（`CellMetabolism.compute_environment_batch()` 新增 `consume_cells` 输出（升序、仅 ZYGOTE/NITROCYTE 且 `food_gain > 0`）；新增 `CellMetabolism.apply_environment_outcome()`，把逐细胞能量/能量流/健康更新与账本分组整段下沉 —— 裸指针 + 256 个定长桶单遍走完，`consume` 结果按升序稀疏覆盖写回，不需要第二次全细胞扫描。中间值仍走 `PackedFloat64Array` 保留 double，float32 舍入顺序不变。`metab_env` 3000 细胞 2512.7→1301.5 µs，state hash `114854044` 不变）。
- v0.48.0 入库 DLL SHA-256：`BABAD798A40BDB313A29D33B72315BD8DD00898B9FDFF9F68DF434A18FB04E59`（新增 `CellSpatial.sample_fields_nearest()`：整场镜像最近格查表，**全程 float32** 逐位复刻 `EnvironmentField.SAMPLE_SOURCE` 的索引推导；GDScript 的 `float` 是 double，`normalized.x * resolution` 会提升成 double 乘法，resolution 非 2 的幂时会与 shader 分叉，故必须用 float。真实窗口 A/B：两次按细胞 GPU 采样 → 一次整场回读 + 两次查表，tick1 p50 27426→20587 µs、tick3 47742→34671 µs；`FieldMirrorParityProbe` 10000 值 0 差异）。
- v0.47.0 入库 DLL SHA-256：`9219D0F0BDDB5E6DA2BF612071A613E178D3ECAFE733B02537230140FA4139B0`（新增 `CellSpatial.resolve_collisions_soft()`：Cell Lab 式单轮软弹力碰撞，单次网格遍历、不迭代、不物化 pairs、`cell_size <= 0` 时按存活细胞最大半径倍率自动推导。真实皿密度 1024 细胞 `phys_collision` 1795→109.5 µs，整 tick 墙钟 8801→6869 µs；native/GDScript 逐位一致，state hash 基线重建为 `114854044`）。旧 `resolve_collisions()` 保留用于 A/B 与回滚。
- v0.45.0 入库 DLL SHA-256：`BFCF32227328E74120F93D4E42CF8775D3D1E7A72AEA50AC7E5E1722FB4E00D7`（`CellSpatial.collect_inputs_grid()` 内层改为一次 `ptrw()`/`ptr()` 裸指针直读直写，消除 1025×8 次 `inputs.set()` 的 COW/边界检查；float32 舍入顺序与邻域遍历序不变，空间探针 collect_inputs 12000 值与双工程 state hash 逐位一致）。
- v0.44.0 入库 DLL SHA-256：`81142C2A7964D68F37F28AEFA101208C9370C2482D9392D89179283E5200738F`（`CellSpatial.resolve_collisions()` 内层 pair 循环改为一次 `ptrw()` 裸指针直读直写，消除逐次 `PackedFloat32Array::set/operator[]` 的 COW/边界检查；float32 舍入顺序不变，空间探针与双工程 state hash 逐位一致）。
- v0.40.0 入库 DLL SHA-256：`1770853EA1D5A880BE0471636F772F18B0DAA62A37EB4C0BDA573D19BE82E438`（`CellRenderCache.rebuild()` 顺带完成三角展开，新增 `batch_vertices` / `batch_colors` / `batch_indices` 输出，消除 GDScript 逐顶点 append 的 32 ms 回归；模拟路径二进制未变）。
- v0.36.0 入库 DLL SHA-256：`36DFEA19BEBB0FA72C5665A672E6EE1F15836C60506E11F609830EFA5AB53D19`（新增 `CellSpatial.collect_inputs_grid()` 融合邻域输入收集，消除每 tick CSR 物化；`CellNeural` / `CellRenderCache` 同 v0.35）。v0.35.0 为 `5F22B56BE53A72FF673FD7A0449283A7A508CDF0D821FD364E1D072ACEDD2082`（`CellRenderCache.rebuild()` 批渲染缓存原生化，`CellNeural.copy_outputs_to_intents()` / `collect_signal_sources()`；视图数据不进 state hash）。v0.34.0 为 `86449DB2A3A65E9AC73F7B8BA08D7D83FC9434ECBF2C9ACCBC3DD8953240A9BF`（transfer-rate / radius / lifecycle / Verlet+link 下沉），v0.33.0 为 `aba57d3102a93236f7457a068ab7e86c6e80e97b51bc49ffbaa8a5b641f02e8e`。每次发布新 DLL 时更新此值，便于回溯。
- 构建命令（在含 `godot-cpp/` 的构建工作区根目录）：

```powershell
scons target=template_debug platform=windows dev_build=no -j 4
```

`SConstruct` 内 `SConscript("godot-cpp/SConstruct", {"api_version": 4.7, "custom_api_file": "extension_api.json", ...})`，不要改成官方 tag 流程。`.gdextension` 只列 `windows.x86_64` 单平台；列全平台会让 headless 编辑器校验阶段崩溃（`0xC0000005`）。

## 逐位闸门（改任何 C++ 后必跑）

1. 原型工程（`gdext_work/template/project`）：`neural_parity_probe.gd`（12000 float32 全等）、`spatial_parity_probe.gd`（邻域索引 / collect_inputs / 碰撞修正全等）、新热点对应探针。
2. 两个发布工程：`tools/NativeParityProbe.gd`（40 密集合子 × 240 tick × 5 检查点 `get_state_hash()` 逐位一致）、`tools/SmokeTest.gd`（含全部脚本解析清单）。
3. 同会话 A/B 基准：`CELLARIUM_NATIVE=0/1` 两次跑 `tools/BenchTest.gd`，不跨会话比较数字。碰撞专项用 `tools/CollisionSoftProbe.gd`（合成等密度）与 `tools/CollisionRealProbe.gd`（真实皿密度完整 tick 链）。

## 确定性铁律

GDScript `float` 是 **double**，`PackedFloat32Array` 元素是 **float32**；C++ 一律 double 累加 / `std::tanh(double)`，写回转 float32 才逐位一致。需要把**中间值**交回 GDScript 继续运算时，用 `PackedFloat64Array` 保留 double，多一次 float32 舍入就会让 state hash 漂移。固定桶只替代 `unordered_map`，**不得加 Cell Lab 式 203 容量上限**（会截断邻居、改变邻居集合）。碰撞对遍历序：a 升序 → 9 格偏移 `(offset_y, offset_x)` → 格内插入序，`b > a` 且距离 `> 2×` 接触距离过滤。**v0.47 软弹力路径**：遍历序相同，但 `cell_size` 必须 ≥ 最大接触距离 `max(cell_radius*(scale_a+scale_b))`，否则跨 2 桶的相碰对会被 9 格邻域漏掉；`cell_size <= 0` 的自动推导公式必须与 GDScript 回退逐位同序（`2.0 * cell_radius * max_scale`，左结合）。
