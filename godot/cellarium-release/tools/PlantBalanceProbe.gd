extends SceneTree
## v0.82.0 测量：植物种群的倍增节奏。
##
## 「分裂太快」在游戏里的可观察量是**种群倍增时间**，不是单细胞能量。
## 本探针从 1 个合子起跑，按固定间隔打印细胞数，直接看倍增要多少 tick。
##
## 关键前提：零行为权重（不移动 → 无 movement_cost），只测光合 vs 基础代谢。
##
## 运行：Godot console.exe --headless --path . --script res://tools/PlantBalanceProbe.gd

const TICKS: int = 2000
## 细胞数超过这个值就停 —— 只看倍增节奏，不需要跑到上千个细胞（会拖慢测量）。
const STOP_CELLS: int = 400
const SAMPLE_EVERY: int = 150
## 扫几个光照强度：光合产能与光照成正比，所以这个维度决定「哪里能活」。
const LIGHT_LEVELS: Array[float] = [0.60, 0.30, 0.15, 0.08]

func _initialize() -> void:
	await process_frame
	for light in LIGHT_LEVELS:
		_run(light)
	print("PLANT_BALANCE: done")

func _run(light: float) -> void:
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 240.0
	environment.light_source_mode = 0          # 均匀光照，排除空间衰减的干扰
	environment.light_intensity = light
	environment._ready()
	environment.call("apply_light_intensity")
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 240.0
	manager.cell_radius = 7.0
	manager._ready()

	var genome_constants: Dictionary = genome_script.get_script_constant_map()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.set("flags", int(genome_constants.get("FLAG_GENE_MODE", 2))
		| int(genome_constants.get("FLAG_GLUE_LINKS", 1)))
	genome.set("max_cells_per_organism", int(genome_constants.get("UNLIMITED_CELLS", -1)))
	genome.call("set_modes", genome_script.call("solo_photo_modes"))
	manager.call("register_zygote", 1, 0, -1, genome, Vector2.ZERO, 1.0, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	var weights: PackedFloat32Array = cells.get("neural_weights") as PackedFloat32Array
	for i in range(weights.size()):
		weights[i] = 0.0
	cells.set("neural_weights", weights)

	if light == LIGHT_LEVELS[0]:
		var mode_zero: Dictionary = (genome.get("modes") as Array)[0] as Dictionary
		print("PLANT_BALANCE: photo_rate=%.4f basal=%.4f energy_max=%.3f mode_division_mass=%.3f split_ratio=%.3f" % [
			manager.photosynthetic_intake_rate, manager.base_metabolic_cost,
			manager.CELL_ENERGY_MAX, float(mode_zero.get("division_mass", -1.0)),
			float(mode_zero.get("split_ratio", -1.0))])

	var curve: Array[String] = []
	for tick in range(TICKS):
		manager.call("advance_physics_tick", 1.0 / 60.0)
		environment.call("advance_field_tick")
		if (tick + 1) % SAMPLE_EVERY == 0:
			curve.append("%d:%d" % [tick + 1, int(cells.call("alive_count"))])
		if int(cells.call("alive_count")) >= STOP_CELLS:
			curve.append("%d:%d(stop)" % [tick + 1, int(cells.call("alive_count"))])
			break
	var energies: PackedFloat32Array = cells.get("cell_energy") as PackedFloat32Array
	var mean_energy: float = 0.0
	var alive: PackedByteArray = cells.get("cell_alive") as PackedByteArray
	var alive_n: int = 0
	for i in range(energies.size()):
		if alive[i] != 0:
			mean_energy += float(energies[i])
			alive_n += 1
	mean_energy = mean_energy / float(maxi(1, alive_n))
	print("PLANT_BALANCE: light=%.2f cells=%d mean_energy=%.4f curve=[%s]" % [
		light, int(cells.call("alive_count")), mean_energy, ", ".join(curve)])
	manager.free()
	environment.free()
