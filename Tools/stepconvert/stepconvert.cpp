// stepconvert: convert a STEP model into simplePCB's binary mesh format ("PCBM").
//
// Offline library-build tool (not shipped in the app). Uses OpenCascade:
//   STEPCAFControl_Reader  -> XCAF document (shapes + colors + names)
//   BRepMesh_IncrementalMesh -> triangulation
//   XCAFPrs_DocumentExplorer + RWMesh_FaceIterator -> per-face colors with
//                              assembly transforms and face orientation applied
//
// Output format: see Packages/PCBKit/Sources/PCBCore/Geometry/Mesh.swift (MeshAsset).
// Coordinates are written exactly as in the STEP file (converted to millimeters);
// no reorientation is applied.
//
// SPDX-License-Identifier: GPL-3.0-or-later

#include <BRepMesh_IncrementalMesh.hxx>
#include <Message.hxx>
#include <Message_Gravity.hxx>
#include <Message_Messenger.hxx>
#include <Message_PrinterOStream.hxx>
#include <Quantity_ColorRGBA.hxx>
#include <RWMesh_FaceIterator.hxx>
#include <STEPCAFControl_Reader.hxx>
#include <STEPControl_Reader.hxx>
#include <TColStd_SequenceOfAsciiString.hxx>
#include <TDF_Label.hxx>
#include <TDF_LabelSequence.hxx>
#include <TDataStd_Name.hxx>
#include <TDocStd_Document.hxx>
#include <TopoDS_Shape.hxx>
#include <UnitsMethods_LengthUnit.hxx>
#include <XCAFApp_Application.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>
#include <XCAFDoc_VisMaterial.hxx>
#include <XCAFPrs_DocumentExplorer.hxx>
#include <XCAFPrs_Style.hxx>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <string>
#include <tuple>
#include <vector>

