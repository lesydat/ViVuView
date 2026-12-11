# ViVuView — Yêu cầu và thiết kế kỹ thuật

Xem [PLAN.md](PLAN.md) cho phạm vi và các mốc, [UI_SPEC.md](UI_SPEC.md) cho giao diện.

## 1. Dự án và công cụ

```
Package.swift                 swift-tools-version: 6.2 trở lên; mọi target Swift ở Swift 6 language mode
Sources/
  CTIFFShim/                  target C: bọc hàm variadic của libtiff (Swift không gọi được TIFFGetField/TIFFSetField)
    include/ctiffshim.h, shim.c
  ViVuCore/                   library, không import AppKit; toàn bộ có unit test
    Model/      ImageMeta.swift, PixelBuffer.swift, Geometry.swift, Viewport.swift, Tuning.swift
    Decode/     ImageIODecoder.swift, RegionSource.swift, RAMPyramidSource.swift,
                TIFFRegionSource.swift, PSBRegionSource.swift, FitDecode.swift, FileRead.swift,
                Stretch.swift, SourceFactory.swift, AnimatedDecoder.swift, ImageInfo.swift, Histogram.swift
    Folder/     FolderIndex.swift
    Schedule/   DecodeScheduler.swift, PreloadPlanner.swift, LatestWins.swift
    Cache/      ByteLRU.swift, ThumbnailCache.swift, FolderMeta.swift
    Layout/     MasonryLayout.swift, FilmstripLayout.swift
    Signposts.swift
  ViVuRender/                 library: Metal, không phụ thuộc cửa sổ; test được bằng cách vẽ ra texture ngoài màn hình
    Renderer.swift, Shaders.swift, Scene.swift (Quad), TextureFactory.swift,
    TileCache.swift, TileLayerRenderer.swift
  ViVuView/                   executable: AppKit (+ SwiftUI cho Settings và Info)
    main.swift, AppDelegate.swift, MainMenu.swift, Settings.swift, FileAssociations.swift, SVGRasterizer.swift
    Window/     ViewerWindow.swift, ViewerController.swift, TransitionOverlay.swift, MetalView.swift,
                ImageSlotCache.swift
    Input/      KeyBindings.swift, TrackpadController.swift
    Overlay/    OverlayBackground.swift, TitleBarOverlay.swift, StatusBar.swift, FilmstripPanel.swift,
                GalleryLayer.swift, InfoPanel.swift (SwiftUI), SettingsWindow.swift (SwiftUI)
    Debug/      ScriptRunner.swift (--script), BenchRunner.swift (--bench-navigate, --bench-tap, --bench-open, …)
  ViVuBench/                  executable `vivu-bench`: đo riêng phần decode, không cần cửa sổ
Tests/ViVuCoreTests/          Swift Testing, fixture sinh bằng code
Tests/ViVuRenderTests/        test ảnh mẫu (vẽ ngoài màn hình, so pixel)
Scripts/bundle.sh, Scripts/thin.sh, Scripts/dmg.sh, Scripts/cask.sh, Scripts/build-libtiff.sh   (dữ liệu thử: `vivu-bench make-fixtures`)
Vendor/                       kết quả build libtiff tĩnh (không commit)
docs/, CLAUDE.md
```

**Phiên bản và nền tảng:**
- Công cụ luôn dùng bản mới nhất đang có: Swift 6.4 (Xcode 27.2), Swift 6 language mode, Swift Testing (`import Testing`), Observation (`@Observable`). libtiff bản phát hành mới nhất, ghim phiên bản trong `Scripts/build-libtiff.sh`.
- **Deployment target macOS 14**; `Package.swift` khai `platforms: [.macOS(.v14)]`. Trình biên dịch sẽ báo lỗi nếu dùng API mới hơn mà không bọc `#available`.
- **Universal:** arm64 + x86_64.
- API chỉ có trên macOS mới hơn 14 chỉ được dùng ở **một chỗ**: `OverlayBackground` (nền của thanh tiêu đề, status bar, filmstrip, panel) — `if #available(macOS 26, *)` dùng vật liệu kính của hệ thống, ngược lại dùng `NSVisualEffectView` (material `.hudWindow`, luôn tối). Độ trong do người dùng chỉnh (`OverlayBackground.Look`): kiểu kính `.regular`/`.clear` (macOS 26+, mặc định `.clear`) và một lớp đen alpha 0–0,8 nằm dưới nội dung thanh; không dùng `tintColor` của kính vì tint đen lại làm thanh sáng và xám hơn (đã chụp màn hình kiểm). Mọi nền tạo ra được giữ trong bảng tham chiếu yếu để đổi ngay khi Settings đổi. Không rải `#available` ở nơi khác. API kính của macOS 26 phải tra tài liệu trước khi dùng, không đoán.
- Khoá: dùng `OSAllocatedUnfairLock` (có từ macOS 13). Không dùng `Synchronization.Mutex` (cần macOS 15).
- Không dùng API đã deprecated. Giới hạn kích thước texture và bộ nhớ GPU lấy từ `MTLDevice` lúc chạy (máy Intel có GPU khác nhau), không giả định hằng số.

**Quy ước concurrency (Swift 6):**
- Mọi thứ đụng UI là `@MainActor`.
- Decode chạy trên `OperationQueue` (mục 5.3). Dữ liệu qua lại giữa luồng là kiểu `Sendable`: `struct` giá trị, hoặc `final class` bất biến sau khi tạo. `PixelBuffer` là `final class … @unchecked Sendable`, chỉ ghi trong lúc tạo.
- Trạng thái chia sẻ có thể thay đổi (cache, pool handle) bọc trong `OSAllocatedUnfairLock<State>`. Không dùng actor cho đường nóng của decode.
- Lỗi strict concurrency tốn quá 3 lượt sửa thì dừng, ghi `docs/OPEN_ISSUES.md`; không dùng `@unchecked Sendable` ngoài `PixelBuffer` và lớp bọc handle C, không dùng `nonisolated(unsafe)`.
- Kết quả về main bằng `Task { @MainActor in … }`.

**Build:**
- Shader Metal là chuỗi MSL trong `Shaders.swift`, compile lúc chạy bằng `device.makeLibrary(source:options:)` (SwiftPM dòng lệnh không compile `.metal`).
- **libtiff build tĩnh** (`Scripts/build-libtiff.sh`, chạy một lần trước khi build app từ M8):
  - Tải mã nguồn theo phiên bản ghim trong script: libtiff, libjpeg-turbo (cho TIFF nén JPEG), zstd (cho TIFF nén ZSTD); kiểm tra SHA-256 của từng gói.
  - Build bằng CMake với `MACOSX_DEPLOYMENT_TARGET=14.0`, tắt công cụ dòng lệnh/tài liệu/test, chỉ thư viện tĩnh. Codec bật: LZW, PackBits, Deflate (zlib của hệ thống), JPEG, ZSTD.
  - **Build riêng từng kiến trúc** (arm64, x86_64) cho cả ba thư viện rồi ghép bằng `lipo -create`. Không build universal trong một lần CMake: libjpeg-turbo có mã SIMD riêng cho từng kiến trúc.
  - Kết quả vào `Vendor/lib/*.a` và `Vendor/include`; `Vendor/` nằm trong `.gitignore`.
  - `CTIFFShim` trỏ `Vendor/include`; liên kết tĩnh `libtiff.a`, `libjpeg.a`, `libzstd.a` và `-lz`.
  - App không mang dylib ngoài; không cần chép hay ký thư viện. Kiểm tra: `otool -L` trên file thực thi chỉ liệt kê thư viện hệ thống.
  - Homebrew chỉ cần cho `cmake` lúc build. Ghi chú bản quyền của ba thư viện đặt ở `Resources/Licenses/` và hiện trong mục Giấy phép của app.
