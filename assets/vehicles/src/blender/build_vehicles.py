"""越野狂飙 Dirt Rally —— 新载具模型构建脚本（Blender）。

用法（仓库根目录执行）::

    "D:\\Steam\\steamapps\\common\\Blender\\blender.exe" --background \
        --python assets/vehicles/src/blender/build_vehicles.py

产出：
    assets/vehicles/src/blend/<Name>.blend   Blender 源文件（跟 assets/cars/src/blend 一个约定）
    assets/vehicles/src/obj/<Name>.obj       交换格式（+ 同名 .mtl）
    assets/vehicles/src/preview/<Name>.png    预览渲染（自检用）
    assets/vehicles/<Name>.glb               游戏直接导入的模型

坐标约定（Blender 原生）：
    +X = 车右，+Y = 车头，+Z = 向上，地面 z = 0。

为什么车头朝 +Y：Blender 的 glTF 导出把 Z-up 转成 Y-up 时用的是
(x, y, z)_blender -> (x, z, -y)_gltf，所以 Blender 的 +Y 会变成 glTF 的 -Z，
正好是游戏里车头的方向（车头 -Z，见 scripts/gen/car_model.gd）。
.obj 导出用同样的轴向设置，两个格式在游戏里的朝向一致。

材质命名里带 "light" 的，游戏会自动给它加自发光
（CarModel._make_lights_glow 按材质名匹配）。
"""

import bpy
import bmesh
import math
import os
from mathutils import Vector

# ---------------------------------------------------------------- 路径

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))


def find_repo_root(start: str) -> str:
    """向上找带 project.godot 的目录 = 仓库根。"""
    cur = start
    for _ in range(8):
        if os.path.isfile(os.path.join(cur, "project.godot")):
            return cur
        cur = os.path.dirname(cur)
    raise RuntimeError("找不到仓库根（project.godot）")


ROOT = find_repo_root(SCRIPT_DIR)
VEH_DIR = os.path.join(ROOT, "assets", "vehicles")
BLEND_DIR = os.path.join(VEH_DIR, "src", "blend")
OBJ_DIR = os.path.join(VEH_DIR, "src", "obj")
PREVIEW_DIR = os.path.join(VEH_DIR, "src", "preview")
for d in (BLEND_DIR, OBJ_DIR, PREVIEW_DIR):
    os.makedirs(d, exist_ok=True)


# ---------------------------------------------------------------- 材质

def _bsdf(mat):
    for n in mat.node_tree.nodes:
        if n.type == "BSDF_PRINCIPLED":
            return n
    raise RuntimeError("材质里没有 Principled BSDF")


def _set_input(bsdf, names, value):
    """Principled 的插口名在 4.x 改过（Emission -> Emission Color 等），逐个试。"""
    for name in names:
        if name in bsdf.inputs:
            bsdf.inputs[name].default_value = value
            return True
    return False


def make_material(name, color, roughness=0.55, metallic=0.0,
                  emission=None, emission_strength=0.0, alpha=1.0):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    # Workbench 渲染（预览图）认的是 diffuse_color，不是节点里的 Base Color，
    # 不设的话预览图全是灰模，看不出配色。
    mat.diffuse_color = (color[0], color[1], color[2], alpha)
    bsdf = _bsdf(mat)
    bsdf.inputs["Base Color"].default_value = (color[0], color[1], color[2], 1.0)
    bsdf.inputs["Roughness"].default_value = roughness
    bsdf.inputs["Metallic"].default_value = metallic
    if emission is not None:
        _set_input(bsdf, ["Emission Color", "Emission"], (emission[0], emission[1], emission[2], 1.0))
        _set_input(bsdf, ["Emission Strength"], emission_strength)
    if alpha < 1.0:
        bsdf.inputs["Alpha"].default_value = alpha
        # Blender 4.2+ 用 surface_render_method，老版本用 blend_method
        for attr, val in (("surface_render_method", "BLENDED"), ("blend_method", "BLEND")):
            try:
                setattr(mat, attr, val)
            except (AttributeError, TypeError):
                pass
    return mat


