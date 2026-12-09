extends CanvasLayer

## Flight OSD, FPS, and key hints, plus a live tuning panel for
## the drone's PID gains and FPV camera angle, toggled with O. Built in code
## rather than hand-laid-out in a .tscn since it's all data-driven sliders.

var _drone: Drone
var _root: Control
var _fps_label: Label
var _debug_label: Label
var _tuning_panel: PanelContainer
var _crosshair: Control
var _border_label: Label
var _border_blink_t: float = 0.0
var _panel_visible: bool = false ## O toggles; hidden by default (it covers a third of the view)
var _prev_toggle_key: bool = false

const OVERLAY_MARGIN := 16.0
const OVERLAY_ROW := 34.0
const OVERLAY_FONT_SIZE := 24

func _ready() -> void:
	_root = Control.new()
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)

	_build_key_guide()
	# A rate profile switched in flight (radio switch): say which.
	Settings.rate_profile_changed.connect(func(i: int) -> void: flash_message("RATES %d" % (i + 1), 1.0))
	# Hide the cursor anew once the map is up (a few frames in, after the
	# loading screen and the window's own settling) - 2026-10-13.
	get_tree().create_timer(0.3).timeout.connect(_rehide_cursor)
	get_tree().create_timer(1.2).timeout.connect(_rehide_cursor)
	_crosshair = Control.new()
	_crosshair.set_anchors_preset(Control.PRESET_FULL_RECT)
	_crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_crosshair.draw.connect(_draw_crosshair)
	_root.add_child(_crosshair)

	_fps_label = _overlay_label(_root, Control.PRESET_TOP_LEFT, Vector2(OVERLAY_MARGIN, OVERLAY_MARGIN), HORIZONTAL_ALIGNMENT_LEFT)

	_debug_label = Label.new()
	_debug_label.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_debug_label.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_debug_label.position = Vector2(-260, OVERLAY_MARGIN + OVERLAY_ROW * 2)
	_debug_label.add_theme_font_size_override("font_size", 14)
	_root.add_child(_debug_label)

	# See WorldBorder (world_border.gd) - every map's play area is meant to
	## read as endless rather than visibly walled off, so this is the only
	# feedback a pilot gets before flying far enough to reset the map.
	_border_label = Label.new()
	_border_label.text = "WARNING: LEAVING FLIGHT AREA - TURN BACK"
	_border_label.set_anchors_preset(Control.PRESET_TOP_WIDE)
	_border_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_border_label.position = Vector2(0, 70)
	_border_label.add_theme_font_size_override("font_size", 24)
	_border_label.add_theme_color_override("font_color", Color(1.0, 0.25, 0.2))
	_border_label.visible = false
	_root.add_child(_border_label)

var pause_menu: PauseMenu

# --- OSD ----------------------------------------------------------------------
# Betaflight-style on-screen display: white monospaced text with a black
# outline over the FPV picture.
var _osd: Control
var _osd_labels: Dictionary = {}
var _osd_warn_t: float = 0.0
var _flight_status: GridContainer
var _flight_telemetry: GridContainer
var _flight_alert: CenterContainer
var _flight_alert_title: Label
var _flight_alert_detail: Label

func _overlay_label(parent: Control, preset: int, pos: Vector2, align: int, size: int = OVERLAY_FONT_SIZE) -> Label:
	var l := Label.new()
	l.set_anchors_preset(preset)
	l.offset_left = pos.x
	l.offset_right = pos.x
	l.offset_top = pos.y
	l.offset_bottom = pos.y + OVERLAY_ROW
	l.horizontal_alignment = align
	l.add_theme_font_override("font", _osd_font())
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", Color.WHITE)
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.add_theme_constant_override("outline_size", 7)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if align == HORIZONTAL_ALIGNMENT_CENTER:
		l.grow_horizontal = Control.GROW_DIRECTION_BOTH
	elif align == HORIZONTAL_ALIGNMENT_RIGHT:
		l.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	parent.add_child(l)
	return l

func _osd_label(key: String, preset: int, pos: Vector2, align: int, size: int = OVERLAY_FONT_SIZE) -> void:
	_osd_labels[key] = _overlay_label(_osd, preset, pos, align, size)

