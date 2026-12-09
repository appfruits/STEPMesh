// Reference measures from Open CASCADE Technology, for comparing STEPMesh against it.
//
// This tool is for development only and is not part of the STEPMesh library. It links OCCT
// (LGPL 2.1 with the Open CASCADE exception), which you build yourself; see README.md.
//
// Usage: occt_reference <root folder> <relative path>...   (or paths on standard input)
// Prints one line of JSON per file: faces, faces without triangles, triangles, area, volume, bounds.

#include <BRepBndLib.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <Bnd_Box.hxx>
#include <Message.hxx>
#include <Message_Messenger.hxx>
#include <RWMesh_FaceIterator.hxx>
#include <STEPCAFControl_Reader.hxx>
#include <Standard_Failure.hxx>
#include <TDocStd_Document.hxx>
#include <XCAFApp_Application.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>
#include <XCAFPrs_DocumentExplorer.hxx>

#include <algorithm>
#include <cstdlib>
#include <chrono>
#include <cmath>
#include <iostream>
#include <string>

static std::string escape(const std::string &s) {
    std::string out;
    for (char c : s) {
        if (c == '"' || c == '\\') out += '\\';
        out += c;
    }
    return out;
}

static void measure(const std::string &root, const std::string &relative) {
    auto start = std::chrono::steady_clock::now();
    std::string path = root + "/" + relative;
    occ::handle<XCAFApp_Application> application = XCAFApp_Application::GetApplication();
    occ::handle<TDocStd_Document> document;
    application->NewDocument("MDTV-XCAF", document);
    long faces = 0, emptyFaces = 0, triangles = 0;
    double area = 0, volume = 0;
    double lo[3] = {1e300, 1e300, 1e300}, hi[3] = {-1e300, -1e300, -1e300};
    std::string error;
    try {
        XCAFDoc_DocumentTool::SetLengthUnit(document, 1.0, UnitsMethods_LengthUnit_Millimeter);
        STEPCAFControl_Reader reader;
        reader.SetColorMode(true);
        reader.SetNameMode(false);
        reader.SetLayerMode(false);
        reader.SetPropsMode(false);
        reader.SetGDTMode(false);
        reader.SetMatMode(false);
        reader.SetViewMode(false);
        if (reader.ReadFile(path.c_str()) != IFSelect_RetDone || !reader.Transfer(document)) {
            error = "unreadable";
        } else {
            occ::handle<XCAFDoc_ShapeTool> shapes = XCAFDoc_DocumentTool::ShapeTool(document->Main());
            NCollection_Sequence<TDF_Label> roots;
            shapes->GetFreeShapes(roots);
            for (NCollection_Sequence<TDF_Label>::Iterator r(roots); r.More(); r.Next()) {
                TopoDS_Shape shape = XCAFDoc_ShapeTool::GetShape(r.Value());
                if (shape.IsNull()) continue;
                Bnd_Box box;
                BRepBndLib::Add(shape, box);
                if (box.IsVoid()) continue;
                double linear = std::max(std::sqrt(box.SquareExtent()) * 0.002, 0.001);
                BRepMesh_IncrementalMesh mesher(shape, linear, false, 0.3, true);
            }
            for (XCAFPrs_DocumentExplorer explorer(document, roots, XCAFPrs_DocumentExplorerFlags_OnlyLeafNodes);
                 explorer.More(); explorer.Next()) {
                const XCAFPrs_DocumentNode &node = explorer.Current();
                for (RWMesh_FaceIterator face(node.RefLabel, node.Location, true, node.Style); face.More(); face.Next()) {
                    faces++;
                    if (face.IsEmpty()) {
                        emptyFaces++;
                        continue;
                    }
                    double faceArea = 0, faceFlux = 0;
                    for (int index = face.ElemLower(); index <= face.ElemUpper(); ++index) {
                        Poly_Triangle t = face.TriangleOriented(index);
                        int a, b, c;
                        t.Get(a, b, c);
                        gp_Pnt pa = face.NodeTransformed(a), pb = face.NodeTransformed(b), pc = face.NodeTransformed(c);
                        gp_Vec ab(pa, pb), ac(pa, pc);
                        area += ab.Crossed(ac).Magnitude() / 2;
                        faceArea += ab.Crossed(ac).Magnitude() / 2;
                        faceFlux += gp_Vec(pa.XYZ()).Dot(gp_Vec(pb.XYZ()).Crossed(gp_Vec(pc.XYZ()))) / 6;
                        volume += gp_Vec(pa.XYZ()).Dot(gp_Vec(pb.XYZ()).Crossed(gp_Vec(pc.XYZ()))) / 6;
                        for (const gp_Pnt &p : {pa, pb, pc}) {
                            double xyz[3] = {p.X(), p.Y(), p.Z()};
                            for (int k = 0; k < 3; k++) {
                                lo[k] = std::min(lo[k], xyz[k]);
                                hi[k] = std::max(hi[k], xyz[k]);
                            }
                        }
                        triangles++;
                    }
                    if (getenv("OCCT_AREAS")) std::cerr << "area " << faceArea << " flux " << faceFlux << std::endl;
                }
            }
        }
    } catch (const Standard_Failure &) {
        error = "occt failure";
    } catch (...) {
        error = "exception";
    }
    if (!document.IsNull() && document->IsOpened()) application->Close(document);
    double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
    std::cout << "{\"path\":\"" << escape(relative) << "\"";
    if (!error.empty()) std::cout << ",\"error\":\"" << error << "\"";
    std::cout << ",\"faces\":" << faces << ",\"emptyFaces\":" << emptyFaces << ",\"triangles\":" << triangles
              << ",\"area\":" << area << ",\"volume\":" << volume << ",\"ms\":" << ms;
    if (triangles > 0) {
        std::cout << ",\"bounds\":[" << lo[0] << "," << lo[1] << "," << lo[2] << "," << hi[0] << "," << hi[1] << "," << hi[2] << "]";
    }
    std::cout << "}" << std::endl;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::cerr << "usage: occt_reference <root> [relative paths...]" << std::endl;
        return 1;
    }
    auto messenger = Message::DefaultMessenger();
    if (!messenger.IsNull()) messenger->ChangePrinters().Clear();
    std::cout.precision(10);
    std::string root = argv[1];
    if (argc > 2) {
        for (int i = 2; i < argc; i++) measure(root, argv[i]);
    } else {
        std::string line;
        while (std::getline(std::cin, line)) {
            if (!line.empty()) measure(root, line);
        }
    }
    return 0;
}
