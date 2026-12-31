# /// script
# requires-python = "==3.13.*"
# dependencies = ["bpy==5.3.1", "numpy"]
# ///
"""Moves the arms of the octopus while it types, with Blender: `scripts/octopus-typing.json`, which `octopus.py` draws.

    uv run scripts/octopus-typing.py

Four arms roll on four keys, like fingers. Each is a chain of bones whose tip goes from hit to hit (inverse kinematics), and a soft body
on it, which gives it weight: what is between the shoulder and the tip comes a little late. The head is a weight on a spring, pushed by
each hit. Lengths and axes are those of `octopus.py`, with x outwards from the middle: a left arm is a right one in a mirror.
"""

import json
import math
from pathlib import Path

import bpy
import numpy as np
from mathutils import Vector

SQUASH, FAR, PITCH, ABOVE = 0.555, 9.0, math.radians(14), 0.45  # as in `octopus.py`
LOOP, TURNS, BONES = 144, 3, 8  # images of the loop; the last turn is kept, once everything swings as it will
HITS = [
    (8, 0),
    (18, 1),
    (28, 2),
    (38, 3),
    (58, 2),
    (67, 1),
    (76, 3),
    (86, 0),
    (98, 2),
    (107, 1),
]  # when each key is hit, from the left
HOLDS, FALLS = 5, 6
KEYS = 17, 51  # degrees from straight down: the inner key, and the outer one
LONG, DIP, TILT = 1.36, 0.045, 0.05


def place(x, y, z):
    """The point seen at x, y from the middle of the orb, `z` in front."""
    y -= ABOVE
    p = Vector((x, y, z))
    for _ in range(12):
        far = FAR / (FAR - math.sin(PITCH) * p.y - math.cos(PITCH) * z * SQUASH)
        p.x, p.y = x / far, (y / far + math.sin(PITCH) * z * SQUASH) / math.cos(PITCH)
    return p


def on_key(outer, r):
    a = math.radians(KEYS[outer])
    return place(r * math.sin(a), -r * math.cos(a), 1.0)


def way(outer, mine):
    """Where the tip goes: (image, place, how it goes on from there)."""
    up, out = place(1.38, -0.12, 1.0), []
    times = [t + n * LOOP for n in range(-1, TURNS + 1) for t in mine]
    for t, after in zip(times, times[1:], strict=False):
        out += [(t, on_key(outer, 1.27), "QUAD", "EASE_OUT"), (t + 3, on_key(outer, 1.36), "LINEAR", "AUTO")]
        out += [(t + HOLDS, on_key(outer, 1.36), "SINE", "EASE_IN_OUT")]
        gap = after - t - HOLDS - FALLS
        # Two hits close together: it does not go all the way up.
        top = up.lerp(on_key(outer, 1.0), 0.10 + 0.75 * max(0, 1 - gap / 20))
        if gap > 40:  # it waits over its key, and takes its swing only just before
            wait = up.lerp(on_key(outer, 1.05), 0.62)
            out += [(t + HOLDS + 16, wait, "SINE", "EASE_IN_OUT")]
            out += [(after - FALLS - 20, wait + Vector((0.03, 0.05, 0)), "SINE", "EASE_IN_OUT")]
            out += [(after - FALLS - 3, up.lerp(top, 0.3), "SINE", "EASE_OUT")]
        else:
            out += [(t + HOLDS + min(gap * 0.62, 26), up.lerp(top, 0.5) if gap > 20 else top, "SINE", "EASE_IN_OUT")]
        out += [(after - FALLS, top, "QUAD", "EASE_IN")]  # it falls faster and faster
    return out


