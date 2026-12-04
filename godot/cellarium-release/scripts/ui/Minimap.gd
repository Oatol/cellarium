extends PanelContainer
## v0.91.0：小地图（沙盒悬浮窗）。
##
## 之前 `UI/Minimap` 只是个空 PanelContainer，只有 `PanelChrome` 给的标题栏。
## 现在真接细胞数据：画皿 + 光斑 + 细胞散点 + 当前视野框，并支持
##   · 点击跳转（相机中心移到点击处）
##   · 滚轮缩放（走 `CameraController.zoom_at`，沿用它的 min/max 钳制）
##   · 拖动 / 关闭（由 `PanelChrome` 的标题栏负责，本脚本不重复实现）
##
## 纯视图：不写模拟状态、不进 hash。重绘按帧节流（默认 10 帧一次），
## 8000 细胞也不会成为渲染热点。

const CELL_VISUAL_SCRIPT: Script = preload("res://scripts/rendering/CellVisualCatalog.gd")

## v0.91.3：节点路径改成**从场景根**取。本节点挂在 `UI` 下，原来的 `../Camera2D`
## 解析成 `UI/Camera2D`、`../Simulation/OrganismManager` 解析成 `UI/Simulation/...`，
## 两个都不存在 → `camera == null`。而点击跳转与滚轮缩放都走 `camera`，
## 于是整段静默跳过（拖动/关闭由 `PanelChrome` 负责，不受影响，所以只有那两个是好的）。
@export var organism_manager_path: NodePath = ^"/root/Main/Simulation/OrganismManager"
@export var environment_path: NodePath = ^"/root/Main/Simulation/EnvironmentManager"
@export var camera_path: NodePath = ^"/root/Main/Camera2D"
## 重绘间隔（帧）。60fps 下 10 帧 ≈ 6 Hz，足够看清种群轮廓。
@export var redraw_interval: int = 10
## 最多画多少个点。超过就按步长抽样，避免上千次 draw_circle。
@export var max_dots: int = 2400

var organism_manager: Node = null
var environment_manager: Node = null
var camera: Node = null

var _canvas: Control = null
var _frames: int = 0
## v0.91.4：按住画布拖动时持续移动主视图（按下即跳转，之后跟随光标）。
var _map_dragging: bool = false
var _dish_center: Vector2 = Vector2(250, 250)
var _dish_radius: float = 240.0

func _ready() -> void:
	# v0.91.1：位置/尺寸在代码里落实，不依赖 .tscn 的 anchors_preset（缺 layout_mode 时
	# 锚点会被忽略，面板落到错误位置且高度只剩最小高度，画布被压到几十像素 →
	# `_on_canvas_input` 一进来就因 radius <= 1 直接 return，表现为「点击/滚轮全无效」）。
	custom_minimum_size = Vector2(200, 268)
	set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	offset_left = 12.0
	offset_right = 12.0 + 200.0
	offset_bottom = -36.0
	offset_top = -36.0 - 268.0
	organism_manager = _find_node(organism_manager_path, "Simulation/OrganismManager")
	environment_manager = _find_node(environment_path, "Simulation/EnvironmentManager")
	camera = _resolve_camera()
	_resolve_dish()
	_canvas = Control.new()
	_canvas.name = "MapCanvas"
	_canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_canvas.custom_minimum_size = Vector2(0, 180)
	_canvas.mouse_filter = Control.MOUSE_FILTER_STOP
	_canvas.draw.connect(_on_draw)
	_canvas.gui_input.connect(_on_canvas_input)
	# v0.91.2：GameHUD 用 `call_deferred("_build_panel_chrome")` 延迟安装 chrome，
	# 所以这里 **不能** 直接 add_child —— 那时 ChromeRoot 还不存在，画布会成为面板的
	# 直接子节点、铺满整个面板并盖住标题栏（拖不动、尺寸也不对）。同样延迟一帧再挂。
	call_deferred("_attach_canvas")

## chrome 装完后再挂画布：优先放进 ChromeRoot 的 VBox（标题栏下面），
## 没有 chrome 时退回面板本身。随后把面板摆到右上角。
func _attach_canvas() -> void:
	if _canvas == null:
		return
	var host: Node = get_node_or_null("ChromeRoot")
	if host == null:
		host = self
	var parent: Node = _canvas.get_parent()
	if parent != null and parent != host:
		parent.remove_child(_canvas)
	if _canvas.get_parent() == null:
		host.add_child(_canvas)
	# 再解析一次：`_ready` 时视口可能还没有活动相机（`get_camera_2d()` 返回 null）。
	if camera == null:
		camera = _resolve_camera()
		_resolve_dish()
	if organism_manager == null:
		organism_manager = _find_node(organism_manager_path, "Simulation/OrganismManager")
	_place_top_right()
	var viewport: Viewport = get_viewport()
	if viewport != null and not viewport.size_changed.is_connected(_place_top_right):
		viewport.size_changed.connect(_place_top_right)
	_canvas.queue_redraw()

