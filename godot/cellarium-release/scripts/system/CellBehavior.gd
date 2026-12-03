extends RefCounted
## Deterministic per-cell 8 -> 4 -> 6 behavior network and movement intent.

## v0.63.0：能量比输入的参考能量。原来除以 1.0，而实际细胞能量只有 0.015–0.05，
## 归一化后恒在 0.035 附近（std 0.007），8 个输入里又少一个有区分度的。
## 取分裂阈值典型值 0.05：饱食（0.05）满格、饥饿（0.01）为 0.2。
const ENERGY_INPUT_REFERENCE: float = 0.05
## v0.64.0：速度向目标值松弛的响应系数（每 tick 靠拢比例）。
## 0.15 → 约 7 tick 达到 63%，有惯性但不会迟钝。
## 旧架构是「每 tick 直接把位置推 movement」，没有速度概念，所以转向瞬移、接触冲量被清零。
const ACCEL_RESPONSE: float = 0.15
## v0.66.0：8 → 10（槽 8 营养梯度、槽 9 信号梯度；槽 1 恢复温度）。
const INPUT_COUNT: int = 10
const HIDDEN_COUNT: int = 4
const OUTPUT_COUNT: int = 6
const WEIGHT_COUNT: int = INPUT_COUNT * HIDDEN_COUNT + HIDDEN_COUNT * OUTPUT_COUNT
## v0.51.0：输出[1]（转向）从「绝对世界朝向」改为「角速度」，积分进 `cell_orientation`，
## 推力沿朝向施加 —— 对齐 Cell Lab `cell.k += cell.l * d` 与 `cell.g += cos(cell.k) * fA`。
## 满舵 0.6 rad/s：全速 12 u/s 时转弯半径 20 u，链状群体只会缓慢弯曲，不会各自游成团。
const TURN_RATE: float = 0.6

## v0.88.0：类型带来的机动性差异（Cell Lab flagellocyte / Alien Muscle）。
## 鞭毛细胞没有产能，靠连接传输供能 —— 它的回报是推得更快、转得更灵。
const CELL_TYPE_FLAGELLOCYTE: int = 3
const FLAGELLOCYTE_SPEED_MULT: float = 1.5
const FLAGELLOCYTE_TURN_MULT: float = 1.2
## v0.51.0：同一群体的推进意图取均值（2 float/细胞：前进、转向）。
## 根因证据（SplitBandProbe）：同一条 9 细胞链，`neural_weights` 清零时 span_x=112.0 span_y=0.0
## （正好 8×2r 的完美直线），开神经就折成 32.8×19.4 的手风琴。原因是本项目连接是**刚性杆**，
## 逐细胞推进速度不同 → 快的顶慢的 → 链条受压屈曲；Cell Lab 的质-弹簧求解器让同群体以合力前进。
## 这里用「同个体平均推进」近似同一效果：有归属的细胞用本个体均值，孤立细胞用自身值。
##
## `intents` 必须显式传入**本 tick 刚算出的** 6 维输出（count*6），不能从 `behavior_intents` 读：
## 原生路径先 `copy_outputs_to_intents` 再应用，纯 GDScript 路径在 `apply_outputs_flat` 内部才写，
## 读 `behavior_intents` 会让两条路径相差一个 tick（NativeParityProbe m1_photo 抓到 5 处分叉）。
static func build_organism_thrust(cells: RefCounted, organism_count: int, intents: PackedFloat32Array) -> PackedFloat32Array:
	var thrust: PackedFloat32Array = PackedFloat32Array()
	if cells == null or organism_count <= 0:
		return thrust
	var alive: PackedByteArray = cells.get("cell_alive")
	var org_ids: PackedInt32Array = cells.get("cell_org_id")
	var count: int = mini(alive.size(), int(intents.size() / OUTPUT_COUNT))
	if count <= 0:
		return thrust
	var sum_fwd: PackedFloat32Array = PackedFloat32Array()
	var sum_steer: PackedFloat32Array = PackedFloat32Array()
	var tally: PackedInt32Array = PackedInt32Array()
	sum_fwd.resize(organism_count)
	sum_steer.resize(organism_count)
	tally.resize(organism_count)
	var use_org: bool = org_ids.size() >= count
	for cell_index in range(count):
		if alive[cell_index] == 0 or not use_org:
			continue
		var org: int = int(org_ids[cell_index])
		if org < 0 or org >= organism_count:
			continue
		var start: int = cell_index * OUTPUT_COUNT
		sum_fwd[org] += intents[start]
		sum_steer[org] += intents[start + 1]
		tally[org] += 1
	thrust.resize(count * 2)
	for cell_index in range(count):
		var start: int = cell_index * OUTPUT_COUNT
		var org: int = int(org_ids[cell_index]) if use_org else -1
		if org < 0 or org >= organism_count or tally[org] <= 0:
			thrust[cell_index * 2] = intents[start]
			thrust[cell_index * 2 + 1] = intents[start + 1]
			continue
		var inv: float = 1.0 / float(tally[org])
		thrust[cell_index * 2] = sum_fwd[org] * inv
		thrust[cell_index * 2 + 1] = sum_steer[org] * inv
	return thrust
