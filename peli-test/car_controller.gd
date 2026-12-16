extends RigidBody3D
# Wheel-less "box car". No strafing: sideways velocity is removed every physics step.
# (You can change the line above to `extends VehicleBody3D` and it still works,
# since VehicleBody3D inherits RigidBody3D, but wheels are not needed.)

@onready var camera: Camera3D = $Camera3D
@onready var drift_smoke: CPUParticles3D = get_node_or_null("CPUParticles3D") as CPUParticles3D

# --- Driving ---
@export var acceleration: float = 12.0        # m/s^2 forward
@export var reverse_factor: float = 0.5       # reverse accel relative to forward
@export var boost_multiplier: float = 1.6
@export var max_speed: float = 15.0           # m/s
@export var max_reverse_speed: float = 6.0
@export var coast_deceleration: float = 4.0   # slowdown when no key is pressed
@export var brake_deceleration: float = 25.0  # pressing opposite direction / handbrake
@export var turn_speed_deg: float = 140.0     # max yaw rate in deg/s
@export var turn_full_speed: float = 4.0      # speed at which full turning is reached
@export var grip: float = 12.0                # higher = less sideways sliding (no strafe)
@export var drift_grip: float = 1.5           # grip while Ctrl is held (lower = more slide)
@export var drift_turn_multiplier: float = 1.3  # extra steering while drifting
@export var jump_velocity: float = 5.0        # upward speed of a jump

@export var debug_print: bool = false  # prints throttle / speed / ground state

# --- Scenes (set these in the Inspector) ---
@export_file("*.tscn") var scene_first_person: String = ""   # key 1
@export_file("*.tscn") var scene_free_camera: String = ""    # key 2
@export_file("*.tscn") var scene_third_person: String = ""   # key 3
@export_file("*.tscn") var scene_car: String = ""            # key 4

# --- Camera ---
@export var mouse_sensitivity: float = 0.003
@export var keyboard_look_speed_deg: float = 120.0
@export var camera_distance: float = 5.0
@export var camera_height: float = 1.0
@export var min_pitch_deg: float = -30.0
@export var max_pitch_deg: float = 60.0
@export var zoom_step: float = 0.5
@export var min_camera_distance: float = 3.0
@export var max_camera_distance: float = 14.0

var camera_yaw: float = 0.0
var camera_pitch: float = deg_to_rad(0.0)

var _actions_down: Dictionary = {}
var _jump_requested: bool = false
var _emit_drift_smoke: bool = false
var _smoke_hide_timer: float = 0.0

const TRACKED_ACTIONS := [
	"move_forward", "move_backwards", "move_left", "move_right",
	"move_fast", "handbrake",
	"ui_left", "ui_right", "ui_up", "ui_down",
]

# Number row and numpad both work
const SCENE_KEYS := {
	KEY_1: 0, KEY_KP_1: 0,
	KEY_2: 1, KEY_KP_2: 1,
	KEY_3: 2, KEY_KP_3: 2,
	KEY_4: 3, KEY_KP_4: 3,
}

const DEFAULT_ACTION_KEYS := {
	"move_forward": KEY_W,
	"move_backwards": KEY_S,
	"move_left": KEY_A,
	"move_right": KEY_D,
	"move_fast": KEY_SHIFT,
	"jump": KEY_SPACE,
	"action": KEY_F,
	"handbrake": KEY_CTRL,  # drift
}


func _ensure_default_action(action: String, keycode: Key) -> void:
	if InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var key_event := InputEventKey.new()
	key_event.physical_keycode = keycode
	InputMap.action_add_event(action, key_event)


func _ready() -> void:
	for action in DEFAULT_ACTION_KEYS:
		_ensure_default_action(action, DEFAULT_ACTION_KEYS[action])

	# Keep the box upright, only yaw (turning) is free
	axis_lock_angular_x = true
	axis_lock_angular_z = true

	# Needed so we can tell if the box is touching the ground
	contact_monitor = true
	max_contacts_reported = 16

	# A sleeping RigidBody stops running _integrate_forces, so input would be ignored
	can_sleep = false
	continuous_cd = true

	# Zero friction: our own code handles grip, so the ground doesn't fight it
	if physics_material_override == null:
		physics_material_override = PhysicsMaterial.new()
	physics_material_override.friction = 0.0

	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

	camera.top_level = true
	camera_yaw = rotation.y
	_update_camera()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		_actions_down.clear()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		camera_yaw -= event.relative.x * mouse_sensitivity
		camera_pitch -= event.relative.y * mouse_sensitivity
		camera_pitch = clamp(camera_pitch, deg_to_rad(min_pitch_deg), deg_to_rad(max_pitch_deg))

	for action in TRACKED_ACTIONS:
		if InputMap.has_action(action) and event.is_action(action):
			_actions_down[action] = event.is_pressed()

	if event.is_action_pressed("jump"):
		_jump_requested = true

	if event is InputEventKey and event.pressed and not event.echo:
		if SCENE_KEYS.has(event.physical_keycode):
			_switch_scene(SCENE_KEYS[event.physical_keycode])

	if event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		_actions_down.clear()
	elif event is InputEventMouseButton and event.pressed and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			camera_distance = clamp(camera_distance - zoom_step, min_camera_distance, max_camera_distance)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			camera_distance = clamp(camera_distance + zoom_step, min_camera_distance, max_camera_distance)


