# I did this, with the help of ChatGPT and Claude. - Teal

extends HBModifier

const LOG_NAME := "MightyModifier"

# Last chart context, set from PreGameScreen
static var s_last_song_id: String = ""
static var s_last_difficulty: String = ""

const NOTE_VFX_SHADER_PATH := "user://editor_scripts/Shaders/note_vfx.gdshader"
const FULLSCREEN_SPOT_SHADER_PATH := "user://editor_scripts/Shaders/spot_overlay.gdshader"

# Spotlight capacity. Each lit note draws a target+icon PAIR (2 holes), so
# NOTE_MAX notes => up to NOTE_MAX * 2 holes. SPOT_MAX must match the
# MAX_SPOTS constant inside spot_overlay.gdshader.
const SPOT_MAX := 8
const NOTE_MAX := 4
# How much dark veil the TARGET spot leaves over its interior, so the icon
# spot (which leaves none) reads as a brighter core when it sits inside the
# target — e.g. the quad-chord entrance where heads park inside the rings.
# 0.0 = target fully clear (icon invisible inside it, old behavior),
# ~0.35 = note still clearly visible but the head pops. Tune to taste.
const SPOT_TARGET_VEIL := 0.35
const PHVFXAnimBank = preload("user://editor_scripts/Utilities/ph_vfx_anim_bank.gd")
# Canonical easing (shared with ph_vfx_anim_bank.gd and field_vfx_module.gd)
const PHEase = preload("user://editor_scripts/Utilities/ph_ease.gd")
# Canonical field-segment evaluator (shared with field_vfx_module.gd)
const PHFieldEval = preload("user://editor_scripts/Utilities/ph_field_eval.gd")

const VFX_META_ORIG_MAT := "_vfx_orig_material"
const VFX_META_SM       := "_vfx_sm"
const SLIDE_CHAIN_MAX_HEAD_DT_MS := 400  # how far (in ms) a chain piece can look for its head

const PF_ENTRY_TAG := "$PLAYFIELD"
const PF_ROTATE_TAG := "$PF_ROTATE_SEL"
const PF_USE_ABSOLUTE_CHAIN := true
const PF_SCALE_TAG := "$PF_SCALE_SEL" # NEW

const FIELD_PIVOT_GL := Vector2(960.0, 540.0) # GameLayer-local pivot for zoom/rot


var anim_bank := PHVFXAnimBank.new()
var _bank_loaded := false
var _note_shader: Shader = null

var _current_vfx_path: String = ""

var _song_ctx = null            # HBSong, resolved from statics
var _difficulty_ctx: String = ""
var _ctx_checked := false       # only read statics once

# Per-drawer caches
var _drawer_parts: Dictionary = {}   # Node -> parts dict
var _drawer_key: Dictionary = {}     # Node -> [note_data, raw key string]
var _key_remap: Dictionary = {}      # raw_key -> effective key

# Per-frame commit coalescing. Color/glow/transform setters store their
# values as metas and register the CanvasItem here instead of writing the
# shader immediately. One flush at the end of _process_note pushes all
# shader params for each node exactly once per frame, instead of once per
# property. This cuts set_shader_parameter/queue_redraw counts sharply in
# dense VFX sections (the Akari drift case).
var _dirty_cis: Dictionary = {}      # CanvasItem -> true

# Once-per-frame flush state (see _process_note / _flush_frame)
var _frame_flush_queued := false
var _frame_t_ms: int = 0
var _frame_any_drawer = null         # untyped on purpose: may hold a freed node


# Extra: slide chain drawers under GameLayer/LAYER_SlideChainPieces
var _slide_chain_drawers: Array[Node] = []
var _extra_cached: bool = false

# Playfield slide (field animation) state
var _pf_rows_loaded := false
var _pf_rows: Array = []                # [{t0, t1, endpoint: Vector2, ease: String}]
var _pf_chain: Array = []               # [{t0, t1, base: Vector2, end: Vector2, ease}]
var _pf_wrapper: Node2D = null          # runtime wrapper around GameLayer
var _pf_baseline_pos: Vector2 = Vector2.ZERO
var _pf_last_gl_scale: float = 1.0  # last applied GameLayer scale


# NEW: rotation rows for playfield
var _pf_rot_rows: Array = []            # raw rotation rows
var _pf_rot_chain: Array = []           # [{t0,t1,a0,a1,ease,pivot_parent}]
var _pf_game_layer: Node2D = null       # GameLayer reference for pivot conversion

var _pf_scale_rows: Array = []          # [{t0,t1,s0,s1,ease}]
var _pf_baseline_scale: float = 1.0     # wrapper baseline (slides only / legacy)
var _pf_baseline_gl_scale: float = 1.0  # NEW: GameLayer baseline scale for zoom
var _pf_baseline_game_layer_pos: Vector2 = Vector2.ZERO

# Add these new member variables near the other _pf_ variables (around line 70-80):

# ─── JudgementLabel support (runtime) ───
var _jl_wrapper: Node2D = null
var _jl_label: Control = null
var _jl_baseline_wrapper_pos: Vector2 = Vector2.ZERO
var _jl_baseline_label_pos: Vector2 = Vector2.ZERO
var _jl_original_parent: Node = null
var _jl_original_index: int = -1

# ─── UserUI support (runtime) ───
var _userui: Control = null
var _userui_child_baselines: Dictionary = {}  # child name -> baseline position

# ─── Lyric color support (runtime) ───
const LYRIC_COLOR_TAG := "$LYRIC_COLOR"
var _lyric_rows_loaded := false
var _lyric_rows: Array = []                 # [{t0, t1, sung, unsung, has_sung, has_unsung, ease}]
var _lyrics_node: Control = null            # base lyrics Label (UNSUNG text)
var _lyrics_sung: Label = null              # child "Label2" (SUNG overlay)
var _lyric_baseline_unsung: Color = Color.WHITE
var _lyric_baseline_sung: Color = Color.WHITE
var _lyrics_baselines_captured := false
var _lyric_active_now := false              # true while a phrase window is applying color
var _lyric_last_unsung: Color = Color(9, 9, 9, 0)  # last override pushed (sentinel = none)
var _lyric_last_sung: Color = Color(9, 9, 9, 0)
var _lyrics_search_next_frame: int = 0      # throttle for the full-tree lyrics search

# Extra: trail drawers under GameLayer/LAYER_Trails
var _trail_drawers: Array[Node] = []

# Runtime time tracking so we can tick even when there are no drawers
var _rt_last_chart_ms: float = -1.0
var _rt_last_wall_ms: int = -1

# Spotlight overlay (full-screen)
var _spot_overlay = null            # ColorRect
var _spot_shader: Shader = null
# Drawers that should have a spotlight following them (legacy — kept for
# now to avoid breaking any other references; new code should use
# _drawers_by_key below)
var _spot_drawers: Array = []

# Per-key reverse map: effective_key -> Array[Node] of drawers currently
# associated with that key. Rebuilt each main update frame; consulted by
# _update_spot_overlay so it can anchor to live drawers without
# accumulating stale entries.
var _drawers_by_key: Dictionary = {}

# Persistent anchor map for the spotlight overlay. Project Heartbeat hands the
# mod one drawer per _process_note call, so a chord's notes arrive across
# several calls within a frame. We accumulate the most-recent live drawer per
# key here (never wiped per call) and validate liveness + key identity at read
# time, so chords resolve all their anchors instead of only the last one seen.
var _spot_anchor_by_key: Dictionary = {}
var _spot_anchor_prune_frame: int = 0

# Per-frame sampling cache (key -> {S,C,R,O,G} at a given time)
var _frame_sample_time_ms: int = -1
var _frame_sample_cache: Dictionary = {}  # key -> { "S":..., "C":..., "R":..., "O":..., "G":... }

# Mirai link lines (runtime)
const MIRAI_LINE_NODE_NAME := "PH_MiraiLinkLines_RUNTIME"

# Shift the line's on-screen window relative to the segment it represents.
# The segment's own span is [head_time, tail_time] - exactly when the ring
# crosses it. LEAD pulls the start earlier, HOLD pushes the end later.
const MIRAI_LINE_LEAD_MS := 400
const MIRAI_LINE_HOLD_MS := 0

# Logs every show/hide transition with the numbers behind it. Tells you whether
# a late line is a stale clock, a late anchor bind, or just the wrong window.
const MIRAI_LINE_DEBUG := false

# each entry:
# {
#   head_key: String,
#   tail_key: String,
#   head_time: int,
#   tail_time: int,
#   head_drawer: Node,
#   tail_drawer: Node,
#   line: Line2D
# }
var _mirai_links: Array = []
var _mirai_line_root: Node2D = null

# Learned data-space → global-canvas offset. The editor writes each endpoint's
# JSON fallback in note-DATA space, but a live drawer reports GLOBAL-canvas
# space; the two differ by the note field's on-screen placement, which is a
# constant translation for a given resolution. We measure it the first time any
# endpoint resolves to a real drawer and reuse it to place led (drawer-less)
# endpoints in the same space, instead of ~400px off during the lead window.
var _mirai_space_offset: Vector2 = Vector2.ZERO
var _mirai_space_calibrated: bool = false

var _mirai_rows_loaded := false
var _mirai_last_t_ms: int = 0   # last known song time in ms (for Mirai lifetime)

# ─────────────────────────────────────────────
# DRIFT DIAGNOSTIC FLAGS
#   Set DRIFT_DISABLE_PER_FRAME_TICK = true to short-circuit the per-frame
#   VFX work (_process and _on_runtime_tick early-return). Per-note work
#   (_process_note) still runs because the chart engine drives it.
#   Set DRIFT_LOG = true to print video-vs-audio drift every N ms via
#   _process_note callbacks.
# ─────────────────────────────────────────────
const DRIFT_DISABLE_PER_FRAME_TICK := true
const DRIFT_LOG := false
const DRIFT_LOG_INTERVAL_MS := 1000  # log no more often than every 1s
var _drift_last_log_ms: int = -100000
var _drift_video_player_cached: Node = null

func _init() -> void:
	processing_notes = true

# ─────────────────────────────────────────────────────────────
# JudgementLabel wrapper (runtime)
# ─────────────────────────────────────────────────────────────

const JL_WRAPPER_NAME := "PH_JudgementWrapper_RUNTIME"

func _ensure_judgement_label_wrapper(any_drawer: Node) -> void:
	# No field effects → no need to wrap
	if _pf_rows.is_empty() and _pf_rot_rows.is_empty() and _pf_scale_rows.is_empty():
		return
	
	# Already have a valid wrapper?
	if _jl_wrapper != null and _jl_wrapper.is_inside_tree():
		return
	
	# Need a live drawer to climb up and find JudgementLabel
	if any_drawer == null or not any_drawer.is_inside_tree():
		return
	
	# Walk upwards to find RhythmGame (JudgementLabel's parent)
	var cur: Node = any_drawer
	var rhythm_game: Node = null
	while cur != null:
		if String(cur.name) == "RhythmGame":
			rhythm_game = cur
			break
		cur = cur.get_parent()
	
	if rhythm_game == null:
		# Try finding it from GameLayer's ancestors
		cur = any_drawer
		while cur != null:
			if String(cur.name) == "GameLayer":
				# Go up a few levels to find RhythmGame
				var parent := cur.get_parent()
				while parent != null:
					if String(parent.name) == "RhythmGame":
						rhythm_game = parent
						break
					# Also check siblings
					var rg := parent.get_node_or_null("RhythmGame")
					if rg != null:
						rhythm_game = rg
						break
					parent = parent.get_parent()
				break
			cur = cur.get_parent()
	
	if rhythm_game == null:
		return
	
	# Find JudgementLabel
	var jl := rhythm_game.find_child("JudgementLabel", true, false)
	if not (jl is Control):
		return
	
	_jl_label = jl as Control
	var jl_parent := _jl_label.get_parent()
	if jl_parent == null:
		return
	
	# Check if already wrapped
	var existing_wrapper := jl_parent.get_node_or_null(JL_WRAPPER_NAME)
	if existing_wrapper is Node2D and existing_wrapper.is_ancestor_of(_jl_label):
		_jl_wrapper = existing_wrapper as Node2D
		_jl_baseline_wrapper_pos = _jl_wrapper.position
		_jl_baseline_label_pos = _jl_label.position
		return
	
	# Store original parent info for cleanup
	_jl_original_parent = jl_parent
	_jl_original_index = _jl_label.get_index()
	_jl_baseline_label_pos = _jl_label.position
	
	# Create wrapper
	_jl_wrapper = Node2D.new()
	_jl_wrapper.name = JL_WRAPPER_NAME
	
	# Insert wrapper at JudgementLabel's position in tree
	jl_parent.add_child(_jl_wrapper)
	jl_parent.move_child(_jl_wrapper, _jl_original_index)
	
	# Reparent JudgementLabel under wrapper
	jl_parent.remove_child(_jl_label)
	_jl_wrapper.add_child(_jl_label)
	
	# Restore label's position (now relative to wrapper which is at origin)
	_jl_label.position = _jl_baseline_label_pos
	_jl_baseline_wrapper_pos = Vector2.ZERO
	
	print("%s: Wrapped JudgementLabel for field VFX" % LOG_NAME)


func _unwrap_judgement_label() -> void:
	if _jl_label == null or _jl_wrapper == null:
		return
	if not is_instance_valid(_jl_label) or not is_instance_valid(_jl_wrapper):
		_jl_label = null
		_jl_wrapper = null
		return
	
	var wrapper_parent := _jl_wrapper.get_parent()
	if wrapper_parent == null:
		return
	
	# Restore JudgementLabel to original parent
	_jl_wrapper.remove_child(_jl_label)
	
	if _jl_original_parent != null and is_instance_valid(_jl_original_parent):
		_jl_original_parent.add_child(_jl_label)
		if _jl_original_index >= 0:
			var max_idx := _jl_original_parent.get_child_count() - 1
			var target_idx := mini(_jl_original_index, max_idx)
			_jl_original_parent.move_child(_jl_label, target_idx)
	else:
		wrapper_parent.add_child(_jl_label)
		wrapper_parent.move_child(_jl_label, _jl_wrapper.get_index())
	
	# Restore baseline position
	_jl_label.position = _jl_baseline_label_pos
	
	# Remove wrapper
	_jl_wrapper.queue_free()
	_jl_wrapper = null
	_jl_label = null
	_jl_original_parent = null
	_jl_original_index = -1


func _update_judgement_label(t_ms: float) -> void:
	if _jl_wrapper == null or not _jl_wrapper.is_inside_tree():
		return
	if _jl_label == null or not _jl_label.is_inside_tree():
		return
	
	# Get the scale pivot for the current time from the active scale row
	var scale_pivot := _get_pf_scale_pivot_at(t_ms)
	
	# 1) Slides - compute offset from field movement
	var jl_slide_offset := _eval_pf_pos(t_ms) - _pf_baseline_pos
	
	# 2) Scale around the pivot
	var sfac := _eval_pf_scale_at(t_ms)
	
	# The JudgementLabel's screen position at baseline (wrapper at origin, label at its original pos)
	var label_screen_pos := _jl_baseline_label_pos
	
	# The label's position relative to the scale pivot
	var label_to_pivot := label_screen_pos - scale_pivot
	
	# At scale sfac, where we want the label vs where it would be
	var desired_label_pos := scale_pivot + label_to_pivot * sfac
	var uncompensated_label_pos := label_screen_pos * sfac
	var scale_compensation := desired_label_pos - uncompensated_label_pos
	
	# Apply scale to wrapper
	_jl_wrapper.scale = Vector2(sfac, sfac)
	
	# Wrapper position = slide offset + scale compensation
	var final_pos := jl_slide_offset + scale_compensation
	
	# 3) Rotation around the authored pivot (not hardcoded center)
	var rot_res := _eval_pf_rot_at(t_ms)
	if rot_res.get("ok", false):
		var angle_deg := float(rot_res["angle"])
		_jl_wrapper.rotation_degrees = angle_deg
		
		# Get the rotation pivot from the segment (authored in UI)
		var seg: Dictionary = rot_res.get("seg", {})
		var rot_pivot: Vector2 = seg.get("pivot_parent", FIELD_PIVOT_GL)
		
		# Rotate wrapper position around the authored pivot
		var rel := final_pos - rot_pivot
		var rotated_pos := rot_pivot + rel.rotated(deg_to_rad(angle_deg))
		_jl_wrapper.position = rotated_pos
	else:
		_jl_wrapper.rotation_degrees = 0.0
		_jl_wrapper.position = final_pos

# ─────────────────────────────────────────────────────────────
# UserUI support (runtime)
# ─────────────────────────────────────────────────────────────