def limb(scene, outer, mine):
    """An arm: bones that follow its tip, and flesh on them."""
    around = math.radians(78 if outer else 34)
    root, tip = Vector((0.34 * math.sin(around), -0.57, 0.34 * math.cos(around))), on_key(outer, 1.27)
    line = tip - root
    side = Vector((0.75, -0.75, 0.3)).normalized()
    side = (side - line.normalized() * side.dot(line.normalized())).normalized()
    bow = 0.525 * math.sqrt(max(LONG**2 - line.length**2, 0.01))
    at = [root + line * i / BONES + side * bow * math.sin(math.pi * i / BONES) for i in range(BONES + 1)]

    armature = bpy.data.armatures.new("arm")
    rig = bpy.data.objects.new("arm", armature)
    scene.collection.objects.link(rig)
    bpy.context.view_layer.objects.active = rig
    bpy.ops.object.mode_set(mode="EDIT")
    last = None
    for i in range(BONES):
        bone = armature.edit_bones.new(f"b{i}")
        bone.head, bone.tail = at[i], at[i + 1]
        if last:
            bone.parent, bone.use_connect = last, True
        last = bone
    bpy.ops.object.mode_set(mode="POSE")
    goal = bpy.data.objects.new("tip", None)
    scene.collection.objects.link(goal)
    for i, bone in enumerate(rig.pose.bones):
        bone.ik_stretch = 0.12
        bone.ik_stiffness_x = bone.ik_stiffness_z = 0.25 * (1 - i / BONES)
    reach = rig.pose.bones[-1].constraints.new("IK")
    reach.target, reach.iterations, reach.use_stretch = goal, 200, True
    bpy.ops.object.mode_set(mode="OBJECT")

    how = {}
    for t, p, curve, ease in way(outer, mine):
        goal.location = p
        goal.keyframe_insert("location", frame=t)
        how[round(t)] = curve, ease
    for curve in goal.animation_data.action.layers[0].strips[0].channelbags[0].fcurves:
        for key in curve.keyframe_points:
            key.interpolation, key.easing = how[round(key.co.x)]

    n = 2 * BONES + 1
    mesh = bpy.data.meshes.new("flesh")
    points = [at[i // 2] if i % 2 == 0 else (at[i // 2] + at[i // 2 + 1]) / 2 for i in range(n)]
    mesh.from_pydata(points, [(i, i + 1) for i in range(n - 1)] + [(i, i + 2) for i in range(n - 2)], [])
    flesh = bpy.data.objects.new("flesh", mesh)
    scene.collection.objects.link(flesh)
    hold = flesh.vertex_groups.new(name="hold")
    for i in range(n):
        between = i % 2 == 0 and 0 < i < n - 1
        for b in (i // 2 - 1, i // 2) if between else (min(i // 2, BONES - 1),):
            group = flesh.vertex_groups.get(f"b{b}") or flesh.vertex_groups.new(name=f"b{b}")
            group.add([i], 0.5 if between else 1, "REPLACE")
        u = i / (n - 1)
        hold.add([i], 1 if i < 2 else 0.93 - 0.30 * math.sin(math.pi * u) ** 1.2 - 0.10 * u, "REPLACE")
    flesh.modifiers.new("bones", "ARMATURE").object = rig
    soft = flesh.modifiers.new("weight", "SOFT_BODY")
    soft.point_cache.frame_start, soft.point_cache.frame_end = 0, TURNS * LOOP
    s = soft.settings
    s.mass, s.friction, s.speed, s.damping, s.step_min = 0.5, 2.5, 1.6, 8, 6
    s.use_goal, s.vertex_group_goal, s.goal_min, s.goal_max, s.goal_default = True, "hold", 0, 1, 1
    s.goal_spring, s.goal_friction = 0.75, 9
    s.use_edges, s.pull, s.push, s.bend = True, 0.7, 0.7, 0.4
    return flesh


def bend(p):
    """The five points of the arm of `octopus.py` nearest to a chain of points."""
    at = np.r_[0, np.cumsum(np.linalg.norm(np.diff(p, axis=0), axis=1))]
    rows, q = np.zeros((len(p), 5)), np.eye(5)
    ends = [q[0], (q[1] + q[2]) / 2, (q[2] + q[3]) / 2, q[4]]
    for row, x in zip(rows, at / at[-1] * 3, strict=True):
        j = min(int(x), 2)
        t = x - j
        row[:] = (1 - t) ** 2 * ends[j] + 2 * t * (1 - t) * q[j + 1] + t * t * ends[j + 1]
    weight = np.ones((len(p), 1))
    weight[[0, -1]] = 6
    return np.linalg.lstsq(rows * weight, p * weight, rcond=None)[0]


def head(high):
    """How far up it is, how it leans and how flat it gets. `high`: for each side, how high its highest tip is."""
    x, v, out = np.zeros(3), np.zeros(3), []
    pull, brake = (2 * math.pi * 2.6) ** 2, 2 * 0.42 * 2 * math.pi * 2.6
    for i in range(4 * LOOP):
        lift = np.clip((high[:, i % LOOP] + 1.35) / 1.2, 0, 1)
        want = np.array([0.10 + 0.03 * lift.sum(), 0.6 * TILT * (lift[0] - lift[1]), -0.02 * lift.sum()])
        for at, key in HITS:
            if (i - at) % LOOP < 7:
                want += [-2.2 * DIP, 0.96 * TILT * (1 if key > 1 else -1), 0.9 * DIP]
        v += (pull * (want - x) - brake * v) / 60
        x = x + v / 60
        out.append(x)
    return np.array(out[-LOOP:])


def main():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.fps, scene.gravity = 60, (0, 0, 0)
    scene.frame_start, scene.frame_end = 0, TURNS * LOOP
    # The right side first: its keys are the third and the fourth.
    keys = [[2, 3], [1, 0]]
    arms = [
        [limb(scene, outer, [t for t, k in HITS if k == keys[side][outer]]) for outer in range(2)] for side in range(2)
    ]
    points = np.zeros((LOOP, 2, 2, 2 * BONES + 1, 3))
    for i in range(TURNS * LOOP):
        scene.frame_set(i)
        seen = bpy.context.evaluated_depsgraph_get()
        for side in range(2):
            for outer in range(2):
                shown = arms[side][outer].evaluated_get(seen)
                points[i % LOOP, side, outer] = [shown.matrix_world @ v.co for v in shown.data.vertices]
    tips = points[:, :, :, -1, 1].max(2).T
    bent = np.array([[[bend(points[i, side, outer]) for outer in range(2)] for side in range(2)] for i in range(LOOP)])
    out = {"hits": HITS, "holds": HOLDS, "head": head(tips).round(4).tolist(), "arms": bent.round(3).tolist()}
    Path(__file__).with_suffix(".json").write_text(json.dumps(out, separators=(",", ":")) + "\n")


if __name__ == "__main__":
    main()
