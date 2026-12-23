class_name JuiceLiteScreenShake
extends Node
## Trauma-based screen shake. Add as a child of a Camera2D (JuiceLite.shake does this for you).
## add_trauma() stacks up to 1.0; the shake strength is trauma squared, so small hits are subtle
## and big hits are violent. Trauma then decays linearly. The node stops processing when idle.
## The shake is added to the camera just before a frame is drawn and taken off again right after, so
## your own code sees the camera without the shake, and the camera ends exactly where you left it.

## Maximum offset at trauma 1, in world pixels (a camera zoom of 2 shows it twice as large).
@export var max_offset := Vector2(28.0, 20.0)
## Maximum rotation in radians at trauma 1. 0 turns the roll off.
@export var max_roll := 0.04
## Trauma lost per second. A full shake lasts 1 / decay seconds, also during hit-stop.
@export var decay := 1.6
## How fast the noise moves (higher = more jittery).
@export var noise_speed := 90.0

var trauma := 0.0

## Camera metadata that holds the values from before the shake. All shake nodes on one camera
## share it, so they can overlap and end in any order.
const REST_KEY := &"_juice_shake_rest"

var _camera: Camera2D
var _noise := FastNoiseLite.new()
var _time := 0.0
var _phase := PackedFloat32Array([0.0, 0.0, 0.0])
var _running := false
var _pending := false
var _shake := Vector2.ZERO
var _roll := 0.0
var _first_frame := false
var _frame_scale := -1.0
var _last_usec := 0


func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = 1000  # after your camera code
	_noise.seed = randi()
	_noise.frequency = 1.0
	_noise.fractal_type = FastNoiseLite.FRACTAL_NONE


func _enter_tree() -> void:
	_camera = get_parent() as Camera2D


func _ready() -> void:
	set_process(trauma > 0.0)


## Adds trauma (0..1). Values stack and clamp at 1.
func add_trauma(amount: float) -> void:
	trauma = clampf(trauma + amount, 0.0, 1.0)
	set_process(true)


func _process(delta: float) -> void:
	if _camera == null:
		set_process(false)
		return
	if not _running:
		_start()
	var step := _real_step(delta)
	_remove()
	_time += step * noise_speed
	trauma = maxf(trauma - decay * step, 0.0)
	if trauma <= 0.0:
		_stop()
		return
	var power := minf(trauma * trauma, 1.0)
	_shake = Vector2(_wave(0), _wave(1)) * max_offset * power
	_roll = _wave(2) * max_roll * power
	_pending = true
	# Timers, Tweens and deferred calls run after _process. The shake goes on after all of them, just
	# before the frame is drawn, so none of your code sees it.
	get_tree().create_timer(0.0, true, false, true).timeout.connect(_after_timers)


func _after_timers() -> void:
	_after_tweens.call_deferred()


func _after_tweens() -> void:
	_before_drawing.call_deferred()  # once more, to come after calls that a Tween deferred


func _before_drawing() -> void:
	if _pending:
		_pending = false
		_apply(_shake, _roll)


func _exit_tree() -> void:
	_stop()
	_camera = null


func _start() -> void:
	_running = true
	_first_frame = true
	_time = 0.0
	# Begin each axis near a peak of the noise, so every shake reaches its full strength.
	for axis in 3:
		var best := -1.0
		for i in 32:
			var x := randf() * 1000.0
			var strength := absf(_noise.get_noise_2d(x, axis * 50.0))
			if strength > best:
				best = strength
				_phase[axis] = x
	# The shake comes off right after drawing, before any code of the next frame. The other signals
	# note the time scale, and take the shake off when nothing was drawn (minimized or headless).
	RenderingServer.frame_post_draw.connect(_on_drawn)
	get_tree().process_frame.connect(_on_frame)
	get_tree().physics_frame.connect(_on_physics_frame)
	get_tree().root.window_input.connect(_on_input)


func _stop() -> void:
	_pending = false
	_remove()
	set_process(false)
	if _running:
		_running = false
		RenderingServer.frame_post_draw.disconnect(_on_drawn)
		get_tree().process_frame.disconnect(_on_frame)
		get_tree().physics_frame.disconnect(_on_physics_frame)
		get_tree().root.window_input.disconnect(_on_input)