## v0.30.0：静态分区并行阈值。每个任务只写 outputs/pos 的不重叠切片，单写者语义不变。
const PARALLEL_MIN_CELLS: int = 256
const PARALLEL_MAX_TASKS: int = 16

static func initialize_weights(cells: RefCounted, cell_index: int, genome_hash: int,
		template: PackedFloat32Array = PackedFloat32Array()) -> bool:
	if cell_index < 0 or cell_index >= int(cells.call("size")):
		return false
	var weights: PackedFloat32Array = cells.get("neural_weights")
	var start: int = cell_index * WEIGHT_COUNT
	# v0.67.0：基因组带权重模板时直接用（玩家设计的策略），否则按 hash 随机播种。
	if template.size() == WEIGHT_COUNT:
		for weight_index in range(WEIGHT_COUNT):
			weights[start + weight_index] = template[weight_index]
		cells.set("neural_weights", weights)
		return true
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = _derive_seed(genome_hash, cell_index)
	for weight_index in range(WEIGHT_COUNT):
		weights[start + weight_index] = rng.randf_range(-0.25, 0.25)
	cells.set("neural_weights", weights)
	return true

static func evaluate(
	inputs: PackedFloat32Array,
	weights: PackedFloat32Array,
	offset: int = 0
) -> PackedFloat32Array:
	var outputs: PackedFloat32Array = PackedFloat32Array()
	outputs.resize(OUTPUT_COUNT)
	var hidden: PackedFloat32Array = PackedFloat32Array()
	hidden.resize(HIDDEN_COUNT)
	evaluate_into(inputs, weights, offset, hidden, outputs, 0)
	return outputs

## 零分配热路径版本：输入/隐层/输出全部复用调用方数组，输出写到 output_offset。
static func evaluate_into(
	inputs: PackedFloat32Array,
	weights: PackedFloat32Array,
	offset: int,
	hidden: PackedFloat32Array,
	outputs: PackedFloat32Array,
	output_offset: int
) -> void:
	if outputs.size() < output_offset + OUTPUT_COUNT:
		return
	for output_index in range(OUTPUT_COUNT):
		outputs[output_offset + output_index] = 0.0
	if inputs.size() != INPUT_COUNT or offset < 0 or offset + WEIGHT_COUNT > weights.size():
		return
	if hidden.size() < HIDDEN_COUNT:
		return
	var cursor: int = offset
	for hidden_index in range(HIDDEN_COUNT):
		var total: float = 0.0
		for input_index in range(INPUT_COUNT):
			total += inputs[input_index] * weights[cursor]
			cursor += 1
		hidden[hidden_index] = tanh(total)
	for output_index in range(OUTPUT_COUNT):
		var total: float = 0.0
		for hidden_index in range(HIDDEN_COUNT):
			total += hidden[hidden_index] * weights[cursor]
			cursor += 1
		outputs[output_offset + output_index] = tanh(total)

static func collect_inputs(cells: RefCounted, cell_index: int, environment: Dictionary) -> PackedFloat32Array:
	var inputs: PackedFloat32Array = PackedFloat32Array()
	inputs.resize(INPUT_COUNT)
	collect_inputs_into(cells, cell_index, environment, inputs)
	return inputs

