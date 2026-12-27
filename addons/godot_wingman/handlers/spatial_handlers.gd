@tool
extends RefCounted
## Handlers of the "3d" toolset: quick 3D building blocks (meshes with materials and
## collision, sky and sun, collision for imported models), measuring the size of things
## and pointing cameras or lights at a target. get_bounds also works for 2D nodes.

const WingmanError := preload("../utils/wingman_error.gd")
const ValueCodec := preload("../utils/value_codec.gd")
const PropertyEditing := preload("../utils/property_editing.gd")

const BODY_TYPES := {"static": "StaticBody3D", "rigid": "RigidBody3D", "character": "CharacterBody3D", "area": "Area3D", "animatable": "AnimatableBody3D"}
const MESH_TYPES := {
	"box": "BoxMesh", "sphere": "SphereMesh", "capsule": "CapsuleMesh", "cylinder": "CylinderMesh",
	"plane": "PlaneMesh", "prism": "PrismMesh", "torus": "TorusMesh", "quad": "QuadMesh",
}
## Sky and sun settings of the environment presets.
const ENVIRONMENT_PRESETS := {
	"day": {"sky_top": Color(0.38, 0.56, 0.85), "sky_horizon": Color(0.72, 0.8, 0.9), "ground": Color(0.25, 0.22, 0.2), "sun_color": Color(1.0, 0.97, 0.9), "sun_energy": 1.0, "sun_rotation": Vector3(-50, -30, 0), "ambient_energy": 1.0},
	"sunset": {"sky_top": Color(0.25, 0.3, 0.55), "sky_horizon": Color(1.0, 0.55, 0.3), "ground": Color(0.18, 0.13, 0.12), "sun_color": Color(1.0, 0.6, 0.35), "sun_energy": 0.8, "sun_rotation": Vector3(-8, -60, 0), "ambient_energy": 0.7},
	"night": {"sky_top": Color(0.01, 0.02, 0.06), "sky_horizon": Color(0.05, 0.07, 0.15), "ground": Color(0.02, 0.02, 0.03), "sun_color": Color(0.55, 0.65, 1.0), "sun_energy": 0.15, "sun_rotation": Vector3(-60, 40, 0), "ambient_energy": 0.3},
	"overcast": {"sky_top": Color(0.55, 0.58, 0.62), "sky_horizon": Color(0.7, 0.72, 0.75), "ground": Color(0.3, 0.3, 0.3), "sun_color": Color(0.9, 0.92, 0.95), "sun_energy": 0.35, "sun_rotation": Vector3(-70, 0, 0), "ambient_energy": 1.2},
}

## Ready-made particle effects. Velocity is [min, max] in meters per second (2D: times 100 pixels),
## gravity in meters per second squared, scale [min, max].
const PARTICLE_EFFECTS := {
	"fire": {"color": Color(1.0, 0.55, 0.15), "amount": 40, "lifetime": 0.9, "direction": Vector3(0, 1, 0), "spread": 18.0, "velocity": Vector2(0.8, 1.6), "gravity": Vector3(0, 0.5, 0), "scale": Vector2(0.6, 1.2), "quad_size": 0.5},
	"smoke": {"color": Color(0.55, 0.55, 0.55, 0.7), "amount": 24, "lifetime": 3.0, "direction": Vector3(0, 1, 0), "spread": 15.0, "velocity": Vector2(0.4, 0.9), "gravity": Vector3(0, 0.2, 0), "scale": Vector2(1.0, 2.2), "quad_size": 0.8},
	"sparks": {"color": Color(1.0, 0.85, 0.35), "amount": 30, "lifetime": 0.7, "direction": Vector3(0, 1, 0), "spread": 60.0, "velocity": Vector2(2.0, 4.5), "gravity": Vector3(0, -9.8, 0), "scale": Vector2(0.15, 0.3), "quad_size": 0.3},
	"rain": {"color": Color(0.6, 0.75, 1.0, 0.7), "amount": 400, "lifetime": 1.2, "direction": Vector3(0, -1, 0), "spread": 3.0, "velocity": Vector2(8.0, 10.0), "gravity": Vector3(0, -2, 0), "scale": Vector2(0.1, 0.2), "quad_size": 0.2, "box_extents": Vector3(8, 0.1, 8)},
	"snow": {"color": Color(1, 1, 1, 0.9), "amount": 200, "lifetime": 6.0, "direction": Vector3(0, -1, 0), "spread": 20.0, "velocity": Vector2(0.3, 0.8), "gravity": Vector3(0, -0.3, 0), "scale": Vector2(0.2, 0.5), "quad_size": 0.25, "box_extents": Vector3(8, 0.1, 8)},
	"dust": {"color": Color(0.75, 0.65, 0.5, 0.5), "amount": 16, "lifetime": 1.5, "direction": Vector3(0, 1, 0), "spread": 90.0, "velocity": Vector2(0.2, 0.7), "gravity": Vector3(0, 0, 0), "scale": Vector2(0.5, 1.2), "quad_size": 0.5},
	"explosion": {"color": Color(1.0, 0.5, 0.1), "amount": 60, "lifetime": 1.0, "direction": Vector3(0, 1, 0), "spread": 180.0, "velocity": Vector2(3.0, 7.0), "gravity": Vector3(0, -1.0, 0), "scale": Vector2(0.8, 1.8), "quad_size": 0.6, "one_shot": true, "explosiveness": 1.0},
}

## One call may not fill more cells than this (a typo like 100000 would freeze the editor).
const MAXIMUM_GRIDMAP_CELLS := 20000

var _context: RefCounted


func _init(context: RefCounted) -> void:
	_context = context


func register_methods(dispatcher: RefCounted) -> void:
	dispatcher.register_method("add_mesh", _add_mesh)
	dispatcher.register_method("setup_environment", _setup_environment)
	dispatcher.register_method("generate_collision", _generate_collision)
	dispatcher.register_method("get_bounds", _get_bounds)
	dispatcher.register_method("look_at", _look_at)
	dispatcher.register_method("add_particles", _add_particles)
	dispatcher.register_method("bake_navigation", _bake_navigation)
	dispatcher.register_method("setup_camera", _setup_camera)
	dispatcher.register_method("add_gridmap", _add_gridmap)