func _build_flight_status() -> void:
	_flight_status = GridContainer.new()
	_flight_status.columns = 2
	_flight_status.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_flight_status.offset_left = -OVERLAY_MARGIN
	_flight_status.offset_right = -OVERLAY_MARGIN
	_flight_status.offset_top = OVERLAY_MARGIN
	_flight_status.offset_bottom = OVERLAY_MARGIN
	_flight_status.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_flight_status.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flight_status.add_theme_constant_override("h_separation", 14)
	_flight_status.add_theme_constant_override("v_separation", 0)
	_osd.add_child(_flight_status)
	var value_width := ceilf(_osd_font().get_string_size("DISARMED", HORIZONTAL_ALIGNMENT_LEFT, -1, OVERLAY_FONT_SIZE).x)
	for key in ["mode", "status"]:
		var title := _overlay_label(_flight_status, Control.PRESET_TOP_LEFT, Vector2.ZERO, HORIZONTAL_ALIGNMENT_RIGHT)
		title.text = key.to_upper() + ":"
		title.custom_minimum_size.y = OVERLAY_ROW
		var value := _overlay_label(_flight_status, Control.PRESET_TOP_LEFT, Vector2.ZERO, HORIZONTAL_ALIGNMENT_LEFT)
		value.custom_minimum_size.x = value_width
		_osd_labels[key] = value

func _build_flight_telemetry() -> void:
	_flight_telemetry = GridContainer.new()
	_flight_telemetry.columns = 3
	_flight_telemetry.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_flight_telemetry.offset_left = OVERLAY_MARGIN
	_flight_telemetry.offset_right = OVERLAY_MARGIN
	_flight_telemetry.offset_top = -OVERLAY_MARGIN
	_flight_telemetry.offset_bottom = -OVERLAY_MARGIN
	_flight_telemetry.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_flight_telemetry.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flight_telemetry.add_theme_constant_override("h_separation", 14)
	_flight_telemetry.add_theme_constant_override("v_separation", 0)
	_osd.add_child(_flight_telemetry)
	# Imperial altitude can reach four digits, so reserve that width up front.
	var value_width := ceilf(_osd_font().get_string_size("0000", HORIZONTAL_ALIGNMENT_LEFT, -1, OVERLAY_FONT_SIZE).x)
	for key in ["thr", "alt", "spd"]:
		var title := _overlay_label(_flight_telemetry, Control.PRESET_TOP_LEFT, Vector2.ZERO, HORIZONTAL_ALIGNMENT_LEFT)
		title.text = key.to_upper()
		title.custom_minimum_size.y = OVERLAY_ROW
		var value := _overlay_label(_flight_telemetry, Control.PRESET_TOP_LEFT, Vector2.ZERO, HORIZONTAL_ALIGNMENT_RIGHT)
		value.custom_minimum_size.x = value_width
		_osd_labels[key] = value
		_osd_labels[key + "_unit"] = _overlay_label(_flight_telemetry, Control.PRESET_TOP_LEFT, Vector2.ZERO, HORIZONTAL_ALIGNMENT_LEFT)

func _set_telemetry(key: String, reading: String) -> void:
	var parts := reading.split(" ", false, 1)
	_osd_labels[key].text = parts[0]
	_osd_labels[key + "_unit"].text = parts[1]

func _build_flight_alert() -> void:
	_flight_alert = CenterContainer.new()
	_flight_alert.set_anchors_preset(Control.PRESET_FULL_RECT)
	_flight_alert.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flight_alert.hide()
	_osd.add_child(_flight_alert)
	var lines := VBoxContainer.new()
	lines.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flight_alert.add_child(lines)
	_flight_alert_title = _overlay_label(lines, Control.PRESET_TOP_LEFT, Vector2.ZERO, HORIZONTAL_ALIGNMENT_CENTER, 40)
	_flight_alert_detail = _overlay_label(lines, Control.PRESET_TOP_LEFT, Vector2.ZERO, HORIZONTAL_ALIGNMENT_CENTER, 30)
	const ALERT_RED := Color("#ff2929")
	_flight_alert_title.add_theme_color_override("font_color", ALERT_RED)
	_flight_alert_detail.add_theme_color_override("font_color", ALERT_RED)

static var _mono: Font
static func _osd_font() -> Font:
	if _mono == null:
		var f := SystemFont.new()
		f.font_names = PackedStringArray(["Menlo", "Consolas", "DejaVu Sans Mono", "Liberation Mono", "monospace"])
		f.font_weight = 700
		_mono = f
	return _mono

var video: FpvVideo

