extends Node
## 皿级环境预设的持有者。培养基参数在本节点的 @export 中声明（.tscn），
## tick 内只读；预设在启动阶段绑定一次，回放时由 get_snapshot() 写入快照。

const PRESET_SCRIPT: GDScript = preload("res://scripts/core/data/EnvironmentPreset.gd")
const CONTEXT_SCRIPT: GDScript = preload("res://scripts/core/data/DevelopmentContext.gd")
const FIELD_SCRIPT: GDScript = preload("res://scripts/system/EnvironmentField.gd")
const FOOD_STORE_SCRIPT: GDScript = preload("res://scripts/core/data/FoodStore.gd")
const FIELD_RESOLUTION: int = 32
const FIELD_CHANNEL_COUNT: int = 5

## v0.13.0：环境设置快照键。只做版本化追加，不改 schema_version。
const ENVIRONMENT_SETTING_KEYS: Array[String] = [
	"nutrient_density", "temperature", "oxygen_fraction", "max_dev_depth",
	"light_intensity", "light_source_mode", "light_range", "light_angle_deg", "light_falloff",
	"food_spawn_amount", "food_spawn_interval", "food_smell_rate",
	"food_source_interval", "food_layer", "food_coated_ratio",
	"food_source_count", "food_source_rate", "food_source_radius", "food_source_ring",
]

@export_range(0.0, 4.0, 0.01) var nutrient_density: float = 1.0
@export_range(0, 64, 1) var max_dev_depth: int = 8
@export var temperature: float = 273.0
@export_range(0.0, 1.0, 0.01) var oxygen_fraction: float = 0.0
## 光照强度写入场通道 3；DECAY[3]=0，能持续供光合类型使用。
@export_range(0.0, 2.0, 0.01) var light_intensity: float = 0.6
## v0.13.0 Macro 风格空间光照：0=全皿均匀，1=边缘点光，2=中心点光。
## v0.86.0：1（边缘定向）→ 2（中心点光）。
## 边缘点光的光源在 0.95R 处，皿心到光源恒为 228，光照 = 0.6·(1−228/reach)^3.8。
## 要让皿心亮于 break-even 0.15 必须 reach > 595（即 range > 1.24），
## 而那样受光区又几乎覆盖整皿 —— 「光斑小」与「中心有光」在边缘光下不可兼得。
## 中心点光让亮区居中、边界可见，正好把「位置 = 选择压力」画出来。
@export_range(0, 2, 1) var light_source_mode: int = 2
## v0.86.0：1.25 → 0.70。reach = range×皿半径×2（600 → 336），
## break-even 0.15 对应的受光半径从 183 收到 103，受光面积 48,246 → 17,490（约 1/2.8）。
## 承载量主要由**受光面积**决定（不是容量上限）：原来受光区几乎覆盖整皿，
## 所以种群照样能涨到上千；收缩光斑后只有光源一侧一小块能长期存活。
@export_range(0.2, 2.0, 0.01) var light_range: float = 0.70
@export_range(0.0, 360.0, 1.0) var light_angle_deg: float = 0.0
## v0.82.0：0.55 → 0.70。指数 = 1 + falloff×4，从 3.2 提到 3.8 —— 光照在空间上掉得更快，
## 阴影区细胞净增益转负、会饿死，光合类型才真正争夺光照。
@export_range(0.0, 1.0, 0.01) var light_falloff: float = 0.70
## Macro 食物池在本项目映射为五通道营养场源项；不使用全局 RNG。
@export_range(0.0, 4.0, 0.001) var food_spawn_amount: float = 0.8
## v0.90.0：食物改成**离散颗粒**（Cell Lab 的 Food[] 方法）后，不再每 tick 投放。
## 每隔这么多 tick 投放一个质量为 `food_spawn_amount` 的颗粒。
## 6 tick 一个 = 每秒 10 个 × 0.8 质量 ≈ 8 质量/秒，够 ~160 个异养细胞吃。
@export_range(1, 600, 1) var food_spawn_interval: int = 6
## 颗粒每 tick 往营养场散发的气味量。营养场现在**只供趋化**，不再供能。
@export_range(0.0, 0.2, 0.0005) var food_smell_rate: float = 0.004
## 固定食物中心的投放间隔（tick）。
@export_range(1, 600, 1) var food_source_interval: int = 30
@export_range(0.0, 1.0, 0.01) var food_layer: float = 0.5
## 静态证据字段：Macro 有涂层比例，本项目暂不进物理，仅随快照保存。
@export_range(0.0, 1.0, 0.01) var food_coated_ratio: float = 0.0
## v0.60：稳定的食物产生中心。随机团块（food_spawn_amount）制造「偶遇」，
## 固定中心制造「可学习的长期策略」——细胞能演化出朝中心游，而不是追随机点。
## 位置完全由 count / ring 决定，不用 RNG，确定性；进存档快照。
@export_range(0, 16, 1) var food_source_count: int = 6
@export_range(0.0, 2.0, 0.001) var food_source_rate: float = 0.05
@export_range(1.0, 128.0, 1.0) var food_source_radius: float = 24.0
@export_range(0.0, 0.95, 0.01) var food_source_ring: float = 0.6
@export var dish_center: Vector2 = Vector2(250, 250)
@export var dish_radius: float = 240.0

