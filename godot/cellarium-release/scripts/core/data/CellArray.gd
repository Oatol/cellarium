extends RefCounted
## 所有运行时细胞状态使用并行 packed arrays；只允许 SimWorld/TickCore 单写。
## 连接端点使用全局 cell index，删除/压缩由后续主线程阶段处理。

const MAX_LINKS_PER_CELL: int = 20
## v0.66.0：输入 8 → 10，权重 = 10×4 + 4×6 = 64。
const NEURAL_WEIGHT_COUNT: int = 64
const BEHAVIOR_OUTPUT_COUNT: int = 6
## v0.18.0：全局容量保护；与 §8.1 的 8000 细胞目标一致，与个体上限无关。
const DEFAULT_MAX_CELL_CAPACITY: int = 8000

var max_cell_capacity: int = DEFAULT_MAX_CELL_CAPACITY
## v0.55.0：死亡槽位复用栈（后进先出）。`size()` 只增不减（`remove_cell` 只把
## `cell_alive` 置 0），若按 `size()` 判容量，累计出生达到上限后槽位永久耗尽 ——
## 这就是「细胞累计到 8000 左右后再也不分裂」的根因。Cell Lab 的 `CellWorld`
## 用尾槽换删，语义等价于「容量 = 存活数上限」，因此这里维护空闲栈。
var free_slots: PackedInt32Array = PackedInt32Array()

var cell_pos_x: PackedFloat64Array = PackedFloat64Array()
var cell_pos_y: PackedFloat64Array = PackedFloat64Array()
var cell_prev_x: PackedFloat64Array = PackedFloat64Array()
var cell_prev_y: PackedFloat64Array = PackedFloat64Array()
var cell_energy: PackedFloat32Array = PackedFloat32Array()
var cell_alive: PackedByteArray = PackedByteArray()
var cell_type: PackedByteArray = PackedByteArray()
var cell_org_id: PackedInt32Array = PackedInt32Array()
var cell_link_count: PackedByteArray = PackedByteArray()
var link_cell_a: PackedInt32Array = PackedInt32Array()
var link_cell_b: PackedInt32Array = PackedInt32Array()
var link_rest_length: PackedFloat32Array = PackedFloat32Array()
var expression_weights: PackedFloat32Array = PackedFloat32Array()
var neural_weights: PackedFloat32Array = PackedFloat32Array()
var behavior_intents: PackedFloat32Array = PackedFloat32Array()
## v0.19.0：半径-能量低通。baseline 是基因表型倍率，energy_scale 是能量派生倍率；
## cell_radius_scale 保持为「有效倍率」= baseline × energy_scale，所有既有读取点不变。
var cell_radius_baseline: PackedFloat32Array = PackedFloat32Array()
var cell_energy_scale: PackedFloat32Array = PackedFloat32Array()
## v0.16.0：逐细胞表型数组。默认 1.0（半径倍率/刚度倍率）与 -1（颜色未覆写），
## 保证 flags 清零的旧基因组与旧存档行为逐位不变。
var cell_radius_scale: PackedFloat32Array = PackedFloat32Array()
var cell_stiffness: PackedFloat32Array = PackedFloat32Array()
var cell_color_r: PackedFloat32Array = PackedFloat32Array()
var cell_color_g: PackedFloat32Array = PackedFloat32Array()
var cell_color_b: PackedFloat32Array = PackedFloat32Array()
## v0.17.0：逐细胞所属模式槽与该模式已分裂层数。默认 0，旧细胞/旧存档行为不变。
var cell_mode: PackedByteArray = PackedByteArray()
var cell_mode_depth: PackedByteArray = PackedByteArray()
## v0.18.0：逐细胞剩余谱系分裂次数，-1 无限，旧细胞默认 -1。
var cell_telomere: PackedInt32Array = PackedInt32Array()
## v0.20.0：逐细胞上次分裂的 sim_tick。-2=从未分裂且未过资格宽限，-1=已过宽限但未分裂，
## >=0=上次分裂 tick。取代旧「按个体」串行闸门，让每个细胞独立 cooldown → 链按 1/2/4/8 倍增。
## 属于确定性状态，进 hash/存档。
var cell_division_tick: PackedInt32Array = PackedInt32Array()
## v0.29.0：细胞朝向（世界弧度），来自 Cell Lab `Cell.k`；用于分裂旧连接重分配、
## FLAGELLOCYTE 后向连接校验，以及 v0.55.0 起的连接端点方向。进 hash/存档。
var cell_orientation: PackedFloat32Array = PackedFloat32Array()
## v0.64.0：物理角速度（rad/tick）。与 `cell_orientation` 分开存：
## 朝向是「当前角度」（行为转向 + 物理旋转都写它），spin 是「角速度」。
## 只有 `cell_link_count == 0` 的细胞积分 spin —— 已连接细胞的朝向由连接端点几何约束，
## 再叠一个独立旋转没有物理意义（用户 2026-11-30 决策）。
var cell_spin: PackedFloat64Array = PackedFloat64Array()
## v0.64.0：显式平动速度（世界单位 / tick）。旧架构把速度隐式存在 `pos − prev` 里，
## 但行为步每 tick 先把 `prev = pos`，于是接触冲量下一 tick 就被清零 —— 没有惯性、
## `damping` 失效、挤压传不到邻居。改为显式速度后：行为步只改速度，物理步积分位置。
var cell_vel_x: PackedFloat64Array = PackedFloat64Array()
var cell_vel_y: PackedFloat64Array = PackedFloat64Array()
## v0.55.0：连接改存**两侧各自局部角**（Cell Lab `AdhesinLink.c/.d`）：
##   `link_local_a = 建连方向(a→b) − 细胞 a 的朝向`
##   `link_local_b = 建连方向(b→a) − 细胞 b 的朝向`
## 端点位置 = 中心 + (r − gap·min + offset) 沿 `朝向 + 局部角`，因此细胞一转，
## 端点跟着转 → 连接对朝向产生约束。旧实现只存一个世界角且求解器不读它，
## 连接退化成纯距离弹簧（「屈曲成团」的结构性根因）。
var link_local_a: PackedFloat32Array = PackedFloat32Array()
var link_local_b: PackedFloat32Array = PackedFloat32Array()
## v0.52.1：连接的静止长度偏移（世界单位）。Cell Lab 的静止目标不是常量 ——
## 端点位于「中心 + (r − 0.4·min(r_a,r_b)) 沿连接方向」，两端点重合时中心距 = r_a + r_b − 0.8·min，
## 因此静止长度必须每 tick 由当前半径派生（`CellPhysics.derive_link_rest_lengths`）。
## `link_rest_length` 降级为派生缓存；真正持久的是本数组（创建时的额外分离量）。
var link_offset: PackedFloat32Array = PackedFloat32Array()