func _ensure_userui(any_drawer: Node) -> void:
	# Check if any rows have apply_to_userui set
	var has_any_userui_effect := false
	for r in _pf_rows:
		if r.get("apply_to_userui", false):
			has_any_userui_effect = true
			break
	if not has_any_userui_effect:
		for rr in _pf_rot_rows:
			if rr.get("apply_to_userui", false):
				has_any_userui_effect = true
				break
	if not has_any_userui_effect:
		for sr in _pf_scale_rows:
			if sr.get("apply_to_userui", false):
				has_any_userui_effect = true
				break
	
	if not has_any_userui_effect:
		return
	
	# Already found?
	if _userui != null and is_instance_valid(_userui):
		return
	
	# Need a live drawer to climb up and find UserUI
	if any_drawer == null or not any_drawer.is_inside_tree():
		return
	
	# Walk upwards to find RhythmGame
	var cur: Node = any_drawer
	var rhythm_game: Node = null
	while cur != null:
		if String(cur.name) == "RhythmGame":
			rhythm_game = cur
			break
		cur = cur.get_parent()
	
	if rhythm_game == null:
		return
	
	# Find UserUI - it's the one with TitleBox as a child
	var all_useruis: Array = []
	_find_all_by_name(rhythm_game, "UserUI", all_useruis)
	
	for ui in all_useruis:
		if ui is Control:
			var n := ui as Node
			var titlebox := n.find_child("TitleBox", false, false)
			if titlebox != null:
				_userui = ui as Control
				# Store baseline positions of all children
				_userui_child_baselines.clear()
				for child in _userui.get_children():
					if child is Control:
						_userui_child_baselines[child.name] = (child as Control).position
				print("%s: Found UserUI for field VFX" % LOG_NAME)
				return


func _find_all_by_name(node: Node, target_name: String, results: Array) -> void:
	if node.name == target_name:
		results.append(node)
	for child in node.get_children():
		_find_all_by_name(child, target_name, results)


func _reset_userui() -> void:
	if _userui == null or not is_instance_valid(_userui):
		return
	for child in _userui.get_children():
		if child is Control:
			var ctrl := child as Control
			if _userui_child_baselines.has(ctrl.name):
				ctrl.position = _userui_child_baselines[ctrl.name]
			ctrl.rotation = 0.0
			ctrl.pivot_offset = Vector2.ZERO
			ctrl.scale = Vector2.ONE
	_userui = null
	_userui_child_baselines.clear()


func _update_userui(t_ms: float) -> void:
	if _userui == null or not is_instance_valid(_userui):
		return
	
	# Check if any active rows have apply_to_userui set
	var has_slide_userui := false
	var has_scale_userui := false
	var has_rot_userui := false
	
	for r in _pf_rows:
		if r.get("apply_to_userui", false) and t_ms >= float(r["t0"]):
			has_slide_userui = true
			break
	for sr in _pf_scale_rows:
		if sr.get("apply_to_userui", false) and t_ms >= float(sr["t0"]):
			has_scale_userui = true
			break
	for rr in _pf_rot_rows:
		if rr.get("apply_to_userui", false) and t_ms >= float(rr["t0"]):
			has_rot_userui = true
			break
	
	if not has_slide_userui and not has_scale_userui and not has_rot_userui:
		# Reset to baseline when no userui effects active
		for child in _userui.get_children():
			if child is Control:
				var ctrl := child as Control
				if _userui_child_baselines.has(ctrl.name):
					ctrl.position = _userui_child_baselines[ctrl.name]
				ctrl.rotation = 0.0
				ctrl.pivot_offset = Vector2.ZERO
				ctrl.scale = Vector2.ONE
		return
	
	# Calculate slide offset (position change)
	var slide_offset := Vector2.ZERO
	if has_slide_userui:
		slide_offset = _eval_slide_offset_userui_at(t_ms)
	
	# Calculate scale factor
	var scale_factor := 1.0
	var scale_pivot := FIELD_PIVOT_GL
	if has_scale_userui:
		var scale_result := _eval_scale_userui_at(t_ms)
		scale_factor = scale_result["factor"]
		scale_pivot = scale_result["pivot"]
	
	# Calculate rotation
	var angle_deg := 0.0
	var rot_pivot := FIELD_PIVOT_GL
	if has_rot_userui:
		var g := _eval_rot_userui_at(t_ms)
		if g.get("ok", false):
			angle_deg = float(g["angle"])
			rot_pivot = g.get("pivot", FIELD_PIVOT_GL)
	
	# Apply transforms to each child
	for child in _userui.get_children():
		if child is Control:
			var ctrl := child as Control
			var child_name := ctrl.name
			
			# Get baseline position
			if not _userui_child_baselines.has(child_name):
				_userui_child_baselines[child_name] = ctrl.position
			var baseline_pos: Vector2 = _userui_child_baselines[child_name]
			
			# Start with baseline position + slide offset
			var new_pos := baseline_pos + slide_offset
			
			# Apply scale around pivot
			if has_scale_userui and scale_factor != 1.0:
				var rel_to_pivot := new_pos - scale_pivot
				var scaled_rel := rel_to_pivot * scale_factor
				new_pos = scale_pivot + scaled_rel
				ctrl.scale = Vector2(scale_factor, scale_factor)
			else:
				ctrl.scale = Vector2.ONE
			
			ctrl.position = new_pos
			
			# Apply rotation around pivot
			if has_rot_userui and angle_deg != 0.0:
				ctrl.pivot_offset = rot_pivot - new_pos
				ctrl.rotation = deg_to_rad(angle_deg)
			else:
				ctrl.pivot_offset = Vector2.ZERO
				ctrl.rotation = 0.0


# Helper: evaluate slide offset for UserUI-only rows at time t_ms
func _eval_slide_offset_userui_at(t_ms: float) -> Vector2:
	if _pf_rows.is_empty():
		return Vector2.ZERO
	
	# Build a chain of userui-enabled slide rows sorted by start time
	var userui_rows: Array = []
	for r in _pf_rows:
		if r.get("apply_to_userui", false):
			userui_rows.append(r)
	
	if userui_rows.is_empty():
		return Vector2.ZERO
	
	userui_rows.sort_custom(func(a, b): return float(a["t0"]) < float(b["t0"]))
	
	var prev_end := Vector2.ZERO
	for i in range(userui_rows.size()):
		var r = userui_rows[i]
		var t0 := float(r["t0"])
		var t1 := float(r["t1"])
		
		if t_ms < t0:
			return prev_end
		elif t_ms <= t1:
			var pr := _progress(t_ms, t0, t1)
			var e := _ease_eval(String(r["ease"]), pr)
			return prev_end.lerp(r["endpoint"], e)
		else:
			prev_end = r["endpoint"]
	
	return prev_end


# Helper: evaluate scale for UserUI-only rows at time t_ms
func _eval_scale_userui_at(t_ms: float) -> Dictionary:
	if _pf_scale_rows.is_empty():
		return {"factor": 1.0, "pivot": FIELD_PIVOT_GL}
	
	var userui_rows: Array = []
	for sr in _pf_scale_rows:
		if sr.get("apply_to_userui", false):
			userui_rows.append(sr)
	
	if userui_rows.is_empty():
		return {"factor": 1.0, "pivot": FIELD_PIVOT_GL}
	
	userui_rows.sort_custom(func(a, b): return float(a["t0"]) < float(b["t0"]))
	
	var prev_scale := 1.0
	var current_pivot := FIELD_PIVOT_GL
	
	for i in range(userui_rows.size()):
		var sr = userui_rows[i]
		var t0 := float(sr["t0"])
		var t1 := float(sr["t1"])
		current_pivot = sr.get("pivot_gl", FIELD_PIVOT_GL)
		
		if t_ms < t0:
			return {"factor": prev_scale, "pivot": current_pivot}
		elif t_ms <= t1:
			var pr := _progress(t_ms, t0, t1)
			var e := _ease_eval(String(sr["ease"]), pr)
			var scale_factor := lerpf(float(sr["s0"]), float(sr["s1"]), e)
			return {"factor": scale_factor, "pivot": current_pivot}
		else:
			prev_scale = float(sr["s1"])
	
	return {"factor": prev_scale, "pivot": current_pivot}


# Helper: evaluate rotation for UserUI-only rows at time t_ms
func _eval_rot_userui_at(t_ms: float) -> Dictionary:
	if _pf_rot_rows.is_empty():
		return {"ok": false}
	
	var userui_rows: Array = []
	for rr in _pf_rot_rows:
		if rr.get("apply_to_userui", false):
			userui_rows.append(rr)
	
	if userui_rows.is_empty():
		return {"ok": false}
	
	userui_rows.sort_custom(func(a, b): return float(a["t0"]) < float(b["t0"]))
	
	var prev_angle := 0.0
	var current_pivot := FIELD_PIVOT_GL
	
	for i in range(userui_rows.size()):
		var rr = userui_rows[i]
		var t0 := float(rr["t0"])
		var t1 := float(rr["t1"])
		current_pivot = rr.get("pivot_gl", FIELD_PIVOT_GL)
		
		if t_ms < t0:
			return {"ok": true, "angle": prev_angle, "pivot": current_pivot}
		elif t_ms <= t1:
			var pr := _progress(t_ms, t0, t1)
			var e := _ease_eval(String(rr["ease"]), pr)
			var angle := lerpf(float(rr["a0"]), float(rr["a1"]), e)
			return {"ok": true, "angle": angle, "pivot": current_pivot}
		else:
			prev_angle = float(rr["a1"])
	
	return {"ok": true, "angle": prev_angle, "pivot": current_pivot}

# ─────────────────────────────────────────────
# Metadata
# ─────────────────────────────────────────────

static func get_modifier_name() -> String:
	return "VFX (PH Shader Pack)"

func get_modifier_list_name() -> String:
	return get_modifier_name()

static func get_modifier_description() -> String:
	return "Enables effects for VFX and MIRAI charts. Leaderboard legal."

# VFX is purely cosmetic and doesn't affect gameplay, so it's leaderboard legal
static func is_leaderboard_legal() -> bool:
	return true


# Same path helper as editor MegaInjector
static func get_vfx_path_for_song(song, difficulty: String) -> String:
	if song == null:
		return ""
	var sid := String(song.id)
	var diff := difficulty.replace(" ", "_")
	return "user://editor_songs/%s/%s_vfx.json" % [sid, diff]

# ─────────────────────────────────────────────
# Static helpers for menus / tools
# ─────────────────────────────────────────────

static var _song_vfx_cache: Dictionary = {}


static func has_any_vfx_for_song(song: HBSong) -> bool:
	if song == null:
		return false

	var sid := String(song.id)
	if _song_vfx_cache.has(sid):
		return bool(_song_vfx_cache[sid])

	var has := false

	# Primary: look next to the song file, no matter where it lives.
	# This mirrors the logic we used in WorkshopUploadForm.
	var song_fs_path := ProjectSettings.globalize_path(song.path)
	var dir_path := song_fs_path

	# If song.path points to a file, fall back to its folder
	if not DirAccess.dir_exists_absolute(dir_path):
		dir_path = song_fs_path.get_base_dir()

	if DirAccess.dir_exists_absolute(dir_path):
		var d := DirAccess.open(dir_path)
		if d != null:
			d.list_dir_begin()
			while true:
				var fname := d.get_next()
				if fname == "":
					break
				if d.current_is_dir():
					continue

				var lower := fname.to_lower()
				if not lower.ends_with(".json"):
					continue

				# Be slightly flexible: *_vfx.json or any JSON with "vfx" in the name
				if lower.ends_with("_vfx.json") or lower.find("vfx") != -1:
					has = true
					break
			d.list_dir_end()

	_song_vfx_cache[sid] = has
	return has


static func clear_vfx_cache() -> void:
	_song_vfx_cache.clear()


# ─────────────────────────────────────────────
# Context from statics (PreGameScreen sets these)
# ─────────────────────────────────────────────

func _ensure_context_from_statics() -> void:
	if _ctx_checked:
		return
	_ctx_checked = true

	if _song_ctx != null and _difficulty_ctx != "":
		return

	if s_last_song_id == "" or s_last_difficulty == "":
		print("%s: no static context set (s_last_song_id/s_last_difficulty empty)" % LOG_NAME)
		return

	if SongLoader.songs.has(s_last_song_id):
		_song_ctx = SongLoader.songs[s_last_song_id]
		_difficulty_ctx = s_last_difficulty
		print("%s: context from statics → song_id=%s, difficulty=%s" % [
			LOG_NAME, s_last_song_id, s_last_difficulty
		])
	else:
		print("%s: static song id %s not found in SongLoader.songs" % [LOG_NAME, s_last_song_id])


func _song_has_single_chart() -> bool:
	# Unknown song or no chart list: stay strict and don't borrow.
	if _song_ctx == null or not ("charts" in _song_ctx):
		return false
	return _song_ctx.charts.size() <= 1


func _detect_vfx_path() -> String:
	_ensure_context_from_statics()

	# If we have song + difficulty context, first try to find a VFX JSON
	# *next to the chart file/folder* (works for workshop AND editor songs).
	if _song_ctx != null and _difficulty_ctx != "":
		var song_res_path: String = _song_ctx.path
		if song_res_path != "":
			# Convert to OS path so we can poke around with DirAccess
			var song_fs_path := ProjectSettings.globalize_path(song_res_path)
			var dir_path := song_fs_path

			# If song.path is a file, use its parent directory instead.
			if not DirAccess.dir_exists_absolute(dir_path):
				dir_path = song_fs_path.get_base_dir()

			if DirAccess.dir_exists_absolute(dir_path):
				var dir := DirAccess.open(dir_path)
				if dir != null:
					var diff_tag := _difficulty_ctx.replace(" ", "_").to_lower()

					var preferred_os_path := ""   # "<difficulty>_vfx.json"
					var fallback_os_path := ""    # any "*_vfx.json"
					var loose_os_path := ""       # any JSON with "vfx" in the name

					dir.list_dir_begin()
					while true:
						var fn := dir.get_next()
						if fn == "":
							break
						if dir.current_is_dir():
							continue

						var lower := String(fn).to_lower()
						if not lower.ends_with(".json"):
							continue

						# Strong preference: "<difficulty>_vfx.json" (e.g. "hard_vfx.json")
						if lower == "%s_vfx.json" % diff_tag:
							preferred_os_path = dir_path.path_join(fn)
							break

						# Next: any "*_vfx.json" in this folder.
						if fallback_os_path == "" and lower.ends_with("_vfx.json"):
							fallback_os_path = dir_path.path_join(fn)
							continue

						# Final song-local fallback: any JSON with "vfx" in the name.
						if loose_os_path == "" and lower.find("vfx") != -1:
							loose_os_path = dir_path.path_join(fn)
					dir.list_dir_end()

					var os_path := preferred_os_path
					# Only borrow another file when this song has a single chart.
					# Otherwise a chart with no VFX would play a sibling difficulty's VFX.
					var single_chart := _song_has_single_chart()
					if os_path == "" and single_chart and fallback_os_path != "":
						os_path = fallback_os_path
					if os_path == "" and single_chart and loose_os_path != "":
						os_path = loose_os_path

					if os_path != "":
						# Convert back to a project path ("user://...") for FileAccess.
						var vfs_path := ProjectSettings.localize_path(os_path)
						print("%s: using song-local VFX JSON at %s" % [LOG_NAME, vfs_path])
						return vfs_path

		# Legacy editor path (user://editor_songs/<id>/<diff>_vfx.json)
		var candidate := get_vfx_path_for_song(_song_ctx, _difficulty_ctx)
		print("%s: candidate VFX path from song/diff: %s" % [LOG_NAME, candidate])
		if FileAccess.file_exists(candidate):
			print("%s: using chart-specific VFX JSON at %s" % [LOG_NAME, candidate])
			return candidate
		else:
			print("%s: chart-specific JSON missing at %s" % [LOG_NAME, candidate])

	# Global fallback: old single-slot JSON, if someone still uses it.
	var fallback_path := "user://note_vfx.json"
	if _song_has_single_chart() and FileAccess.file_exists(fallback_path):
		print("%s: falling back to global VFX JSON at %s" % [LOG_NAME, fallback_path])
		return fallback_path

	print("%s: no VFX JSON found (local, chart-specific, or fallback)." % LOG_NAME)
	return ""


# ─────────────────────────────────────────────
# Runtime: per-note hook (from LAYER_Notes)
# ─────────────────────────────────────────────