- `Scripts/bundle.sh`: `swift build -c release --arch arm64 --arch x86_64` → `build/ViVuView.app/Contents/{MacOS,Resources,Info.plist}` → `codesign --force -s -` → kiểm tra `lipo -archs` đủ hai kiến trúc. `--arch arm64|x86_64` cắt app thành một kiến trúc sau các bước kiểm (`Scripts/thin.sh`).
- `Scripts/thin.sh <app> <arch>`: cắt file chạy của một `.app` universal bằng `lipo -thin` (sửa tại chỗ) rồi ký ad-hoc lại, vì `lipo` làm hỏng chữ ký. Cắt từ bản universal thay vì `swift build --arch` một kiến trúc: chỉ build một lần cho mọi bản, và lát cắt ra đúng là lát đã qua kiểm của `check.sh`. Bản 0.9.0: app universal 13 MB (file chạy 11 MB), app một kiến trúc 7,4 MB (arm64) / 7,8 MB (x86_64); DMG 5,9 MB so với 3,9 / 4,1 MB. App arm64 không chạy được trên máy Intel ("Bad CPU type"), nên mặc định vẫn phát bản universal.
  - **Phiên bản SDK ghi trong file thực thi:** SwiftPM (trên máy này) ghi `LC_BUILD_VERSION sdk 14.0` = deployment target, dù biên dịch với SDK 27.2. AppKit đọc số này để chọn giao diện: thấy 14.0 thì chạy app ở chế độ tương thích (nút đèn giao thông phẳng kiểu cũ, control và cửa sổ Settings kiểu cũ). `bundle.sh` ghi lại đúng SDK bằng `vtool -set-build-version macos 14.0 <xcrun --sdk macosx --show-sdk-version> -replace` trước khi ký, rồi kiểm tra lại bằng `otool -l`. Deployment target vẫn là 14.0. Đo trên macOS 27: SDK đúng thì thanh tiêu đề 28→32pt, nhưng nút đèn giao thông vẫn sát góc (x=9); chỉ cửa sổ có toolbar mới có nút thụt vào kiểu mới (`.unified`: x=19, thanh tiêu đề 66pt). Vì vậy cửa sổ chính gắn một toolbar rỗng kiểu `.unifiedCompact` (x=12, thanh tiêu đề 40pt, nút nằm giữa) cho thấp (UI_SPEC §2.1); `TitleBarOverlay` cao bằng `frame.height − contentLayoutRect.height` đo khi ở cửa sổ. Không ẩn toolbar khi fullscreen: làm vậy khiến chiều cao đo được sau khi thoát fullscreen bị sai.
  - **Icon:** `Resources/AppIcon.icon` (định dạng Icon Composer: lớp `wings.svg` cắt từ `Resources/Logo.svg`, nền màu đặc #030B32) biên dịch bằng `actool` thành `Assets.car` (Liquid Glass trên macOS 26+) và `AppIcon.icns` (macOS 14–15); `Info.plist` có `CFBundleIconFile`/`CFBundleIconName = AppIcon`. `Info.plist` sinh từ `FormatCatalog` (mục 9.1), có `NSHighResolutionCapable`, `LSMinimumSystemVersion 14.0`. Bundle id tạm: `app.vivuview.ViVuView`.
- `Scripts/dmg.sh`: chạy `bundle.sh` (bỏ qua bằng `--no-build`) → chép `.app` bằng `ditto` (giữ chữ ký) cùng lối tắt `/Applications` vào thư mục tạm → `hdiutil create -format UDZO` ra `build/ViVuView-<CFBundleShortVersionString>.dmg` → `hdiutil verify`. `--arch arm64|x86_64` cắt bản chép trong thư mục tạm (`thin.sh`) và ra `ViVuView-<phiên bản>-<arch>.dmg`; `--arch split` ra cả hai từ một lần build universal, `--arch all` ra cả ba (universal và hai bản tách). Tên DMG theo kiến trúc thật có trong app (một kiến trúc thì thêm `-<arch>`), nên `--no-build` với app đã cắt cũng không đặt nhầm tên. Chỉ ký ad-hoc, chưa notarize: máy khác tải về sẽ bị Gatekeeper chặn lần mở đầu (chuột phải → Open).
- `Scripts/cask.sh [--split] [--tap <thư mục>]`: sinh cask Homebrew `vivuview.rb` (vào `build/`, hoặc `<tap>/Casks/`) với `version` và `sha256` lấy từ `.app` và DMG vừa đóng, `url` là asset của GitHub release `v<version>` trên repo `origin`. `--split` dùng hai DMG của `dmg.sh --arch split`: `arch arm: "arm64", intel: "x86_64"`, `sha256 arm:/intel:` và `url` kết thúc bằng `-#{arch}.dmg`, Homebrew tự chọn theo máy (`brew style` sạch; chưa kiểm chứng cài thật). App không notarize nên không vào được `homebrew/cask` (Homebrew vô hiệu hoá cask không qua Gatekeeper từ 2026-09-01); phát hành qua tap riêng (repo `homebrew-vivuview`, cài bằng `brew install --cask <owner>/vivuview/vivuview`), cask gỡ `com.apple.quarantine` bằng `postflight_steps` (cú pháp khai báo của Homebrew 7; `postflight do … end` cũ bị `brew style` từ chối, bước chạy trong sandbox được ghi vào thư mục Applications). Đã thử với Homebrew 7.0.13, tap cục bộ, DMG gắn cờ quarantine: không có bước này thì app cài ra mang `com.apple.quarantine`, có bước thì không; cài bằng tên đầy đủ `<owner>/vivuview/vivuview` tự tin cậy cask, không cần `brew trust` riêng. Quy trình ra bản, nâng cấp và việc còn lại: PLAN mục 8 (chưa phát hành).
- Chuỗi giao diện dùng String Catalog (`Resources/Localizable.xcstrings`), ngôn ngữ nguồn tiếng Anh, có bản dịch cho mọi ngôn ngữ ở UI_SPEC mục 12. Trong mã luôn viết `String(localized: "vùng.tên", defaultValue: "English text")`: khoá cố định theo ngữ cảnh (vùng: `menu`, `settings`, `formats`, `info`, `status`, `viewer`, `gallery`, `trash`, `shortcuts`, `titleBar`, `contextMenu`, `alert`, `error`), không dùng câu chữ làm khoá vì cùng một chữ có thể mang hai nghĩa và sửa chữ sẽ đổi khoá. `Scripts/strings.sh` cho trình biên dịch trích các chuỗi (`-emit-localized-strings`) rồi `xcstringstool sync` gộp vào catalog, liệt kê chuỗi thiếu bản dịch ở từng ngôn ngữ, bản dịch cần xem lại (`needs_review`) và khoá không còn trong mã. Sửa `defaultValue` thì `strings.sh` ghi lại tiếng Anh trong catalog theo mã và đánh dấu các bản dịch khác `needs_review` (`xcstringstool sync` không tự làm hai việc này: catalog sẽ giữ chữ tiếng Anh cũ). Trình biên dịch chỉ xuất chuỗi của tệp nó vừa biên dịch, nên `strings.sh` dùng thư mục build riêng (`build/strings-build`) và giữ `.stringsdata` giữa các lần chạy; `bundle.sh` dùng `xcstringstool compile` tạo `<lang>.lproj` cho mọi ngôn ngữ, `CFBundleLocalizations` liệt kê đủ, `CFBundleDevelopmentRegion = en` để ngôn ngữ app không có rơi về tiếng Anh; khoá thiếu trong bảng của một ngôn ngữ thì hiện `defaultValue` tiếng Anh. Danh sách ngôn ngữ phải khớp ở `bundle.sh` và `AppLanguage.all` (`Settings.swift`).
- Khởi động bằng `main.swift` + `AppDelegate`, không storyboard/xib. Nhận file qua `application(_:open:)`, tham số dòng lệnh, kéo-thả, ⌘O.

## 2. Mô hình dữ liệu

```swift
struct ImageMeta: Sendable {           // đọc từ header, không decode pixel
  var storedSize: PixelSize            // như lưu trong file
  var orientation: UInt8               // EXIF 1...8
  var orientedSize: PixelSize          // sau khi áp orientation; UI chỉ dùng cái này
  var frameCount: Int; var hasAlpha: Bool; var uti: String
  var fileSize: Int64; var mtime: Double
}

final class PixelBuffer: @unchecked Sendable {   // BGRA8 premultiplied, Display P3, bộ nhớ căn trang
  let width, height, bytesPerRow: Int; let data: UnsafeMutableRawPointer
}

struct Viewport: Sendable {
  var scale: Double        // device pixel trên 1 pixel ảnh
  var center: CGPoint      // điểm ảnh (oriented space) ở tâm view
  var quarterTurns: Int    // xoay do người dùng, 0...3
}
```

**Toạ độ** (nguồn lỗi kinh điển, phải nhất quán):
- *Oriented space*: pixel ảnh sau EXIF orientation, gốc trên-trái. UI, `Viewport`, layout dùng không gian này.
- *Stored space*: pixel như trong file. Chỉ `RegionSource` dùng. Renderer giữ ma trận `storedToOriented` cho mỗi ảnh.
- Ảnh decode qua API thumbnail của ImageIO với `kCGImageSourceCreateThumbnailWithTransform: true` đã ở oriented space; dữ liệu từ `RegionSource` ở stored space.
- `MetalView.isFlipped = true`; tính toán view theo device pixel, gốc trên-trái.

**Chế độ Point / Pixel:** `unitScale = backingScaleFactor` ở chế độ Point (mặc định), `= 1 / panelRatio` ở chế độ Pixel. `panelRatio` = pixel tấm nền / pixel bộ đệm của màn đang chứa cửa sổ (`PanelPixels`: bề rộng chế độ gốc, cờ `kDisplayModeNativeFlag` trong `CGDisplayCopyAllDisplayModes`, chia bề rộng chế độ hiện tại; 0,75 cho màn 4K ở "trông như 2560×1440"; 1 khi không biết hoặc hai chiều lệch nhau), nhớ theo màn, xoá khi `didChangeScreenParameters` hay cửa sổ đổi màn. Kịch bản đặt `panelRatio = 1` (`action panel-ratio:`) để kết quả không theo màn chạy thử. **Lưới pixel:** app vẽ vào drawable tính bằng pixel bộ đệm, nên ở tỉ lệ nguyên (1, 2, 3… pixel bộ đệm mỗi pixel ảnh, sai số 0,1%) cảnh được vẽ qua `Viewport.onPixelGrid`: tỉ lệ làm tròn đúng số nguyên, ảnh dịch dưới 1 pixel để góc trên trái nằm trên mép pixel, ảnh độ phân giải đầy đủ và tile ở bậc có tỉ lệ nguyên lấy mẫu nearest. Mỗi pixel ảnh vì thế ra nguyên vẹn (1:1) hoặc thành khối vuông (2×, 3×). Trước đây lấy mẫu bilinear ở vị trí lẻ: lệch nửa pixel thì mỗi pixel trộn với hàng xóm (thử trên ảnh nhiễu: lệch tới 116/255 mỗi kênh; trên lưới: 0). Không áp cho SVG và khi cử chỉ xoay đang nghiêng ảnh. Bước macOS co bộ đệm xuống tấm nền (màn đặt độ phân giải co giãn) nằm ngoài app, không tránh được. "100%" nghĩa là `viewport.scale == unitScale`; phần trăm hiển thị = `scale / unitScale × 100`. Quy tắc co cửa sổ theo ảnh, phím `0`, chạm đúp đều đi qua `unitScale`. Đổi tuỳ chọn có hiệu lực ngay; khi cửa sổ sang màn hình có hệ số khác thì tính lại.

**Màu:** mọi decode ra BGRA8 premultipliedFirst/byteOrder32Little trong colorspace Display P3; `CAMetalLayer.pixelFormat = .bgra8Unorm`, `colorspace = displayP3`, hệ thống tự khớp ra màn hình. HDR/EDR ngoài phạm vi.

## 3. Render (Metal)

- `MetalView: NSView`, `makeBackingLayer()` trả về `CAMetalLayer`; `layerContentsRedrawPolicy = .duringViewResize`; cập nhật `drawableSize` trong `setFrameSize` và `viewDidChangeBackingProperties`.
- **Vẽ theo yêu cầu:** `setNeedsRender()` gộp yêu cầu vào frame kế, và không vẽ quá một khung mỗi lần làm tươi màn hình: yêu cầu đến chưa tới một chu kỳ sau khung trước thì chờ tới chu kỳ sau. Vẽ nhanh hơn màn hình làm `nextDrawable` chặn main thread chờ drawable rảnh: lúc kéo SVG lát ô (một khung mỗi sự kiện cuộn cộng một khung mỗi ô về), main thread nằm chờ ở đó 44% thời gian, mọi việc khác trên main bị trễ một khung (`sample`). Đo A/B chuyển ảnh (A2, màn 60Hz) và zoom JPEG 200MP: không khác. Bộ đếm khung hình chỉ chạy khi có animation, quán tính, ảnh động, hoặc dữ liệu đang về. Đã thử `NSView.displayLink` và `NSScreen.displayLink`: trên macOS 27 không nhận được callback khi cửa sổ đang ẩn (alpha 0 trong lúc chuyển ảnh) hoặc app chạy từ terminal, nên dùng `Timer` 120Hz ở run loop mode `.common`; việc trình chiếu vẫn theo vsync của CAMetalLayer.
- Khi cửa sổ đổi kích thước (mỗi lần chuyển ảnh): bật `presentsWithTransaction`, vẽ đồng bộ (`commit` → `waitUntilScheduled` → `present`) trong cùng lượt đổi frame, rồi tắt lại. Tránh hình bị kéo giãn một frame.
- **Một pipeline** vẽ danh sách `Quad` mỗi frame (ảnh, tile, thumbnail, nền, viền chọn):

```swift
struct Quad {
  var texture: MTLTexture?          // nil = màu đặc
  var transform: simd_float4x4      // unit quad [0,1]² → clip space
  var uvRect: SIMD4<Float>
  var color: SIMD4<Float>           // nhân với texel (alpha dùng cho fade)
  var sizePx: SIMD2<Float>; var cornerRadius: Float      // bo góc bằng SDF trong fragment shader
  var borderWidth: Float; var borderColor: SIMD4<Float>
  var nearest: Bool                 // lọc nearest khi phóng ≥ 400%, hoặc trên lưới pixel ở tỉ lệ nguyên (Viewport.onPixelGrid)
}
```
  Mỗi quad: `setVertexBytes` + `setFragmentTexture` + `drawPrimitives(.triangleStrip, 4)`. Không cần atlas hay instancing.
- `Renderer` dùng chung một `MTLDevice` cho ba nơi vẽ: cửa sổ chính, `FilmstripPanel`, `TransitionOverlay`.
- Upload texture ngoài main thread (`MTLTexture.replace(region:…)`); main chỉ nhận texture đã sẵn sàng.
- Chữ, nút, status bar, panel là view AppKit/SwiftUI đặt chồng lên, không vẽ bằng Metal.

## 4. Pipeline nạp ảnh

### 4.1 Phân tầng

`SourceFactory` đọc `ImageMeta` rồi chọn đường đi. Ngưỡng nằm trong `Tuning.swift`.

| Tầng | Điều kiện | Cách hiển thị |
|---|---|---|
| **S** thường | ≤ 64MP và mỗi cạnh ≤ giới hạn texture của `MTLDevice` | 1 texture (≤ 256MB), 3 giai đoạn (4.2). Bao trọn ảnh máy ảnh phổ thông tới 61MP |
| **M** lớn, tuần tự | > 64MP, raw BGRA ≤ RAM/8 (≈500MP trên máy 16GB); JPEG/PNG/HEIC/WebP/AVIF… | Giai đoạn 1 như tầng S; decode đầy đủ 1 lần vào RAM thành `RAMPyramidSource`; hiển thị theo tile. Ngưỡng tính bằng level 0 (BGRA của chính ảnh); các level thô thêm 1/3 nên pyramid giữ tới khoảng RAM/6. Trước đây code tính cả 1/3 đó, tầng M chỉ tới khoảng 400MP trên máy 16GB và PNG 494MP bị hiện ở 1/2. Lúc decode, ImageIO giữ thêm một bản decode của nó: PNG 494MP đỉnh 3,8GB riêng phần decode (gấp đôi level 0) |
| **L-A** khổng lồ, truy cập ngẫu nhiên | TIFF > 64MP mà libtiff đọc được; PSD/PSB > 64MP loại 8-bit RGB, raw hoặc RLE | `TIFFRegionSource` / `PSBRegionSource`: chỉ đọc phần đang nhìn thấy (4.4) |
| **L-B** khổng lồ, tuần tự | Vượt ngưỡng tầng M và không thuộc L-A | Decode ImageIO với hệ số giảm mẫu f ∈ {2,4,8} nhỏ nhất vừa ngân sách RAM, thành `RAMPyramidSource`; status bar ghi "tối đa 1/f" |

Quy tắc rơi về: bộ đọc riêng từ chối (định dạng con không hỗ trợ) hoặc ném lỗi → đi đường ImageIO của tầng M/L-B. Từ chối không phải là lỗi.

### 4.2 Ba giai đoạn (tầng S; cũng là bước đầu của M và L-B)

- **Giai đoạn 0, bản xem trước (≤ 5ms):** chỉ lấy thumbnail đã có trong `ThumbnailCache` (RAM). Không gọi ImageIO cho giai đoạn này: đo ở M0.5 cho thấy với JPEG không có thumbnail nhúng ImageIO vẫn decode từ ảnh chính (docs/SPIKES.md mục b). `ThumbnailCache` được lấp trước cho ±20 ảnh quanh ảnh hiện tại. Không có thì bỏ qua.
- **Giai đoạn 1, sắc nét cỡ màn hình** (theo số đo M0.5, docs/SPIKES.md mục a):
  - *JPEG:* chọn bậc nhỏ nhất trong {gốc, ½, ¼, ⅛} mà cạnh dài vẫn ≥ cạnh dài vùng hiển thị (device pixel). Nếu bậc đó là ảnh gốc: `CGImageSourceCreateImageAtIndex` (decode đầy đủ, 12MP ≈ 30ms); nếu nhỏ hơn: `CGImageSourceCreateThumbnailAtIndex` với `ThumbnailMaxPixelSize` đúng bằng bậc đó (decoder giảm mẫu trong DCT). Không bao giờ xin cỡ lẻ: ImageIO sẽ decode đủ rồi co lại, chậm gấp 5 lần. GPU co phần còn lại; texture giai đoạn 1 vì thế có thể tới 2× màn hình mỗi chiều.
  - *Định dạng khác:* cạnh dài ≤ 1,5× vùng hiển thị → decode đầy đủ; lớn hơn → API thumbnail với `ThumbnailMaxPixelSize` = cạnh dài vùng hiển thị.
  - Orientation: API thumbnail dùng `WithTransform: true`; đường decode đầy đủ áp orientation khi chuyển sang `PixelBuffer`.
  - Chuyển sang BGRA8 P3 bằng `vImageConvert_AnyToAny` từ dữ liệu của CGImage (2–11ms), không vẽ qua CGContext (40–50ms); chỉ vẽ qua CGContext khi vImage không nhận định dạng nguồn.
  - **RAW:** dùng `FromImageIfAbsent: true` để lấy JPEG preview nhúng (chưa kiểm chứng: máy phát triển không có file RAW).
- **Giai đoạn 2, đủ phân giải:** chỉ cho ảnh hiện tại, khi (a) zoom vượt độ phân giải giai đoạn 1, hoặc (b) dừng ở ảnh ≥ 250ms. `CGImageSourceCreateImageAtIndex` → vẽ vào context (áp orientation bằng CTM) → 1 texture. Giữ tối đa 2 texture giai đoạn 2. **RAW:** chỉ develop bằng `CIRAWFilter` khi zoom vượt preview nhúng.

Giai đoạn nào về thì thay texture ngay, không animation.

### 4.3 Hiển thị theo tile

```swift
protocol RegionSource: AnyObject, Sendable {
  var meta: ImageMeta { get }
  var maxLevel: Int { get }             // level k = ảnh thu nhỏ 2^k lần; level 0 = đầy đủ
  /// Đọc vùng `rect` (pixel level 0, stored space), trả về ảnh thu nhỏ 2^level lần bằng trung bình diện tích.
  /// Chặn, thread-safe.
  func read(rect: PixelRect, level: Int) throws -> PixelBuffer
}
```

Tile hiển thị 512×512 ở mỗi level là một lần gọi `read`.

**Chọn level:** `level = clamp(floor(log2(1 / scale)), 0, maxLevel)`: texel không bị thu nhỏ quá 2 lần nên lọc linear là đủ sắc.

**Vẽ mỗi frame** (`TileLayerRenderer`):
1. Vẽ lớp nền = texture fit (giai đoạn 1 hoặc kết quả fit-decode) phủ cả ảnh. Không bao giờ có lỗ đen.
2. Biến đổi ngược 4 góc view về stored space → vùng nhìn thấy → dải (col,row) ở level đích.
3. Vẽ đè các tile có trong `TileCache` giao với vùng nhìn thấy, từ level thô tới level đích.
4. Tile thiếu ở level đích: gửi yêu cầu, ưu tiên gần tâm view; sau đó prefetch 1 vòng tile bao quanh.
5. Mỗi lần viewport đổi thì tăng `generation`; tác vụ kiểm tra trước khi decode, tile không còn cần thì bỏ.

**`TileCache`:** khoá `(imageID, level, col, row)` → `MTLTexture`; LRU theo byte, mặc định 512MB (chỉnh trong Settings); xoá ngay khi rời ảnh. Số worker = `max(2, số nhân − 2)`.

**`RAMPyramidSource` (tầng M, L-B):** decode đầy đủ 1 lần vào `PixelBuffer` (trong lúc đó màn hình đã có giai đoạn 1), dựng level thô bằng `vImageScale` ÷2 tới khi nhỏ hơn cỡ fit. `read` là `memcpy`. Chỉ giữ cho ảnh hiện tại.

### 4.4 Ảnh khổng lồ truy cập ngẫu nhiên (tầng L-A)

Lý do cần bộ đọc riêng: theo số đo công khai của FeatherView, ImageIO mất 5–15 giây cho một lần fit-decode PSB 4.6GB hoặc TIFF lớn và chiếm tới ~8GB khi decode đầy đủ. Đọc thẳng từ file, chỉ phần cần, đưa con số này về dưới 1 giây và vài trăm MB. M0.5 sẽ đo lại trên máy này để xác nhận.

**Nguyên tắc chung**
- Đọc file bằng `pread` trên file descriptor (`FileRead.swift`), không nạp cả file, không cần khoá vì `pread` không dùng con trỏ file chung.
- **Fit-decode song song** (`FitDecode.swift`): chia ảnh đầu ra thành các dải hàng, `DispatchQueue.concurrentPerform` trên mọi nhân; mỗi dải tự đọc phần nguồn nó cần và tính **trung bình diện tích chính xác** (tổng số nguyên, mỗi pixel nguồn được tính đúng một lần). Không được lấy mẫu thưa (bỏ hàng/cột): ảnh thiên văn sẽ mất sao nằm giữa các hàng.
- **Level trung gian trên RAM:** sau khi ảnh fit đã hiện, một tác vụ nền chạy thêm một lượt fit-decode để dựng level mịn nhất còn ≤ 64MP (≤ 256MB); các level thô hơn suy ra từ nó bằng thu nhỏ trong RAM. Level mịn hơn nữa đọc trực tiếp từ file theo từng tile. Preload ảnh hàng xóm chờ tới khi ảnh khổng lồ hiện xong để không tranh nhân CPU.
- Mọi kết quả `read` đi qua kiểm tra `generation`; lỗi đọc một tile thì giữ nguyên lớp nền ở chỗ đó.

**`TIFFRegionSource` (libtiff)**
- Duyệt IFD: IFD chính là level 0; IFD có `NewSubfileType` bit 0, SubIFD (tag 330), và file phụ `<tên>.ovr` (overview của GDAL) là các level có sẵn, dùng thay cho việc tự tính khi kích thước khớp. Bỏ qua IFD mask (bit 2).
- Mỗi worker dùng một handle `TIFF*` riêng từ pool (handle không thread-safe).
- Tile/strip gốc của file được giải nén rồi ghép/cắt về vùng yêu cầu; cache nhỏ (64 mục) cho khối gốc đã giải nén.
- 8-bit: `TIFFReadRGBATile` / `TIFFReadRGBAStrip` (lo photometric, palette, YCbCr; kết quả gốc dưới-trái và thứ tự ABGR, phải lật và đổi kênh).
- 16-bit, float, 1 kênh, đa phổ: `TIFFReadEncodedTile/Strip` + chuẩn hoá về 8-bit bằng LUT kéo giãn tương phản percentile 2–98% tính trên ảnh fit (`Stretch.swift`); đa phổ lấy 3 kênh đầu, 1 kênh thành xám. Phím `E` bật/tắt.
- Có overview: mở chỉ đọc header + vài khối của level thô, tức thì bất kể dung lượng. Không có overview: fit-decode song song như trên.
- Strip quá lớn (một strip nén chứa cả ảnh) coi như không truy cập ngẫu nhiên → từ chối, rơi về ImageIO. Ngưỡng: khối (tile, hoặc một dải strip ngang toàn ảnh) > `Tuning.regionBlockMaxMegapixels` (24 MP). Strip không nén thì libtiff tự chia nhỏ nên vẫn nhận. Overview phải cùng tỉ lệ với ảnh chính (lệch ≤ 1%) và cũng qua ngưỡng khối, không thì bỏ. Cạnh > 2³⁰ hoặc tile 0 là file hỏng.
- libtiff mở **không** memory-map (`TIFFOpen(path, "rm")`): file bị cắt cụt hoặc ổ bị rút khi đang mở thì báo lỗi đọc thay vì SIGBUS, và nhiều handle không cùng map một file vài GB.
- `SourceFactory.openOwnReader` truyền ngưỡng 64 MP vào `TIFFRegionSource(url:minimumMegapixels:)`: ảnh nhỏ bị từ chối ngay sau header chính, trước khi gom overview và đo kéo giãn (mọi TIFF trong thư mục đều đi qua đây khi làm thumbnail).

**`PSBRegionSource` (bộ đọc riêng, viết bằng Swift)**
- Chỉ nhận PSD/PSB 8-bit RGB có ảnh composite, nén raw hoặc RLE (PackBits), orientation 1. Mọi trường hợp khác từ chối.
- Phần ảnh composite lưu theo từng kênh, từng hàng. Với RLE, bảng độ dài từng hàng (2 byte mỗi hàng ở PSD, 4 byte ở PSB) được cộng dồn thành mảng offset → nhảy thẳng tới bất kỳ hàng nào của bất kỳ kênh nào. Với raw, offset tính trực tiếp.
- `read`: với mỗi hàng nguồn trong vùng, `pread` đúng số byte của hàng cho 3 kênh, giải PackBits, lấy đoạn cột cần, cộng vào bộ trung bình.
- Chuyển màu từ ICC nhúng sang P3 chạy theo dải trên mọi nhân.
- **Dữ liệu không tin cậy:** mọi offset, độ dài, kích thước đọc từ file phải kiểm tra biên (không âm, không vượt kích thước file, phép cộng/nhân không tràn) trước khi dùng; PackBits giải ra quá hoặc thiếu so với chiều rộng hàng là lỗi. File cắt cụt hoặc hỏng thì ném lỗi (→ rơi về ImageIO), không bao giờ crash hay đọc ngoài vùng nhớ. Có test với file cắt cụt, bảng độ dài hàng sai, kích thước khai báo vô lý.

**Đã làm ở M8 (khác/thêm so với thiết kế ban đầu):**
- `BandedAreaMean`: đọc theo dải khối (một hàng tile, hoặc một dải strip) chạy song song; mỗi luồng giải từng khối rồi cộng thẳng vào các hàng đầu ra mà dải phủ, hàng nằm vắt giữa hai dải được gộp có khoá. Bộ nhớ chỉ khoảng một khối mỗi luồng cộng vài hàng đầu ra, kể cả với file vài GB.
- Tầng RAM được dựng **trong cùng lượt** tạo ảnh vừa màn hình: đọc toàn ảnh một lần ra tầng ≤ 64MP (`HybridSource` = tầng RAM cho mức thu nhỏ ≥ hệ số của nó, file cho mức mịn hơn), rồi ảnh vừa màn hình lấy từ tầng đó. TIFF có overview đủ thô thì đọc thẳng từ overview, không dựng tầng RAM.
- TIFF 8-bit RGB/xám không nén JPEG đọc byte thẳng (`TIFFReadEncodedTile/Strip`), bỏ qua giao diện RGBA của libtiff (nhanh hơn khoảng 2,5 lần ở file 2,2GB). Giao diện RGBA chỉ dùng cho palette, YCbCr/JPEG, CMYK, 1-bit.
- Overview lấy từ IFD có `NewSubfileType` bit 0, SubIFD của ảnh chính, và file `.ovr` của GDAL. Thẻ Orientation của TIFF bị bỏ qua (coi như 1).
- Lựa chọn kéo giãn (phím `E`) được nhớ cho mọi file mở sau đó trong phiên.
- Thumbnail và ảnh vừa màn hình của TIFF/PSB > 64MP đều đi qua bộ đọc riêng; nếu bộ đọc từ chối hoặc lỗi thì rơi về ImageIO.

### 4.5 SVG (vector)

- ImageIO không đọc SVG; `NSImage` (AppKit, macOS 14+) đọc được. `ViVuCore` không import AppKit nên dùng một hook: `VectorImage.install(Renderer)` (khoá `OSAllocatedUnfairLock`), lớp app cài `SVGRasterizer` trong `main.swift`. Không có renderer (vivu-bench, test) thì SVG báo `unsupported`.
- `ImageIODecoder.meta/thumbnail/screenDecode/fullDecode`, `ThumbnailStore.make` và `ImageInfo.read` rẽ sang `VectorImage` khi đuôi file là `.svg`. `ImageMeta` báo kích thước tài liệu (CSS px) — "100%" là cỡ tác giả định — và `uti = public.svg-image` (`isVector`).
- SVG luôn đi đường vẽ lại theo zoom, kể cả khi kích thước khai báo vượt cỡ texture GPU (sơ đồ khai báo 18880×27088 từng bị xếp vào nhóm ảnh khổng lồ, đi đường tile từ full decode và lỗi "không nạp được độ phân giải đầy đủ").
- Không có độ phân giải gốc: giai đoạn 1 vẽ ở cạnh dài màn hình (có thể lớn hơn kích thước tài liệu, `coverage > 1`); fit không bị giới hạn 100%. Zoom quá độ nét đang có (theo `Tuning.detailTrigger`) thì vẽ lại cả tài liệu ở cỡ đang hiển thị × 1,25, tối đa `VectorImage.maxSide` = 8192 px, thay cho bước "full decode". Zoom quá mức đó, hoặc file lớn hơn `VectorImage.largeFileBytes` (vẽ bằng WebKit, xem dưới), thì vẽ **theo ô ở độ phân giải màn hình** (`VectorTileGrid`, `ViewerController+VectorTiles.swift`), phủ lên bản vẽ cả tài liệu:
  - **Lưới ảo:** vector không có độ phân giải gốc, nên tháp ô đặt trên một ảnh ảo = trang của bộ vẽ (trang WebKit đã dàn; CoreSVG: trang cùng hình dạng tài liệu, cạnh dài 4096–16384) phóng 2^`vectorMagnifyShift` (2^10) lần. Mức L chọn như ảnh raster (`TilePlanner.level`, texel không bao giờ bị thu quá 2×), nên mọi mức zoom đều có ô đúng độ phân giải màn hình mà không cần mức âm. Mức thô nhất có cạnh dài khoảng `vectorBaseLongSide` (5120). Ô `vectorTileSide` = 1024 px (CoreSVG 2048, vì mỗi ô CoreSVG vẽ lại cả tài liệu), thêm viền 1 px, có mipmap. Đo trên sơ đồ 6 MB (tiến trình WebKit ở mức ưu tiên đầy đủ, xem dưới), kéo 6000 pt/s suốt 1,5 s ở 100%: ô 1024 px nét 100% thời gian, lần mờ lâu nhất 0–50 ms, mỗi ô về sau khoảng 18 ms, một màn 100% mới nét sau khoảng 0,2 s; ô 512 px tụt lại (mỗi ô có phần chi phí cố định, mờ tới 2 s), 768 px có lần mờ 0,1 s, 1536 px mỗi ô về sau khoảng 30 ms, 2048 px hở 0,1 s. Khi tiến trình WebKit còn bị hạ ưu tiên, ô 1536 px từng tốt hơn 1024 px (một màn 100%: 0,2 s so với 0,6 s). Mọi ô cùng mức chụp ở cùng một tỉ lệ (2^(10−L) px ra mỗi px trang), nên cột ô cuối dù không tròn pixel vẫn khớp với ô bên cạnh; uv của ô tính theo pixel đã vẽ.
  - **Không có đường nối:** mép ô nằm trên bội số 2^L px ảo = 2^(L−10) px trang, phần đệm đúng 1 px ra. Các ô kề nhau cắt từ trang ở cùng pha pixel, đặt cạnh nhau bằng toạ độ tài liệu dùng chung. Đã quét vùng nền phẳng của ảnh chụp zoom sâu: không có bước nhảy màu nào.
  - **Vẽ ngay khi đang di chuyển:** danh sách ô cần được tính lại ở mỗi lần đổi viewport (kéo, quán tính, zoom, đổi cỡ cửa sổ) và mỗi khi một ô về, không chờ ngừng. Trước đây vùng vẽ lại sau `vectorRegionDelay` kể từ sự kiện cuối, mà quán tính trackpad còn gửi sự kiện 0,5–1,5 s sau khi nhấc tay, nên ảnh mờ hơn 1 giây (`--bench-pan`: nhấc tay → nét 1,5–1,9 s).
  - **Thứ tự:** khi hơn `vectorCoarseFirst` ô đang thấy còn thiếu mà không có ô cha nào phủ, vẽ trước ô thô hơn `vectorCoverLevels` mức (mỗi ô phủ 16 ô). Rồi tới ô đang thấy, gần chỗ view đang tới trước. Cuối cùng là một vòng ô: quanh view khi đứng yên, chỉ phía trước khi đang đi, gần trước, lấy phần vừa 80% sức chứa cache (phần còn lại giữ ô của chỗ vừa rời). Hướng và tốc độ lấy từ `PanMotion`: nhìn trước `vectorTileLookahead`, quán tính tắt dần theo `vectorPanDecay`, đứng yên sau `vectorPanIdle`. Danh sách không dài hơn sức chứa cache. Trước đây vòng là được cả hoặc bỏ cả: cửa sổ 5K toàn màn hình với ô 1536 px và ngân sách mặc định 512 MB (38 ô) không có vòng nào lúc đứng yên, nên mỗi lần bắt đầu kéo đều gặp ô mờ.
  - **Kéo, không đẩy:** chỉ `vectorTilesInFlight` (2) ô đang vẽ cùng lúc, nên hàng đợi không đầy ô view đã bỏ qua. Ô WebKit gửi tới trang của ảnh đang xem, kiểm tra còn cần không khi tới lượt (bỏ không tốn gì nếu không), chụp trên trang đã dàn rồi chép ra texture ở luồng decode (`place`, khoảng 4 ms; texture và mipmap khoảng 5 ms); slot rảnh ngay khi chụp xong. Ô bị bỏ thì không chặn, ô về muộn vẫn giữ trong cache để phủ khi view quay lại. Ô không về sau `vectorTileTimeout` thì bỏ. Ô lỗi không thử lại tới khi đổi ảnh. Ô WebKit không bao giờ rơi về CoreSVG. Ba ô cùng lúc không nhanh hơn hai.
  - **Ưu tiên của tiến trình WebKit:** web view không nằm trong cửa sổ nào thì WebKit coi trang là không ai thấy và hạ tiến trình WebContent xuống mức nền (App Nap; `ps` thấy ưu tiên 47 lúc nạp, rồi 4 sau vài giây). Ở mức đó một ô 1536 px chụp mất 45–60 ms (p95 tới 350 ms) thay vì 7–8 ms, tức thông lượng 40–50 thay vì khoảng 230 MP/s (đo bằng chương trình riêng: ngay sau khi nạp thì nhanh, chờ 3–8 s thì chậm). Đó mới là lý do ô trong app chậm hơn hẳn ngoài app, chứ không phải các lần nhảy về main thread. Trong lúc chạy một script của app (`evaluateJavaScript`), WebKit giữ tiến trình ở mức ưu tiên đầy đủ, nên mỗi ảnh chụp cho ảnh đang xem (ô, và bản vẽ cả tài liệu của nó) được kẹp giữa hai script rỗng `0`, gửi ngay trước và ngay sau `takeSnapshot(with:)`: tiến trình xử lý tin nhắn theo thứ tự, nên ảnh chụp được vẽ giữa hai script, ở mức đầy đủ. Chỉ script trước, chỉ script sau hay cả hai đo như nhau (p50 7,5 ms, p95 18 ms); giữ cả hai để mức đầy đủ có từ trước khi vẽ và còn tới khi vẽ xong. Ảnh lân cận và thumbnail (trang kia) không được nâng, vẫn chạy ở mức nền. Đã thử: đặt web view vào cửa sổ (WebKit tự lát và vẽ cả trang to bằng view: 1,2 s mỗi ảnh chụp với trang 11419×16384); web view nhỏ cuộn tới từng ô rồi chụp (nhanh, nhưng chỉ vì script cuộn cũng nâng mức, mỗi ô thêm một lần cuộn). Đây là hành vi bên trong của WebKit (đo trên macOS 27): bản WebKit khác không nâng mức thì app chỉ chậm như trước, không sai hình. Safari không gặp chuyện này vì thẻ đang xem luôn là trang được thấy.
  - **Phủ khi chờ:** bản vẽ cả tài liệu, rồi ô cha đã có, rồi ô con đã có (khi thu nhỏ), rồi ô đúng mức. Ô nằm trong `DetailState.tiles` (LRU theo byte, ngân sách tile của Settings, giảm khi thiếu bộ nhớ); ô đang cần được đánh dấu dùng gần đây ở mỗi lần tính.
  - **Đo** (`--bench-pan`, sơ đồ 6 MB trên màn 5K, bản release; docs/BENCH.md): kéo giữ tay 1,5 s rồi quán tính (`--hold 1.5`), ở 100% 3000 pt/s và 6000 pt/s, ở 25% và 200% 3000 pt/s: ảnh nét 100% thời gian di chuyển, lần mờ lâu nhất 0–33 ms, mỗi ô về sau 16–20 ms (trước khi nâng ưu tiên, với ô 1536 px: nét 23–100%, mờ tới 1–2,5 s, mỗi ô 70–120 ms). Vuốt ngắn 1200 pt/s (mặc định): nét 100%, nét hết 7–8 ms sau sự kiện cuối. `--bench-zoom --wait 5` (nhìn ảnh vừa cửa sổ 5 s rồi bấm 100%): nét sau 221–229 ms (trước 601–619 ms), nhảy 0,8 màn nét sau 98–107 ms (trước 338–364 ms). Ngay sau khi nạp (tiến trình chưa bị hạ): 100% nét sau 198–200 ms (trước 176–192 ms: ô 1024 px nhiều ô hơn), vẽ xong cả vành ô quanh view 331–343 ms. Ngoài app, chụp một ô 1536 px ở mức ưu tiên đầy đủ mất 7–8 ms; trong app 14 ms (chép, texture và vẽ khung cùng lúc).
  - Ô thô đã có vẫn nằm trong danh sách cần (không bị cache đẩy ra rồi vẽ lại mãi khi view cần nhiều ô hơn cache chứa). Ô thô không dùng khi nó không nét hơn bản vẽ cả tài liệu bên dưới (`coarsestSharperThan`). Tỉ lệ thiết bị của web view (không nằm trong cửa sổ nào) lấy từ ảnh chụp trước; ảnh chụp ra lệch tỉ lệ thì `place` co giãn vào chỗ thay vì chép 1:1. Tiến trình WebKit chết thì trang được dựng lại ở lần vẽ sau. Kích thước trang của file có viewBox mà không khai báo đủ width/height theo hình viewBox (như kích thước app đọc từ thẻ gốc), không theo `getBBox`, để ô khớp tài liệu.
  - Tiêu đề trạng thái kịch bản: `detail=vector(N)+tiles(K)`, K = số ô đúng mức đang thấy đã có.
  Trước đây bản 8192 px bị GPU phóng to, lại lấy mẫu nearest như ảnh bitmap, nên zoom sâu chỉ thấy pixel; giờ ảnh nền SVG luôn lấy mẫu mượt. CoreSVG vẽ một ô (một vùng) bằng cách vẽ cả tài liệu ở tỉ lệ lớn trong bitmap cỡ ô (phần ngoài bị cắt), qua chính representation SVG của `NSImage` (`bestRepresentation(for:context:hints:).draw(in:)`): vẽ bằng `NSImage.draw` thì NSImage dựng trước cả tài liệu ở cỡ vẽ vào bộ đệm riêng rồi mới cắt, một ô 2048 px ở 1550% của file nhỏ mất 1,2 s và app phình tới 7GB; vẽ thẳng qua representation: 14–19 ms một ô, kết quả lệch tối đa 2/255 (khử răng cưa), vẽ cả tài liệu 8192 px nhanh gấp 2–4 lần. WebKit dàn trang tài liệu **một lần mỗi lần nạp**, ở cỡ riêng của nó kẹp trong `Tuning.svgLayoutSide` (cạnh dài 4096–16384 CSS px), web view to bằng trang (ảnh chụp chỉ thấy phần nằm trong view); mỗi bức vẽ là một ảnh chụp (`takeSnapshot`) phần trang tương ứng ở tỉ lệ cần. Ảnh chụp lấy theo pixel trang nguyên, bao quanh vùng; app đặt bù phần lẻ khi chép vào bitmap. Trước đây mỗi lần vẽ đổi viewBox và cỡ thẻ gốc, buộc dàn trang lại cả 50.000 phần tử của sơ đồ 6 MB (0,2–0,4 s mỗi lần). Lấy điểm ảnh ra khỏi ảnh chụp: ảnh chụp là `NSImage` (bản ghi `NSCGImageSnapshotRep`); gọi `cgImage(forProposedRect:)` thường đổi cả ảnh sang RGBA 16-bit float ngay trên main thread, 0,3 s cho một màn 5K (một màn ở 100% kèm lề khoảng 24 MP), rồi chép vào bitmap P3 8-bit thêm 0,13 s. Giờ `NSImage` được gửi sang luồng decode (`Sendable`) và vẽ thẳng vào `PixelBuffer` theo 8 dải song song, cắt đúng vùng ở pixel nguyên, tỉ lệ 1:1 (không nội suy): khoảng 0,05 s. Bản thân WebKit vẽ vùng đó chỉ 0,03–0,1 s trên trang đã dàn sẵn. Vẽ cả tài liệu ở 6400–8192 px vẫn tốn khoảng 2 s, nên file lớn đi thẳng sang vẽ theo ô. Đã thử và bỏ: một vùng cỡ màn hình vẽ lại sau khi ngừng (xem trên), chia vùng thành dải để WebKit chụp (tổng thời gian không đổi), xuất PDF rồi vẽ bằng CoreGraphics (riêng `createPDF` 3,2 s, trang bị chia nhiều trang PDF), đặt web view vào cửa sổ ẩn P3/sRGB (không đổi định dạng, sRGB còn chậm hơn nhiều). Thư viện SVG ngoài (resvg, lunasvg, ThorVG) không dùng: trái quy tắc không thêm thư viện, và không vẽ HTML trong `<foreignObject>` (nhãn Mermaid, draw.io) nên vẫn cần WebKit. So với Safari: Safari cũng mất khoảng 1 s nạp và phân tích sơ đồ 6 MB; ở 100% nó chỉ vẽ các ô đang thấy (cửa sổ 1200×800 pt: 0,03–0,08 s) bằng tiến trình GPU và vẽ trước các ô quanh vùng nhìn, nên kéo nhanh vẫn nét; tiến trình của thẻ đang xem không bao giờ bị hạ ưu tiên (xem "Ưu tiên của tiến trình WebKit" ở trên). App mở ở chế độ vừa cửa sổ nên lần đầu phải vẽ cả tài liệu (0,3–0,5 s cho 3569×5120). WebKit giữ tài liệu đã nạp giữa các lần vẽ (theo URL và ngày sửa file). Lần đầu với sơ đồ 6 MB khoảng 2,4 s: nạp và phân tích 1–1,4 s, script đo 0,1 s (`getBBox` duyệt mọi phần tử, 0,6 s, chỉ gọi khi file không khai báo kích thước hay viewBox), chụp 3569×5120 khoảng 0,5–0,9 s. Tiến trình WebKit (khoảng 0,2 s để khởi động) được khởi động sẵn khi thư mục vừa quét có SVG (`WebSVGRenderer.prewarm`). Nền trong suốt, theo cài đặt Nền như PNG.
- Mỗi lần vẽ tự nạp `NSImage` riêng trên luồng decode, không chia sẻ đối tượng AppKit giữa các luồng.
- **WebKit khi cần (`WebSVGRenderer`):** `NSImage` (CoreSVG) bỏ qua stylesheet `<style>` (hình tô theo class ra màu đen đặc) và không vẽ HTML trong `<foreignObject>`, nên sơ đồ Mermaid, draw.io và nhiều file Illustrator hiện sai (thumbnail của Finder sai giống vậy; Quick Look xem trước bằng WebKit nên đúng). File có `<style>`, `foreignObject` hoặc `<?xml-stylesheet`, hoặc lớn hơn 1 MB (`VectorImage.largeFileBytes`: CoreSVG cực chậm với tài liệu lớn, sơ đồ Graphviz 6 MB với 50.000 `<use>` mất 60 s, WebKit 4 s) thì vẽ bằng WebKit (khung hệ thống, không phải thư viện ngoài), còn lại vẫn CoreSVG cho nhanh; WebKit lỗi hoặc quá `Tuning.svgWebKitTimeout` thì rơi về CoreSVG.
  - Kích thước khi thẻ gốc không khai báo (`width="100%"`, không viewBox): khung chữ nhật trang được vẽ phủ (`getBBox`), viewBox đặt theo khung đó lúc vẽ. Nền: web view không tô nền riêng, trong suốt vẫn trong suốt, nền file tự đặt được giữ.
  - An toàn và quy tắc: tắt script của chính file (`allowsContentJavaScript = false`; script đo của app vẫn chạy), chặn mọi tải mạng (`WKContentRuleList`, file luật vài byte trong thư mục tạm, không phải cache ảnh), kho dữ liệu `nonPersistent` (không ghi cache, cookie ra đĩa).
  - **Ngoại lệ có chủ đích với "không decode trên main thread":** WKWebView chỉ dùng được từ main thread. Ô vector gọi thẳng API bất đồng bộ trên main actor (`WebSVGRenderer.tile`, `pageSize`), không luồng decode nào phải chờ; bản vẽ cả tài liệu và thumbnail thì luồng decode chờ (semaphore, tối đa `svgWebKitTimeout`) trong khi main chỉ điều khiển web view; phân tích, dàn trang và vẽ chạy ở tiến trình WebContent riêng nên main không bị giữ trong lúc vẽ. Hai trang (mỗi trang một web view, vẽ lần lượt từng ảnh): một trang giữ tài liệu của ảnh đang xem (`WebSVGRenderer.show`, gọi khi ảnh hiện tại đổi) để zoom vẽ vùng không phải nạp lại, trang kia vẽ phần còn lại (ảnh lân cận, thumbnail). Ảnh lân cận đã nạp sẵn ở trang kia thì khi chuyển tới, hai trang đổi vai; không thì ảnh vừa xem ở lại trang kia (hay quay lại). Trước đây chỉ một trang: vẽ sẵn ảnh SVG lân cận làm ảnh đang xem bị nạp lại (thêm 1,2 s) ở lần zoom đầu. Chuyển sang ảnh không phải SVG thì không đổi vai trang, cả hai trang hẹn giờ bỏ; khởi động sẵn không hẹn giờ cho trang của SVG đang xem. Trang kia bỏ sau `svgWebKitIdleRelease` không dùng; trang ảnh đang xem giữ tới khi ảnh đổi. Hai chỗ dễ sai khi tạo web view: tạo web view phải chờ biên dịch luật chặn mạng, nên sau khi chờ phải xem lại đã có web view chưa (không thì web view thứ hai, trống, 800×600, thay chỗ web view đang giữ tài liệu và mọi ảnh chụp sau ra trống); khởi động sẵn không nạp trang trống vào web view đang nạp tài liệu (lần nạp đó sẽ không bao giờ báo xong). Lần vẽ WebKit bị huỷ thì giữ là huỷ, không rơi về CoreSVG (CoreSVG mất cả phút với file WebKit vẽ trong một giây). Đo: sơ đồ Mermaid 364 KB, 156 nhãn HTML mở và vẽ trong khoảng 0,4–0,5 s (lần đầu gồm cả khởi động tiến trình WebKit); phóng to vẽ lại tới 8192 px vẫn nét.

**Giới hạn nói thẳng:** PNG/JPEG cực lớn không truy cập ngẫu nhiên được và ImageIO không có API đọc theo dòng, nên mỗi lần mở phải decode tuần tự cả file (có thể hàng chục giây, có vòng tiến độ), và vì không lưu cache ra đĩa nên lần sau vẫn vậy. JPEG2000 lớn, FITS, GDAL ngoài phạm vi; `RegionSource` cho phép thêm backend sau.

## 5. Chuyển ảnh cực nhanh

### 5.1 `FolderIndex`
- Hiển thị ảnh được mở trước; quét thư mục ở nền: `contentsOfDirectory(at:includingPropertiesForKeys:[.fileSizeKey, .contentModificationDateKey], options: .skipsHiddenFiles)`, lọc theo tập đuôi file, không đọc nội dung file. Sắp xếp theo Settings (mặc định tên, `localizedStandardCompare` như Finder). Ngày thêm vào thư mục (`addedToDirectoryDate`) và loại (`localizedTypeDescription`, chữ ở cột Loại của Finder) chỉ đọc khi thứ tự cần.
- **Thứ tự của Finder (`FinderOrder`, `DSStore`):** Settings bật "Sắp xếp từng thư mục như Finder đang hiện" (mặc định) thì trước khi quét, cùng luồng nền, đọc tùy chọn xem của thư mục:
  - **Ở đâu:** Finder hiện tại ghi vào `.DS_Store` của **thư mục cha**, bản ghi mang tên thư mục; Finder cũ (và thư mục không có cha như gốc ổ đĩa, thư mục nhà) ghi vào `.DS_Store` của chính nó, bản ghi tên `.`. Đọc cả hai, của cha thắng. Tên so ở dạng Unicode chuẩn (NFC) vì hệ thống file có thể trả tên tách dấu. Thư mục không có bản ghi nào thì theo mặc định của Finder (`com.apple.finder`: `FXPreferredViewStyle`, `StandardViewSettings`, `StandardViewOptions.ColumnViewOptions`), đọc bằng `CFPreferencesCopyAppValue` (app không sandbox).
  - **Định dạng `.DS_Store`** (Apple không công bố; theo file Finder ghi): `00000001 "Bud1"`, khối của bộ cấp phát (địa chỉ các khối, 5 bit thấp là log2 cỡ khối; mục lục tên khối, "DSDB" là đầu B-tree), B-tree có bản ghi (tên file UTF-16, mã 4 ký tự, kiểu `long`/`shor`/`bool`/`blob`/`type`/`ustr`/`comp`/`dutc`). Mọi offset kiểm biên, mỗi nút đọc một lần, sâu tối đa 32, file trên 16 MB bỏ qua: file hỏng là "không có", không crash. Đã đối chiếu với 335 file `.DS_Store` thật trên máy phát triển.
  - **Mã dùng:** `vstl` kiểu xem (`Nlsv` danh sách, `icnv` biểu tượng, `clmv` cột, `glyv` bộ sưu tập, `Flwv` cover flow cũ coi như danh sách); `lsvC` tùy chọn danh sách hiện tại (plist: `sortColumn`, `columns[]` có `ascending` từng cột), `lsvP`/`lsvp` bản cũ có thể đã lỗi thời nên chỉ dùng khi không có `lsvC` (ở ~/Downloads `lsvp` còn ghi tên trong khi `lsvC` là ngày thêm); `icvp`/`glvp` có `arrangeBy` (`none`, `grid` là xếp tay); `GRP0` nhóm theo (`Kind`, `Date Added`…). Kiểu cột: một "Sắp xếp theo" chung cho mọi thư mục, mã 4 ký tự (`dnam` tên, `kipl` loại, `modd` ngày sửa, `ascd` ngày tạo).
  - **Khoá theo được:** tên, ngày sửa, ngày tạo (= Ngày chụp của app), dung lượng, ngày thêm, loại. Chiều: danh sách theo `ascending` của cột; kiểu khác theo chiều cố định của Finder (tên, loại A→Z; ngày mới nhất trước; dung lượng lớn nhất trước). Khoá khác (thẻ, ngày mở gần nhất, phiên bản, nhận xét) và xếp tay → không có thứ tự → dùng thứ tự trong Settings.
  - **Nhóm:** theo loại (A→Z) và theo ngày (Today, Yesterday, Previous 7 Days, Previous 30 Days, từng tháng trước của năm nay, từng năm trước; mới trước), trong nhóm theo khoá sắp xếp. Nhóm theo tên, dung lượng, thẻ, ứng dụng, ngày mở gần nhất bỏ qua (chỉ còn khoá sắp xếp). Ranh giới nhóm ngày là đoán theo những gì Finder hiện, chưa đối chiếu từng trường hợp.
  - **Cập nhật:** đọc lại mỗi lần quét thư mục (mở, file đổi) và khi app được kích hoạt lại (thường là từ Finder): thứ tự khác thì quét lại, giữ ảnh đang xem. Finder có thể ghi `.DS_Store` chậm (khi đóng cửa sổ), nên vừa đổi xong có thể chưa thấy.
  - Kịch bản (`--script`) mặc định tắt tuỳ chọn này (thứ tự phụ thuộc cài đặt Finder của máy); `setting sortFollowsFinder true` bật lại. `order=` trong trạng thái kịch bản ghi thứ tự đang dùng (`finder:added/desc/group:added`, `app:name/asc`).
- Phím next/prev bấm trước khi quét xong được giữ lại và áp dụng khi có index.
- Theo dõi thư mục bằng `DispatchSource` (vnode); giữ ảnh hiện tại theo URL.
- **Một file, một URL:** quét trả tên đúng như đĩa lưu (trình duyệt lưu "Bảng.png" dạng dựng sẵn NFC), còn URL dựng từ đường dẫn (`URL(fileURLWithPath:)`: Finder, `open`, dòng lệnh, kịch bản) ghi tên dạng tách dấu NFD. Hai URL cùng đường dẫn nhưng khác nhau với `==`, mà slot decode, thumbnail, tile đều khoá theo URL: decode xong dưới URL cũ không tìm thấy slot, ảnh đứng ở thumbnail mờ với vòng loading mãi. Vì vậy URL nhận từ ngoài qua `open` được ghi lại (`NavigationState.openedURLs`, theo thư mục) và mọi lần quét giữ đúng URL đó cho file ấy (`FolderIndex.keepingURLs`, so theo tên: so sánh `String` theo tương đương chuẩn, ~2 ms mỗi URL trong thư mục 100 000 file). Slot không bao giờ đổi khoá. Kịch bản `m22-nfc-name.txt`; `copy-file` ghi tên đích đúng như viết (FileManager sẽ lưu dạng NFD).
- Lọc theo tên (UI_SPEC §8.1): `NavigationState.all` là cả thư mục, `entries` là `all` qua `NameFilter` (gập hoa thường, dấu, đ → d; mọi từ phải có). Mọi thứ duyệt theo `entries` (vị trí, ←/→, preload, filmstrip), nên lọc không cần đổi các phần đó. Gallery giữ danh sách ô riêng (`GalleryState.entries` = `all` qua chữ đang gõ) để gõ lọc không đổi ảnh hiện tại; mở ảnh từ Gallery mới áp bộ lọc vào `entries`.

### 5.2 `ImageSlotCache` + `PreloadPlanner`
Mỗi ảnh lân cận có `ImageSlot { url, meta?, stage0Tex?, stage1Tex?, stage2/regionSource?, operations }`.

Với vị trí `i`, hướng duyệt gần nhất `d` (±1), số ảnh preload mỗi phía `n` (Settings, mặc định 2), thứ tự ưu tiên giai đoạn 1:

`i` → `i+d` → `i+2d` → `i−d` → `i+3d` → `i−2d` (tổng quát: `n+1` ảnh phía trước, `n` ảnh phía sau)

- Slot ngoài tập bị huỷ tác vụ và giải phóng texture. Mỗi texture giai đoạn 1 ≤ cỡ màn hình (~24MB với màn 14"), 6 slot ≈ 150MB.
- Giai đoạn 0 nạp trước cho `i±20`, dùng chung với filmstrip.
- Ảnh tầng M/L khi preload chỉ làm ảnh fit, không dựng pyramid.

### 5.3 `DecodeScheduler`
Hai `OperationQueue`:
- `interactive`: QoS userInteractive, `maxConcurrent = 2`, chỉ cho ảnh hiện tại.
- `background`: QoS userInitiated, `maxConcurrent = max(2, số nhân − 3)`, cho hàng xóm và dựng pyramid; `queuePriority` theo thứ tự ở 5.2.
- `thumbnails`: QoS utility, `maxConcurrent = 2`, cho thumbnail và đọc kích thước ảnh. Tách riêng vì đo ở M5 cho thấy thumbnail chạy chung hàng làm chậm decode hàng xóm. Thumbnail ±20 quanh ảnh hiện tại chỉ được xin sau khi người dùng dừng duyệt 250ms.

Mỗi operation kiểm tra `isCancelled` trước decode và trước upload. Hàng xóm thành ảnh hiện tại mà tác vụ chưa chạy: huỷ ở `background`, tạo lại ở `interactive`. Việc chỉ cần kết quả mới nhất (tile, vùng zoom) đi qua `LatestWins`.

### 5.4 `ViewerController.go(to:)`
1. Cập nhật `i`, `d`; tăng `navGeneration`.
2. Chọn hình tốt nhất đang có của slot `i`: stage2 > stage1 > stage0 > không có (giữ hình cũ, status bar hiện tên file mới).
3. Chạy hiệu ứng chuyển ảnh (mục 6) hoặc đổi tức thì; cửa sổ nhận kích thước theo ảnh mới, vẽ đồng bộ.
4. `PreloadPlanner` tính lại tập mong muốn → huỷ/tạo operation.
5. Kết quả decode về sau gắn vào slot theo URL; chỉ vẽ lại nếu slot là ảnh hiện tại; slot đã bị loại thì bỏ.

**Giữ phím / vuốt dài:** mỗi bước chỉ làm 1–5, không chờ gì. Từ lần lặp phím thứ hai trở đi bỏ hiệu ứng (đổi tức thì). Ảnh lướt qua chưa có stage1 thì hiện stage0 và tác vụ bị huỷ ở bước kế; chỉ ảnh dừng lại mới decode stage1 trên `interactive`.

### 5.5 Khởi động
Bắt đầu decode ngay trong `application(_:open:)`, song song với tạo cửa sổ và Metal pipeline; cửa sổ chỉ `orderFront` khi đã có frame đầu. Mặc định app thoát khi đóng cửa sổ cuối.

## 6. Hiệu ứng chuyển ảnh (kỹ thuật)

Hành vi nhìn thấy mô tả ở UI_SPEC mục 4. Cách làm:
- `TransitionOverlay`: một `NSWindow` không viền, trong suốt, `ignoresMouseEvents = true`, phủ toàn bộ `frame` của màn hình hiện tại, nằm ngay trên cửa sổ chính, chứa một `MetalView` dùng chung `Renderer`.
- Bắt đầu: overlay vẽ ảnh cũ đúng vị trí cửa sổ đang đứng (1 frame), rồi cửa sổ chính đặt `alphaValue = 0`. Trong lúc chạy, overlay vẽ 2 quad: ảnh cũ trượt ra một phía và giảm alpha; ảnh mới (texture tốt nhất của slot đích) trượt vào từ phía kia và tăng alpha, kích thước nội suy về khung fit của nó.
- Kết thúc: cửa sổ chính nhận frame mới + vẽ đồng bộ ảnh mới, `alphaValue = 1`, overlay `orderOut` sau `Tuning.transitionOverlayLinger` (hai khung 60 Hz, hai cửa sổ cùng một hình nên không chớp), trừ khi một lần chuyển mới đã dùng lại nó.
- Bấm phím nhanh hơn hiệu ứng: trước đây lớp Metal của overlay có lúc hết drawable, và `nextDrawable` giữ main thread trọn một giây (hết hạn chờ), các phím bấm sau đó trễ tới 0,8 s; hay gặp khi lướt qua ảnh nặng (vài chục MP), lúc GPU và bộ nhớ đang bận. Hai đường dẫn tới đó: overlay bị `orderOut` rồi hiện lại ngay (bấm khi hiệu ứng chưa xong, hoặc đúng lúc nó vừa xong) và khung đầu vẽ đồng bộ (`presentsWithTransaction`). Nay: (1) bấm khi hiệu ứng chưa xong (`finishTransitionNow`) làm như lúc kết thúc, overlay chỉ `orderOut` sau khoảng nán, nên lần chuyển kế dùng lại nó khi nó còn đang hiện; (2) overlay còn đang hiện thì khung đầu của lần chuyển mới không vẽ đồng bộ; (3) overlay hiện lại sau khi đã `orderOut` thì nhận `MetalView` (lớp Metal) mới. Đo bằng `--bench-tap` (docs/BENCH.md): (1)+(2) còn khựng ở lượt bấm trúng lúc overlay vừa ẩn (1/16 lượt), (2) đơn lẻ 6/6, (3) đơn lẻ 4/16; cả ba: 0/32. Một khung trống vẽ ngay trước `orderOut` (để overlay không nán lại khung đang trượt dở) cũng gây khựng, nên không vẽ.
- Tiến độ `t ∈ [0,1]` do ngón tay điều khiển (trackpad) hoặc do animation theo thời gian (phím, thả tay). Huỷ giữa chừng thì chạy ngược về 0.
- Ở fullscreen không cần overlay: vẽ 2 quad ngay trong view chính.
- Tắt hiệu ứng trong Settings → đổi tức thì.
- Đây là phần dễ chớp hình nhất (đổi giữa lớp phủ và cửa sổ, nhiều màn hình, Spaces), nên được thử ở M0.5. Nếu không khử được chớp: hiệu ứng chạy trong khung cửa sổ (2 quad trong view chính, cửa sổ đổi kích thước ở cuối), bỏ `TransitionOverlay`.

## 7. Thumbnail và metadata thư mục (chỉ RAM)

- `ThumbnailCache` có **2 tầng, đều trong RAM**; không ghi gì ra đĩa, hết phiên là mất:
  1. *Tầng nén:* dữ liệu JPEG q80 của thumbnail cạnh dài 640px (~40KB mỗi ảnh). LRU theo byte, mặc định 384MB (≈ 9.000 ảnh; chỉnh trong Settings). Nhờ tầng này cuộn qua lại thư mục vài nghìn ảnh không phải decode lại từ file gốc.
  2. *Tầng texture:* `MTLTexture` đã giải nén, chỉ cho các ô đang và sắp nhìn thấy; LRU theo byte; ngân sách lớn theo số ảnh các nơi đang cần cùng lúc (≈1,6MB mỗi ảnh × 1,25), tối thiểu 128MB, tối đa 768MB (`Tuning.thumbnailTexture*`). Ngân sách cố định 128MB từng làm Gallery toàn màn hình 5K (~100 ô) đẩy thumbnail đang nhìn thấy ra khỏi cache, ô thành trống. Gallery xin thumbnail cho vùng nhìn thấy cộng nửa màn hình mỗi phía. Tối đa của tầng texture là 1/4 RAM máy (chỉ chặn trường hợp bất thường); tầng nén mặc định *Tự động* = 1/16 RAM (256 MB–2 GB).
  - **Ảnh tạo thumbnail chậm:** ảnh > 60 MP (đọc từ header) và SVG > 1 MB chạy ở hàng `largeThumbnails` riêng, 1 việc một lúc, nên ảnh nhỏ không phải chờ (đo: PNG 494 MP mất ~4,2s trong ImageIO dù đặt subsample; SVG 6 MB với ~11.000 phần tử mất 85s để NSImage đọc). Việc đã bắt đầu chạy thì không huỷ khi cuộn đi (huỷ không dừng được ImageIO, và chạy lại khiến cùng một ảnh chậm chiếm cả hai luồng). Kích thước SVG đọc từ thẻ `<svg>` gốc (width/height/viewBox) thay vì dựng cả tài liệu.
  - **Ảnh động:** chỉ GIF, PNG (APNG), WebP, HEICS, AVIF/AVIS có nhiều khung mới là ảnh động; ICO/ICNS (nhiều cỡ), TIFF (nhiều trang), HEIC (ảnh phụ) là ảnh tĩnh. Giải nén từ tầng nén ≈ 1ms mỗi ảnh, chạy ở hàng `background`.
- Tạo thumbnail: hiện thumbnail EXIF nhúng trước (≈1ms, mờ) → decode giảm mẫu 640px qua ImageIO → nén JPEG vào tầng 1 và đưa texture vào tầng 2. Ưu tiên ô đang nhìn thấy, huỷ khi cuộn ra ngoài. Với file tầng L-A dùng ảnh fit thu nhỏ. Ảnh có alpha giữ dạng PNG thay vì JPEG.
- `FolderMeta` (RAM): tên file → `orientedSize`. Masonry và filmstrip cần tỉ lệ của mọi ảnh, nên ngay sau khi quét thư mục, một tác vụ nền đọc header (không decode pixel) của mọi file. Làm lại mỗi lần mở thư mục.
  - Thứ tự đọc: đoạn quanh ảnh hiện tại trước (cho filmstrip), sau đó từ đầu thư mục theo đúng thứ tự.
  - `MasonryLayout` chỉ **chốt** vị trí cho đoạn đầu liên tục đã biết kích thước; phần sau đó là ô giữ chỗ. Ô đã chốt không bao giờ đổi cột khi dữ liệu về thêm.
  - Thư mục ≤ 2.000 ảnh: Gallery chờ đủ dữ liệu rồi mới hiện lưới (ước lượng dưới 0,5s trên ổ trong; nếu quá 300ms thì hiện lưới giữ chỗ trước).

## 8. Thông tin ảnh

- `ImageInfo`: gom từ `CGImageSourceCopyPropertiesAtIndex` (EXIF, TIFF, GPS, IPTC, DPI, profile màu) + thuộc tính file. Dùng cho status bar (bản rút gọn) và panel thông tin.
- `Histogram`: tính RGB + luma bằng `vImageHistogramCalculation` trên texture fit (không cần đủ phân giải), ở hàng `background`.
- Panel thông tin viết bằng SwiftUI trong `NSHostingView`; bản đồ dùng MapKit, chỉ tạo khi ảnh có GPS.

## 9. Settings

`Settings.swift`: một `@Observable @MainActor final class` đọc/ghi `UserDefaults`. Mọi thay đổi có hiệu lực ngay, không cần khởi động lại. Danh sách tham số ở UI_SPEC mục 10. Đây là thứ duy nhất app ghi ra đĩa.

### 9.1 Gắn định dạng file (`FileAssociations.swift`, lớp app)

- Bảng định dạng duy nhất `FormatCatalog` (trong `ViVuCore`): mỗi mục gồm tên hiển thị, nhóm, danh sách `UTType` identifier, đuôi file. Bảng này là nguồn cho cả tab Định dạng, tập đuôi file của `FolderIndex`, và `CFBundleDocumentTypes` (`bundle.sh` sinh `Info.plist` từ cùng bảng, để ba nơi không lệch nhau).
- `Info.plist` khai báo **mọi** loại trong bảng ở `CFBundleDocumentTypes` (role Viewer, `LSHandlerRank = Alternate`) để app luôn có mặt trong "Open With" mà không tự chiếm mặc định. Loại nào hệ thống chưa có UTI chuẩn thì khai thêm ở `UTImportedTypeDeclarations`.
- Đọc trạng thái: `NSWorkspace.shared.urlForApplication(toOpen: UTType)`; so với `Bundle.main.bundleURL`.
- Đặt mặc định: `NSWorkspace.shared.setDefaultApplication(at:toOpenContentType:)` (bản async). Hệ thống có thể hỏi người dùng xác nhận; lỗi hoặc bị từ chối thì đọc lại trạng thái và hiển thị đúng thực tế.
- Trước khi nhận một loại, ghi nhớ URL app mặc định cũ vào `UserDefaults` (`previousHandler.<uti>`); bỏ tích thì đặt lại app đó, không còn thì dùng Preview (`com.apple.Preview`).
- Việc gắn chỉ có nghĩa khi app chạy từ `.app` đã đóng gói ở vị trí ổn định; nếu đang chạy từ thư mục build thì tab hiện cảnh báo "Hãy chuyển ViVuView vào /Applications trước khi gắn định dạng". Khi đó (và khi đang gắn) chỉ các công tắc và nút bị vô hiệu hoá, không phải cả `Form`: `Form` bị `.disabled` thì cũng không cuộn được, danh sách kẹt ở nhóm đầu (lỗi có từ v0.6.0 trở về trước; `m9-info-settings` gửi sự kiện cuộn để bắt lại).
- Phần chuyển đổi trạng thái (tính danh sách thao tác từ tập đang tích → tập mong muốn, chọn app trả về) là hàm thuần trong `ViVuCore` (`FileAssociationPlanner`), có unit test; đọc trạng thái và thực hiện (`FileAssociationRunner`) đi qua protocol `FileAssociationSystem`: lớp app cài bằng NSWorkspace + UserDefaults (`WorkspaceAssociations`), test dùng bản giả (`FileAssociationTests`). Mọi lời gọi Launch Services và `fileExists` chạy ngoài main thread.
- App nhớ ở lúc nhận có thể đã bị gỡ: khi bỏ tích, chỉ trả về app còn tồn tại, không thì Preview.
- `UTImportedTypeDeclarations` (`FormatCatalog.importedTypes`, `vivu-bench doc-types --imported`): `public.jpeg-xl`, `public.avif`, `com.adobe.photoshop-large-image`, những loại macOS 14 có thể chưa khai (trên macOS 27 cả ba đã có; khai báo của hệ thống luôn thắng). `CFBundleTypeName` trong `Info.plist` là tên tiếng Anh (`ImageFormat.plistName`), không phụ thuộc ngôn ngữ của máy build.

## 10. Bộ nhớ và độ bền

- `DispatchSource.makeMemoryPressureSource`: warning → `TileCache` và `ThumbnailCache` còn 50%, bỏ slot preload xa; critical → chỉ giữ ảnh hiện tại.
- File hỏng/không đọc được: ô báo lỗi với tên file, vẫn next/prev bình thường.
- File bị xoá/đổi tên khi đang xem: `FolderIndex` cập nhật, sang ảnh kế (đi qua `currentChanged()` như một lần chuyển ảnh). Thư mục hết ảnh thì về cửa sổ rỗng. Gallery và filmstrip dựng lại theo danh sách mới trước khi vẽ. File mở bằng tay mà quét thư mục không liệt kê (đuôi lạ) vẫn giữ trong danh sách khi còn tồn tại.
- Mở file khi gallery đang mở (kéo-thả, Finder, ⌘O): gallery đóng ngay, không hiệu ứng.
- Chuyển vào Thùng rác và chép ảnh (⌘C) chạy ngoài main thread; ⌘C đưa tham chiếu file vào clipboard ngay, ảnh (TIFF) thêm vào sau khi decode xong nếu clipboard chưa bị đổi.
- Ổ mạng/ổ chậm: mọi I/O ở hàng nền.
- Ảnh động (`AnimatedDecoder`): thời lượng khung đọc từ từ điển định dạng ({GIF}, {PNG}, {WebP}, {HEICS}…; ≤ 10ms coi là 100ms như trình duyệt), decode từng khung theo yêu cầu, giữ tối đa 8 khung phía trước; không giải nén toàn bộ vào RAM. Space dừng/phát, `,` `.` lùi/tiến khung.
  - Mọi khung đọc qua **một** `CGImageSource` giữ suốt lúc phát (`AnimatedDecoder.FrameReader`, có khoá): ImageIO dựng khung N của GIF/APNG từ các khung trước và nhớ vị trí; tạo nguồn mới mỗi khung thì làm lại từ đầu (đo GIF 300 khung 800×600: 1,3ms/khung với nguồn chung, trung bình 22ms và tăng theo số thứ tự khung với nguồn mới).
  - Timer một phát cho mỗi khung, hẹn đúng lúc khung kế tới hạn: không chạy gì khi dừng (Space) hay giữa các khung của ảnh chậm. Khung chưa decode kịp thì chờ; khi nó về sẽ tự chạy tiếp.
- Áp lực bộ nhớ (`MemoryPressureWatcher`): warning → ngân sách tile và thumbnail giảm một nửa, chỉ nạp trước 1 ảnh mỗi phía, bỏ các ảnh xa; critical → chỉ giữ ảnh hiện tại, bỏ pyramid RAM của ảnh lớn nếu tile của nó không đang hiện. Đổi Settings khi đang có áp lực vẫn giữ mức giảm (`applyMemoryBudgets`).
- Ảnh nhỏ hơn cửa sổ (do cỡ tối thiểu 320×240 hoặc fullscreen) không bị phóng quá 100%, trừ khi chọn "Luôn vừa màn hình". "Đang zoom" (mũi tên pan thay vì chuyển ảnh) nghĩa là ảnh lớn hơn khung nhìn.

## 11. Kiểm chứng

Bốn lớp kiểm, từ tự động tới thử tay. Kết quả tổng hợp vào bảng "Nghiệm thu cuối" ở PLAN mục 7.

### 11.1 Test tự động (`swift test`)

- **Logic (`ViVuCoreTests`):** natural sort; `PreloadPlanner` (theo i, d, n, biên thư mục); `Viewport` (zoom quanh điểm, kẹp pan, fit, Point/Pixel); chọn level và tập tile (kể cả xoay và orientation 1–8); `MasonryLayout` (cột bằng nhau, cột thấp nhất, ô đã chốt không đổi cột khi dữ liệu về thêm); `FilmstripLayout`; `FormatCatalog` và chuyển trạng thái gắn định dạng (với `NSWorkspace` giả).
- **Bộ đọc ảnh khổng lồ:** `PSBRegionSource`, `TIFFRegionSource` trên fixture sinh bằng code (raw/RLE, tile/strip, 8/16-bit, có/không overview) so từng pixel với ImageIO hoặc với trung bình diện tích tính trực tiếp; `FitDecode` sai lệch ≤ 0,5 mỗi kênh. **File hỏng:** cắt cụt ở nhiều vị trí, bảng độ dài hàng sai, kích thước khai báo vô lý → phải ném lỗi, không crash.
- **Hình vẽ (`ViVuRenderTests`):** `Renderer` vẽ ra texture ngoài màn hình rồi đọc pixel, so với ảnh tham chiếu (sai lệch ≤ 2/255):
  - orientation 1–8 × xoay 0–3; Point/Pixel; bo góc, viền, alpha.
  - Ghép tile: ảnh dựng từ tile ở từng level so với ảnh thu nhỏ trực tiếp — không hở, không lệch 1 pixel ở mép tile.
  - Test bỏ qua (skip, có ghi lý do) nếu máy không có `MTLDevice`.

### 11.2 Đo hiệu năng

- **Trong app thật (số dùng để so với PLAN mục 3):**
  - `--bench-navigate <thư mục>`: app mở cửa sổ, tự chuyển ảnh 500 lần ở 3 nhịp (từng ảnh có nghỉ, liên tục, nhịp lặp phím), đo từ lúc nhận sự kiện tới lúc drawable được trình chiếu (`MTLDrawable.addPresentedHandler`; trên macOS 27 `presentedTime` luôn bằng 0 nên dùng đồng hồ tại lúc handler chạy, sai lệch dưới 1 khung); in p50/p95/max và số frame rớt.
  - `--bench-tap <thư mục> [--interval ms] [--settle s]`: bấm → (có hiệu ứng, như nhấn phím không giữ) qua cả thư mục mỗi `interval` ms, bắt đầu `settle` s sau khi ảnh đầu nạp xong; in mỗi lần bấm chạy trễ bao lâu trên main thread, khung đầu của ảnh đó, và mọi lần main thread bị chặn quá 50 ms.
  - `--bench-open <file>`: thời gian từ `application(_:open:)` tới frame đầu và tới frame sắc nét.
- **Không cửa sổ (`vivu-bench`, để tách riêng phần decode):** `decode <file>`, `huge <file>` (fit-decode nguội/ấm, thời gian đọc vùng ở 100%).
- **Bộ nhớ:** mọi bench in `phys_footprint` đỉnh (`task_info`).
  - Rò rỉ: duyệt 5.000 ảnh 2 vòng; footprint cuối vòng 2 không cao hơn cuối vòng 1 quá 10%.
  - Ngân sách: file 4GB ở 100%, pan theo đường zíc-zắc khắp ảnh; đỉnh < 1,5GB.
- **Đứng yên:** mở một ảnh tĩnh, để 10s; CPU trung bình < 1%.
- `os_signpost` với các tên `Decode`, `Navigate`, `FitDecode`, `RegionDecode`, `ThumbFill` để xem trong Instruments.
- **Sổ hiệu năng `docs/BENCH.md`:** mỗi mốc ghi máy, bản build, số đo. Mốc sau chậm hơn mốc trước quá 20% ở cùng phép đo là lỗi phải sửa trước khi commit.

### 11.3 Kịch bản giao diện tự động (`--script <file>`)

- File kịch bản là danh sách lệnh, mỗi dòng một lệnh: `open`, `next`, `prev`, `zoom`, `fit`, `rotate`, `gallery`, `filmstrip`, `info`, `settings`, `wait`, `snapshot <tên>`.
- `snapshot` ghi nội dung cửa sổ ra PNG trong thư mục chỉ định. Dùng làm smoke test mỗi mốc và để xem lại hình thật, không chỉ dựa vào "build xanh".
- Kịch bản mẫu nằm trong `Tests/Scripts/`; mỗi mốc thêm kịch bản cho tính năng mới.

### 11.4 Kiểm tra trên dữ liệu thật

- **Fixture lớn** (`vivu-bench make-fixtures <thư mục> [--huge]`, sinh ra ngoài repo): 5.000 JPEG; JPEG 200MP; BigTIFF tile 4GB có overview; BigTIFF 2GB không overview; TIFF 16-bit 1 kênh; PSB RLE 2GB; PNG 300MP. Thêm RAW/GIF/WebP/HEIC và ảnh vệ tinh/vũ trụ thật do người dùng cung cấp.
- **Độ đúng trên file thật:** với mỗi PSB/TIFF lớn, so ảnh fit của bộ đọc riêng với ảnh fit của ImageIO (sai lệch trung bình ≤ 1/255) và so 20 vùng ngẫu nhiên ở 100% với vùng tương ứng do ImageIO decode.
- **Không ghi đĩa:** chạy kịch bản 5.000 ảnh dưới `fs_usage` lọc theo tiến trình; không có thao tác ghi nào ngoài file `UserDefaults`.

### 11.5 Thử tay (`docs/TEST_CHECKLIST.md`)

Cho thứ không tự động được; mỗi dòng có ô đạt/không và ngày thử: từng cử chỉ trackpad; hiệu ứng chuyển ảnh (kèm quay màn hình để soi frame chớp); filmstrip với Dock ẩn/hiện, nhiều màn hình, fullscreen, Spaces; gắn/bỏ gắn định dạng trong Finder; từng tuỳ chọn trong Settings; tiếng Việt/tiếng Anh.

### 11.6 Kiểm tra bản phát hành

- `lipo -archs` ra `x86_64 arm64`; chạy lát Intel qua Rosetta: `arch -x86_64 build/ViVuView.app/Contents/MacOS/ViVuView <file>` cùng kịch bản smoke.
- `otool -L` chỉ có thư viện hệ thống; `codesign --verify --deep --strict`.
- Chạy `.app` sau khi chép sang thư mục khác, với `PATH` không có Homebrew.
- **Chưa kiểm chứng được ở đây:** macOS 14–15 thật và máy Intel thật. Ghi rõ trạng thái này trong bảng nghiệm thu cho tới khi người dùng thử.

Mỗi mốc: `swift build -c release && swift test && Scripts/bundle.sh && build/ViVuView.app/Contents/MacOS/ViVuView --script Tests/Scripts/smoke.txt`.

## 12. Tham khảo từ FeatherView

Nguồn: https://github.com/featherview/featherview (MIT). Chỉ lấy ý tưởng, không sao chép mã.

| Ý tưởng của FeatherView | Áp dụng ở ViVuView |
|---|---|
| ImageIO trước, bộ đọc riêng chỉ cho trường hợp ImageIO quá chậm; bộ đọc riêng lỗi thì rơi về ImageIO | Giữ nguyên (4.1) |
| Bộ đọc PSD/PSB riêng: `pread`, bảng offset từng hàng từ độ dài RLE | `PSBRegionSource` (4.4) |
| Fit-decode bằng trung bình diện tích chính xác, chạy song song theo dải; không lấy mẫu thưa | `FitDecode` (4.4) |
| Zoom chỉ decode phần trên màn hình; chỉ giữ kết quả mới nhất | Dùng tile 512 + `TileCache` thay cho một vùng duy nhất, để pan liên tục không phải decode lại vùng chồng lấn; `LatestWins` + `generation` |
| Kích thước decode làm tròn theo bậc ½, ¼, ⅛ của JPEG | 4.2 giai đoạn 1 |
| Cache ảnh giới hạn, prefetch 2 mỗi phía, hoãn prefetch khi đang nạp ảnh khổng lồ | 5.2, 4.4 |
| Bench không cửa sổ + signpost, ngân sách thời gian ghi trong tài liệu | `vivu-bench`, mục 11 |
| TIFF: tự viết LZW/Deflate | **Khác:** dùng libtiff để có BigTIFF, JPEG-in-TIFF, 16-bit, đa phổ, overview |
| Hiển thị bằng Core Animation, lưới bằng NSCollectionView | **Khác:** Metal cho ảnh, gallery và filmstrip, để kiểm soát hiệu ứng chuyển ảnh và cuộn với thư mục rất lớn |