# ---------------------------------------------------------------- 几何工具

def recalc_normals(obj):
    """统一朝外法线：profile 的绕序不定，靠这一步兜底。"""
    bpy.ops.object.select_all(action="DESELECT")
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.mesh.normals_make_consistent(inside=False)
    bpy.ops.object.mode_set(mode="OBJECT")
    obj.select_set(False)


def add_mesh_obj(name, verts, faces, mat=None):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(verts, [], faces)
    mesh.validate()
    mesh.update()
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.collection.objects.link(obj)
    if mat is not None:
        obj.data.materials.append(mat)
    return obj


def prism(name, profile, width, mat, x_center=0.0):
    """把侧视轮廓（(y, z) 列表）沿 X 拉成一个棱柱。

    车体的造型全靠这个：侧视图一条折线，拉出厚度。
    比堆盒子准得多 —— 引擎盖的斜坡、前挡风的倾角都是轮廓上的两点连线。
    """
    n = len(profile)
    hw = width * 0.5
    bm = bmesh.new()
    left = [bm.verts.new((x_center - hw, y, z)) for (y, z) in profile]
    right = [bm.verts.new((x_center + hw, y, z)) for (y, z) in profile]
    for i in range(n):
        j = (i + 1) % n
        bm.faces.new((left[i], left[j], right[j], right[i]))
    bm.faces.new(list(reversed(left)))
    bm.faces.new(right)
    bm.normal_update()
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.collection.objects.link(obj)
    if mat is not None:
        obj.data.materials.append(mat)
    recalc_normals(obj)
    return obj


def box(name, center, size, mat=None, bevel=0.0, segments=1):
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=center)
    obj = bpy.context.object
    obj.name = name
    obj.scale = (size[0], size[1], size[2])
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    if mat is not None:
        obj.data.materials.append(mat)
    if bevel > 0.0:
        mod = obj.modifiers.new("Bevel", "BEVEL")
        mod.width = bevel
        mod.segments = segments
        mod.limit_method = "ANGLE"
    return obj


def cylinder(name, center, radius, depth, mat=None, axis="Z", verts=16, bevel=0.0):
    bpy.ops.mesh.primitive_cylinder_add(
        vertices=verts, radius=radius, depth=depth,
        end_fill_type="NGON", location=center)
    obj = bpy.context.object
    obj.name = name
    if axis == "X":
        obj.rotation_euler = (0.0, math.radians(90.0), 0.0)
    elif axis == "Y":
        obj.rotation_euler = (math.radians(90.0), 0.0, 0.0)
    bpy.ops.object.transform_apply(location=False, rotation=True, scale=True)
    if mat is not None:
        obj.data.materials.append(mat)
    if bevel > 0.0:
        mod = obj.modifiers.new("Bevel", "BEVEL")
        mod.width = bevel
        mod.segments = 1
        mod.limit_method = "ANGLE"
    return obj


def quad(name, p0, p1, p2, p3, mat=None, offset=(0.0, 0.0, 0.0)):
    """一块玻璃 / 一个灯面：四个点直接给。offset 沿法线外推一点，避免跟车体贴面闪烁。

    法线方向会自动掰到**朝车外**：玻璃面片的顶点绕序随手写的话，
    法线很容易朝里 —— 引擎里有背面剔除的话，这块玻璃就凭空消失了
    （Blender 的 Workbench 预览两面都画，看不出来）。
    """
    o = Vector(offset)
    pts = [Vector(p0) + o, Vector(p1) + o, Vector(p2) + o, Vector(p3) + o]
    normal = (pts[1] - pts[0]).cross(pts[2] - pts[1])
    centroid = (pts[0] + pts[1] + pts[2] + pts[3]) * 0.25
    # 以车身中部为参照：面片中心离参照点的方向就是它该朝的方向
    if normal.dot(centroid - Vector((0.0, 0.0, 0.6))) < 0.0:
        pts.reverse()
    verts = [tuple(p) for p in pts]
    return add_mesh_obj(name, verts, [(0, 1, 2, 3)], mat)


