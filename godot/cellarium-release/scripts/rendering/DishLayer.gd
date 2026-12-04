extends Node2D
## v0.95.0：半径/圆心改为**跟随 `EnvironmentManager`**。此前是写死的 240，
## 「新建培养皿」把 dish_radius 改成 120 或 480 后，物理边界变了、画出来的皿没变 ——
## 观感就是「大小差别不大」。
@export var environment_manager_path: NodePath = ^"../../Simulation/EnvironmentManager"

@export var center: Vector2 = Vector2(250, 250)
@export var radius: float = 240.0

## v0.87.0：背景改白底。皿内纯白、外圈用深青描边保证边界可见
## （原来的浅青 #5ce0c0 在白底上几乎看不见）。
## v0.89.0：皿填充色取 Cell Lab 的环境底色 `glClearColor(0.85, 0.85, 1.0)`
## （`q.java:245-247`，其余三套环境是淡紫 0.73/0.70/0.95、沙 0.90/0.75/0.65、
## 淡绿 0.85/1.0/0.85）。淡蓝比纯白更接近原作，也给粉彩细胞一点底色对比。
@export var fill_color: Color = Color(0.85, 0.85, 1.0)
@export var rim_color: Color = Color(0.38, 0.42, 0.60)

func _ready() -> void:
	_sync_from_manager()

## 每帧读一次（两次 get，代价可忽略），只在真的变了才重绘。
func _process(_delta: float) -> void:
	_sync_from_manager()

func _sync_from_manager() -> void:
	var manager: Node = get_node_or_null(environment_manager_path)
	if manager == null:
		return
	var next_radius: float = float(manager.get("dish_radius"))
	var next_center: Variant = manager.get("dish_center")
	if next_center == null:
		return
	var next_center_vector: Vector2 = next_center as Vector2
	if is_equal_approx(next_radius, radius) and next_center_vector == center:
		return
	radius = maxf(1.0, next_radius)
	center = next_center_vector
	queue_redraw()

func _draw() -> void:
	draw_circle(center, radius, fill_color)
	draw_arc(center, radius, 0.0, TAU, 160, rim_color, 2.0, true)
