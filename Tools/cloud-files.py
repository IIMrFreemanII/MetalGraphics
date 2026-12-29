# Writes the small files of OpenVDB that VDBFileTests reads, as text in VDBFileFixtures.swift. They are written by the openvdb that comes with Blender, so run it with Blender:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup --python Tools/cloud-files.py
#
# Blender writes only blosc by script. Uncompressed files come from its smoke simulation. It packs no cloud with zlib, so one is made here by packing an
# uncompressed one, and openvdb reads it back to check it.
import base64
import os
import shutil
import struct
import tempfile
import zlib

import bpy
import openvdb as vdb

here = os.path.dirname(os.path.abspath(__file__))
if os.path.isdir(os.path.join(here, "Tests")):
    out = os.path.join(here, "Tests", "CloudTests", "VDBFileFixtures.swift")
else:
    out = os.path.join(os.path.dirname(here), "Tests", "MetalGraphicsEffectsTests", "VDBFileFixtures.swift")
work = tempfile.mkdtemp(prefix="cloud-files-")


def bytes_of(path):
    with open(path, "rb") as file:
        return file.read()


def written(name, grids, **rest):
    path = os.path.join(work, name + ".vdb")
    vdb.write(path, grids=grids, **rest)
    return bytes_of(path)


def speckle(i, j, k):
    """The formula that the tests know: eighths, which every kind of number holds exactly."""
    return ((i + 2 * j + 3 * k) % 7 + 1) / 8


def speckled(kind=vdb.FloatGrid, name="density", size=0.25, move=(1.0, 2.0, 3.0), half=False):
    grid = kind()
    grid.name = name
    grid.gridClass = vdb.GridClass.FOG_VOLUME
    accessor = grid.getAccessor()
    for i in range(-10, 10):
        for j in range(-3, 6):
            for k in range(2, 14):
                accessor.setValueOn((i, j, k), speckle(i, j, k))
    # A voxel that is not active and has a value of its own.
    accessor.setValueOff((3, 7, 4), 0.625)
    # Below nothing counts as nothing.
    accessor.setValueOn((4, 7, 4), -1.0)
    matrix = [[size, 0, 0, 0], [0, size, 0, 0], [0, 0, size, 0], [move[0], move[1], move[2], 1]]
    grid.transform = vdb.createLinearTransform(matrix)
    grid.saveFloatAsHalf = half
    return grid


def vector():
    grid = vdb.Vec3SGrid()
    grid.name = "v"
    grid.getAccessor().setValueOn((0, 0, 0), (1.0, 2.0, 3.0))
    return grid


def surface():
    grid = vdb.createLevelSetSphere(radius=1.0, voxelSize=0.25)
    grid.name = "surface"
    return grid


files = {}

# One cloud beside what is not one, and a second name for its tree somewhere else.
first = speckled()
second = first.copy()
second.name = "copy"
second.transform = vdb.createLinearTransform(0.5)
files["speckle"] = written("speckle", [vector(), surface(), first, second])
files["halves"] = written("halves", [speckled(half=True)])
files["doubles"] = written("doubles", [speckled(kind=vdb.DoubleGrid)])
files["upright"] = written("upright", [speckled()], metadata={"creator": "Blender/OpenVDB"})
files["others"] = written("others", [vector(), surface()])
files["nothing"] = written("nothing", [])
empty = vdb.FloatGrid()
empty.name = "density"
files["empty"] = written("empty", [empty])

# Maps that are not only an even scale.
uneven = speckled(move=(0, 0, 0))
uneven.transform = vdb.createLinearTransform([[0.25, 0, 0, 0], [0, 0.5, 0, 0], [0, 0, 0.25, 0], [1, 2, 3, 1]])
files["uneven"] = written("uneven", [uneven])
turned = speckled()
# A quarter turn about z: x of the file's index goes along y, and y along -x.
turned.transform = vdb.createLinearTransform([[0, 0.25, 0, 0], [-0.25, 0, 0, 0], [0, 0, 0.25, 0], [1, 2, 3, 1]])
files["turned"] = written("turned", [turned])