## A primitive mesh (box, sphere...) with a color or material, optionally inside a
## physics body with a matching collision shape. Size is in meters: [width, height, depth].
func _add_mesh(params: Dictionary) -> Variant:
	var scene_root: Node = _context.get_edited_scene_root()
	var parent: Variant = _context.find_node_to_change(String(params.get("parent_path", ".")))
	if parent is WingmanError:
		return parent
	var shape_name := String(params.get("shape", "box"))
	if not MESH_TYPES.has(shape_name):
		return WingmanError.new("INVALID_SHAPE", "Unknown mesh shape '%s'." % shape_name, "Use one of: %s. For models, add the .glb/.gltf scene with add_node (type \"res://model.glb\")." % ", ".join(MESH_TYPES.keys()))
	var size_conversion := ValueCodec.from_json_value(params.get("size", [1, 1, 1]), TYPE_VECTOR3)
	if params.get("size") is float or params.get("size") is int:
		size_conversion = {"ok": true, "value": Vector3.ONE * float(params["size"])}
	if not size_conversion["ok"]:
		return WingmanError.new("INVALID_SIZE", String(size_conversion["error"]))
	var size: Vector3 = size_conversion["value"]
	var mesh: PrimitiveMesh = ClassDB.instantiate(MESH_TYPES[shape_name])
	_apply_mesh_size(mesh, shape_name, size)
	if params.get("mesh_properties") is Dictionary:
		for property_name in params["mesh_properties"]:
			var conversion := PropertyEditing.convert_for_property(mesh, String(property_name), params["mesh_properties"][property_name], scene_root)
			if not conversion["ok"]:
				return WingmanError.new("INVALID_PROPERTY", String(conversion["error"])).with_kind(String(conversion.get("kind", "")))
			mesh.set(String(property_name), conversion["value"])

	if params.has("material"):
		var material_conversion := ValueCodec.from_json_value(params["material"], TYPE_OBJECT, "Material", scene_root)
		if not material_conversion["ok"]:
			return WingmanError.new("INVALID_MATERIAL", String(material_conversion["error"]))
		mesh.material = material_conversion["value"]
	elif params.has("color"):
		var color_conversion := ValueCodec.from_json_value(params["color"], TYPE_COLOR)
		if not color_conversion["ok"]:
			return WingmanError.new("INVALID_COLOR", String(color_conversion["error"]))
		var material := StandardMaterial3D.new()
		material.albedo_color = color_conversion["value"]
		if material.albedo_color.a < 1.0:
			material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mesh.material = material

	var node_name := String(params.get("name", shape_name.capitalize()))
	var mesh_instance := MeshInstance3D.new()
	mesh_instance.mesh = mesh
	var top_node: Node3D = mesh_instance
	var created_nodes: Array[Node] = [mesh_instance]
	var body_name := String(params.get("body", "none"))
	if body_name != "none":
		if not BODY_TYPES.has(body_name):
			mesh_instance.free()
			return WingmanError.new("INVALID_BODY", "Unknown body '%s'." % body_name, "Use none, %s." % ", ".join(BODY_TYPES.keys()))
		var body: Node3D = ClassDB.instantiate(BODY_TYPES[body_name])
		body.name = node_name
		mesh_instance.name = "Mesh"
		var collision := CollisionShape3D.new()
		collision.name = "Collision"
		collision.shape = _make_collision_shape(mesh, shape_name, body_name == "static" or body_name == "area")
		body.add_child(mesh_instance)
		body.add_child(collision)
		top_node = body
		created_nodes = [body, mesh_instance, collision]
	else:
		mesh_instance.name = node_name

	for transform_property in ["position", "rotation_degrees", "scale"]:
		if params.has(transform_property):
			var conversion := ValueCodec.from_json_value(params[transform_property], TYPE_VECTOR3)
			if not conversion["ok"]:
				top_node.free()
				return WingmanError.new("INVALID_TRANSFORM", "%s: %s" % [transform_property, conversion["error"]])
			top_node.set(transform_property, conversion["value"])

	_add_nodes_with_undo(parent, top_node, created_nodes, "Add %s" % node_name)
	var result := {"added": _context.describe_node_path(top_node), "class": top_node.get_class(), "mesh": mesh.get_class()}
	if body_name != "none":
		result["children"] = ["Mesh (MeshInstance3D)", "Collision (CollisionShape3D, %s)" % _describe_shape((created_nodes[2] as CollisionShape3D).shape)]
	if parent is Node2D or parent is Control:
		result["warning"] = "The parent is a 2D node; 3D nodes are only drawn under a Node3D (or a SubViewport)."
	return result