func _build_osd() -> void:
	# The camera look (and lens) goes under the OSD: in real goggles the
	# OSD text is overlaid on the (noisy) picture, so it stays crisp.
	video = FpvVideo.new()
	video.setup(self)
	_root.add_child(video)
	_root.move_child(video, 0)
	# Stick overlay: both gimbals at the bottom centre, as the radio reads
	# them (Mode 2: throttle/yaw left, pitch/roll right).
	_sticks = Control.new()
	_sticks.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_sticks.custom_minimum_size = Vector2(300, 130)
	_sticks.position = Vector2(-150, -150)
	_sticks.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sticks.draw.connect(_draw_sticks)
	_root.add_child(_sticks)
	_osd = Control.new()
	_osd.set_anchors_preset(Control.PRESET_FULL_RECT)
	_osd.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_osd)
	_build_flight_status()
	_build_flight_telemetry()
	_osd_label("time", Control.PRESET_CENTER_TOP, Vector2(0, OVERLAY_MARGIN), HORIZONTAL_ALIGNMENT_CENTER)
	# Battery readouts sit below the FPS counter.
	_osd_label("bat", Control.PRESET_TOP_LEFT, Vector2(16, 50), HORIZONTAL_ALIGNMENT_LEFT)
	_osd_label("mah", Control.PRESET_TOP_LEFT, Vector2(16, 84), HORIZONTAL_ALIGNMENT_LEFT, 20)
	_osd_label("lq", Control.PRESET_CENTER_RIGHT, Vector2(-48, 66), HORIZONTAL_ALIGNMENT_RIGHT)
	_osd_label("warn", Control.PRESET_CENTER, Vector2(0, 70), HORIZONTAL_ALIGNMENT_CENTER, 30)
	_build_flight_alert()

func _update_osd(delta: float) -> void:
	if _osd == null:
		_build_osd()
	_sticks.visible = Settings.stick_overlay and _drone != null
	if _sticks.visible:
		_sticks.queue_redraw()
	_osd.visible = _drone != null and not (replay != null and replay.active)
	if not _osd.visible:
		return
	var b: Battery = _drone.battery
	var t: int = int(_drone.flight_time)
	var bat_on: bool = Settings.battery_enabled
	var osd_on: bool = Settings.osd_enabled
	_update_osd_status()
	_update_flight_alert()
	_osd_labels.bat.text = "%.1fV  %.2fV/cell" % [b.pack_v(), b.cell_v]
	_osd_labels.mah.text = "%dmAh" % int(b.used_mah)
	_osd_labels.time.text = "%02d:%02d" % [t / 60, t % 60]
	for k in ["bat", "mah"]:
		_osd_labels[k].visible = bat_on
	_set_telemetry("thr", "%d %%" % int(round(InputManager.get_throttle() * 100.0)))
	_set_telemetry("alt", Settings.height_text(maxf(0.0, _drone.global_position.y - _drone._spawn_transform.origin.y)))
	_set_telemetry("spd", Settings.speed_text(_drone.linear_velocity.length()))
	_flight_status.visible = osd_on
	_flight_telemetry.visible = osd_on
	_osd_labels.time.visible = osd_on
	# Video link quality (FpvVideo) - not on the Clean camera.
	_osd_labels.lq.visible = osd_on and video.link_quality >= 0
	_osd_labels.lq.text = "LQ %d" % video.link_quality
	_osd_labels.lq.add_theme_color_override("font_color", Color(1.0, 0.35, 0.3) if video.link_quality < 40 else Color.WHITE)
	# Betaflight's warnings (see Battery): LOW BATTERY under 3.5 V per cell,
	# LAND NOW under 3.3 V, then the pack is flat. Also shown disarmed
	# once the pack is empty - R fits a fresh one.
	var warn: String = b.warning() if bat_on and (InputManager.armed or b.is_empty()) else ""
	if warn == "BATTERY EMPTY":
		warn += "\nR = fresh pack"
	if warn == "" and Settings.prop_damage and _drone.prop_damage_flash > 0.0:
		warn = "PROP DAMAGED"
	_osd_warn_t += delta
	_osd_labels.warn.text = warn
	_osd_labels.warn.modulate.a = 0.35 + 0.65 * absf(sin(_osd_warn_t * 5.0))
	_osd_labels.bat.add_theme_color_override("font_color", Color(1.0, 0.35, 0.3) if b.is_low() else Color.WHITE)

var _sticks: Control
var replay: Replay