func _process_note(drawers: Array, time_sec: float, _note_speed: float) -> void:
	var t_ms: int = int(time_sec * 1000.0)
	_mirai_last_t_ms = t_ms  # cache current time for Mirai links
	_rt_last_chart_ms = float(t_ms)
	_rt_last_wall_ms = Time.get_ticks_msec()

	# DRIFT EXPERIMENT: log video vs audio drift periodically
	if DRIFT_LOG and t_ms - _drift_last_log_ms >= DRIFT_LOG_INTERVAL_MS:
		_drift_last_log_ms = t_ms
		print("[DriftHeartbeat] _process_note called at t_ms=%d, drawers=%d" % [t_ms, drawers.size()])
		_log_drift(t_ms, drawers.size())

	_ensure_bank_loaded()
	_ensure_note_shader()
	_ensure_playfield_rows_loaded()
	_ensure_mirai_rows_loaded()

	if anim_bank == null:
		return

	var first_drawer: Node = null
	if not drawers.is_empty():
		first_drawer = drawers[0] as Node

	# PERF: PH calls _process_note once PER NOTE, not once per frame. Everything
	# global (field, lyrics, spotlight, slide chains, trails, Mirai, the dirty
	# flush) used to run inside every call, so a frame with 30 notes on screen
	# did all of it 30 times. Now each call only records what it saw, and the
	# global work runs once, deferred to the end of the frame (_flush_frame).
	# Deferred calls flush before rendering, so results still land this frame.
	_accumulate_spot_anchors(drawers)
	_frame_t_ms = t_ms
	if first_drawer != null:
		_frame_any_drawer = first_drawer
	if not _frame_flush_queued:
		_frame_flush_queued = true
		_flush_frame.call_deferred()

	if drawers.is_empty():
		return

	# Main note drawers (LAYER_Notes)
	# Rebuild the per-key reverse map from scratch each main update so it
	# reflects only currently-live drawers. This is the runtime equivalent
	# of the editor's _rev_map_playtest and replaces the old _spot_drawers
	# accumulation, which couldn't reliably distinguish live from stale
	# drawers under the beta build.
	_drawers_by_key.clear()
	for d in drawers:
		if d == null or not (d is Node):
			continue

		var nd = null
		if d.has_method("get"):
			nd = d.get("note_data")

		var key: String = _get_effective_key_for_drawer(d)
		if key == "":
			continue

		# Populate the per-key reverse map for _update_spot_overlay.
		if not _drawers_by_key.has(key):
			_drawers_by_key[key] = []
		(_drawers_by_key[key] as Array).append(d)

		# Legacy: keep _spot_drawers populated for now, but it is no
		# longer consulted by _update_spot_overlay.
		if anim_bank.buckets_spot.has(key) and not _spot_drawers.has(d):
			_spot_drawers.append(d)

		var parts: Dictionary = _drawer_parts.get(d, {})
		if parts.is_empty():
			parts = _parts_for_drawer(d)
			_init_part_state(parts)
			_drawer_parts[d] = parts

		var samples := _sample_all_for_key_cached(key, t_ms)
		if samples.is_empty():
			continue

		var S: Dictionary = samples["S"]
		var C: Dictionary = samples["C"]
		var R: Dictionary = samples["R"]
		var O: Dictionary = samples["O"]
		var G: Dictionary = samples["G"]


		_apply_drawer_field_transform(d, R, O, false)

		var O_rel := {
			"head":   O.head - O.target,
			"tail":   O.tail - O.target,
			"target": Vector2.ZERO,
			"hold":   O.hold - O.target,
			"bar1":   O.bar1 - O.target,
			"bar2":   O.bar2 - O.target,
		}

		_apply_parts_all(parts, S, C, R, O_rel, G)

	# Mirai endpoint binding has to see every drawer, so it stays per call.
	_update_mirai_link_drawer_refs(drawers)


# Once-per-frame global work, queued by the first _process_note call of a frame.
func _flush_frame() -> void:
	_frame_flush_queued = false
	var t_ms: int = _frame_t_ms

	var any_drawer: Node = null
	if is_instance_valid(_frame_any_drawer) and (_frame_any_drawer is Node) \
			and (_frame_any_drawer as Node).is_inside_tree():
		any_drawer = _frame_any_drawer as Node
	_frame_any_drawer = null

	_update_playfield_slides(t_ms, any_drawer)

	# Lyric color — independent of playfield rows
	_ensure_lyrics(any_drawer)
	_update_lyrics(float(t_ms))

	# Things that need a concrete drawer (GameLayer climb, spotlight, slide chains)
	if any_drawer != null:
		_ensure_extra_drawers_cached(any_drawer)
		_ensure_spot_overlay(any_drawer)
		# Independent of the overlay: the ticker is what expires Mirai lines
		# during gaps, and it must exist even when the overlay already did.
		_ensure_runtime_ticker(any_drawer)
		_ensure_mirai_line_root(any_drawer)

		# Slide-chain pieces and trails (lists were just rescanned above)
		_update_slide_chain_drawers(t_ms)
		_update_trail_drawers(t_ms)

	# Spotlight must update even on drawer-less frames so it turns off on time.
	# Anchors were already accumulated per call by _accumulate_spot_anchors.
	_update_spot_overlay([], t_ms)

	_update_mirai_lines_runtime()

	# Commit all staged color/glow/transform for every node touched this
	# frame, exactly once each.
	_flush_dirty_cis()


# Per-call half of the spotlight: remember the most recent live drawer per key.
# Cheap, and it has to see every drawer, so it is NOT deferred.
func _accumulate_spot_anchors(drawers: Array) -> void:
	if anim_bank == null or anim_bank.buckets_spot.is_empty():
		return
	for d_live in drawers:
		if d_live == null or not is_instance_valid(d_live) or not (d_live is Node):
			continue
		if not (d_live as Node).is_inside_tree():
			continue
		var lk := _get_effective_key_for_drawer(d_live)
		if lk == "":
			continue
		_spot_anchor_by_key[lk] = d_live

func _process(delta: float) -> void:
	# NOTE: HBModifier extends Resource, not Node, so this callback does
	# not actually fire. Spotlight overlay updates between notes come
	# from _on_runtime_tick (Timer-driven, attached in _ensure_spot_overlay).
	# This stub is kept only because the original code defined it; it has
	# no effect either way.
	if DRIFT_DISABLE_PER_FRAME_TICK:
		return
	# If we’ve never seen chart time, nothing to do
	if _rt_last_chart_ms < 0.0 or _rt_last_wall_ms < 0:
		return
	if anim_bank == null:
		return
	if _spot_overlay == null or not _spot_overlay.is_inside_tree():
		return

	# Approximate current chart time from last known chart time + wall-clock delta
	var now_ms: int = Time.get_ticks_msec()
	var dt_ms: int = now_ms - _rt_last_wall_ms
	if dt_ms <= 0:
		return

	var chart_t_ms: int = int(_rt_last_chart_ms + dt_ms)

	# We don’t have any drawers on these frames, so pass an empty array.
	# _update_spot_overlay will sample SPOT rows at chart_t_ms and
	# turn itself off once there’s no active SPOT anymore.
	_update_spot_overlay([], chart_t_ms)

	# Optionally, keep playfield slides & Mirai lines moving too:
	_update_playfield_slides(chart_t_ms, null)
	_update_mirai_lines_runtime()


# ─────────────────────────────────────────────
# Bank + shader setup
# ─────────────────────────────────────────────

func _ensure_bank_loaded() -> void:
	if _bank_loaded:
		return
	_bank_loaded = true

	var path := _detect_vfx_path()
	_current_vfx_path = path

	if path == "":
		push_warning("%s: No VFX JSON found for current chart." % LOG_NAME)
		return

	if not FileAccess.file_exists(path):
		push_warning("%s: VFX JSON not found at %s" % [LOG_NAME, path])
		return

	anim_bank.clear()
	anim_bank.load_from_json(path)

	# Reset playfield slide data for this chart
	_pf_rows_loaded = false
	_pf_rows.clear()
	_lyric_rows_loaded = false
	_pf_chain.clear()
	_pf_wrapper = null
	_pf_baseline_pos = Vector2.ZERO
	
	# NEW: reset playfield rotation for this chart
	_pf_rot_rows.clear()
	_pf_rot_chain.clear()
	_pf_game_layer = null

	# NEW: reset playfield scale for this chart
	_pf_scale_rows.clear()
	_pf_baseline_scale = 1.0
	_pf_baseline_gl_scale = 1.0
	_pf_last_gl_scale = 1.0


	# Mirai rows will be (re)loaded lazily
	_mirai_rows_loaded = false
	_mirai_links.clear()
	_mirai_line_root = null

	var debug_keys: Array = []
	for k in anim_bank.buckets_scale.keys():
		debug_keys.append(k)
		if debug_keys.size() >= 8:
			break


func _ensure_note_shader() -> void:
	if _note_shader != null:
		return

	var res := load(NOTE_VFX_SHADER_PATH)
	if res is Shader:
		_note_shader = res
	else:
		push_warning("%s: Failed to load note shader at %s" % [LOG_NAME, NOTE_VFX_SHADER_PATH])
		_note_shader = Shader.new()


func _get_shader() -> Shader:
	if _note_shader == null:
		_ensure_note_shader()
	return _note_shader


func _ensure_sm(ci: CanvasItem) -> ShaderMaterial:
	if ci == null:
		return null

	if not ci.has_meta(VFX_META_ORIG_MAT):
		ci.set_meta(VFX_META_ORIG_MAT, ci.material)

	var sm := ci.material as ShaderMaterial
	if sm == null or sm.shader == null:
		sm = ShaderMaterial.new()
		sm.shader = _get_shader()
		sm.resource_local_to_scene = true
		ci.use_parent_material = false
		ci.material = sm

	ci.set_meta(VFX_META_SM, sm)
	return sm


func _pivot_for(ci: CanvasItem) -> Vector2:
	if ci == null or not is_instance_valid(ci):
		return Vector2.ZERO

	# Cache pivot so we don't recompute every frame
	if ci.has_meta("_vfx_pivot"):
		var cached := ci.get_meta("_vfx_pivot")
		if cached is Vector2:
			return cached

	var pivot := Vector2.ZERO

	if ci is Sprite2D:
		var s := ci as Sprite2D
		if s.centered:
			pivot = Vector2.ZERO
		elif s.region_enabled:
			pivot = s.region_rect.size * 0.5 - s.offset
		else:
			var sz := Vector2.ZERO
			if s.texture != null:
				sz = s.texture.get_size()
			pivot = sz * 0.5 - s.offset
	elif ci is Control:
		pivot = (ci as Control).size * 0.5
	elif ci.has_method("get_item_rect"):
		var r: Rect2 = ci.call("get_item_rect")
		pivot = r.position + r.size * 0.5

	ci.set_meta("_vfx_pivot", pivot)
	return pivot



# Store scale/rotation/offset/color/glow on the node; everything is
# committed together, once per node per frame, via _commit_transform during
# the end-of-frame flush (_flush_dirty_cis). Setters never write the shader
# or queue_redraw directly anymore — they only stage values and mark dirty.
func _set_scale(ci: CanvasItem, s: float) -> void:
	if ci == null or not is_instance_valid(ci):
		return
	ci.set_meta("_vfx_scale", s)
	_dirty_cis[ci] = true


func _set_rotation(ci: CanvasItem, deg: float) -> void:
	if ci == null or not is_instance_valid(ci):
		return
	ci.set_meta("_vfx_rot_deg", deg)
	_dirty_cis[ci] = true


func _set_offset(ci: CanvasItem, ofs: Vector2) -> void:
	if ci == null or not is_instance_valid(ci):
		return
	ci.set_meta("_vfx_offset", ofs)
	_dirty_cis[ci] = true


func _set_color(ci: CanvasItem, col: Color) -> void:
	if ci == null or not is_instance_valid(ci):
		return
	ci.set_meta("_vfx_color", col)
	_dirty_cis[ci] = true


func _set_glow(ci: CanvasItem, g: float) -> void:
	if ci == null or not is_instance_valid(ci):
		return
	# Parity with MegaInjector: pass glow straight through
	ci.set_meta("_vfx_glow", max(g, 0.0))
	_dirty_cis[ci] = true

# Compute and apply packed transform for a CanvasItem:
#   x' = M * x + T, with pivot/scale/rotation/offset baked in.
func _commit_transform(ci: CanvasItem) -> void:
	if ci == null or not is_instance_valid(ci):
		return

	var sm := _ensure_sm(ci)
	if sm == null:
		return

	var scale: float = 1.0
	if ci.has_meta("_vfx_scale"):
		scale = float(ci.get_meta("_vfx_scale"))

	var rot_deg: float = 0.0
	if ci.has_meta("_vfx_rot_deg"):
		rot_deg = float(ci.get_meta("_vfx_rot_deg"))

	var ofs: Vector2 = Vector2.ZERO
	if ci.has_meta("_vfx_offset"):
		ofs = ci.get_meta("_vfx_offset")

	var pivot := _pivot_for(ci)

	var s := scale
	var rad := deg_to_rad(rot_deg)
	var c := cos(rad)
	var sn := sin(rad)

	# M = R * S, uniform scalar scale
	var a := c * s
	var b := -sn * s
	var c2 := sn * s
	var d := c * s

	# x' = R * S * (x - pivot) + pivot + ofs
	#    = M * x + (-M * pivot + pivot + ofs)
	var mp := Vector2(
		a * pivot.x + b * pivot.y,
		c2 * pivot.x + d * pivot.y
	)
	var T := pivot + ofs - mp

	sm.set_shader_parameter("u_trs0", Vector4(a, b, c2, d))
	sm.set_shader_parameter("u_trs1", T)

	# Color and glow are staged on metas by _set_color/_set_glow and pushed
	# here so a node gets one batch of shader writes per frame. Only write a
	# parameter if it was actually staged, so nodes that never received a
	# color/glow this frame keep whatever they had.
	if ci.has_meta("_vfx_color"):
		sm.set_shader_parameter("override_color", ci.get_meta("_vfx_color"))
	if ci.has_meta("_vfx_glow"):
		sm.set_shader_parameter("u_glow", float(ci.get_meta("_vfx_glow")))

	ci.queue_redraw()


# End-of-frame flush: commit every CanvasItem touched this frame exactly once,
# then clear the dirty set. Safe to call multiple times per frame (the set is
# emptied each time). Stale/freed nodes are skipped by _commit_transform's
# is_instance_valid guard.
func _flush_dirty_cis() -> void:
	if _dirty_cis.is_empty():
		return
	for ci in _dirty_cis.keys():
		if ci != null and is_instance_valid(ci):
			_commit_transform(ci as CanvasItem)
	_dirty_cis.clear()


func _apply_rush_graphic_scale_deferred(ci: CanvasItem, vfx_scale: float) -> void:
	if ci == null or not is_instance_valid(ci):
		return
	ci.set_meta("_vfx_scale", vfx_scale)
	_commit_transform(ci)


# ─────────────────────────────────────────────
# Spotlight overlay helpers
# ─────────────────────────────────────────────

func _get_spot_shader() -> Shader:
	if _spot_shader != null:
		return _spot_shader

	var res := load(FULLSCREEN_SPOT_SHADER_PATH)
	if res is Shader:
		_spot_shader = res
	else:
		push_warning("%s: Failed to load fullscreen spotlight shader at %s" % [LOG_NAME, FULLSCREEN_SPOT_SHADER_PATH])
		_spot_shader = Shader.new()
	return _spot_shader


func _ensure_spot_overlay(any_drawer: Node) -> void:
	if any_drawer == null or not any_drawer.is_inside_tree():
		return

	# Already have a valid overlay?
	if _spot_overlay != null and _spot_overlay.is_inside_tree():
		return

	# Find GameLayer starting from this drawer
	var cur: Node = any_drawer
	var game_layer: Node = null
	while cur != null:
		if String(cur.name) == "GameLayer":
			game_layer = cur
			break
		cur = cur.get_parent()

	if game_layer == null:
		return

	# Find a Control ancestor to attach the overlay to.
	var attach_ctrl: Control = null
	cur = game_layer.get_parent()
	while cur != null:
		if cur is Control:
			attach_ctrl = cur as Control
			break
		cur = cur.get_parent()

	if attach_ctrl == null:
		return

	# Reuse existing overlay if present on that Control
	var existing: Node = attach_ctrl.get_node_or_null("PH_SpotOverlay")
	if existing != null and existing is ColorRect:
		_spot_overlay = existing
	else:
		# Create a new full-screen ColorRect overlay
		var cr: ColorRect = ColorRect.new()
		cr.name = "PH_SpotOverlay"
		cr.mouse_filter = Control.MOUSE_FILTER_IGNORE

		# Full-screen anchors
		cr.anchor_left   = 0.0
		cr.anchor_top    = 0.0
		cr.anchor_right  = 1.0
		cr.anchor_bottom = 1.0
		cr.offset_left   = 0.0
		cr.offset_top    = 0.0
		cr.offset_right  = 0.0
		cr.offset_bottom = 0.0

		var sm: ShaderMaterial = ShaderMaterial.new()
		sm.shader = _get_spot_shader()
		cr.material = sm

		attach_ctrl.add_child(cr)
		attach_ctrl.move_child(cr, attach_ctrl.get_child_count() - 1) # draw on top

		_spot_overlay = cr

	# ── NEW: ensure a runtime ticker Timer exists on the same Control ──
	_ensure_runtime_ticker(any_drawer)


func _ensure_runtime_ticker(any_drawer: Node) -> void:
	# This used to live at the bottom of _ensure_spot_overlay, below its
	# "already have a valid overlay?" early return - so if the overlay existed
	# but the Timer did not, nothing ever created it and _on_runtime_tick never
	# fired. Mirai lines then had no way to expire during note-quiet stretches
	# and hung on screen until the next phrase woke _process_note back up.
	if any_drawer == null or not any_drawer.is_inside_tree():
		return

	var cur: Node = any_drawer
	var game_layer: Node = null
	while cur != null:
		if String(cur.name) == "GameLayer":
			game_layer = cur
			break
		cur = cur.get_parent()

	if game_layer == null:
		return

	var attach: Node = null
	cur = game_layer.get_parent()
	while cur != null:
		if cur is Control:
			attach = cur
			break
		cur = cur.get_parent()
	if attach == null:
		attach = game_layer

	var ticker = attach.get_node_or_null("PH_VFX_RuntimeTicker")
	if ticker == null:
		var t := Timer.new()
		t.name = "PH_VFX_RuntimeTicker"
		t.one_shot = false
		t.wait_time = 0.03  # ~33 FPS is enough for VFX
		attach.add_child(t)
		t.timeout.connect(Callable(self, "_on_runtime_tick"))
		t.start()
		if MIRAI_LINE_DEBUG:
			print("[MiraiLine] runtime ticker created under ", attach.name)
	elif ticker is Timer and (ticker as Timer).is_stopped():
		(ticker as Timer).start()
		if MIRAI_LINE_DEBUG:
			print("[MiraiLine] runtime ticker restarted")


