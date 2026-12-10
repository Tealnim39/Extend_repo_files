# Video panel for the Media Player
# Shows a song's video inside the player panel, slaved to the audio clock.
# Uses the same external-clock hookup as VideoPlayerOffset.gd (FFmpeg playback),
# without the gameplay-only parts (background dim, song_backgrounds group).
extends Control

var _clock: Callable  # Returns the audio position in seconds
var _offset: float = 0.0  # Song's video offset, in seconds (VideoPlayerOffset convention)
var _latency: float = 0.0  # Lag compensation, in seconds (same as gameplay)
var _active: bool = false
var _needs_rescale: bool = true

var _backdrop: ColorRect
var _video: VideoStreamPlayer


func _ready():
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	# Black backdrop so letterbox bars don't show the thumbnail behind
	_backdrop = ColorRect.new()
	_backdrop.color = Color.BLACK
	_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_backdrop)
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_video = VideoStreamPlayer.new()
	_video.expand = true
	_video.volume = 0.0  # Shinobu owns the audio; never mix embedded audio
	_video.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_video)

	resized.connect(_rescale)
	hide()
	set_process(false)


func set_clock(clock: Callable) -> void:
	_clock = clock


# Start (or resync) the video.
# info: {"stream": VideoStream, "offset": float, "latency": float}
func start(info: Dictionary, audio_position: float, paused: bool) -> void:
	_offset = info.get("offset", 0.0)
	_latency = info.get("latency", 0.0)

	var stream = info.get("stream")
	if _video.stream != stream:
		_video.stop()
		_video.stream = stream

	_play_with_clock()
	_video.set_stream_position(_to_video_time(audio_position))
	_video.paused = paused

	_active = true
	_needs_rescale = true
	set_process(true)


func stop() -> void:
	_active = false
	set_process(false)
	if _video:
		_video.stop()
	hide()


func set_paused(paused: bool) -> void:
	if _active:
		_video.paused = paused


func seek(audio_position: float) -> void:
	if _active:
		_video.set_stream_position(_to_video_time(audio_position))


func _process(_delta):
	var playback = _get_playback()
	var failed: bool = playback != null and playback.has_method("has_playback_failed") \
			and playback.has_playback_failed()
	var tex := _video.get_video_texture()
	var has_frame: bool = tex != null and tex.get_size().x > 0

	# Thumbnail stays visible until the first frame, and comes back if decoding fails
	visible = has_frame and not failed

	if visible and _needs_rescale:
		_rescale()
		_needs_rescale = false


# Same mapping gameplay uses: lag-compensated audio time, then the song's video offset
func _to_video_time(audio_time: float) -> float:
	return max(audio_time - _latency, 0.0) + _offset


func _get_video_clock_time() -> float:
	if _clock.is_valid():
		return _to_video_time(float(_clock.call()))
	return _offset


func _get_playback():
	if _video.has_method("get_stream_playback"):
		return _video.call("get_stream_playback")
	return null


# Mirrors VideoPlayerOffset.play(): set the external clock before playing.
# Older engine builds without set_playback_clock fall back to free-running video.
func _play_with_clock() -> void:
	var playback = _get_playback()
	if playback and playback.has_method("set_playback_clock"):
		_video.stop()
		playback.set_playback_clock(_get_video_clock_time)
	_video.play()


# Letterbox inside the panel, same math as rhythm_game_controller.rescale_video_player()
func _rescale() -> void:
	if not _video:
		return
	var tex := _video.get_video_texture()
	if not tex:
		return
	var video_size := tex.get_size()
	if video_size.x <= 0 or video_size.y <= 0 or size.y <= 0:
		return
	var ar := video_size.x / video_size.y
	if size.y * ar <= size.x:
		_video.size = Vector2(size.y * ar, size.y)  # Side bars (or none)
	else:
		_video.size = Vector2(size.x, size.x / ar)  # Top and bottom bars
	_video.position = (size - _video.size) / 2.0
