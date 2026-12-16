extends Node

@onready var player = $"../car"
@onready var water = $"../water"

# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	water.body_entered.connect(_on_water_body_entered)
	pass # Replace with function body.

func _on_water_body_entered(body :Node3D) -> void:
	if body == player:
		print("Player collided with water!")
		get_tree().call_deferred("reload_current_scene")
		
# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(_delta: float) -> void:
	if Input.is_action_just_pressed("restart_btn"):
		get_tree().change_scene_to_file("res://main.tscn")