func _on_runtime_tick() -> void:
	# NOTE: this callback is the spotlight overlay's only driver during
	# note-quiet stretches. It used to be gated by
	# DRIFT_DISABLE_PER_FRAME_TICK, but that flag's purpose was to
	# suppress heavy per-frame work in _process (which doesn't even fire
	# on this modifier — HBModifier extends Resource, not Node). This
	# callback is cheap: it samples SPOT rows by time and updates the
	# overlay. Leave it running.
	if _rt_last_chart_ms < 0.0 or _rt_last_wall_ms < 0:
		return

	var wall_now: int = Time.get_ticks_msec()
	var dt_ms: int = wall_now - _rt_last_wall_ms
	if dt_ms < 0:
		dt_ms = 0

	var t_est: int = int(_rt_last_chart_ms + float(dt_ms))

	# Mirai lines first, and NOT gated on the spotlight overlay — a chart with
	# links but no SPOT rows still needs its lines to expire on time. Passing
	# t_est is what lets them hide during a gap instead of hanging on screen
	# until the next phrase wakes _process_note back up.
	_update_mirai_lines_runtime(t_est)

	# If we never got a chart time, or overlay is gone, do nothing
	if _spot_overlay == null or not _spot_overlay.is_inside_tree():
		return

	# We don't have any current drawers here, but _update_spot_overlay only
	# needs time to decide whether SPOT is active; it already handles an
	# empty drawer list.
	var empty_drawers: Array = []
	_update_spot_overlay(empty_drawers, t_est)


func _note_drawer_to_screen_uv(d: Node, prefer_head: bool = false) -> Vector2:
	if d == null or not d.is_inside_tree():
		return Vector2(0.5, 0.5)

	var ci: CanvasItem = null

	# prefer_head=false → aim at target first
	# prefer_head=true  → aim at Head/Note first
	if prefer_head:
		if d.has_node("Note"):
			ci = d.get_node("Note") as CanvasItem
		elif d.has_node("NoteTarget/Sprite2D"):
			ci = d.get_node("NoteTarget/Sprite2D") as CanvasItem
		elif d.has_node("NoteTarget"):
			ci = d.get_node("NoteTarget") as CanvasItem
	else:
		if d.has_node("NoteTarget/Sprite2D"):
			ci = d.get_node("NoteTarget/Sprite2D") as CanvasItem
		elif d.has_node("NoteTarget"):
			ci = d.get_node("NoteTarget") as CanvasItem
		elif d.has_node("Note"):
			ci = d.get_node("Note") as CanvasItem

	if ci == null and d is CanvasItem:
		ci = d as CanvasItem

	if ci == null:
		return Vector2(0.5, 0.5)

	var vp: Viewport = ci.get_viewport()
	if vp == null:
		return Vector2(0.5, 0.5)

	var rect: Rect2 = vp.get_visible_rect()
	if rect.size.x == 0.0 or rect.size.y == 0.0:
		return Vector2(0.5, 0.5)

	var canvas_pos: Vector2 = ci.get_global_transform_with_canvas().origin
	var canvas_xform: Transform2D = vp.get_canvas_transform()
	var screen_pos: Vector2 = canvas_xform * canvas_pos

	var uv_x: float = (screen_pos.x - rect.position.x) / rect.size.x
	var uv_y: float = (screen_pos.y - rect.position.y) / rect.size.y

	return Vector2(
		clampf(uv_x, 0.0, 1.0),
		clampf(uv_y, 0.0, 1.0)
	)


func _update_spotlight_for_drawer(d: Node, sm: ShaderMaterial) -> void:
	if d == null or sm == null:
		return

	# Spot 1 (main) → target / judgment ring
	var target_uv: Vector2 = _note_drawer_to_screen_uv(d, false)

	# Spot 2 (secondary) → icon / head sprite
	var icon_uv: Vector2 = _note_drawer_to_screen_uv(d, true)

	sm.set_shader_parameter("u_spot1_center", target_uv)

	sm.set_shader_parameter("u_spot2_enable", true)
	sm.set_shader_parameter("u_spot2_center", icon_uv)


func _update_spot_overlay(drawers: Array, t_ms: int) -> void:
	# No overlay or no bank → nothing to do
	if _spot_overlay == null or not _spot_overlay.is_inside_tree():
		return
	if anim_bank == null:
		return

	# If there are no SPOT rows at all, hard-disable the overlay
	if anim_bank.buckets_spot.is_empty():
		var sm0 := _spot_overlay.material as ShaderMaterial
		if sm0 != null:
			sm0.set_shader_parameter("u_tint", Color(0, 0, 0, 0.0))
			sm0.set_shader_parameter("u_spot_count", 0)
		_spot_overlay.visible = false
		return

	var sm := _spot_overlay.material as ShaderMaterial
	if sm == null:
		return

	# Keep circles round in screen space
	var vp: Viewport = _spot_overlay.get_viewport()
	if vp != null:
		var rect: Rect2 = vp.get_visible_rect()
		if rect.size.y != 0.0:
			var ratio: float = rect.size.x / rect.size.y
			sm.set_shader_parameter("u_screen_ratio", Vector2(ratio, 1.0))

	# ----------------------------------------------------------------
	# 0) Accumulate the live drawer for each key into a PERSISTENT map.
	#    PH calls this once per note, so each call only carries one drawer;
	#    wiping per call (the old behavior) meant a chord could never have
	#    more than one anchored note. We keep the most-recent drawer per key
	#    and validate it at read time, so stale entries can't mislead us.
	# ----------------------------------------------------------------
	for d_live in drawers:
		if d_live == null or not is_instance_valid(d_live) or not (d_live is Node):
			continue
		if not (d_live as Node).is_inside_tree():
			continue
		var lk := _get_effective_key_for_drawer(d_live)
		if lk == "":
			continue
		_spot_anchor_by_key[lk] = d_live

	# Bound the map: drop dead/invalid anchors a few times a second.
	var _fnow := Engine.get_process_frames()
	if _fnow - _spot_anchor_prune_frame >= 20:
		_spot_anchor_prune_frame = _fnow
		var _dead: Array = []
		for k in _spot_anchor_by_key.keys():
			var dd = _spot_anchor_by_key[k]
			if dd == null or not is_instance_valid(dd) or not (dd is Node) or not (dd as Node).is_inside_tree():
				_dead.append(k)
		for k in _dead:
			_spot_anchor_by_key.erase(k)

	# ----------------------------------------------------------------
	# 1) Collect ALL active spots, keep the top NOTE_MAX by priority
	# ----------------------------------------------------------------
	var candidates: Array = []  # each entry: { key, prio, start, spot }

	for key_v in anim_bank.buckets_spot.keys():
		var key := String(key_v)

		var times_for_key: PackedInt32Array = anim_bank.times_spot.get(key, PackedInt32Array())
		if times_for_key.is_empty():
			continue

		var first_t: int = times_for_key[0]
		var last_t: int = times_for_key[times_for_key.size() - 1]
		if t_ms < first_t or t_ms > last_t:
			continue

		var pair := anim_bank._pair_around_time(anim_bank.times_spot, anim_bank.buckets_spot, key, t_ms)
		var prev_r: Dictionary = pair[0]
		var next_r: Dictionary = pair[1]
		if prev_r.is_empty():
			continue

		var spot := anim_bank._sample_spot_for_key(key, t_ms)
		if not bool(spot.get("enable", false)):
			continue

		var prio0 := int(prev_r.get("spot_priority", prev_r.get("priority", 0)))
		var prio1 := prio0
		if not next_r.is_empty():
			prio1 = int(next_r.get("spot_priority", next_r.get("priority", prio0)))
		var prio := (prio0 if prio0 > prio1 else prio1)

		var start_time := int(prev_r.get("time", t_ms))

		candidates.append({
			"key": key,
			"prio": prio,
			"start": start_time,
			"spot": spot
		})

	# No active SPOT at this time → disable overlay immediately
	if candidates.is_empty():
		sm.set_shader_parameter("u_tint", Color(0, 0, 0, 0.0))
		sm.set_shader_parameter("u_spot_count", 0)
		_spot_overlay.visible = false
		return

	# Highest priority first; newer start wins ties (same rule as before)
	candidates.sort_custom(func(a, b):
		if int(a["prio"]) != int(b["prio"]):
			return int(a["prio"]) > int(b["prio"])
		return int(a["start"]) > int(b["start"])
	)

	# ----------------------------------------------------------------
	# 2) Build the hole list: one target+icon PAIR per lit note
	# ----------------------------------------------------------------
	var centers := PackedVector2Array()
	var radii := PackedFloat32Array()
	var softs := PackedFloat32Array()
	var veils := PackedFloat32Array()  # per-hole darkness LEFT behind (0 = fully clear)
	var hole_count := 0
	var notes_lit := 0

	for cand in candidates:
		if notes_lit >= NOTE_MAX:
			break
		if hole_count >= SPOT_MAX:
			break

		var c_key: String = String(cand["key"])
		var c_spot: Dictionary = cand["spot"]

		# Find a live drawer to anchor this note (runtime equivalent of the
		# editor's _rev_map lookup). No live drawer → fall back to the
		# authored center for the target hole and skip the icon hole.
		# Resolve this note's anchor from the persistent map. Validate that the
		# stored drawer is still alive AND still represents this key (PH pools
		# drawers, so a stale ref could now belong to a different note).
		var anchor: Node = null
		var cand_d = _spot_anchor_by_key.get(c_key, null)
		if cand_d != null and is_instance_valid(cand_d) and (cand_d is Node) \
				and (cand_d as Node).is_inside_tree() \
				and _get_effective_key_for_drawer(cand_d) == c_key:
			anchor = cand_d as Node

		var base_radius: float = float(c_spot.get("radius", 0.12))
		var soft: float = float(c_spot.get("soft", 0.20))
		var radius2: float = base_radius * 0.7
		var soft2: float = soft * 0.7

		# Hole A — target / judgment ring (always drawn for a lit note).
		# Leaves a thin veil so the icon can read as a brighter core inside it.
		var target_uv: Vector2 = c_spot.get("center", Vector2(0.5, 0.5))
		if anchor != null:
			target_uv = _note_drawer_to_screen_uv(anchor, false)
		centers.append(target_uv)
		radii.append(base_radius)
		softs.append(soft)
		veils.append(SPOT_TARGET_VEIL)
		hole_count += 1

		# Hole B — icon / head, only with a live anchor and a free slot.
		# During hold_end (past impact) the icon has reached the target,
		# so lock it onto the target center.
		if anchor != null and hole_count < SPOT_MAX:
			var icon_uv := _note_drawer_to_screen_uv(anchor, true)
			var key_parts := c_key.split("@")
			if key_parts.size() >= 3 and t_ms > int(key_parts[2]):
				icon_uv = target_uv
			centers.append(icon_uv)
			radii.append(radius2)
			softs.append(soft2)
			veils.append(0.0)  # icon fully clears its area → brightest point
			hole_count += 1

		notes_lit += 1

	# Pad to SPOT_MAX so the array lengths always match the shader's fixed size
	while centers.size() < SPOT_MAX:
		centers.append(Vector2(0.5, 0.5))
		radii.append(0.0)
		softs.append(0.0)
		veils.append(0.0)

	# Global dim from the highest-priority active note
	var top_dim: float = float(candidates[0]["spot"].get("dim", 0.15))
	var alpha: float = clamp(1.0 - top_dim, 0.0, 1.0)

	sm.set_shader_parameter("u_tint", Color(0.0, 0.0, 0.0, alpha))
	sm.set_shader_parameter("u_spot_count", hole_count)
	sm.set_shader_parameter("u_spot_center", centers)
	sm.set_shader_parameter("u_spot_radius", radii)
	sm.set_shader_parameter("u_spot_soft", softs)
	sm.set_shader_parameter("u_spot_veil", veils)

	_spot_overlay.visible = true



# ─────────────────────────────────────────────
# Mirai link runtime helpers (JSON-driven)
# ─────────────────────────────────────────────

func _ensure_mirai_rows_loaded() -> void:
	if _mirai_rows_loaded:
		return
	_mirai_rows_loaded = true
	_mirai_links.clear()
	_mirai_line_root = null

	if _current_vfx_path == "" or not FileAccess.file_exists(_current_vfx_path):
		return

	var f := FileAccess.open(_current_vfx_path, FileAccess.READ)
	if f == null:
		return
	var parsed := JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) != TYPE_ARRAY:
		return

	var _seen_pairs := {}

	for e_v in (parsed as Array):
		if typeof(e_v) != TYPE_DICTIONARY:
			continue
		var e: Dictionary = e_v
		if String(e.get("layer", "")) != "$MIRAI_LINK":
			continue

		var head_key := String(e.get("head_key", ""))
		var tail_key := String(e.get("tail_key", ""))
		if head_key == "" or tail_key == "":
			continue

		# Older files can hold several rows for the same pair (the writer used to
		# preserve every run). Each one would build its own Line2D on identical
		# coordinates, stacking opacity and width. Keep the first, skip the rest.
		var pair_id := head_key + "|" + tail_key
		if _seen_pairs.has(pair_id):
			continue
		_seen_pairs[pair_id] = true

		var head_time := int(e.get("head_time", 0))
		var tail_time := int(e.get("tail_time", 0))

		# Editor-written fallback positions. Used only until a real drawer shows
		# up for that endpoint, at which point the drawer's screen position wins.
		var hj := Vector2.ZERO
		var tj := Vector2.ZERO
		var has_hj := false
		var has_tj := false
		var hp_v = e.get("head_pos", null)
		if hp_v is Array and (hp_v as Array).size() >= 2:
			hj = Vector2(float(hp_v[0]), float(hp_v[1]))
			has_hj = true
		var tp_v = e.get("tail_pos", null)
		if tp_v is Array and (tp_v as Array).size() >= 2:
			tj = Vector2(float(tp_v[0]), float(tp_v[1]))
			has_tj = true

		_mirai_links.append({
			"head_key": head_key,
			"tail_key": tail_key,
			"head_time": head_time,
			"tail_time": tail_time,
			"head_drawer": null,
			"tail_drawer": null,
			"head_note": null,
			"tail_note": null,
			# Anchors are stationary judgement rings, so once we have seen a
			# drawer we can keep using its position after that drawer dies. The
			# head note is always gone by the time the ring crosses the segment.
			"head_pos": hj,
			"tail_pos": tj,
			"has_head_pos": has_hj,
			"has_tail_pos": has_tj,
			# Raw JSON positions, kept untouched. head_pos/tail_pos get
			# overwritten with the exact global position once a drawer resolves,
			# so we stash the originals here. The head->tail vector between these
			# two is reliable even when a group's absolute JSON was captured in a
			# different frame - the frame offset is identical on both ends and
			# cancels - which is what lets us place a not-yet-seen endpoint
			# relative to a resolved one without the old single-offset guess.
			"head_json": hj,
			"tail_json": tj,
			"has_head_json": has_hj,
			"has_tail_json": has_tj,
			# Tracks whether a position came from a live drawer (exact) or from
			# the JSON (editor space). Logged once per endpoint so a coordinate
			# space mismatch shows up immediately instead of silently misplacing.
			"head_exact": false,
			"tail_exact": false,
			"line": null,
		})



func _ensure_mirai_line_root(any_drawer: Node) -> void:
	if _mirai_line_root != null and _mirai_line_root.is_inside_tree():
		return
	if any_drawer == null or not any_drawer.is_inside_tree():
		return

	# Climb to GameLayer
	var cur: Node = any_drawer
	var game_layer: Node = null
	while cur != null:
		if String(cur.name) == "GameLayer":
			game_layer = cur
			break
		cur = cur.get_parent()

	if game_layer == null:
		return

	var parent: Node = game_layer
	var existing := parent.get_node_or_null(MIRAI_LINE_NODE_NAME)
	if existing is Node2D:
		_mirai_line_root = existing
		return

	var container := Node2D.new()
	container.name = MIRAI_LINE_NODE_NAME
	parent.add_child(container)

	# Try to position and z-order it just behind LAYER_Notes
	var notes_layer := parent.get_node_or_null("LAYER_Notes")

	if notes_layer != null:
		# Put container right before LAYER_Notes in the tree
		parent.move_child(container, notes_layer.get_index())

		# And make sure its z_index is just below LAYER_Notes so it draws behind
		if notes_layer is Node2D:
			var notes2d := notes_layer as Node2D
			container.z_as_relative = notes2d.z_as_relative
			container.z_index = notes2d.z_index - 1
	else:
		# Fallback: put it at the very front (we'll still control z_index if needed)
		parent.move_child(container, 0)

	_mirai_line_root = container




func _update_mirai_link_drawer_refs(drawers: Array) -> void:
	if _mirai_links.is_empty():
		return

	var any_drawer: Node = null
	if not drawers.is_empty():
		any_drawer = drawers[0] as Node

	if _mirai_line_root == null or not _mirai_line_root.is_inside_tree():
		_ensure_mirai_line_root(any_drawer)
	if _mirai_line_root == null or not _mirai_line_root.is_inside_tree():
		return

	for d_v in drawers:
		var d: Node = d_v
		if d == null or not d.is_inside_tree() or not d.has_method("get"):
			continue

		var nd = d.get("note_data")
		if nd == null:
			continue

		# Use raw key so Mirai links don't depend on VFX anim-bank rows.
		# PERF: cached (was recomputed for every drawer on every call).
		var raw_key := _raw_key_cached(d)
		if raw_key == "":
			continue

		# Ensure parts cached for later head lookup
		if not _drawer_parts.has(d):
			var parts := _parts_for_drawer(d)
			_init_part_state(parts)
			_drawer_parts[d] = parts

		for i in range(_mirai_links.size()):
			var link: Dictionary = _mirai_links[i]

			# Bind head
			if link["head_drawer"] == null and link["head_key"] == raw_key:
				link["head_drawer"] = d
				link["head_note"] = nd

			# Bind tail
			if link["tail_drawer"] == null and link["tail_key"] == raw_key:
				link["tail_drawer"] = d
				link["tail_note"] = nd

			_mirai_links[i] = link


