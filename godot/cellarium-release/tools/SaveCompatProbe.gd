extends SceneTree
## v0.80.0 闸门：旧存档（schema ≤ 10，位置/速度是 PackedFloat32Array）必须能恢复。
##
## 位置/速度在 v0.80.0 升为 PackedFloat64Array。旧档里这些数组是 float32，
## 直接 `cells.set` 会因类型不符失败 —— SaveManager._copy_for_slot 负责升位。
## 本闸门把一份真实快照**降级**成 float32 + schema 10，再恢复，验证：
## ① 恢复不报错；② 槽位类型变成 float64；③ 数值等于 float32 截断后的值。
##
## 运行：Godot console.exe --headless --path . --script res://tools/SaveCompatProbe.gd

const PHYSICS_ARRAYS: Array[String] = [
	"cell_pos_x", "cell_pos_y", "cell_prev_x", "cell_prev_y",
	"cell_vel_x", "cell_vel_y", "cell_spin",
]

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("SAVE_COMPAT: FAIL ", message)

func _initialize() -> void:
	await process_frame
	var save_script: Script = load("res://scripts/system/SaveManager.gd") as Script
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var tick_script: Script = load("res://scripts/core/tick/TickCore.gd") as Script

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
	var tick_core: Node = tick_script.new() as Node
	tick_core._ready()

	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.call("set_development_program", [])
	for i in range(6):
		var angle: float = TAU * float(i) / 6.0
		manager.call("register_zygote", i + 1, i, -1, genome,
			Vector2(cos(angle), sin(angle)) * 40.0, 1.0, 0)
	for _tick in range(20):
		manager.call("advance_physics_tick", 1.0 / 60.0)
		environment.call("advance_field_tick")

	var snapshot: Dictionary = save_script.call("capture", manager, environment, tick_core) as Dictionary
	var cell_data: Dictionary = snapshot.get("cells", {}) as Dictionary
	_check(not cell_data.is_empty(), "capture must produce a cells dictionary")

	# 记录 float32 截断后的期望值
	var expected: Dictionary = {}
	for array_name in PHYSICS_ARRAYS:
		var live: PackedFloat64Array = cell_data.get(array_name, PackedFloat64Array()) as PackedFloat64Array
		var downgraded: PackedFloat32Array = PackedFloat32Array()
		downgraded.resize(live.size())
		for i in range(live.size()):
			downgraded[i] = float(live[i])
		cell_data[array_name] = downgraded
		expected[array_name] = downgraded
	snapshot["cells"] = cell_data
	snapshot["schema_version"] = 10

	# 恢复进一个全新的 manager
	var target_env: Node = environment_script.new() as Node
	target_env.dish_center = Vector2.ZERO
	target_env.dish_radius = 240.0
	target_env._ready()
	var target: Node = manager_script.new() as Node
	target.environment_manager = target_env
	target.dish_center = Vector2.ZERO
	target.dish_radius = 240.0
	target.cell_radius = 7.0
	target._ready()
	var restored: bool = bool(save_script.call("restore", snapshot, target, target_env, tick_core))
	_check(restored, "restore must accept a schema-10 snapshot")

	var target_cells: RefCounted = target.get("cells") as RefCounted
	for array_name in PHYSICS_ARRAYS:
		var value: Variant = target_cells.get(array_name)
		_check(value is PackedFloat64Array,
			"%s must be upgraded to PackedFloat64Array (got %s)" % [array_name, type_string(typeof(value))])
		if not (value is PackedFloat64Array):
			continue
		var restored_values: PackedFloat64Array = value
		var want: PackedFloat32Array = expected[array_name] as PackedFloat32Array
		_check(restored_values.size() == want.size(),
			"%s size %d != %d" % [array_name, restored_values.size(), want.size()])
		var mismatched: int = 0
		for i in range(mini(restored_values.size(), want.size())):
			if absf(restored_values[i] - float(want[i])) > 1e-6:
				mismatched += 1
		_check(mismatched == 0, "%s has %d values not equal to the float32 original" % [array_name, mismatched])

	target.free()
	target_env.free()
	manager.free()
	environment.free()
	tick_core.free()
	print("SAVE_COMPAT: checks=%d failures=%d" % [_checks, _failures])