## 零分配热路径版本：inputs 由调用方复用；neighbors 支持 Array 或旧 Dictionary。
static func collect_inputs_into(
	cells: RefCounted,
	cell_index: int,
	environment: Dictionary,
	inputs: PackedFloat32Array
) -> void:
	if inputs.size() < INPUT_COUNT:
		return
	for i in range(INPUT_COUNT):
		inputs[i] = 0.0
	if cells == null or cell_index < 0 or cell_index >= int(cells.call("size")):
		return
	var energies: PackedFloat32Array = cells.get("cell_energy")
	var alive: PackedByteArray = cells.get("cell_alive")
	var types: PackedByteArray = cells.get("cell_type")
	var fields_by_cell: Array = environment.get("fields_by_cell", [])
	var legacy_values: Variant = environment.get("fields", [])
	var fields_flat: PackedFloat32Array = environment.get("fields_flat", PackedFloat32Array())
	var sample_indices: PackedInt32Array = environment.get("field_sample_indices", PackedInt32Array())
	# v0.60：与 native collect_inputs_grid 同一套归一化。缺参数时保持旧行为（baseline=0、scale=1），
	# 两条路径必须给同样的值，否则 NativeParityProbe 会分叉。
	var field_baseline: PackedFloat32Array = environment.get("field_baseline", PackedFloat32Array())
	var field_scale: PackedFloat32Array = environment.get("field_scale", PackedFloat32Array())
	var use_norm: bool = field_baseline.size() >= 5 and field_scale.size() >= 5
	var use_flat: bool = fields_flat.size() > 0 and sample_indices.size() > cell_index
	var sample_index: int = int(sample_indices[cell_index]) if use_flat else -1
	var legacy_field_values: Variant = fields_by_cell[cell_index] if cell_index < fields_by_cell.size() else legacy_values
	for channel in range(5):
		if use_flat and sample_index >= 0:
			var flat_offset: int = sample_index * 5 + channel
			if flat_offset < fields_flat.size():
				var field_value: float = float(fields_flat[flat_offset])
				if use_norm:
					field_value = (field_value - float(field_baseline[channel])) \
						/ maxf(float(field_scale[channel]), 1e-6)
				inputs[channel] = clampf(field_value, -1.0, 1.0)
		elif not use_flat and channel < legacy_field_values.size():
			inputs[channel] = clampf(float(legacy_field_values[channel]), -1.0, 1.0)
	# v0.66.0：梯度占独立槽 8（营养）与 9（信号），槽 1 恢复温度。
	var field_gradient: PackedFloat32Array = environment.get("field_gradient", PackedFloat32Array())
	if cell_index < field_gradient.size():
		inputs[8] = clampf(float(field_gradient[cell_index]), -1.0, 1.0)
	var signal_gradient: PackedFloat32Array = environment.get("signal_gradient", PackedFloat32Array())
	if cell_index < signal_gradient.size():
		inputs[9] = clampf(float(signal_gradient[cell_index]), -1.0, 1.0)
	var same_count: int = 0
	var other_count: int = 0
	var neighbor_offsets: PackedInt32Array = environment.get("neighbor_offsets", PackedInt32Array())
	var neighbor_values: PackedInt32Array = environment.get("neighbor_values", PackedInt32Array())
	var use_csr: bool = neighbor_offsets.size() > cell_index + 1
	var neighbors_value: Variant = environment.get("neighbors", [])
	var neighbors: Array = []
	if not use_csr:
		if neighbors_value is Dictionary:
			neighbors = neighbors_value.get(cell_index, [])
		elif neighbors_value is Array and cell_index < neighbors_value.size():
			neighbors = neighbors_value[cell_index]
	var neighbor_start: int = int(neighbor_offsets[cell_index]) if use_csr else 0
	var neighbor_end: int = int(neighbor_offsets[cell_index + 1]) if use_csr else 0
	for neighbor_cursor in range(neighbor_start, neighbor_end):
		var neighbor: int = int(neighbor_values[neighbor_cursor])
		if neighbor < 0 or neighbor >= alive.size() or neighbor == cell_index or alive[neighbor] == 0:
			continue
		if types[neighbor] == types[cell_index]:
			same_count += 1
		else:
			other_count += 1
	for neighbor_value in neighbors:
		var neighbor_index: int = int(neighbor_value)
		if neighbor_index < 0 or neighbor_index >= alive.size() or neighbor_index == cell_index or alive[neighbor_index] == 0:
			continue
		if types[neighbor_index] == types[cell_index]:
			same_count += 1
		else:
			other_count += 1
	inputs[5] = minf(float(same_count) / 8.0, 1.0)
	inputs[6] = minf(float(other_count) / 8.0, 1.0)
	var energy_max: float = maxf(float(environment.get("energy_max", 1.0)), 0.000001)
	inputs[7] = clampf(energies[cell_index] / energy_max, 0.0, 1.0)