func _refresh_mirai_anchor(link: Dictionary, which: String) -> void:
	# Caches this endpoint's anchor position while its drawer is alive, and
	# releases the drawer ref once it is not. The cached position survives, which
	# is the whole point: the head note is already dead by the time the ring
	# crosses the segment, but its judgement ring never moved.
	var d_key := which + "_drawer"
	var n_key := which + "_note"

	var d = link[d_key]
	if d == null:
		return

	var node := d as Node
	if node == null or not is_instance_valid(node) or not node.is_inside_tree() \
			or not node.has_method("get") or node.get("note_data") != link[n_key]:
		# Dead, or the drawer got recycled onto a different note. Drop the ref so
		# it can rebind later (replay, seek), but keep whatever we cached.
		link[d_key] = null
		link[n_key] = null
		return

	var parts: Dictionary = _drawer_parts.get(node, {})
	if parts.is_empty():
		parts = _parts_for_drawer(node)
		_init_part_state(parts)
		_drawer_parts[node] = parts

	var anchor: CanvasItem = parts.get("target", null)
	if anchor == null:
		anchor = parts.get("head", null)
	if anchor == null or not is_instance_valid(anchor) or not anchor.is_inside_tree():
		return

	var new_pos: Vector2 = anchor.get_global_transform_with_canvas().origin

	# This endpoint just resolved to a real drawer for the first time, so its
	# previous stored value is the JSON (data-space) fallback. The difference is
	# the constant data→global offset - learn it here so drawer-less endpoints
	# elsewhere can be placed in the same space instead of ~400px adrift.
	if not bool(link[which + "_exact"]) and bool(link["has_" + which + "_pos"]):
		var old_pos: Vector2 = link[which + "_pos"]
		var space_delta := new_pos - old_pos
		if space_delta.length() > 0.5:
			if MIRAI_LINE_DEBUG and not _mirai_space_calibrated:
				print("[MiraiLine] CALIBRATED  offset=", space_delta, "  from ", which)
			_mirai_space_offset = space_delta
			_mirai_space_calibrated = true
		if MIRAI_LINE_DEBUG and old_pos.distance_to(new_pos) > 1.0:
			print("[MiraiLine] POS MISMATCH ", which, "  json=", old_pos,
				"  drawer=", new_pos, "  delta=", space_delta,
				"  ", link["head_key"], " -> ", link["tail_key"])

	link[which + "_pos"] = new_pos
	link["has_" + which + "_pos"] = true
	link[which + "_exact"] = true


func _update_mirai_lines_runtime(t_override: int = -1) -> void:
	if _mirai_links.is_empty():
		return
	if _mirai_line_root == null or not _mirai_line_root.is_inside_tree():
		return

	# _mirai_last_t_ms only advances inside _process_note, which stops firing
	# during note-quiet stretches. Callers that can estimate chart time between
	# notes pass it in, otherwise lines cannot turn off until the next phrase
	# spawns and wakes the clock back up.
	var now := t_override if t_override >= 0 else _mirai_last_t_ms

	for i in range(_mirai_links.size()):
		var link: Dictionary = _mirai_links[i]

		# Keep cached anchor positions fresh for as long as we can see them.
		_refresh_mirai_anchor(link, "head")
		_refresh_mirai_anchor(link, "tail")

		var line: Line2D = link["line"]

		# Lifetime is the segment's own time span, NOT "both drawers alive".
		# The relay gives each note a time_out equal to its gap from the previous
		# note, so the two endpoints' drawers are never on screen together - the
		# old both-alive test could never pass and no line ever drew.
		var head_time: int = link["head_time"]
		var tail_time: int = link["tail_time"]
		var active: bool = now >= (head_time - MIRAI_LINE_LEAD_MS) \
				and now <= (tail_time + MIRAI_LINE_HOLD_MS)
		var ready: bool = link["has_head_pos"] and link["has_tail_pos"]
		# Never draw until a REAL drawer anchors at least one endpoint. If both
		# ends are exact we draw straight away. If only one is exact we can still
		# draw, but only when both JSON positions are known, because the missing
		# end is placed relative to the resolved one via the head->tail vector.
		# If neither end has resolved yet we stay hidden rather than guessing
		# from the single global offset - that guess is what flashed the segment
		# ~180-400px off-position for groups captured in a different frame.
		var both_exact: bool = bool(link["head_exact"]) and bool(link["tail_exact"])
		var any_exact: bool = bool(link["head_exact"]) or bool(link["tail_exact"])
		var can_bridge: bool = bool(link["has_head_json"]) and bool(link["has_tail_json"])
		var placeable: bool = both_exact or (any_exact and can_bridge)
		var want_visible: bool = active and ready and placeable

		if MIRAI_LINE_DEBUG and want_visible != bool(link.get("was_visible", false)):
			link["was_visible"] = want_visible
			# late_by tells you the story: if a line turns ON with a large
			# positive late_by, the clock or the anchor bind is lagging, not the
			# window. If it turns OFF late, `now` went stale between notes.
			var late_by: int = (now - head_time) if want_visible else (now - tail_time)
			print("[MiraiLine] ", ("SHOW" if want_visible else "HIDE"),
				"  now=", now, "  window=[", head_time, ",", tail_time, "]",
				"  late_by=", late_by, "ms",
				"  head_pos=", link["has_head_pos"], " tail_pos=", link["has_tail_pos"],
				"  ", link["head_key"], " -> ", link["tail_key"])

		if not want_visible:
			if line != null and is_instance_valid(line):
				line.visible = false
			_mirai_links[i] = link
			continue

		if line == null or not is_instance_valid(line):
			line = Line2D.new()
			line.name = "PH_MiraiLinkLine"
			line.width = 6.0
			line.default_color = Color(1.0, 1.0, 1.0, 0.85)
			line.begin_cap_mode = Line2D.LINE_CAP_ROUND
			line.end_cap_mode = Line2D.LINE_CAP_ROUND
			line.antialiased = true
			_mirai_line_root.add_child(line)
			_mirai_line_root.move_child(line, 0)
			link["line"] = line

		# A resolved (exact) endpoint carries its true on-screen position in
		# head_pos/tail_pos. A not-yet-seen endpoint is placed RELATIVE to the
		# resolved one using the head->tail vector from the JSON. That relative
		# vector holds even when the group's absolute JSON was captured in a
		# different frame, because the frame offset sits on both ends and cancels
		# - so the segment lands correctly the moment ONE note appears, with no
		# snap when the second one arrives. Replaces the old global-offset guess.
		var head_pt: Vector2 = link["head_pos"]
		var tail_pt: Vector2 = link["tail_pos"]
		var hj2: Vector2 = link["head_json"]
		var tj2: Vector2 = link["tail_json"]
		if bool(link["head_exact"]) and not bool(link["tail_exact"]):
			tail_pt = head_pt + (tj2 - hj2)
		elif bool(link["tail_exact"]) and not bool(link["head_exact"]):
			head_pt = tail_pt + (hj2 - tj2)
		# if both are exact, both are already true global positions - use as-is

		var inv_tf: Transform2D = line.get_global_transform_with_canvas().affine_inverse()
		line.points = PackedVector2Array([
			inv_tf * head_pt,
			inv_tf * tail_pt
		])
		line.visible = true

		_mirai_links[i] = link




# ─────────────────────────────────────────────
# Drawer → key (matching MegaInjector)
# ─────────────────────────────────────────────

func _safe_get(obj: Object, prop: String, fallback: Variant = null) -> Variant:
	if obj == null:
		return fallback

	# PERF: was a linear scan of get_property_list(), which builds the object's
	# entire property list as an Array of Dictionaries on every call. On a Node
	# that is a lot of allocation, and _key_for_drawer hit this 6 times per drawer.
	if prop in obj:
		return obj.get(prop)

	if obj.has_method("has_meta") and obj.has_meta(prop):
		return obj.get_meta(prop)

	if obj.has_method("get"):
		var v = obj.get(prop)
		if v != null:
			return v

	return fallback


func _is_layer2_from_obj(obj: Object) -> bool:
	if obj == null:
		return false

	var lidx = _safe_get(obj, "layer_index", null)
	if lidx != null and int(lidx) == 1:
		return true

	var has_flag = _safe_get(obj, "second_layer", null)
	if has_flag != null and bool(has_flag):
		return true

	var layer_meta = _safe_get(obj, "layer", null)
	if layer_meta != null and String(layer_meta).ends_with("2"):
		return true

	return false


func _is_slide_chain_piece(d: Node) -> bool:
	if d == null or not d.has_method("get"):
		return false

	var nd = d.get("note_data")
	if nd == null:
		return false

	var obj := nd as Object
	if obj != null and obj.has_method("is_slide_hold_piece"):
		return obj.is_slide_hold_piece()

	return false


func _is_slide_note(d: Node) -> bool:
	if d == null or not d.has_method("get"):
		return false

	var nd = d.get("note_data")
	if nd == null:
		return false

	var obj := nd as Object
	if obj == null or not obj.has_method("get"):
		return false

	var nt_v = obj.get("note_type")
	if nt_v == null:
		return false

	var nti := int(nt_v)
	# 4,5 = slide heads; 6,7 = slide chain/tail pieces
	return nti == 4 or nti == 5 or nti == 6 or nti == 7


func _key_for_drawer(d: Node) -> String:
	if d == null or not d.has_method("get"):
		return ""

	var nd = d.get("note_data")
	if nd == null:
		return ""
	if not (nd as Object).has_method("get"):
		return ""

	var nt_v = (nd as Object).get("note_type")
	var time_v = (nd as Object).get("time")
	if nt_v == null or time_v == null:
		return ""

	var nti := int(nt_v)
	var head_t := int(time_v)

	var lname := "UNKNOWN"
	match nti:
		0: lname = "UP"
		1: lname = "LEFT"
		2: lname = "DOWN"
		3: lname = "RIGHT"
		4, 6: lname = "SLIDE_LEFT"
		5, 7: lname = "SLIDE_RIGHT"
		8: lname = "HEART"

	var is_l2 := _is_layer2_from_obj(nd) or _is_layer2_from_obj(d)
	var layer_tag := "layer_%s%s" % [lname, ("2" if is_l2 else "")]

	return "%s@%d@%d" % [layer_tag, nti, head_t]


func _anim_bank_has_any_rows_for_key(key: String) -> bool:
	if anim_bank == null:
		return false
	if anim_bank.buckets_scale.has(key):
		return true
	if anim_bank.buckets_color.has(key):
		return true
	if anim_bank.buckets_rot.has(key):
		return true
	if anim_bank.buckets_offset.has(key):
		return true
	if anim_bank.buckets_spot.has(key):
		return true
	if anim_bank.buckets_glow.has(key):   # NEW
		return true
	return false

func _sample_all_for_key_cached(key: String, t_ms: int) -> Dictionary:
	if anim_bank == null or key == "":
		return {}

	# If time changed, start a new per-frame cache
	if _frame_sample_time_ms != t_ms:
		_frame_sample_time_ms = t_ms
		_frame_sample_cache.clear()

	if _frame_sample_cache.has(key):
		return _frame_sample_cache[key]

	var res := {
		"S": anim_bank._sample_scales_for_key(key, t_ms),
		"C": anim_bank._sample_colors_for_key(key, t_ms),
		"R": anim_bank._sample_rot_for_key(key, t_ms),
		"O": anim_bank._sample_offset_for_key(key, t_ms),
		"G": anim_bank._sample_glow_for_key(key, t_ms),
	}

	_frame_sample_cache[key] = res
	return res


# Raw key cache, validated against the drawer's current note_data. The old
# cache was keyed by drawer node alone, so if PH recycles a drawer onto a new
# note it would keep returning the previous note's key.
func _raw_key_cached(d: Node) -> String:
	if d == null or not d.has_method("get"):
		return ""
	var nd = d.get("note_data")
	if nd == null:
		return ""
	var cached = _drawer_key.get(d, null)
	if cached is Array and is_same(cached[0], nd):
		return String(cached[1])
	var k := _key_for_drawer(d)
	if k != "":
		_drawer_key[d] = [nd, k]
	return k


func _get_effective_key_for_drawer(d: Node) -> String:
	if d == null or not d.has_method("get") or anim_bank == null:
		return ""

	var raw_key := _raw_key_cached(d)
	if raw_key == "":
		return ""

	# Exact match in any bucket → use as-is.
	if _anim_bank_has_any_rows_for_key(raw_key):
		return raw_key

	# Cached remap?
	if _key_remap.has(raw_key):
		return String(_key_remap[raw_key])

	var effective_key := ""

	# Only *chain pieces* borrow from a slide head.
	if _is_slide_chain_piece(d):
		effective_key = _find_nearest_slide_head_key(raw_key)
	else:
		effective_key = ""  # taps, hearts, and slide heads don't borrow

	_key_remap[raw_key] = effective_key
	return effective_key


func _find_nearest_slide_head_key(chain_raw_key: String) -> String:
	if anim_bank == null:
		return ""

	var parts := chain_raw_key.split("@")
	if parts.size() != 3:
		return ""

	var layer_tag := String(parts[0])
	var chain_time := int(parts[2])

	var candidate_dict: Dictionary = {}

	for k in anim_bank.buckets_scale.keys():
		candidate_dict[k] = true
	for k in anim_bank.buckets_color.keys():
		candidate_dict[k] = true
	for k in anim_bank.buckets_rot.keys():
		candidate_dict[k] = true
	for k in anim_bank.buckets_offset.keys():
		candidate_dict[k] = true
	for k in anim_bank.buckets_spot.keys():
		candidate_dict[k] = true
	for k in anim_bank.buckets_glow.keys():   # NEW
		candidate_dict[k] = true

	if candidate_dict.is_empty():
		return ""

	var best_key: String = ""
	var best_dt: int = 2147483647

	for key_v in candidate_dict.keys():
		var ks := String(key_v)
		var kp := ks.split("@")
		if kp.size() != 3:
			continue

		# Same lane (layer_UP, layer_SLIDE_RIGHT2, etc.)
		if String(kp[0]) != layer_tag:
			continue

		var ntk := int(kp[1])
		# Only slide *heads* (4,5) are valid donors
		if ntk != 4 and ntk != 5:
			continue

		var head_time := int(kp[2])
		var dt := abs(head_time - chain_time)

		# Don't borrow from heads that are too far away in time
		if dt > SLIDE_CHAIN_MAX_HEAD_DT_MS:
			continue

		if dt < best_dt:
			best_dt = dt
			best_key = ks

	return best_key



# ─────────────────────────────────────────────
# Playfield slides: load + eval
# ─────────────────────────────────────────────