def side_panel(name, poly_yz, x, mat=None):
    """侧视轮廓的一块平面玻璃，贴在 x = 常数的那一侧车皮上。

    顶点绕序决定法线朝里还是朝外 —— 朝里的话在引擎里看到的是背面，
    玻璃就「消失」了。所以这里显式把法线掰到远离车身中心的一侧。
    """
    verts = [(x, y, z) for (y, z) in poly_yz]
    # 用鞋带公式看法线在 x 上的朝向
    area2 = 0.0
    for i in range(len(verts)):
        y0, z0 = verts[i][1], verts[i][2]
        y1, z1 = verts[(i + 1) % len(verts)][1], verts[(i + 1) % len(verts)][2]
        area2 += y0 * z1 - y1 * z0
    if area2 * x < 0.0:
        verts.reverse()
    n = len(verts)
    return add_mesh_obj(name, verts, [tuple(range(n))], mat)


def join_objects(objs, name):
    """把若干零件合成一个对象，材质槽合并（轮胎 / 轮毂要在一个网格的两个 surface 里）。"""
    objs = [o for o in objs if o is not None]
    bpy.ops.object.select_all(action="DESELECT")
    for o in objs:
        o.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]
    bpy.ops.object.join()
    obj = bpy.context.view_layer.objects.active
    obj.name = name
    obj.select_set(False)
    return obj


def make_wheel(name, radius, width, tire_mat, rim_mat, location):
    """一个轮子：轮胎（圆柱）+ 轮毂（圆柱 + 轮心盖）。轴向沿 X。"""
    tire = cylinder(name + "_Tire", (0, 0, 0), radius, width, tire_mat, axis="X", verts=16)
    rim = cylinder(name + "_Rim", (0, 0, 0), radius * 0.58, width * 0.96, rim_mat, axis="X", verts=12)
    hub = cylinder(name + "_Hub", (0, 0, 0), radius * 0.20, width * 1.04, rim_mat, axis="X", verts=10)
    wheel = join_objects([tire, rim, hub], name)
    wheel.location = location
    return wheel


def add_wheels(prefix, positions, radius, width, tire_mat, rim_mat):
    """轮子：先做一个，其余复制对象共享网格数据。

    positions: [(名字, 位置), ...]。名字里带 "Wheel" 的话，游戏那边
    （CarModel._collect）会自动把它当成轮子而不是车身 —— 所以名字是有意义的，
    不是随便起的。

    车头 -Z 时左侧是 -X：FL = 前左，FR = 前右，RL = 后左，RR = 后右。
    """
    proto = make_wheel(prefix + "_" + positions[0][0], radius, width, tire_mat, rim_mat,
                       positions[0][1])
    out = [proto]
    for name, pos in positions[1:]:
        dup = proto.copy()          # 复制对象，网格数据共享
        dup.name = prefix + "_" + name
        bpy.context.collection.objects.link(dup)
        dup.location = pos
        out.append(dup)
    return out


# ---------------------------------------------------------------- 导出

