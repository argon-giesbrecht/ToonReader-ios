import SwiftUI
import WebKit
import Combine
import UIKit

// MARK: - Saved content models

/// A bookmark remembers an online page. It is intentionally separate from
/// SavedChapter, which represents image files downloaded for offline reading.
struct ReadingBookmark: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var url: String
    var savedAt: Date = Date()
    // Optional fields allow older locally-saved bookmarks to keep decoding.
    var progress: Double? = nil
    var lastReadAt: Date? = nil
}

struct SavedChapter: Identifiable, Codable {
    var id: UUID = UUID()
    var title: String
    var folder: String
    var files: [String]
    var savedAt: Date = Date()
}

// MARK: - App state and persistence

@MainActor
final class ReaderModel: ObservableObject {
    @Published var address = "https://www.toongod.org/"
    @Published var pageTitle = "ToonReader"
    @Published var status = "Open a chapter, then save it to your Reading List."
    // Immersive reader presentation state, driven by embedded-page scroll/tap events.
    @Published var readerChromeVisible = true
    @Published var readerProgress = 0.0

    func handleReaderChromeEvent(_ payload: [String: Any]) {
        if let progress = payload["progress"] as? Double {
            readerProgress = min(max(progress, 0), 1)
        }
        switch payload["kind"] as? String {
        case "toggle":
            readerChromeVisible.toggle()
        case "scroll":
            if let direction = payload["direction"] as? String {
                if direction == "down" { readerChromeVisible = false }
                else if direction == "up" { readerChromeVisible = true }
            }
        default:
            break
        }
    }
    // Temporary diagnostics for identifying the wrapper that leaves blank ad space.
    @Published var inspectionReport = "Open a page, then tap Inspect Page."