var preset: Resource = null
var dev_context: RefCounted = null
var field: RefCounted = FIELD_SCRIPT.new() as RefCounted
var field_diagnostics: Dictionary = {}
## v0.14.0：只读派生的食物实体池（Cell Lab 定长池方法），能量真相仍是五通道场。
var food_store: RefCounted = FOOD_STORE_SCRIPT.new() as RefCounted
## 阶段10：每 tick 一次批量采样，行为/代谢复用同一批结果，不再逐细胞触发小回读。
var _sample_positions: Array[Vector2] = []
var _sample_cell_indices: Array[int] = []
var _sample_index_by_cell: Dictionary = {}
## v0.47.0：索引字典惰性构建标记。每次采样开始时置脏，只有兼容接口真的用到才重建。
var _sample_index_stale: bool = true
var _field_samples: Array[PackedFloat32Array] = []
var _field_samples_flat: PackedFloat32Array = PackedFloat32Array()
## v0.60：两组采样时缓存的「前方 − 脚下」营养梯度（每细胞一个，已归一化到 -1..1）。
var _sample_gradient_flat: PackedFloat32Array = PackedFloat32Array()
## v0.66.0：信号通道（4）的同款双点差分，进行为输入槽 9。
var _sample_signal_gradient_flat: PackedFloat32Array = PackedFloat32Array()
## v0.42 诊断：批量采样准备分段累计耗时，只观测；不进 state hash / 存档。
var diag_sample_calls: int = 0
var diag_duplicate_usec: int = 0
var diag_index_map_usec: int = 0
var diag_field_sample_usec: int = 0

func _ready() -> void:
	bind_preset()

func bind_preset() -> void:
	preset = PRESET_SCRIPT.new() as Resource
	preset.set("nutrient_density", nutrient_density)
	preset.set("temperature", temperature)
	preset.set("oxygen_fraction", oxygen_fraction)
	dev_context = CONTEXT_SCRIPT.new() as RefCounted
	var snap: Variant = preset.call("to_snapshot")
	var summary: Dictionary = Dictionary(snap)
	dev_context.call("setup", summary, max_dev_depth)
	var defaults: PackedFloat32Array = PackedFloat32Array([nutrient_density, float(summary.get("temperature", 273.0)), float(summary.get("oxygen_fraction", 0.0)), light_intensity, 0.0])
	field.call("configure", FIELD_RESOLUTION, dish_center, dish_radius, defaults)
	apply_light_settings()
	field_diagnostics = field.call("get_backend_diagnostics")

## 兼容 v0.12.1 的调用点：现在实际写入 Macro 风格空间光照快照。
func apply_light_intensity() -> bool:
	return apply_light_settings()