## Sky, ambient light, tone mapping and a sun (DirectionalLight3D) in one step. Existing
## WorldEnvironment and sun nodes of the scene are updated instead of duplicated.
func _setup_environment(params: Dictionary) -> Variant:
	var scene_root: Node = _context.get_edited_scene_root()
	if scene_root == null:
		return WingmanError.new("NO_OPEN_SCENE", "No scene is open in the editor.")
	var preset_name := String(params.get("preset", "day"))
	if not ENVIRONMENT_PRESETS.has(preset_name):
		return WingmanError.new("INVALID_PRESET", "Unknown preset '%s'." % preset_name, "Use one of: %s." % ", ".join(ENVIRONMENT_PRESETS.keys()))
	var preset: Dictionary = ENVIRONMENT_PRESETS[preset_name]

	var sky_material := ProceduralSkyMaterial.new()
	sky_material.sky_top_color = preset["sky_top"]
	sky_material.sky_horizon_color = preset["sky_horizon"]
	sky_material.ground_bottom_color = preset["ground"]
	sky_material.ground_horizon_color = preset["sky_horizon"].darkened(0.3)
	var sky := Sky.new()
	sky.sky_material = sky_material
	var environment := Environment.new()
	environment.background_mode = Environment.BG_SKY
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	environment.ambient_light_energy = preset["ambient_energy"]
	environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	environment.glow_enabled = bool(params.get("glow", true))
	environment.fog_enabled = bool(params.get("fog", false))
	environment.fog_light_color = preset["sky_horizon"]
	environment.ssao_enabled = bool(params.get("ambient_occlusion", false))
	if params.get("environment_properties") is Dictionary:
		for property_name in params["environment_properties"]:
			var conversion := PropertyEditing.convert_for_property(environment, String(property_name), params["environment_properties"][property_name], scene_root)
			if not conversion["ok"]:
				return WingmanError.new("INVALID_PROPERTY", String(conversion["error"])).with_kind(String(conversion.get("kind", "")))
			environment.set_indexed(NodePath(String(property_name)), conversion["value"])

	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Set up environment (%s)" % preset_name, UndoRedo.MERGE_DISABLE, scene_root)
	var result := {"preset": preset_name}
	var world_environment := _find_first_of_class(scene_root, "WorldEnvironment") as WorldEnvironment
	if world_environment != null:
		undo_redo.add_do_property(world_environment, "environment", environment)
		undo_redo.add_undo_property(world_environment, "environment", world_environment.environment)
		result["world_environment"] = "updated %s" % _context.describe_node_path(world_environment)
	else:
		world_environment = WorldEnvironment.new()
		world_environment.name = "WorldEnvironment"
		world_environment.environment = environment
		_add_do_new_node(undo_redo, scene_root, world_environment, [world_environment])
		result["world_environment"] = "added WorldEnvironment"

	if bool(params.get("sun", true)):
		var sun := _find_first_of_class(scene_root, "DirectionalLight3D") as DirectionalLight3D
		var is_new_sun := sun == null
		if is_new_sun:
			sun = DirectionalLight3D.new()
			sun.name = "Sun"
		var sun_values := {
			"light_color": preset["sun_color"],
			"light_energy": preset["sun_energy"],
			"rotation_degrees": preset["sun_rotation"],
			"shadow_enabled": bool(params.get("shadows", true)),
		}
		if params.has("sun_rotation_degrees"):
			var rotation_conversion := ValueCodec.from_json_value(params["sun_rotation_degrees"], TYPE_VECTOR3)
			if rotation_conversion["ok"]:
				sun_values["rotation_degrees"] = rotation_conversion["value"]
		if is_new_sun:
			for property_name in sun_values:
				sun.set(property_name, sun_values[property_name])
			_add_do_new_node(undo_redo, scene_root, sun, [sun])
			result["sun"] = "added Sun (DirectionalLight3D)"
		else:
			for property_name in sun_values:
				undo_redo.add_do_property(sun, property_name, sun_values[property_name])
				undo_redo.add_undo_property(sun, property_name, sun.get(property_name))
			result["sun"] = "updated %s" % _context.describe_node_path(sun)
	undo_redo.commit_action()
	if scene_root is Node2D or scene_root is Control:
		result["warning"] = "This is a 2D scene; the sky and sun only affect 3D."
	return result


## Collision shapes made from the meshes under a node (works for imported .glb models).
func _generate_collision(params: Dictionary) -> Variant:
	var node: Variant = _context.find_node_to_change(String(params.get("node_path", "")))
	if node is WingmanError:
		return node
	if not node is Node3D:
		return WingmanError.new("NOT_A_3D_NODE", "%s is a %s, not a 3D node." % [node.name, node.get_class()])
	var shape_kind := String(params.get("shape", "trimesh"))
	var body_name := String(params.get("body", "static"))
	var is_moving_body: bool = body_name in ["rigid", "character"] or (body_name == "none" and (node is RigidBody3D or node is CharacterBody3D))
	if shape_kind == "trimesh" and is_moving_body:
		return WingmanError.new("CONCAVE_ON_MOVING_BODY", "Moving bodies cannot use trimesh (concave) shapes.", "Use shape: \"convex\" for rigid and character bodies.")
	if body_name in ["rigid", "character"]:
		return WingmanError.new(
			"MOVING_BODY_MUST_BE_PARENT",
			"A moving body carries the nodes inside it, so %s must be inside the %s, not around it: the body would move away and leave the model behind." % [node.name, BODY_TYPES[body_name]],
			"Add a %s with add_node, move %s into it with move_node, then call generate_collision on the body with body: \"none\" and shape: \"convex\"." % [BODY_TYPES[body_name], node.name]
		)
	var mesh_instances: Array[Node] = []
	_collect_mesh_instances(node, mesh_instances)
	if mesh_instances.is_empty():
		return WingmanError.new("NO_MESHES", "There is no MeshInstance3D with a mesh under %s." % node.name)

	var holder: Node3D = node
	var created_nodes: Array[Node] = []
	if body_name != "none":
		if not BODY_TYPES.has(body_name):
			return WingmanError.new("INVALID_BODY", "Unknown body '%s'." % body_name, "Use none (add shapes to this node, which must be a physics body), %s." % ", ".join(BODY_TYPES.keys()))
		holder = ClassDB.instantiate(BODY_TYPES[body_name])
		holder.name = String(params.get("name", BODY_TYPES[body_name].trim_suffix("3D")))
		created_nodes.append(holder)
	elif not node is CollisionObject3D:
		return WingmanError.new("NOT_A_BODY", "%s is not a physics body, so it cannot hold collision shapes." % node.name, "Pass body: \"static\" (or another body) to add one.")

	var shape_lines: Array[String] = []
	for mesh_instance: MeshInstance3D in mesh_instances:
		var shape: Shape3D = mesh_instance.mesh.create_trimesh_shape() if shape_kind == "trimesh" else mesh_instance.mesh.create_convex_shape(true, shape_kind == "simplified_convex")
		if shape == null:
			continue
		var collision := CollisionShape3D.new()
		collision.name = "Shape" + mesh_instance.name.to_pascal_case()
		collision.shape = shape
		# Shapes go under the node itself, so they must keep each mesh's offset from it.
		collision.transform = (node as Node3D).global_transform.affine_inverse() * mesh_instance.global_transform
		if holder != node:
			holder.add_child(collision)
		created_nodes.append(collision)
		shape_lines.append("%s from %s" % [collision.name, mesh_instance.name])
	if shape_lines.is_empty():
		for created_node in created_nodes:
			created_node.free()
		return WingmanError.new("NO_SHAPES", "Godot could not build collision shapes from these meshes.")

	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Generate collision", UndoRedo.MERGE_DISABLE, node)
	if holder != node:
		_add_do_new_node(undo_redo, node, holder, created_nodes)
	else:
		for collision in created_nodes:
			_add_do_new_node(undo_redo, node, collision, [collision])
	undo_redo.commit_action()
	return {"body": _context.describe_node_path(holder), "shapes": shape_lines}