    func inspectPage() {
        let js = """
        (() => {
          const history = window.__toonReaderAdDebug || [];
          const candidates = Array.from(document.querySelectorAll('div, section, article, aside, iframe'))
            .map(el => {
              const r = el.getBoundingClientRect();
              const style = getComputedStyle(el);
              return { tag: el.tagName.toLowerCase(), id: el.id || '', className: (typeof el.className === 'string' ? el.className : '').slice(0, 180),
                width: Math.round(r.width), height: Math.round(r.height), top: Math.round(r.top + window.scrollY),
                display: style.display, visibility: style.visibility, minHeight: style.minHeight,
                childTags: Array.from(el.children).slice(0, 8).map(c => c.tagName.toLowerCase()).join(','),
                text: (el.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 100) };
            })
            .filter(x => x.width > 180 && x.height > 100 && x.height < 900 && (x.text === '' || /ad|advert|sponsor|live/i.test(x.className + ' ' + x.id + ' ' + x.text)))
            .slice(0, 35);
          return JSON.stringify({ page: location.href, title: document.title, removedAdAncestors: history, possiblePlaceholders: candidates }, null, 2);
        })();
        """
        webView?.evaluateJavaScript(js) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.inspectionReport = "Inspection failed: \(error.localizedDescription)"
                } else if let report = result as? String {
                    self.inspectionReport = report
                } else {
                    self.inspectionReport = "The page did not return an inspection report."
                }
            }
        }
    }
    @Published var imageURLs: [String] = []
    @Published var showDownloadProgress = false
    @Published var isDownloading = false
    @Published var downloadCompleted = 0
    @Published var downloadTotal = 0
    @Published var downloadFailures = 0
    @Published var downloadMessage = "Preparing downloadâ€¦"
    private var downloadTask: Task<Void, Never>?    @Published var chapters: [SavedChapter] = []
    @Published private(set) var bookmarks: [ReadingBookmark] = []

    // The WebView is owned by SwiftUI. A weak reference avoids retaining it.
    weak var webView: WKWebView?

    // UserDefaults is appropriate for this small collection of URLs and titles.
    private let bookmarksKey = "ToonReader.ReadingBookmarks"

    init() {
        loadBookmarks()
    }

    private func loadBookmarks() {
        guard let data = UserDefaults.standard.data(forKey: bookmarksKey) else { return }
        do {
            bookmarks = try JSONDecoder().decode([ReadingBookmark].self, from: data)
        } catch {
            // A bad/old saved value should not prevent the browser from launching.
            status = "Could not load Reading List: \(error.localizedDescription)"
        }
    }

    private func persistBookmarks() {
        do {
            let data = try JSONEncoder().encode(bookmarks)
            UserDefaults.standard.set(data, forKey: bookmarksKey)
        } catch {
            status = "Could not save Reading List: \(error.localizedDescription)"
        }
    }

    /// Save the real URL and title from WKWebView, not just the editable address field.
    func addCurrentPageToReadingList() {
        guard let url = webView?.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            status = "Open a webpage before adding it to your Reading List."
            return
        }

        let urlString = url.absoluteString
        let title = webView?.title?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty ?? url.host ?? "Untitled page"

        // Update an existing bookmark rather than creating duplicate URLs.
        if let index = bookmarks.firstIndex(where: { $0.url == urlString }) {
            bookmarks[index].title = title
            bookmarks[index].savedAt = Date()
            bookmarks[index].lastReadAt = Date()
            status = "Updated '\(title)' in your Reading List."
        } else {
            bookmarks.insert(ReadingBookmark(
                title: title,
                url: urlString,
                progress: 0,
                lastReadAt: Date()
            ), at: 0)
            status = "Added '\(title)' to your Reading List."
        }
        persistBookmarks()
    }

    /// Record normalized scroll progress (0.0 at the top, 1.0 at the bottom).
    /// Only saved pages are tracked, and writes are throttled to meaningful changes.
    func recordReadingProgress(urlString: String, progress: Double) {
        guard let index = bookmarks.firstIndex(where: { $0.url == urlString }) else { return }
        let value = min(max(progress, 0), 1)
        guard abs((bookmarks[index].progress ?? 0) - value) >= 0.01 else { return }
        bookmarks[index].progress = value
        bookmarks[index].lastReadAt = Date()
        persistBookmarks()
    }

    /// Return a saved page's last position so the browser can restore it.
    func readingProgress(for url: URL?) -> Double? {
        guard let url,
              let bookmark = bookmarks.first(where: { $0.url == url.absoluteString }),
              let progress = bookmark.progress,
              progress > 0.01 else { return nil }
        return min(max(progress, 0), 1)
    }

    func deleteBookmarks(at offsets: IndexSet) {
        bookmarks.remove(atOffsets: offsets)
        persistBookmarks()
    }

    /// Open a saved URL in the embedded browser.
    func openBookmark(_ bookmark: ReadingBookmark) {
        guard let url = URL(string: bookmark.url) else {
            status = "That saved URL is invalid."
            return
        }
        address = bookmark.url
        webView?.load(URLRequest(url: url))
    }

    /// Identify a Toongod series independently of its chapter number.
    /// Example: /webtoon/my-comic/chapter-11/ and chapter-12/ share one key.
    private func toongodSeriesKey(for url: URL) -> String? {
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 3,
              parts[0].lowercased() == "webtoon",
              parts.contains(where: { $0.lowercased().hasPrefix("chapter") }) else {
            return nil
        }
        return "/" + parts[0].lowercased() + "/" + parts[1].lowercased() + "/"
    }

    /// If a saved comic navigates to another chapter in the same series,
    /// move its existing Reading List entry to that chapter instead of
    /// creating a separate bookmark for every chapter.
    private func advanceReadingListEntry(to url: URL, title: String) {
        guard let newSeriesKey = toongodSeriesKey(for: url),
              let index = bookmarks.firstIndex(where: { bookmark in
                  guard let savedURL = URL(string: bookmark.url),
                        let savedSeriesKey = toongodSeriesKey(for: savedURL) else {
                      return false
                  }
                  return savedSeriesKey == newSeriesKey
              }) else {
            return
        }

        let newURL = url.absoluteString
        let changed = bookmarks[index].url != newURL || bookmarks[index].title != title
        guard changed else { return }

        bookmarks[index].url = newURL
        bookmarks[index].title = title
        // A new chapter starts at the top; subsequent scrolling records its progress.
        bookmarks[index].progress = 0
        bookmarks[index].lastReadAt = Date()
        persistBookmarks()
        status = "Reading List updated to \(title)."
    }

    /// Keep the address field and displayed title synchronized with browser navigation.
    func pageDidChange(url: URL?, title: String?) {
        guard let url else { return }
        readerChromeVisible = true
        readerProgress = 0
        address = url.absoluteString
        pageTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? url.host ?? "ToonReader"
        advanceReadingListEntry(to: url, title: pageTitle)
    }
    func navigateToAddress() {
        guard let url = URL(string: address),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            status = "Enter a valid webpage URL beginning with https://"
            return
        }
        webView?.load(URLRequest(url: url))
    }

    // MARK: Image collection
    // This scan is deliberately synchronous and never changes the page's scroll position.
    func collectImages() {
        guard let webView else {
            status = "Open a chapter before collecting images."
            return
        }

        let js = """
        (() => {
          const candidates = [];
          const seen = new Set();
          const add = (raw, img) => {
            if (!raw) return;
            try {
              const url = new URL(raw, location.href);
              if (!/^https?:$/.test(url.protocol) || seen.has(url.href)) return;
              seen.add(url.href);
              const rect = img ? img.getBoundingClientRect() : null;
              const width = Math.max(img?.naturalWidth || 0, img?.width || 0, rect?.width || 0);
              const height = Math.max(img?.naturalHeight || 0, img?.height || 0, rect?.height || 0);
              // Exclude tiny interface graphics, but retain panels whose dimensions
              // have not loaded yet (lazy images commonly report zero at this stage).
              if (width > 0 && height > 0 && width < 90 && height < 90) return;
              candidates.push(url.href);
            } catch (_) {}
          };

          document.querySelectorAll('img').forEach(img => {
            add(img.currentSrc, img);
            add(img.getAttribute('src'), img);
            add(img.getAttribute('data-src'), img);
            add(img.getAttribute('data-lazy-src'), img);
            add(img.getAttribute('data-original'), img);
            add(img.getAttribute('data-original-src'), img);
          });

          document.querySelectorAll('picture source[srcset]').forEach(source => {
            const first = (source.getAttribute('srcset') || '').split(',')[0].trim().split(/\s+/)[0];
            add(first, null);
          });

          return { title: document.title, urls: candidates };
        })();
        """

        webView.evaluateJavaScript(js) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.imageURLs = []
                    self.status = "Image scan failed: \(error.localizedDescription)"
                    return
                }
                guard let value = result as? [String: Any] else {
                    self.imageURLs = []
                    self.status = "The page did not return image results."
                    return
                }
                self.pageTitle = (value["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "Chapter"
                self.imageURLs = value["urls"] as? [String] ?? []
                self.status = self.imageURLs.isEmpty
                    ? "No image elements were found in the current page DOM."
                    : "Found \(self.imageURLs.count) image URLs without moving the page. Some not-yet-loaded lazy images may not be available."
            }
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadMessage = "Cancellingâ€¦"
    }

    func saveCurrentChapter() {
        guard !isDownloading else {
            status = "A chapter download is already running."
            return
        }
        guard !imageURLs.isEmpty else {
            status = "Collect images first."
            return
        }
        guard let webView, let chapterURL = webView.url else {
            status = "Open a chapter before saving it."
            return
        }

        let urls = imageURLs
        let title = pageTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeTitle = title.isEmpty ? "Chapter" : title
        let userAgent = webView.customUserAgent ?? "Mozilla/5.0"
        let cookieStore = webView.configuration.websiteDataStore.httpCookieStore

        isDownloading = true
        showDownloadProgress = true
        downloadCompleted = 0
        downloadTotal = urls.count
        downloadFailures = 0
        downloadMessage = "Starting downloadâ€¦"

        downloadTask = Task { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            var temporaryFolder: URL?

            do {
                let root = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
                try fm.createDirectory(at: libraryRoot, withIntermediateDirectories: true)

                let temp = libraryRoot.appendingPathComponent(".download-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: temp, withIntermediateDirectories: true)
                temporaryFolder = temp

                let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
                    cookieStore.getAllCookies { continuation.resume(returning: // MARK: Image collection
    // The existing image collector is retained for this update. Its JavaScript
    // returns a Promise; evaluateJavaScript may not bridge that Promise reliably.
    // We should repair and test image collection as a separate follow-up.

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
          let last = -1;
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
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.status = "Image scan failed: \(error.localizedDescription)"
                    return
                }
                guard let value = result as? [String: Any] else {
                    self.status = "No image results returned."
                    return
                }
                self.pageTitle = value["title"] as? String ?? "Chapter"
                self.imageURLs = value["urls"] as? [String] ?? []
                self.status = "Found \(self.imageURLs.count) image URLs."
            }
        }
    }

    func saveCurrentChapter() {
        guard let webView, !imageURLs.isEmpty else {
            status = "Collect images first."
            return
        }
        status = "Downloading \(imageURLs.count) imagesâ€¦"
        let safeTitle = pageTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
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
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.status = "Download failed: \(error.localizedDescription)"
                    return
                }
                guard let items = result as? [[String: Any]] else {
                    self.status = "Download returned no files."
                    return
                }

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
                              let data = Data(base64Encoded: String(dataString[dataString.index(after: comma)...])) else {
                            failures += 1
                            continue
                        }
                        let index = (item["index"] as? Int ?? names.count) + 1
                        let ext = (item["type"] as? String)?.contains("png") == true ? "png" : "jpg"
                        let name = String(format: "%04d.%@", index, ext)
                        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
                        names.append(name)
                    }

                    self.chapters.insert(
                        SavedChapter(title: safeTitle, folder: folder.lastPathComponent, files: names),
                        at: 0
                    )
                    self.status = "Saved \(names.count) images; \(failures) failed. Open Offline Library to read."
                } catch {
                    self.status = "Could not save chapter: \(error.localizedDescription)"
                }
            }
        }
    }

    private func jsonArray(_ values: [String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values),
              let string = String(data: data, encoding: .utf8) else { return "[]" }
        return string
    }) }
                }
                let cookieHeader = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"]

                var savedNames: [String] = []
                var failures = 0

                for (offset, urlString) in urls.enumerated() {
                    try Task.checkCancellation()
                    guard let url = URL(string: urlString) else {
                        failures += 1
                        downloadCompleted = offset + 1
                        downloadFailures = failures
                        continue
                    }

                    do {
                        var request = URLRequest(url: url)
                        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                        request.setValue(chapterURL.absoluteString, forHTTPHeaderField: "Referer")
                        if let cookieHeader {
                            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
                        }
                        request.timeoutInterval = 45

                        let (data, response) = try await URLSession.shared.data(for: request)
                        try Task.checkCancellation()

                        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                            throw URLError(.badServerResponse)
                        }
                        guard UIImage(data: data) != nil else {
                            throw URLError(.cannotDecodeContentData)
                        }

                        let mime = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
                        let ext = mime.contains("png") ? "png" : (mime.contains("webp") ? "webp" : "jpg")
                        let filename = String(format: "%04d.%@", offset + 1, ext)
                        try data.write(to: temp.appendingPathComponent(filename), options: .atomic)
                        savedNames.append(filename)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failures += 1
                    }

                    downloadCompleted = offset + 1
                    downloadFailures = failures
                    downloadMessage = "Downloaded \(downloadCompleted) of \(downloadTotal)â€¦"
                }

                try Task.checkCancellation()

                guard !savedNames.isEmpty else {
                    throw NSError(domain: "ToonReaderOfflineSave", code: 1, userInfo: [NSLocalizedDescriptionKey: "No images could be downloaded. Check the page and try again."])
                }

                // Avoid overwriting an existing chapter folder.
                var finalFolder = libraryRoot.appendingPathComponent(safeTitle, isDirectory: true)
                if fm.fileExists(atPath: finalFolder.path) {
                    finalFolder = libraryRoot.appendingPathComponent("\(safeTitle)-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
                }
                try fm.moveItem(at: temp, to: finalFolder)
                temporaryFolder = nil

                let chapter = SavedChapter(title: safeTitle, folder: finalFolder.lastPathComponent, files: savedNames)
                chapters.insert(chapter, at: 0)
                status = "Saved \(savedNames.count) images; \(failures) failed. Open Offline Library to read."
                downloadMessage = "Finished: \(savedNames.count) saved, \(failures) failed."
            } catch is CancellationError {
                if let temporaryFolder { try? fm.removeItem(at: temporaryFolder) }
                status = "Download cancelled. No incomplete chapter was added to your Library."
                downloadMessage = "Cancelled."
            } catch {
                if let temporaryFolder { try? fm.removeItem(at: temporaryFolder) }
                status = "Could not save chapter: \(error.localizedDescription)"
                downloadMessage = "Download failed."
            }

            isDownloading = false
            downloadTask = nil
        }
    }
}