## Macro 的 Environment.q() 是空间场采样；本项目把通道 3 做成可配置静态分布：
## 0=全皿均匀（v0.12.1 行为），1=边缘定向点光，2=中心点光。
func apply_light_settings() -> bool:
	if field == null:
		return false
	var grid_resolution: int = int(field.get("resolution"))
	var center_value: Vector2 = field.get("center")
	var radius_value: float = float(field.get("radius"))
	var values: PackedFloat32Array = PackedFloat32Array()
	values.resize(grid_resolution * grid_resolution)
	var angle: float = deg_to_rad(light_angle_deg)
	var direction: Vector2 = Vector2(cos(angle), sin(angle))
	var source: Vector2 = center_value
	if light_source_mode == 1:
		source = center_value + direction * radius_value * 0.95
	var reach: float = maxf(0.001, light_range * radius_value * 2.0)
	var exponent: float = 1.0 + clampf(light_falloff, 0.0, 1.0) * 4.0
	for row in range(grid_resolution):
		for column in range(grid_resolution):
			var index: int = row * grid_resolution + column
			if light_source_mode == 0:
				values[index] = light_intensity
				continue
			var local: Vector2 = Vector2(
				(float(column) + 0.5) / float(grid_resolution) * 2.0 - 1.0,
				(float(row) + 0.5) / float(grid_resolution) * 2.0 - 1.0
			)
			var world: Vector2 = center_value + local * radius_value
			var attenuation: float = clampf(1.0 - world.distance_to(source) / reach, 0.0, 1.0)
			values[index] = light_intensity * pow(attenuation, exponent)
	return bool(field.call("set_channel_values", FIELD_SCRIPT.CHANNEL_LIGHT, values))

## UI 改动环境预设后调用：重算 preset/dev_context 快照并刷新三张非光照通道。
func apply_environment_preset() -> bool:
	if preset == null:
		bind_preset()
	if preset == null:
		return false
	preset.set("nutrient_density", nutrient_density)
	preset.set("temperature", temperature)
	preset.set("oxygen_fraction", oxygen_fraction)
	# v0.95.0：皿尺寸/圆心变了必须**重配场网格** —— 场的世界映射（radius/center）是
	# `configure()` 时定下的，只改 `dish_radius` 不会动它。表现就是「新建培养皿改了半径，
	# 光斑大小却几乎没变」：光照值按新半径算出来，却仍铺在旧半径的网格上。
	var field_radius: float = float(field.get("radius"))
	var field_center: Vector2 = field.get("center") as Vector2
	if not is_equal_approx(field_radius, dish_radius) or field_center != dish_center:
		var configure_defaults: PackedFloat32Array = PackedFloat32Array([
			nutrient_density, temperature, oxygen_fraction, light_intensity, 0.0])
		field.call("configure", int(field.get("resolution")), dish_center, dish_radius, configure_defaults)
	var snap: Variant = preset.call("to_snapshot")
	var summary: Dictionary = Dictionary(snap)
	dev_context.call("setup", summary, max_dev_depth)
	var grid_resolution: int = int(field.get("resolution"))
	var count: int = grid_resolution * grid_resolution
	var nutrient_values: PackedFloat32Array = PackedFloat32Array()
	var temperature_values: PackedFloat32Array = PackedFloat32Array()
	var oxygen_values: PackedFloat32Array = PackedFloat32Array()
	nutrient_values.resize(count)
	temperature_values.resize(count)
	oxygen_values.resize(count)
	for index in range(count):
		nutrient_values[index] = nutrient_density
		temperature_values[index] = temperature
		oxygen_values[index] = oxygen_fraction
	var ok: bool = true
	ok = ok and bool(field.call("set_channel_values", FIELD_SCRIPT.CHANNEL_NUTRIENT, nutrient_values))
	ok = ok and bool(field.call("set_channel_values", FIELD_SCRIPT.CHANNEL_TEMPERATURE, temperature_values))
	ok = ok and bool(field.call("set_channel_values", FIELD_SCRIPT.CHANNEL_OXYGEN, oxygen_values))
	ok = ok and apply_light_settings()
	field_diagnostics = field.call("get_backend_diagnostics")
	return ok

