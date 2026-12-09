#!/usr/bin/env python3
"""把 ambientCG 的分离 PBR 贴图打包成 Terrain3D 要的两张图。

Terrain3D 的贴图资产（Terrain3DTextureAsset）只吃两个贴图：

    albedo_texture   RGB = 颜色,  A = 高度（Displacement）
    normal_texture   RGB = 法线,  A = 粗糙度

通道顺序要跟 Terrain3D 的 shader 对上（addons/terrain_3d/extras/shaders/
lightweight.gdshader）：

    nrm.xyz = fma(nrm.xzy, vec3(2.0), vec3(-1.0));

也就是它解包成 (x, z, y) —— 所以文件里要存 (nx, nz, ny)，
即把 Godot 的 NormalGL（存的是 nx, ny, nz）的绿蓝通道对调。

AO 通道 Terrain3D 1.x 没有位置（1.1 的 albedo.a 已经被高度占了），
所以 AO 不打包 —— 地形丢了贴图级 AO，代价可接受。
"""
import os
import sys
import zipfile

import numpy as np
from PIL import Image

SRC = "/tmp/acg"
DST = "/Users/tm00013/race/assets/terrain3d"

# assetId -> 输出的名字
ASSETS = {
    "Ground097": "sand",       # 沙漠
    "Ground110": "redrock",    # 峡谷（红土）
    "Snow010A": "snow",        # 雪原
    "Grass008": "grass",       # 草原
    "Rock063": "rock",         # 山脊岩石
    "Ground108": "dirt",       # 泥土路面
    "Asphalt033": "asphalt",   # 沥青路面
}

# 需要原样留着的分离贴图（路面 shader 直接用，不打包）
# 路面贴图按群系选：红土路（Ground110）给峡谷，土路（Ground108）给沙漠 / 雪原 / 草原，
# 沥青（Asphalt033）备用。三套都要留 —— 少一套，对应群系的路面贴图就直接缺了。
KEEP_RAW = {"Ground108", "Ground110", "Asphalt033"}


def load_gray(path):
    """读一张灰度图（jpg 的位移图是 16bit，截成 8bit）。"""
    im = Image.open(path).convert("L")
    return np.asarray(im, dtype=np.uint8)


def load_rgb(path):
    im = Image.open(path).convert("RGB")
    return np.asarray(im, dtype=np.uint8)


def main():
    os.makedirs(DST, exist_ok=True)
    for asset_id, name in ASSETS.items():
        zpath = os.path.join(SRC, asset_id + ".zip")
        if not os.path.exists(zpath):
            print("跳过 %s（没下载）" % asset_id)
            continue
        work = os.path.join(SRC, "_x_" + asset_id)
        os.makedirs(work, exist_ok=True)
        with zipfile.ZipFile(zpath) as z:
            for n in z.namelist():
                if n.endswith((".jpg", ".JPG")):
                    z.extract(n, work)

        def find(suffix):
            for n in os.listdir(work):
                if n.endswith(suffix):
                    return os.path.join(work, n)
            return None

        color_p = find("_Color.jpg")
        disp_p = find("_Displacement.jpg")
        nrm_p = find("_NormalGL.jpg")
        rough_p = find("_Roughness.jpg")
        if not (color_p and disp_p and nrm_p and rough_p):
            print("跳过 %s（缺图）" % asset_id)
            continue

        color = load_rgb(color_p)
        height = load_gray(disp_p)
        normal = load_rgb(nrm_p)
        rough = load_gray(rough_p)

        # --- albedo: RGB = 颜色, A = 高度 ---
        a = np.dstack([color, height])
        Image.fromarray(a, mode="RGBA").save(
            os.path.join(DST, name + "_albedo.png"), optimize=True)

        # --- normal: RGB = (nx, nz, ny), A = 粗糙度 ---
        # Godot 的 NormalGL 存 (nx, ny, nz)；Terrain3D 解包成 (x, z, y)，
        # 所以要把 ny 和 nz 对调。
        r = normal[:, :, 0]
        g = normal[:, :, 1]   # ny（OpenGL +Y up）
        b = normal[:, :, 2]   # nz
        n2 = np.dstack([r, b, g])
        n2 = np.dstack([n2[:, :, 0], n2[:, :, 1], n2[:, :, 2], rough])
        Image.fromarray(n2, mode="RGBA").save(
            os.path.join(DST, name + "_normal.png"), optimize=True)

        # 路面用的分离贴图（路面 shader 直接采样，不用打包格式）
        if asset_id in KEEP_RAW:
            for src, dst in (
                (color_p, name + "_albedo.png"),
                (nrm_p, name + "_normal.png"),
                (rough_p, name + "_rough.png"),
            ):
                im = Image.open(src)
                im.save(os.path.join(DST, "raw_" + dst), optimize=True)

        print("打包 %-10s → %s" % (asset_id, name))


if __name__ == "__main__":
    main()