## The space a node and its children take: a box in 3D (meters), a rectangle in 2D (pixels).
func _get_bounds(params: Dictionary) -> Variant:
	var node: Variant = _context.find_node_in_edited_scene(String(params.get("node_path", ".")))
	if node is WingmanError:
		return node
	if node is Node3D:
		var bounds := AABB()
		var has_bounds := false
		var visual_instances: Array[Node] = []
		_collect_nodes_of_class(node, "VisualInstance3D", visual_instances)
		for visual_instance: VisualInstance3D in visual_instances:
			if not visual_instance.is_visible_in_tree():
				continue
			var global_box: AABB = visual_instance.global_transform * visual_instance.get_aabb()
			bounds = global_box if not has_bounds else bounds.merge(global_box)
			has_bounds = true
		if not has_bounds:
			return {"node_path": _context.describe_node_path(node), "bounds": null, "note": "Nothing visible under this node."}
		return {
			"node_path": _context.describe_node_path(node),
			"space": "3d (meters, global)",
			"min": _vector_to_array(bounds.position),
			"max": _vector_to_array(bounds.end),
			"size": _vector_to_array(bounds.size),
			"center": _vector_to_array(bounds.get_center()),
			"bottom_center": _vector_to_array(Vector3(bounds.get_center().x, bounds.position.y, bounds.get_center().z)),
		}
	if node is CanvasItem:
		var rectangle := Rect2()
		var has_rectangle := false
		var canvas_items: Array[Node] = []
		_collect_nodes_of_class(node, "CanvasItem", canvas_items)
		for canvas_item: CanvasItem in canvas_items:
			var local_rectangle: Variant = _local_rectangle_of(canvas_item)
			if local_rectangle == null or not canvas_item.is_visible_in_tree():
				continue
			var global_rectangle: Rect2 = canvas_item.get_global_transform() * (local_rectangle as Rect2)
			rectangle = global_rectangle if not has_rectangle else rectangle.merge(global_rectangle)
			has_rectangle = true
		if not has_rectangle:
			return {"node_path": _context.describe_node_path(node), "bounds": null, "note": "Nothing with a size under this node (sprites, controls, shapes, tiles)."}
		return {
			"node_path": _context.describe_node_path(node),
			"space": "2d (pixels, global)",
			"min": [rectangle.position.x, rectangle.position.y],
			"max": [rectangle.end.x, rectangle.end.y],
			"size": [rectangle.size.x, rectangle.size.y],
			"center": [rectangle.get_center().x, rectangle.get_center().y],
		}
	return WingmanError.new("NO_SPACE", "%s is a %s, which has no position in 2D or 3D." % [node.name, node.get_class()])


## Turns a 3D node (camera, light, character...) so its front (-Z) faces a target point
## or node. Optionally moves it first.
func _look_at(params: Dictionary) -> Variant:
	var node: Variant = _context.find_node_to_change(String(params.get("node_path", "")))
	if node is WingmanError:
		return node
	if not node is Node3D:
		return WingmanError.new("NOT_A_3D_NODE", "%s is a %s; look_at is for 3D nodes." % [node.name, node.get_class()], "In 2D, set rotation with set_properties (look_at is a 3D helper).")
	var node_3d: Node3D = node
	var new_position := node_3d.global_position
	if params.has("position"):
		var position_conversion := ValueCodec.from_json_value(params["position"], TYPE_VECTOR3)
		if not position_conversion["ok"]:
			return WingmanError.new("INVALID_POSITION", String(position_conversion["error"]))
		new_position = position_conversion["value"]
	var target_point: Vector3
	if params.has("target_node"):
		var target_node: Variant = _context.find_node_in_edited_scene(String(params["target_node"]))
		if target_node is WingmanError:
			return target_node
		if not target_node is Node3D:
			return WingmanError.new("NOT_A_3D_NODE", "The target %s is not a 3D node." % target_node.name)
		target_point = (target_node as Node3D).global_position
	elif params.has("target"):
		var target_conversion := ValueCodec.from_json_value(params["target"], TYPE_VECTOR3)
		if not target_conversion["ok"]:
			return WingmanError.new("INVALID_TARGET", String(target_conversion["error"]))
		target_point = target_conversion["value"]
	else:
		return WingmanError.new("MISSING_TARGET", "Pass target ([x, y, z]) or target_node.")
	if new_position.is_equal_approx(target_point):
		return WingmanError.new("SAME_POSITION", "The node is already at the target point, so there is no direction to look at.")
	var direction := (target_point - new_position).normalized()
	var up := Vector3.UP if absf(direction.dot(Vector3.UP)) < 0.999 else Vector3.FORWARD
	var new_transform := Transform3D(node_3d.global_basis.orthonormalized(), new_position).looking_at(target_point, up)
	# The scale is along the node's own axes: basis.scaled() would stretch it along the world's.
	new_transform.basis = new_transform.basis * Basis.from_scale(node_3d.global_basis.get_scale())

	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Look at", UndoRedo.MERGE_DISABLE, node_3d)
	undo_redo.add_do_property(node_3d, "global_transform", new_transform)
	undo_redo.add_undo_property(node_3d, "global_transform", node_3d.global_transform)
	undo_redo.commit_action()
	return {
		"node_path": _context.describe_node_path(node_3d),
		"position": _vector_to_array(node_3d.global_position),
		"rotation_degrees": _vector_to_array(node_3d.rotation_degrees),
		"distance_to_target": snappedf(new_position.distance_to(target_point), 0.001),
	}