// MARK: - Offline download progress
struct DownloadProgressView: View {
    @ObservedObject var model: ReaderModel

    private var fraction: Double {
        guard model.downloadTotal > 0 else { return 0 }
        return Double(model.downloadCompleted) / Double(model.downloadTotal)
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Saving chapter")
                .font(.headline)

            ProgressView(value: fraction)
                .progressViewStyle(.linear)

            Text("\(model.downloadCompleted) of \(model.downloadTotal) images")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text(model.downloadMessage)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if model.isDownloading {
                Button(role: .destructive) {
                    model.cancelDownload()
                } label: {
                    Text("Cancel")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else {
                Button("Done") {
                    model.showDownloadProgress = false
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .preferredColorScheme(.dark)
    }
}
// MARK: - Main browser screen

struct ContentView: View {
    @StateObject private var model = ReaderModel()
    @State private var showLibrary = false
    @State private var showReadingList = false
    @State private var showInspector = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.readerChromeVisible {
                    HStack {
                        TextField("Enter a Toongod URL", text: $model.address)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)
                        Button("Go") { model.navigateToAddress() }
                    }
                    .padding(8)
                }

                ZStack(alignment: .top) {
                    WebBrowser(model: model)
                    ProgressView(value: model.readerProgress)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                        .frame(height: 2)
                        .opacity(model.readerProgress > 0 ? 1 : 0)
                        .allowsHitTesting(false)
                }

                if model.readerChromeVisible {
                    VStack(spacing: 8) {
                    Text(model.status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(2)

                    // Reading List = online bookmarks. Offline Library = downloaded files.
                    HStack(spacing: 6) {
                        Button("Collect") { model.collectImages() }
                            .buttonStyle(.borderedProminent)
                        Button("Save") { model.saveCurrentChapter() }
                            .buttonStyle(.bordered)
                        Button("Reading List") { showReadingList = true }
                            .buttonStyle(.bordered)
                        Button("Library") { showLibrary = true }
                            .buttonStyle(.bordered)
                        Button("Inspect") {
                            model.inspectPage()
                            showInspector = true
                        }
                        .buttonStyle(.bordered)
                    }
                    .font(.caption)
                }
                    .padding(10)
                    .background(.bar)
                }
            }
            .navigationTitle(model.readerChromeVisible ? "ToonReader" : "")
            .toolbar(model.readerChromeVisible ? .visible : .hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $model.showDownloadProgress) {
                DownloadProgressView(model: model)
                    .presentationDetents([.height(230)])
                    .interactiveDismissDisabled(model.isDownloading)
            }            .sheet(isPresented: $showLibrary) {
                LibraryView(model: model)
            }
            .sheet(isPresented: $showReadingList) {
                ReadingListView(model: model) {
                    showReadingList = false
                }
            }
            .sheet(isPresented: $showInspector) {
                NavigationStack {
                    ScrollView {
                        Text(model.inspectionReport)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .navigationTitle("Page Inspector")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { showInspector = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Copy") {
                                UIPasteboard.general.string = model.inspectionReport
                                model.status = "Inspection report copied. Paste it into ChatGPT."
                            }
                        }
                    }
                }
                .preferredColorScheme(.dark)
            }
            .preferredColorScheme(.dark)
        }
    }
}