## Macro 的 Food[] 定长池在本项目映射为营养场源项：每 tick 一个确定型团块。
## tick_index + 常量盐决定位置，不使用全局 RNG；外部干预不进确定性 hash。
func apply_nutrient_sources(tick_index: int) -> bool:
	if food_spawn_amount <= 0.0 or field == null:
		return false
	var angle_seed: float = _hash_unit(tick_index, 0x51f2a1c3, 0x9e3779b9)
	var radius_seed: float = _hash_unit(tick_index, 0x7f4a7c15, 0x85ebca6b)
	var radial_bias: float = lerpf(0.55, 1.8, clampf(food_layer, 0.0, 1.0))
	var radial: float = pow(sqrt(radius_seed), radial_bias) * 0.94
	var source_position: Vector2 = dish_center + Vector2(cos(angle_seed * TAU), sin(angle_seed * TAU)) * dish_radius * radial
	# v0.90.0：颗粒才是能量真相。按间隔投放，不再每 tick 倒一堆。
	var coating: float = clampf(food_coated_ratio * 0.5 + _hash_unit(tick_index, 0x3c6ef372, 0x2468ace0) * food_coated_ratio, 0.0, 1.0)
	if food_spawn_interval > 0 and tick_index % food_spawn_interval == 0:
		food_store.call("spawn", source_position, maxf(0.02, food_spawn_amount), coating)
	# 气味：每 tick 由**所有存活颗粒**散发一点，供趋化输入。细胞不再从这里取能，
	# 所以这条通道只影响「找不找得到食物」，不影响「吃了多少」。
	if food_smell_rate > 0.0:
		var active: int = int(food_store.call("active_count"))
		for food_index in range(active):
			var food_position: Vector2 = food_store.call("get_position", food_index) as Vector2
			var smell_grid: Vector2i = field.call("get_grid_position", food_position) as Vector2i
			field.call("add_source", FIELD_SCRIPT.CHANNEL_NUTRIENT,
				smell_grid.x, smell_grid.y, food_smell_rate)
	return true

## v0.60：固定食物中心。count 个中心沿半径为 ring·dish_radius 的圆均匀分布，
## 每 tick 向 radius 范围内按 1/(1+d²) 注入 food_source_rate（权重已归一化，总量恒定）。
## 与随机团块互补：随机团块给「偶遇」，固定中心给「可学习的稳定目标」。
func apply_food_sources(tick_index: int = 0) -> bool:
	if food_source_count <= 0 or food_source_rate <= 0.0 or field == null:
		return false
	var resolution: int = int(field.get("resolution"))
	if resolution <= 0:
		return false
	var cell_size: float = 2.0 * dish_radius / float(resolution)
	var grid_radius: int = maxi(0, int(ceil(food_source_radius / maxf(cell_size, 1e-6))))
	var offsets: Array[Vector2i] = []
	var weights: Array[float] = []
	var total_weight: float = 0.0
	for dy in range(-grid_radius, grid_radius + 1):
		for dx in range(-grid_radius, grid_radius + 1):
			var distance_sq: int = dx * dx + dy * dy
			if distance_sq > grid_radius * grid_radius:
				continue
			var weight: float = 1.0 / float(1 + distance_sq)
			offsets.append(Vector2i(dx, dy))
			weights.append(weight)
			total_weight += weight
	if total_weight <= 0.0:
		return false
	# v0.90.0：固定中心同样改成投放**颗粒**（原来是往营养场灌）。
	if food_source_interval > 0 and tick_index % food_source_interval != 0:
		return true
	for source_index in range(food_source_count):
		var angle: float = TAU * float(source_index) / float(food_source_count)
		var position: Vector2 = dish_center + Vector2(cos(angle), sin(angle)) * dish_radius * food_source_ring
		food_store.call("spawn", position, maxf(0.02, food_source_rate * 8.0), 0.0)
	return true

func get_food_store() -> RefCounted:
	return food_store

## 食物实体质量衰减：纯视图池推进，不参与模拟 hash。
func advance_food_entities(dt: float) -> int:
	if food_store == null:
		return 0
	return int(food_store.call("advance", dt))

