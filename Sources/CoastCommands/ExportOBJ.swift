import CoastCore
import CoastRenderer
import Foundation

func exportOBJ(_ mesh: CoastMesh, to url: URL) throws {
    // Stream the text in chunks so large diagnostic exports have bounded overhead.
    let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).obj")
    guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw RenderFailure("Could not create the mesh export.") }
    defer { try? FileManager.default.removeItem(at: temporary) }
    let file = try FileHandle(forWritingTo: temporary)
    var chunk = "# Palawan coastal mesh. Metres, Y up.\n"
    func append(_ line: String) throws {
        chunk += line
        if chunk.utf8.count > 131_072 {
            try file.write(contentsOf: Data(chunk.utf8))
            chunk.removeAll(keepingCapacity: true)
        }
    }
    for v in mesh.vertices {
        let p = v.positionMaterial
        try append("v \(p.x) \(p.y) \(p.z)\n")
    }
    for v in mesh.vertices {
        let n = v.normalShade
        try append("vn \(n.x) \(n.y) \(n.z)\n")
    }
    let groups = ["Shelf", "Limestone", "Canopy", "Wood", "Palm", "LeafSprays", "Reef", "ForestedRidge", "CoastalTrees", "SeaWornLedges", "PalmTrunks", "DryLeaves", "ShellFragments"]
    var group = -1
    for i in stride(from: 0, to: mesh.indices.count, by: 3) {
        let a = mesh.indices[i] + 1, b = mesh.indices[i + 1] + 1, c = mesh.indices[i + 2] + 1
        let m = Int(mesh.vertices[Int(a - 1)].positionMaterial.w)
        if m != group { try append("g \(groups[m])\n"); group = m }
        try append("f \(a)//\(a) \(b)//\(b) \(c)//\(c)\n")
    }
    try file.write(contentsOf: Data(chunk.utf8))
    try file.close()
    if FileManager.default.fileExists(atPath: url.path) {
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
    } else { try FileManager.default.moveItem(at: temporary, to: url) }
}
