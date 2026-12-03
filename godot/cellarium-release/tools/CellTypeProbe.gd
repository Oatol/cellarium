extends SceneTree
## v0.88.0 闸门：细胞类型必须有**真实功能差异**（第一切片：营养级）。
##
## 参考口径：
##   Cell Lab —— zygote 异养 / photocyte 光合 / phagocyte 吃食物颗粒 /
##               devorocyte 吞噬细胞 / keratinocyte 角质护甲 / flagellocyte 鞭毛无产能
##   Alien    —— Attacker 主动攻击 / Defender 防御 / Muscle 运动 / Depot 储能
##
## 运行：Godot console.exe --headless --path . --script res://tools/CellTypeProbe.gd

const DT: float = 1.0 / 60.0
const TYPE_ZYGOTE: int = 0
const TYPE_FLAGELLOCYTE: int = 3
const TYPE_PHOTOCYTE: int = 4
const TYPE_PHAGOCYTE: int = 6
const TYPE_DEVOROCYTE: int = 7
const TYPE_KERATINOCYTE: int = 8

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("CELL_TYPE: FAIL ", message)

func _initialize() -> void:
	await process_frame
	_test_intake()
	_test_predation()
	_test_flagellate_speed()
	print("CELL_TYPE: checks=%d failures=%d" % [_checks, _failures])

## 单细胞世界：均匀光照 0.6、营养 1.0，代谢与移动成本清零，只观察「摄取」。
func _single(type_id: int) -> Dictionary:
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 240.0
	environment.light_source_mode = 0
	environment.light_intensity = 0.6
	environment._ready()
	environment.call("apply_light_settings")
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 240.0
	manager.cell_radius = 7.0
	manager._ready()
	manager.set("base_metabolic_cost", 0.0)
	manager.set("movement_energy_cost", 0.0)
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.call("set_development_program", [])
	var constants: Dictionary = genome_script.get_script_constant_map()
	genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)))
	genome.set("max_cells_per_organism", int(constants.get("UNLIMITED_CELLS", -1)))
	genome.call("set_modes", genome_script.call("solo_photo_modes"))
	manager.call("register_zygote", 1, 0, -1, genome, Vector2.ZERO, 0.1, type_id)
	var cells: RefCounted = manager.get("cells") as RefCounted
	cells.set("cell_type", PackedByteArray([type_id]))
	return {"manager": manager, "environment": environment, "cells": cells}

func _free(ctx: Dictionary) -> void:
	(ctx["manager"] as Node).free()
	(ctx["environment"] as Node).free()

## 跑一 tick，返回能量增量。
## 跑一 tick，返回能量增量。`with_food` 决定是否在细胞脚下放一个食物颗粒。
func _intake_delta(type_id: int, with_food: bool = false) -> float:
	var ctx: Dictionary = _single(type_id)
	var manager: Node = ctx["manager"]
	var cells: RefCounted = ctx["cells"]
	var energies: PackedFloat32Array = cells.get("cell_energy")
	energies[0] = 0.1
	cells.set("cell_energy", energies)
	if with_food:
		var store: RefCounted = (ctx["environment"] as Node).get("food_store") as RefCounted
		store.call("spawn", Vector2.ZERO, 0.8)
	manager.call("advance_physics_tick", DT)
	var after: float = float((cells.get("cell_energy") as PackedFloat32Array)[0])
	_free(ctx)
	return after - 0.1

func _test_intake() -> void:
	# v0.90.0：异养型改吃食物颗粒（Cell Lab Food[]），不再从营养场取能。
	var zygote: float = _intake_delta(TYPE_ZYGOTE, true)
	var zygote_no_food: float = _intake_delta(TYPE_ZYGOTE, false)
	var photo: float = _intake_delta(TYPE_PHOTOCYTE)
	var phago: float = _intake_delta(TYPE_PHAGOCYTE, true)
	var devoro: float = _intake_delta(TYPE_DEVOROCYTE)
	var flagella: float = _intake_delta(TYPE_FLAGELLOCYTE, true)
	print("CELL_TYPE: intake zygote=%.8f zygote_no_food=%.8f photo=%.8f phago=%.8f devoro=%.8f flagella=%.8f" % [
		zygote, zygote_no_food, photo, phago, devoro, flagella])
	_check(zygote > 0.0, "zygote must gain from a food particle")
	_check(absf(zygote_no_food) < 1e-7,
		"zygote must gain nothing from the nutrient field alone (got %.9f)" % zygote_no_food)
	_check(photo > 0.0, "photocyte must gain from the light field")
	_check(phago > zygote * 1.5,
		"phagocyte food intake must beat zygote (phago=%.8f zygote=%.8f)" % [phago, zygote])
	_check(devoro > 0.0 and devoro < photo * 0.6,
		"devorocyte light intake must be weak but non-zero (devoro=%.8f photo=%.8f)" % [devoro, photo])
	_check(absf(flagella) < 1e-7,
		"flagellocyte must not eat food (got %.9f)" % flagella)