## A ready-made particle effect (fire, smoke, sparks, rain, snow, dust, explosion) as a
## GPUParticles3D or GPUParticles2D with a ParticleProcessMaterial. One undo step.
func _add_particles(params: Dictionary) -> Variant:
	var scene_root: Node = _context.get_edited_scene_root()
	var parent: Variant = _context.find_node_to_change(String(params.get("parent_path", ".")))
	if parent is WingmanError:
		return parent
	var effect_name := String(params.get("effect", "fire"))
	if not PARTICLE_EFFECTS.has(effect_name):
		return WingmanError.new("INVALID_EFFECT", "Unknown effect '%s'." % effect_name, "Use one of: %s." % ", ".join(PARTICLE_EFFECTS.keys()))
	var effect: Dictionary = PARTICLE_EFFECTS[effect_name]
	var dimension := String(params.get("dimension", ""))
	if dimension == "":
		dimension = "3d" if (parent is Node3D) else "2d"
	if dimension != "2d" and dimension != "3d":
		return WingmanError.new("INVALID_DIMENSION", "dimension must be \"2d\" or \"3d\".")

	var color: Color = effect["color"]
	if params.has("color"):
		var color_conversion := ValueCodec.from_json_value(params["color"], TYPE_COLOR)
		if not color_conversion["ok"]:
			return WingmanError.new("INVALID_COLOR", String(color_conversion["error"]))
		color = color_conversion["value"]

	var gradient := Gradient.new()
	gradient.set_color(0, color)
	var faded_color := color
	faded_color.a = 0.0
	gradient.set_color(1, faded_color)
	var gradient_texture := GradientTexture1D.new()
	gradient_texture.gradient = gradient

	var process_material := ParticleProcessMaterial.new()
	var is_2d := dimension == "2d"
	# 2D works in pixels and Y points down; 3D works in meters and Y points up.
	var length_scale := 100.0 if is_2d else 1.0
	var direction: Vector3 = effect["direction"]
	if is_2d:
		direction = Vector3(direction.x, -direction.y, 0)
	process_material.direction = direction
	process_material.spread = effect["spread"]
	process_material.initial_velocity_min = float(effect["velocity"].x) * length_scale
	process_material.initial_velocity_max = float(effect["velocity"].y) * length_scale
	var gravity: Vector3 = effect["gravity"] * length_scale
	if is_2d:
		gravity = Vector3(gravity.x, -gravity.y, 0)
	process_material.gravity = gravity
	process_material.scale_min = float(effect["scale"].x)
	process_material.scale_max = float(effect["scale"].y)
	process_material.color_ramp = gradient_texture
	if effect.has("box_extents"):
		process_material.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
		var extents: Vector3 = effect["box_extents"] * length_scale
		process_material.emission_box_extents = Vector3(extents.x, extents.y, 0.0 if is_2d else extents.z)

	var particles: Node
	if is_2d:
		var particles_2d := GPUParticles2D.new()
		particles_2d.process_material = process_material
		particles_2d.texture = _make_particle_texture()
		particles = particles_2d
	else:
		var particles_3d := GPUParticles3D.new()
		particles_3d.process_material = process_material
		var quad := QuadMesh.new()
		quad.size = Vector2.ONE * float(effect["quad_size"])
		var draw_material := StandardMaterial3D.new()
		draw_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		draw_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		draw_material.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		draw_material.vertex_color_use_as_albedo = true
		draw_material.albedo_texture = _make_particle_texture()
		draw_material.particles_anim_h_frames = 1
		draw_material.particles_anim_v_frames = 1
		quad.material = draw_material
		particles_3d.draw_pass_1 = quad
		particles = particles_3d
	particles.set("amount", int(params.get("amount", effect["amount"])))
	particles.set("lifetime", float(params.get("lifetime", effect["lifetime"])))
	particles.set("one_shot", bool(params.get("one_shot", effect.get("one_shot", false))))
	if effect.has("explosiveness"):
		particles.set("explosiveness", float(effect["explosiveness"]))
	particles.set("emitting", bool(params.get("emitting", true)))
	particles.name = String(params.get("name", effect_name.capitalize().replace(" ", "")))

	if params.has("position"):
		var conversion := ValueCodec.from_json_value(params["position"], TYPE_VECTOR2 if is_2d else TYPE_VECTOR3)
		if not conversion["ok"]:
			particles.free()
			return WingmanError.new("INVALID_POSITION", String(conversion["error"]))
		particles.set("position", conversion["value"])

	_add_nodes_with_undo(parent, particles, [particles] as Array[Node], "Add %s particles" % effect_name)
	var result := {"added": _context.describe_node_path(particles), "class": particles.get_class(), "effect": effect_name}
	if is_2d and parent is Node3D:
		result["warning"] = "The parent is a 3D node; 2D nodes are only drawn under a CanvasItem or a CanvasLayer."
	if not is_2d and (parent is Node2D or parent is Control):
		result["warning"] = "The parent is a 2D node; 3D nodes are only drawn under a Node3D (or a SubViewport)."
	return result


## A soft round dot, white in the middle and clear at the edge, drawn once for every particle.
func _make_particle_texture() -> Texture2D:
	var gradient := Gradient.new()
	gradient.set_color(0, Color.WHITE)
	gradient.set_color(1, Color(1, 1, 1, 0))
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.fill = GradientTexture2D.FILL_RADIAL
	texture.fill_from = Vector2(0.5, 0.5)
	texture.fill_to = Vector2(1.0, 0.5)
	texture.width = 32
	texture.height = 32
	return texture


## Bakes the navigation mesh (3D) or polygon (2D) of a NavigationRegion from the geometry
## under it, so AI characters can find their way. Creates the resource when it is missing.
func _bake_navigation(params: Dictionary) -> Variant:
	var region: Variant = _context.find_node_to_change(String(params.get("node_path", "")))
	if region is WingmanError:
		return region
	if region is NavigationRegion3D:
		var region_3d: NavigationRegion3D = region
		var navigation_mesh: NavigationMesh = region_3d.navigation_mesh
		var created_resource := navigation_mesh == null
		var previous_mesh := navigation_mesh
		if created_resource:
			navigation_mesh = NavigationMesh.new()
		elif not _is_resource_file(navigation_mesh):
			navigation_mesh = navigation_mesh.duplicate()
		if params.has("agent_radius"):
			navigation_mesh.agent_radius = float(params["agent_radius"])
		if params.has("agent_height"):
			navigation_mesh.agent_height = float(params["agent_height"])
		if params.has("cell_size"):
			navigation_mesh.cell_size = float(params["cell_size"])
			navigation_mesh.cell_height = float(params["cell_size"]) / 2.0
		region_3d.navigation_mesh = navigation_mesh
		region_3d.bake_navigation_mesh(false)
		var mesh_save_error := _finish_baking(region_3d, "navigation_mesh", previous_mesh, navigation_mesh)
		if mesh_save_error != OK:
			return WingmanError.new("SAVE_FAILED", "The navigation was baked, but %s could not be saved: %s." % [navigation_mesh.resource_path, error_string(mesh_save_error)])
		var polygon_count := navigation_mesh.get_polygon_count()
		var result_3d := {"baked": _context.describe_node_path(region_3d), "kind": "3d", "polygons": polygon_count, "vertices": navigation_mesh.get_vertices().size(), "created_resource": created_resource}
		if polygon_count == 0:
			result_3d["warning"] = "Nothing was baked: no mesh or collision shape under the region matches geometry_parsed_geometry_type / collision mask. Add floor meshes or collision under the region."
		return result_3d
	if region is NavigationRegion2D:
		var region_2d: NavigationRegion2D = region
		var navigation_polygon: NavigationPolygon = region_2d.navigation_polygon
		var created_polygon := navigation_polygon == null
		var previous_polygon := navigation_polygon
		if created_polygon:
			navigation_polygon = NavigationPolygon.new()
		elif not _is_resource_file(navigation_polygon):
			navigation_polygon = navigation_polygon.duplicate()
		# An outline to bake inside: given as "outline" [[x, y], ...] in the region's pixels.
		if params.get("outline") is Array:
			var outline := PackedVector2Array()
			for point: Variant in params["outline"]:
				var conversion := ValueCodec.from_json_value(point, TYPE_VECTOR2)
				if not conversion["ok"]:
					return WingmanError.new("INVALID_OUTLINE", String(conversion["error"]))
				outline.append(conversion["value"])
			navigation_polygon.clear_outlines()
			navigation_polygon.add_outline(outline)
		if params.has("agent_radius"):
			navigation_polygon.agent_radius = float(params["agent_radius"])
		region_2d.navigation_polygon = navigation_polygon
		region_2d.bake_navigation_polygon(false)
		var polygon_save_error := _finish_baking(region_2d, "navigation_polygon", previous_polygon, navigation_polygon)
		if polygon_save_error != OK:
			return WingmanError.new("SAVE_FAILED", "The navigation was baked, but %s could not be saved: %s." % [navigation_polygon.resource_path, error_string(polygon_save_error)])
		var result_2d := {"baked": _context.describe_node_path(region_2d), "kind": "2d", "polygons": navigation_polygon.get_polygon_count(), "vertices": navigation_polygon.get_vertices().size(), "created_resource": created_polygon}
		if navigation_polygon.get_polygon_count() == 0:
			result_2d["warning"] = "Nothing was baked. Give an \"outline\" of the walkable area, or put TileMap layers / collision polygons under the region."
		return result_2d
	return WingmanError.new("NOT_A_NAVIGATION_REGION", "%s is not a NavigationRegion3D or NavigationRegion2D." % _context.describe_node_path(region), "Add a NavigationRegion3D (or 2D) with add_node first, put the floor under it, then bake.")


