# SPDX-License-Identifier: MPL-2.0
"""Renders the glass of the live wallpaper: Blender 5.2 LTS, Cycles, OptiX.

blender --background --factory-startup --python scene.py -- --look graphite --frames 0:720 --height 720 --out DIR
Writes linear EXR with alpha; finish.py adds the ground, the glow and the dither.
"""

import argparse
import math
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import bpy  # noqa: E402
import numpy as np  # noqa: E402

import looks  # noqa: E402
import shape  # noqa: E402

CAM = 7.0


def script(tree, name):
    node = tree.nodes.new("ShaderNodeScript")
    node.mode = "EXTERNAL"
    node.filepath = os.path.join(HERE, "shaders", name + ".osl")
    if not node.outputs:
        raise SystemExit(f"{name}.osl did not compile")
    return node


def material(name, shader):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    tree = mat.node_tree
    tree.nodes.clear()
    node, out = script(tree, shader), tree.nodes.new("ShaderNodeOutputMaterial")
    tree.links.new(node.outputs[0], out.inputs["Surface"])
    return mat, node


def solid(name, data, mat, parent):
    points, normals, quads, horn = data
    me = bpy.data.meshes.new(name)
    me.from_pydata(points.tolist(), [], quads.tolist())
    me.polygons.foreach_set("use_smooth", np.ones(len(me.polygons), bool))
    me.update()
    flat = np.empty(len(me.polygons) * 3)
    me.polygons.foreach_get("normal", flat)
    first = np.array(quads)[:, 0]
    if (flat.reshape(-1, 3) * normals[first]).sum(1).mean() < 0:
        me.flip_normals()
    me.normals_split_custom_set_from_vertices(normals.tolist())
    me.attributes.new("horn", "FLOAT", "POINT").data.foreach_set("value", horn)
    me.materials.append(mat)
    ob = bpy.data.objects.new(name, me)
    ob.parent = parent
    bpy.context.collection.objects.link(ob)
    return ob


def plane(mat, z):
    bpy.ops.mesh.primitive_plane_add(size=60, location=(0, 0, z))
    bpy.context.object.data.materials.append(mat)
    return bpy.context.object


def build(args):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    sc = bpy.context.scene
    prefs = bpy.context.preferences.addons["cycles"].preferences
    prefs.compute_device_type = "OPTIX"
    prefs.refresh_devices()
    for d in prefs.devices:
        d.use = d.type == "OPTIX"
    sc.render.engine = "CYCLES"
    cy = sc.cycles
    cy.device = "GPU"
    cy.shading_system = True
    cy.samples = args.samples
    cy.use_adaptive_sampling = False
    cy.use_denoising = args.denoise
    if args.denoise:
        cy.denoiser = "OPENIMAGEDENOISE"
        cy.denoising_input_passes = "RGB_ALBEDO_NORMAL"
    cy.max_bounces = cy.transmission_bounces = cy.glossy_bounces = cy.transparent_max_bounces = 14
    cy.sample_clamp_indirect = 0
    cy.sample_clamp_direct = 0
    cy.blur_glossy = 0
    cy.caustics_reflective = cy.caustics_refractive = True
    cy.pixel_filter_type = "BLACKMAN_HARRIS"
    # The open shutter carries the wavelength (shaders/spectrum.h): nothing may move in it.
    sc.render.use_motion_blur = True
    sc.render.motion_blur_shutter = 1e-5
    for p in sc.render.motion_blur_shutter_curve.curves[0].points:
        p.location.y = 1.0
        p.handle_type = "VECTOR"
    sc.render.motion_blur_shutter_curve.update()
    sc.render.film_transparent = True
    cy.film_transparent_glass = False
    sc.render.resolution_x, sc.render.resolution_y = args.height * 16 // 9, args.height
    sc.render.resolution_percentage = 100
    sc.render.use_persistent_data = True
    sc.view_settings.view_transform = "Raw"
    im = sc.render.image_settings
    im.file_format, im.color_mode, im.color_depth, im.exr_codec = "OPEN_EXR", "RGBA", "16", "ZIP"

    cam = bpy.data.objects.new("camera", bpy.data.cameras.new("camera"))
    bpy.context.collection.objects.link(cam)
    sc.camera = cam
    cam.location.z = CAM
    wide = 16 / 9 / looks.RADIUS  # width of the picture at the mark, in moon radii
    cam.data.sensor_width = 36
    cam.data.lens = 36 * CAM / wide
    cam.data.shift_x = 0.5 - looks.PLACE[0]
    cam.data.shift_y = (looks.PLACE[1] - 0.5) * 9 / 16

    pivot = bpy.data.objects.new("mark", None)
    bpy.context.collection.objects.link(pivot)
    pivot.rotation_mode = "YXZ"
    mat, glass = material("glass", "glass")
    horn = mat.node_tree.nodes.new("ShaderNodeAttribute")  # asked from the shader itself it is 0 on the card
    horn.attribute_name = "horn"
    mat.node_tree.links.new(horn.outputs["Fac"], glass.inputs["Horn"])
    for name, data in shape.build(args.step).items():
        solid(name, data, mat, pivot)
    nodes = {"glass": glass}
    if args.rays:
        for ob in pivot.children:
            ob.visible_camera = False
        mat = bpy.data.materials.new("wall")
        mat.use_nodes = True
        wall = next(n for n in mat.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
        wall.inputs["Base Color"].default_value = (1, 1, 1, 1)
        wall.inputs["Specular IOR Level"].default_value = 0
        plane(mat, looks.WALL_Z)
        ball, nodes["lamp"] = material("lamp", "lamp")
    else:
        mat, nodes["ground"] = material("ground", "ground")
        ob = plane(mat, looks.GROUND_Z)
        ob.visible_camera = ob.visible_shadow = False
        ball, nodes["studio"] = material("studio", "studio")
    ball.cycles.emission_sampling = "NONE"  # glass finds the lights by itself
    bpy.ops.mesh.primitive_uv_sphere_add(segments=64, ring_count=32, radius=500)
    ob = bpy.context.object
    ob.data.materials.append(ball)
    ob.visible_camera = ob.visible_shadow = False
    return sc, pivot, nodes


def put(node, values):
    for key, v in values.items():
        node.inputs[key].default_value = (*v, 1.0) if node.inputs[key].type == "RGBA" and len(v) == 3 else v


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--look", default="graphite", choices=looks.LOOKS)
    ap.add_argument("--frames", default="0:1", help="first:end[:step], of looks.FRAMES")
    ap.add_argument("--height", type=int, default=1080)
    ap.add_argument("--samples", type=int, default=256)
    ap.add_argument("--step", type=float, default=0.006, help="grid of the mesh, in moon radii")
    ap.add_argument("--denoise", action="store_true")
    ap.add_argument("--rays", action="store_true", help="the pass of light thrown on the ground")
    ap.add_argument("--out", required=True)
    args = ap.parse_args(sys.argv[sys.argv.index("--") + 1 :])
    sc, pivot, nodes = build(args)
    os.makedirs(args.out, exist_ok=True)
    for f in range(*map(int, args.frames.split(":"))):
        path = os.path.join(args.out, f"{f:04d}.exr")
        if os.path.exists(path):
            continue
        state = looks.at(args.look, f / looks.FRAMES)
        pivot.rotation_euler = state["turn"]
        for name, node in nodes.items():
            put(node, state[name])
        sc.render.filepath = path + ".part.exr"
        began = time.time()
        bpy.ops.render.render(write_still=True)
        os.replace(path + ".part.exr", path)
        print(f"frame {f} {time.time() - began:.2f}s", flush=True)


main()