def export_vehicle(name, preview_cam_target=(0.0, 0.0, 0.9), preview_cam_loc=(4.6, 5.2, 2.6),
                   preview_res=(960, 540)):
    blend_path = os.path.join(BLEND_DIR, name + ".blend")
    obj_path = os.path.join(OBJ_DIR, name + ".obj")
    glb_path = os.path.join(VEH_DIR, name + ".glb")

    # 不留 .blend1 备份：Blender 默认给每个保存文件配一份备份，
    # 这些备份会跟着进仓库（assets/vehicles/ 是整目录未跟踪的）。
    bpy.context.preferences.filepaths.save_version = 0
    bpy.ops.wm.save_as_mainfile(filepath=blend_path)

    bpy.ops.object.select_all(action="SELECT")
    bpy.ops.wm.obj_export(
        filepath=obj_path,
        export_selected_objects=True,
        apply_modifiers=True,
        export_materials=True,
        forward_axis="NEGATIVE_Z",
        up_axis="Y",
    )

    bpy.ops.export_scene.gltf(
        filepath=glb_path,
        export_format="GLB",
        export_apply=True,
        export_yup=True,
        export_materials="EXPORT",
    )

    render_preview(name, preview_cam_target, preview_cam_loc, preview_res)
    print("[vehicles] 已导出 %s" % name)


def render_preview(name, target, cam_loc, res):
    scene = bpy.context.scene
    scene.render.engine = "BLENDER_WORKBENCH"
    scene.render.resolution_x, scene.render.resolution_y = res
    scene.render.film_transparent = False
    scene.world = bpy.data.worlds.new("W")
    scene.world.color = (0.42, 0.46, 0.52)
    # Workbench 默认只显示灰模，这里改成按材质上色，预览才看得出配色
    scene.display.shading.light = "STUDIO"
    scene.display.shading.color_type = "MATERIAL"
    scene.display.shading.show_cavity = True
    scene.display.shading.cavity_type = "BOTH"

    cam_data = bpy.data.cameras.new("PreviewCam")
    cam = bpy.data.objects.new("PreviewCam", cam_data)
    bpy.context.collection.objects.link(cam)
    cam.location = cam_loc
    direction = Vector(cam.location) - Vector(target)
    cam.rotation_euler = direction.to_track_quat("Z", "Y").to_euler()
    scene.camera = cam

    scene.render.filepath = os.path.join(PREVIEW_DIR, name + ".png")
    bpy.ops.render.render(write_still=True)
    bpy.data.objects.remove(cam, do_unlink=True)


def reset_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)


# ================================================================ 载具

