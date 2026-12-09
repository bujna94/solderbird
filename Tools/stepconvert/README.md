# stepconvert

Converts a STEP model (e.g. a KiCad 3D component model) into simplePCB's binary
mesh format (`.pcbmesh`, "PCBM" version 1, defined by `MeshAsset` in
`Packages/PCBKit/Sources/PCBCore/Geometry/Mesh.swift`).

This is an offline tool for building the component library. It is **not** part
of the app and is not shipped with it. It links OpenCascade (OCCT, LGPL-2.1 with
exception).

## Build

```sh
brew install opencascade        # once; OCCT 7.8 or newer
make -C Tools/stepconvert       # builds Tools/stepconvert/build/stepconvert
```

The Makefile finds OCCT with `brew --prefix opencascade`. Set `OCCT_PREFIX` to
use another installation (it expects `include/opencascade` and `lib`).

## Usage

```sh
Tools/stepconvert/build/stepconvert input.step output.pcbmesh [--deflection 0.01] [--angular 0.3] [--verbose]
```

| Option | Default | Meaning |
|---|---|---|
| `--deflection` | `0.01` | linear chordal deflection of the tessellation, in millimeters |
| `--angular` | `0.3` | angular deflection, in radians |
| `--verbose` | off | list the document nodes and show OCCT warnings |

It prints the submeshes, triangle counts, bounds and timing. The exit status is
0 on success, 1 if the conversion failed, and 2 for bad arguments.

The defaults keep small parts smooth and the files small. For example, a 0603
resistor is about 16 KB and a USB-C receptacle about 290 KB.

### Batch conversion

```sh
Tools/stepconvert/convert-all.sh models.txt out/ [stepconvert options...]
```

`models.txt` lists one model per line as `<Lib>.3dshapes/<Name>`, for example
`Resistor_SMD.3dshapes/R_0603_1608Metric`. Each STEP file is downloaded from
`https://gitlab.com/kicad/libraries/kicad-packages3D/-/raw/<ref>/` into a cache
(`CACHE_DIR`, default `~/.cache/simplepcb/kicad-packages3D`) and converted to
`out/<Name>.pcbmesh`.
- Existing outputs are skipped.
- A failed download or conversion is logged, and the run continues.
- Failed entries are written to `out/failed.txt`.
- Set `KICAD_3D_REF` to a release tag (default `master`) for reproducible builds.

### Inspecting output

```sh
swift Tools/stepconvert/verify.swift out/*.pcbmesh
```

The script parses the uncompressed format without using PCBKit. (The meshes
bundled with the app are LZFSE-compressed by `Tools/libpipeline` after
conversion, about four times smaller; `MeshAsset(data:)` reads both. Run
`verify.swift` on fresh `stepconvert` output.) For each file it prints:
- each submesh's name, color, metallic and roughness values
- vertex and triangle counts
- the bounds
- the signed volume, which is positive when the triangle winding faces outward
- the number of triangles whose winding disagrees with their normals

It exits with status 1 on a malformed file or a failed check.

## What it does

1. **Read.** `STEPCAFControl_Reader` reads the file into an XCAF document,
   keeping colors and names.
2. **Units.** The document's length unit is set to millimeters, so OCCT scales
   the geometry from whatever unit the file uses (inch, cm, m, …). Output
   positions are always in millimeters.
3. **Tessellate.** `BRepMesh_IncrementalMesh` tessellates every free shape.
4. **Traverse.** `XCAFPrs_DocumentExplorer` walks the assembly and applies each
   instance's location. `RWMesh_FaceIterator` then visits every face:
   - It resolves the face's color in this order: face, then solid/sub-shape,
     then the shape, then the inherited assembly style.
   - It applies the transform.
   - It flips triangle winding and normals for `TopAbs_REVERSED` faces and for
     mirrored instances, so front faces are counter-clockwise when seen from
     outside.
   - Normals come from the surface at each triangulation node. Vertices are not
     shared between faces, so edges stay sharp.
5. **Group.** Triangles are grouped into one submesh per distinct RGBA color.
   Faces without any color go into a light gray `default` submesh, and a warning
   is printed.
6. **Material.**
   - Colors from KiCad's 3D generator palette are recognized exactly and named
     after it: `metal_grey_pins`, `gold_pins`, `black_body`, `white_body`,
     `brown_body`, `resistor_black_body`, `metal_copper`, `metal_aluminum`.
   - Pin and metal colors get metallic 1.0 and roughness 0.30–0.40. Body colors
     get metallic 0.0 and roughness 0.55–0.6.
   - Other colors are named `color_RRGGBB` and classified by a heuristic:
     - Light, near-neutral grey is treated as silver or tin, and warm yellow as
       gold or brass. Both get metallic 1.0 and roughness 0.35.
     - Everything else is non-metal, with roughness 0.6 if dark and 0.5
       otherwise.

### Colors

Base colors are written as **sRGB** values (0…1), exactly as stored in the
STEP file's `COLOUR_RGB` entries. KiCad also displays them this way. OCCT keeps
colors internally in linear RGB, so the tool converts them back. Alpha comes
from the STEP transparency (usually 1).

### Coordinate system

STEP coordinates are kept as they are. No axes are swapped and no offset is
added. For KiCad models this matches the app's footprint frame:
- X points right.
- Y points up, toward the top of the footprint drawing.
- Z points up, out of the board.
- The origin is the footprint origin, and z = 0 is the board's top surface.

Through-hole parts therefore extend below z = 0. For example, the pins of a
`PinHeader_1x04_P2.54mm_Vertical` reach z = −3 mm.

Any offset, rotation or scale given in a KiCad footprint's `(model …)` entry is
**not** applied here. It belongs to the footprint and has to be applied when
the part is placed.
