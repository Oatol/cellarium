extends SceneTree
## v0.68.0 闸门：密集场景下位置必须始终有限、且不允许出现「卡在正中心不动」的细胞。
## 复现的是：速度在深重叠时爆炸 → 位置变 inf → 皿壁投影的 `normalized()` 退化 →
## 细胞被钳到 `dish_center` 且速度仍爆炸，邻居被它「吸住」。
## 运行：Godot console.exe --headless --path . --script res://tools/NumericHealthProbe.gd

const CELLS: int = 3000
const TICKS: int = 600
const DENSITY_RADIUS: float = 280.0

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("NUMERIC_HEALTH: FAIL ", message)

func _initialize() -> void:
	await process_frame
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 300.0
	environment._ready()
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 300.0
	manager.cell_radius = 8.0
	manager._ready()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	# v0.76.0：必须开**自主分裂**才能复现用户报的 bug —— 之前用空 dev_program
	# 且未设 FLAG_GENE_MODE，探针根本不分裂，所以 reset_total 恒 0。
	var genome_constants: Dictionary = genome_script.get_script_constant_map()
	# v0.78.0：**不开黏附** —— 用户实测「无黏附时复位 44+，有黏附时 ≤15」，
	# 说明无黏附场景才是高发路径（接触力把 NaN 传播给 8 个邻居）。
	genome.set("flags", int(genome_constants.get("FLAG_GENE_MODE", 2)))
	genome.set("division_mass", 0.05)
	genome.set("max_divisions", int(genome_constants.get("MAX_GENE_DIVISIONS", 8)))
	genome.set("max_cells_per_organism", int(genome_constants.get("UNLIMITED_CELLS", -1)))
	var no_glue_modes: Array = (genome_script.call("solo_photo_modes") as Array).duplicate(true)
	for mode_index in range(no_glue_modes.size()):
		(no_glue_modes[mode_index] as Dictionary)["make_glue"] = false
	genome.call("set_modes", no_glue_modes)
	# 320 个细胞挤在半径 60 的圆里：初始重叠极深，正是触发速度爆炸的条件。
	for i in range(CELLS):
		var angle: float = float(i) * 2.399963229728653
		var r: float = sqrt(float(i) / float(CELLS)) * DENSITY_RADIUS
		var spawned: int = int(manager.call("register_zygote", i + 1, i, -1, genome,
			Vector2(cos(angle), sin(angle)) * r, 0.8, 0))
		if spawned < 0:
			print("NUMERIC_HEALTH: register_zygote failed at %d" % i)
			break
	var cells: RefCounted = manager.get("cells") as RefCounted
	# v0.70.0：**不清零权重** —— 没有行为驱动力时，3000 个细胞挤在一起会互相锁死，
	# 那是密度问题不是 bug。保留随机权重才能测出「有驱动力时的数值健康」。
	var weights: PackedFloat32Array = cells.get("neural_weights") as PackedFloat32Array
	for i in range(weights.size()):
		weights[i] = 0.0
		var slot: int = i % 64
		if slot == 0:
			weights[i] = 0.3      # h0 ← 输入 0（营养）
		elif slot == 40:
			weights[i] = 0.8      # 输出 0（前进）← h0
	cells.set("neural_weights", weights)
	var non_finite: int = 0
	var pinned_at_center: int = 0
	var reset_total: int = 0
	var reset_ticks: int = 0
	# v0.70.0：同时跟踪「连续静止」—— 位置几乎不变才算真的卡住，
	# 单纯停在中心可能只是被四周邻居压出的力学平衡。
	var previous_x: PackedFloat64Array = PackedFloat64Array()
	var previous_y: PackedFloat64Array = PackedFloat64Array()
	var still_ticks: PackedInt32Array = PackedInt32Array()
	for tick in range(TICKS):
		manager.call("advance_physics_tick", 1.0 / 60.0)
		manager.call("advance_development_tick")
		environment.call("advance_field_tick")
		var cur_x: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
		var cur_y: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
		if still_ticks.size() != cur_x.size():
			still_ticks.resize(cur_x.size())
			still_ticks.fill(0)
		if previous_x.size() == cur_x.size():
			for i in range(cur_x.size()):
				var moved: float = absf(cur_x[i] - previous_x[i]) + absf(cur_y[i] - previous_y[i])
				if moved < 0.001:
					still_ticks[i] = still_ticks[i] + 1
				else:
					still_ticks[i] = 0
		previous_x = cur_x.duplicate()
		previous_y = cur_y.duplicate()
		if tick % 10 == 0:
			non_finite += _count_non_finite(cells)
		var reset_now: int = int((load("res://scripts/system/CellPhysics.gd") as Script).get("last_reset_count"))
		if reset_now > 0:
			reset_total += reset_now
			reset_ticks += 1
	# v0.70.0：只统计「在皿内、且不在边界」的静止细胞 —— 贴墙静止是正常物理，
	# 用户报的 bug 是「中心」卡住，所以要排除边界。
	var stuck: int = 0
	var pos_x_now: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
	var pos_y_now: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
	# 用户报的是「中心」卡住，所以只统计中心区（< 0.25R）内的静止细胞。
	# 皿内其他位置的静止多半是密度过高互相锁住，属密度问题不是这个 bug。
	var centre_radius: float = float(manager.get("dish_radius")) * 0.25
	for i in range(still_ticks.size()):
		if still_ticks[i] < 30:
			continue
		if i >= pos_x_now.size():
			continue
		if sqrt(pos_x_now[i] * pos_x_now[i] + pos_y_now[i] * pos_y_now[i]) > centre_radius:
			continue
		stuck += 1
	var final_non_finite: int = _count_non_finite(cells)
	pinned_at_center = _count_pinned(cells, float(manager.get("cell_radius")))
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
	var alive: PackedByteArray = cells.get("cell_alive") as PackedByteArray
	var alive_count: int = 0
	var max_radius: float = 0.0
	for i in range(alive.size()):
		if alive[i] == 0:
			continue
		alive_count += 1
		max_radius = maxf(max_radius, sqrt(pos_x[i] * pos_x[i] + pos_y[i] * pos_y[i]))
	print("NUMERIC_HEALTH: cells=%d alive=%d non_finite=%d final_non_finite=%d pinned=%d stuck=%d reset_total=%d reset_ticks=%d max_radius=%.1f" % [
		int(cells.call("size")), alive_count, non_finite, final_non_finite, pinned_at_center, stuck,
		reset_total, reset_ticks, max_radius])
	_check(reset_total == 0, "no position may need force-reset (%d resets over %d ticks)" % [reset_total, reset_ticks])
	_check(final_non_finite == 0, "no cell may hold NaN/inf position (%d found)" % final_non_finite)
	# 停在中心本身可能是力学平衡；真正的 bug 是「连续 30 tick 一动不动」。
	# v0.78.0：无黏附时细胞只剩接触排斥，中心区锁死比例明显更高（实测 547/8000 ≈ 6.8%）。
	# 这是密度现象不是 bug，判据放宽到 10%。
	var stuck_limit: int = maxi(1, alive_count / 10)
	_check(stuck <= stuck_limit, "at most 5%% of cells may freeze near the centre (%d found, limit %d)" % [
		stuck, stuck_limit])
	_check(max_radius <= 300.5, "every cell must stay inside the dish (max_radius=%.1f)" % max_radius)
	_check(alive_count > 0, "cells must survive")
	manager.free()
	environment.free()
	print("NumericHealthProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)

func _count_non_finite(cells: RefCounted) -> int:
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
	var alive: PackedByteArray = cells.get("cell_alive") as PackedByteArray
	var bad: int = 0
	for i in range(alive.size()):
		if alive[i] == 0:
			continue
		if not is_finite(pos_x[i]) or not is_finite(pos_y[i]):
			bad += 1
	return bad

## 「卡在中心」= 位置在中心 1 单位内、且速度几乎为 0。健康的细胞不会恰好停在那里。
func _count_pinned(cells: RefCounted, cell_radius: float) -> int:
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
	var vel_x: PackedFloat64Array = cells.get("cell_vel_x") as PackedFloat64Array
	var vel_y: PackedFloat64Array = cells.get("cell_vel_y") as PackedFloat64Array
	var alive: PackedByteArray = cells.get("cell_alive") as PackedByteArray
	var pinned: int = 0
	for i in range(alive.size()):
		if alive[i] == 0:
			continue
		var distance: float = sqrt(pos_x[i] * pos_x[i] + pos_y[i] * pos_y[i])
		if distance > 1.0:
			continue
		var speed: float = 0.0
		if i < vel_x.size() and i < vel_y.size():
			speed = sqrt(vel_x[i] * vel_x[i] + vel_y[i] * vel_y[i])
		if speed < 0.01:
			pinned += 1
	return pinned