func _draw_sticks() -> void:
	var box: float = 120.0
	var gimbals: Array = [[Vector2(0, 0), InputManager.get_yaw(), InputManager.get_throttle() * 2.0 - 1.0],
		[Vector2(180, 0), InputManager.get_roll(), InputManager.get_pitch()]]
	for g in gimbals:
		var o: Vector2 = g[0]
		_sticks.draw_rect(Rect2(o, Vector2(box, box)), Color(0, 0, 0, 0.35))
		_sticks.draw_rect(Rect2(o, Vector2(box, box)), Color(1, 1, 1, 0.55), false, 2.0)
		_sticks.draw_line(o + Vector2(box * 0.5, 6), o + Vector2(box * 0.5, box - 6), Color(1, 1, 1, 0.25), 1.0)
		_sticks.draw_line(o + Vector2(6, box * 0.5), o + Vector2(box - 6, box * 0.5), Color(1, 1, 1, 0.25), 1.0)
		var dot: Vector2 = o + Vector2(box * 0.5 + clampf(g[1], -1.0, 1.0) * (box * 0.5 - 8.0), box * 0.5 - clampf(g[2], -1.0, 1.0) * (box * 0.5 - 8.0))
		_sticks.draw_circle(dot, 8.0, Color(1.0, 0.55, 0.2))

## Line-of-sight view (V): the camera stands where the pilot would - at
## the spawn point, eye height - and follows the quad, like flying LOS
## at the field. V again back to FPV.
var _los_cam: Camera3D
var _los_key_down: bool = false

func _update_los() -> void:
	# The radio's restart switch (Settings -> Radio): the map from the start.
	if InputManager.restart_pressed() and not SceneLoader.is_loading():
		SceneLoader.reload("Restarting")
		return
	# V or the radio control assigned in Settings -> Radio (edge-triggered).
	var pressed: bool = InputManager.los_toggle_pressed()
	if pressed and _drone:
		toggle_los()
	if _los_cam and _drone and _los_cam.global_position.distance_to(_drone.global_position) > 0.5:
		_los_cam.look_at(_drone.global_position, Vector3.UP)

func toggle_los() -> void:
		if _los_cam == null:
			_los_cam = Camera3D.new()
			_los_cam.fov = 60.0
			_los_cam.far = Settings.view_distance
			_drone.get_parent().add_child(_los_cam)
			_los_cam.global_position = _drone._spawn_transform.origin + Vector3(0, 1.7, 0) + _drone._spawn_transform.basis.z * 3.0
			_los_cam.current = true
		else:
			_los_cam.queue_free()
			_los_cam = null
			_drone.get_node("CameraMount/Camera3D").current = true

func _exit_tree() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

func set_drone(drone: Drone) -> void:
	_drone = drone
	_build_tuning_panel()
	_crosshair.queue_redraw()
	pause_menu = PauseMenu.new()
	add_child(pause_menu)
	pause_menu.setup(drone)
	# DVR: always recording, P plays back (see Replay).
	replay = Replay.new()
	replay.name = "Replay"
	add_child(replay)
	replay.setup(drone, self)

var _flight_noted: bool = false

func _process(delta: float) -> void:
	_handle_toggle()
	if not _flight_noted and InputManager.armed:
		_flight_noted = true
		var cur: Node = get_tree().current_scene
		Achievements.note_flight(MapCatalog.for_scene(cur.scene_file_path).get("id", "") if cur else "")
	# No mouse cursor over the FPV view; it comes back in the pause menu
	# (which pauses this node) and with the tuning panel open.
	var want: Input.MouseMode = _wanted_mouse_mode()
	if Input.mouse_mode != want:
		Input.mouse_mode = want
	_update_key_guide()
	_update_los()
	_update_osd(delta)
	_fps_label.visible = Settings.fps_enabled
	_fps_label.text = "FPS %d" % Engine.get_frames_per_second()
	_poll_results_close()
	if _tuning_panel:
		_tuning_panel.visible = _panel_visible
	_debug_label.visible = _panel_visible
	if _panel_visible:
		_debug_label.text = InputManager.raw_axes_debug_text()
	var replaying: bool = replay != null and replay.active
	_crosshair.visible = Settings.crosshair_enabled and _los_cam == null and not replaying
	if _border_label.visible:
		_border_blink_t += delta
		_border_label.modulate.a = 0.4 + 0.6 * absf(sin(_border_blink_t * 6.0))