static func compute_outputs(cells: RefCounted, environment: Dictionary) -> Array[PackedFloat32Array]:
	var outputs: Array[PackedFloat32Array] = []
	var count: int = int(cells.call("size"))
	outputs.resize(count)
	var alive: PackedByteArray = cells.get("cell_alive")
	var weights: PackedFloat32Array = cells.get("neural_weights")
	for cell_index in range(count):
		if alive[cell_index] == 0:
			outputs[cell_index] = PackedFloat32Array()
			continue
		var inputs: PackedFloat32Array = collect_inputs(cells, cell_index, environment)
		outputs[cell_index] = evaluate(inputs, weights, cell_index * WEIGHT_COUNT)
	return outputs

## 零分配批量推理：输出为 count*OUTPUT_COUNT 的扁平数组，顺序与 cell_index 对齐。
static func compute_outputs_flat_range(cells: RefCounted, environment: Dictionary,
		outputs: PackedFloat32Array, first: int, last: int) -> void:
	var inputs: PackedFloat32Array = PackedFloat32Array()
	inputs.resize(INPUT_COUNT)
	var hidden: PackedFloat32Array = PackedFloat32Array()
	hidden.resize(HIDDEN_COUNT)
	var alive: PackedByteArray = cells.get("cell_alive")
	var weights: PackedFloat32Array = cells.get("neural_weights")
	for cell_index in range(first, last):
		var output_offset: int = cell_index * OUTPUT_COUNT
		if alive[cell_index] == 0:
			for output_index in range(OUTPUT_COUNT):
				outputs[output_offset + output_index] = 0.0
			continue
		collect_inputs_into(cells, cell_index, environment, inputs)
		evaluate_into(inputs, weights, cell_index * WEIGHT_COUNT, hidden, outputs, output_offset)

static func compute_outputs_flat(
	cells: RefCounted,
	environment: Dictionary,
	outputs: PackedFloat32Array
) -> bool:
	var count: int = int(cells.call("size"))
	if cells == null or outputs.size() < count * OUTPUT_COUNT:
		return false
	if count < PARALLEL_MIN_CELLS:
		compute_outputs_flat_range(cells, environment, outputs, 0, count)
		return true
	var task_count: int = mini(PARALLEL_MAX_TASKS, maxi(1, OS.get_processor_count()))
	task_count = mini(task_count, count)
	var task_ids: PackedInt32Array = PackedInt32Array()
	for task_index in range(task_count):
		var first: int = int(float(count * task_index) / float(task_count))
		var last: int = int(float(count * (task_index + 1)) / float(task_count))
		task_ids.append(WorkerThreadPool.add_task(
			compute_outputs_flat_range.bind(cells, environment, outputs, first, last),
			false, "cellarium neural %d" % task_index
		))
	for task_id in task_ids:
		WorkerThreadPool.wait_for_task_completion(task_id)
	return true