## 右上角：主视图右侧没有工具坞，不会和左下角的工具面板抢位置。
func _place_top_right() -> void:
	var viewport_rect: Rect2 = get_viewport_rect()
	var target_size: Vector2 = Vector2(200, 268)
	set_anchors_preset(Control.PRESET_TOP_LEFT)
	size = target_size
	position = Vector2(viewport_rect.size.x - target_size.x - 12.0, 96.0)

## 先按导出的绝对路径找；找不到再退回「场景根 + 相对路径」，最后退回本节点的相对路径。
## 场景根名改过（或本节点被挪到别处）时仍然能定位。
func _find_node(primary: NodePath, scene_relative: String) -> Node:
	var found: Node = get_node_or_null(primary)
	if found != null:
		return found
	var scene: Node = get_tree().current_scene
	if scene != null:
		found = scene.get_node_or_null(scene_relative)
		if found != null:
			return found
	return get_node_or_null("../" + scene_relative)

## 相机：优先问视口「当前活动的 Camera2D」—— 这条不依赖任何路径，
## 也是唯一保证拿到正在渲染那个相机的方式。
func _resolve_camera() -> Node:
	var viewport: Viewport = get_viewport()
	if viewport != null:
		var active: Camera2D = viewport.get_camera_2d()
		if active != null:
			return active
	return _find_node(camera_path, "Camera2D")

## 把皿尺寸从管理器同步进来。`_on_draw` 每次调用它，所以新建培养皿改半径后
## 小地图的比例映射立刻跟着变（闸门也直接调这个函数验）。
func sync_dish_from_manager() -> void:
	_resolve_dish()

func _resolve_dish() -> void:
	# 环境管理器是 `dish_radius` 的真相源；相机的同名字段由「新建培养皿」同步，可能滞后。
	if environment_manager != null:
		var center_value: Variant = environment_manager.get("dish_center")
		var radius_value: Variant = environment_manager.get("dish_radius")
		if center_value != null and radius_value != null:
			_dish_center = center_value as Vector2
			_dish_radius = maxf(1.0, float(radius_value))
			return
	if camera != null:
		_dish_center = camera.get("dish_center") as Vector2
		_dish_radius = maxf(1.0, float(camera.get("dish_radius")))

func _process(_delta: float) -> void:
	# 兜底：鼠标在画布外松开（或面板中途被隐藏）时收不到 release，状态会卡在拖动。
	if _map_dragging and not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		_map_dragging = false
	if not is_visible_in_tree() or _canvas == null:
		return
	_frames += 1
	if _frames % maxi(1, redraw_interval) == 0:
		_canvas.queue_redraw()

func _on_draw() -> void:
	# v0.95.1：每次重绘前重读皿尺寸。原来只在 `_ready` 里解析一次 —— 新建培养皿把
	# dish_radius 改成 480 后，小地图仍按 240 做比例映射，细胞位置整体缩在中心。
	sync_dish_from_manager()
	var size_value: Vector2 = _canvas.size
	if size_value.x < 4.0 or size_value.y < 4.0:
		return
	var center: Vector2 = size_value * 0.5
	var radius: float = maxf(1.0, minf(size_value.x, size_value.y) * 0.5 - 4.0)
	# 皿底 + 边界
	# 皿底跟随主视图的浅蓝（v0.89 起皿内是 #d9d9ff）；原来用 #0a1512 与面板底色几乎
	# 一样，画出来只剩一个绿框，看着像「什么都没画」。
	_canvas.draw_circle(center, radius, Color("#d9d9ff"))
	_canvas.draw_arc(center, radius, 0.0, TAU, 64, Color("#8f93c4"), 1.5, true)
	# 视野框：浅底上用深青，青绿在白底上会看不见。
	var view_rect: Rect2 = _view_rect(center, radius)
	_canvas.draw_rect(view_rect, Color(0.12, 0.35, 0.30, 0.10), true)
	_canvas.draw_rect(view_rect, Color("#2f7f6d"), false, 1.5)
	_draw_cells(center, radius)