func append_cell(org_id: int, position: Vector2, energy: float, type_id: int = 0) -> int:
	if org_id < 0 or type_id < 0 or type_id > 255 or energy < 0.0:
		return -1
	# v0.55.0：优先复用死亡槽位（Cell Lab 尾槽换删）。复用必须把该槽的**每个**逐细胞
	# 字段写回默认值，否则新细胞会继承上一个死者的模式槽/端粒/神经权重。
	if free_slots.size() > 0:
		var reused: int = int(free_slots[free_slots.size() - 1])
		free_slots.resize(free_slots.size() - 1)
		if reused >= 0 and reused < size() and cell_alive[reused] == 0:
			_reset_cell_slot(reused, org_id, position, energy, type_id)
			return reused
	if size() >= maxi(1, max_cell_capacity):
		return -1
	var index: int = size()
	cell_pos_x.append(position.x)
	cell_pos_y.append(position.y)
	cell_prev_x.append(position.x)
	cell_prev_y.append(position.y)
	cell_energy.append(energy)
	cell_alive.append(1)
	cell_type.append(type_id)
	cell_org_id.append(org_id)
	cell_link_count.append(0)
	for i in range(8):
		expression_weights.append(0.0)
	for i in range(NEURAL_WEIGHT_COUNT):
		neural_weights.append(0.0)
	for i in range(BEHAVIOR_OUTPUT_COUNT):
		behavior_intents.append(0.0)
	cell_radius_scale.append(1.0)
	cell_radius_baseline.append(1.0)
	cell_energy_scale.append(1.0)
	cell_stiffness.append(1.0)
	cell_color_r.append(-1.0)
	cell_color_g.append(-1.0)
	cell_color_b.append(-1.0)
	cell_mode.append(0)
	cell_mode_depth.append(0)
	cell_telomere.append(-1)
	cell_division_tick.append(-2)
	cell_orientation.append(0.0)
	cell_spin.append(0.0)
	cell_vel_x.append(0.0)
	cell_vel_y.append(0.0)
	return index

