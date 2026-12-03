extends Node2D

@export var center: Vector2 = Vector2(250, 250)
@export var radius: float = 240.0

## v0.87.0：背景改白底。皿内纯白、外圈用深青描边保证边界可见
## （原来的浅青 #5ce0c0 在白底上几乎看不见）。
## v0.89.0：皿填充色取 Cell Lab 的环境底色 `glClearColor(0.85, 0.85, 1.0)`
## （`q.java:245-247`，其余三套环境是淡紫 0.73/0.70/0.95、沙 0.90/0.75/0.65、
## 淡绿 0.85/1.0/0.85）。淡蓝比纯白更接近原作，也给粉彩细胞一点底色对比。
@export var fill_color: Color = Color(0.85, 0.85, 1.0)
@export var rim_color: Color = Color(0.38, 0.42, 0.60)

func _draw() -> void:
	draw_circle(center, radius, fill_color)
	draw_arc(center, radius, 0.0, TAU, 160, rim_color, 2.0, true)