static func apply_outputs_flat_range(cells: RefCounted, outputs: PackedFloat32Array,
		dt: float, max_speed: float, first: int, last: int,
		thrust: PackedFloat32Array = PackedFloat32Array(),
		org_speed: PackedFloat32Array = PackedFloat32Array(),
		org_neural: PackedFloat32Array = PackedFloat32Array()) -> void:
	var alive: PackedByteArray = cells.get("cell_alive")
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var prev_x: PackedFloat64Array = cells.get("cell_prev_x")
	var prev_y: PackedFloat64Array = cells.get("cell_prev_y")
	var intents: PackedFloat32Array = cells.get("behavior_intents")
	var orientations: PackedFloat32Array = cells.get("cell_orientation")
	var vel_x: PackedFloat64Array = cells.get("cell_vel_x")
	var types: PackedByteArray = cells.get("cell_type")
	var vel_y: PackedFloat64Array = cells.get("cell_vel_y")
	# v0.83.0 / E1：与 apply_cached_intents 同一套 traits 乘数，两条路径必须同式。
	var org_ids: PackedInt32Array = cells.get("cell_org_id")
	var use_org_ids: bool = org_ids.size() >= last
	var use_speed: bool = org_speed.size() > 0
	var use_neural: bool = org_neural.size() > 0
	var use_thrust: bool = thrust.size() >= last * 2
	for cell_index in range(first, last):
		if alive[cell_index] == 0:
			continue
		var start: int = cell_index * OUTPUT_COUNT
		for output_index in range(OUTPUT_COUNT):
			intents[start + output_index] = outputs[start + output_index]
		var forward: float = thrust[cell_index * 2] if use_thrust else outputs[start]
		var steer: float = thrust[cell_index * 2 + 1] if use_thrust else outputs[start + 1]
		var speed_mult: float = 1.0
		var neural_mult: float = 1.0
		if use_org_ids:
			var org: int = int(org_ids[cell_index])
			if use_speed and org >= 0 and org < org_speed.size():
				speed_mult = float(org_speed[org])
			if use_neural and org >= 0 and org < org_neural.size():
				neural_mult = float(org_neural[org])
		var type_turn: float = FLAGELLOCYTE_TURN_MULT if (cell_index < types.size() and int(types[cell_index]) == CELL_TYPE_FLAGELLOCYTE) else 1.0
		var orientation: float = fposmod(float(orientations[cell_index]) + steer * TURN_RATE * neural_mult * type_turn * dt, TAU)
		orientations[cell_index] = orientation
		# v0.63.0：输出[5]（静止）抑制位移。只 clamp 到 0..1 —— 负值视为「不静止」，
		# 与 Cell Lab 的「负信号 = 反向」不同，静止没有反向语义。
		var rest: float = clampf(outputs[start + 5], 0.0, 1.0)
		var cell_type_id: int = int(types[cell_index]) if cell_index < types.size() else -1
		var type_speed: float = FLAGELLOCYTE_SPEED_MULT if cell_type_id == CELL_TYPE_FLAGELLOCYTE else 1.0
		var speed: float = forward * max_speed * speed_mult * type_speed * dt * (1.0 - rest)
		var target: Vector2 = Vector2.RIGHT.rotated(orientation) * speed
		# v0.64.0：只改速度，位置由物理步积分（`pos += vel`）。旧写法直接改 pos
		# 并把 prev 设成 pos，导致速度每 tick 被清零。
		var accel: float = clampf(ACCEL_RESPONSE * neural_mult, 0.0, 1.0)
		vel_x[cell_index] = float(vel_x[cell_index]) + (target.x - float(vel_x[cell_index])) * accel
		vel_y[cell_index] = float(vel_y[cell_index]) + (target.y - float(vel_y[cell_index])) * accel