# Three blocks long, from an odd voxel, so that cells twice as large average it with nothing at its ends.
wide = vdb.FloatGrid()
wide.name = "density"
accessor = wide.getAccessor()
for i in range(9, 73):
    for j in range(9, 21):
        for k in range(9, 21):
            accessor.setValueOn((i, j, k), speckle(i, j, k))
files["wide"] = written("wide", [wide])
# A region of the largest kind.
huge = vdb.FloatGrid()
huge.name = "density"
huge.fill((0, 0, 0), (4095, 4095, 4095), 1.0)
files["huge"] = written("huge", [huge])

# Regions that are one value: 128 voxels a side, and 8.
tiles = vdb.FloatGrid()
tiles.name = "density"
tiles.fill((0, 0, 0), (127, 127, 127), 0.5)
tiles.fill((-16, 0, 0), (-9, 7, 15), 0.25)
tiles.prune()
assert tiles.activeLeafVoxelCount() == 0
files["tiles"] = written("tiles", [tiles])


# Blender's smoke, a few voxels of it.
def bake(compress, depth):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.frame_start, scene.frame_end = 1, 6
    bpy.ops.mesh.primitive_cube_add(size=2)
    domain = bpy.context.object
    bpy.ops.object.modifier_add(type="FLUID")
    domain.modifiers["Fluid"].fluid_type = "DOMAIN"
    settings = domain.modifiers["Fluid"].domain_settings
    settings.domain_type = "GAS"
    settings.resolution_max = 16
    settings.cache_type = "ALL"
    settings.cache_data_format = "OPENVDB"
    settings.openvdb_cache_compress_type = compress
    settings.openvdb_data_depth = depth
    settings.cache_frame_start, settings.cache_frame_end = 1, 6
    cache = os.path.join(work, "bake_%s_%s" % (compress, depth))
    settings.cache_directory = cache
    bpy.ops.mesh.primitive_uv_sphere_add(radius=0.45, location=(0, 0, -0.4))
    bpy.ops.object.modifier_add(type="FLUID")
    flow = bpy.context.object.modifiers["Fluid"]
    flow.fluid_type = "FLOW"
    flow.flow_settings.flow_type = "SMOKE"
    flow.flow_settings.flow_behavior = "INFLOW"
    bpy.context.view_layer.objects.active = domain
    bpy.ops.fluid.bake_all()
    return bytes_of(os.path.join(cache, "data", "fluid_data_0006.vdb"))


class Cursor:
    def __init__(self, data, at=0):
        self.data, self.at = data, at

    def take(self, count):
        self.at += count
        return self.data[self.at - count:self.at]

    def number(self, form):
        return struct.unpack("<" + form, self.take(struct.calcsize(form)))[0]

    def string(self):
        return self.take(self.number("I"))

    def metadata(self):
        for _ in range(self.number("I")):
            self.string()
            self.string()
            self.string()


def only(data, wanted):
    """The file with the one grid `wanted` of its grids: its beginning, and what a function needs to put the grid in."""
    cursor = Cursor(data, 8 + 4 + 8 + 1 + 36)
    cursor.metadata()
    head = data[:cursor.at]
    for _ in range(cursor.number("i")):
        names = [cursor.string(), cursor.string(), cursor.string()]
        start, values, end = cursor.number("q"), cursor.number("q"), cursor.number("q")
        if names[0] == wanted:
            return head, names, data[start:values], data[values:end]
        cursor.at = end
    raise ValueError("no grid " + wanted.decode())


def joined(head, names, tree, buffers):
    head += struct.pack("<i", 1) + b"".join(struct.pack("<I", len(n)) + n for n in names)
    start = len(head) + 24
    return head + struct.pack("<qqq", start, start + len(tree), start + len(tree) + len(buffers)) + tree + buffers