func _hash_unit(a: int, b: int, c: int) -> float:
	var hash_value: int = 0x811c9dc5
	for value in [a, b, c, 0x9e3779b9]:
		hash_value = int((hash_value ^ (value & 0xffffffff)) * 0x01000193) & 0xffffffff
	return float(hash_value) / 4294967296.0

func get_environment_settings() -> Dictionary:
	var result: Dictionary = {}
	for key in ENVIRONMENT_SETTING_KEYS:
		result[key] = get(key)
	return result

func apply_environment_settings(settings: Dictionary) -> bool:
	if settings == null:
		return false
	for key in ENVIRONMENT_SETTING_KEYS:
		if not settings.has(key):
			continue
		if key == "light_source_mode":
			light_source_mode = clampi(int(settings[key]), 0, 2)
		elif key == "max_dev_depth":
			max_dev_depth = clampi(int(settings[key]), 0, 64)
		else:
			set(key, settings[key])
	return apply_environment_preset()

func advance_field_tick(source_additions: Array[PackedFloat32Array] = []) -> bool:
	return bool(field.call("diffuse_tick", source_additions))

func begin_field_sampling(positions: Array[Vector2]) -> void:
	_sample_positions = positions.duplicate()
	_sample_cell_indices.clear()
	_sample_index_by_cell.clear()
	_sample_index_stale = true
	_field_samples = field.call("sample_cells", positions)
	_field_samples_flat = PackedFloat32Array()

## v0.30.0：按 cell_index 建一次索引，消除 sample_fields() 的 O(n) 线性查找。
## cell_indices 与 positions 一一对应（由 OrganismManager 按活细胞升序生成）。
## v0.47.0：索引字典改为惰性构建。真实窗口实测建表 100.8µs/次、每 tick 两次即 200µs，
## 但热路径只消费扁平数组 + get_field_sample_index_array()（v0.45 起已不再读该字典），
## 唯一消费者是兼容接口 sample_fields_for_cell()。改为首次调用时才建，语义不变。
func begin_field_sampling_indexed(positions: Array[Vector2], cell_indices: Array[int]) -> void:
	# v0.42：分段计时仅用于定位 dispatch 内部热点，不改变任何采样数值与顺序。
	var t0: int = Time.get_ticks_usec()
	_sample_positions = positions.duplicate()
	_sample_cell_indices = cell_indices.duplicate()
	var t1: int = Time.get_ticks_usec()
	_sample_index_by_cell.clear()
	_sample_index_stale = true
	var t2: int = Time.get_ticks_usec()
	_field_samples_flat = field.call("sample_cells_flat", positions)
	var t3: int = Time.get_ticks_usec()
	diag_sample_calls += 1
	diag_duplicate_usec += t1 - t0
	diag_index_map_usec += t2 - t1
	diag_field_sample_usec += t3 - t2
	# v0.60：两组位置（前 N 脚下 + 后 N 前方）时，缓存「前方 − 脚下」的营养梯度。
	_sample_gradient_flat = PackedFloat32Array()
	_sample_signal_gradient_flat = PackedFloat32Array()
	var cell_count: int = _sample_cell_indices.size()
	if cell_count > 0 and _field_samples_flat.size() == cell_count * FIELD_CHANNEL_COUNT * 2:
		_sample_gradient_flat.resize(cell_count)
		_sample_signal_gradient_flat.resize(cell_count)
		var inv_nutrient: float = 1.0 / maxf(BEHAVIOR_INPUT_SCALE[0], 1e-6)
		var inv_signal: float = 1.0 / maxf(BEHAVIOR_INPUT_SCALE[4], 1e-6)
		for i in range(cell_count):
			var ahead_nutrient: float = _field_samples_flat[(cell_count + i) * FIELD_CHANNEL_COUNT]
			var here_nutrient: float = _field_samples_flat[i * FIELD_CHANNEL_COUNT]
			_sample_gradient_flat[i] = clampf((ahead_nutrient - here_nutrient) * inv_nutrient, -1.0, 1.0)
			var ahead_signal: float = _field_samples_flat[(cell_count + i) * FIELD_CHANNEL_COUNT + 4]
			var here_signal: float = _field_samples_flat[i * FIELD_CHANNEL_COUNT + 4]
			_sample_signal_gradient_flat[i] = clampf((ahead_signal - here_signal) * inv_signal, -1.0, 1.0)

