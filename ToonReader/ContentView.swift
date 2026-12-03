import SwiftUI
import WebKit
import Combine
import UIKit

struct SavedChapter: Identifiable, Codable {
    var id: UUID = UUID()
    var title: String
    var folder: String
    var files: [String]
    var savedAt: Date = Date()
}

final class ReaderModel: ObservableObject {
    @Published var address = "https://www.toongod.org/"
    @Published var pageTitle = "ToonReader"
    @Published var status = "Open a chapter on Toongod, then tap Collect images."
    @Published var imageURLs: [String] = []
    @Published var chapters: [SavedChapter] = []
    weak var webView: WKWebView?

    func collectImages() {
        let js = """
        (async () => {
          const sleep = ms => new Promise(r => setTimeout(r, ms));
          const found = new Set();
          const scan = () => document.querySelectorAll('img').forEach(img => {
            [img.currentSrc, img.src, img.getAttribute('data-src'), img.getAttribute('data-lazy-src'), img.getAttribute('data-original')]
              .filter(Boolean).forEach(u => { try { const x = new URL(u, location.href); if (/^https?:$/.test(x.protocol)) found.add(x.href); } catch(e) {} });
          });
          scan();
          let last = 0;
          for (let i = 0; i < 80; i++) {
            window.scrollBy(0, Math.max(500, window.innerHeight * 0.8));
            await sleep(350);
            scan();
            if (window.scrollY === last && window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 5) break;
            last = window.scrollY;
          }
          window.scrollTo(0, 0);
          return { title: document.title, urls: Array.from(found) };
        })();
        """
        webView?.evaluateJavaScript(js) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error { self.status = "Image scan failed: \(error.localizedDescription)"; return }
                guard let value = result as? [String: Any] else { self.status = "No image results returned."; return }
                self.pageTitle = value["title"] as? String ?? "Chapter"
                self.imageURLs = value["urls"] as? [String] ?? []
                self.status = "Found \(self.imageURLs.count) image URLs."
            }
        }
    }

    func saveCurrentChapter() {
        guard let webView, !imageURLs.isEmpty else { status = "Collect images first."; return }
        status = "Downloading \(imageURLs.count) images…"
        let safeTitle = pageTitle.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let js = """
        (async () => {
          const urls = \(jsonArray(imageURLs));
          const output = [];
          for (let i = 0; i < urls.length; i++) {
            try {
              const response = await fetch(urls[i], { credentials: 'include' });
              if (!response.ok) throw new Error('HTTP ' + response.status);
              const blob = await response.blob();
              const dataURL = await new Promise((resolve, reject) => {
                const reader = new FileReader(); reader.onload = () => resolve(reader.result); reader.onerror = reject; reader.readAsDataURL(blob);
              });
              output.push({ index: i, data: dataURL, type: blob.type || 'image/jpeg' });
            } catch (e) { output.push({ index: i, error: String(e) }); }
          }
          return output;
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error { self.status = "Download failed: \(error.localizedDescription)"; return }
                guard let items = result as? [[String: Any]] else { self.status = "Download returned no files."; return }
                let fm = FileManager.default
                do {
                    let root = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                    let folder = root.appendingPathComponent("Library/\(safeTitle)", isDirectory: true)
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    var names: [String] = []
                    var failures = 0
                    for item in items {
                        guard let dataString = item["data"] as? String,
                              let comma = dataString.firstIndex(of: ","),
                              let data = Data(base64Encoded: String(dataString[dataString.index(after: comma)...])) else { failures += 1; continue }
                        let index = (item["index"] as? Int ?? names.count) + 1
                        let ext = (item["type"] as? String)?.contains("png") == true ? "png" : "jpg"
                        let name = String(format: "%04d.%@", index, ext)
                        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
                        names.append(name)
                    }
                    self.chapters.insert(SavedChapter(title: safeTitle, folder: folder.lastPathComponent, files: names), at: 0)
                    self.status = "Saved \(names.count) images; \(failures) failed. Open Library to read offline."
                } catch { self.status = "Could not save chapter: \(error.localizedDescription)" }
            }
        }
    }

    private func jsonArray(_ values: [String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values),
              let string = String(data: data, encoding: .utf8) else { return "[]" }
        return string
    }
}

struct ContentView: View {
    @StateObject private var model = ReaderModel()
    @State private var showLibrary = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    TextField("Enter a Toongod URL", text: $model.address)
                        .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    Button("Go") { model.webView?.load(URLRequest(url: URL(string: model.address) ?? URL(string: "https://www.toongod.org/")!)) }
                }.padding(8)
                WebBrowser(model: model)
                VStack(spacing: 8) {
                    Text(model.status).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Button("Collect images") { model.collectImages() }.buttonStyle(.borderedProminent)
                        Button("Save chapter") { model.saveCurrentChapter() }.buttonStyle(.bordered)
                        Button("Library") { showLibrary = true }.buttonStyle(.bordered)
                    }
                }.padding(10).background(.bar)
            }
            .navigationTitle("ToonReader").navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showLibrary) { LibraryView(model: model) }
            .preferredColorScheme(.dark)
        }
    }
}

struct WebBrowser: UIViewRepresentable {
    @ObservedObject var model: ReaderModel
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        model.webView = view
        view.load(URLRequest(url: URL(string: "https://www.toongod.org/")!))
        return view
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
            return nil
        }
    }
}

struct LibraryView: View {
    @ObservedObject var model: ReaderModel
    var body: some View {
        NavigationStack {
            List {
                if model.chapters.isEmpty { Text("No chapters saved yet.").foregroundStyle(.secondary) }
                ForEach(model.chapters) { chapter in
                    NavigationLink(chapter.title) { OfflineChapterView(chapter: chapter) }
                }
            }.navigationTitle("Offline Library")
        }.preferredColorScheme(.dark)
    }
}

struct OfflineChapterView: View {
    let chapter: SavedChapter
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(chapter.files, id: \.self) { file in
                    if let image = loadImage(file: file, folder: chapter.folder) { image.resizable().scaledToFit() }
                }
            }
        }.background(.black).navigationTitle(chapter.title).navigationBarTitleDisplayMode(.inline)
    }
    private func loadImage(file: String, folder: String) -> Image? {
        guard let root = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false) else { return nil }
        let url = root.appendingPathComponent("Library/\(folder)/\(file)")
        guard let data = try? Data(contentsOf: url), let uiImage = UIImage(data: data) else { return nil }
        return Image(uiImage: uiImage)
    }
}