# The OS can show the cursor again behind Godot's back (macOS: switching
# apps, the Dock, a notification) while Input.mouse_mode still says
# HIDDEN - then _process never hides it again. So hide it anew when the
# window gets focus back or the mouse moves during a flight (at most twice
# a second).
## Flying on the keyboard (no radio): a small key guide on the left, H
## shows / hides it (remembered: Settings.keyboard_help). 2026-10-12.
var _key_guide: PanelContainer
var _prev_h: bool = false
func _build_key_guide() -> void:
	_key_guide = PanelContainer.new()
	_key_guide.name = "KeyGuide"
	_key_guide.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_key_guide.add_theme_stylebox_override("panel", UIKit.box(Color(0.04, 0.06, 0.08, 0.72), Color(1, 1, 1, 0.1), 6, 1, Vector4(14, 10, 16, 10)))
	_key_guide.set_anchors_preset(Control.PRESET_CENTER_LEFT)
	_key_guide.offset_left = 18
	_key_guide.grow_vertical = Control.GROW_DIRECTION_BOTH
	_root.add_child(_key_guide)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 14)
	grid.add_theme_constant_override("v_separation", 2)
	_key_guide.add_child(grid)
	for row: Array in [["KEYBOARD", "H hides this"], ["Shift / Ctrl", "throttle up / down"], ["W / S", "pitch"], ["A / D", "roll"], ["Q / E", "yaw"],
			["Enter", "arm / disarm"], ["L", "Angle / Acro"], ["R", "reset"], ["V", "line of sight"], ["P", "replay"], ["Esc", "menu"]]:
		var k := Label.new()
		k.text = row[0]
		k.add_theme_font_override("font", UIKit.oswald())
		k.add_theme_font_size_override("font_size", 17)
		k.add_theme_color_override("font_color", Color("#9cc2ff") if row[0] != "KEYBOARD" else UIKit.MUTED_LIGHT)
		grid.add_child(k)
		var d := Label.new()
		d.text = row[1]
		d.add_theme_font_size_override("font_size", 15)
		d.add_theme_color_override("font_color", UIKit.TEXT if row[0] != "KEYBOARD" else UIKit.MUTED_LIGHT)
		grid.add_child(d)
	# With the guide switched off (H, saved), a keyboard pilot saw no keys
	# at all and no way back (user, 2026-10-26): a short line for the
	# first seconds of each flight says how to get it back.
	# Two short lines in the bottom left corner, out of the way (user,
	# 2026-10-28: the one long line at the middle left stuck into the view).
	_key_hint = PanelContainer.new()
	_key_hint.name = "KeyHint"
	_key_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_key_hint.add_theme_stylebox_override("panel", UIKit.box(Color(0.04, 0.06, 0.08, 0.6), Color(1, 1, 1, 0.08), 5, 1, Vector4(10, 5, 12, 6)))
	_key_hint.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_key_hint.offset_left = 16
	_key_hint.offset_bottom = -16
	_key_hint.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_root.add_child(_key_hint)
	var hv := VBoxContainer.new()
	hv.add_theme_constant_override("separation", 0)
	_key_hint.add_child(hv)
	var h1 := Label.new()
	h1.text = "NO RADIO"
	h1.add_theme_font_override("font", UIKit.oswald())
	h1.add_theme_font_size_override("font_size", 13)
	h1.add_theme_color_override("font_color", UIKit.MUTED_LIGHT)
	hv.add_child(h1)
	var h2 := Label.new()
	h2.text = "H  keyboard keys"
	h2.add_theme_font_size_override("font_size", 15)
	h2.add_theme_color_override("font_color", UIKit.TEXT)
	hv.add_child(h2)

var _key_hint: PanelContainer
var _key_hint_left: float = 10.0 # seconds of flight it stays up

func _update_key_guide() -> void:
	var h: bool = Input.is_key_pressed(KEY_H)
	if h and not _prev_h:
		Settings.keyboard_help = not Settings.keyboard_help # (saved with the other settings)
		_key_hint_left = 0.0
	_prev_h = h
	# Not while the loading card fades out: it showed through it, half
	# there, on top of the card (user, 2026-10-26).
	var keys: bool = not InputManager._joy_connected() and not (replay != null and replay.active) and not SceneLoader.is_loading()
	if _key_guide:
		_key_guide.visible = Settings.keyboard_help and keys
	if _key_hint:
		if not SceneLoader.is_loading():
			_key_hint_left -= get_process_delta_time()
		# Only with no radio plugged in at all: a radio that hasn't moved yet
		# reads "silent" (the OS reports only changes), so _joy_connected()
		# was false and the hint showed with a radio (user, 2026-10-28).
		_key_hint.visible = not Settings.keyboard_help and keys and InputManager.radio_status() == "none" and _key_hint_left > 0.0
		if _key_hint.visible:
			var bottom_padding := OVERLAY_MARGIN
			if Settings.osd_enabled:
				bottom_padding += OVERLAY_ROW * 3 + 8.0
			_key_hint.position.y = _root.size.y - bottom_padding - _key_hint.size.y