## v0.55.0：把死亡槽位重置为一个全新的细胞。字段集合必须与 `append_cell` 的追加分支
## 逐一对应；新增逐细胞数组时两处都要改（漏一处就会继承死者状态）。
func _reset_cell_slot(index: int, org_id: int, position: Vector2, energy: float, type_id: int) -> void:
	cell_pos_x[index] = position.x
	cell_pos_y[index] = position.y
	cell_prev_x[index] = position.x
	cell_prev_y[index] = position.y
	cell_energy[index] = energy
	cell_alive[index] = 1
	cell_type[index] = type_id
	cell_org_id[index] = org_id
	cell_link_count[index] = 0
	var expression_base: int = index * 8
	for i in range(8):
		expression_weights[expression_base + i] = 0.0
	var neural_base: int = index * NEURAL_WEIGHT_COUNT
	for i in range(NEURAL_WEIGHT_COUNT):
		neural_weights[neural_base + i] = 0.0
	var output_base: int = index * BEHAVIOR_OUTPUT_COUNT
	for i in range(BEHAVIOR_OUTPUT_COUNT):
		behavior_intents[output_base + i] = 0.0
	cell_radius_scale[index] = 1.0
	cell_radius_baseline[index] = 1.0
	cell_energy_scale[index] = 1.0
	cell_stiffness[index] = 1.0
	cell_color_r[index] = -1.0
	cell_color_g[index] = -1.0
	cell_color_b[index] = -1.0
	cell_mode[index] = 0
	cell_mode_depth[index] = 0
	cell_telomere[index] = -1
	cell_division_tick[index] = -2
	cell_orientation[index] = 0.0
	cell_spin[index] = 0.0
	cell_vel_x[index] = 0.0
	cell_vel_y[index] = 0.0

## v0.55.0：还有没有可用槽位（复用栈非空，或数组尚未长到容量）。
func has_free_slot() -> bool:
	return free_slots.size() > 0 or size() < maxi(1, max_cell_capacity)

func size() -> int:
	return cell_org_id.size()

## v0.51.0：`size()` 是数组长度（含已死亡槽位，只增不减）。UI 上的「cells」必须用存活数，
## 否则死亡细胞会一直累加。死亡槽位由 `remove_cell()` 标记 `cell_alive = 0`。
func alive_count() -> int:
	var total: int = 0
	for index in range(cell_alive.size()):
		if cell_alive[index] != 0:
			total += 1
	return total

func divide_cell(index: int, angle: float, separation: float = 1.0) -> int:
	if index < 0 or index >= size() or separation <= 0.0:
		return -1
	if int(cell_link_count[index]) >= MAX_LINKS_PER_CELL:
		return -1
	# v0.55.0：容量判据改成「还有没有可用槽位」—— 复用栈非空时 `size()` 已顶到上限也能分裂。
	if not has_free_slot():
		return -1
	var org_id: int = cell_org_id[index]
	var child_energy: float = cell_energy[index] * 0.5
	var child_position: Vector2 = get_position(index) + Vector2.RIGHT.rotated(angle) * separation
	var child_type: int = int(cell_type[index])
	cell_energy[index] -= child_energy
	var child_index: int = append_cell(org_id, child_position, child_energy, child_type)
	if child_index < 0:
		return -1
	var neural_start: int = index * NEURAL_WEIGHT_COUNT
	for weight_index in range(NEURAL_WEIGHT_COUNT):
		neural_weights[child_index * NEURAL_WEIGHT_COUNT + weight_index] = neural_weights[neural_start + weight_index]
	var behavior_start: int = index * BEHAVIOR_OUTPUT_COUNT
	for output_index in range(BEHAVIOR_OUTPUT_COUNT):
		behavior_intents[child_index * BEHAVIOR_OUTPUT_COUNT + output_index] = behavior_intents[behavior_start + output_index]
	var expression_start: int = index * 8
	for trait_index in range(8):
		expression_weights[child_index * 8 + trait_index] = expression_weights[expression_start + trait_index]
	cell_radius_scale[child_index] = cell_radius_scale[index]
	cell_radius_baseline[child_index] = cell_radius_baseline[index]
	cell_energy_scale[child_index] = cell_energy_scale[index]
	cell_stiffness[child_index] = cell_stiffness[index]
	cell_color_r[child_index] = cell_color_r[index]
	cell_color_g[child_index] = cell_color_g[index]
	cell_color_b[child_index] = cell_color_b[index]
	cell_mode[child_index] = cell_mode[index]
	cell_mode_depth[child_index] = cell_mode_depth[index]
	cell_telomere[child_index] = cell_telomere[index]
	cell_division_tick[child_index] = cell_division_tick[index]
	cell_orientation[child_index] = cell_orientation[index]
	# v0.64.0：子代继承母细胞的角速度（分裂不改变转动状态）。
	cell_spin[child_index] = cell_spin[index]
	# v0.64.0：子代继承母细胞的平动速度（分裂不改变动量）。
	cell_vel_x[child_index] = cell_vel_x[index]
	cell_vel_y[child_index] = cell_vel_y[index]
	return child_index

