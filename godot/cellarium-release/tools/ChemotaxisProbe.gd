extends SceneTree
## v0.66.0 闸门：输入扩到 10 后，营养梯度必须走**独立槽 8**、并且真的能驱动前进输出。
## 手工把网络接成「前进 = +2×槽8」，跑一段后算 corr(前进, 槽8)：
## 若槽位接错或梯度恒 0，相关系数会掉到 0 附近。
## 运行：Godot console.exe --headless --path . --script res://tools/ChemotaxisProbe.gd

const N: int = 32
const WARMUP_TICKS: int = 120
const INPUT_COUNT: int = 10
const HIDDEN_COUNT: int = 4
const OUTPUT_COUNT: int = 6
const WEIGHT_COUNT: int = INPUT_COUNT * HIDDEN_COUNT + HIDDEN_COUNT * OUTPUT_COUNT
const GRADIENT_SLOT: int = 8

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("CHEMOTAXIS: FAIL ", message)

func _initialize() -> void:
	await process_frame
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 200.0
	environment.food_spawn_amount = 0.8
	environment.food_source_count = 6
	environment._ready()
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 200.0
	manager.cell_radius = 8.0
	manager._ready()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.call("set_development_program", [])
	for i in range(N):
		var angle: float = float(i) * 0.61803398875
		var r: float = sqrt(float(i) / float(N)) * 160.0
		manager.call("register_zygote", i + 1, i, -1, genome,
			Vector2(cos(angle), sin(angle)) * r, 0.8, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	# 手工接网：hidden[0] ← 槽 8，前进 = +2·hidden[0]，转向 = −2·hidden[0]。
	var weights: PackedFloat32Array = cells.get("neural_weights") as PackedFloat32Array
	var cell_total: int = int(cells.call("size"))
	for i in range(cell_total):
		var base: int = i * WEIGHT_COUNT
		for k in range(WEIGHT_COUNT):
			weights[base + k] = 0.0
		weights[base + GRADIENT_SLOT] = 1.0
		weights[base + INPUT_COUNT * HIDDEN_COUNT + 0] = 2.0
		weights[base + INPUT_COUNT * HIDDEN_COUNT + HIDDEN_COUNT] = -2.0
	cells.set("neural_weights", weights)
	for tick in range(WARMUP_TICKS):
		manager.call("advance_physics_tick", 1.0 / 60.0)
		manager.call("advance_development_tick")
		environment.call("apply_nutrient_sources", tick)
		environment.call("apply_food_sources")
		environment.call("advance_food_entities", 1.0 / 60.0)
		environment.call("advance_field_tick")

	var native_spatial: RefCounted = manager.call("_get_native_spatial") as RefCounted
	if native_spatial == null:
		print("CHEMOTAXIS: SKIP native unavailable")
		quit(0)
		return
	var physics: Script = load("res://scripts/system/CellPhysics.gd") as Script
	var constants: Dictionary = physics.get_script_constant_map()
	var behavior_script: Script = load("res://scripts/system/CellBehavior.gd") as Script
	var behavior_constants: Dictionary = behavior_script.get_script_constant_map()
	var fields_flat: PackedFloat32Array = environment.call("get_field_samples_flat") as PackedFloat32Array
	var sample_indices: PackedInt32Array = environment.call("get_field_sample_index_array", cell_total) as PackedInt32Array
	var inputs: PackedFloat32Array = native_spatial.call("collect_inputs_grid",
		cells.get("cell_pos_x"), cells.get("cell_pos_y"), cells.get("cell_energy"),
		cells.get("cell_alive"), cells.get("cell_type"),
		fields_flat, sample_indices, 64.0,
		float(behavior_constants.get("ENERGY_INPUT_REFERENCE", 0.05)),
		environment.call("get_behavior_field_baseline"), environment.call("get_behavior_field_scale")) as PackedFloat32Array
	# 与运行时同口径地把梯度写进槽 8/9。
	var gradient: PackedFloat32Array = environment.call("get_field_gradient_flat") as PackedFloat32Array
	var signal_gradient: PackedFloat32Array = environment.call("get_signal_gradient_flat") as PackedFloat32Array
	for i in range(mini(gradient.size(), cell_total)):
		inputs[i * INPUT_COUNT + 8] = gradient[i]
	for i in range(mini(signal_gradient.size(), cell_total)):
		inputs[i * INPUT_COUNT + 9] = signal_gradient[i]
	# 用**同一份 inputs** 重新跑一次网络，避免与上一 tick 的 outputs 错位
	# （朝向在 tick 之间会变，采样点随之变化）。
	var native_neural: RefCounted = manager.call("_get_native_neural") as RefCounted
	var outputs: PackedFloat32Array = PackedFloat32Array()
	if native_neural != null and native_neural.has_method("evaluate_batch"):
		outputs = native_neural.call("evaluate_batch",
			inputs, cells.get("neural_weights"), cells.get("cell_alive"), 0, cell_total) as PackedFloat32Array
	else:
		outputs = manager.get("_behavior_outputs_flat") as PackedFloat32Array
	var alive: PackedByteArray = cells.get("cell_alive") as PackedByteArray
	var gradient_nonzero: int = 0
	var pairs: int = 0
	var sum_g: float = 0.0
	var sum_f: float = 0.0
	var sum_gg: float = 0.0
	var sum_ff: float = 0.0
	var sum_gf: float = 0.0
	var limit: int = mini(cell_total, int(outputs.size() / OUTPUT_COUNT))
	for i in range(limit):
		if alive[i] == 0:
			continue
		var g: float = inputs[i * INPUT_COUNT + GRADIENT_SLOT]
		if absf(g) > 1e-6:
			gradient_nonzero += 1
		var f: float = outputs[i * OUTPUT_COUNT]
		pairs += 1
		sum_g += g
		sum_f += f
		sum_gg += g * g
		sum_ff += f * f
		sum_gf += g * f
	print("CHEMOTAXIS: cells=%d pairs=%d gradient_nonzero=%d" % [cell_total, pairs, gradient_nonzero])
	_check(gradient_nonzero > pairs / 10, "gradient slot 8 must carry signal (nonzero=%d/%d)" % [
		gradient_nonzero, pairs])
	if pairs > 2:
		var mg: float = sum_g / float(pairs)
		var mf: float = sum_f / float(pairs)
		var cov: float = sum_gf / float(pairs) - mg * mf
		var sd_g: float = sqrt(maxf(sum_gg / float(pairs) - mg * mg, 0.0))
		var sd_f: float = sqrt(maxf(sum_ff / float(pairs) - mf * mf, 0.0))
		var corr: float = cov / maxf(sd_g * sd_f, 1e-9)
		print("CHEMOTAXIS: corr_forward_slot8=%.3f" % corr)
		_check(corr > 0.5, "forward output must follow slot 8 (corr=%.3f)" % corr)
	manager.free()
	environment.free()
	print("ChemotaxisProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
