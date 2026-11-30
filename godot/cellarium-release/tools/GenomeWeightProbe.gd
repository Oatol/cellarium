extends SceneTree
## v0.67.0 闸门：基因组里的神经权重模板必须被建细胞流程真正采用。
## 编辑器把权重写进 `draft.neural_weights`；`register_zygote` 应把它原样复制到
## `cells.neural_weights`，而不是用 hash 随机播种。
## 运行：Godot console.exe --headless --path . --script res://tools/GenomeWeightProbe.gd

const WEIGHT_COUNT: int = 64

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("GENOME_WEIGHT: FAIL ", message)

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

	# 模板：只接「前进 = +2×营养梯度（槽 8）」，其余全 0。
	var template: PackedFloat32Array = PackedFloat32Array()
	template.resize(WEIGHT_COUNT)
	template.fill(0.0)
	template[8] = 1.0            # hidden[0] ← 槽 8
	template[40 + 0] = 2.0       # output[0]（前进）← hidden[0]
	template[40 + 4] = -2.0      # output[1]（转向）← hidden[0]

	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.call("set_development_program", [])
	genome.set("neural_weights", template)
	_check((genome.get("neural_weights") as PackedFloat32Array).size() == WEIGHT_COUNT,
		"genome must carry the 64-weight template")
	manager.call("register_zygote", 1, 0, -1, genome, Vector2.ZERO, 0.8, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	var applied: PackedFloat32Array = cells.get("neural_weights") as PackedFloat32Array
	print("GENOME_WEIGHT: cells=%d weights=%d" % [int(cells.call("size")), applied.size()])
	var identical: bool = applied.size() >= WEIGHT_COUNT
	if identical:
		for i in range(WEIGHT_COUNT):
			if absf(applied[i] - template[i]) > 1e-6:
				identical = false
				break
	_check(identical, "zygote must adopt the genome's neural weight template verbatim")

	# 对照组：模板为空时必须回退到 hash 随机播种（旧行为）。
	var plain: RefCounted = genome_script.new() as RefCounted
	plain.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	plain.call("set_development_program", [])
	manager.call("register_zygote", 2, 1, -1, plain, Vector2(20.0, 0.0), 0.8, 0)
	var plain_weights: PackedFloat32Array = cells.get("neural_weights") as PackedFloat32Array
	var has_nonzero: bool = false
	for i in range(WEIGHT_COUNT, plain_weights.size()):
		if absf(plain_weights[i]) > 1e-6:
			has_nonzero = true
			break
	print("GENOME_WEIGHT: fallback_nonzero=%s" % str(has_nonzero))
	_check(has_nonzero, "empty template must fall back to seeded random weights")
	manager.free()
	environment.free()
	print("GenomeWeightProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
