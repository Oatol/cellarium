extends SceneTree
## 渲染 shader 闸门：验证 Godot 4 canvas_item shader 能用 MultiMesh 的
## INSTANCE_CUSTOM 索引一张 RGBA32F 参数纹理，从单个 quad 里画出
## 「圆细胞体 + 粗膜带 + 内膜环 + 核 + 细胞器 + 共享弦切平的接触面」。
##
## v0.59.0 契约：**有弦数据就切平，没有弦数据就是完整圆**。两条都要验：
##   - A/B 重叠但不写弦 → 完整圆（弦槽位全 0 时 `half_plane` 返回 -1e9，不参与裁剪）
##   - C 写一条弦 → 弦外那一段被切掉，切边上有膜带
## 只有第一条的话，「shader 完全不读弦」也能过闸门 —— v0.57.0 就是这么漏掉机制的。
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
const BLUE: Color = Color(0.15, 0.35, 1.0, 0.6)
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
	bg.size = Vector2(640, 420)
	root.add_child(bg)

	# 九个细胞（**必须包含斜向与竖直布置**，见 v0.59.2 的教训）：
	#   A/B  重叠 1.6r 但**不写弦** → 验证「无弦 = 完整圆」
	#   C    一条竖弦（弦心距 0.8r）→ 验证「有弦 = 切平 + 切边有膜」
	#   G/H  水平布置（弦是竖直线）0.60r 深度重叠，各写**自己的那条真实弦**
	#        → 验证「共享弦不变式」：两侧切面必须落在同一条直线上
	#   I/J  30° 斜向布置（弦是斜线）→ 验证 y 轴方向正确
	#   K/L  竖直布置（弦是水平线）→ 验证「彻底反过来」那一类
	# v0.59.2 之前这里只有水平排列：弦是竖直线，y 轴镜像后**看起来完全正常**，
	# 于是 shader 里 `p.y` 与世界 y 反向的缺陷躲过了所有闸门（用户实测才发现）。
	var centers: Array[Vector2] = [
		Vector2(100, 100), Vector2(164, 100), Vector2(300, 200),
		Vector2(150, 250), Vector2(174, 250),
		Vector2(0, 0), Vector2(0, 0), Vector2(0, 0), Vector2(0, 0)
	]
	# 斜向/竖直两对的位置按真实几何算，避免手算出错。
	var diag_mid: Vector2 = Vector2(470, 110)
	var diag_axis: Vector2 = Vector2(cos(deg_to_rad(30.0)), sin(deg_to_rad(30.0)))
	var vert_mid: Vector2 = Vector2(470, 300)
	var vert_axis: Vector2 = Vector2(0.0, 1.0)
	centers[5] = diag_mid - diag_axis * 24.0
	centers[6] = diag_mid + diag_axis * 24.0
	centers[7] = vert_mid - vert_axis * 24.0
	centers[8] = vert_mid + vert_axis * 24.0
	var params: PackedFloat32Array = PackedFloat32Array()
	params.resize(centers.size() * PARAM_TEXELS * 4)
	for i in range(centers.size()):
		var base: int = i * PARAM_TEXELS * 4
		# 每对里后一个细胞染成蓝色，这样「哪一侧显示谁的颜色」就能直接判读。
		var body: Color = BLUE if (i == 6 or i == 8) else BODY
		params[base + 0] = body.r
		params[base + 1] = body.g
		params[base + 2] = body.b
		params[base + 3] = body.a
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
	# C（index 2）写一条弦：把圆在 x = 300 + 32 处切平。
	# 半径 40、弦心距 32 → h = 24 → 端点相对圆心 (32, ±24)，除以半径 40 得 (0.8, ±0.6)。
	# 这与原生 `circle_chord_local()` 的输出归一化一致（端点除以本细胞半径）。
	var chord_base: int = 2 * PARAM_TEXELS * 4 + 4 * 4
	params[chord_base + 0] = 0.8
	params[chord_base + 1] = -0.6
	params[chord_base + 2] = 0.8
	params[chord_base + 3] = 0.6
	# G/H（index 3/4）是 0.60r 的一对深度重叠，各写**自己那条**真实弦。
	# s = 24、r = 40 → 弦心距 d = (s² − r² + r²)/(2s) = s/2 = 12 = 0.30r，
	# 半弦长 h = sqrt(40² − 12²) = 38.16 → 0.954r。两侧端点换算到世界坐标都落在 x = 162。
	# 这条闸门专门抓「按各自圆心平移切面」的钳制：那样 G 的切面会跑到 166、H 跑到 158，
	# 162 附近就露出细胞体而不是膜带。
	var half_chord: float = sqrt(40.0 * 40.0 - 12.0 * 12.0) / 40.0
	var chord_g: int = 3 * PARAM_TEXELS * 4 + 4 * 4
	params[chord_g + 0] = 0.30
	params[chord_g + 1] = -half_chord
	params[chord_g + 2] = 0.30
	params[chord_g + 3] = half_chord
	var chord_h: int = 4 * PARAM_TEXELS * 4 + 4 * 4
	params[chord_h + 0] = -0.30
	params[chord_h + 1] = half_chord
	params[chord_h + 2] = -0.30
	params[chord_h + 3] = -half_chord

	# I/J 与 K/L：两对 1.20r 的重叠，各写**自己那条真实弦**。
	# 弦心距 = s/2 = 0.60r，半弦长 = sqrt(r² − (s/2)²) = 0.80r —— 与原生
	# `circle_chord_local()` 对等半径的解析解一致。端点先按世界坐标算再换算到
	# 各细胞局部（减圆心、除半径），这样斜向/竖直两组的「共享弦」由构造保证。
	for pair in [[5, 6, diag_mid, diag_axis], [7, 8, vert_mid, vert_axis]]:
		var ia: int = int(pair[0])
		var ib: int = int(pair[1])
		var mid: Vector2 = pair[2]
		var axis: Vector2 = pair[3]
		var perp: Vector2 = Vector2(-axis.y, axis.x)
		var pa: Vector2 = mid + perp * 32.0
		var pb: Vector2 = mid - perp * 32.0
		var off_a: int = ia * PARAM_TEXELS * 4 + 4 * 4
		var la: Vector2 = (pa - centers[ia]) / CELL_RADIUS
		var lb2: Vector2 = (pb - centers[ia]) / CELL_RADIUS
		params[off_a + 0] = la.x
		params[off_a + 1] = la.y
		params[off_a + 2] = lb2.x
		params[off_a + 3] = lb2.y
		var off_b: int = ib * PARAM_TEXELS * 4 + 4 * 4
		var lb3: Vector2 = (pa - centers[ib]) / CELL_RADIUS
		var lb4: Vector2 = (pb - centers[ib]) / CELL_RADIUS
		params[off_b + 0] = lb3.x
		params[off_b + 1] = lb3.y
		params[off_b + 2] = lb4.x
		params[off_b + 3] = lb4.y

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

	_check(width >= 640 and height >= 420, "viewport smaller than expected")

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

	# 7) v0.59.0 契约：**写了弦就要切平**。C 的弦在 x=332（圆心 300 + 0.8*40）。
	#    (338,200) 距圆心 38 < 40，本来在圆内，被弦切掉后必须是背景。
	var cut_pixel: Color = captured.get_pixel(338, 200)
	print("ShaderMembraneProbe: cut=(%.3f,%.3f,%.3f,%.3f)" % [
		cut_pixel.r, cut_pixel.g, cut_pixel.b, cut_pixel.a
	])
	_check(cut_pixel.r < 0.2, "chord must clip the cap beyond the shared chord (r=%.3f)" % cut_pixel.r)
	# 切边是**直线**：同样在弦外、但 y 偏移 10 像素处也必须是背景。
	var cut_pixel2: Color = captured.get_pixel(338, 190)
	_check(cut_pixel2.r < 0.2, "chord cut must be a straight edge, not an arc (r=%.3f)" % cut_pixel2.r)
	# 8) 切边上也要有膜带：弦内 6 像素（x=326）落在 sd∈[-0.18,0] 的膜带里，应是暗色。
	var edge_pixel: Color = captured.get_pixel(326, 200)
	print("ShaderMembraneProbe: cut_band=(%.3f,%.3f,%.3f,%.3f)" % [
		edge_pixel.r, edge_pixel.g, edge_pixel.b, edge_pixel.a
	])
	_check(edge_pixel.r < 0.3, "membrane band must follow the flat contact face (r=%.3f)" % edge_pixel.r)

	# 9) v0.59.1 契约：**共享弦不变式**。G/H 是 0.60r 的一对，真实弦都落在 x = 162。
	#    两侧膜带各向内占 0.18r = 7.2px，合起来是 155..169 的一条连续带。
	#    162±6 必须是膜带（暗）。若切面被按各自圆心平移（曾出现的 bug），
	#    G 的切面跑到 166、H 跑到 158，156/168 就会落进细胞体（亮）→ 断言失败。
	var shared_left: Color = captured.get_pixel(156, 250)
	print("ShaderMembraneProbe: shared_left=(%.3f,%.3f,%.3f,%.3f)" % [
		shared_left.r, shared_left.g, shared_left.b, shared_left.a
	])
	_check(shared_left.r < 0.3, "shared chord: G side must be membrane band, not body (r=%.3f)" % shared_left.r)
	var shared_right: Color = captured.get_pixel(168, 250)
	print("ShaderMembraneProbe: shared_right=(%.3f,%.3f,%.3f,%.3f)" % [
		shared_right.r, shared_right.g, shared_right.b, shared_right.a
	])
	_check(shared_right.r < 0.3, "shared chord: H side must be membrane band, not body (r=%.3f)" % shared_right.r)
	# 而两侧 0.55r 处必须还是细胞体：切面只落在弦上，不能把细胞整块吃掉。
	var body_g: Color = captured.get_pixel(140, 250)
	_check(body_g.r > 0.5, "G body must survive behind the shared chord (r=%.3f)" % body_g.r)
	var body_h: Color = captured.get_pixel(184, 250)
	_check(body_h.r > 0.5, "H body must survive behind the shared chord (r=%.3f)" % body_h.r)

	# 10) v0.59.2 契约：**斜向与竖直布置也必须切在自己的弦上**。
	#     判据：在共享弦两侧各 0.30r 处取样（0.18r 的膜带之外、0.60r 的弦之内），
	#     靠中点那一侧必须显示「本侧细胞」的颜色。
	#     若 shader 的局部 y 轴与世界 y 反向（v0.59.2 修掉的缺陷），弦被镜像成另一条线，
	#     30° 时两侧颜色错位，90° 时近侧细胞直接盖住远侧 —— 这四条都会失败。
	for pair in [[diag_mid, diag_axis, 5, 6, "30deg"], [vert_mid, vert_axis, 7, 8, "90deg"]]:
		var mid: Vector2 = pair[0]
		var axis: Vector2 = pair[1]
		var probe_a: Color = captured.get_pixel(
			int(round(mid.x - axis.x * 12.0)), int(round(mid.y - axis.y * 12.0)))
		var probe_b: Color = captured.get_pixel(
			int(round(mid.x + axis.x * 12.0)), int(round(mid.y + axis.y * 12.0)))
		print("ShaderMembraneProbe: %s sideA=(%.3f,%.3f,%.3f) sideB=(%.3f,%.3f,%.3f)" % [
			String(pair[4]), probe_a.r, probe_a.g, probe_a.b, probe_b.r, probe_b.g, probe_b.b])
		_check(probe_a.r > 0.35 and probe_a.b < 0.30,
			"%s: near side of cell %d must show its own body (r=%.3f b=%.3f)" % [
				String(pair[4]), int(pair[2]), probe_a.r, probe_a.b])
		_check(probe_b.b > 0.35 and probe_b.r < 0.30,
			"%s: far side of cell %d must show its own body (r=%.3f b=%.3f)" % [
				String(pair[4]), int(pair[3]), probe_b.r, probe_b.b])

	print("ShaderMembraneProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)
