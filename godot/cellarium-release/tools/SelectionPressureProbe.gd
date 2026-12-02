extends SceneTree
## v0.84.0 测量：当前默认条件下到底有没有「死亡」与「承载上限」。
##
## 选择压力 = 有细胞死、有细胞活。先量：种群曲线、出生/死亡计数、能量分布。
## 不改任何模拟参数，只观察。
##
## 运行：Godot console.exe --headless --path . --script res://tools/SelectionPressureProbe.gd

const TICKS: int = 3000
const SAMPLE_EVERY: int = 300
const STOP_CELLS: int = 1200
const ZYGOTES: int = 4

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

	var constants: Dictionary = genome_script.get_script_constant_map()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)) | int(constants.get("FLAG_GLUE_LINKS", 1)))
	genome.set("max_cells_per_organism", int(constants.get("UNLIMITED_CELLS", -1)))
	genome.call("set_modes", genome_script.call("solo_photo_modes"))
	for i in range(ZYGOTES):
		var angle: float = TAU * float(i) / float(ZYGOTES)
		manager.call("register_zygote", i + 1, i, -1, genome,
			Vector2(cos(angle), sin(angle)) * 60.0, 1.0, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	var weights: PackedFloat32Array = cells.get("neural_weights") as PackedFloat32Array
	for i in range(weights.size()):
		weights[i] = 0.0
	cells.set("neural_weights", weights)

	print("SELECTION: light_mode=%d intensity=%.2f falloff=%.2f division_mass=%.2f" % [
		int(environment.light_source_mode), float(environment.light_intensity),
		float(environment.light_falloff), 0.24])

	var previous_alive: int = int(cells.call("alive_count"))
	var births: int = 0
	var deaths: int = 0
	var curve: Array[String] = []
	for tick in range(TICKS):
		manager.call("advance_physics_tick", 1.0 / 60.0)
		environment.call("advance_field_tick")
		var alive_now: int = int(cells.call("alive_count"))
		if alive_now > previous_alive:
			births += alive_now - previous_alive
		elif alive_now < previous_alive:
			deaths += previous_alive - alive_now
		previous_alive = alive_now
		if (tick + 1) % SAMPLE_EVERY == 0:
			curve.append("%d:%d" % [tick + 1, alive_now])
		if alive_now >= STOP_CELLS:
			curve.append("%d:%d(stop)" % [tick + 1, alive_now])
			break

	var energies: PackedFloat32Array = cells.get("cell_energy") as PackedFloat32Array
	var alive: PackedByteArray = cells.get("cell_alive") as PackedByteArray
	var alive_n: int = 0
	var sum_energy: float = 0.0
	var min_energy: float = INF
	var starving: int = 0
	for i in range(energies.size()):
		if alive[i] == 0:
			continue
		alive_n += 1
		sum_energy += float(energies[i])
		min_energy = minf(min_energy, float(energies[i]))
		if float(energies[i]) < 0.01:
			starving += 1
	print("SELECTION: cells=%d births=%d deaths=%d mean_energy=%.4f min_energy=%.4f starving=%d" % [
		alive_n, births, deaths, sum_energy / float(maxi(1, alive_n)),
		0.0 if min_energy == INF else min_energy, starving])
	print("SELECTION: curve=[%s]" % ", ".join(curve))
	manager.free()
	environment.free()