## 与 apply_outputs 等价，但输入是扁平输出数组，避免每个细胞一个临时 PackedFloat32Array。
static func apply_outputs_flat(
	cells: RefCounted,
	outputs: PackedFloat32Array,
	dt: float,
	max_speed: float = 12.0,
	thrust: PackedFloat32Array = PackedFloat32Array(),
	org_speed: PackedFloat32Array = PackedFloat32Array(),
	org_neural: PackedFloat32Array = PackedFloat32Array()
) -> bool:
	if cells == null or dt < 0.0 or max_speed < 0.0:
		return false
	var count: int = int(cells.call("size"))
	if outputs.size() < count * OUTPUT_COUNT:
		return false
	if count < PARALLEL_MIN_CELLS:
		apply_outputs_flat_range(cells, outputs, dt, max_speed, 0, count, thrust, org_speed, org_neural)
	else:
		var task_count: int = mini(PARALLEL_MAX_TASKS, maxi(1, OS.get_processor_count()))
		task_count = mini(task_count, count)
		var task_ids: PackedInt32Array = PackedInt32Array()
		for task_index in range(task_count):
			var first: int = int(float(count * task_index) / float(task_count))
			var last: int = int(float(count * (task_index + 1)) / float(task_count))
			task_ids.append(WorkerThreadPool.add_task(
				apply_outputs_flat_range.bind(cells, outputs, dt, max_speed, first, last,
					thrust, org_speed, org_neural),
				false, "cellarium move %d" % task_index
			))
		for task_id in task_ids:
			WorkerThreadPool.wait_for_task_completion(task_id)
	cells.set("behavior_intents", cells.get("behavior_intents"))
	cells.set("cell_orientation", cells.get("cell_orientation"))
	cells.set("cell_pos_x", cells.get("cell_pos_x"))
	cells.set("cell_pos_y", cells.get("cell_pos_y"))
	cells.set("cell_prev_x", cells.get("cell_prev_x"))
	cells.set("cell_prev_y", cells.get("cell_prev_y"))
	return true

static func apply_outputs(cells: RefCounted, outputs: Array[PackedFloat32Array], dt: float, max_speed: float = 12.0) -> bool:
	if dt < 0.0 or outputs.size() != int(cells.call("size")) or max_speed < 0.0:
		return false
	var alive: PackedByteArray = cells.get("cell_alive")
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var prev_x: PackedFloat64Array = cells.get("cell_prev_x")
	var prev_y: PackedFloat64Array = cells.get("cell_prev_y")
	var intents: PackedFloat32Array = cells.get("behavior_intents")
	var orientations: PackedFloat32Array = cells.get("cell_orientation")
	for cell_index in range(alive.size()):
		if alive[cell_index] == 0 or outputs[cell_index].size() != OUTPUT_COUNT:
			continue
		var output: PackedFloat32Array = outputs[cell_index]
		for output_index in range(OUTPUT_COUNT):
			intents[cell_index * OUTPUT_COUNT + output_index] = output[output_index]
		var orientation: float = fposmod(float(orientations[cell_index]) + output[1] * TURN_RATE * dt, TAU)
		orientations[cell_index] = orientation
		var speed: float = output[0] * max_speed * dt
		var movement: Vector2 = Vector2.RIGHT.rotated(orientation) * speed
		prev_x[cell_index] = pos_x[cell_index]
		prev_y[cell_index] = pos_y[cell_index]
		pos_x[cell_index] += movement.x
		pos_y[cell_index] += movement.y
	cells.set("behavior_intents", intents)
	cells.set("cell_orientation", orientations)
	cells.set("cell_pos_x", pos_x)
	cells.set("cell_pos_y", pos_y)
	cells.set("cell_prev_x", prev_x)
	cells.set("cell_prev_y", prev_y)
	return true