def build_pickup():
    """越野皮卡：短货斗 + 防滚架 + 沙黄色涂装。

    整车长 4.2 m —— 比场上那些车略长一点，CarModel 会按车长归一到 3.90 m，
    归一后是一台紧凑的小皮卡，正好当玩家车开。
    """
    reset_scene()
    paint = make_material("Pickup_Paint", (0.78, 0.55, 0.20), roughness=0.62)
    dark = make_material("Pickup_Trim", (0.14, 0.15, 0.16), roughness=0.75)
    metal = make_material("Pickup_Metal", (0.36, 0.37, 0.40), roughness=0.42, metallic=0.6)
    glass = make_material("Pickup_Glass", (0.16, 0.24, 0.31), roughness=0.10)
    tire = make_material("Pickup_Tire", (0.055, 0.055, 0.06), roughness=0.92)
    rim = make_material("Pickup_Rim", (0.62, 0.64, 0.68), roughness=0.35, metallic=0.7)
    head = make_material("Pickup_Headlight", (1.0, 0.95, 0.80), roughness=0.2,
                         emission=(1.0, 0.92, 0.72), emission_strength=2.2)
    tail = make_material("Pickup_Taillight", (0.72, 0.10, 0.06), roughness=0.25,
                         emission=(1.0, 0.14, 0.07), emission_strength=1.6)

    # 下车身：从前保险杠到货斗地板，侧视一条折线
    prism("Body", [
        (2.12, 0.34), (2.12, 0.72), (2.00, 0.86), (1.05, 0.98),
        (1.05, 0.92), (-1.10, 0.92), (-2.02, 0.86), (-2.10, 0.40), (-2.06, 0.32),
    ], 1.68, paint)

    # 驾驶舱：前挡风斜着往上，尾部斜着下来
    prism("Cab", [
        (1.02, 0.92), (1.02, 1.06), (0.38, 1.58),
        (-0.62, 1.62), (-1.08, 1.16), (-1.08, 0.92),
    ], 1.58, paint)

    # 货斗：两侧板 + 尾门（车身上面是空的，才像皮卡不是面包车）
    box("BedSideL", (0.79, -1.57, 1.02), (0.10, 0.90, 0.28), paint)
    box("BedSideR", (-0.79, -1.57, 1.02), (0.10, 0.90, 0.28), paint)
    box("Tailgate", (0.0, -2.04, 1.03), (1.66, 0.10, 0.30), paint)

    box("BumperFront", (0.0, 2.06, 0.48), (1.70, 0.14, 0.28), dark, bevel=0.03)
    box("BumperRear", (0.0, -2.08, 0.50), (1.70, 0.12, 0.24), dark, bevel=0.03)
    box("Grille", (0.0, 2.11, 0.74), (1.30, 0.06, 0.22), dark)
    box("HeadlightL", (0.60, 2.10, 0.76), (0.32, 0.08, 0.15), head)
    box("HeadlightR", (-0.60, 2.10, 0.76), (0.32, 0.08, 0.15), head)
    box("TaillightL", (0.64, -2.09, 0.70), (0.22, 0.06, 0.17), tail)
    box("TaillightR", (-0.64, -2.09, 0.70), (0.22, 0.06, 0.17), tail)
    box("SkidPlate", (0.0, 2.00, 0.30), (1.20, 0.30, 0.10), metal)

    # 防滚架：两根立柱 + 一根横梁
    for sx in (0.70, -0.70):
        box("RollBarPostF", (sx, -1.22, 1.39), (0.08, 0.08, 0.46), metal)
        box("RollBarPostR", (sx, -1.92, 1.39), (0.08, 0.08, 0.46), metal)
        box("RollBarRail", (sx, -1.57, 1.62), (0.08, 0.78, 0.08), metal)
    box("RollBarCross", (0.0, -1.92, 1.62), (1.48, 0.08, 0.08), metal)

    # 备胎立在货斗前挡板上（不是躺在地板上）：
    # 追尾视角下它就在镜头正前方，太大太抢眼，只露个上半截刚好。
    cylinder("SpareTire", (0.0, -1.32, 1.05), 0.22, 0.18, tire, axis="Y", verts=14)

    # 后视镜：支杆要够到车皮（驾驶舱半宽 0.79），不然镜子悬在半空
    for sx in (0.92, -0.92):
        box("MirrorStalk", (sx * 0.93, 0.86, 1.18), (0.14, 0.05, 0.04), dark)
        box("MirrorHead", (sx, 0.86, 1.28), (0.05, 0.16, 0.13), dark)

    # 轮眉：贴在车皮外侧的挡泥板，四个轮子各一块
    for sx in (0.86, -0.86):
        for wy in (1.28, -1.18):
            box("Fender", (sx, wy, 0.40), (0.06, 0.86, 0.34), paint)

    # 玻璃：前挡风 + 后窗 + 两侧窗
    quad("Windshield",
         (-0.72, 1.02, 1.06), (0.72, 1.02, 1.06), (0.70, 0.40, 1.55), (-0.70, 0.40, 1.55),
         glass, offset=(0.0, 0.012, 0.014))
    quad("RearWindow",
         (-0.66, -0.62, 1.62), (0.66, -0.62, 1.62), (0.70, -1.08, 1.16), (-0.70, -1.08, 1.16),
         glass, offset=(0.0, -0.010, 0.012))
    win = [(0.80, 1.08), (0.36, 1.52), (-0.56, 1.56), (-0.98, 1.16)]
    side_panel("WindowL", win, 0.795, glass)
    side_panel("WindowR", win, -0.795, glass)

    add_wheels("Wheel", [
        ("FL", (-0.80, 1.28, 0.36)), ("FR", (0.80, 1.28, 0.36)),
        ("RL", (-0.80, -1.18, 0.36)), ("RR", (0.80, -1.18, 0.36)),
    ], 0.36, 0.28, tire, rim)

    export_vehicle("RallyPickup", preview_cam_target=(0.0, 0.0, 0.85),
                   preview_cam_loc=(4.4, 5.0, 2.4))