def zipped(tree, buffers):
    """The tree and the buffers of an uncompressed grid of half floats, packed with zlib."""
    def values(cursor, result, count):
        start = cursor.at
        code = cursor.number("b")
        cursor.take({2: 4, 4: 4, 5: 8}.get(code, 0) + (count // 8 if code in (3, 4, 5) else 0))
        result += cursor.data[start:cursor.at]
        plain = cursor.take(2 * count)
        packed = zlib.compress(plain)
        result += struct.pack("<q", len(packed)) + packed if len(packed) < len(plain) else struct.pack("<q", -len(plain)) + plain

    def node(cursor, result, bits):
        count = 1 << (3 * bits)
        children = cursor.take(count // 8)
        result += children + cursor.take(count // 8)
        values(cursor, result, count)
        for n in range(count):
            if children[n >> 3] & 1 << (n & 7):
                if bits == 5:
                    node(cursor, result, 4)
                else:
                    result += cursor.take(64)
                    leaves.append(1)

    cursor, result, leaves = Cursor(tree), bytearray(), []
    assert cursor.number("I") == 0, "not uncompressed"
    result += struct.pack("<I", 1)
    start = cursor.at
    cursor.metadata()
    assert cursor.string() == b"UniformScaleMap"
    cursor.take(5 * 24 + 4 + 4)
    tiles, children = cursor.number("I"), cursor.number("I")
    assert tiles == 0
    result += cursor.data[start:cursor.at]
    for _ in range(children):
        result += cursor.take(12)
        node(cursor, result, 5)
    assert cursor.at == len(tree)
    cursor, packed = Cursor(buffers), bytearray()
    for _ in leaves:
        packed += cursor.take(64)
        values(cursor, packed, 512)
    assert cursor.at == len(buffers)
    return bytes(result), bytes(packed)


def read(data):
    path = os.path.join(work, "read.vdb")
    with open(path, "wb") as file:
        file.write(data)
    return vdb.read(path, "density")


def everything(grid):
    accessor = grid.getConstAccessor()
    return [((i, j, k), accessor.getValue((i, j, k))) for i in range(16) for j in range(16) for k in range(16)]


samples = {}
for name, compress, depth in [("smoke", "NONE", "16"), ("blosc", "BLOSC", "32")]:
    head, names, tree, buffers = only(bake(compress, depth), b"density")
    files[name] = joined(head, names, tree, buffers)
    if name == "smoke":
        files["zipped"] = joined(head, names, *zipped(tree, buffers))
        assert everything(read(files["zipped"])) == everything(read(files["smoke"]))
    grid = read(files[name])
    size = grid.transform.voxelSize()[0]
    assert tuple(grid.transform.indexToWorld((0, 0, 0))) == (0, 0, 0)
    held = [(place, value) for place, value in everything(grid) if value > 0]
    samples[name] = (size, sum(value for _, value in held), held[::max(1, len(held) // 40)])

lines = ["// Written by Tools/cloud-files.py. Each file is packed with zlib and written as base64.", "", "enum VDBFileFixtures {"]
for name, data in files.items():
    # The same files each time.
    data = data[:21] + b"0" * 36 + data[57:]
    packer = zlib.compressobj(9, zlib.DEFLATED, -15)
    text = base64.b64encode(packer.compress(data) + packer.flush()).decode()
    lines.append("  static let %s = (count: %d, text: \"\"\"" % (name, len(data)))
    lines += ["    " + text[i:i + 180] for i in range(0, len(text), 180)]
    lines += ["    \"\"\")"]
for name, (size, total, held) in samples.items():
    lines.append("  /// Some voxels of `%s` as openvdb reads them, and the sum of all of them." % name)
    lines.append("  static let %sSize: Float = %r, %sSum: Float = %r" % (name, size, name, total))
    lines.append("  static let %sVoxels: [(Int, Int, Int, Float)] = [" % name)
    for i in range(0, len(held), 4):
        lines.append("    " + " ".join("(%d, %d, %d, %r)," % (place + (value,)) for place, value in held[i:i + 4]))
    lines.append("  ]")
lines.append("}")
with open(out, "w") as file:
    file.write("\n".join(lines) + "\n")
shutil.rmtree(work)
print("written", out, {name: len(data) for name, data in files.items()})