// MARK: - Embedded browser and ad filtering

struct WebBrowser: UIViewRepresentable {
    @ObservedObject var model: ReaderModel

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let contentController = WKUserContentController()

        // Remove common ad containers, including ones inserted after page load.
        // Keep selectors specific: broad ".ad" selectors could hide comic content.
        let cleanupScript = """
        (() => {
        // Known third-party ad containers.
        const selectors = [
        // Remove Toongod's complete ad slots, not just their blocked iframes.
        '.ad.c-ads.custom-code.body-top-ads',
        '.ad.c-ads.custom-code.body-bottom-ads',
        'iframe[src="doubleclick"]',
        'iframe[src="googlesyndication"]',
        'iframe[src="adnxs"]',
        '[id^="google_ads"]',
        '[class="advertisement"]',
        '[id="advertisement"]',
        '[class="ad-container"]',
        '[id="ad-container"]',
        '[class="adsbygoogle"]'
        ];

        const removeLiveAdTiles = () => {
        // Find small labels whose complete visible text is "Live".
        const elements = document.querySelectorAll('span, div, label, strong, b');

        elements.forEach(badge => {
            const text = (badge.textContent || '').trim().toLowerCase();
            if (text !== 'live') return;

            // Walk upward until we find the actual media card,
            // rather than removing only the small badge.
            let candidate = badge;
            for (let i = 0; i < 7 && candidate.parentElement; i++) {
            candidate = candidate.parentElement;

            const rect = candidate.getBoundingClientRect();
            const hasMedia = candidate.querySelector(
                'img, video, iframe, picture'
            );

            if (
                hasMedia &&
                rect.width > 180 &&
                rect.height > 150 &&
                rect.width < window.innerWidth * 1.2
            ) {
                // Keep a small, sanitized record before removing the ad tile.
                // This lets the temporary inspector identify the wrapper that may
                // still be reserving height after the media element is removed.
                window.__toonReaderAdDebug = window.__toonReaderAdDebug || [];
                const chain = [];
                let node = candidate;
                for (let depth = 0; node && depth < 5; depth++, node = node.parentElement) {
                  const box = node.getBoundingClientRect();
                  chain.push({ tag: node.tagName.toLowerCase(), id: node.id || '',
                    className: (typeof node.className === 'string' ? node.className : '').slice(0, 180),
                    width: Math.round(box.width), height: Math.round(box.height),
                    minHeight: getComputedStyle(node).minHeight,
                    childTags: Array.from(node.children).slice(0, 8).map(child => child.tagName.toLowerCase()).join(',') });
                }
                window.__toonReaderAdDebug.push({ badge: 'Live', ancestors: chain });
                if (window.__toonReaderAdDebug.length > 10) window.__toonReaderAdDebug.shift();
                candidate.remove();
                break;
            }
            }
        });
        };

        const removeAds = () => {
        document.querySelectorAll(selectors.join(',')).forEach(el => el.remove());
        removeLiveAdTiles();
        };

        removeAds();

        // Keep checking because the site loads more content dynamically.
        const observer = new MutationObserver(() => removeAds());
        observer.observe(document.documentElement, {
        childList: true,
        subtree: true,
        characterData: true
        });

        window.open = () => null;
        })();
        """
        contentController.addUserScript(WKUserScript(
            source: cleanupScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        ))
        // Report normalized scroll position for saved pages. The bridge runs only
        // in the main frame, so embedded ads/iframes cannot update reading progress.
        let progressScript = """
        // User interaction cancels delayed restoration of an old reading position.
        ['wheel', 'touchstart', 'keydown', 'pointerdown'].forEach(type => {
          window.addEventListener(type, () => { window.__toonReaderManualScroll = true; }, { passive: true, once: true });
        });

        let lastY = window.scrollY;
        let directionDistance = 0;
        let lastDirection = '';
        const sendReaderEvent = (kind, direction) => {
          const maxScroll = Math.max(document.documentElement.scrollHeight - window.innerHeight, 1);
          const progress = Math.min(Math.max(window.scrollY / maxScroll, 0), 1);
          window.webkit.messageHandlers.toonReaderChrome.postMessage({
            kind: kind, direction: direction || '', progress: progress
          });
        };

        window.addEventListener('scroll', () => {
          const currentY = window.scrollY;
          const delta = currentY - lastY;
          lastY = currentY;
          const maxScroll = Math.max(document.documentElement.scrollHeight - window.innerHeight, 1);
          const progress = Math.min(Math.max(currentY / maxScroll, 0), 1);
          window.webkit.messageHandlers.toonProgress.postMessage({ url: location.href, progress: progress });

          // Keep controls visible at the beginning of each chapter.
          if (currentY < 20) {
            directionDistance = 0;
            if (lastDirection !== 'up') {
              lastDirection = 'up';
              sendReaderEvent('scroll', 'up');
            }
            return;
          }
          if (Math.abs(delta) < 2) return;
          const direction = delta > 0 ? 'down' : 'up';
          if (direction !== lastDirection) {
            lastDirection = direction;
            directionDistance = 0;
          }
          directionDistance += Math.abs(delta);
          // Threshold avoids flicker from tiny scroll movements.
          if (directionDistance >= 18) {
            directionDistance = 0;
            sendReaderEvent('scroll', direction);
          }
        }, { passive: true });

        // Tap the reading area or an image to toggle controls. Preserve page links,
        // buttons, form fields, video controls, and embedded frames.
        let tapStart = null;
        document.addEventListener('pointerdown', event => {
          tapStart = { x: event.clientX, y: event.clientY, target: event.target };
        }, { passive: true });
        document.addEventListener('pointerup', event => {
          if (!tapStart) return;
          const start = tapStart;
          tapStart = null;
          if (Math.abs(event.clientX - start.x) > 10 || Math.abs(event.clientY - start.y) > 10) return;
          const target = start.target;
          if (target && target.closest && target.closest('a, button, input, textarea, select, label, video, iframe, [role="button"]')) return;
          sendReaderEvent('toggle', '');
        }, { passive: true });
        """
        contentController.addUserScript(WKUserScript(
            source: progressScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        contentController.add(context.coordinator, name: "toonProgress")
        contentController.add(context.coordinator, name: "toonReaderChrome")
        config.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        model.webView = webView

        // Wait for WebKit's asynchronous rule compilation before the first request.
        installAdBlockingRules(on: contentController) {
            webView.load(URLRequest(url: URL(string: "https://www.toongod.org/")!))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    private func installAdBlockingRules(
        on controller: WKUserContentController,
        completion: @escaping () -> Void
    ) {
        let domains = [
            "doubleclick.net", "*.doubleclick.net",
            "googlesyndication.com", "*.googlesyndication.com",
            "googleadservices.com", "*.googleadservices.com",
            "adnxs.com", "*.adnxs.com",
            "taboola.com", "*.taboola.com",
            "outbrain.com", "*.outbrain.com",
            "popads.net", "*.popads.net",
            "popcash.net", "*.popcash.net",
            "exoclick.com", "*.exoclick.com",
            "trafficjunky.com", "*.trafficjunky.com",
            "propellerads.com", "*.propellerads.com",
            "adsterra.com", "*.adsterra.com",
            "adform.net", "*.adform.net",
            "criteo.com", "*.criteo.com"
        ]

        // WebKit's content-blocker format is JSON. JSONSerialization handles
        // escaping and avoids hand-building a fragile JSON string.
        let rule: [String: Any] = [
            "trigger": [
                "url-filter": ".*",
                "if-domain": domains
            ],
            "action": ["type": "block"]
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: [rule]),
              let json = String(data: data, encoding: .utf8) else {
            completion()
            return
        }

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "ToonReaderAdBlockRules",
            encodedContentRuleList: json
        ) { ruleList, error in
            if let ruleList {
                controller.add(ruleList)
            } else {
                // Do not prevent app startup if WebKit rejects a filter rule.
                print("Ad rules could not be compiled: \(error?.localizedDescription ?? "unknown error")")
            }
            DispatchQueue.main.async(execute: completion)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        private let model: ReaderModel

        init(model: ReaderModel) {
            self.model = model
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // Read the final URL/title after redirects and normal page navigation.
            model.pageDidChange(url: webView.url, title: webView.title)
            restoreReadingProgress(in: webView)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let payload = message.body as? [String: Any] else { return }
            if message.name == "toonProgress" {
                guard let url = payload["url"] as? String,
                      let progress = payload["progress"] as? Double else { return }
                model.recordReadingProgress(urlString: url, progress: progress)
            } else if message.name == "toonReaderChrome" {
                model.handleReaderChromeEvent(payload)
            }
        }

        /// Retry restoration because Toongod loads some chapter images lazily,
        /// changing the page height shortly after the initial navigation finishes.
        private func restoreReadingProgress(in webView: WKWebView) {
            guard let url = webView.url,
                  let progress = model.readingProgress(for: url) else { return }
            let targetURL = url.absoluteString
            let script = """
            (() => {
              if (window.__toonReaderManualScroll) return;
              const maxScroll = Math.max(document.documentElement.scrollHeight - window.innerHeight, 0);
              window.scrollTo(0, maxScroll * \(progress));
            })();
            """
            for delay in [0.4, 1.2, 2.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                    guard let self, let webView, webView.url?.absoluteString == targetURL else { return }
                    webView.evaluateJavaScript(script, completionHandler: nil)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let host = navigationAction.request.url?.host?.lowercased() else {
                decisionHandler(.allow)
                return
            }

            // Backstop for top-level navigations to known ad domains.
            let blockedHosts = [
                "doubleclick.net", "googlesyndication.com", "googleadservices.com",
                "adnxs.com", "taboola.com", "outbrain.com", "popads.net",
                "popcash.net", "exoclick.com", "trafficjunky.com",
                "propellerads.com", "adsterra.com", "adform.net", "criteo.com"
            ]
            let isAdHost = blockedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
            decisionHandler(isAdHost ? .cancel : .allow)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}

// MARK: - Reading List UI

struct ReadingListView: View {
    @ObservedObject var model: ReaderModel
    let onOpen: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if model.bookmarks.isEmpty {
                    // iOS 16-compatible empty state.
// ContentUnavailableView requires iOS 17, so we build
// this simple placeholder using standard SwiftUI views.
VStack(spacing: 12) {
    Image(systemName: "bookmark")
        .font(.system(size: 36))
        .foregroundColor(.secondary)

    Text("Your Reading List is empty")
        .font(.headline)

    Text("Open a page, then tap + to save its URL here.")
        .font(.subheadline)
        .foregroundColor(.secondary)
        .multilineTextAlignment(.center)
}
.frame(maxWidth: .infinity)
.padding(.vertical, 40)
                } else {
                    ForEach(model.bookmarks) { bookmark in
                        Button {
                            model.openBookmark(bookmark)
                            onOpen()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(bookmark.title)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Text(bookmark.url)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                let progress = bookmark.progress ?? 0
                                Text(progress > 0.01
                                     ? "\(Int(progress * 100))% read â€¢ Last read \((bookmark.lastReadAt ?? bookmark.savedAt).formatted(date: .abbreviated, time: .shortened))"
                                     : "Not started â€¢ Saved \(bookmark.savedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .onDelete(perform: model.deleteBookmarks)
                }
            }
            .navigationTitle("Reading List")
            .navigationBarTitleDisplayMode(.inline)
            // The + button saves the exact page currently open in the embedded browser.
            // ReaderModel persists the bookmark locally using UserDefaults.
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        model.addCurrentPageToReadingList()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add current page to Reading List")
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Offline Library UI

struct LibraryView: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        NavigationStack {
            List {
                if model.chapters.isEmpty {
                    Text("No chapters saved yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.chapters) { chapter in
                    NavigationLink(chapter.title) {
                        OfflineChapterView(chapter: chapter)
                    }
                }
            }
            .navigationTitle("Offline Library")
        }
        .preferredColorScheme(.dark)
    }
}

struct OfflineChapterView: View {
    let chapter: SavedChapter

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(chapter.files, id: \.self) { file in
                    if let image = loadImage(file: file, folder: chapter.folder) {
                        image.resizable().scaledToFit()
                    }
                }
            }
        }
        .background(.black)
        .navigationTitle(chapter.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func loadImage(file: String, folder: String) -> Image? {
        guard let root = try? FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return nil }

        let url = root.appendingPathComponent("Library/\(folder)/\(file)")
        guard let data = try? Data(contentsOf: url),
              let uiImage = UIImage(data: data) else { return nil }
        return Image(uiImage: uiImage)
    }
}

// Small helper to keep optional title handling readable.
private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}