## LOD 中间 tick：复用已存的 behavior_intents 推进运动，不重算神经（§2.6）。
## 输出与 apply_outputs 一致，只是跳过神经推理，保证降频档位下运动连续。
static func apply_cached_intents(cells: RefCounted, dt: float, max_speed: float = 12.0,
		thrust: PackedFloat32Array = PackedFloat32Array(),
		org_speed: PackedFloat32Array = PackedFloat32Array(),
		org_neural: PackedFloat32Array = PackedFloat32Array()) -> bool:
	if dt < 0.0:
		return false
	var alive: PackedByteArray = cells.get("cell_alive")
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var prev_x: PackedFloat64Array = cells.get("cell_prev_x")
	var prev_y: PackedFloat64Array = cells.get("cell_prev_y")
	var intents: PackedFloat32Array = cells.get("behavior_intents")
	var orientations: PackedFloat32Array = cells.get("cell_orientation")
	var vel_x: PackedFloat64Array = cells.get("cell_vel_x")
	var types: PackedByteArray = cells.get("cell_type")
	var vel_y: PackedFloat64Array = cells.get("cell_vel_y")
	# v0.83.0 / E1：traits 的「速度」与「神经」按**个体**索引传入（与 thrust 同一模式）。
	# 空数组 = 全部 1.0，接线前行为逐位不变。
	var org_ids: PackedInt32Array = cells.get("cell_org_id")
	var use_org_ids: bool = org_ids.size() >= alive.size()
	var use_speed: bool = org_speed.size() > 0
	var use_neural: bool = org_neural.size() > 0
	var count: int = alive.size()
	var use_thrust: bool = thrust.size() >= count * 2
	for cell_index in range(count):
		if alive[cell_index] == 0:
			continue
		var start: int = cell_index * OUTPUT_COUNT
		if start + 1 >= intents.size():
			continue
		var forward: float = thrust[cell_index * 2] if use_thrust else intents[start]
		var steer: float = thrust[cell_index * 2 + 1] if use_thrust else intents[start + 1]
		# v0.83.0 / E1：速度与神经（转向/加速响应）乘数。
		var speed_mult: float = 1.0
		var neural_mult: float = 1.0
		if use_org_ids:
			var org: int = int(org_ids[cell_index])
			if use_speed and org >= 0 and org < org_speed.size():
				speed_mult = float(org_speed[org])
			if use_neural and org >= 0 and org < org_neural.size():
				neural_mult = float(org_neural[org])
		var type_turn: float = FLAGELLOCYTE_TURN_MULT if (cell_index < types.size() and int(types[cell_index]) == CELL_TYPE_FLAGELLOCYTE) else 1.0
		var orientation: float = fposmod(float(orientations[cell_index]) + steer * TURN_RATE * neural_mult * type_turn * dt, TAU)
		orientations[cell_index] = orientation
		# v0.63.0：输出[5]（静止）抑制位移。原生路径的 intents 由 `copy_outputs_to_intents`
		# 写入，位移仍在这里执行 —— 两条路径必须同式，否则 NativeParityProbe 会分叉。
		var rest: float = 0.0
		if start + 5 < intents.size():
			rest = clampf(intents[start + 5], 0.0, 1.0)
		var cell_type_id: int = int(types[cell_index]) if cell_index < types.size() else -1
		var type_speed: float = FLAGELLOCYTE_SPEED_MULT if cell_type_id == CELL_TYPE_FLAGELLOCYTE else 1.0
		var speed: float = forward * max_speed * speed_mult * type_speed * dt * (1.0 - rest)
		var target: Vector2 = Vector2.RIGHT.rotated(orientation) * speed
		var accel: float = clampf(ACCEL_RESPONSE * neural_mult, 0.0, 1.0)
		vel_x[cell_index] = float(vel_x[cell_index]) + (target.x - float(vel_x[cell_index])) * accel
		vel_y[cell_index] = float(vel_y[cell_index]) + (target.y - float(vel_y[cell_index])) * accel
	cells.set("cell_orientation", orientations)
	cells.set("cell_pos_x", pos_x)
	cells.set("cell_pos_y", pos_y)
	cells.set("cell_prev_x", prev_x)
	cells.set("cell_prev_y", prev_y)
	# v0.64.0：速度由行为步写、物理步积分位置。
	cells.set("cell_vel_x", vel_x)
	cells.set("cell_vel_y", vel_y)
	return true

static func snapshot_intents(cells: RefCounted) -> PackedFloat32Array:
	return (cells.get("behavior_intents") as PackedFloat32Array).duplicate()

static func get_intents(cells: RefCounted, cell_index: int) -> PackedFloat32Array:
	var intents: PackedFloat32Array = PackedFloat32Array()
	intents.resize(OUTPUT_COUNT)
	if cell_index < 0 or cell_index >= int(cells.call("size")):
		return intents
	var stored: PackedFloat32Array = cells.get("behavior_intents")
	var start: int = cell_index * OUTPUT_COUNT
	for output_index in range(OUTPUT_COUNT):
		intents[output_index] = stored[start + output_index]
	return intents

static func _derive_seed(genome_hash: int, cell_index: int) -> int:
	var value: int = (genome_hash ^ (cell_index * 0x9e3779b9)) & 0x7fffffff
	value = int((value ^ (value >> 16)) * 0x45d9f3b) & 0x7fffffff
	value = int((value ^ (value >> 16)) * 0x45d9f3b) & 0x7fffffff
	return (value ^ (value >> 16)) & 0x7fffffff