namespace {

struct Options {
  std::string input;
  std::string output;
  double deflection = 0.01;  // mm, linear chordal deviation
  double angular = 0.3;      // radians
  bool verbose = false;
};

struct Material {
  float r = 0.8f, g = 0.8f, b = 0.8f, a = 1.0f;
  float metallic = 0.0f;
  float roughness = 0.5f;
};

struct Submesh {
  std::string name;
  Material material;
  bool hasColor = false;
  std::vector<float> positions;  // xyz per vertex
  std::vector<float> normals;    // xyz per vertex
  std::vector<uint32_t> indices;
};

void usage() {
  std::fprintf(stderr,
               "usage: stepconvert input.step output.pcbmesh [--deflection MM] [--angular RAD] [--verbose]\n"
               "  --deflection  linear deflection in millimeters (default 0.01)\n"
               "  --angular     angular deflection in radians (default 0.3)\n"
               "  --verbose     print per-node names and colors\n");
}

bool parseArgs(int argc, char** argv, Options& opt) {
  std::vector<std::string> positional;
  for (int i = 1; i < argc; ++i) {
    std::string arg = argv[i];
    auto value = [&](double& out) {
      if (i + 1 >= argc) return false;
      char* end = nullptr;
      out = std::strtod(argv[++i], &end);
      return end && *end == '\0' && out > 0;
    };
    if (arg == "--deflection") {
      if (!value(opt.deflection)) return false;
    } else if (arg == "--angular") {
      if (!value(opt.angular)) return false;
    } else if (arg == "--verbose" || arg == "-v") {
      opt.verbose = true;
    } else if (arg == "-h" || arg == "--help") {
      return false;
    } else if (!arg.empty() && arg[0] == '-') {
      std::fprintf(stderr, "unknown option: %s\n", arg.c_str());
      return false;
    } else {
      positional.push_back(arg);
    }
  }
  if (positional.size() != 2) return false;
  opt.input = positional[0];
  opt.output = positional[1];
  return true;
}

std::string labelName(const TDF_Label& label) {
  Handle(TDataStd_Name) name;
  if (!label.IsNull() && label.FindAttribute(TDataStd_Name::GetID(), name)) {
    TCollection_AsciiString ascii(name->Get());
    return ascii.ToCString();
  }
  return {};
}

// Colors used by KiCad's 3D model generators (kicad-packages3D-generator shader
// colors). These are matched first, so the common cases are classified exactly.
struct KnownColor {
  const char* name;
  float r, g, b;
  bool metal;
  float roughness;
};

const KnownColor kKnownColors[] = {
    {"metal_grey_pins", 0.824f, 0.820f, 0.781f, true, 0.35f},
    {"gold_pins", 0.859f, 0.738f, 0.496f, true, 0.30f},
    {"metal_copper", 0.722f, 0.451f, 0.200f, true, 0.35f},
    {"metal_aluminum", 0.753f, 0.749f, 0.749f, true, 0.40f},
    {"white_body", 0.895f, 0.891f, 0.813f, false, 0.55f},
    {"black_body", 0.148f, 0.145f, 0.145f, false, 0.60f},
    {"brown_body", 0.379f, 0.270f, 0.215f, false, 0.60f},
    {"resistor_black_body", 0.082f, 0.086f, 0.094f, false, 0.60f},
};

const KnownColor* matchKnown(float r, float g, float b) {
  for (const KnownColor& k : kKnownColors) {
    if (std::fabs(k.r - r) < 0.004f && std::fabs(k.g - g) < 0.004f && std::fabs(k.b - b) < 0.004f) return &k;
  }
  return nullptr;
}

bool looksMetallic(float r, float g, float b) {
  const float mx = std::max({r, g, b}), mn = std::min({r, g, b});
  const float lum = 0.2126f * r + 0.7152f * g + 0.0722f * b;
  const float sat = mx > 0 ? (mx - mn) / mx : 0;
  // Silver / tin: light, nearly neutral grey (very light near-white reads as plastic).
  if (sat < 0.07f && lum > 0.55f && lum < 0.88f) return true;
  // Gold / brass: warm yellow-orange, light.
  if (r > 0.65f && r >= g && g >= b && g / r > 0.75f && g / r < 0.92f && b / r > 0.35f && b / r < 0.70f) return true;
  return false;
}

void classify(Submesh& sm, const std::string& hex) {
  Material& m = sm.material;
  if (!sm.hasColor) {
    sm.name = "default";
    m.metallic = 0.0f;
    m.roughness = 0.5f;
    return;
  }
  const float lum = 0.2126f * m.r + 0.7152f * m.g + 0.0722f * m.b;
  bool metal;
  float roughness;
  if (const KnownColor* k = matchKnown(m.r, m.g, m.b)) {
    sm.name = k->name;
    metal = k->metal;
    roughness = k->roughness;
  } else {
    sm.name = "color_" + hex;
    metal = looksMetallic(m.r, m.g, m.b);
    roughness = metal ? 0.35f : (lum < 0.3f ? 0.6f : 0.5f);
  }
  m.metallic = metal ? 1.0f : 0.0f;
  m.roughness = roughness;
}

std::string hexColor(const Material& m) {
  auto c = [](float v) { return std::clamp((int)std::lround(v * 255.0f), 0, 255); };
  char buf[16];
  std::snprintf(buf, sizeof buf, "%02x%02x%02x", c(m.r), c(m.g), c(m.b));
  return buf;
}

// Little-endian writer, independent of host byte order.
struct Writer {
  std::vector<uint8_t> bytes;
  void u32(uint32_t v) {
    for (int i = 0; i < 4; ++i) bytes.push_back((uint8_t)((v >> (8 * i)) & 0xff));
  }
  void f32(float f) {
    uint32_t v;
    std::memcpy(&v, &f, 4);
    u32(v);
  }
  void raw(const void* p, size_t n) {
    const uint8_t* b = static_cast<const uint8_t*>(p);
    bytes.insert(bytes.end(), b, b + n);
  }
};

std::vector<uint8_t> encode(const std::vector<Submesh>& submeshes) {
  Writer w;
  w.raw("PCBM", 4);
  w.u32(1);
  w.u32((uint32_t)submeshes.size());
  for (const Submesh& sm : submeshes) {
    w.u32((uint32_t)sm.name.size());
    w.raw(sm.name.data(), sm.name.size());
    const Material& m = sm.material;
    for (float v : {m.r, m.g, m.b, m.a, m.metallic, m.roughness}) w.f32(v);
    const uint32_t vertexCount = (uint32_t)(sm.positions.size() / 3);
    w.u32(vertexCount);
    w.u32((uint32_t)sm.indices.size());
    for (float v : sm.positions) w.f32(v);
    for (float v : sm.normals) w.f32(v);
    for (uint32_t i : sm.indices) w.u32(i);
  }
  return w.bytes;
}

}  // namespace