## While flying: hidden AND confined to the window (2026-10-12: plain
## HIDDEN let macOS show the cursor again now and then - after a menu, the
## results card, a restart). With the window out of focus it's free and
## visible, so switching apps works; the tuning panel and the pause menu
## (which pauses this node) show it.
func _wanted_mouse_mode() -> Input.MouseMode:
	# (Asked every frame: a focus-out during a map load with no focus-in
	# after it left the cursor showing for the whole flight, 2026-10-13.)
	var focused: bool = DisplayServer.get_name() == "headless" or get_window().has_focus()
	if _panel_visible or not focused:
		return Input.MOUSE_MODE_VISIBLE
	return Input.MOUSE_MODE_CONFINED_HIDDEN

var _rehide_t: int = 0
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if what == NOTIFICATION_APPLICATION_FOCUS_IN or what == NOTIFICATION_WM_MOUSE_ENTER or what == NOTIFICATION_WM_WINDOW_FOCUS_IN:
		_rehide_cursor()

func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Time.get_ticks_msec() - _rehide_t > 500:
		_rehide_cursor()

func _rehide_cursor() -> void:
	if not is_inside_tree() or get_tree().paused or _wanted_mouse_mode() == Input.MOUSE_MODE_VISIBLE:
		return
	_rehide_t = Time.get_ticks_msec()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	Input.mouse_mode = _wanted_mouse_mode()

func set_border_warning(active: bool) -> void:
	_border_label.visible = active

## Race maps: lap/timer readout, top centre (see RaceCourse). "" hides it.
## A short message in the middle of the screen (fades after 2.5 s).
var _flash: Label
var _flash_tw: Tween
func flash_message(text: String, hold: float = 1.6) -> void:
	if _flash == null:
		_flash = Label.new()
		_flash.set_anchors_preset(Control.PRESET_CENTER)
		_flash.grow_horizontal = Control.GROW_DIRECTION_BOTH
		_flash.grow_vertical = Control.GROW_DIRECTION_BOTH
		_flash.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_flash.add_theme_font_override("font", UIKit.oswald())
		_flash.add_theme_font_size_override("font_size", 40)
		_flash.add_theme_color_override("font_color", Color(1.0, 0.45, 0.2))
		_flash.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
		_flash.add_theme_constant_override("outline_size", 8)
		_root.add_child(_flash)
	_flash.text = text
	_flash.modulate.a = 1.0
	_flash.visible = true
	if _flash_tw:
		_flash_tw.kill() # a new message gets its full time
	var tw := create_tween()
	_flash_tw = tw
	tw.tween_interval(hold)
	tw.tween_property(_flash, "modulate:a", 0.0, 0.9)

