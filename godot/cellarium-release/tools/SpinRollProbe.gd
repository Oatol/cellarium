extends SceneTree
## v0.64.0 诊断/闸门：接触切向速度必须驱动角速度（滚动）。
## 两个相切细胞，让右边那个沿切向滑移，接触后两侧必须出现**符号相反**的角速度
## （相对滚动），且未连接细胞的朝向随角速度累积变化。
## 运行：Godot console.exe --headless --path . --script res://tools/SpinRollProbe.gd

const TICKS: int = 20
const SEPARATION: float = 15.9
const TANGENTIAL_SPEED: float = 0.6

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("SPIN_ROLL: FAIL ", message)

func _initialize() -> void:
	await process_frame
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 256.0
	environment._ready()
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 256.0
	manager.cell_radius = 8.0
	manager._ready()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.call("set_development_program", [])
	manager.call("register_zygote", 1, 0, -1, genome, Vector2(-SEPARATION * 0.5, 0.0), 0.8, 0)
	manager.call("register_zygote", 2, 1, -1, genome, Vector2(SEPARATION * 0.5, 0.0), 0.8, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	# 行为权重清零：只留物理，避免随机推进掩盖滚动。
	var weights: PackedFloat32Array = cells.get("neural_weights") as PackedFloat32Array
	for i in range(weights.size()):
		weights[i] = 0.0
	cells.set("neural_weights", weights)
	# v0.64.0：显式速度模型 —— 直接写 `cell_vel_y`（旧写法改 prev 会被物理步覆盖）。
	var vel_y: PackedFloat32Array = cells.get("cell_vel_y") as PackedFloat32Array
	vel_y[1] = TANGENTIAL_SPEED
	cells.set("cell_vel_y", vel_y)
	var orientation_before: float = float((cells.get("cell_orientation") as PackedFloat32Array)[0])
	var peak_spin_a: float = 0.0
	var peak_spin_b: float = 0.0
	for _tick in range(TICKS):
		manager.call("advance_physics_tick", 1.0 / 60.0)
		environment.call("advance_field_tick")
		var spins: PackedFloat32Array = cells.get("cell_spin") as PackedFloat32Array
		if spins.size() >= 2:
			if absf(spins[0]) > absf(peak_spin_a):
				peak_spin_a = spins[0]
			if absf(spins[1]) > absf(peak_spin_b):
				peak_spin_b = spins[1]
	var spins_final: PackedFloat32Array = cells.get("cell_spin") as PackedFloat32Array
	var orientation_after: float = float((cells.get("cell_orientation") as PackedFloat32Array)[0])
	print("SPIN_ROLL: spin_a=%.6f spin_b=%.6f peak_a=%.6f peak_b=%.6f" % [
		spins_final[0], spins_final[1], peak_spin_a, peak_spin_b])
	print("SPIN_ROLL: orientation %.4f -> %.4f" % [orientation_before, orientation_after])
	_check(absf(peak_spin_a) > 0.001 or absf(peak_spin_b) > 0.001,
		"tangential contact must induce angular velocity")
	_check(peak_spin_a * peak_spin_b < 0.0,
		"the two cells must spin in opposite directions (a=%.6f b=%.6f)" % [peak_spin_a, peak_spin_b])
	_check(absf(orientation_after - orientation_before) > 0.0001,
		"free cell orientation must follow its angular velocity (%.4f -> %.4f)" % [
			orientation_before, orientation_after])
	manager.free()
	environment.free()
	print("SpinRollProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