func _is_resource_file(resource: Resource) -> bool:
	return resource.resource_path != "" and not resource.resource_path.contains("::")


## Makes the baked navigation an undo step, which also marks the scene as changed. A resource
## that is a file of its own is saved instead.
func _finish_baking(region: Node, property_name: String, previous_resource: Resource, baked_resource: Resource) -> Error:
	if previous_resource == baked_resource:
		return ResourceSaver.save(baked_resource)
	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Bake navigation", UndoRedo.MERGE_DISABLE, region)
	undo_redo.add_do_property(region, property_name, baked_resource)
	undo_redo.add_undo_property(region, property_name, previous_resource)
	undo_redo.commit_action()
	return OK


## A camera with a ready-made behavior. 2D: follow (smooth, follows its parent) or fixed.
## 3D: third_person (a spring arm behind the parent), top_down or side_view.
func _setup_camera(params: Dictionary) -> Variant:
	var parent: Variant = _context.find_node_to_change(String(params.get("parent_path", ".")))
	if parent is WingmanError:
		return parent
	var is_3d := parent is Node3D
	var default_preset := "third_person" if is_3d else "follow"
	var preset := String(params.get("preset", default_preset))
	var camera_name := String(params.get("name", "Camera"))
	var top_node: Node
	var created_nodes: Array[Node] = []
	var result := {"preset": preset}
	if preset == "follow" or preset == "fixed":
		if is_3d:
			return WingmanError.new("PRESET_NEEDS_2D", "The preset %s is for 2D scenes; the parent %s is a 3D node." % [preset, parent.name], "For 3D use third_person, top_down or side_view.")
		var camera_2d := Camera2D.new()
		camera_2d.name = camera_name
		camera_2d.position_smoothing_enabled = preset == "follow"
		camera_2d.position_smoothing_speed = float(params.get("smoothing", 6.0))
		if params.has("zoom"):
			camera_2d.zoom = Vector2.ONE * float(params["zoom"])
		if params.get("limits") is Array and (params["limits"] as Array).size() == 4:
			var limits: Array = params["limits"]
			camera_2d.limit_left = int(limits[0])
			camera_2d.limit_top = int(limits[1])
			camera_2d.limit_right = int(limits[2])
			camera_2d.limit_bottom = int(limits[3])
		top_node = camera_2d
		created_nodes = [camera_2d]
	elif preset == "third_person" or preset == "top_down" or preset == "side_view":
		if not is_3d:
			return WingmanError.new("PRESET_NEEDS_3D", "The preset %s is for 3D scenes; the parent %s is not a 3D node." % [preset, parent.name], "For 2D use follow or fixed.")
		var distance := float(params.get("distance", 5.0 if preset == "third_person" else 10.0))
		var camera_3d := Camera3D.new()
		camera_3d.fov = float(params.get("fov", 75.0))
		if preset == "third_person":
			var arm := SpringArm3D.new()
			arm.name = camera_name + "Arm"
			arm.spring_length = distance
			arm.position = Vector3(0, float(params.get("height", 1.6)), 0)
			arm.rotation_degrees = Vector3(-15, 0, 0)
			camera_3d.name = camera_name
			arm.add_child(camera_3d)
			top_node = arm
			created_nodes = [arm, camera_3d]
			result["note"] = "The arm turns with the parent. To let the player turn the camera, rotate the arm from a script."
		else:
			camera_3d.name = camera_name
			if preset == "top_down":
				camera_3d.position = Vector3(0, distance, 0)
				camera_3d.rotation_degrees = Vector3(-90, 0, 0)
			else:
				camera_3d.position = Vector3(0, float(params.get("height", 1.0)), distance)
			top_node = camera_3d
			created_nodes = [camera_3d]
	else:
		return WingmanError.new("INVALID_PRESET", "Unknown camera preset '%s'." % preset, "2D: follow, fixed. 3D: third_person, top_down, side_view.")
	var camera_node: Node = created_nodes[created_nodes.size() - 1]
	var active_property := "enabled" if camera_node is Camera2D else "current"
	camera_node.set(active_property, true)
	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Add %s camera" % preset, UndoRedo.MERGE_DISABLE, parent)
	# Only one camera shows the game, and an older one would keep that place.
	var switched_off: Array[String] = []
	var other_cameras: Array[Node] = []
	_collect_nodes_of_class(_context.get_edited_scene_root(), camera_node.get_class(), other_cameras)
	for other_camera in other_cameras:
		if other_camera.get(active_property) and other_camera.get_viewport() == parent.get_viewport() and _context.find_saving_problem(other_camera) == null:
			undo_redo.add_do_property(other_camera, active_property, false)
			undo_redo.add_undo_property(other_camera, active_property, true)
			switched_off.append(_context.describe_node_path(other_camera))
	_add_do_new_node(undo_redo, parent, top_node, created_nodes)
	undo_redo.commit_action()
	if not switched_off.is_empty():
		result["switched_off"] = switched_off
	result["added"] = _context.describe_node_path(camera_node)
	result["class"] = camera_node.get_class()
	return result