int main(int argc, char** argv) {
  Options opt;
  if (!parseArgs(argc, argv, opt)) {
    usage();
    return 2;
  }
  const auto t0 = std::chrono::steady_clock::now();

  // Keep OCCT quiet unless something is actually wrong.
  for (Message_SequenceOfPrinters::Iterator it(Message::DefaultMessenger()->Printers()); it.More(); it.Next()) {
    it.Value()->SetTraceLevel(opt.verbose ? Message_Warning : Message_Fail);
  }

  Handle(XCAFApp_Application) app = XCAFApp_Application::GetApplication();
  Handle(TDocStd_Document) doc;
  app->NewDocument("BinXCAF", doc);
  // Ask the reader to deliver geometry in millimeters, whatever the file unit is.
  XCAFDoc_DocumentTool::SetLengthUnit(doc, 1.0, UnitsMethods_LengthUnit_Millimeter);

  STEPCAFControl_Reader reader;
  reader.SetColorMode(true);
  reader.SetNameMode(true);
  reader.SetLayerMode(false);
  reader.SetPropsMode(false);
  reader.SetGDTMode(false);
  reader.SetMatMode(true);
  reader.SetViewMode(false);
  reader.SetSHUOMode(true);

  if (reader.ReadFile(opt.input.c_str()) != IFSelect_RetDone) {
    std::fprintf(stderr, "error: cannot read STEP file %s\n", opt.input.c_str());
    return 1;
  }
  std::string fileUnits;
  {
    TColStd_SequenceOfAsciiString lengths, angles, solids;
    reader.ChangeReader().FileUnits(lengths, angles, solids);
    for (int i = 1; i <= lengths.Length(); ++i) {
      if (!fileUnits.empty()) fileUnits += ",";
      fileUnits += lengths.Value(i).ToCString();
    }
  }
  if (!reader.Transfer(doc)) {
    std::fprintf(stderr, "error: cannot transfer STEP data from %s\n", opt.input.c_str());
    return 1;
  }

  // Safety net: if the document did not end up in millimeters, scale manually.
  double unitToMM = 1.0;
  {
    Standard_Real scale = 1.0;
    if (XCAFDoc_DocumentTool::GetLengthUnit(doc, scale, UnitsMethods_LengthUnit_Millimeter) && scale > 0) {
      unitToMM = scale;
    }
  }

  Handle(XCAFDoc_ShapeTool) shapeTool = XCAFDoc_DocumentTool::ShapeTool(doc->Main());
  TDF_LabelSequence freeShapes;
  shapeTool->GetFreeShapes(freeShapes);
  if (freeShapes.IsEmpty()) {
    std::fprintf(stderr, "error: no shapes in %s\n", opt.input.c_str());
    return 1;
  }

  // Tessellate in document units (deflection given in mm).
  const auto t1 = std::chrono::steady_clock::now();
  for (const TDF_Label& label : freeShapes) {
    TopoDS_Shape shape = XCAFDoc_ShapeTool::GetShape(label);
    if (shape.IsNull()) continue;
    BRepMesh_IncrementalMesh mesher(shape, opt.deflection / unitToMM, Standard_False, opt.angular, Standard_True);
  }
  const auto t2 = std::chrono::steady_clock::now();

  // Collect triangles grouped by color.
  std::vector<Submesh> submeshes;
  std::map<std::tuple<int, int, int, int>, size_t> byColor;
  long facesWithoutMesh = 0, facesWithoutColor = 0;

  for (XCAFPrs_DocumentExplorer exp(doc, XCAFPrs_DocumentExplorerFlags_OnlyLeafNodes); exp.More(); exp.Next()) {
    const XCAFPrs_DocumentNode& node = exp.Current();
    if (!node.Style.IsVisible()) continue;

    if (opt.verbose) {
      std::fprintf(stderr, "node %s '%s' (%s)\n", node.Id.ToCString(), labelName(node.RefLabel).c_str(),
                   node.Style.IsSetColorSurf() ? "colored" : "no node color");
    }

    for (RWMesh_FaceIterator face(node.RefLabel, node.Location, Standard_True, node.Style); face.More(); face.Next()) {
      if (face.IsEmptyMesh()) {
        ++facesWithoutMesh;
        continue;
      }
      Quantity_ColorRGBA color;
      bool hasColor = false;
      if (face.HasFaceColor()) {
        color = face.FaceColor();
        hasColor = true;
      } else if (!face.FaceStyle().Material().IsNull()) {
        color = face.FaceStyle().Material()->BaseColor();
        hasColor = true;
      } else {
        ++facesWithoutColor;
      }
      // OCCT stores colors as linear RGB and converts STEP COLOUR_RGB values from sRGB on
      // import; Quantity_TOC_sRGB gives back the values exactly as written in the file
      // (which is also how KiCad displays them).
      float r = 0.8f, g = 0.8f, b = 0.8f, a = 1.0f;
      if (hasColor) {
        Standard_Real cr, cg, cb;
        color.GetRGB().Values(cr, cg, cb, Quantity_TOC_sRGB);
        r = (float)cr;
        g = (float)cg;
        b = (float)cb;
        a = color.Alpha();
      }
      auto q = [](float v) { return (int)std::lround(v * 1000.0f); };
      const auto key = hasColor ? std::make_tuple(q(r), q(g), q(b), q(a)) : std::make_tuple(-1, -1, -1, -1);
      auto found = byColor.find(key);
      if (found == byColor.end()) {
        Submesh sm;
        sm.hasColor = hasColor;
        sm.material.r = r;
        sm.material.g = g;
        sm.material.b = b;
        sm.material.a = a;
        submeshes.push_back(std::move(sm));
        found = byColor.emplace(key, submeshes.size() - 1).first;
      }
      Submesh& sm = submeshes[found->second];

      const uint32_t base = (uint32_t)(sm.positions.size() / 3);
      for (int i = face.NodeLower(); i <= face.NodeUpper(); ++i) {
        const gp_Pnt p = face.NodeTransformed(i);
        const gp_Dir n = face.NormalTransformed(i);
        sm.positions.push_back((float)(p.X() * unitToMM));
        sm.positions.push_back((float)(p.Y() * unitToMM));
        sm.positions.push_back((float)(p.Z() * unitToMM));
        sm.normals.push_back((float)n.X());
        sm.normals.push_back((float)n.Y());
        sm.normals.push_back((float)n.Z());
      }
      const int lower = face.NodeLower();
      for (int t = face.ElemLower(); t <= face.ElemUpper(); ++t) {
        int i1, i2, i3;
        face.TriangleOriented(t).Get(i1, i2, i3);
        if (i1 == i2 || i2 == i3 || i1 == i3) continue;
        sm.indices.push_back(base + (uint32_t)(i1 - lower));
        sm.indices.push_back(base + (uint32_t)(i2 - lower));
        sm.indices.push_back(base + (uint32_t)(i3 - lower));
      }
    }
  }

  // Drop empty submeshes, name and classify the rest.
  submeshes.erase(std::remove_if(submeshes.begin(), submeshes.end(), [](const Submesh& s) { return s.indices.empty(); }),
                  submeshes.end());
  if (submeshes.empty()) {
    std::fprintf(stderr, "error: no triangles produced for %s\n", opt.input.c_str());
    return 1;
  }
  std::map<std::string, int> nameCount;
  for (Submesh& sm : submeshes) {
    classify(sm, hexColor(sm.material));
    if (int n = nameCount[sm.name]++) sm.name += "_" + std::to_string(n);
  }

  const std::vector<uint8_t> bytes = encode(submeshes);
  {
    std::ofstream out(opt.output, std::ios::binary | std::ios::trunc);
    if (!out) {
      std::fprintf(stderr, "error: cannot write %s\n", opt.output.c_str());
      return 1;
    }
    out.write(reinterpret_cast<const char*>(bytes.data()), (std::streamsize)bytes.size());
    if (!out) {
      std::fprintf(stderr, "error: write failed for %s\n", opt.output.c_str());
      return 1;
    }
  }
  const auto t3 = std::chrono::steady_clock::now();

  // Summary.
  float lo[3] = {INFINITY, INFINITY, INFINITY}, hi[3] = {-INFINITY, -INFINITY, -INFINITY};
  size_t vertices = 0, triangles = 0;
  for (const Submesh& sm : submeshes) {
    vertices += sm.positions.size() / 3;
    triangles += sm.indices.size() / 3;
    for (size_t i = 0; i < sm.positions.size(); ++i) {
      lo[i % 3] = std::min(lo[i % 3], sm.positions[i]);
      hi[i % 3] = std::max(hi[i % 3], sm.positions[i]);
    }
  }
  auto ms = [](auto a, auto b) { return (long)std::chrono::duration_cast<std::chrono::milliseconds>(b - a).count(); };
  std::printf("%s -> %s\n", opt.input.c_str(), opt.output.c_str());
  std::printf("  file units: %s (scale to mm: %g)\n", fileUnits.empty() ? "?" : fileUnits.c_str(), unitToMM);
  std::printf("  %zu submeshes, %zu vertices, %zu triangles, %zu bytes\n", submeshes.size(), vertices, triangles,
              bytes.size());
  std::printf("  bounds mm: x %.3f..%.3f  y %.3f..%.3f  z %.3f..%.3f  (size %.3f x %.3f x %.3f)\n", lo[0], hi[0], lo[1],
              hi[1], lo[2], hi[2], hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]);
  for (const Submesh& sm : submeshes) {
    const Material& m = sm.material;
    std::printf("  - %-22s rgba %.3f %.3f %.3f %.2f  metallic %.1f roughness %.2f  %zu tris\n", sm.name.c_str(), m.r, m.g,
                m.b, m.a, m.metallic, m.roughness, sm.indices.size() / 3);
  }
  if (facesWithoutColor) std::printf("  warning: %ld faces had no color (gray default used)\n", facesWithoutColor);
  if (facesWithoutMesh) std::printf("  warning: %ld faces could not be triangulated\n", facesWithoutMesh);
  std::printf("  time: read %ld ms, mesh %ld ms, export %ld ms, total %ld ms\n", ms(t0, t1), ms(t1, t2), ms(t2, t3),
              ms(t0, t3));
  return 0;
}