func _draw_cells(center: Vector2, radius: float) -> void:
	if organism_manager == null:
		return
	var cells: RefCounted = organism_manager.get("cells") as RefCounted
	if cells == null:
		return
	var alive: PackedByteArray = cells.get("cell_alive")
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var types: PackedByteArray = cells.get("cell_type")
	var count: int = mini(alive.size(), mini(pos_x.size(), pos_y.size()))
	if count <= 0:
		return
	var scale: float = radius / maxf(1.0, _dish_radius)
	var stride: int = maxi(1, int(ceil(float(count) / float(maxi(1, max_dots)))))
	var dot_radius: float = 1.4 if stride == 1 else 1.0
	var index: int = 0
	while index < count:
		if alive[index] != 0:
			var local: Vector2 = (Vector2(pos_x[index], pos_y[index]) - _dish_center) * scale
			if local.length_squared() <= radius * radius:
				var type_id: int = int(types[index]) if index < types.size() else 0
				var color: Color = CELL_VISUAL_SCRIPT.call("role_color", type_id) as Color
				# 浅蓝底上把类型色压暗一档，否则粉彩点在浅底上糊成一片。
				_canvas.draw_circle(center + local, dot_radius,
					Color(color.r * 0.72, color.g * 0.72, color.b * 0.72, 0.95))
		index += stride

## 当前视野在皿内的矩形（画布坐标）。zoom 越大框越小。
func _view_rect(center: Vector2, radius: float) -> Rect2:
	if camera == null:
		return Rect2(center - Vector2(radius, radius) * 0.5, Vector2(radius, radius))
	var viewport: Viewport = get_viewport()
	var view_size: Vector2 = Vector2(1280, 720) if viewport == null else viewport.get_visible_rect().size
	var zoom_value: float = maxf(0.0001, float((camera.get("zoom") as Vector2).x))
	var half_world: Vector2 = view_size * 0.5 / zoom_value
	var scale: float = radius / maxf(1.0, _dish_radius)
	var camera_center: Vector2 = camera.get("position") as Vector2
	var rect_center: Vector2 = center + (camera_center - _dish_center) * scale
	var rect_size: Vector2 = half_world * 2.0 * scale
	rect_size = Vector2(minf(rect_size.x, radius * 2.0), minf(rect_size.y, radius * 2.0))
	return Rect2(rect_center - rect_size * 0.5, rect_size)

func _on_canvas_input(event: InputEvent) -> void:
	if _canvas == null:
		return
	var size_value: Vector2 = _canvas.size
	var center: Vector2 = size_value * 0.5
	# 不再因为画布小就直接 return —— 那会让「点击/滚轮」在面板偏小时整段失效。
	var radius: float = maxf(1.0, minf(size_value.x, size_value.y) * 0.5 - 4.0)
	if event is InputEventMouseButton:
		var mouse_button: InputEventMouseButton = event as InputEventMouseButton
		if mouse_button.button_index == MOUSE_BUTTON_LEFT:
			# v0.91.4：按下即跳转，之后按住拖动持续跟随 —— 不是「只跳一次」。
			_map_dragging = mouse_button.pressed
			if mouse_button.pressed:
				_move_camera_to_canvas_point(mouse_button.position, center, radius)
			_canvas.accept_event()
			return
		if not mouse_button.pressed:
			return
		if mouse_button.button_index == MOUSE_BUTTON_WHEEL_UP:
			_zoom(1.12)
			_canvas.accept_event()
		elif mouse_button.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_zoom(1.0 / 1.12)
			_canvas.accept_event()
	elif event is InputEventMouseMotion and _map_dragging:
		# 按下后 Godot 会把鼠标移动持续送给本控件（即使指针移出画布），
		# 所以拖到面板边缘外也不会断。
		var motion: InputEventMouseMotion = event as InputEventMouseMotion
		_move_camera_to_canvas_point(motion.position, center, radius)
		_canvas.accept_event()

## 画布坐标 → 世界坐标，钳在皿内，然后移动相机。
func _move_camera_to_canvas_point(point: Vector2, center: Vector2, radius: float) -> void:
	if camera == null:
		return
	var local: Vector2 = (point - center) / radius
	if local.length() > 1.0:
		local = local.normalized()
	camera.set("position", _dish_center + local * _dish_radius)
	if camera.has_method("_clamp_position"):
		camera.call("_clamp_position")
	if camera.has_signal("view_changed"):
		camera.emit_signal("view_changed", (camera.get("zoom") as Vector2).x, camera.get("position"))
	_canvas.queue_redraw()

func _zoom(factor: float) -> void:
	if camera == null or not camera.has_method("zoom_at"):
		return
	var viewport: Viewport = get_viewport()
	var screen_center: Vector2 = Vector2(640, 360) if viewport == null else viewport.get_visible_rect().size * 0.5
	camera.call("zoom_at", screen_center, factor)
	_canvas.queue_redraw()
