extends SceneTree
## 渲染 shader 闸门：验证 Godot 4 canvas_item shader 能用 MultiMesh 的
## INSTANCE_CUSTOM 索引一张 RGBA32F 参数纹理，从单个 quad 里画出
## 「完整圆细胞体 + 粗膜带 + 内膜环 + 核 + 细胞器」。
##
## v0.57.0：契约从「接触弦把膜切平」改成「**细胞是完整圆，重叠处两条膜弧自然交叉**」
## （Cell Lab 官方版做法）。断言相应改为：圆内任意点都是 body 色、半径之外是背景、
## 膜带画在半径内侧。
##
## 需要真实窗口（headless 无渲染），像素断言全部程序化，不截图、不动鼠标。
## 运行：Godot_v4.7.2-stable_win64_console.exe --path <project> \
##        --script res://tools/ShaderMembraneProbe.gd

const SHADER_PATH: String = "res://shaders/cell_membrane.gdshader"
## v0.56.0：16 -> 32。一个 texel 只装一条弦（a.xy, b.zw），弦槽位 4..15，细胞器 16..20。
## 旧值 16 配「每 texel 塞 2 条」的打包，与 shader 的 fetch4 步长不一致，读到的全是错位数据。
const PARAM_TEXELS: int = 32
const CELL_RADIUS: float = 40.0
## 必须与 CellShaderLayer.CELL_PAD 一致：quad 比细胞大这一圈，轮廓才不会被切。
const CELL_PAD: float = 1.30

var _failures: int = 0
var _checks: int = 0

const BG: Color = Color(0.05, 0.05, 0.08, 1.0)
const BODY: Color = Color(1.0, 0.2, 0.2, 0.6)
const OUTLINE: Color = Color(0.1, 0.05, 0.05, 1.0)

func _initialize() -> void:
	_run.call_deferred()

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		push_error("ShaderMembraneProbe: " + message)