func get_position(index: int) -> Vector2:
	if index < 0 or index >= size():
		return Vector2.ZERO
	return Vector2(cell_pos_x[index], cell_pos_y[index])

## v0.16.0：写入逐细胞表型（基因模式由 Genome 派生；旧模式保持默认值）。
## v0.19.0：写入基因基线，有效倍率 = 基线 × 当前能量因子；旧档能量因子缺省 1.0，逐位等价。
func set_cell_phenotype(index: int, radius_scale: float, stiffness: float, color: Color) -> bool:
	if index < 0 or index >= size():
		return false
	cell_radius_baseline[index] = clampf(radius_scale, 0.5, 2.0)
	var energy_factor: float = 1.0
	if index < cell_energy_scale.size():
		energy_factor = cell_energy_scale[index]
	cell_radius_scale[index] = clampf(cell_radius_baseline[index] * energy_factor, 0.05, 2.0)
	cell_stiffness[index] = clampf(stiffness, 0.25, 2.0)
	cell_color_r[index] = color.r
	cell_color_g[index] = color.g
	cell_color_b[index] = color.b
	return true

## v0.19.0：写入能量派生半径因子（0.5–1.0），同步刷新物理/渲染共用的有效倍率。
func set_energy_radius_scale(index: int, factor: float) -> bool:
	if index < 0 or index >= size():
		return false
	if index >= cell_energy_scale.size():
		return false
	cell_energy_scale[index] = clampf(factor, 0.1, 1.0)
	var baseline: float = 1.0
	if index < cell_radius_baseline.size():
		baseline = cell_radius_baseline[index]
	cell_radius_scale[index] = clampf(baseline * cell_energy_scale[index], 0.05, 2.0)
	return true

func get_energy_radius_scale(index: int) -> float:
	if index < 0 or index >= cell_energy_scale.size():
		return 1.0
	return cell_energy_scale[index]

func get_radius_scale(index: int) -> float:
	if index < 0 or index >= cell_radius_scale.size():
		return 1.0
	return cell_radius_scale[index]

func get_stiffness(index: int) -> float:
	if index < 0 or index >= cell_stiffness.size():
		return 1.0
	return cell_stiffness[index]

func get_color(index: int) -> Color:
	if index < 0 or index >= cell_color_r.size():
		return Color(-1.0, -1.0, -1.0, 1.0)
	return Color(cell_color_r[index], cell_color_g[index], cell_color_b[index], 1.0)

## v0.17.0：模式槽写入/读取；越界返回安全默认值，不改变其他 SoA 数组。
func set_cell_mode(index: int, mode_index: int, depth: int) -> bool:
	if index < 0 or index >= size():
		return false
	cell_mode[index] = clampi(mode_index, 0, 255)
	cell_mode_depth[index] = clampi(depth, 0, 255)
	return true

func get_mode(index: int) -> int:
	if index < 0 or index >= cell_mode.size():
		return 0
	return int(cell_mode[index])

func get_mode_depth(index: int) -> int:
	if index < 0 or index >= cell_mode_depth.size():
		return 0
	return int(cell_mode_depth[index])

## v0.18.0：端粒读写与递减。-1 为无限；有限值每次消耗 1，最低 0。
func set_cell_telomere(index: int, value: int) -> bool:
	if index < 0 or index >= size():
		return false
	cell_telomere[index] = clampi(value, -1, 80)
	return true

