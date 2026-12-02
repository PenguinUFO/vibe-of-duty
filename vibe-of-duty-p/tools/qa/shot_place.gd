extends Node
## Renders the owner's placement scene (tools/placement/ak.tscn) as-is, from fixed angles, to
## ../shots/place_<case>.png - a look at the owner's placement, nothing is changed.
## Godot_v4.7.2.exe --path vibe-of-duty-p res://tools/qa/run_tool.tscn -- --tool=shot_place

const CASES := {  # name -> [camera position, target, orthographic size (0 = perspective)]
	"persp_behind": [Vector3(0.0, 0.16, -0.7), Vector3(0.0, 0.10, 0.0), 0.0],
	"persp_front": [Vector3(0.0, 0.16, 0.9), Vector3(0.0, 0.10, 0.05), 0.0],
	"persp_34_l": [Vector3(-0.45, 0.22, -0.5), Vector3(0.0, 0.10, 0.0), 0.0],
	"close_l": [Vector3(-0.25, 0.15, 0.09), Vector3(0.0, 0.11, 0.09), 0.12],
	"close_r": [Vector3(0.25, 0.15, 0.09), Vector3(0.0, 0.11, 0.09), 0.12],
}


func _ready() -> void:
	var root3d := Node3D.new()
	get_tree().root.add_child(root3d)
	root3d.add_child((load("res://tools/placement/ak.tscn") as PackedScene).instantiate())
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-35, -60, 0)
	root3d.add_child(light)
	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-20, -120, 0)
	fill.light_energy = 0.6
	root3d.add_child(fill)
	var behind := DirectionalLight3D.new()
	behind.rotation_degrees = Vector3(-25, 120, 0)
	behind.light_energy = 0.5
	root3d.add_child(behind)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color(0.9, 0.9, 0.88)
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color(0.6, 0.6, 0.6)
	root3d.add_child(env)
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	root3d.add_child(cam)
	var dir := ProjectSettings.globalize_path("res://").path_join("../shots")
	DirAccess.make_dir_recursive_absolute(dir)
	for c in CASES:
		cam.look_at_from_position(CASES[c][0], CASES[c][1])
		cam.size = CASES[c][2]
		cam.projection = Camera3D.PROJECTION_ORTHOGONAL if CASES[c][2] > 0.0 else Camera3D.PROJECTION_PERSPECTIVE
		await get_tree().process_frame
		await get_tree().process_frame
		get_tree().root.get_texture().get_image().save_png(dir.path_join("place_%s.png" % c))
	get_tree().quit()