const RaceUI = preload("res://scripts/race_ui.gd")
## The race bar (RaceCourse._update_hud): one slim see-through bar at the
## bottom - lap, the running time big, the live split against your best,
## gate, your best lap once there is one - and a message line above it
## (missed gate, new best lap). d: wait (bool, before START), time, lap,
## laps, gate, gates, best ("" = none yet), delta, delta_good, msg,
## msg_good.
var _race_bar: PanelContainer
var _race_parts: Dictionary = {}
var _race_msg: Label
func set_race_hud(d: Dictionary) -> void:
	if _race_bar == null:
		_race_bar = PanelContainer.new()
		_race_bar.name = "RaceBar"
		_race_bar.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
		_race_bar.grow_horizontal = Control.GROW_DIRECTION_BOTH
		_race_bar.grow_vertical = Control.GROW_DIRECTION_BEGIN
		_race_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_race_bar.add_theme_stylebox_override("panel", UIKit.box(Color(0.045, 0.06, 0.085, 0.62), Color(1, 1, 1, 0.08), 8, 1, Vector4(20, 2, 20, 2)))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 20)
		_race_bar.add_child(row)
		for k in ["wait", "lap", "time", "delta", "gate", "best"]:
			var l: Label = RaceUI.label("", 34 if k == "time" else (22 if k == "delta" else 18), UIKit.TEXT if k in ["time", "wait"] else UIKit.MUTED_LIGHT)
			l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			l.size_flags_vertical = Control.SIZE_FILL
			if k == "time":
				l.custom_minimum_size.x = 118 # steady while the digits run
				l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			row.add_child(l)
			_race_parts[k] = l
		_root.add_child(_race_bar)
		_race_msg = RaceUI.label("", 26)
		_race_msg.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
		_race_msg.grow_horizontal = Control.GROW_DIRECTION_BOTH
		_race_msg.grow_vertical = Control.GROW_DIRECTION_BEGIN
		_race_msg.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_race_msg.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
		_race_msg.add_theme_constant_override("outline_size", 6)
		_root.add_child(_race_msg)
	# Bottom centre: over the stick overlay when it is on, clear of the OSD.
	var lift: float = 160.0 if _sticks != null and _sticks.visible else 18.0
	_race_bar.offset_bottom = -lift
	_race_bar.offset_top = -lift
	_race_msg.offset_bottom = -lift - 52.0
	_race_msg.offset_top = -lift - 52.0
	var wait: bool = d.get("wait", false)
	var best: String = d.get("best", "")
	var p: Dictionary = _race_parts
	p.wait.visible = wait
	p.wait.text = "FLY THROUGH START  ·  %d LAPS" % int(d.get("laps", 2))
	p.lap.visible = not wait
	p.lap.text = "LAP %d/%d" % [int(d.get("lap", 1)), int(d.get("laps", 2))]
	p.time.visible = not wait
	p.time.text = d.get("time", "")
	var delta: String = d.get("delta", "")
	p.delta.visible = not wait and delta != ""
	p.delta.text = delta
	p.delta.add_theme_color_override("font_color", RaceUI.GOOD if d.get("delta_good", false) else RaceUI.BAD)
	p.gate.visible = not wait
	p.gate.text = "GATE %d/%d" % [int(d.get("gate", 0)), int(d.get("gates", 0))]
	p.best.visible = best != ""
	p.best.text = "BEST " + best
	_race_bar.visible = true
	var msg: String = d.get("msg", "")
	_race_msg.text = msg
	_race_msg.visible = msg != ""
	_race_msg.add_theme_color_override("font_color", RaceUI.GOOD if d.get("msg_good", false) else RaceUI.BAD)

## The finish card (RaceCourse._finish; the data: RaceUI.finish_card),
## centred over the flight view until SPACE (or the radio's reset
## control, which also puts the drone back in front of START) closes it.
var _results: Control
var _close_was_on: bool = true
func show_race_finish(d: Dictionary) -> void:
	if _results:
		_results.queue_free()
	_close_was_on = true # a key already held doesn't close the new card
	# Plain words, never a raw control id ("switch on axis 7").
	var radio: bool = InputManager.reset_control_name() != "not assigned"
	d["close_hint"] = "SPACE  close     ·     %s  back to START" % ("R / radio reset" if radio else "R")
	var card: Control = RaceUI.finish_card(d)
	var holder := CenterContainer.new()
	holder.set_anchors_preset(Control.PRESET_FULL_RECT)
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(card)
	_results = holder
	_root.add_child(_results)

func results_open() -> bool:
	return _results != null and is_instance_valid(_results) and not _results.is_queued_for_deletion()

func close_race_results() -> void:
	if results_open():
		_results.queue_free()
	_results = null

func _poll_results_close() -> void:
	if not results_open():
		return
	var on: bool = Input.is_key_pressed(KEY_SPACE) or InputManager.reset_key_pressed()
	if on and not _close_was_on:
		close_race_results()
	_close_was_on = on

func _draw_crosshair() -> void:
	var center: Vector2 = _crosshair.size / 2.0
	var color := Color(1, 1, 1, 0.75)
	var gap := 6.0
	var length := 10.0
	var thickness := 2.0
	_crosshair.draw_line(center + Vector2(0, -gap - length), center + Vector2(0, -gap), color, thickness)
	_crosshair.draw_line(center + Vector2(0, gap), center + Vector2(0, gap + length), color, thickness)
	_crosshair.draw_line(center + Vector2(-gap - length, 0), center + Vector2(-gap, 0), color, thickness)
	_crosshair.draw_line(center + Vector2(gap, 0), center + Vector2(gap + length, 0), color, thickness)
	_crosshair.draw_circle(center, 1.5, color)

func _handle_toggle() -> void:
	var key := Input.is_key_pressed(KEY_O)
	if key and not _prev_toggle_key:
		_panel_visible = not _panel_visible
	_prev_toggle_key = key
	# Esc opens the in-game pause menu (PauseMenu handles it).