func sample_fields(position: Vector2) -> PackedFloat32Array:
	var index: int = _sample_positions.find(position)
	if index >= 0 and index < _field_samples.size():
		return _field_samples[index]
	return field.call("sample", position)

## 兼容接口：按 cell_index 取 5 通道副本；热路径请优先用扁平数组 + 索引。
func sample_fields_for_cell(cell_index: int) -> PackedFloat32Array:
	var result: PackedFloat32Array = PackedFloat32Array()
	result.resize(FIELD_CHANNEL_COUNT)
	if _sample_index_stale:
		_rebuild_sample_index_by_cell()
	var sample_index: int = int(_sample_index_by_cell.get(cell_index, -1))
	if sample_index < 0:
		return result
	var offset: int = sample_index * FIELD_CHANNEL_COUNT
	for channel_index in range(FIELD_CHANNEL_COUNT):
		if offset + channel_index < _field_samples_flat.size():
			result[channel_index] = _field_samples_flat[offset + channel_index]
	return result

## v0.47.0：惰性建表（唯一消费者是 sample_fields_for_cell）。内容与逐 tick 重建完全一致。
func _rebuild_sample_index_by_cell() -> void:
	_sample_index_by_cell.clear()
	for sample_index in range(_sample_cell_indices.size()):
		_sample_index_by_cell[_sample_cell_indices[sample_index]] = sample_index
	_sample_index_stale = false

func get_field_samples_flat() -> PackedFloat32Array:
	# v0.60：两组采样时，扁平缓冲是 2N×5（前 N 脚下、后 N 前方）。
	# 代谢与既有消费者只认前 N×5，这里切出前半段，保持原语义不变。
	var cell_count: int = _sample_cell_indices.size()
	var single_size: int = cell_count * FIELD_CHANNEL_COUNT
	if cell_count > 0 and _field_samples_flat.size() == single_size * 2:
		return _field_samples_flat.slice(0, single_size)
	return _field_samples_flat

## v0.60：营养梯度（前方 − 脚下，已按 BEHAVIOR_INPUT_SCALE[0] 归一化）。
## 长度 = 活细胞数；两组采样未启用时为空数组。
func get_field_gradient_flat() -> PackedFloat32Array:
	return _sample_gradient_flat

## v0.66.0：信号通道的梯度（前方 − 脚下，已归一化）。
func get_signal_gradient_flat() -> PackedFloat32Array:
	return _sample_signal_gradient_flat

func get_field_sample_index_array(cell_count: int) -> PackedInt32Array:
	# v0.45：_sample_index_by_cell 就是 _sample_cell_indices 的逆映射（sample_index → cell_index），
	# 且每个活细胞索引唯一。直接按活细胞索引写回，省掉 cell_count 次字典 get，逐位等价。
	var indices: PackedInt32Array = PackedInt32Array()
	indices.resize(cell_count)
	indices.fill(-1)
	for sample_index in range(_sample_cell_indices.size()):
		indices[_sample_cell_indices[sample_index]] = sample_index
	return indices

## v0.60：行为输入的场归一化参数。
## 场值是物理量（营养浓度 0~1、温度 273 K），`collect_inputs_grid` 直接 clamp(-1,1) 的结果是
## 温度整片钳成 1.0、营养钳成常数 —— 实测 8 个输入里有 5 个恒为常数，行为网络等于瞎的。
## baseline 取**当前场网格均值**（自适应衰减与细胞消耗），scale 是「满格所需偏离量」：
## 营养 5% 浓度差、温度 10 K、氧 10%、光照 0.30、信号 0.20 即视为满格。
const BEHAVIOR_INPUT_SCALE: Array[float] = [0.05, 10.0, 0.10, 0.30, 0.20]

## 诊断开关：CELLARIUM_FIELD_NORM=0 时退回旧行为（baseline=0、scale=1），用于同会话 A/B。
func _field_norm_disabled() -> bool:
	return OS.get_environment("CELLARIUM_FIELD_NORM") == "0"