func _run() -> void:
	var shader: Shader = load(SHADER_PATH) as Shader
	if shader == null:
		push_error("ShaderMembraneProbe: shader missing " + SHADER_PATH)
		print("ShaderMembraneProbe: checks=0 failures=1")
		quit(1)
		return

	# 背景板：给像素断言一个确定底色。
	var bg: ColorRect = ColorRect.new()
	bg.color = BG
	bg.size = Vector2(400, 300)
	root.add_child(bg)

	# 三个细胞：A 与 B 重叠 1.6r（产生两段交叉膜弧），C 独立。
	# v0.57.0：B 原来放在 1.0r 处，B 的膜带正好压在 A 的圆心上，中心像素断言失效。
	var centers: Array[Vector2] = [Vector2(100, 100), Vector2(164, 100), Vector2(300, 200)]
	var params: PackedFloat32Array = PackedFloat32Array()
	params.resize(centers.size() * PARAM_TEXELS * 4)
	for i in range(centers.size()):
		var base: int = i * PARAM_TEXELS * 4
		params[base + 0] = BODY.r
		params[base + 1] = BODY.g
		params[base + 2] = BODY.b
		params[base + 3] = BODY.a
		params[base + 4] = OUTLINE.r
		params[base + 5] = OUTLINE.g
		params[base + 6] = OUTLINE.b
		params[base + 7] = OUTLINE.a
		# 核与细胞器关闭：本闸门只验证膜形状，避免与像素断言冲突。
		params[base + 8] = 0.0
		params[base + 9] = 0.0
		params[base + 10] = 0.0
		params[base + 11] = 0.0
		params[base + 12] = 0.0
		params[base + 13] = 0.0
		params[base + 14] = 0.0
		params[base + 15] = 0.0

	var image: Image = Image.create(centers.size() * PARAM_TEXELS, 1, false, Image.FORMAT_RGBAF)
	for texel in range(centers.size() * PARAM_TEXELS):
		var o: int = texel * 4
		image.set_pixel(texel, 0, Color(params[o], params[o + 1], params[o + 2], params[o + 3]))
	var param_texture: ImageTexture = ImageTexture.create_from_image(image)

	var multimesh: MultiMesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_2D
	multimesh.use_custom_data = true
	var quad: QuadMesh = QuadMesh.new()
	quad.size = Vector2.ONE
	multimesh.mesh = quad
	multimesh.instance_count = centers.size()
	for i in range(centers.size()):
		var xform: Transform2D = Transform2D(
			Vector2(CELL_RADIUS * 2.0 * CELL_PAD, 0.0), Vector2(0.0, CELL_RADIUS * 2.0 * CELL_PAD), centers[i]
		)
		multimesh.set_instance_transform_2d(i, xform)
		multimesh.set_instance_custom_data(i, Color(float(i), 0.0, 0.0, 0.0))

	var material: ShaderMaterial = ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("cell_params", param_texture)
	material.set_shader_parameter("cell_count", centers.size())
	material.set_shader_parameter("tex_width", float(centers.size() * PARAM_TEXELS))
	# 本探针只用一行：cells_per_row = 细胞数，于是所有细胞的 row 都是 0。
	material.set_shader_parameter("tex_rows", 1.0)
	material.set_shader_parameter("cells_per_row", float(centers.size()))
	material.set_shader_parameter("cell_pad", CELL_PAD)

	var layer: MultiMeshInstance2D = MultiMeshInstance2D.new()
	layer.multimesh = multimesh
	layer.material = material
	root.add_child(layer)

	await process_frame
	await RenderingServer.frame_post_draw
	await process_frame
	await RenderingServer.frame_post_draw

	var captured: Image = root.get_texture().get_image()
	if captured == null:
		push_error("ShaderMembraneProbe: viewport readback failed")
		print("ShaderMembraneProbe: checks=%d failures=%d" % [_checks, _failures + 1])
		quit(1)
		return

	var width: int = captured.get_width()
	var height: int = captured.get_height()
	print("ShaderMembraneProbe: viewport=%dx%d" % [width, height])

	_check(width >= 400 and height >= 300, "viewport smaller than expected")

	# 1) 细胞 A 体内：应读到 body 色叠在背景上（r 高、g 低）。
	var body_pixel: Color = captured.get_pixel(100, 100)
	print("ShaderMembraneProbe: body=(%.3f,%.3f,%.3f,%.3f)" % [
		body_pixel.r, body_pixel.g, body_pixel.b, body_pixel.a
	])
	_check(body_pixel.r > 0.5, "cell body must be visible at center (r=%.3f)" % body_pixel.r)
	_check(body_pixel.g < 0.3, "cell body must not be background (g=%.3f)" % body_pixel.g)

	# 2) 背景：远离所有细胞处必须是背景色。
	var bg_pixel: Color = captured.get_pixel(360, 40)
	_check(absf(bg_pixel.r - BG.r) < 0.06 and absf(bg_pixel.g - BG.g) < 0.06,
		"far pixel must stay background (%.3f,%.3f)" % [bg_pixel.r, bg_pixel.g])

	# 3) v0.57.0 契约：**细胞是完整圆**，不再被接触弦切平。
	#    A 中心 (100,100) 半径 40，x=118 落在圆内 → 必须是 body 色（r 高）。
	var clip_pixel: Color = captured.get_pixel(118, 100)
	print("ShaderMembraneProbe: inside=(%.3f,%.3f,%.3f,%.3f)" % [
		clip_pixel.r, clip_pixel.g, clip_pixel.b, clip_pixel.a
	])
	_check(clip_pixel.r > 0.5, "cell must be a full circle, no chord clip (r=%.3f)" % clip_pixel.r)

	# 4) 半径之外必须是背景：膜带外沿就是细胞边界，不得外溢。
	var outside_pixel: Color = captured.get_pixel(100, 145)
	print("ShaderMembraneProbe: outside=(%.3f,%.3f,%.3f,%.3f)" % [
		outside_pixel.r, outside_pixel.g, outside_pixel.b, outside_pixel.a
	])
	_check(outside_pixel.r < 0.2, "beyond radius must stay background (r=%.3f)" % outside_pixel.r)

	# 5) 膜是**粗带**：半径 0.9r 处（y=100-36）必须是 outline 色（暗）。
	var band_pixel: Color = captured.get_pixel(100, 64)
	print("ShaderMembraneProbe: band=(%.3f,%.3f,%.3f,%.3f)" % [
		band_pixel.r, band_pixel.g, band_pixel.b, band_pixel.a
	])
	_check(band_pixel.r < 0.3, "membrane band must be drawn inside the rim (r=%.3f)" % band_pixel.r)

	# 6) 独立细胞 C 完整：中心是 body 色。
	var solo_pixel: Color = captured.get_pixel(300, 200)
	_check(solo_pixel.r > 0.5, "standalone cell body must be visible (r=%.3f)" % solo_pixel.r)

	print("ShaderMembraneProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)
