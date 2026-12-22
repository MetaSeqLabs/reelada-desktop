// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import ClipRayCore

// Older task snapshots omit artwork. Derive only a public YouTube CDN path, never
// forwarding query strings, credentials or arbitrary node-provided hosts.
enum YouTubeArtwork {
  static func url(for source: URL, highResolution: Bool = true) -> URL? {
    guard let host = source.host?.lowercased(),
          ["https", "http"].contains(source.scheme?.lowercased() ?? "") else { return nil }
    let parts = source.path.split(separator: "/")
    let id: String?
    if host == "youtu.be" {
      id = parts.first.map(String.init)
    } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
      if parts.first == "watch" {
        id = URLComponents(url: source, resolvingAgainstBaseURL: false)?
          .queryItems?.first { $0.name == "v" }?.value
      } else if parts.count == 2, ["shorts", "embed", "live"].contains(String(parts[0])) {
        id = String(parts[1])
      } else { return nil }
    } else { return nil }
    guard let id, id.utf8.count == 11,
          id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
    let size = highResolution ? "maxresdefault" : "hqdefault"
    return URL(string: "https://i.ytimg.com/vi/\(id)/\(size).jpg")
  }
}

struct VideoThumbnail<Placeholder: View>: View {
  let task: DownloadTask
  let placeholder: Placeholder

  var body: some View {
    let primary = task.thumbnailURL ?? YouTubeArtwork.url(for: task.sourceURL)
    AsyncImage(url: primary) { phase in
      if let image = phase.image {
        image.resizable().scaledToFill()
      } else if phase.error != nil,
                let fallback = YouTubeArtwork.url(for: task.sourceURL, highResolution: false),
                fallback != primary {
        AsyncImage(url: fallback) { result in
          if let image = result.image {
            image.resizable().scaledToFill()
          } else if result.error != nil {
            filePreview
          } else { placeholder }
        }
      } else if primary == nil || phase.error != nil {
        filePreview
      } else {
        placeholder
      }
    }
  }

  @ViewBuilder private var filePreview: some View {
    if task.state == .completed, task.targetPath != nil || task.previewShare != nil {
      FilePreview(task: task, placeholder: placeholder).id(task.id)
    } else { placeholder }
  }
}

private struct FilePreview<Placeholder: View>: View {
  let task: DownloadTask
  let placeholder: Placeholder
  @State private var frame: NSImage?

  var body: some View {
    Group {
      if let frame {
        Image(nsImage: frame).resizable().scaledToFill()
      } else { placeholder }
    }.task {
      let local = task.targetPath
      let share = task.previewShare
      let file = await Task.detached(priority: .utility) {
        local ?? share?.mountedURL()
      }.value
      guard !Task.isCancelled, let file, file.isFileURL, !file.hasDirectoryPath,
            ["mp4","mov","m4v","webm","mkv"].contains(file.pathExtension.lowercased()) else { return }
      if let data = await PreviewFrames.shared.jpeg(for: file), !Task.isCancelled {
        frame = NSImage(data: data)
      }
    }
  }
}

// Serialize first-frame reads, especially over SMB. Never ask FFmpeg to
// open a network stream or infer a playlist from untrusted file contents.
actor PreviewFrames {
  static let shared = PreviewFrames()
  private let cache = NSCache<NSURL, NSData>()

  init() { cache.countLimit = 64 }

  func jpeg(for file: URL) -> Data? {
    guard !Task.isCancelled, file.isFileURL, !file.hasDirectoryPath,
          let tool = ExecutableLocator(inheritedPath: nil).executableURL(named: "ffmpeg") else { return nil }
    let format: String
    switch file.pathExtension.lowercased() {
    case "mov", "mp4", "m4v": format = "mov"
    case "webm", "mkv": format = "matroska"
    default: return nil
    }
    if let hit = cache.object(forKey: file as NSURL) { return hit as Data }
    let process = Process()
    let pipe = Pipe()
    process.executableURL = tool
    process.arguments = ["-v","error","-nostdin","-threads","1","-protocol_whitelist","file",
                         "-f",format,"-i",file.path,"-frames:v","1","-vf",
                         "scale=640:360:force_original_aspect_ratio=decrease",
                         "-f","image2pipe","-vcodec","mjpeg","pipe:1"]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
      if process.isRunning { process.terminate() }
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0, !data.isEmpty else { return nil }
    cache.setObject(data as NSData, forKey: file as NSURL)
    return data
  }
}