func _ensure_playfield_rows_loaded() -> void:
	if _pf_rows_loaded:
		return
	_pf_rows_loaded = true

	_pf_rows.clear()
	_pf_chain.clear()
	_pf_rot_rows.clear()
	_pf_rot_chain.clear()
	_pf_scale_rows.clear()

	if _current_vfx_path == "" or not FileAccess.file_exists(_current_vfx_path):
		return

	var f := FileAccess.open(_current_vfx_path, FileAccess.READ)
	if f == null:
		return
	var parsed := JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) != TYPE_ARRAY:
		return

	for e_v in (parsed as Array):
		if typeof(e_v) != TYPE_DICTIONARY:
			continue
		var e: Dictionary = e_v
		var layer_name := String(e.get("layer", ""))

		# ---- Slides ----
		if layer_name == PF_ENTRY_TAG:
			var t0 := float(e.get("pf_slide_start_time", 0.0))
			var t1 := float(e.get("pf_slide_end_time", 0.0))
			if t1 <= t0:
				continue

			var startpoint = null  # null means "chain from previous"
			var sp_val = e.get("pf_slide_startpoint", null)
			if typeof(sp_val) == TYPE_ARRAY:
				var sarr: Array = sp_val
				if sarr.size() >= 2:
					startpoint = Vector2(float(sarr[0]), float(sarr[1]))

			var ep_val = e.get("pf_slide_endpoint", null)
			var endpoint := Vector2.ZERO
			if typeof(ep_val) == TYPE_ARRAY:
				var arr: Array = ep_val
				if arr.size() >= 2:
					endpoint = Vector2(float(arr[0]), float(arr[1]))

			var ease := String(e.get("pf_slide_ease", "linear"))
			var apply_userui := bool(e.get("pf_slide_apply_userui", false))
			var userui_only := bool(e.get("pf_slide_userui_only", false))
			# Safety: userui_only implies apply_to_userui (in case JSON is hand-edited)
			if userui_only:
				apply_userui = true

			_pf_rows.append({
				"t0": t0,
				"t1": t1,
				"startpoint": startpoint,
				"endpoint": endpoint,
				"ease": ease,
				"apply_to_userui": apply_userui,
				"userui_only": userui_only,
			})

		elif layer_name == PF_ROTATE_TAG:
			var rt0 := float(e.get("pf_rot_start_time", 0.0))
			var rt1 := float(e.get("pf_rot_end_time", 0.0))
			if rt1 <= rt0:
				continue

			var a0 := float(e.get("pf_rot_angle_start_deg", 0.0))
			var a1 := float(e.get("pf_rot_angle_end_deg", 0.0))
			var rease := String(e.get("pf_rot_ease", "linear"))

			# This is stored as GameLayer-local (same as the editor tool)
			var pv_val = e.get("pf_rot_pivot_local", null)
			var pivot_gl := Vector2.ZERO
			if typeof(pv_val) == TYPE_ARRAY:
				var parr: Array = pv_val
				if parr.size() >= 2:
					pivot_gl = Vector2(float(parr[0]), float(parr[1]))

			var rot_apply_userui := bool(e.get("pf_rot_apply_userui", false))
			var rot_userui_only := bool(e.get("pf_rot_userui_only", false))
			if rot_userui_only:
				rot_apply_userui = true

			_pf_rot_rows.append({
				"t0": rt0,
				"t1": rt1,
				"a0": a0,
				"a1": a1,
				"ease": rease,
				"pivot_gl": pivot_gl,
				"apply_to_userui": rot_apply_userui,
				"userui_only": rot_userui_only,
			})

		# ---- Scale (uniform wrapper scale multiplier) ----
		elif layer_name == PF_SCALE_TAG:
			var st0 := float(e.get("pf_scale_start_time", 0.0))
			var st1 := float(e.get("pf_scale_end_time", 0.0))
			if st1 <= st0:
				continue

			var s0 := float(e.get("pf_scale_start_mult", 1.0))
			var s1 := float(e.get("pf_scale_end_mult",   1.0))
			var sease := String(e.get("pf_scale_ease", "linear"))
			
			# Parse pivot (default to field center if not specified)
			var pivot_gl := FIELD_PIVOT_GL
			var pv_scale := e.get("pf_scale_pivot_local", null)
			if typeof(pv_scale) == TYPE_ARRAY and (pv_scale as Array).size() >= 2:
				pivot_gl = Vector2(float(pv_scale[0]), float(pv_scale[1]))

			var scale_apply_userui := bool(e.get("pf_scale_apply_userui", false))
			var scale_userui_only := bool(e.get("pf_scale_userui_only", false))
			if scale_userui_only:
				scale_apply_userui = true

			_pf_scale_rows.append({
				"t0": st0,
				"t1": st1,
				"s0": s0,
				"s1": s1,
				"ease": sease,
				"pivot_gl": pivot_gl,
				"apply_to_userui": scale_apply_userui,
				"userui_only": scale_userui_only,
			})

	# ---- seconds vs ms heuristic (slides + rotations + scale) ----
	var max_end := 0.0
	for r in _pf_rows:
		var e_t := float(r["t1"])
		if e_t > max_end:
			max_end = e_t
	for rr in _pf_rot_rows:
		var e_rt := float(rr["t1"])
		if e_rt > max_end:
			max_end = e_rt
	for sr in _pf_scale_rows:  # NEW
		var e_st := float(sr["t1"])
		if e_st > max_end:
			max_end = e_st

	if max_end > 0.0 and max_end <= 600.0:
		for r2 in _pf_rows:
			r2["t0"] = float(r2["t0"]) * 1000.0
			r2["t1"] = float(r2["t1"]) * 1000.0
		for rr2 in _pf_rot_rows:
			rr2["t0"] = float(rr2["t0"]) * 1000.0
			rr2["t1"] = float(rr2["t1"]) * 1000.0
		for sr2 in _pf_scale_rows:     # NEW
			sr2["t0"] = float(sr2["t0"]) * 1000.0
			sr2["t1"] = float(sr2["t1"]) * 1000.0
	
	# Sort all rows by start time
	_pf_rows.sort_custom(func(a, b):
		return float(a["t0"]) < float(b["t0"])
	)
	_pf_rot_rows.sort_custom(func(a, b):
		return float(a["t0"]) < float(b["t0"])
	)
	_pf_scale_rows.sort_custom(func(a, b):
		return float(a["t0"]) < float(b["t0"])
	)

	print("%s: PF rows loaded → slides:%d  rotates:%d  scales:%d  from:%s"
		% [LOG_NAME, _pf_rows.size(), _pf_rot_rows.size(), _pf_scale_rows.size(), _current_vfx_path])

func _build_pf_chain() -> void:
	_pf_chain.clear()
	if _pf_rows.is_empty():
		return
	if _pf_wrapper == null or _pf_game_layer == null:
		return

	# Sort rows by start time
	_pf_rows.sort_custom(func(a, b):
		return float(a["t0"]) < float(b["t0"])
	)

	var parent2d := _pf_wrapper.get_parent() as Node2D
	if parent2d == null:
		parent2d = _pf_wrapper

	var prev_end: Vector2 = _pf_baseline_pos

	for r in _pf_rows:
		# Skip rows that should only affect UserUI — playfield must not move for these.
		if r.get("userui_only", false):
			continue
		var t0 := float(r["t0"])
		var t1 := float(r["t1"])

		# Get endpoint (GameLayer-local coordinates)
		var ep_gl: Vector2 = r["endpoint"]

		# Canonical semantics: every segment chains from the previous segment's
		# end. Authored startpoints are intentionally ignored here so the runtime
		# matches the editor (which has always chained from prev_end). This is
		# the agreed Phase 2 unification — see field_vfx_module chain builders.
		var base_pos: Vector2 = prev_end

		# Convert endpoint to parent space
		var end_pos: Vector2
		if parent2d == _pf_wrapper:
			var ep_global := _pf_game_layer.to_global(ep_gl)
			var ep_wrapper_local := _pf_wrapper.to_local(ep_global)
			end_pos = _pf_baseline_pos + ep_wrapper_local
		else:
			end_pos = parent2d.to_local(_pf_game_layer.to_global(ep_gl))

		_pf_chain.append({
			"t0": t0,
			"t1": t1,
			"base": base_pos,
			"end": end_pos,
			"ease": String(r["ease"]),
		})

		prev_end = end_pos

func _build_pf_rot_chain() -> void:
	_pf_rot_chain.clear()
	if _pf_rot_rows.is_empty():
		return
	if _pf_wrapper == null or not _pf_wrapper.is_inside_tree():
		return
	if _pf_game_layer == null or not _pf_game_layer.is_inside_tree():
		return

	var parent := _pf_wrapper.get_parent()
	var parent_ci := parent as CanvasItem
	var parent_xf: Transform2D = Transform2D.IDENTITY
	if parent_ci != null:
		parent_xf = parent_ci.get_global_transform_with_canvas()

	for r in _pf_rot_rows:
		# Skip rows that should only affect UserUI — playfield must not rotate for these.
		if r.get("userui_only", false):
			continue
		var t0 := float(r["t0"])
		var t1 := float(r["t1"])
		var a0 := float(r["a0"])
		var a1 := float(r["a1"])
		var ease := String(r["ease"])
		var pivot_gl: Vector2 = r.get("pivot_gl", Vector2.ZERO)

		# GameLayer-local → world → wrapper-parent space
		var pivot_world: Vector2 = _pf_game_layer.get_global_transform_with_canvas() * pivot_gl
		var pivot_parent: Vector2 = parent_xf.affine_inverse() * pivot_world

		_pf_rot_chain.append({
			"t0": t0,
			"t1": t1,
			"a0": a0,
			"a1": a1,
			"ease": ease,
			"pivot_parent": pivot_parent,
		})

	_pf_rot_chain.sort_custom(func(a, b):
		return float(a["t0"]) < float(b["t0"])
	)



func _ensure_playfield_wrapper_from_drawer(any_drawer: Node) -> void:
	# No rows => no wrapper
	if _pf_rows.is_empty() and _pf_rot_rows.is_empty() and _pf_scale_rows.is_empty():
		return
	# Already have a wrapper?
	if _pf_wrapper != null and _pf_wrapper.is_inside_tree():
		return
	# Need a live drawer to climb up to GameLayer
	if any_drawer == null or not any_drawer.is_inside_tree():
		return

	# Walk upwards to find GameLayer
	var cur: Node = any_drawer
	var game_layer: Node2D = null
	while cur != null:
		if String(cur.name) == "GameLayer":
			game_layer = cur as Node2D
			break
		cur = cur.get_parent()

	if game_layer == null:
		return

	var parent: Node = game_layer.get_parent()
	if parent == null:
		return

	var existing: Node = parent.get_node_or_null("PH_PlayfieldWrapper_RUNTIME")
	if existing is Node2D and (existing as Node2D).is_ancestor_of(game_layer):
		_pf_wrapper = existing as Node2D
		_pf_game_layer = game_layer
		_pf_baseline_pos = _pf_wrapper.position
	else:
		# Create wrapper and reparent GameLayer into it
		var wrapper := Node2D.new()
		wrapper.name = "PH_PlayfieldWrapper_Runtime"
		parent.add_child(wrapper)
		parent.move_child(wrapper, game_layer.get_index())

		var gp: Vector2 = game_layer.get_global_position()
		parent.remove_child(game_layer)
		wrapper.add_child(game_layer)
		game_layer.set_global_position(gp)

		_pf_wrapper = wrapper
		_pf_game_layer = game_layer
		_pf_baseline_pos = _pf_wrapper.position

	# Wrapper baseline scale (kept for slides, but we won't zoom via wrapper anymore)
	if _pf_wrapper != null:
		var sc: Vector2 = _pf_wrapper.scale
		_pf_baseline_scale = (sc.x if sc.x != 0.0 else 1.0)

	# GameLayer baseline scale (this is what we actually zoom)
	if _pf_game_layer != null:
		var gl_sc: Vector2 = _pf_game_layer.scale
		_pf_baseline_gl_scale = (gl_sc.x if gl_sc.x != 0.0 else 1.0)
		_pf_last_gl_scale = _pf_baseline_gl_scale
		_pf_baseline_game_layer_pos = _pf_game_layer.position  # ADD THIS LINE

	_build_pf_chain()
	_build_pf_rot_chain()




func _update_playfield_slides(t_ms: int, any_drawer: Node) -> void:
	# Nothing to do if there are no slide, rotation, *and* scale rows
	if _pf_rows.is_empty() and _pf_rot_rows.is_empty() and _pf_scale_rows.is_empty():
		return

	# Make sure we have a wrapper. If we already made one, we don't need a drawer.
	if _pf_wrapper == null or not _pf_wrapper.is_inside_tree():
		_ensure_playfield_wrapper_from_drawer(any_drawer)
	if _pf_wrapper == null or not _pf_wrapper.is_inside_tree():
		return

	# Ensure chains built
	if _pf_chain.is_empty() and not _pf_rows.is_empty():
		_build_pf_chain()
	if _pf_rot_chain.is_empty() and not _pf_rot_rows.is_empty():
		_build_pf_rot_chain()

		# Slides: evaluate wrapper base position (no rotation yet)
	var t := float(t_ms)

	# Slides: wrapper base position (no rot yet)
	var pos := _eval_pf_pos(t)

	# Rotation: wrapper rotation around its pivot (same semantics as before)
	var angle_now_deg := 0.0
	if not _pf_rot_chain.is_empty():
		var rot_res := _eval_pf_rot_at(t)
		if rot_res.get("ok", false):
			angle_now_deg = float(rot_res["angle"])
			var seg: Dictionary = rot_res["seg"]
			var pv: Vector2 = seg.get("pivot_parent", Vector2.ZERO)
			pos = pv + (pos - pv).rotated(deg_to_rad(angle_now_deg))

	# Commit slides + rotation to the wrapper
	if _pf_wrapper.position != pos:
		_pf_wrapper.position = pos
	if abs(_pf_wrapper.rotation_degrees - angle_now_deg) > 0.001:
		_pf_wrapper.rotation_degrees = angle_now_deg
		
	# --- Zoom the GameLayer around a fixed GameLayer-local pivot (960,540) ---
	if _pf_game_layer != null and _pf_game_layer.is_inside_tree():
		var sfac := _eval_pf_scale_at(t)
		var target_scale := _pf_baseline_gl_scale * sfac
		var pivot_local := _get_pf_scale_pivot_at(t)
		
		# Reset GameLayer to baseline position and scale
		_pf_game_layer.position = _pf_baseline_game_layer_pos
		_pf_game_layer.scale = Vector2(_pf_baseline_gl_scale, _pf_baseline_gl_scale)
		
		# Get pivot world position at baseline
		var pivot_world_baseline: Vector2 = _pf_game_layer.to_global(pivot_local)
		
		# Apply target scale
		_pf_game_layer.scale = Vector2(target_scale, target_scale)
		
		# Get pivot world position at target scale
		var pivot_world_scaled: Vector2 = _pf_game_layer.to_global(pivot_local)
		
		# Compensate position to keep pivot stationary
		var parent2d := _pf_game_layer.get_parent() as Node2D
		if parent2d != null and parent2d.is_inside_tree():
			var baseline_local: Vector2 = parent2d.to_local(pivot_world_baseline)
			var scaled_local: Vector2 = parent2d.to_local(pivot_world_scaled)
			_pf_game_layer.position += baseline_local - scaled_local
		
		_pf_last_gl_scale = target_scale

	# JudgementLabel update (outside the scale block)
	if _jl_wrapper == null or not _jl_wrapper.is_inside_tree():
		_ensure_judgement_label_wrapper(any_drawer)
	_update_judgement_label(float(t_ms))
	
	# UserUI update (for effects with apply_to_userui flag)
	if _userui == null or not is_instance_valid(_userui):
		_ensure_userui(any_drawer)
	_update_userui(float(t_ms))


func _progress(tnow: float, t0: float, t1: float) -> float:
	if t1 <= t0:
		return 1.0
	return clamp((tnow - t0) / (t1 - t0), 0.0, 1.0)


func _ease_eval(name: String, x: float) -> float:
	# Delegates to the canonical easing module. Previously this only knew the
	# "quad_in_out" convention and fell back to linear for everything else;
	# routing through PHEase means the field path now honors step/hold/elastic
	# and both naming conventions, matching the per-note and editor paths.
	return PHEase.eval(name, x)


func _eval_pf_pos(t_ms: float) -> Vector2:
	# Segment walk now lives in PHFieldEval so the editor preview and the
	# runtime evaluate field slides through identical code. _pf_chain already
	# uses the {t0,t1,base,end,ease} shape the shared evaluator expects.
	return PHFieldEval.eval_v2(_pf_chain, t_ms, _pf_baseline_pos)

func _eval_pf_rot_at(t_ms: float) -> Dictionary:
	# Active-segment + eased lerp through the shared evaluator helpers.
	# Preserves the original behavior exactly: ok:false before the first
	# segment, hold the final angle after the last, and return the active
	# segment so the caller can read its pivot_parent.
	var seg := PHFieldEval.active_seg(_pf_rot_chain, t_ms)
	if seg.is_empty():
		return {"ok": false}
	var e := PHEase.eval(String(seg["ease"]), PHFieldEval.progress(t_ms, float(seg["t0"]), float(seg["t1"])))
	var angle := lerpf(float(seg["a0"]), float(seg["a1"]), e)
	return {"ok": true, "angle": angle, "seg": seg}

func _eval_pf_scale_at(t_ms: float) -> float:
	# Exclude userui_only rows, then evaluate through the shared scalar
	# evaluator. eval_f returns 1.0 (identity) for an empty list or before the
	# first segment, matching the original neutral behavior.
	var pf_rows: Array = []
	for sr in _pf_scale_rows:
		if not sr.get("userui_only", false):
			pf_rows.append(sr)
	return PHFieldEval.eval_f(pf_rows, t_ms, 1.0, "s0", "s1")

func _get_pf_scale_pivot_at(t_ms: float) -> Vector2:
	"""Returns the pivot point for the active playfield scale segment at the given time.
	userui_only rows are skipped so they cannot drag the playfield's scale pivot."""
	var pf_rows: Array = []
	for sr in _pf_scale_rows:
		if not sr.get("userui_only", false):
			pf_rows.append(sr)
	var seg := PHFieldEval.active_seg(pf_rows, t_ms)
	if seg.is_empty():
		return FIELD_PIVOT_GL
	return seg.get("pivot_gl", FIELD_PIVOT_GL)


# ─────────────────────────────────────────────
# Extra: discover slide-chain drawers under GameLayer
# ─────────────────────────────────────────────

func _ensure_extra_drawers_cached(any_drawer: Node) -> void:
	if any_drawer == null or not any_drawer.is_inside_tree():
		return

	# Walk upwards to find GameLayer
	var cur: Node = any_drawer
	var game_layer: Node = null
	while cur != null:
		if String(cur.name) == "GameLayer":
			game_layer = cur
			break
		cur = cur.get_parent()

	if game_layer == null:
		return

	# --- Slide chain pieces ---
	var slide_layer: Node = game_layer.get_node_or_null("LAYER_SlideChainPieces")
	_slide_chain_drawers.clear()
	if slide_layer != null:
		_collect_drawers_with_note_data(slide_layer, _slide_chain_drawers)

	# --- Trails ---
	var trail_layer: Node = game_layer.get_node_or_null("LAYER_Trails")
	_trail_drawers.clear()
	if trail_layer != null:
		_collect_drawers_with_note_data(trail_layer, _trail_drawers)


func _collect_drawers_with_note_data(root: Node, out: Array) -> void:
	if root == null:
		return
	if root.has_method("get"):
		var nd = root.get("note_data")
		if nd != null:
			out.append(root)
	for c in root.get_children():
		if c is Node:
			_collect_drawers_with_note_data(c, out)


