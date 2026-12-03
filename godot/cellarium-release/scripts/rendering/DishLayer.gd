extends Node2D

@export var center: Vector2 = Vector2(250, 250)
@export var radius: float = 240.0

## v0.87.0：背景改白底。皿内纯白、外圈用深青描边保证边界可见
## （原来的浅青 #5ce0c0 在白底上几乎看不见）。
@export var fill_color: Color = Color("#ffffff")
@export var rim_color: Color = Color("#2e6b5e")

func _draw() -> void:
	draw_circle(center, radius, fill_color)
	draw_arc(center, radius, 0.0, TAU, 160, rim_color, 2.0, true)