## A GridMap with a small MeshLibrary made from colored primitive meshes, filled with cells.
## Items come from "items", cells from "fills" (boxes of cells) and "cells" (single cells).
func _add_gridmap(params: Dictionary) -> Variant:
	var scene_root: Node = _context.get_edited_scene_root()
	var parent: Variant = _context.find_node_to_change(String(params.get("parent_path", ".")))
	if parent is WingmanError:
		return parent
	var cell_conversion := ValueCodec.from_json_value(params.get("cell_size", [2, 2, 2]), TYPE_VECTOR3)
	if not cell_conversion["ok"]:
		return WingmanError.new("INVALID_CELL_SIZE", String(cell_conversion["error"]))
	var cell_size: Vector3 = cell_conversion["value"]
	var item_definitions: Array = params.get("items", [{"name": "Block", "shape": "box", "color": "#8a8a8a"}])
	if item_definitions.is_empty():
		return WingmanError.new("NO_ITEMS", "items must hold at least one item.")
	var library := MeshLibrary.new()
	var item_names: Array[String] = []
	for item_index in item_definitions.size():
		var definition: Variant = item_definitions[item_index]
		if not definition is Dictionary:
			return WingmanError.new("INVALID_ITEM", "Item %d must be an object like {\"name\": \"Wall\", \"shape\": \"box\", \"color\": \"#888888\"}." % item_index)
		var shape_name := String(definition.get("shape", "box"))
		if not MESH_TYPES.has(shape_name):
			return WingmanError.new("INVALID_SHAPE", "Unknown mesh shape '%s'." % shape_name, "Use one of: %s." % ", ".join(MESH_TYPES.keys()))
		var mesh: PrimitiveMesh = ClassDB.instantiate(MESH_TYPES[shape_name])
		_apply_mesh_size(mesh, shape_name, cell_size)
		if definition.has("color"):
			var color_conversion := ValueCodec.from_json_value(definition["color"], TYPE_COLOR)
			if not color_conversion["ok"]:
				return WingmanError.new("INVALID_COLOR", String(color_conversion["error"]))
			var material := StandardMaterial3D.new()
			material.albedo_color = color_conversion["value"]
			mesh.material = material
		library.create_item(item_index)
		library.set_item_name(item_index, String(definition.get("name", "Item%d" % item_index)))
		library.set_item_mesh(item_index, mesh)
		if bool(definition.get("collision", true)):
			var collision_shape := BoxShape3D.new()
			collision_shape.size = cell_size
			library.set_item_shapes(item_index, [collision_shape, Transform3D.IDENTITY])
		item_names.append(library.get_item_name(item_index))

	var gridmap := GridMap.new()
	gridmap.name = String(params.get("name", "GridMap"))
	gridmap.mesh_library = library
	gridmap.cell_size = cell_size
	var cell_count := 0
	for fill: Variant in params.get("fills", []):
		if not fill is Dictionary:
			gridmap.free()
			return WingmanError.new("INVALID_FILL", "Each fill must be {\"from\": [x, y, z], \"to\": [x, y, z], \"item\": 0}.")
		var from_conversion := ValueCodec.from_json_value(fill.get("from"), TYPE_VECTOR3I)
		var to_conversion := ValueCodec.from_json_value(fill.get("to"), TYPE_VECTOR3I)
		if not from_conversion["ok"] or not to_conversion["ok"]:
			gridmap.free()
			return WingmanError.new("INVALID_FILL", "from and to must be [x, y, z] whole numbers.")
		var item := int(fill.get("item", 0))
		if item < 0 or item >= item_names.size():
			gridmap.free()
			return WingmanError.new("INVALID_ITEM", "Item %d does not exist; there are %d items (0 to %d)." % [item, item_names.size(), item_names.size() - 1])
		var from_cell: Vector3i = from_conversion["value"]
		var to_cell: Vector3i = to_conversion["value"]
		for x in range(mini(from_cell.x, to_cell.x), maxi(from_cell.x, to_cell.x) + 1):
			for y in range(mini(from_cell.y, to_cell.y), maxi(from_cell.y, to_cell.y) + 1):
				for z in range(mini(from_cell.z, to_cell.z), maxi(from_cell.z, to_cell.z) + 1):
					gridmap.set_cell_item(Vector3i(x, y, z), item)
					cell_count += 1
					if cell_count > MAXIMUM_GRIDMAP_CELLS:
						gridmap.free()
						return WingmanError.new("TOO_MANY_CELLS", "More than %d cells in one call." % MAXIMUM_GRIDMAP_CELLS, "Split the work in several calls or use smaller fills.")
	for cell: Variant in params.get("cells", []):
		if not cell is Dictionary:
			gridmap.free()
			return WingmanError.new("INVALID_CELL", "Each cell must be {\"position\": [x, y, z], \"item\": 0, \"orientation\": 0}.")
		var position_conversion := ValueCodec.from_json_value(cell.get("position"), TYPE_VECTOR3I)
		if not position_conversion["ok"]:
			gridmap.free()
			return WingmanError.new("INVALID_CELL", "position must be [x, y, z] whole numbers.")
		var cell_item := int(cell.get("item", 0))
		if cell_item < 0 or cell_item >= item_names.size():
			gridmap.free()
			return WingmanError.new("INVALID_ITEM", "Item %d does not exist; there are %d items (0 to %d)." % [cell_item, item_names.size(), item_names.size() - 1])
		gridmap.set_cell_item(position_conversion["value"], cell_item, int(cell.get("orientation", 0)))
		cell_count += 1
	if params.has("position"):
		var position_value := ValueCodec.from_json_value(params["position"], TYPE_VECTOR3)
		if not position_value["ok"]:
			gridmap.free()
			return WingmanError.new("INVALID_POSITION", String(position_value["error"]))
		gridmap.position = position_value["value"]
	_add_nodes_with_undo(parent, gridmap, [gridmap] as Array[Node], "Add GridMap")
	var result := {"added": _context.describe_node_path(gridmap), "class": "GridMap", "items": item_names, "cells": cell_count, "used_cells": gridmap.get_used_cells().size()}
	if not parent is Node3D:
		result["warning"] = "The parent is not a 3D node; a GridMap is only drawn under a Node3D."
	return result