func _on_drawn() -> void:
	# With physics interpolation the camera reads its offset during the physics tick, so the
	# shake has to stay on until the next _process.
	if not _camera.is_physics_interpolated_and_enabled():
		_remove()


func _on_frame() -> void:
	_note_time_scale()
	_remove()


func _on_physics_frame() -> void:
	_note_time_scale()
	if not _camera.is_physics_interpolated_and_enabled():
		_remove()


func _on_input(_event: InputEvent) -> void:
	if not _camera.is_physics_interpolated_and_enabled():
		_remove()


# `delta` is made with the time scale from the start of the frame. A hit-stop that begins later in
# the same frame must not count, or this one frame would use up most of the shake.
func _note_time_scale() -> void:
	if _frame_scale < 0.0:
		_frame_scale = Engine.time_scale


# Real seconds since the last frame, so the shake keeps its length during hit-stop.
func _real_step(delta: float) -> float:
	var now := Time.get_ticks_usec()
	var step := (now - _last_usec) / 1000000.0
	if _frame_scale > 0.0:
		step = delta / _frame_scale
	if _first_frame:
		step = 0.0
	_first_frame = false
	_frame_scale = -1.0
	_last_usec = now
	return minf(step, 0.1)


# Noise between -1 and 1. Raw noise rarely gets near 1, so it is raised a little.
func _wave(axis: int) -> float:
	return clampf(_noise.get_noise_2d(_phase[axis] + _time, axis * 50.0) * 1.25, -1.0, 1.0)


func _apply(offset: Vector2, roll: float) -> void:
	var rest: Dictionary = _camera.get_meta(REST_KEY, {})
	if rest.is_empty():
		rest = {"offset": _camera.offset, "rotation": _camera.rotation, "ignore": _camera.ignore_rotation}
	if roll != 0.0 and not _camera.rotation_smoothing_enabled:
		if not _camera.ignore_rotation:
			_camera.rotation += roll
		elif _can_unlock():
			# Camera2D ignores its rotation by default, so nothing would be drawn. Let it rotate
			# while the shake is on; the view was level, so the roll is the whole angle.
			_camera.global_rotation = roll
			_camera.ignore_rotation = false
	_set_offset(_camera.offset + offset)
	rest["shaken_offset"] = _camera.offset
	rest["shaken_rotation"] = _camera.rotation
	_camera.set_meta(REST_KEY, rest)


# A camera that ignores its rotation while it is turned (for example under a player that turns) has
# to be levelled for the roll. That would also turn sprites attached to it, so then it is skipped.
func _can_unlock() -> bool:
	if absf(_camera.global_rotation) < 0.0001:
		return true
	return not _camera.get_children().any(func(n: Node) -> bool: return n is CanvasItem)


# Puts back the values from before the shake.
func _remove() -> void:
	if not is_instance_valid(_camera) or not _camera.has_meta(REST_KEY):
		return
	var rest: Dictionary = _camera.get_meta(REST_KEY)
	_camera.remove_meta(REST_KEY)
	var offset: Vector2 = rest["offset"]
	var roll: float = rest["rotation"]
	# Something else changed the value after the shake was added: the new value wins. With physics
	# interpolation it is your physics code, which may have added to it.
	var interpolated := _camera.is_physics_interpolated_and_enabled()
	if _camera.offset != rest["shaken_offset"]:
		offset = _camera.offset - (rest["shaken_offset"] - offset if interpolated else Vector2.ZERO)
	if _camera.rotation != rest["shaken_rotation"]:
		roll = _camera.rotation - (rest["shaken_rotation"] - roll if interpolated else 0.0)
	if _camera.rotation != roll:
		_camera.rotation = roll
	if _camera.ignore_rotation != rest["ignore"]:
		_camera.ignore_rotation = rest["ignore"]
	_set_offset(offset)


# Setting the offset makes Camera2D take an extra smoothing step. Speed 0 keeps the smoothing still.
func _set_offset(offset: Vector2) -> void:
	var position_speed := _camera.position_smoothing_speed
	var rotation_speed := _camera.rotation_smoothing_speed
	_camera.position_smoothing_speed = 0.0
	_camera.rotation_smoothing_speed = 0.0
	_camera.offset = offset
	_camera.position_smoothing_speed = position_speed
	_camera.rotation_smoothing_speed = rotation_speed
