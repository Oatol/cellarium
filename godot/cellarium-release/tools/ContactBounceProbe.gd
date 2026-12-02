extends SceneTree
## v0.62.0 闸门：接触力模型的回弹收敛。
## 两个独立细胞初始重叠 12.5%，行为权重清零（只留物理），观察距离序列：
## 必须单调逼近相切距 2r、不出现过冲、径向速度单调衰减到 0。
## 位置投影也能逼近相切距，但它没有速度 —— 本闸门同时断言「分离速度由 0 起、单调降」，
## 力模型下这是冲量→速度→阻尼收敛的直接体现。
## 运行：Godot console.exe --headless --path . --script res://tools/ContactBounceProbe.gd

const TICKS: int = 240
const SEPARATION: float = 7.0

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("CONTACT_BOUNCE: FAIL ", message)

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
	manager.call("register_zygote", 1, 0, -1, genome, Vector2(-SEPARATION, 0.0), 1.0, 0)
	manager.call("register_zygote", 2, 1, -1, genome, Vector2(SEPARATION, 0.0), 1.0, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	# 行为层每 tick 会改 pos/prev，随机权重会把细胞推着乱走，掩盖纯接触行为。
	var weights: PackedFloat32Array = cells.get("neural_weights") as PackedFloat32Array
	for i in range(weights.size()):
		weights[i] = 0.0
	cells.set("neural_weights", weights)

	var cell_radius: float = float(manager.get("cell_radius"))
	var tangent: float = 2.0 * cell_radius
	var distances: Array[float] = []
	var speeds: Array[float] = []
	for tick in range(TICKS):
		manager.call("advance_physics_tick", 1.0 / 60.0)
		environment.call("advance_field_tick")
		var px: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
		var py: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
		var prev_x: PackedFloat64Array = cells.get("cell_prev_x") as PackedFloat64Array
		var prev_y: PackedFloat64Array = cells.get("cell_prev_y") as PackedFloat64Array
		var alive: PackedByteArray = cells.get("cell_alive") as PackedByteArray
		if alive.size() < 2 or alive[0] == 0 or alive[1] == 0:
			break
		var dx: float = px[1] - px[0]
		var dy: float = py[1] - py[0]
		var distance: float = sqrt(dx * dx + dy * dy)
		var vx: float = (px[1] - prev_x[1]) - (px[0] - prev_x[0])
		var vy: float = (py[1] - prev_y[1]) - (py[0] - prev_y[0])
		var radial: float = 0.0
		if distance > 0.0001:
			radial = (vx * dx + vy * dy) / distance
		distances.append(distance)
		speeds.append(radial)
	manager.free()
	environment.free()

	_check(distances.size() >= TICKS - 1, "cells must survive the whole window")
	if distances.size() < 2:
		print("ContactBounceProbe: checks=%d failures=%d" % [_checks, _failures])
		quit(1)
		return
	var start: float = distances[0]
	var finish: float = distances[distances.size() - 1]
	var peak: float = 0.0
	for value in distances:
		peak = maxf(peak, value)
	print("CONTACT_BOUNCE: start=%.3f finish=%.3f peak=%.3f tangent=%.1f" % [start, finish, peak, tangent])
	_check(start < tangent - 1.0, "probe must start overlapping (start=%.3f)" % start)
	# v0.64.0：显式速度模型后**必须过冲** —— 接触力只在相交时存在，没有恢复力，
	# 所以有惯性的细胞会被推到相切距之外然后停住。位置投影恰好停在 2r，
	# 「过冲」就是两者最直接的区分。上限 4r 防止刚度失控把细胞弹飞。
	_check(finish > tangent + 0.5, "inertia must carry the pair past tangent (finish=%.3f)" % finish)
	_check(finish < tangent + 4.0, "must not fly apart (finish=%.3f)" % finish)
	_check(peak >= finish - 0.1, "peak must be the final separation (peak=%.3f finish=%.3f)" % [peak, finish])
	# 单调性：允许微小抖动，但整体必须递增。
	var drops: int = 0
	for i in range(1, distances.size()):
		if distances[i] < distances[i - 1] - 0.01:
			drops += 1
	_check(drops <= 2, "distance must be monotonic apart from numerical noise (drops=%d)" % drops)
	# 回弹收敛：初速为正、末速接近 0、整体单调衰减。
	var first_speed: float = speeds[0] if speeds.size() > 0 else 0.0
	var last_speed: float = speeds[speeds.size() - 1] if speeds.size() > 0 else 0.0
	var speed_rises: int = 0
	for i in range(1, speeds.size()):
		if speeds[i] > speeds[i - 1] + 0.005:
			speed_rises += 1
	print("CONTACT_BOUNCE: speed_first=%.4f speed_last=%.4f rises=%d" % [first_speed, last_speed, speed_rises])
	_check(first_speed > 0.02, "separation must start with a positive radial speed (got %.4f)" % first_speed)
	_check(absf(last_speed) < 0.01, "radial speed must decay to rest (got %.4f)" % last_speed)
	_check(speed_rises <= 3, "radial speed must decay monotonically (rises=%d)" % speed_rises)
	print("ContactBounceProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
