extends SceneTree
## v0.85.0 测量：空间位置是否真的成为选择压力。
##
## 判据不是「有细胞死了」，而是**死掉的细胞确实在更暗的地方**：
## 记录每个槽位最后一次存活时的光照，死亡时归档，最后比较
## 「存活细胞的光照分布」与「死亡细胞的光照分布」。
##
## 运行：Godot console.exe --headless --path . --script res://tools/SelectionPressureProbe.gd

const TICKS: int = 6000
const SAMPLE_EVERY: int = 25
const STOP_CELLS: int = 700
const ZYGOTES: int = 8

func _initialize() -> void:
	await process_frame
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 240.0
	environment._ready()
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 240.0
	manager.cell_radius = 7.0
	manager._ready()
	var field: RefCounted = environment.get("field") as RefCounted

	var constants: Dictionary = genome_script.get_script_constant_map()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)) | int(constants.get("FLAG_GLUE_LINKS", 1)))
	genome.set("max_cells_per_organism", int(constants.get("UNLIMITED_CELLS", -1)))
	genome.call("set_modes", genome_script.call("solo_photo_modes"))
	for i in range(ZYGOTES):
		var angle: float = TAU * float(i) / float(ZYGOTES)
		# v0.86.0 起光源是**中心点光**（light_source_mode=2、range 0.70），
		# 受光半径约 103。v0.85 时是边缘光，投放点放在半径 190 的环上；
		# 换成中心光后那里已经是暗区，整群会在 1100 tick 内饿死（探针会误报「全灭」）。
		# 现在按受光半径的 40% 投放，确保起跑点在亮区。
		manager.call("register_zygote", i + 1, i, -1, genome,
			Vector2(cos(angle), sin(angle)) * 40.0, 1.0, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	var weights: PackedFloat32Array = cells.get("neural_weights") as PackedFloat32Array
	for i in range(weights.size()):
		weights[i] = 0.0
	cells.set("neural_weights", weights)

	var base: float = float(manager.get("base_metabolic_cost"))
	var photo: float = float(manager.get("photosynthetic_intake_rate"))
	var break_even: float = base / maxf(photo, 1e-9)
	print("SELECTION: base=%.3f photo=%.3f break_even_light=%.3f" % [base, photo, break_even])

	var capacity: int = int(cells.call("size"))
	var last_light: PackedFloat32Array = PackedFloat32Array()
	last_light.resize(capacity)
	last_light.fill(-1.0)
	var death_light: Array[float] = []
	var births: int = 0
	var deaths: int = 0
	var previous_alive: PackedByteArray = (cells.get("cell_alive") as PackedByteArray).duplicate()
	var curve: Array[String] = []

	for tick in range(TICKS):
		# v0.90.0：异养型改吃食物颗粒，探针必须自己投放食物，否则整群饿死。
		environment.call("apply_nutrient_sources", tick)
		environment.call("apply_food_sources", tick)
		manager.call("advance_physics_tick", 1.0 / 60.0)
		environment.call("advance_food_entities", 1.0 / 60.0)
		environment.call("advance_field_tick")
		if (tick + 1) % SAMPLE_EVERY != 0:
			continue
		var alive: PackedByteArray = cells.get("cell_alive") as PackedByteArray
		var pos_x: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
		var pos_y: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
		if alive.size() > last_light.size():
			last_light.resize(alive.size())
			last_light.fill(-1.0)
		# 按位置采样光照（通道 3）。
		var positions: Array[Vector2] = []
		var slot_of: PackedInt32Array = PackedInt32Array()
		for i in range(alive.size()):
			if alive[i] == 0:
				continue
			positions.append(Vector2(pos_x[i], pos_y[i]))
			slot_of.append(i)
		if positions.size() > 0:
			var samples: PackedFloat32Array = field.call("sample_cells_flat", positions) as PackedFloat32Array
			if samples.size() >= positions.size() * 5:
				for k in range(positions.size()):
					last_light[slot_of[k]] = samples[k * 5 + 3]
		# 存活 → 死亡 的转变，归档最后一次光照。
		var alive_now: int = 0
		for i in range(alive.size()):
			if alive[i] != 0:
				alive_now += 1
				if i >= previous_alive.size() or previous_alive[i] == 0:
					births += 1
			elif i < previous_alive.size() and previous_alive[i] != 0:
				deaths += 1
				if last_light[i] >= 0.0:
					death_light.append(last_light[i])
		previous_alive = alive.duplicate()
		curve.append("%d:%d" % [tick + 1, alive_now])
		if alive_now >= STOP_CELLS:
			break

	# 终局：存活细胞的光照分布
	var alive_final: PackedByteArray = cells.get("cell_alive") as PackedByteArray
	var pos_x_final: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
	var pos_y_final: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
	var survivor_light: Array[float] = []
	var positions_final: Array[Vector2] = []
	for i in range(alive_final.size()):
		if alive_final[i] != 0:
			positions_final.append(Vector2(pos_x_final[i], pos_y_final[i]))
	if positions_final.size() > 0:
		var samples_final: PackedFloat32Array = field.call("sample_cells_flat", positions_final) as PackedFloat32Array
		for k in range(mini(positions_final.size(), int(samples_final.size() / 5))):
			survivor_light.append(samples_final[k * 5 + 3])

	print("SELECTION: alive=%d births=%d deaths=%d" % [survivor_light.size(), births, deaths])
	print("SELECTION: survivor_light %s" % _stats(survivor_light, break_even))
	print("SELECTION: death_light    %s" % _stats(death_light, break_even))
	print("SELECTION: curve=[%s]" % ", ".join(curve))
	manager.free()
	environment.free()

func _stats(values: Array[float], break_even: float) -> String:
	if values.is_empty():
		return "n=0"
	var sorted: Array[float] = values.duplicate()
	sorted.sort()
	var total: float = 0.0
	var below: int = 0
	for v in sorted:
		total += v
		if v < break_even:
			below += 1
	var n: int = sorted.size()
	return "n=%d mean=%.3f p10=%.3f median=%.3f p90=%.3f below_break_even=%.1f%%" % [
		n, total / float(n), sorted[int(n * 0.1)], sorted[int(n * 0.5)], sorted[mini(n - 1, int(n * 0.9))],
		100.0 * float(below) / float(n)]
