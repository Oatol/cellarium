extends SceneTree
## v0.68.0 闸门：密集场景下位置必须始终有限、且不允许出现「卡在正中心不动」的细胞。
## 复现的是：速度在深重叠时爆炸 → 位置变 inf → 皿壁投影的 `normalized()` 退化 →
## 细胞被钳到 `dish_center` 且速度仍爆炸，邻居被它「吸住」。
## 运行：Godot console.exe --headless --path . --script res://tools/NumericHealthProbe.gd

const CELLS: int = 320
const TICKS: int = 150
const DENSITY_RADIUS: float = 60.0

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
	environment.dish_radius = 200.0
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
	# 320 个细胞挤在半径 60 的圆里：初始重叠极深，正是触发速度爆炸的条件。
	for i in range(CELLS):
		var angle: float = float(i) * 2.399963229728653
		var r: float = sqrt(float(i) / float(CELLS)) * DENSITY_RADIUS
		manager.call("register_zygote", i + 1, i, -1, genome,
			Vector2(cos(angle), sin(angle)) * r, 0.8, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	var weights: PackedFloat32Array = cells.get("neural_weights") as PackedFloat32Array
	for i in range(weights.size()):
		weights[i] = 0.0
	cells.set("neural_weights", weights)
	var non_finite: int = 0
	var pinned_at_center: int = 0
	for tick in range(TICKS):
		manager.call("advance_physics_tick", 1.0 / 60.0)
		manager.call("advance_development_tick")
		environment.call("advance_field_tick")
		if tick % 10 == 0:
			non_finite += _count_non_finite(cells)
	var final_non_finite: int = _count_non_finite(cells)
	pinned_at_center = _count_pinned(cells, float(manager.get("cell_radius")))
	var pos_x: PackedFloat32Array = cells.get("cell_pos_x") as PackedFloat32Array
	var pos_y: PackedFloat32Array = cells.get("cell_pos_y") as PackedFloat32Array
	var alive: PackedByteArray = cells.get("cell_alive") as PackedByteArray
	var alive_count: int = 0
	var max_radius: float = 0.0
	for i in range(alive.size()):
		if alive[i] == 0:
			continue
		alive_count += 1
		max_radius = maxf(max_radius, sqrt(pos_x[i] * pos_x[i] + pos_y[i] * pos_y[i]))
	print("NUMERIC_HEALTH: cells=%d alive=%d non_finite=%d final_non_finite=%d pinned=%d max_radius=%.1f" % [
		int(cells.call("size")), alive_count, non_finite, final_non_finite, pinned_at_center, max_radius])
	_check(final_non_finite == 0, "no cell may hold NaN/inf position (%d found)" % final_non_finite)
	_check(pinned_at_center == 0, "no cell may be pinned at dish centre (%d found)" % pinned_at_center)
	_check(max_radius <= 200.5, "every cell must stay inside the dish (max_radius=%.1f)" % max_radius)
	_check(alive_count > 0, "cells must survive")
	manager.free()
	environment.free()
	print("NumericHealthProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)

func _count_non_finite(cells: RefCounted) -> int:
	var pos_x: PackedFloat32Array = cells.get("cell_pos_x") as PackedFloat32Array
	var pos_y: PackedFloat32Array = cells.get("cell_pos_y") as PackedFloat32Array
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
	var pos_x: PackedFloat32Array = cells.get("cell_pos_x") as PackedFloat32Array
	var pos_y: PackedFloat32Array = cells.get("cell_pos_y") as PackedFloat32Array
	var vel_x: PackedFloat32Array = cells.get("cell_vel_x") as PackedFloat32Array
	var vel_y: PackedFloat32Array = cells.get("cell_vel_y") as PackedFloat32Array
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