func _switch_scene(index: int) -> void:
	var paths := [scene_first_person, scene_free_camera, scene_third_person, scene_car]
	var path: String = paths[index]
	if path.is_empty():
		push_warning("No scene assigned for key %d" % (index + 1))
		return
	if path == scene_file_path:
		return  # already in this scene
	get_tree().change_scene_to_file(path)


func _is_action_down(action: String) -> bool:
	return _actions_down.get(action, false)


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	var delta := state.step
	var on_ground := false
	for i in state.get_contact_count():
		if abs(state.get_contact_local_normal(i).y) > 0.7:
			on_ground = true
			break

	var forward := -state.transform.basis.z
	var right := state.transform.basis.x
	forward.y = 0.0
	right.y = 0.0
	forward = forward.normalized()
	right = right.normalized()

	if debug_print:
		print("on_ground=%s contacts=%d fwd_speed=%.2f throttle_keys W=%s S=%s Ctrl=%s" % [
			on_ground, state.get_contact_count(),
			state.linear_velocity.dot(forward),
			_is_action_down("move_forward"), _is_action_down("move_backwards"),
			_is_action_down("handbrake")])

	var vel := state.linear_velocity
	var forward_speed := vel.dot(forward)
	var side_speed := vel.dot(right)
	_emit_drift_smoke = on_ground and _is_action_down("handbrake") and abs(forward_speed) > 0.5

	var throttle := 0.0
	if _is_action_down("move_forward"):
		throttle += 1.0
	if _is_action_down("move_backwards"):
		throttle -= 1.0
	var steer_input := 0.0
	if _is_action_down("move_right"):
		steer_input += 1.0
	if _is_action_down("move_left"):
		steer_input -= 1.0

	if on_ground:
		# --- Forward / backward speed ---
		var top_speed := max_speed
		var accel := acceleration
		if _is_action_down("move_fast"):
			top_speed *= boost_multiplier
			accel *= boost_multiplier

		var new_forward_speed := forward_speed
		if throttle > 0.0:
			if forward_speed < 0.0:
				new_forward_speed = move_toward(forward_speed, 0.0, brake_deceleration * delta)
			else:
				new_forward_speed = move_toward(forward_speed, top_speed, accel * delta)
		elif throttle < 0.0:
			if forward_speed > 0.0:
				new_forward_speed = move_toward(forward_speed, 0.0, brake_deceleration * delta)
			else:
				new_forward_speed = move_toward(forward_speed, -max_reverse_speed, accel * reverse_factor * delta)
		else:
			new_forward_speed = move_toward(forward_speed, 0.0, coast_deceleration * delta)

		# --- No strafing: bleed off sideways speed ---
		var drifting := _is_action_down("handbrake")
		var current_grip := drift_grip if drifting else grip
		var new_side_speed := move_toward(side_speed, 0.0, current_grip * abs(side_speed) * delta + current_grip * delta)

		# Rebuild horizontal velocity, keep vertical (gravity, jumps off ramps)
		var horizontal := forward * new_forward_speed + right * new_side_speed
		vel.x = horizontal.x
		vel.z = horizontal.z
		# --- Jump ---
		if _jump_requested:
			vel.y = jump_velocity

		state.linear_velocity = vel

		# --- Steering: can only turn while moving (like a real car) ---
		var turn_factor: float = clamp(forward_speed / turn_full_speed, -1.0, 1.0)
		var yaw_rate := -steer_input * deg_to_rad(turn_speed_deg) * turn_factor
		if drifting:
			yaw_rate *= drift_turn_multiplier
		var ang := state.angular_velocity
		ang.y = yaw_rate
		state.angular_velocity = ang
	else:
		# In the air: no steering, let it spin down
		var ang := state.angular_velocity
		ang.y = move_toward(ang.y, 0.0, 2.0 * delta)
		state.angular_velocity = ang

	_jump_requested = false


func _process(delta: float) -> void:
	if drift_smoke:
		if _emit_drift_smoke:
			_smoke_hide_timer = drift_smoke.lifetime
			drift_smoke.visible = true
		elif _smoke_hide_timer > 0.0:
			_smoke_hide_timer -= delta
			if _smoke_hide_timer <= 0.0:
				drift_smoke.visible = false
		drift_smoke.emitting = _emit_drift_smoke
	var look_step := deg_to_rad(keyboard_look_speed_deg) * delta
	if _is_action_down("ui_left"):
		camera_yaw += look_step
	if _is_action_down("ui_right"):
		camera_yaw -= look_step
	if _is_action_down("ui_up"):
		camera_pitch += look_step
	if _is_action_down("ui_down"):
		camera_pitch -= look_step
	camera_pitch = clamp(camera_pitch, deg_to_rad(min_pitch_deg), deg_to_rad(max_pitch_deg))

	_update_camera()


func _update_camera() -> void:
	var pivot: Vector3 = global_position + Vector3.UP * camera_height
	var offset := Vector3(0.0, 0.0, camera_distance)
	offset = offset.rotated(Vector3.RIGHT, camera_pitch)
	offset = offset.rotated(Vector3.UP, camera_yaw)
	camera.global_position = pivot + offset
	camera.look_at(pivot, Vector3.UP)