func get_telomere(index: int) -> int:
	if index < 0 or index >= cell_telomere.size():
		return -1
	return int(cell_telomere[index])

func decrement_telomere(index: int) -> int:
	if index < 0 or index >= cell_telomere.size():
		return -1
	var remaining: int = int(cell_telomere[index])
	if remaining < 0:
		return -1
	remaining = maxi(0, remaining - 1)
	cell_telomere[index] = remaining
	return remaining

## v0.20.0：逐细胞分裂 tick 读写。-2=未过资格宽限，-1=已过宽限，>=0=上次分裂 tick。
func get_division_tick(index: int) -> int:
	if index < 0 or index >= cell_division_tick.size():
		return -2
	return int(cell_division_tick[index])

func set_division_tick(index: int, tick_value: int) -> bool:
	if index < 0 or index >= cell_division_tick.size():
		return false
	cell_division_tick[index] = tick_value
	return true

func set_position(index: int, position: Vector2) -> bool:
	if index < 0 or index >= size():
		return false
	cell_prev_x[index] = cell_pos_x[index]
	cell_prev_y[index] = cell_pos_y[index]
	cell_pos_x[index] = position.x
	cell_pos_y[index] = position.y
	return true

## v0.50.0：零速度瞬移。Verlet 用 `pos - prev` 当速度，`set_position` 会把瞬移量
## 当成速度注入（分裂时母子各偏 0.1r，等于每 tick 凭空获得 0.1r 的速度）。
## Cell Lab `CellWorld.e(double)` 分裂时的速度增量系数明确是 0.0（零力），
## 所以分裂重定位必须同时把 prev 写成新位置。
func set_position_instant(index: int, position: Vector2) -> bool:
	if index < 0 or index >= size():
		return false
	cell_prev_x[index] = position.x
	cell_prev_y[index] = position.y
	cell_pos_x[index] = position.x
	cell_pos_y[index] = position.y
	return true

func get_orientation(index: int) -> float:
	if index < 0 or index >= cell_orientation.size():
		return 0.0
	return float(cell_orientation[index])

func set_orientation(index: int, angle: float) -> bool:
	if index < 0 or index >= size():
		return false
	cell_orientation[index] = fposmod(angle, TAU)
	return true

func total_energy_for_org(org_id: int) -> float:
	var total: float = 0.0
	for i in range(size()):
		if cell_org_id[i] == org_id and cell_alive[i] != 0:
			total += cell_energy[i]
	return total

func remove_cell(index: int) -> float:
	if index < 0 or index >= size() or cell_alive[index] == 0:
		return -1.0
	var released_energy: float = cell_energy[index]
	for link_index in range(link_cell_a.size() - 1, -1, -1):
		if link_cell_a[link_index] == index or link_cell_b[link_index] == index:
			var other: int = link_cell_b[link_index] if link_cell_a[link_index] == index else link_cell_a[link_index]
			cell_link_count[other] -= 1
			cell_link_count[index] -= 1
			link_cell_a.remove_at(link_index)
			link_cell_b.remove_at(link_index)
			link_rest_length.remove_at(link_index)
			if link_index < link_offset.size():
				link_offset.remove_at(link_index)
			if link_index < link_local_a.size():
				link_local_a.remove_at(link_index)
			if link_index < link_local_b.size():
				link_local_b.remove_at(link_index)
	cell_alive[index] = 0
	cell_energy[index] = 0.0
	# v0.55.0：把槽位交回空闲栈，后续 `append_cell` 复用（容量语义 = 存活数上限）。
	free_slots.append(index)
	return released_energy