func _update_slide_chain_drawers(t_ms: int) -> void:
	if anim_bank == null:
		return
	if _slide_chain_drawers.is_empty():
		return

	for d in _slide_chain_drawers:
		if d == null or not d.is_inside_tree():
			continue

		var nd = null
		if d.has_method("get"):
			nd = d.get("note_data")

		var key: String = _get_effective_key_for_drawer(d)
		if key == "":
			continue

		var parts: Dictionary = _drawer_parts.get(d, {})
		if parts.is_empty():
			parts = _parts_for_drawer(d)
			_init_part_state(parts)
			_drawer_parts[d] = parts

		var samples := _sample_all_for_key_cached(key, t_ms)
		if samples.is_empty():
			continue

		var S: Dictionary = samples["S"]
		var C: Dictionary = samples["C"]
		var R: Dictionary = samples["R"]
		var O: Dictionary = samples["O"]
		var G: Dictionary = samples["G"]


		_apply_drawer_field_transform(d, R, O, false)

		var O_rel := {
			"head":   O.head - O.target,
			"tail":   O.tail - O.target,
			"target": Vector2.ZERO,
			"hold":   O.hold - O.target,
			"bar1":   O.bar1 - O.target,
			"bar2":   O.bar2 - O.target,
		}

		_apply_parts_all(parts, S, C, R, O_rel, G)

func _apply_trail_width(tr: Node, S: Dictionary) -> void:
	if tr == null or not tr.is_inside_tree():
		return
	if not tr.has_method("get"):
		return

	# Trails usually expose their Line2D via a "line" property.
	var line_obj = tr.get("line")
	if line_obj == null or not (line_obj is Line2D):
		return

	var line := line_obj as Line2D

	# Cache the base width once so we always scale from original.
	if not tr.has_meta("_vfx_trail_base_width"):
		tr.set_meta("_vfx_trail_base_width", line.width)

	var base_width: float = float(tr.get_meta("_vfx_trail_base_width"))
	if base_width <= 0.0:
		return

	# Scale comes from the TARGET scale channel.
	var target_scale: float = 1.0
	if S.has("target"):
		target_scale = float(S["target"])

	var clamped_scale: float = clamp(target_scale, 0.6, 1.6)
	var new_width: float = base_width * clamped_scale

	if abs(line.width - new_width) > 0.01:
		line.width = new_width



func _update_trail_drawers(t_ms: int) -> void:
	if anim_bank == null:
		return
	if _trail_drawers.is_empty():
		return

	for d in _trail_drawers:
		if d == null or not d.is_inside_tree():
			continue

		var nd = null
		if d.has_method("get"):
			nd = d.get("note_data")

		var key: String = _get_effective_key_for_drawer(d)
		if key == "":
			continue

		var parts: Dictionary = _drawer_parts.get(d, {})
		if parts.is_empty():
			parts = _parts_for_drawer(d)
			_init_part_state(parts)
			_drawer_parts[d] = parts

		var samples := _sample_all_for_key_cached(key, t_ms)
		if samples.is_empty():
			continue

		var S: Dictionary = samples["S"]
		var C: Dictionary = samples["C"]
		var R: Dictionary = samples["R"]
		var O: Dictionary = samples["O"]
		var G: Dictionary = samples["G"]


		# Move whole drawer (trail) with the target offset / rotation
		_apply_drawer_field_transform(d, R, O, false)

		var O_rel := {
			"head":   O.head - O.target,
			"tail":   O.tail - O.target,
			"target": Vector2.ZERO,
			"hold":   O.hold - O.target,
			"bar1":   O.bar1 - O.target,
			"bar2":   O.bar2 - O.target,
		}

		_apply_parts_all(parts, S, C, R, O_rel, G)
		_apply_trail_width(d, S)




# ─────────────────────────────────────────────
# Drawer parts (head / tail / target / hold)
# ─────────────────────────────────────────────

func _parts_for_drawer(d: Node) -> Dictionary:
	var out: Dictionary = {}

	out["head"] = d.get_node_or_null("Note") as CanvasItem
	out["tail"] = d.get_node_or_null("Note2") as CanvasItem

	var target_ci: CanvasItem = null
	var nt_root := d.get_node_or_null("NoteTarget")
	if nt_root != null:
		var sp := nt_root.get_node_or_null("Sprite2D") as CanvasItem
		if sp != null:
			target_ci = sp
		else:
			for c in nt_root.get_children():
				if c is CanvasItem:
					target_ci = c
					break

	out["target"] = target_ci if target_ci != null else (nt_root as CanvasItem)
	out["target_root"] = nt_root

	var hold_nodes: Array = []
	_collect_named(d, "HoldTextSprite", hold_nodes)
	out["hold_nodes"] = hold_nodes

	var rush_nodes: Array = []
	_collect_named(d, "RushTextSprite", rush_nodes)
	if rush_nodes.is_empty():
		var rush_sprite = d.get("rush_text_sprite")
		if rush_sprite != null and rush_sprite is CanvasItem:
			rush_nodes.append(rush_sprite)
	out["rush_nodes"] = rush_nodes

	var rush_graphic_nodes: Array = []
	_collect_named(d, "RushNoteGraphic", rush_graphic_nodes)
	if rush_graphic_nodes.is_empty():
		var rush_graphic = d.get("rush_note_graphic")
		if rush_graphic != null and rush_graphic is CanvasItem:
			rush_graphic_nodes.append(rush_graphic)
	out["rush_graphic_nodes"] = rush_graphic_nodes

	var rush_bar_nodes: Array = []
	_collect_named(d, "RushNoteTimingArm", rush_bar_nodes)
	if rush_bar_nodes.is_empty():
		var rush_bar = d.get("rush_timing_arm")
		if rush_bar != null and rush_bar is CanvasItem:
			rush_bar_nodes.append(rush_bar)
	out["rush_bar_nodes"] = rush_bar_nodes

	return out


func _collect_named(root: Node, exact: String, out: Array) -> void:
	if root == null:
		return
	if String(root.name) == exact:
		out.append(root)
	for c in root.get_children():
		if c is Node:
			_collect_named(c, exact, out)


func _init_part_state(p: Dictionary) -> void:
	if p.has("_lastS"):
		return
	p["_lastS"] = {
		"h": -1.0, "t": -1.0, "tg": -1.0,
		"b1": -1.0, "b2": -1.0, "ho": -1.0,
		"ru": -1.0, "rg": -1.0,
	}
	p["_lastC"] = {
		"h": Color(9,9,9,0), "t": Color(9,9,9,0), "tg": Color(9,9,9,0),
		"b1": Color(9,9,9,0), "b2": Color(9,9,9,0),
		"ho": Color(9,9,9,0),
		"ru": Color(9,9,9,0), "rg": Color(9,9,9,0), "rb": Color(9,9,9,0),
	}
	p["_lastR"] = {
		"h": -9999.0, "t": -9999.0,
		"tg": -9999.0, "ho": -9999.0,
		"ru": -9999.0, "rg": -9999.0,
	}
	p["_lastO"] = {
		"h":  Vector2(999999, 999999),
		"t":  Vector2(999999, 999999),
		"tg": Vector2(999999, 999999),
		"ho": Vector2(999999, 999999),
		"b1": Vector2(999999, 999999),
		"b2": Vector2(999999, 999999),
		"ru": Vector2(999999, 999999),
		"rg": Vector2(999999, 999999),
	}
	p["_lastG"] = {
		"h": -9999.0, "t": -9999.0, "tg": -9999.0,
		"b1": -9999.0, "b2": -9999.0, "ho": -9999.0,
		"ru": -9999.0, "rg": -9999.0,
	}



# ─────────────────────────────────────────────
# Drawer root transform (offset/rot)
# ─────────────────────────────────────────────

func _apply_drawer_field_transform(root: Node, R: Dictionary, O: Dictionary, use_rotation: bool = true) -> void:
	if root == null or not (root is Node2D):
		return
	var n2d := root as Node2D

	if not n2d.has_meta("_vfx_base_pos"):
		n2d.set_meta("_vfx_base_pos", n2d.position)
	if not n2d.has_meta("_vfx_base_rot"):
		n2d.set_meta("_vfx_base_rot", n2d.rotation_degrees)
	if not n2d.has_meta("_vfx_last_ofs"):
		n2d.set_meta("_vfx_last_ofs", Vector2.ZERO)
	if not n2d.has_meta("_vfx_last_rot"):
		n2d.set_meta("_vfx_last_rot", 0.0)

	var base_pos: Vector2 = n2d.get_meta("_vfx_base_pos")
	var base_rot: float = n2d.get_meta("_vfx_base_rot")

	var target_ofs: Vector2 = O.get("target", Vector2.ZERO)
	var target_rot: float = 0.0
	if use_rotation:
		target_rot = float(R.get("target", 0.0))

	var new_pos := base_pos + target_ofs
	var new_rot := base_rot + target_rot

	if n2d.position != new_pos:
		n2d.position = new_pos
	if abs(n2d.rotation_degrees - new_rot) > 0.001:
		n2d.rotation_degrees = new_rot

	n2d.set_meta("_vfx_last_ofs", target_ofs)
	n2d.set_meta("_vfx_last_rot", target_rot)



# ─────────────────────────────────────────────
# Parts application (scale, color, rot, offset)
# ─────────────────────────────────────────────

func _apply_parts_all(
	p: Dictionary,
	S: Dictionary,
	C: Dictionary,
	R: Dictionary,
	O: Dictionary,
	G: Dictionary
) -> void:
	if p.is_empty():
		return

	var LS: Dictionary = p["_lastS"]
	var LC: Dictionary = p["_lastC"]
	var LR: Dictionary = p["_lastR"]
	var LO: Dictionary = p["_lastO"]
	var LG: Dictionary = p["_lastG"]

	var head: CanvasItem = p.get("head", null)
	var tail: CanvasItem = p.get("tail", null)
	var target_root: Node = p.get("target_root", null)
	var target_ci: CanvasItem = p.get("target", null)
	var hold_nodes: Array = p.get("hold_nodes", [])

	# -------- SCALE --------
	var head_scale: float = float(S.head)
	var tail_scale: float = float(S.tail)
	var target_scale: float = float(S.target)
	var bar1_scale: float = float(S.bar1)
	var bar2_scale: float = float(S.bar2)
	var hold_scale: float = float(S.hold)

	if head != null and LS["h"] != head_scale:
		_set_scale(head, head_scale)
		LS["h"] = head_scale

	if tail != null and LS["t"] != tail_scale:
		_set_scale(tail, tail_scale)
		LS["t"] = tail_scale

	if target_root != null:
		for child in (target_root as Node).get_children():
			if not (child is CanvasItem):
				continue
			var ci_child := child as CanvasItem
			var cname := String(ci_child.name).to_lower()
			if cname.findn("sprite") != -1 or cname.findn("target") != -1:
				if LS["tg"] != target_scale:
					_set_scale(ci_child, target_scale)
					LS["tg"] = target_scale
			elif cname.findn("timingarm2") != -1:
				if LS["b2"] != bar2_scale:
					_set_scale(ci_child, bar2_scale)
					LS["b2"] = bar2_scale
			elif cname.findn("timingarm") != -1 or cname.findn("bar") != -1:
				if LS["b1"] != bar1_scale:
					_set_scale(ci_child, bar1_scale)
					LS["b1"] = bar1_scale

	for h in hold_nodes:
		if h is CanvasItem and LS["ho"] != hold_scale:
			_set_scale(h, hold_scale)
			LS["ho"] = hold_scale

	# -------- COLOR --------
	if head != null and LC["h"] != C.head:
		_set_color(head, C.head)
		LC["h"] = C.head

	if tail != null and LC["t"] != C.tail:
		_set_color(tail, C.tail)
		LC["t"] = C.tail

	if target_root != null:
		for child2 in (target_root as Node).get_children():
			if not (child2 is CanvasItem):
				continue
			var ci_child2 := child2 as CanvasItem
			var cname2 := String(ci_child2.name).to_lower()
			if cname2.findn("timingarm2") != -1:
				if LC["b2"] != C.bar2:
					_set_color(ci_child2, C.bar2)
					LC["b2"] = C.bar2
			elif cname2.findn("timingarm") != -1 or cname2.findn("bar") != -1:
				if LC["b1"] != C.bar1:
					_set_color(ci_child2, C.bar1)
					LC["b1"] = C.bar1
			elif cname2.findn("sprite") != -1 or cname2.findn("target") != -1:
				if LC["tg"] != C.target:
					_set_color(ci_child2, C.target)
					LC["tg"] = C.target
			else:
				if target_root is CanvasItem:
					var prev_root_col: Color = LC.get("tg_root", Color(9, 9, 9, 0))
					if prev_root_col != C.target:
						_set_color(target_root as CanvasItem, C.target)
						LC["tg_root"] = C.target

	for h2 in hold_nodes:
		if h2 is CanvasItem and LC["ho"] != C.hold:
			_set_color(h2, C.hold)
			LC["ho"] = C.hold

	# -------- ROTATION --------
	if head != null and LR["h"] != R.head:
		_set_rotation(head, R.head)
		LR["h"] = R.head

	if tail != null and LR["t"] != R.tail:
		_set_rotation(tail, R.tail)
		LR["t"] = R.tail

	if target_ci != null and LR["tg"] != R.target:
		_set_rotation(target_ci, R.target)
		LR["tg"] = R.target

	for h3 in hold_nodes:
		if h3 is CanvasItem and LR["ho"] != R.hold:
			_set_rotation(h3, R.hold)
			LR["ho"] = R.hold

	# -------- OFFSET --------
	if head != null and LO["h"] != O.head:
		_set_offset(head, O.head)
		LO["h"] = O.head

	if tail != null and LO["t"] != O.tail:
		_set_offset(tail, O.tail)
		LO["t"] = O.tail

	if target_ci != null and LO["tg"] != O.target:
		_set_offset(target_ci, O.target)
		LO["tg"] = O.target

	for h4 in hold_nodes:
		if h4 is CanvasItem and LO["ho"] != O.hold:
			_set_offset(h4, O.hold)
			LO["ho"] = O.hold

	if target_root != null:
		for child3 in (target_root as Node).get_children():
			if not (child3 is CanvasItem):
				continue
			var ci_child3 := child3 as CanvasItem
			var cname3 := String(ci_child3.name).to_lower()
			if cname3.findn("timingarm2") != -1:
				if LO["b2"] != O.bar2:
					_set_offset(ci_child3, O.bar2)
					LO["b2"] = O.bar2
			elif cname3.findn("timingarm") != -1 or cname3.findn("bar") != -1:
				if LO["b1"] != O.bar1:
					_set_offset(ci_child3, O.bar1)
					LO["b1"] = O.bar1

	# -------- GLOW --------
	var head_glow   : float = float(G.get("head",   0.0))
	var tail_glow   : float = float(G.get("tail",   0.0))
	var target_glow : float = float(G.get("target", 0.0))
	var bar1_glow   : float = float(G.get("bar1",   0.0))
	var bar2_glow   : float = float(G.get("bar2",   0.0))
	var hold_glow   : float = float(G.get("hold",   0.0))

	if head != null and LG["h"] != head_glow:
		_set_glow(head, head_glow)
		LG["h"] = head_glow

	if tail != null and LG["t"] != tail_glow:
		_set_glow(tail, tail_glow)
		LG["t"] = tail_glow

	if target_root != null:
		for child_g in (target_root as Node).get_children():
			if not (child_g is CanvasItem):
				continue
			var ci_child_g := child_g as CanvasItem
			var cname_g := String(ci_child_g.name).to_lower()
			if cname_g.findn("timingarm2") != -1:
				if LG["b2"] != bar2_glow:
					_set_glow(ci_child_g, bar2_glow)
					LG["b2"] = bar2_glow
			elif cname_g.findn("timingarm") != -1 or cname_g.findn("bar") != -1:
				if LG["b1"] != bar1_glow:
					_set_glow(ci_child_g, bar1_glow)
					LG["b1"] = bar1_glow
			elif cname_g.findn("sprite") != -1 or cname_g.findn("target") != -1:
				if LG["tg"] != target_glow:
					_set_glow(ci_child_g, target_glow)
					LG["tg"] = target_glow

	for h_g in hold_nodes:
		if h_g is CanvasItem and LG["ho"] != hold_glow:
			_set_glow(h_g, hold_glow)
			LG["ho"] = hold_glow

	# -------- RUSH TEXT LABELS --------
	var rush_nodes: Array = p.get("rush_nodes", [])
	for rush_item in rush_nodes:
		if not is_instance_valid(rush_item) or not (rush_item is CanvasItem):
			continue
		var rush_ci := rush_item as CanvasItem

		var rush_scale: float = float(S.get("rush", 1.0))
		var cur_scale: float = rush_ci.scale.x if rush_ci.scale.x == rush_ci.scale.y else 1.0
		if LS.get("ru", -1.0) != rush_scale or abs(cur_scale - rush_scale) > 0.001:
			_set_scale(rush_ci, rush_scale)
			LS["ru"] = rush_scale

		var rush_color: Color = C.get("rush", Color.WHITE)
		if LC.get("ru", Color(9,9,9,0)) != rush_color:
			_set_color(rush_ci, rush_color)
			LC["ru"] = rush_color

		var rush_rot: float = float(R.get("rush", 0.0))
		if LR.get("ru", -9999.0) != rush_rot:
			_set_rotation(rush_ci, rush_rot)
			LR["ru"] = rush_rot

		var rush_ofs: Vector2 = O.get("rush", Vector2.ZERO)
		if LO.get("ru", Vector2(999999, 999999)) != rush_ofs:
			_set_offset(rush_ci, rush_ofs)
			LO["ru"] = rush_ofs

		var rush_glow: float = float(G.get("rush", 0.0))
		if LG.get("ru", -9999.0) != rush_glow:
			_set_glow(rush_ci, rush_glow)
			LG["ru"] = rush_glow

	# -------- RUSH GRAPHIC --------
	var rush_graphics: Array = p.get("rush_graphic_nodes", [])
	for rg_item in rush_graphics:
		if not is_instance_valid(rg_item) or not (rg_item is CanvasItem):
			continue
		var rg_ci := rg_item as CanvasItem

		var vfx_scale: float = float(S.get("rush_graphic", 1.0))
		if abs(vfx_scale - 1.0) > 0.001:
			_apply_rush_graphic_scale_deferred.call_deferred(rg_ci, vfx_scale)

		var rg_color: Color = C.get("rush_icon", C.get("rush", Color.WHITE))
		if LC.get("rg", Color(9,9,9,0)) != rg_color:
			_set_color(rg_ci, rg_color)
			LC["rg"] = rg_color

		var rg_rot: float = float(R.get("rush_icon", R.get("rush", 0.0)))
		if LR.get("rg", -9999.0) != rg_rot:
			_set_rotation(rg_ci, rg_rot)
			LR["rg"] = rg_rot

		var rg_ofs: Vector2 = O.get("rush_icon", O.get("rush", Vector2.ZERO))
		if LO.get("rg", Vector2(999999, 999999)) != rg_ofs:
			_set_offset(rg_ci, rg_ofs)
			LO["rg"] = rg_ofs

		var rg_glow: float = float(G.get("rush_icon", G.get("rush", 0.0)))
		if LG.get("rg", -9999.0) != rg_glow:
			_set_glow(rg_ci, rg_glow)
			LG["rg"] = rg_glow
		# (direct _commit_transform removed: setters mark dirty, flush commits)

	# -------- RUSH BAR --------
	var rush_bars: Array = p.get("rush_bar_nodes", [])
	for rb_item in rush_bars:
		if not is_instance_valid(rb_item) or not (rb_item is CanvasItem):
			continue
		var rb_ci := rb_item as CanvasItem

		var rb_color: Color = C.get("rush_bar", Color.WHITE)
		if LC.get("rb", Color(9,9,9,0)) != rb_color:
			_set_color(rb_ci, rb_color)
			LC["rb"] = rb_color

	# -------- COMMIT --------
	# PERF: this block used to call _commit_transform on head, tail, target,
	# hold and every target_root child, unconditionally, every call. That is
	# 4 set_shader_parameter calls + a queue_redraw per component per note per
	# frame even when nothing changed, and it bypassed the dirty-set coalescing
	# entirely. The setters above already mark changed nodes dirty, and
	# _flush_frame commits each of them once. Nothing to do here.