func _apply_mesh_size(mesh: PrimitiveMesh, shape_name: String, size: Vector3) -> void:
	match shape_name:
		"box", "prism":
			mesh.set("size", size)
		"sphere":
			mesh.set("radius", size.x / 2.0)
			mesh.set("height", size.y)
		"capsule":
			mesh.set("radius", size.x / 2.0)
			mesh.set("height", maxf(size.y, size.x))
		"cylinder":
			mesh.set("top_radius", size.x / 2.0)
			mesh.set("bottom_radius", size.x / 2.0)
			mesh.set("height", size.y)
		"plane":
			mesh.set("size", Vector2(size.x, size.z))
		"quad":
			mesh.set("size", Vector2(size.x, size.y))
		"torus":
			mesh.set("outer_radius", size.x / 2.0)
			mesh.set("inner_radius", size.x / 4.0)


## A collision shape that matches the primitive mesh exactly.
func _make_collision_shape(mesh: PrimitiveMesh, shape_name: String, can_be_concave: bool) -> Shape3D:
	match shape_name:
		"box":
			var box_shape := BoxShape3D.new()
			box_shape.size = (mesh as BoxMesh).size
			return box_shape
		"sphere":
			var sphere_mesh := mesh as SphereMesh
			if is_equal_approx(sphere_mesh.height, sphere_mesh.radius * 2.0) and not sphere_mesh.is_hemisphere:
				var sphere_shape := SphereShape3D.new()
				sphere_shape.radius = sphere_mesh.radius
				return sphere_shape
		"capsule":
			var capsule_shape := CapsuleShape3D.new()
			capsule_shape.radius = (mesh as CapsuleMesh).radius
			capsule_shape.height = (mesh as CapsuleMesh).height
			return capsule_shape
		"cylinder":
			var cylinder_mesh := mesh as CylinderMesh
			if is_equal_approx(cylinder_mesh.top_radius, cylinder_mesh.bottom_radius):
				var cylinder_shape := CylinderShape3D.new()
				cylinder_shape.radius = cylinder_mesh.top_radius
				cylinder_shape.height = cylinder_mesh.height
				return cylinder_shape
	return mesh.create_trimesh_shape() if can_be_concave else mesh.create_convex_shape()


func _describe_shape(shape: Shape3D) -> String:
	if shape is BoxShape3D:
		return "BoxShape3D size %s" % shape.size
	if shape is SphereShape3D:
		return "SphereShape3D radius %s" % shape.radius
	return shape.get_class()


func _add_nodes_with_undo(parent: Node, top_node: Node, created_nodes: Array[Node], action_name: String) -> void:
	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action(action_name, UndoRedo.MERGE_DISABLE, parent)
	_add_do_new_node(undo_redo, parent, top_node, created_nodes)
	undo_redo.commit_action()


## Adds the "do" and "undo" steps for a new node (and the new nodes inside it).
func _add_do_new_node(undo_redo: EditorUndoRedoManager, parent: Node, top_node: Node, created_nodes: Array[Node]) -> void:
	var scene_root: Node = _context.get_edited_scene_root()
	undo_redo.add_do_method(parent, "add_child", top_node, true)
	for created_node in created_nodes:
		undo_redo.add_do_property(created_node, "owner", scene_root)
	undo_redo.add_do_reference(top_node)
	undo_redo.add_undo_method(parent, "remove_child", top_node)


func _local_rectangle_of(canvas_item: CanvasItem) -> Variant:
	if canvas_item is Control:
		return Rect2(Vector2.ZERO, (canvas_item as Control).size)
	if canvas_item is Sprite2D:
		var sprite: Sprite2D = canvas_item
		return sprite.get_rect() if sprite.texture != null else null
	if canvas_item is CollisionShape2D:
		var collision: CollisionShape2D = canvas_item
		return collision.shape.get_rect() if collision.shape != null else null
	if canvas_item is Polygon2D:
		var polygon: PackedVector2Array = (canvas_item as Polygon2D).polygon
		if polygon.is_empty():
			return null
		var polygon_rectangle := Rect2(polygon[0], Vector2.ZERO)
		for point in polygon:
			polygon_rectangle = polygon_rectangle.expand(point)
		polygon_rectangle.position += (canvas_item as Polygon2D).offset
		return polygon_rectangle
	if canvas_item is TileMapLayer:
		var layer: TileMapLayer = canvas_item
		var used_cells := layer.get_used_rect()
		if used_cells.size == Vector2i.ZERO or layer.tile_set == null:
			return null
		var tile_size := Vector2(layer.tile_set.tile_size)
		if layer.tile_set.tile_shape != TileSet.TILE_SHAPE_SQUARE:
			# Isometric and hexagonal rows are shifted, so the corner cells are not the edges.
			var cells_rectangle := Rect2(layer.map_to_local(layer.get_used_cells()[0]), Vector2.ZERO)
			for cell in layer.get_used_cells():
				cells_rectangle = cells_rectangle.expand(layer.map_to_local(cell))
			return cells_rectangle.grow_individual(tile_size.x / 2.0, tile_size.y / 2.0, tile_size.x / 2.0, tile_size.y / 2.0)
		return Rect2(layer.map_to_local(used_cells.position) - tile_size / 2.0, Vector2(used_cells.size) * tile_size)
	return null


func _collect_mesh_instances(node: Node, found_nodes: Array[Node]) -> void:
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		found_nodes.append(node)
	for child in node.get_children():
		_collect_mesh_instances(child, found_nodes)


func _collect_nodes_of_class(node: Node, class_name_text: String, found_nodes: Array[Node]) -> void:
	if node.is_class(class_name_text):
		found_nodes.append(node)
	for child in node.get_children():
		_collect_nodes_of_class(child, class_name_text, found_nodes)


## Only a node that can be changed here: not one inside an instanced scene.
func _find_first_of_class(node: Node, class_name_text: String) -> Node:
	var found_nodes: Array[Node] = []
	_collect_nodes_of_class(node, class_name_text, found_nodes)
	for found_node in found_nodes:
		if _context.find_saving_problem(found_node) == null:
			return found_node
	return null


func _vector_to_array(vector: Vector3) -> Array:
	return [snappedf(vector.x, 0.001), snappedf(vector.y, 0.001), snappedf(vector.z, 0.001)]