## v0.55.0：连接改存两侧局部角。`offset` 是 Cell Lab `AdhesinLink.l`（在「半径内缩」之上
## 再拉长的量，缺省 0 = 两端点重合）；`angle_world` 是建连方向（a→b），缺省按位置推导。
## 两侧局部角在这里一次性算好，之后细胞的朝向变化会自动带动端点。
func link_cells(a: int, b: int, offset: float = 0.0, angle_world: float = NAN) -> bool:
	if a < 0 or b < 0 or a >= size() or b >= size() or a == b or offset < 0.0:
		return false
	if cell_org_id[a] != cell_org_id[b] or int(cell_link_count[a]) >= MAX_LINKS_PER_CELL or int(cell_link_count[b]) >= MAX_LINKS_PER_CELL:
		return false
	if has_link(a, b):
		return false
	var direction: float = angle_world
	if is_nan(direction):
		var delta: Vector2 = get_position(b) - get_position(a)
		direction = atan2(delta.y, delta.x) if delta.length_squared() > 0.0 else 0.0
	link_cell_a.append(a)
	link_cell_b.append(b)
	link_rest_length.append(0.0)   # 派生缓存，derive_link_rest_lengths 之后填
	link_offset.append(offset)
	link_local_a.append(_wrap_angle(direction - get_orientation(a)))
	link_local_b.append(_wrap_angle(direction + PI - get_orientation(b)))
	cell_link_count[a] += 1
	cell_link_count[b] += 1
	return true

## 局部角统一归一到 (−π, π]，避免存档/哈希随累积旋转漂移。
static func _wrap_angle(value: float) -> float:
	return wrapf(value, -PI, PI)

func has_link(a: int, b: int) -> bool:
	for link_index in range(link_cell_a.size()):
		if (link_cell_a[link_index] == a and link_cell_b[link_index] == b) or (link_cell_a[link_index] == b and link_cell_b[link_index] == a):
			return true
	return false

## v0.55.0：连接在某一端看到的世界方向 = 该端朝向 + 该端局部角（Cell Lab `Link.c + Cell.k`）。
func get_link_angle(link_index: int) -> float:
	if link_index < 0 or link_index >= link_cell_a.size() or link_index >= link_local_a.size():
		return 0.0
	return _wrap_angle(get_orientation(link_cell_a[link_index]) + float(link_local_a[link_index]))

func set_link_endpoint(link_index: int, new_a: int, new_b: int, angle_world: float) -> bool:
	if link_index < 0 or link_index >= link_cell_a.size() or new_a < 0 or new_b < 0 \
		or new_a >= size() or new_b >= size() or new_a == new_b:
		return false
	var old_a: int = link_cell_a[link_index]
	var old_b: int = link_cell_b[link_index]
	if new_a == old_a and new_b == old_b:
		pass
	elif new_a == old_b and new_b == old_a:
		link_cell_a[link_index] = new_a
		link_cell_b[link_index] = new_b
	else:
		if old_a >= 0 and old_a < size(): cell_link_count[old_a] -= 1
		if old_b >= 0 and old_b < size(): cell_link_count[old_b] -= 1
		cell_link_count[new_a] += 1
		cell_link_count[new_b] += 1
		link_cell_a[link_index] = new_a
		link_cell_b[link_index] = new_b
	# 端点换了，两侧局部角必须按新端点的新朝向重算（Cell Lab 在建连时一次性写 c/d）。
	if link_index < link_local_a.size():
		link_local_a[link_index] = _wrap_angle(angle_world - get_orientation(new_a))
	if link_index < link_local_b.size():
		link_local_b[link_index] = _wrap_angle(angle_world + PI - get_orientation(new_b))
	return true

func remove_link(link_index: int) -> bool:
	if link_index < 0 or link_index >= link_cell_a.size():
		return false
	var a: int = link_cell_a[link_index]
	var b: int = link_cell_b[link_index]
	if a >= 0 and a < size(): cell_link_count[a] -= 1
	if b >= 0 and b < size(): cell_link_count[b] -= 1
	link_cell_a.remove_at(link_index)
	link_cell_b.remove_at(link_index)
	if link_index < link_rest_length.size():
		link_rest_length.remove_at(link_index)
	if link_index < link_offset.size():
		link_offset.remove_at(link_index)
	if link_index < link_local_a.size():
		link_local_a.remove_at(link_index)
	if link_index < link_local_b.size():
		link_local_b.remove_at(link_index)
	return true

func is_symmetric_link(cell_index: int) -> bool:
	if cell_index < 0 or cell_index >= size():
		return false
	var counted: int = 0
	for link_index in range(link_cell_a.size()):
		if link_cell_a[link_index] == cell_index:
			if link_cell_b[link_index] < 0 or link_cell_b[link_index] >= size():
				return false
			counted += 1
		elif link_cell_b[link_index] == cell_index:
			if link_cell_a[link_index] < 0 or link_cell_a[link_index] >= size():
				return false
			counted += 1
	return counted == int(cell_link_count[cell_index])