# ─────────────────────────────────────────────
# Chart hook
# ─────────────────────────────────────────────

func _preprocess_timing_points(points: Array) -> Array:
	# New chart incoming – reset runtime caches
	_bank_loaded = false
	anim_bank.clear()

	# Re-read song/difficulty for this chart instead of keeping the last one.
	_ctx_checked = false
	_song_ctx = null
	_difficulty_ctx = ""
	_current_vfx_path = ""
	_key_remap.clear()
	_drawer_parts.clear()
	_drawer_key.clear()
	_slide_chain_drawers.clear()
	_extra_cached = false
	_spot_drawers.clear()
	_drawers_by_key.clear()
	_spot_anchor_by_key.clear()
	_frame_any_drawer = null

	# Playfield slides
	_pf_rows_loaded = false
	_pf_rows.clear()
	_pf_chain.clear()
	_pf_wrapper = null
	_pf_baseline_pos = Vector2.ZERO
	
	# NEW: playfield rotation
	_pf_rot_rows.clear()
	_pf_rot_chain.clear()
	_pf_game_layer = null

	# NEW: playfield scale
	_pf_scale_rows.clear()
	_pf_baseline_scale = 1.0
	_pf_baseline_gl_scale = 1.0
	_pf_last_gl_scale = 1.0
	_pf_baseline_game_layer_pos = Vector2.ZERO 

	# Add with the other playfield resets:
	# JudgementLabel (runtime)
	if _jl_wrapper != null and is_instance_valid(_jl_wrapper):
		_unwrap_judgement_label()
	_jl_wrapper = null
	_jl_label = null
	_jl_baseline_wrapper_pos = Vector2.ZERO
	_jl_baseline_label_pos = Vector2.ZERO
	_jl_original_parent = null
	_jl_original_index = -1

	# UserUI (runtime)
	if _userui != null and is_instance_valid(_userui):
		_reset_userui()
	_userui = null
	_userui_child_baselines.clear()

	# Lyric color (runtime)
	_reset_lyrics()
	_lyrics_node = null
	_lyrics_sung = null
	_lyrics_baselines_captured = false
	_lyric_active_now = false
	_lyrics_search_next_frame = 0


	# Mirai lines (runtime)
	if _mirai_line_root != null and is_instance_valid(_mirai_line_root):
		_mirai_line_root.queue_free()
	_mirai_rows_loaded = false
	_mirai_links.clear()
	_mirai_line_root = null

	# <<< NEW: reset runtime time tracking >>>
	_rt_last_chart_ms = -1.0
	_rt_last_wall_ms = -1

	# <<< EARLY LOAD: Load VFX data at song start instead of waiting for first note >>>
	# This ensures field effects (slides, rotation, scale) and spotlights work
	# even before the first note spawns.
	_ensure_bank_loaded()
	_ensure_note_shader()
	_ensure_playfield_rows_loaded()
	_ensure_mirai_rows_loaded()
	
	return points

# ─────────────────────────────────────────────
# DRIFT DIAGNOSTIC HELPER
# ─────────────────────────────────────────────

func _log_drift(t_ms: int, n_drawers: int) -> void:
	# Find the video player (VideoPlayerOffset.gd adds itself to "song_backgrounds")
	# Note: other things may also be in this group (e.g. TextureRect dim overlays),
	# so we have to filter to find an actual VideoStreamPlayer.
	if _drift_video_player_cached == null or not is_instance_valid(_drift_video_player_cached):
		var tree: SceneTree = Engine.get_main_loop() as SceneTree
		if tree == null:
			print("[DriftDebug] no SceneTree available, bailing")
			return
		var bgs: Array = tree.get_nodes_in_group("song_backgrounds")
		if bgs.is_empty():
			print("[DriftDebug] song_backgrounds group is empty, no video player to query")
			return
		# Find the first VideoStreamPlayer in the group
		for candidate in bgs:
			if candidate is VideoStreamPlayer:
				_drift_video_player_cached = candidate
				print("[DriftDebug] found VideoStreamPlayer in song_backgrounds: %s (class=%s)" % [str(candidate), candidate.get_class()])
				break
		if _drift_video_player_cached == null:
			print("[DriftDebug] no VideoStreamPlayer in song_backgrounds. Group contents:")
			for c in bgs:
				print("  - %s (class=%s)" % [str(c), c.get_class() if c != null else "<null>"])
			return
	
	var vp = _drift_video_player_cached
	if vp == null or not is_instance_valid(vp):
		print("[DriftDebug] cached video player went invalid, clearing")
		_drift_video_player_cached = null
		return
	
	var video_pos_ms: float = vp.stream_position * 1000.0
	var audio_pos_ms: float = 0.0
	# Try to find audio playback via the chart engine — climb up from the video player to RhythmGame
	var rg: Node = vp
	while rg != null and String(rg.name) != "RhythmGame":
		rg = rg.get_parent()
	if rg == null:
		print("[DriftDebug] couldn't climb to RhythmGame from video player")
	else:
		# audio_playback lives on the HBRhythmGame logic object. The node named
		# "RhythmGame" is the controller (HBRhythmGameController), which holds that
		# object as its `game` member, so fall through to `.game` if the property
		# isn't on the node directly.
		var game_obj: Object = rg
		if rg.get("audio_playback") == null and rg.get("game") != null:
			game_obj = rg.get("game")
		var ap = game_obj.get("audio_playback") if game_obj != null else null
		if ap == null:
			print("[DriftDebug] RhythmGame found but couldn't reach audio_playback (checked node and .game)")
		elif ap.has_method("get_playback_position_msec"):
			audio_pos_ms = float(ap.get_playback_position_msec())
		else:
			print("[DriftDebug] audio_playback found but has no get_playback_position_msec method")
	
	var chart_ms: int = t_ms
	var drift_video_vs_audio_ms: float = video_pos_ms - audio_pos_ms
	var drift_video_vs_chart_ms: float = video_pos_ms - float(chart_ms)
	var drift_audio_vs_chart_ms: float = audio_pos_ms - float(chart_ms)
	
	print("[Drift] chart=%dms audio=%.0fms video=%.0fms | V-A=%+.0fms V-C=%+.0fms A-C=%+.0fms | drawers=%d ticks_disabled=%s" % [
		chart_ms, audio_pos_ms, video_pos_ms,
		drift_video_vs_audio_ms, drift_video_vs_chart_ms, drift_audio_vs_chart_ms,
		n_drawers, str(DRIFT_DISABLE_PER_FRAME_TICK)
	])


# ═══════════════════════════════════════════════════════════════════════════════
# LYRIC COLOR VFX — runtime (drives font_color on the two lyric labels)
# Base Label = unsung text; its "Label2" child = sung/karaoke-wipe overlay.
# Reuses this file's _progress() / _ease_eval() / LOG_NAME / _current_vfx_path.
# ═══════════════════════════════════════════════════════════════════════════════

func _ensure_lyric_rows_loaded() -> void:
	if _lyric_rows_loaded:
		return
	_lyric_rows_loaded = true
	_lyric_rows.clear()

	if _current_vfx_path == "" or not FileAccess.file_exists(_current_vfx_path):
		return
	var f := FileAccess.open(_current_vfx_path, FileAccess.READ)
	if f == null:
		return
	var parsed := JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) != TYPE_ARRAY:
		return

	for e_v in (parsed as Array):
		if typeof(e_v) != TYPE_DICTIONARY:
			continue
		var e: Dictionary = e_v
		if String(e.get("layer", "")) != LYRIC_COLOR_TAG:
			continue
		var t0 := int(e.get("t0", e.get("time", 0)))
		var t1 := int(e.get("t1", e.get("end_time", t0)))
		var sung = _lyric_color_from_any(e.get("sung", null))
		var unsung = _lyric_color_from_any(e.get("unsung", null))
		_lyric_rows.append({
			"t0": t0,
			"t1": t1,
			"sung": sung,
			"unsung": unsung,
			"has_sung": sung != null,
			"has_unsung": unsung != null,
			"ease": String(e.get("ease", "linear")),
		})
	_lyric_rows.sort_custom(func(a, b): return int(a["t0"]) < int(b["t0"]))


func _ensure_lyrics(any_drawer: Node) -> void:
	_ensure_lyric_rows_loaded()
	if _lyric_rows.is_empty():
		return
	if _lyrics_node != null and is_instance_valid(_lyrics_node):
		return
	if any_drawer == null or not any_drawer.is_inside_tree():
		return

	# PERF: if the lyrics node isn't found, the fallback below walks the ENTIRE
	# scene tree, twice. Don't retry that every frame; once a second is plenty.
	var fnow := Engine.get_process_frames()
	if fnow < _lyrics_search_next_frame:
		return
	_lyrics_search_next_frame = fnow + 60

	# Climb to RhythmGame (same pattern as _ensure_userui)
	var cur: Node = any_drawer
	var rhythm_game: Node = null
	while cur != null:
		if String(cur.name) == "RhythmGame":
			rhythm_game = cur
			break
		cur = cur.get_parent()
	if rhythm_game == null:
		return

	var found := _find_lyrics_node(rhythm_game)
	if found == null:
		# Fallback: lyrics may live outside the RhythmGame subtree
		var tree := any_drawer.get_tree()
		if tree != null and tree.get_root() != null:
			found = _find_lyrics_node(tree.get_root())
	if found == null:
		return

	_lyrics_node = found
	_lyrics_sung = found.get_node_or_null("Label2") as Label

	_lyric_baseline_unsung = _lyrics_node.get_theme_color("font_color")
	if _lyrics_sung != null:
		_lyric_baseline_sung = _lyrics_sung.get_theme_color("font_color")
	# Prefer the game's own sung-color setting as the sung baseline, so a color
	# left on the label by a previous run can't be mistaken for the baseline.
	if UserSettings != null and UserSettings.user_settings != null:
		_lyric_baseline_sung = UserSettings.user_settings.get_lyrics_color()
	_lyrics_baselines_captured = true

	print("%s: Found lyrics node for lyric-color VFX" % LOG_NAME)


func _find_lyrics_node(root: Node) -> Control:
	# Prefer the node whose script is lyrics.gd; only if none exists anywhere,
	# fall back to the structural signature (a Label with a "Label2" child).
	var by_script := _find_lyrics_by_script(root)
	if by_script != null:
		return by_script
	return _find_lyrics_by_structure(root)


func _find_lyrics_by_script(root: Node) -> Control:
	if root is Label:
		var scr = root.get_script()
		if scr != null and String(scr.resource_path).to_lower().ends_with("lyrics.gd"):
			return root as Control
	for child in root.get_children():
		var r := _find_lyrics_by_script(child)
		if r != null:
			return r
	return null


func _find_lyrics_by_structure(root: Node) -> Control:
	if root is Label:
		var l2 := root.get_node_or_null("Label2")
		if l2 is Label:
			return root as Control
	for child in root.get_children():
		var r := _find_lyrics_by_structure(child)
		if r != null:
			return r
	return null


func _update_lyrics(t_ms: float) -> void:
	if _lyrics_node == null or not is_instance_valid(_lyrics_node):
		return

	# A row is active only WITHIN its window [t0, t1]. Outside every window the
	# lyrics return to their baseline colors (reset once, on the way out).
	var active: Dictionary = {}
	for r in _lyric_rows:
		if t_ms >= float(r["t0"]) and t_ms <= float(r["t1"]):
			active = r
			break

	if active.is_empty():
		if _lyric_active_now:
			_reset_lyrics()
			_lyric_active_now = false
		return

	_lyric_active_now = true

	var t0 := float(active["t0"])
	var t1 := float(active["t1"])
	var ease_name := String(active["ease"])
	var pr := 1.0 if t_ms >= t1 else _progress(t_ms, t0, t1)

	# Lyric-specific easing: "solid" = target color flat across the whole phrase
	# (instant, from the first frame); "step" = baseline until the midpoint, then
	# target. Everything else fades via _ease_eval.
	var e: float
	if ease_name == "solid":
		e = 1.0
	elif ease_name == "step":
		e = 0.0 if pr < 0.5 else 1.0
	else:
		e = _ease_eval(ease_name, pr)

	# PERF: only touch the override when the color actually changes. Each
	# add_theme_color_override fires a theme-changed notification on the Label,
	# which can make it redo text layout. "solid" rows were doing that every call.
	if active.get("has_unsung", false):
		var col := _lyric_lerp(_lyric_baseline_unsung, active["unsung"] as Color, e)
		if col != _lyric_last_unsung:
			_lyrics_node.add_theme_color_override("font_color", col)
			_lyric_last_unsung = col

	if active.get("has_sung", false) and _lyrics_sung != null and is_instance_valid(_lyrics_sung):
		var col2 := _lyric_lerp(_lyric_baseline_sung, active["sung"] as Color, e)
		if col2 != _lyric_last_sung:
			_lyrics_sung.add_theme_color_override("font_color", col2)
			_lyric_last_sung = col2


func _reset_lyrics() -> void:
	_lyric_last_unsung = Color(9, 9, 9, 0)
	_lyric_last_sung = Color(9, 9, 9, 0)
	if not _lyrics_baselines_captured:
		return
	if _lyrics_node != null and is_instance_valid(_lyrics_node):
		_lyrics_node.add_theme_color_override("font_color", _lyric_baseline_unsung)
	if _lyrics_sung != null and is_instance_valid(_lyrics_sung):
		_lyrics_sung.add_theme_color_override("font_color", _lyric_baseline_sung)


func _lyric_lerp(a: Color, b: Color, t: float) -> Color:
	return Color(
		lerp(a.r, b.r, t),
		lerp(a.g, b.g, t),
		lerp(a.b, b.b, t),
		lerp(a.a, b.a, t)
	)


func _lyric_color_from_any(v):
	# Accepts [r,g,b] / [r,g,b,a] arrays or "r,g,b,a" strings; null if absent.
	if v == null:
		return null
	if v is Color:
		return v
	if v is Array and (v as Array).size() >= 3:
		var arr: Array = v
		var a := 1.0 if arr.size() < 4 else float(arr[3])
		return Color(float(arr[0]), float(arr[1]), float(arr[2]), a)
	if v is String:
		var parts := (v as String).split(",")
		if parts.size() >= 3:
			var a2 := 1.0 if parts.size() < 4 else float(parts[3])
			return Color(float(parts[0]), float(parts[1]), float(parts[2]), a2)
	return null