func get_behavior_field_baseline() -> PackedFloat32Array:
	var result: PackedFloat32Array = PackedFloat32Array()
	result.resize(FIELD_CHANNEL_COUNT)
	if _field_norm_disabled():
		return result
	if field == null:
		return result
	var channels: Array = field.get("channels") as Array
	if channels.size() != FIELD_CHANNEL_COUNT:
		return result
	var mask: PackedByteArray = field.get("dish_mask") as PackedByteArray
	for channel in range(FIELD_CHANNEL_COUNT):
		var values: PackedFloat32Array = channels[channel] as PackedFloat32Array
		var use_mask: bool = mask.size() == values.size()
		var total: float = 0.0
		var tally: int = 0
		for i in range(values.size()):
			if use_mask and mask[i] == 0:
				continue
			total += values[i]
			tally += 1
		result[channel] = total / float(maxi(tally, 1))
	return result

func get_behavior_field_scale() -> PackedFloat32Array:
	if _field_norm_disabled():
		var ones: PackedFloat32Array = PackedFloat32Array()
		ones.resize(FIELD_CHANNEL_COUNT)
		ones.fill(1.0)
		return ones
	return PackedFloat32Array(BEHAVIOR_INPUT_SCALE)

func get_field_diagnostics() -> Dictionary:
	field_diagnostics = field.call("get_backend_diagnostics")
	return field_diagnostics.duplicate()

func consume_nutrient(position: Vector2, requested: float) -> float:
	return float(field.call("consume", 0, position, requested))

func consume_signal(position: Vector2, requested: float) -> float:
	return float(field.call("consume", 4, position, requested))

func add_nutrient_source(position: Vector2, amount: float) -> bool:
	if amount <= 0.0:
		return false
	var grid: Vector2i = field.call("get_grid_position", position)
	return bool(field.call("add_source", 0, grid.x, grid.y, amount))

func add_signal_source(position: Vector2, amount: float) -> bool:
	## 生物分泌/兼容路径：写入通道 4（化学信号）。
	return add_channel_source(position, 4, amount)

## 信号注射工具：按选定场通道注入 source。通道 0=营养 1=温度 2=氧气 3=光照 4=信号。
func add_channel_source(position: Vector2, channel_index: int, amount: float) -> bool:
	if amount <= 0.0 or channel_index < 0 or channel_index >= FIELD_SCRIPT.CHANNEL_COUNT:
		return false
	var grid: Vector2i = field.call("get_grid_position", position)
	return bool(field.call("add_source", channel_index, grid.x, grid.y, amount))

## v0.46：批量写入化学信号源（通道 4）。逻辑逐位复制 add_channel_source + get_grid_position
## + add_source 的调用链，只把 N 次动态 call 合成 1 次；单源的 float32 运算与写入顺序不变。
func add_signal_sources_batch(cell_indices: PackedInt32Array, pos_x: PackedFloat64Array,
		pos_y: PackedFloat64Array, amounts: PackedFloat64Array) -> int:
	return int(field.call("add_signal_sources_batch", cell_indices, pos_x, pos_y, amounts))

## 地形编辑（阶段5）：世界坐标 → 格坐标 → 固体 mask 笔刷。
func paint_terrain(position: Vector2, radius_cells: int, solid: bool) -> int:
	var grid: Vector2i = field.call("get_grid_position", position)
	return int(field.call("paint_terrain", grid.x, grid.y, radius_cells, solid))

func set_temperature_at(position: Vector2, value: float) -> bool:
	var grid: Vector2i = field.call("get_grid_position", position)
	return bool(field.call("set_value", 1, grid.x, grid.y, value))

func get_terrain_solid_count() -> int:
	return int(field.call("get_terrain_solid_count"))

func get_basal_autonomy() -> float:
	if preset == null:
		return 0.0
	return float(preset.call("get_basal_autonomy"))

func get_snapshot() -> Dictionary:
	if preset == null:
		return {}
	var snap: Variant = preset.call("to_snapshot")
	return Dictionary(snap)