def build_van():
    """补给厢式车：车顶行李架 + 顶灯排 + 前保险杠杠。

    车长 4.8 m，比场上那些车长，CarModel 归一后会缩成 3.90 m 的小面包车 ——
    当玩家车开没问题，当路障用也合适。
    """
    reset_scene()
    paint = make_material("Van_Paint", (0.82, 0.82, 0.79), roughness=0.55)
    dark = make_material("Van_Trim", (0.13, 0.14, 0.15), roughness=0.75)
    metal = make_material("Van_Metal", (0.42, 0.43, 0.46), roughness=0.4, metallic=0.65)
    glass = make_material("Van_Glass", (0.16, 0.24, 0.31), roughness=0.10)
    tire = make_material("Van_Tire", (0.055, 0.055, 0.06), roughness=0.92)
    rim = make_material("Van_Rim", (0.58, 0.60, 0.64), roughness=0.35, metallic=0.7)
    head = make_material("Van_Headlight", (1.0, 0.95, 0.80), roughness=0.2,
                         emission=(1.0, 0.92, 0.72), emission_strength=2.2)
    tail = make_material("Van_Taillight", (0.72, 0.10, 0.06), roughness=0.25,
                         emission=(1.0, 0.14, 0.07), emission_strength=1.6)
    beacon = make_material("Van_BeaconLight", (1.0, 0.72, 0.15), roughness=0.2,
                           emission=(1.0, 0.65, 0.10), emission_strength=2.6)

    prism("Body", [
        (2.42, 0.36), (2.42, 0.82), (2.26, 1.02), (1.42, 1.16),
        (0.28, 2.20), (-2.24, 2.26), (-2.40, 2.00), (-2.42, 0.44), (-2.36, 0.34),
    ], 1.86, paint)

    box("BumperFront", (0.0, 2.44, 0.50), (1.88, 0.14, 0.30), dark, bevel=0.03)
    box("BumperRear", (0.0, -2.42, 0.52), (1.88, 0.12, 0.26), dark, bevel=0.03)
    box("Grille", (0.0, 2.42, 0.80), (1.34, 0.06, 0.24), dark)
    box("HeadlightL", (0.66, 2.40, 0.82), (0.30, 0.08, 0.16), head)
    box("HeadlightR", (-0.66, 2.40, 0.82), (0.30, 0.08, 0.16), head)
    box("TaillightL", (0.74, -2.42, 0.80), (0.20, 0.06, 0.26), tail)
    box("TaillightR", (-0.74, -2.42, 0.80), (0.20, 0.06, 0.26), tail)

    # 前保险杠杠（bull bar）：三根竖条 + 两根横条
    for sx in (-0.62, 0.0, 0.62):
        box("BullBarPost", (sx, 2.52, 0.76), (0.08, 0.08, 0.86), metal)
    for z in (0.38, 1.12):
        box("BullBarRail", (0.0, 2.52, z), (1.44, 0.08, 0.08), metal)

    # 车顶行李架 + 货箱 + 顶灯排
    # 架子不能超出车顶：车顶从 y=0.28（前挡风顶）到 y=-2.24
    for sx in (0.56, -0.56):
        box("RackRail", (sx, -0.95, 2.30), (0.07, 2.30, 0.07), metal)
    for y in (-1.90, -0.90, 0.02):
        box("RackCross", (0.0, y, 2.30), (1.20, 0.07, 0.07), metal)
    box("CrateA", (0.30, -1.40, 2.52), (0.62, 0.80, 0.36), dark, bevel=0.02)
    box("CrateB", (-0.32, -1.30, 2.50), (0.52, 0.62, 0.32), dark, bevel=0.02)
    cylinder("JerryCan", (0.0, -0.35, 2.47), 0.16, 0.42, dark, axis="X", verts=10)
    box("LightBarBase", (0.0, 0.05, 2.27), (1.10, 0.20, 0.10), dark)
    for i in range(4):
        box("LightBarLamp%d" % i, (-0.42 + i * 0.28, 0.05, 2.35), (0.22, 0.16, 0.08), beacon)

    # 侧窗：驾驶室一块 + 货厢一块
    cab_win = [(1.30, 1.22), (0.36, 2.06), (-0.30, 2.10), (-0.30, 1.22)]
    side_panel("WindowCabL", cab_win, 0.945, glass)
    side_panel("WindowCabR", cab_win, -0.945, glass)
    cargo_win = [(-0.20, 1.55), (-1.10, 1.58), (-1.10, 2.00), (-0.20, 1.97)]
    side_panel("WindowCargoL", cargo_win, 0.945, glass)
    side_panel("WindowCargoR", cargo_win, -0.945, glass)
    quad("Windshield",
         (-0.80, 1.42, 1.16), (0.80, 1.42, 1.16), (0.76, 0.30, 2.16), (-0.76, 0.30, 2.16),
         glass, offset=(0.0, 0.016, 0.018))

    # 侧门缝 + 后门缝
    box("DoorSeamL", (0.936, -0.18, 1.10), (0.02, 0.04, 1.40), dark)
    box("DoorSeamR", (-0.936, -0.18, 1.10), (0.02, 0.04, 1.40), dark)
    box("RearDoorSeam", (0.0, -2.41, 1.20), (0.04, 0.02, 1.50), dark)

    add_wheels("Wheel", [
        ("FL", (-0.86, 1.55, 0.40)), ("FR", (0.86, 1.55, 0.40)),
        ("RL", (-0.86, -1.40, 0.40)), ("RR", (0.86, -1.40, 0.40)),
    ], 0.40, 0.30, tire, rim)

    export_vehicle("SupportVan", preview_cam_target=(0.0, 0.0, 1.05),
                   preview_cam_loc=(4.8, 5.6, 2.8))


