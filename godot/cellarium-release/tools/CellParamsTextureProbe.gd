extends SceneTree
## v0.54.0 闸门：细胞参数纹理在高细胞数下必须仍然合法。
##
## 用户报的现象：细胞数涨到 2000+ 后细胞变成纯白，灭菌后再生成也是白的。
## 根因是参数纹理用了「1 行超宽纹理」：4000 细胞需要 4000×16 = 64000 个 texel，
## 超过 GL_MAX_TEXTURE_SIZE（通常 16384）→ 上传失败 → 采样器退回默认白纹理 →
## 每个细胞都读到 vec4(1,1,1,1)，于是整片纯白。容量一旦建坏就再也不会重建，
## 所以灭菌后新细胞仍然是白的。
##
## 本探针不需要 GPU：直接检查 CellShaderLayer 建出来的纹理尺寸与索引映射。
##
## 用法：console.exe --headless --path <proj> --script res://tools/CellParamsTextureProbe.gd

## 与 GL 的最小保证值一致；真实驱动只会更宽松。
const MAX_TEXTURE_SIZE: int = 16384
## 必须覆盖用户报告的数量级。
const TARGET_CELLS: int = 4200

var _failures: int = 0
var _checks: int = 0

func _initialize() -> void:
	_run.call_deferred()

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		push_error("CellParamsTextureProbe: " + message)

func _run() -> void:
	var scene: PackedScene = load("res://scenes/main.tscn") as PackedScene
	if scene == null:
		push_error("CellParamsTextureProbe: main.tscn missing")
		print("CellParamsTextureProbe: checks=0 failures=1")
		quit(1)
		return
	var instance: Node = scene.instantiate()
	instance.set("create_demo_organism", false)
	root.add_child(instance)
	await process_frame
	var tick_core: Node = instance.get_node_or_null("Simulation/TickCore")
	var layer: Node = instance.get_node_or_null("DishView/CellMembrane")
	if tick_core == null or layer == null:
		push_error("CellParamsTextureProbe: scene nodes missing")
		print("CellParamsTextureProbe: checks=0 failures=1")
		quit(1)
		return
	tick_core.set("running", false)

	layer.call("_ensure_capacity", TARGET_CELLS)
	await process_frame
	var capacity: int = int(layer.get("_capacity"))
	var rows: int = int(layer.get("_tex_rows"))
	var texture: Texture2D = layer.get("_texture") as Texture2D
	var constants: Dictionary = (layer.get_script() as Script).get_script_constant_map()
	var pad: float = float(constants.get("CELL_PAD", 1.0))
	var row_texels: int = int(constants.get("TEX_ROW_TEXELS", 0))
	# v0.56.0：每细胞 texel 数从 16 涨到 32（接触弦改成每条独占一个 texel）。
	var param_texels: int = int(constants.get("PARAM_TEXELS", 0))
	_check(param_texels > 0, "PARAM_TEXELS must be exported on the layer")
	if param_texels <= 0:
		param_texels = 16
	print("CellParamsTextureProbe: capacity=%d rows=%d tex=%dx%d pad=%.2f" % [
		capacity, rows, texture.get_width() if texture != null else -1,
		texture.get_height() if texture != null else -1, pad])

	_check(texture != null, "parameter texture must exist")
	if texture != null:
		_check(texture.get_width() <= MAX_TEXTURE_SIZE,
			"texture width %d exceeds GL limit %d" % [texture.get_width(), MAX_TEXTURE_SIZE])
		_check(texture.get_height() <= MAX_TEXTURE_SIZE,
			"texture height %d exceeds GL limit %d" % [texture.get_height(), MAX_TEXTURE_SIZE])
		_check(texture.get_width() == row_texels,
			"texture width %d must equal TEX_ROW_TEXELS %d" % [texture.get_width(), row_texels])
		_check(texture.get_width() * texture.get_height() >= capacity * param_texels,
			"texture holds %d texels, need %d" % [
				texture.get_width() * texture.get_height(), capacity * param_texels])
	# 每个细胞的 param_texels 个 texel 必须落在同一行内，否则 shader 的 fetch4 会跨行串味。
	var cells_per_row: int = row_texels / param_texels
	_check(cells_per_row >= 1, "cells_per_row must be positive")
	_check(capacity <= cells_per_row * rows,
		"capacity %d must fit in %d rows of %d cells" % [capacity, rows, cells_per_row])
	# quad 必须比细胞大，轮廓才有地方画（否则被直边裁成八边形）。
	_check(pad > 1.0 + 0.29 - 0.001,
		"CELL_PAD %.3f must cover outline_width + aa (0.29)" % pad)

	print("CellParamsTextureProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)