func _update_osd_status() -> void:
	var armed_text := "ARMED" if InputManager.armed else "DISARMED"
	var mode_text := "ANGLE" if InputManager.self_level else "ACRO"
	_osd_labels.mode.text = mode_text
	_osd_labels.status.text = armed_text

func _update_flight_alert() -> void:
	var title := "Disarmed"
	var detail := InputManager.arm_hint()
	if _drone.stuck_time > 0.4:
		title = "Crashed"
		detail = "Turning upright in %.1f s" % maxf(Drone.RECOVER_TIME - _drone.stuck_time, 0.0)
	_flight_alert.visible = not detail.is_empty()
	_flight_alert_title.text = title
	_flight_alert_detail.text = detail

func hide_status_for_capture() -> void:
	_fps_label.self_modulate.a = 0.0
	_flight_status.modulate.a = 0.0
	_flight_alert.modulate.a = 0.0

func _build_tuning_panel() -> void:
	_tuning_panel = PanelContainer.new()
	_tuning_panel.position = Vector2(16, 100)
	_tuning_panel.custom_minimum_size = Vector2(300, 0)
	_root.add_child(_tuning_panel)

	var vbox := VBoxContainer.new()
	_tuning_panel.add_child(vbox)

	var title := Label.new()
	title.text = "PID & Camera Tuning (O to hide)"
	vbox.add_child(title)

	_add_slider(vbox, "Max Angle (self-level)", 10.0, 60.0, 1.0, _drone.max_angle_deg, func(v: float): _drone.max_angle_deg = v)
	_add_slider(vbox, "Angle P Gain", 2.0, 15.0, 0.5, _drone.angle_p_gain, func(v: float): _drone.angle_p_gain = v)
	_add_slider(vbox, "Roll P", 0.0, 100.0, 1.0, _drone.roll_p, func(v: float): _drone.roll_p = v)
	_add_slider(vbox, "Roll I", 0.0, 200.0, 1.0, _drone.roll_i, func(v: float): _drone.roll_i = v)
	_add_slider(vbox, "Roll D", 0.0, 2.0, 0.05, _drone.roll_d, func(v: float): _drone.roll_d = v)
	_add_slider(vbox, "Pitch P", 0.0, 100.0, 1.0, _drone.pitch_p, func(v: float): _drone.pitch_p = v)
	_add_slider(vbox, "Pitch I", 0.0, 200.0, 1.0, _drone.pitch_i, func(v: float): _drone.pitch_i = v)
	_add_slider(vbox, "Pitch D", 0.0, 2.0, 0.05, _drone.pitch_d, func(v: float): _drone.pitch_d = v)
	_add_slider(vbox, "Yaw P", 0.0, 100.0, 1.0, _drone.yaw_p, func(v: float): _drone.yaw_p = v)
	_add_slider(vbox, "Yaw I", 0.0, 200.0, 1.0, _drone.yaw_i, func(v: float): _drone.yaw_i = v)
	_add_slider(vbox, "Yaw D", 0.0, 2.0, 0.05, _drone.yaw_d, func(v: float): _drone.yaw_d = v)
	_add_slider(vbox, "Camera Angle", 0.0, 90.0, 1.0, _drone.camera_angle_deg, func(v: float): _drone.camera_angle_deg = v)
	_add_slider(vbox, "Camera FOV", 50.0, 150.0, 1.0, _drone.camera_fov_deg, func(v: float): _drone.camera_fov_deg = v)
	_add_slider(vbox, "Throttle Curve", 0.5, 3.0, 0.05, _drone.throttle_curve, func(v: float): _drone.throttle_curve = v)

func _add_slider(parent: VBoxContainer, label_text: String, min_v: float, max_v: float, step: float, initial: float, on_change: Callable) -> void:
	var row := HBoxContainer.new()
	parent.add_child(row)

	var lbl := Label.new()
	lbl.text = label_text
	lbl.custom_minimum_size = Vector2(90, 0)
	row.add_child(lbl)

	var slider := HSlider.new()
	slider.min_value = min_v
	slider.max_value = max_v
	slider.step = step
	slider.value = initial
	slider.custom_minimum_size = Vector2(140, 0)
	row.add_child(slider)

	var value_lbl := Label.new()
	value_lbl.text = str(snapped(initial, step))
	value_lbl.custom_minimum_size = Vector2(50, 0)
	row.add_child(value_lbl)

	slider.value_changed.connect(func(v: float):
		on_change.call(v)
		value_lbl.text = str(snapped(v, step))
	)
