"""TSJY single-job worker. Only local files are accepted. A +X right, +Y down, +Z forward camera frame."""

import json, sys, itertools
from pathlib import Path
import numpy as np
import cv2 as cv
from scipy.spatial.transform import Rotation
from scipy.optimize import least_squares

cv.setNumThreads(4)
WIDTH = 2048


class Reject(Exception):
    pass


def step(message):
    print(message, flush=True)


def rays(xy, w=2048):
    a, b = ((xy + 0.5) * 2 * np.pi / w - [np.pi, np.pi / 2]).T
    return np.stack((np.sin(a) * np.cos(b), np.sin(b), np.cos(a) * np.cos(b)), axis=-1)


def features(image, w):
    gray = cv.cvtColor(image, cv.COLOR_BGR2GRAY)
    kp, des = cv.SIFT_create(nfeatures=8500, contrastThreshold=0.02).detectAndCompute(gray, None)
    if des is None or len(kp) < 60:
        raise Reject("清晰特征太少，请提高照明并避免运动模糊。")
    xy = np.array([k.pt for k in kp])
    good = abs(xy[:, 1] - w / 4) < 0.17 * w
    if good.sum() < 50:
        raise Reject("画面中部纹理不足，请更换视点。")
    return rays(xy[good], w), np.sqrt(des[good] / des[good].sum(axis=1, keepdims=True)), xy[good]


def paired(a, b, ratio=0.76):
    matcher = cv.BFMatcher()

    def match(c, d):
        return {
            m.queryIdx: m.trainIdx
            for m, n in matcher.knnMatch(c[1], d[1], k=2)
            if m.distance < ratio * n.distance
        }

    fwd, bwd = match(a, b), match(b, a)
    return np.array([(x, y) for x, y in fwd.items() if bwd.get(y) == x], int).reshape(-1, 2)


def rot(a, b):
    u, _, v = np.linalg.svd(a.T @ b)
    return (u * [1, 1, np.linalg.det(u @ v)]) @ v


def pure(a, b):
    rng = np.random.default_rng(12)
    best = 0
    for _ in range(320):
        ix = rng.choice(len(a), 3, replace=False)
        R = rot(a[ix], b[ix])
        m = np.linalg.norm(a @ R - b, axis=1) < np.deg2rad(0.4)
        if m.sum() > best:
            best = m.sum()
            sel = m
    if best < 5:
        return None
    for _ in range(3):
        R = rot(a[sel], b[sel])
        d = np.rad2deg(2 * np.arcsin(np.clip(np.linalg.norm(a @ R - b, axis=1) / 2, 0, 1)))
        sel = d < 0.4
    return [round(float(x), 4) for x in [np.median(d), np.percentile(d, 90), 100 * sel.mean()]]


def norm(x):
    return np.linalg.norm(x, axis=-1)


def unit(x):
    return x / np.maximum(norm(x)[..., None], 1e-10)


def triang(a, b, c):
    # 两条视线的最近点
    n = np.cross(a, b)
    l = (n * n).sum(1) + 1e-20
    t1 = (np.cross(c, b) * n).sum(1) / l
    t2 = (np.cross(c, a) * n).sum(1) / l
    return t1, t2, (a * t1[:, None] + c + b * t2[:, None]) / 2


def solve(a, b):
    # 约束为 a.T @ E @ b = 0。a, b 为两坐标系下的列向量。
    rng = np.random.default_rng(814)
    D = (a[:, :, None] * b[:, None, :]).reshape(-1, 9)
    best = -1
    for _ in range(700):
        E = np.linalg.svd(D[rng.choice(len(a), 8, replace=False)])[2][-1].reshape(3, 3)
        e = abs((a * (b @ E.T)).sum(1)) / (norm(a @ E) + norm(b @ E.T) + 1e-10) * 2
        score = np.maximum(1 - e / 0.005, 0).sum()
        if score > best:
            best = score
            inl = e < 0.005
    if inl.sum() < 32:
        raise Reject("可用匹配不足")
    E = np.linalg.svd(D[inl], full_matrices=False)[2][-1].reshape(3, 3)
    r1, r2, t = cv.decomposeEssentialMat(E)
    pairs = []
    for R, c in itertools.product((r1, r2), (t.ravel(), -t.ravel())):
        x, y, P = triang(a, b @ R.T, c)
        pairs.append((((x > 0) & (y > 0) & inl).sum(), R, c))
    _, R, c = max(pairs, key=lambda x: x[0])

    def unpack(p):
        return Rotation.from_rotvec(p[:3]).as_matrix(), unit(p[3:])

    def obj(p):
        M, v = unpack(p)
        d = b @ M.T
        error = (np.cross(a, d) * v).sum(1)
        return np.r_[2 * error / (norm(np.cross(v, a)) + norm(np.cross(v, d)) + 1e-9), norm(p[3:]) - 1]

    p = np.r_[Rotation.from_matrix(R).as_rotvec(), c]
    for scale in [0.008, 0.002]:
        p = least_squares(obj, p, loss="cauchy", f_scale=scale, max_nfev=90).x
    R, c = unpack(p)
    d = b @ R.T
    x, y, P = triang(a, d, c)
    angle = np.rad2deg(np.arccos(np.clip((a * d).sum(1), -1, 1)))
    err = np.rad2deg(abs(obj(p)[:-1]))
    keep = (err < 0.25) & (angle > 1.5) & (angle < 60) & (x > 0) & (y > 0)
    return R, c, P, keep, angle, err