## 捕食：掠食细胞在**没有任何攻击意图**时也必须攻击；角质猎物被抽取更少。
func _predation_drain(predator_type: int, prey_type: int) -> float:
	var ctx: Dictionary = _predation_world(predator_type, prey_type)
	var events: Array[Dictionary] = _run_predation(ctx)
	var drained: float = 0.0
	if not events.is_empty():
		drained = float(events[0].get("drained", 0.0))
	_free(ctx)
	return drained

func _predation_world(predator_type: int, prey_type: int) -> Dictionary:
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
	for i in range(2):
		var genome: RefCounted = genome_script.new() as RefCounted
		genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
		genome.call("set_development_program", [])
		genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)))
		genome.set("max_cells_per_organism", int(constants.get("UNLIMITED_CELLS", -1)))
		genome.call("set_modes", genome_script.call("solo_photo_modes"))
		manager.call("register_zygote", i + 1, i, -1, genome, Vector2(12.0 * i, 0.0), 0.3, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	var types: PackedByteArray = PackedByteArray()
	types.resize(2)
	types[0] = predator_type
	types[1] = prey_type
	cells.set("cell_type", types)
	var energies: PackedFloat32Array = PackedFloat32Array()
	energies.resize(2)
	energies.fill(0.3)
	cells.set("cell_energy", energies)
	# 攻击意图全 0 —— 掠食细胞必须靠**类型本能**攻击，而不是靠神经权重。
	var intents: PackedFloat32Array = PackedFloat32Array()
	intents.resize(12)
	intents.fill(0.0)
	cells.set("behavior_intents", intents)
	return {"manager": manager, "environment": environment, "cells": cells}

func _run_predation(ctx: Dictionary) -> Array[Dictionary]:
	var predation: Script = load("res://scripts/system/Predation.gd") as Script
	var physics: Script = load("res://scripts/system/CellPhysics.gd") as Script
	return predation.call("resolve_predation", ctx["cells"], physics, 1.0, 0.35, 14.0, 0.05,
		PackedFloat32Array(), PackedFloat32Array()) as Array[Dictionary]

func _test_predation() -> void:
	var plain: float = _predation_drain(TYPE_ZYGOTE, TYPE_ZYGOTE)
	var devoro: float = _predation_drain(TYPE_DEVOROCYTE, TYPE_ZYGOTE)
	var armored: float = _predation_drain(TYPE_DEVOROCYTE, TYPE_KERATINOCYTE)
	print("CELL_TYPE: predation plain=%.6f devoro=%.6f armored=%.6f" % [plain, devoro, armored])
	_check(plain <= 0.0, "a cell without attack intent and without predator type must not predate")
	_check(devoro > 0.0, "devorocyte must attack by instinct even with zero attack intent")
	_check(devoro > 0.05 * 1.2,
		"devorocyte drain must exceed the default cap (got %.6f)" % devoro)
	_check(armored > 0.0 and armored < devoro * 0.5,
		"keratinocyte prey must lose far less (armored=%.6f devoro=%.6f)" % [armored, devoro])

## 鞭毛细胞没有产能，回报是推得更快。
func _test_flagellate_speed() -> void:
	var behavior: Script = load("res://scripts/system/CellBehavior.gd") as Script
	var slow: float = _forward_speed(behavior, TYPE_ZYGOTE)
	var fast: float = _forward_speed(behavior, TYPE_FLAGELLOCYTE)
	print("CELL_TYPE: speed zygote=%.5f flagella=%.5f" % [slow, fast])
	_check(fast > slow * 1.3, "flagellocyte must move faster (zygote=%.5f flagella=%.5f)" % [slow, fast])

func _forward_speed(behavior: Script, type_id: int) -> float:
	var ctx: Dictionary = _single(type_id)
	var cells: RefCounted = ctx["cells"]
	cells.set("cell_type", PackedByteArray([type_id]))
	var outputs: PackedFloat32Array = PackedFloat32Array()
	outputs.resize(6)
	outputs.fill(0.0)
	outputs[0] = 1.0
	cells.set("cell_orientation", PackedFloat32Array([0.0]))
	cells.set("cell_vel_x", PackedFloat64Array([0.0]))
	cells.set("cell_vel_y", PackedFloat64Array([0.0]))
	behavior.call("apply_outputs_flat", cells, outputs, DT, 12.0)
	var vx: float = float((cells.get("cell_vel_x") as PackedFloat64Array)[0])
	var vy: float = float((cells.get("cell_vel_y") as PackedFloat64Array)[0])
	_free(ctx)
	return Vector2(vx, vy).length()