def build_tanker():
    """油罐卡车：驾驶室 + 罐体 + 后双胎。

    这台是**路障**用的（当玩家车开太大了，AI 的走线和物理都是按小车调的）。
    7 m 的车身放在 12 m 的可跑走廊里，一眼就能看见，也撞得爽。
    """
    reset_scene()
    paint = make_material("Tanker_CabPaint", (0.58, 0.16, 0.12), roughness=0.6)
    tank = make_material("Tanker_Tank", (0.76, 0.76, 0.74), roughness=0.55, metallic=0.15)
    dark = make_material("Tanker_Trim", (0.12, 0.13, 0.14), roughness=0.8)
    metal = make_material("Tanker_Metal", (0.38, 0.39, 0.42), roughness=0.45, metallic=0.6)
    glass = make_material("Tanker_Glass", (0.16, 0.24, 0.31), roughness=0.10)
    tire = make_material("Tanker_Tire", (0.05, 0.05, 0.055), roughness=0.94)
    rim = make_material("Tanker_Rim", (0.55, 0.57, 0.60), roughness=0.4, metallic=0.7)
    head = make_material("Tanker_Headlight", (1.0, 0.95, 0.80), roughness=0.2,
                         emission=(1.0, 0.92, 0.72), emission_strength=2.2)
    tail = make_material("Tanker_Taillight", (0.72, 0.10, 0.06), roughness=0.25,
                         emission=(1.0, 0.14, 0.07), emission_strength=1.6)

    # 驾驶室
    prism("Cab", [
        (3.45, 0.80), (3.45, 1.06), (3.28, 1.30), (2.42, 1.46),
        (1.30, 2.50), (1.16, 2.54), (1.14, 0.80),
    ], 2.30, paint)

    # 大梁 + 罐体（罐体压在驾驶室后面，不要跟驾驶室互相穿插）
    # 大梁的前后端跟保险杠对齐：早先大梁比后保险杠还长出 0.5 m，
    # 看着像拖了根钩子，碰撞盒也被撑得比车还长。
    box("Chassis", (0.0, 0.14, 0.95), (2.20, 6.32, 0.26), dark)
    cylinder("Tank", (0.0, -0.70, 1.95), 0.95, 3.60, tank, axis="Y", verts=16)
    cylinder("TankCapFront", (0.0, 1.20, 1.95), 0.78, 0.30, tank, axis="Y", verts=16)
    cylinder("TankCapRear", (0.0, -2.60, 1.95), 0.78, 0.30, tank, axis="Y", verts=16)
    for y in (-2.10, -0.70, 0.70):
        cylinder("TankStrap", (0.0, y, 1.95), 0.98, 0.10, metal, axis="Y", verts=16)
    box("TankTopRail", (0.0, -0.70, 2.88), (0.10, 3.30, 0.08), metal)
    box("TankLadder", (0.62, -0.70, 2.60), (0.08, 0.10, 1.00), metal)

    box("BumperFront", (0.0, 3.50, 0.66), (2.34, 0.16, 0.34), metal, bevel=0.03)
    box("BumperRear", (0.0, -2.95, 0.80), (2.30, 0.14, 0.28), metal, bevel=0.03)
    box("Grille", (0.0, 3.44, 1.14), (1.60, 0.06, 0.30), dark)
    box("HeadlightL", (0.86, 3.42, 1.16), (0.34, 0.08, 0.18), head)
    box("HeadlightR", (-0.86, 3.42, 1.16), (0.34, 0.08, 0.18), head)
    box("TaillightL", (0.98, -2.92, 1.10), (0.22, 0.06, 0.30), tail)
    box("TaillightR", (-0.98, -2.92, 1.10), (0.22, 0.06, 0.30), tail)
    # 排气管在驾驶室**后面**（贴着驾驶室后壁），不是杵在挡风玻璃前面
    cylinder("ExhaustStack", (1.10, 1.02, 1.80), 0.075, 1.80, metal, axis="Z", verts=10)
    box("MudflapL", (0.92, -2.85, 0.42), (0.60, 0.04, 0.50), dark)
    box("MudflapR", (-0.92, -2.85, 0.42), (0.60, 0.04, 0.50), dark)

    quad("Windshield",
         (-1.00, 2.42, 1.46), (1.00, 2.42, 1.46), (0.96, 1.32, 2.46), (-0.96, 1.32, 2.46),
         glass, offset=(0.0, 0.016, 0.018))
    cab_win = [(2.30, 1.52), (1.42, 2.40), (1.20, 2.42), (1.22, 1.52)]
    side_panel("WindowCabL", cab_win, 1.165, glass)
    side_panel("WindowCabR", cab_win, -1.165, glass)

    # 六轮：前二 + 后四（双胎）
    add_wheels("Wheel", [
        ("FL", (-0.94, 2.55, 0.55)), ("FR", (0.94, 2.55, 0.55)),
        ("RL1", (-0.78, -1.10, 0.55)), ("RL2", (-1.16, -1.10, 0.55)),
        ("RR1", (0.78, -1.10, 0.55)), ("RR2", (1.16, -1.10, 0.55)),
        ("RL3", (-0.78, -2.20, 0.55)), ("RL4", (-1.16, -2.20, 0.55)),
        ("RR3", (0.78, -2.20, 0.55)), ("RR4", (1.16, -2.20, 0.55)),
    ], 0.55, 0.32, tire, rim)

    export_vehicle("TankerTruck", preview_cam_target=(0.0, 0.3, 1.40),
                   preview_cam_loc=(6.6, 7.4, 3.4), preview_res=(1100, 620))


def main():
    build_pickup()
    build_van()
    build_tanker()
    print("[vehicles] 全部完成")


if __name__ == "__main__":
    main()