def direction_to_pixel(d, w):
    return np.stack(
        (
            (np.arctan2(d[..., 0], d[..., 2]) / (2 * np.pi) + 0.5) * w - 0.5,
            (np.arcsin(np.clip(d[..., 1], -1, 1)) / (2 * np.pi) + 0.25) * w - 0.5,
        ),
        axis=-1,
    ).astype("f")


def stereo(left, right, R, c):
    # 以基线为极轴，两个观察中心的同一极平面在同一行。
    W = left.shape[1] // 2
    H = 2 * W
    r = unit(np.cross([0, 1, 0] if abs(c[1]) < 0.98 else [1, 0, 0], c))
    up = np.cross(c, r)
    alpha = (np.arange(H) + 0.5) * np.pi / W
    th = (np.arange(W) + 0.5) * np.pi / W
    h = (np.cos(alpha[:, None]) * r + np.sin(alpha[:, None]) * up).astype("f")
    d = (-np.cos(th)[None, :, None] * c + np.sin(th)[None, :, None] * h[:, None, :]).astype("f")

    def gray(im, v):
        image = cv.remap(im, direction_to_pixel(v, H), None, cv.INTER_LINEAR, borderMode=cv.BORDER_WRAP)
        return cv.createCLAHE(2.0, (12, 24)).apply(cv.cvtColor(image, cv.COLOR_BGR2GRAY))

    L = gray(left, d)
    B = gray(right, d @ R.astype("f"))

    def depth(a, b):
        sg = cv.StereoSGBM_create(
            minDisparity=0,
            numDisparities=W // 4,
            blockSize=5,
            P1=180,
            P2=760,
            disp12MaxDiff=1,
            preFilterCap=31,
            uniquenessRatio=10,
            speckleWindowSize=90,
            speckleRange=2,
            mode=cv.STEREO_SGBM_MODE_SGBM_3WAY,
        )
        return (
            sg.compute(
                cv.copyMakeBorder(a, 0, 0, W // 4, 0, cv.BORDER_REPLICATE),
                cv.copyMakeBorder(b, 0, 0, W // 4, 0, cv.BORDER_REPLICATE),
            )[:, W // 4 :].astype("f")
            / 16
        )

    disp = depth(L, B)
    rev = depth(B[:, ::-1], L[:, ::-1])[:, ::-1]
    x, y = np.meshgrid(np.arange(W, dtype="f"), np.arange(H, dtype="f"))
    lr = abs(disp - cv.remap(rev, x - disp, y, cv.INTER_LINEAR))
    delta = disp * np.pi / W
    z = np.sin(th[None, :] - delta) / np.maximum(np.sin(delta), 0.00001)
    good = (
        (delta > 0.026)
        & (lr < 1.2)
        & (z > 0.42)
        & (z < 34)
        & (th[None, :] - delta > 0.19)
        & (th[None, :] < np.pi - 0.19)
    )
    z[~good] = 0
    v = rays(np.stack((y.T, x.T), -1).reshape(-1, 2), H).reshape(W, H, 3)
    ix = np.arccos(np.clip(v @ (-c), -1, 1)) * W / np.pi - 0.5
    iy = np.arctan2(v @ up, v @ r) * W / np.pi - 0.5
    return cv.remap(z.astype("f"), ix.astype("f"), iy.astype("f"), cv.INTER_NEAREST, borderMode=cv.BORDER_WRAP)


def frames(files, check):
    if not (1 if check else 3) <= len(files) <= (1 if check else 12):
        raise Reject("校核需一张全景图或一段视频。建图需一段移动全景视频或 3 至 12 张不同机位的全景图。")
    for path in files:
        image = cv.imread(str(path), cv.IMREAD_COLOR | cv.IMREAD_IGNORE_ORIENTATION)
        if image is None:
            raise Reject("无法读取图像，请检查文件格式。")
        h, w = image.shape[:2]
        if abs(w / h - 2) > 0.015 or w < 960:
            raise Reject("需要已拼接的 2∶1 全景，宽度至少为 960 像素。")
        yield cv.resize(
            image, (WIDTH, WIDTH // 2), interpolation=cv.INTER_AREA if w >= WIDTH else cv.INTER_LINEAR
        )


def build(images, dest):
    L = next(images)
    a = features(L, WIDTH)
    candidates = []
    for i, right in enumerate(images, 1):
        step(f"检查第 {i + 1} 个视角的重叠和视差")
        try:
            b = features(right, WIDTH)
            ix = paired(a, b)
            if len(ix) < 70:
                continue
            p, q = a[0][ix[:, 0]], b[0][ix[:, 1]]
            residual = pure(p, q)
            if residual is not None and (residual[0] < 0.38 or residual[2] > 82):
                continue
            R, c, P, k, ang, err = solve(p, q)
            if k.sum() < max(55, len(ix) * 0.30) or np.median(ang[k]) < 1.8:
                continue
            xy = a[2][ix[k, 0]]
            if len(np.unique(xy // 256, axis=0)) < 5:
                continue
            ids = np.full(len(a[0]), np.nan)
            ids[ix[k, 0]] = norm(P[k])
            candidates.append((int(k.sum()), i, right, R, c, ids))
        except (Reject, np.linalg.LinAlgError):
            continue
    if len(candidates) < 2:
        raise Reject("多机位建图所需的视差不足。固定相机请改用「固定机位 · 单帧」，一帧即可重建。")
    first = max(candidates, key=lambda item: item[0])
    depths = []
    centers = []
    pairs = []
    for hits, i, right, R, c, ids in sorted(candidates, key=lambda e: -e[0]):
        ratios = first[5] / ids
        ratios = ratios[np.isfinite(ratios) & (ratios > 0)]
        if len(ratios) < 25:
            continue
        scale = np.median(ratios)
        if np.median(np.abs(ratios / scale - 1)) > 0.22 or not 0.10 < scale < 10:
            continue
        if any(norm(cc - c * scale) < 0.09 for cc in centers):
            continue
        step(f"计算第 {len(depths) + 1} 组球面深度")
        z = stereo(L, right, R, c)
        centers.append(c * scale)
        depths.append(z.astype("f") * float(scale))
        pairs.append(dict(frame=i, hits=hits, center=(c * scale).tolist(), rotation=R.tolist()))
        if len(depths) == 5:
            break
    if len(depths) < 2:
        raise Reject("有效机位不足，需补拍不同位置且互相重叠的画面。")
    step("融合多视角深度并剔除离群点")
    # 同一参考射线的候选深度，以相对偏差 7.5% 统计一致性，至少两个基线支持。
    z = np.zeros_like(depths[0])
    support = np.zeros_like(z)
    for base in depths:
        count = np.zeros_like(z)
        total = np.zeros_like(z)
        for d in depths:
            ok = (d > 0) & (abs(base - d) < 0.075 * base)
            count += ok
            total += d * ok
        replace = count > support
        support[replace] = count[replace]
        z[replace] = total[replace] / count[replace]
    mask = support >= 2
    # 空间邻域中少于 40% 像素存在接近的深度时不保留
    near = np.zeros_like(z)
    for i in range(-2, 3):
        for j in range(-2, 3):
            d = np.roll(z, (i, j), axis=(0, 1))
            near += abs(d - z) < 0.09 * z
    mask &= near >= 10
    smooth = cv.medianBlur(z.astype("f"), 3)
    z = np.where(abs(smooth - z) < 0.06 * z, smooth, z)
    mask &= z > 0
    y, x = np.indices(z.shape)

    mask &= (z < 25) & (y > WIDTH * 0.042) & (y < WIDTH * 0.458)
    mask &= cv.boxFilter(mask.astype("f"), -1, (5, 5)) > 0.48
    if mask.sum() < 18000:
        raise Reject("一致的深度点太少，请补拍相邻视角。")
    xyz = rays(np.stack([x[mask], y[mask]], axis=-1), WIDTH) * z[mask, None]
    rgb = L[mask][:, ::-1].copy()
    result = export_scene(L, xyz, rgb, z, mask, a, dest, False)
    return dict(result, views=len(depths) + 1, pairs=pairs)


def export_scene(L, xyz, rgb, z, mask, a, dest, single, heading=0.0):
    step("写入彩色点云和定位特征")
    pack = np.empty(len(xyz), dtype=[("xyz", "<f4", (3,)), ("rgb", "u1", (3,))])
    pack["xyz"] = xyz
    pack["rgb"] = rgb
    with (dest / "scene.ply").open("wb") as f:
        f.write(
            (
                "ply\nformat binary_little_endian 1.0\ncomment no metric scale; X right Y down Z forward; uncalibrated; visual reference only\nelement vertex %d\nproperty float x\nproperty float y\nproperty float z\nproperty uchar red\nproperty uchar green\nproperty uchar blue\nend_header\n"
                % len(pack)
            ).encode("ascii")
        )
        pack.tofile(f)
    # Save only stable anchors. The shuffled preview uses 9 bytes per point.
    num_features = 0
    if a is not None:
        Z = z * mask
        xy = np.rint(a[2]).astype(int)
        values = np.stack(
            [Z[xy[:, 1] + v, (xy[:, 0] + u) % 2048] for v in range(-1, 2) for u in range(-1, 2)], axis=1
        )
        z = values[:, 4]
        ok = (z > 0) & ((np.abs(values - z[:, None]) < 0.08 * z[:, None]).sum(1) >= 6)

        if not single and ok.sum() < 70:
            raise Reject("可重定位的稳定特征不足，请改善光照或补拍。")
        if ok.sum() >= 70:
            num_features = int(ok.sum())
            np.savez(dest / "anchors.npz", rays=a[0], des=a[1], pixels=a[2], pts=a[0] * z[:, None], ok=ok)
    if not cv.imwrite(str(dest / "reference.jpg"), L, [cv.IMWRITE_JPEG_QUALITY, 91]):
        raise Reject("参考图写入失败。")
    scale = max(0.1, float(np.percentile(norm(xyz), 98)))
    keep = norm(xyz) < scale * 1.1
    pos = xyz[keep] / (scale * 1.1)
    colors = rgb[keep]
    rng = np.random.default_rng(814)
    ids = rng.permutation(len(pos))[:240000]
    buf = np.empty((len(ids), 9), dtype="u1")
    # Orient both Mac and Vision Pro previews. Keep PLY and localization in the original camera frame.
    preview = pos[ids]
    if heading:
        preview = preview @ camera_axes(np.rad2deg(heading), 0).T
    buf[:, :6] = np.round(preview * 30000).astype("<i2").view("u1").reshape(-1, 6)
    buf[:, 6:] = colors[ids]
    buf.tofile(dest / "cloud.bin")
    return dict(points=len(pack), features=num_features, radius=scale * 1.1)


# Tangent projections for one fixed camera. These are virtual viewing directions, never baselines.
PW, PH = 518, 392
FOCAL = (PW / 2) / np.tan(np.deg2rad(51))


def camera_axes(yaw, pitch):
    a, b = np.deg2rad([yaw, pitch])
    right = np.array([np.cos(a), 0, -np.sin(a)])
    front = np.array([np.sin(a) * np.cos(b), np.sin(b), np.cos(a) * np.cos(b)])
    return np.stack([right, np.cross(front, right), front]).astype("f")


def axes():
    return [camera_axes(yaw, pitch) for pitch in [0, -53, 53] for yaw in range(0, 360, 60)] + [
        camera_axes(0, -90),
        camera_axes(0, 90),
    ]


def single_photo(source):
    image = cv.imread(str(source), cv.IMREAD_COLOR | cv.IMREAD_IGNORE_ORIENTATION)
    if image is None or min(image.shape[:2]) < 160 or max(image.shape[:2]) < 320:
        raise Reject("图像太小或无法解码。请使用清晰的全景图或普通照片。")
    h, w = image.shape[:2]
    pano = abs(w / h - 2) < 0.018
    if pano:
        image = cv.resize(
            image, (WIDTH, WIDTH // 2), interpolation=cv.INTER_AREA if w >= WIDTH else cv.INTER_LINEAR
        )
    elif max(w, h) > WIDTH:
        image = cv.resize(
            image, (round(w * WIDTH / max(w, h)), round(h * WIDTH / max(w, h))), interpolation=cv.INTER_AREA
        )
    gray = cv.cvtColor(image, cv.COLOR_BGR2GRAY)
    if gray.std() < 3:
        raise Reject("画面接近纯色，无法推断空间，请检查镜头和曝光。")
    return image, pano


def perspective_rect(image):
    h, w = image.shape[:2]
    a = min(PW / w, PH / h)
    tw, th = round(w * a), round(h * a)
    return (PW - tw) // 2, (PH - th) // 2, tw, th


ROLLS = ((0, 1), (518, 1), (259, -1), (777, -1))


def prepare_single(source, dest):
    image, pano = single_photo(source)
    step("展开单张全景的重叠视图" if pano else "准备普通照片的可见区域")
    with (dest / "views.bgra").open("wb") as f:
        if pano:
            image360 = cv.resize(image, (1036, 518), interpolation=cv.INTER_CUBIC)
            with (dest / "sphere.bgra").open("wb") as whole:
                for dx, sign in ROLLS:
                    cv.cvtColor(np.roll(image360[:, ::sign], dx, axis=1), cv.COLOR_BGR2BGRA).tofile(whole)
            v, u = np.indices((PH, PW), dtype="f")
            plane = np.stack(
                [(u + 0.5 - PW / 2) / FOCAL, (v + 0.5 - PH / 2) / FOCAL, np.ones_like(u)], -1
            ).astype("f")
            for basis in axes():
                x, y, z = np.moveaxis(plane @ basis, 2, 0)
                mx = (np.arctan2(x, z) + np.pi) * (WIDTH / (2 * np.pi)) - 0.5
                my = (np.arctan2(y, np.hypot(x, z)) + np.pi / 2) * (WIDTH / (2 * np.pi)) - 0.5
                view = cv.remap(
                    image, mx, my.clip(0, WIDTH / 2 - 1), cv.INTER_LINEAR, borderMode=cv.BORDER_WRAP
                )
                cv.cvtColor(view, cv.COLOR_BGR2BGRA).tofile(f)
        else:
            x, y, w, h = perspective_rect(image)
            view = cv.copyMakeBorder(
                cv.resize(image, (w, h), interpolation=cv.INTER_AREA),
                y,
                PH - y - h,
                x,
                PW - x - w,
                cv.BORDER_REPLICATE,
            )
            cv.cvtColor(view, cv.COLOR_BGR2BGRA).tofile(f)


def lookup(pos, basis, depth):
    # Inverse optical-axis depth converts to inverse distance along the unit ray by multiplying by cos(theta).
    x, y, c = (pos @ basis.T).T
    u = x / (c.clip(0.01)) * np.float32(FOCAL)
    v = y / (c.clip(0.01)) * np.float32(FOCAL)
    edge = np.minimum(1 - abs(u) / (PW / 2), 1 - abs(v) / (PH / 2))
    sel = np.flatnonzero((edge > 0.01) & (c > 0))

    def grid(coords, extent):
        return np.pad(coords[sel] + (extent - 1) * 0.5, (0, (-len(sel)) % 512)).reshape(-1, 512)

    d = cv.remap(depth, grid(u, PW), grid(v, PH), cv.INTER_LINEAR).ravel()[: len(sel)]
    t = np.minimum(1, edge[sel] * 2.5)
    return sel, d, c[sel], t * t * (3 - 2 * t) * c[sel] ** 3


def align_views(bases, depths, prior):
    # Preserve tangent-view detail. Anchor each ambiguous scale/offset to estimated panoramic
    # inverse range. Soft joint constraints in relative units keep far walls in the fit.
    strength = 0.025
    power = 0.8
    n = 12000
    k = np.arange(n)
    y = 1 - (k + 0.5) * 2 / n
    a = k * (np.pi * (3 - np.sqrt(5)))
    r = np.sqrt(1 - y * y)
    sphere = np.stack([r * np.sin(a), y, r * np.cos(a)], 1).astype("f")
    g = prior[
        ((np.arcsin(y) / np.pi + 0.5) * prior.shape[0]).astype(int),
        (((a / np.pi / 2 + 0.5) % 1) * prior.shape[1]).astype(int),
    ]
    g = g / np.median(g) * 0.4
    num = len(bases)
    d = np.zeros((num, n))
    c = np.zeros_like(d)
    w = np.zeros_like(d)
    for i, basis in enumerate(bases):
        idx, raw, cos, weight = lookup(sphere, basis, depths[i])
        d[i, idx] = raw * cos
        c[i, idx] = cos
        w[i, idx] = weight
    rows = []
    weights = []
    targets = []
    for i in range(num):
        ix = np.flatnonzero(w[i] > 0.05)
        mat = np.zeros((len(ix), num * 2))
        mat[:, [2 * i, 2 * i + 1]] = np.stack([d[i, ix], c[i, ix]], 1)
        denom = np.maximum(0.04, g[ix]) ** power
        rows.append(mat / denom[:, None])
        weights.append(strength * w[i, ix])
        targets.append(g[ix] / denom)
    for i, j in itertools.combinations(range(num), 2):
        ix = np.flatnonzero((w[i] > 0.025) & (w[j] > 0.025))
        if len(ix) < 15:
            continue
        mat = np.zeros((len(ix), num * 2))
        mat[:, [2 * i, 2 * i + 1, 2 * j, 2 * j + 1]] = np.stack([d[i, ix], c[i, ix], -d[j, ix], -c[j, ix]], 1)
        denom = np.maximum(0.04, g[ix]) ** power
        rows.append(mat / denom[:, None])
        weights.append(np.sqrt(w[i, ix] * w[j, ix]))
        targets.append(np.zeros(len(ix)))
    A = np.vstack(rows)
    T = np.concatenate(targets)
    base = np.concatenate(weights)
    pri = np.tile([1.0, 0.12], num)
    p = pri.copy()
    penalty = np.tile([1.8, 0.4], num)
    from scipy.optimize import lsq_linear

    for tau in [0.45, 0.25, 0.15, 0.1, 0.07, 0.045]:
        wt = base / (1 + ((A @ p - T) / tau) ** 2)
        gram = A.T @ (wt[:, None] * A) + np.diag(penalty)
        L = np.linalg.cholesky(gram).T
        p = lsq_linear(
            L,
            np.linalg.solve(L.T, pri * penalty + A.T @ (T * wt)),
            bounds=(np.tile([0.04, 0.009], num), np.tile([4.0, 2.5], num)),
        ).x
    return p.reshape(num, 2).astype("f")


def global_inverse(dest):
    # The four estimates see exactly the same rays with different seams and left/right ordering.
    a = np.fromfile(dest / "range.f16", dtype="<f2")
    if a.size != 4 * 518 * 1036 or not np.isfinite(a).all() or np.min(a) <= 0:
        raise Reject("全景距离推断失败，请检查图像或模型资源。")
    views = []
    for m, (dx, sign) in zip(a.reshape(4, 518, 1036).astype("f"), ROLLS):
        views.append(np.roll(m, -dx, axis=1)[:, ::sign])
    d = np.stack(views)
    d /= np.median(d[:, 80:-80, :], axis=(1, 2))[:, None, None]
    d.sort(axis=0)
    return np.sqrt(d[1] * d[2])


def plane_refine(disparity, directions):
    # A plane has linear inverse radial distance in unit ray coordinates. Use only patches
    # with broad support, reject occlusions, and never fill a gap across unrelated objects.
    h, w = disparity.shape
    accum = disparity.copy() * 0.24
    total = np.full_like(disparity, 0.24)
    for width in (256, 128):
        stride = width // 2
        win = np.outer(np.hanning(width), np.hanning(width)).astype("f")
        ext = width // 2
        extra = np.pad(disparity, ((0, 0), (ext, ext)), mode="wrap")
        dirs = np.pad(directions, ((0, 0), (ext, ext), (0, 0)), mode="wrap")
        values = np.zeros_like(extra)
        weights = np.zeros_like(extra)
        for top in range(0, h - width + 1, stride):
            for left in range(0, w, stride):
                region = np.s_[top : top + width, left : left + width]
                a = dirs[region]
                b = extra[region]
                inc = width // 20
                X = a[::inc, ::inc].reshape(-1, 3).astype(float)
                d = b[::inc, ::inc].reshape(-1).astype(float)
                Q = X / d[:, None]
                weights0 = np.ones(len(d))
                for noise in (0.16, 0.075, 0.045):
                    v = np.linalg.solve(Q.T @ (weights0[:, None] * Q) + np.eye(3) * 1e-7, Q.T @ weights0)
                    err = abs(Q @ v - 1)
                    weights0 = 1 / (1 + (err / noise) ** 2)
                support = np.mean(err < 0.055)
                if support < 0.56:
                    continue
                pred = a @ v.astype("f")
                err = abs(pred / b - 1)
                confidence = win * np.clip(1 - (err / 0.085) ** 2, 0, 1) ** 2 * (support - 0.48) * 4
                values[region] += confidence * pred
                weights[region] += confidence
        for dst, src in [(accum, values), (total, weights)]:
            dst += src[:, ext : ext + w]
            dst[:, :ext] += src[:, ext + w :]
            dst[:, -ext:] += src[:, :ext]
    return accum / total


def open_heading(z):
    # Put an open, wide horizontal sector in the initial view. The camera origin is unchanged.
    h, w = z.shape
    profile = np.median(np.log(z[int(0.38 * h) : int(0.58 * h), :]), axis=0)
    az = np.arange(w) * (2 * np.pi / w)
    kernel = np.maximum(np.cos(az), 0) ** 3
    kernel /= kernel.sum()
    score = np.fft.irfft(np.fft.rfft(profile) * np.fft.rfft(kernel), n=w)
    if np.max(score) - score[w // 2] < 0.22:
        return 0.0
    return float((np.argmax(score) + 0.5) * 2 * np.pi / w - np.pi)


def reliable_surface(z):
    # Remove unstable transition bands that produce long radial spikes in a point cloud.
    d = np.log(z)
    pad = np.pad(d, ((0, 0), (2, 2)), mode="wrap")
    kernel = np.ones((5, 5), "u1")
    change = (cv.dilate(pad, kernel) - cv.erode(pad, kernel))[:, 2:-2]
    return (change < 0.115) & (z < np.percentile(z, 99.8) * 1.25)


def panoramic_depth(depths, prior):
    bases = axes()
    coef = align_views(bases, depths, prior)
    w, h = 1536, 768
    lon = (np.arange(w, dtype="f") + 0.5) * (np.pi * 2 / w) - np.pi
    lat = (np.arange(h, dtype="f") + 0.5) * (np.pi / h) - np.pi / 2
    vectors = np.empty((h, w, 3), dtype="f")
    vectors[:, :, 0] = np.cos(lat)[:, None] * np.sin(lon)
    vectors[:, :, 1] = np.sin(lat)[:, None]
    vectors[:, :, 2] = np.cos(lat)[:, None] * np.cos(lon)
    pos = vectors.reshape(-1, 3)
    value = np.zeros(len(pos), dtype="f")
    total = np.zeros_like(value)
    for basis, depth, (a, b) in zip(bases, depths, coef):
        sel, d, c, wt = lookup(pos, basis, depth)
        value[sel] += (d * a + b) * c * wt
        total[sel] += wt
    if (total < 1e-6).any():
        raise Reject("全景深度覆盖不完整，请检查全景比例。")
    disp = (value / total).reshape(h, w)
    disp = plane_refine(cv.medianBlur(disp, 3), vectors)
    # Interpolate across the longitude seam, not across the two poles.
    y, x = np.indices((WIDTH // 2, WIDTH), dtype="f")
    disp = cv.remap(
        disp,
        (x + 0.5) * (w / WIDTH) - 0.5,
        ((y + 0.5) * (w / WIDTH) - 0.5).clip(0, h - 1),
        cv.INTER_LINEAR,
        borderMode=cv.BORDER_WRAP,
    )
    return disp, coef


def infer_geometry(image, pano, dest):
    raw = np.fromfile(dest / "estimates.f16", dtype="<f2")
    if raw.size != (20 if pano else 1) * PH * PW or not np.isfinite(raw).all():
        raise Reject("未得到有效的深度估计。")
    raw = raw.reshape(-1, PH, PW).astype("f")
    if np.ptp(raw) < 0.02:
        raise Reject("图像深度变化不足，请选取更清晰的画面。")
    if pano:
        disp, _ = panoramic_depth(raw, global_inverse(dest))
        z = 1 / disp.clip(min=np.percentile(disp, 0.15) * 0.65)
        z /= np.median(z)
    else:
        x, y, w, h = perspective_rect(image)
        disp = cv.resize(
            raw[0, y : y + h, x : x + w], (image.shape[1], image.shape[0]), interpolation=cv.INTER_LINEAR
        )
        z = 1 / (disp + 0.25)
    return z.astype("f")


def coordinates(image, z, pano):
    h, w = z.shape
    if pano:
        lon = (np.arange(w, dtype="f") + 0.5) * (2 * np.pi / w) - np.pi
        lat = (np.arange(h, dtype="f") + 0.5) * (np.pi / h) - np.pi / 2
        xyz = np.empty((h, w, 3), dtype="f")
        xyz[:, :, 0] = np.sin(lon) * np.cos(lat)[:, None]
        xyz[:, :, 1] = np.sin(lat)[:, None]
        xyz[:, :, 2] = np.cos(lon) * np.cos(lat)[:, None]
    else:
        focal = max(w, h) / (2 * np.tan(np.deg2rad(36)))
        yy, xx = np.indices((h, w), dtype="f")
        xyz = np.stack(
            [(xx + 0.5 - w / 2) / focal, (yy + 0.5 - h / 2) / focal, np.ones_like(xx)], axis=2
        ).astype("f")
    return xyz * z[:, :, None]


def write_surface(dest, xyz, z, scale, pano, reliable, heading):
    # Regular grid, with triangles spanning a large depth jump removed. glTF is right-handed, forward -Z.
    h, w = z.shape
    step_size = max(2, int(np.ceil(max(w, h) / 768)))
    rows = np.unique(np.r_[np.arange(0, h, step_size), h - 1])
    cols = np.unique(np.r_[np.arange(0, w, step_size), w - 1])
    if pano:
        rows = rows[(rows > 0) & (rows < h - 1)]
    x, y = np.meshgrid(cols, rows)
    v = xyz[y, x] * np.array([1, -1, -1], dtype="f") / scale
    if pano:
        # Match the two mesh edges exactly, keeping separate UVs for the wrap.
        v[:, 0] = v[:, -1] = (v[:, 0] + v[:, -1]) * 0.5
    pos = v.reshape(-1, 3).astype("<f4")
    uv = np.stack([(x + 0.5) / w, (y + 0.5) / h], -1).reshape(-1, 2).astype("<f4")
    l = len(cols)
    start = np.arange(len(pos), dtype=np.uint32).reshape(v.shape[:2])[:-1, :-1].ravel()
    faces = np.concatenate(
        [np.stack([start, start + l, start + 1], 1), np.stack([start + 1, start + l, start + l + 1], 1)]
    )
    # Test the actual range after joining the longitude seam. A perspective photo uses axial depth.
    r = norm(pos) if pano else z[y, x].ravel()
    depths = r[faces]
    ok = depths.max(1) < depths.min(1) * (1.073 if pano else 1.17)
    if pano:
        ok &= reliable[y, x].ravel()[faces].all(axis=1)
        # A radial streak can have a modest depth ratio near the poles. Reject grazing triangles.
        a, b, c = pos[faces].transpose(1, 0, 2)
        n = np.cross(b - a, c - a)
        ok &= abs(np.einsum("ij,ij->i", n, a)) > 0.15 * norm(n) * norm(a)
    faces = faces[ok]
    if not len(faces):
        raise Reject("未能连接出可见表面，请换用清晰的画面。")
    view_z = pos[:, 2] * np.cos(heading) - pos[:, 0] * np.sin(heading)
    front = view_z[faces].mean(1) <= 0.001
    # Reorder only. Prefixes select a sloping cutaway and the front hemisphere in the native viewer.
    desk = front & ((pos[faces, 1].mean(1) + 0.6 * view_z[faces].mean(1)) < 0.04)
    indices = np.concatenate([faces[desk], faces[front & ~desk], faces[~front]]).astype("<u4").ravel()
    with (dest / "surface.bin").open("wb") as stream:
        pos.tofile(stream)
        uv.tofile(stream)
        indices.tofile(stream)
    size = pos.nbytes + uv.nbytes + indices.nbytes
    gltf = {
        "asset": {"version": "2.0", "generator": "TSJY fixed camera / relative depth only"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0}],
        "extras": {
            "vertices": len(pos),
            "desk": int(desk.sum() * 3),
            "front": int(front.sum() * 3),
            "indices": len(indices),
        },
        "buffers": [{"uri": "surface.bin", "byteLength": size}],
        "bufferViews": [
            {"buffer": 0, "byteOffset": 0, "byteLength": pos.nbytes, "target": 34962},
            {"buffer": 0, "byteOffset": pos.nbytes, "byteLength": uv.nbytes, "target": 34962},
            {"buffer": 0, "byteOffset": pos.nbytes + uv.nbytes, "byteLength": indices.nbytes, "target": 34963},
        ],
        "accessors": [
            {
                "bufferView": 0,
                "componentType": 5126,
                "count": len(pos),
                "type": "VEC3",
                "min": pos.min(0).tolist(),
                "max": pos.max(0).tolist(),
            },
            {"bufferView": 1, "componentType": 5126, "count": len(pos), "type": "VEC2"},
            {"bufferView": 2, "componentType": 5125, "count": len(indices), "type": "SCALAR"},
        ],
        "images": [{"uri": "reference.jpg"}],
        "textures": [{"source": 0}],
        "extensionsUsed": ["KHR_materials_unlit"],
        "materials": [
            {
                "doubleSided": not pano,
                "extensions": {"KHR_materials_unlit": {}},
                "pbrMetallicRoughness": {
                    "baseColorTexture": {"index": 0},
                    "metallicFactor": 0,
                    "roughnessFactor": 1,
                },
            }
        ],
        "meshes": [
            {"primitives": [{"attributes": {"POSITION": 0, "TEXCOORD_0": 1}, "indices": 2, "material": 0}]}
        ],
    }
    gltf["extras"]["heading"] = heading
    (dest / "scene.gltf").write_text(json.dumps(gltf, allow_nan=False))


def single_map(source, dest):
    image, pano = single_photo(source)
    step("校正全景距离、拟合局部平面并移除遮挡边缘" if pano else "从普通照片估计可见表面")
    z = infer_geometry(image, pano, dest)
    if not np.all(np.isfinite(z)) or z.min() <= 0:
        raise Reject("图像中缺少可用深度，请检查画面。")
    grid = coordinates(image, z, pano)
    reliable = reliable_surface(z) if pano else np.ones(z.shape, dtype=bool)
    heading = open_heading(z) if pano else 0.0
    mask = reliable.copy()
    if pano:
        # Keep the complete texture in the surface. Sample the dense polar rows more sparsely in the point cloud.
        lat = (np.arange(z.shape[0]) + 0.5) * np.pi / z.shape[0] - np.pi / 2
        mask &= np.random.default_rng(273).random(z.shape) < np.cos(lat)[:, None]
        if mask.sum() < 80000:
            raise Reject("连续可见表面太少，请检查全景拼接或遮挡。")
    a = None
    if pano:
        try:
            a = features(image, WIDTH)
        except Reject:
            pass  # Monocular estimation does not need keypoints.
    report = export_scene(image, grid[mask], image[mask][:, ::-1].copy(), z, reliable, a, dest, True, heading)
    step("生成带原图纹理的三维表面")
    write_surface(dest, grid, z, report["radius"], pano, reliable, heading)
    return dict(
        report,
        views=1,
        projection="panorama" if pano else "perspective",
        method="da360-tangent-v2" if pano else "depth-anything-v2-small",
        heading=heading,
        metric=False,
    )


def check_map(path, image, dest):
    step("匹配当前画面与地图特征")
    with np.load(path / "anchors.npz", allow_pickle=False) as m:
        feat = (m["rays"], m["des"], m["pixels"])
        pts = m["pts"]
        valid = m["ok"]
    q = features(image, WIDTH)
    matches = paired(feat, q)
    ok = valid[matches[:, 0]]
    pairs = matches[ok]

    if len(pairs) < 50:
        raise Reject(f"只有 {len(pairs)} 个可用对应点，无法确认工位。请选择对应地图或重新取帧。")
    mode = 0
    xy = feat[2][pairs[:, 0]]
    # 以 128×128 像素区域为单位分成两组，第一组拟合，第二组独立校核。
    mask = (xy[:, 0] // 128 + xy[:, 1] // 128) % 2 == mode
    P = pts[pairs[:, 0]]
    u = q[0][pairs[:, 1]]
    if min(mask.sum(), (~mask).sum()) < 15:
        raise Reject("有效特征过于集中，无法独立校核。")

    def pred(x):
        return unit(P - x[3:]) @ Rotation.from_rotvec(x[:3]).as_matrix()

    def resid(x):
        return (pred(x) - u)[mask].ravel()

    x = np.r_[Rotation.from_matrix(rot(unit(P[mask]), u[mask])).as_rotvec(), np.zeros(3)]
    for d in [0.09, 0.02, 0.005]:
        x = least_squares(resid, x, loss="cauchy", f_scale=d, max_nfev=100).x
    err = np.rad2deg(2 * np.arcsin(np.clip(norm(pred(x) - u) / 2, 0, 1)))
    e = err[~mask]

    good = e < 0.5
    covered = len(np.unique(xy[~mask][good] // 256, axis=0))
    if good.sum() < 25 or good.mean() < 0.7 or covered < 4 or np.median(e) > 0.3:
        raise Reject(
            f"校核未通过。{int(good.sum())}/{len(e)} 个留出点在 0.5° 内，覆盖 {covered} 区。请确认工位、遮挡和机位。"
        )
    return dict(
        total=len(e),
        hits=int(good.sum()),
        median=float(np.median(e)),
        p90=float(np.percentile(e, 90)),
        center=x[3:].tolist(),
        rotation=x[:3].tolist(),
    )


def main():
    action, root, base, *sources = sys.argv[1:]
    dest = Path(root)
    try:
        if action in ("project", "single") and len(sources) == 1:
            if action == "project":
                prepare_single(Path(sources[0]), dest)
                return
            result = single_map(Path(sources[0]), dest)
        elif action in ("build", "check"):
            imgs = frames(list(map(Path, sources)), action == "check")
            result = build(imgs, dest) if action == "build" else check_map(Path(base), next(imgs), dest)
        else:
            raise Reject("未知任务或输入数量错误。")
        (dest / "result.json").write_text(json.dumps(result, allow_nan=False))
    except Reject as error:
        step(str(error))
        sys.exit(2)
    except (OSError, ValueError, cv.error, IndexError, KeyError, RuntimeError) as error:
        print(str(error), file=sys.stderr)
        step("处理失败，请检查已拼接的素材、可用空间以及 Python 环境。")
        sys.exit(3)


if __name__ == "__main__":
    main()
