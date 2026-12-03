extends SceneTree
## v0.63.0 闸门：6 个行为输出里「非前进/转向」的四项必须真的有效果。
##   输出[2] 攻击   → 邻近异种细胞掉能量
##   输出[3] 吞噬   → 摄食速率提升（同营养场下能量增量更大）
##   输出[4] 分泌   → 场通道 4 上升，通道 0 不变
##   输出[5] 静止   → 位移归零
## 运行：Godot console.exe --headless --path . --script res://tools/BehaviorOutputProbe.gd

const TICK_DT: float = 1.0 / 60.0

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("BEHAVIOR_OUTPUT: FAIL ", message)

func _make_manager(nutrient: float, oxygen: float = 0.0) -> Dictionary:
	var environment: Node = load("res://scripts/system/EnvironmentManager.gd").new() as Node
	environment.nutrient_density = nutrient
	environment.oxygen_fraction = oxygen
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 100.0
	environment.food_spawn_amount = 0.0
	environment.food_source_count = 0
	environment._ready()
	var manager: Node = load("res://scripts/system/OrganismManager.gd").new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 100.0
	manager.base_metabolic_cost = 0.0
	manager._ready()
	return {"environment": environment, "manager": manager}

func _make_genome() -> RefCounted:
	var genome: RefCounted = load("res://scripts/core/data/Genome.gd").new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.call("set_development_program", [])
	return genome

## 输出[2] 攻击：两个异种细胞相邻，攻击者拉满攻击意图后猎物必须掉能量。
func _check_attack() -> void:
	var w: Dictionary = _make_manager(0.0)
	var manager: Node = w["manager"]
	var cells: RefCounted = manager.get("cells") as RefCounted
	var genome: RefCounted = _make_genome()
	manager.call("register_zygote", 1, 0, -1, genome, Vector2(-6.0, 0.0), 0.8, 0)
	manager.call("register_zygote", 2, 1, -1, genome, Vector2(6.0, 0.0), 0.8, 0)
	var energies: PackedFloat32Array = cells.get("cell_energy")
	energies[0] = 0.8
	energies[1] = 0.8
	cells.set("cell_energy", energies)
	var intents: PackedFloat32Array = cells.get("behavior_intents")
	intents[0 * 6 + 2] = 1.0
	cells.set("behavior_intents", intents)
	var prey_before: float = float((cells.get("cell_energy") as PackedFloat32Array)[1])
	manager.call("_apply_predation", TICK_DT)
	var prey_after: float = float((cells.get("cell_energy") as PackedFloat32Array)[1])
	print("BEHAVIOR_OUTPUT: attack prey %.4f -> %.4f" % [prey_before, prey_after])
	_check(prey_after < prey_before - 0.0001, "attack intent must drain the prey")
	manager.free()
	(w["environment"] as Node).free()

## 输出[3] 吞噬：同一营养场、同样时长，拉满吞噬意图的细胞能量增量必须更大。
func _check_phagocytosis() -> void:
	var gains: Array[float] = []
	for boost in [0.0, 1.0]:
		var w: Dictionary = _make_manager(0.8)
		var manager: Node = w["manager"]
		var environment: Node = w["environment"]
		var cells: RefCounted = manager.get("cells") as RefCounted
		var genome: RefCounted = _make_genome()
		# 初始能量必须低于 CELL_ENERGY_MAX(0.36)，否则每 tick 被钳回上限，
		# 增量恒为负、两档都一样 —— 断言会「因为都等于 -0.14」而假通过。
		manager.call("register_zygote", 1, 0, -1, genome, Vector2.ZERO, 0.1, 0)
		var intents: PackedFloat32Array = cells.get("behavior_intents")
		intents[0 * 6 + 3] = boost
		cells.set("behavior_intents", intents)
		# v0.90.0：异养型改吃食物颗粒 —— 放一个颗粒，直接驱动 `_apply_food_intake`。
		var store: RefCounted = environment.get("food_store") as RefCounted
		store.call("spawn", Vector2.ZERO, 1.0)
		var before: float = float((cells.get("cell_energy") as PackedFloat32Array)[0])
		for _tick in range(30):
			manager.call("_apply_food_intake", TICK_DT)
		var after: float = float((cells.get("cell_energy") as PackedFloat32Array)[0])
		gains.append(after - before)
		manager.free()
		environment.free()
	print("BEHAVIOR_OUTPUT: phagocytosis gain base=%.6f boosted=%.6f" % [gains[0], gains[1]])
	_check(gains[1] > gains[0] * 1.2, "phagocytosis intent must raise feeding rate (base=%.6f boosted=%.6f)" % [
		gains[0], gains[1]])

## 输出[4] 分泌：通道 4 上升、通道 0 不变。
func _check_secretion() -> void:
	var w: Dictionary = _make_manager(0.0)
	var manager: Node = w["manager"]
	var environment: Node = w["environment"]
	var cells: RefCounted = manager.get("cells") as RefCounted
	var genome: RefCounted = _make_genome()
	manager.call("register_zygote", 1, 0, -1, genome, Vector2.ZERO, 0.8, 0)
	var intents: PackedFloat32Array = cells.get("behavior_intents")
	intents[0 * 6 + 4] = 0.75
	cells.set("behavior_intents", intents)
	var before: Array = (environment.get("field").call("get_state_snapshot") as Array).duplicate(true)
	manager.call("_apply_signal_secretion", TICK_DT)
	environment.call("advance_field_tick")
	var after: Array = environment.get("field").call("get_state_snapshot") as Array
	var signal_grew: bool = after[4] != before[4]
	var nutrient_same: bool = after[0] == before[0]
	print("BEHAVIOR_OUTPUT: secretion signal_changed=%s nutrient_same=%s" % [str(signal_grew), str(nutrient_same)])
	_check(signal_grew, "secretion intent must inject into signal channel")
	_check(nutrient_same, "secretion must not create nutrient energy")
	manager.free()
	environment.free()

## 输出[5] 静止：位移必须归零。
func _check_rest() -> void:
	var w: Dictionary = _make_manager(0.0)
	var manager: Node = w["manager"]
	var cells: RefCounted = manager.get("cells") as RefCounted
	var genome: RefCounted = _make_genome()
	manager.call("register_zygote", 1, 0, -1, genome, Vector2.ZERO, 0.8, 0)
	var intents: PackedFloat32Array = cells.get("behavior_intents")
	intents[0 * 6 + 0] = 1.0
	intents[0 * 6 + 5] = 1.0
	cells.set("behavior_intents", intents)
	var before_x: float = float((cells.get("cell_pos_x") as PackedFloat64Array)[0])
	(load("res://scripts/system/CellBehavior.gd") as Script).call(
		"apply_cached_intents", cells, TICK_DT, 12.0)
	var after_x: float = float((cells.get("cell_pos_x") as PackedFloat64Array)[0])
	print("BEHAVIOR_OUTPUT: rest dx=%.6f" % (after_x - before_x))
	_check(absf(after_x - before_x) < 0.000001, "rest intent must suppress movement (dx=%.6f)" % (after_x - before_x))
	manager.free()
	(w["environment"] as Node).free()

func _initialize() -> void:
	await process_frame
	_check_attack()
	_check_phagocytosis()
	_check_secretion()
	_check_rest()
	print("BehaviorOutputProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
